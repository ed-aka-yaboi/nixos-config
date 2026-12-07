# Monitor menu: move the focused workspace to another monitor. A full-screen
# eww overlay in the power menu's style (the monmenu window in eww.yuck), with
# one tile per other monitor. Super+M toggles it. While it's open, Hyprland's
# "monmenu" submap drives it from the keyboard (hyprland.fnl); this script
# enters that submap when it opens the menu and leaves it whenever the menu
# closes.
#
#   monmenu              toggle the menu on the focused monitor
#   monmenu close        close it
#   monmenu pick N       close it, then move the workspace to tile N (0-based)
#   monmenu move N       move the selection N tiles (wraps around)
#   monmenu activate     move the workspace to the selected tile's monitor

# With the Lua config, `hyprctl dispatch submap` no longer works; eval does.
submap() {
  hyprctl eval "hl.dispatch(hl.dsp.submap(\"$1\"))" >/dev/null
}

is_open() {
  eww active-windows | grep -q '^monmenu:'
}

close() {
  eww close monmenu >/dev/null 2>&1 || true
  submap reset
}

# The tiles: every enabled monitor but the focused one, left to right, as
# [{name, label, icon, key}]. A built-in panel (eDP/LVDS/DSI) is "laptop".
targets() {
  hyprctl -j monitors | jq -c '
    [ .[] | select(.focused | not) | select(.disabled != true) ]
    | sort_by(.x, .y)
    | to_entries
    | map(.value as $m | {
        name: $m.name,
        label: (if ($m.name | test("^(eDP|LVDS|DSI)")) then "laptop"
                elif ($m.model // "") != "" then $m.model
                else $m.name end),
        icon: (if ($m.name | test("^(eDP|LVDS|DSI)")) then "󰌢" else "󰍹" end),
        key: (.key + 1 | tostring)
      })'
}

open() {
  local here tiles
  here=$(hyprctl -j monitors | jq -c 'first(.[] | select(.focused))
    | {name, workspace: .activeWorkspace.name}')
  tiles=$(targets)
  if [[ $(jq length <<<"$tiles") == 0 ]]; then
    notify-send -a monmenu "Move workspace" "There is no other monitor."
    return
  fi
  eww update mm_selected=0 mm_targets="$tiles" \
    mm_workspace="$(jq -r .workspace <<<"$here")"
  eww --no-daemonize open monmenu --arg monitor="$(jq -r .name <<<"$here")" >/dev/null
  submap monmenu
}

count() {
  local n
  n=$(eww get mm_targets | jq length)
  [[ $n =~ ^[0-9]+$ ]] && ((n > 0)) || n=1
  printf '%d\n' "$n"
}

selected() {
  local i
  i=$(eww get mm_selected)
  [[ $i =~ ^[0-9]+$ ]] || i=0
  printf '%d\n' $((i % $(count)))
}

move() { # N
  local n
  n=$(count)
  eww update mm_selected=$(((($(selected) + $1) % n + n) % n))
}

# A Lua string literal for S (JSON's quoting is valid Lua for these).
lua_str() { # S
  jq -rn --arg s "$1" '$s | tojson'
}

# Run a Lua dispatcher; hyprctl prints "ok" on success, else the error.
dispatch() { # LUA
  local out
  out=$(hyprctl dispatch "$1" 2>&1)
  if [[ $out != ok ]]; then
    notify-send -a monmenu "Move workspace failed" "$out"
    return 1
  fi
}

pick() { # N
  local monitor workspace
  monitor=$(eww get mm_targets | jq -r --argjson i "$1" '.[$i].name // empty')
  workspace=$(lua_str "$(eww get mm_workspace)")
  close
  [[ -n $monitor && $workspace != '""' ]] || return 0
  dispatch "hl.dsp.workspace.move({workspace = $workspace, monitor = $(lua_str "$monitor")})" &&
    dispatch "hl.dsp.focus({workspace = $workspace})" # follow it there
}

usage() {
  echo "usage: monmenu [toggle|close|pick N|move N|activate]" >&2
  exit 2
}

case ${1:-toggle} in
  toggle) if is_open; then close; else open; fi ;;
  close) close ;;
  pick)
    [[ ${2:-} =~ ^[0-9]+$ ]] || usage
    pick "$2"
    ;;
  move)
    [[ ${2:-} =~ ^-?[0-9]+$ ]] || usage
    move "$2"
    ;;
  activate) pick "$(selected)" ;;
  *) usage ;;
esac

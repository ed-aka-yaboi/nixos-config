# Opens and closes the bar's dropdowns, one at a time.
#
#   popup hover NAME MONITOR   pointer entered a bar module: after a short
#                              dwell, open NAME under the pointer
#   popup keep                 pointer is over a dropdown: cancel a pending close
#   popup leave                pointer left a module or dropdown: close after a
#                              grace period (unless it came back)
#   popup open NAME MONITOR    click on a module: open now
#   popup close                close everything
#
# Every hover/keep/leave bumps a counter; a delayed open/close only happens if
# nothing else happened in between. That is what lets the pointer travel from
# a module down into its dropdown, and briefly overshoot, without it closing.
#
# Each eww/hyprctl call costs 15-35ms, so the paths below make as few as
# possible: one `active-windows`, one batched `update`.

state="${XDG_RUNTIME_DIR:?}/eww-popup"
mkdir -p "$state"

dwell=0.1 # hover this long before a dropdown opens
grace=0.8 # leave for this long before it closes

# must match each dropdown's :width in eww.yuck, or it lands off-centre / off-screen
declare -A width=([wifi-menu]=400 [bt-menu]=340 [audio-menu]=360 [idle-menu]=360 [brightness-menu]=300 [claude-menu]=360 [calendar]=360)

bump() { # increment the event counter and print it
  local n=0
  exec 8>"$state/lock"
  flock 8
  if [[ -s $state/token ]]; then
    n=$(<"$state/token")
  fi
  n=$((n + 1))
  echo "$n" >"$state/token"
  flock -u 8
  echo "$n"
}

current_token() {
  cat "$state/token" 2>/dev/null || echo 0
}

valid() { # NAME MONITOR
  [[ -n ${width[$1]:-} ]] || { echo "popup: unknown popup $1" >&2; exit 2; }
  [[ $2 =~ ^[A-Za-z0-9._-]+$ ]] || { echo "popup: bad monitor name" >&2; exit 2; }
}

# Ids of the open dropdowns, one per line ("id: name" -> "id").
open_popups() {
  eww active-windows | awk -F': ' '$2 ~ /^(calendar|wifi-menu|bt-menu|audio-menu|idle-menu|brightness-menu|claude-menu)$/ { print $1 }'
}

# Put the dropdowns back in their minimal state: nothing revealed, no form,
# no status left over from an action that finished after the dropdown closed.
reset_state() {
  eww update bt_status='{"kind":"","text":""}' \
    wifi_form='{"id":"","ssid":"","kind":"","uuid":"","identity":"","domain":""}' \
    wifi_status='{"kind":"","text":""}' wifi_scanning=false \
    audio_show_apps=false audio_show_outputs=false audio_show_inputs=false \
    wifi_show_list=false bt_show_all=false
  # the Wi-Fi form's secrets don't outlive the dropdown
  rm -f "$XDG_RUNTIME_DIR/eww-wifi/form.json" "$XDG_RUNTIME_DIR/eww-wifi/identity" \
    "$XDG_RUNTIME_DIR/eww-wifi/password" "$XDG_RUNTIME_DIR/eww-wifi/domain"
}

# Close the given popup ids.
close_ids() { # ID...
  (($# > 0)) || return 0
  eww close "$@" >/dev/null 2>&1 || true
  rm -f "$state/open"
  reset_state
}

close_all() {
  local -a ids
  mapfile -t ids < <(open_popups)
  close_ids "${ids[@]}"
}

# Open NAME on MONITOR, centred under the pointer and kept on screen,
# replacing whatever dropdown is open.
open_at_pointer() { # NAME MONITOR
  local name=$1 monitor=$2 x
  local -a ids
  mapfile -t ids < <(open_popups)
  # already open on this monitor? (state/open says where it was opened)
  if [[ " ${ids[*]} " == *" $name "* && $(cat "$state/open" 2>/dev/null) == "$name $monitor" ]]; then
    return 0
  fi
  x=$(jq -rn --arg m "$monitor" --argjson w "${width[$name]}" \
    --argjson monitors "$(hyprctl -j monitors)" --argjson cursor "$(hyprctl -j cursorpos)" '
    first($monitors[] | select(.name == $m)) as $mon
    # rotated by 90/270 degrees: the logical width is the mode height
    | ((if $mon.transform % 2 == 1 then $mon.height else $mon.width end) / $mon.scale | floor) as $screen
    | ($cursor.x - $mon.x - $w / 2) | floor
    | [., 0] | max | [., $screen - $w] | min')
  if ((${#ids[@]} > 0)); then
    eww close "${ids[@]}" >/dev/null 2>&1 || true
  fi
  reset_state
  eww open "$name" --arg monitor="$monitor" --arg x="${x}px"
  echo "$name $monitor" >"$state/open"
  if [[ $name == wifi-menu ]]; then
    wifi-menu scan auto
  fi
}

case ${1:-} in
  hover)
    valid "${2:-}" "${3:-}"
    t=$(bump)
    (
      sleep "$dwell"
      [[ $(current_token) == "$t" ]] || exit 0
      open_at_pointer "$2" "$3"
    ) &
    ;;
  keep)
    bump >/dev/null
    ;;
  leave)
    t=$(bump)
    (
      sleep "$grace"
      [[ $(current_token) == "$t" ]] || exit 0
      mapfile -t ids < <(open_popups)
      # a half-filled Wi-Fi form stays until it's submitted or cancelled
      if [[ " ${ids[*]} " == *" wifi-menu "* &&
        $(eww get wifi_form 2>/dev/null | jq -r '.ssid // ""') != "" ]]; then
        exit 0
      fi
      close_ids "${ids[@]}"
    ) &
    ;;
  open)
    valid "${2:-}" "${3:-}"
    bump >/dev/null
    open_at_pointer "$2" "$3"
    ;;
  close) close_all ;;
  *)
    echo "usage: popup hover|open NAME MONITOR | popup keep|leave|close" >&2
    exit 2
    ;;
esac

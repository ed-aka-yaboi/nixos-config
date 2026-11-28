# Hyprland workspaces for the eww bar.
#
#   workspaces listen           print {"<monitor>": [{id, windows, shown,
#                               focused, urgent}]} as JSON, then a new line on
#                               every change
#   workspaces focus N          switch to workspace N
#   workspaces scroll up|down   switch to the previous / next workspace

sock="$XDG_RUNTIME_DIR/hypr/$HYPRLAND_INSTANCE_SIGNATURE/.socket2.sock"

state() { # URGENT_ADDRESSES (space separated, from urgent>> events)
  hyprctl workspaces -j | jq -c --argjson monitors "$(hyprctl monitors -j)" \
    --argjson clients "$(hyprctl clients -j)" --arg urgent "${1:-}" '
    # like waybar: per monitor, only the workspaces that exist
    ($monitors | map(select(.focused)) | first | .activeWorkspace.id // -1) as $focused
    | ($monitors | map({key: .name, value: .activeWorkspace.id}) | from_entries) as $shown
    | map(select(.id > 0))
    | group_by(.monitor)
    | map({
        key: .[0].monitor,
        value: (sort_by(.id) | map(.id as $id | {
          id,
          windows,
          shown: (.id == $shown[.monitor]),
          focused: (.id == $focused),
          # a window asked for attention and has not been looked at yet
          urgent: ($id != $focused and any($clients[]; .workspace.id == $id
                   and (.address | ltrimstr("0x")) as $a | ($urgent | split(" ") | index([$a])) != null))
        }))
      })
    | from_entries'
}

# Drop urgent windows that are on the focused workspace (seen) or gone.
prune_urgent() {
  [[ -n $urgent ]] || return 0
  urgent=$(hyprctl clients -j | jq -r --arg urgent "$urgent" \
    --argjson focused "$(hyprctl activeworkspace -j | jq '.id')" '
    ($urgent | split(" ") | map(select(. != ""))) as $u
    | [ .[] | (.address | ltrimstr("0x")) as $a
        | select(($u | index([$a])) != null and .workspace.id != $focused) | $a ]
    | join(" ")') || urgent=""
}

listen() {
  local last="" cur line urgent=""
  emit() {
    # a failed query (compositor/audio/NM restarting) skips one update; it
    # must not end the listener: eww never restarts a deflisten
    cur=$(state "$urgent") || return 0
    if [[ $cur != "$last" ]]; then
      printf '%s\n' "$cur"
      last=$cur
    fi
  }
  emit
  while IFS= read -r line; do
    case $line in
      urgent\>\>*)
        urgent+=" ${line#urgent>>}"
        emit
        ;;
      workspace* | focusedmon* | createworkspace* | destroyworkspace* | \
        moveworkspace* | renameworkspace* | openwindow* | closewindow* | \
        movewindow* | monitoradded* | monitorremoved*)
        prune_urgent
        emit
        ;;
    esac
  done < <(socat -U - "UNIX-CONNECT:$sock" 2>/dev/null)
}

# Touchpads send a burst of tiny scroll events and eww runs us once per event;
# act on at most one every $1 ms.
throttle() { # MS NAME
  local stamp="${XDG_RUNTIME_DIR:?}/eww-scroll-$2" now last=0
  now=$((${EPOCHREALTIME//[!0-9]/} / 1000))
  if [[ -s $stamp ]]; then
    last=$(<"$stamp")
  fi
  if ((now - last < $1)); then
    exit 0
  fi
  echo "$now" >"$stamp"
}

focus() {
  hyprctl dispatch "hl.dsp.focus({workspace=$1})" >/dev/null
}

case ${1:-listen} in
  listen) listen ;;
  focus)
    [[ ${2:-} =~ ^[0-9]+$ ]] || { echo "usage: workspaces focus N" >&2; exit 2; }
    focus "$2"
    ;;
  scroll)
    throttle 200 workspaces
    case ${2:-} in
      up) focus '"e-1"' ;;
      down) focus '"e+1"' ;;
    esac
    ;;
  *) echo "usage: workspaces listen|focus N|scroll up|down" >&2; exit 2 ;;
esac

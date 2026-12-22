# Power menu: a full-screen eww overlay with one tile per action (the
# powermenu window in eww.yuck). Super+Escape toggles it. While it's open,
# Hyprland's "powermenu" submap drives it from the keyboard (hyprland.fnl);
# this script enters that submap when it opens the menu and leaves it whenever
# the menu closes.
#
#   powermenu            toggle the menu on the focused monitor
#   powermenu close      close it
#   powermenu ACTION     close it, then lock|screenoff|suspend|hibernate|logout|
#                        reboot|poweroff
#                        While AI tasks (claude-progress) run on this
#                        machine, the menu says so, and reboot and poweroff
#                        picked in it want a second press.
#   powermenu move N     move the selection N tiles (wraps around)
#   powermenu hover N    select tile N, now that the pointer is on it
#   powermenu activate   run the selected tile's action
#   powermenu uptime     "up 3h 12m", for the menu header

# the tiles, in the order eww.yuck shows them (pm_selected indexes this)
actions=(lock screenoff suspend hibernate logout reboot poweroff)

# With the Lua config, `hyprctl dispatch submap` no longer works; eval does.
submap() {
  hyprctl eval "hl.dispatch(hl.dsp.submap(\"$1\"))" >/dev/null
}

is_open() {
  eww active-windows | grep -q '^powermenu:'
}

# The submap first: were this cut short, better a menu without its keys than
# the keys (S shuts down) without a menu.
close() {
  submap reset || true
  eww close powermenu >/dev/null 2>&1 || true
}

open() {
  local monitor tasks
  tasks=$(timeout 2 claude-progress list 2>/dev/null \
    | jq 'map(select(.state == "running")) | length' 2>/dev/null) || tasks=0
  [[ $tasks =~ ^[0-9]+$ ]] || tasks=0
  monitor=$(hyprctl -j monitors | jq -r 'first(.[] | select(.focused)) | .name')
  # start on lock, the harmless one
  eww update pm_selected=0 pm_confirm="" pm_tasks="$tasks" pm_pointer="$(hyprctl cursorpos)"
  open-window powermenu --arg monitor="$monitor"
  submap powermenu
}

selected() {
  local i
  i=$(eww get pm_selected)
  [[ $i =~ ^[0-9]+$ ]] || i=0
  printf '%d\n' $((i % ${#actions[@]}))
}

move() { # N
  local n=${#actions[@]}
  eww update pm_confirm="" pm_selected=$(((($(selected) + $1) % n + n) % n))
}

# The menu may open with a tile right under the pointer, which counts as
# hovering it. That mustn't select it: Enter would then hibernate, not lock.
hover() { # N
  [[ $(hyprctl cursorpos) == "$(eww get pm_pointer)" ]] || eww update pm_selected="$1"
}

# May ACTION run now? Not at the first press in the menu while AI tasks run
# here: that only selects the tile and asks for another.
confirmed() { # ACTION
  local tasks i
  is_open || return 0 # typed as a command, not picked in the menu
  tasks=$(eww get pm_tasks)
  if [[ ! $tasks =~ ^[1-9][0-9]*$ || $(eww get pm_confirm) == "$1" ]]; then return 0; fi
  for i in "${!actions[@]}"; do
    if [[ ${actions[i]} == "$1" ]]; then eww update pm_confirm="$1" pm_selected="$i"; fi
  done
  return 1
}

# Only the screens go dark: nothing is suspended or locked, so everything keeps
# running. Hyprland turns them back on at the next key press or pointer
# movement (misc.*_enables_dpms in hyprland.fnl). Letting go of a key counts as
# a press there, so give the key that picked this tile a second to come back
# up. In the background, because eww kills a click command after 200ms.
screen_off() {
  (
    sleep 1
    # the call hypridle makes (lock.nix); anything but this table form toggles
    hyprctl dispatch 'hl.dsp.dpms({action = "off"})' >/dev/null
  ) &
}

run() { # ACTION
  case $1 in
    reboot | poweroff) confirmed "$1" || return 0 ;;
  esac
  # close first, so the menu isn't what the lock screen or resume shows
  close
  case $1 in
    lock) loginctl lock-session ;;
    screenoff) screen_off ;;
    suspend) systemctl suspend ;;
    hibernate) systemctl hibernate ;;
    logout) uwsm stop ;;
    reboot) systemctl reboot ;;
    poweroff) systemctl poweroff ;;
  esac
}

uptime_text() {
  local secs days hours mins
  read -r secs _ </proc/uptime
  secs=${secs%.*}
  days=$((secs / 86400))
  hours=$((secs % 86400 / 3600))
  mins=$((secs % 3600 / 60))
  if ((days > 0)); then
    printf 'up %dd %dh\n' "$days" "$hours"
  elif ((hours > 0)); then
    printf 'up %dh %dm\n' "$hours" "$mins"
  else
    printf 'up %dm\n' "$mins"
  fi
}

usage() {
  local IFS='|'
  echo "usage: powermenu [toggle|close|move N|hover N|activate|uptime|${actions[*]}]" >&2
  exit 2
}

case ${1:-toggle} in
  toggle) if is_open; then close; else open; fi ;;
  close) close ;;
  move)
    [[ ${2:-} =~ ^-?[0-9]+$ ]] || usage
    move "$2"
    ;;
  hover)
    [[ ${2:-} =~ ^[0-9]+$ ]] || usage
    hover "$2"
    ;;
  activate) run "${actions[$(selected)]}" ;;
  lock | screenoff | suspend | hibernate | logout | reboot | poweroff) run "$1" ;;
  uptime) uptime_text ;;
  *) usage ;;
esac

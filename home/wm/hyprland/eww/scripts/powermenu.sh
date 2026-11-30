# Power menu: a full-screen eww overlay with one tile per action (the
# powermenu window in eww.yuck). Super+Escape toggles it. While it's open,
# Hyprland's "powermenu" submap drives it from the keyboard (hyprland.fnl);
# this script enters that submap when it opens the menu and leaves it whenever
# the menu closes.
#
#   powermenu            toggle the menu on the focused monitor
#   powermenu close      close it
#   powermenu ACTION     close it, then lock|suspend|hibernate|logout|reboot|poweroff
#   powermenu move N     move the selection N tiles (wraps around)
#   powermenu activate   run the selected tile's action
#   powermenu uptime     "up 3h 12m", for the menu header

# the tiles, in the order eww.yuck shows them (pm_selected indexes this)
actions=(lock suspend hibernate logout reboot poweroff)

# With the Lua config, `hyprctl dispatch submap` no longer works; eval does.
submap() {
  hyprctl eval "hl.dispatch(hl.dsp.submap(\"$1\"))" >/dev/null
}

is_open() {
  eww active-windows | grep -q '^powermenu:'
}

close() {
  eww close powermenu >/dev/null 2>&1 || true
  submap reset
}

open() {
  local monitor
  monitor=$(hyprctl -j monitors | jq -r 'first(.[] | select(.focused)) | .name')
  eww update pm_selected=0 # start on lock, the harmless one
  eww --no-daemonize open powermenu --arg monitor="$monitor" >/dev/null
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
  eww update pm_selected=$(((($(selected) + $1) % n + n) % n))
}

run() { # ACTION
  # close first, so the menu isn't what the lock screen or resume shows
  close
  case $1 in
    lock) loginctl lock-session ;;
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
  echo "usage: powermenu [toggle|close|move N|activate|uptime|${actions[*]}]" >&2
  exit 2
}

case ${1:-toggle} in
  toggle) if is_open; then close; else open; fi ;;
  close) close ;;
  move)
    [[ ${2:-} =~ ^-?[0-9]+$ ]] || usage
    move "$2"
    ;;
  activate) run "${actions[$(selected)]}" ;;
  lock | suspend | hibernate | logout | reboot | poweroff) run "$1" ;;
  uptime) uptime_text ;;
  *) usage ;;
esac

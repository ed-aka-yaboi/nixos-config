# Idle inhibitor for the eww bar. While it's on, hypridle won't dim, lock or
# suspend (it honours systemd idle inhibitors). It switches itself off after
# a timeout picked with the slider: 1h to 24h in half-hour steps, remembered
# across reboots, 6h by default.
#
#   idle status    one line of JSON for the bar: {active, halves, timeout,
#                  remaining, short, icon, tooltip}
#   idle toggle    switch it on/off
#   idle set N     set the timeout to N half-hours (2-48); if it's on, the
#                  countdown restarts from now
#   idle hold      (internal) what the transient unit runs
#   idle wait      (internal) sleep until the deadline

unit=eww-idle-inhibit.service
config="${XDG_STATE_HOME:-$HOME/.local/state}/eww/idle-timeout" # half-hours
deadline_file="${XDG_RUNTIME_DIR:?}/eww-idle-deadline"         # unix time
default_halves=12

timeout_halves() {
  local n=$default_halves
  if [[ -s $config ]]; then
    n=$(<"$config")
  fi
  if ! [[ $n =~ ^[0-9]+$ ]] || ((n < 2 || n > 48)); then
    n=$default_halves
  fi
  echo "$n"
}

is_on() {
  systemctl --user --quiet is-active "$unit"
}

status() {
  local active=false left=0 deadline=0
  if is_on; then
    active=true
    if [[ -s $deadline_file ]]; then
      deadline=$(<"$deadline_file")
    fi
    left=$((deadline - $(date +%s)))
    ((left < 0)) && left=0
  fi
  jq -nc --argjson active "$active" --argjson left "$left" --argjson halves "$(timeout_halves)" '
    # seconds -> "5h 05m" / "45m" / "6h", rounding up to the minute
    def hm:
      (. / 60 | ceil) as $mins
      | ($mins / 60 | floor) as $h
      | ($mins % 60) as $m
      | if $h == 0 then "\($m)m"
        elif $m == 0 then "\($h)h"
        else "\($h)h \($m | tostring | if length < 2 then "0" + . else . end)m" end;
    # seconds -> "5:07" (hours:minutes), rounding up to the minute
    def clock:
      (. / 60 | ceil) as $mins
      | "\($mins / 60 | floor):\($mins % 60 | tostring | if length < 2 then "0" + . else . end)";
    ($halves * 1800) as $total
    | ($total | hm) as $timeout
    | {
        $active,
        $halves,
        $timeout,
        remaining: ($left | hm),
        short: ($left | clock),
        # a pie that empties as the time runs out; a dim cup when off
        icon: (if $active
               then ["󰪞", "󰪟", "󰪠", "󰪡", "󰪢", "󰪣", "󰪤", "󰪥"][[[($left / $total * 8 | ceil), 1] | max, 8] | min - 1]
               else "󰛊" end),
        tooltip: ((if $active
                   then "Idle inhibited: no dimming, locking or suspend\nTurns off in \($left | hm) · click to turn off now"
                   else "Idle inhibitor off\nClick to keep the screen awake for \($timeout)" end)
                  + "\nHover to change how long it stays on")
      }'
}

refresh() {
  eww update idle_inhibit="$(status)"
}

toggle() {
  if is_on; then
    systemctl --user stop "$unit"
  else
    echo $(($(date +%s) + $(timeout_halves) * 1800)) >"$deadline_file"
    # switched off a moment ago, the old unit can still exist ("Unit ...
    # already exists"): clear it and retry for up to 2s
    systemctl --user reset-failed "$unit" 2>/dev/null || true
    local try
    for try in 1 2 3 4 5 6 7 8 9 10; do
      if systemd-run --user --quiet --collect --unit="$unit" \
        --description="Idle inhibitor (eww bar)" \
        "$(realpath "$0")" hold 2>/dev/null; then
        break
      fi
      ((try < 10)) && sleep 0.2
    done
  fi
  refresh
}

set_timeout() {
  local n=${1%%.*}
  [[ $n =~ ^[0-9]+$ ]] || { echo "usage: idle set N" >&2; exit 2; }
  ((n < 2)) && n=2
  ((n > 48)) && n=48
  mkdir -p "${config%/*}"
  echo "$n" >"$config"
  if is_on; then
    echo $(($(date +%s) + n * 1800)) >"$deadline_file"
  fi
  refresh
}

# The slider can move the deadline while we wait, so re-read it every few
# seconds.
wait_for_deadline() {
  local deadline now
  while :; do
    deadline=0
    if [[ -s $deadline_file ]]; then
      deadline=$(<"$deadline_file")
    fi
    now=$(date +%s)
    ((now >= deadline)) && break
    sleep $((deadline - now < 5 ? deadline - now : 5))
  done
}

hold() {
  systemd-inhibit --what=idle --who="eww bar" --why="Idle inhibitor toggled from the bar" \
    "$(realpath "$0")" wait
  notify-send --app-name="Idle inhibitor" --icon=dialog-information \
    "Idle inhibitor off" "Its timeout ran out; the screen can dim, lock and suspend again."
}

case ${1:-status} in
  status) status ;;
  toggle) toggle ;;
  set) set_timeout "${2:-}" ;;
  hold) hold ;;
  wait) wait_for_deadline ;;
  *) echo "usage: idle status|toggle|set N" >&2; exit 2 ;;
esac

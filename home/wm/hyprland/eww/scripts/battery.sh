# Battery state for the eww bar (and battery-notify), as one line of JSON:
#   {available, capacity, status, state, icon, eta, tooltip}
# state is one of normal | low | critical | charging | plugged.

# BATTERY_DIR overrides the sysfs directory (used to test battery-notify).
bat=${BATTERY_DIR:-}
if [[ -z $bat ]]; then
  for b in /sys/class/power_supply/BAT*; do
    if [[ -r $b/capacity ]]; then
      bat=$b
      break
    fi
  done
fi

if [[ -z $bat ]]; then
  jq -nc '{available: false, capacity: 0, status: "", state: "", icon: "", eta: "", tooltip: ""}'
  exit 0
fi

read -r capacity <"$bat/capacity"
read -r status <"$bat/status"

# Energy in µWh / power in µW on most laptops; charge in µAh / current in µA on
# some. Either way now/rate is hours.
rate=0 now=0 full=0 watts=""
if [[ -r $bat/power_now && -r $bat/energy_now ]]; then
  read -r rate <"$bat/power_now"
  read -r now <"$bat/energy_now"
  read -r full <"$bat/energy_full"
  if ((rate > 0)); then
    watts=$(printf '%d.%d W' $((rate / 1000000)) $((rate / 100000 % 10)))
  fi
elif [[ -r $bat/current_now && -r $bat/charge_now ]]; then
  read -r rate <"$bat/current_now"
  read -r now <"$bat/charge_now"
  read -r full <"$bat/charge_full"
fi

hm() {
  if (($1 < 60)); then
    printf '%dm' "$1"
  else
    printf '%dh %02dm' $(($1 / 60)) $(($1 % 60))
  fi
}

eta=""
if ((rate > 0)); then
  case $status in
    Discharging) eta="$(hm $((now * 60 / rate))) remaining" ;;
    Charging) eta="$(hm $(((full - now) * 60 / rate))) until full" ;;
  esac
fi

discharging=(󰂎 󰁺 󰁻 󰁼 󰁽 󰁾 󰁿 󰂀 󰂁 󰂂 󰁹)
charging=(󰢟 󰢜 󰂆 󰂇 󰂈 󰢝 󰂉 󰢞 󰂊 󰂋 󰂅)
level=$((capacity / 10))
((level > 10)) && level=10

case $status in
  Charging)
    icon=${charging[level]}
    state=charging
    ;;
  Full | "Not charging")
    icon=󰚥
    state=plugged
    ;;
  *)
    icon=${discharging[level]}
    if ((capacity <= 10)); then
      state=critical
    elif ((capacity <= 20)); then
      state=low
    else
      state=normal
    fi
    ;;
esac

details=$eta
if [[ -n $watts ]]; then
  details="${details:+$details · }$watts"
fi

jq -nc \
  --argjson capacity "$capacity" \
  --arg status "$status" \
  --arg state "$state" \
  --arg icon "$icon" \
  --arg eta "$eta" \
  --arg details "$details" \
  '{available: true, $capacity, $status, $state, $icon, $eta,
    tooltip: ("Battery \($capacity)% · \($status)" + (if $details != "" then "\n\($details)" else "" end))}'

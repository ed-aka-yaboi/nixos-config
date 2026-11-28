# Low battery notifications: once each time the battery, while discharging,
# drops to 10%, 5%, 4%, 3%, 2% and 1%. Plugging in re-arms them.

thresholds=(10 5 4 3 2 1)
interval=${BATTERY_NOTIFY_INTERVAL:-20} # seconds

info=$(battery)
if [[ $(jq -r .available <<<"$info") != true ]]; then
  echo "battery-notify: no battery found, nothing to do" >&2
  exit 0
fi

notified=101 # lowest threshold already notified during this discharge
while :; do
  info=$(battery)
  {
    read -r capacity
    read -r status
    read -r eta
  } < <(jq -r '.capacity, .status, .eta' <<<"$info")

  case $status in
    Charging | Full | "Not charging")
      # plugged in: re-arm. ("Unknown" shows up transiently on ThinkPads and
      # must not re-arm, or the same warning would repeat.)
      notified=101
      ;;
    Discharging)
      hit=0
      for t in "${thresholds[@]}"; do
        if ((capacity <= t)); then
          hit=$t
        fi
      done
      if ((hit > 0 && hit < notified)); then
        notified=$hit
        urgency=normal
        ((hit <= 5)) && urgency=critical
        notify-send \
          --app-name=Battery \
          --urgency="$urgency" \
          --icon=battery-caution \
          --hint=string:x-dunst-stack-tag:battery-low \
          --hint="int:value:$capacity" \
          "Battery at ${capacity}%" \
          "${eta:+$eta. }Plug in the charger."
      fi
      ;;
  esac
  sleep "$interval"
done

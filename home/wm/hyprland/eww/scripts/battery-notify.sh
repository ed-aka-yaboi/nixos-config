# Low battery notification: once per discharge, when the battery drops to
# BATTERY_LOW_AT percent. Plugging in re-arms it. The machine hibernates at
# BATTERY_HIBERNATE_AT percent; UPower does that, this only says so.

low=${BATTERY_LOW_AT:-10}
hibernate=${BATTERY_HIBERNATE_AT:-5}
interval=${BATTERY_NOTIFY_INTERVAL:-20} # seconds

info=$(battery)
if [[ $(jq -r .available <<<"$info") != true ]]; then
  echo "battery-notify: no battery found, nothing to do" >&2
  exit 0
fi

notified=false # already warned during this discharge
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
      # must not re-arm, or the warning would repeat.)
      notified=false
      ;;
    Discharging)
      if ((capacity <= low)) && [[ $notified == false ]]; then
        notified=true
        notify-send \
          --app-name=Battery \
          --urgency=critical \
          --icon=battery-caution \
          --hint=string:x-dunst-stack-tag:battery-low \
          --hint="int:value:$capacity" \
          "Battery at ${capacity}%" \
          "${eta:+$eta. }Plug in the charger; it hibernates at ${hibernate}%."
      fi
      ;;
  esac
  sleep "$interval"
done

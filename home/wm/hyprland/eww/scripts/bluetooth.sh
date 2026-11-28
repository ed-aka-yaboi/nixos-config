# Bluetooth for the eww bar.
#
#   bluetooth status    one line of JSON: {available, state, icon, text, tooltip}
#                       state is one of off | on | connected
#   bluetooth toggle    power the adapter on/off, then refresh the bar

status() {
  local show
  show=$(bluetoothctl show 2>/dev/null || true)
  if [[ $show != *Controller* ]]; then
    jq -nc '{available: false, state: "", icon: "", text: "", tooltip: ""}'
    return
  fi
  if [[ $show != *"Powered: yes"* ]]; then
    jq -nc '{available: true, state: "off", icon: "󰂲", text: "",
             tooltip: "Bluetooth off\nRight-click to turn on"}'
    return
  fi

  local names=() lines=() mac name battery
  while read -r _ mac name; do
    [[ -n $mac ]] || continue
    battery=$(bluetoothctl info "$mac" | sed -n 's/.*Battery Percentage:.*(\([0-9]*\)).*/\1/p' || true)
    names+=("$name")
    lines+=("$name${battery:+ · $battery%}")
  done < <(bluetoothctl devices Connected)

  if ((${#names[@]} == 0)); then
    jq -nc '{available: true, state: "on", icon: "󰂯", text: "",
             tooltip: "Bluetooth on · nothing connected\nRight-click to turn off"}'
    return
  fi

  local text=${names[0]}
  ((${#names[@]} > 1)) && text+=" +$((${#names[@]} - 1))"
  printf '%s\n' "${lines[@]}" | jq -Rsc --arg text "$text" '
    {available: true, state: "connected", icon: "󰂱", $text,
     tooltip: ("Connected:\n" + (rtrimstr("\n") | split("\n") | map("  " + .) | join("\n")))}'
}

toggle() {
  local ok=true
  if [[ $(bluetoothctl show 2>/dev/null || true) == *"Powered: yes"* ]]; then
    bluetoothctl power off >/dev/null 2>&1 || ok=false
  else
    # a soft rfkill block makes "power on" fail with org.bluez.Error.Blocked
    rfkill unblock bluetooth 2>/dev/null || true
    bluetoothctl power on >/dev/null 2>&1 || ok=false
  fi
  eww update bluetooth="$(status)"
  [[ $ok == true ]]
}

case ${1:-status} in
  status) status ;;
  toggle) toggle ;;
  *) echo "usage: bluetooth status|toggle" >&2; exit 2 ;;
esac

# Bluetooth for the eww bar.
#
#   bluetooth status    one line of JSON: {available, state, icon, text}
#                       state is one of off | on | connected
#   bluetooth toggle    power the adapter on/off, then refresh the bar

status() {
  local show
  show=$(bluetoothctl show 2>/dev/null || true)
  if [[ $show != *Controller* ]]; then
    jq -nc '{available: false, state: "", icon: "", text: ""}'
    return
  fi
  if [[ $show != *"Powered: yes"* ]]; then
    jq -nc '{available: true, state: "off", icon: "󰂲", text: ""}'
    return
  fi

  local names=() mac name
  while read -r _ mac name; do
    [[ -n $mac ]] || continue
    names+=("$name")
  done < <(bluetoothctl devices Connected)

  if ((${#names[@]} == 0)); then
    jq -nc '{available: true, state: "on", icon: "󰂯", text: ""}'
    return
  fi

  local text=${names[0]}
  ((${#names[@]} > 1)) && text+=" +$((${#names[@]} - 1))"
  jq -nc --arg text "$text" '{available: true, state: "connected", icon: "󰂱", $text}'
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

# Network state for the eww bar, as one line of JSON:
#   {state, icon, text, tooltip}
# state is one of wifi | ethernet | connecting | disconnected | off.
# Wired wins over wifi when both are up.

dev="" type="" connecting=""
while IFS=: read -r d t s; do
  case $s in
    connected*) # also "connected (externally)" / "(site only)"
      if [[ $t == ethernet ]]; then
        dev=$d type=$t
        break
      elif [[ $t == wifi && -z $dev ]]; then
        dev=$d type=$t
      fi
      ;;
    connecting*) connecting=$d ;;
  esac
done < <(nmcli -t -f DEVICE,TYPE,STATE device status)

out() {
  jq -nc --arg state "$1" --arg icon "$2" --arg text "$3" --arg tooltip "$4" \
    '{$state, $icon, $text, $tooltip}'
}

if [[ -z $dev ]]; then
  if [[ -n $connecting ]]; then
    out connecting 󱛇 "" "Connecting ($connecting)…"
  elif [[ $(nmcli radio wifi) == disabled ]]; then
    out off 󰖪 "" "Wi-Fi off"
  else
    out disconnected 󰤮 "" "Disconnected"
  fi
  exit 0
fi

ip=$(nmcli -g IP4.ADDRESS device show "$dev" | head -n1)
ip=${ip%% |*}

if [[ $type == ethernet ]]; then
  out ethernet 󰈀 "" "Wired · $dev${ip:+ · $ip}"
  exit 0
fi

# "*:72:My SSID" for the access point in use; colons in the SSID are escaped
line=$(nmcli -t -f IN-USE,SIGNAL,SSID device wifi list ifname "$dev" --rescan no | grep -m1 '^\*' || true)
line=${line#*:}
signal=${line%%:*}
ssid=${line#*:}
# terse output escapes ":" and "\" with a backslash; undo it
plain=""
while [[ $ssid == *\\* ]]; do
  plain+=${ssid%%\\*}
  ssid=${ssid#*\\}
  plain+=${ssid:0:1}
  ssid=${ssid:1}
done
ssid=$plain$ssid
[[ $signal =~ ^[0-9]+$ ]] || signal=0

icons=(󰤯 󰤟 󰤢 󰤥 󰤨)
i=$((signal / 20))
((i > 4)) && i=4

out wifi "${icons[i]}" "$ssid" "$ssid · $signal%"$'\n'"$dev${ip:+ · $ip}"

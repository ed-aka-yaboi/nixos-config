# Network state for the eww bar:
#   network listen   print it as one line of JSON, then a new line on every
#                    change
#   network status   print it once
# {state, icon, text, tooltip}; state is one of wifi | ethernet | connecting |
# disconnected | off. Wired wins over wifi when both are up.
#
# `listen` asks NetworkManager again when `nmcli monitor` says something
# happened, and every 30s for the signal strength, which it doesn't report.

out() {
  jq -nc --arg state "$1" --arg icon "$2" --arg text "$3" --arg tooltip "$4" \
    '{$state, $icon, $text, $tooltip}'
}

state() {
  local dev type connecting d t s ip line signal ssid plain i
  local -a icons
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

  if [[ -z $dev ]]; then
    if [[ -n $connecting ]]; then
      out connecting 󱛇 "" "Connecting ($connecting)…"
    elif [[ $(nmcli radio wifi) == disabled ]]; then
      out off 󰖪 "" "Wi-Fi off"
    else
      out disconnected 󰤮 "" "Disconnected"
    fi
    return
  fi

  ip=$(nmcli -g IP4.ADDRESS device show "$dev" | head -n1)
  ip=${ip%% |*}

  if [[ $type == ethernet ]]; then
    out ethernet 󰈀 "" "Wired · $dev${ip:+ · $ip}"
    return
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
}

listen() {
  local last="" cur rc
  emit() {
    # a failed query (NetworkManager restarting) skips one update; it must
    # not end the listener: eww never restarts a deflisten
    cur=$(state) || return 0
    if [[ $cur != "$last" ]]; then
      printf '%s\n' "$cur"
      last=$cur
    fi
  }
  emit
  while :; do
    while :; do
      if IFS= read -r -t 30 _; then
        # changes come in bursts: answer the whole burst once
        while IFS= read -r -t 0.3 _; do :; done
      else
        rc=$?
        ((rc > 128)) || break # nmcli ended: start it again
      fi
      emit
    done < <(nmcli monitor 2>/dev/null)
    sleep 2
    emit
  done
}

case ${1:-listen} in
  listen) listen ;;
  status) state ;;
  *) echo "usage: network listen|status" >&2; exit 2 ;;
esac

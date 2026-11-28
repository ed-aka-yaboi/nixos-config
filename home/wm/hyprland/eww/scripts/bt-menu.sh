# Bluetooth dropdown for the eww bar.
#
#   bt-menu list          menu JSON: {available, powered, scanning, paired: [...], found: [...]}
#   bt-menu watch         the same, printed again whenever it changes
#   bt-menu click MAC     connect a paired device, or disconnect it if connected
#   bt-menu pair MAC      pair, trust and connect a newly found device
#   bt-menu forget MAC    unpair a device
#   bt-menu scan          look for new devices for 30s (pairing works during it)
#   bt-menu power         turn the adapter on/off
#
# Talks to bluez through bluetoothctl directly. Connecting retries a few times,
# since the first attempt after power-on or a range change often fails with
# page timeouts / "connection busy".

state="${XDG_RUNTIME_DIR:?}/eww-bt"
mkdir -p "$state"

set_status() { # KIND TEXT, KIND is busy | ok | error ("" "" clears it)
  eww update bt_status="$(jq -nc --arg kind "$1" --arg text "$2" '{$kind, $text}')"
}

refresh() {
  eww update bt_list="$(list)" bluetooth="$(bluetooth status)"
}

list() {
  local show powered=false scanning=false mac
  show=$(bluetoothctl show 2>/dev/null || true)
  if [[ $show != *Controller* ]]; then
    jq -nc '{available: false, powered: false, scanning: false, paired: [], connected: [], others: [], found: []}'
    return
  fi
  if [[ $show == *"Powered: yes"* ]]; then powered=true; fi
  if [[ $show == *"Discovering: yes"* ]]; then scanning=true; fi

  # remember what this scan found, so the rows don't vanish the moment
  # discovery stops (bluez keeps them ~30s more)
  if [[ $scanning == true ]]; then
    bluetoothctl devices 2>/dev/null | awk '{ print $2 }' >>"$state/found" || true
  fi

  while read -r _ mac _; do
    bluetoothctl info "$mac" 2>/dev/null || true
  done < <(bluetoothctl devices 2>/dev/null || true) |
    jq -Rsc --argjson powered "$powered" --argjson scanning "$scanning" \
      --arg found "$(sort -u "$state/found" 2>/dev/null || true)" '
      def icon:
        if . == null then "󰂯"
        elif test("headset") then "󰋎"
        elif test("headphone") then "󰋋"
        elif test("audio") then "󰓃"
        elif test("keyboard") then "󰌌"
        elif test("mouse") then "󰍽"
        elif test("gaming") then "󰊗"
        elif test("phone") then "󰄜"
        elif test("computer") then "󰌢"
        else "󰂯" end;

      # "Device AA:BB:..." starts a device; "\tKey: value" lines follow
      reduce (split("\n")[]) as $line ([];
        if ($line | test("^Device ")) then
          . + [{mac: ($line | split(" ")[1])}]
        elif length > 0 and ($line | test("^\\s+[^:]+: ")) then
          ($line | capture("^\\s+(?<k>[^:]+): (?<v>.*)$")) as $kv
          | if .[-1] | has($kv.k) then . else .[-1][$kv.k] = $kv.v end
        else . end)
      | map({
          mac,
          name: (.Alias // .Name // .mac),
          icon: (.Icon | icon),
          paired: (.Paired == "yes"),
          connected: (.Connected == "yes"),
          battery: (."Battery Percentage" // "" | capture("\\((?<n>[0-9]+)\\)").n // null),
          seen: (.mac as $m | $found | split("\n") | index([$m]) != null)
        })
      | map(. + {
          tag: (if .connected then "connected" + (if .battery then " · \(.battery)%" else "" end)
                elif .paired then (if .battery then "\(.battery)%" else "" end)
                else "pair" end),
          tooltip: (.mac + "\n" + (if .connected then "Click to disconnect"
                    elif .paired then "Click to connect" else "Click to pair" end)
                    + (if .paired then " · right-click to forget" else "" end))
        })
      | (map(select(.paired)) | sort_by([(if .connected then 0 else 1 end), (.name | ascii_downcase)])) as $paired
      | {
          available: true,
          $powered,
          $scanning,
          paired: $paired,
          connected: ($paired | map(select(.connected))),
          others: ($paired | map(select(.connected | not))),
          # devices the last scan saw, and only ones with a real name; sorted by
          # name, not signal, so rows do not jump around under the pointer
          found: (map(select((.paired | not) and .seen and .name != (.mac | gsub(":"; "-"))))
                  | sort_by(.name | ascii_downcase))
        }'
}

# bluez error -> something a human can act on
friendly() {
  case $1 in
    "") ;;
    *page-timeout* | *NotAvailable* | *"not available"*) echo "not responding (is it on and nearby?)" ;;
    *abort-by-local* | *create-socket* | *ConnectionAttemptFailed*) echo "the connection dropped, try again" ;;
    *InProgress*) echo "already connecting" ;;
    *Blocked*) echo "Bluetooth is blocked (rfkill)" ;;
    *AuthenticationFailed* | *AuthenticationRejected*) echo "authentication failed (forget it and pair again)" ;;
    *AuthenticationCanceled* | *AuthenticationTimeout*) echo "the device didn't accept pairing (is it in pairing mode?)" ;;
    *) local e=${1#*: }; echo "${e#org.bluez.Error.}" ;;
  esac
}

# Print the menu JSON, then again only when it changes. (eww rebuilds the
# rows on every update, even an identical one, so don't poll from eww.)
watch() { # INTERVAL
  local last="" cur
  while :; do
    # a failed query skips one round; it must not end the listener
    if ! cur=$(list); then
      sleep "$1"
      continue
    fi
    if [[ $cur != "$last" ]]; then
      printf '%s\n' "$cur"
      last=$cur
    fi
    sleep "$1"
  done
}

check_mac() {
  [[ ${1:-} =~ ^([0-9A-F]{2}:){5}[0-9A-F]{2}$ ]] || {
    echo "bt-menu: bad MAC address" >&2
    exit 2
  }
}

name_of() {
  local info
  info=$(bluetoothctl info "$1" 2>/dev/null || true)
  sed -n 's/^\s*Alias: //p' <<<"$info" | head -n1
}

powered() {
  [[ $(bluetoothctl show 2>/dev/null || true) == *"Powered: yes"* ]]
}

ensure_powered() {
  powered && return 0
  rfkill unblock bluetooth 2>/dev/null || true
  bluetoothctl power on >/dev/null 2>&1 || true
  sleep 1
  powered
}

is_connected() {
  [[ $(bluetoothctl info "$1" 2>/dev/null || true) == *"Connected: yes"* ]]
}

connect_device() { # MAC NAME
  local mac=$1 name=$2 attempt out=""
  if ! ensure_powered; then
    set_status error "Couldn't turn Bluetooth on"
    return
  fi
  for attempt in 1 2 3; do
    if ((attempt == 1)); then
      set_status busy "Connecting to $name…"
    else
      set_status busy "Connecting to $name… (try $attempt of 3)"
    fi
    out=$(bluetoothctl --timeout 15 connect "$mac" 2>&1 || true)
    if [[ $out == *"Connection successful"* ]] || is_connected "$mac"; then
      set_status ok "Connected to $name"
      refresh
      return
    fi
    sleep 2
  done
  out=$(friendly "$(grep -m1 -iE 'fail|error' <<<"$out" || true)")
  set_status error "Couldn't connect to $name${out:+: $out}"
  refresh
}

click() { # MAC
  local mac=$1 name
  name=$(name_of "$mac")
  if is_connected "$mac"; then
    set_status busy "Disconnecting $name…"
    bluetoothctl --timeout 10 disconnect "$mac" >/dev/null 2>&1 || true
    set_status "" ""
    refresh
  else
    connect_device "$mac" "$name"
  fi
}

pair() { # MAC
  local mac=$1 name out
  name=$(name_of "$mac")
  if ! ensure_powered; then
    set_status error "Couldn't turn Bluetooth on"
    return
  fi
  set_status busy "Pairing with $name…"
  # discovery running alongside pairing makes some devices drop the request
  stop_scan
  # NoInputNoOutput = "just works" pairing: no PIN prompt we couldn't answer
  out=$(bluetoothctl --agent NoInputNoOutput --timeout 30 pair "$mac" 2>&1 || true)
  if [[ $(bluetoothctl info "$mac" 2>/dev/null || true) != *"Paired: yes"* ]]; then
    out=$(friendly "$(grep -m1 -iE 'fail|error' <<<"$out" || true)")
    set_status error "Pairing with $name failed${out:+: $out}"
    refresh
    return
  fi
  bluetoothctl trust "$mac" >/dev/null 2>&1 || true
  connect_device "$mac" "$name"
}

forget() { # MAC
  local mac=$1 name
  name=$(name_of "$mac")
  if bluetoothctl remove "$mac" >/dev/null 2>&1; then
    set_status ok "Forgot $name"
  else
    set_status error "Couldn't forget $name"
  fi
  refresh
}

# Discovery is tied to the bluetoothctl process that started it, so the scan
# keeps its pid; pairing kills it rather than running "scan off".
stop_scan() {
  if [[ -s $state/scan.pid ]]; then
    kill "$(<"$state/scan.pid")" 2>/dev/null || true
    rm -f "$state/scan.pid"
    sleep 0.5
  fi
}

scan() {
  if ! ensure_powered; then
    set_status error "Couldn't turn Bluetooth on"
    return
  fi
  stop_scan
  : >"$state/found"
  set_status busy "Looking for devices… put yours in pairing mode"
  bluetoothctl --timeout 30 scan on >/dev/null 2>&1 &
  echo $! >"$state/scan.pid"
  wait $! || true
  rm -f "$state/scan.pid"
  # only clear the message if it is still ours (pairing may have replaced it)
  if [[ $(eww get bt_status 2>/dev/null || true) == *"Looking for devices"* ]]; then
    set_status "" ""
  fi
  refresh
}

# Actions that take a while run in the background (eww kills commands after
# 200ms), one at a time; a click while one is running says so.
background() {
  (
    exec 9>"$state/lock"
    if ! flock -n 9; then
      set_status busy "Still busy with the last request, try again in a moment"
      exit 0
    fi
    "$@"
  ) &
}

case ${1:-} in
  list) list ;;
  watch) watch 2 ;;
  click) check_mac "${2:-}" && background click "$2" ;;
  pair) check_mac "${2:-}" && background pair "$2" ;;
  forget) check_mac "${2:-}" && background forget "$2" ;;
  scan) scan & ;;
  power)
    bluetooth toggle || set_status error "Couldn't switch Bluetooth (blocked by rfkill?)"
    refresh
    ;;
  *) echo "usage: bt-menu list|watch|click MAC|pair MAC|forget MAC|scan|power" >&2; exit 2 ;;
esac

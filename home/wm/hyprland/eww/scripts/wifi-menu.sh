# Wi-Fi dropdown for the eww bar.
#
#   wifi-menu list             menu JSON: {device, enabled, networks: [...]}
#   wifi-menu watch            the same, printed again whenever it changes
#   wifi-menu scan [auto]      rescan in the background, then refresh the menu
#                              (auto: skip if the last scan was under 30s ago)
#   wifi-menu select ID        a network was clicked (ID = base64 of its SSID)
#   wifi-menu remember FIELD   store the form's identity|password|domain (stdin)
#   wifi-menu eap-next         cycle the 802.1X method offered by the form
#   wifi-menu connect [FIELD]  connect with what's in the form; with FIELD
#                              (identity|password|domain), store that from stdin
#                              first (Enter in an input field, avoids a race
#                              with the last keystroke's `remember`)
#   wifi-menu cancel           hide the form
#   wifi-menu disconnect       disconnect Wi-Fi (and don't auto-reconnect)
#   wifi-menu forget ID        delete the saved connection for ID
#   wifi-menu radio            turn Wi-Fi on/off
#
# Secrets: eww pastes input values into a `/bin/sh -c` command unquoted, so
# the yuck wraps them in a quoted heredoc (any character is safe). They are
# still part of that short-lived sh's command line, which eww can't avoid;
# from there on they only travel through files under $XDG_RUNTIME_DIR (tmpfs,
# mode 700, removed once connected or when the menu closes) and nmcli's
# passwd-file, never through nmcli's arguments. NetworkManager then saves
# them with the connection.

state="${XDG_RUNTIME_DIR:?}/eww-wifi"
mkdir -p "$state"
chmod 700 "$state"

# 802.1X methods the form cycles through
eap_names=(peap ttls ttls)
eap_phase2=(mschapv2 pap mschapv2)
eap_labels=("PEAP · MSCHAPv2" "TTLS · PAP" "TTLS · MSCHAPv2")

empty_form='{"id":"","ssid":"","kind":"","uuid":"","identity":"","domain":""}'

wifi_device() {
  nmcli -t -f DEVICE,TYPE device status | awk -F: '$2 == "wifi" && !d { d = $1 } END { print d }'
}

set_status() { # KIND TEXT, KIND is busy | ok | error ("" "" clears it)
  eww update wifi_status="$(jq -nc --arg kind "$1" --arg text "$2" '{$kind, $text}')"
}

# First line of an nmcli error, minus the boilerplate
nm_error() {
  local line
  line=$(head -n1 <<<"$1")
  line=${line#Error: }
  line=${line#Connection activation failed: }
  printf '%s' "$line"
}

# {"SSID": "uuid", ...} for every saved Wi-Fi connection, in two nmcli calls
known_networks() {
  local args=() uuid type
  while IFS=: read -r uuid type; do
    if [[ $type == 802-11-wireless ]]; then
      args+=(uuid "$uuid")
    fi
  done < <(nmcli -t -f UUID,TYPE connection show)
  if ((${#args[@]} == 0)); then
    echo '{}'
    return
  fi
  nmcli -t -f connection.uuid,802-11-wireless.ssid connection show "${args[@]}" | jq -Rsc '
    [ split("\n\n")[]
      | [ split("\n")[] | capture("^(?<key>[^:]+):(?<value>.*)$") ] | from_entries
      | select(.["802-11-wireless.ssid"] != null)
      # multi-line output is not escaped (only tabular -t output is), so the
      # value after the first ":" is the SSID verbatim
      | {key: .["802-11-wireless.ssid"], value: .["connection.uuid"]} ]
    | from_entries'
}

list() {
  local dev enabled=false
  dev=$(wifi_device)
  if [[ -z $dev ]]; then
    jq -nc '{device: false, enabled: false, networks: [], connected: false,
      current: {id: "", ssid: "", icon: "󰤮", tag: "", lock: "", tooltip: ""}, others: [], saved: []}'
    return
  fi
  if [[ $(nmcli radio wifi) == enabled ]]; then
    enabled=true
  fi
  nmcli -t -f IN-USE,SIGNAL,SECURITY,SSID device wifi list ifname "$dev" --rescan no |
    jq -Rsc --argjson enabled "$enabled" --argjson known "$(known_networks)" '
      # signal quantised to 5 levels: the raw % jitters every scan, and any
      # change makes eww rebuild every row (eating clicks, moving rows)
      def level: [(. / 20 | floor), 4] | min;
      def kind:
        if test("802\\.1X") then "eap"
        elif test("WEP") then "wep"
        elif test("WPA1|WPA2") then "psk"
        elif test("WPA3") then "sae"
        else "open" end;

      # one entry per SSID (strongest access point), hidden networks dropped
      [ split("\n")[]
        | capture("^(?<inuse>[^:]*):(?<signal>[0-9]*):(?<security>[^:]*):(?<ssid>.*)$")
        | .ssid |= gsub("\\\\(?<c>.)"; .c)
        | select(.ssid != "") ]
      | group_by(.ssid)
      | map({
          ssid: .[0].ssid,
          signal: (map(.signal | tonumber? // 0) | max),
          security: .[0].security,
          active: any(.[]; .inuse == "*")
        })
      | map(
          (.security | kind) as $kind
          | ($known[.ssid] // "") as $uuid
          | (.signal | level) as $level
          | del(.signal)
          | . + {
              id: (.ssid | @base64),
              kind: $kind,
              uuid: $uuid,
              known: ($uuid != ""),
              level: $level,
              icon: (["󰤯", "󰤟", "󰤢", "󰤥", "󰤨"][$level]),
              lock: (if $kind == "eap" then "󰦑" elif $kind == "open" then "" else "󰌾" end),
              tag: (if .active then "connected" elif $uuid != "" then "saved"
                    elif $kind == "eap" then "802.1x" else "" end),
              tooltip: ("Signal \(["very weak", "weak", "fair", "good", "excellent"][$level]) · \(if .security == "" then "open" else .security end)\n"
                + (if .active then "Connected · right-click to forget"
                   elif $uuid != "" then "Saved · click to connect, right-click to forget"
                   else "Click to connect" end))
            })
      | sort_by([(if .active then 0 else 1 end), (if .known then 0 else 1 end), -.level, (.ssid | ascii_downcase)])
      | (map(.ssid)) as $in_range
      | {
          device: true,
          $enabled,
          networks: .,
          connected: any(.[]; .active),
          current: (map(select(.active)) | first
                    // {id: "", ssid: "", icon: "󰤮", tag: "", lock: "", tooltip: ""}),
          others: map(select(.active | not)),
          # saved connections that are not in range (or hidden): still
          # connectable (hidden ones) and forgettable from here
          saved: ($known | to_entries
                  | map(select(.key as $s | $in_range | index([$s]) == null))
                  | map({
                      id: (.key | @base64), ssid: .key, uuid: .value, kind: "saved",
                      known: true, active: false, level: 0, icon: "󰤮", lock: "",
                      tag: "",
                      tooltip: "Saved, not in range\nclick to try anyway (hidden networks) · right-click to forget"
                    })
                  | sort_by(.ssid | ascii_downcase))
        }'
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

refresh() {
  eww update wifi_list="$(list)"
}

# ID -> that network's entry from a fresh list: in range, or saved (nothing
# if it's neither)
network() {
  local ssid
  [[ $1 =~ ^[A-Za-z0-9+/=]+$ ]] || return 0
  ssid=$(base64 -d <<<"$1" 2>/dev/null) || return 0
  list | jq -c --arg ssid "$ssid" 'first((.networks[], .saved[]) | select(.ssid == $ssid)) // empty'
}

# Point the method chip (and domain) at what a saved 802.1X connection uses.
select_saved_eap() { # UUID
  local eap phase2 i
  eap=$(nmcli -g 802-1x.eap connection show uuid "$1" 2>/dev/null || true)
  phase2=$(nmcli -g 802-1x.phase2-auth connection show uuid "$1" 2>/dev/null || true)
  nmcli -g 802-1x.domain-suffix-match connection show uuid "$1" 2>/dev/null >"$state/domain" || true
  for i in "${!eap_names[@]}"; do
    if [[ ${eap_names[i]} == "${eap%%,*}" && ${eap_phase2[i]} == "$phase2" ]]; then
      echo "$i" >"$state/eap"
      return
    fi
  done
}

eap_index() {
  local i=0
  if [[ -s $state/eap ]]; then
    i=$(<"$state/eap")
  fi
  [[ $i =~ ^[0-2]$ ]] || i=0
  echo "$i"
}

clear_form() {
  rm -f "$state/form.json" "$state/identity" "$state/password" "$state/domain"
  eww update wifi_form="$empty_form"
}

show_form() { # NETWORK_JSON IDENTITY [DOMAIN]
  local form
  form=$(jq -c --arg identity "$2" --arg domain "${3:-}" '{id, ssid, kind, uuid, $identity, $domain}' <<<"$1")
  (
    umask 077
    printf '%s' "$form" >"$state/form.json"
    printf '%s' "$2" >"$state/identity"
    printf '%s' "${3:-}" >"$state/domain"
  )
  rm -f "$state/password"
  eww update wifi_form="$form" wifi_eap="${eap_labels[$(eap_index)]}"
}

# Is the form open, and for another network than SSID?
form_for_other() { # SSID
  [[ -s $state/form.json && $(jq -r .ssid "$state/form.json") != "$1" ]]
}

connected() { # SSID
  if ! form_for_other "$1"; then clear_form; fi
  set_status ok "Connected to $1"
  refresh
}

# The slow parts run in the background (eww kills commands after 200ms) and
# one at a time.
locked() {
  exec 9>"$state/lock"
  if ! flock -n 9; then
    set_status busy "Still busy with the last request, try again in a moment"
    return 0
  fi
  "$@"
}

activate_saved() { # NETWORK_JSON
  local net=$1 ssid uuid kind out identity="" domain=""
  ssid=$(jq -r .ssid <<<"$net")
  uuid=$(jq -r .uuid <<<"$net")
  kind=$(jq -r .kind <<<"$net")
  if out=$(nmcli --wait 45 connection up uuid "$uuid" 2>&1); then
    connected "$ssid"
  elif grep -qi secret <<<"$out" && ! form_for_other "$ssid"; then
    if [[ $kind == eap ]]; then
      identity=$(nmcli -g 802-1x.identity connection show uuid "$uuid" 2>/dev/null || true)
      select_saved_eap "$uuid"
      if [[ -f $state/domain ]]; then domain=$(<"$state/domain"); fi
    fi
    show_form "$net" "$identity" "$domain"
    set_status error "$ssid needs a password"
  else
    set_status error "Couldn't connect to $ssid: $(nm_error "$out")"
  fi
}

activate_open() { # SSID
  local out
  if out=$(nmcli --wait 45 device wifi connect "$1" ifname "$(wifi_device)" 2>&1); then
    connected "$1"
  else
    set_status error "Couldn't connect to $1: $(nm_error "$out")"
  fi
}

activate_form() {
  local ssid kind uuid identity="" password="" domain="" key out created=false i
  ssid=$(jq -r .ssid "$state/form.json")
  kind=$(jq -r .kind "$state/form.json")
  uuid=$(jq -r .uuid "$state/form.json")
  if [[ -f $state/identity ]]; then identity=$(<"$state/identity"); fi
  if [[ -f $state/password ]]; then password=$(<"$state/password"); fi
  if [[ -f $state/domain ]]; then domain=$(<"$state/domain"); fi

  # Server check for 802.1X: with a domain, the network's certificate must be
  # issued for it by a CA the system trusts. Without one NetworkManager (like
  # its own tools by default) doesn't check, so a look-alike access point
  # could collect the password.
  local -a server_check=()
  if [[ -n $domain ]]; then
    server_check=(802-1x.domain-suffix-match "$domain" 802-1x.system-ca-certs yes)
  fi

  if [[ $kind == eap ]]; then
    key=802-1x.password
  else
    key=802-11-wireless-security.psk
  fi

  if [[ -z $uuid ]]; then
    local -a security
    case $kind in
      psk) security=(wifi-sec.key-mgmt wpa-psk) ;;
      sae) security=(wifi-sec.key-mgmt sae) ;;
      eap)
        i=$(eap_index)
        security=(wifi-sec.key-mgmt wpa-eap
          802-1x.eap "${eap_names[i]}" 802-1x.phase2-auth "${eap_phase2[i]}"
          802-1x.identity "$identity" "${server_check[@]}")
        ;;
    esac
    if ! out=$(nmcli connection add type wifi ifname "$(wifi_device)" \
      con-name "$ssid" ssid "$ssid" "${security[@]}" 2>&1); then
      set_status error "Couldn't set up $ssid: $(nm_error "$out")"
      return
    fi
    uuid=$(grep -oE '[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}' <<<"$out" | head -n1 || true)
    created=true
  elif [[ $kind == eap ]]; then
    i=$(eap_index)
    # the saved domain was in the form, and has been cleared
    if [[ -z $domain && $(jq -r .domain "$state/form.json") != "" ]]; then
      server_check=(802-1x.domain-suffix-match "" 802-1x.system-ca-certs no)
    fi
    nmcli connection modify uuid "$uuid" 802-1x.identity "$identity" \
      802-1x.eap "${eap_names[i]}" 802-1x.phase2-auth "${eap_phase2[i]}" \
      "${server_check[@]}" >/dev/null 2>&1 || true
  fi

  # nmcli reads backslash escapes in this file, and trims spaces
  password=${password//\\/\\\\}
  if [[ $password == " "* ]]; then password="\\040${password:1}"; fi
  if [[ $password == *" " ]]; then password="${password%" "}\\040"; fi
  if out=$(nmcli --wait 60 connection up uuid "$uuid" passwd-file /dev/fd/3 \
    3< <(printf '%s:%s\n' "$key" "$password") 2>&1); then
    connected "$ssid"
  else
    # don't leave a half-configured connection with wrong credentials behind
    if [[ $created == true ]]; then
      nmcli connection delete uuid "$uuid" >/dev/null 2>&1 || true
    fi
    set_status error "Couldn't connect to $ssid: $(nm_error "$out")"
  fi
}

select_network() { # ID
  local net ssid
  net=$(network "$1")
  if [[ -z $net ]]; then
    set_status error "That network is out of range"
    return
  fi
  ssid=$(jq -r .ssid <<<"$net")
  if [[ $(jq -r .active <<<"$net") == true ]]; then
    set_status ok "Connected to $ssid"
    return
  fi
  clear_form
  if [[ $(jq -r .known <<<"$net") == true ]]; then
    set_status busy "Connecting to $ssid…"
    locked activate_saved "$net" &
    return
  fi
  case $(jq -r .kind <<<"$net") in
    open)
      set_status busy "Connecting to $ssid…"
      locked activate_open "$ssid" &
      ;;
    wep)
      set_status error "WEP isn't supported here; right-click the Wi-Fi icon for nmtui"
      ;;
    *)
      show_form "$net" ""
      set_status "" ""
      ;;
  esac
}

connect() { # [FIELD], value on stdin
  local ssid kind
  if [[ -n ${1:-} ]]; then
    remember "$1"
  fi
  [[ -s $state/form.json ]] || return 0
  ssid=$(jq -r .ssid "$state/form.json")
  kind=$(jq -r .kind "$state/form.json")
  if [[ $kind == eap && ! -s $state/identity ]]; then
    set_status error "Enter your username"
    return
  fi
  if [[ ! -s $state/password ]]; then
    set_status error "Enter the password"
    return
  fi
  set_status busy "Connecting to $ssid…"
  locked activate_form &
}

remember() { # FIELD, value on stdin
  local value=""
  IFS= read -r value || true
  case $1 in
    identity | password | domain) (umask 077 && printf '%s' "$value" >"$state/$1") ;;
    *) echo "usage: wifi-menu remember identity|password|domain" >&2; exit 2 ;;
  esac
}

forget() { # ID
  local net ssid uuid
  net=$(network "$1")
  [[ -n $net ]] || return 0
  ssid=$(jq -r .ssid <<<"$net")
  uuid=$(jq -r .uuid <<<"$net")
  if [[ -z $uuid ]]; then
    set_status error "$ssid isn't saved"
    return
  fi
  if nmcli connection delete uuid "$uuid" >/dev/null 2>&1; then
    set_status ok "Forgot $ssid"
  else
    set_status error "Couldn't forget $ssid"
  fi
  refresh
}

scan() { # [auto]
  local now last=0
  now=$(date +%s)
  # opening the menu rescans, but not again within 30s: a rescan reorders
  # the rows, and that shouldn't happen under the pointer every time
  if [[ ${1:-} == auto ]]; then
    if [[ -s $state/last-scan ]]; then
      last=$(<"$state/last-scan")
    fi
    if ((now - last < 30)); then
      return 0
    fi
  fi
  echo "$now" >"$state/last-scan"
  eww update wifi_scanning=true
  {
    nmcli device wifi rescan >/dev/null 2>&1 || true
    sleep 4 # the rescan is asynchronous
    eww update wifi_list="$(list)" wifi_scanning=false
  } &
}

case ${1:-} in
  list) list ;;
  watch) watch 3 ;;
  scan) scan "${2:-}" ;;
  select) select_network "${2:-}" ;;
  remember) remember "${2:-}" ;;
  eap-next)
    i=$((($(eap_index) + 1) % ${#eap_names[@]}))
    echo "$i" >"$state/eap"
    eww update wifi_eap="${eap_labels[i]}"
    ;;
  connect) connect "${2:-}" ;;
  cancel)
    clear_form
    set_status "" ""
    ;;
  disconnect)
    if nmcli device disconnect "$(wifi_device)" >/dev/null 2>&1; then
      set_status ok "Disconnected"
    else
      set_status error "Couldn't disconnect"
    fi
    refresh
    ;;
  forget) forget "${2:-}" ;;
  radio)
    if [[ $(nmcli radio wifi) == enabled ]]; then
      nmcli radio wifi off
      refresh
    else
      nmcli radio wifi on
      scan
    fi
    ;;
  *)
    echo "usage: wifi-menu list|watch|scan|select ID|remember FIELD|eap-next|connect|cancel|disconnect|forget ID|radio" >&2
    exit 2
    ;;
esac

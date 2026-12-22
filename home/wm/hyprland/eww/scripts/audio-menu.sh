# Sound dropdown for the eww bar: output and microphone pickers, mic level,
# per-app volume.
#
#   audio-menu watch sinks|sources|mic|apps|levels
#                            stream JSON for the dropdown, one line per change:
#                            sinks    {current, list: [{id, name, description,
#                                     card, icon, available, default}]}
#                            sources  the same, for microphones
#                            mic      {available, volume, muted, icon} of the default mic
#                            apps     [{id, name, icon}]
#                            levels   {"<app id>": {volume, muted, media}}
#   audio-menu sink ID       make sink ID the default output and move every
#                            playing app onto it (like Windows does)
#   audio-menu source ID     the same for microphones (and recording apps)
#   audio-menu mic-set N     set the default mic's volume to N%
#   audio-menu mic-mute      toggle the default mic's mute
#   audio-menu app-volume ID N   set app ID's volume to N%
#   audio-menu app-mute ID       toggle app ID's mute
#
# Apps and their levels are separate streams on purpose: eww rebuilds a
# (for ...) loop whenever its variable changes, so if volumes lived in the
# app list, every volume change would recreate the slider being dragged.

sinks() {
  pactl -f json list sinks | jq -c --arg default "$(pactl get-default-sink)" '
    # "Ryzen HD Audio Controller Speaker" -> "Speaker" (the card name is in
    # the tooltip); Bluetooth devices are named after the device, kept as is
    def short($card):
      if $card != null and startswith($card + " ") then .[($card | length) + 1:] else . end;
    def icon:
      ascii_downcase
      | if test("bluez") then "󰂰"
        elif test("hdmi|displayport") then "󰡁"
        elif test("headphone|headset") then "󰋋"
        elif test("usb") then "󰕓"
        else "󰓃" end;
    map((.properties["device.description"] // null) as $card | {
      id: .index,
      name,
      description: (.description // .name | short($card)),
      card: ($card // ""),
      icon: ("\(.name) \(.description // "") \(.active_port // "")" | icon),
      # WirePlumber will not make a device whose ports are all unplugged the
      # default (e.g. the headset jack with nothing in it)
      available: ((.ports | length) == 0 or any(.ports[]; .availability != "not available")),
      default: (.name == $default)
    })
    | sort_by(.description | ascii_downcase)
    | {current: (map(select(.default)) | first | .description // "none"), list: .}'
}

sources() {
  pactl -f json list sources | jq -c --arg default "$(pactl get-default-source)" '
    # "Ryzen HD Audio Controller Speaker" -> "Speaker" (the card name is in
    # the tooltip); Bluetooth devices are named after the device, kept as is
    def short($card):
      if $card != null and startswith($card + " ") then .[($card | length) + 1:] else . end;
    def icon:
      ascii_downcase
      | if test("bluez") then "󰂰"
        elif test("usb") then "󰕓"
        elif test("headset|headphone|stereo microphone|jack") then "󰋎"
        else "󰍬" end;
    # monitors are "what an output is playing", not microphones
    map(select(.properties["device.class"] != "monitor" and (.name | endswith(".monitor") | not)))
    | map((.properties["device.description"] // null) as $card | {
        id: .index,
        name,
        description: (.description // .name | short($card)),
        card: ($card // ""),
        icon: ("\(.name) \(.description // "") \(.active_port // "")" | icon),
        # WirePlumber will not make a device whose ports are all unplugged the
        # default (e.g. the headset jack with nothing in it)
        available: ((.ports | length) == 0 or any(.ports[]; .availability != "not available")),
        default: (.name == $default)
      })
    | sort_by(.description | ascii_downcase)
    | {current: (map(select(.default)) | first | .description // "none"), list: .}'
}

mic() {
  local out pct muted=false icon=󰍬
  local re='^Volume: ([0-9]+)\.([0-9]{2})'
  # wpctl exits 0 even without a usable default source (see volume.sh)
  out=$(LC_ALL=C wpctl get-volume @DEFAULT_AUDIO_SOURCE@ 2>/dev/null) || true
  if [[ ! $out =~ $re ]]; then
    printf '{"available":false,"volume":0,"muted":true,"icon":"󰍭"}\n'
    return
  fi
  pct=$((10#${BASH_REMATCH[1]}${BASH_REMATCH[2]}))
  if [[ $out == *MUTED* ]]; then
    muted=true
    icon=󰍭
  fi
  printf '{"available":true,"volume":%d,"muted":%s,"icon":"%s"}\n' "$pct" "$muted" "$icon"
}

apps() {
  pactl -f json list sink-inputs | jq -c '
    def icon:
      ascii_downcase
      | if test("firefox|librewolf|zen") then "󰈹"
        elif test("chrom") then "󰊯"
        elif test("spotify") then "󰓇"
        elif test("discord|vesktop|webcord") then "󰙯"
        elif test("slack") then "󰒱"
        elif test("zoom") then "󰕧"
        elif test("steam") then "󰓓"
        elif test("vlc") then "󰕼"
        elif test("mpv|celluloid|totem") then "󰐍"
        else "󰎇" end;
    map(.properties as $p
      | ($p["application.name"] // $p["application.process.binary"] // "Unknown") as $name
      | {
          id: (.index | tostring),
          name: $name,
          icon: ("\($name) \($p["application.icon_name"] // "") \($p["application.process.binary"] // "")" | icon)
        })
    | sort_by(.name | ascii_downcase)'
}

levels() {
  pactl -f json list sink-inputs | jq -c '
    map({
      key: (.index | tostring),
      value: {
        volume: ([.volume[].value_percent | rtrimstr("%") | tonumber] | max // 0),
        muted: .mute,
        media: (.properties["media.name"] // "")
      }
    })
    | from_entries'
}

watch() { # KIND
  local kind=$1 last="" cur line
  emit() {
    # a failed query (compositor/audio/NM restarting) skips one update; it
    # must not end the listener: eww never restarts a deflisten
    cur=$("$kind") || return 0
    if [[ $cur != "$last" ]]; then
      printf '%s\n' "$cur"
      last=$cur
    fi
  }
  emit
  while :; do
    while IFS= read -r line; do
      case $kind:$line in
        sinks:*" on sink #"* | sinks:*" on server"*) emit ;;
        sources:*" on source #"* | sources:*" on server"*) emit ;;
        mic:*" on source #"* | mic:*" on server"*) emit ;;
        apps:*"'new' on sink-input"* | apps:*"'remove' on sink-input"*) emit ;;
        levels:*" on sink-input #"*) emit ;;
      esac
    done < <(pactl subscribe 2>/dev/null)
    sleep 1 # pipewire-pulse restarted; resubscribe
    emit
  done
}

number() { # validate a numeric argument
  [[ ${1:-} =~ ^[0-9]+$ ]] || {
    echo "audio-menu: expected a number, got '${1:-}'" >&2
    exit 2
  }
}

set_source() { # ID
  local name output
  name=$(sources | jq -r --argjson id "$1" 'first(.list[] | select(.id == $id and .available) | .name) // empty')
  [[ -n $name ]] || exit 0 # unplugged or gone
  pactl set-default-source "$name"
  while read -r output; do
    pactl move-source-output "$output" "$name" 2>/dev/null || true
  done < <(pactl -f json list source-outputs | jq -r '.[].index')
}

set_sink() { # ID
  local name input
  name=$(sinks | jq -r --argjson id "$1" 'first(.list[] | select(.id == $id and .available) | .name) // empty')
  [[ -n $name ]] || exit 0 # unplugged or gone
  pactl set-default-sink "$name"
  # streams pinned to the old output (e.g. moved in pavucontrol) stay put
  # unless moved explicitly
  while read -r input; do
    pactl move-sink-input "$input" "$name" 2>/dev/null || true
  done < <(pactl -f json list sink-inputs | jq -r '.[].index')
}

case ${1:-} in
  watch)
    case ${2:-} in
      sinks | sources | mic | apps | levels) watch "$2" ;;
      *) echo "usage: audio-menu watch sinks|sources|mic|apps|levels" >&2; exit 2 ;;
    esac
    ;;
  sink)
    number "${2:-}"
    set_sink "$2"
    ;;
  source)
    number "${2:-}"
    set_source "$2"
    ;;
  mic-set)
    n=${2:-}
    n=${n%%.*}
    number "$n"
    ((n > 100)) && n=100
    wpctl set-volume @DEFAULT_AUDIO_SOURCE@ "$n%"
    ;;
  mic-mute) wpctl set-mute @DEFAULT_AUDIO_SOURCE@ toggle ;;
  app-volume)
    number "${2:-}"
    n=${3:-}
    n=${n%%.*}
    number "$n"
    ((n > 100)) && n=100
    pactl set-sink-input-volume "$2" "$n%"
    ;;
  app-mute)
    number "${2:-}"
    pactl set-sink-input-mute "$2" toggle
    ;;
  *) echo "usage: audio-menu watch KIND|sink ID|source ID|mic-set N|mic-mute|app-volume ID N|app-mute ID" >&2; exit 2 ;;
esac

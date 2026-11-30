# Default audio sink volume for the eww bar.
#
#   volume listen     print {volume, muted, icon} as JSON, then a new line on
#                     every change
#   volume set N      set the volume to N% (0-100)
#   volume up|down    change the volume by 5% (eww's onscroll passes up/down)
#   volume mute       toggle mute

sink=@DEFAULT_AUDIO_SINK@

state() {
  local out pct muted=false icon
  # "Volume: 0.45" or "Volume: 0.45 [MUTED]"; wpctl always prints 2 decimals
  local re='^Volume: ([0-9]+)\.([0-9]{2})'
  # C locale: the parsing below expects "0.45", not "0,45". Without a usable
  # default sink (none set, or it vanished mid-switch) wpctl prints only to
  # stderr and still exits 0, so check what it printed, not its status.
  out=$(LC_ALL=C wpctl get-volume "$sink" 2>/dev/null) || true
  if [[ ! $out =~ $re ]]; then
    printf '{"volume":0,"muted":true,"icon":"󰖁"}\n'
    return
  fi
  pct=$((10#${BASH_REMATCH[1]}${BASH_REMATCH[2]}))
  [[ $out == *MUTED* ]] && muted=true
  if [[ $muted == true ]]; then
    icon=󰝟
  elif ((pct < 34)); then
    icon=󰕿
  elif ((pct < 67)); then
    icon=󰖀
  else
    icon=󰕾
  fi
  printf '{"volume":%d,"muted":%s,"icon":"%s"}\n' "$pct" "$muted" "$icon"
}

listen() {
  local last="" cur line
  emit() {
    # a failed query (compositor/audio/NM restarting) skips one update; it
    # must not end the listener: eww never restarts a deflisten
    cur=$(state) || return 0
    if [[ $cur != "$last" ]]; then
      printf '%s\n' "$cur"
      last=$cur
    fi
  }
  emit
  while :; do
    while IFS= read -r line; do
      case $line in
        *" on sink #"* | *" on server"*) emit ;;
      esac
    done < <(pactl subscribe 2>/dev/null)
    # pipewire-pulse went away (restart); resubscribe
    sleep 1
    emit
  done
}

# Touchpads send a burst of tiny scroll events and eww runs us once per event;
# act on at most one every $1 ms.
throttle() { # MS NAME
  local stamp="${XDG_RUNTIME_DIR:?}/eww-scroll-$2" now last=0
  now=$((${EPOCHREALTIME//[!0-9]/} / 1000))
  if [[ -s $stamp ]]; then
    last=$(<"$stamp")
  fi
  if ((now - last < $1)); then
    exit 0
  fi
  echo "$now" >"$stamp"
}

case ${1:-listen} in
  listen) listen ;;
  set)
    n=${2:-}
    n=${n%%.*}
    [[ $n =~ ^[0-9]+$ ]] || { echo "usage: volume set N" >&2; exit 2; }
    ((n > 100)) && n=100
    wpctl set-volume "$sink" "$n%"
    ;;
  up)
    throttle 80 volume
    wpctl set-volume --limit 1.0 "$sink" 5%+
    ;;
  down)
    throttle 80 volume
    wpctl set-volume "$sink" 5%-
    ;;
  mute) wpctl set-mute "$sink" toggle ;;
  *) echo "usage: volume listen|set N|up|down|mute" >&2; exit 2 ;;
esac

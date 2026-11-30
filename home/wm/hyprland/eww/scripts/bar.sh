# Runs the eww daemon and keeps one bar open per monitor: bars are opened and
# closed per monitor as outputs are plugged in or removed (open dropdowns on
# other monitors are left alone). Exits, so systemd restarts it, if the
# daemon or the Hyprland event stream dies.

sock="$XDG_RUNTIME_DIR/hypr/$HYPRLAND_INSTANCE_SIGNATURE/.socket2.sock"

watcher=""
eww daemon --no-daemonize &
daemon=$!
trap 'kill "$daemon" ${watcher:+"$watcher"} 2>/dev/null || true' EXIT

# wait for our daemon to listen before opening any bars
for _ in $(seq 100); do
  eww ping >/dev/null 2>&1 && break
  kill -0 "$daemon" 2>/dev/null || exit 1
  sleep 0.1
done

monitors() { hyprctl monitors -j | jq -r '.[].name'; }

# Open MONITOR's bar, retrying: GTK may not know a new output for a moment
# after Hyprland announces it, and `eww open` fails until it does. The daemon
# can also be slow to answer, as it reloads itself when an output appears,
# right as we open that output's bar. A plain `eww open` waits 100ms for the
# reply, then starts a second daemon of its own, which draws a second bar;
# --no-daemonize makes it fail instead. The daemon still runs the late
# request, and reopening the same id replaces the bar, so a retry is harmless.
open_bar() { # MONITOR
  local try
  for try in 1 2 3 4 5 6 7 8 9 10; do
    if eww --no-daemonize open bar --id "bar-$1" --arg "monitor=$1" >/dev/null 2>&1; then
      return 0
    fi
    sleep "0.$try"
  done
  echo "bar: couldn't open a bar on $1 yet" >&2
  return 1
}

declare -A opened=()
missing=false # a monitor whose bar failed to open: retry on the next event
sync_bars() {
  local current m
  declare -A present=()
  # hyprctl can refuse connections mid-hotplug: do nothing rather than
  # closing every bar
  if ! current=$(monitors) || [[ -z $current ]]; then
    missing=true
    return 0
  fi
  missing=false
  while read -r m; do
    [[ -n $m ]] || continue
    present[$m]=1
    if [[ -z ${opened[$m]:-} ]]; then
      if open_bar "$m"; then
        opened[$m]=1
      else
        missing=true
      fi
    fi
  done <<<"$current"
  for m in "${!opened[@]}"; do
    if [[ -z ${present[$m]:-} ]]; then
      eww close "bar-$m" >/dev/null 2>&1 || true
      unset 'opened[$m]'
    fi
  done
}

watch_monitors() {
  local line
  while IFS= read -r line; do
    case $line in
      monitoradded* | monitorremoved*) sync_bars ;;
      *) if [[ $missing == true ]]; then sync_bars; fi ;;
    esac
  done < <(socat -U - "UNIX-CONNECT:$sock" 2>/dev/null)
}

sync_bars
watch_monitors &
watcher=$!
wait -n "$daemon" "$watcher"

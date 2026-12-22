# The machines of the tailnet at a glance (the coding session dropdown), and side by
# side like htop (the tailtop window in eww.yuck).
#
#   tailtop watch            a line of JSON whenever a host reports, every 2s:
#                            {HOST: host-stats.sh's line, or {online: false}}
#   tailtop toggle MONITOR   open the window there, or close it
#   tailtop close            close it (Escape, see hyprland.fnl)
#
# `watch` only runs while the dropdown or the window is open, so nothing is
# measured, here or on the others, when nobody looks.
#
# $HOSTS, $THIS_HOST and $HOST_STATS (host-stats.sh) come from default.nix.

follow() { # HOST
  local host=$1
  while :; do
    if [[ $host == "$THIS_HOST" ]]; then
      bash "$HOST_STATS" "$host" || true
    else
      ssh -o BatchMode=yes -o ConnectTimeout=10 -o ServerAliveInterval=3 -o ServerAliveCountMax=2 \
        "ts.$host" bash -s "$host" <"$HOST_STATS" 2>/dev/null || true
    fi
    jq -nc --arg host "$host" '{$host, online: false}'
    sleep 5
  done
}

close() { eww close tailtop >/dev/null 2>&1 || true; }

case ${1:-} in
  watch)
    read -ra machines <<<"$HOSTS"
    for host in "${machines[@]}"; do follow "$host" & done \
      | jq -nc --unbuffered 'foreach inputs as $h ({}; .[$h.host] = $h)'
    ;;
  toggle)
    [[ ${2:-} =~ ^[A-Za-z0-9._-]+$ ]] || { echo "usage: tailtop toggle MONITOR" >&2; exit 2; }
    popup close
    if eww active-windows | grep -q '^tailtop:'; then
      close
    else
      eww --no-daemonize open tailtop --arg monitor="$2" >/dev/null
    fi
    ;;
  close) close ;;
  *) echo "usage: tailtop watch|toggle MONITOR|close" >&2; exit 2 ;;
esac

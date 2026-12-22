# The machines of the tailnet at a glance (the coding session dropdown), and side by
# side like htop (the tailtop window in eww.yuck).
#
#   tailtop hosts            the machines' names, a JSON array, printed again
#                            whenever one joins or leaves the tailnet
#   tailtop watch            a line of JSON whenever a machine reports, every 2s:
#                            {NAME: host-stats.sh's line, or
#                                   {online: false, note: why there is none}}
#   tailtop toggle MONITOR   open the window there (moving it, if it's on
#                            another monitor), or close it
#   tailtop close            close it (Escape, see hyprland.fnl)
#
# The machines are whatever Tailscale lists, so a new one shows up by itself.
# Any Linux one that lets this user in over ssh (`ts.NAME`) is measured; the
# rest, like phones, only show whether they are up.
#
# `watch` only runs while the dropdown or the window is open, so nothing is
# measured, here or on the others, when nobody looks.
#
# $HOSTS (the machines when Tailscale is off), $THIS_HOST and $HOST_STATS
# (host-stats.sh) come from default.nix.

# Every machine as "NAME OS up|down", this one first and those that can't be
# measured last. Not Mullvad's exit nodes or machines shared by other people.
machines() {
  tailscale status --json 2>/dev/null | jq -er --arg this "$THIS_HOST" '
    select(.BackendState == "Running")
    | (.MagicDNSSuffix | ascii_downcase) as $suffix
    | [{name: $this, os: "linux", up: true}]
      + [.Peer // {} | .[]
         | (.DNSName | ascii_downcase | rtrimstr(".")) as $dns
         | select($dns | endswith("." + $suffix))
         | {name: ($dns | split(".")[0]), os: .OS, up: .Online}]
    | unique_by(.name)
    | sort_by([.name != $this, .os != "linux", .name])[]
    | "\(.name) \(.os | gsub("\\s"; "") | if . == "" then "unknown" else . end) \(if .up then "up" else "down" end)"
  ' && return
  local host
  for host in $HOSTS; do echo "$host linux up"; done
}

hosts() {
  local last="" cur
  while :; do
    cur=$(machines | jq -Rnc '[inputs | split(" ")[0]]')
    if [[ $cur != "$last" ]]; then
      printf '%s\n' "$cur"
      last=$cur
    fi
    sleep 10
  done
}

# Report on NAME until it leaves the tailnet.
follow() { # NAME
  local host=$1 os up note
  while :; do
    read -r os up < <(machines | awk -v host="$host" '$1 == host { print $2, $3 }') || return 0
    if [[ $host == "$THIS_HOST" ]]; then
      bash "$HOST_STATS" "$host" || true
      note="no figures"
    elif [[ $up == down ]]; then
      note=offline
    elif [[ $os != linux ]]; then
      note="$os · up"
    else
      ssh -o BatchMode=yes -o ConnectTimeout=10 -o ServerAliveInterval=3 -o ServerAliveCountMax=2 \
        "ts.$host" bash -s "$host" <"$HOST_STATS" 2>/dev/null || true
      note="up · no ssh"
    fi
    jq -nc --arg host "$host" --arg note "$note" '{$host, online: false, $note}'
    sleep 5
  done
}

watch() {
  local -A pid=()
  local host
  while :; do
    while read -r host _; do
      if [[ -z ${pid[$host]:-} ]] || ! kill -0 "${pid[$host]}" 2>/dev/null; then
        follow "$host" &
        pid[$host]=$!
      fi
    done < <(machines)
    sleep 10
  done
}

close() { eww close tailtop >/dev/null 2>&1 || true; }

case ${1:-} in
  hosts) hosts ;;
  watch) watch | jq -nc --unbuffered 'foreach inputs as $h ({}; .[$h.host] = $h)' ;;
  toggle)
    monitor=${2:-}
    [[ $monitor =~ ^[A-Za-z0-9._-]+$ ]] || { echo "usage: tailtop toggle MONITOR" >&2; exit 2; }
    popup close
    if eww active-windows | grep -q '^tailtop:' && [[ $(eww get tailtop_monitor) == "$monitor" ]]; then
      close
      exit 0
    fi
    # as many columns as the screen has room for, and the height left for them
    # under the bar and the window's own header
    read -r cols height < <(hyprctl -j monitors | jq -r --arg m "$monitor" --argjson cell "$CELL_WIDTH" '
      first(.[] | select(.name == $m)) as $mon
      | (if $mon.transform % 2 == 1 then [$mon.height, $mon.width] else [$mon.width, $mon.height] end
         | map(. / $mon.scale)) as [$w, $h]
      | "\([(($w - 60) / ($cell + 24) | floor), 1] | max) \($h - 160 | floor)"')
    eww update tailtop_host="" tailtop_monitor="$monitor"
    open-window tailtop --arg monitor="$monitor" --arg cols="$cols" --arg height="$height"
    ;;
  close) close ;;
  *) echo "usage: tailtop hosts|watch|toggle MONITOR|close" >&2; exit 2 ;;
esac

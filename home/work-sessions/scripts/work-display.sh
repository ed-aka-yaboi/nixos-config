# work-display: lets a machine with work sessions show graphical programs on
# this screen, over waypipe. Run by the work-display@HOST user service, which
# `work` starts when it connects to HOST.
#
#   run HOST      keep the link up: a waypipe client here, an ssh to HOST
#                 forwarding to it, and `work-host display` there, which
#                 makes a Wayland socket whose windows appear here.
#                 work-open on HOST uses it for what Ctrl+click opens.
#   wanted HOST   succeeds while a session window to HOST is open here. The
#                 service checks it before each (re)start, so the link comes
#                 back after sleep or an outage for as long as it has a use.
#
# waypipe doesn't reconnect: when the link drops, the windows it was showing
# close with it. Files open again with another click.

rt=${XDG_RUNTIME_DIR:-/run/user/$(id -u)}/work-sessions

host=${2:-}
if [[ ! $host =~ ^[A-Za-z0-9._-]+$ ]]; then
  echo "usage: work-display run|wanted HOST" >&2
  exit 2
fi

case ${1:-} in
  wanted)
    # the reconnect loop of each session window: `work _connect HOST PROJECT`
    pgrep -u "$(id -u)" -f "^([^ ]+/)?bash [^ ]*/bin/work _connect $host " >/dev/null
    ;;

  run)
    mkdir -p "$rt"
    here=$rt/display-from-$host.sock
    rm -f -- "$here"
    # GPU buffers don't cross machines with different drivers reliably; has
    # to match the other end (work-host display)
    waypipe --no-gpu -s "$here" client &
    client=$!
    trap 'kill "$client" 2>/dev/null || true' EXIT

    there=$(ssh -o BatchMode=yes -o ConnectTimeout=10 "ts.$host" work-host runtime-dir)
    if [[ ! $there =~ ^/run/user/[0-9]+/work-sessions$ ]]; then
      echo "work-display: $host gave an odd runtime directory: $there" >&2
      exit 1
    fi
    remote=$(printf '%q ' work-host display "$(uname -n)")
    # until either end goes away; the service then starts it again
    ssh -o BatchMode=yes -o ConnectTimeout=10 -o ExitOnForwardFailure=yes \
      -o StreamLocalBindUnlink=yes -o ServerAliveInterval=15 -o ServerAliveCountMax=3 \
      -R "$there/display-$(uname -n).link:$here" "ts.$host" "$remote" </dev/null &
    tunnel=$!
    wait -n "$client" "$tunnel" || true
    kill "$tunnel" 2>/dev/null || true
    ;;

  *)
    echo "usage: work-display run|wanted HOST" >&2
    exit 2
    ;;
esac

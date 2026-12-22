# Open an eww window and wait until it's there: `open-window NAME [eww open's
# options]`. The daemon has 100ms to answer; busy, it takes longer, and `eww
# open` fails although the window does open a moment later. (--no-daemonize:
# without it, eww would start a second daemon instead of failing.)

eww --no-daemonize open "$@" >/dev/null 2>&1 && exit 0
for _ in $(seq 15); do
  sleep 0.1
  if eww active-windows 2>/dev/null | grep -q "^$1:"; then exit 0; fi
done
echo "open-window: eww didn't open $1" >&2
exit 1

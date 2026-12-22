# Rate limit for the bar's scroll actions.
#
#   throttle MS NAME   fails if NAME was let through less than MS ms ago
#
# Touchpads send a burst of tiny scroll events and eww runs a command once per
# event; the callers skip the ones this fails for.

stamp="${XDG_RUNTIME_DIR:?}/eww-scroll-$2"
last=0
now=$((${EPOCHREALTIME//[!0-9]/} / 1000))
if [[ -s $stamp ]]; then
  last=$(<"$stamp")
fi
if ((now - last < $1)); then
  exit 1
fi
echo "$now" >"$stamp"

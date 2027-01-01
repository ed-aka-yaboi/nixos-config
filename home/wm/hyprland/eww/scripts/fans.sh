# Run a machine's fans at full speed, for leaving heavy work on overnight, or
# let them follow the temperatures again. For machines with fan-control
# (fan-control.sh in hosts/pc and hosts/thinkpad); host-stats.sh reports which
# have it.
#
#   fans max HOST    full speed, until switched back or the machine restarts
#   fans auto HOST   follow the temperatures
#
# The switch follows along through the bar's fans_pending variable, {HOST:
# {want, state}}: "sending", "sent" once the machine has taken it (until its
# next report shows it), or "failed", when a click sends it again. Without an
# answer in 6 seconds it has failed.
#
# $THIS_HOST comes from default.nix.

flag=/run/fan-control/request/max
host=${2:-}
case ${1:-} in
  max) cmd="touch $flag" ;;
  auto) cmd="rm -f $flag" ;;
  *) host="" ;;
esac
if [[ ! $host =~ ^[a-z0-9][a-z0-9-]*$ ]]; then
  echo "usage: fans max|auto HOST" >&2
  exit 2
fi

want=$1

# pending STATE: show it on the switch; "" for nothing pending
pending() {
  local all
  all=$(eww get fans_pending 2>/dev/null) || return 0
  all=$(jq -c --arg host "$host" --arg want "$want" --arg state "$1" '
    if $state == "" then del(.[$host]) else .[$host] = {$want, $state} end' <<<"$all") || return 0
  eww update fans_pending="$all" 2>/dev/null || true
}

send() {
  if [[ $host == "$THIS_HOST" ]]; then
    timeout 6 bash -c "$cmd"
  else
    timeout 6 ssh -o BatchMode=yes -o ConnectTimeout=5 "ts.$host" "$cmd"
  fi
}

pending sending
if err=$(send 2>&1); then
  pending sent
  # the machine reports every 2 seconds
  for _ in {1..12}; do
    now=$(eww get tailnet 2>/dev/null | jq -r --arg host "$host" '.[$host].fans // ""' 2>/dev/null) || now=""
    if [[ $now == "$want" ]]; then break; fi
    sleep 0.5
  done
  pending ""
  exit 0
fi
pending failed
err=${err:-no answer}
notify-send -u critical "Couldn't change the fans on $host" "$err"
exit 1

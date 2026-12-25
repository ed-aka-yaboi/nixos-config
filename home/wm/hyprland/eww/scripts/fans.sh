# Run a machine's fans at full speed, for leaving heavy work on overnight, or
# let them follow the temperatures again. For machines with fan-control
# (hosts/pc/fan-control.sh); host-stats.sh reports which have it.
#
#   fans max HOST    full speed, until switched back or the machine restarts
#   fans auto HOST   follow the temperatures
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

if [[ $host == "$THIS_HOST" ]]; then
  err=$(bash -c "$cmd" 2>&1) && exit 0
else
  err=$(ssh -o BatchMode=yes -o ConnectTimeout=5 "ts.$host" "$cmd" 2>&1) && exit 0
fi
notify-send -u critical "Couldn't change the fans on $host" "$err"
exit 1

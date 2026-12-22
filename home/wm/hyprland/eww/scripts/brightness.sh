# Screen backlight for the eww bar.
#
#   brightness listen     print {available, percent, icon} as JSON, then a new
#                         line on every change
#   brightness set N      set the backlight to N% (1-100, never fully off)
#   brightness up|down [N]  change it by N%, 5 by default (eww's onscroll
#                         passes up/down, the brightness keys N)
#
# Backlight writes don't raise uevents, so `listen` polls sysfs (cheap: two
# reads per tick, no forks besides sleep).

dev=""
for d in /sys/class/backlight/*; do
  if [[ -r $d/brightness ]]; then
    dev=$d
    break
  fi
done

icons=(󰃚 󰃛 󰃜 󰃝 󰃞 󰃟 󰃠)

percent() {
  local cur max
  read -r cur <"$dev/brightness"
  read -r max <"$dev/max_brightness"
  echo $(((cur * 100 + max / 2) / max))
}

set_percent() {
  local n=$1
  ((n < 1)) && n=1
  ((n > 100)) && n=100
  brightnessctl --quiet --device="${dev##*/}" set "$n%"
}

listen() {
  if [[ -z $dev ]]; then
    echo '{"available":false,"percent":0,"icon":"󰃠"}'
    exit 0
  fi
  local cur max pct last=""
  read -r max <"$dev/max_brightness"
  while :; do
    read -r cur <"$dev/brightness"
    pct=$(((cur * 100 + max / 2) / max))
    if [[ $pct != "$last" ]]; then
      printf '{"available":true,"percent":%d,"icon":"%s"}\n' "$pct" "${icons[pct * 7 / 101]}"
      last=$pct
    fi
    sleep 0.5
  done
}

cmd=${1:-listen}
if [[ $cmd != listen && -z $dev ]]; then
  echo "brightness: no backlight device" >&2
  exit 1
fi

step=${2:-5} # for up and down
case $cmd in
  up | down) [[ $step =~ ^[0-9]+$ ]] || { echo "usage: brightness up|down [N]" >&2; exit 2; } ;;
esac

case $cmd in
  listen) listen ;;
  set)
    n=${2:-}
    n=${n%%.*}
    [[ $n =~ ^[0-9]+$ ]] || { echo "usage: brightness set N" >&2; exit 2; }
    set_percent "$n"
    ;;
  up)
    throttle 80 brightness || exit 0
    set_percent $(($(percent) + step))
    ;;
  down)
    throttle 80 brightness || exit 0
    set_percent $(($(percent) - step))
    ;;
  *) echo "usage: brightness listen|set N|up [N]|down [N]" >&2; exit 2 ;;
esac

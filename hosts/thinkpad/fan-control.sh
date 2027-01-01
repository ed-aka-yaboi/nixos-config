# shellcheck shell=bash
# fan-control: runs the fan at full speed on request (hosts/thinkpad/fan.nix
# runs it; needs root, and thinkpad_acpi with fan_control=1).
#
#   fan-control            watch for the request until stopped
#   fan-control --release  hand the fan back to the firmware
#
# While /run/fan-control/request/max exists the fan runs flat out: the switch
# in the bar's coding session dropdown (eww's fans.sh). Otherwise the firmware
# follows its own curve. The fan's speed is in /run/fan-control/rpm, which is
# empty when this isn't running. The pc's version is hosts/pc/fan-control.sh.
#
# $REQUEST_USER, who may ask, comes from fan.nix.

state=/run/fan-control
max_flag=$state/request/max

chip=''
for h in /sys/class/hwmon/hwmon*; do
  if [[ $(<"$h/name") == thinkpad ]]; then chip=$h; fi
done
if [[ -z $chip ]]; then
  echo "no ThinkPad fan: is the thinkpad_acpi driver loaded?" >&2
  exit 1
fi

# pwm1_enable: 0 is full speed, faster than the firmware's own top level; 2 is
# the firmware's own curve
full=0 auto=2

case ${1:-} in
  "") ;;
  --release)
    if [[ -e $state/rpm ]]; then : >"$state/rpm"; fi
    if [[ $(</sys/module/thinkpad_acpi/parameters/fan_control) == Y ]]; then
      echo "$auto" >"$chip/pwm1_enable"
    fi
    exit
    ;;
  *)
    echo "usage: fan-control [--release]" >&2
    exit 2
    ;;
esac

# The driver only takes this option while loading. Without the request
# directory the bar doesn't offer the switch.
if [[ $(</sys/module/thinkpad_acpi/parameters/fan_control) != Y ]]; then
  echo "the driver was loaded without fan_control=1: restart the machine" >&2
  exit 0
fi
install -d -m 0755 -o root -g root "$state"
install -d -m 0755 -o "$REQUEST_USER" -g users "$state/request"

while true; do
  want=$auto
  if [[ -e $max_flag ]]; then want=$full; fi
  # compared every time, as the firmware may reset it across a suspend
  if [[ $(<"$chip/pwm1_enable") != "$want" ]]; then
    echo "$want" >"$chip/pwm1_enable"
    if ((want == full)); then echo "full speed"; else echo "firmware's curve"; fi
  fi
  cat "$chip/fan1_input" >"$state/rpm" || true
  sleep 2
done

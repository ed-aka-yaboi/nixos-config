# shellcheck shell=bash
# fan-control: sets the processor and case fans from the processor, GPU and
# SSD temperatures (hosts/pc/thermals.nix runs it; needs root and the it87
# driver). The BIOS follows one board sensor per fan, and none of them shows
# how hot the SSDs or the GPU are.
#
#   fan-control            control the fans until stopped
#   fan-control --dry-run  print what it would set, and set nothing
#   fan-control --release  hand the fans back to the BIOS
#   fan-control --demand CPU GPU SSD SSD2   print "CASE% CPUFAN%" for these
#
# While /run/fan-control/request/max exists both fans run at 100%: the switch
# in the bar's coding session dropdown (eww's fans.sh). The case fan's current
# percentage is in /run/fan-control/percent, which is empty when this isn't
# running. Both are in memory, so a dead disk can't hold up the loop.
#
# A reading that is missing, late or absurd counts as hot: 100%. The SSDs and
# the GPU are read by helper processes, because a drive that has dropped out
# can block whoever reads it; the main loop only ever waits 2 s.

# temperature:percent, straight lines between; flat outside. 45% is about
# what the BIOS gives the case fan at idle.
case_by_cpu=(45:45 60:65 70:100)
case_by_gpu=(40:45 55:65 65:100)
case_by_ssd=(40:45 48:65 55:100)  # the drive's main sensor
case_by_ssd2=(55:45 70:65 80:100) # its hotter one
cpufan_by_cpu=(45:45 60:65 72:100)
# fewer SSDs than this is a missing reading too
expected_ssds=2
# readings older than this many seconds are missing
max_age=8
max_flag=/run/fan-control/request/max
percent_file=/run/fan-control/percent
# up at once, down by this much every 2 s
down_step=2

# at VAR TEMP POINT...: puts the percentage for TEMP in VAR
at() {
  local var=$1 temp=$2 point percent before='' before_percent=100
  shift 2
  if [[ ! $temp =~ ^[1-9][0-9]*$ ]] || ((temp < 5 || temp > 130)); then
    printf -v "$var" 100
    return
  fi
  for point in "$@"; do
    percent=${point#*:} point=${point%:*}
    if ((temp <= point)); then
      if [[ -n $before ]]; then
        percent=$((before_percent + (percent - before_percent) * (temp - before) / (point - before)))
      fi
      printf -v "$var" '%s' "$percent"
      return
    fi
    before=$point before_percent=$percent
  done
  printf -v "$var" '%s' "$before_percent"
}

# demand CPU GPU SSD SSD2: sets want_case and want_cpu
demand() {
  local p
  at want_case "$1" "${case_by_cpu[@]}"
  at p "$2" "${case_by_gpu[@]}"
  if ((p > want_case)); then want_case=$p; fi
  at p "$3" "${case_by_ssd[@]}"
  if ((p > want_case)); then want_case=$p; fi
  at p "$4" "${case_by_ssd2[@]}"
  if ((p > want_case)); then want_case=$p; fi
  at want_cpu "$1" "${cpufan_by_cpu[@]}"
}

# celsius VAR FILE: puts whole degrees in VAR, or nothing if unreadable
celsius() {
  local raw=
  if { read -r raw <"$2"; } 2>/dev/null && [[ $raw =~ ^[0-9]+$ ]]; then
    printf -v "$1" '%s' $((raw / 1000))
  else
    printf -v "$1" ''
  fi
}

if [[ ${1:-} == --demand ]]; then
  demand "$2" "$3" "$4" "$5"
  echo "$want_case $want_cpu"
  exit 0
fi

chip='' cpu=''
for h in /sys/class/hwmon/hwmon*; do
  case $(<"$h/name") in
    it8688) chip=$h ;;
    k10temp) cpu=$h/temp1_input ;;
  esac
done
if [[ -z $chip ]]; then
  echo "no it8688 fan controller: is the it87 driver loaded?" >&2
  exit 1
fi
# on this board: 1 is CPU_FAN, 2 is SYS_FAN1
cpufan=$chip/pwm1 casefan=$chip/pwm2

# pwmN_enable: 1 is ours to set, 2 is the BIOS's own curve
release() {
  local f failed=0
  { : >"$percent_file"; } 2>/dev/null || true
  for f in "$cpufan" "$casefan"; do
    echo 2 >"${f}_enable" || failed=1
  done
  return "$failed"
}

dry=0
case ${1:-} in
  "") ;;
  --dry-run) dry=1 ;;
  --release)
    release
    exit
    ;;
  *)
    echo "usage: fan-control [--dry-run | --release | --demand CPU GPU SSD SSD2]" >&2
    exit 2
    ;;
esac

# set_fan PWM_FILE PERCENT
set_fan() {
  if ((dry)); then return; fi
  local mode
  read -r mode <"${1}_enable"
  # (a fan set to 255 reads back as mode 0)
  if [[ $mode == 2 ]]; then echo 1 >"${1}_enable"; fi
  echo $(($2 * 255 / 100)) >"$1"
}

# say TEXT: a log line, or nothing if the journal is gone
say() { echo "$1" 2>/dev/null || true; }

# Two pipes held open for reading and writing, so reads on them never end:
# the helpers' readings, and one that stays empty, to sleep on.
exec {readings}<> <(:) {idle}<> <(:)
nap() { read -r -t "$1" -u "$idle" || true; }

# "ssd MAIN HOTTER" every 2 s: the highest of all SSDs, - if one is missing
read_ssds() {
  local h main hotter t ssds=()
  for h in /sys/class/nvme/nvme*/hwmon*; do ssds+=("$h"); done
  while true; do
    main=0 hotter=0 t=''
    if ((${#ssds[@]} < expected_ssds)); then main=- hotter=-; fi
    for h in "${ssds[@]}"; do
      celsius t "$h/temp1_input"
      if [[ -z $t || $main == - ]]; then main=-; elif ((t > main)); then main=$t; fi
      celsius t "$h/temp3_input"
      if [[ -z $t || $hotter == - ]]; then hotter=-; elif ((t > hotter)); then hotter=$t; fi
    done
    echo "ssd $main $hotter" >&"$readings"
    nap 2
  done
}

# "gpu TEMP -" every 2 s, starting nvidia-smi again if it ends
read_gpu() {
  local line
  while true; do
    while read -r line; do
      echo "gpu ${line%%.*} -" >&"$readings"
    done < <(exec nvidia-smi --query-gpu=temperature.gpu --format=csv,noheader,nounits --loop=2 2>/dev/null)
    nap 5
  done
}

helpers=()
finish() {
  if ((!dry)); then release || true; fi
  kill "${helpers[@]}" 2>/dev/null || true
}
trap finish EXIT
trap 'exit 0' TERM INT HUP
(trap - EXIT TERM INT HUP; read_ssds) &
helpers+=("$!")
(trap - EXIT TERM INT HUP; read_gpu) &
helpers+=("$!")

cpu_c='' gpu='' main='' hotter='' gpu_at=$SECONDS ssd_at=$SECONDS
now_case=0 now_cpu=0 said=-100 first=1
while true; do
  # take in the readings that arrive over the next 2 s
  until=$((SECONDS + 2))
  while ((SECONDS < until)); do
    if read -r -t 1 -u "$readings" kind a b; then
      case $kind in
        gpu) gpu=$a gpu_at=$SECONDS ;;
        ssd) main=$a hotter=$b ssd_at=$SECONDS ;;
      esac
    fi
  done
  if ((SECONDS - gpu_at > max_age)); then gpu=; fi
  if ((SECONDS - ssd_at > max_age)); then main='' hotter=''; fi
  celsius cpu_c "$cpu"

  demand "$cpu_c" "$gpu" "$main" "$hotter"
  if [[ -e $max_flag ]]; then want_case=100 want_cpu=100; fi
  if ((!first)); then
    if ((want_case < now_case - down_step)); then want_case=$((now_case - down_step)); fi
    if ((want_cpu < now_cpu - down_step)); then want_cpu=$((now_cpu - down_step)); fi
  fi
  first=0 now_case=$want_case now_cpu=$want_cpu
  set_fan "$casefan" "$now_case"
  set_fan "$cpufan" "$now_cpu"
  if ((!dry)); then { echo "$now_case" >"$percent_file"; } 2>/dev/null || true; fi

  if ((dry || now_case - said >= 10 || said - now_case >= 10)); then
    say "case $now_case% cpu fan $now_cpu%  (cpu ${cpu_c:-?} gpu ${gpu:-?} ssd ${main:-?}/${hotter:-?} C)"
    said=$now_case
  fi
done

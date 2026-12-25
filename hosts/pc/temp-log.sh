# shellcheck shell=bash
# temp-log [DIR]: every 5 s, one CSV line of temperatures and load into
# DIR/YYYY-MM-DD.csv (default /var/log/temps). hosts/pc/thermals.nix runs it.
# Earlier days are compressed: read them with zstdcat.
#
# Each line is synced to disk at once: the drive being watched is also the
# one that drops out (2026-12-25), and unsynced lines would go with it.
# SSD columns carry the end of the drive's serial number, because the nvme0
# and nvme1 names can swap between boots.

dir=${1:-/var/log/temps}
interval=5

# a sysfs temperature in whole degrees; empty if the sensor is gone
celsius() {
  local t
  if t=$(cat "$1" 2>/dev/null) && [[ $t =~ ^-?[0-9]+$ ]]; then
    echo "$((t / 1000))"
  fi
}

# "SERIAL_END<TAB>HWMON_DIR" per SSD, in serial order
ssds=()
while IFS= read -r line; do
  ssds+=("$line")
done < <(
  for d in /sys/class/nvme/nvme*; do
    serial=$(tr -d ' ' <"$d/serial")
    for h in "$d"/hwmon*; do
      if [[ -d $h ]]; then printf '%s\t%s\n' "${serial: -4}" "$h"; fi
    done
  done | sort
)

cpu=
for h in /sys/class/hwmon/hwmon*; do
  if [[ $(<"$h/name") == k10temp ]]; then cpu=$h/temp1_input; fi
done

header="time"
for s in "${ssds[@]}"; do
  id=${s%%$'\t'*}
  # sensor 2 is the hotter one
  header+=,ssd_${id}_c,ssd_${id}_sensor2_c
done
header+=,cpu_c,gpu_c,gpu_w,load1,mem_available_gb,swap_used_gb

while true; do
  row=$(date +%FT%T)
  for s in "${ssds[@]}"; do
    h=${s#*$'\t'}
    row+=,$(celsius "$h/temp1_input"),$(celsius "$h/temp3_input")
  done
  row+=,$(celsius "$cpu")
  gpu=$(timeout 4 nvidia-smi --query-gpu=temperature.gpu,power.draw \
    --format=csv,noheader,nounits 2>/dev/null | head -n1 | tr -d ' ') || gpu=
  [[ $gpu == *,* ]] || gpu=,
  row+=,$gpu
  read -r load _ </proc/loadavg
  row+=,$load,$(awk '
    { v[$1] = $2 }
    END { printf "%.1f,%.1f", v["MemAvailable:"] / 1048576, (v["SwapTotal:"] - v["SwapFree:"]) / 1048576 }
  ' /proc/meminfo)

  file=$dir/${row%%T*}.csv
  if [[ ! -s $file ]]; then
    echo "$header" >"$file"
    # a new day: compress the ones before it
    for old in "$dir"/*.csv; do
      if [[ $old != "$file" ]]; then
        zstd --quiet --force --rm "$old" || echo "couldn't compress $old" >&2
      fi
    done
  fi
  echo "$row" >>"$file"
  sync "$file"
  sleep "$interval"
done

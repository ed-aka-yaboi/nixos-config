# Things on this machine that need attention, for the eww bar: a disk nearly
# full, failed services, a reboot due after an update.
#
#   health status            one line of JSON: {count, level, icon, items:
#                            [{icon, level, text, detail, show}]}; level is
#                            "ok" | "info" | "warn" | "crit", the worst of
#                            the items'; show is what a click passes to
#                            `health show`, or ""
#   health show system|user  the failed services and their last log lines,
#                            in a terminal
#   health show reboot       the power menu

warn_at=90 # % of a disk in use
crit_at=95

items=()
item() { # LEVEL ICON TEXT DETAIL SHOW
  items+=("$(jq -nc --arg level "$1" --arg icon "$2" --arg text "$3" --arg detail "$4" --arg show "$5" \
    '{$level, $icon, $text, $detail, $show}')")
}

disks() {
  local source percent avail target level
  local -A seen=()
  while read -r source percent avail target; do
    percent=${percent%\%}
    # one line per filesystem, however often it is mounted
    if [[ ! $percent =~ ^[0-9]+$ || -n ${seen[$source]:-} ]]; then continue; fi
    seen[$source]=1
    if ((percent >= crit_at)); then
      level=crit
    elif ((percent >= warn_at)); then
      level=warn
    else
      continue
    fi
    item "$level" 󰋊 "$target is $percent% full" "$avail left" ""
  done < <(timeout 5 df -hl -x tmpfs -x devtmpfs -x efivarfs -x overlay -x squashfs \
    --output=source,pcent,avail,target 2>/dev/null | tail -n +2)
}

failed_units() { # system|user
  local unit rest
  while read -r unit rest; do
    if [[ -n $unit ]]; then item crit 󰅚 "$unit failed" "$1 service · click for its log" "$1"; fi
  done < <(timeout 5 systemctl "--$1" list-units --state=failed --plain --no-legend --no-pager 2>/dev/null)
}

# The running kernel and its modules are the booted system's; a switch only
# replaces what the next boot uses.
reboot_due() {
  local part
  [[ -e /run/booted-system && -e /run/current-system ]] || return 0
  for part in kernel initrd kernel-modules; do
    if [[ $(readlink -f "/run/booted-system/$part") != "$(readlink -f "/run/current-system/$part")" ]]; then
      item info 󰜉 "reboot to finish an update" "new kernel · opens the power menu" reboot
      return 0
    fi
  done
}

status() {
  disks
  failed_units system
  failed_units user
  reboot_due
  if ((${#items[@]} == 0)); then
    echo '{"count":0,"level":"ok","icon":"","items":[]}'
    return
  fi
  printf '%s\n' "${items[@]}" | jq -sc '
    (map({info: 1, warn: 2, crit: 3}[.level]) | max) as $worst
    | {
        count: length,
        level: ["ok", "info", "warn", "crit"][$worst],
        icon: (if $worst == 1 then "󰜉" else "󰀦" end),
        items: .
      }'
}

case ${1:-status} in
  status) status ;;
  show)
    case ${2:-} in
      system | user)
        uwsm app -- ghostty -e "$0" _log "$2" >/dev/null 2>&1 &
        ;;
      reboot) powermenu ;;
      *) echo "usage: health show system|user|reboot" >&2; exit 2 ;;
    esac
    ;;
  _log)
    # status exits 3 for a unit that isn't running, which is all of these
    { SYSTEMD_COLORS=1 systemctl "--$2" status --state=failed --lines=40 --no-pager --full 2>&1 || true; } | less -R
    ;;
  *) echo "usage: health status|show system|user|reboot" >&2; exit 2 ;;
esac

# Whether this machine uses the other hosts (system/nix-peers.nix): remote
# builds and downloads from their Nix caches. Turn it off to save a metered
# connection. Claude Code session links stay up either way; they are small.
#
#   peers status   one line of JSON for the bar: {available, on, icon, text,
#                  tooltip}
#   peers toggle   switch it on/off

flag=/var/lib/nix-peer-use/off
builders=/run/nix-peer-builders

status() {
  if [[ ! -d ${flag%/*} ]]; then
    jq -nc '{available: false, on: false, icon: "", text: "", tooltip: ""}'
    return
  fi
  local on=true tooltip use host
  if [[ -e $flag ]]; then
    on=false
    tooltip="Not using the other machines: builds and downloads stay here. Click to allow."
  else
    tooltip="Using the other machines' Nix caches"
    for use in "$builders"/*.use; do
      [[ -e $use ]] || continue
      host=${use##*/}
      host=${host%.use}
      tooltip+=$'\n'"$host: $(<"$use")"
    done
    tooltip+=$'\n'"Click to stop, e.g. on a metered connection."
  fi
  jq -nc --argjson on "$on" --arg tooltip "$tooltip" \
    '{available: true, on: $on, icon: (if $on then "󰒍" else "󰒎" end), text: (if $on then "on" else "off" end), tooltip: $tooltip}'
}

case ${1:-} in
  status) status ;;
  toggle)
    if [[ -e $flag ]]; then
      rm -f -- /var/lib/nix-peer-use/off
    else
      touch -- /var/lib/nix-peer-use/off
    fi
    ;;
  *)
    echo "usage: peers status|toggle" >&2
    exit 2
    ;;
esac

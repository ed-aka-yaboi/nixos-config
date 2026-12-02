# Whether this machine uses the other hosts (system/nix-peers.nix): remote
# builds and downloads from their Nix caches. Turn it off to save a metered
# connection. Claude Code session links stay up either way; they are small.
#
#   peers status   one line of JSON for the bar: {available, state, icon,
#                  text, tooltip}; state is "off", "on" (allowed, nothing
#                  moving) or "inuse" (a remote build or a download from a
#                  peer's cache is running right now)
#   peers toggle   switch it on/off

flag=/var/lib/nix-peer-use/off
builders=/run/nix-peer-builders

status() {
  if [[ ! -d ${flag%/*} ]]; then
    jq -nc '{available: false, state: "off", icon: "", text: "", tooltip: ""}'
    return
  fi
  local state tooltip use host procs units building=false downloading=false
  if [[ -e $flag ]]; then
    state=off
    tooltip="Off: builds and downloads stay on this machine. Click to allow the other machines."
  else
    # the nix daemon's ssh to a builder (ssh-ng runs nix-daemon --stdio)
    procs=$(pgrep -af 'nix-daemon --stdio' || true)
    if grep -qE '^[0-9]+ ([^ ]*/)?ssh ' <<<"$procs"; then building=true; fi
    # one forwarder unit per open connection to a peer's cache
    units=$(systemctl list-units --plain --no-legend --state=active 'nix-peer-cache-*@*' 2>/dev/null || true)
    if [[ -n $units ]]; then downloading=true; fi
    if [[ $building == true || $downloading == true ]]; then
      state=inuse
      tooltip="In use now:"
      if [[ $building == true ]]; then tooltip+=" building on another machine"; fi
      if [[ $building == true && $downloading == true ]]; then tooltip+=" and"; fi
      if [[ $downloading == true ]]; then tooltip+=" downloading from another machine's cache"; fi
    else
      state=on
      tooltip="On: may use the other machines' caches and builders; nothing moving now"
    fi
    for use in "$builders"/*.use; do
      [[ -e $use ]] || continue
      host=${use##*/}
      host=${host%.use}
      tooltip+=$'\n'"$host: $(<"$use")"
    done
    tooltip+=$'\n'"Click to turn off, e.g. on a metered connection."
  fi
  jq -nc --arg state "$state" --arg tooltip "$tooltip" '{
      available: true,
      state: $state,
      icon: (if $state == "off" then "󰒎" else "󰒍" end),
      text: ({off: "off", on: "on", inuse: "in use"}[$state]),
      tooltip: $tooltip
    }'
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

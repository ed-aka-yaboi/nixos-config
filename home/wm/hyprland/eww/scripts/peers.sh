# Whether this machine uses the other hosts (system/nix-peers.nix): remote
# builds and downloads from their Nix caches. Turn it off to save a metered
# connection. Claude Code session links stay up either way; they are small.
#
#   peers status   one line of JSON for the bar: {available, state, icon,
#                  text, tooltip}; state is "off", "on" (allowed, nothing
#                  moving) or "inuse" (a remote build or a download from a
#                  peer's cache is running right now) or "offline" (allowed,
#                  but Tailscale sees none of them). text says which: "local
#                  only", "metered", the peers online, or "<peer> offline"
#   peers toggle   switch it on/off

# On a metered connection nix-peer-metered (system/nix-peers.nix) switches it
# off by itself, writing "metered" in the flag file, and on again afterwards.

flag=/var/lib/nix-peer-use/off
builders=/run/nix-peer-builders
read -ra peers <<<"${PEERS:-}" # the other hosts, from default.nix

status() {
  if [[ ! -d ${flag%/*} ]]; then
    jq -nc '{available: false, state: "off", icon: "", text: "", tooltip: ""}'
    return
  fi
  local state tooltip text online use host procs units building=false downloading=false
  if [[ -e $flag ]]; then
    state=off
    if [[ $(cat "$flag" 2>/dev/null) == metered ]]; then
      text="metered"
      tooltip="Off by itself, because this connection is metered. Back on when it isn't."
    else
      text="local only"
      tooltip="Off: builds and downloads stay on this machine"
    fi
  else
    online=$(tailscale status --json 2>/dev/null | jq -r '
      [.Peer[]? | select(.Online) | .HostName | ascii_downcase]
      | map(select(IN($ARGS.positional[]))) | join(" ")' --args "${peers[@]}") || online=""
    text=$online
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
    elif [[ -z $online ]]; then
      state=offline
      text="${peers[*]} offline"
      tooltip="On, but Tailscale can't see the other machines: everything is built and downloaded here"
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
  fi
  jq -nc --arg state "$state" --arg tooltip "$tooltip" --arg text "$text" '{
      available: true,
      state: $state,
      icon: (if $state == "off" then "󰒎" else "󰒍" end),
      text: $text,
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

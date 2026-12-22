# The work sessions running on every host (home/work-sessions), for the bar.
#
#   sessions watch              a line of JSON whenever something changes:
#                               {count, waiting, sessions: [{host, project,
#                               windows, open, bell, args}], notes: [TEXT]}.
#                               bell: a terminal in it rang the bell and hasn't
#                               been looked at since. notes: hosts that can't
#                               be asked, and why. args: "HOST PROJECT", quoted
#                               for a shell.
#   sessions open HOST PROJECT  its window (the one already open, if any)
#   sessions pick               the picker (Super+P)
#
# Each host is one long-lived `work-host watch`, over ssh for the others, so
# nothing is asked again and again. $HOSTS and $THIS_HOST come from
# default.nix, $WORK is `work` in the profile.

# host lines -> {host, note, sessions}
to_json() { # HOST
  jq -Rnc --unbuffered --arg host "$1" '
    foreach (inputs | split("\t")) as $l ({rows: [], out: null};
      if $l[0] == "live" then
        .out = null
        | .rows += [{
            host: $host, project: $l[1], windows: ($l[2] | tonumber),
            open: ($l[3] != "0"), bell: ($l[4] != "0"),
            args: ([$host, $l[1]] | map(@sh) | join(" "))
          }]
      elif $l[0] == "end" then .out = {host: $host, note: "", sessions: .rows} | .rows = []
      else .out = null end;
      .out // empty)'
}

gone() { # HOST NOTE
  jq -nc --arg host "$1" --arg note "$2" '{$host, $note, sessions: []}'
}

follow() { # HOST
  local host=$1 rc
  while :; do
    rc=0
    if [[ $host == "$THIS_HOST" ]]; then
      work-host watch 2>/dev/null | to_json "$host" || rc=$?
    else
      ssh -n -o BatchMode=yes -o ConnectTimeout=10 -o ServerAliveInterval=15 -o ServerAliveCountMax=2 \
        "ts.$host" work-host watch 2>/dev/null | to_json "$host" || rc=$?
    fi
    case $rc in
      2) # it doesn't know `watch`
        gone "$host" "$host needs updating (update-$host)"
        sleep 300
        ;;
      *)
        gone "$host" "$host is offline"
        sleep 30
        ;;
    esac
  done
}

terminal() {
  uwsm app -- ghostty --class=work.picker --title=work --gtk-single-instance=false -e "$WORK" "$@" \
    >/dev/null 2>&1 &
}

case ${1:-} in
  watch)
    read -ra machines <<<"$HOSTS"
    for host in "${machines[@]}"; do follow "$host" & done | jq -nc --unbuffered '
      foreach inputs as $h ({}; .[$h.host] = $h;
        [.[].sessions[]] as $all
        | {
            count: ($all | length),
            waiting: ($all | map(select(.bell)) | length),
            sessions: ($all | sort_by([(.bell | not), .host, .project])),
            notes: [.[].note | select(. != "")]
          })'
    ;;
  open)
    (($# == 3)) || { echo "usage: sessions open HOST PROJECT" >&2; exit 2; }
    terminal "$2" "$3"
    ;;
  pick) terminal ;;
  *) echo "usage: sessions watch|open HOST PROJECT|pick" >&2; exit 2 ;;
esac

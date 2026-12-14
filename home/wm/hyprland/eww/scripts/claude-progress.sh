# Progress bars for long-running work (builds, downloads, test runs), shown
# on the bar of every AI master (flake.nix's aiMasters), whichever host the
# work runs on. Mainly for Claude sessions; anyone may call it.
#
#   claude-progress start [--total N] [--owner PID] NAME
#       Registers a task and prints its ID. It stays up until `done` or
#       `fail`, or until its owner exits. The owner is the Claude Code
#       session that ran this (else the calling shell), so a session that
#       ends doesn't leave its bars behind. A task nobody has updated for
#       2 hours is ended too.
#   claude-progress set ID PROGRESS [TEXT]
#       PROGRESS is N (out of the total), N/M, P% or - (unchanged). TEXT
#       replaces the status line under the bar.
#   claude-progress done ID [TEXT]
#   claude-progress fail ID [TEXT]
#   claude-progress run [--name NAME] [--total N] [--match ERE] -- CMD...
#       Runs CMD as a task and exits with its status. Its output passes
#       through (stderr merged into stdout) and its last line is the status
#       line. With --match, lines matching ERE set the progress: one group is
#       N out of --total (or a percentage, without --total), two groups are N
#       and M. TERM and HUP are passed on to CMD; Ctrl-C reaches it directly.
#       Output goes on a line at a time (a line ends at \n or \r), so a
#       prompt without a newline shows only once it's answered.
#   claude-progress list
#       This host's own tasks, as JSON.
#
# How it travels: each host keeps its tasks in own/, and after every change
# sends the whole set (a snapshot) to each master. A master keeps the latest
# snapshot per host in board/, which the bar watches (watch list|levels). A
# service runs `sync` every minute: it ends tasks whose owner is gone, drops
# finished ones, and resends, so a master that was asleep catches up. A
# master forgets another host it hasn't heard from in a while (it went to
# sleep with tasks up). After a change, snapshots to other hosts go over
# `ssh ts.<master>` in the background, one at a time per master, so a master
# that is asleep never slows the caller down; `sync` sends in the foreground.
#
# Internal: _receive (a master taking a host's snapshot on stdin),
# _push MASTER, sync [--loop], watch list|levels.

dir="${XDG_RUNTIME_DIR:-/nonexistent}/claude-progress"
own="$dir/own"
board="$dir/board"
if ! mkdir -p "$own" "$board" 2>/dev/null || ! chmod 700 "$dir" 2>/dev/null; then
  # the bar is a nicety: `run` still runs its command
  if [[ ${1:-} == run ]]; then
    shift
    while [[ $# -gt 0 ]]; do
      case $1 in
        --name | --total | --match) shift 2 || break ;;
        --) shift; break ;;
        *) break ;;
      esac
    done
    if [[ $# -ge 1 ]]; then
      echo "claude-progress: can't use $dir; running without a progress bar" >&2
      exec "$@"
    fi
  fi
  echo "claude-progress: can't create $dir" >&2
  exit 1
fi

host=${THIS_HOST:?}
read -ra masters <<<"${AI_MASTERS:-}"

keep_done=30       # s a finished task stays on the bar
keep_failed=600    # s a failed one does
stale_after=7200   # s a task started with `start` may go without an update
host_timeout=180   # s a master keeps another host's tasks without hearing from it
throttle=2         # s between updates from `run`
tick=5             # s between redraws of the elapsed times, while tasks run
idle_tick=60       # and otherwise
cells=40           # meter width in the dropdown
bar_cells=8        # and on the bar
max_tasks=50       # per host, on a master

printf -v now '%(%s)T' -1

usage() {
  sed -n '/^#   claude-progress start/,/^# How it travels/{/^# How/d;s/^# \{0,3\}//;p}' "$0" >&2
  exit 2
}
die() {
  echo "claude-progress: $*" >&2
  exit 1
}
is_num() { [[ $1 =~ ^[0-9]+([.][0-9]+)?$ ]]; }
valid_id() { [[ $1 =~ ^[A-Za-z0-9-]+$ ]] || die "bad task id: $1"; }
need_arg() { [[ $2 -ge 2 ]] || die "$1 needs a value"; }

# Start time of PID (field 22 of /proc/PID/stat), so a reused PID isn't
# mistaken for the owner. Fails if PID is gone.
proc_start() {
  local stat f
  stat=$(cat "/proc/$1/stat" 2>/dev/null) || return 1
  read -ra f <<<"${stat##*) }" # fields from 3 on
  printf '%s\n' "${f[19]}"
}
proc_parent() {
  local stat f
  stat=$(cat "/proc/$1/stat" 2>/dev/null) || return 1
  read -ra f <<<"${stat##*) }"
  printf '%s\n' "${f[1]}"
}

# Sets found_owner and session: the nearest Claude Code session above us and
# its project, else our caller. A session is a process with an entry in
# ~/.claude/sessions whose procStart is that process's start time (entries of
# sessions that died stay behind, and their PIDs get reused).
find_owner() {
  local p=$PPID entry started
  session=""
  while ((p > 1)); do
    entry=$HOME/.claude/sessions/$p.json
    if [[ -e $entry ]]; then
      started=$(proc_start "$p" || true)
      if [[ -n $started && $(jq -r '.procStart // "" | tostring' "$entry" 2>/dev/null || true) == "$started" ]]; then
        found_owner=$p
        session=$(jq -r '.cwd // "" | split("/") | last // ""' "$entry" 2>/dev/null || true)
        return
      fi
    fi
    p=$(proc_parent "$p") || break
  done
  found_owner=$PPID
}

# File descriptors: 8 locks own/, 9 a master's sender, 6 board/; `run` uses
# 3 (CMD's output), 4 (our stdin) and 7 (our stdout).

# Every change to own/ (and every read of it for a snapshot) holds this.
lock_own() {
  exec 8>"$dir/own.lock"
  flock -w 10 8 || die "own/ is locked"
}
unlock_own() { flock -u 8; }

# The tasks in own/ as one snapshot: {host, seq, now, tasks}. seq orders
# snapshots that reach a master out of order; now lets it correct for clock
# skew between the hosts.
snapshot() {
  local seq files
  lock_own
  seq=$(date +%s%6N) # microseconds: exact in jq's doubles
  printf -v now '%(%s)T' -1
  files=("$own"/*.json)
  if [[ -e ${files[0]} ]]; then
    jq -cs --arg host "$host" --argjson seq "$seq" --argjson now "$now" \
      '{host: $host, seq: $seq, now: $now, tasks: .}' "${files[@]}"
  else
    jq -cn --arg host "$host" --argjson seq "$seq" --argjson now "$now" \
      '{host: $host, seq: $seq, now: $now, tasks: []}'
  fi
  unlock_own
}

# On a master: keep a host's snapshot (stdin) unless a newer one is there.
# Everything in it is normalised (types, lengths, no control characters), so
# a bad snapshot can't break the bar. Times are moved onto this host's clock.
# With --remote (it came over ssh), it may not claim to be from this host.
receive() {
  local snap from seq cur cur_seen remote=""
  if [[ ${1:-} == --remote ]]; then remote=1; fi
  printf -v now '%(%s)T' -1
  snap=$(jq -cn --argjson now "$now" --argjson max "$max_tasks" '
    def str($n): if type == "string" then gsub("[[:cntrl:]]"; " ") | .[:$n] else "" end;
    def num: if type == "number" and (isinfinite | not) and (isnan | not) then . else null end;
    [inputs] | if length == 1 then .[0] else error("not one snapshot") end
    | objects
    | (.host | str(64)) as $h
    | ((.now | num) // $now) as $then
    | ($now - $then) as $skew
    | {host: $h, seen: $now,
       seq: ((.seq | num) // 0 | if . < 0 or . > 9e15 then 0 else floor end),
       tasks: [.tasks[]? | objects | {
         id: (.id | str(100)), host: $h,
         name: (.name | str(80)), session: (.session | str(60)),
         done: (.done | num), total: (.total | num),
         pct: (.pct | num | if . == null then null elif . < 0 then 0 elif . > 100 then 100 else . end),
         text: (.text | str(160)),
         state: (if .state == "done" or .state == "failed" then .state else "running" end),
         started: (((.started | num) // $then) + $skew),
         ended: (.ended | num | if . == null then null else . + $skew end)}
       | select(.id | test("^[A-Za-z0-9-]+$"))][:$max]}') || die "bad snapshot"
  IFS=$'\t' read -r seq from < <(jq -r '[(.seq | floor), .host] | @tsv' <<<"$snap")
  [[ ${from:-} =~ ^[A-Za-z0-9-]+$ ]] || die "bad host name: ${from:-}"
  if [[ -n $remote && $from == "$host" ]]; then die "a snapshot from elsewhere claims to be from $host"; fi
  exec 6>"$board/.lock"
  flock -w 10 6 || die "board/ is locked"
  IFS=$'\t' read -r cur cur_seen < <(jq -r '[(.seq // 0 | floor), (.seen // 0)] | @tsv' \
    "$board/$from.json" 2>/dev/null || printf '0\t0\n')
  # newer, or the one there is old enough that ordering no longer matters
  # (a host whose clock went back would otherwise be ignored until reboot)
  if ((seq > cur || now - cur_seen > 5)); then
    printf '%s\n' "$snap" >"$board/.$from.tmp"
    mv "$board/.$from.tmp" "$board/$from.json"
  fi
  flock -u 6
}

# Send the current snapshot to master M over ssh. One sender per master; a
# change made while it is sending marks it dirty and it sends again, so the
# last change always gets there. On failure the mark stays, for the next
# change or `sync`. The last error is kept in push-M.err.
push_remote() {
  local m=$1 snap
  local -a ssh_opts=(-o BatchMode=yes -o ConnectTimeout=10
    -o ControlMaster=auto -o "ControlPath=$dir/ssh-%C" -o ControlPersist=10m
    -o ServerAliveInterval=15 -o ServerAliveCountMax=2)
  exec 9>"$dir/push-$m.lock"
  while :; do
    flock -n 9 || return 0 # a sender is running; it will see the mark
    while [[ -e $dir/dirty-$m ]]; do
      rm -f "$dir/dirty-$m"
      if ! snap=$(snapshot) ||
        ! timeout 60 ssh "${ssh_opts[@]}" "ts.$m" claude-progress _receive --remote \
          <<<"$snap" 2>"$dir/push-$m.err"; then
        touch "$dir/dirty-$m"
        cat "$dir/push-$m.err" >&2
        flock -u 9 # sync's loop lives on: let the next change try
        return 1
      fi
    done
    flock -u 9
    [[ -e $dir/dirty-$m ]] || return 0
  done
}

# After a change: hand the snapshot to every master. Never fails the caller:
# a master that missed it gets it from the next change or `sync`. With
# --wait, other masters are sent to in the foreground.
push() {
  local m wait="" snap
  if [[ ${1:-} == --wait ]]; then wait=1; fi
  for m in "${masters[@]}"; do
    if [[ $m == "$host" ]]; then
      if snap=$(snapshot); then
        (receive <<<"$snap") || true
      fi
    else
      touch "$dir/dirty-$m"
      if [[ -n $wait ]]; then
        push_remote "$m" || true
      else
        # (env: run's output filter ignores TERM and HUP, and so would we)
        setsid -f env --default-signal=TERM,HUP "$0" _push "$m" \
          </dev/null >/dev/null 2>&1 3>&- 4<&- 6>&- 7>&- 8>&- 9>&- || true
      fi
    fi
  done
}

# End tasks whose owner is gone (or that went stale); drop finished ones past
# their time. Prints "changed" if it did anything.
reap() {
  local f id state owner owner_start ended updated kind changed="" why
  local -a files
  lock_own
  # left by a writer that was killed
  find "$own" -name '*.tmp' -mmin +1 -delete 2>/dev/null || true
  files=("$own"/*.json)
  if [[ ! -e ${files[0]} ]]; then
    unlock_own
    return 0
  fi
  while IFS=$'\t' read -r id state owner owner_start ended updated kind; do
    [[ $id =~ ^[A-Za-z0-9-]+$ ]] || continue
    f="$own/$id.json"
    case $state in
      running)
        why=""
        if [[ $(proc_start "$owner" || true) != "$owner_start" ]]; then
          why="stopped: the session or command that ran it exited"
        elif [[ $kind != run ]] && ((now - updated > stale_after)); then
          why="stopped: no update for $((stale_after / 3600))h"
        fi
        if [[ -n $why ]]; then
          if jq --argjson now "$now" --arg why "$why" \
            '.state = "failed" | .ended = $now | .text = $why' "$f" >"$f.tmp"; then
            mv "$f.tmp" "$f"
          else
            rm -f "$f.tmp" "$f"
          fi
          changed=1
        fi
        ;;
      done)
        if ((now - ended > keep_done)); then rm -f "$f"; changed=1; fi
        ;;
      *)
        if ((now - ended > keep_failed)); then rm -f "$f"; changed=1; fi
        ;;
    esac
  done < <(jq -r '[.id, .state, .owner, .owner_start, (.ended // 0),
      (.updated // .started), (.kind // "")] | @tsv' "${files[@]}")
  unlock_own
  if [[ -n $changed ]]; then echo changed; fi
}

# Lock own/ and set file to task ID's file, which must still be running.
# The caller writes $file.tmp with jq and passes write_task jq's status.
open_task() {
  local id=$1 state
  valid_id "$id"
  file="$own/$id.json"
  lock_own
  if [[ ! -e $file ]]; then
    unlock_own
    die "no task $id on $host (finished a while ago, or started on another host)"
  fi
  state=$(jq -r '.state // ""' "$file" 2>/dev/null || true)
  if [[ $state != running ]]; then
    unlock_own
    die "task $id has finished already ($state)"
  fi
}
write_task() { # JQ_STATUS: moves $file.tmp into place, or fails having changed nothing
  if [[ $1 == 0 && -s $file.tmp ]]; then
    mv "$file.tmp" "$file"
    unlock_own
  else
    rm -f "$file.tmp"
    unlock_own
    die "couldn't update task ${file##*/}"
  fi
}

start() { # [--total N] [--owner PID] [--kind KIND] NAME; prints the id
  local total=null name id owner_start kind=""
  owner="" session=""
  while [[ $# -gt 0 ]]; do
    case $1 in
      --total) need_arg "$1" $#; is_num "$2" || die "--total takes a number"; total=$2; shift 2 ;;
      --owner) need_arg "$1" $#; [[ $2 =~ ^[0-9]+$ ]] || die "--owner takes a PID"; owner=$2; shift 2 ;;
      --kind) need_arg "$1" $#; kind=$2; shift 2 ;;
      --) shift; break ;;
      -*) die "unknown option $1" ;;
      *) break ;;
    esac
  done
  [[ $# -eq 1 && -n $1 ]] || usage
  name=$1
  find_owner # for the session's name, even when --owner is given
  if [[ -z $owner ]]; then owner=$found_owner; fi
  owner_start=$(proc_start "$owner") || die "owner $owner isn't running"
  id="$host-$$-$RANDOM"
  jq -n --arg id "$id" --arg host "$host" --arg name "$name" --arg session "$session" \
    --argjson total "$total" --argjson now "$now" --arg kind "$kind" \
    --argjson owner "$owner" --arg owner_start "$owner_start" '{
      id: $id, host: $host, name: ($name | .[:80]), session: $session,
      done: null, total: $total, pct: null, text: "",
      state: "running", started: $now, updated: $now, ended: null, kind: $kind,
      owner: $owner, owner_start: $owner_start}' >"$own/.$id.tmp" ||
    { rm -f "$own/.$id.tmp"; die "couldn't write the task"; }
  mv "$own/.$id.tmp" "$own/$id.json"
  printf '%s\n' "$id"
  push
}

set_progress() { # ID PROGRESS [TEXT]
  [[ $# -ge 2 && $# -le 3 ]] || usage
  local id=$1 prog=$2 d=null t=null p=null rc=0
  case $prog in
    -) ;;
    *%) p=${prog%\%}; is_num "$p" || die "bad progress: $prog" ;;
    */*) d=${prog%%/*}; t=${prog#*/}
         if ! is_num "$d" || ! is_num "$t"; then die "bad progress: $prog"; fi ;;
    *) d=$prog; is_num "$d" || die "bad progress: $prog" ;;
  esac
  local -a text_arg=(--arg text "")
  if [[ $# -eq 3 ]]; then text_arg=(--arg text "$3"); fi
  printf -v now '%(%s)T' -1
  open_task "$id"
  jq --argjson now "$now" --argjson d "$d" --argjson t "$t" --argjson p "$p" \
    --argjson has_text "$(($# == 3))" "${text_arg[@]}" '
    if .state != "running" then . else
      .updated = $now
      | (if $t != null then .total = $t else . end)
      | (if $d != null then .done = $d else . end)
      | (if $p != null then .pct = $p
         elif ($d != null or $t != null) and .done != null and (.total // 0) > 0
           then .pct = (.done / .total * 100)
         else . end)
      | .pct |= (if . == null then null elif . > 100 then 100 else . end)
      | (if $has_text == 1 then .text = ($text | .[:160]) else . end)
    end' "$file" >"$file.tmp" || rc=$?
  write_task "$rc"
  push
}

finish() { # [--prefix] STATE ID [TEXT]; --prefix puts TEXT before the status line
  local prefix=0 rc=0
  if [[ $1 == --prefix ]]; then prefix=1; shift; fi
  local state=$1 id=$2
  shift 2
  [[ $# -le 1 ]] || usage
  local -a text_arg=(--arg text "")
  if [[ $# -eq 1 ]]; then text_arg=(--arg text "$1"); fi
  printf -v now '%(%s)T' -1
  open_task "$id"
  jq --argjson now "$now" --arg state "$state" --argjson has_text "$#" \
    --argjson prefix "$prefix" "${text_arg[@]}" '
    if .state != "running" then . else
      .state = $state | .ended = $now | .updated = $now
      | (if $state == "done" then .pct = 100 | .done = (.total // .done) else . end)
      | (if $has_text == 0 then .
         elif $prefix == 1 and .text != "" then .text = ("\($text): \(.text)" | .[:160])
         else .text = ($text | .[:160]) end)
    end' "$file" >"$file.tmp" || rc=$?
  write_task "$rc"
  push
}

# Reads the filter's lines and publishes each one.
publisher() { # ID
  local id=$1 prog text
  while IFS=$'\t' read -r prog text; do
    (set_progress "$id" "$prog" "$text") >/dev/null 2>&1 || true
  done
}

run_cmd() { # [--name NAME] [--total N] [--match ERE] -- CMD...
  local name="" total="" re=""
  while [[ $# -gt 0 ]]; do
    case $1 in
      --name) need_arg "$1" $#; name=$2; shift 2 ;;
      --total) need_arg "$1" $#; is_num "$2" || die "--total takes a number"; total=$2; shift 2 ;;
      --match) need_arg "$1" $#; re=$2; shift 2 ;;
      --) shift; break ;;
      -*) die "unknown option $1" ;;
      *) break ;;
    esac
  done
  [[ $# -ge 1 ]] || usage
  if [[ -n $re ]]; then
    [[ $re == *"("* ]] || die "--match needs a group, e.g. '([0-9]+)/([0-9]+)'"
    # through the environment: gawk -v would process its backslashes
    RE=$re gawk 'BEGIN { match("", ENVIRON["RE"]) }' 2>/dev/null || die "--match: not a valid ERE: $re"
  fi
  if [[ -z $name ]]; then name="$*"; fi

  # The bar is a nicety: if the task can't be registered (or we can't pass
  # stdin/stdout on), still run CMD.
  if [[ ! -e /proc/self/fd/0 || ! -e /proc/self/fd/1 ]]; then exec "$@"; fi
  local -a start_args=(--owner "$$" --kind run)
  if [[ -n $total ]]; then start_args+=(--total "$total"); fi
  if ! run_id=$(start "${start_args[@]}" -- "$name" 2>/dev/null) || [[ -z $run_id ]]; then
    echo "claude-progress: couldn't register the task; running without a progress bar" >&2
    exec "$@"
  fi
  # anything but the finish below (the wrapper dying) fails the task
  trap '(finish failed "$run_id" "interrupted") >/dev/null 2>&1 || true' EXIT

  # CMD -> fd 3 -> filter (passes output on to fd 7, our stdout) -> publisher
  local filter_pid child status rc i
  exec 7>&1 4<&0
  # The output filter, in gawk so a chatty or long-lined command runs at
  # full speed. It passes every line through to fd 7 as it arrives and
  # prints "PROGRESS<TAB>LAST LINE" at most every $throttle seconds, and
  # after $throttle seconds of quiet if something changed since.
  # The filter ignores TERM and HUP: a signal to our whole process group
  # (timeout(1), a hangup, systemd stopping a unit) must leave it to pass on
  # what CMD prints while it shuts down.
  exec 3> >(trap '' TERM HUP; RE=$re LC_ALL=C gawk -v total="$total" -v throttle="$throttle" '
    function isnum(s) { return s ~ /^[0-9]+([.][0-9]+)?$/ }
    function take(l,   seg, m) {
      seg = length(l) > 1024 ? substr(l, length(l) - 1023) : l
      gsub(/\033\[[0-9;?]*[A-Za-z]/, "", seg)
      gsub(/\033/, "", seg)
      gsub(/[[:cntrl:]]/, " ", seg)
      if (seg !~ /[^[:space:]]/) return
      last = seg
      pending = 1
      if (re != "" && match(seg, re, m)) {
        if ((2 in m) && m[2] != "") {
          if (isnum(m[1]) && isnum(m[2])) prog = m[1] "/" m[2]
        } else if ((1 in m) && isnum(m[1])) {
          prog = total != "" ? m[1] : m[1] "%"
        }
      }
    }
    function emit() {
      print prog "\t" substr(last, 1, 160)
      fflush("/dev/stdout")
      sent = systime()
      pending = 0
    }
    BEGIN {
      re = ENVIRON["RE"]
      RS = "[\r\n]" # a line redrawn with \r (a download) counts each time
      PROCINFO["-", "READ_TIMEOUT"] = throttle * 1000
      PROCINFO["-", "RETRY"] = 1
      prog = "-"
      for (;;) {
        r = (getline line)
        if (r > 0) {
          printf "%s%s", line, RT > "/dev/fd/7"
          fflush("/dev/fd/7")
          take(line)
          if (pending && systime() - sent >= throttle) emit()
        } else if (r == -2) {
          if (pending) emit()
        } else break
      }
      if (pending) emit()
    }' 4<&- 2>/dev/null | publisher "$run_id" 4<&- 7>&-)
  filter_pid=$!
  # In the background, so a signal to us can be passed on. A background
  # command starts with Ctrl-C ignored and stdin from /dev/null; undo both.
  env --default-signal=INT,QUIT "$@" <&4 >&3 2>&1 3>&- 4<&- 7>&- &
  child=$!
  exec 3>&- 4<&- 7>&-
  trap 'kill -TERM "$child" 2>/dev/null || true' TERM
  trap 'kill -HUP "$child" 2>/dev/null || true' HUP
  # Ctrl-C reaches the child itself (same process group); passing INT on
  # too would make it a double Ctrl-C, which some programs take as "force".
  # So an INT sent to us alone isn't passed on.
  trap ':' INT

  while :; do
    rc=0
    wait "$child" || rc=$?
    # a trapped signal interrupts wait (> 128) with the child still there
    if ((rc > 128)) && kill -0 "$child" 2>/dev/null; then continue; fi
    status=$rc
    break
  done
  trap - TERM HUP INT

  # Let the filter drain and publish its last line; don't wait on it for
  # long, in case something CMD left behind still holds its output.
  for ((i = 0; i < 40; i++)); do
    kill -0 "$filter_pid" 2>/dev/null || break
    sleep 0.05
  done

  trap - EXIT
  # in subshells: a failure here (task gone, lock held) mustn't replace
  # CMD's status
  if ((status == 0)); then
    (finish "done" "$run_id") >/dev/null 2>&1 || true
  elif ((status == 130 || status == 143 || status == 129)); then
    (finish --prefix failed "$run_id" "interrupted") >/dev/null 2>&1 || true
  else
    (finish --prefix failed "$run_id" "exit $status") >/dev/null 2>&1 || true
  fi
  exit "$status"
}

# What the bar shows on a master: tasks from every host heard from lately
# (this host always), oldest first. Finished ones stay a little while.
view() {
  local -a files=("$board"/*.json)
  [[ -e ${files[0]} ]] || { echo '[]'; return; }
  jq -cs --arg here "$host" --argjson now "$now" --argjson ht "$host_timeout" \
    --argjson kd "$keep_done" --argjson kf "$keep_failed" '
    [.[] | try (objects
       | select(.host == $here or $now - (.seen // 0) < $ht) | .tasks[]
       | select(.state == "running"
           or $now - (.ended // $now) < (if .state == "done" then $kd else $kf end)))
     catch empty]
    | sort_by(.started, .id)' "${files[@]}"
}

# eww unescapes label text: a backslash must be doubled to show as one.
jq_esc='def esc: gsub("\\\\"; "\\\\");'

# The rows, which change only when a task comes or goes (eww rebuilds every
# row of a (for ...) whenever its list changes).
view_list() { # stdin: view
  jq -c --arg here "$host" "$jq_esc"' map({id, name: (.name | esc),
    tag: ([.session, (if .host == $here then empty else .host end)]
          | map(select(. != "")) | join("@") | esc)})'
}

# Everything that moves: per-task meters and the bar's summary.
view_levels() { # stdin: view
  jq -c --argjson now "$now" --argjson cells "$cells" --argjson bar_cells "$bar_cells" "$jq_esc"'
    def dur: floor | if . < 0 then 0 else . end
      | if . < 60 then "\(.)s"
        elif . < 3600 then "\(. / 60 | floor)m \(. % 60)s"
        else "\(. / 3600 | floor)h \(. % 3600 / 60 | floor)m" end;
    def cells($n; $c): [range($n)] | map($c) | join("");
    def meter($pct; $n): ($pct / 100 * $n | round | [., $n] | min) as $k
      | {fill: cells($k; "━"), empty: cells($n - $k; "─")};
    def num: if . == floor then tostring else (. * 10 | round / 10 | tostring) end;
    (map(select(.state == "running"))) as $run
    | (map(select(.state == "failed")) | length) as $failed
    | ($run | map(.pct | numbers)) as $pcts
    # an average only when every running task has a percentage
    | (if ($pcts | length) > 0 and ($pcts | length) == ($run | length)
       then ($pcts | add / length) else null end) as $avg
    | {
        count: length,
        summary: ({
          state: (if ($run | length) > 0 then "running"
                  elif $failed > 0 then "failed" else "done" end),
          icon: (if ($run | length) > 0 then "󰔟"
                 elif $failed > 0 then "󰅚" else "󰄬" end),
          text: ((if ($run | length) == 0 then
                   (if $failed > 0 then "failed" else "done" end)
                 elif ($run | length) == 1 then
                   ($run[0] | if .pct != null then "\(.pct | round)%" else ($now - .started | dur) end)
                 else "\($run | length)" + (if $avg != null then " · \($avg | round)%" else " running" end) end)
                + (if ($run | length) > 0 and $failed > 0 then " · \($failed) failed" else "" end))
        } + (if $avg != null then meter($avg; $bar_cells)
             else {fill: "", empty: ""} end)),
        tasks: (map({key: .id, value: ({
          state,
          right: (if .state == "done" then "done"
                  elif .state == "failed" then "failed"
                  elif .pct != null then "\(.pct | round)%"
                  else "" end),
          text: ([(if .done != null and .total != null then "\(.done | num)/\(.total | num)" else empty end),
                  ((.ended // $now) - .started | dur),
                  (if .text != "" then .text else empty end)] | join(" · ") | esc)
        } + (if .pct != null then meter(.pct; $cells)
             elif .state == "running" then {fill: "", empty: cells($cells; "┄")}
             else meter(100; $cells) end))}) | from_entries)
      }'
}

watch() { # list|levels; prints the view whenever it changes
  local kind=$1 last="" cur v rc wait_s=$tick
  emit() {
    printf -v now '%(%s)T' -1
    v=$(view) || return 0
    cur=$("view_$kind" <<<"$v") || return 0
    if [[ $cur != "$last" ]]; then
      printf '%s\n' "$cur"
      last=$cur
    fi
    # look again soon while anything is up (elapsed times, finished tasks
    # leaving), rarely otherwise
    if [[ $v != "[]" ]]; then wait_s=$tick; else wait_s=$idle_tick; fi
  }
  emit
  while :; do
    while :; do
      if IFS= read -r -t "$wait_s" _; then
        :
      else
        rc=$?
        ((rc > 128)) || break # inotifywait died: start it again
      fi
      emit
    done < <(inotifywait -m -q -e moved_to,delete "$board")
    sleep 1
    emit
  done
}

# Resend while there is something to show, once more after the last task
# goes (so the masters clear it now rather than at the host timeout), and
# whenever a send failed.
sync_once() {
  local changed f m files dirty
  changed=$(reap)
  for f in "$dir"/dirty-*; do # marks for hosts that are no longer masters
    [[ -e $f ]] || continue
    m=${f##*/dirty-}
    [[ " ${masters[*]} " == *" $m "* ]] || rm -f "$f"
  done
  files=("$own"/*.json)
  dirty=("$dir"/dirty-*)
  if [[ -e ${files[0]} || -n $changed || -e $dir/shown || -e ${dirty[0]} ]]; then
    push --wait
    if [[ -e ${files[0]} ]]; then touch "$dir/shown"; else rm -f "$dir/shown"; fi
  fi
}

case ${1:-} in
  start) shift; start "$@" ;;
  set) shift; set_progress "$@" ;;
  done) shift; [[ $# -ge 1 ]] || usage; finish "done" "$@" ;;
  fail) shift; [[ $# -ge 1 ]] || usage; finish failed "$@" ;;
  run) shift; run_cmd "$@" ;;
  list)
    lock_own
    files=("$own"/*.json)
    if [[ -e ${files[0]} ]]; then jq -s . "${files[@]}"; else echo '[]'; fi
    unlock_own
    ;;
  sync)
    # --loop: every minute, for good (the claude-progress-sync service)
    while :; do
      printf -v now '%(%s)T' -1
      sync_once || true
      [[ ${2:-} == --loop ]] || break
      sleep 60
    done
    ;;
  _receive) shift; receive "$@" ;;
  _push) [[ $# -eq 2 ]] || usage; push_remote "$2" ;;
  watch)
    case ${2:-} in
      list | levels) watch "$2" ;;
      *) usage ;;
    esac
    ;;
  *) usage ;;
esac

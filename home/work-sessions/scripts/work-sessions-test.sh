# work-sessions-test: work-host and work-pane against a real tmux server, run
# at nix build time (see ../default.nix); a failure fails the rebuild.
#
# What they read back from tmux is the point: stand-ins don't show how tmux
# prints things. In a locale that isn't UTF-8 (set here), tmux replaces every
# non-printable byte of its output with "_", which once made every lookup of
# a session miss. So this goes the whole way round: start sessions, find
# them again, move terminals between workspaces and the scratchpad.
#
# Runs in the current directory, with its own home and runtime directory.

export HOME=$PWD/home XDG_RUNTIME_DIR=$PWD/rt LC_ALL=C LANG=C TERM=xterm-256color
unset TMUX
mkdir -p "$HOME/work/my proj" "$HOME/work/dots.and-dash" "$XDG_RUNTIME_DIR"
chmod 700 "$XDG_RUNTIME_DIR"

tm() { tmux -u -S "$XDG_RUNTIME_DIR/work-sessions/tmux.sock" "$@"; }
fail() {
  echo "work-sessions-test: $*" >&2
  tm list-sessions -F '  session #{session_id} #{session_name} project=[#{@work_project}] parent=[#{@work_parent}]' >&2 || true
  exit 1
}
# attach needs a terminal: script(1) gives it one, in the background
attach() {
  script -qefc "$(printf '%q ' "$WORK_HOST" attach "$@")" /dev/null >/dev/null 2>&1 &
}
# COMMAND...: until it succeeds, for up to 10 seconds
eventually() {
  local _
  for _ in $(seq 100); do
    if "$@"; then return 0; fi
    sleep 0.1
  done
  return 1
}
listed() {
  local list
  list=$("$WORK_HOST" list)
  grep -qxF "$1" <<<"$list"
}
sessions() { tm list-sessions -F '#{session_id}' | wc -l; }
# where PANE is: "SESSION WINDOW"
place() { tm display-message -p -t "$1" '#{session_id} #{window_index}'; }

# --- sessions --------------------------------------------------------------------

list=$("$WORK_HOST" list)
[[ $list == stamp$'\t'* ]] || fail "list doesn't start with the stamp: $list"
listed $'idle\tmy proj' || fail "list misses an idle project: $list"
listed $'idle\tdots.and-dash' || fail "list misses an idle project: $list"

attach "my proj"
eventually listed $'live\tmy proj\t1\t1' || fail "the new session isn't listed as live: $("$WORK_HOST" list)"

# found again, not started a second time
attach --reattach "my proj"
eventually listed $'live\tmy proj\t1\t2' || fail "attaching again didn't find the session: $("$WORK_HOST" list)"
attach "my proj"
eventually listed $'live\tmy proj\t1\t3' || fail "a third attach didn't find the session: $("$WORK_HOST" list)"
[[ $(sessions) == 1 ]] || fail "attaching again made another session"

status=0
"$WORK_HOST" attach --reattach "not running" || status=$?
[[ $status == 3 ]] || fail "--reattach to a project that isn't running: exit $status, not 3"

# a name with a dot gets a session name tmux accepts, and is still found
attach "dots.and-dash"
eventually listed $'live\tdots.and-dash\t1\t1' || fail "a dotted project isn't listed as live: $("$WORK_HOST" list)"
attach --reattach "dots.and-dash"
eventually listed $'live\tdots.and-dash\t1\t2' || fail "a dotted project wasn't found again"
[[ $(sessions) == 2 ]] || fail "expected two sessions"

# names tmux would misread never reach it
for name in 'semi;' 'for#{mat}' '.hidden' '-dash' 'a/b' ''; do
  if "$WORK_HOST" attach "$name" 2>/dev/null; then fail "accepted the project name '$name'"; fi
done
[[ $(sessions) == 2 && ! -e "$HOME/work/semi;" ]] || fail "a refused name left something behind"

# --- terminals -------------------------------------------------------------------

session=$(tm list-sessions -F '#{session_id}' -f '#{==:#{@work_project},my proj}')
[[ -n $session ]] || fail "can't find the session by its project"
first=$(tm list-panes -t "$session" -F '#{pane_id}')
second=$(tm split-window -v -P -F '#{pane_id}' -t "$first")

# toggle-split: stacked becomes side by side
[[ $(tm display-message -p -t "$second" '#{pane_left}') == 0 ]] || fail "the split isn't stacked to begin with"
"$WORK_PANE" toggle-split "$second"
[[ $(tm display-message -p -t "$second" '#{pane_left}') != 0 ]] || fail "toggle-split didn't flip the split"

# to a workspace that doesn't exist yet, and to one that does
"$WORK_PANE" to-workspace 3 "$second"
[[ $(place "$second") == "$session 3" ]] || fail "to-workspace 3 left the terminal at $(place "$second")"
"$WORK_PANE" to-workspace 1 "$second"
[[ $(place "$second") == "$session 1" ]] || fail "to-workspace 1 left the terminal at $(place "$second")"

# into the scratchpad, and out of it to a workspace of its session
"$WORK_PANE" scratch send "$second"
scratch=$(tm display-message -p -t "$second" '#{session_id}')
[[ $scratch != "$session" ]] || fail "scratch send left the terminal in its session"
[[ $(tm display-message -p -t "$second" '#{@work_parent}') == "$session" ]] || fail "the scratchpad doesn't name its session"
listed $'live\tmy proj\t1\t3' || fail "the scratchpad shows up in the list: $("$WORK_HOST" list)"
"$WORK_PANE" to-workspace 5 "$second"
[[ $(place "$second") == "$session 5" ]] || fail "out of the scratchpad, the terminal is at $(place "$second")"

# a second terminal joins the scratchpad that exists; it ends with its session
third=$(tm split-window -P -F '#{pane_id}' -t "$first")
"$WORK_PANE" scratch send "$second"
"$WORK_PANE" scratch send "$third"
[[ $(tm display-message -p -t "$third" '#{session_id}') == "$(tm display-message -p -t "$second" '#{session_id}')" ]] \
  || fail "the second terminal sent to the scratchpad made another one"
[[ $(sessions) == 3 ]] || fail "expected two sessions and a scratchpad"

# --- who is looking ---------------------------------------------------------------

# as if run in PANE's terminal
in_pane() {
  local pane=$1
  shift
  TMUX="$XDG_RUNTIME_DIR/work-sessions/tmux.sock,1,0" TMUX_PANE=$pane "$WORK_HOST" "$@"
}
status=0
"$WORK_HOST" clients >/dev/null 2>&1 || status=$?
[[ $status == 3 ]] || fail "clients outside a work session: exit $status, not 3"
[[ $(in_pane "$first" here) == "my proj" ]] || fail "here: $(in_pane "$first" here)"
[[ $(in_pane "$third" here) == "my proj" ]] || fail "here, from the scratchpad: $(in_pane "$third" here)"
[[ $(in_pane "$first" clients) == "$(uname -n)" ]] || fail "clients: $(in_pane "$first" clients)"
attach --client faraway "my proj"
far() { grep -qxF faraway <<<"$(in_pane "$first" clients)"; }
eventually far || fail "a client attached from another machine isn't listed: $(in_pane "$first" clients)"
[[ $(in_pane "$third" clients) == "$(in_pane "$first" clients)" ]] || fail "the scratchpad sees other clients"
# wait-client: clients already attached, sitting idle, don't count; a new
# one does (one used again does too; not tested here)
waitfile=$PWD/waited
( in_pane "$first" wait-client >"$waitfile" ) &
waiter=$!
sleep 1
kill -0 "$waiter" 2>/dev/null || fail "wait-client returned for clients already attached: $(cat "$waitfile")"
attach --client newcomer "my proj"
waited_done() { ! kill -0 "$waiter" 2>/dev/null; }
eventually waited_done || { kill "$waiter"; fail "wait-client missed a new client"; }
[[ $(cat "$waitfile") == newcomer ]] || fail "wait-client: $(cat "$waitfile")"

tm kill-session -t "$session"
gone() { [[ $(sessions) == 1 ]]; }
eventually gone || fail "the scratchpad outlived its session"

# --- start and stop (work shift) -------------------------------------------------

"$WORK_HOST" start "shifted in" 'echo typed >ran' || fail "start failed"
listed $'live\tshifted in\t1\t0' || fail "a started session isn't listed as live: $("$WORK_HOST" list)"
ran() { [[ $(cat "$HOME/work/shifted in/ran" 2>/dev/null) == typed ]]; }
eventually ran || fail "start didn't type its command into the first terminal"
if "$WORK_HOST" start "shifted in" 2>/dev/null; then fail "start accepted a project that is running"; fi
"$WORK_HOST" stop "shifted in"
listed $'idle\tshifted in' || fail "stop left the session running: $("$WORK_HOST" list)"
"$WORK_HOST" stop "shifted in" || fail "stop of a project that isn't running failed"

tm kill-server
wait
echo "work-sessions-test: ok"

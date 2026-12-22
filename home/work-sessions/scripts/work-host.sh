# work-host: a machine's side of work sessions. `work` (work.sh) runs it,
# over ssh for another machine; not meant to be typed.
#
#   list                     first "stamp<TAB>BUILD<TAB>COMMIT": this build
#                            of the session tools (its store path) and the
#                            commit ~/nixos-config is at, for work's skew
#                            warning. Then the projects: "live<TAB>NAME<TAB>
#                            WORKSPACES<TAB>ATTACHED" for each with a running
#                            session, "idle<TAB>NAME" for the other
#                            directories of ~/work, newest first.
#   watch                    for the bar: the running sessions, again whenever
#                            something changes, as "live<TAB>NAME<TAB>
#                            WORKSPACES<TAB>ATTACHED<TAB>BELLS" lines and an
#                            "end". BELLS counts the workspaces where the
#                            bell rang since they were last looked at.
#   attach [--client HOST] [--reattach] PROJECT
#                            attach this terminal to PROJECT's session,
#                            starting it (and ~/work/PROJECT) if need be.
#                            With --reattach a session that is gone is not
#                            started again: exit 3. HOST is the machine the
#                            terminal is on, for ctrl+click (work-open).
#   start PROJECT [COMMAND]  start PROJECT's session (and ~/work/PROJECT)
#                            without attaching, and type COMMAND into its
#                            first terminal. Fails if it is running already.
#                            For `work shift`, on the machine shifted to.
#   stop PROJECT             end PROJECT's session, if it is running
#   display CLIENT           the far end of work-display: a Wayland socket
#                            here whose windows appear on CLIENT's screen
#   runtime-dir              where that socket and tmux's are (and makes
#                            the directory)
#   here                     the project of the work session this terminal
#                            is in (exit 3: it isn't in one)
#   clients                  the machines attached to that session, one per
#                            line, the one used most recently first; none
#                            means nobody is looking (exit 3: not in a work
#                            session)
#   wait-client              waits until the user is back at that session:
#                            a machine attaches, or one attached is used
#                            again (a key pressed). Prints that machine.
#                            For an agent's monitor: ask its questions then.
#   _server                  start the tmux server (the work-tmux service)
#
# The tmux server is one per machine, on its own socket, with its own config
# ($WORK_TMUX_CONF); each project is a session in it, named after it, with
# the name as typed in @work_project (tmux has no dots in session names).

rt=${XDG_RUNTIME_DIR:-/run/user/$(id -u)}/work-sessions
sock=$rt/tmux.sock
# Between fields read back from tmux. Printable, because tmux turns anything
# else in its output into "_" for a client whose locale isn't UTF-8; and
# never in a project name or a tmux id.
sep=/

# -u: names come back as they are (UTF-8) whatever locale this runs in
tm() { tmux -u -S "$sock" "$@"; }
die() {
  echo "work-host: $*" >&2
  exit 1
}
server_up() { tm show-options -s exit-empty >/dev/null 2>&1; }
# this machine's colour (see default.nix), for the borders and the badge
accent() {
  local pair
  for pair in $WORK_ACCENTS; do
    if [[ ${pair%%=*} == "$(uname -n)" ]]; then
      echo "${pair#*=}"
      return
    fi
  done
  echo "$WORK_ACCENT_DEFAULT"
}
start_server() {
  mkdir -p "$rt/clients"
  chmod 700 "$rt"
  WORK_ACCENT=$(accent) tmux -u -S "$sock" -f "$WORK_TMUX_CONF" start-server
}
# The service is the usual way: the server then belongs to no login. Without
# the unit (a machine not rebuilt yet) it is started from here.
ensure_server() {
  if server_up; then return 0; fi
  systemctl --user start work-tmux.service 2>/dev/null || start_server
  server_up || die "the tmux server didn't start"
}
# A directory name tmux can be handed as it is: "#" starts a format and ";"
# ends a command there. (work.sh's valid_name is the same.)
check_project() {
  [[ -n $1 && $1 != .* && $1 != -* && $1 != *[/\#\;]* && $1 != *[[:cntrl:]]* ]] \
    || die "not a project name: '$1'"
}
# The work session of the terminal this runs in (its parent's, for one in
# the scratchpad); fails when this isn't a terminal of one.
current_session() {
  local id parent
  [[ -n ${TMUX:-} && -n ${TMUX_PANE:-} && ${TMUX%%,*} == "$sock" ]] || return 1
  id=$(tm display-message -p -t "$TMUX_PANE" '#{session_id}' 2>/dev/null) || return 1
  [[ -n $id ]] || return 1
  parent=$(tm display-message -p -t "$id" '#{@work_parent}' 2>/dev/null || true)
  echo "${parent:-$id}"
}
# SESSION's clients, the most recently used first: "TTY CREATED MACHINE
# ACTIVITY" each. attach records each client's machine by its terminal; a
# client attached some other way is on this one. Fails when the session is
# gone. (Typing in the scratchpad popup counts for the scratchpad's own
# client, not the session's: with two machines attached, the one typing
# there may not come out first.)
session_clients() {
  local activity created tty machine
  tm has-session -t "$1" 2>/dev/null || return 1
  # the tty last: it has slashes, and read gives the last name the rest
  while IFS=$sep read -r activity created tty; do
    machine=$(cat "$rt/clients/${tty//\//_}" 2>/dev/null || true)
    if [[ -z $machine ]]; then machine=$(uname -n); fi
    printf '%s %s %s %s\n' "$tty" "$created" "$machine" "$activity"
  done < <(tm list-clients -t "$1" -F "#{client_activity}$sep#{client_created}$sep#{client_tty}" | sort -rn)
}
# the machines attached to SESSION, each once, the most recently used first
attached_clients() {
  local all
  all=$(session_clients "$1") || return 1
  awk 'NF && !seen[$3]++ { print $3 }' <<<"$all"
}
# the id of PROJECT's session, if it is running
session_of() {
  local id project
  server_up || return 0
  while IFS=$sep read -r id project; do
    if [[ $project == "$1" ]]; then
      echo "$id"
      return
    fi
  done < <(tm list-sessions -F "#{session_id}$sep#{@work_project}")
}

# Start PROJECT's session, detached, and print its id.
new_session() {
  local project=$1 dir base name n id
  dir=$HOME/work/$project
  mkdir -p -- "$dir"
  # tmux turns . and : in a session name into _; two projects can then
  # want the same name, and the second gets a number
  base=${project//[.:]/_}
  name=$base
  n=2
  while tm has-session -t "=$name" 2>/dev/null; do
    name=$base-$n
    n=$((n + 1))
  done
  id=$(tm new-session -d -P -F '#{session_id}' -s "$name" -c "$dir")
  tm set-option -t "$id" @work_project "$project"
  echo "$id"
}

case ${1:-} in
  list)
    self=$(readlink -f "$0")
    commit=unknown
    if c=$(git -C "$HOME/nixos-config" rev-parse --short HEAD 2>/dev/null); then
      commit=$c
      if ! git -C "$HOME/nixos-config" diff --quiet HEAD 2>/dev/null; then commit+="+changes"; fi
    fi
    printf 'stamp\t%s\t%s\n' "${self%/bin/*}" "$commit"

    declare -A live=()
    if server_up; then
      while IFS=$sep read -r project windows attached; do
        if [[ -n $project ]]; then live[$project]=$windows$'\t'$attached; fi
      done < <(tm list-sessions -F "#{@work_project}$sep#{session_windows}$sep#{session_attached}")
    fi
    for project in "${!live[@]}"; do
      printf 'live\t%s\t%s\n' "$project" "${live[$project]}"
    done | sort
    if [[ -d $HOME/work ]]; then
      find "$HOME/work" -mindepth 1 -maxdepth 1 -type d -not -name '.*' -printf '%T@\t%f\n' \
        | sort -rn | cut -f2- \
        | while IFS= read -r project; do
          if [[ -z ${live[$project]:-} ]]; then printf 'idle\t%s\n' "$project"; fi
        done
    fi
    ;;

  watch)
    last="" beat=0
    while :; do
      now=$(tm list-windows -a \
        -F "#{@work_project}$sep#{session_windows}$sep#{session_attached}$sep#{window_bell_flag}" 2>/dev/null \
        | awk -F "$sep" -v OFS='\t' '
          $1 != "" { windows[$1] = $2; attached[$1] = $3; bells[$1] += $4 }
          END { for (p in windows) print "live", p, windows[p], attached[p], bells[p] }' \
        | sort) || now="" # no server: nothing runs
      if [[ $now$'\n'end != "$last" ]]; then
        last=$now$'\n'end
        printf '%s\n' "${last#$'\n'}"
      elif ((++beat % 10 == 0)); then
        echo beat # fails, and so ends this, once the reader is gone
      fi
      sleep 3
    done
    ;;

  attach)
    shift
    client=$(uname -n)
    reattach=0
    while [[ ${1:-} == --* ]]; do
      case $1 in
        --client)
          client=$2
          shift 2
          ;;
        --reattach)
          reattach=1
          shift
          ;;
        *) die "attach: unknown option $1" ;;
      esac
    done
    project=${1:-}
    check_project "$project"
    [[ $client =~ ^[A-Za-z0-9._-]+$ ]] || die "not a machine name: '$client'"

    ensure_server
    id=$(session_of "$project")
    if [[ -z $id ]]; then
      if ((reattach)); then exit 3; fi
      id=$(new_session "$project")
    fi
    # which machine this terminal is on, for work-open
    if tty=$(tty); then
      mkdir -p "$rt/clients"
      printf '%s\n' "$client" >"$rt/clients/${tty//\//_}"
    fi
    exec tmux -u -S "$sock" attach-session -t "$id"
    ;;

  start)
    project=${2:-} command=${3:-}
    check_project "$project"
    ensure_server
    [[ -z $(session_of "$project") ]] || die "$project is running here already"
    id=$(new_session "$project")
    # typed, not run in place of the shell: the terminal stays when it ends
    if [[ -n $command ]]; then
      tm send-keys -t "$id" -l "$command"
      tm send-keys -t "$id" Enter
    fi
    ;;

  stop)
    project=${2:-}
    check_project "$project"
    id=$(session_of "$project")
    if [[ -n $id ]]; then tm kill-session -t "$id"; fi
    ;;

  display)
    client=${2:-}
    [[ $client =~ ^[A-Za-z0-9._-]+$ ]] || die "not a machine name: '$client'"
    mkdir -p "$rt"
    display=$rt/display-$client
    # left over from a link that died: waypipe won't replace them itself
    rm -f -- "$display" "$display.lock"
    # GPU buffers don't cross machines with different drivers reliably (the
    # pc's is nvidia's); viewers are fine drawing in memory
    exec waypipe --no-gpu -s "$display.link" --display "$display" server -- sleep infinity
    ;;

  runtime-dir)
    # made here: work-display's ssh forwards a socket into it before any
    # command of ours gets to run
    mkdir -p "$rt"
    chmod 700 "$rt"
    echo "$rt"
    ;;

  here)
    id=$(current_session) || exit 3
    tm display-message -p -t "$id" '#{@work_project}'
    ;;

  clients)
    id=$(current_session) || exit 3
    attached_clients "$id" || die "the work session ended"
    ;;

  wait-client)
    id=$(current_session) || exit 3
    # A client as it is now doesn't count: one left behind by a machine
    # that went to sleep stays listed until ssh notices (a minute or two).
    # A new client does, and so does one that is used again: its activity
    # moves on (a stale one's never does).
    before=$(session_clients "$id" | awk 'NF { print $1, $2, $4 }') || die "the work session ended"
    while :; do
      now=$(session_clients "$id") || die "the work session ended"
      back=$(awk 'NR == FNR { seen[$0]; next } NF && !(($1 " " $2 " " $4) in seen) { print $3 }' \
        <(printf '%s\n' "$before") <(printf '%s\n' "$now"))
      if [[ -n $back ]]; then
        printf '%s\n' "$back" | awk '!seen[$0]++'
        exit 0
      fi
      sleep 2
    done
    ;;

  _server)
    start_server
    ;;

  *)
    echo "work-host: run by work(1), see its source" >&2
    exit 2
    ;;
esac

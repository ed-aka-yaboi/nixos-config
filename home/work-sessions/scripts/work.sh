# work: open a work session, i.e. a project's terminals on some machine of
# the tailnet, kept there in tmux (see ../default.nix).
#
#   work                   pick: the sessions running anywhere first, then
#                          the machines. A machine lists its projects, the
#                          directories of its ~/work; a name that matches
#                          none makes a new one.
#   work HOST              that machine's projects
#   work HOST PROJECT      straight to it
#   work --here ...        attach in this terminal instead of a new window
#
# A session opens in a window of its own (Ghostty, class work.session.HOST;
# hyprland.fnl gives it that machine's border colour). Closing the window
# only detaches: the session keeps running and is in the picker next time.
# When the connection drops (sleep, an outage) the window waits and attaches
# again by itself.
#
#   work _connect HOST PROJECT   what runs in that window
#
# $WORK_HOST is this machine's work-host; another machine's is found on its
# own PATH and may be a different build, which is what the skew warning is
# about. $WORK_BUILD is the store path they should share.

self=$(uname -n)
ssh_opts=(-o BatchMode=yes -o ConnectTimeout=8)
bold=$'\e[1m' dim=$'\e[2m' green=$'\e[32m' red=$'\e[31m' yellow=$'\e[33m' plain=$'\e[0m'

usage() {
  echo "usage: work [--here] [HOST [PROJECT]]" >&2
  exit 2
}

# list_host HOST: its `work-host list`
list_host() {
  if [[ $1 == "$self" ]]; then
    "$WORK_HOST" list
  else
    ssh "${ssh_opts[@]}" "ts.$1" work-host list
  fi
}

# --- what is out there ---------------------------------------------------------

declare -A state=()  # host -> online | offline, as Tailscale has it
declare -A listed=() # host -> its `work-host list`
declare -A failed=() # host -> why that didn't work
hosts=()

# The Linux machines of the tailnet, this one first and always usable.
find_machines() {
  local name online
  hosts=("$self")
  state=(["$self"]=online)
  while IFS=$'\t' read -r name online; do
    if [[ -n $name && $name != "$self" ]]; then
      hosts+=("$name")
      state[$name]=$online
    fi
  done < <(tailscale status --json 2>/dev/null | jq -r '
      [.Peer[]?] | sort_by(.HostName) | .[] | select(.OS == "linux")
      | [(.HostName | ascii_downcase), (if .Online then "online" else "offline" end)] | @tsv' || true)
}

# Ask every machine that is online for its projects, all at once.
probe() {
  local host tmp
  tmp=$(mktemp -d)
  for host in "$@"; do
    if [[ ${state[$host]} == online ]]; then
      list_host "$host" >"$tmp/$host.out" 2>"$tmp/$host.err" &
    fi
  done
  wait
  for host in "$@"; do
    unset "listed[$host]" "failed[$host]"
    if [[ ${state[$host]} != online ]]; then
      failed[$host]="offline"
    elif [[ $(head -n1 "$tmp/$host.out" 2>/dev/null) == stamp$'\t'* ]]; then
      listed[$host]=$(<"$tmp/$host.out")
    elif grep -q 'command not found' "$tmp/$host.err"; then
      failed[$host]="no session tools there yet: bring it up to date (update-$host)"
    else
      failed[$host]=$(tail -n1 "$tmp/$host.err")
      [[ -n ${failed[$host]} ]] || failed[$host]="no answer"
    fi
  done
  rm -rf -- "${tmp:?}"
}

# --- picking -------------------------------------------------------------------

# Prints "HOST<TAB>PROJECT" for a running session, "HOST<TAB>" for a machine.
pick_first() {
  local host kind project windows attached note
  {
    for host in "${hosts[@]}"; do
      [[ -n ${listed[$host]:-} ]] || continue
      while IFS=$'\t' read -r kind project windows attached; do
        [[ $kind == live ]] || continue
        note="$windows workspace"
        if ((windows != 1)); then note+=s; fi
        if ((attached > 0)); then note+=", open in a window"; fi
        printf '%s\t%s\t%s●%s %s%s%s › %s  %s%s%s\n' "$host" "$project" \
          "$green" "$plain" "$bold" "$host" "$plain" "$project" "$dim" "$note" "$plain"
      done <<<"${listed[$host]}"
    done
    # the machines that answered, then the ones that didn't
    for host in "${hosts[@]}"; do
      [[ -n ${listed[$host]:-} ]] || continue
      note="pick a project"
      if [[ $host == "$self" ]]; then note+=" (this machine)"; fi
      printf '%s\t\t  %s%s%s  %s%s%s\n' "$host" "$bold" "$host" "$plain" "$dim" "$note" "$plain"
    done
    for host in "${hosts[@]}"; do
      [[ -z ${listed[$host]:-} ]] || continue
      printf '%s\t\t  %s%s  %s%s\n' "$host" "$dim" "$host" "${failed[$host]}" "$plain"
    done
  } | fzf --ansi --no-multi --tiebreak=index --layout=reverse --delimiter '\t' --with-nth 3 \
    --prompt 'session or machine> ' \
    --header 'running sessions first, then machines' \
    | cut -f1,2
}

# pick_project HOST: prints the chosen project's name, or the name typed for
# a new one.
pick_project() {
  local host=$1 kind project windows attached note out status=0
  out=$({
    while IFS=$'\t' read -r kind project windows attached; do
      case $kind in
        live)
          note="$windows workspace"
          if ((windows != 1)); then note+=s; fi
          if ((attached > 0)); then note+=", open in a window"; fi
          printf '%s\t%s●%s %s  %s%s%s\n' "$project" "$green" "$plain" "$project" "$dim" "$note" "$plain"
          ;;
        idle) printf '%s\t  %s\n' "$project" "$project" ;;
      esac
    done <<<"${listed[$host]}"
  } | fzf --ansi --no-multi --tiebreak=index --layout=reverse --delimiter '\t' --with-nth 2 \
    --prompt "$host> " \
    --header 'a name that matches nothing starts a new project; ctrl-n starts one named exactly as typed' \
    --bind 'enter:accept-or-print-query,ctrl-n:print-query') || status=$?
  # 1 is fzf's "nothing matched", which is how a typed name comes back
  if ((status > 1)) || [[ -z $out ]]; then return 1; fi
  # a picked line has the name before the tab; a typed name has no tab
  printf '%s\n' "${out%%$'\t'*}"
}

# pause MESSAGE: until a key is pressed
pause() {
  printf '%s\n%spress a key%s' "$1" "$dim" "$plain" >&2
  read -rsn1 _ || true
  echo >&2
}

# The two machines run different builds of the session tools: say so, and
# let the user decide. Fails for "don't connect".
check_skew() {
  local host=$1 kind build commit mine answer
  [[ $host != "$self" ]] || return 0
  IFS=$'\t' read -r kind build commit <<<"${listed[$host]}"
  [[ $kind == stamp && $build != "$WORK_BUILD" ]] || return 0
  IFS=$'\t' read -r _ _ mine < <("$WORK_HOST" list)
  printf '%s%s and %s are on different builds of the session tools.%s\n' "$yellow" "$host" "$self" "$plain" >&2
  printf '  %s: nixos-config %s\n  %s: nixos-config %s\n' "$self" "$mine" "$host" "$commit" >&2
  printf 'Keys, ctrl+click and reconnecting may misbehave until they match (update-%s there, nh os switch here).\n' "$host" >&2
  printf 'Connect anyway? [y/N] ' >&2
  read -rn1 answer || answer=""
  echo >&2
  [[ $answer == [yY] ]]
}

# --- opening -------------------------------------------------------------------

here=0

open_session() {
  local host=$1 project=$2 class title address
  # GTK wants an application id of [A-Za-z0-9_-] parts; hyprland.fnl's rule
  # is made the same way
  class=work.session.${host//[^A-Za-z0-9_-]/_}
  title="$host · $project"
  if ((here)) || [[ -z ${WAYLAND_DISPLAY:-} ]]; then
    exec "$0" _connect "$host" "$project"
  fi
  # already open in a window: go to it
  if [[ -n ${HYPRLAND_INSTANCE_SIGNATURE:-} ]]; then
    address=$(hyprctl clients -j 2>/dev/null | jq -r --arg class "$class" --arg title "$title" \
      'first(.[] | select(.class == $class and .title == $title) | .address) // empty' || true)
    if [[ -n $address ]]; then
      hyprctl dispatch "hl.dsp.focus({window = \"address:$address\"})" >/dev/null || true
      return 0
    fi
  fi
  # uwsm: in a scope of its own, like every app Hyprland starts, so it
  # outlives the picker's window
  setsid -f uwsm app -- ghostty --class="$class" --title="$title" \
    --gtk-single-instance=false --config-file="$WORK_GHOSTTY_CONF" \
    -e "$0" _connect "$host" "$project" >/dev/null 2>&1 </dev/null
}

# What work-host will take for a project: a directory name, and one tmux
# can be handed as it is ("#" starts a format and ";" ends a command there).
valid_name() {
  [[ -n $1 && $1 != .* && $1 != -* && $1 != *[/\#\;]* && $1 != *[[:cntrl:]]* ]]
}
check_name() {
  if ! valid_name "$1"; then
    pause "${red}'$1' can't be a project name${plain} (no / # or ; and no leading . or -)"
    return 1
  fi
}

pick() {
  local only=${1:-} choice host project
  find_machines
  if [[ -n $only ]]; then
    [[ -n ${state[$only]:-} ]] || state[$only]=online # not in the tailnet's list: let ssh say why
    hosts=("$only")
  fi
  printf '%sasking %s...%s\r' "$dim" "${hosts[*]}" "$plain" >&2
  probe "${hosts[@]}"
  while :; do
    if [[ -n $only ]]; then
      host=$only project=""
    else
      choice=$(pick_first) || return 0
      IFS=$'\t' read -r host project <<<"$choice"
    fi
    if [[ -z ${listed[$host]:-} ]]; then
      # ask again: it may have come back since
      if [[ ${state[$host]} == online ]]; then probe "$host"; fi
      if [[ -z ${listed[$host]:-} ]]; then
        pause "${red}$host:${plain} ${failed[$host]}"
        [[ -z $only ]] || return 1
        continue
      fi
    fi
    if [[ -z $project ]]; then
      project=$(pick_project "$host") || {
        [[ -z $only ]] || return 0
        continue
      }
      check_name "$project" || continue
    fi
    check_skew "$host" || continue
    open_session "$host" "$project"
    return 0
  done
}

# --- inside the session window -------------------------------------------------

# The terminal as tmux found it: a connection that dies takes tmux's client
# with it before it can put anything back.
restore_terminal() {
  printf '\ec'
  stty sane 2>/dev/null || true
}

# ssh's own complaints go here: tmux has the screen, and restoring the
# terminal afterwards would wipe them
errors=""

connect() {
  local host=$1 project=$2 remote rc key started reason attached=0 quick=0 reattach=()
  if [[ $host == "$self" ]]; then
    exec "$WORK_HOST" attach "$project"
  fi
  # for what ctrl+click opens in a window (see work-display)
  systemctl --user start "work-display@$host.service" 2>/dev/null || true
  errors=$(mktemp)
  trap 'rm -f -- "${errors:?}"' EXIT
  while :; do
    remote=$(printf '%q ' work-host attach --client "$self" "${reattach[@]}" "$project")
    rc=0 started=$SECONDS
    ssh -t -o LogLevel=error -o ConnectTimeout=10 -o ServerAliveInterval=10 -o ServerAliveCountMax=3 \
      "ts.$host" "$remote" 2>"$errors" || rc=$?
    case $rc in
      0) return 0 ;; # detached, or the session's last terminal closed
      3)
        restore_terminal
        printf '%s is no longer running on %s (did it restart?).\nEnter starts a new session, any other key closes this window. ' "$project" "$host"
        read -rsn1 key || return 0
        [[ -z $key ]] || return 0
        reattach=()
        ;;
      255)
        # ssh itself failed. After a session that was up, that is a dropped
        # connection: wait for the machine and attach again, however long
        # it takes. Failing straight away, time after time, while the
        # machine answers, is something waiting won't fix (its host key
        # changed, the login is refused): say what ssh said, and ask.
        restore_terminal
        reason=$(tail -n 2 "$errors")
        if ((SECONDS - started >= 10)); then
          attached=1 quick=0
        else
          quick=$((quick + 1))
        fi
        if ((quick >= 3)); then
          printf '%s%s: ssh keeps failing.%s\n%s\nEnter tries again, any other key closes this window. ' "$red" "$host" "$plain" "$reason"
          read -rsn1 key || return 0
          [[ -z $key ]] || return 0
          quick=0
          continue
        fi
        if ((attached)); then
          printf '%s%s: connection lost.%s The session keeps running there.\n' "$yellow" "$host" "$plain"
          reattach=(--reattach)
        else
          printf "%s%s: can't connect.%s\n" "$yellow" "$host" "$plain"
        fi
        if [[ -n $reason ]]; then printf '%s%s%s\n' "$dim" "$reason" "$plain"; fi
        printf 'Attaching when it answers; q closes this window.\n'
        until tailscale ping --c 1 --until-direct=false --timeout 2s "$host" >/dev/null 2>&1; do
          if read -rsn1 -t 3 key && [[ $key == q ]]; then return 0; fi
        done
        # sshd may be a moment behind the network
        sleep 1
        ;;
      *)
        printf '\n%s%s: the session ended with an error (exit %s).%s\n%s\nEnter tries again, any other key closes this window. ' "$red" "$host" "$rc" "$plain" "$(tail -n 2 "$errors")"
        read -rsn1 key || return 0
        [[ -z $key ]] || return 0
        ;;
    esac
  done
}

# --- main ----------------------------------------------------------------------

if [[ ${1:-} == _connect ]]; then
  (($# == 3)) || usage
  connect "$2" "$3"
  exit 0
fi
if [[ ${1:-} == --here ]]; then
  here=1
  shift
fi
case $# in
  0) pick ;;
  1) pick "$1" ;;
  2)
    host=$1 project=$2
    find_machines
    [[ -n ${state[$host]:-} ]] || state[$host]=online
    probe "$host"
    if [[ -z ${listed[$host]:-} ]]; then
      echo "work: $host: ${failed[$host]}" >&2
      exit 1
    fi
    if ! valid_name "$project"; then
      echo "work: '$project' can't be a project name (no / # or ; and no leading . or -)" >&2
      exit 2
    fi
    check_skew "$host" || exit 1
    open_session "$host" "$project"
    ;;
  *) usage ;;
esac

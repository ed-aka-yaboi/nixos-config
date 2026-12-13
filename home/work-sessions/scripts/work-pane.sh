# work-pane: what the work-session tmux server runs for the keys that take
# more than a tmux command (see ../tmux.conf and ../tmux.fnl). Not meant to
# be typed.
#
#   menu CLIENT PANE                the launcher: pick or type a command, it
#                                   runs in a new terminal beside PANE
#   edit FILE [LINE [COLUMN]]       $EDITOR on FILE, at that place if the
#                                   editor is one we know how to tell
#   toggle-split PANE               flip the split PANE is in
#   to-workspace N PANE             move PANE to workspace N and follow it
#   scratch toggle CLIENT SESSION   show or hide SESSION's scratchpad
#   scratch send PANE               move PANE into its session's scratchpad
#   scratch gc                      close scratchpads whose session is gone
#
# A session's scratchpad is a second tmux session (@work_parent names the
# first), shown over the workspace in a popup, like Hyprland's special
# workspace.

rt=${XDG_RUNTIME_DIR:-/run/user/$(id -u)}/work-sessions
sock=$rt/tmux.sock
# Between fields read back from tmux. Printable, because tmux turns anything
# else in its output into "_" for a client whose locale isn't UTF-8; and
# never in a project name or a tmux id.
sep=/

# -u: names come back as they are (UTF-8) whatever locale this runs in
tm() { tmux -u -S "$sock" "$@"; }
# say PANE TEXT: in the status line of whoever is looking at PANE
say() { tm display-message -t "$1" "$2" || true; }
# -h or -v: how to split PANE along its longer side, like dwindle (a cell is
# about twice as tall as it is wide)
split_flag() {
  local size width height
  size=$(tm display-message -p -t "$1" '#{pane_width} #{pane_height}')
  read -r width height <<<"$size"
  if ((width > height * 2)); then echo -h; else echo -v; fi
}
# the id of SESSION's scratchpad session, if it has one
scratch_of() {
  local id parent
  while IFS=$sep read -r id parent; do
    if [[ $parent == "$1" ]]; then
      echo "$id"
      return
    fi
  done < <(tm list-sessions -F "#{session_id}$sep#{@work_parent}")
}
# makes SESSION's scratchpad, with one terminal in the project directory
new_scratch() {
  local id dir
  dir=$(tm display-message -p -t "$1" '#{session_path}')
  id=$(tm new-session -d -P -F '#{session_id}' -c "$dir")
  tm set-option -t "$id" @work_parent "$1"
  tm set-option -t "$id" status off
  echo "$id"
}

case ${1:-} in
  menu)
    client=$2 pane=$3
    dir=$(tm display-message -p -t "$pane" '#{pane_current_path}')
    # in a login shell, for the PATH the commands are looked up on
    picker=$(printf '%q ' "$WORK_SHELL" -c "exec $(printf '%q ' "$0" menu-pick "$pane")")
    tm display-popup -c "$client" -E -w 60% -h 50% -d "$dir" -T ' run in a new terminal ' "$picker"
    ;;

  menu-pick)
    pane=$2
    # the usual ones first, then everything on PATH; a line that matches
    # nothing is run as typed, arguments and all
    IFS=: read -r -a dirs <<<"$PATH"
    status=0
    command=$({
      printf '%s\n' claude "${EDITOR:-hx}" lazygit htop bash
      find -L "${dirs[@]}" -mindepth 1 -maxdepth 1 -type f -executable -printf '%f\n' 2>/dev/null | sort -u
    } | awk '!seen[$0]++' \
      | fzf --no-multi --layout=reverse --bind enter:accept-or-print-query --prompt 'run> ') || status=$?
    # 1 is fzf's "nothing matched", which is how a typed line comes back
    if ((status > 1)) || [[ -z $command ]]; then exit 0; fi
    dir=$(tm display-message -p -t "$pane" '#{pane_current_path}')
    tm split-window "$(split_flag "$pane")" -t "$pane" -c "$dir" \
      "$(printf '%q ' "$WORK_SHELL" -c "$command")"
    ;;

  edit)
    file=$2 line=${3:-} column=${4:-}
    read -r -a editor <<<"${EDITOR:-hx}"
    case ${editor[0]##*/} in
      hx | helix) exec "${editor[@]}" "$file${line:+:$line${column:+:$column}}" ;;
      vi | vim | nvim | nano | emacs | emacsclient) exec "${editor[@]}" ${line:+"+$line"} "$file" ;;
      *) exec "${editor[@]}" "$file" ;;
    esac
    ;;

  toggle-split)
    pane=$2
    state=$(tm display-message -p -t "$pane" '#{window_zoomed_flag}#{pane_floating_flag}')
    [[ $state == 00 ]] || exit 0
    layout=$(tm display-message -p -t "$pane" '#{window_layout}')
    if ! flipped=$(jq -c --arg pane "$pane" -f "$WORK_TOGGLE_SPLIT" <<<"$layout") \
      || ! tm select-layout -t "$pane" "$flipped"; then
      say "$pane" "couldn't flip this split"
    fi
    ;;

  to-workspace)
    number=$2 pane=$3
    info=$(tm display-message -p -t "$pane" "#{session_id}$sep#{window_index}$sep#{@work_parent}")
    IFS=$sep read -r session window parent <<<"$info"
    # out of the scratchpad, it goes to a workspace of the session itself
    target=${parent:-$session}
    if [[ -z $parent && $window == "$number" ]]; then exit 0; fi
    if tm list-windows -t "$target" -F '#{window_index}' | grep -qx "$number"; then
      if ! tm join-pane "$(split_flag "$target:$number")" -s "$pane" -t "$target:$number"; then
        say "$pane" "couldn't move this terminal to workspace $number"
        exit 0
      fi
    else
      tm break-pane -s "$pane" -t "$target:$number"
    fi
    # and the view follows it, like Hyprland's
    tm select-window -t "$target:$number"
    ;;

  scratch)
    case ${2:-} in
      toggle)
        client=$3 session=$4
        parent=$(tm display-message -p -t "$session" '#{@work_parent}')
        if [[ -n $parent ]]; then
          # pressed inside the scratchpad: that client is the popup
          tm detach-client -t "$client"
          exit 0
        fi
        id=$(scratch_of "$session")
        [[ -n $id ]] || id=$(new_scratch "$session")
        # TMUX unset: attaching from inside tmux is what we mean to do here
        tm display-popup -c "$client" -E -w 80% -h 80% \
          "$(printf '%q ' env -u TMUX tmux -u -S "$sock" attach-session -t "$id")"
        ;;
      send)
        pane=$3
        info=$(tm display-message -p -t "$pane" "#{session_id}$sep#{@work_parent}")
        IFS=$sep read -r session parent <<<"$info"
        [[ -z $parent ]] || exit 0 # it is in the scratchpad already
        panes=$(tm list-panes -s -t "$session" -F '#{pane_id}')
        if [[ $(wc -l <<<"$panes") -lt 2 ]]; then
          say "$pane" "the last terminal stays: without it the session would end"
          exit 0
        fi
        id=$(scratch_of "$session")
        if [[ -n $id ]]; then
          tm join-pane -d "$(split_flag "$id:")" -s "$pane" -t "$id:"
        else
          # a new scratchpad comes with a terminal; this one takes its place
          id=$(new_scratch "$session")
          first=$(tm list-panes -s -t "$id" -F '#{pane_id}')
          tm join-pane -d -s "$pane" -t "$first"
          tm kill-pane -t "$first"
        fi
        ;;
      gc)
        sessions=$(tm list-sessions -F "#{session_id}$sep#{@work_parent}" 2>/dev/null) || exit 0
        declare -A alive=()
        while IFS=$sep read -r id _; do
          alive[$id]=1
        done <<<"$sessions"
        while IFS=$sep read -r id parent; do
          if [[ -n $parent && -z ${alive[$parent]:-} ]]; then
            tm kill-session -t "$id" || true
          fi
        done <<<"$sessions"
        ;;
      *)
        echo "usage: work-pane scratch toggle CLIENT SESSION | send PANE | gc" >&2
        exit 2
        ;;
    esac
    ;;

  *)
    echo "work-pane: run by the work-session tmux server, see its source" >&2
    exit 2
    ;;
esac

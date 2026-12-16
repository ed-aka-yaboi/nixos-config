# work-pane: what the work-session tmux server runs for the keys that take
# more than a tmux command (see ../tmux.conf and ../tmux.fnl). Not meant to
# be typed.
#
#   menu CLIENT PANE                the launcher: pick or type a command, it
#                                   runs in a new terminal beside PANE
#   edit FILE [LINE [COLUMN]]       $EDITOR on FILE, at that place if the
#                                   editor is one we know how to tell
#   toggle-split PANE               flip the split PANE is in
#   balance PANE                    every pane of PANE's window gets an
#                                   equal share of it
#   move DIR PANE                   move PANE left/right/up/down, the way
#                                   dwindle's movewindow does
#   resize start|step ...           Alt+Ctrl+drag resizing (tmux.conf)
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
# layout_query LAYOUT NAME=VALUE...: what layout.jq prints for LAYOUT
layout_query() {
  local kv args=()
  for kv in "${@:2}"; do args+=(--arg "${kv%%=*}" "${kv#*=}"); done
  jq -r "${args[@]}" -f "$WORK_LAYOUT_JQ" <<<"$1" 2>/dev/null
}
# the layout of PANE's window
layout_of() { tm display-message -p -t "$1" '#{window_layout}'; }
# relayout PANE MESSAGE LAYOUT NAME=VALUE...: PANE's window takes what
# layout.jq makes of LAYOUT; MESSAGE (if any) in the status line if it can't
relayout() {
  local pane=$1 message=$2 layout
  if ! layout=$(layout_query "${@:3}") || ! tm select-layout -t "$pane" "$layout" 2>/dev/null; then
    [[ -z $message ]] || say "$pane" "$message"
  fi
}
# pane_at WINDOW X Y: the tiled pane of WINDOW over that cell, if any
pane_at() {
  local id l t w h f
  while read -r id l t w h f; do
    if [[ $f == 0 ]] && (($2 >= l && $2 < l + w && $3 >= t && $3 < t + h)); then
      echo "$id"
      return
    fi
  done < <(tm list-panes -t "$1" -F '#{pane_id} #{pane_left} #{pane_top} #{pane_width} #{pane_height} #{pane_floating_flag}')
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
    [[ $(tm display-message -p -t "$pane" '#{window_zoomed_flag}#{pane_floating_flag}') == 00 ]] || exit 0
    relayout "$pane" "couldn't flip this split" "$(layout_of "$pane")" op=flip pane="$pane"
    ;;

  balance)
    pane=$2
    [[ $(tm display-message -p -t "$pane" '#{window_zoomed_flag}') == 0 ]] || exit 0
    relayout "$pane" "couldn't share out this workspace" "$(layout_of "$pane")" op=balance
    ;;

  move)
    dir=$2 pane=$3
    info=$(tm display-message -p -t "$pane" \
      '#{window_zoomed_flag}#{pane_floating_flag} #{session_id} #{window_id} #{window_width} #{window_height} #{pane_left} #{pane_top} #{pane_width} #{pane_height}')
    read -r flags session window ww wh left top width height <<<"$info"
    [[ $flags == 00 ]] || exit 0
    # Its partner in its own split is a single pane, and it moves towards
    # it: the two change places.
    partner=$(layout_query "$(layout_of "$pane")" op=partner pane="$pane" dir="$dir")
    if [[ -n $partner ]]; then
      tm swap-pane -s "$pane" -t "$partner"
      tm select-pane -t "$pane"
      exit 0
    fi
    # Otherwise it leaves its split, and splits the pane just past its edge
    # (at its middle) along that pane's longer side, on the side facing
    # where it came from: dwindle's focal point.
    case $dir in
      left) x=$((left - 2)) y=$((top + height / 2)) ;;
      right) x=$((left + width + 1)) y=$((top + height / 2)) ;;
      up) x=$((left + width / 2)) y=$((top - 2)) ;;
      down) x=$((left + width / 2)) y=$((top + height + 1)) ;;
      *) exit 2 ;;
    esac
    ((x >= 0 && y >= 0 && x < ww && y < wh)) || exit 0 # at the edge
    target=$(pane_at "$window" "$x" "$y")
    # its middle faces a separator line: the cell after it
    if [[ -z $target ]]; then
      case $dir in
        left | right) target=$(pane_at "$window" "$x" $((y + 1))) ;;
        *) target=$(pane_at "$window" $((x + 1)) "$y") ;;
      esac
    fi
    [[ -n $target && $target != "$pane" ]] || exit 0
    # Too small to split (it only grows once this one leaves): stay put,
    # rather than leave the terminal in a window of its own.
    read -r tw th <<<"$(tm display-message -p -t "$target" '#{pane_width} #{pane_height}')"
    if ((tw < 3 && th < 3)); then
      say "$pane" "no room to move this terminal there"
      exit 0
    fi
    # out of the layout first, into a window of its own session for a
    # moment: the pane it leaves behind takes its room
    tm break-pane -d -s "$pane" -t "$session:"
    read -r tl tt tw th <<<"$(tm display-message -p -t "$target" '#{pane_left} #{pane_top} #{pane_width} #{pane_height}')"
    split=("$(split_flag "$target")")
    if [[ ${split[0]} == -h ]]; then
      if ((x < tl + tw / 2)); then split+=(-b); fi
    elif ((y < tt + th / 2)); then
      split+=(-b)
    fi
    if ! tm join-pane "${split[@]}" -s "$pane" -t "$target" 2>/dev/null; then
      # the other way round, rather than leave it in a window of its own
      if [[ ${split[0]} == -h ]]; then split[0]=-v; else split[0]=-h; fi
      if ! tm join-pane "${split[@]}" -s "$pane" -t "$target"; then
        say "$pane" "couldn't move this terminal: it is in a workspace of its own now"
      fi
    fi
    tm select-pane -t "$pane"
    ;;

  resize)
    # Alt+Ctrl+drag (tmux.conf): start PANE X Y (the pointer in the pane),
    # step WINDOW X Y (the pointer in the window). The drag's state is two
    # window options: @work_resize, the pane, the side of it whose border
    # moves on each axis (or -) and where the pointer started, and
    # @work_resize_layout, the layout then. Each step moves the borders by
    # all the pointer has moved since the start, from that layout: a border
    # held back at a minimum size stays with the pointer's way back. tmux.conf
    # clears the state when the drag ends and on every click.
    case ${2:-} in
      start)
        pane=$3 x=$4 y=$5
        read -r window left top width height <<<"$(tm display-message -p -t "$pane" '#{window_id} #{pane_left} #{pane_top} #{pane_width} #{pane_height}')"
        layout=$(layout_of "$pane")
        edges=$(layout_query "$layout" op=edges pane="$pane")
        # the border nearest the pointer on each axis, else the other one
        side() { # NEAR FAR
          if [[ $edges == *$1* ]]; then echo "$1"; elif [[ $edges == *$2* ]]; then echo "$2"; else echo -; fi
        }
        if ((x < width / 2)); then h=$(side L R); else h=$(side R L); fi
        if ((y < height / 2)); then v=$(side U D); else v=$(side D U); fi
        if [[ $h$v == -- ]]; then
          tm set-option -wu -t "$window" @work_resize
          exit 0
        fi
        tm set-option -w -t "$window" @work_resize_layout "$layout"
        tm set-option -w -t "$window" @work_resize "$pane $h $v $((left + x)) $((top + y))"
        ;;
      step)
        window=$3 x=$4 y=$5
        state=$(tm show-options -wv -t "$window" @work_resize 2>/dev/null) || exit 0
        [[ -n $state ]] || exit 0
        read -r pane h v x0 y0 <<<"$state"
        start=$(tm show-options -wv -t "$window" @work_resize_layout 2>/dev/null) || exit 0
        # Left from a drag whose end never came (the keys let go first, or
        # the button over the status line) and whose start didn't clear it,
        # and the window's terminals have changed since: tmux would put them
        # in the old layout by their order.
        if [[ $(layout_query "$start" op=panes) != "$(layout_query "$(layout_of "$pane")" op=panes)" ]]; then
          tm set-option -wu -t "$window" @work_resize
          exit 0
        fi
        relayout "$pane" "" "$start" \
          op=resize pane="$pane" h="${h#-}" v="${v#-}" dx=$((x - x0)) dy=$((y - y0))
        ;;
      *) exit 2 ;;
    esac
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

# work-open: Ctrl+click in a work session (bound in ../tmux.conf). Finds the
# path under the pointer and opens it on this machine, where the file is:
#
#   - a directory: a new terminal there
#   - text, clicked with a line number (src/main.rs:12:5): the editor, there
#   - other text: the editor for code, bat for what is read rather than
#     edited ($viewed below: markdown, logs, json, ...)
#   - anything else (a pdf, an image, ...): a graphical program, shown on
#     the screen of the machine that clicked, over work-display's link
#
# Terminal programs open in a new terminal beside the clicked one, which
# closes with them.
#
#   --tty=T     the clicking client's terminal (work-host attach recorded
#               which machine it is on)
#   --pane=P    the pane clicked in
#   --cwd=D     its working directory, for relative paths
#   --root=D    the project directory, tried next
#   --x=N       the column clicked, counted from 0
#   --line=S    the text of the line clicked
#   --link=U    the hyperlink (OSC 8) under the pointer, if any

rt=${XDG_RUNTIME_DIR:-/run/user/$(id -u)}/work-sessions
sock=$rt/tmux.sock

# extensions bat shows rather than the editor
viewed=" md markdown txt text log csv tsv json jsonl ndjson diff patch out "

# -u: names come back as they are (UTF-8) whatever locale this runs in
tm() { tmux -u -S "$sock" "$@"; }
say() { tm display-message -t "$pane" "$1" || true; }

tty="" pane="" cwd="" root="" x=0 line="" link=""
for arg in "$@"; do
  case $arg in
    --tty=*) tty=${arg#*=} ;;
    --pane=*) pane=${arg#*=} ;;
    --cwd=*) cwd=${arg#*=} ;;
    --root=*) root=${arg#*=} ;;
    --x=*) x=${arg#*=} ;;
    --line=*) line=${arg#*=} ;;
    --link=*) link=${arg#*=} ;;
    *)
      echo "work-open: unknown option $arg" >&2
      exit 2
      ;;
  esac
done
[[ -n $pane ]] || exit 2
[[ $x =~ ^[0-9]+$ ]] || x=0

# --- what was clicked ----------------------------------------------------------

path="" lineno="" column=""

# resolve CANDIDATE: sets path (and lineno, column) if it names something
# that exists
resolve() {
  local candidate=$1 file=$1 l="" c="" base tried
  # file:12, file:12:5, file:12: more text (grep, compilers)
  if [[ $candidate =~ ^([^:]+):([0-9]+)(:([0-9]+))?(:.*)?$ ]]; then
    file=${BASH_REMATCH[1]} l=${BASH_REMATCH[2]} c=${BASH_REMATCH[4]}
  fi
  if [[ $file == \~/* ]]; then file=$HOME/${file#\~/}; fi
  if [[ $file == /* ]]; then
    tried=("$file")
  else
    # as written; then without git's a/ and b/ in a diff
    tried=()
    for base in "$cwd" "$top" "$root"; do
      if [[ -n $base ]]; then
        tried+=("$base/$file")
        if [[ $file == [ab]/* ]]; then tried+=("$base/${file#?/}"); fi
      fi
    done
  fi
  for file in "${tried[@]}"; do
    if [[ -e $file ]]; then
      path=$(realpath -- "$file") lineno=$l column=$c
      return 0
    fi
  done
  return 1
}

top=""
if [[ -n $cwd ]]; then top=$(git -C "$cwd" rev-parse --show-toplevel 2>/dev/null || true); fi

if [[ $link == file://* ]]; then
  # file://host/path, percent-encoded
  encoded=${link#file://}
  encoded=/${encoded#*/}
  printf -v decoded '%b' "${encoded//%/\\x}"
  resolve "$decoded" || true
elif [[ -n $link ]]; then
  say "Shift+Ctrl+click opens web links, in this screen's browser"
  exit 0
fi

if [[ -z $path ]]; then
  # The run of non-blanks under the pointer, then its pieces between
  # brackets and quotes ("Read(src/a.rs)", "`a.rs`", "[x](a.md)"), each
  # with trailing punctuation dropped. The first that exists wins.
  start=$x
  if ((start >= ${#line})); then start=$((${#line} - 1)); fi
  if ((start < 0)) || [[ ${line:start:1} == [[:space:]] ]]; then exit 0; fi
  end=$start
  while ((start > 0)) && [[ ${line:start-1:1} != [[:space:]] ]]; do start=$((start - 1)); done
  while ((end < ${#line} - 1)) && [[ ${line:end+1:1} != [[:space:]] ]]; do end=$((end + 1)); done
  word=${line:start:end-start+1}

  candidates=("$word")
  IFS=$'()[]{}<>"\'`,;=' read -r -a pieces <<<"$word"
  candidates+=("${pieces[@]}")
  for candidate in "${candidates[@]}"; do
    while [[ $candidate == *[.:,\;!?] ]]; do candidate=${candidate%?}; done
    if [[ -n $candidate ]] && resolve "$candidate"; then break; fi
  done
  if [[ -z $path ]]; then
    say "no file here: $word"
    exit 0
  fi
fi

# --- where it opens ------------------------------------------------------------

# [COMMAND...]: a new terminal beside the clicked one, split along its
# longer side like every other new terminal; running COMMAND in a login
# shell, or just the shell
in_terminal() {
  local size width height flag=-v dir=$cwd
  size=$(tm display-message -p -t "$pane" '#{pane_width} #{pane_height}')
  read -r width height <<<"$size"
  if ((width > height * 2)); then flag=-h; fi
  [[ -d $dir ]] || dir=$HOME
  if (($#)); then
    tm split-window "$flag" -t "$pane" -c "$dir" \
      "$(printf '%q ' "$WORK_SHELL" -c "$(printf '%q ' "$@")")"
  else
    tm split-window "$flag" -t "$pane" -c "$dir"
  fi
}

if [[ -d $path ]]; then
  cwd=$path
  in_terminal
  exit 0
fi

name=${path##*/}
extension=""
if [[ $name == *.* ]]; then extension=${name##*.}; fi

# Programs that take over a running instance of themselves would show the
# file on this machine's own screen, so each kind gets a viewer that doesn't;
# and one that draws without a GPU, which the link doesn't carry.
case $(file --brief --dereference --mime-type -- "$path") in
  application/pdf | application/postscript | application/epub+zip | image/vnd.djvu*) viewer=(zathura) ;;
  image/*) viewer=(swayimg) ;;
  *)
    if [[ $(file --brief --dereference --mime-encoding -- "$path") != binary ]]; then
      if [[ -z $lineno && $viewed == *" ${extension,,} "* ]]; then
        in_terminal bat --paging=always -- "$path"
      else
        # work-pane edit runs in the new terminal's login shell, which has $EDITOR
        in_terminal "$WORK_PANE" edit "$path" "$lineno" "$column"
      fi
      exit 0
    fi
    viewer=(xdg-open)
    ;;
esac

# Graphical: on the clicking machine's screen. Its display is the socket
# work-display keeps here; this machine's own when the click came from it.
client=""
if [[ -n $tty && -r $rt/clients/${tty//\//_} ]]; then client=$(<"$rt/clients/${tty//\//_}"); fi
if [[ -z $client || $client == "$(uname -n)" ]]; then
  display=$(systemctl --user show-environment | sed -n 's/^WAYLAND_DISPLAY=//p')
  where="this screen"
else
  display=$rt/display-$client
  where="$client's screen"
fi
socket=$display
if [[ -n $socket && $socket != /* ]]; then socket=${XDG_RUNTIME_DIR:-/run/user/$(id -u)}/$socket; fi
if [[ ! -S $socket ]]; then
  say "no display to show $name on ${where}: is the link from there up? (systemctl --user status 'work-display@*' on it)"
  exit 0
fi

say "opening $name with ${viewer[0]} on $where"
# Wayland only, and GTK drawing in software: over the link its GPU renderers
# fail slowly before falling back.
setsid -f env -u DISPLAY WAYLAND_DISPLAY="$display" GDK_BACKEND=wayland QT_QPA_PLATFORM=wayland \
  GSK_RENDERER=cairo "${viewer[@]}" "$path" >/dev/null 2>&1 </dev/null

# Ask the user a multiple-choice question from a Claude session, as a card in
# the top-right corner with one button per answer, so they can answer without
# leaving what they're doing (e.g. a game).
#
#   claude-ask [--title T] [--timeout SECS] [--skip-if-focused TITLE]
#              QUESTION OPTION...
#       Shows the card and waits. Prints the chosen OPTION and exits 0.
#       An OPTION may be "label<TAB>description": the description shows
#       smaller under the label, and only the label is printed.
#       Exits 1 if the user pressed ✕ ("answer in the terminal instead"),
#       124 if nobody answered in time (default 300s), 4 without showing it
#       if the focused window's title is TITLE (the user is in the asking
#       terminal already). Either way the caller should fall back to asking
#       in the terminal.
#   claude-ask --stdin
#       The same, for claude-ask-hook: the arguments come as a JSON array on
#       the first line of stdin, and the end of stdin (the asking side gave
#       up, or the connection dropped) closes the card.
#   claude-ask --remote
#       --stdin, run over ssh by another machine's claude-ask-hook: it also
#       takes Hyprland's environment from the user's systemd.
#   claude-ask reply ID CHOICE
#       Button callback from eww.yuck; not for direct use.
#
# Cards stack down the corner (up to 4 at once, one slot each). Each card is
# its own `eww open --id` instance; the answer travels back through a FIFO.

dir="${XDG_RUNTIME_DIR:?}/claude-ask"
mkdir -p "$dir"
chmod 700 "$dir"

slots=4         # cards visible at once
slot_px=260     # vertical spacing between stacked cards
top_px=44       # below the 36px bar

if [[ ${1:-} == reply ]]; then
  [[ $# -eq 3 && $2 =~ ^ask-[0-9]+-[0-9]+$ && $3 =~ ^([0-9]+|dismiss)$ ]] || {
    echo "claude-ask: bad reply" >&2
    exit 2
  }
  fifo="$dir/$2.fifo"
  [[ -p $fifo ]] || exit 0 # already answered or timed out
  # never block the eww click handler: a read-write open of a FIFO doesn't
  # wait for a reader, and one short line fits in the pipe buffer
  exec 4<>"$fifo"
  printf '%s\n' "$3" >&4
  exit 0
fi

from_stdin="" watcher=""
if [[ ${1:-} == --stdin || ${1:-} == --remote ]]; then
  from_stdin=1
  remote=""
  if [[ $1 == --remote ]]; then remote=1; fi
  IFS= read -r line || exit 2
  mapfile -d '' -t args < <(jq -j '.[] | tostring + "\u0000"' <<<"$line")
  set -- "${args[@]}"
  # Over ssh there is no graphical session in the environment: take
  # Hyprland's from the user's systemd (uwsm puts it there). Only for
  # --remote: a plain ssh login asking a question has no screen to show it on.
  if [[ -n $remote && -z ${HYPRLAND_INSTANCE_SIGNATURE:-} ]]; then
    while IFS='=' read -r key value; do
      case $key in
        HYPRLAND_INSTANCE_SIGNATURE | WAYLAND_DISPLAY) export "$key=$value" ;;
      esac
    done < <(systemctl --user show-environment 2>/dev/null || true)
  fi
fi

title="Claude"
wait_s=300
skip_title=""
while [[ $# -gt 0 ]]; do
  case $1 in
    --title) title=$2; shift 2 ;;
    --timeout) wait_s=$2; shift 2 ;;
    --skip-if-focused) skip_title=$2; shift 2 ;;
    --) shift; break ;;
    -*) echo "claude-ask: unknown option $1" >&2; exit 2 ;;
    *) break ;;
  esac
done
[[ $# -ge 2 ]] || { echo "usage: claude-ask [--title T] [--timeout S] [--skip-if-focused TITLE] QUESTION OPTION..." >&2; exit 2; }
[[ $wait_s =~ ^[0-9]+$ ]] || { echo "claude-ask: --timeout takes seconds" >&2; exit 2; }
question=$1
shift
labels=("$@")

if [[ -n $skip_title ]] &&
  [[ $(hyprctl activewindow -j 2>/dev/null | jq -r '.title // ""' 2>/dev/null || true) == "$skip_title" ]]; then
  exit 4
fi

id="ask-$$-$RANDOM"
fifo="$dir/$id.fifo"
mkfifo -m 600 "$fifo"

# take the lowest free slot (a slot is free if its owner process is gone)
exec 9>"$dir/lock"
flock 9
slot=0
for ((s = 0; s < slots; s++)); do
  owner=$(cat "$dir/slot-$s" 2>/dev/null || true)
  if [[ -z $owner ]] || ! kill -0 "$owner" 2>/dev/null; then
    slot=$s
    echo $$ >"$dir/slot-$s"
    break
  fi
  slot=$((slots - 1)) # all busy: overlap the last one
done
flock -u 9

cleanup() {
  trap '' INT TERM # a second signal mustn't cut the cleanup short
  if [[ -n $watcher ]]; then kill "$watcher" 2>/dev/null || true; fi
  eww close "$id" >/dev/null 2>&1 || true
  rm -f "$fifo"
  if [[ $(cat "$dir/slot-$slot" 2>/dev/null) == "$$" ]]; then
    rm -f "$dir/slot-$slot"
  fi
}
trap cleanup EXIT
# A trapped signal must also end the script, or `read` keeps waiting after
# the card is gone. exit runs the EXIT trap (cleanup) exactly once.
trap 'exit 130' INT
trap 'exit 143' TERM

# --stdin: the end of stdin ends us, and so the card (started only now that
# the traps are in place)
if [[ -n $from_stdin ]]; then
  self=$$
  # (<&0: a background job would get /dev/null otherwise)
  { cat >/dev/null || true; kill -TERM "$self" 2>/dev/null; } <&0 >/dev/null 2>&1 &
  watcher=$!
fi

# eww unescapes label text: a backslash must be doubled to show as one
esc() { printf '%s' "${1//\\/\\\\}"; }

# (not jq --args: it would take a label like --force as its own option)
options=$(printf '%s\0' "${labels[@]}" | jq -Rsc 'split("\u0000") | .[:-1] | to_entries
  | map((.value | gsub("\\\\"; "\\\\") | split("\t")) as $p
      | {i: .key, label: $p[0], desc: ($p[1:] | join(" "))})')
monitor=$(hyprctl monitors -j | jq -r '(map(select(.focused)) + .)[0].name')

eww --no-daemonize open claude-ask --id "$id" \
  --arg "monitor=$monitor" \
  --arg "id=$id" \
  --arg "title=$(esc "$title")" \
  --arg "question=$(esc "$question")" \
  --arg "options=$options" \
  --arg "y=$((top_px + slot * slot_px))px" >/dev/null

# read-write open: doesn't block waiting for a writer, so -t is honoured
exec 3<>"$fifo"
if ! read -r -t "$wait_s" -u 3 choice; then
  exit 124
fi
[[ $choice == dismiss ]] && exit 1
printf '%s\n' "${labels[$choice]%%$'\t'*}"

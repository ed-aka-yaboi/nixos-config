# Ask the user something from a Claude session, as a card in the top-right
# corner of the screen they're looking at: text, pictures and charts, and
# any mix of choices, text, numbers, yes/no, dates and colours to answer.
# Questions from every session and host queue up in one card window, oldest
# first; the card pages through them. See usage below.
#
# Pieces:
#   client   claude-ask FORM: checks and renders the form (claude-ask-prepare),
#            works out where the user is, and shows the card here or, over
#            ssh, on an AI master. Prints the answers.
#   server   claude-ask --remote: one waiting request in the queue (a
#            directory under $XDG_RUNTIME_DIR/claude-ask/req). It answers
#            when the card's buttons write to its FIFO.
#   card     eww.yuck's claude-ask window. Three listeners (watch yuck, card,
#            queue) feed it from files that `refresh` writes: the widget
#            tree of the current request (yuck: rebuilt only when the
#            request changes, so typing isn't interrupted), its data with
#            the answers so far (card), and the queue's size (queue: also
#            the bar's count). refresh also opens and closes the window.
#   buttons  pick, set, setv, accept, reply, nav, hide, toggle: eww callbacks.
#
# Text from the model reaches eww only as JSON data in those variables,
# never inside the yuck or a command: the generated yuck holds only indices,
# the request's id and a random heredoc delimiter, and typed text comes
# into `set` through that heredoc (eww pastes {} into sh unquoted).

usage() {
  cat <<'EOF'
claude-ask: ask the user on their screen, with pictures, charts and inputs

  claude-ask [--timeout SECS] [--title T] FORM
      FORM is a JSON file, - for stdin, or the JSON itself. Prints the
      answers as one JSON object, {"<field id>": value, ...}.
  claude-ask [--timeout SECS] [--title T] QUESTION OPTION...
      One multiple-choice question; prints the chosen OPTION.
  claude-ask --check FORM
      Only check and render the form; prints nothing if it's fine.

The form:
  {"title": "short card title",            (optional)
   "timeout": 900,                         (optional, seconds; default 900)
   "submit": "Send",                       (optional submit button label)
   "items": [ ...shown top to bottom... ]}

Content items:
  {"type": "markdown", "text": "# Heading\n**bold** `code` [link](url)\n- list\n\n| a | b |\n|---|---|\n| 1 | 2 |\n\n```py\ncode\n```"}
  {"type": "code", "code": "...", "lang": "python"}
  {"type": "table", "columns": ["a", "b"], "rows": [[1, 2], [3, 4]]}   (up to 6 columns)
  {"type": "image", "path": "plot.png", "caption": "..."}   (PNG, JPEG, GIF, WebP, SVG; or "data": base64)
  {"type": "svg", "svg": "<svg ...>...</svg>"}
  {"type": "chart", "spec": {Vega-Lite spec, data inline under "data": {"values": [...]}}}
  {"type": "graph", "dot": "digraph { a -> b }", "engine": "dot"}   (Graphviz)
Pictures are fitted to the card, 400px wide; charts and graphs get the bar's
colours.

Input items (each needs a unique "id"; all take "question" (inline
markdown) and "header" (a short tag)):
  {"type": "choice", "id": "x", "options": ["A", {"label": "B", "description": "...", "preview": "monospace text"}],
   "multi": false, "other": false, "default": "A"}
      -> "A" (or the typed text, with "other": true); with "multi": a list
  {"type": "confirm", "id": "x", "yes": "Ship", "no": "Wait"}   -> true / false
  {"type": "text", "id": "x", "placeholder": "...", "default": "", "secret": false}   -> string (one line)
  {"type": "number", "id": "x", "min": 0, "max": 100, "step": 1, "default": 50, "unit": "%"}   -> number (a slider)
  {"type": "date", "id": "x", "default": "2026-12-24"}   -> "YYYY-MM-DD" (default today)
  {"type": "color", "id": "x", "default": "#3366ff"}   -> "#rrggbb"
Unanswered choices are null. A form whose only input is one single choice or
confirm answers on the first click (or Enter in its "other" box); otherwise
there's a submit button
(with no inputs at all it's an OK button, and the answer is {}).

Exit status:
  0    answered: the answers on stdout
  1    the user pressed ✕ (declined to answer here)
  2    bad form or usage (what's wrong is on stderr)
  3    the user is at a terminal on a machine without the card: ask there
  5    nobody's at a screen: see stderr (start a Monitor on
       `work-host wait-client`, carry on, and ask again when it fires)
  124  nobody answered in time
It blocks until then: run it in the background and carry on.
EOF
}

dir="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}/claude-ask"

eww_cfg=()
if [[ -n ${CLAUDE_ASK_EWW_CONFIG:-} ]]; then eww_cfg=(--config "$CLAUDE_ASK_EWW_CONFIG"); fi
ewwc() { eww "${eww_cfg[@]}" "$@"; }

die() {
  echo "claude-ask: $*" >&2
  exit 2
}

valid_id() { [[ $1 =~ ^ask-[0-9]+-[0-9]+$ && -d $dir/req/$1 ]]; }

# ------------------------------------------------------------------ queue --

# Write file NAME under out/ if its content changed (the listeners print it
# when it's renamed into place).
publish() { # NAME CONTENT
  local f=$dir/out/$1
  if [[ -e $f ]] && [[ $(<"$f") == "$2" ]]; then return 0; fi
  printf '%s\n' "$2" >"$f.tmp"
  mv -f "$f.tmp" "$f"
}

focused_monitor() { # prints "NAME HEIGHT" of the focused monitor
  if [[ -n ${CLAUDE_ASK_MONITOR:-} ]]; then
    echo "$CLAUDE_ASK_MONITOR"
    return
  fi
  hyprctl monitors -j 2>/dev/null |
    jq -r '(map(select(.focused)) + .)[0] | "\(.name) \(.height / .scale | floor)"' 2>/dev/null ||
    echo "0 1080"
}

# The card's data: the request with the answers so far merged in, and a
# guess at its height (the scrolled area needs one).
render_card() { # ID MAXHEIGHT
  local r=$dir/req/$1
  jq -c --slurpfile st "$r/state.json" --argjson maxh "$2" '
    $st[0] as $state
    # text height in px: 37 characters a line, 24px a line
    | def th: if . == "" then 0 else
        [splits("\n") | gsub("<[^>]*>"; "") | gsub("&[a-z#0-9]+;"; "x")
          | (length / 37 | floor) + 1] | add * 24 end;
      def st($i): $state[$i | tostring];
    [.items | to_entries[] | .key as $i | .value as $it
      | if $it.k == "choice" then
          (st($i).sel) as $sel
          | $it + {
              options: [$it.options | to_entries[]
                | .value + {cls: (.key as $o | if any($sel[]; . == $o) then "selected" else "" end)}],
              other_value: st($i).other,
              preview: (if ($sel | length) == 1 then $it.options[$sel[0]].preview else "" end)}
        elif any("text", "number", "color", "date"; . == $it.k) then
          $it + {value: st($i)}
        else $it end] as $items
    | ([$items[] | (.question // "" | th) + (if (.header // "") != "" then 20 else 0 end) + 12 +
        if .k == "md" then (.markup | th)
        elif .k == "code" then (.markup | th) + 16
        elif .k == "table" then (.rows | length + 1) * 32
        elif .k == "img" then .h + (if .caption != "" then 26 else 0 end)
        elif .k == "choice" then
          if .confirm then 40 else
            ([.options[] | 40 + (.desc | th)] | add)
            + (if .other then 40 else 0 end)
            + (if .preview != "" then (.preview | th) + 16 else 0 end)
          end
        elif .k == "date" then 230
        elif .k == "text" then 40 + (.placeholder | th)
        elif .k == "number" then 40
        else 40 end] | add) as $h
    | {id, title, source, dismiss, submit, show_submit, nl: "\n",
       height: ([$h + 8, $maxh] | min), items: $items}' "$r/spec.json"
}

# Bring the card, the bar's count and the window up to date with the
# requests waiting. Drops requests whose owner is gone.
refresh() {
  mkdir -p "$dir/req" "$dir/out"
  exec 9>"$dir/lock"
  flock 9
  local r pid seq current n pos=0 i mon height hidden=false
  local -a lines=() ids=()
  for r in "$dir"/req/ask-*; do
    [[ -d $r ]] || continue
    pid=$(cat "$r/pid" 2>/dev/null || true)
    if [[ -z $pid ]] || ! kill -0 "$pid" 2>/dev/null; then
      rm -rf "$r"
      continue
    fi
    seq=$(cat "$r/seq" 2>/dev/null || echo 0)
    lines+=("$seq ${r##*/}")
  done
  if ((${#lines[@]})); then
    mapfile -t ids < <(printf '%s\n' "${lines[@]}" | sort -n | cut -d' ' -f2)
  fi
  n=${#ids[@]}
  current=$(cat "$dir/current" 2>/dev/null || true)
  if [[ -e $dir/hidden ]]; then hidden=true; fi
  if ((n == 0)); then
    rm -f "$dir/current" "$dir/hidden" "$dir/monitor"
    publish queue '{"n":0,"pos":0,"hidden":false}'
    if ewwc active-windows 2>/dev/null | grep -q ': claude-ask$'; then
      ewwc close claude-ask >/dev/null 2>&1 || true
    fi
    publish yuck ""
    publish card "{}"
    flock -u 9
    return 0
  fi
  for ((i = 0; i < n; i++)); do
    if [[ ${ids[i]} == "$current" ]]; then pos=$((i + 1)); fi
  done
  if ((pos == 0)); then
    current=${ids[0]}
    pos=1
  fi
  echo "$current" >"$dir/current"
  local open=""
  if ewwc active-windows 2>/dev/null | grep -q ': claude-ask$'; then open=1; fi
  if [[ -z $open || ! -e $dir/monitor ]]; then focused_monitor >"$dir/monitor"; fi
  read -r mon height <"$dir/monitor"
  publish yuck "$(<"$dir/req/$current/yuck")"
  publish card "$(render_card "$current" $((height - 44 - 150)))"
  publish queue "$(jq -nc --argjson n "$n" --argjson pos "$pos" --argjson hidden "$hidden" \
    '{n: $n, pos: $pos, hidden: $hidden}')"
  if [[ -n $open && $hidden == true ]]; then
    ewwc close claude-ask >/dev/null 2>&1 || true
  elif [[ -z $open && $hidden == false ]]; then
    ewwc --no-daemonize open claude-ask --arg "monitor=$mon" >/dev/null 2>&1 || true
  fi
  flock -u 9
}

# eww.yuck's widgets for request ID's items, by index: no text of the
# form's in it.
make_yuck() { # ID DELIM < spec
  jq -r --arg id "$1" --arg d "$2" '
    def a: " :id \"\($id)\" :i \(.)";
    [.items | to_entries[] | .key as $i | .value as $it
      | if $it.k == "md" then "(ask-md :i \($i))"
        elif $it.k == "code" then "(ask-code :i \($i))"
        elif $it.k == "img" then "(ask-img :i \($i))"
        elif $it.k == "table" then
          "(ask-table :i \($i) "
          + ([range(0; $it.rows | length)] | map("(ask-tr :i \($i) :r \(.))") | join(" ")) + ")"
        elif $it.k == "choice" then
          "(ask-choice :i \($i) :across \($it.confirm) "
          + ([range(0; $it.options | length)] | map("(ask-opt" + ($i | a) + " :o \(.))") | join(" "))
          + (if $it.other then " (ask-other" + ($i | a) + " :d \"\($d)\")" else "" end)
          + ")"
        elif $it.k == "text" then "(ask-text" + ($i | a) + " :d \"\($d)\")"
        else "(ask-\($it.k)" + ($i | a) + ")" end]
    | "(scroll :class \"ask-scroll\" :hscroll false :vscroll true :height {ask_card?.height ?: 100} "
      + "(box :class \"ask-items\" :orientation \"v\" :space-evenly false :spacing 12 "
      + join(" ") + "))"'
}

# The answers, from the request's state.
answers() { # ID
  local r=$dir/req/$1
  jq -c --slurpfile st "$r/state.json" '
    $st[0] as $state
    | def two: tostring | if length < 2 then "0" + . else . end;
    [.items | to_entries[] | select(.value.key) | .key as $i | .value as $it
      | $state[$i | tostring] as $v
      | {key: $it.key, value: (
          if $it.k == "choice" then
            if $it.confirm then (if $v.sel == [] then null else $v.sel[0] == 0 end)
            elif $it.multi then [$v.sel | sort[] | $it.options[.].label]
              + (if $v.other != "" then [$v.other] else [] end)
            elif $v.other != "" then $v.other
            elif $v.sel != [] then $it.options[$v.sel[0]].label
            else null end
          elif $it.k == "date" then "\($v.y)-\($v.m | two)-\($v.d | two)"
          else $v end)}]
    | from_entries' "$r/spec.json"
}

# Lock request ID's answers so far for the rest of this (short-lived)
# callback, in $state. Changes go to $state.tmp, then save_state.
lock_state() { # ID
  exec 8>"$dir/req/$1/lock"
  flock 8
  state=$dir/req/$1/state.json
}
save_state() { mv -f "$state.tmp" "$state"; }

reply() { # ID submit|dismiss
  local fifo=$dir/req/$1/fifo
  [[ -p $fifo ]] || return 0 # already answered or timed out
  # never block the eww click handler: a read-write open of a FIFO doesn't
  # wait for a reader, and one short line fits in the pipe buffer
  exec 4<>"$fifo"
  printf '%s\n' "$2" >&4
}

# ------------------------------------------------------- eww callbacks ---

case ${1:-} in
  reply) # ID submit|dismiss
    { [[ $# -eq 3 && $3 =~ ^(submit|dismiss)$ ]] && valid_id "$2"; } || die "bad reply"
    reply "$2" "$3"
    exit 0
    ;;
  pick) # ID ITEM OPTION: an option's button
    { [[ $# -eq 4 && $3 =~ ^[0-9]+$ && $4 =~ ^[0-9]+$ ]] && valid_id "$2"; } || die "bad pick"
    spec=$dir/req/$2/spec.json
    if [[ $(jq -r '.instant' "$spec") == true ]]; then
      lock_state "$2"
      jq -c --arg i "$3" --argjson o "$4" '.[$i].sel = [$o]' "$state" >"$state.tmp"
      save_state
      reply "$2" submit
      exit 0
    fi
    if [[ $(jq -r --argjson i "$3" '.items[$i].multi' "$spec") == true ]]; then
      lock_state "$2"
      jq -c --arg i "$3" --argjson o "$4" \
        '.[$i].sel |= (if any(.[]; . == $o) then map(select(. != $o)) else . + [$o] end)' \
        "$state" >"$state.tmp"
      save_state
    else
      # a second click unpicks it; picking clears the typed answer
      lock_state "$2"
      jq -c --arg i "$3" --argjson o "$4" \
        '.[$i] |= (.other = "" | .sel = (if .sel == [$o] then [] else [$o] end))' \
        "$state" >"$state.tmp"
      save_state
    fi
    refresh
    exit 0
    ;;
  set) # ID ITEM [other]: text typed, on stdin (a heredoc, so it ends in a newline)
    { [[ ($# -eq 3 || ($# -eq 4 && ${4:-} == other)) && $3 =~ ^[0-9]+$ ]] && valid_id "$2"; } || die "bad set"
    text=$(cat)
    lock_state "$2"
    if [[ $# -eq 4 ]]; then
      jq -c --arg i "$3" --arg t "$text" '.[$i].other = $t' "$state" >"$state.tmp"
    else
      jq -c --arg i "$3" --arg t "$text" '.[$i] = $t' "$state" >"$state.tmp"
    fi
    save_state
    exit 0
    ;;
  setv) # ID ITEM VALUE...: the slider, the calendar or the colour button
    { [[ $# -ge 4 && $3 =~ ^[0-9]+$ ]] && valid_id "$2"; } || die "bad setv"
    id=$2 i=$3
    shift 3
    case $(jq -r --argjson i "$i" '.items[$i].k' "$dir/req/$id/spec.json") in
      number)
        [[ $1 =~ ^-?[0-9]+(\.[0-9]+)?$ ]] || die "bad number"
        lock_state "$id"
        # to the nearest step
        jq -c --arg i "$i" --argjson v "$1" --slurpfile spec "$dir/req/$id/spec.json" '
          $spec[0].items[$i | tonumber] as $it
          | pow(10; $it.digits) as $p
          | .[$i] = ((($v - $it.min) / $it.step | round) * $it.step + $it.min
                     | [., $it.max] | min | . * $p | round / $p)' "$state" >"$state.tmp"
        save_state
        refresh # the value shows next to the slider
        ;;
      date) # day, month (from 0), year
        [[ $# -eq 3 && $1$2$3 =~ ^[0-9]+$ ]] || die "bad date"
        lock_state "$id"
        jq -c --arg i "$i" --argjson d "$1" --argjson m "$2" --argjson y "$3" \
          '.[$i] = {y: $y, m: ($m + 1), d: $d}' "$state" >"$state.tmp"
        save_state
        ;;
      color) # rgb(r,g,b) or rgba(r,g,b,a)
        [[ $1 =~ ^rgba?\(([0-9]+),([0-9]+),([0-9]+) ]] || die "bad colour"
        hex=$(printf '#%02x%02x%02x' "${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}" "${BASH_REMATCH[3]}")
        lock_state "$id"
        jq -c --arg i "$i" --arg v "$hex" '.[$i] = $v' "$state" >"$state.tmp"
        save_state
        refresh # the hex shows next to the button
        ;;
      *) die "bad setv" ;;
    esac
    exit 0
    ;;
  accept) # ID: Enter in a text box answers a form with just that box
    { [[ $# -eq 2 ]] && valid_id "$2"; } || die "bad accept"
    if [[ $(jq '[.items[] | select(.key)] | length' "$dir/req/$2/spec.json") == 1 ]]; then
      reply "$2" submit
    fi
    exit 0
    ;;
  nav) # +1 / -1: page through the queue
    [[ $# -eq 2 && $2 =~ ^[+-]?1$ ]] || die "bad nav"
    current=$(cat "$dir/current" 2>/dev/null || true)
    mapfile -t ids < <(for r in "$dir"/req/ask-*; do
      if [[ -e $r/seq ]]; then echo "$(<"$r/seq") ${r##*/}"; fi
    done | sort -n | cut -d' ' -f2)
    n=${#ids[@]}
    for ((i = 0; i < n; i++)); do
      if [[ ${ids[i]} == "$current" ]]; then
        echo "${ids[(i + n + $2) % n]}" >"$dir/current"
      fi
    done
    refresh
    exit 0
    ;;
  hide) # —: put the card away; the bar's count brings it back
    mkdir -p "$dir"
    touch "$dir/hidden"
    refresh
    exit 0
    ;;
  toggle) # the bar's count
    mkdir -p "$dir"
    if [[ -e $dir/hidden ]]; then rm -f "$dir/hidden"; else touch "$dir/hidden"; fi
    refresh
    exit 0
    ;;
  refresh)
    refresh
    exit 0
    ;;
  watch) # yuck|card|queue: print it now and whenever it changes
    [[ $# -eq 2 && $2 =~ ^(yuck|card|queue)$ ]] || die "bad watch"
    name=$2
    mkdir -p "$dir/out"
    chmod 700 "$dir"
    show() {
      if [[ -s $dir/out/$name ]]; then
        head -n 1 "$dir/out/$name"
      else
        case $name in
          yuck) echo "" ;;
          card) echo "{}" ;;
          queue) echo '{"n":0,"pos":0,"hidden":false}' ;;
        esac
      fi
    }
    show
    if [[ $name == queue ]]; then
      # the daemon (re)started: put the card back up for requests still
      # waiting, once it's ready to take commands
      { sleep 2; refresh; } >/dev/null 2>&1 &
    fi
    while :; do
      rc=0
      IFS= read -r -t 30 f || rc=$?
      if ((rc == 0)); then
        if [[ $f == "$name" ]]; then show; fi
      elif ((rc > 128)); then
        # every 30s: drop requests whose asker died without cleaning up
        if [[ $name == queue ]]; then refresh >/dev/null 2>&1 || true; fi
      else
        exit 0 # inotifywait is gone
      fi
    done < <(inotifywait -m -q -e moved_to --format %f "$dir/out")
    ;;
  -h | --help)
    usage
    exit 0
    ;;
esac

# ------------------------------------------------------------ the server ---

# the server's EXIT trap: withdraw the request
cleanup() {
  trap '' INT TERM # a second signal mustn't cut the cleanup short
  if [[ -n $watcher ]]; then kill "$watcher" 2>/dev/null || true; fi
  # (under refresh's lock: it reads the requests' files)
  exec 9>"$dir/lock"
  flock 9
  rm -rf "$tmp" "$req"
  flock -u 9
  refresh || true
}

# claude-ask --remote: the rendered form on the first line of stdin, with
# source, dismiss (✕'s tooltip), skip (a window title: if that window is
# focused, exit 4 without asking) and timeout added. The end of stdin (the
# asking side gave up, or the connection dropped) withdraws it. Over ssh
# there is no graphical session in the environment: it takes Hyprland's
# from the user's systemd (uwsm puts it there).
if [[ ${1:-} == --remote ]]; then
  if [[ -z ${HYPRLAND_INSTANCE_SIGNATURE:-} ]]; then
    while IFS='=' read -r key value; do
      case $key in
        HYPRLAND_INSTANCE_SIGNATURE | WAYLAND_DISPLAY) export "$key=$value" ;;
      esac
    done < <(systemctl --user show-environment 2>/dev/null || true)
  fi
  IFS= read -r line || exit 2
  jq -e '.items | type == "array"' <<<"$line" >/dev/null 2>&1 || die "bad request"

  skip=$(jq -r '.skip // ""' <<<"$line")
  if [[ -n $skip ]] &&
    [[ $(hyprctl activewindow -j 2>/dev/null | jq -r '.title // ""' 2>/dev/null || true) == "$skip" ]]; then
    exit 4
  fi

  mkdir -p "$dir/req" "$dir/out"
  chmod 700 "$dir"
  id="ask-$$-$RANDOM"
  req=$dir/req/$id
  tmp=$(mktemp -d "$dir/new.XXXXXX")
  watcher=""
  trap cleanup EXIT
  # A trapped signal must also end the script, or `read` keeps waiting after
  # the card is gone. exit runs the EXIT trap (cleanup) exactly once.
  trap 'exit 130' INT
  trap 'exit 143' TERM

  # the pictures, as files next to the request
  while IFS=$'\t' read -r name data; do
    [[ $name =~ ^img-[0-9]+\.(png|jpg|gif)$ ]] || die "bad picture name"
    base64 -d <<<"$data" >"$tmp/$name" || die "bad picture"
  done < <(jq -r '.files // {} | to_entries[] | "\(.key)\t\(.value)"' <<<"$line")

  delim="CLAUDE_ASK_$RANDOM$RANDOM$RANDOM"
  jq -c --arg id "$id" --arg req "$req" '
    del(.files, .skip)
    | ([.items[] | select(.key)]) as $fields
    | .id = $id
    | .title = ((if (.title // "") == "" then "Claude" else .title end) | @html)
    | .source = ((.source // "") | @html)
    | .dismiss = (.dismiss // "decline to answer")
    # one choice is all there is to answer: the first click answers (or
    # Enter in its "other" box; then it also has a submit button)
    | .instant = (($fields | length) == 1 and $fields[0].k == "choice"
                  and ($fields[0].multi | not))
    | .show_submit = ((.instant and ($fields[0].other | not)) | not)
    | .submit = (if (.submit // "") != "" then .submit
                 elif ($fields | length) == 0 then "OK" else "Submit" end | @html)
    | .items |= map(if .k == "img" then .path = "\($req)/\(.file)" else . end)' \
    <<<"$line" >"$tmp/spec.json"
  # the answers so far: each field's starting value, by item index
  jq -c --arg today "$(date +%Y-%m-%d)" '
    [.items | to_entries[] | select(.value.key) | {key: (.key | tostring), value: (
      .value.init // (if .value.k == "date" then
        ($today | split("-") | map(tonumber) | {y: .[0], m: .[1], d: .[2]}) else null end))}]
    | from_entries' "$tmp/spec.json" >"$tmp/state.json"
  make_yuck "$id" "$delim" <"$tmp/spec.json" >"$tmp/yuck"
  timeout=$(jq -r '.timeout // 0' "$tmp/spec.json")
  if ! [[ $timeout =~ ^[0-9]+$ ]] || ((timeout == 0)); then timeout=900; fi
  mkfifo -m 600 "$tmp/fifo"
  date +%s%N >"$tmp/seq"
  echo $$ >"$tmp/pid"
  exec 9>"$dir/lock"
  flock 9
  mv "$tmp" "$req"
  flock -u 9

  # The end of stdin ends us, and so the request (started only now that
  # the traps are in place). (<&0: a background job gets /dev/null otherwise)
  self=$$
  { cat >/dev/null || true; kill -TERM "$self" 2>/dev/null; } <&0 >/dev/null 2>&1 &
  watcher=$!

  # a new question puts the card back up if it was hidden
  rm -f "$dir/hidden"
  refresh

  # read-write open: doesn't block waiting for a writer, so -t is honoured
  exec 3<>"$req/fifo"
  if ! read -r -t "$timeout" -u 3 what; then
    exit 124
  fi
  [[ $what == submit ]] || exit 1
  answers "$id"
  exit 0
fi

# ------------------------------------------------------------ the client ---

timeout="" title="" check="" defer=""
while [[ $# -gt 0 ]]; do
  case $1 in
    --timeout) timeout=${2:-}; shift 2 ;;
    --title) title=${2:-}; shift 2 ;;
    --check) check=1; shift ;;
    # claude-ask-hook: if the user is at a terminal, exit 3 (they'll be
    # asked there instead); ✕ there means "ask me in the terminal"
    --defer-to-terminal) defer=1; shift ;;
    --) shift; break ;;
    -?*) die "unknown option $1 (see --help)" ;;
    *) break ;;
  esac
done
[[ -z $timeout || $timeout =~ ^[0-9]+$ ]] || die "--timeout takes seconds"
if [[ $# -lt 1 ]]; then
  usage >&2
  exit 2
fi

quick=""
if [[ $# -ge 2 ]]; then
  # QUESTION OPTION...: one choice (not jq --args: it would take an option
  # like --force as its own)
  quick=1
  form=$(printf '%s\0' "$@" | jq -Rsc 'split("\u0000") | .[:-1]
    | {items: [{type: "choice", id: "answer", question: .[0], options: .[1:]}]}')
elif [[ $1 == - ]]; then
  form=$(cat)
elif [[ $1 == \{* ]]; then
  form=$1
else
  [[ -r $1 ]] || die "can't read $1"
  form=$(<"$1")
fi

prepared=$(claude-ask-prepare <<<"$form") || exit 2
if [[ -n $check ]]; then exit 0; fi

self=$(uname -n)
project=$(work-host here 2>/dev/null || basename "$PWD")
if [[ -n $defer ]]; then
  dismiss="answer in the terminal instead"
else
  dismiss="decline to answer"
fi
prepared=$(jq -c --arg title "$title" --arg timeout "$timeout" \
  --arg source "$self · $project" --arg dismiss "$dismiss" '
  .source = $source | .dismiss = $dismiss
  | if $title != "" then .title = $title else . end
  | if $timeout != "" then .timeout = ($timeout | tonumber) else . end' <<<"$prepared")

read -ra masters <<<"${AI_MASTERS:-}"
is_master() { [[ " ${masters[*]} " == *" $1 "* ]]; }

terminal() { # WHERE: the user is at a terminal, so they're asked there
  if [[ -z $defer ]]; then
    echo "claude-ask: the user is at a terminal ($1) with no card to show this on; ask them there" >&2
  fi
  exit 3
}

away() { # WHY: nobody can answer
  echo "claude-ask: nobody can answer this right now: $1. Don't wait for the answer. \
First start a Monitor on \`work-host wait-client\` (it prints a machine's name once \
the user is back at this work session: attaches, or types in it again). Then carry \
on with everything that doesn't depend on the answer, avoiding locking in a guess, \
and ask again when the monitor fires." >&2
  exit 5
}

# Does MACHINE answer at all? A few tries: a single ping can be lost while
# Tailscale switches path.
answers_ping() {
  local _
  for _ in 1 2 3; do
    if tailscale ping --c 1 --until-direct=false --timeout 2s "$1" >/dev/null 2>&1; then
      return 0
    fi
  done
  return 1
}

# Where the user is decides where the card goes. In a work session, by the
# machine attached to it that was used last (work-host clients):
#   - an AI master (flake.nix's aiMasters) other than this machine: its
#     screen, over ssh
#   - another machine without the card: exit 3, ask in the terminal
#   - nobody attached (unless this machine is a master: then here): the
#     user is away, exit 5
# Otherwise (this machine, or not in a work session), the card shows here.
# With --defer-to-terminal, a terminal focused here (or this session's own
# window focused on the master) sends it to the terminal too.
# Sets target to a master's name, or "" for here.
choose() { # [WHY NOBODY'S THERE]
  local latest active
  target="" detached=""
  latest=$(head -n 1 <<<"$attached")
  if [[ -z $latest ]]; then
    is_master "$self" || away "${1:-no machine is attached to this work session (the user closed its window, or their machine is asleep)}"
    detached=1
  elif [[ $latest != "$self" ]]; then
    is_master "$latest" || terminal "on $latest"
    target=$latest
  fi
  if [[ -n $defer && -z $target && -z $detached ]]; then
    active=$(hyprctl activewindow -j 2>/dev/null | jq -r '.class // ""' 2>/dev/null || true)
    case $active in
      com.mitchellh.ghostty | kitty | foot | Alacritty | org.wezfurlong.wezterm | work.session.*) terminal "focused here" ;;
    esac
  fi
}

# Show it with claude-ask --remote, here or over ssh on the master, the
# request on the first line of its stdin. We hold the other end of that
# stdin, so if we're killed (Claude gave up), the request goes. Sets out to
# what it printed; returns its status, or 255 if ssh failed. Not in a
# subshell: only this process may hold that stdin open.
out_file=""
show() { # REQUEST
  local rc=0 pid tmpdir=${XDG_RUNTIME_DIR:-/tmp}
  # left behind by a client that was killed
  find "$tmpdir" -maxdepth 1 -name 'claude-ask-out.*' -mmin +120 -delete 2>/dev/null || true
  out_file=$(mktemp -p "$tmpdir" claude-ask-out.XXXXXX)
  trap 'rm -f "$out_file"' EXIT
  if [[ -n $target ]]; then
    exec 5> >(exec ssh -o BatchMode=yes -o ConnectTimeout=10 \
      -o ServerAliveInterval=15 -o ServerAliveCountMax=2 \
      "ts.$target" claude-ask --remote >"$out_file" 2>/dev/null)
  else
    exec 5> >(exec claude-ask --remote >"$out_file")
  fi
  pid=$! # ssh's or claude-ask's, so wait gives its status
  printf '%s\n' "$1" >&5
  wait "$pid" || rc=$?
  exec 5>&-
  out=$(cat "$out_file")
  rm -f "$out_file"
  return "$rc"
}

# outside a work session: as if this machine were the one attached
attached=$(work-host clients 2>/dev/null) || attached=$self
choose
while :; do
  rc=0 request=$prepared
  if [[ -n $target ]]; then
    # on another machine's screen: say which machine asks
    request=$(jq -c --arg host "$self" '.title = $host + " · " + (if (.title // "") == "" then "Claude" else .title end)' <<<"$request")
    if [[ -n $defer ]]; then
      # this session's own window focused there (its title is "<this
      # machine> · <project>"): the user is in the terminal
      request=$(jq -c --arg skip "$self · $project" '.skip = $skip' <<<"$request")
    fi
  fi
  show "$request" || rc=$?
  if ((rc == 255)) && [[ -n $target ]]; then
    # ssh failed. If the machine answers at all, the user may well be at
    # its terminal. If not, try the next machine attached.
    if answers_ping "$target"; then terminal "on $target, which isn't answering ssh"; fi
    attached=$(grep -vxF "$target" <<<"$attached" || true)
    choose "$target, the machine the user is attached from, isn't answering (asleep, or the connection dropped)"
    continue
  fi
  break
done
case $rc in
  0)
    if [[ -n $quick ]]; then
      jq -er '.answer // empty' <<<"$out" || exit 1
    else
      printf '%s\n' "$out"
    fi
    ;;
  4) terminal "in this session's window" ;;
  *) exit "$rc" ;;
esac

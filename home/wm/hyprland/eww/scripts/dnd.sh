# Do not disturb, and the notifications of late (dunst).
#
#   dnd watch     for the bar: a line of JSON whenever it changes, {available,
#                 on, missed, icon}; missed counts what it kept off the
#                 screen since it was switched on
#   dnd list      for the dropdown: a line of JSON whenever it changes, the
#                 latest notifications: [{id, app, title, body, age, missed}]
#   dnd status    `watch`'s line, once
#   dnd toggle    switch it on/off
#   dnd show ID   put one back on the screen
#   dnd clear     forget them all
#
# On means that dunst's rules dnd_low and dnd_normal (../../default.nix) send
# new notifications straight to its history. Not `dunstctl set-paused`: that
# holds them back unseen, can't list them, and drops them all on the screen at
# the end. Critical ones (the battery) still show.

state="${XDG_RUNTIME_DIR:?}/eww-dnd"
mkdir -p "$state"
rules=(dnd_low dnd_normal)

# when it was switched on, in dunst's clock: microseconds since boot
since() { cat "$state/since" 2>/dev/null || echo 0; }

is_on() {
  dunstctl rules --json 2>/dev/null \
    | jq -e '[.data[0][] | select(.name.data == "dnd_normal") | .enabled.data] | any' >/dev/null
}

history() {
  dunstctl history 2>/dev/null
}

status() {
  local on=false missed=0
  if ! history >"$state/history.json"; then
    echo '{"available":false,"on":false,"missed":0,"icon":"󰂚"}'
    return
  fi
  if is_on; then
    on=true
    missed=$(jq --argjson since "$(since)" '[.data[0][] | select(.timestamp.data >= $since and .urgency.data != "CRITICAL")] | length' "$state/history.json")
  fi
  jq -nc --argjson on "$on" --argjson missed "$missed" \
    '{available: true, $on, $missed, icon: (if $on then "󰂛" else "󰂚" end)}'
}

recent() {
  local up on=false
  read -r up _ </proc/uptime
  if is_on; then on=true; fi
  history | jq -c --argjson now "$up" --argjson since "$(since)" --argjson on "$on" '
    def plain: gsub("<[^>]*>"; "") | gsub("&lt;"; "<") | gsub("&gt;"; ">") | gsub("&quot;"; "\"")
      | gsub("&apos;|&#39;"; "\u0027") | gsub("&amp;"; "&") | gsub("\\s+"; " ");
    # a label takes a backslash as the start of an escape
    def esc: gsub("\\\\"; "\\\\");
    def age: if . < 60 then "now" elif . < 3600 then "\(. / 60 | floor)m"
      elif . < 86400 then "\(. / 3600 | floor)h" else "\(. / 86400 | floor)d" end;
    [.data[0][] | {
      id: .id.data,
      app: (.appname.data | esc),
      title: (.summary.data | plain | esc),
      body: (.body.data | plain | esc),
      age: ($now - .timestamp.data / 1000000 | age),
      missed: ($on and .timestamp.data >= $since and .urgency.data != "CRITICAL")
    }]'
}

# Print COMMAND's output each time it differs from the last. A failure skips
# one round: eww never restarts a listener that ended.
follow() { # COMMAND
  local last="" cur wait
  while :; do
    if cur=$("$1") && [[ -n $cur && $cur != "$last" ]]; then
      printf '%s\n' "$cur"
      last=$cur
    fi
    wait=2
    # off, the bar has nothing to count; `toggle` pushes the change itself
    if [[ $1 == status && $cur != *'"on":true'* ]]; then wait=5; fi
    sleep "$wait"
  done
}

case ${1:-} in
  watch) follow status ;;
  list) follow recent ;;
  status) status ;;
  toggle)
    if is_on; then
      action=disable
    else
      action=enable
      read -r up _ </proc/uptime
      echo "${up/./}0000" >"$state/since" # hundredths of a second to microseconds
    fi
    for rule in "${rules[@]}"; do dunstctl rule "$rule" "$action"; done
    eww update dnd="$(status)" notifications="$(recent)"
    ;;
  show)
    [[ ${2:-} =~ ^[0-9]+$ ]] || { echo "usage: dnd show ID" >&2; exit 2; }
    dunstctl history-pop "$2"
    eww update notifications="$(recent)"
    ;;
  clear)
    dunstctl history-clear
    eww update dnd="$(status)" notifications="[]"
    ;;
  *) echo "usage: dnd watch|list|status|toggle|show ID|clear" >&2; exit 2 ;;
esac

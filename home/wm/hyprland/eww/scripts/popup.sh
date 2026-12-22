# Opens and closes the bar's dropdowns, one at a time.
#
#   popup hover NAME MONITOR   pointer entered a bar module: after a short
#                              dwell, open NAME under the pointer
#   popup keep                 pointer is over a dropdown: cancel a pending close
#   popup leave AREA           pointer left AREA, "NAME MONITOR" for a module or
#                              "dropdown": close after a grace period (unless it
#                              came back)
#   popup open NAME MONITOR    click on a module: open now, or close it if it
#                              has been open for a moment
#   popup close                close everything
#
# Every hover/keep/leave bumps a counter; a delayed open/close only happens if
# nothing else happened in between. That is what lets the pointer travel from
# a module down into its dropdown, and briefly overshoot, without it closing.
#
# eww runs each of these as a process of its own, so crossing from one area to
# the next starts a `leave` and a `hover` or `keep` at once, and either may get
# here first. So the area entered last is written down, and leaving any other
# one means nothing. Within one area the order can still be wrong; there, the
# delayed action looks at where the pointer really is.
#
# Each eww/hyprctl call costs 15-35ms, so the paths below make as few as
# possible: one `active-windows`, one batched `update`.

state="${XDG_RUNTIME_DIR:?}/eww-popup"
mkdir -p "$state"

dwell=0.1 # hover this long before a dropdown opens
grace=0.8 # leave for this long before it closes
settle=700 # ms: a click this soon after hovering opened it doesn't close it

# DROPDOWN_WIDTH (name -> px) comes from eww/default.nix, which also gives the
# yuck its widths, so the centring below always matches what eww draws.

# Note an event: increment the counter and print it. `enter AREA` makes AREA
# the one the pointer is in; `leave AREA` fails if it isn't that one.
bump() { # enter|leave AREA
  local n=0
  exec 8>"$state/lock"
  flock 8
  if [[ $1 == enter ]]; then
    echo "$2" >"$state/area"
  elif [[ $(cat "$state/area" 2>/dev/null) != "$2" ]]; then
    return 1
  fi
  if [[ -s $state/token ]]; then
    n=$(<"$state/token")
  fi
  n=$((n + 1))
  echo "$n" >"$state/token"
  flock -u 8
  echo "$n"
}

current_token() {
  cat "$state/token" 2>/dev/null || echo 0
}

# Opening and closing take a few eww calls, so only one process at a time may
# do them: two at once would each see no dropdown open, and leave both up.
# (The lock is let go of when the process ends.)
take_turn() {
  exec 7>"$state/turn"
  flock 7
}

# Is the pointer over a layer surface with this namespace?
pointer_over() { # NAMESPACE
  jq -en --arg ns "$1" --argjson layers "$(hyprctl -j layers)" --argjson c "$(hyprctl -j cursorpos)" '
    any($layers[].levels[][] | select(.namespace == $ns);
      $c.x >= .x and $c.x < .x + .w and $c.y >= .y and $c.y < .y + .h)' >/dev/null
}

# After the grace period, if nothing else happened: close the dropdown, unless
# the pointer is over it. After a `leave` that means it is back, or on a window
# covering part of the dropdown, so keep looking; after a `keep` it is where it
# should be, and a `leave` will follow.
close_later() { # keep|leave TOKEN
  while sleep "$grace" && [[ $(current_token) == "$2" ]]; do
    if pointer_over eww-dropdown; then
      if [[ $1 == keep ]]; then return 0; else continue; fi
    fi
    take_turn
    if [[ $(current_token) == "$2" ]] && ! form_open; then close_all; fi
    return 0
  done
}

valid() { # NAME MONITOR
  [[ -n ${DROPDOWN_WIDTH[$1]:-} ]] || { echo "popup: unknown popup $1" >&2; exit 2; }
  [[ $2 =~ ^[A-Za-z0-9._-]+$ ]] || { echo "popup: bad monitor name" >&2; exit 2; }
}

# Ids of the open dropdowns, one per line ("id: name" -> "id").
open_popups() {
  eww active-windows | awk -F': ' -v names="${!DROPDOWN_WIDTH[*]}" '
    BEGIN { split(names, n, " "); for (i in n) dropdown[n[i]] }
    $2 in dropdown { print $1 }'
}

# Put the dropdowns back in their minimal state: nothing revealed, no form,
# no status left over from an action that finished after the dropdown closed.
reset_state() {
  eww update bt_status='{"kind":"","text":""}' \
    wifi_form='{"id":"","ssid":"","kind":"","uuid":"","identity":"","domain":""}' \
    wifi_status='{"kind":"","text":""}' wifi_scanning=false \
    audio_show_apps=false audio_show_outputs=false audio_show_inputs=false \
    wifi_show_list=false bt_show_all=false dnd_show_list=false
  # the Wi-Fi form's secrets don't outlive the dropdown
  rm -f "$XDG_RUNTIME_DIR/eww-wifi/form.json" "$XDG_RUNTIME_DIR/eww-wifi/identity" \
    "$XDG_RUNTIME_DIR/eww-wifi/password" "$XDG_RUNTIME_DIR/eww-wifi/domain"
}

# Close the given popup ids.
close_ids() { # ID...
  (($# > 0)) || return 0
  eww close "$@" >/dev/null 2>&1 || true
  rm -f "$state/open"
  reset_state
}

close_all() {
  local -a ids
  mapfile -t ids < <(open_popups)
  close_ids "${ids[@]}"
}

now_ms() { echo $((${EPOCHREALTIME//[!0-9]/} / 1000)); }

# A half-filled Wi-Fi form keeps the dropdown until it's submitted or cancelled.
form_open() {
  [[ " $(open_popups | tr '\n' ' ') " == *" wifi-menu "* && $(eww get wifi_form 2>/dev/null | jq -r '.ssid // ""') != "" ]]
}

# Is NAME open on MONITOR, and has it been for longer than a click takes?
settled() { # NAME MONITOR
  local -a ids
  mapfile -t ids < <(open_popups)
  [[ " ${ids[*]} " == *" $1 "* && $(cat "$state/open" 2>/dev/null) == "$1 $2" ]] || return 1
  (($(now_ms) - $(cat "$state/opened-at" 2>/dev/null || echo 0) > settle))
}

# Open NAME on MONITOR, centred under the pointer and kept on screen,
# replacing whatever dropdown is open.
open_at_pointer() { # NAME MONITOR
  local name=$1 monitor=$2 x
  local -a ids
  mapfile -t ids < <(open_popups)
  # already open on this monitor? (state/open says where it was opened)
  if [[ " ${ids[*]} " == *" $name "* && $(cat "$state/open" 2>/dev/null) == "$name $monitor" ]]; then
    return 0
  fi
  x=$(jq -rn --arg m "$monitor" --argjson w "${DROPDOWN_WIDTH[$name]}" \
    --argjson monitors "$(hyprctl -j monitors)" --argjson cursor "$(hyprctl -j cursorpos)" '
    first($monitors[] | select(.name == $m)) as $mon
    # rotated by 90/270 degrees: the logical width is the mode height
    | ((if $mon.transform % 2 == 1 then $mon.height else $mon.width end) / $mon.scale | floor) as $screen
    | ($cursor.x - $mon.x - $w / 2) | floor
    | [., 0] | max | [., $screen - $w] | min')
  if ((${#ids[@]} > 0)); then
    eww close "${ids[@]}" >/dev/null 2>&1 || true
  fi
  reset_state
  open-window "$name" --arg monitor="$monitor" --arg x="${x}px"
  echo "$name $monitor" >"$state/open"
  now_ms >"$state/opened-at"
  if [[ $name == wifi-menu ]]; then
    wifi-menu scan auto 7>&- # it goes on for a while; don't hold the lock
  fi
}

case ${1:-} in
  hover)
    valid "${2:-}" "${3:-}"
    t=$(bump enter "$2 $3")
    (
      sleep "$dwell"
      [[ $(current_token) == "$t" ]] && pointer_over eww-bar || exit 0
      take_turn
      [[ $(current_token) == "$t" ]] && ! form_open || exit 0
      open_at_pointer "$2" "$3"
    ) &
    ;;
  keep)
    t=$(bump enter dropdown)
    close_later keep "$t" &
    ;;
  leave)
    t=$(bump leave "${*:2}") || exit 0
    close_later leave "$t" &
    ;;
  open)
    valid "${2:-}" "${3:-}"
    bump enter "$2 $3" >/dev/null
    take_turn
    if settled "$2" "$3"; then
      if ! form_open; then close_all; fi
    else
      open_at_pointer "$2" "$3"
    fi
    ;;
  close)
    bump enter none >/dev/null # nothing pending may open or close one later
    take_turn
    close_all
    ;;
  *)
    echo "usage: popup hover|open NAME MONITOR | popup leave AREA | popup keep|close" >&2
    exit 2
    ;;
esac

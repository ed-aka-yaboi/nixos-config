# Claude Code PreToolUse hook for AskUserQuestion: show each question as a
# claude-ask card (top-right, one button per option) so the user can answer
# without leaving what they're doing, and hand the answers back to Claude as
# updatedInput.answers (the documented way to answer it programmatically).
#
# Where the user is decides what happens. In a work session, by the machine
# attached to it that was used last (work-host clients):
#   - an AI master (flake.nix's aiMasters) other than this machine: the
#     cards show on its screen, over ssh, unless the focused window there
#     is this session's own (the user is in the terminal)
#   - another machine without the bar: the terminal prompt
#   - nobody attached (unless this machine is a master: then here): the
#     user is away. The question is refused with a note telling Claude to
#     watch for the user with `work-host wait-client`, carry on with what
#     doesn't depend on it, and ask again then.
# A master that doesn't answer over ssh: if it answers a ping, the terminal
# prompt (the user may be at it); if not, it's as if it weren't attached,
# and the next machine decides.
# Otherwise (this machine, or not in a work session), the cards show here.
#
# Falls back to the normal terminal prompt (prints nothing, exits 0) when:
#   - here, a terminal is the focused window: the user is at the keyboard
#   - any question is multi-select: cards are single-choice
#   - the user presses ✕ on a card, or doesn't answer within 5 minutes
#
# Wired up in ~/.claude/settings.json by home.activation.claudeAskHook.

input=$(cat)
[[ $(jq -r '.tool_name // ""' <<<"$input") == AskUserQuestion ]] || exit 0

self=$(uname -n)
read -ra masters <<<"${AI_MASTERS:-}"

# Refuse the question, telling Claude why and what to do instead.
away() { # WHY
  local reason="Nobody can answer this right now: $1. Don't wait for the answer. \
First start a Monitor on \`work-host wait-client\` (it prints a machine's name once \
the user is back at this work session: attaches, or types in it again). Then carry \
on with everything that doesn't depend on the answer, avoiding locking in a guess, \
and ask this question again when the monitor fires."
  jq -nc --arg reason "$reason" '{
    hookSpecificOutput: {
      hookEventName: "PreToolUse",
      permissionDecision: "deny",
      permissionDecisionReason: $reason
    }
  }'
  exit 0
}

is_master() { [[ " ${masters[*]} " == *" $1 "* ]]; }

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

# Decide where the cards go, from $attached (work-host clients: the
# machines attached to this work session, the one used last first): sets
# target to a master's name, or to "" for here. Exits (terminal prompt, or
# refused) when it's neither.
detached=""
choose() {
  local latest
  target="" detached=""
  latest=$(head -n 1 <<<"$attached")
  if [[ -z $latest ]]; then
    # this machine's screen may still be watched (the bar is here); no
    # terminal here can be this session's (nothing is attached)
    is_master "$self" || away "${1:-no machine is attached to this work session (the user closed its window, or their machine is asleep)}"
    detached=1
  elif [[ $latest != "$self" ]]; then
    # someone at a terminal on a machine without the bar: ask there
    is_master "$latest" || exit 0
    target=$latest
  fi
  if [[ -z $target && -z $detached ]]; then
    local active
    active=$(hyprctl activewindow -j 2>/dev/null | jq -r '.class // ""' 2>/dev/null || true)
    case $active in
      com.mitchellh.ghostty | kitty | foot | Alacritty | org.wezfurlong.wezterm | work.session.*) exit 0 ;;
    esac
  fi
}
# outside a work session: as if this machine were the one attached
attached=$(work-host clients 2>/dev/null) || attached=$self
choose

jq -e '.tool_input.questions | length > 0 and all(.multiSelect != true)' <<<"$input" >/dev/null || exit 0

# Ask with claude-ask --stdin, here or (--remote) over ssh on the master, its
# arguments on the first line of its stdin. We hold the other end of that
# stdin, so if Claude gives up on the question (this hook is killed), the
# card closes. Sets choice; returns claude-ask's status, or 255 if ssh
# failed. Not in a subshell: only this process may hold that stdin open.
ask() { # ARGS...
  local rc=0 pid tmpdir=${XDG_RUNTIME_DIR:-/tmp}
  # left behind by a hook that was killed
  find "$tmpdir" -maxdepth 1 -name 'claude-ask-hook.*' -mmin +60 -delete 2>/dev/null || true
  out=$(mktemp -p "$tmpdir" claude-ask-hook.XXXXXX)
  trap 'rm -f "$out"' EXIT
  if [[ -n $target ]]; then
    exec 5> >(exec ssh -o BatchMode=yes -o ConnectTimeout=10 \
      -o ServerAliveInterval=15 -o ServerAliveCountMax=2 \
      "ts.$target" claude-ask --remote >"$out" 2>/dev/null)
  else
    exec 5> >(exec claude-ask --stdin >"$out" 2>/dev/null)
  fi
  pid=$! # ssh's or claude-ask's, so wait gives its status
  # (not jq --args: it would take an argument like --title as its own option)
  printf '%s\0' "$@" | jq -Rsc 'split("\u0000") | .[:-1]' >&5
  wait "$pid" || rc=$?
  exec 5>&-
  choice=$(cat "$out")
  rm -f "$out"
  return "$rc"
}

where=$(basename "$(jq -r '.cwd // "claude"' <<<"$input")")
project=$(work-host here 2>/dev/null || true)
answers='{}'
count=$(jq '.tool_input.questions | length' <<<"$input")
for ((i = 0; i < count; i++)); do
  question=$(jq -r --argjson i "$i" '.tool_input.questions[$i].question' <<<"$input")
  header=$(jq -r --argjson i "$i" '.tool_input.questions[$i].header // ""' <<<"$input")
  # "label<TAB>description" per option; claude-ask prints just the label
  mapfile -t options < <(jq -r --argjson i "$i" \
    '.tool_input.questions[$i].options[] | [.label, (.description // "" | gsub("[\t\n]"; " "))] | join("\t")' <<<"$input")
  title="Claude · $where${header:+ · $header}"
  while :; do
    rc=0
    if [[ -z $target ]]; then
      ask --title "$title" --timeout 300 -- "$question" "${options[@]}" || rc=$?
      ((rc == 0)) || exit 0 # dismissed or timed out
      break
    fi
    # In the session's own window there (its title is "<this machine> ·
    # <project>"), the user is in the terminal: ask there. Only before the
    # first answer, or the terminal would ask that one again.
    skip=()
    if ((i == 0)); then skip=(--skip-if-focused "$self · $project"); fi
    ask --title "$self · $title" --timeout 300 "${skip[@]}" \
      -- "$question" "${options[@]}" || rc=$?
    if ((rc == 255)); then
      # ssh failed. If the machine answers at all, the user may well be at
      # its terminal: ask there. If not, try the next machine attached.
      answers_ping "$target" && exit 0
      attached=$(grep -vxF "$target" <<<"$attached" || true)
      choose "$target, the machine the user is attached from, isn't answering (asleep, or the connection dropped)"
      continue
    fi
    ((rc == 0)) || exit 0 # dismissed, timed out, or they're in the terminal
    break
  done
  answers=$(jq -c --arg q "$question" --arg a "$choice" '. + {($q): $a}' <<<"$answers")
done

jq -c --argjson answers "$answers" '{
  hookSpecificOutput: {
    hookEventName: "PreToolUse",
    permissionDecision: "allow",
    updatedInput: (.tool_input + {answers: $answers})
  }
}' <<<"$input"

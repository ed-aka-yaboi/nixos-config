# Claude Code PreToolUse hook for AskUserQuestion: show the questions as one
# claude-ask card (top-right; all the questions at once, queued behind other
# sessions' cards) so the user can answer without leaving what they're
# doing, and hand the answers back to Claude as updatedInput.answers (the
# documented way to answer it programmatically).
#
# claude-ask decides where the card goes (see "Where the user is" in it):
# here, an AI master's screen over ssh, or nowhere. With
# --defer-to-terminal, a user at a terminal is asked there instead.
#
# Falls back to the normal terminal prompt (prints nothing, exits 0) when:
#   - the user is at a terminal: focused here, on a machine without the
#     card, or this session's own window on the master
#   - the user presses ✕, or doesn't answer within 15 minutes
#   - a question is left unanswered
# If nobody can answer at all (nobody attached to the work session), the
# question is refused, telling Claude to watch for the user with
# `work-host wait-client`, carry on with what doesn't depend on it, and ask
# again then.
#
# Wired up in ~/.claude/settings.json by home.activation.claudeAskHook.

input=$(cat)
[[ $(jq -r '.tool_name // ""' <<<"$input") == AskUserQuestion ]] || exit 0

# Each question as a choice the user can also answer in their own words
# (AskUserQuestion always offers "Other"); an option's preview shows under
# the options when it's picked.
form=$(jq -c '.tool_input.questions as $qs | {
  title: (if ($qs | length) == 1 then ($qs[0].header // "Question") else "\($qs | length) questions" end),
  items: [$qs | to_entries[] | {
    type: "choice", id: "q\(.key)", header: (.value.header // ""),
    question: .value.question, multi: (.value.multiSelect == true), other: true,
    options: [.value.options[] | {label, description: (.description // ""), preview: (.preview // "")}]}]}' <<<"$input")

errors=$(mktemp)
trap 'rm -f "$errors"' EXIT
rc=0
answers=$(cd "$(jq -r '.cwd // "."' <<<"$input")" 2>/dev/null || true
  claude-ask --defer-to-terminal --timeout 900 - <<<"$form" 2>"$errors") || rc=$?

if ((rc == 5)); then
  jq -nc --arg reason "$(sed 's/^claude-ask: //' "$errors")" '{
    hookSpecificOutput: {
      hookEventName: "PreToolUse",
      permissionDecision: "deny",
      permissionDecisionReason: $reason
    }
  }'
  exit 0
fi
((rc == 0)) || exit 0 # the terminal, dismissed or timed out

# {"q0": "label" or ["a", "b"]} back to {"<question>": "label" / "a, b"};
# nothing (so the terminal asks) if one was left unanswered
jq -c --argjson a "$answers" '
  .tool_input as $ti
  | [$ti.questions | to_entries[]
      | {key: .value.question, value: ($a["q\(.key)"] | if type == "array" then join(", ") else . end)}]
  | if any(.[]; .value == null or .value == "") then empty else
      {hookSpecificOutput: {
        hookEventName: "PreToolUse",
        permissionDecision: "allow",
        updatedInput: ($ti + {answers: from_entries})}}
    end' <<<"$input"

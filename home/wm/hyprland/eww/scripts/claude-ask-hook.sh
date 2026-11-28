# Claude Code PreToolUse hook for AskUserQuestion: show each question as a
# claude-ask card (top-right, one button per option) so the user can answer
# without leaving what they're doing, and hand the answers back to Claude as
# updatedInput.answers (the documented way to answer it programmatically).
#
# Falls back to the normal terminal prompt (prints nothing, exits 0) when:
#   - a terminal is the focused window: the user is at the keyboard already
#   - any question is multi-select: cards are single-choice
#   - the user presses ✕ on a card, or doesn't answer within 5 minutes
#
# Wired up in ~/.claude/settings.json by home.activation.claudeAskHook.

input=$(cat)
[[ $(jq -r '.tool_name // ""' <<<"$input") == AskUserQuestion ]] || exit 0

active=$(hyprctl activewindow -j 2>/dev/null | jq -r '.class // ""' 2>/dev/null || true)
case $active in
  com.mitchellh.ghostty | kitty | foot | Alacritty | org.wezfurlong.wezterm) exit 0 ;;
esac

jq -e '.tool_input.questions | length > 0 and all(.multiSelect != true)' <<<"$input" >/dev/null || exit 0

where=$(basename "$(jq -r '.cwd // "claude"' <<<"$input")")
answers='{}'
count=$(jq '.tool_input.questions | length' <<<"$input")
for ((i = 0; i < count; i++)); do
  question=$(jq -r --argjson i "$i" '.tool_input.questions[$i].question' <<<"$input")
  header=$(jq -r --argjson i "$i" '.tool_input.questions[$i].header // ""' <<<"$input")
  # "label<TAB>description" per option; claude-ask prints just the label
  mapfile -t options < <(jq -r --argjson i "$i" \
    '.tool_input.questions[$i].options[] | [.label, (.description // "" | gsub("[\t\n]"; " "))] | join("\t")' <<<"$input")
  choice=$(claude-ask --title "Claude · $where${header:+ · $header}" --timeout 300 "$question" "${options[@]}") || exit 0
  answers=$(jq -c --arg q "$question" --arg a "$choice" '. + {($q): $a}' <<<"$answers")
done

jq -c --argjson answers "$answers" '{
  hookSpecificOutput: {
    hookEventName: "PreToolUse",
    permissionDecision: "allow",
    updatedInput: (.tool_input + {answers: $answers})
  }
}' <<<"$input"

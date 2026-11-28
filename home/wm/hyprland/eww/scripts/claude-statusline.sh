# Claude Code status line (settings.json: "statusLine": {"type": "command",
# "command": "claude-statusline"}).
#
# Claude Code pipes session JSON on stdin; for Pro/Max plans it includes
# rate_limits.{five_hour,seven_day}.{used_percentage,resets_at} once the
# session has had an API response. We cache that for the eww bar and print a
# short status line.

input=$(cat)
cache="${XDG_CACHE_HOME:-$HOME/.cache}/claude-usage.json"

if rate_limits=$(jq -ce '.rate_limits // empty' <<<"$input" 2>/dev/null); then
  mkdir -p "${cache%/*}"
  tmp=$(mktemp "$cache.XXXXXX")
  jq -nc --argjson rate_limits "$rate_limits" '{$rate_limits, updated_at: now}' >"$tmp"
  mv -f "$tmp" "$cache"
fi

jq -r '
  def pct($label): if .used_percentage then "\($label) \(.used_percentage | round)%" else empty end;
  [ (.model.display_name // "Claude"),
    (.rate_limits.five_hour // {} | pct("5h")),
    (.rate_limits.seven_day // {} | pct("7d"))
  ] | join(" · ")' <<<"$input" 2>/dev/null || echo "Claude"

# Claude plan usage for the eww bar, as one line of JSON:
#   {available, five, week, level, icon, text,        <- the bar: the bigger of
#                                                        the two, labelled 5h/7d
#    five_fill, five_empty, five_reset,               <- the dropdown: 12-cell
#    week_fill, week_empty, week_reset, updated,         meters, reset times
#    tooltip}
#
# Reads the cache that claude-statusline writes from Claude Code's status line
# input. A window whose resets_at has passed counts as 0%.

cache="${XDG_CACHE_HOME:-$HOME/.cache}/claude-usage.json"

if [[ ! -s $cache ]]; then
  jq -nc '{available: false, five: 0, week: 0, level: "none", icon: "󰫢", text: "—",
    five_fill: "", five_empty: "────────────", five_reset: "",
    week_fill: "", week_empty: "────────────", week_reset: "",
    updated: "no data yet: Claude Code fills this in after its next reply",
    tooltip: "No Claude usage data yet.\nClaude Code writes it from its status line (claude-statusline)\nafter its next reply in a session."}'
  exit 0
fi

jq -c '
  def dur:
    floor
    | if . < 3600 then "\(. / 60 | floor)m"
      elif . < 86400 then "\(. / 3600 | floor)h \(. % 3600 / 60 | floor)m"
      else "\(. / 86400 | floor)d \(. % 86400 / 3600 | floor)h" end;
  def cells($n; $c): [range($n)] | map($c) | join("");
  def window($w; $fmt):
    if ($w.resets_at // 0) > now then
      {pct: ($w.used_percentage // 0 | round),
       reset: "resets in \($w.resets_at - now | dur) · \($w.resets_at | strflocaltime($fmt))"}
    else {pct: 0, reset: "fresh window"} end;
  def meter($pct): ($pct / 100 * 12 | round | [., 12] | min) as $n
    | {fill: cells($n; "━"), empty: cells(12 - $n; "─")};

  window(.rate_limits.five_hour; "%H:%M") as $five
  | window(.rate_limits.seven_day; "%a %H:%M") as $week
  | ([$five.pct, $week.pct] | max) as $worst
  | (now - .updated_at | if . < 60 then "updated just now" else "updated \(dur) ago" end) as $updated
  | {
      available: true,
      five: $five.pct,
      week: $week.pct,
      level: (if $worst >= 90 then "crit" elif $worst >= 70 then "warn" else "ok" end),
      # whichever window is further along, and which one it is
      icon: (if $week.pct > $five.pct then "7d" else "5h" end),
      text: "\($worst)%",
      five_fill: meter($five.pct).fill,
      five_empty: meter($five.pct).empty,
      five_reset: $five.reset,
      week_fill: meter($week.pct).fill,
      week_empty: meter($week.pct).empty,
      week_reset: $week.reset,
      updated: $updated,
      tooltip: "Claude: 5-hour \($five.pct)% · weekly \($week.pct)%\nhover for details"
    }' "$cache"

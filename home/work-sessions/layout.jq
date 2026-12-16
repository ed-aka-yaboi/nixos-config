# Reads or rewrites a tmux window layout (#{window_layout}, JSON since tmux
# 3.8) for work-pane. Named arguments (--arg): op, and what it needs of
# pane, dir, h, v, dx, dy.
#
#   flip     the split that directly holds pane `pane` flips: side by side
#            becomes stacked and back; every split keeps its proportions
#   balance  every tiled pane gets the same share of the window: each split
#            is shared out by the number of panes in each of its cells
#   resize   moves a border of pane `pane` by `dx` columns and `dy` rows
#            (as far as the cells on both sides allow): on side `h` (L or
#            R) and side `v` (U or D), each the nearest border on that side
#            in any split above the pane; "" for none
#   edges    prints the sides of pane `pane` that have such a border, as
#            letters of "LRUD"
#   panes    prints the window's pane ids, sorted, floating ones too
#   partner  prints the pane next to pane `pane` in its own split towards
#            `dir` (left/right/up/down), when that is a single pane: where
#            dwindle's movewindow swaps the two; else ""
#
# The rewrites print the whole layout, with every cell's position and size
# worked out again from the window's: tmux refuses a layout whose sizes
# don't add up, and one with a cell smaller than its panes. A floating pane
# stays in the tree, as a cell with "z" (and a split of nothing but
# floating panes, with no "z" of its own); it takes no room in its split
# and is left as it is.

def arg($name): $ARGS.named[$name] // "";

def floating: has("z") or (.c != null and all(.c[]; floating));

# tmux lists a split whose panes all float as a cell 0 wide, and then
# refuses that layout back: its floating panes go up into the split above
def hoist:
  if .c then
    .c |= ([.[] | if .c != null and (has("z") | not) and floating then (.. | objects | select(.c == null)) else . end]
           | map(hoist))
  else . end;

# the tiled cells of a split, by index in .c
def tiled_indices: [.c | to_entries[] | select(.value | floating | not) | .key];

def panes: if .c then [.c[] | select(floating | not) | panes] | add // 0 else 1 end;

# the fewest columns ($axis "h") or rows ("v") the cell fits in
def minsize($axis):
  if .c == null then 1
  else [.c[] | select(floating | not) | minsize($axis)] as $m
    | if .t == $axis then ($m | add) + ($m | length) - 1 else $m | max end
  end;

# the path of pane `pane` (a tiled leaf) from the root cell
def pane_path: first(paths(type == "object" and .c == null and .I? == arg("pane") and (has("z") | not)));

# the nearest border on $side of the cell at $p, in a split of type $axis:
# [the split's path, the index of the cell before the border, after it]
def border($p; $axis; $side):
  if ($p | length) == 0 then empty
  else ($p[:-2]) as $up | $p[-1] as $i | getpath($up) as $split
    | ($split | tiled_indices) as $idx | ($idx | index($i)) as $at
    | if $split.t == $axis and ($side == "R" or $side == "D") and $at < ($idx | length) - 1 then [$up, $i, $idx[$at + 1]]
      elif $split.t == $axis and ($side == "L" or $side == "U") and $at > 0 then [$up, $idx[$at - 1], $i]
      else border($up; $axis; $side)
      end
  end;

# .wt: the share each tiled cell gets of its split
def weights($by):
  if .c then .t as $t
    | .c |= map(if floating then . else .wt = (if $by == "panes" then panes elif $t == "h" then .w else .h end) | weights($by) end)
  else . end;

def flip:
  if .c then
    (if any(.c[]; .I? == arg("pane")) then .t = (if .t == "h" then "v" else "h" end) else . end)
    | .c |= map(flip)
  else . end;

# moves the border on $side by $d cells (weights must be sizes)
def shift($axis; $side; $d):
  if $side == "" or $d == 0 then .
  else (pane_path) as $p
    | (first(border($p; $axis; $side)) // null) as $b
    | if $b == null then .
      else (if $axis == "h" then "w" else "h" end) as $size
        | getpath($b[0] + ["c", $b[1]]) as $before | getpath($b[0] + ["c", $b[2]]) as $after
        | ([$d, $after[$size] - ($after | minsize($axis))] | min) as $d
        | ([$d, ($before | minsize($axis)) - $before[$size]] | max) as $d
        | setpath($b[0] + ["c", $b[1], "wt"]; $before[$size] + $d)
        | setpath($b[0] + ["c", $b[2], "wt"]; $after[$size] - $d)
      end
  end;

# A split of $k tiled cells has $k - 1 separator lines between them. Each
# cell gets its share of the room, but never less than its panes need
# (taken from the cells with most to spare); what rounding leaves over goes
# one cell each, from the first.
def fit($x; $y; $w; $h):
  .x = $x | .y = $y | .w = $w | .h = $h
  # (a window whose panes all float has no tiled cells: nothing to fit)
  | if .c and (tiled_indices | length) > 0 then
      .t as $t
      | tiled_indices as $idx
      | ($idx | length) as $k
      | ((if $t == "h" then $w else $h end) - ($k - 1)) as $room
      | ([$idx[] as $i | .c[$i].wt] | add) as $total
      | [$idx[] as $i | .c[$i] | minsize($t)] as $mins
      | [range(0; $k) as $j | [($room * .c[$idx[$j]].wt / $total | floor), $mins[$j]] | max] as $sizes
      | ($room - ($sizes | add)) as $rest
      | (if $rest >= 0 then reduce range(0; $rest) as $n ($sizes; .[$n % $k] += 1)
         else reduce range(0; - $rest) as $n ($sizes;
           . as $now | ([range(0; $k)] | max_by($now[.] - $mins[.])) as $j | .[$j] -= 1)
         end) as $sizes
      | reduce range(0; $k) as $j ({node: ., at: 0};
          $sizes[$j] as $size
          | .at as $at
          | $idx[$j] as $i
          | .node.c[$i] |= (if $t == "h" then fit($x + $at; $y; $size; $h) else fit($x; $y + $at; $w; $size) end)
          | .at = $at + $size + 1)
      | .node
    else . end;

def unweighted: del(.wt) | if .c then .c |= map(unweighted) else . end;

def refit: fit(.x; .y; .w; .h) | unweighted;

.L |= hoist
| arg("op") as $op
| if $op == "flip" then .L |= (weights("sizes") | flip | refit)
  elif $op == "balance" then .L |= (weights("panes") | refit)
  elif $op == "resize" then
    .L |= (weights("sizes")
      | shift("h"; arg("h"); arg("dx") | tonumber)
      | shift("v"; arg("v"); arg("dy") | tonumber)
      | refit)
  elif $op == "edges" then
    .L | (pane_path) as $p
    | [("L", "R") as $s | select(first(border($p; "h"; $s)) != null) | $s]
    + [("U", "D") as $s | select(first(border($p; "v"; $s)) != null) | $s]
    | join("")
  elif $op == "panes" then
    [.L | .. | objects | select(.c == null) | .I] | sort | join(" ")
  elif $op == "partner" then
    .L | (pane_path) as $p
    | (if arg("dir") == "left" or arg("dir") == "right" then "h" else "v" end) as $axis
    | if ($p | length) == 0 then ""
      else getpath($p[:-2]) as $split | ($split | tiled_indices) as $idx | ($idx | index($p[-1])) as $at
        | (if arg("dir") == "left" or arg("dir") == "up" then $at - 1 else $at + 1 end) as $next
        | if $split.t == $axis and $next >= 0 and $next < ($idx | length) and $split.c[$idx[$next]].c == null
          then $split.c[$idx[$next]].I else "" end
      end
  else error("layout.jq: no op \(arg("op"))")
  end

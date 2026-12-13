# Flips the split that directly holds pane $pane in a tmux window layout
# (#{window_layout}, JSON since tmux 3.8): side by side becomes stacked and
# back. Every cell's position and size is then worked out again from the
# window's, each split shared out in the proportions it had: tmux refuses a
# layout whose sizes don't add up. Used by work-pane toggle-split.

# .wt: the share each cell had of its split
def weights:
  if .c? then .t as $t | .c |= map(.wt = (if $t == "h" then .w else .h end) | weights) else . end;

def flip:
  if .c? then
    (if any(.c[]; .I? == $pane) then .t = (if .t == "h" then "v" else "h" end) else . end)
    | .c |= map(flip)
  else . end;

# a split of $k cells has $k - 1 separator lines between them
def fit($x; $y; $w; $h):
  .x = $x | .y = $y | .w = $w | .h = $h
  | if .c? then
      .t as $t
      | (.c | length) as $k
      | ((if $t == "h" then $w else $h end) - ($k - 1)) as $room
      | ([.c[].wt] | add) as $total
      | [.c[].wt | ($room * . / $total | floor)] as $sizes
      | ($room - ($sizes | add)) as $rest
      | reduce range(0; $k) as $i ({node: ., at: 0};
          ($sizes[$i] + (if $i == $k - 1 then $rest else 0 end)) as $size
          | .at as $at
          | .node.c[$i] |= (if $t == "h" then fit($x + $at; $y; $size; $h) else fit($x; $y + $at; $w; $size) end)
          | .at = $at + $size + 1)
      | .node
    else . end;

def unweighted: del(.wt) | if .c? then .c |= map(unweighted) else . end;

.L |= (weights | flip | fit(.x; .y; .w; .h) | unweighted)

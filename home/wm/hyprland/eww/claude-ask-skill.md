---
name: ask-card
description: Ask the user something on their screen as a rich card, with markdown, images, SVG, Vega-Lite charts, Graphviz graphs, tables and code, and inputs beyond multiple choice (multi-select, free text, number sliders, yes/no, dates, colours). Use instead of AskUserQuestion when a picture, chart or diff would help them decide, or when you need typed, numeric, date or colour answers. Cards from every session queue up in one place.
---

# claude-ask: rich questions on the user's screen

`claude-ask FORM` shows a card in the top-right corner of the screen the
user is at (in a work session, the AI master they're attached from, over
ssh). It blocks until they answer, then prints the answers as JSON. Cards
from all sessions and hosts queue in one window that the user pages through,
so yours may wait behind others: **run it with `run_in_background: true`**
and carry on with work that doesn't depend on the answer; you're notified
when it exits.

`claude-ask --help` has the full form reference. The essentials:

```json
{"title": "Pick a chart style",
 "items": [
  {"type": "markdown", "text": "Latency since the change:"},
  {"type": "chart", "spec": {"data": {"values": [{"day": "Mon", "ms": 120}, {"day": "Tue", "ms": 80}]},
    "mark": "line", "encoding": {"x": {"field": "day", "type": "ordinal"}, "y": {"field": "ms", "type": "quantitative"}}}},
  {"type": "choice", "id": "keep", "question": "Keep the change?", "options": ["Keep", "Revert"]},
  {"type": "text", "id": "why", "question": "Anything to add?"}
 ]}
```

prints `{"keep": "Keep", "why": "..."}`.

- Content: `markdown` (headings, lists, tables, fenced code with syntax
  highlighting), `code`, `table`, `image` (`path` to PNG/JPEG/GIF/WebP/SVG,
  relative to the working directory), `svg` (inline), `chart` (a Vega-Lite
  spec with inline data), `graph` (Graphviz `dot`). Pictures are fitted to
  400px wide and charts and graphs are themed to match the bar, so don't
  set colours or backgrounds unless they carry meaning.
- Inputs (each needs a unique `id`; `question` takes inline markdown):
  `choice` (`options` as strings or `{label, description, preview}`;
  `multi` for a list; `other` to allow a typed answer), `confirm` (true or
  false), `text` (one line; `secret` hides it), `number` (a slider: `min`,
  `max`, `step`, `unit`), `date` (`YYYY-MM-DD`), `color` (`#rrggbb`).
  Unanswered fields come back null.
- A form whose only input is one single choice answers on the first click.
- Check a form without showing it: `claude-ask --check FORM`.
- FORM is a file path, `-` for stdin, or the JSON itself. For one quick
  choice: `claude-ask "Question?" "Option A" "Option B"` prints the label.

Exit status: 0 answered; 1 the user declined (✕); 2 bad form (stderr says
what); 3 the user is at a terminal with no card: ask there instead
(AskUserQuestion or plain text); 5 nobody's around: follow the stderr
instructions (Monitor `work-host wait-client`, carry on, ask again when it
fires); 124 no answer before the timeout (default 900s, `--timeout SECS`).

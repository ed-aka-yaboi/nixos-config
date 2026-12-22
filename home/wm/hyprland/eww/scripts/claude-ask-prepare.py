"""claude-ask-prepare: check a claude-ask form and render it for the card.

Reads a form (JSON, see `claude-ask --help`) on stdin and prints it as one
line of JSON for the card: text as Pango markup, every picture (image file,
SVG, Vega-Lite chart, Graphviz graph) as a PNG/JPEG/GIF embedded in base64,
since the card may show on another machine. Relative image paths are taken
from the current directory.

Problems with the form go to stderr, one per line, and exit 2.

CLAUDE_ASK_THEME (a JSON file: base00..base0F, font) colours charts, graphs
and highlighted code like the bar.
"""

import base64
import io
import json
import os
import re
import subprocess
import sys
import tempfile
import xml.etree.ElementTree as ET
from html import escape

from PIL import Image
from pygments import highlight
from pygments.formatters import PangoMarkupFormatter
from pygments.lexers import TextLexer, get_lexer_by_name
from pygments.style import Style
from pygments.token import (Comment, Error, Generic, Keyword, Literal, Name,
                            Number, Operator, String)
from pygments.util import ClassNotFound

WIDTH = 400  # px of content across the card
MAX_INPUT = 25 * 1024 * 1024  # biggest image file taken
TOOL_TIMEOUT = 60  # s for vl2svg, dot, rsvg-convert

THEME = {
    "base00": "#1d1f21", "base01": "#282a2e", "base02": "#373b41",
    "base03": "#969896", "base04": "#b4b7b4", "base05": "#c5c8c6",
    "base06": "#e0e0e0", "base07": "#ffffff", "base08": "#cc6666",
    "base09": "#de935f", "base0A": "#f0c674", "base0B": "#b5bd68",
    "base0C": "#8abeb7", "base0D": "#81a2be", "base0E": "#b294bb",
    "base0F": "#a3685a", "font": "monospace",
}
if os.environ.get("CLAUDE_ASK_THEME"):
    with open(os.environ["CLAUDE_ASK_THEME"]) as theme:
        THEME.update(json.load(theme))
C = THEME
PALETTE = [C[k] for k in ("base0D", "base0B", "base0A", "base0E", "base0C",
                          "base09", "base08", "base0F")]


class FormError(Exception):
    pass


# ---------------------------------------------------------------- markup ---

def valid_markup(markup):
    try:
        ET.fromstring("<m>" + markup + "</m>")
        return True
    except ET.ParseError:
        return False


def inline(text):
    """Markdown inline syntax (code, bold, italic, strike, links) to
    Pango markup. Falls back to plain text if the result doesn't nest."""
    parts = re.split(r"(`+)(.+?)\1", text)
    out = []
    for i in range(0, len(parts), 3):
        s = escape(parts[i])
        s = re.sub(r"\[([^\]]+)\]\(([^)\s]+)\)",
                   r'<a href="\2">\1</a>', s)
        s = re.sub(r"\*\*(.+?)\*\*|__(.+?)__",
                   lambda m: "<b>" + (m[1] or m[2]) + "</b>", s)
        s = re.sub(r"(?<![\w*])\*(?![\s*])(.+?)(?<![\s*])\*(?![\w*])",
                   r"<i>\1</i>", s)
        s = re.sub(r"(?<![\w_])_(?![\s_])(.+?)(?<![\s_])_(?![\w_])",
                   r"<i>\1</i>", s)
        s = re.sub(r"~~(.+?)~~", r"<s>\1</s>", s)
        out.append(s)
        if i + 2 < len(parts):
            out.append('<tt><span foreground="%s">%s</span></tt>'
                       % (C["base0C"], escape(parts[i + 2].strip())))
    markup = "".join(out)
    return markup if valid_markup(markup) else escape(text)


class CodeStyle(Style):
    background_color = C["base01"]
    styles = {
        Comment: "italic " + C["base03"],
        Keyword: "bold " + C["base0E"],
        Name.Function: C["base0D"],
        Name.Class: "bold " + C["base0A"],
        Name.Builtin: C["base0C"],
        Name.Decorator: C["base0F"],
        Name.Tag: C["base08"],
        Name.Attribute: C["base0A"],
        Name.Variable: C["base08"],
        String: C["base0B"],
        Number: C["base09"],
        Literal: C["base09"],
        Operator: C["base0C"],
        Generic.Inserted: C["base0B"],
        Generic.Deleted: C["base08"],
        Generic.Heading: "bold " + C["base0D"],
        Generic.Subheading: C["base0C"],
        Error: C["base08"],
    }


def code_markup(code, lang=""):
    try:
        lexer = get_lexer_by_name(lang) if lang else TextLexer()
    except ClassNotFound:
        lexer = TextLexer()
    markup = highlight(code.rstrip("\n"), lexer,
                       PangoMarkupFormatter(style=CodeStyle)).rstrip("\n")
    # the formatter wraps it all in <tt>...</tt>, ending in a newline
    markup = re.sub(r"\n(</span>)?</tt>$", r"\1</tt>", markup)
    if not valid_markup(markup):
        markup = "<tt>" + escape(code.rstrip("\n")) + "</tt>"
    return markup


TABLE_SEP = re.compile(r"^\s*\|?\s*:?-{2,}:?\s*(\|\s*:?-{2,}:?\s*)*\|?\s*$")


def cells(line):
    line = line.strip()
    if line.startswith("|"):
        line = line[1:]
    if line.endswith("|") and not line.endswith("\\|"):
        line = line[:-1]
    parts = re.split(r"(?<!\\)\|", line)
    return [c.strip().replace("\\|", "|") for c in parts]


def markdown(text):
    """Markdown to card items: text runs (Pango markup), code blocks and
    tables as their own items, so they get their own boxes."""
    items, para, lines = [], [], text.split("\n")
    blocks = []  # markup pieces of the current text run

    def flush_para():
        if para:
            blocks.append(inline(" ".join(para)))
            para.clear()

    def flush_text():
        flush_para()
        if blocks:
            items.append({"k": "md", "markup": "\n\n".join(blocks)})
            blocks.clear()

    i = 0
    while i < len(lines):
        line = lines[i]
        fence = re.match(r"^\s*(```+|~~~+)\s*([\w+#.-]*)", line)
        if fence:
            flush_text()
            body, i = [], i + 1
            while i < len(lines) and not lines[i].strip().startswith(
                    fence[1]):
                body.append(lines[i])
                i += 1
            items.append({"k": "code",
                          "markup": code_markup("\n".join(body), fence[2])})
            i += 1
            continue
        if ("|" in line and i + 1 < len(lines)
                and TABLE_SEP.match(lines[i + 1])):
            flush_text()
            head, rows, i = cells(line), [], i + 2
            while i < len(lines) and "|" in lines[i] and lines[i].strip():
                rows.append(cells(lines[i]))
                i += 1
            items.append(table_item(head, rows))
            continue
        heading = re.match(r"^\s*(#{1,6})\s+(.*?)\s*#*\s*$", line)
        bullet = re.match(r"^(\s*)[-*+]\s+(.*)$", line)
        number = re.match(r"^(\s*)(\d+)[.)]\s+(.*)$", line)
        quote = re.match(r"^\s*>\s?(.*)$", line)
        if not line.strip():
            flush_para()
        elif re.match(r"^\s*([-*_])(\s*\1){2,}\s*$", line):
            flush_para()
            blocks.append('<span foreground="%s">%s</span>'
                          % (C["base02"], "─" * 44))
        elif heading:
            flush_para()
            size = {1: "x-large", 2: "large"}.get(len(heading[1]), "medium")
            blocks.append('<span size="%s" weight="bold">%s</span>'
                          % (size, inline(heading[2])))
        elif bullet or number:
            flush_para()
            m = bullet or number
            depth = len(m[1].expandtabs(4)) // 2
            mark = "•" if bullet else m[2] + "."
            item = "  " * depth + mark + " " + inline(m[len(m.groups())])
            # list items stay on consecutive lines
            if blocks and blocks[-1].startswith("\x00list"):
                blocks[-1] += "\n" + item
            else:
                blocks.append("\x00list" + item)
        elif quote:
            flush_para()
            blocks.append('<span foreground="%s">▎ %s</span>'
                          % (C["base04"], inline(quote[1])))
        else:
            para.append(line.strip())
        i += 1
    flush_text()
    for it in items:
        if it["k"] == "md":
            it["markup"] = it["markup"].replace("\x00list", "")
    return items


def table_item(head, rows):
    width = max([len(head)] + [len(r) for r in rows])
    if width > 6:
        raise FormError("a table has %d columns; the card fits 6" % width)

    def pad(r):
        return [inline(c) for c in r] + [""] * (width - len(r))
    return {"k": "table", "head": pad(head), "rows": [pad(r) for r in rows]}


# -------------------------------------------------------------- pictures ---

def run(cmd, data, what):
    try:
        p = subprocess.run(cmd, input=data, capture_output=True,
                           timeout=TOOL_TIMEOUT)
    except subprocess.TimeoutExpired:
        raise FormError("%s: took over %ds" % (what, TOOL_TIMEOUT))
    if p.returncode != 0 or not p.stdout:
        # the message, without a stack trace
        lines = [ln for ln in p.stderr.decode(errors="replace").splitlines()
                 if ln.strip() and not re.match(r"\s+at ", ln)]
        err = "\n".join(lines)[:800]
        raise FormError("%s failed: %s" % (what, err or "no output"))
    return p.stdout


def svg_to_png(svg, what):
    png = run(["rsvg-convert", "--format=png"], svg, what)
    w, _ = Image.open(io.BytesIO(png)).size
    if w > WIDTH:
        png = run(["rsvg-convert", "--format=png", "--width=%d" % WIDTH,
                   "--keep-aspect-ratio"], svg, what)
    return png


def picture(data, what):
    """Image bytes (PNG, JPEG, GIF, WebP, SVG...) to (ext, bytes, w, h),
    no wider than the card."""
    head = data[:512].lstrip()
    if head.startswith(b"<") and b"<svg" in data[:4096]:
        data = svg_to_png(data, what)
    try:
        img = Image.open(io.BytesIO(data))
        img.load()
    except Exception as e:  # PIL raises many kinds
        raise FormError("%s: not an image I can read (%s)" % (what, e))
    w, h = img.size
    if img.format == "GIF" and getattr(img, "is_animated", False):
        # eww animates GIFs; it scales them itself
        return "gif", data, min(w, WIDTH), round(h * min(w, WIDTH) / w)
    if w > WIDTH:
        img = img.resize((WIDTH, max(1, round(h * WIDTH / w))),
                         Image.LANCZOS)
    out = io.BytesIO()
    if img.format == "JPEG" or (img.mode == "RGB" and w * h > 250000):
        img.convert("RGB").save(out, "JPEG", quality=90)
        ext = "jpg"
    else:
        img.save(out, "PNG")
        ext = "png"
    return ext, out.getvalue(), img.size[0], img.size[1]


def merge(base, over):
    out = dict(base)
    for k, v in over.items():
        if isinstance(v, dict) and isinstance(out.get(k), dict):
            out[k] = merge(out[k], v)
        else:
            out[k] = v
    return out


def chart_svg(spec, what):
    if not isinstance(spec, dict):
        raise FormError(what + ": spec must be a Vega-Lite (or Vega) object")
    vega = "marks" in spec or re.search(r"/schema/vega/",
                                        str(spec.get("$schema", "")))
    fg, font = C["base05"], C["font"]
    theme = {
        "background": C["base00"],
        "font": font,
        "view": {"stroke": None},
        "axis": {"labelColor": fg, "titleColor": fg, "gridColor": C["base02"],
                 "domainColor": C["base03"], "tickColor": C["base03"],
                 "labelFontSize": 12, "titleFontSize": 12},
        "legend": {"labelColor": fg, "titleColor": fg, "labelFontSize": 12,
                   "titleFontSize": 12},
        "title": {"color": fg, "subtitleColor": C["base04"]},
        "header": {"labelColor": fg, "titleColor": fg},
        "range": {"category": PALETTE},
        "arc": {"stroke": C["base00"]},
        "text": {"color": fg},
    }
    if not vega:
        theme["mark"] = {"color": PALETTE[0]}
        theme["axis"]["labelFont"] = theme["axis"]["titleFont"] = font
        single = not any(k in spec for k in ("facet", "repeat", "concat",
                                             "hconcat", "vconcat"))
        if single and "width" not in spec and "autosize" not in spec:
            spec = dict(spec, width=WIDTH,
                        autosize={"type": "fit", "contains": "padding"})
    spec = dict(spec, config=merge(theme, spec.get("config") or {}))
    tool = "vg2svg" if vega else "vl2svg"
    with tempfile.TemporaryDirectory() as d:
        path = os.path.join(d, "spec.json")
        with open(path, "w") as f:
            json.dump(spec, f)
        return run([tool, "-b", "file://" + os.getcwd() + "/", path],
                   None, what)


def graph_svg(dot, engine, what):
    fg, font = C["base05"], C["font"]
    attrs = ["-Gbgcolor=" + C["base00"], "-Gfontcolor=" + fg,
             "-Gfontname=" + font, "-Gcolor=" + C["base03"],
             "-Ncolor=" + fg, "-Nfontcolor=" + fg, "-Nfontname=" + font,
             "-Ecolor=" + C["base04"], "-Efontcolor=" + fg,
             "-Efontname=" + font]
    return run(["dot", "-K" + engine, "-Tsvg"] + attrs, dot.encode(), what)


# ----------------------------------------------------------------- form ---

def want(item, key, kind, path, default=None, required=False):
    v = item.get(key, default)
    if v is None:
        if required:
            raise FormError("%s: needs \"%s\"" % (path, key))
        return default
    if kind is float:
        ok = isinstance(v, (int, float)) and not isinstance(v, bool)
    else:
        ok = isinstance(v, kind)
    if not ok:
        name = {str: "a string", bool: "true or false", float: "a number",
                list: "a list", dict: "an object"}[kind]
        raise FormError("%s.%s: must be %s" % (path, key, name))
    return v


def question(item, path):
    q = want(item, "question", str, path, "")
    return inline(q) if q else ""


class Prepare:
    def __init__(self):
        self.files = {}
        self.items = []
        self.ids = set()

    def image(self, data, what, caption=""):
        ext, data, w, h = picture(data, what)
        name = "img-%d.%s" % (len(self.files), ext)
        self.files[name] = base64.b64encode(data).decode()
        self.items.append({"k": "img", "file": name, "w": w, "h": h,
                           "caption": inline(caption) if caption else ""})

    def field_id(self, item, path):
        fid = want(item, "id", str, path, required=True)
        if not fid or fid in self.ids:
            raise FormError("%s.id: must be non-empty and unique" % path)
        self.ids.add(fid)
        return fid

    def add(self, item, path):
        if not isinstance(item, dict):
            raise FormError(path + ": must be an object")
        t = want(item, "type", str, path, required=True)
        caption = want(item, "caption", str, path, "")
        if t == "markdown":
            text = want(item, "text", str, path, required=True)
            self.items.extend(markdown(text))
        elif t == "code":
            code = want(item, "code", str, path, required=True)
            self.items.append({"k": "code", "markup": code_markup(
                code, want(item, "lang", str, path, ""))})
        elif t == "table":
            cols = want(item, "columns", list, path, required=True)
            rows = want(item, "rows", list, path, [])
            if not all(isinstance(r, list) for r in rows):
                raise FormError(path + ".rows: must be a list of lists")
            self.items.append(table_item(
                [str(c) for c in cols],
                [["" if c is None else str(c) for c in r] for r in rows]))
        elif t == "image":
            p = want(item, "path", str, path)
            b64 = want(item, "data", str, path)
            if bool(p) == bool(b64):
                raise FormError(path + ": give one of \"path\" or \"data\"")
            if p:
                try:
                    if os.path.getsize(p) > MAX_INPUT:
                        raise FormError("%s: %s is over 25 MB" % (path, p))
                    with open(p, "rb") as f:
                        data = f.read()
                except OSError as e:
                    raise FormError("%s: can't read %s (%s)"
                                    % (path, p, e.strerror))
            else:
                try:
                    data = base64.b64decode(b64, validate=True)
                except ValueError:
                    raise FormError(path + ".data: not valid base64")
            self.image(data, path, caption)
        elif t == "svg":
            svg = want(item, "svg", str, path, required=True)
            self.image(svg_to_png(svg.encode(), path), path, caption)
        elif t == "chart":
            spec = want(item, "spec", dict, path, required=True)
            self.image(chart_svg(spec, path), path, caption)
        elif t == "graph":
            dot = want(item, "dot", str, path, required=True)
            engine = want(item, "engine", str, path, "dot")
            if engine not in ("dot", "neato", "fdp", "sfdp", "circo",
                              "twopi", "osage", "patchwork"):
                raise FormError(path + ".engine: not a Graphviz layout")
            self.image(graph_svg(dot, engine, path), path, caption)
        elif t in ("choice", "confirm"):
            self.choice(item, path, t)
        elif t == "text":
            self.field(item, path, "text", {
                "placeholder": want(item, "placeholder", str, path, ""),
                "secret": want(item, "secret", bool, path, False),
                "init": want(item, "default", str, path, "")})
        elif t == "number":
            lo = want(item, "min", float, path, 0)
            hi = want(item, "max", float, path, 100)
            step = want(item, "step", float, path, 1)
            if not lo < hi or step <= 0:
                raise FormError(path + ": needs min < max and step > 0")
            init = want(item, "default", float, path, lo)
            digits = 0
            if step != int(step):
                digits = len(repr(float(step)).split(".")[1].rstrip("0"))
            self.field(item, path, "number", {
                "min": lo, "max": hi, "step": step, "digits": digits,
                "unit": want(item, "unit", str, path, ""),
                "init": min(max(init, lo), hi)})
        elif t == "date":
            d = want(item, "default", str, path, "")
            m = re.match(r"^(\d{4})-(\d{2})-(\d{2})$", d)
            if d and not m:
                raise FormError(path + ".default: must be YYYY-MM-DD")
            init = ({"y": int(m[1]), "m": int(m[2]), "d": int(m[3])}
                    if m else None)
            self.field(item, path, "date", {"init": init})
        elif t == "color":
            d = want(item, "default", str, path, "#808080")
            if not re.match(r"^#[0-9a-fA-F]{6}$", d):
                raise FormError(path + ".default: must be #rrggbb")
            self.field(item, path, "color", {"init": d.lower()})
        else:
            raise FormError(
                "%s.type: \"%s\" isn't one of markdown, code, table, image, "
                "svg, chart, graph, choice, confirm, text, number, date, "
                "color" % (path, t))

    def field(self, item, path, kind, extra):
        it = {"k": kind, "key": self.field_id(item, path),
              "header": want(item, "header", str, path, "")[:24],
              "question": question(item, path)}
        it.update(extra)
        self.items.append(it)

    def choice(self, item, path, t):
        if t == "confirm":
            yes = want(item, "yes", str, path, "Yes")
            no = want(item, "no", str, path, "No")
            opts = [{"label": yes, "desc": "", "preview": ""},
                    {"label": no, "desc": "", "preview": ""}]
            d = want(item, "default", bool, path)
            self.field(item, path, "choice", {
                "multi": False, "other": False, "confirm": True,
                "options": opts,
                "init": {"sel": [] if d is None else [0 if d else 1],
                         "other": ""}})
            return
        raw = want(item, "options", list, path, required=True)
        if not 1 <= len(raw) <= 16:
            raise FormError(path + ".options: give 1 to 16 options")
        opts = []
        for n, o in enumerate(raw):
            op = "%s.options[%d]" % (path, n)
            if isinstance(o, str):
                o = {"label": o}
            if not isinstance(o, dict):
                raise FormError(op + ": must be a string or an object")
            label = want(o, "label", str, op, required=True)
            preview = want(o, "preview", str, op, "")
            opts.append({"label": label,
                         "desc": inline(want(o, "description", str, op, "")),
                         "preview": code_markup(preview) if preview else ""})
        labels = [o["label"] for o in opts]
        if len(set(labels)) != len(labels):
            raise FormError(path + ".options: labels must be unique")
        multi = want(item, "multi", bool, path, False)
        d = item.get("default")
        d = [] if d is None else d if isinstance(d, list) else [d]
        if any(x not in labels for x in d) or (not multi and len(d) > 1):
            raise FormError(path + ".default: must be one of the labels"
                            + (" (or a list of them)" if multi else ""))
        self.field(item, path, "choice", {
            "multi": multi, "other": want(item, "other", bool, path, False),
            "confirm": False, "options": opts,
            "init": {"sel": [labels.index(x) for x in d], "other": ""}})


def prepare(form):
    if not isinstance(form, dict):
        raise FormError("the form must be a JSON object")
    items = want(form, "items", list, "form", required=True)
    if not items:
        raise FormError("form.items: is empty")
    if len(items) > 40:
        raise FormError("form.items: over 40 items; split it up")
    p = Prepare()
    for n, item in enumerate(items):
        p.add(item, "items[%d]" % n)
    timeout = want(form, "timeout", float, "form", 0)
    return {
        "title": want(form, "title", str, "form", "")[:60],
        "submit": want(form, "submit", str, "form", "")[:20],
        "timeout": int(timeout),
        "items": p.items,
        "files": p.files,
    }


def main():
    try:
        try:
            form = json.load(sys.stdin)
        except json.JSONDecodeError as e:
            raise FormError("not valid JSON: %s" % e)
        out = prepare(form)
    except FormError as e:
        print("claude-ask: " + str(e), file=sys.stderr)
        sys.exit(2)
    json.dump(out, sys.stdout, separators=(",", ":"))
    sys.stdout.write("\n")


if __name__ == "__main__":
    main()

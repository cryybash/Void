# Copyright 2026 Bailey Lane-Beber
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
#     http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.

"""Text objects (`iw`, `a"`, `i(`, `ip`, `it`...): the area an operator or a
visual selection covers around the cursor.

Each object is a function `(doc, pos, count, inner, sel=None) -> TextObj | None`.
The algorithms follow Vim's (textobject.c) step by step, using the same
primitive cursor moves (`inc`, `dec`, `incl`, `decl`), because the small
details (which blanks `aw` takes, when `i{` becomes linewise) are exactly
what the conformance cases check against real Vim.

A `TextObj` is shaped like a motion result: `start`, `end` and a kind
(`inclusive`, `exclusive` or `linewise`), so operators turn it into a Region
with `region_from_motion` and get Vim's exclusive-linewise rules for free.
`vis_end` is where the cursor goes in visual mode (inclusive; a column equal
to the line length means "including the line break").

`sel` is the current visual selection `(anchor, cursor)` when it covers more
than one character; a few objects then extend it (Vim's `vawaw`, `vi(i(`).
"""

import re
from dataclasses import dataclass

from void.edit.motions import EXCLUSIVE, INCLUSIVE, LINEWISE


@dataclass(frozen=True)
class TextObj:
    start: tuple
    end: tuple
    kind: str = INCLUSIVE
    vis_end: tuple | None = None    # visual mode cursor; None = derived from end/kind
    adjust: bool = True             # apply Vim's exclusive-linewise rule (not for tags)

    def visual_end(self, doc):
        if self.vis_end is not None:
            return self.vis_end
        if self.kind != EXCLUSIVE:
            return self.end
        p = _P(doc, *self.end)
        p.dec()
        return p.pos


# -- Vim's cursor primitives ------------------------------------------------------
# A position may sit on the line's NUL (col == len(line)); "" is that character.

class _P:
    __slots__ = ("doc", "row", "col")

    def __init__(self, doc, row, col):
        self.doc, self.row, self.col = doc, row, col

    @property
    def pos(self):
        return (self.row, self.col)

    def set(self, other):
        self.row, self.col = other.row, other.col

    def copy(self):
        return _P(self.doc, self.row, self.col)

    def char(self):
        line = self.doc[self.row]
        return line[self.col] if self.col < len(line) else ""

    def inc(self):
        """One char on: 0 same line, 2 onto the NUL, 1 next line, -1 at the end."""
        line = self.doc[self.row]
        if self.col < len(line):
            self.col += 1
            return 0 if self.col < len(line) else 2
        if self.row < self.doc.bottom:
            self.row, self.col = self.row + 1, 0
            return 1
        return -1

    def dec(self):
        """One char back: 0 same line, 1 onto the previous line's NUL, -1 at the start."""
        if self.col > 0:
            self.col -= 1
            return 0
        if self.row > 0:
            self.row -= 1
            self.col = len(self.doc[self.row])
            return 1
        return -1

    def incl(self):
        """inc, skipping the NUL."""
        r = self.inc()
        if r >= 1 and self.col:
            r = self.inc()
        return r

    def decl(self):
        """dec, skipping the NUL."""
        r = self.dec()
        if r == 1 and self.col:
            r = self.dec()
        return r


def _white(c):
    return c == " " or c == "\t"


def _inindent(p, extra):
    """The position is inside the line's indent (Vim's inindent())."""
    line = p.doc[p.row]
    n = len(line) - len(line.lstrip(" \t"))
    return n >= p.col + extra


def _linewhite(doc, row):
    return not doc[row].strip(" \t")


_PARA_MACROS = "IPLPPPQPP TPHPLIPpLpItpplpipbp"
_SECT_MACROS = "SHNHH HUnhsh"


def _inmacro(opt, s):
    s0 = s[0] if s else ""
    s1 = s[1] if len(s) > 1 else ""
    for i in range(0, len(opt), 2):
        m0, m1 = opt[i], opt[i + 1] if i + 1 < len(opt) else ""
        if ((m0 == s0 or (m0 == " " and s0 in ("", " ")))
                and (m1 == s1 or (m1 in ("", " ") and (s0 == "" or s1 in ("", " "))))):
            return True
    return False


def _start_ps(doc, row, para="", both=False):
    """The line starts a paragraph or section (empty line, form feed, nroff macro)."""
    s = doc[row]
    c = s[:1]
    if c == para or c == "\f" or (both and c == "}"):
        return True
    return c == "." and (_inmacro(_SECT_MACROS, s[1:])
                         or (not para and _inmacro(_PARA_MACROS, s[1:])))


# -- words ----------------------------------------------------------------------------

def _cls(p, big):
    c = p.char()
    if c == "" or _white(c):
        return 0
    if big:
        return 1
    return 2 if (c.isalnum() or c == "_") else 1


def _back_in_line(p, big):
    sclass = _cls(p, big)
    while p.col > 0:
        p.col -= 1
        if _cls(p, big) != sclass:
            p.col += 1
            break


def _fwd_word(p, big, eol):
    """One word forward (Vim's fwd_word with count 1); False when it fails."""
    sclass = _cls(p, big)
    last_line = p.row == p.doc.bottom
    i = p.inc()
    if i == -1 or (i >= 1 and last_line):
        return False
    if i >= 1 and eol:
        return True
    if sclass != 0:
        while _cls(p, big) == sclass:
            i = p.inc()
            if i == -1 or (i >= 1 and eol):
                return True
    while _cls(p, big) == 0:
        if p.col == 0 and not p.doc[p.row]:
            break
        i = p.inc()
        if i == -1 or (i >= 1 and eol):
            return True
    return True


def _skip_chars(p, cclass, big):
    while _cls(p, big) == cclass:
        if p.inc() == -1:
            return True
    return False


def _end_word(p, big, stop, empty):
    """To the end of the word (Vim's end_word with count 1); False when it fails."""
    sclass = _cls(p, big)
    if p.inc() == -1:
        return False
    if _cls(p, big) == sclass and sclass != 0:
        if _skip_chars(p, sclass, big):
            return False
    elif not stop or sclass == 0:
        while _cls(p, big) == 0:
            if p.col == 0 and not p.doc[p.row] and empty:
                return True
            if p.inc() == -1:
                return False
        if _skip_chars(p, _cls(p, big), big):
            return False
    p.dec()
    return True


def _word(doc, pos, count, inner, big, sel=None):
    include = not inner
    p = _P(doc, *pos)
    inclusive = True
    include_white = False
    start = None
    if sel is not None and sel[1] >= sel[0]:
        start = sel[0]                  # extend a selection forward from its end
    else:
        _back_in_line(p, big)
        start = p.pos
        if (_cls(p, big) == 0) == include:
            if not _end_word(p, big, True, True):
                return None
        else:
            _fwd_word(p, big, True)
            if p.col == 0:
                p.decl()
            else:
                p.col -= 1
            if include:
                include_white = True
        count -= 1
    while count > 0:
        inclusive = True
        if p.incl() == -1:
            return None
        if include != (_cls(p, big) == 0):
            if not _fwd_word(p, big, True) and count > 1:
                return None
            if p.col == 0:
                inclusive = False
            else:
                p.col -= 1
        elif not _end_word(p, big, True, True):
            return None
        count -= 1
    if include_white and (_cls(p, big) != 0 or (p.col == 0 and not inclusive)):
        # No white space after the word: take the white space before it
        # instead ("daw" on the last word of a sentence), but never the indent
        q = _P(doc, *start)
        if q.col > 0:
            q.col -= 1
            _back_in_line(q, big)
            if _cls(q, big) == 0 and q.col > 0:
                start = q.pos
    return TextObj(start, p.pos, INCLUSIVE if inclusive else EXCLUSIVE, vis_end=p.pos)


def inner_word(doc, pos, count, inner, sel=None):
    return _word(doc, pos, count, inner, False, sel)


def big_word(doc, pos, count, inner, sel=None):
    return _word(doc, pos, count, inner, True, sel)


# -- sentences ------------------------------------------------------------------------

_SENT_END = ".!?"
_SENT_CLOSE = ")]\"'"


def _findsent(doc, p, forward, count=1):
    """Vim's ( and ) motions: to the start of the next / current sentence."""
    pos = p.copy()
    step = pos.incl if forward else pos.decl
    noskip = False
    while count > 0:
        count -= 1
        found = False
        if pos.char() == "":
            while True:
                if step() == -1 or pos.char() != "":
                    break
            if forward:
                found = True
        elif forward and pos.col == 0 and _start_ps(doc, pos.row):
            if pos.row == doc.bottom:
                return False
            pos.row += 1
            found = True
        elif not forward:
            pos.decl()

        if not found:
            # back over white space and punctuation to the sentence's text
            found_dot = False
            while True:
                c = pos.char()
                if not (_white(c) or (c and c in _SENT_END + _SENT_CLOSE)):
                    break
                tpos = pos.copy()
                if tpos.decl() == -1 or (not doc[tpos.row] and forward):
                    break
                if found_dot:
                    break
                if c in _SENT_END:
                    found_dot = True
                tc = tpos.char()
                if c in _SENT_CLOSE and not (tc and tc in _SENT_END + _SENT_CLOSE):
                    break
                pos.decl()

            startrow = pos.row
            while True:            # find the end of the sentence
                c = pos.char()
                if c == "" or (pos.col == 0 and _start_ps(doc, pos.row)):
                    if not forward and pos.row != startrow:
                        pos.row, pos.col = pos.row + 1, 0
                    break
                if c in _SENT_END:
                    tpos = pos.copy()
                    while True:
                        r = tpos.inc()
                        if r == -1:
                            break
                        tc = tpos.char()
                        if not (tc and tc in _SENT_CLOSE):
                            break
                    if r == -1 or tpos.char() in ("", " ", "\t"):
                        pos.set(tpos)
                        if pos.char() == "":
                            pos.inc()
                        break
                if step() == -1:
                    if count:
                        return False
                    noskip = True
                    break
        while not noskip and _white(pos.char()):
            if pos.incl() == -1:
                break
    p.set(pos)
    return True


def _find_first_blank(p):
    while p.decl() != -1:
        if not _white(p.char()):
            p.incl()
            break


def _findsent_forward(doc, p, count, at_start_sent):
    while count:
        count -= 1
        _findsent(doc, p, True)
        if at_start_sent:
            _find_first_blank(p)
        if count == 0 or at_start_sent:
            p.decl()
        at_start_sent = not at_start_sent


def sentence(doc, pos, count, inner, sel=None):
    include = not inner
    start = _P(doc, *pos)
    p = _P(doc, *pos)
    _findsent(doc, p, True)
    q = _P(doc, *pos)
    while _white(q.char()):
        if q.incl() == -1:
            break
    if q.pos == p.pos:
        start_blank = True
        _find_first_blank(start)        # back to the first blank
    else:
        start_blank = False
        _findsent(doc, p, False)
        start = p.copy()
    ncount = count * 2 if include else count - (1 if start_blank else 0)
    if ncount > 0:
        _findsent_forward(doc, p, ncount, True)
    else:
        p.decl()
    if include:
        # Blanks before the sentence included: leave out the ones after it.
        # No blanks after it: take the ones before it.
        if start_blank:
            _find_first_blank(p)
            if _white(p.char()):
                p.decl()
        elif not _white(p.char()):
            _find_first_blank(start)
    vis_end = p.pos
    kind = INCLUSIVE if p.incl() == -1 else EXCLUSIVE    # take the line break after it
    return TextObj(start.pos, p.pos, kind, vis_end=vis_end)


# -- paragraphs ---------------------------------------------------------------------

def _extend_paragraph(doc, sel, count, include):
    """vipip: grow a multi-line visual selection by `count` paragraphs."""
    anchor, cur = sel
    row, last = cur[0], doc.bottom
    step = -1 if row < anchor[0] else 1
    edge = 0 if step < 0 else last
    for _ in range(count):
        if row == edge:
            break                       # Vim beeps but keeps the selection
        prev_white = None
        for _ in range(2):
            row += step
            white = _linewhite(doc, row)
            if prev_white == white:
                row -= step
                break
            while row != edge:
                if (white != _linewhite(doc, row + step)
                        or (not white and _start_ps(doc, row + (1 if step > 0 else 0)))):
                    break
                row += step
            if not include or row == edge:
                break
            prev_white = white
    return TextObj(anchor, (row, 0), LINEWISE)


def paragraph(doc, pos, count, inner, sel=None):
    include = not inner
    if sel is not None and sel[0][0] != sel[1][0]:
        return _extend_paragraph(doc, sel, count, include)
    start = pos[0]
    last = doc.bottom
    white_in_front = _linewhite(doc, start)
    while start > 0:
        if white_in_front:
            if not _linewhite(doc, start - 1):
                break
        elif _linewhite(doc, start - 1) or _start_ps(doc, start):
            break
        start -= 1
    end = start
    while end <= last and _linewhite(doc, end):
        end += 1
    end -= 1
    i = count
    if not include and white_in_front:
        i -= 1
    while i > 0:
        i -= 1
        if end == last:
            return None
        do_white = False
        if not include:
            do_white = _linewhite(doc, end + 1)
        if include or not do_white:
            end += 1
            while end < last and not _linewhite(doc, end + 1) and not _start_ps(doc, end + 1):
                end += 1
        if i == 0 and white_in_front and include:
            break
        if include or do_white:
            while end < last and _linewhite(doc, end + 1):
                end += 1
    if not white_in_front and not _linewhite(doc, end) and include:
        while start > 0 and _linewhite(doc, start - 1):
            start -= 1
    return TextObj((start, 0), (end, 0), LINEWISE)


# -- quotes ------------------------------------------------------------------------------

_QUOTE_ESCAPE = "\\"


def _find_next_quote(line, col, quote, escape):
    while True:
        if col >= len(line):
            return -1
        c = line[col]
        if escape and c in escape:
            col += 1
            if col >= len(line):
                return -1
        elif c == quote:
            return col
        col += 1


def _find_prev_quote(line, col, quote, escape):
    while col > 0:
        col -= 1
        n = 0
        if escape:
            while col - n > 0 and line[col - n - 1] in escape:
                n += 1
        if n & 1:
            col -= n        # an odd number of escapes: this one is escaped
        elif line[col] == quote:
            break
    return col


def _quote(quote):
    def obj(doc, pos, count, inner, sel=None):
        include = not inner
        row, first_col = pos
        line = doc[row]
        if first_col < len(line) and line[first_col] == quote:
            # On a quote: opening or closing? Pair them up from the line start.
            col_start = 0
            while True:
                col_start = _find_next_quote(line, col_start, quote, None)
                if col_start < 0 or col_start > first_col:
                    return None
                col_end = _find_next_quote(line, col_start + 1, quote, _QUOTE_ESCAPE)
                if col_end < 0:
                    return None
                if col_start <= first_col <= col_end:
                    break
                col_start = col_end + 1
        else:
            col_start = _find_prev_quote(line, first_col, quote, _QUOTE_ESCAPE)
            if col_start >= len(line) or line[col_start] != quote:
                col_start = _find_next_quote(line, col_start, quote, None)
                if col_start < 0:
                    return None
            col_end = _find_next_quote(line, col_start + 1, quote, _QUOTE_ESCAPE)
            if col_end < 0:
                return None
        if include:
            if col_end + 1 < len(line) and _white(line[col_end + 1]):
                while col_end + 1 < len(line) and _white(line[col_end + 1]):
                    col_end += 1
            else:
                while col_start > 0 and _white(line[col_start - 1]):
                    col_start -= 1
        if not include and count < 2:
            col_start += 1
        if include or count > 1:
            col_end += 1
        return TextObj((row, col_start), (row, col_end), EXCLUSIVE)
    return obj


# -- blocks ------------------------------------------------------------------------------

def _escaped(line, col):
    n = 0
    while col - n > 0 and line[col - n - 1] == "\\":
        n += 1
    return n & 1


def _findmatch(doc, pos, find, other, forward):
    """The first `find` not paired by an `other` scanning from (not at) `pos`
    (Vim's findmatch(), with 'cpo' "%": quotes are not special)."""
    r, c = pos
    depth = 0
    lines = doc.lines
    while True:
        line = lines[r]
        c += 1 if forward else -1
        while not 0 <= c < len(line):
            r += 1 if forward else -1
            if r < 0 or r > doc.bottom:
                return None
            line = lines[r]
            c = 0 if forward else len(line) - 1
        ch = line[c]
        if ch == find or ch == other:
            if _escaped(line, c):
                continue
            if ch == other:
                depth += 1
            elif depth == 0:
                return (r, c)
            else:
                depth -= 1


def _block(what, other):
    def obj(doc, pos, count, inner, sel=None):
        include = not inner
        p = _P(doc, *pos)
        old_pos = pos
        old_start = old_end = pos
        if sel is None:
            if what == "{":
                while _inindent(p, 1):
                    if p.inc() != 0:
                        break
            if p.char() == what:
                p.col += 1
        elif sel[0] < sel[1]:
            old_start, old_end = sel
            p = _P(doc, *sel[0])          # search from the low end
        else:
            old_end, old_start = sel

        start = None
        if _findmatch(doc, p.pos, what, other, False) is not None:
            for _ in range(count):
                found = _findmatch(doc, p.pos, what, other, False)
                if found is None:
                    return None
                p = _P(doc, *found)
                start = found
        else:
            # Not inside a block: use the next one (Vim 9.1+)
            for _ in range(count):
                found = _findmatch(doc, p.pos, what, other, True)
                if found is None:
                    return None
                p = _P(doc, *found)
                start = found
        if start is None:
            return None
        end = _findmatch(doc, start, other, what, True)
        if end is None:
            return None
        s, cur = _P(doc, *start), _P(doc, *end)
        sol = False
        while not include:
            s.incl()
            sol = cur.col == 0
            cur.decl()
            while _inindent(cur, 1):
                sol = True
                if cur.decl() != 0:
                    break
            # Visual mode: an area no bigger than before grows to the next block
            if (sel is not None and not s.pos < old_start and not old_end < cur.pos
                    and s.pos != cur.pos):
                q = _P(doc, *old_start)
                q.decl()
                found = _findmatch(doc, q.pos, what, other, False)
                if found is None:
                    return None
                end = _findmatch(doc, found, other, what, True)
                if end is None:
                    return None
                s, cur = _P(doc, *found), _P(doc, *end)
                continue
            break
        del old_pos
        vis = cur.copy()
        if sol and vis.char() != "":
            vis.inc()                       # include the line break
        if sol:
            cur.incl()
            return TextObj(s.pos, cur.pos, EXCLUSIVE, vis_end=vis.pos)
        if s.pos <= cur.pos:
            return TextObj(s.pos, cur.pos, INCLUSIVE, vis_end=vis.pos)
        return TextObj(s.pos, s.pos, EXCLUSIVE, vis_end=vis.pos)    # empty: () or {}
    return obj


# -- tags ----------------------------------------------------------------------------------

_ANY_START = r"<[^ \t\n>/!]+(?:\s[^>]*?[^/\n]>|$|\s?>)"
_ANY_END = r"</[^>]*>"
_TAG_RE = re.compile(f"({_ANY_START})|({_ANY_END})", re.M)


def _in_html_tag(doc, p, end_tag):
    line = doc[p.row]
    i = min(p.col, len(line) - 1)
    if i < 0:
        return False
    while i > 0:
        if line[i] == "<":
            break
        i -= 1
        if line[i] == ">":
            break
    if line[i] != "<":
        return False
    nxt = line[i + 1] if i + 1 < len(line) else ""
    if end_tag:
        return nxt == "/"
    if nxt == "/":
        return False
    q = _P(doc, p.row, i)
    last = ""
    while True:
        if q.inc() < 0:
            return False
        c = q.char()
        if c == ">":
            break
        last = c
    return last != "/"


def tag(doc, pos, count, inner, sel=None):
    do_include = not inner
    text = "\n".join(doc.lines)
    starts = [0]
    for line in doc.lines[:-1]:
        starts.append(starts[-1] + len(line) + 1)

    def off(q):
        return starts[q[0]] + q[1]

    def at(o):
        lo, hi = 0, len(starts) - 1
        while lo < hi:
            mid = (lo + hi + 1) // 2
            if starts[mid] <= o:
                lo = mid
            else:
                hi = mid - 1
        return (lo, o - starts[lo])

    p = _P(doc, *pos)
    old_end = pos
    if sel is None or sel[0] == sel[1]:
        while _inindent(p, 1):
            if p.inc() != 0:
                break
        if _in_html_tag(doc, p, False):
            while p.char() != ">":
                if p.inc() < 0:
                    break
        elif _in_html_tag(doc, p, True):
            while p.char() != "<":
                if p.dec() < 0:
                    break
            p.dec()
            old_end = p.pos
    else:
        old_end = max(sel)
        p = _P(doc, *min(sel))
    old_start = p.pos if sel is None else min(sel)

    tags = [(m.start(), bool(m.group(1))) for m in _TAG_RE.finditer(text)]
    tries = 0
    while True:
        tries += 1
        if tries > len(tags) + 2:
            return None
        cur = off(p.pos)
        for _ in range(count):
            depth = 0
            found = None
            for o, is_start in reversed(tags):
                if o >= cur:
                    continue
                if not is_start:
                    depth += 1
                elif depth == 0:
                    found = o
                    break
                else:
                    depth -= 1
            if found is None:
                return None
            cur = found
        start_off = cur
        m = re.match(r"<([^\s>]+)", text[start_off:])
        name = m.group(1) if m else ""
        if not name:
            return None
        spat = re.compile(r"<" + re.escape(name) + r"\b(?:\s[^>]*?[^/]>|\s?>)", re.I)
        epat = re.compile(r"</" + re.escape(name) + r">", re.I)
        events = sorted([(mm.start(), 1) for mm in spat.finditer(text, start_off + 1)]
                        + [(mm.start(), -1) for mm in epat.finditer(text, start_off + 1)])
        depth = 0
        end_off = None
        for o, d in events:
            if d == 1:
                depth += 1
            elif depth == 0:
                end_off = o
                break
            else:
                depth -= 1
        if end_off is None or at(end_off) < old_end:
            count = 1
            p = _P(doc, *at(start_off))
            continue
        break

    start_pos = at(start_off)
    e = _P(doc, *at(end_off))
    inclusive = True
    if do_include:
        while e.char() != ">":
            if e.inc() < 0:
                break
    else:
        if e.col == 0 and sel is None:
            inclusive = False           # end tag at a line start: keep the line break
        else:
            e.dec()
        s = _P(doc, *start_pos)
        while s.inc() >= 0:
            if s.char() == ">":
                s.inc()
                start_pos = s.pos
                break
    end_pos = e.pos
    del old_start
    if end_pos < start_pos:
        return TextObj(start_pos, start_pos, EXCLUSIVE, vis_end=start_pos, adjust=False)
    return TextObj(start_pos, end_pos, INCLUSIVE if inclusive else EXCLUSIVE,
                   vis_end=end_pos, adjust=False)


TEXT_OBJECTS = {
    "word": inner_word,
    "WORD": big_word,
    "sentence": sentence,
    "paragraph": paragraph,
    "double_quote": _quote('"'),
    "single_quote": _quote("'"),
    "backtick": _quote("`"),
    "paren": _block("(", ")"),
    "brace": _block("{", "}"),
    "bracket": _block("[", "]"),
    "angle": _block("<", ">"),
    "tag": tag,
}

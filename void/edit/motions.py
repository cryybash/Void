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

"""Motions: where a key moves the cursor, as pure functions.

A motion takes `(doc, cursor, ctx)` and returns a `Target`, or None when it
can't move. `ctx` is a `MotionContext`: the count, whether the count was typed,
whether an operator is waiting for the motion (a few motions behave
differently then, exactly as in Vim) and the search state for n / N.

The same table drives normal mode, operator-pending mode and visual mode.
"""

from dataclasses import dataclass

EXCLUSIVE = "exclusive"
INCLUSIVE = "inclusive"
LINEWISE = "linewise"


@dataclass(frozen=True)
class Target:
    pos: tuple
    kind: str = EXCLUSIVE
    keep_hint: bool = False     # vertical motion: remember the column


@dataclass(frozen=True)
class MotionContext:
    count: int = 1
    explicit_count: bool = False
    op: bool = False
    search: object = None


# -- character classes ----------------------------------------------------------

SPACE, WORD, PUNCT = 0, 1, 2


def char_class(ch):
    if ch.isspace():
        return SPACE
    if ch.isalnum() or ch == "_":
        return WORD
    return PUNCT


def first_non_blank(line):
    return len(line) - len(line.lstrip())


# -- left / right / up / down -----------------------------------------------------

def left(doc, cursor, ctx):
    if cursor.col == 0:
        return None
    return Target((cursor.row, max(cursor.col - ctx.count, 0)))


def right(doc, cursor, ctx):
    line = doc[cursor.row]
    if cursor.col >= len(line):
        return None
    return Target((cursor.row, min(cursor.col + ctx.count, len(line))))


def _vertical(doc, cursor, row):
    return Target((row, min(cursor.col_hint, len(doc[row]))), LINEWISE, keep_hint=True)


def down(doc, cursor, ctx):
    if cursor.row >= doc.bottom:
        return None
    return _vertical(doc, cursor, min(cursor.row + ctx.count, doc.bottom))


def up(doc, cursor, ctx):
    if cursor.row == 0:
        return None
    return _vertical(doc, cursor, max(cursor.row - ctx.count, 0))


def left_wrap(doc, cursor, ctx):
    """Arrow Left: wraps to the end of the previous line."""
    row, col = cursor.pos
    for _ in range(ctx.count):
        if col > 0:
            col -= 1
        elif row > 0:
            row -= 1
            col = len(doc[row])
    return Target((row, col)) if (row, col) != cursor.pos else None


def right_wrap(doc, cursor, ctx):
    """Arrow Right: wraps to the start of the next line."""
    row, col = cursor.pos
    for _ in range(ctx.count):
        if col < len(doc[row]):
            col += 1
        elif row < doc.bottom:
            row, col = row + 1, 0
    return Target((row, col)) if (row, col) != cursor.pos else None


# -- line positions -----------------------------------------------------------------

def line_start(doc, cursor, ctx):
    return Target((cursor.row, 0))


def line_first_non_blank(doc, cursor, ctx):
    return Target((cursor.row, first_non_blank(doc[cursor.row])))


def line_end(doc, cursor, ctx):
    """$: last character (inclusive); with an operator, the whole rest of the line."""
    row = min(cursor.row + ctx.count - 1, doc.bottom)
    line = doc[row]
    if ctx.op:
        return Target((row, len(line)), EXCLUSIVE)
    return Target((row, max(len(line) - 1, 0)), INCLUSIVE)


def line_end_insert(doc, cursor, ctx):
    """End key in insert mode: just past the last character."""
    return Target((cursor.row, len(doc[cursor.row])))


def _goto_line(doc, row):
    row = max(0, min(row, doc.bottom))
    return Target((row, first_non_blank(doc[row])), LINEWISE)


def goto_last_line(doc, cursor, ctx):
    return _goto_line(doc, ctx.count - 1 if ctx.explicit_count else doc.bottom)


def goto_first_line(doc, cursor, ctx):
    return _goto_line(doc, ctx.count - 1 if ctx.explicit_count else 0)



# -- words -------------------------------------------------------------------------

def _next_word_start(doc, row, col):
    """Start of the next word after (row, col), or None at the end of the buffer."""
    line = doc[row]
    if col < len(line):
        cls = char_class(line[col])
        if cls != SPACE:
            while col < len(line) and char_class(line[col]) == cls:
                col += 1
    while True:
        while col < len(line) and line[col].isspace():
            col += 1
        if col < len(line):
            return (row, col)
        if row >= doc.bottom:
            return None
        row, col = row + 1, 0
        line = doc[row]
        if not line:
            return (row, 0)        # an empty line counts as a word


def word_forward(doc, cursor, ctx):
    row, col = cursor.pos
    start_row = row
    for _ in range(ctx.count):
        nxt = _next_word_start(doc, row, col)
        if nxt is None:
            last = doc[doc.bottom]
            if ctx.op:
                row, col = doc.bottom, len(last)
            else:
                row, col = doc.bottom, max(len(last) - 1, 0)
            break
        row, col = nxt
    if ctx.op and row > start_row:
        # Vim: dw/cw on the last word of a line stop at the end of that line
        prev = doc[row - 1] if row > 0 else ""
        if col <= first_non_blank(doc[row]) and row - 1 >= start_row:
            row, col = row - 1, len(prev)
    if (row, col) == cursor.pos:
        return None
    return Target((row, col))


def _prev_pos(doc, row, col):
    """Previous position, counting each line end as a (whitespace) character."""
    if col > 0:
        return row, col - 1
    if row == 0:
        return None
    return row - 1, len(doc[row - 1])


def _char_at(doc, row, col):
    line = doc[row]
    return line[col] if col < len(line) else "\n"


def _prev_word_start(doc, row, col):
    p = _prev_pos(doc, row, col)
    while p is not None:
        r, c = p
        if not doc[r]:
            return (r, 0)                       # empty line is a word
        if not _char_at(doc, r, c).isspace():
            break
        p = _prev_pos(doc, r, c)
    if p is None:
        return (0, 0)
    r, c = p
    cls = char_class(doc[r][c])
    while c > 0 and char_class(doc[r][c - 1]) == cls:
        c -= 1
    return (r, c)


def word_backward(doc, cursor, ctx):
    row, col = cursor.pos
    for _ in range(ctx.count):
        row, col = _prev_word_start(doc, row, col)
    if (row, col) == cursor.pos:
        return None
    return Target((row, col))


def _next_pos(doc, row, col):
    """Next position, counting each line end as a (whitespace) character."""
    if col < len(doc[row]):
        return row, col + 1
    if row >= doc.bottom:
        return None
    return row + 1, 0


def _next_word_end(doc, row, col):
    p = _next_pos(doc, row, col)
    while p is not None and _char_at(doc, *p).isspace():
        p = _next_pos(doc, *p)
    if p is None:
        return None
    r, c = p
    line = doc[r]
    cls = char_class(line[c])
    while c + 1 < len(line) and char_class(line[c + 1]) == cls:
        c += 1
    return (r, c)


def word_end(doc, cursor, ctx):
    """e: end of the current or next word (inclusive)."""
    row, col = cursor.pos
    for _ in range(ctx.count):
        nxt = _next_word_end(doc, row, col)
        if nxt is None:
            break
        row, col = nxt
    if (row, col) == cursor.pos:
        return None
    return Target((row, col), INCLUSIVE)


def change_word(doc, cursor, ctx):
    """cw: on a word it means ce (the space after the word is kept), as in Vim."""
    line = doc[cursor.row]
    if cursor.col < len(line) and not line[cursor.col].isspace():
        row, col = cursor.pos
        # From inside a word, the first step ends this word, not the next one
        cls = char_class(line[col])
        while col + 1 < len(line) and char_class(line[col + 1]) == cls:
            col += 1
        for _ in range(ctx.count - 1):
            nxt = _next_word_end(doc, row, col)
            if nxt is None:
                break
            row, col = nxt
        return Target((row, col), INCLUSIVE)
    return word_forward(doc, cursor, ctx)


# -- search ------------------------------------------------------------------------

def search_next(doc, cursor, ctx):
    search = ctx.search
    if search is None or not search.matches:
        return None
    pos = cursor.pos
    for _ in range(ctx.count):
        pos = search.next_from(pos)
    return Target(pos) if pos is not None else None


def search_prev(doc, cursor, ctx):
    search = ctx.search
    if search is None or not search.matches:
        return None
    pos = cursor.pos
    for _ in range(ctx.count):
        pos = search.prev_from(pos)
    return Target(pos) if pos is not None else None



MOTIONS = {
    "left": left,
    "right": right,
    "down": down,
    "up": up,
    "left_wrap": left_wrap,
    "right_wrap": right_wrap,
    "line_start": line_start,
    "line_first_non_blank": line_first_non_blank,
    "line_end": line_end,
    "line_end_insert": line_end_insert,
    "goto_last_line": goto_last_line,
    "goto_first_line": goto_first_line,
    "word_forward": word_forward,
    "word_backward": word_backward,
    "word_end": word_end,
    "change_word": change_word,
    "search_next": search_next,
    "search_prev": search_prev,
}

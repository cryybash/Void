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
    to_end: bool = False        # $: later j/k stay at the end of each line


@dataclass(frozen=True)
class MotionContext:
    count: int = 1
    explicit_count: bool = False
    op: bool = False
    search: object = None
    char: str = ""              # the character typed after f / t / F / T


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
    """l: stops on the last character; after an operator it may reach the line end."""
    line = doc[cursor.row]
    limit = len(line) if ctx.op else len(line) - 1
    if cursor.col >= limit:
        return None
    return Target((cursor.row, min(cursor.col + ctx.count, limit)))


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
    return Target((row, max(len(line) - 1, 0)), INCLUSIVE, to_end=True)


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


# -- f / t / F / T (character on the current line) -----------------------------------

def _find_in_line(line, col, char, count, forward):
    """Column of the count-th `char` after (or before) `col`, or None."""
    for _ in range(count):
        if forward:
            col = line.find(char, col + 1)
        else:   # a repeated T at column 0 starts at -1: not Python's "from the end"
            col = line.rfind(char, 0, col) if col > 0 else -1
        if col == -1:
            return None
    return col


def find_char_forward(doc, cursor, ctx):
    """f{char}: onto the count-th {char} to the right (inclusive)."""
    col = _find_in_line(doc[cursor.row], cursor.col, ctx.char, ctx.count, True)
    return None if col is None else Target((cursor.row, col), INCLUSIVE)


def find_char_backward(doc, cursor, ctx):
    """F{char}: onto the count-th {char} to the left (exclusive)."""
    col = _find_in_line(doc[cursor.row], cursor.col, ctx.char, ctx.count, False)
    return None if col is None else Target((cursor.row, col))


def till_char_forward(doc, cursor, ctx, skip_adjacent=False):
    """t{char}: just before the count-th {char} to the right (inclusive)."""
    start = cursor.col + 1 if skip_adjacent else cursor.col
    col = _find_in_line(doc[cursor.row], start, ctx.char, ctx.count, True)
    return None if col is None else Target((cursor.row, col - 1), INCLUSIVE)


def till_char_backward(doc, cursor, ctx, skip_adjacent=False):
    """T{char}: just after the count-th {char} to the left (exclusive)."""
    start = cursor.col - 1 if skip_adjacent else cursor.col
    col = _find_in_line(doc[cursor.row], start, ctx.char, ctx.count, False)
    return None if col is None else Target((cursor.row, col + 1))


FIND_MOTIONS = {"find_char_forward", "find_char_backward",
                "till_char_forward", "till_char_backward"}
FIND_REVERSE = {"find_char_forward": "find_char_backward",
                "find_char_backward": "find_char_forward",
                "till_char_forward": "till_char_backward",
                "till_char_backward": "till_char_forward"}


def repeat_find(name, doc, cursor, ctx):
    """; and , : repeat an f/t/F/T. A repeated t/T skips the adjacent match (Vim)."""
    if name.startswith("till"):
        fn = till_char_forward if name == "till_char_forward" else till_char_backward
        return fn(doc, cursor, ctx, skip_adjacent=True)
    return MOTIONS[name](doc, cursor, ctx)


# -- % (matching bracket) ----------------------------------------------------------

_PAIRS = {"(": ")", "[": "]", "{": "}"}
_OPEN_OF = {v: k for k, v in _PAIRS.items()}


def match_pair(doc, cursor, ctx):
    """%: to the bracket matching the one under (or after) the cursor; N% = N percent."""
    if ctx.explicit_count:
        if ctx.count > 100:
            return None
        row = (ctx.count * len(doc) + 99) // 100 - 1
        row = max(0, min(row, doc.bottom))
        return Target((row, first_non_blank(doc[row])), LINEWISE)
    row, col = cursor.pos
    line = doc[row]
    while col < len(line) and line[col] not in _PAIRS and line[col] not in _OPEN_OF:
        col += 1
    if col >= len(line):
        return None
    ch = line[col]
    if ch in _PAIRS:
        opener, closer, step = ch, _PAIRS[ch], 1
    else:
        opener, closer, step = ch, _OPEN_OF[ch], -1
    depth = 0
    r, c = row, col
    while True:
        text = doc[r]
        while 0 <= c < len(text):
            x = text[c]
            if x == opener:
                depth += 1
            elif x == closer:
                depth -= 1
                if depth == 0:
                    return Target((r, c), INCLUSIVE)
            c += step
        r += step
        if r < 0 or r > doc.bottom:
            return None
        c = 0 if step > 0 else len(doc[r]) - 1


# -- search ------------------------------------------------------------------------

def _search_step(search, pos, count, forward):
    step = search.next_from if forward else search.prev_from
    for _ in range(count):
        pos = step(pos)
    return Target(pos) if pos is not None else None


def search_next(doc, cursor, ctx):
    """n: the next match in the search's direction (backward after # / ?)."""
    search = ctx.search
    if search is not None:
        search.ensure(doc)            # the text may have changed since the search
    if search is None or not search.matches:
        return None
    return _search_step(search, cursor.pos, ctx.count, search.direction > 0)


def search_prev(doc, cursor, ctx):
    """N: the next match against the search's direction."""
    search = ctx.search
    if search is not None:
        search.ensure(doc)
    if search is None or not search.matches:
        return None
    return _search_step(search, cursor.pos, ctx.count, search.direction < 0)


def _keyword_class(ch):
    """Vim's character classes for * : 0 blank, 1 punctuation, 2 keyword."""
    if ch in (" ", "\t"):
        return 0
    return 2 if (ch.isalnum() or ch == "_") else 1


def word_under_cursor(line, col):
    """(start, end) of the keyword under or after `col`; else of the non-blank
    text there (Vim's find_ident_under_cursor for * and #). None if none."""
    for want_keyword in (True, False):
        c = col
        while c < len(line):
            cls = _keyword_class(line[c])
            if cls == 2 or (cls != 0 and not want_keyword):
                break
            c += 1
        if c >= len(line):
            continue
        cls = _keyword_class(line[c])
        while c > 0 and _keyword_class(line[c - 1]) == cls:
            c -= 1
        end = c
        if want_keyword:
            while end < len(line) and _keyword_class(line[end]) == 2:
                end += 1
        else:
            while end < len(line) and _keyword_class(line[end]) != 0:
                end += 1
        return c, end
    return None


def _star(forward, whole_word):
    """* # g* g#: search for the word under the cursor (count-th match, wraps)."""
    def motion(doc, cursor, ctx):
        search = ctx.search
        line = doc[cursor.row]
        found = word_under_cursor(line, cursor.col)
        if search is None or found is None:
            return None
        start, end = found
        word = line[start:end]
        bounds = (whole_word and _keyword_class(word[0]) == 2,
                  whole_word and _keyword_class(word[-1]) == 2)
        # Vim: \<word\> (\< only next to keyword chars), ignorecase but never smartcase
        search.find_all(doc, search.literal(word, bounds), smart=False)
        search.direction = 1 if forward else -1
        return _search_step(search, (cursor.row, start), ctx.count, forward)
    return motion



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
    "search_word_forward": _star(True, True),
    "search_word_backward": _star(False, True),
    "search_text_forward": _star(True, False),
    "search_text_backward": _star(False, False),
    "find_char_forward": find_char_forward,
    "find_char_backward": find_char_backward,
    "till_char_forward": till_char_forward,
    "till_char_backward": till_char_backward,
    "match_pair": match_pair,
}

# Motions that wait for one more key (the character to find)
CHAR_MOTIONS = FIND_MOTIONS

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

"""Terminal display width of text: tabs, wide (CJK/emoji) and zero-width chars.

Buffer positions are character indexes; screen positions are display columns.
Everything that turns one into the other (drawing, cursor placement,
horizontal scrolling, highlights) goes through here so they always agree.

Known limitation: emoji built from several code points joined by ZWJ are
counted per code point, so they can be measured wider than terminals draw them.
"""

import unicodedata
from functools import lru_cache


@lru_cache(maxsize=4096)
def char_width(ch):
    """Columns a single non-tab character occupies: 0, 1 or 2."""
    o = ord(ch)
    if 0x20 <= o < 0x7F:
        return 1
    if o < 0x20 or 0x7F <= o < 0xA0:
        return 1  # control chars are drawn as a single placeholder cell
    if unicodedata.combining(ch) or o in (0x200B, 0x200C, 0x200D, 0xFEFF):
        return 0
    if 0xFE00 <= o <= 0xFE0F:  # variation selectors
        return 0
    cat = unicodedata.category(ch)
    if cat in ("Mn", "Me", "Cf"):
        return 0
    if unicodedata.east_asian_width(ch) in ("W", "F"):
        return 2
    return 1


def display_char(ch):
    """What to draw for a non-tab character (control chars become a dot)."""
    o = ord(ch)
    if o < 0x20 or 0x7F <= o < 0xA0:
        return "·"
    return ch


def advance(ch, col, tab_width):
    """Display column after drawing ch starting at display column col."""
    if ch == "\t":
        return col + tab_width - (col % tab_width)
    return col + char_width(ch)


def _plain(text):
    """Printable ASCII with no tabs: one column per character (the common case)."""
    return text.isascii() and text.isprintable()


def display_width(text, tab_width, start_col=0):
    if _plain(text):
        return len(text)
    col = start_col
    for ch in text:
        col = advance(ch, col, tab_width)
    return col - start_col


def col_to_x(line, col, tab_width):
    """Display column where character index `col` of `line` starts."""
    return display_width(line[:col], tab_width)


def x_to_col(line, x, tab_width):
    """Character index whose cell covers display column x (clamped to len(line))."""
    cur = 0
    for i, ch in enumerate(line):
        nxt = advance(ch, cur, tab_width)
        if x < nxt:
            return i
        cur = nxt
    return len(line)


def render_segment(text, start_x, view_x, view_width, tab_width):
    """Lay out `text` beginning at display column start_x, clipped to a view.

    Returns (screen_offset, visible_string, end_x): screen_offset is where the
    visible part begins relative to view_x; visible_string has tabs expanded
    and control chars replaced; a wide char cut by an edge becomes a space.
    """
    view_end = view_x + view_width
    if _plain(text):
        end_x = start_x + len(text)
        lo = max(start_x, view_x)
        hi = min(end_x, view_end)
        if hi <= lo:
            return max(0, start_x - view_x), "", end_x
        return lo - view_x, text[lo - start_x:hi - start_x], end_x
    out = []
    first = None
    x = start_x
    for ch in text:
        nxt = advance(ch, x, tab_width)
        if nxt <= view_x:
            x = nxt
            continue
        if x >= view_end:
            break
        lo = max(x, view_x)
        hi = min(nxt, view_end)
        if first is None:
            first = lo - view_x
        if ch == "\t" or lo != x or hi != nxt:
            out.append(" " * (hi - lo))
        else:
            out.append(display_char(ch))
        x = nxt
    end_x = start_x + display_width(text, tab_width, start_x)
    return (first if first is not None else max(0, start_x - view_x)), "".join(out), end_x

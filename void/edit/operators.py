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

"""Operators (d, y, c, >, <) and put (p, P), applied to a Region.

A Region is what an operator acts on. It comes from a motion (`d3w`), from a
doubled operator key (`dd`, linewise) or from a visual selection, so the same
operator code serves normal and visual mode.
"""

from dataclasses import dataclass

from void.edit.motions import INCLUSIVE, LINEWISE, first_non_blank

CHAR, LINE, BLOCK = "char", "line", "block"


@dataclass(frozen=True)
class Region:
    kind: str
    start: tuple          # char: start pos; line: (first_row, 0); block: (top, left)
    end: tuple            # char: exclusive end pos; line: (last_row, 0); block: (bottom, right) inclusive

    @property
    def rows(self):
        return range(self.start[0], self.end[0] + 1)


def region_from_motion(doc, origin, target):
    a, b = sorted((origin, target.pos))
    if target.kind == LINEWISE:
        return Region(LINE, (a[0], 0), (b[0], 0))
    if target.kind == INCLUSIVE:
        b = (b[0], min(b[1] + 1, len(doc[b[0]])))
    return Region(CHAR, a, b)


def region_from_lines(doc, row, count):
    return Region(LINE, (row, 0), (min(row + count - 1, doc.bottom), 0))


def region_from_selection(doc, selection, cursor):
    s_row, s_col, e_row, e_col = selection.get_range(cursor)
    if selection.mode == "line":
        return Region(LINE, (s_row, 0), (e_row, 0))
    if selection.mode == "block":
        return Region(BLOCK, (s_row, s_col), (e_row, e_col))
    end = (e_row, min(e_col + 1, len(doc[e_row])))
    return Region(CHAR, (s_row, s_col), end)


class Registers:
    """Yanked and deleted text. Only the unnamed register exists so far."""

    def __init__(self):
        self.lines = []
        self.kind = LINE

    def set(self, lines, kind):
        self.lines = list(lines)
        self.kind = kind

    def get(self):
        return self.lines, self.kind


# -- reading a region -------------------------------------------------------------

def _block_cols(line, left, right):
    return min(left, len(line)), min(right + 1, len(line))


def region_text(doc, region):
    """The region's contents as (lines, register kind)."""
    if region.kind == LINE:
        return doc.lines[region.start[0]:region.end[0] + 1], LINE
    if region.kind == BLOCK:
        left, right = region.start[1], region.end[1]
        pieces = []
        for row in region.rows:
            a, b = _block_cols(doc[row], left, right)
            pieces.append(doc[row][a:b])
        return pieces, BLOCK
    return doc.get_text(region.start, region.end).split("\n"), CHAR


def _is_empty(region):
    return region.kind == CHAR and region.start == region.end


# -- operators ------------------------------------------------------------------------
# Each takes (doc, cursor, registers, region, visual) and returns the mode to
# switch to ("insert") or None.

def op_delete(doc, cursor, registers, region, visual=False):
    if _is_empty(region):
        return None
    registers.set(*region_text(doc, region))
    if region.kind == LINE:
        first = region.start[0]
        doc.delete_lines(first, region.end[0])
        row = min(first, doc.bottom)
        cursor.pos = (row, first_non_blank(doc[row]))
    elif region.kind == BLOCK:
        left, right = region.start[1], region.end[1]
        for row in region.rows:
            a, b = _block_cols(doc[row], left, right)
            if a < b:
                doc.delete((row, a), (row, b))
        cursor.pos = region.start
    else:
        doc.delete(region.start, region.end)
        cursor.pos = region.start
    cursor.clamp(doc)
    return None


def op_yank(doc, cursor, registers, region, visual=False):
    if _is_empty(region):
        return None
    registers.set(*region_text(doc, region))
    if region.kind == LINE:
        cursor.pos = (region.start[0], 0 if visual else cursor.col)
    else:
        cursor.pos = region.start
    cursor.clamp(doc)
    return None


def op_change(doc, cursor, registers, region, visual=False):
    if region.kind == LINE:
        registers.set(*region_text(doc, region))
        first, last = region.start[0], region.end[0]
        doc.replace((first, 0), (last, len(doc[last])), "")
        cursor.pos = (first, 0)
        return "insert"
    op_delete(doc, cursor, registers, region, visual)
    cursor.pos = region.start
    return "insert"


def _indent_rows(doc, rows, indent_str, direction):
    width = len(indent_str)
    for row in rows:
        line = doc[row]
        if direction > 0:
            if line:
                doc.insert((row, 0), indent_str)
            continue
        if line.startswith(indent_str):
            remove = width
        elif line.startswith("\t"):
            remove = 1
        else:
            remove = min(len(line) - len(line.lstrip(" ")), width)
        if remove:
            doc.delete((row, 0), (row, remove))


def make_indent_op(indent_str, direction):
    def op_indent(doc, cursor, registers, region, visual=False):
        first = region.start[0]
        _indent_rows(doc, region.rows, indent_str, direction)
        cursor.pos = (first, first_non_blank(doc[first]))
        return None
    return op_indent


# -- put ---------------------------------------------------------------------------------

def put(doc, cursor, registers, after):
    """Paste the register the way it was yanked (vim's p / P). Returns True if it changed."""
    lines, kind = registers.get()
    if not lines or (lines == [""] and kind != LINE):
        return False

    if kind == LINE:
        at = cursor.row + 1 if after else cursor.row
        doc.insert_lines(at, lines)
        cursor.pos = (at, first_non_blank(doc[at]))
        return True

    line = doc[cursor.row]
    col = cursor.col + 1 if after and line else cursor.col
    if kind == BLOCK:
        for i, piece in enumerate(lines):
            row = cursor.row + i
            if row > doc.bottom:
                doc.insert_lines(doc.bottom + 1, [""])
            current = doc[row]
            if len(current) < col:
                doc.insert((row, len(current)), " " * (col - len(current)))
            doc.insert((row, col), piece)
        cursor.pos = (cursor.row, col)
        return True

    col = min(col, len(line))
    start_row = cursor.row
    end_row, end_col = doc.insert((start_row, col), "\n".join(lines))
    if end_row == start_row:
        cursor.pos = (start_row, max(end_col - 1, 0))   # on the last pasted character
    else:
        cursor.pos = (start_row, col)                    # multi-line: at the start
    return True

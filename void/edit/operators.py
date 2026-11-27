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

from void.core.view import END_OF_LINE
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


def region_from_motion(doc, origin, target, op=None, adjust=True):
    """The region an operator `op` covers from `origin` to a motion's target.

    Vim's special cases for multi-line characterwise motions:
    - `:h exclusive-linewise`: an exclusive motion ending in column 0 ends at
      the end of the previous line instead, and becomes linewise when it
      started at or before the first non-blank;
    - `:h d` (delete only): with only blanks before the start and nothing but
      blanks after the end, the delete becomes linewise (`2d$` from column 0).

    `adjust=False` skips the first rule (Vim does for the tag objects `it`/`at`).
    """
    a, b = sorted((origin, target.pos))
    if target.kind == LINEWISE:
        return Region(LINE, (a[0], 0), (b[0], 0))
    if target.kind == INCLUSIVE:
        b = (b[0], min(b[1] + 1, len(doc[b[0]])))
    elif adjust and a[0] < b[0] and b[1] == 0:
        if a[1] <= first_non_blank(doc[a[0]]):
            return Region(LINE, (a[0], 0), (b[0] - 1, 0))
        b = (b[0] - 1, len(doc[b[0] - 1]))
    if (op == "delete" and a[0] < b[0] and not doc[a[0]][:a[1]].strip()
            and not doc[b[0]][b[1]:].strip()):
        return Region(LINE, (a[0], 0), (b[0], 0))
    return Region(CHAR, a, b)


def region_from_lines(doc, row, count):
    return Region(LINE, (row, 0), (min(row + count - 1, doc.bottom), 0))


def region_from_selection(doc, selection, cursor):
    s_row, s_col, e_row, e_col = selection.get_range(cursor)
    if selection.mode == "line":
        return Region(LINE, (s_row, 0), (e_row, 0))
    if selection.mode == "block":
        return Region(BLOCK, (s_row, s_col), (e_row, e_col))
    if (cursor.col_hint == END_OF_LINE and (cursor.row, cursor.col) == (e_row, e_col)):
        e_col = len(doc[e_row])          # after $ the selection takes the line break (Vim)
    if e_col >= len(doc[e_row]) and e_row < doc.bottom:
        end = (e_row + 1, 0)             # selection ends on the line break: include it
    else:
        end = (e_row, min(e_col + 1, len(doc[e_row])))
    return Region(CHAR, (s_row, s_col), end)


_LETTERS = "abcdefghijklmnopqrstuvwxyz"
WRITABLE_REGISTERS = set(_LETTERS + _LETTERS.upper() + "0123456789" + '"-_+*')
READONLY_REGISTERS = set("/%:.")
REGISTER_NAMES = WRITABLE_REGISTERS | READONLY_REGISTERS


def clipboard_text(lines, kind):
    """Register contents as clipboard text: linewise text ends with a newline."""
    text = "\n".join(lines)
    return text + "\n" if kind == LINE else text


def from_clipboard_text(text):
    """Clipboard text as (lines, kind): a final newline makes it linewise (Vim)."""
    if text.endswith("\n"):
        return text[:-1].split("\n"), LINE
    return text.split("\n"), CHAR


class Registers:
    """Vim's registers.

    * `""` (unnamed) is whichever register was written last; `p` reads it.
    * `"0` the last yank; `"1`-`"9` deletes that span lines (shifted down,
      Vim), `"-` deletes within one line, `"a`-`"z` named (`"A`-`"Z` append),
      `"_` black hole, `"/ "% ":` read-only (search, file name, ex command).
    * `"+` / `"*`: the system clipboard / primary selection, through
      `self.clipboard` (void.core.clipboard). The `clipboard` setting can also
      copy plain yanks (`"yank"`) or every yank and delete (`"all"`) there;
      never from a file whose `sync_allowed` the editor turned off (privacy:
      sensitive paths).

    The editor sets `target` (the `"x` typed before the command) and
    `force_one` (delete by `%`, `n`, `*`...: Vim always uses `"1`) before each
    command. Clipboard failures never interrupt an edit: they land in `error`.
    """

    def __init__(self, clipboard=None, settings=None):
        self.regs = {}                  # name -> (lines, kind)
        self.unnamed = "0"
        self.target = None
        self.force_one = False
        self.sync_allowed = True
        self.special = {}               # read-only name -> fn() -> str
        self.clipboard = clipboard
        self.settings = settings if settings is not None else {}
        self.error = None
        self._clip_last = {}            # selection -> text we last put there

    # -- writing ---------------------------------------------------------------

    def set(self, lines, kind):
        """Store text the way a yank does (kept for callers outside operators)."""
        self.store(lines, kind, "yank")

    def store(self, lines, kind, op):
        """Store yanked (`op="yank"`) or deleted text by Vim's rules."""
        lines = list(lines)
        name = self.target
        if name == '"':
            name = None
        if name == "_":
            return
        appending = name is not None and name.isupper()
        if name is not None:
            self._write(name, lines, kind)
        if op == "yank":
            if name is None:
                self.regs["0"] = (lines, kind)
                self.unnamed = "0"
        else:
            if kind == LINE or len(lines) > 1 or self.force_one:
                for n in range(9, 1, -1):
                    prev = self.regs.get(str(n - 1))
                    if prev is not None:
                        self.regs[str(n)] = prev
                self.regs["1"] = (lines, kind)
                if not appending:
                    self.unnamed = "1"
            if name is None and kind != LINE and len(lines) == 1:
                self.regs["-"] = (lines, kind)
                self.unnamed = "-"
        if name is None and self.sync_allowed:
            mode = self.settings.get("clipboard", "off")
            if mode == "all" or (mode == "yank" and op == "yank"):
                self._copy("+", lines, kind)

    def _write(self, name, lines, kind):
        low = name.lower()
        if name.isupper() and low in self.regs:
            old_lines, old_kind = self.regs[low]
            if kind == LINE:
                lines, kind = old_lines + lines, LINE
            elif old_kind == CHAR:
                lines = old_lines[:-1] + [old_lines[-1] + lines[0]] + lines[1:]
            else:
                lines, kind = old_lines + lines, old_kind
        self.regs[low] = (lines, kind)
        self.unnamed = low
        if low in "+*":
            self._copy(low, lines, kind)

    def _copy(self, selection, lines, kind):
        self.regs[selection] = (lines, kind)
        if self.clipboard is None:
            return
        text = clipboard_text(lines, kind)
        try:
            self.clipboard.copy(text, selection, osc52=self.settings.get("osc52", False))
            self._clip_last[selection] = text
        except Exception as e:          # ClipboardError, or anything a tool throws
            self.error = f"Clipboard: {e}"

    # -- reading -----------------------------------------------------------------

    def get(self):
        """(lines, kind) of the target register (the unnamed one by default)."""
        name = self.target
        if name in (None, '"'):
            if self.settings.get("clipboard", "off") == "all":
                pasted = self._paste("+", quiet=True)
                if pasted is not None:
                    return pasted
            name = self.unnamed
        name = name.lower()
        if name in ("+", "*"):
            pasted = self._paste(name)
            if pasted is not None:
                return pasted
        if name in self.special:
            text = self.special[name]() or ""
            return (text.split("\n") if text else []), CHAR
        if name == "_":
            return [], CHAR
        return self.regs.get(name, ([], CHAR))

    def _paste(self, selection, quiet=False):
        """The clipboard's contents, or None to use the register's own copy
        (no tool, or the clipboard still holds what Void put there, which keeps
        a block yank blockwise)."""
        if self.clipboard is None:
            return None
        try:
            text = self.clipboard.paste(selection)
        except Exception as e:
            if not quiet:
                self.error = f"Clipboard: {e}"
            return None
        if text == self._clip_last.get(selection) and selection in self.regs:
            return None
        return from_clipboard_text(text)

    def contents(self):
        """(name, lines, kind) of every stored register, for :registers.
        Never reads the system clipboard."""
        order = '"0123456789-' + _LETTERS + "+*"
        out = []
        for name in order:
            key = self.unnamed if name == '"' else name
            if key in self.regs:
                out.append((name, *self.regs[key]))
        for name in "/%:":
            fn = self.special.get(name)
            text = fn() if fn else ""
            if text:
                out.append((name, text.split("\n"), CHAR))
        return out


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
    registers.store(*region_text(doc, region), "delete")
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
    registers.store(*region_text(doc, region), "yank")
    if region.kind == LINE:
        cursor.pos = (region.start[0], 0 if visual else cursor.col)
    else:
        cursor.pos = region.start
    cursor.clamp(doc)
    return None


def op_change(doc, cursor, registers, region, visual=False, keep_indent=False):
    """c: delete the region and insert. Linewise (cc, S) keeps the first line's
    indent when `keep_indent` (Vim with 'autoindent')."""
    if region.kind == LINE:
        registers.store(*region_text(doc, region), "delete")
        first, last = region.start[0], region.end[0]
        indent = doc[first][:first_non_blank(doc[first])] if keep_indent else ""
        doc.replace((first, 0), (last, len(doc[last])), indent)
        cursor.pos = (first, len(indent))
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

def put(doc, cursor, registers, after, count=1):
    """Paste the register the way it was yanked (vim's p / P), `count` times.
    Returns True if it changed."""
    lines, kind = registers.get()
    if not lines or (lines == [""] and kind != LINE):
        return False
    if count > 1:
        if kind == LINE:
            lines = lines * count
        elif kind == BLOCK:
            lines = [piece * count for piece in lines]
        else:
            lines = ("\n".join(lines) * count).split("\n")   # text repeated back to back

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

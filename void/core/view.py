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

"""A View is one window onto a Document: its own cursor, selection and scroll.

Several views may show the same document (split windows later); each keeps its
cursor where it belongs because the document moves it through every edit.
"""

from void.core.document import map_pos
from void.core.textwidth import col_to_x


END_OF_LINE = 1 << 62     # col_hint after $: "the end of whatever line I'm on"


class Cursor:
    """A position plus the column vertical motion tries to return to."""

    __slots__ = ("row", "_col", "_col_hint")

    def __init__(self, row=0, col=0, col_hint=None):
        self.row = row
        self._col = col
        self._col_hint = col if col_hint is None else col_hint

    @property
    def col(self):
        return self._col

    @col.setter
    def col(self, col):
        self._col = col
        self._col_hint = col

    @property
    def pos(self):
        return (self.row, self._col)

    @pos.setter
    def pos(self, pos):
        self.row, self.col = pos

    @property
    def col_hint(self):
        return self._col_hint

    def set_keep_hint(self, row, col):
        """Move without changing the remembered column (j, k, Ctrl-D...)."""
        self.row = row
        self._col = col

    def restore(self, row, col, col_hint):
        """Put back a saved position and remembered column (incsearch cancel)."""
        self.row, self._col, self._col_hint = row, col, col_hint

    def set_to_end(self, row, col):
        """Move and make later vertical motion stick to the end of each line ($)."""
        self.row = row
        self._col = col
        self._col_hint = END_OF_LINE

    def clamp(self, doc):
        self.row = max(0, min(self.row, doc.bottom))
        self._col = min(self._col_hint, len(doc[self.row]))


class Viewport:
    """The scroll position and size of the text area a view is drawn in."""

    def __init__(self, n_rows=22, n_cols=79, row=0, col=0):
        self.n_rows = n_rows
        self.n_cols = n_cols
        self.row = row
        self.col = col

    @property
    def bottom(self):
        return self.row + self.n_rows - 1

    def scroll_to(self, doc, cursor, gutter=0, margin=5, tab_width=4):
        """Move the view so the cursor is visible. The cursor is never moved.

        Vertical scrolling is in lines; horizontal scrolling is in display
        columns, so tabs and wide characters are accounted for. Returns the
        cursor's display column.
        """
        if cursor.row < self.row:
            self.row = cursor.row
        elif cursor.row > self.row + self.n_rows - 1:
            self.row = cursor.row - self.n_rows + 1
        max_row = max(doc.bottom - self.n_rows + 1, 0)
        if self.row > max_row:
            self.row = max_row

        usable = max(self.n_cols - gutter, 1)
        margin = min(margin, max((usable - 1) // 2, 0))
        x = col_to_x(doc[cursor.row], cursor.col, tab_width)
        if x - self.col >= usable - margin:
            self.col = x - usable + margin + 1
        elif x - self.col < margin:
            self.col = max(x - margin, 0)
        return x


class Selection:
    """Visual-mode selection: an anchor plus the view's cursor."""

    def __init__(self):
        self.active = False
        self.mode = None        # "char", "line" or "block"
        self.anchor_row = 0
        self.anchor_col = 0

    def start(self, mode, cursor):
        self.active = True
        self.mode = mode
        self.anchor_row = cursor.row
        self.anchor_col = cursor.col

    def reset(self):
        self.active = False
        self.mode = None
        self.anchor_row = 0
        self.anchor_col = 0

    @property
    def anchor(self):
        return (self.anchor_row, self.anchor_col)

    def get_range(self, cursor):
        """(start_row, start_col, end_row, end_col), ends inclusive."""
        ar, ac = self.anchor_row, self.anchor_col
        cr, cc = cursor.row, cursor.col
        if self.mode == "char":
            return (ar, ac, cr, cc) if (ar, ac) <= (cr, cc) else (cr, cc, ar, ac)
        if self.mode == "line":
            return (min(ar, cr), 0, max(ar, cr), 0)
        return (min(ar, cr), min(ac, cc), max(ar, cr), max(ac, cc))


class View:
    def __init__(self, doc, row=0, col=0):
        self.doc = doc
        self.cursor = Cursor(row, col)
        self.viewport = Viewport()
        self.selection = Selection()
        doc.add_listener(self._on_edit, bulk=self._on_lines)

    def _on_lines(self, changes):
        hit = changes.edit_at(self.cursor.row)
        if hit is not None:
            self._on_edit(hit, hit.end_after)

    def _on_edit(self, edit, inserted_end):
        c = self.cursor
        new = map_pos(c.pos, edit, inserted_end)
        if new != c.pos:
            c.pos = new

    def close(self):
        self.doc.remove_listener(self._on_edit)

    def clamp(self):
        self.cursor.clamp(self.doc)

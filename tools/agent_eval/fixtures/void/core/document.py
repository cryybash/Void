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

"""The text model: a Document, the edits that change it and its undo tree.

Every change to a document's text goes through `Document.apply()` (or one of
the helpers built on it: `replace`, `insert`, `delete`). This is the edit API
the Nim core reimplements, so keep it small and keep the semantics exact:

* Positions are `(row, col)` with `col` counted in code points.
* An `Edit` replaces the text between `start` and `end` with `text`.
* A changeset is a list of edits applied in order; each edit's positions are
  in the coordinates of the document *after* the edits before it.
* Applying an edit returns its inverse, so undo never copies the document.
* Edits made inside one transaction become one undo step (one `Revision`).
  A transaction that changes nothing leaves no trace, so a no-op command
  never throws away redo history.
* Undo history is a tree: undoing and then making a new change starts a new
  branch instead of discarding the old one.
* `Anchor`s (marks, other views' cursors) are moved through every edit.
"""

import itertools
import time
import weakref
import bisect
import operator
from typing import NamedTuple

from void.core.fileio import FileFormat

_ids = itertools.count(1)


def _next_id():
    return next(_ids)


class Edit(NamedTuple):
    start: tuple
    end: tuple
    text: str

    @property
    def is_noop(self):
        return self.start == self.end and not self.text


def end_of_insert(start, text):
    """Position just after `text` once it is inserted at `start`."""
    nl = text.count("\n")
    if nl == 0:
        return (start[0], start[1] + len(text))
    return (start[0] + nl, len(text) - text.rfind("\n") - 1)


def map_pos(pos, edit, inserted_end, stick_right=False):
    """Where `pos` ends up after `edit` (whose inserted text ends at `inserted_end`).

    Positions before the edit don't move; positions after it shift. A position
    inside the replaced range collapses to the start of the edit (or to the end
    of the inserted text with `stick_right`). A position exactly at an
    insertion point stays before the inserted text unless `stick_right`.
    """
    start, end = edit.start, edit.end
    if pos < start:
        return pos
    if pos < end or pos == start:
        # Inside the replaced range, or exactly at its start
        return inserted_end if stick_right else start
    # pos >= end: shift by the edit's effect
    if pos[0] == end[0]:
        return (inserted_end[0], inserted_end[1] + pos[1] - end[1])
    return (pos[0] + inserted_end[0] - end[0], pos[1])


class LineBlock:
    """Whole-line replacements stored compactly, like Vim's undo entries.

    A substitute over a million lines is one record (rows ascending, the old
    lines, the new lines) instead of an `Edit` plus an inverse per line. The
    inverse block shares the same lists with `old` and `new` swapped. Bulk
    listeners receive the block itself; `edits` expands it for everyone else.
    """

    __slots__ = ("rows", "old", "new")

    def __init__(self, rows, old, new):
        self.rows = rows
        self.old = old
        self.new = new

    @property
    def start(self):
        return (self.rows[0], 0)

    def inverted(self):
        return LineBlock(self.rows, self.new, self.old)

    @property
    def edits(self):
        """The block as plain per-line edits (allocates: avoid on hot paths)."""
        return [Edit((r, 0), (r, len(o)), n) for r, o, n in zip(self.rows, self.old, self.new)]

    def edit_at(self, row):
        """The edit for `row`, with `end_after` set, or None if the row didn't change."""
        i = bisect.bisect_left(self.rows, row)
        if i < len(self.rows) and self.rows[i] == row:
            new = self.new[i]
            return _EditWithEnd(Edit((row, 0), (row, len(self.old[i])), new), (row, len(new)))
        return None


class _EditWithEnd(NamedTuple):
    edit: Edit
    end_after: tuple

    @property
    def start(self):
        return self.edit.start

    @property
    def end(self):
        return self.edit.end


class Anchor:
    """A position that follows the text around it as the document changes."""

    __slots__ = ("pos", "stick_right", "__weakref__")

    def __init__(self, pos, stick_right=False):
        self.pos = pos
        self.stick_right = stick_right


class Revision:
    """One undo step: the edits it made, their inverse and where the cursor was.

    `edits` and `inverse` hold `Edit`s, or a `LineBlock` for a bulk line
    replacement (substitute); code that walks them must handle both.
    """

    __slots__ = ("id", "parent", "children", "edits", "inverse", "origin",
                 "cursor_before", "cursor_after", "time", "depth", "redo_child")

    def __init__(self, parent=None, origin="user"):
        self.id = 0 if parent is None else _next_id()
        self.parent: "Revision | None" = parent
        self.children: "list[Revision]" = []
        self.edits = []
        self.inverse = []        # inverse of edits[i] at [i]; undo applies them in reverse
        self.origin = origin
        self.cursor_before = None
        self.cursor_after = None
        self.time = time.time()
        self.depth = 0 if parent is None else parent.depth + 1
        self.redo_child: "Revision | None" = None   # the branch redo follows from here


class Document:
    def __init__(self, lines=None, path=None, fmt=None, max_undo=1000):
        self.lines = list(lines) if lines else [""]
        self.path = path
        self.fmt = fmt if fmt is not None else FileFormat()
        self.max_undo = max_undo
        self.root: Revision = Revision()
        self.current: Revision = self.root
        self.saved_rev = self.root.id
        self._anchors = weakref.WeakSet()
        self._listeners = []
        self._bulk = {}            # listener -> bulk-change callback
        self._txn: Revision | None = None   # undo step being built
        self._txn_depth = 0

    # -- reading -----------------------------------------------------------

    def __len__(self):
        return len(self.lines)

    def __getitem__(self, index):
        return self.lines[index]

    @property
    def bottom(self):
        return len(self.lines) - 1

    @property
    def end(self):
        return (self.bottom, len(self.lines[-1]))

    def text(self):
        return "\n".join(self.lines)

    def get_text(self, start, end):
        (r1, c1), (r2, c2) = start, end
        if r1 == r2:
            return self.lines[r1][c1:c2]
        parts = [self.lines[r1][c1:]]
        parts.extend(self.lines[r1 + 1:r2])
        parts.append(self.lines[r2][:c2])
        return "\n".join(parts)

    def clamp(self, pos):
        row = max(0, min(pos[0], self.bottom))
        return (row, max(0, min(pos[1], len(self.lines[row]))))

    # -- revision / saved state ---------------------------------------------

    @property
    def rev(self):
        return self.current.id

    @property
    def modified(self):
        if self._txn is not None and self._txn.edits:
            return True       # an open step (e.g. an insert session) has changed text
        return self.current.id != self.saved_rev

    def mark_saved(self):
        self.saved_rev = self.current.id

    # -- anchors and listeners ---------------------------------------------

    def anchor(self, pos, stick_right=False):
        a = Anchor(pos, stick_right)
        self._anchors.add(a)
        return a

    def add_listener(self, fn, bulk=None):
        """`fn(edit, inserted_end)` is called after every applied edit.

        `bulk(changes)`, if given, is called once instead of `fn` per line when
        many whole lines are replaced at once (substitute). `changes` is a
        `LineBlock`: rows in ascending order with their old and new text.
        """
        self._listeners.append(fn)
        if bulk is not None:
            self._bulk[fn] = bulk

    def remove_listener(self, fn):
        if fn in self._listeners:
            self._listeners.remove(fn)
        self._bulk.pop(fn, None)

    # -- the one primitive that changes text --------------------------------

    def _apply_raw(self, edit):
        """Apply one edit to the lines. Returns (inverse edit, inserted end)."""
        start, end, text = edit.start, edit.end, edit.text
        (r1, c1), (r2, c2) = start, end
        removed = self.get_text(start, end)
        before = self.lines[r1][:c1]
        after = self.lines[r2][c2:]
        if "\n" in text:
            parts = text.split("\n")
            new = [before + parts[0]] + parts[1:-1] + [parts[-1] + after]
        else:
            new = [before + text + after]
        if r1 == r2 and len(new) == 1:
            self.lines[r1] = new[0]
        else:
            self.lines[r1:r2 + 1] = new
        inserted_end = end_of_insert(start, text)
        self._notify(edit, inserted_end)
        return Edit(start, inserted_end, removed), inserted_end

    def _notify(self, edit, inserted_end):
        if len(self._anchors):          # iterating an empty WeakSet still costs
            for a in self._anchors:
                a.pos = map_pos(a.pos, edit, inserted_end, a.stick_right)
        for fn in self._listeners:
            fn(edit, inserted_end)

    def replace_lines(self, rows, new_lines, origin="user", cursor=None):
        """Replace whole lines: `rows` ascending, `new_lines[i]` (no newlines)
        replaces row `rows[i]`. Returns the number of lines changed.

        The bulk path used by substitute, done the way Vim does it: one compact
        undo record (`LineBlock`) holding each changed line once, applied in one
        pass, and listeners hear about the whole batch once.
        """
        lines = self.lines
        old = [lines[r] for r in rows]
        if any(map(operator.eq, old, new_lines)):     # drop lines that don't change
            keep = [i for i, (o, n) in enumerate(zip(old, new_lines)) if o != n]
            rows = [rows[i] for i in keep]
            old = [old[i] for i in keep]
            new_lines = [new_lines[i] for i in keep]
        else:
            rows, new_lines = list(rows), list(new_lines)
        if not rows:
            return 0
        own = self._txn is None
        if own:
            self.begin(origin=origin, cursor=cursor)
        txn = self._txn
        assert txn is not None
        try:
            block = LineBlock(rows, old, new_lines)
            self._apply_block(block)
            txn.edits.append(block)
            txn.inverse.append(block.inverted())
        finally:
            if own:
                self.commit()
        return len(rows)

    def _apply_block(self, block):
        lines = self.lines
        for r, text in zip(block.rows, block.new):
            lines[r] = text
        self._notify_lines(block)

    def _notify_lines(self, changes):
        if len(self._anchors):
            for a in self._anchors:
                hit = changes.edit_at(a.pos[0])
                if hit is not None:
                    a.pos = map_pos(a.pos, hit, hit.end_after, a.stick_right)
        for fn in self._listeners:
            bulk = self._bulk.get(fn)
            if bulk is not None:
                bulk(changes)
            else:
                for edit in changes.edits:
                    fn(edit, (edit.start[0], len(edit.text)))

    def _apply_any(self, item):
        """Apply an Edit or a LineBlock; returns the (first, last) rows it touched."""
        if type(item) is LineBlock:
            self._apply_block(item)
            return item.rows[0], item.rows[-1]
        _, end = self._apply_raw(item)
        return item.start[0], end[0]

    def _apply_all(self, items):
        top, bottom = None, None
        for item in items:
            first, last = self._apply_any(item)
            top = first if top is None else min(top, first)
            bottom = last if bottom is None else max(bottom, last)
        return top, bottom

    def _cursor_for(self, node, top, bottom):
        """Where undo/redo of `node` leaves the cursor (Vim's rule).

        Both go back to where the cursor was when the change started, if that
        is within a line of the changed rows; otherwise to the first non-blank
        of the first changed row.
        """
        before = node.cursor_before
        if before is not None and top - 1 <= before[0] <= bottom + 1:
            return self.clamp(before)
        row = min(top, self.bottom)
        line = self.lines[row]
        return (row, len(line) - len(line.lstrip()))

    def _check(self, edit):
        (r1, c1), (r2, c2) = edit.start, edit.end
        if not (0 <= r1 <= r2 <= self.bottom) or (r1 == r2 and c1 > c2):
            raise ValueError(f"bad edit range {edit.start}..{edit.end}")
        if not (0 <= c1 <= len(self.lines[r1]) and 0 <= c2 <= len(self.lines[r2])):
            raise ValueError(f"bad edit range {edit.start}..{edit.end}")

    def apply(self, edits, origin="user", cursor=None):
        """Apply a changeset. Returns the end of the last edit's inserted text.

        Inside a transaction the edits join it; otherwise they form their own
        undo step. `cursor` is the cursor position before the change, used
        when this call opens the undo step.
        """
        last_end = None
        own = self._txn is None
        if own:
            self.begin(origin=origin, cursor=cursor)
        try:
            for edit in edits:
                self._check(edit)
                if edit.is_noop:
                    continue
                if edit.text == self.get_text(edit.start, edit.end):
                    last_end = end_of_insert(edit.start, edit.text)
                    continue  # replacing text with itself changes nothing
                inverse, last_end = self._apply_raw(edit)
                self._record(edit, inverse)
        finally:
            if own:
                self.commit()
        return last_end

    def _record(self, edit, inverse):
        txn = self._txn
        assert txn is not None
        if txn.edits and type(txn.edits[-1]) is Edit:
            prev, prev_inv = txn.edits[-1], txn.inverse[-1]
            # Typing: a pure insertion right where the previous one ended
            if (prev.start == prev.end and edit.start == edit.end and not prev_inv.text
                    and not inverse.text and edit.start == prev_inv.end):
                merged = Edit(prev.start, prev.end, prev.text + edit.text)
                txn.edits[-1] = merged
                txn.inverse[-1] = Edit(prev.start, inverse.end, "")
                return
        txn.edits.append(edit)
        txn.inverse.append(inverse)

    # -- helpers -------------------------------------------------------------

    def replace(self, start, end, text, origin="user", cursor=None):
        r = self.apply([Edit(tuple(start), tuple(end), text)], origin=origin, cursor=cursor)
        return r if r is not None else end_of_insert(tuple(start), text)

    def insert(self, pos, text, origin="user", cursor=None):
        return self.replace(pos, pos, text, origin=origin, cursor=cursor)

    def delete(self, start, end, origin="user", cursor=None):
        """Delete the range; returns the deleted text."""
        removed = self.get_text(start, end)
        self.replace(start, end, "", origin=origin, cursor=cursor)
        return removed

    def set_line(self, row, text, **kw):
        self.replace((row, 0), (row, len(self.lines[row])), text, **kw)

    def insert_lines(self, at, new_lines, **kw):
        """Insert whole lines before row `at` (at == len(self) appends)."""
        if not new_lines:
            return
        body = "\n".join(new_lines)
        if at >= len(self.lines):
            last = self.bottom
            self.insert((last, len(self.lines[last])), "\n" + body, **kw)
        else:
            self.insert((at, 0), body + "\n", **kw)

    def delete_lines(self, first, last, **kw):
        """Delete rows first..last inclusive; the document keeps at least one line."""
        removed = self.lines[first:last + 1]
        if first == 0 and last >= self.bottom:
            self.replace((0, 0), self.end, "", **kw)
        elif last >= self.bottom:
            prev = first - 1
            self.replace((prev, len(self.lines[prev])), self.end, "", **kw)
        else:
            self.replace((first, 0), (last + 1, 0), "", **kw)
        return removed

    # -- transactions (one undo step) ----------------------------------------

    def begin(self, origin="user", cursor=None, join=False):
        """Open an undo step, or join the one already open.

        With `join`, edits are added to the current step instead of starting a
        new one (Vim's :undojoin), provided it is the newest leaf of the tree.
        """
        self._txn_depth += 1
        if self._txn is not None:
            return
        node = self.current
        if join and node is not self.root and not node.children and node.parent is not None:
            node.parent.children.remove(node)
            self.current = node.parent
            self._txn = node
            return
        self._txn = Revision(parent=self.current, origin=origin)
        self._txn.cursor_before = cursor

    def commit(self, cursor=None):
        """Close the innermost transaction; the outermost one records the step."""
        if self._txn_depth == 0:
            return None
        self._txn_depth -= 1
        txn = self._txn
        assert txn is not None
        if cursor is not None:
            txn.cursor_after = cursor
        if self._txn_depth:
            return None
        self._txn = None
        if not txn.edits:
            return None
        if txn.cursor_before is None:
            txn.cursor_before = txn.edits[0].start
        if txn.cursor_after is None:
            txn.cursor_after = txn.cursor_before
        parent = txn.parent
        assert parent is not None
        parent.children.append(txn)
        parent.redo_child = txn
        self.current = txn
        self._prune()
        return txn

    @property
    def in_transaction(self):
        return self._txn is not None

    def set_cursor_before(self, cursor):
        """Record where the open step "started" (a, A, I move the cursor first, as in Vim)."""
        if self._txn is not None and not self._txn.edits:
            self._txn.cursor_before = cursor

    def set_cursor_after(self, cursor):
        """Record where the cursor ended up for the open (or just closed) step."""
        if self._txn is not None:
            self._txn.cursor_after = cursor
        elif self.current is not self.root:
            self.current.cursor_after = cursor

    def _prune(self):
        """Forget the oldest steps once the history is deeper than max_undo."""
        if self.max_undo <= 0:
            return
        excess = (self.current.depth - self.root.depth) - self.max_undo
        if excess <= 0:
            return
        node = self.current
        while node.depth - self.root.depth > excess:
            node = node.parent
        # `node` becomes the new root: its edits are now the oldest reachable state
        node.parent = None
        node.edits = []
        node.inverse = []
        self.root = node

    # -- undo / redo -----------------------------------------------------------

    def _close_open_txn(self):
        while self._txn is not None:
            self.commit()

    def undo(self):
        """Undo one step. Returns the cursor position to restore, or None."""
        self._close_open_txn()
        node = self.current
        if node is self.root:
            return None
        parent = node.parent
        assert parent is not None
        top, bottom = self._apply_all(reversed(node.inverse))
        parent.redo_child = node
        self.current = parent
        return self._cursor_for(node, top, bottom)

    def redo(self):
        """Redo along the most recently used branch. Returns the cursor, or None."""
        self._close_open_txn()
        node = self.current.redo_child
        if node is None:
            return None
        top, bottom = self._apply_all(node.edits)
        self.current = node
        return self._cursor_for(node, top, bottom)

    @property
    def can_undo(self):
        return self.current is not self.root

    @property
    def can_redo(self):
        return self.current.redo_child is not None

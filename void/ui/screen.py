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

"""Screens: where frames are drawn and keys come from.

Drawing code talks to a screen through a small curses-shaped interface
(addstr, move, erase, getmaxyx, refresh, color) plus the input calls the key
reader uses (get_wch, timeout, unget_wch). `CursesScreen` wraps the real
terminal; `FakeScreen` keeps a character grid so frames can be checked in
tests, and feeds keys from a queue.
"""

import curses
from collections import deque


class CursesScreen:
    """The real terminal. Anything not defined here goes straight to curses."""

    def __init__(self, stdscr):
        self.stdscr = stdscr

    def __getattr__(self, name):
        return getattr(self.stdscr, name)

    @staticmethod
    def color(pair):
        return curses.color_pair(pair)


class KeysExhausted(Exception):
    """Raised by FakeScreen when the editor asks for a key and none are left."""


class FakeScreen:
    """A screen in memory: a grid of (char, attr) cells and a queue of keys."""

    def __init__(self, keys=(), rows=24, cols=80):
        self.keys = deque(keys)
        self.rows = rows
        self.cols = cols
        self._timeout = -1
        self.cursor = (0, 0)
        self.erase()

    # -- input -------------------------------------------------------------

    def getkey(self):
        if not self.keys:
            if self._timeout == 0:
                raise curses.error("no input")  # a non-blocking peek finds nothing
            raise KeysExhausted()
        return self.keys.popleft()

    def get_wch(self):
        return self.getkey()

    def unget_wch(self, ch):
        self.keys.appendleft(ch)

    def unget_key(self, name):
        """Put back a special key ("KEY_DC"); curses.ungetch can't reach this screen."""
        self.keys.appendleft(name)

    def getch(self):
        k = self.getkey()
        return ord(k) if len(k) == 1 else -1

    def timeout(self, ms):
        self._timeout = ms

    # -- output ---------------------------------------------------------------

    @staticmethod
    def color(pair):
        return pair << 8          # the same encoding curses uses for COLOR_PAIR(n)

    def getmaxyx(self):
        return self.rows, self.cols

    def erase(self):
        self.cells = [[(" ", 0)] * self.cols for _ in range(self.rows)]

    def addstr(self, row, col, text, attr=0):
        if not (0 <= row < self.rows and 0 <= col < self.cols):
            raise curses.error("addstr out of range")
        line = self.cells[row]
        for i, ch in enumerate(text):
            if col + i >= self.cols:
                raise curses.error("addstr past the right edge")
            line[col + i] = (ch, attr)

    def addch(self, row, col, ch, attr=0):
        self.addstr(row, col, ch if isinstance(ch, str) else chr(ch), attr)

    def move(self, row, col):
        self.cursor = (row, col)

    def refresh(self):
        pass

    # -- inspecting a frame ------------------------------------------------------

    def row_text(self, row):
        return "".join(ch for ch, _ in self.cells[row]).rstrip()

    def text(self):
        return "\n".join(self.row_text(r) for r in range(self.rows))

    def attr_at(self, row, col):
        return self.cells[row][col][1]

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

"""Keyboard input: one place that turns curses input into key strings.

read_key() returns:
  - a single character for text (full Unicode, via get_wch),
  - "KEY_*" names for special keys (KEY_UP, KEY_HOME, KEY_RESIZE, KEY_F(5)...),
  - a Paste (a str subclass) holding the whole text of a bracketed paste.

is_text(k) says whether a key should be inserted into a buffer or prompt; any
special key name is never text, so it can't end up typed into the file.
"""

import curses

PASTE_START = "[200~"
PASTE_END = "\x1b[201~"
ENABLE_BRACKETED_PASTE = "\x1b[?2004h"
DISABLE_BRACKETED_PASTE = "\x1b[?2004l"


# Terminal focus reporting (xterm's mode 1004): ESC [ I when the window gains
# focus, ESC [ O when it loses it. Void checks open files for outside changes
# on focus-in. Terminals that don't know the mode ignore it.
ENABLE_FOCUS_EVENTS = "\x1b[?1004h"
DISABLE_FOCUS_EVENTS = "\x1b[?1004l"
FOCUS_IN = "KEY_FOCUS_IN"
FOCUS_OUT = "KEY_FOCUS_OUT"
_FOCUS = {"[I": FOCUS_IN, "[O": FOCUS_OUT}
_FOCUS_KEYNAMES = {"kxIN": FOCUS_IN, "kxOUT": FOCUS_OUT}


class Paste(str):
    """Text that arrived as one bracketed paste."""


def is_text(k):
    """True for keys that insert themselves: printable chars and Tab."""
    if isinstance(k, Paste):
        return True
    return len(k) == 1 and (k.isprintable() or k == "\t")


def is_special(k):
    return isinstance(k, str) and not isinstance(k, Paste) and len(k) > 1


def _keyname(code):
    try:
        name = curses.keyname(code).decode("ascii", "replace")
    except (ValueError, curses.error):
        return f"KEY_CODE({code})"
    if name.startswith("KEY_"):
        return name
    if name in _FOCUS_KEYNAMES:          # terminfo's focus keys (newer ncurses)
        return _FOCUS_KEYNAMES[name]
    return f"KEY_CODE({code})"


def _read_raw(stdscr):
    """One get_wch() result as a string, or None on timeout."""
    try:
        ch = stdscr.get_wch()
    except curses.error:
        return None
    if isinstance(ch, int):
        return _keyname(ch)
    return ch


def _read_paste(stdscr):
    """Collect pasted text until the end marker. Called after ESC [200~."""
    chunks = []
    tail = ""
    stdscr.timeout(1000)
    try:
        while True:
            ch = _read_raw(stdscr)
            if ch is None:
                break  # end marker never came; return what we have
            if len(ch) > 1:
                continue  # a special key inside a paste can't be text
            tail += ch
            if PASTE_END.startswith(tail):
                if tail == PASTE_END:
                    break
                continue
            chunks.append(tail)
            tail = ""
    finally:
        stdscr.timeout(-1)
    text = "".join(chunks)
    return Paste(text.replace("\r\n", "\n").replace("\r", "\n"))


def read_key(stdscr, timeout_ms=None):
    """Read one key. Returns None if nothing arrived before the timeout."""
    if timeout_ms is not None:
        stdscr.timeout(timeout_ms)
    k = _read_raw(stdscr)
    if k != "\x1b":
        return k

    # ESC: either the Escape key or the start of a bracketed paste. Anything
    # that's already waiting after it arrived in the same burst.
    stdscr.timeout(0)
    pending = []
    try:
        while len(pending) < len(PASTE_START):
            nxt = _read_raw(stdscr)
            if nxt is None or len(nxt) > 1:
                if nxt is not None:
                    pending.append(nxt)
                break
            pending.append(nxt)
            if not PASTE_START.startswith("".join(pending)):
                break
    finally:
        stdscr.timeout(-1 if timeout_ms is None else timeout_ms)

    if "".join(pending) == PASTE_START:
        return _read_paste(stdscr)
    if "".join(pending) in _FOCUS:
        return _FOCUS["".join(pending)]

    # Not a paste: put the extra keys back so they're read next.
    unget = getattr(stdscr, "unget_wch", None) or curses.unget_wch
    for p in reversed(pending):
        try:
            if len(p) == 1:
                unget(p)
            elif hasattr(stdscr, "unget_key"):
                stdscr.unget_key(p)         # FakeScreen: keys are names already
            else:
                code = getattr(curses, p, None)
                if isinstance(code, int):
                    curses.ungetch(code)
        except curses.error:
            pass
    return "\x1b"

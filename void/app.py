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


import argparse
import curses
import os
import signal
import sys

from void.config.keys import SCROLL_MARGIN, TAB_WIDTH
from void.config.settings import config_errors, settings
from void.core import clipboard
from void.features.file_finder import FileFinder
from void.features.terminal import InlineTerminal
from void.modes.editor import Editor, Tab
from void.ui import messages
from void.ui.aesthetics import hud, init_hud_colors
from void.ui.display import (draw_editor_lines, draw_indent_guides, draw_line_number,
                             draw_matching_pair, draw_search_highlights, draw_status_bar,
                             draw_tab_bar, draw_visual_selection, init_colors, line_num_width,
                             safe_addstr, safe_curs_set)
from void.ui.input import (DISABLE_BRACKETED_PASTE, DISABLE_FOCUS_EVENTS,
                           ENABLE_BRACKETED_PASTE, ENABLE_FOCUS_EVENTS, FOCUS_IN, FOCUS_OUT,
                           read_key)
from void.ui.eventloop import EventLoop
from void.ui.screen import CursesScreen
from void.ui.splash import SplashScreen
from void.ui.syntax import Highlighter, detect_language

ESCDELAY_MS = 25

# Cursor shapes: bar in insert mode, block elsewhere, terminal default on exit
CURSOR_BAR = "\033[6 q"
CURSOR_BLOCK = "\033[2 q"
CURSOR_DEFAULT = "\033[0 q"


def set_cursor_shape(seq):
    sys.stdout.write(seq)
    sys.stdout.flush()


# -----------------
#  DRAWING
# -----------------

def draw_prompt(stdscr, row, width, prefix, text):
    line = prefix + text
    safe_addstr(stdscr, row, 0, line + " " * max(width - len(line), 0))
    return row, min(len(line), width - 1)


def draw_pager(stdscr, history, n_rows, width):
    """:messages -- the message history, shown until a key is pressed."""
    shown = history[-max(n_rows - 1, 1):]
    top = n_rows - len(shown)
    for i, (level, text) in enumerate(shown):
        attr = curses.A_BOLD if level == "error" else curses.A_NORMAL
        safe_addstr(stdscr, top + i, 0, text[:width].ljust(width), attr)
    safe_addstr(stdscr, n_rows + 1, 0, "Press any key to continue".ljust(width))


def draw_editor(stdscr, ed, terminal, file_finder, screen_cols):
    tab = ed.active_tab
    doc, view = tab.doc, tab.view
    window, cursor = view.viewport, view.cursor
    lang = detect_language(tab.filename)
    hl = tab.highlighter
    if hl is None or hl.lang != lang:
        if hl is not None:
            hl.close()
        hl = tab.highlighter = Highlighter(doc, lang)
    editor_rows = window.n_rows

    draw_tab_bar(stdscr, ed, screen_cols)
    ln_width = line_num_width(doc) if settings["show_line_numbers"] else 0
    cursor_x = window.scroll_to(doc, cursor, gutter=ln_width, margin=SCROLL_MARGIN,
                                tab_width=TAB_WIDTH)

    if settings["show_line_numbers"]:
        for row in range(min(editor_rows, len(doc) - window.row)):
            draw_line_number(stdscr, row + 1, window.row + row + 1, ln_width)
    draw_editor_lines(stdscr, doc, window, cursor, editor_rows, ln_width, hl, row_offset=1)

    if settings["show_indent_guides"]:
        draw_indent_guides(stdscr, doc, window, editor_rows, ln_width, window.n_cols,
                           cursor_row=cursor.row, cursor_col=cursor.col, row_offset=1)
    draw_search_highlights(stdscr, doc, window, editor_rows, ln_width, window.n_cols,
                           ed.search, row_offset=1)
    draw_matching_pair(stdscr, doc, window, cursor, ln_width, window.n_cols,
                       editor_rows, row_offset=1)
    draw_visual_selection(stdscr, doc, window, editor_rows, ln_width, window.n_cols,
                          view.selection, cursor, row_offset=1)

    status_row = editor_rows + 1
    search = ed.search
    if search.confirming:
        search_info = f"Replace with '{search.replacement}'? (y/n/a/q) {search.match_info()}"
    elif search.active:
        search_info = search.match_info(doc)
    else:
        search_info = ""
    draw_status_bar(stdscr, status_row, window, cursor, tab.display_path, tab.modified,
                    ed.mode, search_info, display_col=cursor_x, width=screen_cols)

    # Panels sit outside the editable area (the window was already shrunk)
    if terminal.visible:
        terminal.draw(stdscr, status_row + 1, screen_cols)
    if file_finder.visible:
        file_finder.draw(stdscr, window.n_cols + 1, editor_rows, row_offset=1)
    if settings["show_hud"]:
        hud.draw(stdscr, ed.mode, tab.filename, window.n_cols + 1, row_offset=1)

    if ed.pager is not None:
        draw_pager(stdscr, ed.pager, editor_rows, window.n_cols)
        return None
    if ed.mode in ("command", "search"):
        prefix = ":" if ed.mode == "command" else ("/" if ed.search_forward else "?")
        return draw_prompt(stdscr, editor_rows, window.n_cols, prefix, ed.cmdline)

    screen_row = max(1, min(cursor.row - window.row + 1, editor_rows))
    screen_col = max(0, min(ln_width + cursor_x - window.col, window.n_cols - 1))
    return screen_row, screen_col


def layout(ed, terminal, file_finder):
    """Size the editable area: panels take space away from it, they don't cover it."""
    curses.update_lines_cols()
    rows, cols = curses.LINES, curses.COLS
    n_rows = max(rows - 2 - (terminal.height if terminal.visible else 0), 1)
    n_cols = max(cols - 1 - (file_finder.width if file_finder.visible else 0), 10)
    for tab in ed.tabs:
        tab.view.viewport.n_rows = n_rows
        tab.view.viewport.n_cols = n_cols
    return rows, cols


# --------------
#      MAIN
# --------------

def _write_terminal(data):
    """Raw bytes to the terminal (OSC 52 copy, only when `osc52 = true`)."""
    sys.stdout.flush()
    sys.stdout.buffer.write(data)
    sys.stdout.buffer.flush()


def main(stdscr, args):
    clipboard.osc52_writer = _write_terminal
    try:
        curses.set_escdelay(ESCDELAY_MS)
    except (AttributeError, curses.error):
        pass
    sys.stdout.write(ENABLE_BRACKETED_PASTE + ENABLE_FOCUS_EVENTS)
    sys.stdout.flush()

    terminal = InlineTerminal(None)
    file_finder = FileFinder()
    ed = Editor(terminal=terminal, finder=file_finder)
    ed.on_tab_switch.append(hud.reset_timer)
    init_colors()
    init_hud_colors()
    for err in config_errors:
        messages.error(err)

    try:
        run(stdscr, args, ed, terminal, file_finder)
    finally:
        terminal.shutdown()


def run(stdscr, args, ed, terminal, file_finder):
    filename = args.filename
    pending_keys = []

    # Show splash screen if no file is given
    if filename is None:
        result = SplashScreen().show(stdscr, animate=settings["splash_animation"])
        if result == "__quit__":
            return
        elif result == "__file_finder__":
            file_finder.visible = True
            ed.finder_focused = True
        elif result == "__command__":
            pending_keys.append(":")
        elif result is not None:
            filename = result

    if filename:
        if ed.open_file(filename) is None:
            ed.add_tab(Tab.new())
    elif not ed.finder_focused:
        ed.add_tab(Tab.new())

    safe_curs_set(1)
    screen = CursesScreen(stdscr)
    loop = EventLoop()
    loop.watch(sys.stdin.fileno(), "input")

    def on_winch(_signum, _frame):
        # While we sleep in select(), ncurses never sees SIGWINCH itself, so
        # wake the loop and let it resize the screen.
        loop.wake()

    old_winch = signal.signal(signal.SIGWINCH, on_winch)
    try:
        main_loop(screen, ed, terminal, file_finder, loop, pending_keys)
    finally:
        signal.signal(signal.SIGWINCH, old_winch)
        loop.close()


def _resize_if_needed():
    try:
        size = os.get_terminal_size(sys.__stdout__.fileno())
    except OSError:
        return False
    if (size.lines, size.columns) == (curses.LINES, curses.COLS):
        return False
    try:
        curses.resizeterm(size.lines, size.columns)
    except curses.error:
        return False
    return True


def draw_frame(screen, ed, terminal, file_finder, shape):
    """Draw everything; returns the cursor shape now in effect."""
    screen.erase()
    rows, cols = layout(ed, terminal, file_finder)
    if not ed.tabs:
        file_finder.draw(screen, 0, rows - 1, row_offset=0)   # splash opened the finder
        return shape
    pos = draw_editor(screen, ed, terminal, file_finder, cols)
    if pos is not None:
        try:
            screen.move(*pos)
        except curses.error:
            pass
    want = CURSOR_BAR if ed.mode == "insert" else CURSOR_BLOCK
    if want != shape:
        set_cursor_shape(want)
    return want


def _finder_only_key(ed, file_finder, k):
    """A key while no file is open yet and the finder has the focus."""
    result = file_finder.handle_key(k)
    if result == "blur" or (result and ed.open_file(result) is not None):
        if not ed.tabs:
            ed.add_tab(Tab.new())
        ed.finder_focused = False
        file_finder.visible = False


def main_loop(screen, ed, terminal, file_finder, loop, pending_keys):
    """Draw when something changed, then sleep until the next event.

    Keys already waiting are handled before drawing again, so a paste or a
    burst of keys costs one frame, not one per key.
    """
    dirty = True
    shape = None
    while ed.running:
        if dirty:
            shape = draw_frame(screen, ed, terminal, file_finder, shape)
            dirty = False

        k = pending_keys.pop(0) if pending_keys else read_key(screen, 0)
        if k is not None:
            if k not in ("KEY_RESIZE", FOCUS_IN, FOCUS_OUT):
                messages.clear_current()  # a message stays up until the next keypress
            if ed.tabs:
                ed.handle_key(k)
            elif k not in ("KEY_RESIZE", FOCUS_IN, FOCUS_OUT):
                _finder_only_key(ed, file_finder, k)
            dirty = True
            continue

        # Nothing waiting: sleep until input, command output, a timer or a wake-up
        loop.set_watched(terminal.fds(), "terminal")
        loop.set_timer("spinner", 0.1 if terminal.busy else None)
        loop.set_timer("hud", hud.seconds_until_change() if settings["show_hud"] else None)
        interval = settings["file_check_interval"]
        loop.set_timer("filecheck", interval if interval and ed.tabs else None, keep=True)
        fired = loop.wait()
        if "filecheck" in fired and ed.check_external():
            dirty = True
        if terminal.busy:
            terminal.poll_process()      # output, exit status and the timeout
        if "wake" in fired and _resize_if_needed():
            dirty = True
        if fired - {"input", "wake", "filecheck"}:
            dirty = True


def parse_args(argv=None):
    parser = argparse.ArgumentParser(prog="void", description="A terminal text editor")
    parser.add_argument("filename", nargs="?", default=None)
    return parser.parse_args(argv)


def main_entry():
    args = parse_args()
    os.environ.setdefault("ESCDELAY", str(ESCDELAY_MS))
    try:
        curses.wrapper(main, args)
    except KeyboardInterrupt:
        pass
    finally:
        # Leave the terminal as we found it: default cursor shape, no paste brackets
        sys.stdout.write(CURSOR_DEFAULT + DISABLE_BRACKETED_PASTE + DISABLE_FOCUS_EVENTS)
        sys.stdout.flush()


if __name__ == "__main__":
    main_entry()

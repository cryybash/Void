"""Frames drawn on a FakeScreen, and the event loop the real app sleeps in."""

import os
import threading
import time

import pytest

from void.config.colors import COLOR_VISUAL_SELECT
from void.headless import _patched_curses, feed, make_editor
from void.ui.eventloop import EventLoop
from void.ui.screen import FakeScreen


def frame(ed, rows=24, cols=80):
    """Draw one frame of `ed` the way the app does; returns the screen."""
    from void.app import draw_editor

    screen = FakeScreen(rows=rows, cols=cols)
    with _patched_curses():
        pos = draw_editor(screen, ed, ed.terminal, ed.finder, cols)
    screen.cursor = pos
    return screen


def test_text_line_numbers_and_status_bar():
    ed = make_editor(["hello", "world"], 1, 2, filename="/tmp/x.py")
    s = frame(ed)
    assert "hello" in s.row_text(1) and s.row_text(1).lstrip().startswith("1")
    assert "world" in s.row_text(2)
    status = s.row_text(23)            # 22 text rows below the tab bar, then status
    assert "NORMAL" in status and "x.py" in status and "Ln 2, Col 3" in status


def test_cursor_is_placed_after_the_gutter():
    ed = make_editor(["hello"], 0, 3)
    s = frame(ed)
    row, col = s.cursor
    assert row == 1 and s.cells[row][col][0] == "l"


def test_tab_bar_marks_modified_tab():
    ed = make_editor(["a"], filename="/tmp/a.txt")
    feed(ed, "x")
    assert "● a.txt" in frame(ed).row_text(0)


def test_visual_selection_is_highlighted():
    ed = make_editor(["abcdef"], 0, 1)
    feed(ed, "vll")
    s = frame(ed)
    selected = [c for c in range(s.cols) if s.attr_at(1, c) & 0xFF00 == s.color(COLOR_VISUAL_SELECT)]
    assert len(selected) == 3            # b, c, d (inclusive)


def test_command_line_is_drawn_while_typing():
    ed = make_editor(["a"])
    feed(ed, ":wq")
    s = frame(ed)
    assert ed.mode == "command"
    assert s.row_text(22) == ":wq"        # the prompt takes the last text row
    assert s.cursor == (22, 3)


def test_messages_pager():
    from void.ui import messages

    ed = make_editor(["a"])
    messages.reset()
    messages.error("first problem")
    feed(ed, ":messages<CR>")
    assert "first problem" in frame(ed).text()
    feed(ed, "x")                         # any key closes the pager; it isn't run
    assert ed.pager is None and ed.doc.lines == ["a"]


def test_multiline_string_is_coloured_across_lines():
    from void.config.colors import COLOR_STRING

    ed = make_editor(['x = """', "if", '"""'], filename="/tmp/x.py")
    s = frame(ed)
    col = s.row_text(2).index("if")
    assert s.attr_at(2, col) & 0xFF00 == s.color(COLOR_STRING)


# --- event loop -------------------------------------------------------------------

@pytest.fixture
def loop():
    lp = EventLoop()
    yield lp
    lp.close()


def test_timer_fires(loop):
    loop.set_timer("tick", 0.01)
    start = time.monotonic()
    assert loop.wait() == {"tick"}
    assert time.monotonic() - start < 1


def test_cancelled_timer_does_not_fire(loop):
    loop.set_timer("tick", 0.01)
    loop.set_timer("tick", None)
    assert loop.wait(max_wait=0.05) == set()


def test_wake_from_another_thread(loop):
    threading.Timer(0.02, loop.wake).start()
    assert loop.wait(max_wait=5) == {"wake"}
    assert loop.wait(max_wait=0) == set()     # the wake-up was consumed


def test_watched_fd(loop):
    r, w = os.pipe()
    try:
        loop.set_watched([r], "pipe")
        os.write(w, b"x")
        assert loop.wait(max_wait=1) == {"pipe"}
        loop.set_watched([], "pipe")
        assert loop.wait(max_wait=0) == set()
    finally:
        os.close(r)
        os.close(w)

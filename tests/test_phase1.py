"""Regression tests for Phase 1 fixes that aren't covered by conformance cases."""

import pytest

from void.core.view import Viewport
from void.headless import FakeScreen
from void.modes.editor import Editor, Tab
from void.ui import messages
from void.ui.input import Paste, is_text, read_key
from void.core.textwidth import char_width, col_to_x, display_width, render_segment, x_to_col


@pytest.fixture(autouse=True)
def _clean_messages():
    messages.reset()
    yield
    messages.reset()


def _tabs(*specs):
    ed = Editor()
    for name, modified in specs:
        t = Tab.new(name, ["x"])
        if modified:
            t.doc.insert((0, 1), "y")
        ed.add_tab(t)
    return ed


def _run(cmd, ed):
    ed.run_command(cmd)
    return "__quit__" if not ed.running else None


def test_q_refuses_when_a_background_tab_is_unsaved():
    tm = _tabs(("/tmp/a.txt", True), ("/tmp/b.txt", False))
    assert _run("q", tm) is None
    level, text = messages.current()
    assert level == "error" and "a.txt" in text


def test_q_bang_and_qa_bang_quit_anyway():
    assert _run("q!", _tabs(("/tmp/a.txt", True), ("/tmp/b.txt", False))) == "__quit__"
    assert _run("qa!", _tabs(("/tmp/a.txt", True), ("/tmp/b.txt", False))) == "__quit__"


def test_q_quits_when_everything_is_saved():
    tm = _tabs(("/tmp/a.txt", False), ("/tmp/b.txt", False))
    assert _run("q", tm) == "__quit__"


def test_wq_refuses_when_other_tabs_unsaved(tmp_path):
    a = tmp_path / "a.txt"
    tm = _tabs((str(a), True), (str(tmp_path / "b.txt"), True))
    tm.go_to_tab(0)
    assert _run("wq", tm) is None
    assert a.exists()  # the current tab was still saved
    assert "Other tabs" in messages.current()[1]


def test_tabc_refuses_unsaved_and_bang_forces():
    tm = _tabs(("/tmp/a.txt", False), ("/tmp/b.txt", True))
    _run("tabc", tm)
    assert len(tm.tabs) == 2
    _run("tabc!", tm)
    assert len(tm.tabs) == 1


def test_tabc_lands_on_a_tab_with_its_own_cursor():
    ed = _tabs(("/tmp/a.txt", False), ("/tmp/b.txt", False))
    ed.tabs[0].view.cursor.pos = (0, 1)
    ed.go_to_tab(1)
    ed.cursor.pos = (0, 0)
    _run("tabc", ed)
    assert ed.cursor.pos == (0, 1)   # each tab's view keeps its own cursor


def test_unknown_command_reports_error():
    tm = _tabs(("/tmp/a.txt", False))
    _run("frobnicate", tm)
    assert messages.current() == ("error", "Not an editor command: frobnicate")


def test_wa_saves_all_modified(tmp_path):
    tm = _tabs((str(tmp_path / "a.txt"), True), (str(tmp_path / "b.txt"), True))
    _run("wa", tm)
    assert not tm.modified_tabs()
    assert (tmp_path / "a.txt").read_text() == "xy\n"   # the modified text was written


# --- A.1 / A.2 / bracketed paste: input layer --------------------------------

def test_read_key_plain_and_special():
    s = FakeScreen(["é", "KEY_HOME"])
    assert read_key(s) == "é"
    assert read_key(s) == "KEY_HOME"


def test_read_key_bracketed_paste():
    s = FakeScreen(list("\x1b[200~hi(\r\nthere\x1b[201~"))
    k = read_key(s)
    assert isinstance(k, Paste) and k == "hi(\nthere"


def test_escape_then_key_is_not_lost():
    s = FakeScreen(["\x1b", "u"])
    assert read_key(s) == "\x1b"
    assert read_key(s) == "u"


def test_is_text():
    assert is_text("a") and is_text("\t") and is_text(Paste("x\ny"))
    assert not is_text("KEY_HOME") and not is_text("\x01") and not is_text("KEY_RESIZE")


def test_paste_in_insert_mode_is_verbatim():
    from void.headless import run_keys

    # Drive the paste through the real key reader: ESC [200~ ... ESC [201~
    seq = "\x1b[200~if x:\n(y\x1b[201~"
    r = run_keys("|", "i" + seq)
    assert r.lines == ["if x:", "(y"]  # no auto-indent, no auto-pair


# --- tabs and wide characters ------------------------------------------------

def test_char_widths():
    assert char_width("a") == 1
    assert char_width("漢") == 2
    assert char_width("😀") == 2
    assert char_width("\u0301") == 0  # combining acute


def test_tab_expansion_to_stops():
    assert display_width("\t", 4) == 4
    assert display_width("ab\t", 4) == 4
    assert display_width("abcd\t", 4) == 8
    assert col_to_x("a\tb", 2, 4) == 4


def test_x_to_col_round_trip():
    line = "a漢\tb"
    for col in range(len(line) + 1):
        assert x_to_col(line, col_to_x(line, col, 4), 4) == col


def test_render_segment_clips_wide_char_at_edge():
    # "漢" spans columns 1-2; a view starting at column 2 cuts it in half
    offset, text, _ = render_segment("a漢b", 0, 2, 10, 4)
    assert (offset, text) == (0, " b")


# --- view follows cursor (cursor is never yanked into view) -----------------

def test_scroll_moves_view_not_cursor():
    from void.core.document import Document
    from void.core.view import Cursor
    buf = Document([f"line {i}" for i in range(100)])
    w = Viewport(10, 40)
    c = Cursor(50, 0)
    w.scroll_to(buf, c)
    assert c.row == 50
    assert w.row <= 50 <= w.row + w.n_rows - 1


def test_horizontal_scroll_uses_display_columns():
    from void.core.document import Document
    from void.core.view import Cursor
    buf = Document(["\t" * 20 + "x"])
    w = Viewport(10, 30)
    c = Cursor(0, 20)
    x = w.scroll_to(buf, c, gutter=0, margin=2)
    assert x == 80
    assert w.col <= x < w.col + 30

"""Files changed outside Void: detected by stat signature, unmodified buffers
reload as one undo step, modified buffers ask, :w refuses to clobber."""

import os

import pytest

from void.config.settings import settings
from void.headless import feed
from void.modes.editor import Editor
from void.ui import messages
from void.ui.input import FOCUS_IN, FOCUS_OUT


def bump(path, text):
    """Rewrite `path` so its signature surely changes (mtime granularity)."""
    st = os.stat(path) if os.path.exists(path) else None
    path.write_text(text)
    if st is not None:
        os.utime(path, ns=(st.st_atime_ns, st.st_mtime_ns + 10**9))


def last_message():
    hist = messages.history()
    return hist[-1][1] if hist else ""


@pytest.fixture
def opened(tmp_path):
    f = tmp_path / "a.txt"
    f.write_text("one\ntwo\nthree\n")
    ed = Editor()
    assert ed.open_file(str(f)) is not None
    return ed, f


def test_unchanged_file_is_quiet(opened):
    ed, f = opened
    assert ed.check_external() is False
    assert messages.history() == []


def test_touch_with_same_text_is_not_a_change(opened):
    ed, f = opened
    bump(f, "one\ntwo\nthree\n")
    assert ed.check_external() is False
    assert ed.doc.lines == ["one", "two", "three"] and not ed.doc.modified
    assert ed.active_tab.disk == (os.stat(f).st_mtime_ns, os.stat(f).st_size,
                                  os.stat(f).st_ino, os.stat(f).st_dev)


def test_unmodified_buffer_reloads_as_one_undo_step(opened):
    ed, f = opened
    feed(ed, "jl")
    bump(f, "one\nTWO\nthree\nfour\n")
    assert ed.check_external() is True
    assert ed.doc.lines == ["one", "TWO", "three", "four"]
    assert not ed.doc.modified
    assert ed.cursor.pos == (1, 1)                     # cursor stays put (Vim)
    assert "reloaded" in last_message()
    feed(ed, "u")
    assert ed.doc.lines == ["one", "two", "three"]
    assert ed.doc.modified                             # the old text is no longer on disk


@pytest.mark.parametrize("new", [
    "", "x\n", "one\n", "three\n", "zero\none\ntwo\nthree\n", "one\ntwo\nthree\nfour\n",
    "one\nthree\n", "one\ntwo\n", "two\nthree\n", "a\nb\nc\nd\ne\n", "one\ntwo\nthree",
])
def test_reload_matches_disk_for_any_change(opened, new):
    ed, f = opened
    bump(f, new)
    ed.check_external()
    from void.core.fileio import load_file
    lines, _ = load_file(str(f))
    assert ed.doc.lines == lines
    feed(ed, "u")
    assert ed.doc.lines == ["one", "two", "three"]


def test_autoread_off_asks_even_when_unmodified(opened, monkeypatch):
    monkeypatch.setitem(settings, "autoread", False)
    ed, f = opened
    bump(f, "changed\n")
    ed.check_external()
    assert ed.file_prompt is ed.active_tab
    assert ed.doc.lines == ["one", "two", "three"]


def test_modified_buffer_asks_and_l_loads(opened):
    ed, f = opened
    feed(ed, "ddix<Esc>")
    bump(f, "disk\n")
    ed.check_external()
    assert ed.file_prompt is ed.active_tab
    assert "[l]oad" in last_message()
    feed(ed, "j")                                      # other keys repeat the question
    assert ed.file_prompt is not None and ed.doc.lines[0] == "xtwo"
    feed(ed, "l")
    assert ed.file_prompt is None
    assert ed.doc.lines == ["disk"] and not ed.doc.modified
    feed(ed, "u")
    assert ed.doc.lines == ["xtwo", "three"]           # your edits come back with u


def test_modified_buffer_keep_then_w_overwrites(opened):
    ed, f = opened
    feed(ed, "ddix<Esc>")
    bump(f, "disk\n")
    ed.check_external()
    feed(ed, "k")
    assert ed.file_prompt is None and ed.doc.lines == ["xtwo", "three"]
    assert ed.check_external() is False                # not asked again
    feed(ed, ":w<CR>")
    assert f.read_text() == "xtwo\nthree\n"


def test_w_refuses_to_clobber_an_unseen_change(opened):
    ed, f = opened
    feed(ed, "x")
    bump(f, "disk\n")
    feed(ed, ":w<CR>")                                 # change not noticed yet
    assert f.read_text() == "disk\n"
    assert "changed on disk" in last_message()
    feed(ed, ":w!<CR>")
    assert f.read_text() == "ne\ntwo\nthree\n"
    assert not ed.doc.modified


def test_own_save_is_not_an_external_change(opened):
    ed, f = opened
    feed(ed, "x:w<CR>")
    assert ed.check_external() is False
    feed(ed, "x:w<CR>")
    assert f.read_text() == "e\ntwo\nthree\n"


def test_deleted_file_is_reported_once_and_buffer_kept(opened):
    ed, f = opened
    f.unlink()
    assert ed.check_external() is True
    assert "deleted" in last_message()
    assert ed.doc.lines == ["one", "two", "three"]
    assert ed.check_external() is False                # reported once
    feed(ed, ":w<CR>")
    assert f.read_text() == "one\ntwo\nthree\n"        # :w writes it again


def test_new_file_created_outside_is_loaded(tmp_path):
    f = tmp_path / "new.txt"
    ed = Editor()
    ed.open_file(str(f))
    f.write_text("made elsewhere\n")
    ed.check_external()
    assert ed.doc.lines == ["made elsewhere"]


def test_not_checked_while_typing(opened):
    ed, f = opened
    feed(ed, "A!")                                     # insert mode
    bump(f, "disk\n")
    assert ed.check_external() is False
    feed(ed, "<Esc>")
    assert ed.check_external() is True and ed.file_prompt is not None


def test_focus_in_key_checks_all_tabs(tmp_path):
    a, b = tmp_path / "a.txt", tmp_path / "b.txt"
    a.write_text("a\n")
    b.write_text("b\n")
    ed = Editor()
    ed.open_file(str(a))
    ed.open_file(str(b))
    bump(a, "A\n")
    ed.handle_key(FOCUS_OUT)
    assert ed.tabs[0].doc.lines == ["a"]
    ed.handle_key(FOCUS_IN)
    assert ed.tabs[0].doc.lines == ["A"]
    assert ed.mode == "normal" and ed.last_change is None   # focus is not an edit


def test_tab_switch_checks_the_entered_tab(tmp_path):
    a, b = tmp_path / "a.txt", tmp_path / "b.txt"
    a.write_text("a\n")
    b.write_text("b\n")
    ed = Editor()
    ed.open_file(str(a))
    ed.open_file(str(b))
    bump(a, "A\n")
    feed(ed, ":tabp<CR>")
    assert ed.doc.lines == ["A"]


def test_edit_reloads_and_bang_discards(opened):
    ed, f = opened
    feed(ed, "x:e<CR>")
    assert "unsaved changes" in last_message() and ed.doc.lines[0] == "ne"
    feed(ed, ":e!<CR>")
    assert ed.doc.lines[0] == "one" and not ed.doc.modified
    feed(ed, "u")
    assert ed.doc.lines[0] == "ne"


def test_checktime(opened):
    ed, f = opened
    feed(ed, ":checktime<CR>")
    assert "No files changed" in last_message()
    bump(f, "new\n")
    feed(ed, ":checkt<CR>")
    assert ed.doc.lines == ["new"]


def test_reload_resets_the_crash_journal(opened):
    ed, f = opened
    assert ed.active_tab.journal is not None           # on by default
    bump(f, "disk\n")
    ed.check_external()
    feed(ed, "x")
    from void.core import swap
    entries = swap.read_journal(swap.journal_path(ed.active_tab.filename))[1]
    assert len(entries) == 1                           # journal starts from the reloaded text


def test_focus_escape_sequences_are_parsed():
    from void.ui.input import read_key

    class Fake:
        def __init__(self, keys):
            self.keys = list(keys)

        def timeout(self, ms):
            pass

        def get_wch(self):
            if not self.keys:
                import curses
                raise curses.error
            return self.keys.pop(0)

    assert read_key(Fake("\x1b[I")) == FOCUS_IN
    assert read_key(Fake("\x1b[O")) == FOCUS_OUT

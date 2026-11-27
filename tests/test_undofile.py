"""Persistent undo (void.core.undofile): opt-in, owner-only, capped, discarded
when the file changed outside Void, never for sensitive files."""

import json
import os
import stat
import time

import pytest

from void.config.settings import settings
from void.core import state, undofile
from void.headless import feed
from void.modes.editor import Editor


@pytest.fixture
def state_dir(tmp_path, monkeypatch):
    d = tmp_path / "state" / "void"
    monkeypatch.setattr(state, "STATE_DIR", str(d))
    return d


@pytest.fixture
def undo_on(state_dir, monkeypatch):
    monkeypatch.setitem(settings, "persistent_undo", True)
    return state_dir / "undo"


def session(path, keys):
    ed = Editor()
    assert ed.open_file(str(path)) is not None
    feed(ed, keys)
    return ed


def test_off_by_default_writes_nothing(state_dir, tmp_path):
    assert settings["persistent_undo"] is False
    f = tmp_path / "a.txt"
    f.write_text("one\n")
    session(f, "ddix<Esc>:w<CR>")
    assert not (state_dir / "undo").exists()
    ed = session(f, "u")
    assert ed.doc.lines == ["x"]                  # nothing to undo in a new session


def test_history_survives_reopening(undo_on, tmp_path):
    f = tmp_path / "a.txt"
    f.write_text("one\ntwo\n")
    session(f, "ddAX<Esc>:w<CR>:q<CR>")
    assert f.read_text() == "twoX\n"
    ed = session(f, "")
    assert not ed.doc.modified
    feed(ed, "u")
    assert ed.doc.lines == ["two"] and ed.doc.modified
    feed(ed, "u")
    assert ed.doc.lines == ["one", "two"]
    feed(ed, "<C-r><C-r>")
    assert ed.doc.lines == ["twoX"] and not ed.doc.modified


def test_branches_and_substitute_blocks_round_trip(undo_on, tmp_path):
    f = tmp_path / "a.txt"
    f.write_text("aa\nab\nac\n")
    session(f, "xuddu/a/Z/g<CR>:w<CR>")         # a branch, then a LineBlock step
    ed = session(f, "")
    assert ed.doc.lines == ["ZZ", "Zb", "Zc"]
    feed(ed, "u")
    assert ed.doc.lines == ["aa", "ab", "ac"]
    assert len(ed.doc.current.children) == 3     # x, dd and the substitute branches


def test_files_are_owner_only(undo_on, tmp_path):
    f = tmp_path / "plans.txt"
    f.write_text("one\n")
    session(f, "x:w<CR>")
    [file] = list(undo_on.iterdir())
    assert "plans" not in file.name
    assert stat.S_IMODE(os.stat(undo_on).st_mode) == 0o700
    assert stat.S_IMODE(os.stat(file).st_mode) == 0o600


def test_external_change_discards_the_history(undo_on, tmp_path):
    f = tmp_path / "a.txt"
    f.write_text("one\n")
    session(f, "x:w<CR>")
    f.write_text("changed elsewhere\n")
    ed = session(f, "u")
    assert ed.doc.lines == ["changed elsewhere"]
    assert list(undo_on.iterdir()) == []         # and the stale history is gone


def test_same_text_but_touched_file_is_discarded(undo_on, tmp_path):
    f = tmp_path / "a.txt"
    f.write_text("one\n")
    session(f, "x:w<CR>")
    later = time.time() + 5
    os.utime(f, (later, later))
    ed = session(f, "u")
    assert ed.doc.lines == ["ne"]


def test_history_is_capped(undo_on, tmp_path, monkeypatch):
    monkeypatch.setitem(settings, "persistent_undo_max_steps", 2)
    f = tmp_path / "a.txt"
    f.write_text("abcdef\n")
    session(f, "xxxx:w<CR>")
    ed = session(f, "uuuuu")
    assert ed.doc.lines == ["cdef"]              # only two steps came back


@pytest.mark.parametrize("name", [".env", "prod.pem", "secrets.yaml"])
def test_sensitive_files_never_get_a_history(undo_on, tmp_path, name):
    f = tmp_path / name
    f.write_text("TOKEN=abc\n")
    session(f, "x:w<CR>")
    assert not undo_on.exists() or list(undo_on.iterdir()) == []


def test_corrupt_history_is_ignored_and_removed(undo_on, tmp_path):
    f = tmp_path / "a.txt"
    f.write_text("one\n")
    session(f, "x:w<CR>")
    [file] = list(undo_on.iterdir())
    file.write_text("{not json")
    ed = session(f, "u")
    assert ed.doc.lines == ["ne"] and not file.exists()


def test_history_for_another_path_is_rejected(undo_on, tmp_path):
    f = tmp_path / "a.txt"
    f.write_text("one\n")
    session(f, "x:w<CR>")
    [file] = list(undo_on.iterdir())
    data = json.loads(file.read_text())
    data["path"] = "/somewhere/else"
    file.write_text(json.dumps(data))
    ed = session(f, "u")
    assert ed.doc.lines == ["ne"]


def test_old_histories_are_cleaned_up(state_dir):
    d = state_dir / "undo"
    d.mkdir(parents=True)
    old, new = d / "old.json", d / "new.json"
    old.write_text("{}")
    new.write_text("{}")
    month_ago = time.time() - 40 * 86400
    os.utime(old, (month_ago, month_ago))
    undofile.cleanup(30)
    assert not old.exists() and new.exists()


def test_undo_after_reopen_then_new_edit_keeps_working(undo_on, tmp_path):
    f = tmp_path / "a.txt"
    f.write_text("abc\n")
    session(f, "x:w<CR>")
    ed = session(f, "uix<Esc>uu<C-r>")
    assert ed.doc.lines == ["xabc"]

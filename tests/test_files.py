"""File load/save and tab lookup, including the Part A.4 / A.5 / A.9 fixes."""

import os

import pytest

from void.core.document import Document
from void.modes.editor import Editor, Tab, save


def Buffer(lines):
    return Document(lines)


def _open(path):
    ed = Editor()
    tab = ed.open_file(str(path))
    return ed, tab


def test_round_trip_plain_lf_file(tmp_path):
    p = tmp_path / "a.txt"
    p.write_bytes(b"one\ntwo\n")
    _, tab = _open(p)
    assert tab.doc.lines == ["one", "two"]
    save(str(p), tab.doc, tab.fmt)
    assert p.read_bytes() == b"one\ntwo\n"


def test_missing_file_opens_empty_buffer(tmp_path):
    _, tab = _open(tmp_path / "new.txt")
    assert tab.doc.lines == [""]


def test_save_refuses_unnamed_buffer():
    assert save("[new]", Buffer(["x"])) is False


def test_find_tab_exact_path():
    ed = Editor()
    ed.add_tab(Tab.new("/tmp/x.txt"))
    assert ed.find_tab("/tmp/x.txt") == 0


def test_crlf_preserved(tmp_path):
    p = tmp_path / "crlf.txt"
    p.write_bytes(b"one\r\ntwo\r\n")
    _, tab = _open(p)
    save(str(p), tab.doc, tab.fmt)
    assert p.read_bytes() == b"one\r\ntwo\r\n"


def test_form_feed_preserved(tmp_path):
    p = tmp_path / "ff.txt"
    p.write_bytes(b"a\x0cb\n")
    _, tab = _open(p)
    save(str(p), tab.doc, tab.fmt)
    assert p.read_bytes() == b"a\x0cb\n"


def test_missing_final_newline_preserved(tmp_path):
    p = tmp_path / "nonl.txt"
    p.write_bytes(b"abc")
    _, tab = _open(p)
    save(str(p), tab.doc, tab.fmt)
    assert p.read_bytes() == b"abc"


def test_open_directory_does_not_crash(tmp_path):
    _open(tmp_path)


def test_open_non_utf8_does_not_crash(tmp_path):
    p = tmp_path / "latin1.txt"
    p.write_bytes("caf\xe9\n".encode("latin-1"))
    _open(p)


def test_save_into_missing_directory_reports_failure(tmp_path):
    assert save(str(tmp_path / "nope" / "x.txt"), Buffer(["x"])) is False


def test_failed_save_keeps_original_contents(tmp_path, monkeypatch):
    p = tmp_path / "keep.txt"
    p.write_bytes(b"original\n")
    import void.core.fileio as fileio

    real_fdopen = fileio.os.fdopen

    class FailingWrite:
        def __init__(self, f):
            self.f = f

        def __enter__(self):
            return self

        def __exit__(self, *exc):
            self.f.close()

        def write(self, _data):
            raise OSError(28, "No space left on device")

    monkeypatch.setattr(fileio.os, "fdopen", lambda fd, mode: FailingWrite(real_fdopen(fd, mode)))
    assert save(str(p), Buffer(["new"])) is False
    assert p.read_bytes() == b"original\n"
    assert [f.name for f in tmp_path.iterdir()] == ["keep.txt"]  # temp file cleaned up


def test_find_tab_normalises_paths(tmp_path, monkeypatch):
    p = tmp_path / "x.txt"
    p.write_text("x\n")
    monkeypatch.chdir(tmp_path)
    tm, _ = _open("x.txt")
    assert tm.find_tab(os.path.join(str(tmp_path), "x.txt")) == 0


# -- :w NAME (P3) ------------------------------------------------------------------

def test_w_name_on_named_buffer_writes_a_copy(tmp_path):
    from void.headless import feed
    p = tmp_path / "a.txt"
    p.write_bytes(b"one\n")
    ed, tab = _open(p)
    feed(ed, "xx")                       # modified, unsaved
    copy = tmp_path / "b.txt"
    feed(ed, f":w {copy}<CR>")
    assert copy.read_bytes() == b"e\n"
    assert p.read_bytes() == b"one\n"    # own file untouched
    assert tab.filename == str(p)        # buffer keeps its name ...
    assert tab.modified                  # ... and its modified state (Vim)


def test_w_name_on_unnamed_buffer_takes_the_name(tmp_path):
    from void.headless import feed, make_editor
    ed = make_editor(["hello"])
    target = tmp_path / "new.txt"
    feed(ed, f":w {target}<CR>")
    assert target.read_bytes() == b"hello\n"
    assert ed.tabs[0].filename == str(target)
    assert not ed.tabs[0].modified


def test_bom_with_invalid_utf8_falls_back_to_latin1(tmp_path):
    # used to raise UnicodeDecodeError (crash) instead of reading latin-1
    from void.core.fileio import load_file, save_file
    p = tmp_path / "bom-latin1.txt"
    data = b"\xef\xbb\xbfcaf\xe9\n"
    p.write_bytes(data)
    lines, fmt = load_file(str(p))
    assert fmt.encoding == "latin-1"
    assert lines == ["\xef\xbb\xbfcaf\xe9"]
    save_file(str(p), lines, fmt)
    assert p.read_bytes() == data

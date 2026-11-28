"""Crash-recovery journal (void.core.swap): on by default (can be turned off), owner-only,
cleaned up, skips sensitive files, and replays edits exactly."""

import json
import os
import random
import stat
import time

import pytest

from void.config.settings import settings
from void.core import state, swap
from void.headless import feed
from void.modes.editor import Editor
from void.ui import messages


@pytest.fixture
def state_dir(tmp_path, monkeypatch):
    d = tmp_path / "state" / "void"
    monkeypatch.setattr(state, "STATE_DIR", str(d))
    return d


@pytest.fixture
def journal_on(state_dir, monkeypatch):
    monkeypatch.setitem(settings, "swap_journal", True)
    return state_dir / "swap"


def open_editor(path):
    ed = Editor()
    assert ed.open_file(str(path)) is not None
    return ed


def journals(swap_dir):
    return sorted(p.name for p in swap_dir.glob("*.jsonl")) if swap_dir.exists() else []


def errors():
    return [t for level, t in messages.history() if level == "error"]


def test_on_by_default(state_dir, tmp_path):
    from void.config.settings import DEFAULTS
    assert DEFAULTS["swap_journal"] is True and settings["swap_journal"] is True
    f = tmp_path / "a.txt"
    f.write_text("hello\n")
    ed = open_editor(f)
    feed(ed, "x")
    assert len(journals(state_dir / "swap")) == 1
    feed(ed, ":w<CR>")
    assert journals(state_dir / "swap") == []         # deleted on save


def test_off_writes_nothing(state_dir, tmp_path, monkeypatch):
    monkeypatch.setitem(settings, "swap_journal", False)
    f = tmp_path / "a.txt"
    f.write_text("hello\n")
    ed = open_editor(f)
    feed(ed, "ddix<Esc>")
    assert not state_dir.exists()


def test_journal_is_owner_only_and_hides_the_path(journal_on, tmp_path):
    f = tmp_path / "plans.txt"
    f.write_text("hello\n")
    ed = open_editor(f)
    assert journals(journal_on) == []                # nothing until the first edit
    feed(ed, "x")
    [name] = journals(journal_on)
    assert "plans" not in name
    assert stat.S_IMODE(os.stat(journal_on).st_mode) == 0o700
    assert stat.S_IMODE(os.stat(journal_on / name).st_mode) == 0o600


def test_save_and_quit_delete_the_journal(journal_on, tmp_path):
    f = tmp_path / "a.txt"
    f.write_text("hello\n")
    ed = open_editor(f)
    feed(ed, "x")
    assert journals(journal_on)
    feed(ed, ":w<CR>")
    assert journals(journal_on) == []
    feed(ed, "x")
    assert journals(journal_on)
    feed(ed, ":q!<CR>")
    assert journals(journal_on) == [] and not ed.running


def test_closing_a_tab_deletes_its_journal(journal_on, tmp_path):
    a, b = tmp_path / "a.txt", tmp_path / "b.txt"
    a.write_text("a\n")
    b.write_text("b\n")
    ed = open_editor(a)
    ed.open_file(str(b))
    feed(ed, "x:tabc!<CR>")
    assert journals(journal_on) == []


def crash_and_reopen(path, keys):
    """Edit `path` with `keys`, 'crash' (no clean exit), reopen it in a new editor."""
    ed = open_editor(path)
    feed(ed, keys)
    crashed = list(ed.doc.lines)
    messages.reset()
    return crashed, open_editor(path)


def test_recover_restores_the_crashed_buffer(journal_on, tmp_path):
    f = tmp_path / "a.txt"
    f.write_text("one\ntwo\nthree\nfour\n")
    keys = "ddjAX<Esc>oline<CR>more<Esc>uggJ/o/0/g<CR>u<C-r>"
    crashed, ed = crash_and_reopen(f, keys)
    assert crashed != ["one", "two", "three", "four"]
    assert any(":recover" in e for e in errors())
    assert ed.doc.lines == ["one", "two", "three", "four"]   # nothing applied unasked
    feed(ed, ":recover<CR>")
    assert ed.doc.lines == crashed and ed.doc.modified
    feed(ed, "u")                                            # one undo step
    assert ed.doc.lines == ["one", "two", "three", "four"]
    assert not any(n.endswith(".recover.jsonl") for n in journals(journal_on))


def test_discard_deletes_the_leftover(journal_on, tmp_path):
    f = tmp_path / "a.txt"
    f.write_text("one\n")
    _, ed = crash_and_reopen(f, "x")
    feed(ed, ":discard<CR>")
    assert ed.doc.lines == ["one"]
    assert journals(journal_on) == []
    feed(ed, ":recover<CR>")
    assert any("Nothing to recover" in e for e in errors())


def test_file_changed_after_the_crash_refuses_to_recover(journal_on, tmp_path):
    f = tmp_path / "a.txt"
    f.write_text("one\ntwo\n")
    ed = open_editor(f)
    feed(ed, "dd")
    f.write_text("someone else's\nversion\n")
    ed2 = open_editor(f)
    feed(ed2, ":recover<CR>")
    assert ed2.doc.lines == ["someone else's", "version"] and not ed2.doc.modified
    assert any("changed on disk" in e for e in errors())


def test_same_size_change_after_the_crash_is_caught(journal_on, tmp_path):
    f = tmp_path / "a.txt"
    f.write_text("one\ntwo\n")
    ed = open_editor(f)
    feed(ed, "dd")
    header = json.loads(open(swap.journal_path(ed.doc.path)).readline())
    assert "disk" in header and "base" not in header        # one stat, no text hash
    st = os.stat(f)
    f.write_text("ONE\nTWO\n")                               # same size
    os.utime(f, ns=(st.st_atime_ns, st.st_mtime_ns + 1000))
    ed2 = open_editor(f)
    feed(ed2, ":recover<CR>")
    assert ed2.doc.lines == ["ONE", "TWO"]
    assert any("changed on disk" in e for e in errors())


def test_recover_refuses_an_edited_buffer(journal_on, tmp_path):
    f = tmp_path / "a.txt"
    f.write_text("one\ntwo\n")
    _, ed = crash_and_reopen(f, "dd")
    feed(ed, "x:recover<CR>")
    assert ed.doc.lines == ["ne", "two"]
    assert any("no longer applies" in e for e in errors())


def test_older_journal_with_a_text_hash_still_recovers(state_dir, tmp_path):
    from void.core.document import Document
    doc = Document(["a", "b"], path=str(tmp_path / "old.txt"))
    file = tmp_path / "j.jsonl"
    file.write_text(json.dumps({"void_swap": 1, "path": doc.path, "pid": 1,
                                "base": swap.text_hash(["a", "b"])}) + "\n"
                    + json.dumps(["e", 0, 0, 0, 1, "X"]) + "\n")
    assert swap.recover(doc, str(file)) == 1
    assert doc.lines == ["X", "b"]


@pytest.mark.parametrize("name", [".env", "id_rsa", "db.key", "top_secret.md"])
def test_sensitive_files_are_never_journaled(journal_on, tmp_path, name):
    f = tmp_path / name
    f.write_text("API_KEY=hunter2\n")
    ed = open_editor(f)
    feed(ed, "xix<Esc>")
    assert journals(journal_on) == []


def test_unnamed_buffer_is_journaled_once_named(journal_on, tmp_path):
    ed = Editor()
    from void.modes.editor import Tab
    ed.add_tab(Tab.new())
    feed(ed, "ihi<Esc>")
    assert journals(journal_on) == []
    feed(ed, f":w {tmp_path / 'new.txt'}<CR>x")
    assert len(journals(journal_on)) == 1


def test_saveas_moves_the_journal_to_the_new_name(journal_on, tmp_path):
    f = tmp_path / "a.txt"
    f.write_text("one\n")
    ed = open_editor(f)
    feed(ed, "x")
    old = journals(journal_on)
    feed(ed, f":saveas {tmp_path / 'b.txt'}<CR>x")
    assert journals(journal_on) != old and len(journals(journal_on)) == 1


def test_file_open_in_another_running_void_is_not_journaled(journal_on, tmp_path):
    f = tmp_path / "a.txt"
    f.write_text("one\n")
    file = swap.journal_path(str(f))
    os.makedirs(os.path.dirname(file), exist_ok=True)
    with open(file, "w") as fh:
        fh.write(json.dumps({"void_swap": 1, "path": str(f), "pid": os.getppid(),
                             "base": "x"}) + "\n")
    ed = open_editor(f)
    feed(ed, "x")
    assert any("open in another Void" in e for e in errors())
    assert ed.active_tab.journal is None
    with open(file) as fh:                        # the other session's journal is untouched
        assert json.loads(fh.readline())["pid"] == os.getppid()


def test_after_a_failed_write_the_journal_restarts_as_a_snapshot(journal_on, tmp_path,
                                                                 monkeypatch):
    f = tmp_path / "a.txt"
    f.write_text("one\ntwo\nthree\n")
    ed = open_editor(f)
    feed(ed, "x")                                  # journal open: header + one edit
    real_write = os.write
    fail = {"on": True}

    def flaky(fd, data):
        if fail["on"]:
            fail["on"] = False
            raise OSError(28, "No space left on device")
        return real_write(fd, data)

    monkeypatch.setattr(swap.os, "write", flaky)
    feed(ed, "jx")                                 # this write fails
    feed(ed, "jx")                                 # disk back: must not log only this one
    want = list(ed.doc.lines)
    messages.reset()
    ed2 = open_editor(f)
    feed(ed2, ":recover<CR>")
    assert ed2.doc.lines == want


def test_second_crash_keeps_the_first_crashs_unrecovered_changes(journal_on, tmp_path):
    f = tmp_path / "a.txt"
    f.write_text("hello\n")
    _, ed2 = crash_and_reopen(f, "x")              # crash 1 -> .recover, ignored
    feed(ed2, "Aworld<Esc>")                       # crash 2
    second = list(ed2.doc.lines)
    messages.reset()
    ed3 = open_editor(f)
    assert any("earlier crash were kept in" in e for e in errors())
    older = [n for n in journals(journal_on) if ".recover-" in n]
    assert len(older) == 1
    feed(ed3, ":recover<CR>")
    assert ed3.doc.lines == second
    _, entries = swap.read_journal(str(journal_on / older[0]))
    assert len(entries) == 1                       # crash 1's edit is still there


def test_torn_last_line_is_ignored(journal_on, tmp_path):
    f = tmp_path / "a.txt"
    f.write_text("abc\n")
    ed = open_editor(f)
    feed(ed, "xx")
    with open(swap.journal_path(str(f)), "a") as fh:
        fh.write('["e", 0, 0, 0')                 # the crash cut this one short
    messages.reset()
    ed2 = open_editor(f)
    feed(ed2, ":recover<CR>")
    assert ed2.doc.lines == ["c"]


def test_compaction_keeps_recovery_working(state_dir, tmp_path):
    from void.core.document import Document
    doc = Document(["start"], path=str(tmp_path / "big.txt"))
    j = swap.Journal(doc, max_bytes=200)
    for i in range(40):
        doc.insert((0, 0), f"chunk {i} ")
    header, entries = swap.read_journal(j.file)
    assert "snap" in header and len(entries) < 40
    fresh = Document(["something else entirely"], path=doc.path)
    swap.recover(fresh, j.file)
    assert fresh.lines == doc.lines


def test_random_edits_replay_exactly(state_dir, tmp_path):
    from void.core.document import Document
    rng = random.Random(7)
    base = [f"line {i} text" for i in range(20)]
    doc = Document(list(base), path=str(tmp_path / "r.txt"))
    j = swap.Journal(doc)
    for _ in range(300):
        r1 = rng.randrange(len(doc))
        c1 = rng.randrange(len(doc[r1]) + 1)
        r2 = min(r1 + rng.choice((0, 0, 1)), doc.bottom)
        c2 = rng.randrange(len(doc[r2]) + 1) if r2 > r1 else rng.randrange(c1, len(doc[r1]) + 1)
        doc.replace((r1, c1), (r2, c2), rng.choice(("", "x", "ab\ncd", "\n", "zz")))
        if rng.random() < 0.1:
            doc.undo()
        if rng.random() < 0.05:
            doc.replace_lines([0, doc.bottom], ["first!", "last!"])
    fresh = Document(list(base), path=doc.path)
    swap.recover(fresh, j.file)
    assert fresh.lines == doc.lines


def test_cleanup_deletes_only_old_leftovers(state_dir):
    d = state_dir / "swap"
    d.mkdir(parents=True)
    old, new = d / "old.recover.jsonl", d / "new.recover.jsonl"
    old.write_text("{}\n")
    new.write_text("{}\n")
    week_ago = time.time() - 8 * 86400
    os.utime(old, (week_ago, week_ago))
    swap.cleanup(7)
    assert not old.exists() and new.exists()


def test_bad_swap_settings_are_reported(tmp_path):
    from void.config.settings import config_errors, load_config
    cfg = tmp_path / "config.toml"
    cfg.write_text("swap_journal = 1\nswap_max_mb = 0\n")
    loaded = load_config(str(cfg))
    assert loaded["swap_journal"] is True and loaded["swap_max_mb"] == 32
    assert len(config_errors) == 2

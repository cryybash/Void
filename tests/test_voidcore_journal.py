"""The crash journal and persistent undo are shared by the two builds: a
journal left by a crashed Python Void is recovered by the Nim Void and the
other way round, and an undo history saved by one is restored by the other.
Same file names (sha256 of the path), same JSON formats.

Drives voidcore/tests/journal_cli.nim. Skipped when `nim` is not installed,
unless VOIDCORE_REQUIRE_NIM=1 (CI).
"""

import json
import os
import pwd
import random
import shutil
import subprocess
from pathlib import Path

import pytest

from void.config.settings import settings
from void.core import state
from void.headless import feed
from void.modes.editor import Editor

ROOT = Path(__file__).resolve().parent.parent
CORE = ROOT / "voidcore"

if shutil.which("nim") is None:
    if os.environ.get("VOIDCORE_REQUIRE_NIM") == "1":
        raise RuntimeError("nim not found but VOIDCORE_REQUIRE_NIM=1")
    pytest.skip("nim not installed", allow_module_level=True)

_ENV = {**os.environ, "HOME": pwd.getpwuid(os.getuid()).pw_dir}   # choosenim's toolchain

KEYS = ["x", "dd", "p", "u", "<C-r>", "oab c<Esc>", "Ixy<Esc>", ":%s/a/AA/g<CR>", "J",
        "j", "k", "w", "~", "rZ", "yyP", ":2,3d<CR>", "Aé\U0001F600 \"q\\<Esc>",
        "O\t<Esc>"]
START = "alpha beta\ngamma\n\tdelta a\nend\n"


@pytest.fixture(scope="module")
def cli(tmp_path_factory):
    out = tmp_path_factory.mktemp("voidcore-journal")
    subprocess.run(
        ["nim", "c", "-d:release", "--hints:off", "--warnings:off",
         f"--nimcache:{out / 'cache'}", f"--out:{out / 'journal_cli'}", "tests/journal_cli.nim"],
        cwd=CORE, check=True, capture_output=True, env=_ENV)
    return out / "journal_cli"


@pytest.fixture
def state_home(tmp_path, monkeypatch):
    home = tmp_path / "state"
    monkeypatch.setattr(state, "STATE_DIR", str(home / "void"))
    monkeypatch.setitem(settings, "swap_journal", True)
    return home


def run_nim(cli, state_home, path, *keys, undo=False, max_steps=None, swap_mb=None):
    args = [str(cli)]
    if swap_mb is not None:
        args += ["--swap-mb", str(swap_mb)]
    if undo:
        args.append("--undo")
    if max_steps is not None:
        args += ["--max-steps", str(max_steps)]
    env = {**os.environ, "XDG_STATE_HOME": str(state_home)}
    res = subprocess.run([*args, str(path), *keys], capture_output=True, text=True,
                         env=env, check=True)
    return [json.loads(line) for line in res.stdout.splitlines()]


def py_editor(path):
    ed = Editor()
    assert ed.open_file(str(path)) is not None
    return ed


def py_text(ed):
    return "\n".join(ed.active_tab.doc.lines)


def pretend_crashed(state_home):
    """Give the journals a dead owner, as if this (still running) Void crashed."""
    child = subprocess.Popen(["true"])
    child.wait()
    for p in (state_home / "void" / "swap").glob("*.jsonl"):
        lines = p.read_text(encoding="utf-8").split("\n")
        header = json.loads(lines[0])
        header["pid"] = child.pid
        lines[0] = json.dumps(header, ensure_ascii=False, separators=(",", ":"))
        p.write_text("\n".join(lines), encoding="utf-8")


def session(rng):
    return "".join(rng.choice(KEYS) for _ in range(30))


@pytest.mark.parametrize("seed", range(12))
def test_python_crash_recovered_by_nim(cli, state_home, tmp_path, seed):
    f = tmp_path / "a.txt"
    f.write_text(START)
    ed = py_editor(f)                         # "crashes": never quits
    feed(ed, session(random.Random(seed)))
    want = py_text(ed)
    journaled = any((state_home / "void" / "swap").glob("*.jsonl"))
    pretend_crashed(state_home)
    out = run_nim(cli, state_home, f, ":recover<CR>")
    if journaled:
        assert out[-1]["text"] == want, out[-1]["message"]
        assert want != START.rstrip("\n")
    else:
        assert want == START.rstrip("\n")


@pytest.mark.parametrize("seed", range(12))
def test_nim_crash_recovered_by_python(cli, state_home, tmp_path, seed):
    f = tmp_path / "a.txt"
    f.write_text(START)
    out = run_nim(cli, state_home, f, session(random.Random(100 + seed)))
    want = out[-1]["text"]
    ed = py_editor(f)
    tab = ed.active_tab
    assert tab is not None
    if tab.recover_file is None:   # nothing was edited
        assert want == START.rstrip("\n")
        return
    feed(ed, ":recover<CR>")
    assert py_text(ed) == want


def test_nim_snapshot_journal_recovered_by_python(cli, state_home, tmp_path):
    f = tmp_path / "big.txt"
    f.write_text("".join(f'row {i} alpha "q" \\ \u00e9 end\n' for i in range(40_000)))
    out = run_nim(cli, state_home, f, "x:%s/a/A/g<CR>", "Gonew<Esc>", swap_mb=1)
    journal = next((state_home / "void" / "swap").glob("*.jsonl"))
    header = json.loads(journal.read_text(encoding="utf-8").split("\n")[0])
    assert "snap" in header and header["void_swap"] == 1
    ed = py_editor(f)
    feed(ed, ":recover<CR>")
    assert py_text(ed) == out[-1]["text"]


def test_journal_files_have_the_same_name(cli, state_home, tmp_path):
    f = tmp_path / "a.txt"
    f.write_text("x\n")
    run_nim(cli, state_home, f, "x")
    nim_names = sorted(p.name for p in (state_home / "void" / "swap").iterdir())
    shutil.rmtree(state_home / "void" / "swap")
    ed = py_editor(f)
    feed(ed, "x")
    py_names = sorted(p.name for p in (state_home / "void" / "swap").iterdir())
    assert nim_names == py_names and len(nim_names) == 1


@pytest.mark.parametrize("seed", range(8))
def test_undo_history_saved_by_python_restored_by_nim(cli, state_home, tmp_path,
                                                       monkeypatch, seed):
    monkeypatch.setitem(settings, "persistent_undo", True)
    f = tmp_path / "a.txt"
    f.write_text(START)
    rng = random.Random(200 + seed)
    ed = py_editor(f)
    feed(ed, session(rng) + ":w<CR>")
    feed(ed, ":q!<CR>")
    walk = ["u"] * 12 + ["<C-r>"] * 5 + ["u", "ihi<Esc>", "u"]
    py = py_editor(f)
    want = []
    for k in walk:
        feed(py, k)
        want.append(py_text(py))
    feed(py, ":q!<CR>")
    got = [o["text"] for o in run_nim(cli, state_home, f, *walk, undo=True)]
    assert got == want
    assert len(set(want)) >= 4      # the history really came back (several undo states)


@pytest.mark.parametrize("seed", range(8))
def test_undo_history_saved_by_nim_restored_by_python(cli, state_home, tmp_path,
                                                       monkeypatch, seed):
    monkeypatch.setitem(settings, "persistent_undo", True)
    f = tmp_path / "a.txt"
    f.write_text(START)
    rng = random.Random(300 + seed)
    run_nim(cli, state_home, f, session(rng) + ":w<CR>", ":q!<CR>", undo=True)
    walk = ["u"] * 12 + ["<C-r>"] * 5 + ["u", "ihi<Esc>", "u"]
    got = [o["text"] for o in run_nim(cli, state_home, f, *walk, undo=True)]
    # the Nim run above rewrote nothing (no :w), so Python reads the same history
    py = py_editor(f)
    want = []
    for k in walk:
        feed(py, k)
        want.append(py_text(py))
    feed(py, ":q!<CR>")
    assert got == want
    assert len(set(want)) >= 4      # the history really came back (several undo states)

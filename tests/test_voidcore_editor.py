"""Differential test: voidcore's editor layer (Nim: keymap, operators,
registers, Editor) against void/modes/editor.py.

Random key sessions (motions, counts, operators, text objects, registers,
insert mode with auto-pairs and auto-indent, visual modes, `.`, undo/redo,
`:s` with flags and confirm, ranged ex commands, `/` searches and replaces,
bracketed pastes, focus events, Unicode text) run through both editors from
the same starting text, and the end states must be identical: text, cursor
and remembered column, mode, modified, running, command line, registers,
messages, search query, selection, pager and undo/redo availability.

Every conformance case is also run through both and must give the same end
state (pass or fail alike), and the Nim TOML reader must parse the case
files exactly as tomllib does.

Skipped when `nim` is not installed, unless VOIDCORE_REQUIRE_NIM=1 (CI).
"""

import json
import os
import pwd
import random
import shutil
import subprocess
import tomllib
from pathlib import Path

import pytest

from void.headless import make_editor, run_case
from void.modes.keymap import parse_keys
from void.ui import messages
from void.ui.input import read_key
from void.ui.screen import FakeScreen, KeysExhausted

ROOT = Path(__file__).resolve().parent.parent
CORE = ROOT / "voidcore"
CASE_FILES = sorted((ROOT / "tests" / "conformance").glob("*.toml"))

if shutil.which("nim") is None:
    if os.environ.get("VOIDCORE_REQUIRE_NIM") == "1":
        raise RuntimeError("nim not found but VOIDCORE_REQUIRE_NIM=1")
    pytest.skip("nim not installed", allow_module_level=True)

_ENV = {**os.environ, "HOME": pwd.getpwuid(os.getuid()).pw_dir}   # choosenim's toolchain


def _build(out, source, name, extra=()):
    subprocess.run(
        ["nim", "c", "-d:release", "--hints:off", "--warnings:off", *extra,
         f"--nimcache:{out / ('cache-' + name)}", f"--out:{out / name}", source],
        cwd=CORE, check=True, capture_output=True, env=_ENV)
    return out / name


@pytest.fixture(scope="module")
def bins(tmp_path_factory):
    out = tmp_path_factory.mktemp("voidcore-editor")
    return {
        # tiny rope nodes: deep trees even for short texts
        "editor": _build(out, "tests/editor_cli.nim", "editor_cli",
                         ("-d:LeafMax=16", "-d:MaxKids=4")),
        "conformance": _build(out, "tests/conformance.nim", "conformance"),
    }


@pytest.fixture(scope="module")
def nim_editor(bins):
    proc = subprocess.Popen([str(bins["editor"])], stdin=subprocess.PIPE,
                            stdout=subprocess.PIPE, text=True, encoding="utf-8")
    yield proc
    assert proc.stdin is not None
    proc.stdin.close()
    proc.wait(timeout=10)


def _nim_session(proc, lines, row, col, keys):
    proc.stdin.write(json.dumps({"lines": lines, "row": row, "col": col, "keys": keys}) + "\n")
    proc.stdin.flush()
    line = proc.stdout.readline()
    assert line, "editor_cli exited"
    return json.loads(line)


def _py_session(lines, row, col, keys):
    messages.reset()
    ed = make_editor(lines, row, col)
    ed.registers.clipboard = None          # Nim's headless editor has no clipboard
    screen = FakeScreen(list(keys))
    while ed.running:
        try:
            k = read_key(screen)
        except KeysExhausted:
            break
        ed.handle_key(k)
    tab = ed.active_tab
    assert tab is not None
    c, sel = tab.view.cursor, tab.view.selection
    return {
        "lines": list(tab.doc.lines), "row": c.row, "col": c.col, "hint": c.col_hint,
        "mode": ed.mode, "modified": tab.modified, "running": ed.running,
        "cmdline": ed.cmdline,
        "registers": [[name, list(ls), kind] for name, ls, kind in ed.registers.contents()],
        "messages": [list(m) for m in messages.history()],
        "query": ed.search.query,
        "selection": [sel.active, sel.mode or "", sel.anchor_row, sel.anchor_col],
        "pager": ed.pager is not None,
        "can_undo": tab.doc.can_undo, "can_redo": tab.doc.can_redo,
    }


# -- random sessions -------------------------------------------------------------

LINE_POOL = [
    "foo bar baz", "  indented:", "\tdef f(a, b):", "(a, [b], {c})", '"quoted" and \'single\'',
    "", "中文 wide x", "<a href='x'>link</a>", "Hello. World!  Next one?", "x = foo(1) # c",
    "    return a+b", "ÉCOLE straße İz", "a\u0301 combining", "}", "word_with_under 42",
]
MOTIONS = ["h", "j", "k", "l", "w", "b", "e", "0", "^", "$", "G", "gg", "n", "N", "*", "#",
           "g*", "g#", "%", ";", ",", "<Left>", "<Right>", "<Up>", "<Down>", "<Home>",
           "<End>", "<C-d>", "<C-u>", "<PageUp>", "<PageDown>"]
FIND = ["f", "F", "t", "T"]
CHARS = ["a", "o", "b", " ", "(", ")", ".", "中", "x", '"']
OBJECTS = [p + k for p in "ia" for k in ["w", "W", "s", "p", '"', "'", "(", "b", "{", "[",
                                          "<lt>", "t"]]
OPERATORS = ["d", "y", "c", ">", "<lt>"]
COMMANDS = ["x", "X", "D", "C", "s", "S", "Y", "p", "P", "J", "gJ", "~", "o", "O", "i", "a",
            "A", "I", "gI", "u", "<C-r>", ".", "v", "V", "<C-v>", "<Esc>", "<Del>", "gt"]
REGISTERS = ['"a', '"A', '"_', '"0', '"1', '"-', '"/', '":', '"%', '"b', '".']
INSERT_TEXT = ["a", "b", " ", "(", ")", "[", '"', "'", ":", "中", "é", "<CR>", "<BS>",
               "<Del>", "<C-d>", "<Tab>", "<Left>", "<Right>", "<Up>", "<End>", "<Home>", "x"]
EX = ["s/a/X/", "s/a/X/g", "%s/o/0/g", r"s/\w+/[\g<0>]/g", r"s/(a)/\1\1/", "s#b#c#",
      "s", "s/a/b/c", "%s/o/Q/gc", "s/a/b/n", "s/[/x/", "s/a/b/z", "s/a/b/i", "%s//Z/g",
      "d", "2d", "1,2y", ".,$>", "<", "'<,'>d", "3", "$", "q", "q!", "tabn", "reg", "foo",
      "1,2d a", "%y", ".;+1d", "99", "s/o/\\n/", "s/x/y/e", "messages", "s§a§b§",
      # whole-file forms take the chunked whole-document path in Nim
      "%s/a/b/", r"%s/(o)/[\1]/g", "%s/o/\\n/g", "%s/a/b/gn", "%s/b/c/e", r"%s/\<\w/X/"]
SEARCH = ["a", "b.", r"\<f", "foo", "[", "(x", r"\cA", "o/X/g", "a/Y/gc", "", r"\w+", "中"]
PASTE = ["\x1b", "[", "2", "0", "0", "~"]
PASTE_END = ["\x1b", "[", "2", "0", "1", "~"]


def _token(rng):
    r = rng.random()
    if r < 0.22:
        return [rng.choice(MOTIONS)]
    if r < 0.27:
        return [rng.choice(FIND), rng.choice(CHARS)]
    if r < 0.42:
        op = rng.choice(OPERATORS)
        tail = rng.choice([[rng.choice(MOTIONS)], [rng.choice(OBJECTS)], [op],
                           [rng.choice(FIND), rng.choice(CHARS)], ["/", "o", "<CR>"]])
        return [op, *tail]
    if r < 0.60:
        return [rng.choice(COMMANDS)]
    if r < 0.64:
        return [rng.choice(REGISTERS)]
    if r < 0.70:
        return [str(rng.randint(1, 3))]
    if r < 0.82:
        text = [rng.choice(INSERT_TEXT) for _ in range(rng.randint(1, 4))]
        return text + (["<Esc>"] if rng.random() < 0.6 else [])
    if r < 0.87:
        tail = [rng.choice(["<CR>", "<CR>", "<CR>", "<Esc>", "<BS><CR>"])]
        return [":", ("raw", rng.choice(EX)), *tail]
    if r < 0.91:
        return [rng.choice(["/", "?"]), ("raw", rng.choice(SEARCH)),
                rng.choice(["<CR>", "<CR>", "<Esc>"])]
    if r < 0.94:
        return [rng.choice(["y", "n", "a", "q"])]
    if r < 0.96:
        return ["r", rng.choice(CHARS + ["<CR>"])]
    if r < 0.98:
        text = rng.choice(["xy", "a\nb", "中\r\nz", "(", ""])
        return ["<RAW>", *PASTE, *text, *PASTE_END]
    return ["<RAW>", "\x1b", "[", rng.choice(["I", "O", "x"])]


def _raw_keys(tokens):
    keys = []
    for tok in tokens:
        if tok and tok[0] == "<RAW>":
            keys.extend(tok[1:])
            continue
        for part in tok:
            # ("raw", text): typed characters, not Vim notation
            keys.extend(part[1] if isinstance(part, tuple) else parse_keys(part))
    return keys


def _session(rng):
    lines = [rng.choice(LINE_POOL) for _ in range(rng.randint(1, 6))]
    row = rng.randrange(len(lines))
    col = rng.randint(0, max(len(lines[row]) - 1, 0))
    tokens = [_token(rng) for _ in range(rng.randint(1, 25))]
    return lines, row, col, _raw_keys(tokens)


@pytest.mark.parametrize("batch", range(8))
def test_random_sessions_match(nim_editor, batch):
    rng = random.Random(1000 + batch)
    for _ in range(250):
        lines, row, col, keys = _session(rng)
        py = _py_session(lines, row, col, keys)
        nim = _nim_session(nim_editor, lines, row, col, keys)
        assert nim == py, (lines, row, col, keys)


def test_special_sessions_match(nim_editor):
    # hand-picked corners: dot repeat of visual ops and inserts, numbered
    # register cycling, confirm across lines, undo after a confirm session
    cases = [
        (["abc abc", "abc"], 0, 0, ":%s/abc/X/gc<CR>ynyy"),
        (["abc abc", "abc"], 0, 0, ":%s/abc/X/gc<CR>yau"),
        (["a", "b", "c", "d"], 0, 0, 'dddddd"1p..'),
        (["one two", "three four"], 0, 0, "vlld.j0."),
        (["x"], 0, 0, "ofoo:<Esc>.u<C-r>"),
        (["    x"], 0, 4, "o<CR>y<Esc>"),
        (["a(b)c"], 0, 2, "ci(中<Esc>u"),
        (["abc"], 0, 0, "/b/Q/g<CR>u"),
        (["ab", "cd"], 0, 0, "<C-v>jlyGp"),
        (["foo bar"], 0, 0, 'qa"Ayw"ap'),
    ]
    for lines, row, col, notation in cases:
        keys = parse_keys(notation)
        assert _nim_session(nim_editor, lines, row, col, keys) == \
            _py_session(lines, row, col, keys), notation


# -- the conformance suite ---------------------------------------------------------

def _py_cases():
    cases = []
    for path in CASE_FILES:
        with open(path, "rb") as f:
            for case in tomllib.load(f).get("case", []):
                case = dict(case)
                case["_file"] = str(path)
                cases.append(case)
    return cases


def test_toml_reader_matches_tomllib(bins):
    out = subprocess.run([str(bins["conformance"]), "--dump", *map(str, CASE_FILES)],
                         capture_output=True, text=True, check=True).stdout
    assert [json.loads(line) for line in out.splitlines()] == _py_cases()


def test_conformance_cases_match_python(bins):
    out = subprocess.run([str(bins["conformance"]), "--json", *map(str, CASE_FILES)],
                         capture_output=True, text=True, check=True).stdout
    nim = [json.loads(line) for line in out.splitlines()]
    cases = _py_cases()
    assert len(nim) == len(cases)
    from void.headless import run_keys
    for case, got in zip(cases, nim):
        assert "error" not in got, got
        marker = case.get("marker", "|")
        res = run_keys(case["before"], case["keys"], marker=marker)
        assert [got["text"], got["mode"], got["modified"], got["running"]] == \
            [res.text(marker), res.mode, res.modified, res.running], case["name"]
        assert got["ok"] == run_case(case)[0], case["name"]


def test_nim_runner_passes_the_suite(bins):
    res = subprocess.run([str(bins["conformance"]), *map(str, CASE_FILES)],
                         capture_output=True, text=True)
    assert res.returncode == 0, res.stdout
    assert " 0 failed" in res.stdout and " 0 xpassed" in res.stdout


def test_nim_runner_reports_failures(bins, tmp_path):
    bad = tmp_path / "bad.toml"
    bad.write_text('[[case]]\nname = "wrong"\nbefore = "a|bc"\nkeys = "x"\nafter = "a|b"\n'
                   '\n[[case]]\nname = "known bug"\nbefore = "|a"\nkeys = "x"\nafter = "|a"\n'
                   'xfail = "demo"\n', encoding="utf-8")
    res = subprocess.run([str(bins["conformance"]), str(bad)], capture_output=True, text=True)
    assert res.returncode == 1
    assert "FAIL" in res.stdout and "wrong" in res.stdout
    assert "0 passed, 1 failed, 1 xfailed, 0 xpassed" in res.stdout


@pytest.mark.parametrize("text, valid", [
    ('[[case]]\nname = "x\n', False),                  # unterminated string
    ('[[case]]\nname = "a"\nname = "b"\n', False),     # duplicate key
    ('[[case]]\nname = "\\q"\n', False),               # bad escape
    ('[table]\nname = "x"\n', True),                    # valid TOML, outside the subset
    ('name = "x"\n', True),                             # key outside a [[case]]
])
def test_toml_reader_rejects_bad_files(bins, tmp_path, text, valid):
    bad = tmp_path / "bad.toml"
    bad.write_text(text, encoding="utf-8")
    if not valid:
        with pytest.raises(tomllib.TOMLDecodeError):
            tomllib.loads(text)
    res = subprocess.run([str(bins["conformance"]), "--dump", str(bad)],
                         capture_output=True, text=True)
    assert res.returncode != 0

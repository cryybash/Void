"""Differential test: voidcore's tokenizer and highlighter (Nim) against
void/ui/syntax.py.

* `isalpha` / `isdigit` of every code point (the tokenizer's character
  classes), exactly when Python's Unicode version equals unicodedb's (16.0).
* `tokenize` on random lines built from fragments that hit every branch
  (strings, triple quotes, f-strings, escapes, comments, block comments,
  decorators, directives, numbers, keywords, names after `def`/`class`,
  non-ASCII letters and digits), for every language and start state.
* `Highlighter` on random documents under random edits, bulk line
  replacements, undo and redo, with a small `SYNC_LINES` so the far-jump
  resync runs too.

Skipped when `nim` is not installed, unless VOIDCORE_REQUIRE_NIM=1 (CI).
"""

import json
import os
import pwd
import shutil
import subprocess
import unicodedata
from pathlib import Path

import pytest
from hypothesis import HealthCheck, given, settings
from hypothesis import strategies as st

from void.core.document import Document
from void.ui.syntax import IN_COMMENT, LANGUAGES, Highlighter, detect_language, tokenize

ROOT = Path(__file__).resolve().parent.parent
CORE = ROOT / "voidcore"
UNICODEDB_VERSION = "16.0.0"

if shutil.which("nim") is None:
    if os.environ.get("VOIDCORE_REQUIRE_NIM") == "1":
        raise RuntimeError("nim not found but VOIDCORE_REQUIRE_NIM=1")
    pytest.skip("nim not installed", allow_module_level=True)


@pytest.fixture(scope="module")
def nimsyn(tmp_path_factory):
    out = tmp_path_factory.mktemp("voidcore-syntax-cli")
    subprocess.run(
        ["nim", "c", "-d:release", "--hints:off", "--warnings:off",
         "-d:LeafMax=16", "-d:MaxKids=4",
         f"--nimcache:{out / 'cache'}", f"--out:{out / 'syntax_cli'}", "tests/syntax_cli.nim"],
        cwd=CORE, check=True, capture_output=True,
        # conftest points HOME at a temp dir; choosenim lives under the real one
        env={**os.environ, "HOME": pwd.getpwuid(os.getuid()).pw_dir})
    proc = subprocess.Popen([str(out / "syntax_cli")], stdin=subprocess.PIPE,
                            stdout=subprocess.PIPE, text=True, encoding="utf-8")
    yield proc
    assert proc.stdin is not None
    proc.stdin.close()
    proc.wait(timeout=10)


def _send(proc, cmd):
    proc.stdin.write(json.dumps(cmd) + "\n")
    proc.stdin.flush()
    line = proc.stdout.readline()
    assert line, "syntax_cli exited"
    return json.loads(line)


def _state_json(state):
    if state is None:
        return None
    if state == IN_COMMENT:
        return "comment"
    return list(state)


def _py_tokens(tokens):
    return [[text, color] for text, color in tokens]


@pytest.mark.skipif(unicodedata.unidata_version != UNICODEDB_VERSION,
                    reason=f"Python has Unicode {unicodedata.unidata_version}, "
                           f"unicodedb {UNICODEDB_VERSION}")
def test_character_classes_every_code_point(nimsyn):
    nim = _send(nimsyn, {"op": "classes"})
    for name, method in (("alpha", str.isalpha), ("digit", str.isdigit)):
        flags = nim[name]
        differ = [o for o in range(0x110000) if (flags[o] == "1") != method(chr(o))]
        assert differ == [], (name, [hex(o) for o in differ[:20]])


@pytest.mark.parametrize("name", ["a.py", "x.c", "x.h", "x.cc", "x.cpp", "a.rs", "a.tsx",
                                  "a.mjs", "a.txt", "", "py", ".py", "a.py.bak", "a.C",
                                  "a.nim", "a.nimble", "x.ts", "x.go", "x.java", "x.cs",
                                  "x.css", "x.sql", "PKGBUILD", ".bashrc", "x.fish", "x.R",
                                  "x.r", "x.hs", "x.lua", "x.yml", "Cargo.lock", "x.json"])
def test_detect_language(nimsyn, name):
    assert _send(nimsyn, {"op": "detect", "name": name})["lang"] == detect_language(name)


FRAGMENTS = [
    # quoting
    '"', "'", "`", '"""', "'''", "```", "f", 'f"', "f'", "rf'", "F", "\\", "\\\\", '\\"',
    "{", "}", "{{", "{x}", "{a{b}c}",
    # comments
    "#", "//", "/*", "*/", "/", "*", "#include", "# define", "@", "@dec.x", " @a_b",
    # numbers
    "0", "12", "3.14", "0x1F", "0b1_0", "1e5", "x1", "²", "٣", "½", "Ⅻ",
    # words
    "def", "class", "fn", "function", "struct", "enum", "type", "except", "union",
    "namespace", "mod", "trait", "return", "import", "None", "True", "false", "print",
    "len", "sizeof", "string", "self", "let", "await", "console", "foo", "_x", "i32",
    "é", "中", "Ａ", "ǅ", "\u0301", "ä_1",
    # other languages' comments and words
    "--", "--[[", "]]", "{-", "-}", "#[", "]#", "<!--", "-->", "<", ">", "proc", "func",
    "fun", "sub", "defmodule", "module", "interface", "SELECT", "select", "FROM", "echo",
    "local", "end", "nil", "null", "fi", "div", "TRUE", "yes",
    # spacing and punctuation
    " ", "  ", "\t", "\u00a0", "(", ")", ":", ";", ".", ",", "=", "-",
]

lines = st.lists(st.sampled_from(FRAGMENTS), max_size=14).map("".join)
langs = st.sampled_from([None, *sorted(LANGUAGES)])
states = st.sampled_from([None, IN_COMMENT, ("string", '"""'), ("string", "'''"),
                          ("string", "```")])


@settings(max_examples=3000, deadline=None, suppress_health_check=[HealthCheck.too_slow])
@given(line=lines, lang=langs, state=states)
def test_tokenize_matches_python(nimsyn, line, lang, state):
    want_toks, want_state = tokenize(line, lang, state)
    got = _send(nimsyn, {"op": "tok", "text": line, "lang": lang,
                         "state": _state_json(state)})
    assert got["tokens"] == _py_tokens(want_toks)
    assert got["state"] == _state_json(want_state)


@pytest.mark.parametrize("line,lang", [
    ('x = f"a\\', "python"),               # used to hang Python (lone backslash)
    ("print(f'{x!r:>{w}} \\n' + 'y')", "python"),
    ('s = """doc', "python"),
    ("int x = 0; /* a */ int y; /* open", "c"),
    ("#include <stdio.h> // hi", "c"),
    ("class  Foo(Bar): pass", "python"),
    ("except   ValueError as e:", "python"),
    ("@app.route('/x')", "python"),
    ("let s = `tpl ${x}` // c", "javascript"),
    ("fn main() -> i32 { 0x_ff }", "rust"),
    ("", "python"), ("", None), ("plain", None),
])
def test_tokenize_examples(nimsyn, line, lang):
    want_toks, want_state = tokenize(line, lang, None)
    got = _send(nimsyn, {"op": "tok", "text": line, "lang": lang, "state": None})
    assert got["tokens"] == _py_tokens(want_toks)
    assert got["state"] == _state_json(want_state)


doc_lines = st.lists(st.lists(st.sampled_from(FRAGMENTS + ['"""', "/*", "*/"] * 3),
                              max_size=6).map("".join), min_size=1, max_size=25)


@st.composite
def sessions(draw):
    start = draw(doc_lines)
    n = draw(st.integers(1, 30))
    ops = []
    for _ in range(n):
        kind = draw(st.sampled_from(["tok", "tok", "tok", "edit", "edit", "lines",
                                     "undo", "redo"]))
        if kind == "tok":
            ops.append(["tok", draw(st.integers(0, 10**6))])
        elif kind == "edit":
            ops.append(["edit", draw(st.integers(0, 10**6)), draw(st.integers(0, 40)),
                        draw(st.integers(0, 10**6)), draw(st.integers(0, 40)),
                        draw(st.sampled_from(FRAGMENTS + ["\n", '"""\n', "\n*/", "a\nb"]))])
        elif kind == "lines":
            ops.append(["lines", draw(st.lists(st.integers(0, 10**6), min_size=1, max_size=3,
                                                unique=True)),
                        draw(st.lists(doc_lines.map("".join), min_size=3, max_size=3))])
        else:
            ops.append([kind])
    return start, ops


def _run_python(lines, lang, sync, ops):
    """Run `ops` on a Python Document + Highlighter; return the concrete ops
    (positions clamped into the document as it is at that point) and the
    tokens of each "tok" op."""
    doc = Document(lines)
    hl = Highlighter(doc, lang)
    hl.SYNC_LINES = sync
    concrete, outs = [], []
    for op in ops:
        if op[0] == "tok":
            row = op[1] % len(doc)
            concrete.append(["tok", row])
            outs.append(_py_tokens(hl.tokens(row)))
        elif op[0] == "edit":
            r1, r2 = sorted((op[1] % len(doc), op[3] % len(doc)))
            c1 = min(op[2], len(doc[r1]))
            c2 = min(op[4], len(doc[r2]))
            if (r1, c1) > (r2, c2):
                c1, c2 = c2, c1
            concrete.append(["edit", r1, c1, r2, c2, op[5]])
            doc.replace((r1, c1), (r2, c2), op[5])
        elif op[0] == "lines":
            rows = sorted({r % len(doc) for r in op[1]})
            new = op[2][:len(rows)]
            concrete.append(["lines", rows, new])
            doc.replace_lines(rows, new)
        elif op[0] == "undo":
            concrete.append(op)
            doc.undo()
        else:
            concrete.append(op)
            doc.redo()
    hl.close()
    return concrete, outs


@settings(max_examples=400, deadline=None, suppress_health_check=[HealthCheck.too_slow])
@given(session=sessions(), lang=st.sampled_from(["python", "c", "javascript", None]),
       sync=st.integers(1, 8))
def test_highlighter_matches_python(nimsyn, session, lang, sync):
    lines, ops = session
    concrete, want = _run_python(lines, lang, sync, ops)
    got = _send(nimsyn, {"op": "doc", "lines": lines, "lang": lang, "sync": sync,
                         "ops": concrete})
    assert got["tokens"] == want

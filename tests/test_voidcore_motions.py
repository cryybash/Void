"""Differential test: voidcore's motions and text objects (Nim) against
void/edit/motions.py and void/edit/textobjects.py.

For random documents built from pieces that matter to the algorithms (word
and punctuation characters, sentence ends, brackets, quotes, escapes, tags,
nroff macros, form feeds, Unicode spaces, wide characters), every motion and
every text object is run at every position with several counts, contexts and
visual selections, and the results must be identical. A few realistic
documents (code, prose, HTML) get the same treatment.

The character classes (Python's isspace / isalnum / "_") are compared for
every code point when Python's Unicode version equals unicodedb's (16.0).

Skipped when `nim` is not installed, unless VOIDCORE_REQUIRE_NIM=1 (CI).
"""

import json
import os
import pwd
import random
import shutil
import subprocess
import unicodedata
from pathlib import Path

import pytest
from hypothesis import HealthCheck, given, settings
from hypothesis import strategies as st

from void.core.document import Document
from void.core.view import Cursor
from void.edit.motions import (EXCLUSIVE, MOTIONS, PUNCT, SPACE, WORD, MotionContext,
                               char_class, repeat_find, word_under_cursor)
from void.edit.textobjects import TEXT_OBJECTS

ROOT = Path(__file__).resolve().parent.parent
CORE = ROOT / "voidcore"
UNICODEDB_VERSION = "16.0.0"

# the search motions need a search state: tests/test_voidcore_search.py covers them
MOTION_NAMES = sorted(n for n in MOTIONS if not n.startswith("search_"))
FIND_NAMES = ["find_char_forward", "find_char_backward", "till_char_forward",
              "till_char_backward"]
COUNTED = {"goto_last_line", "goto_first_line", "match_pair"}   # use explicit counts
KIND = {EXCLUSIVE: "exclusive", "inclusive": "inclusive", "linewise": "linewise"}

if shutil.which("nim") is None:
    if os.environ.get("VOIDCORE_REQUIRE_NIM") == "1":
        raise RuntimeError("nim not found but VOIDCORE_REQUIRE_NIM=1")
    pytest.skip("nim not installed", allow_module_level=True)


@pytest.fixture(scope="module")
def nimm(tmp_path_factory):
    out = tmp_path_factory.mktemp("voidcore-motions-cli")
    subprocess.run(
        ["nim", "c", "-d:release", "--hints:off", "--warnings:off",
         "-d:LeafMax=16", "-d:MaxKids=4",
         f"--nimcache:{out / 'cache'}", f"--out:{out / 'motions_cli'}", "tests/motions_cli.nim"],
        cwd=CORE, check=True, capture_output=True,
        # conftest points HOME at a temp dir; choosenim lives under the real one
        env={**os.environ, "HOME": pwd.getpwuid(os.getuid()).pw_dir})
    proc = subprocess.Popen([str(out / "motions_cli")], stdin=subprocess.PIPE,
                            stdout=subprocess.PIPE, text=True, encoding="utf-8")
    yield proc
    assert proc.stdin is not None
    proc.stdin.close()
    proc.wait(timeout=10)


def _send(proc, cmd):
    proc.stdin.write(json.dumps(cmd) + "\n")
    proc.stdin.flush()
    line = proc.stdout.readline()
    assert line, "motions_cli exited"
    return json.loads(line)


# -- Python side --------------------------------------------------------------

def _py(doc, q):
    try:
        if q[0] == "motion":
            _, name, row, col, hint, count, explicit, op, char, repeat = q
            cur = Cursor(row, col, hint)
            ctx = MotionContext(count=count, explicit_count=explicit, op=op, char=char)
            t = repeat_find(name, doc, cur, ctx) if repeat else MOTIONS[name](doc, cur, ctx)
            return None if t is None else [*t.pos, KIND[t.kind], t.keep_hint, t.to_end]
        if q[0] == "object":
            _, name, row, col, count, inner, sel = q
            s = None if sel is None else ((sel[0], sel[1]), (sel[2], sel[3]))
            o = TEXT_OBJECTS[name](doc, (row, col), count, inner, s)
            if o is None:
                return None
            v = o.visual_end(doc)
            return [*o.start, *o.end, KIND[o.kind], *v, o.adjust]
        if q[0] == "wuc":
            w = word_under_cursor(doc[q[1]], q[2])
            return None if w is None else list(w)
    except Exception:          # noqa: BLE001 - both sides report "error"
        return "error"
    raise AssertionError(q)


def _queries(lines, rng, sample=None):
    qs = []
    positions = [(r, c) for r, line in enumerate(lines) for c in range(len(line) + 1)]
    for row, col in (positions if sample is None else rng.sample(positions, sample)):
        for name in MOTION_NAMES:
            hint = rng.choice([col, col + 2, 9999])
            for op in (False, True):
                if name in COUNTED:
                    for count, explicit in ((1, False), (rng.randint(1, 120), True)):
                        qs.append(["motion", name, row, col, hint, count, explicit, op, "", False])
                    continue
                count = rng.choice([1, 1, 2, 3])
                char = rng.choice(["a", ".", "(", " ", "中", "\\", ""]) if name in FIND_NAMES else ""
                qs.append(["motion", name, row, col, hint, count, count > 1, op, char, False])
                if name in FIND_NAMES:
                    qs.append(["motion", name, row, col, hint, count, count > 1, op, char, True])
        for name in TEXT_OBJECTS:
            for inner in (True, False):
                count = rng.choice([1, 1, 2, 3])
                qs.append(["object", name, row, col, count, inner, None])
            if rng.random() < 0.3:
                ar, ac = rng.choice(positions)
                qs.append(["object", name, row, col, rng.choice([1, 2]), rng.random() < 0.5,
                           [ar, ac, row, col]])
        qs.append(["wuc", row, col])
    return qs


def _check(nimm, lines, seed=0, sample=None):
    rng = random.Random(seed)
    qs = _queries(lines, rng, sample)
    doc = Document(lines)
    nim = _send(nimm, {"op": "batch", "lines": lines, "queries": qs})["results"]
    assert len(nim) == len(qs)
    for q, got in zip(qs, nim):
        assert got != "error", (lines, q)       # neither side may raise
        assert got == _py(doc, q), (lines, q)


# -- tests --------------------------------------------------------------------

@pytest.mark.skipif(unicodedata.unidata_version != UNICODEDB_VERSION,
                    reason=f"Python has Unicode {unicodedata.unidata_version}, "
                           f"unicodedb {UNICODEDB_VERSION}")
def test_char_classes_for_every_code_point(nimm):
    nim = _send(nimm, {"op": "classes"})["classes"]
    letter = {SPACE: "s", WORD: "w", PUNCT: "p"}
    differ = [o for o in range(0x110000) if nim[o] != letter[char_class(chr(o))]]
    assert differ == [], [hex(o) for o in differ[:20]]


PIECES = ["a", "b", "x_1", "Foo", " ", "  ", "\t", ".", "!", "?", ". ", ")", "]", '"', "'",
          "`", "(", "[", "{", "}", "<", ">", "/", "\\", "é", "中", "\x0c", ".PP", ".SH x",
          "<a>", "</a>", "<b x='1'>", "</B>", "<br/>", " ", "　", "-"]

lines_st = st.lists(st.lists(st.sampled_from(PIECES), max_size=7).map("".join),
                    min_size=1, max_size=5)


@settings(max_examples=150, deadline=None,
          suppress_health_check=[HealthCheck.function_scoped_fixture])
@given(lines=lines_st, seed=st.integers(0, 2**16))
def test_random_documents_agree(nimm, lines, seed):
    _check(nimm, lines, seed)


REALISTIC = {
    "python": [
        "def foo(a, b={'x': [1, 2]}):",
        "    \"\"\"Doc. It's \\\"quoted\\\".\"\"\"",
        "    if a and (b or {}):",
        "        return f(a)[0]  # done.",
        "",
        "",
        "class Bar:  # comment",
        "\tpass",
    ],
    "prose": [
        "This is a sentence.  Another one!  And (a third?) one.",
        "It continues here. Then ends",
        "",
        ".PP",
        "A new paragraph \"with a quote.\"  Done.",
        "\x0c",
        "Last line",
    ],
    "html": [
        "<html>",
        "  <body class=\"x\">",
        "    <div><p>Hello <b>bold</b> world</p></div>",
        "    <br/>",
        "    <DIV>caps</div>",
        "  </body>",
        "</html>",
    ],
}


@pytest.mark.parametrize("name", sorted(REALISTIC))
def test_realistic_documents_agree(nimm, name):
    _check(nimm, REALISTIC[name], seed=len(name))


def test_long_document_agrees(nimm):
    # more rows than the Nim line cache holds (64, loaded in blocks of 16), so
    # scans in both directions reload and evict lines
    rng = random.Random(3)
    lines = []
    for i in range(200):
        kind = i % 7
        if kind == 6:
            lines.append("")
        elif kind == 0:
            lines.append("{" if i % 2 else "(")
        elif kind == 5:
            lines.append("}" if i % 2 else ")")
        else:
            lines.append(rng.choice(REALISTIC["prose"] + REALISTIC["python"] + REALISTIC["html"]))
    _check(nimm, lines, seed=5, sample=400)

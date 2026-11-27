"""voidcore's fuzzy matcher (Nim) against a brute-force Python oracle.

The Python editor has no fuzzy matcher, so the oracle here is the scoring
formula from voidcore/src/voidcore/fuzzy.nim written out plainly, maximised
over *every* alignment (itertools.combinations). On random short texts the
Nim matcher must:

* match exactly when the pattern is a subsequence (smart case);
* return the best possible score;
* return positions that spell the pattern and score exactly that much.

Plus ranking examples for the file finder and the greedy fallback on huge
inputs. Skipped when `nim` is not installed, unless VOIDCORE_REQUIRE_NIM=1.
"""

import itertools
import json
import os
import pwd
import shutil
import subprocess
from pathlib import Path

import pytest
from hypothesis import HealthCheck, given, settings
from hypothesis import strategies as st

ROOT = Path(__file__).resolve().parent.parent
CORE = ROOT / "voidcore"

if shutil.which("nim") is None:
    if os.environ.get("VOIDCORE_REQUIRE_NIM") == "1":
        raise RuntimeError("nim not found but VOIDCORE_REQUIRE_NIM=1")
    pytest.skip("nim not installed", allow_module_level=True)


@pytest.fixture(scope="module")
def nimfz(tmp_path_factory):
    out = tmp_path_factory.mktemp("voidcore-fuzzy-cli")
    subprocess.run(
        ["nim", "c", "-d:release", "--hints:off", "--warnings:off",
         f"--nimcache:{out / 'cache'}", f"--out:{out / 'fuzzy_cli'}", "tests/fuzzy_cli.nim"],
        cwd=CORE, check=True, capture_output=True,
        # conftest points HOME at a temp dir; choosenim lives under the real one
        env={**os.environ, "HOME": pwd.getpwuid(os.getuid()).pw_dir})
    proc = subprocess.Popen([str(out / "fuzzy_cli")], stdin=subprocess.PIPE,
                            stdout=subprocess.PIPE, text=True, encoding="utf-8")
    yield proc
    assert proc.stdin is not None
    proc.stdin.close()
    proc.wait(timeout=10)


def _send(proc, cmd):
    proc.stdin.write(json.dumps(cmd) + "\n")
    proc.stdin.flush()
    line = proc.stdout.readline()
    assert line, "fuzzy_cli exited"
    return json.loads(line)


@pytest.fixture(scope="module")
def consts(nimfz):
    return _send(nimfz, {"op": "consts"})


# --- the oracle ---------------------------------------------------------------

def _bonus(text, j, k):
    if j == 0:
        return k["path"]
    prev, cur = text[j - 1], text[j]
    if prev == "/":
        return k["path"]
    if not prev.isalpha() and not prev.isdigit():
        return k["boundary"]
    if prev.isalpha() and prev.islower() and cur.isupper():
        return k["camel"]
    if prev.isalpha() and "0" <= cur <= "9":
        return k["camel"]
    return 0


def _gap(g, k):
    return 0 if g <= 0 else k["gap_start"] + k["gap_ext"] * (g - 1)


def oracle_score(text, positions, k):
    total = 0
    for i, j in enumerate(positions):
        b = _bonus(text, j, k)
        total += k["match"] + (b * k["first_mul"] if i == 0 else b)
        if i > 0:
            prev = positions[i - 1]
            total += k["consecutive"] if j == prev + 1 else _gap(j - prev - 1, k)
    return total


def _fold(pattern, text, smart):
    if smart and any(c.isupper() for c in pattern):
        return pattern, text
    return pattern.lower(), text.lower()


def oracle_best(pattern, text, smart, k):
    p, t = _fold(pattern, text, smart)
    best = None
    for pos in itertools.combinations(range(len(t)), len(p)):
        if all(t[j] == c for j, c in zip(pos, p)):
            s = oracle_score(text, pos, k)
            best = s if best is None else max(best, s)
    return best


# --- tests ----------------------------------------------------------------------

ALPHA = list("aabAB_/.-1 é") + ["É"]
texts = st.lists(st.sampled_from(ALPHA), max_size=11).map("".join)
patterns = st.lists(st.sampled_from(list("abAB_/.1é")), max_size=4).map("".join)


@settings(max_examples=1500, deadline=None, suppress_health_check=[HealthCheck.too_slow])
@given(pattern=patterns, ts=st.lists(texts, min_size=1, max_size=8), smart=st.booleans())
def test_best_alignment_matches_brute_force(nimfz, consts, pattern, ts, smart):
    got = _send(nimfz, {"op": "match", "pattern": pattern, "smart": smart, "texts": ts})
    for text, (ok, score, pos) in zip(ts, got["results"]):
        best = oracle_best(pattern, text, smart, consts)
        assert ok == (best is not None), (pattern, text)
        if not ok:
            continue
        assert score == best, (pattern, text, pos)
        p, t = _fold(pattern, text, smart)
        assert len(pos) == len(p) and pos == sorted(set(pos))
        assert all(t[j] == c for j, c in zip(pos, p))
        assert oracle_score(text, pos, consts) == score


def test_empty_pattern_matches_everything(nimfz):
    got = _send(nimfz, {"op": "match", "pattern": "", "smart": True, "texts": ["", "abc"]})
    assert got["results"] == [[True, 0, []], [True, 0, []]]


def test_smart_case(nimfz):
    got = _send(nimfz, {"op": "match", "pattern": "Ab", "smart": True,
                        "texts": ["ab", "Ab", "xAyb", "AB"]})
    assert [r[0] for r in got["results"]] == [False, True, True, False]
    got = _send(nimfz, {"op": "match", "pattern": "Ab", "smart": False, "texts": ["ab", "AB"]})
    assert [r[0] for r in got["results"]] == [True, True]


def test_non_ascii_text_folding_to_ascii_still_matches(nimfz):
    # the byte prefilter gives up on non-ASCII text instead of rejecting it
    got = _send(nimfz, {"op": "match", "pattern": "k", "smart": True,
                        "texts": ["\u212a", "x\u212ay"]})
    assert [r[0] for r in got["results"]] == [True, True]
    assert "\u212a".lower() == "k"


def test_positions_are_code_points(nimfz):
    got = _send(nimfz, {"op": "match", "pattern": "éb", "smart": True, "texts": ["中éxb"]})
    assert got["results"][0][:1] == [True] and got["results"][0][2] == [1, 3]


@pytest.mark.parametrize("pattern,items,first", [
    ("edpy", ["void/edit/motions.py", "void/modes/editor.py", "README.md"],
     "void/modes/editor.py"),
    ("mot", ["a/m/o/t", "tests/test_motions.py", "void/edit/motions.py"],
     "void/edit/motions.py"),
    ("fb", ["fxxxxxxb", "foo_bar"], "foo_bar"),
    ("gC", ["getcolor", "getColor"], "getColor"),
    ("ui", ["void/ui/display.py", "void/core/unicode_info.py"], "void/ui/display.py"),
])
def test_file_finder_ranking(nimfz, pattern, items, first):
    got = _send(nimfz, {"op": "filter", "pattern": pattern, "items": items})
    assert items[got["order"][0]] == first, [items[i] for i in got["order"]]


def test_filter_order_ties_shorter_then_earlier(nimfz):
    items = ["xab", "ab", "zab", "nope"]
    got = _send(nimfz, {"op": "filter", "pattern": "b", "items": items})
    assert got["order"] == [1, 0, 2]


def test_huge_input_falls_back_to_greedy(nimfz, consts):
    # more than MaxCells pattern x window cells: still a valid alignment
    text = "a" + "x" * (consts["max_cells"] // 2) + "b"
    got = _send(nimfz, {"op": "match", "pattern": "ab", "smart": True, "texts": [text]})
    ok, score, pos = got["results"][0]
    assert ok and pos == [0, len(text) - 1]
    assert score == oracle_score(text, pos, consts)

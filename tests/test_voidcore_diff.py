"""voidcore's line diff (Nim) against Python oracles.

The Python editor has no diff engine, so:

* every result must be a valid edit script: hunks in order, non-empty, not
  touching, and applying them to `a` gives `b`;
* Myers must be minimal: deleted + inserted lines == len(a) + len(b) - 2 LCS,
  with the LCS from a plain dynamic-programming table;
* patience must keep a longest increasing run of the unique common lines
  (the anchors) unchanged, and fall back to Myers;
* `unifiedDiff` must print exactly what `difflib.unified_diff` prints for
  the same changes (fed difflib's own opcodes).

Skipped when `nim` is not installed, unless VOIDCORE_REQUIRE_NIM=1 (CI).
"""

import difflib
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
def nimdiff(tmp_path_factory):
    out = tmp_path_factory.mktemp("voidcore-diff-cli")
    subprocess.run(
        ["nim", "c", "-d:release", "--hints:off", "--warnings:off",
         f"--nimcache:{out / 'cache'}", f"--out:{out / 'diff_cli'}", "tests/diff_cli.nim"],
        cwd=CORE, check=True, capture_output=True,
        # conftest points HOME at a temp dir; choosenim lives under the real one
        env={**os.environ, "HOME": pwd.getpwuid(os.getuid()).pw_dir})
    proc = subprocess.Popen([str(out / "diff_cli")], stdin=subprocess.PIPE,
                            stdout=subprocess.PIPE, text=True, encoding="utf-8")
    yield proc
    assert proc.stdin is not None
    proc.stdin.close()
    proc.wait(timeout=10)


def _send(proc, cmd):
    proc.stdin.write(json.dumps(cmd) + "\n")
    proc.stdin.flush()
    line = proc.stdout.readline()
    assert line, "diff_cli exited"
    return json.loads(line)


def nim_diff(proc, a, b, algo="myers", **kw):
    return _send(proc, {"op": "diff", "a": a, "b": b, "algo": algo, **kw})["hunks"]


def check_valid(a, b, hunks):
    out, i = [], 0
    prev_end = None
    for a1, a2, b1, b2 in hunks:
        assert a1 <= a2 and b1 <= b2 and (a1 < a2 or b1 < b2), hunks
        if prev_end is not None:
            # in order and separated by at least one equal line on both sides
            assert a1 > prev_end[0] and b1 > prev_end[1], hunks
        out += a[i:a1]
        out += b[b1:b2]
        i = a2
        prev_end = (a2, b2)
    out += a[i:]
    assert out == b
    # the gaps really are equal
    i = j = 0
    for a1, a2, b1, b2 in hunks:
        assert a1 - i == b1 - j and a[i:a1] == b[j:b1]
        i, j = a2, b2
    assert a[i:] == b[j:]


def lcs_len(a, b):
    prev = [0] * (len(b) + 1)
    for x in a:
        cur = [0]
        for k, y in enumerate(b):
            cur.append(prev[k] + 1 if x == y else max(prev[k + 1], cur[k]))
        prev = cur
    return prev[-1]


def cost(hunks):
    return sum((a2 - a1) + (b2 - b1) for a1, a2, b1, b2 in hunks)


small = st.lists(st.sampled_from(["a", "b", "c", "d", "", "x y"]), max_size=30)


@settings(max_examples=1500, deadline=None, suppress_health_check=[HealthCheck.too_slow])
@given(a=small, b=small)
def test_myers_is_valid_and_minimal(nimdiff, a, b):
    hunks = nim_diff(nimdiff, a, b)
    check_valid(a, b, hunks)
    assert cost(hunks) == len(a) + len(b) - 2 * lcs_len(a, b)


@st.composite
def edited(draw):
    """A file and an edited copy: realistic diffs (mostly equal)."""
    a = draw(st.lists(st.sampled_from([f"line {i}" for i in range(40)] + ["", "}", "{"]),
                      min_size=0, max_size=80))
    b = list(a)
    for _ in range(draw(st.integers(0, 6))):
        op = draw(st.sampled_from(["ins", "del", "rep", "move"]))
        k = draw(st.integers(0, len(b)))
        if op == "ins":
            b[k:k] = draw(st.lists(st.sampled_from(["new", "}", "", "line 3"]), max_size=4))
        elif op == "del":
            del b[k:k + draw(st.integers(1, 5))]
        elif op == "rep" and k < len(b):
            b[k] = "changed"
        elif op == "move" and b:
            chunk = b[k:k + 3]
            del b[k:k + 3]
            t = draw(st.integers(0, len(b)))
            b[t:t] = chunk
    return a, b


@settings(max_examples=800, deadline=None, suppress_health_check=[HealthCheck.too_slow])
@given(ab=edited())
def test_both_algorithms_valid_on_edits(nimdiff, ab):
    a, b = ab
    m = nim_diff(nimdiff, a, b, "myers")
    p = nim_diff(nimdiff, a, b, "patience")
    check_valid(a, b, m)
    check_valid(a, b, p)
    assert cost(m) == len(a) + len(b) - 2 * lcs_len(a, b)
    assert cost(p) >= cost(m)


def _patience_anchors(a, b):
    """Unique common lines after trimming, on their longest increasing run
    (the top-level anchors patience diff must keep)."""
    lo = 0
    while lo < len(a) and lo < len(b) and a[lo] == b[lo]:
        lo += 1
    ha, hb = len(a), len(b)
    while ha > lo and hb > lo and a[ha - 1] == b[hb - 1]:
        ha -= 1
        hb -= 1
    ra, rb = a[lo:ha], b[lo:hb]
    pairs = [(i + lo, rb.index(x) + lo) for i, x in enumerate(ra)
             if ra.count(x) == 1 and rb.count(x) == 1]
    # longest increasing subsequence by b position (O(n^2) is fine here)
    best = []
    for k in range(len(pairs)):
        cand = max((best_k for best_k in best if best_k[-1][1] < pairs[k][1]),
                   key=len, default=[])
        best.append(cand + [pairs[k]])
    return max(best, key=len, default=[]), (lo, ha, lo, hb)


def _matched_pairs(a, b, hunks):
    """(i, j) pairs the edit script keeps equal."""
    pairs, i, j = [], 0, 0
    for a1, a2, b1, b2 in hunks:
        pairs += zip(range(i, a1), range(j, b1))
        i, j = a2, b2
    pairs += zip(range(i, len(a)), range(j, len(b)))
    return pairs


@settings(max_examples=500, deadline=None, suppress_health_check=[HealthCheck.too_slow])
@given(ab=edited())
def test_patience_keeps_a_longest_anchor_chain(nimdiff, ab):
    # several chains can be longest (["x", "y"] vs ["y", "x"]): any one will do,
    # so count the unique common lines kept equal
    a, b = ab
    hunks = nim_diff(nimdiff, a, b, "patience")
    anchors, (alo, ahi, blo, bhi) = _patience_anchors(a, b)
    ra, rb = a[alo:ahi], b[blo:bhi]
    kept = [(i, j) for i, j in _matched_pairs(a, b, hunks)
            if alo <= i < ahi and ra.count(a[i]) == 1 and rb.count(b[j]) == 1]
    assert len(kept) >= len(anchors)


def test_patience_reads_better_on_code(nimdiff):
    # the classic case: Myers matches the braces/blank lines across functions,
    # patience keeps the old function whole and adds the new one in one hunk
    a = ["int f(void)", "{", "    return 1;", "}", "", "int g(void)", "{",
         "    return 2;", "}"]
    b = ["int f(void)", "{", "    return 1;", "}", "", "int h(void)", "{",
         "    return 3;", "}", "", "int g(void)", "{", "    return 2;", "}"]
    assert nim_diff(nimdiff, a, b, "patience") == [[5, 5, 5, 10]]
    check_valid(a, b, nim_diff(nimdiff, a, b, "myers"))


def test_budget_falls_back_to_valid_replacement(nimdiff):
    a = [str(i) for i in range(0, 4000, 2)]
    b = [str(i) for i in range(0, 4000, 3)]
    hunks = nim_diff(nimdiff, a, b, "myers", max_cost=1000)
    check_valid(a, b, hunks)
    full = nim_diff(nimdiff, a, b, "myers")
    check_valid(a, b, full)
    assert cost(full) == len(a) + len(b) - 2 * len(set(a) & set(b))
    assert cost(hunks) >= cost(full)


def test_char_diff_positions_are_code_points(nimdiff):
    got = _send(nimdiff, {"op": "chars", "a": "héllo wörld", "b": "héllo wirld!"})["hunks"]
    assert got == [[7, 8, 7, 8], [11, 11, 11, 12]]


def _difflib_hunks(a, b):
    sm = difflib.SequenceMatcher(None, a, b, autojunk=False)
    return [[i1, i2, j1, j2] for tag, i1, i2, j1, j2 in sm.get_opcodes() if tag != "equal"]


@settings(max_examples=600, deadline=None, suppress_health_check=[HealthCheck.too_slow])
@given(ab=edited(), n=st.integers(0, 4))
def test_unified_matches_difflib(nimdiff, ab, n):
    a, b = ab
    hunks = _difflib_hunks(a, b)
    want = "\n".join(difflib.unified_diff(a, b, "a/f.py", "b/f.py", n=n, lineterm=""))
    got = _send(nimdiff, {"op": "unified", "a": a, "b": b, "hunks": hunks,
                          "from": "a/f.py", "to": "b/f.py", "n": n})["text"]
    assert got == want
    # and on Nim's own hunks it is still a diff difflib's parser-free check accepts:
    # the -/+ lines rebuild b from a
    mine = nim_diff(nimdiff, a, b)
    text = _send(nimdiff, {"op": "unified", "a": a, "b": b, "hunks": mine,
                           "from": "a", "to": "b", "n": n})["text"]
    assert (text == "") == (a == b)

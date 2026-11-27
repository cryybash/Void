"""Differential test: voidcore's search and replace (Nim, nim-regex) against
void/modes/search.py (Python `re`), plus the search motions.

Random patterns are built from the Python `re` syntax Void supports (with
`\\< \\> \\c \\C`) and run on random lines mixing ASCII, Latin, combining
marks, CJK and odd spaces, so both nim-regex variants (fast on ASCII text,
exact elsewhere) and the whole-document chunked search are exercised. Every
query must give the same answer on both sides: compile errors, match spans,
find-all (whole document, rows, first only), find-next, substitute (count,
text, lines changed, last row, undo), confirmed replace and the motions.

One known semantic gap is allowed for: after an empty match Python retries
at the same place for a non-empty one (`a*?` on "aa" finds "", "a", ...);
nim-regex moves on. When a pattern hits that, its spans are compared
against a Python oracle with nim-regex's rule instead. The other gaps (no
backreferences, atomic groups, possessive quantifiers, `\\N{..}`) are
errors on the Nim side; `test_documented_gaps` pins them.

Skipped when `nim` is not installed, unless VOIDCORE_REQUIRE_NIM=1 (CI).
"""

import json
import os
import pwd
import random
import re
import shutil
import subprocess
import sys
from contextlib import contextmanager
from pathlib import Path

import pytest
from hypothesis import HealthCheck, given, settings
from hypothesis import strategies as st

import void.modes.search as pysearch
from void.core.document import Document
from void.core.view import Cursor
from void.edit.motions import MOTIONS, MotionContext
from void.modes.search import (PatternError, SearchState, compile_pattern, literal_pattern,
                               make_template, split_unescaped)

ROOT = Path(__file__).resolve().parent.parent
CORE = ROOT / "voidcore"

if shutil.which("nim") is None:
    if os.environ.get("VOIDCORE_REQUIRE_NIM") == "1":
        raise RuntimeError("nim not found but VOIDCORE_REQUIRE_NIM=1")
    pytest.skip("nim not installed", allow_module_level=True)


@pytest.fixture(scope="module")
def nims(tmp_path_factory):
    out = tmp_path_factory.mktemp("voidcore-search-cli")
    subprocess.run(
        ["nim", "c", "-d:release", "--hints:off", "--warnings:off",
         "-d:LeafMax=16", "-d:MaxKids=4",
         f"--nimcache:{out / 'cache'}", f"--out:{out / 'search_cli'}", "tests/search_cli.nim"],
        cwd=CORE, check=True, capture_output=True,
        # conftest points HOME at a temp dir; choosenim lives under the real one
        env={**os.environ, "HOME": pwd.getpwuid(os.getuid()).pw_dir})
    proc = subprocess.Popen([str(out / "search_cli")], stdin=subprocess.PIPE,
                            stdout=subprocess.PIPE, text=True, encoding="utf-8")
    yield proc
    assert proc.stdin is not None
    proc.stdin.close()
    proc.wait(timeout=10)


def _send(proc, lines, queries, ic=False, sc=False):
    proc.stdin.write(json.dumps({"lines": lines, "queries": queries, "ignorecase": ic,
                                 "smartcase": sc}) + "\n")
    proc.stdin.flush()
    line = proc.stdout.readline()
    assert line, "search_cli exited"
    res = json.loads(line)["results"]
    assert len(res) == len(queries)
    return res


# -- Python side --------------------------------------------------------------

@contextmanager
def _case(ic, sc):
    old = pysearch.settings["ignorecase"], pysearch.settings["smartcase"]
    pysearch.settings["ignorecase"], pysearch.settings["smartcase"] = ic, sc
    try:
        yield
    finally:
        pysearch.settings["ignorecase"], pysearch.settings["smartcase"] = old


def _nim_iter(pat, line):
    """Match spans with nim-regex's rule: after an empty match, go on one
    character later (Python retries at the same place for a non-empty one)."""
    out, pos = [], 0
    while pos <= len(line):
        m = pat.search(line, pos)
        if m is None:
            break
        out.append([m.start(), m.end()])
        pos = m.end() + 1 if m.end() == m.start() else m.end()
    return out


def _py_spans(pat, line):
    return [list(m.span()) for m in pat.finditer(line)]


def _undo_all(doc, lines):
    while doc.can_undo:
        doc.undo()
    return doc.lines == list(lines)


def _py(q, lines, gap):
    """The Python answer to one query. `gap`: the pattern hits the empty-match
    difference, so spans use the nim-regex rule."""
    s = SearchState()
    doc = Document(list(lines))
    try:
        kind = q[0]
        if kind == "compile":
            p = compile_pattern(q[1], smartcase=None if q[2] else False)
            lit = pysearch._literal_text(p)
            return {"caseless": bool(p.flags & re.IGNORECASE), "literal": lit or ""}
        if kind == "spans":
            p = compile_pattern(q[1])
            return [(_nim_iter if gap else _py_spans)(p, line) for line in lines]
        if kind == "findall":
            if gap:
                p = compile_pattern(q[1])
                rows = range(len(lines)) if q[2] is None else q[2]
                out = []
                for r in rows:
                    for a, e in _nim_iter(p, lines[r]):
                        out.append([r, a, e])
                        if q[3]:
                            break
                return out
            s.find_all(doc, q[1], rows=q[2], first_only=q[3])
            return [[r, c, e] for (r, c), e in zip(s.matches, s.ends)]
        if kind == "findnext":
            s.set_query(q[1])
            f = s.find_next(doc, (q[2], q[3]), q[4])
            return None if f is None else list(f)
        if kind == "subst":
            n = s.substitute(doc, q[1], q[2], rows=q[3], every=q[4], count_only=q[5])
            after = list(doc.lines)
            return [n, after, s.lines_changed, s.last_row, _undo_all(doc, lines)]
        if kind == "confirm":
            n = s.start_confirm(doc, q[1], q[2], rows=q[3], every=q[4])
            if n:
                for step in q[5]:
                    if step == "y" and not s.replace_current(doc):
                        break
                    if step == "n" and not s.skip_current():
                        break
                    if step == "a":
                        s.replace_remaining(doc)
                        break
            return [n, list(doc.lines), s.replaced_count, s.last_row]
        if kind == "motion":
            _, name, row, col, count, ops = q
            for op in ops:
                if op is not None:
                    s.find_all(doc, op[0])
                    s.direction = op[1]
            ctx = MotionContext(count=count, search=s)
            t = MOTIONS[name](doc, Cursor(row, col), ctx)
            return None if t is None else list(t.pos)
    except PatternError:
        return "error"
    raise AssertionError(q)


def _has_gap(query, lines):
    try:
        p = compile_pattern(query)
    except PatternError:
        return False
    return any(_nim_iter(p, line) != _py_spans(p, line) for line in lines)


def _pattern_of(q):
    if q[0] == "motion":
        return q[5][0][0] if q[5] else None
    if q[0] in ("literal", "template", "split", "upper"):
        return None
    return q[1]


def _check(nims, lines, queries, ic=False, sc=False):
    got = _send(nims, lines, queries, ic, sc)
    approx, unsupported = set(), set()
    ascii = all(line.isascii() for line in lines)
    with _case(ic, sc):
        for q, nim in zip(queries, got):
            assert not (isinstance(nim, str) and nim.startswith("crash")), (lines, q, nim)
            p = _pattern_of(q)
            if q[0] == "compile" and isinstance(nim, dict) and nim.pop("approx"):
                approx.add(p)      # nim-regex word class on all text (documented)
            if nim == "error: lookaround repeat":
                unsupported.add(p)  # nim-regex 0.26.1 limitation (documented)
                continue
            if p in unsupported:
                continue
            if p is not None and q[0] != "compile":
                if p in approx and not ascii:
                    continue
                if sys.version_info < (3, 14) and "\\B" in p and "" in lines:
                    continue       # \B matches an empty line since Python 3.14 (and in Nim)
                if q[0] not in ("spans", "findall") and _has_gap(p, lines):
                    continue       # the empty-match gap changes everything downstream
            gap = q[0] in ("spans", "findall") and _has_gap(p, lines)
            want = _py(q, lines, gap)
            assert nim == want, (lines, q, "ic" if ic else "", "sc" if sc else "")


# -- generators ---------------------------------------------------------------

ATOMS = ["a", "b", "x", "é", "中", " ", ".", "\\.", "_", "1", "[ab]", "[^a]", "[a-c]",
         "[^\\s]", "\\w", "\\W", "\\s", "\\S", "\\d", "\\D", "(?:ab)", "(a)", "(?P<n>b)",
         "[\\w.]", "[é-ü]", "A", "K", "\\-", "\\t", "[\\d_]", "(a|b)"]
ASSERTS = ["^", "$", "\\b", "\\B", "\\<", "\\>", "\\A", "\\Z", "(?=a)", "(?!b)",
           "(?<=a)", "(?<!\\s)", "(?<=\\w)"]
QUANTS = ["", "", "", "", "*", "+", "?", "*?", "+?", "??", "{2}", "{1,2}", "{,2}", "{0}",
          "{2,}"]


@st.composite
def patterns(draw):
    def seq():
        items = []
        for _ in range(draw(st.integers(1, 4))):
            if draw(st.integers(0, 4)) == 0:
                items.append(draw(st.sampled_from(ASSERTS)))
            else:
                items.append(draw(st.sampled_from(ATOMS)) + draw(st.sampled_from(QUANTS)))
        return "".join(items)
    pat = seq()
    if draw(st.integers(0, 5)) == 0:
        pat = pat + "|" + seq()
    if draw(st.integers(0, 6)) == 0:
        pat = "(" + pat + ")" + draw(st.sampled_from(QUANTS))
    prefix = draw(st.sampled_from(["", "", "", "", "\\c", "\\C", "(?i)", "(?x)"]))
    return prefix + pat


PIECES = ["a", "b", "ab", "aa", "x", "é", "É", "é", "中", " ", "  ", "\t", ".", "_",
          "1", "²", "A", "B", "ß", "ſ", "K", "foo", "Foo", "\x1c", "　", "-", "ab1"]

lines_st = st.lists(st.lists(st.sampled_from(PIECES), max_size=6).map("".join),
                    min_size=1, max_size=5)

REPLS = ["X", "", "\\0", "[\\1]", "\\g<0>\\g<0>", "\\n", "a\\nb", "\\g<n>", "\\2", "\\q",
         "\\", "é\\t", "\\\\", "\\101", "&"]


def _queries(lines, pats, rng):
    qs = []
    positions = [(r, c) for r, line in enumerate(lines) for c in range(len(line) + 1)]
    for p in pats:
        rows = sorted(rng.sample(range(len(lines)), rng.randint(1, len(lines))))
        qs += [["compile", p, True], ["compile", p, False], ["spans", p],
               ["findall", p, None, False], ["findall", p, None, True],
               ["findall", p, rows, rng.random() < 0.5]]
        for _ in range(3):
            r, c = rng.choice(positions)
            qs.append(["findnext", p, r, c, rng.random() < 0.5])
        for _ in range(3):
            repl = rng.choice(REPLS)
            qs.append(["subst", p, repl, rng.choice([None, rows]), rng.random() < 0.7,
                       rng.random() < 0.2])
        steps = [rng.choice("yyna") for _ in range(rng.randint(0, 6))]
        qs.append(["confirm", p, rng.choice(REPLS[:8]), rng.choice([None, rows]),
                   rng.random() < 0.7, steps])
        r, c = rng.choice(positions)
        qs.append(["motion", rng.choice(["search_next", "search_prev"]), r, c,
                   rng.choice([1, 1, 2, 3]), [[p, rng.choice([1, -1])]]])
    for _ in range(4):
        r, c = rng.choice(positions)
        qs.append(["motion", rng.choice(["search_word_forward", "search_word_backward",
                                         "search_text_forward", "search_text_backward"]),
                   r, c, rng.choice([1, 1, 2]), []])
    return qs


@settings(max_examples=250, deadline=None,
          suppress_health_check=[HealthCheck.function_scoped_fixture])
@given(lines=lines_st, pats=st.lists(patterns(), min_size=1, max_size=3),
       seed=st.integers(0, 2**16), case=st.sampled_from([(False, False), (True, False),
                                                          (True, True)]))
def test_random_patterns_agree(nims, lines, pats, seed, case):
    _check(nims, lines, _queries(lines, pats, random.Random(seed)), *case)


REGEX_TOML = ["f.o", "a*b", "^foo", "foo$", "[c]at", "\\d", "\\<foo\\>", "a\\.b", "\\cfoo",
              "\\Cfoo", "foo", "a+b", "dog|cat", "(ab)+", "fo(", "a/b", "(\\d+)", "aa", "a",
              ",", "b", "\\bip\\w+m\\b"]
SAMPLE = ["x foo", "foo x", "xfoox", "FOO Foo foo", "a.b axb aaab ab", "x1y 22 333",
          "dog cat", "ababab", "a/b", "fo(", "café Café", "中文 abc", "ipsum lorem ipxm",
          ", , aa", ""]


@pytest.mark.parametrize("case", [(False, False), (True, False), (True, True)])
def test_conformance_patterns_agree(nims, case):
    # every pattern tests/conformance/regex.toml uses, on lines that match them
    _check(nims, SAMPLE, _queries(SAMPLE, REGEX_TOML, random.Random(1)), *case)


def test_long_document_uses_chunks(nims):
    # far more text than one search chunk (64 KB), non-ASCII here and there,
    # so the whole-document search crosses chunk seams and switches variants
    rng = random.Random(7)
    lines = []
    for i in range(6000):
        words = [rng.choice(["foo", "bar", "ipsum", "café", "x_1", "中", "a.b", "", "Foo"])
                 for _ in range(rng.randint(0, 8))]
        lines.append(" ".join(words))
    pats = ["foo", "\\bip\\w+m\\b", "\\<foo\\>", "caf.", "[^ ]+$", "^", "x*", "\\cFOO",
            "\\s+", "a\\.b|bar"]
    qs = []
    for p in pats:
        qs += [["findall", p, None, False], ["findall", p, None, True],
               ["subst", p, "<\\0>", None, True, False], ["subst", p, "Z", None, True, False],
               ["subst", p, "Z", None, False, True]]
    _check(nims, lines, qs)
    _check(nims, lines, [["findall", "foo", None, False], ["subst", "foo", "x", None, True, False]],
           ic=True)


def test_helpers_agree(nims):
    texts = ["foo", "a.b", "x-y", "->", "<a>", "é_1", "a b", "#~&", "(x)", "\\"]
    qs = [["literal", t, w0, w1] for t in texts for w0 in (False, True) for w1 in (False, True)]
    reps = ["\\0", "\\01", "a\\0b", "\\\\0", "x\\", "\\g<0>", "\\00"]
    qs += [["template", r] for r in reps]
    splits = ["a/b/c", "a\\/b/c", "a\\nb/", "/", "", "a#b#c"]
    qs += [["split", t, sep] for t in splits for sep in "/#"]
    uppers = ["foo", "Foo", "\\Wfoo", "\\", "é", "É", "a\\Éb"]
    qs += [["upper", u] for u in uppers]
    got = _send(nims, [""], qs)
    for q, nim in zip(qs, got):
        if q[0] == "literal":
            want = literal_pattern(q[1], (q[2], q[3]))
        elif q[0] == "template":
            want = make_template(q[1])
        elif q[0] == "split":
            want = split_unescaped(q[1], q[2])
        else:
            want = pysearch._has_upper(q[1])
        assert nim == want, q


GAPS = ["(a)\\1", "(?P<x>a)(?P=x)", "(?>a+)", "a*+", "a++", "a?+", "a{1,2}+",
        "\\N{BULLET}", "(a)?(?(1)b|c)", "a{40000}", "((?<=a)x){2}", "(\\<){2}"]


@pytest.mark.parametrize("pattern", GAPS)
def test_documented_gaps(nims, pattern):
    # Valid in Python `re`, a PatternError in voidcore (listed in search.nim)
    compile_pattern(pattern)
    assert _send(nims, ["a"], [["compile", pattern, True]])[0].startswith("error")


def test_lookaround_repeat_falls_back_to_fast_variant(nims):
    # the exact \b is a lookaround nim-regex can't repeat; the fast one works
    lines = ["foo foo bar", "foofoo"]
    got = _send(nims, lines, [["compile", "(\\bfoo ?){2}", True],
                              ["findall", "(\\bfoo ?){2}", None, False]])
    assert got[0]["approx"] is True
    assert got[1] == [[0, 0, 8]]

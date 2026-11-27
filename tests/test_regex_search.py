"""Regex search (Python `re` + Vim's \\< \\> \\c \\C), ignorecase/smartcase,
incremental search, :s and ex ranges (behaviour Vim conformance can't cover)."""

import pytest

from void.config.settings import settings
from void.core.document import Document
from void.headless import feed, make_editor as _make_editor, split_cursor
from void.modes.excmd import ExError, parse_range
from void.modes.search import (PatternError, SearchState, compile_pattern, make_template,
                               split_unescaped)
from void.ui import messages


def make_editor(text):
    lines, row, col = split_cursor(text)
    return _make_editor(lines, row, col)


def last_message():
    hist = messages.history()
    return hist[-1][1] if hist else ""


# -- patterns ---------------------------------------------------------------------

def test_vim_word_boundaries_and_case_switches():
    assert compile_pattern(r"\<foo\>").findall("foo xfoo foox foo") == ["foo", "foo"]
    assert compile_pattern(r"\cFOO").search("a foo")
    assert not compile_pattern(r"\Cfoo").search("FOO")
    assert compile_pattern(r"a\.b").search("a.b") and not compile_pattern(r"a\.b").search("axb")


@pytest.mark.parametrize("ignorecase,smartcase,query,text,hit", [
    (False, False, "foo", "FOO", False),
    (True, False, "foo", "FOO", True),
    (True, False, "Foo", "FOO", True),
    (True, True, "foo", "FOO", True),          # all lower case: ignore case
    (True, True, "Foo", "FOO", False),         # a capital: match case
    (True, True, r"\Sfoo", "XFOO", True),      # \S is not a capital letter
    (False, True, "foo", "FOO", False),        # smartcase needs ignorecase (Vim)
    (True, True, r"\CFoo", "Foo", True),
    (True, True, r"\cFoo", "FOO", True),       # \c wins over smartcase
])
def test_ignorecase_and_smartcase(monkeypatch, ignorecase, smartcase, query, text, hit):
    monkeypatch.setitem(settings, "ignorecase", ignorecase)
    monkeypatch.setitem(settings, "smartcase", smartcase)
    assert bool(compile_pattern(query).search(text)) is hit


def test_star_uses_ignorecase_but_not_smartcase(monkeypatch):
    monkeypatch.setitem(settings, "ignorecase", True)
    monkeypatch.setitem(settings, "smartcase", True)
    ed = make_editor("|Foo x\nfoo\nFOO")
    feed(ed, "*")
    assert ed.cursor.pos == (1, 0)
    feed(ed, "n")
    assert ed.cursor.pos == (2, 0)
    assert ed.registers.special["/"]() == r"\<Foo\>"         # Vim's "/ after *


def test_invalid_pattern_reports_and_keeps_old_search():
    ed = make_editor("|a foo\nfoo")
    feed(ed, "/foo<CR>")
    feed(ed, "/fo(<CR>")
    assert "invalid pattern" in last_message()
    assert ed.search.query == "foo" and ed.cursor.pos == (0, 2)
    feed(ed, "n")
    assert ed.cursor.pos == (1, 0)


def test_template_and_split_helpers():
    assert make_template(r"[\0]") == r"[\g<0>]"
    assert make_template(r"\10") == r"\10"
    assert split_unescaped(r"a\/b/c\.d/g") == ["a/b", r"c\.d", "g"]
    assert split_unescaped(r"a\\/b") == ["a\\\\", "b"]


def test_substitute_with_line_break_and_undo():
    doc = Document(["a,b,c", "x"])
    s = SearchState()
    assert s.substitute(doc, ",", r"\n") == 2
    assert doc.lines == ["a", "b", "c", "x"]
    doc.undo()
    assert doc.lines == ["a,b,c", "x"]


def test_bad_replacement_raises():
    with pytest.raises(PatternError):
        SearchState().substitute(Document(["abc"]), "b", r"\9")


def test_unknown_group_name_in_confirm_is_a_pattern_error():
    # re raises IndexError (not re.error) for \g<name>; it used to escape
    with pytest.raises(PatternError, match="unknown group name"):
        SearchState().start_confirm(Document(["abc"]), "b", r"\g<nope>")
    ed = make_editor("|abc")
    feed(ed, r":s/b/\g<lt>nope>/c<CR>")
    assert not ed.search.confirming and ed.doc.lines == ["abc"]


def test_zero_width_matches():
    s = SearchState()
    doc = Document(["ab", "c"])
    s.find_all(doc, "^")
    assert s.matches == [(0, 0), (1, 0)]
    assert s.substitute(doc, "^", "> ") == 2
    assert doc.lines == ["> ab", "> c"]


def test_confirm_with_variable_length_matches():
    ed = make_editor("|a1 a22 a333")
    feed(ed, r":s/a\d+/X/gc<CR>")
    assert ed.search.confirming
    feed(ed, "nyy")
    assert ed.doc.lines == ["a1 X X"]


# -- n after edits, incremental search ------------------------------------------------

def test_n_finds_matches_added_after_the_search():
    ed = make_editor("|x\nfoo")
    feed(ed, "/foo<CR>")
    feed(ed, "ggOfoo<Esc>gg$")
    feed(ed, "n")
    assert ed.cursor.pos == (2, 0)
    assert ed.search.match_info(ed.doc) == "[2/2]"


def test_match_info_hides_stale_counts():
    ed = make_editor("|x\nfoo")
    feed(ed, "/foo<CR>")
    feed(ed, "ggx")
    assert ed.search.match_info(ed.doc) == ""


def test_incsearch_moves_and_highlights_while_typing():
    ed = make_editor("|x\nfoo\nfob")
    feed(ed, "/fo")
    assert ed.mode == "search" and ed.cursor.pos == (1, 0)
    assert ed.search.preview is not None
    feed(ed, "b")
    assert ed.cursor.pos == (2, 0)
    feed(ed, "<BS><BS>(")                   # "f(" is not a valid pattern yet
    assert ed.search.preview is None and ed.cursor.pos == (0, 0)
    feed(ed, "<Esc>")
    assert ed.mode == "normal" and ed.cursor.pos == (0, 0)


def test_incsearch_escape_restores_the_remembered_column():
    ed = make_editor("ab|cd\nx\nfoo")
    feed(ed, "$/foo<Esc>j")
    assert ed.cursor.pos == (1, 0)
    feed(ed, "k")
    assert ed.cursor.pos == (0, 3)         # still "end of line" after $


def test_incsearch_off(monkeypatch):
    monkeypatch.setitem(settings, "incsearch", False)
    ed = make_editor("|x\nfoo")
    feed(ed, "/foo")
    assert ed.cursor.pos == (0, 0) and ed.search.preview is None


def test_incsearch_backward():
    ed = make_editor("foo\nfoo\n|x")
    feed(ed, "?foo")
    assert ed.cursor.pos == (1, 0)


def test_find_next_wraps_both_ways():
    doc = Document(["foo", "x", "foo"])
    s = SearchState()
    s.set_query("foo")
    assert s.find_next(doc, (2, 0)) == (0, 0)
    assert s.find_next(doc, (0, 0), forward=False) == (2, 0)
    assert s.find_next(doc, (0, 1)) == (2, 0)
    s.set_query("zzz")
    assert s.find_next(doc, (0, 0)) is None


def test_highlights_drawn_only_for_visible_lines():
    from void.ui.display import draw_search_highlights
    from void.ui.screen import FakeScreen
    from void.core.view import Viewport

    class Counting(SearchState):
        def __init__(self):
            super().__init__()
            self.scanned = 0

        def line_spans(self, line, pattern=None):
            self.scanned += 1
            return super().line_spans(line, pattern)

    doc = Document(["foo"] * 10000)
    s = Counting()
    s.find_all(doc, "foo")
    screen = FakeScreen([], 24, 80)
    draw_search_highlights(screen, doc, Viewport(20, 79), 20, 4, 79, s)
    assert s.scanned == 20


# -- :s and ranges --------------------------------------------------------------------

def test_substitute_messages():
    ed = make_editor("|a a\na")
    feed(ed, ":%s/a/b/g<CR>")
    assert last_message() == "3 substitutions on 2 lines"
    feed(ed, ":s/zz/y/<CR>")
    assert last_message() == "E486: Pattern not found: zz"
    feed(ed, ":%s/b/c/gn<CR>")
    assert last_message() == "3 matches" and ed.doc.lines == ["b b", "b"]
    feed(ed, ":s/b/c/x<CR>")
    assert "E488" in last_message()


def test_bare_s_without_previous():
    ed = make_editor("|a")
    feed(ed, ":s<CR>")
    assert "E35" in last_message()


def test_saveas_is_not_substitute(tmp_path):
    ed = make_editor("|a")
    feed(ed, f":saveas {tmp_path / 'x.txt'}<CR>")
    assert (tmp_path / "x.txt").read_text() == "a\n"


@pytest.mark.parametrize("cmd,row,want", [
    ("5", 0, (4, 4, "", True)),
    ("%s/a/b/", 3, (0, 9, "s/a/b/", True)),
    (".,$d", 3, (3, 9, "d", True)),
    (".-1,.+1y", 3, (2, 4, "y", True)),
    ("+2", 3, (5, 5, "", True)),
    ("3,1d", 0, (0, 2, "d", True)),        # backwards: swapped
    ("999", 0, (998, 9, "", True)),        # a lone address is clamped
    ("w", 3, (3, 3, "w", False)),
    ("'<,'>s/x/y/", 0, (2, 4, "s/x/y/", True)),
    ("2;+1", 0, (1, 2, "", True)),         # ; makes the second relative to the first
])
def test_parse_range(cmd, row, want):
    doc = Document([str(i) for i in range(10)])
    first, last, rest, ranged = parse_range(cmd, doc, row, {"<": 2, ">": 4})
    if cmd == "999":
        assert (last, rest, ranged) == want[1:]
    else:
        assert (first, last, rest, ranged) == want


def test_range_errors():
    doc = Document(["a", "b"])
    with pytest.raises(ExError, match="E16"):
        parse_range("1,5d", doc, 0)
    with pytest.raises(ExError, match="E20"):
        parse_range("'<,'>d", doc, 0)
    ed = make_editor("|a")
    feed(ed, ":1,5d<CR>")
    assert "E16" in last_message() and ed.doc.lines == ["a"]
    feed(ed, ":1,1foo<CR>")
    assert "E492" in last_message()


def test_ranged_delete_is_one_undo_step():
    ed = make_editor("a\nb\n|c\nd")
    feed(ed, ":1,3d<CR>")
    assert ed.doc.lines == ["d"]
    feed(ed, "u")
    assert ed.doc.lines == ["a", "b", "c", "d"]


# -- the plain-text fast paths give exactly what the regex would --------------------

from hypothesis import given, settings as hsettings, strategies as st  # noqa: E402

_text = st.text(alphabet="ab -", max_size=12)


@hsettings(max_examples=300, deadline=None)
@given(st.lists(_text, min_size=1, max_size=6), st.text(alphabet="ab-", min_size=1, max_size=3),
       st.text(alphabet="xab", max_size=3))
def test_literal_fast_paths_match_regex(lines, query, repl):
    import re
    fast, slow = SearchState(), SearchState()
    fast.find_all(Document(lines), query)
    pat = re.compile(re.escape(query) + "(?:)")      # same matches, not "literal"
    slow.pattern, slow.query = pat, query
    slow.find_all(Document(lines))
    assert (fast.matches, fast.ends) == (slow.matches, slow.ends)

    doc_fast, doc_slow = Document(lines), Document(lines)
    n_fast = SearchState().substitute(doc_fast, query, repl)
    n_slow = SearchState().substitute(doc_slow, re.escape(query) + "(?:)", repl)
    assert (doc_fast.lines, n_fast) == (doc_slow.lines, n_slow)

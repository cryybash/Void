import pytest

from void.core.document import Document as Buffer
from void.modes.search import SearchState


def test_find_all_positions():
    s = SearchState()
    s.find_all(Buffer(["foo bar foo", "", "xfoo"]), "foo")
    assert s.matches == [(0, 0), (0, 8), (2, 1)]
    assert s.active


def test_find_all_empty_query_deactivates():
    s = SearchState()
    s.find_all(Buffer(["abc"]), "")
    assert s.matches == []
    assert not s.active


def test_match_info():
    s = SearchState()
    assert s.match_info() == "[no matches]"
    s.find_all(Buffer(["a a"]), "a")
    s.match_index = 1
    assert s.match_info() == "[2/2]"


def test_replace_all_non_overlapping():
    b = Buffer(["foo x foo", "foo"])
    s = SearchState()
    s.find_all(b, "foo")
    assert s.replace_all(b, "bar") == 3
    assert b.lines == ["bar x bar", "bar"]
    assert not s.active


def test_replace_all_with_longer_replacement_containing_query():
    b = Buffer(["ab ab"])
    s = SearchState()
    s.find_all(b, "ab")
    s.replace_all(b, "abab")
    assert b.lines == ["abab abab"]


def test_find_all_does_not_overlap():
    s = SearchState()
    s.find_all(Buffer(["aaaa"]), "aa")
    assert s.matches == [(0, 0), (0, 2)]


def test_replace_all_overlapping_query():
    b = Buffer(["aaa"])
    s = SearchState()
    s.find_all(b, "aa")
    s.replace_all(b, "X")
    assert b.lines == ["Xa"]


def test_substitute_counts_and_is_one_undo_step():
    b = Buffer(["foo foo", "bar", "xfoofoo"])
    s = SearchState()
    assert s.substitute(b, "foo", "Q") == 4
    assert b.lines == ["Q Q", "bar", "xQQ"]
    b.undo()
    assert b.lines == ["foo foo", "bar", "xfoofoo"]


def test_substitute_empty_query_or_no_match_does_nothing():
    b = Buffer(["abc"])
    s = SearchState()
    assert s.substitute(b, "", "x") == 0
    assert s.substitute(b, "zz", "x") == 0
    assert b.lines == ["abc"] and not b.can_undo


def test_substitute_matches_find_all_semantics():
    for line, q in [("aaaa", "aa"), ("aaa", "aa"), ("abab ab", "ab"), ("xyz", "y")]:
        s = SearchState()
        b = Buffer([line])
        s.find_all(b, q)
        n = len(s.matches)
        expected = b.lines[0]
        for _, col in reversed(s.matches):
            expected = expected[:col] + "#" + expected[col + len(q):]
        assert SearchState().substitute(b, q, "#") == n
        assert b.lines == [expected]


def test_slash_search_after_hash_goes_forward_again():
    from void.headless import run_keys
    r = run_keys("foo a f|oo b foo", "#/foo<CR>n")
    # "#" went back to col 0; "/foo" forward to col 6; "n" forward again (not back)
    assert (r.row, r.col) == (0, 12)


def test_star_on_a_blank_line_does_nothing():
    from void.headless import run_keys
    r = run_keys("|\nfoo", "*")
    assert (r.row, r.col) == (0, 0)

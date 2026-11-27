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

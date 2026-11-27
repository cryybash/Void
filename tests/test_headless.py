import pytest

from void.headless import join_cursor, parse_keys, split_cursor


def test_parse_plain_and_named_keys():
    assert parse_keys("ab<Esc>") == ["a", "b", "\x1b"]
    assert parse_keys("<CR><BS><Del>") == ["\n", "\x7f", "KEY_DC"]
    assert parse_keys("<C-v><C-r>") == ["\x16", "\x12"]
    assert parse_keys("<Up><Home><F5>") == ["KEY_UP", "KEY_HOME", "KEY_F(5)"]
    assert parse_keys("<lt>x") == ["<", "x"]


def test_parse_unknown_key_raises():
    with pytest.raises(ValueError):
        parse_keys("<Bogus>")


def test_cursor_round_trip():
    lines, row, col = split_cursor("ab\nc|d")
    assert (lines, row, col) == (["ab", "cd"], 1, 1)
    assert join_cursor(lines, row, col) == "ab\nc|d"


def test_cursor_marker_required_once():
    with pytest.raises(ValueError):
        split_cursor("no marker")
    with pytest.raises(ValueError):
        split_cursor("|two|")

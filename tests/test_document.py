"""Document: the edit API, changesets, the undo tree and anchors."""

from hypothesis import given, settings
from hypothesis import strategies as st

from void.core.document import Document, Edit, map_pos


def doc(text):
    return Document(text.split("\n"))


# --- editing ----------------------------------------------------------------

def test_insert_returns_end_position():
    d = doc("abc")
    assert d.insert((0, 1), "XY") == (0, 3)
    assert d.text() == "aXYbc"


def test_insert_multiline():
    d = doc("abc")
    assert d.insert((0, 1), "1\n22\n3") == (2, 1)
    assert d.lines == ["a1", "22", "3bc"]


def test_delete_across_lines_returns_removed_text():
    d = doc("ab\ncd\nef")
    assert d.delete((0, 1), (2, 1)) == "b\ncd\ne"
    assert d.lines == ["af"]


def test_delete_lines_middle_end_and_all():
    d = doc("a\nb\nc")
    assert d.delete_lines(1, 1) == ["b"]
    assert d.lines == ["a", "c"]
    d.delete_lines(1, 1)
    assert d.lines == ["a"]
    d.delete_lines(0, 0)
    assert d.lines == [""]


def test_insert_lines_before_and_append():
    d = doc("a\nb")
    d.insert_lines(1, ["x", "y"])
    assert d.lines == ["a", "x", "y", "b"]
    d.insert_lines(4, ["z"])
    assert d.lines == ["a", "x", "y", "b", "z"]


def test_bad_range_rejected():
    d = doc("abc")
    for start, end in [((0, 4), (0, 4)), ((1, 0), (1, 0)), ((0, 2), (0, 1))]:
        try:
            d.replace(start, end, "x")
        except ValueError:
            continue
        raise AssertionError(f"{start}..{end} accepted")


# --- undo steps -------------------------------------------------------------

def test_each_apply_is_one_undo_step():
    d = doc("abc")
    d.insert((0, 0), "1")
    d.insert((0, 0), "2")
    assert d.text() == "21abc"
    d.undo()
    assert d.text() == "1abc"
    d.undo()
    assert d.text() == "abc"
    assert d.undo() is None


def test_transaction_groups_edits():
    d = doc("abc")
    d.begin(cursor=(0, 0))
    d.insert((0, 0), "x")
    d.insert((0, 1), "y")
    d.delete((0, 2), (0, 3))
    d.commit(cursor=(0, 2))
    assert d.text() == "xybc"
    assert d.undo() == (0, 0)
    assert d.text() == "abc"
    assert d.redo() == (0, 0)         # Vim: redo also goes to where the change started
    assert d.text() == "xybc"


def test_undo_redo_cursor_far_from_change_goes_to_first_changed_row():
    d = doc("a\nb\nc\nd\n  e")
    d.begin(cursor=(0, 0))            # cursor_before is far from the edited row
    d.insert((4, 3), "x")
    d.commit()
    assert d.undo() == (4, 2)         # first non-blank of the changed row
    assert d.redo() == (4, 2)


def test_nested_transactions_make_one_step():
    d = doc("")
    d.begin()
    d.insert((0, 0), "a")
    d.begin()
    d.insert((0, 1), "b")
    d.commit()
    d.insert((0, 2), "c")
    d.commit()
    d.undo()
    assert d.text() == ""


def test_empty_transaction_leaves_no_step_and_keeps_redo():
    d = doc("a")
    d.insert((0, 1), "b")
    d.undo()
    rev = d.rev
    d.begin()
    d.commit()
    d.replace((0, 0), (0, 1), "a")   # same text: not a change
    assert d.rev == rev
    assert d.can_redo
    d.redo()
    assert d.text() == "ab"


def test_typing_is_coalesced():
    d = doc("")
    d.begin()
    for i, ch in enumerate("hello"):
        d.insert((0, i), ch)
    d.commit()
    assert len(d.current.edits) == 1
    d.undo()
    assert d.text() == ""


def test_undo_tree_keeps_old_branch():
    d = doc("")
    d.insert((0, 0), "a")
    d.undo()
    d.insert((0, 0), "b")             # new branch
    assert len(d.root.children) == 2
    d.undo()
    d.redo()                          # follows the most recent branch
    assert d.text() == "b"


def test_modified_tracks_saved_revision():
    d = doc("a")
    assert not d.modified
    d.insert((0, 0), "x")
    assert d.modified
    d.mark_saved()
    assert not d.modified
    d.undo()
    assert d.modified
    d.redo()
    assert not d.modified


def test_history_is_pruned_at_max_undo():
    d = Document([""], max_undo=5)
    for i in range(20):
        d.insert((0, i), "x")
    steps = 0
    while d.undo() is not None:
        steps += 1
    assert steps == 5
    assert d.text() == "x" * 15


def test_undo_does_not_copy_the_document():
    d = Document(["x" * 80] * 10_000)
    d.insert((5000, 0), "y")
    node = d.current
    assert len(node.edits) == 1 and len(node.inverse) == 1


# --- anchors ------------------------------------------------------------------

def test_map_pos_basic():
    e = Edit((0, 2), (0, 4), "XYZ")       # replace 2 chars with 3
    end = (0, 5)
    assert map_pos((0, 1), e, end) == (0, 1)
    assert map_pos((0, 3), e, end) == (0, 2)
    assert map_pos((0, 3), e, end, stick_right=True) == (0, 5)
    assert map_pos((0, 6), e, end) == (0, 7)
    assert map_pos((1, 6), e, end) == (1, 6)


def test_anchor_follows_line_insertions():
    d = doc("a\nb\nc")
    mark = d.anchor((2, 0))
    d.insert_lines(0, ["new"])
    assert mark.pos == (3, 0)
    d.delete_lines(0, 1)
    assert mark.pos == (1, 0)
    d.undo()
    assert mark.pos == (3, 0)


# --- properties ---------------------------------------------------------------

def _offset(lines, pos):
    return sum(len(line) + 1 for line in lines[:pos[0]]) + pos[1]


def _pos(d, n):
    """The n-th position in the document (wrapping)."""
    total = len(d.text()) + 1
    n %= total
    for row, line in enumerate(d.lines):
        if n <= len(line):
            return (row, n)
        n -= len(line) + 1
    raise AssertionError


_edits = st.lists(
    st.tuples(st.integers(0, 10_000), st.integers(0, 6),
              st.text(alphabet="ab\n", max_size=4), st.booleans()),
    max_size=30,
)


@settings(max_examples=300, deadline=None)
@given(initial=st.text(alphabet="xy\n", max_size=12), ops=_edits)
def test_edits_match_string_model_and_undo_all_restores(initial, ops):
    d = Document(initial.split("\n"))
    model = initial
    states = [model]
    open_txn = False
    last_rev = d.rev
    for at, length, text, group in ops:
        if group and not open_txn:
            d.begin()             # this edit and the next one form one undo step
            open_txn = True
        start = _pos(d, at)
        s_off = _offset(d.lines, start)
        end = _pos(d, s_off + min(length, len(model) - s_off))
        e_off = _offset(d.lines, end)
        d.replace(start, end, text)
        model = model[:s_off] + text + model[e_off:]
        assert d.text() == model
        if open_txn and not group:
            d.commit()
            open_txn = False
        if not open_txn and d.rev != last_rev:
            states.append(model)
            last_rev = d.rev
    if open_txn:
        d.commit()
        if d.rev != last_rev:
            states.append(model)
    # Undo all the way back, checking each intermediate state
    seen = [d.text()]
    while d.undo() is not None:
        seen.append(d.text())
    assert d.text() == initial
    assert seen[::-1] == states
    while d.redo() is not None:
        pass
    assert d.text() == model


@settings(max_examples=200, deadline=None)
@given(initial=st.text(alphabet="xy\n", max_size=12), ops=_edits,
       anchor_at=st.integers(0, 10_000))
def test_anchor_matches_offset_model(initial, ops, anchor_at):
    d = Document(initial.split("\n"))
    a = d.anchor(_pos(d, anchor_at))
    off = _offset(d.lines, a.pos)
    for at, length, text, _ in ops:
        start = _pos(d, at)
        s_off = _offset(d.lines, start)
        end = _pos(d, s_off + min(length, len(d.text()) - s_off))
        e_off = _offset(d.lines, end)
        if d.get_text(start, end) == text:
            continue                  # replacing text with itself is not an edit
        d.replace(start, end, text)
        if off >= e_off and not (off == s_off == e_off):
            off += len(text) - (e_off - s_off)
        elif off > s_off:
            off = s_off
        assert _offset(d.lines, a.pos) == off


# --- bulk line replacement (substitute) ----------------------------------------

def test_replace_lines_is_one_compact_undo_step():
    from void.core.document import LineBlock
    d = doc("a\nb\nc\nd")
    assert d.replace_lines([0, 2, 3], ["A", "C", "d"]) == 2   # unchanged "d" dropped
    assert d.lines == ["A", "b", "C", "d"]
    node = d.current
    assert len(node.edits) == 1 and type(node.edits[0]) is LineBlock
    assert node.edits[0].rows == [0, 2]
    d.undo()
    assert d.lines == ["a", "b", "c", "d"]
    d.redo()
    assert d.lines == ["A", "b", "C", "d"]


def test_replace_lines_with_no_change_leaves_no_step():
    d = doc("a\nb")
    assert d.replace_lines([0, 1], ["a", "b"]) == 0
    assert not d.can_undo and not d.modified


def test_replace_lines_mixed_with_edits_in_one_step_undoes_in_order():
    d = doc("ab\ncd")
    d.begin()
    d.insert((0, 1), "X")              # "aXb"
    d.replace_lines([0, 1], ["Q", "R"])
    d.insert((1, 1), "\nZ")            # line 1 split after the block
    d.commit()
    assert d.lines == ["Q", "R", "Z"]
    d.undo()
    assert d.lines == ["ab", "cd"]
    d.redo()
    assert d.lines == ["Q", "R", "Z"]


def test_replace_lines_notifies_plain_and_bulk_listeners():
    d = doc("one\ntwo\nthree")
    plain, bulk = [], []
    d.add_listener(lambda e, end: plain.append((e, end)))
    d.add_listener(lambda e, end: None, bulk=bulk.append)
    d.replace_lines([0, 2], ["1", "3"])
    assert [(e.start, e.end, e.text, end) for e, end in plain] == [
        ((0, 0), (0, 3), "1", (0, 1)), ((2, 0), (2, 5), "3", (2, 1))]
    assert len(bulk) == 1 and bulk[0].rows == [0, 2]
    d.undo()
    assert plain[-1][0].text == "three" and bulk[-1].new == ["one", "three"]


def test_replace_lines_maps_anchors_on_changed_rows_only():
    d = doc("hello\nworld")
    on_changed = d.anchor((0, 4))
    end_of_changed = d.anchor((0, 5))
    untouched = d.anchor((1, 3))
    d.replace_lines([0], ["hi"])
    assert on_changed.pos == (0, 0)    # inside the replaced line: collapses to its start
    assert end_of_changed.pos == (0, 2)
    assert untouched.pos == (1, 3)


@settings(max_examples=200, deadline=None)
@given(initial=st.lists(st.text(alphabet="xy", max_size=4), min_size=1, max_size=8),
       data=st.data())
def test_replace_lines_matches_model_and_undo_restores(initial, data):
    d = Document(initial)
    rows = sorted(data.draw(st.sets(st.integers(0, len(initial) - 1))))
    new = [data.draw(st.text(alphabet="xyz", max_size=4)) for _ in rows]
    expected = list(initial)
    for r, t in zip(rows, new):
        expected[r] = t
    changed = sum(initial[r] != t for r, t in zip(rows, new))
    assert d.replace_lines(rows, new) == changed
    assert d.lines == expected
    assert d.modified == bool(changed)
    d.undo()
    assert d.lines == initial
    d.redo()
    assert d.lines == expected

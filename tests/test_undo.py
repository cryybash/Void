"""Undo/redo through the editor, plus auto-indent helpers.

The Document-level undo tree is tested in test_document.py.
"""

from void.headless import make_editor, feed
from void.modes.editor import indent_for_new_line


def _ed(text, row=0, col=0):
    return make_editor(text.split("\n"), row, col)


def test_undo_restores_text_and_cursor():
    ed = _ed("abc", 0, 1)
    feed(ed, "ichanged<Esc>")
    feed(ed, "u")
    assert ed.doc.lines == ["abc"]
    assert ed.cursor.pos == (0, 1)


def test_redo_after_undo():
    ed = _ed("abc")
    feed(ed, "xu<C-r>")
    assert ed.doc.lines == ["bc"]


def test_undo_with_nothing_to_undo_does_nothing():
    ed = _ed("abc")
    feed(ed, "u<C-r>")
    assert ed.doc.lines == ["abc"]
    assert not ed.doc.modified


def test_new_change_after_undo_starts_a_branch():
    ed = _ed("a")
    feed(ed, "xu")
    feed(ed, "ib<Esc>")
    assert not ed.doc.can_redo          # the new change is the newest leaf
    assert len(ed.doc.root.children) == 2


def test_insert_session_is_one_step_and_does_not_copy_the_file():
    ed = make_editor(["x" * 80] * 10_000, 5000, 0)
    feed(ed, "ihello<CR>world<Esc>")
    node = ed.doc.current
    assert len(node.edits) <= 2           # typing is coalesced, never a file copy
    feed(ed, "u")
    assert ed.doc.lines[5000] == "x" * 80 and len(ed.doc) == 10_000


def test_undo_count():
    ed = _ed("abcd")
    feed(ed, "xxx2u")
    assert ed.doc.lines == ["bcd"]


def test_indent_for_new_line():
    assert indent_for_new_line("    foo") == "    "
    assert indent_for_new_line("if x:") == "    "
    assert indent_for_new_line("  if x:") == "      "


def test_auto_indent_after_colon():
    ed = _ed("def f():", 0, 8)
    feed(ed, "i<CR>")
    assert ed.doc.lines == ["def f():", "    "]
    assert ed.cursor.pos == (1, 4)

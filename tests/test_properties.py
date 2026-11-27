"""Property tests over random key sequences driving the whole editor."""

from hypothesis import HealthCheck, given, settings
from hypothesis import strategies as st

from void.headless import feed, make_editor

# Keys that edit, move, select and repeat. Excluded: ':' and '/' (prompts),
# tab and panel switching, which aren't about the text.
_KEYS = [
    "h", "j", "k", "l", "w", "b", "e", "0", "^", "$", "G", "gg",
    "x", "dd", "dw", "d$", "de", "dj", "cw", "cc", "yy", "yw", "p", "P",
    ">>", "<lt><lt>", "o", "O", "i", ".", "2", "3", "u", "<C-r>",
    "v", "V", "<C-v>", "d", "y", "c", ">",
    "a", "b", " ", "(", '"', "<CR>", "<BS>", "<Del>", "<Esc>", "<Tab>",
    "<Left>", "<Right>", "<Up>", "<Down>", "<Home>", "<End>",
]

_texts = st.lists(st.text(alphabet="ab (\t", max_size=6), min_size=1, max_size=5)
_key_seqs = st.lists(st.sampled_from(_KEYS), max_size=40)


def _undo_all(ed):
    feed(ed, "<Esc><Esc>")
    while ed.doc.can_undo:
        feed(ed, "u")


@settings(max_examples=300, deadline=None, suppress_health_check=[HealthCheck.too_slow])
@given(lines=_texts, keys=_key_seqs)
def test_undoing_everything_restores_the_original(lines, keys):
    ed = make_editor(lines)
    feed(ed, "".join(keys))
    feed(ed, "<Esc><Esc>")               # close any open insert session
    edited, rev = list(ed.doc.lines), ed.doc.rev
    _undo_all(ed)
    assert ed.doc.lines == lines
    assert not ed.doc.modified
    # ...and redo walks back along the same branch to where we were
    while ed.doc.rev != rev:
        assert ed.doc.can_redo
        feed(ed, "<C-r>")
    assert ed.doc.lines == edited


@settings(max_examples=300, deadline=None, suppress_health_check=[HealthCheck.too_slow])
@given(lines=_texts, keys=_key_seqs)
def test_cursor_always_inside_the_document(lines, keys):
    ed = make_editor(lines)
    for k in keys:
        feed(ed, k)
        row, col = ed.cursor.pos
        assert 0 <= row < len(ed.doc)
        assert 0 <= col <= len(ed.doc[row])
        assert ed.doc.lines, "document must keep at least one line"

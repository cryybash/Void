import pytest
from hypothesis import given, settings
from hypothesis import strategies as st

from void.config.colors import (COLOR_COMMENT, COLOR_KEYWORD, COLOR_NORMAL,
                                COLOR_NUMBER, COLOR_STRING)
from void.ui.syntax import LANGUAGES, detect_language, tokenize_line


def _colors_of(tokens, text):
    return [color for tok, color in tokens if tok == text]


def test_detect_language():
    assert detect_language("x.py") == "python"
    assert detect_language("x.c") == "c"
    assert detect_language("README") is None
    assert detect_language(None) is None


def test_unknown_language_is_plain():
    assert tokenize_line("anything", None) == [("anything", COLOR_NORMAL)]


def test_python_keyword_string_comment_number():
    tokens = tokenize_line("if x: s = 'hi'  # note 42", "python")
    assert COLOR_KEYWORD in _colors_of(tokens, "if")
    assert any(color == COLOR_STRING for _, color in tokens)
    assert tokens[-1] == ("# note 42", COLOR_COMMENT)


def test_number_token():
    tokens = tokenize_line("x = 123", "python")
    assert COLOR_NUMBER in _colors_of(tokens, "123")


def test_c_line_comment():
    tokens = tokenize_line("int x; // hi", "c")
    assert tokens[-1] == ("// hi", COLOR_COMMENT)


# Tokens must cover the line exactly: concatenating them gives the input back.
_line = st.text(alphabet=st.sampled_from(list("abfif x=0123'\"#{}/\\_.( )@")), max_size=40)


@settings(max_examples=500, deadline=None)
@given(line=_line, lang=st.sampled_from(sorted(LANGUAGES)))
def test_tokens_reconstruct_line(line, lang):
    tokens = tokenize_line(line, lang)
    assert "".join(tok for tok, _ in tokens) == line



@pytest.mark.parametrize("line", ["f'{x", "f'{", "f\"a{b"])
def test_unclosed_fstring_brace_renders_verbatim(line):
    tokens = tokenize_line(line, "python")
    assert "".join(tok for tok, _ in tokens) == line


# --- multi-line constructs (Phase 2 stateful lexer) ----------------------------

from void.core.document import Document  # noqa: E402
from void.ui.syntax import IN_COMMENT, Highlighter, tokenize  # noqa: E402


def test_python_triple_string_spans_lines():
    tokens, state = tokenize('x = """start', "python")
    assert state == ("string", '"""')
    tokens, state = tokenize("if while for", "python", state)
    assert tokens == [("if while for", COLOR_STRING)]
    tokens, state = tokenize('end""" if', "python", state)
    assert state is None
    assert tokens[0] == ('end"""', COLOR_STRING)
    assert COLOR_KEYWORD in _colors_of(tokens, "if")


def test_c_block_comment_spans_lines():
    _, state = tokenize("int x; /* start", "c")
    assert state == IN_COMMENT
    tokens, state = tokenize("return 1;", "c", state)
    assert tokens == [("return 1;", COLOR_COMMENT)]
    tokens, state = tokenize("*/ return", "c", state)
    assert state is None and COLOR_KEYWORD in _colors_of(tokens, "return")


def test_single_line_block_comment():
    tokens, state = tokenize("a /* b */ return", "c")
    assert state is None
    assert ("/* b */", COLOR_COMMENT) in tokens


def test_highlighter_invalidates_below_an_edit():
    doc = Document(['"""', "if", '"""', "if"])
    hl = Highlighter(doc, "python")
    assert hl.tokens(1) == [("if", COLOR_STRING)]
    assert COLOR_KEYWORD in _colors_of(hl.tokens(3), "if")
    doc.delete((0, 0), (0, 3))           # remove the opening quotes
    assert COLOR_KEYWORD in _colors_of(hl.tokens(1), "if")
    assert _colors_of(hl.tokens(3), "if") == [COLOR_STRING]


def test_highlighter_far_jump_resyncs_instead_of_lexing_everything():
    doc = Document(["x = 1"] * 50_000)
    hl = Highlighter(doc, "python")
    hl.tokens(49_999)
    assert len(hl._states) < 10          # no cached states were built for the jump

"""The Nim core's language tables are generated from void/ui/syntax.py."""

import subprocess
import sys
from pathlib import Path

from void.ui.syntax import LANGUAGES, detect_language, tokenize
from void.config.colors import COLOR_COMMENT, COLOR_DEFINITION, COLOR_FUNC_NAME, COLOR_KEYWORD

ROOT = Path(__file__).resolve().parent.parent


def test_generated_nim_tables_are_up_to_date():
    r = subprocess.run([sys.executable, "tools/gen_syntax_tables.py", "--check"],
                       cwd=ROOT, capture_output=True, text=True)
    assert r.returncode == 0, r.stdout + r.stderr


def test_every_word_fits_the_nim_tables():
    for lang, cfg in LANGUAGES.items():
        for key in ("keywords", "definitions", "builtins", "boolean"):
            for w in cfg[key]:
                assert 1 <= len(w.encode()) <= 24 and w.isascii(), (lang, w)


def test_at_least_the_big_languages():
    want = {"python", "c", "cpp", "rust", "javascript", "typescript", "nim", "java", "csharp",
            "go", "sql", "php", "kotlin", "swift", "ruby", "r", "dart", "lua", "shell", "html",
            "css", "scala", "perl", "haskell", "zig"}
    assert want <= set(LANGUAGES)


def test_detection_of_new_languages():
    assert detect_language("void.nim") == "nim"
    assert detect_language("x.ts") == "typescript"
    assert detect_language("x.js") == "javascript"
    assert detect_language("PKGBUILD") == "shell"
    assert detect_language("x.css") == "css"
    assert detect_language("x.cs") == "csharp"


def _colours(line, lang, state=None):
    return {text: colour for text, colour in tokenize(line, lang, state)[0]}


def test_nim_proc_name_comment_and_block_comment():
    c = _colours("proc greet*(name: string) = echo name # hi", "nim")
    assert c["proc"] == COLOR_DEFINITION and c["greet"] == COLOR_FUNC_NAME
    assert c["# hi"] == COLOR_COMMENT
    toks, state = tokenize("x #[ open", "nim")
    assert state is not None
    toks, state = tokenize("still ]# if", "nim", state)
    assert toks[0] == ("still ]#", COLOR_COMMENT) and state is None


def test_lua_sql_haskell_html_comments():
    assert tokenize("x = 1 -- note", "lua")[0][-1] == ("-- note", COLOR_COMMENT)
    assert tokenize("--[[ open", "lua")[1] is not None
    assert _colours("SELECT x FROM t", "sql")["SELECT"] == COLOR_KEYWORD
    assert _colours("select x from t", "sql")["select"] == COLOR_KEYWORD
    assert tokenize("{- a -} x", "haskell")[0][0] == ("{- a -}", COLOR_COMMENT)
    # no line comment: nothing turns into one, and the tokens still cover the line
    toks, state = tokenize("<p>a // b # c</p>", "html")
    assert "".join(t for t, _ in toks) == "<p>a // b # c</p>"
    assert COLOR_COMMENT not in {c for _, c in toks} and state is None

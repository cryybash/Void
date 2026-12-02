## Tokenizer and highlighter. tests/test_voidcore_syntax.py (repo root)
## compares them with the Python spec on random input; these are readable
## cases plus the highlighter's cache invariant: whatever edits happen, its
## tokens equal a fresh lex of the whole document from the top.

import std/[random, strutils]
import unittest2
import voidcore/[document, syntax]

proc show(line: string, lang: Lang, state = NoState): seq[(string, TokenKind)] =
  for t in tokenize(line, lang, state)[0]:
    result.add (line[t.start ..< t.stop], t.kind)

suite "tokenize":
  test "keywords, names, strings, comments, numbers":
    check show("def foo(x): return 0x1F  # hi", langPython) == @[
      ("def", tkDefinition), (" ", tkNormal), ("foo", tkFuncName), ("(", tkNormal),
      ("x", tkNormal), (")", tkNormal), (":", tkNormal), (" ", tkNormal),
      ("return", tkDefinition), (" ", tkNormal), ("0x1F", tkNumber), (" ", tkNormal),
      (" ", tkNormal), ("# hi", tkComment)]
    check show("if True: print('a\\'b')", langPython)[2 .. 3] == @[
      ("True", tkBool), (":", tkNormal)]
    check show("'a\\'b'", langPython) == @[("'a\\'b'", tkString)]

  test "f-strings":
    check show("f\"a{x}b\"", langPython) == @[
      ("f", tkString), ("\"", tkString), ("a", tkString), ("{", tkKeyword),
      ("x", tkNormal), ("}", tkKeyword), ("b", tkString), ("\"", tkString)]
    # a lone backslash at the end used to hang the Python lexer
    check show("f\"a\\", langPython) == @[
      ("f", tkString), ("\"", tkString), ("a\\", tkString)]
    check show("f'\\é'", langPython) == @[
      ("f", tkString), ("'", tkString), ("\\é", tkString), ("'", tkString)]

  test "multi-line strings and block comments carry state":
    let (t1, s1) = tokenize("x = \"\"\"doc", langPython)
    check s1 == inString('"')
    check t1[^1].kind == tkString
    let (t2, s2) = tokenize("still \"\"\" + 1", langPython, s1)
    check s2 == NoState
    check t2[0] == Token(start: 0, stop: 9, kind: tkString)
    check tokenize("a /* b", langC)[1] == InComment
    check tokenize("b */ c", langC, InComment)[1] == NoState
    check tokenize("no end", langC, InComment)[1] == InComment
    # Python has no block comments: the state is ignored
    check tokenize("x", langPython, InComment)[1] == NoState

  test "directives, decorators, unicode classes":
    check show("#include <x>", langC)[0] == ("#include", tkDecorator)
    check show("  @app.route", langPython) == @[
      (" ", tkNormal), (" ", tkNormal), ("@app.route", tkDecorator)]
    check show("é1 ²3", langPython) == @[
      ("é1", tkNormal), (" ", tkNormal), ("²3", tkNumber)]
    check show("中\u0301", langRust) == @[("中", tkNormal), ("\u0301", tkNormal)]

  test "no language: one plain token, even when empty":
    check tokenize("", langNone)[0] == @[Token(start: 0, stop: 0, kind: tkNormal)]
    check tokenize("", langPython)[0].len == 0

  test "detectLanguage":
    check detectLanguage("a/b.py") == langPython
    check detectLanguage("x.h") == langC
    check detectLanguage("x.hh") == langCpp
    check detectLanguage("x.tsx") == langTypeScript
    check detectLanguage("x.mjs") == langJavaScript
    check detectLanguage("src/void.nim") == langNim
    check detectLanguage("x.go") == langGo
    check detectLanguage("PKGBUILD") == langShell
    check detectLanguage("a.css") == langCss
    check detectLanguage("a.cs") == langCSharp
    check detectLanguage("x.txt") == langNone
    check detectLanguage("") == langNone

proc freshLex(d: Document, lang: Lang): seq[seq[Token]] =
  var st = NoState
  for r in 0 ..< d.len:
    let (t, s) = tokenize(d[r], lang, st)
    result.add t
    st = s

suite "highlighter":
  test "cache matches a fresh lex after random edits, undo and redo":
    var rng = initRand(11)
    const pieces = ["\"\"\"", "/*", "*/", "x", " ", "def f", "'", "\n", "#", "\"\"\"\n"]
    for lang in [langPython, langC]:
      for round in 0 ..< 200:
        var lines: seq[string]
        for i in 0 ..< rng.rand(1 .. 30):
          var l = ""
          for k in 0 ..< rng.rand(4): l.add pieces[rng.rand(pieces.high)]
          lines.add l.replace("\n", "")
        let d = newDocument(lines)
        let h = newHighlighter(d, lang, syncLines = 1_000_000)
        for step in 0 ..< 20:
          case rng.rand(4)
          of 0:
            let r = rng.rand(d.bottom)
            let p = (r, rng.rand(d.lineLen(r)))
            d.insert(p, pieces[rng.rand(pieces.high)])
          of 1:
            let r = rng.rand(d.bottom)
            d.delete((r, 0), (min(r + 1, d.bottom), 0))
          of 2: discard d.undo()
          of 3: discard d.redo()
          else:
            d.replaceLines([rng.rand(d.bottom)], ["\"\"\" */"])
          let want = freshLex(d, lang)
          # read rows in a random order: the cache fills lazily
          for k in 0 ..< 5:
            let r = rng.rand(d.bottom)
            check h.tokens(r) == want[r]
        h.close()

  test "far jumps resync from syncLines above":
    var lines: seq[string]
    lines.add "\"\"\""                 # opens a string nobody closes
    for i in 0 ..< 100: lines.add "x = 1"
    let d = newDocument(lines)
    let h = newHighlighter(d, langPython, syncLines = 10)
    # 100 - 1 > 10: resync from row 90 sees no string (like Vim's minlines)
    check h.tokens(100)[0].kind == tkNormal
    check h.cachedLines == 1
    # walking down fills the cache and finds the string
    let h2 = newHighlighter(d, langPython, syncLines = 1000)
    check h2.tokens(100)[0].kind == tkString
    check h2.cachedLines == 101
    h.close()
    h2.close()

  test "close stops listening":
    let d = newDocument(@["a", "b"])
    let h = newHighlighter(d, langPython)
    discard h.tokens(1)
    h.close()
    d.insert((0, 0), "\"\"\"")
    check h.cachedLines == 2          # not invalidated any more

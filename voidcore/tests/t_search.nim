## Search and replace. tests/test_voidcore_search.py (repo root) compares
## patterns, find-all, find-next, substitute, confirm and the search motions
## with the Python spec on random input; these are readable cases plus what
## only Nim has (the two regex variants, the chunked whole-document search).

import std/[options, strutils, sequtils]
import unittest2
import voidcore/[document, search, motions]

proc spans(q, line: string, ic = false): seq[(int, int)] =
  compilePattern(q, ic).lineSpans(line)

proc finds(lines: seq[string], q: string, ic = false): seq[(int, int, int)] =
  let s = newSearchState(ignorecase = ic)
  s.findAll(newDocument(lines), q)
  for i, m in s.matches: result.add (m.row, m.col, s.ends[i])

proc perLine(lines: seq[string], q: string, ic = false): seq[(int, int, int)] =
  ## The same search, one line at a time (the reference for the chunked one).
  let p = compilePattern(q, ic)
  for r, l in lines:
    for (a, e) in p.lineSpans(l): result.add (r, a, e)

suite "patterns":
  test "Python syntax, Vim word bounds and case switches":
    check spans("f.o", "foo fxo") == @[(0, 3), (4, 7)]
    check spans("\\<foo\\>", "foo xfoox foo_ (foo)") == @[(0, 3), (16, 19)]
    check spans("\\cFOO", "foo Foo") == @[(0, 3), (4, 7)]
    check spans("\\Cfoo", "foo Foo", ic = true) == @[(0, 3)]
    check spans("(?i)é", "É é") == @[(0, 1), (2, 3)]
    check spans("a{,2}b", "aaab") == @[(1, 4)]
    check spans("a{0}b", "ab") == @[(1, 2)]
    check spans("{foo} a{x", "{foo} a{x") == @[(0, 9)]
    check spans("(?#note)x", "x") == @[(0, 1)]
    check spans("\\101\\0", "A\0") == @[(0, 2)]
    check spans("[]a]+", "]a]") == @[(0, 3)]
    check spans("[[:alpha:]]", "a] :]") == @[(0, 2), (3, 5)]   # "[" in a class is literal
    check spans("(?x) a b  # comment", "ab") == @[(0, 2)]

  test "Python's \\w \\s \\b on any text (not nim-regex's)":
    # U+0301 (combining) is not a word character in Python; ² is
    check spans("\\w+", "é²") == @[(0, 1), (2, 3)]
    check spans("\\s", "\x1c\u0085") == @[(0, 1), (1, 2)]
    check spans("\\bx", "́x") == @[(1, 2)]

  test "errors":
    for q in ["fo(", "a)", "[a", "a**", "^*", "\\q", "a{3,1}", "(?P<1>a)", "(?<n>a)",
              "a(?i)", "\\", "(a)\\1", "(?>a)", "a*+", "\\N{BULLET}", "(?P<n>a)(?P<n>b)"]:
      expect PatternError:
        discard compilePattern(q)

  test "smartcase only with ignorecase, and not after a backslash":
    check compilePattern("Foo", true, true).caseless == false
    check compilePattern("foo", true, true).caseless == true
    check compilePattern("\\Woo", true, true).caseless == true
    check compilePattern("Foo", false, true).caseless == false

  test "plain text takes the fast paths":
    check compilePattern("foo bar").literal == "foo bar"
    check compilePattern("foo\\C").literal == "foo"
    check compilePattern("foo", true).literal == ""
    check compilePattern("foo", true).folded == "foo"
    check compilePattern("Fé", true).folded == ""      # not ASCII: the regex decides
    check compilePattern("a.b").literal == ""

  test "literalPattern escapes like re.escape":
    check literalPattern("a.b->c") == "a\\.b\\->c"
    check literalPattern("foo", (true, true)) == "\\<foo\\>"
    check literalPattern("<x>") == "<x>"             # never Vim's \< \>

suite "finding":
  test "whole document = line by line, across chunks and variants":
    var lines: seq[string]
    for i in 0 ..< 5000:
      lines.add (if i mod 7 == 0: "café foo" elif i mod 5 == 0: "" else: "foo bar ipsum " & $i)
    for q in ["foo", "\\bip\\w+m\\b", "\\<bar\\>", "caf.", "[^ ]+$", "^", "x*", "\\s+",
              "\\cFOO", "o\\b"]:
      check finds(lines, q) == perLine(lines, q)
    check finds(lines, "FOO", ic = true) == perLine(lines, "FOO", ic = true)

  test "first match per line, rows":
    let d = newDocument(@["a a", "b", "a"])
    let s = newSearchState()
    s.findAll(d, some("a"), firstOnly = true)
    check s.matches == @[(0, 0), (2, 0)]
    s.findAll(d, some("a"), rows = some(@[0, 1]))
    check s.matches == @[(0, 0), (0, 2)]
    check s.matchInfo(d) == "[2]"

  test "findNext wraps both ways":
    let d = newDocument(@["x foo", "y", "foo z"])
    let s = newSearchState()
    s.setQuery("foo")
    check s.findNext(d, (0, 2)) == some((2, 0))
    check s.findNext(d, (2, 0)) == some((0, 2))
    check s.findNext(d, (2, 0), forward = false) == some((0, 2))
    check s.findNext(d, (0, 2), forward = false) == some((2, 0))

  test "matches go stale after an edit; n searches again":
    let d = newDocument(@["foo"])
    let s = newSearchState()
    s.findAll(d, "foo")
    d.insert((0, 0), "foo ")
    check s.matchInfo(d) == ""
    var c = initLineCache(d)
    let t = motionNamed("search_next")(c, cursorAt((0, 0)), initContext(search = s))
    check t.get.pos == (0, 4)
    check s.matches.len == 2

suite "replacing":
  test "substitute: literal, regex groups, line breaks, one undo step":
    let d = newDocument(@["a foo foo", "bar", "foo"])
    let s = newSearchState()
    check s.substitute(d, "foo", "x") == 3
    check d.text == "a x x\nbar\nx"
    check s.linesChanged == 2 and s.lastRow == 2
    discard d.undo()
    check s.substitute(d, "(f)(o+)", "\\2\\1[\\0]") == 3
    check d.text == "a oof[foo] oof[foo]\nbar\noof[foo]"
    discard d.undo()
    check s.substitute(d, "foo", "1\\n2", every = false) == 2
    check d.text == "a 1\n2 foo\nbar\n1\n2"
    check s.lastRow == 4
    discard d.undo()
    check d.text == "a foo foo\nbar\nfoo"
    check not d.canUndo

  test "a bad replacement is an error only when something matches":
    let d = newDocument(@["abc"])
    let s = newSearchState()
    check s.substitute(d, "z", "\\9") == 0
    expect PatternError:
      discard s.substitute(d, "b", "\\9")
    expect PatternError:
      discard s.startConfirm(d, "b", "\\g<nope>")

  test "templates: octal, named groups, unknown escapes kept":
    let d = newDocument(@["ab"])
    let s = newSearchState()
    check s.substitute(d, "(?P<x>a)", "\\g<x>\\101\\&\\t") == 1
    check d[0] == "aA\\&\tb"

  test "confirm walks the matches found at the start":
    let d = newDocument(@["ab ab", "ab"])
    let s = newSearchState()
    check s.startConfirm(d, "ab", "abab") == 3
    check s.replaceCurrent(d)
    check s.skipCurrent()
    check s.replaceCurrent(d) == false
    check d.text == "abab ab\nabab"
    check s.replacedCount == 2

suite "search motions":
  test "* # g* g# and n N with counts":
    let d = newDocument(@["foo foobar foo", "x foo"])
    let s = newSearchState()
    var c = initLineCache(d)
    proc go(name: string, pos: Pos, count = 1): Option[Pos] =
      let t = motionNamed(name)(c, cursorAt(pos), initContext(count, search = s))
      if t.isSome: some(t.get.pos) else: none(Pos)
    check go("search_word_forward", (0, 1)) == some((0, 11))
    check go("search_next", (0, 11)) == some((1, 2))
    check go("search_prev", (1, 2)) == some((0, 11))
    check go("search_word_backward", (0, 0)) == some((1, 2))
    check go("search_next", (1, 2)) == some((0, 11))      # n keeps #'s direction
    check go("search_text_forward", (0, 0)) == some((0, 4))
    check go("search_word_forward", (0, 0), count = 2) == some((1, 2))
    check motionNamed("search_next")(c, cursorAt((0, 0)), initContext()).isNone  # no state

## Motions and text objects. tests/test_voidcore_motions.py (repo root)
## compares every motion and text object with the Python spec on random
## documents; these are readable cases plus what only Nim has (the line
## cache).

import std/[options, strutils, unicode]
import unittest2
import voidcore/[document, motions, textobjects]

proc mv(text, name: string, pos: Pos, count = 1, op = false, ch = "",
        explicit = false, hint = -1): Option[Pos] =
  let d = newDocument(text)
  var c = initLineCache(d)
  let t = motionNamed(name)(c, cursorAt(pos, hint), initContext(count, explicit, op, ch))
  if t.isSome: some t.get.pos else: none(Pos)

proc obj(text, name: string, pos: Pos, inner: bool, count = 1): Option[(Pos, Pos, TargetKind)] =
  let d = newDocument(text)
  var c = initLineCache(d)
  let o = textObjectNamed(name)(c, pos, count, inner, none(Selection))
  if o.isSome: some (o.get.start, o.get.stop, o.get.kind) else: none((Pos, Pos, TargetKind))

suite "motions":
  test "h l stop at the line edges":
    check mv("abc", "left", (0, 0)).isNone
    check mv("abc", "right", (0, 2)).isNone
    check mv("abc", "right", (0, 2), op = true) == some((0, 3))
    check mv("abc", "right", (0, 0), count = 9) == some((0, 2))

  test "j k keep the column hint":
    check mv("abcdef\nx\nabcdef", "down", (0, 4), hint = 4) == some((1, 1))
    check mv("abcdef\nx\nabcdef", "down", (1, 1), hint = 4) == some((2, 4))

  test "words, across lines and punctuation":
    check mv("foo.bar baz", "word_forward", (0, 0)) == some((0, 3))
    check mv("foo\n\nbar", "word_forward", (0, 0)) == some((1, 0))   # empty line is a word
    check mv("foo bar", "word_backward", (0, 5)) == some((0, 4))
    check mv("foo bar", "word_end", (0, 0)) == some((0, 2))
    check mv("a b", "word_forward", (0, 0)) == some((0, 2))     # Python isspace

  test "dw on the last word of a line stops at its end":
    check mv("foo bar\n  baz", "word_forward", (0, 4), op = true) == some((0, 7))

  test "f t F T and the T repeat at column 0":
    check mv("a.b.c", "find_char_forward", (0, 0), ch = ".", count = 2) == some((0, 3))
    check mv("a.b.c", "till_char_forward", (0, 0), ch = ".") == some((0, 0))
    check mv("a.b.c", "find_char_backward", (0, 4), ch = ".") == some((0, 3))
    let d = newDocument("xyz x")
    var c = initLineCache(d)
    check repeatFind("till_char_backward", c, cursorAt((0, 0)), initContext(ch = "x")).isNone

  test "% matches across lines; N% goes to a line":
    check mv("f(a,\n  [b])", "match_pair", (0, 0)) == some((1, 5))
    check mv("f(a,\n  [b])", "match_pair", (1, 3)) == some((1, 2))   # to "]", then back
    check mv("a\nb\nc\nd", "match_pair", (0, 0), count = 50, explicit = true) == some((1, 0))

  test "word under the cursor":
    check wordUnderCursor("  foo.bar".toRunes, 0) == some((2, 5))
    check wordUnderCursor("  ...  ".toRunes, 0) == some((2, 5))
    check wordUnderCursor("   ".toRunes, 0).isNone

  test "the line cache survives more rows than it has slots":
    var lines: seq[string]
    for i in 0 ..< 300: lines.add "w" & $i & " x"
    let d = newDocument(lines)
    var c = initLineCache(d)
    for row in countdown(299, 0):
      check c.line(row).len == ("w" & $row & " x").len
    let t = c.wordForward(cursorAt((0, 0)), initContext(count = 2 * 300 - 1))
    check t.get.pos == (299, 5)
    # % scanning 200 rows back
    let src = "{" & "\n".repeat(200) & "}"
    check mv(src, "match_pair", (200, 0)) == some((0, 0))

suite "text objects":
  test "iw aw":
    check obj("foo bar baz", "word", (0, 5), true) == some(((0, 4), (0, 6), tkInclusive))
    check obj("foo bar baz", "word", (0, 5), false) == some(((0, 4), (0, 7), tkInclusive))
    check obj("foo bar", "word", (0, 5), false) == some(((0, 3), (0, 6), tkInclusive))

  test "quotes":
    check obj("say \"hi there\" ok", "double_quote", (0, 6), true) ==
      some(((0, 5), (0, 13), tkExclusive))
    check obj("say \"hi there\" ok", "double_quote", (0, 6), false) ==
      some(((0, 4), (0, 15), tkExclusive))
    check obj("a \\\"b\\\" c", "double_quote", (0, 0), true).isNone

  test "blocks":
    check obj("f(a, (b))", "paren", (0, 3), true) == some(((0, 2), (0, 7), tkInclusive))
    check obj("f(a, (b))", "paren", (0, 6), true, count = 2) == some(((0, 2), (0, 7), tkInclusive))
    check obj("x = 1", "paren", (0, 0), true).isNone
    check obj("if {\n  a\n}", "brace", (1, 2), true) == some(((1, 0), (2, 0), tkExclusive))

  test "paragraphs":
    check obj("a\nb\n\nc", "paragraph", (0, 0), true) == some(((0, 0), (1, 0), tkLinewise))
    check obj("a\nb\n\nc", "paragraph", (0, 0), false) == some(((0, 0), (2, 0), tkLinewise))

  test "sentences":
    let o = obj("One. Two three. Four", "sentence", (0, 7), true)
    check o.get[0] == (0, 5)

  test "tags, case-insensitive names":
    check obj("<a><b>hi</b></a>", "tag", (0, 7), true) == some(((0, 6), (0, 7), tkInclusive))
    check obj("<a><b>hi</b></a>", "tag", (0, 7), false) == some(((0, 3), (0, 11), tkInclusive))
    check obj("<DIV>x</div>", "tag", (0, 5), true) == some(((0, 5), (0, 5), tkInclusive))
    check obj("no tags", "tag", (0, 2), true).isNone

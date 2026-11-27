## Display widths and grapheme clusters. The widths are checked against
## void/core/textwidth.py over every code point by
## tests/test_voidcore_width.py (repo root); these are the readable cases.

import std/[sequtils, unicode]
import unittest2
import voidcore/textwidth

proc w(s: string): int = charWidth(s.runeAt(0))

proc clusters(s: string): seq[string] =
  for (a, b) in graphemes(s): result.add s[a ..< b]

suite "textwidth: char widths":
  test "ASCII and controls are one cell":
    check w("a") == 1
    check w(" ") == 1
    check w("\x01") == 1
    check w("\x7f") == 1
    check w("\u0085") == 1

  test "wide and fullwidth":
    check w("中") == 2
    check w("Ａ") == 2
    check w("😀") == 2
    check w("가") == 2

  test "zero width":
    check w("\u0301") == 0       # combining acute
    check w("\u200B") == 0
    check w("\u200D") == 0
    check w("\uFEFF") == 0
    check w("\uFE0F") == 0
    check w("\u20DD") == 0       # Me
    check w("\u00AD") == 0       # soft hyphen, Cf

  test "ambiguous and neutral are narrow":
    check w("é") == 1
    check w("α") == 1
    check w("─") == 1

  test "display char":
    check displayChar(Rune(1)) == Rune(0xB7)
    check displayChar(Rune(0x9F)) == Rune(0xB7)
    check displayChar(Rune(ord('x'))) == Rune(ord('x'))

suite "textwidth: lines":
  test "tabs advance to the next stop":
    check advance(Rune(9), 0, 4) == 4
    check advance(Rune(9), 3, 4) == 4
    check advance(Rune(9), 4, 4) == 8
    check displayWidth("a\tb", 4) == 5
    check displayWidth("\t", 4, startCol = 2) == 2

  test "mixed widths":
    check displayWidth("a中b", 4) == 4
    check displayWidth("e\u0301", 4) == 1
    check displayWidth("", 4) == 0

  test "colToX and xToCol":
    let line = "a\t中b"
    check (0 .. 5).mapIt(colToX(line, it, 4)) == @[0, 1, 4, 6, 7, 7]
    check (0 .. 8).mapIt(xToCol(line, it, 4)) == @[0, 1, 1, 1, 2, 2, 3, 4, 4]
    check colToX(line, -3, 4) == 0

  test "render plain text":
    check renderSegment("hello", 0, 0, 10, 4) == (0, "hello", 5)
    check renderSegment("hello", 0, 2, 2, 4) == (0, "ll", 5)
    check renderSegment("hello", 3, 0, 10, 4) == (3, "hello", 8)
    check renderSegment("hello", 0, 7, 3, 4) == (0, "", 5)
    check renderSegment("hello", 10, 0, 3, 4) == (10, "", 15)

  test "render tabs, wide chars cut by the edges, controls":
    check renderSegment("a\tb", 0, 0, 10, 4) == (0, "a   b", 5)
    check renderSegment("中x", 0, 1, 10, 4) == (0, " x", 3)
    check renderSegment("x中", 0, 0, 2, 4) == (0, "x ", 3)
    check renderSegment("\x01z", 0, 0, 5, 4) == (0, "·z", 2)
    check renderSegment("e\u0301", 0, 0, 5, 4) == (0, "e\u0301", 1)

suite "textwidth: grapheme clusters":
  test "plain and combining":
    check clusters("abc") == @["a", "b", "c"]
    check clusters("e\u0301x") == @["e\u0301", "x"]
    check clusters("") == newSeq[string]()

  test "CRLF stays together, controls stand alone":
    check clusters("a\r\nb") == @["a", "\r\n", "b"]
    check clusters("\x01\u0301") == @["\x01", "\u0301"]

  test "emoji ZWJ sequences, modifiers, variation selectors":
    check clusters("👩\u200D💻!") == @["👩\u200D💻", "!"]
    check clusters("👍🏽x") == @["👍🏽", "x"]
    check clusters("❤\uFE0F") == @["❤\uFE0F"]
    check clusters("a\u200Db") == @["a\u200D", "b"]     # ZWJ joins only pictographs

  test "flags pair up":
    check clusters("🇫🇷🇩🇪") == @["🇫🇷", "🇩🇪"]
    check clusters("🇫🇷🇩") == @["🇫🇷", "🇩"]

  test "Hangul jamo":
    check clusters("\u1100\u1161\u11A8가") == @["\u1100\u1161\u11A8", "가"]
    check clusters("가\u11A8") == @["가\u11A8"]

  test "graphemeStart":
    let s = "ae\u0301b"
    check graphemeStart(s, 0) == 0
    check graphemeStart(s, 1) == 1
    check graphemeStart(s, 2) == 1      # inside the combining mark
    check graphemeStart(s, 4) == 4
    check graphemeStart(s, s.len) == 4
    check graphemeEnd(s, 1) == 4

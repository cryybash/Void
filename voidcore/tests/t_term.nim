## The terminal layer and the VT emulator.
##  * parser: real terminal byte sequences, whole and one byte at a time
##  * key strings for the editor and key bytes for a child program
##  * renderer: random grids -> render -> replayed through `Vt` -> must equal
##    the target grid (wide chars, clusters, truecolor, undercurl, diffs and
##    full repaints); 256- and 16-colour output
##  * Vt: what prompt_toolkit / rich / full-screen programs send

import std/[random, unicode, strutils, monotimes, times]
import unittest2
import voidui/[term, vt]

proc parseAll(bytes: string, oneByOne = false): string =
  var p: Parser
  var evs: seq[Event]
  if oneByOne:
    for c in bytes:
      p.feed([c])
      evs.add p.events()
  else:
    p.feed(bytes)
    evs.add p.events()
  evs.add p.events(flush = true)
  for e in evs: result.add $e

suite "input parser":
  const cases = [
    ("a", "<a>"), ("é€𝄞", "<é><€><𝄞>"),
    ("\r", "<Enter>"), ("\t", "<Tab>"), ("\x7f", "<Backspace>"), ("\x01", "<C-a>"),
    ("\x1a", "<C-z>"), ("\x00", "<C- >"), ("\x1d", "<C-]>"),
    ("\e", "<Esc>"), ("\e\e", "<Esc><Esc>"), ("\ex", "<A-x>"), ("\eé", "<A-é>"),
    ("\e\x01", "<C-A-a>"),
    ("\e[A\e[B\e[C\e[D", "<Up><Down><Right><Left>"),
    ("\eOA\eOH\eOP", "<Up><Home><F1>"),
    ("\e[1;5C", "<C-Right>"), ("\e[1;2A", "<S-Up>"), ("\e[1;3D", "<A-Left>"),
    ("\e[1;6H", "<C-S-Home>"),
    ("\e[3~\e[5~\e[6~\e[2~", "<Delete><PageUp><PageDown><Insert>"),
    ("\e[1~\e[4~\e[7~\e[8~", "<Home><End><Home><End>"),
    ("\e[15~\e[24~\e[3;5~", "<F5><F12><C-Delete>"),
    ("\e[1;5P", "<C-F1>"), ("\e[Z", "<S-Tab>"), ("\e[20~", "<F9>"),
    ("\e[I\e[O", "<FocusIn><FocusOut>"),
    ("\e[200~hello\e[Aworld\e[201~", "<Paste 13>"),
    ("x\e[200~\e[201~y", "<x><Paste 0><y>"),
    ("\e[<0;10;5M\e[<0;10;5m", "<Mouse Press 0 9,4><Mouse Release 0 9,4>"),
    ("\e[<32;3;4M\e[<2;1;1M", "<Mouse Drag 0 2,3><Mouse Press 2 0,0>"),
    ("\e[<64;1;1M\e[<65;1;1M", "<Mouse WheelUp 0 0,0><Mouse WheelDown 1 0,0>"),
    ("\e[<16;5;5M", "<Mouse Press 0 4,4>"),
    ("\e[97;5u\e[13;2u\e[27u", "<C-a><S-Enter><Esc>"),
    ("\e[55296u\e[1114112u", ""),                 # surrogate / out of range: dropped
    ("\e[999X", ""),                              # unknown CSI: dropped
    ("\e[?62;22c", ""),                           # a query reply is not a key
    ("\e]11;rgb:0000/0000/0000\a", ""),           # OSC reply skipped
    ("ab\e[Ac", "<a><b><Up><c>"),
    ("\e[99999999999999A", "<Up>"),               # huge numbers don't crash
  ]
  test "sequences, whole and byte by byte":
    for (bytes, want) in cases:
      check parseAll(bytes) == want
      check parseAll(bytes, oneByOne = true) == want

  test "incomplete sequences wait until flushed":
    var p: Parser
    p.feed("\e[1;5")
    check p.events().len == 0
    check p.pending
    p.feed("A")
    check $p.events()[0] == "<C-Up>"
    p.feed("\e")
    check p.events().len == 0
    check $p.events(flush = true)[0] == "<Esc>"
    p.feed("\xe2\x82")                     # first 2 bytes of €
    check p.events().len == 0
    p.feed("\xac")
    check $p.events()[0] == "<€>"

  test "paste keeps escape bytes and newlines, arrives whole":
    var p: Parser
    let body = "line1\nline2\e[Bx\ttab"
    p.feed("\e[200~" & body[0 .. 7])
    check p.events().len == 0
    p.feed(body[8 .. ^1] & "\e[201~")
    let ev = p.events()
    check ev.len == 1 and ev[0].kind == evPaste and ev[0].text == body

  test "mouse modifiers":
    var p: Parser
    p.feed("\e[<20;2;3M")                  # 16 ctrl + 4 shift
    let e = p.events()[0]
    check e.kind == evMouse and e.mmods == {mShift, mCtrl}

suite "keys":
  proc keys(bytes: string): seq[string] =
    var p: Parser
    p.feed(bytes)
    for e in p.events(flush = true): result.add e.toKeys

  test "editor key strings (curses names)":
    check keys("a\r\t\x7f\e") == @["a", "\n", "\t", "\x7f", "\x1b"]
    check keys("\e[A\e[B\e[C\e[D") == @["KEY_UP", "KEY_DOWN", "KEY_RIGHT", "KEY_LEFT"]
    check keys("\e[3~\e[5~\e[6~\e[H\e[F\e[2~") ==
      @["KEY_DC", "KEY_PPAGE", "KEY_NPAGE", "KEY_HOME", "KEY_END", "KEY_IC"]
    check keys("\e[15~\e[Z") == @["KEY_F(5)", "KEY_BTAB"]
    check keys("\x04\x12") == @["\x04", "\x12"]
    check keys("\e[100;5u") == @["\x04"]            # kitty C-d
    check keys("\ex") == @["\x1b", "x"]
    check keys("\e[200~a\nb\e[201~") == @["\x1b[200~a\nb"]
    check keys("\e[I") == @["KEY_FOCUS_IN"]

  test "bytes for a child program round-trip through the parser":
    let evs = [keyEv(kUp), keyEv(kUp, {mCtrl}), keyEv(kF9), keyEv(kF1), keyEv(kF12, {mShift}),
               keyEv(kDelete), keyEv(kPageDown), keyEv(kEnter), keyEv(kTab, {mShift}),
               charEv(Rune('x')), charEv(Rune('c'), {mCtrl}), charEv(Rune('q'), {mAlt}),
               charEv("é".runeAt(0)), Event(kind: evPaste, text: "a\nb")]
    for e in evs:
      var p: Parser
      p.feed(e.keyBytes)
      let back = p.events(flush = true)
      check back.len == 1
      check $back[0] == $e

# ------------------------------------------------------------------ renderer

proc cellText(g: Grid, c: Cell): string =
  if c.ch < 0: g.clusters[-c.ch - 1] elif c.ch == 0: "" else: $Rune(c.ch)

proc sameScreen(a, b: Grid): bool =
  for i in 0 ..< a.cells.len:
    let x = a.cells[i]
    let y = b.cells[i]
    var bad = cellText(a, x) != cellText(b, y) or x.fg != y.fg or x.bg != y.bg or x.attrs != y.attrs
    if (aUnderline in x.attrs or aUndercurl in x.attrs) and x.ul != y.ul: bad = true
    if bad:
      echo "    mismatch at ", i mod a.w, ",", i div a.w, ": vt=", cellText(a, x).escape, " ",
           x.attrs, " ", uint32(x.fg), "/", uint32(x.bg), "  want=", cellText(b, y).escape, " ",
           y.attrs, " ", uint32(y.fg), "/", uint32(y.bg)
      return false
  true

const Texts = ["a", "b", "hello", "\xc3\xa9", "e\xcc\x81", "漢", "字字", "🎉", " ", "x́̂", "€", "\x01"]

proc randomize(g: var Grid, rng: var Rand, amount: int) =
  let palette = [DefaultColor, rgb(255, 0, 0), rgb(0, 128, 255), rgb(10, 20, 30)]
  for k in 0 ..< amount:
    let x = rng.rand(g.w - 1)
    let y = rng.rand(g.h - 1)
    var attrs: set[Attr]
    for a in Attr:
      if rng.rand(5) == 0: attrs.incl a
    if aUndercurl in attrs: attrs.excl aUnderline
    g.put(x, y, rng.sample(Texts), rng.sample(palette), rng.sample(palette), attrs,
          rng.sample(palette))

suite "renderer":
  test "diff frames replayed on the VT equal the target":
    var rng = initRand(17)
    for round in 0 ..< 300:
      let w = 5 + rng.rand(30)
      let h = 1 + rng.rand(8)
      var r = newRenderer(w, h)
      let v = newVt(w, h, scrollback = 0)
      var g = newGrid(w, h)
      for frame in 0 ..< 8:
        g.randomize(rng, if frame == 0: w * h else: rng.rand(6))
        if rng.rand(10) == 0: r.invalidate()
        let bytes = r.render(g, (rng.rand(w - 1), rng.rand(h - 1)))
        v.feed(bytes)
        if not sameScreen(v.grid, g):
          echo "    round ", round, " frame ", frame, " bytes ", bytes.escape
          check false
          break

  test "put never leaves half a wide character":
    var g = newGrid(4, 1)
    g.put(0, 0, "漢字")
    g.put(1, 0, "x")                      # over the right half of 漢
    check g.at(0, 0).ch == int32(' ') and g.at(1, 0).ch == int32('x')
    g.put(3, 0, "漢")                     # doesn't fit: a blank
    check g.at(3, 0).ch == int32(' ')

  test "unchanged frame costs only the markers":
    var r = newRenderer(80, 24)
    var g = newGrid(80, 24)
    g.put(0, 0, "hello", rgb(1, 2, 3))
    discard r.render(g)
    let again = r.render(g)
    check again == "\e[?2026h\e[0m\e[?25l\e[?2026l"

  test "undercurl with a coloured underline; cursor shape only when it changes":
    var r = newRenderer(10, 1)
    var g = newGrid(10, 1)
    g.put(0, 0, "err", attrs = {aUndercurl}, ul = rgb(255, 0, 0))
    let s = r.render(g, (0, 0), CursorBar)
    check "4:3" in s and "58:2::255:0:0" in s and CursorBar in s
    check CursorBar notin r.render(g, (1, 0), CursorBar)

  test "256 and 16 colours":
    check to256(rgb(0, 0, 0)) == 16
    check to256(rgb(255, 255, 255)) == 231
    check to256(rgb(128, 128, 128)) == 244
    check to16(rgb(250, 0, 0)) == 9
    for depth in [cd256, cd16]:
      var r = newRenderer(4, 1, depth)
      var g = newGrid(4, 1)
      g.put(0, 0, "ab", rgb(255, 0, 0), rgb(0, 0, 255))
      let s = r.render(g)
      check "38;2" notin s
      if depth == cd256: check "38;5;196" in s
      else: check "91" in s

  test "speed: full repaint and a one-line diff, 200x60 truecolor":
    var rng = initRand(1)
    var g = newGrid(200, 60)
    for y in 0 ..< 60:
      for x in 0 ..< 200:
        g.put(x, y, $chr(ord('a') + rng.rand(25)), rgb(rng.rand(255), rng.rand(255),
              rng.rand(255)), rgb(20, 20, 20))
    var r = newRenderer(200, 60)
    var t0 = getMonoTime()
    for i in 0 ..< 50:
      r.invalidate()
      discard r.render(g)
    let full = (getMonoTime() - t0).inNanoseconds.float / 50 / 1000
    t0 = getMonoTime()
    for i in 0 ..< 2000:
      g.put(10 + (i mod 50), 30, "Z", rgb(200, 200, 200), rgb(20, 20, 20))
      discard r.render(g, (11 + (i mod 50), 30))
      g.put(10 + (i mod 50), 30, "a", rgb(200, 200, 200), rgb(20, 20, 20))
    let line = (getMonoTime() - t0).inNanoseconds.float / 2000 / 1000
    echo "  full repaint 200x60: ", full.formatFloat(ffDecimal, 1), " µs; one-cell diff: ",
         line.formatFloat(ffDecimal, 1), " µs"

# ------------------------------------------------------------------ VT

proc screenText(v: Vt): seq[string] =
  for y in 0 ..< v.h: result.add v.text(y)

suite "vt":
  test "text, wrap, CR LF, scrolling into the scrollback":
    let v = newVt(5, 3)
    v.feed("hello world\r\nab")
    check v.screenText == @[" worl", "d", "ab"]
    let v2 = newVt(5, 2)
    v2.feed("12345")                       # pending wrap: cursor stays on the line
    check v2.cursor == (4, 0)
    v2.feed("\r\n")
    check v2.cursor == (0, 1)
    v2.feed("a\r\nb\r\nc")
    check v2.screenText == @["b", "c"]
    check v2.scrollback.len == 2

  test "cursor motion, erase, insert and delete":
    let v = newVt(10, 4)
    v.feed("abcdefghij\e[2;1Hxyz\e[1;3H\e[K")
    check v.screenText == @["ab", "xyz", "", ""]
    v.feed("\e[2;2H\e[P")
    check v.text(1) == "xz"
    v.feed("\e[2;1H\e[2@")
    check v.text(1) == "  xz"
    v.feed("\e[1;1H\e[L")
    check v.screenText == @["", "ab", "  xz", ""]
    v.feed("\e[M")
    check v.screenText == @["ab", "  xz", "", ""]
    v.feed("\e[2J")
    check v.screenText == @["", "", "", ""]
    v.feed("\e[3;4Hq\e[1Kz")
    check v.text(2) == "    z"

  test "scroll region (what a pager or status line uses)":
    let v = newVt(4, 4)
    v.feed("1\r\n2\r\n3\r\n4\e[2;3r\e[3;1H\nX")
    check v.screenText == @["1", "3", "X", "4"]

  test "alternate screen keeps the main screen":
    let v = newVt(6, 2)
    v.feed("main\e[?1049h\e[2J\e[Halt")
    check v.altActive and v.text(0) == "alt"
    v.feed("\e[?1049l")
    check not v.altActive and v.text(0) == "main"

  test "queries are answered through replies":
    let v = newVt(10, 5)
    v.feed("\e[3;4H\e[6n")
    check v.takeReplies() == "\e[3;4R"
    v.feed("\e[c")
    check v.takeReplies().startsWith("\e[?")
    check v.takeReplies() == ""

  test "SGR colours and attributes":
    let v = newVt(10, 1)
    v.feed("\e[1;31ma\e[0;38;5;46mb\e[38;2;1;2;3;48;2;4;5;6mc\e[4:3;58:2::9:8:7md\e[0m")
    let g = v.grid
    check aBold in g.at(0, 0).attrs and g.at(0, 0).fg == indexed(1)
    check g.at(1, 0).fg == indexed(46) and aBold notin g.at(1, 0).attrs
    check g.at(2, 0).fg == rgb(1, 2, 3) and g.at(2, 0).bg == rgb(4, 5, 6)
    check aUndercurl in g.at(3, 0).attrs and g.at(3, 0).ul == rgb(9, 8, 7)

  test "modes the key encoder needs":
    let v = newVt(10, 2)
    v.feed("\e[?1h\e[?2004h\e[?25l")
    check v.appCursor and v.bracketedPaste and not v.cursorVisible

  test "wide, combining, line drawing, title, split UTF-8":
    let v = newVt(6, 2)
    v.feed("漢e\xcc\x81\e(0qx\e(B\e]0;Arwen\a")
    check v.text(0) == "漢e\xcc\x81─│"
    check v.title == "Arwen"
    v.feed("\r\n\xe2")
    v.feed("\x82\xac")
    check v.text(1) == "€"

  test "resize keeps the bottom rows and the cursor":
    let v = newVt(10, 4)
    v.feed("a\r\nb\r\nc\r\nd")
    v.resize(5, 2)
    check v.screenText == @["c", "d"] and v.cursor == (1, 1)

  test "random bytes never crash":
    var rng = initRand(3)
    for round in 0 ..< 300:
      let v = newVt(1 + rng.rand(20), 1 + rng.rand(8), scrollback = 5)
      var s = ""
      for i in 0 ..< rng.rand(400):
        s.add(if rng.rand(4) == 0: "\e[" & $rng.rand(100) & ";" & $rng.rand(100) &
                $sample(rng, "ABCDEFGHJKLMPSTXdmrhlnb@`")
              else: $char(rng.rand(255)))
      v.feed(s)
      if rng.rand(3) == 0: v.resize(1 + rng.rand(20), 1 + rng.rand(8))
      var g = newGrid(30, 10)
      v.blit(g, 0, 0, 30, 10, scroll = rng.rand(5))

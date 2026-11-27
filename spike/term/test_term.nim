## Tests for the terminal-layer prototype.
##  * parser: a table of real terminal byte sequences, also fed one byte at a time
##  * renderer: random grids -> render -> a small VT interpreter replays the
##    bytes on a model screen -> must equal the target grid (wide chars,
##    clusters, truecolor, undercurl + underline colour, diffs and full repaints)

import std/[unittest, random, unicode, strutils, monotimes, times]
import term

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
    ("\e[1;5P", "<C-F1>"), ("\e[Z", "<S-Tab>"),
    ("\e[I\e[O", "<FocusIn><FocusOut>"),
    ("\e[200~hello\e[Aworld\e[201~", "<Paste 13>"),
    ("x\e[200~\e[201~y", "<x><Paste 0><y>"),
    ("\e[<0;10;5M\e[<0;10;5m", "<Mouse Press 0 9,4><Mouse Release 0 9,4>"),
    ("\e[<32;3;4M\e[<2;1;1M", "<Mouse Drag 0 2,3><Mouse Press 2 0,0>"),
    ("\e[<64;1;1M\e[<65;1;1M", "<Mouse WheelUp 0 0,0><Mouse WheelDown 1 0,0>"),
    ("\e[<16;5;5M", "<Mouse Press 0 4,4>"),
    ("\e[97;5u\e[13;2u\e[27u", "<C-a><S-Enter><Esc>"),
    ("\e[999X", ""),                               # unknown CSI: dropped
    ("ab\e[Ac", "<a><b><Up><c>"),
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

# ------------------------------------------------------------------ VT model

type VT = object
  g: Grid
  x, y: int
  pen: Cell

proc newVT(w, h: int): VT = VT(g: newGrid(w, h), pen: blank())

proc applySgr(v: var VT, params: string) =
  let p = if params.len == 0: @["0"] else: params.split(';')
  var i = 0
  while i < p.len:
    let a = p[i]
    if a == "0":
      v.pen = blank()
    elif a == "1": v.pen.attrs.incl aBold
    elif a == "2": v.pen.attrs.incl aDim
    elif a == "3": v.pen.attrs.incl aItalic
    elif a == "4": v.pen.attrs.incl aUnderline
    elif a == "4:3": v.pen.attrs.incl aUndercurl
    elif a == "7": v.pen.attrs.incl aReverse
    elif a == "9": v.pen.attrs.incl aStrike
    elif a == "39": v.pen.fg = DefaultColor
    elif a == "49": v.pen.bg = DefaultColor
    elif a == "59": v.pen.ul = DefaultColor
    elif a in ["38", "48"]:
      doAssert p[i + 1] == "2"
      let c = rgb(parseInt(p[i + 2]), parseInt(p[i + 3]), parseInt(p[i + 4]))
      if a == "38": v.pen.fg = c else: v.pen.bg = c
      i += 4
    elif a.startsWith("58:2::"):
      let q = a[6 .. ^1].split(':')
      v.pen.ul = rgb(parseInt(q[0]), parseInt(q[1]), parseInt(q[2]))
    else:
      doAssert false, "unexpected SGR " & a
    inc i

proc play(v: var VT, bytes: string) =
  var i = 0
  var last = (-1, -1)
  while i < bytes.len:
    if bytes[i] == '\e':
      doAssert bytes[i + 1] == '['
      var j = i + 2
      while bytes[j] notin {'\x40' .. '\x7e'}: inc j
      let params = bytes[i + 2 ..< j]
      case bytes[j]
      of 'm': v.applySgr(params)
      of 'H':
        let q = params.split(';')
        v.y = parseInt(q[0]) - 1; v.x = parseInt(q[1]) - 1
      of 'J':
        doAssert params == "2"
        for c in v.g.cells.mitems: c = blank()
        v.g.clusters.setLen 0
      of 'h', 'l': discard                     # ?2026, ?25
      else: doAssert false, "unexpected CSI " & params & bytes[j]
      i = j + 1
      continue
    let r = runeAt(bytes, i)
    let n = runeLenAt(bytes, i)
    let w = runeWidth(int(r))
    if w == 0:                                  # combine with the last written cell
      doAssert last[0] >= 0
      var cell = v.g.at(last[0], last[1])
      if cell.ch < 0: v.g.clusters[-cell.ch - 1].add $r
      else:
        v.g.clusters.add $Rune(cell.ch) & $r
        cell.ch = int32(-v.g.clusters.len)
      v.g.at(last[0], last[1]) = cell
    else:
      doAssert v.x + w <= v.g.w, "write past the right edge"
      var c = v.pen
      c.ch = int32(r)
      v.g.at(v.x, v.y) = c
      if w == 2:
        var cont = v.pen
        cont.ch = 0
        v.g.at(v.x + 1, v.y) = cont
      last = (v.x, v.y)
      v.x += w
    i += n

proc cellText(g: Grid, c: Cell): string =
  if c.ch < 0: g.clusters[-c.ch - 1] elif c.ch == 0: "" else: $Rune(c.ch)

proc sameScreen(a, b: Grid): bool =
  for i in 0 ..< a.cells.len:
    let x = a.cells[i]
    let y = b.cells[i]
    var bad = cellText(a, x) != cellText(b, y) or x.fg != y.fg or x.bg != y.bg or x.attrs != y.attrs
    if (aUnderline in x.attrs or aUndercurl in x.attrs) and x.ul != y.ul: bad = true
    if bad:
      echo "    mismatch at ", i mod a.w, ",", i div a.w, ": vt=", cellText(a, x).escape, " ", x.attrs,
           " ", uint32(x.fg), "/", uint32(x.bg), "  want=", cellText(b, y).escape, " ", y.attrs, " ",
           uint32(y.fg), "/", uint32(y.bg)
      return false
  true

const Texts = ["a", "b", "hello", "é", "é", "漢", "字字", "🎉", " ", "x́̂", "€"]

proc randomize(g: var Grid, rng: var Rand, amount: int) =
  let palette = [DefaultColor, rgb(255, 0, 0), rgb(0, 128, 255), rgb(10, 20, 30)]
  for k in 0 ..< amount:
    let x = rng.rand(g.w - 1)
    let y = rng.rand(g.h - 1)
    var attrs: set[Attr]
    for a in Attr:
      if rng.rand(5) == 0: attrs.incl a
    if aUndercurl in attrs: attrs.excl aUnderline
    g.put(x, y, rng.sample(Texts), rng.sample(palette), rng.sample(palette), attrs, rng.sample(palette))

proc fixWide(g: var Grid) =
  ## put() may overwrite half of a wide char; blank orphaned halves like an editor would
  for y in 0 ..< g.h:
    for x in 0 ..< g.w:
      let c = g.at(x, y)
      if c.ch == 0 and (x == 0 or g.at(x - 1, y).ch <= 0 or      # clusters here are narrow
                        runeWidth(g.at(x - 1, y).ch) != 2):
        g.at(x, y) = blank()
      if c.ch > 0 and runeWidth(c.ch) == 2 and (x + 1 >= g.w or g.at(x + 1, y).ch != 0):
        g.at(x, y) = blank()

suite "renderer":
  test "diff frames replayed on a VT model equal the target":
    var rng = initRand(17)
    for round in 0 ..< 200:
      let w = 5 + rng.rand(30)
      let h = 1 + rng.rand(8)
      var r = newRenderer(w, h)
      var vt = newVT(w, h)
      var g = newGrid(w, h)
      for frame in 0 ..< 8:
        g.randomize(rng, if frame == 0: w * h else: rng.rand(6))
        g.fixWide()
        if rng.rand(10) == 0: r.invalidate()
        let before = r.front
        let bytes = r.render(g, (rng.rand(w - 1), rng.rand(h - 1)))
        vt.play(bytes)
        if not sameScreen(vt.g, g):
          proc row(gr: Grid, y: int): string =
            for x in 0 ..< gr.w:
              let c = gr.at(x, y)
              result.add(if c.ch == 0: "|" elif c.ch < 0: "@" else: $Rune(c.ch))
          echo "    round ", round, " frame ", frame, " w=", w
          for y in 0 ..< h:
            echo "    before ", row(before, y).escape
            echo "    target ", row(g, y).escape
          echo "    bytes ", bytes.escape
          check false
          break

  test "unchanged frame costs only the markers":
    var r = newRenderer(80, 24)
    var g = newGrid(80, 24)
    g.put(0, 0, "hello", rgb(1, 2, 3))
    discard r.render(g)
    let again = r.render(g)
    check again == "\e[?2026h\e[0m\e[?25l\e[?2026l"

  test "undercurl with a coloured underline":
    var r = newRenderer(10, 1)
    var g = newGrid(10, 1)
    g.put(0, 0, "err", attrs = {aUndercurl}, ul = rgb(255, 0, 0))
    let s = r.render(g)
    check "4:3" in s and "58:2::255:0:0" in s

  test "speed: full repaint and a one-line diff, 200x60 truecolor":
    var rng = initRand(1)
    var g = newGrid(200, 60)
    for y in 0 ..< 60:
      for x in 0 ..< 200:
        g.put(x, y, $chr(ord('a') + rng.rand(25)), rgb(rng.rand(255), rng.rand(255), rng.rand(255)),
              rgb(20, 20, 20))
    var r = newRenderer(200, 60)
    var t0 = getMonoTime()
    var bytesFull = 0
    for i in 0 ..< 200:
      r.invalidate()
      bytesFull = r.render(g).len
    let full = (getMonoTime() - t0).inNanoseconds.float / 200 / 1000
    # typical keystroke: one line of text changes
    var bytesLine = 0
    t0 = getMonoTime()
    for i in 0 ..< 2000:
      g.put(10 + (i mod 50), 30, "Z", rgb(200, 200, 200), rgb(20, 20, 20))
      bytesLine = r.render(g, (11 + (i mod 50), 30)).len
      g.put(10 + (i mod 50), 30, "a", rgb(200, 200, 200), rgb(20, 20, 20))
    let line = (getMonoTime() - t0).inNanoseconds.float / 2000 / 1000
    echo "  full repaint 200x60 truecolor: ", full.formatFloat(ffDecimal, 1), " µs, ", bytesFull,
         " bytes; one-cell diff: ", line.formatFloat(ffDecimal, 1), " µs, ", bytesLine, " bytes"

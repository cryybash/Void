## A terminal emulator (VT100/xterm subset) for programs running in a pane:
## the agent panel runs Arwen's own REPL (prompt_toolkit + rich) through a
## pseudo-terminal and this turns her output into cells.
##
## Covers what full-screen and line-editing programs use: cursor motion,
## erase, insert/delete lines and characters, scroll regions, the alternate
## screen, SGR (16/256/truecolor, undercurl), autowrap with the pending-wrap
## state, wide and combining characters, save/restore cursor, the DEC
## line-drawing charset, and the queries a program waits for (cursor
## position report, device attributes), whose answers go to `replies` for
## the caller to write back to the program. OSC/DCS strings are consumed
## (the window title is kept). Lines scrolled off the top of the main screen
## go to a capped scrollback.
##
## Pure: bytes in, cells and reply bytes out. Also used by the tests to
## replay what the renderer emits.

import std/[strutils, unicode]
import ./term

type
  VtState = enum vsGround, vsEsc, vsCsi, vsOsc, vsOscEsc, vsStr, vsStrEsc, vsCharset

  Screen = object
    g: Grid
    x, y: int
    savedX, savedY: int
    savedPen: Cell
    top, bottom: int          ## scroll region (inclusive)

  Vt* = ref object
    w*, h*: int
    main, alt: Screen
    altActive*: bool
    pen*: Cell
    wrapPending: bool
    autowrap*: bool
    cursorVisible*: bool
    appCursor*: bool          ## DECCKM: arrows send ESC O x
    appKeypad*: bool
    bracketedPaste*: bool
    focusEvents*: bool
    mouse*: bool              ## the program asked for mouse reports
    lineDrawing: bool         ## G0 = DEC special graphics
    title*: string
    replies*: string          ## bytes to write back to the program
    scrollback*: seq[seq[Cell]]
    scrollbackClusters: seq[string]   ## not kept: clusters in scrollback become their first rune
    maxScrollback*: int
    state: VtState
    params: string
    strBuf: string
    utf: string               ## partial UTF-8 sequence
    lastX, lastY: int         ## last written cell (for combining marks)
    lastRune: Rune
    dirty*: bool              ## something changed since the caller last drew

const MaxParam = 256

proc newScreen(w, h: int): Screen =
  Screen(g: newGrid(w, h), top: 0, bottom: h - 1, savedPen: blank())

proc newVt*(w, h: int, scrollback = 2000): Vt =
  let w = max(w, 1)
  let h = max(h, 1)
  Vt(w: w, h: h, main: newScreen(w, h), alt: newScreen(w, h), pen: blank(),
     autowrap: true, cursorVisible: true, maxScrollback: scrollback,
     lastX: -1, lastY: -1, dirty: true)

proc scr(v: Vt): var Screen =
  if v.altActive: return v.alt
  return v.main

proc grid*(v: Vt): lent Grid =
  if v.altActive: return v.alt.g
  return v.main.g

proc cursor*(v: Vt): (int, int) =
  ## (x, y) of the cursor.
  let s = if v.altActive: v.alt else: v.main
  (min(s.x, v.w - 1), s.y)

func blankWith(pen: Cell): Cell =
  ## An erased cell keeps the pen's background (xterm's "bce").
  result = blank()
  result.bg = pen.bg

# -- scrolling ------------------------------------------------------------------

proc pushScrollback(v: Vt, s: var Screen, row: int) =
  if v.maxScrollback <= 0: return
  var line = newSeq[Cell](s.g.w)
  for x in 0 ..< s.g.w:
    var c = s.g.at(x, row)
    if c.ch < 0:                        # cluster: keep its first code point
      let t = s.g.clusters[-c.ch - 1]
      c.ch = (if t.len > 0: int32(t.runeAt(0)) else: int32(' '))
    line[x] = c
  v.scrollback.add line
  if v.scrollback.len > v.maxScrollback + v.maxScrollback div 4 + 1:
    v.scrollback = v.scrollback[v.scrollback.len - v.maxScrollback .. ^1]   # drop in batches

proc scrollUp(v: Vt, s: var Screen, n: int, top = -1, bottom = -1) =
  let top = if top < 0: s.top else: top
  let bottom = if bottom < 0: s.bottom else: bottom
  let n = min(n, bottom - top + 1)
  if n <= 0: return
  if not v.altActive and top == 0:
    for i in 0 ..< n: v.pushScrollback(s, i)
  let w = s.g.w
  for y in top .. bottom - n:
    for x in 0 ..< w: s.g.at(x, y) = s.g.at(x, y + n)
  for y in bottom - n + 1 .. bottom:
    for x in 0 ..< w: s.g.at(x, y) = blankWith(v.pen)

proc scrollDown(v: Vt, s: var Screen, n: int, top = -1, bottom = -1) =
  let top = if top < 0: s.top else: top
  let bottom = if bottom < 0: s.bottom else: bottom
  let n = min(n, bottom - top + 1)
  if n <= 0: return
  let w = s.g.w
  for y in countdown(bottom, top + n):
    for x in 0 ..< w: s.g.at(x, y) = s.g.at(x, y - n)
  for y in top ..< top + n:
    for x in 0 ..< w: s.g.at(x, y) = blankWith(v.pen)

proc lineFeed(v: Vt) =
  template s: untyped = v.scr
  if s.y == s.bottom: v.scrollUp(s, 1)
  elif s.y < v.h - 1: inc s.y

proc reverseIndex(v: Vt) =
  template s: untyped = v.scr
  if s.y == s.top: v.scrollDown(s, 1)
  elif s.y > 0: dec s.y

# -- erasing ----------------------------------------------------------------------

proc eraseCells(v: Vt, y, x0, x1: int) =
  ## Blank cells x0 ..< x1 of row y, fixing a wide character cut in half.
  template s: untyped = v.scr
  let a = max(x0, 0)
  let b = min(x1, v.w)
  if a >= b: return
  if a > 0 and s.g.at(a, y).ch == 0:
    s.g.at(a - 1, y) = blankWith(v.pen)
  if b < v.w and s.g.at(b, y).ch == 0:
    s.g.at(b, y) = blankWith(v.pen)
  for x in a ..< b: s.g.at(x, y) = blankWith(v.pen)

proc compactClusters(v: Vt, s: var Screen) =
  ## Drop cluster strings no cell refers to (they pile up as text scrolls).
  if s.g.clusters.len < 256: return
  var keep: seq[string]
  for c in s.g.cells.mitems:
    if c.ch < 0:
      keep.add s.g.clusters[-c.ch - 1]
      c.ch = int32(-keep.len)
  s.g.clusters = keep

# -- printing ---------------------------------------------------------------------

const DecGraphics = [   # '`' .. '~' in the DEC special graphics set
  "◆", "▒", "␉", "␌", "␍", "␊", "°", "±", "␤", "␋", "┘", "┐", "┌", "└", "┼", "⎺",
  "⎻", "─", "⎼", "⎽", "├", "┤", "┴", "┬", "│", "≤", "≥", "π", "≠", "£", "·"]

proc printRune(v: Vt, r0: Rune) =
  template s: untyped = v.scr
  var r = r0
  if v.lineDrawing and int(r) >= 0x60 and int(r) <= 0x7E:
    r = DecGraphics[int(r) - 0x60].runeAt(0)
  let w = cellWidth(int(r))
  if w == 0:
    if v.lastX >= 0 and v.lastY >= 0 and v.lastY < v.h and v.lastX < v.w:
      var cell = s.g.at(v.lastX, v.lastY)
      if cell.ch != 0:
        if cell.ch < 0: s.g.clusters[-cell.ch - 1].add $r
        else:
          s.g.clusters.add($Rune(cell.ch) & $r)
          cell.ch = int32(-s.g.clusters.len)
          s.g.at(v.lastX, v.lastY) = cell
    return
  if v.wrapPending:
    if v.autowrap:
      s.x = 0
      v.lineFeed()
    v.wrapPending = false
  if s.x + w > v.w:
    if v.autowrap and w <= v.w:
      v.eraseCells(s.y, s.x, v.w)
      s.x = 0
      v.lineFeed()
    else:
      s.x = max(v.w - w, 0)
  if w > v.w: return
  v.eraseCells(s.y, s.x, s.x + w)
  var c = v.pen
  c.ch = int32(r)
  s.g.at(s.x, s.y) = c
  if w == 2:
    var cont = v.pen
    cont.ch = 0
    s.g.at(s.x + 1, s.y) = cont
  v.lastX = s.x
  v.lastY = s.y
  v.lastRune = r
  s.x += w
  if s.x >= v.w:
    s.x = v.w - 1
    v.wrapPending = true

# -- SGR ----------------------------------------------------------------------------

const Palette16 = [(0x1d, 0x1f, 0x21), (0xcc, 0x66, 0x66), (0xb5, 0xbd, 0x68),
                   (0xf0, 0xc6, 0x74), (0x81, 0xa2, 0xbe), (0xb2, 0x94, 0xbb),
                   (0x8a, 0xbe, 0xb7), (0xc5, 0xc8, 0xc6), (0x66, 0x66, 0x66),
                   (0xd5, 0x4e, 0x53), (0xb9, 0xca, 0x4a), (0xe7, 0xc5, 0x47),
                   (0x7a, 0xa6, 0xda), (0xc3, 0x97, 0xd8), (0x70, 0xc0, 0xb1),
                   (0xea, 0xea, 0xea)]

func indexed*(i: int): Color =
  ## xterm's 256-colour palette as RGB (the 16 base colours: a soft dark theme).
  if i < 0 or i > 255: return DefaultColor
  if i < 16:
    let (r, g, b) = Palette16[i]
    return rgb(r, g, b)
  if i < 232:
    let n = i - 16
    let levels = [0, 95, 135, 175, 215, 255]
    return rgb(levels[n div 36], levels[(n div 6) mod 6], levels[n mod 6])
  let v = 8 + (i - 232) * 10
  rgb(v, v, v)

proc parseNum(s: string, default: int): int =
  if s.len == 0 or s.len > 6: return default
  result = 0
  for c in s:
    if c notin {'0'..'9'}: return default
    result = result * 10 + (ord(c) - ord('0'))

proc sgr(v: Vt, params: string) =
  # colon sub-parameters (38:2::r:g:b, 4:3) are split like semicolons, with
  # the group remembered so "4:3" isn't read as underline + italic
  var groups: seq[seq[string]]
  for part in (if params.len == 0: "0" else: params).split(';'):
    groups.add part.split(':')
  var flat: seq[string]          # the semicolon form, for 38;5;n / 38;2;r;g;b
  for g in groups: flat.add g[0]
  var i = 0
  while i < groups.len:
    let grp = groups[i]
    let a = parseNum(grp[0], 0)
    case a
    of 0: v.pen = blank()
    of 1: v.pen.attrs.incl aBold
    of 2: v.pen.attrs.incl aDim
    of 3: v.pen.attrs.incl aItalic
    of 4:
      v.pen.attrs.excl aUnderline
      v.pen.attrs.excl aUndercurl
      let style = if grp.len > 1: parseNum(grp[1], 1) else: 1
      if style == 3: v.pen.attrs.incl aUndercurl
      elif style != 0: v.pen.attrs.incl aUnderline
    of 7: v.pen.attrs.incl aReverse
    of 9: v.pen.attrs.incl aStrike
    of 21, 22: (v.pen.attrs.excl aBold; v.pen.attrs.excl aDim)
    of 23: v.pen.attrs.excl aItalic
    of 24: (v.pen.attrs.excl aUnderline; v.pen.attrs.excl aUndercurl)
    of 27: v.pen.attrs.excl aReverse
    of 29: v.pen.attrs.excl aStrike
    of 30..37: v.pen.fg = indexed(a - 30)
    of 39: v.pen.fg = DefaultColor
    of 40..47: v.pen.bg = indexed(a - 40)
    of 49: v.pen.bg = DefaultColor
    of 59: v.pen.ul = DefaultColor
    of 90..97: v.pen.fg = indexed(a - 90 + 8)
    of 100..107: v.pen.bg = indexed(a - 100 + 8)
    of 38, 48, 58:
      var c = DefaultColor
      if grp.len > 1:                       # colon form: 38:5:n or 38:2:[cs]:r:g:b
        let mode = parseNum(grp[1], -1)
        if mode == 5 and grp.len > 2: c = indexed(parseNum(grp[2], -1))
        elif mode == 2 and grp.len >= 5:
          let o = if grp.len >= 6: 3 else: 2
          c = rgb(parseNum(grp[o], 0), parseNum(grp[o + 1], 0), parseNum(grp[o + 2], 0))
      elif i + 1 < flat.len:
        let mode = parseNum(flat[i + 1], -1)
        if mode == 5 and i + 2 < flat.len:
          c = indexed(parseNum(flat[i + 2], -1))
          i += 2
        elif mode == 2 and i + 4 < flat.len:
          c = rgb(parseNum(flat[i + 2], 0), parseNum(flat[i + 3], 0), parseNum(flat[i + 4], 0))
          i += 4
        else:
          i += 1
      if a == 38: v.pen.fg = c
      elif a == 48: v.pen.bg = c
      else: v.pen.ul = c
    else: discard
    inc i

# -- CSI ----------------------------------------------------------------------------

proc setAlt(v: Vt, on: bool, clear: bool) =
  if on == v.altActive: return
  if on:
    v.altActive = true
    if clear:
      v.alt = newScreen(v.w, v.h)
  else:
    v.altActive = false
  v.wrapPending = false

proc decMode(v: Vt, params: string, on: bool) =
  for p in params.split(';'):
    case parseNum(p, -1)
    of 1: v.appCursor = on
    of 7: v.autowrap = on
    of 25: v.cursorVisible = on
    of 47, 1047: v.setAlt(on, clear = on)
    of 1048:
      if on: (v.scr.savedX = v.scr.x; v.scr.savedY = v.scr.y)
      else: (v.scr.x = v.scr.savedX; v.scr.y = v.scr.savedY)
    of 1049:
      if on:
        v.main.savedX = v.main.x
        v.main.savedY = v.main.y
        v.main.savedPen = v.pen
        v.setAlt(true, clear = true)
      else:
        v.setAlt(false, clear = false)
        v.main.x = v.main.savedX
        v.main.y = v.main.savedY
    of 1000, 1002, 1003, 1006: v.mouse = on
    of 1004: v.focusEvents = on
    of 2004: v.bracketedPaste = on
    else: discard

proc csiDispatch(v: Vt, final: char) =
  template s: untyped = v.scr
  let raw = v.params
  if raw.len > 0 and raw[0] == '?':
    case final
    of 'h': v.decMode(raw[1 .. ^1], true)
    of 'l': v.decMode(raw[1 .. ^1], false)
    else: discard
    return
  if raw.len > 0 and raw[0] in {'>', '=', '<'}:
    if final == 'c' and raw[0] == '>':
      v.replies.add "\e[>0;0;0c"            # secondary device attributes
    return
  if raw.len > 0 and raw[^1] == ' ':
    return                                  # DECSCUSR (cursor shape): ignored
  let ps = raw.split(';')
  proc arg(i: int, default = 1): int =
    if i < ps.len:
      let n = parseNum(ps[i], default)
      if n == 0 and default == 1: 1 else: n
    else: default
  let wasPending = v.wrapPending
  v.wrapPending = false
  case final
  of 'A': s.y = max(if s.y >= s.top: s.top else: 0, s.y - arg(0))
  of 'B', 'e': s.y = min(if s.y <= s.bottom: s.bottom else: v.h - 1, s.y + arg(0))
  of 'C', 'a': s.x = min(v.w - 1, s.x + arg(0))
  of 'D': s.x = max(0, s.x - arg(0))
  of 'E': (s.y = min(s.bottom, s.y + arg(0)); s.x = 0)
  of 'F': (s.y = max(s.top, s.y - arg(0)); s.x = 0)
  of 'G', '`': s.x = clamp(arg(0) - 1, 0, v.w - 1)
  of 'H', 'f':
    s.y = clamp(arg(0) - 1, 0, v.h - 1)
    s.x = clamp(arg(1) - 1, 0, v.w - 1)
  of 'd': s.y = clamp(arg(0) - 1, 0, v.h - 1)
  of 'J':
    case arg(0, 0)
    of 0:
      v.eraseCells(s.y, s.x, v.w)
      for y in s.y + 1 ..< v.h: v.eraseCells(y, 0, v.w)
    of 1:
      for y in 0 ..< s.y: v.eraseCells(y, 0, v.w)
      v.eraseCells(s.y, 0, s.x + 1)
    of 2:
      for y in 0 ..< v.h: v.eraseCells(y, 0, v.w)
    of 3:
      if not v.altActive: v.scrollback.setLen 0
    else: discard
  of 'K':
    case arg(0, 0)
    of 0: v.eraseCells(s.y, s.x, v.w)
    of 1: v.eraseCells(s.y, 0, s.x + 1)
    of 2: v.eraseCells(s.y, 0, v.w)
    else: discard
  of 'X': v.eraseCells(s.y, s.x, s.x + arg(0))
  of 'L':
    if s.y >= s.top and s.y <= s.bottom:
      v.scrollDown(s, arg(0), s.y, s.bottom)
      s.x = 0
  of 'M':
    if s.y >= s.top and s.y <= s.bottom:
      v.scrollUp(s, arg(0), s.y, s.bottom)
      s.x = 0
  of 'S': v.scrollUp(s, arg(0))
  of 'T': v.scrollDown(s, arg(0))
  of 'P':                                   # delete characters
    let n = min(arg(0), v.w - s.x)
    for x in s.x ..< v.w - n: s.g.at(x, s.y) = s.g.at(x + n, s.y)
    for x in v.w - n ..< v.w: s.g.at(x, s.y) = blankWith(v.pen)
    if s.g.at(s.x, s.y).ch == 0: s.g.at(s.x, s.y) = blankWith(v.pen)
  of '@':                                   # insert blanks
    let n = min(arg(0), v.w - s.x)
    for x in countdown(v.w - 1, s.x + n): s.g.at(x, s.y) = s.g.at(x - n, s.y)
    for x in s.x ..< s.x + n: s.g.at(x, s.y) = blankWith(v.pen)
    if v.w > 0 and v.w - 1 > 0 and s.g.at(v.w - 1, s.y).ch > 0 and
        cellWidth(s.g.at(v.w - 1, s.y).ch) == 2:
      s.g.at(v.w - 1, s.y) = blankWith(v.pen)
  of 'b':                                   # repeat the last character
    if v.lastRune != Rune(0):
      v.wrapPending = wasPending
      for i in 0 ..< min(arg(0), v.w * v.h): v.printRune(v.lastRune)
  of 'm': v.sgr(raw)
  of 'r':
    let top = arg(0) - 1
    let bottom = (if ps.len > 1 and ps[1].len > 0: parseNum(ps[1], v.h) else: v.h) - 1
    if top < bottom and bottom < v.h:
      s.top = top
      s.bottom = bottom
      s.x = 0
      s.y = 0
  of 's': (s.savedX = s.x; s.savedY = s.y)
  of 'u': (s.x = s.savedX; s.y = s.savedY)
  of 'n':
    case arg(0, 0)
    of 5: v.replies.add "\e[0n"
    of 6: v.replies.add "\e[" & $(s.y + 1) & ";" & $(min(s.x, v.w - 1) + 1) & "R"
    else: discard
  of 'c': v.replies.add "\e[?62;22c"         # VT220 with ANSI colour
  of 't', 'q', 'p': discard                 # window ops, DECLL/DECSCUSR, mode reports
  else: v.wrapPending = wasPending

proc escDispatch(v: Vt, c: char) =
  template s: untyped = v.scr
  case c
  of '7':
    s.savedX = s.x; s.savedY = s.y; s.savedPen = v.pen
  of '8':
    s.x = s.savedX; s.y = s.savedY; v.pen = s.savedPen
    v.wrapPending = false
  of 'D': v.lineFeed()
  of 'E': (s.x = 0; v.lineFeed())
  of 'M': v.reverseIndex()
  of 'c':
    let (w, h, sb) = (v.w, v.h, v.maxScrollback)
    let fresh = newVt(w, h, sb)
    fresh.scrollback = move v.scrollback
    v[] = fresh[]
  of '=': v.appKeypad = true
  of '>': v.appKeypad = false
  else: discard

# -- feeding ------------------------------------------------------------------------

proc control(v: Vt, c: char) =
  template s: untyped = v.scr
  case c
  of '\a': discard
  of '\b':
    if v.wrapPending: v.wrapPending = false
    elif s.x > 0: dec s.x
  of '\t':
    v.wrapPending = false
    s.x = min(v.w - 1, (s.x div 8 + 1) * 8)
  of '\n', '\v', '\f':
    v.wrapPending = false
    v.lineFeed()
  of '\r':
    v.wrapPending = false
    s.x = 0
  of '\x0e': v.lineDrawing = true            # SO: G1 (treated as line drawing)
  of '\x0f': v.lineDrawing = false
  else: discard

proc feed*(v: Vt, data: openArray[char]) =
  ## Interpret the program's output.
  if data.len > 0: v.dirty = true
  for c in data:
    case v.state
    of vsGround:
      if v.utf.len > 0:
        if (ord(c) and 0xC0) == 0x80:
          v.utf.add c
          let o = ord(v.utf[0])
          let need = if (o and 0xE0) == 0xC0: 2 elif (o and 0xF0) == 0xE0: 3 else: 4
          if v.utf.len >= need:
            let r = v.utf.runeAt(0)
            v.utf.setLen 0
            v.printRune(r)
          continue
        v.utf.setLen 0
        v.printRune(Rune(0xFFFD))
      if c == '\e':
        v.state = vsEsc
      elif ord(c) < 0x20 or c == '\x7f':
        v.control(c)
      elif ord(c) < 0x80:
        v.printRune(Rune(ord(c)))
      elif (ord(c) and 0xE0) == 0xC0 or (ord(c) and 0xF0) == 0xE0 or (ord(c) and 0xF8) == 0xF0:
        v.utf.add c
      else:
        v.printRune(Rune(0xFFFD))
    of vsEsc:
      case c
      of '[':
        v.state = vsCsi
        v.params.setLen 0
      of ']':
        v.state = vsOsc
        v.strBuf.setLen 0
      of 'P', '_', '^', 'X':
        v.state = vsStr
      of '(', ')', '*', '+':
        v.state = vsCharset
        v.params = $c
      of '\e': discard
      else:
        v.state = vsGround
        v.escDispatch(c)
    of vsCharset:
      if v.params == "(":
        v.lineDrawing = c == '0'
      v.state = vsGround
    of vsCsi:
      if c in {'\x40' .. '\x7e'}:
        v.state = vsGround
        v.csiDispatch(c)
      elif c == '\e':
        v.state = vsEsc
      elif ord(c) < 0x20:
        v.control(c)                        # C0 inside CSI acts immediately
      elif v.params.len < MaxParam:
        v.params.add c
    of vsOsc:
      if c == '\a':
        v.state = vsGround
      elif c == '\e':
        v.state = vsOscEsc
      elif v.strBuf.len < 4096:
        v.strBuf.add c
      if v.state == vsGround:
        if v.strBuf.startsWith("0;") or v.strBuf.startsWith("2;"):
          v.title = v.strBuf[2 .. ^1]
    of vsOscEsc:
      v.state = vsGround                    # ESC \ (or anything): end
      if v.strBuf.startsWith("0;") or v.strBuf.startsWith("2;"):
        v.title = v.strBuf[2 .. ^1]
    of vsStr:
      if c == '\e': v.state = vsStrEsc
      elif c == '\a': v.state = vsGround
    of vsStrEsc:
      v.state = (if c == '\\': vsGround else: vsStr)
  v.compactClusters(v.main)
  v.compactClusters(v.alt)

proc feed*(v: Vt, s: string) = v.feed(s.toOpenArray(0, s.len - 1))

proc takeReplies*(v: Vt): string =
  result = move v.replies
  v.replies = ""

# -- resizing -----------------------------------------------------------------------

proc resizeScreen(s: var Screen, w, h: int, keepBottom: bool, v: Vt) =
  var g = newGrid(w, h)
  g.clusters = s.g.clusters
  let shift = if keepBottom and s.y >= h: s.y - h + 1 else: 0
  if shift > 0 and not v.altActive:
    for i in 0 ..< shift: v.pushScrollback(s, i)
  for y in 0 ..< min(h, s.g.h - shift):
    for x in 0 ..< min(w, s.g.w):
      var c = s.g.at(x, y + shift)
      if x == w - 1 and c.ch > 0 and cellWidth(c.ch) == 2: c = blank()
      g.at(x, y) = c
  s.g = g
  s.y = clamp(s.y - shift, 0, h - 1)
  s.x = clamp(s.x, 0, w - 1)
  s.top = 0
  s.bottom = h - 1

proc resize*(v: Vt, w, h: int) =
  let w = max(w, 1)
  let h = max(h, 1)
  if w == v.w and h == v.h: return
  v.main.resizeScreen(w, h, true, v)
  v.alt.resizeScreen(w, h, true, v)
  v.w = w
  v.h = h
  v.wrapPending = false
  v.dirty = true

# -- reading ------------------------------------------------------------------------

proc text*(v: Vt, row: int): string =
  ## The visible text of one screen row (trailing blanks dropped), for tests.
  let g = v.grid
  for x in 0 ..< v.w:
    let c = g.at(x, row)
    if c.ch > 0: result.add $Rune(c.ch)
    elif c.ch < 0: result.add g.clusters[-c.ch - 1]
  var n = result.len
  while n > 0 and result[n - 1] == ' ': dec n
  result.setLen n

proc blit*(v: Vt, dst: var Grid, x0, y0, w, h: int, scroll = 0, showCursor = false) =
  ## Draw the screen (scrolled back `scroll` lines into the history) into a
  ## w x h area of `dst` at (x0, y0).
  let g = v.grid
  for row in 0 ..< min(h, v.h):
    let y = y0 + row
    if y < 0 or y >= dst.h: continue
    let src = row - scroll                  # < 0: from the scrollback
    for col in 0 ..< min(w, v.w):
      let x = x0 + col
      if x < 0 or x >= dst.w: continue
      var c: Cell
      if src >= 0:
        c = g.at(col, src)
        if c.ch < 0:
          dst.clusters.add g.clusters[-c.ch - 1]
          c.ch = int32(-dst.clusters.len)
      else:
        let i = v.scrollback.len + src
        c = if i >= 0 and col < v.scrollback[i].len: v.scrollback[i][col] else: blank()
      if col == min(w, v.w) - 1 and c.ch > 0 and cellWidth(c.ch) == 2:
        c.ch = int32(' ')                   # half a wide char at the edge
      dst.at(x, y) = c

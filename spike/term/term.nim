## Terminal layer prototype (P4 spike, throwaway): raw mode, input parser,
## cell grid and diff renderer. No widgets, no async: the editor's event loop
## owns the fds; this only turns bytes into events and grids into bytes.

import std/[unicode, posix, termios, strutils, sequtils]

# ================================================================== raw mode

type RawMode* = object
  saved: Termios
  active: bool

const
  EnterSeq* = "\e[?1049h\e[?2004h\e[?1004h\e[?1000h\e[?1002h\e[?1006h\e[?25l"
    ## alt screen, bracketed paste, focus events, mouse (press/drag) SGR, hide cursor
  LeaveSeq* = "\e[?1006l\e[?1002l\e[?1000l\e[?1004l\e[?2004l\e[0m\e[?25h\e[?1049l"

proc enterRaw*(fd: cint = 0): RawMode =
  discard tcGetAttr(fd, result.saved.addr)
  var t = result.saved
  t.c_iflag = t.c_iflag and not Cflag(BRKINT or ICRNL or INPCK or ISTRIP or IXON)
  t.c_oflag = t.c_oflag and not Cflag(OPOST)
  t.c_cflag = t.c_cflag or Cflag(CS8)
  t.c_lflag = t.c_lflag and not Cflag(ECHO or ICANON or IEXTEN or ISIG)
  t.c_cc[VMIN] = 0.char
  t.c_cc[VTIME] = 0.char
  discard tcSetAttr(fd, TCSAFLUSH, t.addr)
  result.active = true

proc leaveRaw*(m: var RawMode, fd: cint = 0) =
  if m.active:
    discard tcSetAttr(fd, TCSAFLUSH, m.saved.addr)
    m.active = false

proc termSize*(fd: cint = 1): (int, int) =
  var ws: IOctl_WinSize
  if ioctl(fd, TIOCGWINSZ, ws.addr) == 0 and ws.ws_col > 0:
    (ws.ws_col.int, ws.ws_row.int)
  else: (80, 24)

# ================================================================== input

type
  Mod* = enum mShift, mAlt, mCtrl, mSuper
  Key* = enum
    kChar, kEnter, kTab, kBackspace, kEsc, kUp, kDown, kLeft, kRight,
    kHome, kEnd, kPageUp, kPageDown, kInsert, kDelete,
    kF1, kF2, kF3, kF4, kF5, kF6, kF7, kF8, kF9, kF10, kF11, kF12
  EventKind* = enum evKey, evPaste, evFocusIn, evFocusOut, evMouse
  MouseKind* = enum mPress, mRelease, mDrag, mMove, mWheelUp, mWheelDown
  Event* = object
    case kind*: EventKind
    of evKey:
      key*: Key
      ch*: Rune           ## kChar only
      mods*: set[Mod]
    of evPaste:
      text*: string
    of evMouse:
      mouse*: MouseKind
      button*: int        ## 0 left, 1 middle, 2 right
      x*, y*: int         ## 0-based cell
      mmods*: set[Mod]
    of evFocusIn, evFocusOut: discard

  Parser* = object
    buf: string
    inPaste: bool

func keyEv(k: Key, mods: set[Mod] = {}): Event = Event(kind: evKey, key: k, mods: mods)
func charEv(r: Rune, mods: set[Mod] = {}): Event = Event(kind: evKey, key: kChar, ch: r, mods: mods)

func `$`*(e: Event): string =
  case e.kind
  of evKey:
    var s = ""
    if mCtrl in e.mods: s.add "C-"
    if mAlt in e.mods: s.add "A-"
    if mShift in e.mods: s.add "S-"
    if mSuper in e.mods: s.add "D-"
    if e.key == kChar: s.add $e.ch else: s.add ($e.key)[1 .. ^1]
    "<" & s & ">"
  of evPaste: "<Paste " & $e.text.len & ">"
  of evFocusIn: "<FocusIn>"
  of evFocusOut: "<FocusOut>"
  of evMouse: "<Mouse " & ($e.mouse)[1 .. ^1] & " " & $e.button & " " & $e.x & "," & $e.y & ">"

func modsFromParam(m: int): set[Mod] =
  ## xterm modifier parameter: 1 + bits (1 shift, 2 alt, 4 ctrl, 8 super)
  let b = max(m - 1, 0)
  if (b and 1) != 0: result.incl mShift
  if (b and 2) != 0: result.incl mAlt
  if (b and 4) != 0: result.incl mCtrl
  if (b and 8) != 0: result.incl mSuper

proc parseIntSafe(s: string, default = 0): int =
  if s.len == 0: return default
  try: parseInt(s) except ValueError: default

func ctrlByte(c: char): Event =
  case c
  of '\r', '\n': keyEv(kEnter)
  of '\t': keyEv(kTab)
  of '\x7f', '\x08': keyEv(kBackspace)
  of '\0': charEv(Rune(' '), {mCtrl})
  of '\x01' .. '\x07', '\x0b', '\x0c', '\x0e' .. '\x1a':
    charEv(Rune(ord(c) + ord('a') - 1), {mCtrl})
  of '\x1c' .. '\x1f': charEv(Rune(ord(c) + 0x40), {mCtrl})   # C-\ C-] C-^ C-_
  else: charEv(Rune(ord(c)))

const PasteEnd = "\e[201~"

proc csi(params, final: string, ev: var seq[Event]) =
  ## `params` is everything between "ESC [" and the final byte.
  if params.len > 0 and params[0] == '<' and final in ["M", "m"]:     # SGR mouse
    let p = params[1 .. ^1].split(';')
    if p.len < 3: return
    let b = parseIntSafe(p[0])
    var mods: set[Mod]
    if (b and 4) != 0: mods.incl mShift
    if (b and 8) != 0: mods.incl mAlt
    if (b and 16) != 0: mods.incl mCtrl
    let x = parseIntSafe(p[1], 1) - 1
    let y = parseIntSafe(p[2], 1) - 1
    var kind: MouseKind
    if (b and 64) != 0: kind = (if (b and 1) == 0: mWheelUp else: mWheelDown)
    elif (b and 32) != 0: kind = (if (b and 3) == 3: mMove else: mDrag)
    elif final == "m": kind = mRelease
    else: kind = mPress
    ev.add Event(kind: evMouse, mouse: kind, button: b and 3, x: x, y: y, mmods: mods)
    return
  let p = params.split(';')
  let mods = if p.len >= 2: modsFromParam(parseIntSafe(p[1].split(':')[0], 1)) else: {}
  case final
  of "A": ev.add keyEv(kUp, mods)
  of "B": ev.add keyEv(kDown, mods)
  of "C": ev.add keyEv(kRight, mods)
  of "D": ev.add keyEv(kLeft, mods)
  of "H": ev.add keyEv(kHome, mods)
  of "F": ev.add keyEv(kEnd, mods)
  of "P": ev.add keyEv(kF1, mods)
  of "Q": ev.add keyEv(kF2, mods)
  of "R": ev.add keyEv(kF3, mods)
  of "S": ev.add keyEv(kF4, mods)
  of "Z": ev.add keyEv(kTab, {mShift})
  of "I": (if params.len == 0: ev.add Event(kind: evFocusIn))
  of "O": (if params.len == 0: ev.add Event(kind: evFocusOut))
  of "~":
    let k = case parseIntSafe(p[0])
      of 1, 7: kHome
      of 4, 8: kEnd
      of 2: kInsert
      of 3: kDelete
      of 5: kPageUp
      of 6: kPageDown
      of 11: kF1
      of 12: kF2
      of 13: kF3
      of 14: kF4
      of 15: kF5
      of 17: kF6
      of 18: kF7
      of 19: kF8
      of 20: kF9
      of 21: kF10
      of 23: kF11
      of 24: kF12
      else: kChar
    if k != kChar: ev.add keyEv(k, mods)
  of "u":                                     # kitty / fixterms: code[:alt];mods u
    let code = parseIntSafe(p[0].split(':')[0], -1)
    if code < 0: return
    case code
    of 13: ev.add keyEv(kEnter, mods)
    of 9: ev.add keyEv(kTab, mods)
    of 127, 8: ev.add keyEv(kBackspace, mods)
    of 27: ev.add keyEv(kEsc, mods)
    else:
      if code < 0xE000 or code > 0xF8FF:      # skip the private-use functional keys
        ev.add charEv(Rune(code), mods)
  else: discard                               # unknown: dropped

proc feed*(p: var Parser, data: openArray[char]) =
  for c in data: p.buf.add c

proc events*(p: var Parser, flush = false): seq[Event] =
  ## Parse what is buffered. Incomplete sequences wait for more bytes unless
  ## `flush` (the caller's ESC timeout fired): then a lone ESC is the Esc key.
  var i = 0
  let b = p.buf
  while i < b.len:
    if p.inPaste:
      let e = b.find(PasteEnd, i)
      if e < 0:
        break                                  # keep collecting the paste
      result.add Event(kind: evPaste, text: b[i ..< e])
      p.inPaste = false
      i = e + PasteEnd.len
      continue
    let c = b[i]
    if c == '\e':
      if i + 1 >= b.len:
        if flush:
          result.add keyEv(kEsc); inc i
        break
      let n = b[i + 1]
      if n == '[':
        var j = i + 2
        while j < b.len and b[j] notin {'\x40' .. '\x7e'}: inc j
        if j >= b.len:
          if flush:                            # broken sequence: Alt-[
            result.add charEv(Rune('['), {mAlt}); i += 2
            continue
          break
        let params = b[i + 2 ..< j]
        let final = $b[j]
        i = j + 1
        if final == "~" and params == "200":
          p.inPaste = true
          continue
        csi(params, final, result)
        continue
      if n == 'O':
        if i + 2 >= b.len:
          if flush:
            result.add charEv(Rune('O'), {mAlt}); i += 2
            continue
          break
        let f = b[i + 2]
        case f
        of 'A': result.add keyEv(kUp)
        of 'B': result.add keyEv(kDown)
        of 'C': result.add keyEv(kRight)
        of 'D': result.add keyEv(kLeft)
        of 'H': result.add keyEv(kHome)
        of 'F': result.add keyEv(kEnd)
        of 'P': result.add keyEv(kF1)
        of 'Q': result.add keyEv(kF2)
        of 'R': result.add keyEv(kF3)
        of 'S': result.add keyEv(kF4)
        else: discard
        i += 3
        continue
      if n == '\e':
        result.add keyEv(kEsc); inc i
        continue
      # Alt + key
      if n.ord < 0x20 or n == '\x7f':
        var e = ctrlByte(n)
        e.mods.incl mAlt
        result.add e
        i += 2
        continue
      let lead = n.ord
      let rl = if (lead and 0xE0) == 0xC0: 2 elif (lead and 0xF0) == 0xE0: 3
               elif (lead and 0xF8) == 0xF0: 4 else: 1
      if i + 1 + rl > b.len:
        if not flush: break
        result.add keyEv(kEsc); inc i
        continue
      result.add charEv(runeAt(b, i + 1), {mAlt})
      i += 1 + rl
      continue
    if c.ord < 0x20 or c == '\x7f':
      result.add ctrlByte(c); inc i
      continue
    # UTF-8 text
    let need = if (c.ord and 0xE0) == 0xC0: 2 elif (c.ord and 0xF0) == 0xE0: 3
               elif (c.ord and 0xF8) == 0xF0: 4 else: 1
    if i + need > b.len:
      if flush:
        result.add charEv(Rune(0xFFFD)); i = b.len
      break
    result.add charEv(runeAt(b, i))
    i += need
  p.buf = b[i .. ^1]

func pending*(p: Parser): bool = p.buf.len > 0 and not p.inPaste
  ## true while an incomplete sequence waits (start the ESC timeout)

# ================================================================== cells and grid

type
  Color* = distinct uint32
  Attr* = enum aBold, aDim, aItalic, aUnderline, aUndercurl, aReverse, aStrike
  Cell* = object
    ch*: int32            ## code point; 0 = continuation of a wide char; <0 = -(cluster index + 1)
    fg*, bg*, ul*: Color
    attrs*: set[Attr]
  Grid* = object
    w*, h*: int
    cells*: seq[Cell]
    clusters*: seq[string]  ## multi-code-point graphemes (combining marks, ZWJ emoji)

const DefaultColor* = Color(0x0100_0000'u32)

func `==`*(a, b: Color): bool {.borrow.}
func rgb*(r, g, b: int): Color = Color(uint32(r shl 16 or g shl 8 or b))
func isDefault(c: Color): bool = uint32(c) == uint32(DefaultColor)
func r(c: Color): int = int((uint32(c) shr 16) and 0xFF)
func g(c: Color): int = int((uint32(c) shr 8) and 0xFF)
func bl(c: Color): int = int(uint32(c) and 0xFF)

func blank*(): Cell = Cell(ch: int32(' '), fg: DefaultColor, bg: DefaultColor, ul: DefaultColor)

func runeWidth*(r: int): int =
  ## Spike-grade width: 0 for combining marks, 2 for the main wide ranges.
  ## The real core uses unicodedb (P5).
  if r < 0x300: return 1
  if r in 0x300 .. 0x36F or r in 0x200B .. 0x200F or r in 0xFE00 .. 0xFE0F: return 0
  if r in 0x1100 .. 0x115F or r in 0x2E80 .. 0x303E or r in 0x3041 .. 0x33FF or
     r in 0x3400 .. 0x4DBF or r in 0x4E00 .. 0x9FFF or r in 0xA000 .. 0xA4CF or
     r in 0xAC00 .. 0xD7A3 or r in 0xF900 .. 0xFAFF or r in 0xFE30 .. 0xFE4F or
     r in 0xFF00 .. 0xFF60 or r in 0xFFE0 .. 0xFFE6 or r in 0x1F300 .. 0x1F64F or
     r in 0x1F900 .. 0x1F9FF or r in 0x20000 .. 0x3FFFD: return 2
  1

proc newGrid*(w, h: int): Grid =
  Grid(w: w, h: h, cells: newSeqWith(w * h, blank()))

template at*(g: Grid, x, y: int): Cell = g.cells[y * g.w + x]

proc clear*(g: var Grid) =
  for c in g.cells.mitems: c = blank()
  g.clusters.setLen 0

proc put*(g: var Grid, x, y: int, s: string, fg = DefaultColor, bg = DefaultColor,
          attrs: set[Attr] = {}, ul = DefaultColor): int {.discardable.} =
  ## Write text at (x, y), clipped to the row. Combining marks join the
  ## previous cell. Returns the x after the text.
  var x = x
  let base = Cell(fg: fg, bg: bg, ul: ul, attrs: attrs)
  var lastX = -1
  for r in s.runes:
    let cp = int(r)
    let w = runeWidth(cp)
    if w == 0:
      if lastX >= 0:                       # attach to the previous cell as a cluster
        var cell = g.at(lastX, y)
        var text = if cell.ch < 0: g.clusters[-cell.ch - 1] else: $Rune(cell.ch)
        text.add $r
        if cell.ch < 0: g.clusters[-cell.ch - 1] = text
        else:
          g.clusters.add text
          cell.ch = int32(-g.clusters.len)
        g.at(lastX, y) = cell
      continue
    if x + w > g.w: break
    var c = base
    c.ch = int32(cp)
    g.at(x, y) = c
    if w == 2:
      var cont = base
      cont.ch = 0
      g.at(x + 1, y) = cont
    lastX = x
    x += w
  x

# ================================================================== renderer

type Renderer* = object
  front*: Grid            ## what the terminal shows
  valid: bool             ## false: next frame is a full repaint

proc newRenderer*(w, h: int): Renderer = Renderer(front: newGrid(w, h))

proc invalidate*(r: var Renderer) = r.valid = false

proc sgr(o: var string, c: Cell, pen: var Cell, first: var bool) =
  ## Emit the SGR changes from `pen` to `c` (reset when an attribute turns off).
  if not first and c.fg == pen.fg and c.bg == pen.bg and c.ul == pen.ul and c.attrs == pen.attrs:
    return
  var parts: seq[string]
  let reset = first or (pen.attrs - c.attrs).card > 0
  if reset: parts.add "0"
  let prev = if reset: blank() else: pen
  let added = if reset: c.attrs else: c.attrs - prev.attrs
  if aBold in added: parts.add "1"
  if aDim in added: parts.add "2"
  if aItalic in added: parts.add "3"
  if aUndercurl in added: parts.add "4:3"
  elif aUnderline in added: parts.add "4"
  if aReverse in added: parts.add "7"
  if aStrike in added: parts.add "9"
  if c.fg != prev.fg or reset:
    if not c.fg.isDefault: parts.add "38;2;" & $c.fg.r & ";" & $c.fg.g & ";" & $c.fg.bl
    elif not reset: parts.add "39"
  if c.bg != prev.bg or reset:
    if not c.bg.isDefault: parts.add "48;2;" & $c.bg.r & ";" & $c.bg.g & ";" & $c.bg.bl
    elif not reset: parts.add "49"
  if c.ul != prev.ul or reset:
    if not c.ul.isDefault: parts.add "58:2::" & $c.ul.r & ":" & $c.ul.g & ":" & $c.ul.bl
    elif not reset: parts.add "59"
  if parts.len > 0:
    o.add "\e["
    o.add parts.join(";")
    o.add 'm'
  var p = c
  p.ch = 0
  pen = p
  first = false

func sameCell(a: Grid, ai: int, b: Grid, bi: int): bool =
  let x = a.cells[ai]
  let y = b.cells[bi]
  if x.fg != y.fg or x.bg != y.bg or x.ul != y.ul or x.attrs != y.attrs: return false
  if x.ch >= 0 or y.ch >= 0: return x.ch == y.ch
  a.clusters[-x.ch - 1] == b.clusters[-y.ch - 1]

proc render*(r: var Renderer, back: Grid, cursor: (int, int) = (-1, -1)): string =
  ## Bytes that turn the terminal from `front` into `back` (then front = back).
  ## Wrapped in synchronized-output markers; skips unchanged cells; rewrites
  ## short unchanged gaps instead of moving the cursor.
  var o = newStringOfCap(256)
  o.add "\e[?2026h"
  let full = not r.valid or r.front.w != back.w or r.front.h != back.h
  if full:
    o.add "\e[0m\e[2J"
    r.front = newGrid(back.w, back.h)
    r.front.cells.setLen(0)
  var pen = blank()
  var first = true
  var cx, cy = -1                       # terminal cursor, -1 = unknown
  for y in 0 ..< back.h:
    if not full:
      # fast path: identical row memory (and identical cluster texts) -> skip it.
      # A false "different" (e.g. padding bytes) only falls back to per-cell compare.
      let rowStart = y * back.w
      if equalMem(r.front.cells[rowStart].addr, back.cells[rowStart].unsafeAddr, back.w * sizeof(Cell)):
        var same = true
        for x in 0 ..< back.w:
          let ch = back.cells[rowStart + x].ch
          if ch < 0 and r.front.clusters[-ch - 1] != back.clusters[-ch - 1]:
            same = false
            break
        if same: continue
    var x = 0
    while x < back.w:
      let i = y * back.w + x
      let c = back.cells[i]
      if c.ch == 0:                       # continuation: drawn by its lead cell
        inc x
        continue
      if not full and sameCell(r.front, i, back, i):
        inc x
        continue
      if cy != y or cx != x:
        # short gap on this row: cheaper to rewrite the cells than to move
        if cy == y and cx >= 0 and x > cx and x - cx <= 4:
          var gx = cx
          while gx < x:
            let gi = y * back.w + gx
            let gc = back.cells[gi]
            if gc.ch == 0:
              inc gx
              continue
            sgr(o, gc, pen, first)
            if gc.ch > 0: o.add $Rune(gc.ch) else: o.add back.clusters[-gc.ch - 1]
            gx += (if gc.ch > 0: max(1, runeWidth(gc.ch)) else: 1)
          cx = gx
        if cy != y or cx != x:
          o.add "\e[" & $(y + 1) & ";" & $(x + 1) & "H"
      sgr(o, c, pen, first)
      let w = if c.ch > 0: max(1, runeWidth(c.ch)) else: 1
      if c.ch > 0: o.add $Rune(c.ch) else: o.add back.clusters[-c.ch - 1]
      x += w
      cx = x
      cy = y
  o.add "\e[0m"
  if cursor[0] >= 0:
    o.add "\e[" & $(cursor[1] + 1) & ";" & $(cursor[0] + 1) & "H\e[?25h"
  else:
    o.add "\e[?25l"
  o.add "\e[?2026l"
  r.front = back
  r.valid = true
  o

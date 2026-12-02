## The terminal layer: raw mode, an input parser (bytes -> key events), a cell
## grid and a diff renderer (grid -> the bytes that update the screen).
##
## Grown from the P4 spike (`spike/term/term.nim`). No widgets and no I/O
## policy: the front end's event loop owns the file descriptors; this module
## only turns bytes into events and grids into bytes. Widths come from
## `voidcore/textwidth` (the same table the editor uses for cursor columns),
## so what is drawn and where the cursor goes always agree.
##
## Colours are 24-bit in the grid; the renderer turns them into what the
## terminal supports (`cdTrue`, `cd256`, `cd16`), chosen once at start-up
## from `$COLORTERM` / `$TERM` (`detectColorDepth`).

import std/[math, os, posix, strutils, termios, unicode]
import ../voidcore/textwidth

# ================================================================== raw mode

type RawMode* = object
  saved: Termios
  active: bool

const
  EnterSeq* = "\e[?1049h\e[?2004h\e[?1004h\e[?1000h\e[?1002h\e[?1006h\e[?25l"
    ## alt screen, bracketed paste, focus events, mouse (press/drag) SGR, hide cursor
  LeaveSeq* = "\e[?1006l\e[?1002l\e[?1000l\e[?1004l\e[?2004l\e[0m\e[0 q\e[?25h\e[?1049l"
    ## the reverse, plus the terminal's default cursor shape
  CursorBlock* = "\e[2 q"
  CursorBar* = "\e[6 q"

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
  ## (columns, rows); 80x24 when the size can't be read.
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

const MaxPaste = 64 * 1024 * 1024   ## a paste larger than this is cut (memory guard)

func keyEv*(k: Key, mods: set[Mod] = {}): Event = Event(kind: evKey, key: k, mods: mods)
func charEv*(r: Rune, mods: set[Mod] = {}): Event = Event(kind: evKey, key: kChar, ch: r, mods: mods)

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
  if s.len == 0 or s.len > 9: return default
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
  if params.len > 0 and params[0] in {'?', '>', '='}:
    return                                    # replies to queries: not keys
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
      if code < 0x110000 and (code < 0xD800 or code > 0xDFFF) and
          (code < 0xE000 or code > 0xF8FF):   # skip surrogates and private-use keys
        ev.add charEv(Rune(code), mods)
  else: discard                               # unknown: dropped

proc feed*(p: var Parser, data: openArray[char]) =
  let start = p.buf.len
  p.buf.setLen(start + data.len)
  if data.len > 0:
    copyMem(p.buf[start].addr, data[0].unsafeAddr, data.len)

func utf8Len(c: char): int {.inline.} =
  let o = ord(c)
  if (o and 0xE0) == 0xC0: 2 elif (o and 0xF0) == 0xE0: 3
  elif (o and 0xF8) == 0xF0: 4 else: 1

proc events*(p: var Parser, flush = false): seq[Event] =
  ## Parse what is buffered. Incomplete sequences wait for more bytes unless
  ## `flush` (the caller's ESC timeout fired): then a lone ESC is the Esc key.
  var i = 0
  template b: untyped = p.buf
  while i < b.len:
    if p.inPaste:
      let e = b.find(PasteEnd, i)
      if e < 0:
        if b.len - i > MaxPaste:              # runaway paste: deliver what we have
          result.add Event(kind: evPaste, text: b[i ..< b.len])
          i = b.len
        break                                 # keep collecting the paste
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
          if flush:                           # broken sequence: Alt-[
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
        of 'M': result.add keyEv(kEnter)
        else: discard
        i += 3
        continue
      if n == ']' or n == 'P' or n == '_':     # OSC / DCS / APC reply: skip to ST or BEL
        var j = i + 2
        var done = false
        while j < b.len:
          if b[j] == '\a': done = true; inc j; break
          if b[j] == '\e' and j + 1 < b.len and b[j + 1] == '\\':
            done = true; j += 2; break
          inc j
        if not done and not flush: break
        i = j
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
      let rl = utf8Len(n)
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
    let need = utf8Len(c)
    if i + need > b.len:
      if flush:
        result.add charEv(Rune(0xFFFD)); i = b.len
      break
    result.add charEv(runeAt(b, i))
    i += need
  if i > 0:
    p.buf = b[i .. ^1]

func pending*(p: Parser): bool = p.buf.len > 0 and not p.inPaste
  ## true while an incomplete sequence waits (start the ESC timeout)

# -- events to the editor's key strings (curses names, see keymap.nim) ----------

proc toKeys*(e: Event): seq[string] =
  ## The key strings the editor understands for one event. Alt+x arrives as
  ## ESC then x, like curses delivers it. Empty: nothing for the editor.
  case e.kind
  of evPaste: @["\x1b[200~" & e.text]
  of evFocusIn: @["KEY_FOCUS_IN"]
  of evFocusOut: @["KEY_FOCUS_OUT"]
  of evMouse: @[]
  of evKey:
    var k: string
    case e.key
    of kChar:
      let o = int(e.ch)
      if mCtrl in e.mods and o < 0x80:
        let c = char(o)
        k = case c
          of 'a'..'z': $char(o - ord('a') + 1)
          of 'A'..'Z': $char(o - ord('A') + 1)
          of '@', ' ': "\0"
          of '[': "\x1b"
          of '\\', ']', '^', '_': $char(o - 0x40)
          of '/': "\x1f"                # Ctrl-/ (kitty sends it as such; legacy: 0x1f)
          of '?': "\x7f"
          else: $e.ch
      else:
        k = $e.ch
    of kEnter: k = "\n"
    of kTab: k = (if mShift in e.mods: "KEY_BTAB" else: "\t")
    of kBackspace: k = "\x7f"
    of kEsc: k = "\x1b"
    of kUp: k = "KEY_UP"
    of kDown: k = "KEY_DOWN"
    of kLeft: k = "KEY_LEFT"
    of kRight: k = "KEY_RIGHT"
    of kHome: k = "KEY_HOME"
    of kEnd: k = "KEY_END"
    of kPageUp: k = "KEY_PPAGE"
    of kPageDown: k = "KEY_NPAGE"
    of kInsert: k = "KEY_IC"
    of kDelete: k = "KEY_DC"
    of kF1 .. kF12: k = "KEY_F(" & $(ord(e.key) - ord(kF1) + 1) & ")"
    if mAlt in e.mods and e.key != kEsc: @["\x1b", k] else: @[k]

proc keyBytes*(e: Event): string =
  ## The bytes a classic xterm would send for `e` (keys forwarded to a child
  ## program in a pseudo-terminal: the agent panel).
  case e.kind
  of evPaste: return "\e[200~" & e.text & PasteEnd
  of evFocusIn: return "\e[I"
  of evFocusOut: return "\e[O"
  of evMouse: return ""
  of evKey: discard
  let m = 1 + (if mShift in e.mods: 1 else: 0) + (if mAlt in e.mods: 2 else: 0) +
          (if mCtrl in e.mods: 4 else: 0)
  proc csiKey(final: char, m: int): string =
    if m > 1: "\e[1;" & $m & final else: "\e[" & final
  proc tilde(n, m: int): string =
    if m > 1: "\e[" & $n & ";" & $m & "~" else: "\e[" & $n & "~"
  let alt = if mAlt in e.mods: "\e" else: ""
  case e.key
  of kChar:
    for k in e.toKeys:
      result.add k
  of kEnter: result = alt & "\r"
  of kTab: result = (if mShift in e.mods: "\e[Z" else: alt & "\t")
  of kBackspace: result = alt & "\x7f"
  of kEsc: result = "\e"
  of kUp: result = csiKey('A', m)
  of kDown: result = csiKey('B', m)
  of kRight: result = csiKey('C', m)
  of kLeft: result = csiKey('D', m)
  of kHome: result = csiKey('H', m)
  of kEnd: result = csiKey('F', m)
  of kPageUp: result = tilde(5, m)
  of kPageDown: result = tilde(6, m)
  of kInsert: result = tilde(2, m)
  of kDelete: result = tilde(3, m)
  of kF1: result = (if m > 1: "\e[1;" & $m & "P" else: "\eOP")
  of kF2: result = (if m > 1: "\e[1;" & $m & "Q" else: "\eOQ")
  of kF3: result = (if m > 1: "\e[1;" & $m & "R" else: "\eOR")
  of kF4: result = (if m > 1: "\e[1;" & $m & "S" else: "\eOS")
  of kF5: result = tilde(15, m)
  of kF6: result = tilde(17, m)
  of kF7: result = tilde(18, m)
  of kF8: result = tilde(19, m)
  of kF9: result = tilde(20, m)
  of kF10: result = tilde(21, m)
  of kF11: result = tilde(23, m)
  of kF12: result = tilde(24, m)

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
  ColorDepth* = enum cd16, cd256, cdTrue

const DefaultColor* = Color(0x0100_0000'u32)

func `==`*(a, b: Color): bool {.borrow.}
func rgb*(r, g, b: int): Color = Color(uint32((r and 255) shl 16 or (g and 255) shl 8 or (b and 255)))
func isDefault*(c: Color): bool = uint32(c) == uint32(DefaultColor)
func r(c: Color): int = int((uint32(c) shr 16) and 0xFF)
func g(c: Color): int = int((uint32(c) shr 8) and 0xFF)
func bl(c: Color): int = int(uint32(c) and 0xFF)

func blank*(): Cell = Cell(ch: int32(' '), fg: DefaultColor, bg: DefaultColor, ul: DefaultColor)

proc cellWidth*(cp: int): int {.inline.} =
  ## Columns one code point takes on screen (control characters: 1).
  charWidth(Rune(cp))

proc newGrid*(w, h: int): Grid =
  result = Grid(w: max(w, 0), h: max(h, 0))
  result.cells = newSeq[Cell](result.w * result.h)
  for c in result.cells.mitems: c = blank()

template at*(g: Grid, x, y: int): Cell = g.cells[(y) * g.w + (x)]

proc clear*(g: var Grid) =
  for c in g.cells.mitems: c = blank()
  g.clusters.setLen 0

proc clusterWidth(g: Grid, c: Cell): int =
  ## Columns a cell's text takes: a cluster is as wide as its first code point.
  if c.ch > 0: return max(1, cellWidth(c.ch))
  if c.ch == 0: return 0
  let t = g.clusters[-c.ch - 1]
  if t.len == 0: 1 else: max(1, cellWidth(int(t.runeAt(0))))

proc unsplit(g: var Grid, x, y: int) =
  ## About to overwrite cell (x, y): blank the other half of a wide
  ## character it belongs to, so no half is left behind.
  if x < 0 or x >= g.w: return
  let c = g.at(x, y)
  if c.ch == 0:
    if x > 0:
      var lead = g.at(x - 1, y)
      lead.ch = int32(' ')
      g.at(x - 1, y) = lead
  elif g.clusterWidth(c) == 2 and x + 1 < g.w and g.at(x + 1, y).ch == 0:
    var cont = g.at(x + 1, y)
    cont.ch = int32(' ')
    g.at(x + 1, y) = cont

proc fill*(g: var Grid, x, y, w: int, fg = DefaultColor, bg = DefaultColor,
           attrs: set[Attr] = {}) =
  ## Blank `w` cells from (x, y) in the given colours (clipped).
  if y < 0 or y >= g.h: return
  var c = blank()
  c.fg = fg
  c.bg = bg
  c.attrs = attrs
  let a = max(x, 0)
  let b = min(x + w, g.w)
  if a >= b: return
  g.unsplit(a, y)
  g.unsplit(b - 1, y)
  for i in a ..< b:
    g.at(i, y) = c

proc style*(g: var Grid, x, y, w: int, fg = DefaultColor, bg = DefaultColor,
            attrs: set[Attr] = {}, keepFg = false, keepBg = false) =
  ## Recolour `w` cells from (x, y), keeping their text (clipped).
  if y < 0 or y >= g.h: return
  for i in max(x, 0) ..< min(x + w, g.w):
    var c = g.at(i, y)
    if not keepFg: c.fg = fg
    if not keepBg: c.bg = bg
    c.attrs = c.attrs + attrs
    g.at(i, y) = c

proc put*(g: var Grid, x, y: int, s: string, fg = DefaultColor, bg = DefaultColor,
          attrs: set[Attr] = {}, ul = DefaultColor, maxX = -1): int {.discardable.} =
  ## Write text at (x, y), clipped to the row (or to `maxX`). Combining marks
  ## join the previous cell; control characters are drawn as "·". A wide
  ## character that doesn't fit is drawn as a space. Returns the x after the text.
  var x = x
  if y < 0 or y >= g.h: return x
  let limit = if maxX < 0: g.w else: min(maxX, g.w)
  let base = Cell(fg: fg, bg: bg, ul: ul, attrs: attrs)
  var lastX = -1
  for r0 in s.runes:
    let r = displayChar(r0)
    let cp = int(r)
    let w = cellWidth(cp)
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
    if x + w > limit:
      if w == 2 and x < limit and x >= 0:  # half a wide char: blank it
        g.unsplit(x, y)
        var c = base
        c.ch = int32(' ')
        g.at(x, y) = c
        inc x
      break
    if x >= 0:
      g.unsplit(x, y)
      if w == 2: g.unsplit(x + 1, y)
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

# ================================================================== colour

func cube(v: int): int =
  ## Nearest 6x6x6 cube level for a 0..255 channel.
  if v < 48: 0 elif v < 115: 1 else: (v - 35) div 40

func to256*(c: Color): int =
  ## The nearest xterm 256-colour index (cube or grey ramp).
  let (r, g, b) = (c.r, c.g, c.bl)
  let (cr, cg, cb) = (cube(r), cube(g), cube(b))
  let levels = [0, 95, 135, 175, 215, 255]
  let cubeIdx = 16 + 36 * cr + 6 * cg + cb
  let dc = (r - levels[cr]) ^ 2 + (g - levels[cg]) ^ 2 + (b - levels[cb]) ^ 2
  let avg = (r + g + b) div 3
  let gi = if avg > 238: 23 else: max(0, (avg - 3) div 10)
  let gv = 8 + gi * 10
  let dg = (r - gv) ^ 2 + (g - gv) ^ 2 + (b - gv) ^ 2
  if dg < dc: 232 + gi else: cubeIdx

const Ansi16 = [(0, 0, 0), (205, 0, 0), (0, 205, 0), (205, 205, 0), (0, 0, 238),
                (205, 0, 205), (0, 205, 205), (229, 229, 229), (127, 127, 127),
                (255, 0, 0), (0, 255, 0), (255, 255, 0), (92, 92, 255), (255, 0, 255),
                (0, 255, 255), (255, 255, 255)]

func to16*(c: Color): int =
  ## The nearest of the 16 ANSI colours.
  var best = 0
  var bestD = high(int)
  for i, (r, g, b) in Ansi16:
    let d = (c.r - r) ^ 2 + (c.g - g) ^ 2 + (c.bl - b) ^ 2
    if d < bestD:
      bestD = d
      best = i
  best

proc detectColorDepth*(): ColorDepth =
  ## From the environment: COLORTERM=truecolor/24bit, else *256color* TERM.
  let ct = getEnv("COLORTERM").toLowerAscii
  if ct in ["truecolor", "24bit"]: return cdTrue
  let term = getEnv("TERM").toLowerAscii
  if term.contains("direct") or term in ["xterm-kitty", "xterm-ghostty", "wezterm",
                                          "alacritty", "foot"]: return cdTrue
  if term.contains("256"): return cd256
  if term in ["linux", "vt100", "dumb"]: return cd16
  cd256

proc colorCode(o: var string, c: Color, bg: bool, depth: ColorDepth) =
  if c.isDefault:
    o.add(if bg: "49" else: "39")
    return
  case depth
  of cdTrue:
    o.add(if bg: "48;2;" else: "38;2;")
    o.add $c.r; o.add ';'; o.add $c.g; o.add ';'; o.add $c.bl
  of cd256:
    o.add(if bg: "48;5;" else: "38;5;")
    o.add $to256(c)
  of cd16:
    let i = to16(c)
    let base = if bg: (if i < 8: 40 else: 100) else: (if i < 8: 30 else: 90)
    o.add $(base + (i mod 8))

# ================================================================== renderer

type Renderer* = object
  front*: Grid            ## what the terminal shows
  valid: bool             ## false: next frame is a full repaint
  depth*: ColorDepth
  cursorShape: string

proc newRenderer*(w, h: int, depth = cdTrue): Renderer =
  Renderer(front: newGrid(w, h), depth: depth)

proc invalidate*(r: var Renderer) = r.valid = false

proc sgr(o: var string, c: Cell, pen: var Cell, first: var bool, depth: ColorDepth) =
  ## Emit the SGR changes from `pen` to `c` (reset when an attribute turns off).
  if not first and c.fg == pen.fg and c.bg == pen.bg and c.ul == pen.ul and c.attrs == pen.attrs:
    return
  var parts = newStringOfCap(32)
  template part(s: untyped) =
    if parts.len > 0: parts.add ';'
    parts.add s
  let reset = first or (pen.attrs - c.attrs).card > 0
  if reset: part "0"
  let prev = if reset: blank() else: pen
  let added = if reset: c.attrs else: c.attrs - prev.attrs
  if aBold in added: part "1"
  if aDim in added: part "2"
  if aItalic in added: part "3"
  if aUndercurl in added: part(if depth == cdTrue: "4:3" else: "4")
  elif aUnderline in added: part "4"
  if aReverse in added: part "7"
  if aStrike in added: part "9"
  if c.fg != prev.fg or (reset and not c.fg.isDefault):
    if parts.len > 0: parts.add ';'
    colorCode(parts, c.fg, false, depth)
  if c.bg != prev.bg or (reset and not c.bg.isDefault):
    if parts.len > 0: parts.add ';'
    colorCode(parts, c.bg, true, depth)
  if depth == cdTrue and (c.ul != prev.ul or (reset and not c.ul.isDefault)):
    if c.ul.isDefault: part "59"
    else: part("58:2::" & $c.ul.r & ":" & $c.ul.g & ":" & $c.ul.bl)
  if parts.len > 0:
    o.add "\e["
    o.add parts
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

proc addCellText(o: var string, g: Grid, c: Cell) {.inline.} =
  if c.ch > 0: o.add $Rune(c.ch) else: o.add g.clusters[-c.ch - 1]


proc render*(r: var Renderer, back: Grid, cursor: (int, int) = (-1, -1),
             shape = CursorBlock): string =
  ## Bytes that turn the terminal from `front` into `back` (then front = back).
  ## Wrapped in synchronized-output markers; skips unchanged cells; rewrites
  ## short unchanged gaps instead of moving the cursor. `cursor` = (x, y), or
  ## (-1, -1) to hide it.
  var o = newStringOfCap(256)
  o.add "\e[?2026h"
  let full = not r.valid or r.front.w != back.w or r.front.h != back.h
  if full:
    o.add "\e[0m\e[2J"
    r.front = newGrid(back.w, back.h)
  var pen = blank()
  var first = true
  var cx, cy = -1                       # terminal cursor, -1 = unknown
  for y in 0 ..< back.h:
    if not full and back.w > 0:
      # fast path: identical row memory (and identical cluster texts) -> skip it.
      let rowStart = y * back.w
      if equalMem(r.front.cells[rowStart].addr, back.cells[rowStart].unsafeAddr,
                  back.w * sizeof(Cell)):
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
            let gc = back.cells[y * back.w + gx]
            if gc.ch == 0:
              inc gx
              continue
            sgr(o, gc, pen, first, r.depth)
            o.addCellText(back, gc)
            gx += back.clusterWidth(gc)
          cx = gx
        if cy != y or cx != x:
          o.add "\e["
          o.add $(y + 1)
          o.add ';'
          o.add $(x + 1)
          o.add 'H'
      sgr(o, c, pen, first, r.depth)
      o.addCellText(back, c)
      x += back.clusterWidth(c)
      cx = x
      cy = y
  o.add "\e[0m"
  if shape != r.cursorShape:
    o.add shape
    r.cursorShape = shape
  if cursor[0] >= 0 and cursor[1] >= 0:
    o.add "\e[" & $(cursor[1] + 1) & ";" & $(cursor[0] + 1) & "H\e[?25h"
  else:
    o.add "\e[?25l"
  o.add "\e[?2026l"
  r.front = back
  r.valid = true
  o

## Terminal display width of text: tabs, wide (CJK/emoji) and zero-width
## characters, plus grapheme cluster boundaries.
##
## A port of `void/core/textwidth.py`, which is the spec: the widths match it
## code point for code point (tests/test_voidcore_width.py at the repo root
## checks all 0x110000 of them, exactly when Python's Unicode version equals
## unicodedb's, 16.0).
##
## Buffer positions are code point indexes; screen positions are display
## columns. Everything that turns one into the other (drawing, cursor
## placement, horizontal scrolling, highlights) goes through here.
##
## Text is UTF-8 (`openArray[char]`); `col` arguments count code points.
##
## Like the Python module, widths are per code point: an emoji built from
## several code points joined by ZWJ is measured as the sum of its parts.
## `graphemeEnd` / `graphemeStart` find cluster boundaries for the P6
## renderer; motions still move by code point, as in Python.
##
## Differences from Python: a negative `col` counts as 0 (Python would slice
## from the end; no caller passes one).

import std/unicode
import unicodedb/[properties, widths]

const
  ZWJ = 0x200D
  DotRune = Rune(0xB7)   ## "·", drawn for control characters

func isControl(o: int): bool {.inline.} =
  o < 0x20 or (o >= 0x7F and o < 0xA0)

proc wideOrZero(o: int): int =
  ## Python's char_width for o >= 0xA0.
  let props = Rune(o).properties
  if props.combining != 0 or o in [0x200B, 0x200C, 0x200D, 0xFEFF]:
    return 0
  if o >= 0xFE00 and o <= 0xFE0F:     # variation selectors
    return 0
  let cat = props.unicodeCategory
  if cat == ctgMn or cat == ctgMe or cat == ctgCf:
    return 0
  let w = Rune(o).unicodeWidth
  if w == uwdtWide or w == uwdtFull:
    return 2
  1

# Widths of the Basic Multilingual Plane, built when the module loads
# (~0.5 ms) and read-only afterwards, so any thread may read it. Three
# unicodedb lookups per character would add up when drawing.
var bmp: array[0x10000, int8]
for o in 0xA0 ..< 0x10000:
  bmp[o] = int8(wideOrZero(o))

proc charWidth*(r: Rune): int =
  ## Columns a single non-tab character occupies: 0, 1 or 2. Control
  ## characters are drawn as one placeholder cell.
  let o = int(r)
  if o < 0xA0:
    return 1
  if o < 0x10000:
    return int(bmp[o])
  if o > 0x10FFFF:
    return 1
  wideOrZero(o)

func displayChar*(r: Rune): Rune {.inline.} =
  ## What to draw for a non-tab character (control chars become a dot).
  if isControl(int(r)): DotRune else: r

proc advance*(r: Rune, col, tabWidth: int): int {.inline.} =
  ## Display column after drawing `r` starting at display column `col`.
  if int(r) == ord('\t'):
    return col + tabWidth - (col mod tabWidth)
  col + charWidth(r)

func isPlain(s: openArray[char]): bool {.inline.} =
  ## Printable ASCII with no tabs: one column per character.
  for c in s:
    if c < ' ' or c > '~': return false
  true

template eachRune(s: openArray[char], r, body: untyped) =
  var i = 0
  while i < s.len:
    var r: Rune
    fastRuneAt(s, i, r, true)
    body

proc displayWidth*(text: openArray[char], tabWidth: int, startCol = 0): int =
  ## Columns `text` takes when it starts at display column `startCol`.
  if isPlain(text):
    return text.len
  var col = startCol
  eachRune(text, r):
    col = advance(r, col, tabWidth)
  col - startCol

func byteOfCol(s: openArray[char], col: int): int =
  ## Byte offset of code point `col` (clamped to the end).
  var i = 0
  var n = 0
  while i < s.len and n < col:
    i += (if ord(s[i]) < 0x80: 1
          elif ord(s[i]) < 0xE0: 2
          elif ord(s[i]) < 0xF0: 3
          else: 4)
    inc n
  min(i, s.len)

proc colToX*(line: openArray[char], col, tabWidth: int): int =
  ## Display column where code point `col` of `line` starts.
  displayWidth(line.toOpenArray(0, byteOfCol(line, col) - 1), tabWidth)

proc xToCol*(line: openArray[char], x, tabWidth: int): int =
  ## Code point index whose cell covers display column `x` (clamped to the
  ## line length).
  var cur = 0
  var i = 0
  eachRune(line, r):
    let nxt = advance(r, cur, tabWidth)
    if x < nxt:
      return i
    cur = nxt
    inc i
  i

proc renderSegment*(text: openArray[char], startX, viewX, viewWidth, tabWidth: int):
    tuple[offset: int, visible: string, endX: int] =
  ## Lay out `text` beginning at display column `startX`, clipped to the view
  ## `[viewX, viewX + viewWidth)`.
  ##
  ## `offset` is where the visible part begins relative to `viewX`;
  ## `visible` has tabs expanded and control chars replaced; a wide char cut
  ## by an edge becomes spaces; `endX` is the display column after `text`.
  let viewEnd = viewX + viewWidth
  if isPlain(text):
    let endX = startX + text.len
    let lo = max(startX, viewX)
    let hi = min(endX, viewEnd)
    if hi <= lo:
      return (max(0, startX - viewX), "", endX)
    var vis = newString(hi - lo)
    if hi > lo:
      copyMem(addr vis[0], unsafeAddr text[lo - startX], hi - lo)
    return (lo - viewX, vis, endX)
  var first = -1
  var x = startX
  var vis = ""
  var i = 0
  while i < text.len:
    var r: Rune
    fastRuneAt(text, i, r, true)
    let nxt = advance(r, x, tabWidth)
    if nxt <= viewX:
      x = nxt
      continue
    if x >= viewEnd:
      break
    let lo = max(x, viewX)
    let hi = min(nxt, viewEnd)
    if first < 0:
      first = lo - viewX
    if int(r) == ord('\t') or lo != x or hi != nxt:
      for _ in lo ..< hi: vis.add ' '
    else:
      vis.add displayChar(r)
    x = nxt
  let endX = startX + displayWidth(text, tabWidth, startX)
  ((if first >= 0: first else: max(0, startX - viewX)), vis, endX)

# --- grapheme clusters -----------------------------------------------------
#
# Extended grapheme clusters after UAX #29, with two approximations because
# unicodedb has no Grapheme_Cluster_Break or Extended_Pictographic data:
# * Extend = Mn, Me, ZWJ, the variation selectors and the emoji modifiers;
#   SpacingMark = Mc; there is no Prepend class;
# * Extended_Pictographic = the emoji blocks (U+1F000..1FAFF), the misc
#   symbols and dingbats (U+2600..27BF) and a few common ones.
# Enough for drawing emoji sequences, flags, Hangul and combining marks as one
# cell group.

type GcbClass = enum
  gcbOther, gcbCR, gcbLF, gcbControl, gcbExtend, gcbZWJ, gcbRI, gcbSpacingMark,
  gcbL, gcbV, gcbT, gcbLV, gcbLVT

proc gcb(r: Rune): GcbClass =
  let o = int(r)
  if o < 0x7F:
    return (if o == 0x0D: gcbCR elif o == 0x0A: gcbLF
            elif o < 0x20: gcbControl else: gcbOther)
  if o == ZWJ: return gcbZWJ
  if o >= 0x1F1E6 and o <= 0x1F1FF: return gcbRI
  if o >= 0x1F3FB and o <= 0x1F3FF: return gcbExtend     # emoji modifiers
  if (o >= 0xFE00 and o <= 0xFE0F) or (o >= 0xE0100 and o <= 0xE01EF) or
     (o >= 0xE0020 and o <= 0xE007F) or o == 0x200C:     # VS, tags, ZWNJ
    return gcbExtend
  if (o >= 0x1100 and o <= 0x115F) or (o >= 0xA960 and o <= 0xA97C): return gcbL
  if (o >= 0x1160 and o <= 0x11A7) or (o >= 0xD7B0 and o <= 0xD7C6): return gcbV
  if (o >= 0x11A8 and o <= 0x11FF) or (o >= 0xD7CB and o <= 0xD7FB): return gcbT
  if o >= 0xAC00 and o <= 0xD7A3:
    return (if (o - 0xAC00) mod 28 == 0: gcbLV else: gcbLVT)
  case r.unicodeCategory
  of ctgMn, ctgMe: gcbExtend
  of ctgMc: gcbSpacingMark
  of ctgCc, ctgCf, ctgZl, ctgZp: gcbControl
  else: gcbOther

func isPictographic(o: int): bool =
  (o >= 0x1F000 and o <= 0x1FAFF) or (o >= 0x2600 and o <= 0x27BF) or
  (o >= 0x2300 and o <= 0x23FF) or (o >= 0x2B00 and o <= 0x2BFF) or
  o in [0xA9, 0xAE, 0x203C, 0x2049, 0x2122, 0x2139, 0x3030, 0x303D, 0x3297, 0x3299]

type GcbState = object
  prev: GcbClass
  riCount: int          ## regional indicators in a row before this point
  pict: bool            ## the text so far ends with ExtPict Extend*
  zwjPict: bool         ## ... or with ExtPict Extend* ZWJ (GB11 joins next)

proc isBreak(st: var GcbState, r: Rune, cls: GcbClass): bool =
  ## Whether there is a boundary before `r`; updates the state.
  let p = st.prev
  result =
    if p == gcbCR and cls == gcbLF: false                              # GB3
    elif p in {gcbCR, gcbLF, gcbControl}: true                          # GB4
    elif cls in {gcbCR, gcbLF, gcbControl}: true                        # GB5
    elif p == gcbL and cls in {gcbL, gcbV, gcbLV, gcbLVT}: false        # GB6
    elif p in {gcbLV, gcbV} and cls in {gcbV, gcbT}: false              # GB7
    elif p in {gcbLVT, gcbT} and cls == gcbT: false                     # GB8
    elif cls in {gcbExtend, gcbZWJ, gcbSpacingMark}: false              # GB9, GB9a
    elif st.zwjPict and isPictographic(int(r)): false                   # GB11
    elif p == gcbRI and cls == gcbRI: st.riCount mod 2 == 0             # GB12, GB13
    else: true
  # state after r
  st.zwjPict = cls == gcbZWJ and st.pict
  st.pict = isPictographic(int(r)) or (cls == gcbExtend and st.pict)
  st.riCount = (if cls == gcbRI: st.riCount + 1 else: 0)
  st.prev = cls

proc graphemeEnd*(s: openArray[char], i: int): int =
  ## Byte offset just after the grapheme cluster that starts at byte `i`.
  if i >= s.len: return s.len
  var j = i
  var r: Rune
  fastRuneAt(s, j, r, true)
  var st = GcbState(prev: gcbControl)   # a break before the first rune
  discard st.isBreak(r, gcb(r))
  while j < s.len:
    var k = j
    fastRuneAt(s, k, r, true)
    if st.isBreak(r, gcb(r)):
      return j
    j = k
  s.len

proc graphemeStart*(s: openArray[char], i: int): int =
  ## Byte offset of the start of the grapheme cluster containing byte `i`
  ## (`i` = s.len gives the start of the last cluster). Scans forward from
  ## the start of the text, which is fine for one line.
  var a = 0
  while a < s.len:
    let b = graphemeEnd(s, a)
    if b > i or b == s.len: return a
    a = b
  0

iterator graphemes*(s: openArray[char]): (int, int) =
  ## `(first, last+1)` byte ranges of each grapheme cluster.
  var a = 0
  while a < s.len:
    let b = graphemeEnd(s, a)
    yield (a, b)
    a = b

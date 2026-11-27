## Motions: where a key moves the cursor, as pure functions.
##
## A port of `void/edit/motions.py`, which is the spec (the differential test
## tests/test_voidcore_motions.py runs both on random documents). A motion
## takes the text, the cursor and a `MotionContext` and returns a `Target`,
## or `none` when it can't move.
##
## The search motions (`n N * # g* g#`) take the editor's `SearchState`
## from the context (`ctx.search`); without one they don't move.
##
## Text is read through a `LineCache`: lines decoded to code points, a
## bounded number at a time, so a scan over many characters doesn't fetch
## and decode the same line from the rope again for every character.

import std/[options, tables, unicode]
import ./document, ./rope, ./chars, ./search

export options, chars

const
  CacheSlots = 64   ## a multiple of CacheBlock
  CacheBlock = 16

type
  TargetKind* = enum tkExclusive, tkInclusive, tkLinewise

  Target* = object
    pos*: Pos
    kind*: TargetKind
    keepHint*: bool     ## vertical motion: remember the column
    toEnd*: bool        ## `$`: later j/k stay at the end of each line

  MotionContext* = object
    count*: int         ## at least 1
    explicitCount*: bool
    op*: bool           ## an operator is waiting for this motion
    ch*: string         ## the character typed after f / t / F / T
    search*: SearchState  ## for n N * # g* g#; nil: they don't move

  CursorState* = object
    pos*: Pos
    colHint*: int       ## the column vertical motion tries to return to

  LineCache* = object
    ## The last lines read, decoded; direct-mapped by row. Valid only while
    ## the document doesn't change (one motion or text object call).
    doc*: Document
    rows: array[CacheSlots, int]
    lines: array[CacheSlots, RuneLine]
    buf: string           ## reused: the bytes being decoded
    misses: int

  Motion* = proc (c: var LineCache, cur: CursorState, ctx: MotionContext): Option[Target]
    {.nimcall.}

func initContext*(count = 1, explicitCount = false, op = false, ch = "",
                  search: SearchState = nil): MotionContext =
  MotionContext(count: count, explicitCount: explicitCount, op: op, ch: ch, search: search)

func cursorAt*(pos: Pos, colHint = -1): CursorState =
  CursorState(pos: pos, colHint: (if colHint < 0: pos.col else: colHint))

func target*(pos: Pos, kind = tkExclusive, keepHint = false, toEnd = false): Target =
  Target(pos: pos, kind: kind, keepHint: keepHint, toEnd: toEnd)

func `$`*(k: TargetKind): string =
  case k
  of tkExclusive: "exclusive"
  of tkInclusive: "inclusive"
  of tkLinewise: "linewise"

# -- line cache ---------------------------------------------------------------

proc initLineCache*(d: Document): LineCache =
  result.doc = d
  for i in 0 ..< CacheSlots: result.rows[i] = -1

proc decodeInto(dst: var RuneLine, s: openArray[char]) =
  ## Decode UTF-8 into `dst`, reusing its memory.
  dst.setLen(s.len)               # at most one rune per byte
  var i, k = 0
  while i < s.len:
    fastRuneAt(s, i, dst[k], true)
    inc k
  dst.setLen(k)

proc load(c: var LineCache, row: int) =
  ## The first miss loads just `row` (most motions read one line). Later
  ## misses fill the aligned block of `CacheBlock` rows holding `row` with
  ## one slice of the rope: two tree descents per block instead of three per
  ## line, so long scans in either direction stay cheap.
  inc c.misses
  let first = if c.misses == 1: row else: row - row mod CacheBlock
  let last = if c.misses == 1: row else: min(first + CacheBlock - 1, c.doc.bottom)
  let r = c.doc.rope
  let a = r.lineToByte(first)
  let b = if last < c.doc.bottom: r.lineToByte(last + 1) - 1 else: r.len
  c.buf.setLen(0)
  r.addSlice(a, b, c.buf)
  var s = 0
  for rr in first .. last:
    var e = s
    while e < c.buf.len and c.buf[e] != '\n': inc e
    let k = rr mod CacheSlots
    decodeInto(c.lines[k], c.buf.toOpenArray(s, e - 1))
    c.rows[k] = rr
    s = e + 1

proc slot(c: var LineCache, row: int): int {.inline.} =
  result = row mod CacheSlots
  if c.rows[result] != row:
    c.load(row)

proc line*(c: var LineCache, row: int): lent RuneLine =
  ## The decoded line. Read it before the next `line`/`at`/`lineLen` call:
  ## those may replace the slot.
  c.lines[c.slot(row)]

proc lineLen*(c: var LineCache, row: int): int {.inline.} =
  c.lines[c.slot(row)].len

proc at*(c: var LineCache, row, col: int): Rune {.inline.} =
  ## The character at (row, col); the column must be inside the line.
  c.lines[c.slot(row)][col]

proc bottom*(c: LineCache): int {.inline.} = c.doc.bottom
proc lineCount*(c: LineCache): int {.inline.} = c.doc.len

# -- character classes --------------------------------------------------------

type CharClass* = enum ccSpace, ccWord, ccPunct

proc charClass*(r: Rune): CharClass =
  if r.isPySpace: ccSpace
  elif r.isPyWord: ccWord
  else: ccPunct

# -- left / right / up / down -------------------------------------------------

proc left*(c: var LineCache, cur: CursorState, ctx: MotionContext): Option[Target] =
  if cur.pos.col == 0:
    return
  some target((cur.pos.row, max(cur.pos.col - ctx.count, 0)))

proc right*(c: var LineCache, cur: CursorState, ctx: MotionContext): Option[Target] =
  ## l: stops on the last character; after an operator it may reach the line end.
  let n = c.lineLen(cur.pos.row)
  let limit = if ctx.op: n else: n - 1
  if cur.pos.col >= limit:
    return
  some target((cur.pos.row, min(cur.pos.col + ctx.count, limit)))

proc vertical(c: var LineCache, cur: CursorState, row: int): Option[Target] =
  some target((row, min(cur.colHint, c.lineLen(row))), tkLinewise, keepHint = true)

proc down*(c: var LineCache, cur: CursorState, ctx: MotionContext): Option[Target] =
  if cur.pos.row >= c.bottom:
    return
  c.vertical(cur, min(cur.pos.row + ctx.count, c.bottom))

proc up*(c: var LineCache, cur: CursorState, ctx: MotionContext): Option[Target] =
  if cur.pos.row == 0:
    return
  c.vertical(cur, max(cur.pos.row - ctx.count, 0))

proc leftWrap*(c: var LineCache, cur: CursorState, ctx: MotionContext): Option[Target] =
  ## Arrow Left: wraps to the end of the previous line.
  var (row, col) = cur.pos
  for _ in 0 ..< ctx.count:
    if col > 0:
      dec col
    elif row > 0:
      dec row
      col = c.lineLen(row)
  if (row, col) != cur.pos: some target((row, col)) else: none(Target)

proc rightWrap*(c: var LineCache, cur: CursorState, ctx: MotionContext): Option[Target] =
  ## Arrow Right: wraps to the start of the next line.
  var (row, col) = cur.pos
  for _ in 0 ..< ctx.count:
    if col < c.lineLen(row):
      inc col
    elif row < c.bottom:
      inc row
      col = 0
  if (row, col) != cur.pos: some target((row, col)) else: none(Target)

# -- line positions -----------------------------------------------------------

proc lineStart*(c: var LineCache, cur: CursorState, ctx: MotionContext): Option[Target] =
  some target((cur.pos.row, 0))

proc lineFirstNonBlank*(c: var LineCache, cur: CursorState, ctx: MotionContext): Option[Target] =
  some target((cur.pos.row, firstNonBlank(c.line(cur.pos.row))))

proc lineEnd*(c: var LineCache, cur: CursorState, ctx: MotionContext): Option[Target] =
  ## $: last character (inclusive); with an operator, the whole rest of the line.
  let row = min(cur.pos.row + ctx.count - 1, c.bottom)
  let n = c.lineLen(row)
  if ctx.op:
    return some target((row, n), tkExclusive)
  some target((row, max(n - 1, 0)), tkInclusive, toEnd = true)

proc lineEndInsert*(c: var LineCache, cur: CursorState, ctx: MotionContext): Option[Target] =
  ## End key in insert mode: just past the last character.
  some target((cur.pos.row, c.lineLen(cur.pos.row)))

proc gotoLine(c: var LineCache, row: int): Option[Target] =
  let row = max(0, min(row, c.bottom))
  some target((row, firstNonBlank(c.line(row))), tkLinewise)

proc gotoLastLine*(c: var LineCache, cur: CursorState, ctx: MotionContext): Option[Target] =
  c.gotoLine(if ctx.explicitCount: ctx.count - 1 else: c.bottom)

proc gotoFirstLine*(c: var LineCache, cur: CursorState, ctx: MotionContext): Option[Target] =
  c.gotoLine(if ctx.explicitCount: ctx.count - 1 else: 0)

# -- words --------------------------------------------------------------------

proc nextWordStart(c: var LineCache, row, col: int): Option[Pos] =
  ## Start of the next word after (row, col), or none at the end of the buffer.
  var (row, col) = (row, col)
  var n = c.lineLen(row)
  if col < n:
    let cls = charClass(c.at(row, col))
    if cls != ccSpace:
      while col < n and charClass(c.at(row, col)) == cls:
        inc col
  while true:
    while col < n and c.at(row, col).isPySpace:
      inc col
    if col < n:
      return some (row, col)
    if row >= c.bottom:
      return
    inc row
    col = 0
    n = c.lineLen(row)
    if n == 0:
      return some (row, 0)        # an empty line counts as a word

proc wordForward*(c: var LineCache, cur: CursorState, ctx: MotionContext): Option[Target] =
  var (row, col) = cur.pos
  let startRow = row
  for _ in 0 ..< ctx.count:
    let nxt = c.nextWordStart(row, col)
    if nxt.isNone:
      let n = c.lineLen(c.bottom)
      row = c.bottom
      col = if ctx.op: n else: max(n - 1, 0)
      break
    (row, col) = nxt.get
  if ctx.op and row > startRow:
    # Vim: dw/cw on the last word of a line stop at the end of that line
    if col <= firstNonBlank(c.line(row)) and row - 1 >= startRow:
      let prevLen = if row > 0: c.lineLen(row - 1) else: 0
      dec row
      col = prevLen
  if (row, col) == cur.pos:
    return
  some target((row, col))

proc prevPos(c: var LineCache, row, col: int): Option[Pos] =
  ## Previous position, counting each line end as a (whitespace) character.
  if col > 0:
    return some (row, col - 1)
  if row == 0:
    return
  some (row - 1, c.lineLen(row - 1))

proc nextPos(c: var LineCache, row, col: int): Option[Pos] =
  ## Next position, counting each line end as a (whitespace) character.
  if col < c.lineLen(row):
    return some (row, col + 1)
  if row >= c.bottom:
    return
  some (row + 1, 0)

proc spaceAt(c: var LineCache, p: Pos): bool =
  ## `_char_at(...).isspace()`: the line end counts as "\n".
  p.col >= c.lineLen(p.row) or c.at(p.row, p.col).isPySpace

proc prevWordStart(c: var LineCache, row, col: int): Pos =
  var p = c.prevPos(row, col)
  while p.isSome:
    let (r, cc) = p.get
    if c.lineLen(r) == 0:
      return (r, 0)                       # empty line is a word
    if not c.spaceAt((r, cc)):
      break
    p = c.prevPos(r, cc)
  if p.isNone:
    return (0, 0)
  var (r, cc) = p.get
  let cls = charClass(c.at(r, cc))
  while cc > 0 and charClass(c.at(r, cc - 1)) == cls:
    dec cc
  (r, cc)

proc wordBackward*(c: var LineCache, cur: CursorState, ctx: MotionContext): Option[Target] =
  var p = cur.pos
  for _ in 0 ..< ctx.count:
    p = c.prevWordStart(p.row, p.col)
  if p == cur.pos:
    return
  some target(p)

proc nextWordEnd(c: var LineCache, row, col: int): Option[Pos] =
  var p = c.nextPos(row, col)
  while p.isSome and c.spaceAt(p.get):
    p = c.nextPos(p.get.row, p.get.col)
  if p.isNone:
    return
  var (r, cc) = p.get
  let n = c.lineLen(r)
  let cls = charClass(c.at(r, cc))
  while cc + 1 < n and charClass(c.at(r, cc + 1)) == cls:
    inc cc
  some (r, cc)

proc wordEnd*(c: var LineCache, cur: CursorState, ctx: MotionContext): Option[Target] =
  ## e: end of the current or next word (inclusive).
  var p = cur.pos
  for _ in 0 ..< ctx.count:
    let nxt = c.nextWordEnd(p.row, p.col)
    if nxt.isNone:
      break
    p = nxt.get
  if p == cur.pos:
    return
  some target(p, tkInclusive)

proc changeWord*(c: var LineCache, cur: CursorState, ctx: MotionContext): Option[Target] =
  ## cw: on a word it means ce (the space after the word is kept), as in Vim.
  let n = c.lineLen(cur.pos.row)
  if cur.pos.col < n and not c.at(cur.pos.row, cur.pos.col).isPySpace:
    var (row, col) = cur.pos
    # From inside a word, the first step ends this word, not the next one
    let cls = charClass(c.at(row, col))
    while col + 1 < n and charClass(c.at(row, col + 1)) == cls:
      inc col
    for _ in 0 ..< ctx.count - 1:
      let nxt = c.nextWordEnd(row, col)
      if nxt.isNone:
        break
      (row, col) = nxt.get
    return some target((row, col), tkInclusive)
  c.wordForward(cur, ctx)

# -- f / t / F / T (character on the current line) ----------------------------

func pyFind(s, sub: openArray[Rune], start: int): int =
  ## Python's `s.find(sub, start)` for start >= 0.
  if start > s.len: return -1
  for i in start .. s.len - sub.len:
    var ok = true
    for k in 0 ..< sub.len:
      if s[i + k] != sub[k]:
        ok = false
        break
    if ok: return i
  -1

func pyRfind(s, sub: openArray[Rune], stop: int): int =
  ## Python's `s.rfind(sub, 0, stop)` for stop >= 0.
  let stop = min(stop, s.len)
  for i in countdown(stop - sub.len, 0):
    var ok = true
    for k in 0 ..< sub.len:
      if s[i + k] != sub[k]:
        ok = false
        break
    if ok: return i
  -1

proc findInLine(line: RuneLine, col: int, ch: string, count: int, forward: bool): int =
  ## Column of the count-th `ch` after (or before) `col`, or -1.
  let sub = ch.toRunes
  var col = col
  for _ in 0 ..< count:
    if forward:
      col = pyFind(line, sub, col + 1)
    else:   # a repeated T at column 0 starts at -1
      col = if col > 0: pyRfind(line, sub, col) else: -1
    if col == -1:
      return -1
  col

proc findCharForward*(c: var LineCache, cur: CursorState, ctx: MotionContext): Option[Target] =
  ## f{char}: onto the count-th {char} to the right (inclusive).
  let col = findInLine(c.line(cur.pos.row), cur.pos.col, ctx.ch, ctx.count, true)
  if col >= 0: some target((cur.pos.row, col), tkInclusive) else: none(Target)

proc findCharBackward*(c: var LineCache, cur: CursorState, ctx: MotionContext): Option[Target] =
  ## F{char}: onto the count-th {char} to the left (exclusive).
  let col = findInLine(c.line(cur.pos.row), cur.pos.col, ctx.ch, ctx.count, false)
  if col >= 0: some target((cur.pos.row, col)) else: none(Target)

proc tillForward(c: var LineCache, cur: CursorState, ctx: MotionContext,
                 skipAdjacent: bool): Option[Target] =
  let start = if skipAdjacent: cur.pos.col + 1 else: cur.pos.col
  let col = findInLine(c.line(cur.pos.row), start, ctx.ch, ctx.count, true)
  if col >= 0: some target((cur.pos.row, col - 1), tkInclusive) else: none(Target)

proc tillBackward(c: var LineCache, cur: CursorState, ctx: MotionContext,
                  skipAdjacent: bool): Option[Target] =
  let start = if skipAdjacent: cur.pos.col - 1 else: cur.pos.col
  let col = findInLine(c.line(cur.pos.row), start, ctx.ch, ctx.count, false)
  if col >= 0: some target((cur.pos.row, col + 1)) else: none(Target)

proc tillCharForward*(c: var LineCache, cur: CursorState, ctx: MotionContext): Option[Target] =
  ## t{char}: just before the count-th {char} to the right (inclusive).
  c.tillForward(cur, ctx, false)

proc tillCharBackward*(c: var LineCache, cur: CursorState, ctx: MotionContext): Option[Target] =
  ## T{char}: just after the count-th {char} to the left (exclusive).
  c.tillBackward(cur, ctx, false)

const
  FindMotions* = ["find_char_forward", "find_char_backward",
                  "till_char_forward", "till_char_backward"]

func findReverse*(name: string): string =
  ## The motion `,` runs after `name`.
  case name
  of "find_char_forward": "find_char_backward"
  of "find_char_backward": "find_char_forward"
  of "till_char_forward": "till_char_backward"
  of "till_char_backward": "till_char_forward"
  else: ""

# -- % (matching bracket) -----------------------------------------------------

func closerOf(r: Rune): Rune =
  case int(r)
  of ord('('): Rune(ord(')'))
  of ord('['): Rune(ord(']'))
  of ord('{'): Rune(ord('}'))
  else: Rune(0)

func openerOf(r: Rune): Rune =
  case int(r)
  of ord(')'): Rune(ord('('))
  of ord(']'): Rune(ord('['))
  of ord('}'): Rune(ord('{'))
  else: Rune(0)

proc matchPair*(c: var LineCache, cur: CursorState, ctx: MotionContext): Option[Target] =
  ## %: to the bracket matching the one under (or after) the cursor; N% = N percent.
  if ctx.explicitCount:
    if ctx.count > 100:
      return
    let row = max(0, min((ctx.count * c.lineCount + 99) div 100 - 1, c.bottom))
    return some target((row, firstNonBlank(c.line(row))), tkLinewise)
  var (row, col) = cur.pos
  let n = c.lineLen(row)
  while col < n and closerOf(c.at(row, col)) == Rune(0) and
        openerOf(c.at(row, col)) == Rune(0):
    inc col
  if col >= n:
    return
  let ch = c.at(row, col)
  let (opener, closer, step) =
    if closerOf(ch) != Rune(0): (ch, closerOf(ch), 1)
    else: (ch, openerOf(ch), -1)
  var depth = 0
  var (r, cc) = (row, col)
  while true:
    let len = c.lineLen(r)
    while cc >= 0 and cc < len:
      let x = c.at(r, cc)
      if x == opener:
        inc depth
      elif x == closer:
        dec depth
        if depth == 0:
          return some target((r, cc), tkInclusive)
      cc += step
    r += step
    if r < 0 or r > c.bottom:
      return
    cc = if step > 0: 0 else: c.lineLen(r) - 1

# -- the word under the cursor (for * and #) ----------------------------------

proc keywordClass(r: Rune): int =
  ## Vim's character classes for * : 0 blank, 1 punctuation, 2 keyword.
  if r.isBlank: 0
  elif r.isPyWord: 2
  else: 1

proc wordUnderCursor*(line: openArray[Rune], col: int): Option[(int, int)] =
  ## (start, end) of the keyword under or after `col`; else of the non-blank
  ## text there (Vim's find_ident_under_cursor for * and #).
  for wantKeyword in [true, false]:
    var c = col
    while c < line.len:
      let cls = keywordClass(line[c])
      if cls == 2 or (cls != 0 and not wantKeyword):
        break
      inc c
    if c >= line.len:
      continue
    let cls = keywordClass(line[c])
    while c > 0 and keywordClass(line[c - 1]) == cls:
      dec c
    var stop = c
    if wantKeyword:
      while stop < line.len and keywordClass(line[stop]) == 2: inc stop
    else:
      while stop < line.len and keywordClass(line[stop]) != 0: inc stop
    return some (c, stop)

# -- search -------------------------------------------------------------------

proc searchStep(s: SearchState, pos: Pos, count: int, forward: bool): Option[Target] =
  var p = some(pos)
  for _ in 0 ..< count:
    p = if forward: s.nextFrom(p.get) else: s.prevFrom(p.get)
  if p.isSome: some(target(p.get)) else: none(Target)

proc searchNext(c: var LineCache, cur: CursorState, ctx: MotionContext): Option[Target] =
  ## n: the next match in the search's direction (backward after # / ?).
  let s = ctx.search
  if s != nil: s.ensure(c.doc)          # the text may have changed since the search
  if s == nil or s.matches.len == 0: return
  searchStep(s, cur.pos, ctx.count, s.direction > 0)

proc searchPrev(c: var LineCache, cur: CursorState, ctx: MotionContext): Option[Target] =
  ## N: the next match against the search's direction.
  let s = ctx.search
  if s != nil: s.ensure(c.doc)
  if s == nil or s.matches.len == 0: return
  searchStep(s, cur.pos, ctx.count, s.direction < 0)

proc star(c: var LineCache, cur: CursorState, ctx: MotionContext, forward,
          wholeWord: bool): Option[Target] =
  ## * # g* g#: search for the word under the cursor (count-th match, wraps).
  let s = ctx.search
  let line = c.line(cur.pos.row)
  let found = wordUnderCursor(line, cur.pos.col)
  if s == nil or found.isNone: return
  let (start, stop) = found.get
  let word = $line[start ..< stop]
  let bounds = (wholeWord and keywordClass(line[start]) == 2,
                wholeWord and keywordClass(line[stop - 1]) == 2)
  # Vim: \<word\> (\< only next to keyword chars), ignorecase but never smartcase
  s.findAll(c.doc, literalPattern(word, bounds), smart = false)
  s.direction = if forward: 1 else: -1
  searchStep(s, (cur.pos.row, start), ctx.count, forward)

proc searchWordForward(c: var LineCache, cur: CursorState, ctx: MotionContext): Option[Target] =
  c.star(cur, ctx, true, true)
proc searchWordBackward(c: var LineCache, cur: CursorState, ctx: MotionContext): Option[Target] =
  c.star(cur, ctx, false, true)
proc searchTextForward(c: var LineCache, cur: CursorState, ctx: MotionContext): Option[Target] =
  c.star(cur, ctx, true, false)
proc searchTextBackward(c: var LineCache, cur: CursorState, ctx: MotionContext): Option[Target] =
  c.star(cur, ctx, false, false)

# -- table --------------------------------------------------------------------

let motionTable* = {
  "left": Motion(left),
  "right": right,
  "down": down,
  "up": up,
  "left_wrap": leftWrap,
  "right_wrap": rightWrap,
  "line_start": lineStart,
  "line_first_non_blank": lineFirstNonBlank,
  "line_end": lineEnd,
  "line_end_insert": lineEndInsert,
  "goto_last_line": gotoLastLine,
  "goto_first_line": gotoFirstLine,
  "word_forward": wordForward,
  "word_backward": wordBackward,
  "word_end": wordEnd,
  "change_word": changeWord,
  "find_char_forward": findCharForward,
  "find_char_backward": findCharBackward,
  "till_char_forward": tillCharForward,
  "till_char_backward": tillCharBackward,
  "match_pair": matchPair,
  "search_next": searchNext,
  "search_prev": searchPrev,
  "search_word_forward": searchWordForward,
  "search_word_backward": searchWordBackward,
  "search_text_forward": searchTextForward,
  "search_text_backward": searchTextBackward,
}.toTable
  ## By the names the Python MOTIONS table and the keymap use.

proc repeatFind*(name: string, c: var LineCache, cur: CursorState,
                 ctx: MotionContext): Option[Target] =
  ## ; and , : repeat an f/t/F/T. A repeated t/T skips the adjacent match (Vim).
  case name
  of "till_char_forward": c.tillForward(cur, ctx, true)
  of "till_char_backward": c.tillBackward(cur, ctx, true)
  else: motionTable[name](c, cur, ctx)

proc motionNamed*(name: string): Motion =
  ## The motion called `name` in the Python MOTIONS table; nil if unknown.
  motionTable.getOrDefault(name, nil)

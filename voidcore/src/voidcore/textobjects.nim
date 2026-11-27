## Text objects (`iw`, `a"`, `i(`, `ip`, `it`...): the area an operator or a
## visual selection covers around the cursor.
##
## A port of `void/edit/textobjects.py`, which is the spec (and which follows
## Vim's textobject.c step by step, with the same cursor primitives `inc`,
## `dec`, `incl`, `decl`). tests/test_voidcore_motions.py runs both on random
## documents.
##
## A `TextObj` is shaped like a motion result: `start`, `stop` and a kind.
## `visEnd` is where the cursor goes in visual mode (see `visualEnd`).
## `sel` is the current visual selection `(anchor, cursor)` when it covers
## more than one character; a few objects then extend it.
##
## The tag object (`it`/`at`) uses two regexes in Python; here they are
## matched by hand with the same backtracking order (Python `re` `\s` is
## `isPySpace`, `\b` uses `isPyWord`). Python's `re.IGNORECASE` on the tag
## name is approximated by comparing `toLower` of both characters; Python
## also folds a few special pairs (e.g. U+017F long s with "s").

import std/[algorithm, options, tables, unicode]
import ./document, ./motions

export motions

type
  TextObj* = object
    start*, stop*: Pos
    kind*: TargetKind
    visEnd*: Option[Pos]  ## visual mode cursor; none = derived from stop/kind
    adjust*: bool         ## apply Vim's exclusive-linewise rule (not for tags)

  Selection* = (Pos, Pos)   ## (anchor, cursor)

  TextObject* = proc (c: var LineCache, pos: Pos, count: int, inner: bool,
                      sel: Option[Selection]): Option[TextObj] {.closure.}

func textObj(start, stop: Pos, kind = tkInclusive, visEnd = none(Pos),
             adjust = true): TextObj =
  TextObj(start: start, stop: stop, kind: kind, visEnd: visEnd, adjust: adjust)

# -- Vim's cursor primitives --------------------------------------------------
# A position may sit on the line's NUL (col == line length): `Nul` is that
# character (Python's "").

const Nul = Rune(-1)

type P = object
  c: ptr LineCache
  row, col: int

proc mkP(c: var LineCache, pos: Pos): P {.inline.} =
  P(c: addr c, row: pos.row, col: pos.col)

func pos(p: P): Pos {.inline.} = (p.row, p.col)

proc len(p: P): int {.inline.} = p.c[].lineLen(p.row)

proc ch(p: P): Rune =
  if p.col < p.len: p.c[].at(p.row, p.col) else: Nul

proc inc(p: var P): int {.discardable.} =
  ## One char on: 0 same line, 2 onto the NUL, 1 next line, -1 at the end.
  let n = p.len
  if p.col < n:
    inc p.col
    return (if p.col < n: 0 else: 2)
  if p.row < p.c[].bottom:
    inc p.row
    p.col = 0
    return 1
  -1

proc dec(p: var P): int {.discardable.} =
  ## One char back: 0 same line, 1 onto the previous line's NUL, -1 at the start.
  if p.col > 0:
    dec p.col
    return 0
  if p.row > 0:
    dec p.row
    p.col = p.len
    return 1
  -1

proc incl(p: var P): int {.discardable.} =
  ## inc, skipping the NUL.
  result = p.inc()
  if result >= 1 and p.col != 0:
    result = p.inc()

proc decl(p: var P): int {.discardable.} =
  ## dec, skipping the NUL.
  result = p.dec()
  if result == 1 and p.col != 0:
    result = p.dec()

func white(r: Rune): bool {.inline.} = r == Rune(0x20) or r == Rune(0x09)

proc indentLen(line: openArray[Rune]): int =
  ## len(line) - len(line.lstrip(" \t"))
  while result < line.len and line[result].white: inc result

proc inindent(p: P, extra: int): bool =
  ## The position is inside the line's indent (Vim's inindent()).
  indentLen(p.c[].line(p.row)) >= p.col + extra

proc linewhite(c: var LineCache, row: int): bool =
  indentLen(c.line(row)) == c.lineLen(row)

proc visualEnd*(o: TextObj, c: var LineCache): Pos =
  ## Where the cursor goes in visual mode (inclusive; a column equal to the
  ## line length means "including the line break").
  if o.visEnd.isSome:
    return o.visEnd.get
  if o.kind != tkExclusive:
    return o.stop
  var p = c.mkP(o.stop)
  p.dec()
  p.pos

# -- paragraph / section starts ----------------------------------------------

const
  ParaMacros = "IPLPPPQPP TPHPLIPpLpItpplpipbp"
  SectMacros = "SHNHH HUnhsh"

func inmacro(opt: string, s0, s1: int): bool =
  ## s0/s1: the two characters after the ".", -1 for none (Python's "").
  const Sp = ord(' ')
  var i = 0
  while i < opt.len:
    let m0 = ord(opt[i])
    let m1 = if i + 1 < opt.len: ord(opt[i + 1]) else: -1
    if (m0 == s0 or (m0 == Sp and s0 in [-1, Sp])) and
       (m1 == s1 or (m1 in [-1, Sp] and (s0 == -1 or s1 in [-1, Sp]))):
      return true
    i += 2
  false

proc startPs(c: var LineCache, row: int, para = -1, both = false): bool =
  ## The line starts a paragraph or section (empty line, form feed, nroff
  ## macro). `para` is a character code, -1 for Python's "" (empty line).
  let s = c.line(row)
  let first = if s.len > 0: int(s[0]) else: -1
  if first == para or first == 0x0C or (both and first == ord('}')):
    return true
  if first != ord('.'):
    return false
  let s0 = if s.len > 1: int(s[1]) else: -1
  let s1 = if s.len > 2: int(s[2]) else: -1
  inmacro(SectMacros, s0, s1) or (para == -1 and inmacro(ParaMacros, s0, s1))

# -- words --------------------------------------------------------------------

proc cls(p: P, big: bool): int =
  let c = p.ch
  if c == Nul or c.white: return 0
  if big: return 1
  if c.isPyWord: 2 else: 1

proc backInLine(p: var P, big: bool) =
  let sclass = p.cls(big)
  while p.col > 0:
    dec p.col
    if p.cls(big) != sclass:
      inc p.col
      break

proc fwdWord(p: var P, big, eol: bool): bool =
  ## One word forward (Vim's fwd_word with count 1); false when it fails.
  let sclass = p.cls(big)
  let lastLine = p.row == p.c[].bottom
  var i = p.inc()
  if i == -1 or (i >= 1 and lastLine):
    return false
  if i >= 1 and eol:
    return true
  if sclass != 0:
    while p.cls(big) == sclass:
      i = p.inc()
      if i == -1 or (i >= 1 and eol):
        return true
  while p.cls(big) == 0:
    if p.col == 0 and p.len == 0:
      break
    i = p.inc()
    if i == -1 or (i >= 1 and eol):
      return true
  true

proc skipChars(p: var P, cclass: int, big: bool): bool =
  while p.cls(big) == cclass:
    if p.inc() == -1:
      return true
  false

proc endWord(p: var P, big, stop, empty: bool): bool =
  ## To the end of the word (Vim's end_word with count 1); false when it fails.
  let sclass = p.cls(big)
  if p.inc() == -1:
    return false
  if p.cls(big) == sclass and sclass != 0:
    if p.skipChars(sclass, big):
      return false
  elif not stop or sclass == 0:
    while p.cls(big) == 0:
      if p.col == 0 and p.len == 0 and empty:
        return true
      if p.inc() == -1:
        return false
    if p.skipChars(p.cls(big), big):
      return false
  p.dec()
  true

proc word(c: var LineCache, pos: Pos, count: int, inner, big: bool,
          sel: Option[Selection]): Option[TextObj] =
  let around = not inner
  var count = count
  var p = c.mkP(pos)
  var inclusive = true
  var includeWhite = false
  var start: Pos
  if sel.isSome and sel.get[1] >= sel.get[0]:
    start = sel.get[0]                # extend a selection forward from its end
  else:
    p.backInLine(big)
    start = p.pos
    if (p.cls(big) == 0) == around:
      if not p.endWord(big, true, true):
        return
    else:
      discard p.fwdWord(big, true)
      if p.col == 0:
        p.decl()
      else:
        dec p.col
      if around:
        includeWhite = true
    dec count
  while count > 0:
    inclusive = true
    if p.incl() == -1:
      return
    if around != (p.cls(big) == 0):
      if not p.fwdWord(big, true) and count > 1:
        return
      if p.col == 0:
        inclusive = false
      else:
        dec p.col
    elif not p.endWord(big, true, true):
      return
    dec count
  if includeWhite and (p.cls(big) != 0 or (p.col == 0 and not inclusive)):
    # No white space after the word: take the white space before it instead
    # ("daw" on the last word of a sentence), but never the indent
    var q = c.mkP(start)
    if q.col > 0:
      dec q.col
      q.backInLine(big)
      if q.cls(big) == 0 and q.col > 0:
        start = q.pos
  some textObj(start, p.pos, (if inclusive: tkInclusive else: tkExclusive), some p.pos)

proc innerWord*(c: var LineCache, pos: Pos, count: int, inner: bool,
                sel = none(Selection)): Option[TextObj] =
  c.word(pos, count, inner, false, sel)

proc bigWord*(c: var LineCache, pos: Pos, count: int, inner: bool,
              sel = none(Selection)): Option[TextObj] =
  c.word(pos, count, inner, true, sel)

# -- sentences ----------------------------------------------------------------

func isSentEnd(r: Rune): bool {.inline.} =
  r == Rune(ord('.')) or r == Rune(ord('!')) or r == Rune(ord('?'))

func isSentClose(r: Rune): bool {.inline.} =
  r == Rune(ord(')')) or r == Rune(ord(']')) or r == Rune(ord('"')) or r == Rune(ord('\''))

proc step(p: var P, forward: bool): int {.inline, discardable.} =
  if forward: p.incl() else: p.decl()

proc findsent(c: var LineCache, p: var P, forward: bool, count = 1): bool {.discardable.} =
  ## Vim's ( and ) motions: to the start of the next / current sentence.
  var pos = p
  var count = count
  var noskip = false
  while count > 0:
    dec count
    var found = false
    if pos.ch == Nul:
      while true:
        if pos.step(forward) == -1 or pos.ch != Nul:
          break
      if forward:
        found = true
    elif forward and pos.col == 0 and c.startPs(pos.row):
      if pos.row == c.bottom:
        return false
      inc pos.row
      found = true
    elif not forward:
      pos.decl()

    if not found:
      # back over white space and punctuation to the sentence's text
      var foundDot = false
      while true:
        let ch = pos.ch
        if not (ch.white or (ch != Nul and (ch.isSentEnd or ch.isSentClose))):
          break
        var tpos = pos
        if tpos.decl() == -1 or (c.lineLen(tpos.row) == 0 and forward):
          break
        if foundDot:
          break
        if ch.isSentEnd:
          foundDot = true
        let tc = tpos.ch
        if ch.isSentClose and not (tc != Nul and (tc.isSentEnd or tc.isSentClose)):
          break
        pos.decl()

      let startrow = pos.row
      while true:            # find the end of the sentence
        let ch = pos.ch
        if ch == Nul or (pos.col == 0 and c.startPs(pos.row)):
          if not forward and pos.row != startrow:
            inc pos.row
            pos.col = 0
          break
        if ch.isSentEnd:
          var tpos = pos
          var r: int
          while true:
            r = tpos.inc()
            if r == -1:
              break
            let tc = tpos.ch
            if not (tc != Nul and tc.isSentClose):
              break
          let tc = tpos.ch
          if r == -1 or tc == Nul or tc.white:
            pos = tpos
            if pos.ch == Nul:
              pos.inc()
            break
        if pos.step(forward) == -1:
          if count != 0:
            return false
          noskip = true
          break
    while not noskip and pos.ch.white:
      if pos.incl() == -1:
        break
  p = pos
  true

proc findFirstBlank(p: var P) =
  while p.decl() != -1:
    if not p.ch.white:
      p.incl()
      break

proc findsentForward(c: var LineCache, p: var P, count: int, atStartSent: bool) =
  var count = count
  var atStartSent = atStartSent
  while count != 0:
    dec count
    c.findsent(p, true)
    if atStartSent:
      p.findFirstBlank()
    if count == 0 or atStartSent:
      p.decl()
    atStartSent = not atStartSent

proc sentence*(c: var LineCache, pos: Pos, count: int, inner: bool,
               sel = none(Selection)): Option[TextObj] =
  let around = not inner
  var start = c.mkP(pos)
  var p = c.mkP(pos)
  c.findsent(p, true)
  var q = c.mkP(pos)
  while q.ch.white:
    if q.incl() == -1:
      break
  var startBlank: bool
  if q.pos == p.pos:
    startBlank = true
    start.findFirstBlank()          # back to the first blank
  else:
    startBlank = false
    c.findsent(p, false)
    start = p
  let ncount = if around: count * 2 else: count - (if startBlank: 1 else: 0)
  if ncount > 0:
    c.findsentForward(p, ncount, true)
  else:
    p.decl()
  if around:
    # Blanks before the sentence included: leave out the ones after it.
    # No blanks after it: take the ones before it.
    if startBlank:
      p.findFirstBlank()
      if p.ch.white:
        p.decl()
    elif not p.ch.white:
      start.findFirstBlank()
  let visEnd = p.pos
  let kind = if p.incl() == -1: tkInclusive else: tkExclusive   # take the line break after it
  some textObj(start.pos, p.pos, kind, some visEnd)

# -- paragraphs ---------------------------------------------------------------

proc extendParagraph(c: var LineCache, sel: Selection, count: int,
                     around: bool): Option[TextObj] =
  ## vipip: grow a multi-line visual selection by `count` paragraphs.
  let (anchor, cur) = sel
  var row = cur.row
  let last = c.bottom
  let step = if row < anchor.row: -1 else: 1
  let edge = if step < 0: 0 else: last
  for _ in 0 ..< count:
    if row == edge:
      break                       # Vim beeps but keeps the selection
    var prevWhite = -1            # -1: None
    for _ in 0 ..< 2:
      row += step
      let white = c.linewhite(row)
      if prevWhite == ord(white):
        row -= step
        break
      while row != edge:
        if white != c.linewhite(row + step) or
           (not white and c.startPs(row + (if step > 0: 1 else: 0))):
          break
        row += step
      if not around or row == edge:
        break
      prevWhite = ord(white)
  some textObj(anchor, (row, 0), tkLinewise)

proc paragraph*(c: var LineCache, pos: Pos, count: int, inner: bool,
                sel = none(Selection)): Option[TextObj] =
  let around = not inner
  if sel.isSome and sel.get[0].row != sel.get[1].row:
    return c.extendParagraph(sel.get, count, around)
  var start = pos.row
  let last = c.bottom
  let whiteInFront = c.linewhite(start)
  while start > 0:
    if whiteInFront:
      if not c.linewhite(start - 1):
        break
    elif c.linewhite(start - 1) or c.startPs(start):
      break
    dec start
  var stop = start
  while stop <= last and c.linewhite(stop):
    inc stop
  dec stop
  var i = count
  if not around and whiteInFront:
    dec i
  while i > 0:
    dec i
    if stop == last:
      return
    var doWhite = false
    if not around:
      doWhite = c.linewhite(stop + 1)
    if around or not doWhite:
      inc stop
      while stop < last and not c.linewhite(stop + 1) and not c.startPs(stop + 1):
        inc stop
    if i == 0 and whiteInFront and around:
      break
    if around or doWhite:
      while stop < last and c.linewhite(stop + 1):
        inc stop
  if not whiteInFront and not c.linewhite(stop) and around:
    while start > 0 and c.linewhite(start - 1):
      dec start
  some textObj((start, 0), (stop, 0), tkLinewise)

# -- quotes -------------------------------------------------------------------

const Backslash = Rune(ord('\\'))

func findNextQuote(line: openArray[Rune], col: int, quote: Rune, escape: bool): int =
  var col = col
  while true:
    if col >= line.len:
      return -1
    let c = line[col]
    if escape and c == Backslash:
      inc col
      if col >= line.len:
        return -1
    elif c == quote:
      return col
    inc col

func findPrevQuote(line: openArray[Rune], col: int, quote: Rune, escape: bool): int =
  var col = col
  while col > 0:
    dec col
    var n = 0
    if escape:
      while col - n > 0 and line[col - n - 1] == Backslash:
        inc n
    if (n and 1) != 0:
      col -= n        # an odd number of escapes: this one is escaped
    elif line[col] == quote:
      break
  col

proc quoteObj(c: var LineCache, quote: Rune, pos: Pos, count: int,
              inner: bool): Option[TextObj] =
  let around = not inner
  let (row, firstCol) = pos
  let line = c.line(row)
  var colStart, colEnd: int
  if firstCol < line.len and line[firstCol] == quote:
    # On a quote: opening or closing? Pair them up from the line start.
    colStart = 0
    while true:
      colStart = findNextQuote(line, colStart, quote, false)
      if colStart < 0 or colStart > firstCol:
        return
      colEnd = findNextQuote(line, colStart + 1, quote, true)
      if colEnd < 0:
        return
      if colStart <= firstCol and firstCol <= colEnd:
        break
      colStart = colEnd + 1
  else:
    colStart = findPrevQuote(line, firstCol, quote, true)
    if colStart >= line.len or line[colStart] != quote:
      colStart = findNextQuote(line, colStart, quote, false)
      if colStart < 0:
        return
    colEnd = findNextQuote(line, colStart + 1, quote, true)
    if colEnd < 0:
      return
  if around:
    if colEnd + 1 < line.len and line[colEnd + 1].white:
      while colEnd + 1 < line.len and line[colEnd + 1].white:
        inc colEnd
    else:
      while colStart > 0 and line[colStart - 1].white:
        dec colStart
  if not around and count < 2:
    inc colStart
  if around or count > 1:
    inc colEnd
  some textObj((row, colStart), (row, colEnd), tkExclusive)

proc quote*(q: char): TextObject =
  let r = Rune(ord(q))
  result = proc (c: var LineCache, pos: Pos, count: int, inner: bool,
                 sel: Option[Selection]): Option[TextObj] =
    c.quoteObj(r, pos, count, inner)

# -- blocks -------------------------------------------------------------------

func escaped(line: openArray[Rune], col: int): bool =
  var n = 0
  while col - n > 0 and line[col - n - 1] == Backslash:
    inc n
  (n and 1) != 0

proc findmatch(c: var LineCache, pos: Pos, find, other: Rune, forward: bool): Option[Pos] =
  ## The first `find` not paired by an `other` scanning from (not at) `pos`
  ## (Vim's findmatch(), with 'cpo' "%": quotes are not special).
  var (r, cc) = pos
  var depth = 0
  while true:
    cc += (if forward: 1 else: -1)
    while not (cc >= 0 and cc < c.lineLen(r)):
      r += (if forward: 1 else: -1)
      if r < 0 or r > c.bottom:
        return
      cc = if forward: 0 else: c.lineLen(r) - 1
    let ch = c.at(r, cc)
    if ch == find or ch == other:
      if escaped(c.line(r), cc):
        continue
      if ch == other:
        inc depth
      elif depth == 0:
        return some (r, cc)
      else:
        dec depth

proc blockObj(c: var LineCache, what, other: Rune, pos: Pos, count: int, inner: bool,
              sel: Option[Selection]): Option[TextObj] =
  let around = not inner
  var p = c.mkP(pos)
  var oldStart, oldEnd = pos
  if sel.isNone:
    if what == Rune(ord('{')):
      while p.inindent(1):
        if p.inc() != 0:
          break
    if p.ch == what:
      inc p.col
  elif sel.get[0] < sel.get[1]:
    (oldStart, oldEnd) = sel.get
    p = c.mkP(sel.get[0])           # search from the low end
  else:
    (oldEnd, oldStart) = sel.get

  var start = none(Pos)
  let forward = c.findmatch(p.pos, what, other, false).isNone
  # Not inside a block: use the next one (Vim 9.1+)
  for _ in 0 ..< count:
    let found = c.findmatch(p.pos, what, other, forward)
    if found.isNone:
      return
    p = c.mkP(found.get)
    start = found
  if start.isNone:
    return
  var stop = c.findmatch(start.get, other, what, true)
  if stop.isNone:
    return
  var s = c.mkP(start.get)
  var cur = c.mkP(stop.get)
  var sol = false
  while not around:
    s.incl()
    sol = cur.col == 0
    cur.decl()
    while cur.inindent(1):
      sol = true
      if cur.decl() != 0:
        break
    # Visual mode: an area no bigger than before grows to the next block
    if sel.isSome and not (s.pos < oldStart) and not (oldEnd < cur.pos) and
       s.pos != cur.pos:
      var q = c.mkP(oldStart)
      q.decl()
      let found = c.findmatch(q.pos, what, other, false)
      if found.isNone:
        return
      stop = c.findmatch(found.get, other, what, true)
      if stop.isNone:
        return
      s = c.mkP(found.get)
      cur = c.mkP(stop.get)
      continue
    break
  var vis = cur
  if sol and vis.ch != Nul:
    vis.inc()                       # around the line break
  if sol:
    cur.incl()
    return some textObj(s.pos, cur.pos, tkExclusive, some vis.pos)
  if s.pos <= cur.pos:
    return some textObj(s.pos, cur.pos, tkInclusive, some vis.pos)
  some textObj(s.pos, s.pos, tkExclusive, some vis.pos)    # empty: () or {}

proc blockOf*(what, other: char): TextObject =
  let (w, o) = (Rune(ord(what)), Rune(ord(other)))
  result = proc (c: var LineCache, pos: Pos, count: int, inner: bool,
                 sel: Option[Selection]): Option[TextObj] =
    c.blockObj(w, o, pos, count, inner, sel)

# -- tags ---------------------------------------------------------------------
# The Python code runs regexes over the whole text joined with "\n"; so does
# this, with hand-written matchers.

const
  Lt = Rune(ord('<'))
  Gt = Rune(ord('>'))
  Slash = Rune(ord('/'))
  Nl = Rune(ord('\n'))

func isTagNameChar(r: Rune): bool =
  ## [^ \t\n>/!]
  int(r) notin [0x20, 0x09, 0x0A, ord('>'), ord('/'), ord('!')]

proc lazyClose(t: openArray[Rune], k: int, noNl: bool): int =
  ## `\s[^>]*?[^/\n]>` (or `[^/]` when not noNl) starting at k: the match
  ## end, or -1.
  if k >= t.len or not t[k].isPySpace:
    return -1
  var m = k + 1
  while m < t.len:
    if t[m] != Slash and not (noNl and t[m] == Nl) and m + 1 < t.len and t[m + 1] == Gt:
      return m + 2
    if t[m] == Gt:            # [^>]*? can't take it
      return -1
    inc m
  -1

proc optSpaceGt(t: openArray[Rune], k: int): int =
  ## `\s?>` at k: the match end, or -1.
  if k < t.len and t[k].isPySpace and k + 1 < t.len and t[k + 1] == Gt:
    return k + 2
  if k < t.len and t[k] == Gt:
    return k + 1
  -1

proc anyTagAt(t: openArray[Rune], i: int): (int, bool) =
  ## `(<[^ \t\n>/!]+(?:\s[^>]*?[^/\n]>|$|\s?>))|(</[^>]*>)` (re.M) at i:
  ## (match end or -1, is a start tag).
  if t[i] != Lt:
    return (-1, false)
  var nameEnd = i + 1
  while nameEnd < t.len and t[nameEnd].isTagNameChar:
    inc nameEnd
  for k in countdown(nameEnd, i + 2):      # the name backtracks
    var e = lazyClose(t, k, true)
    if e < 0 and (k == t.len or t[k] == Nl):
      e = k
    if e < 0:
      e = optSpaceGt(t, k)
    if e >= 0:
      return (e, true)
  if i + 1 < t.len and t[i + 1] == Slash:
    for j in i + 2 ..< t.len:
      if t[j] == Gt:
        return (j + 1, false)
  (-1, false)

proc ciEq(a, b: Rune): bool {.inline.} =
  a == b or a.toLower == b.toLower

proc namedTagAt(t: openArray[Rune], i: int, name: openArray[Rune], closing: bool): int =
  ## `<NAME\b(?:\s[^>]*?[^/]>|\s?>)` or `</NAME>` (re.I) at i: the match end
  ## or -1.
  if t[i] != Lt:
    return -1
  var k = i + 1
  if closing:
    if k >= t.len or t[k] != Slash:
      return -1
    inc k
  if k + name.len > t.len:
    return -1
  for n in 0 ..< name.len:
    if not ciEq(t[k + n], name[n]):
      return -1
  k += name.len
  if closing:
    return (if k < t.len and t[k] == Gt: k + 1 else: -1)
  let before = t[k - 1].isPyWord
  let after = k < t.len and t[k].isPyWord
  if before == after:                       # \b
    return -1
  result = lazyClose(t, k, false)
  if result < 0:
    result = optSpaceGt(t, k)

proc inHtmlTag(c: var LineCache, p: P, endTag: bool): bool =
  let line = c.line(p.row)
  var i = min(p.col, line.len - 1)
  if i < 0:
    return false
  while i > 0:
    if line[i] == Lt:
      break
    dec i
    if line[i] == Gt:
      break
  if line[i] != Lt:
    return false
  let nxt = if i + 1 < line.len: line[i + 1] else: Nul
  if endTag:
    return nxt == Slash
  if nxt == Slash:
    return false
  var q = c.mkP((p.row, i))
  var last = Nul
  while true:
    if q.inc() < 0:
      return false
    let ch = q.ch
    if ch == Gt:
      break
    last = ch
  last != Slash

proc tag*(c: var LineCache, pos: Pos, count: int, inner: bool,
          sel = none(Selection)): Option[TextObj] =
  let doAround = not inner
  var count = count
  var text: RuneLine
  var starts = @[0]
  for row in 0 .. c.bottom:
    if row > 0:
      text.add Nl
      starts.add text.len
    text.add c.line(row)

  proc off(q: Pos): int = starts[q.row] + q.col
  proc at(o: int): Pos =
    var lo = 0
    var hi = starts.len - 1
    while lo < hi:
      let mid = (lo + hi + 1) div 2
      if starts[mid] <= o: lo = mid else: hi = mid - 1
    (lo, o - starts[lo])

  var p = c.mkP(pos)
  var oldEnd = pos
  if sel.isNone or sel.get[0] == sel.get[1]:
    while p.inindent(1):
      if p.inc() != 0:
        break
    if c.inHtmlTag(p, false):
      while p.ch != Gt:
        if p.inc() < 0:
          break
    elif c.inHtmlTag(p, true):
      while p.ch != Lt:
        if p.dec() < 0:
          break
      p.dec()
      oldEnd = p.pos
  else:
    oldEnd = max(sel.get[0], sel.get[1])
    p = c.mkP(min(sel.get[0], sel.get[1]))

  var tags: seq[(int, bool)]
  block:
    var i = 0
    while i < text.len:
      let (e, isStart) = anyTagAt(text, i)
      if e > i:
        tags.add (i, isStart)
        i = e
      else:
        inc i

  var tries = 0
  var startOff, endOff: int
  while true:
    inc tries
    if tries > tags.len + 2:
      return
    var cur = off(p.pos)
    for _ in 0 ..< count:
      var depth = 0
      var found = -1
      for k in countdown(tags.high, 0):
        let (o, isStart) = tags[k]
        if o >= cur:
          continue
        if not isStart:
          inc depth
        elif depth == 0:
          found = o
          break
        else:
          dec depth
      if found < 0:
        return
      cur = found
    startOff = cur
    var name: RuneLine           # <([^\s>]+)
    var j = startOff + 1
    while j < text.len and not text[j].isPySpace and text[j] != Gt:
      name.add text[j]
      inc j
    if name.len == 0:
      return
    var events: seq[(int, int)]
    for closing in [false, true]:
      var i = startOff + 1
      while i < text.len:
        let e = namedTagAt(text, i, name, closing)
        if e > i:
          events.add (i, if closing: -1 else: 1)
          i = e
        else:
          inc i
    events.sort()
    var depth = 0
    endOff = -1
    for (o, d) in events:
      if d == 1:
        inc depth
      elif depth == 0:
        endOff = o
        break
      else:
        dec depth
    if endOff < 0 or at(endOff) < oldEnd:
      count = 1
      p = c.mkP(at(startOff))
      continue
    break

  var startPos = at(startOff)
  var e = c.mkP(at(endOff))
  var inclusive = true
  if doAround:
    while e.ch != Gt:
      if e.inc() < 0:
        break
  else:
    if e.col == 0 and sel.isNone:
      inclusive = false           # end tag at a line start: keep the line break
    else:
      e.dec()
    var s = c.mkP(startPos)
    while s.inc() >= 0:
      if s.ch == Gt:
        s.inc()
        startPos = s.pos
        break
  let endPos = e.pos
  if endPos < startPos:
    return some textObj(startPos, startPos, tkExclusive, some startPos, adjust = false)
  some textObj(startPos, endPos, (if inclusive: tkInclusive else: tkExclusive),
               some endPos, adjust = false)

# -- table --------------------------------------------------------------------

proc wrap(f: proc (c: var LineCache, pos: Pos, count: int, inner: bool,
                   sel: Option[Selection]): Option[TextObj] {.nimcall.}): TextObject =
  result = proc (c: var LineCache, pos: Pos, count: int, inner: bool,
                 sel: Option[Selection]): Option[TextObj] =
    f(c, pos, count, inner, sel)

let textObjectTable* = {
  "word": wrap(innerWord),
  "WORD": wrap(bigWord),
  "sentence": wrap(sentence),
  "paragraph": wrap(paragraph),
  "double_quote": quote('"'),
  "single_quote": quote('\''),
  "backtick": quote('`'),
  "paren": blockOf('(', ')'),
  "brace": blockOf('{', '}'),
  "bracket": blockOf('[', ']'),
  "angle": blockOf('<', '>'),
  "tag": wrap(tag),
}.toTable
  ## By the names the Python TEXT_OBJECTS table and the keymap use.

proc textObjectNamed*(name: string): TextObject =
  ## The text object called `name`; nil if unknown.
  textObjectTable.getOrDefault(name, nil)

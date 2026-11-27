## Fuzzy matcher for the file finder, command palette and pickers (fzf-like).
##
## New in the Nim core (the Python editor has no fuzzy matcher). A pattern
## matches a text when its characters appear in the text in order. Among all
## such alignments the matcher returns the one with the best score:
##
## * every matched character scores `Match` plus a position bonus: at the
##   start or after a `/` (`BonusPath`), after any other non-alphanumeric
##   character (`BonusBoundary`), at a camelCase hump or a letter-to-digit
##   step (`BonusCamel`); the first pattern character's bonus counts double;
## * a character matched right after the previous one adds `Consecutive`;
## * a gap of g skipped characters between two matched ones costs
##   `GapStart + GapExt * (g - 1)`; text before the first and after the last
##   match is free.
##
## The best alignment is found exactly by dynamic programming over the part
## of the text between the first possible start and the last possible end
## (tests/test_voidcore_fuzzy.py at the repo root checks the score against a
## brute force over every alignment). When that area is huge (more than
## `MaxCells` pattern x text cells: long lines, not file names) the matcher
## falls back to fzf's v1 greedy alignment, scored with the same formula.
##
## Smart case: a pattern with no upper-case letter matches case-insensitively
## (simple per-character lower-casing); otherwise case matters.
## Positions are code-point indexes into the text, for highlighting.

import std/[algorithm, unicode]

const
  Match* = 16
  GapStart* = -3
  GapExt* = -1
  BonusPath* = 10
  BonusBoundary* = 8
  BonusCamel* = 7
  Consecutive* = 8
  FirstCharMul* = 2
  MaxCells* = 1 shl 20

type
  FuzzyMatcher* = object
    pattern: seq[Rune]          ## folded when not case-sensitive
    asciiPattern: string        ## the pattern as bytes when it is all ASCII
    caseSensitive*: bool
    text, folded: seq[Rune]     ## scratch, reused between texts
    bonus: seq[int32]
    m: seq[int32]               ## DP matrix, pattern rows x window columns

  FuzzyHit* = object
    index*: int                 ## position in the input list
    score*: int
    textLen: int

const NegInf = low(int32) div 4

proc isLetter(r: Rune): bool {.inline.} =
  if int(r) < 0x80: char(int(r)) in {'a'..'z', 'A'..'Z'} else: r.isAlpha

proc isDigit(r: Rune): bool {.inline.} = int(r) >= ord('0') and int(r) <= ord('9')

proc fold(r: Rune): Rune {.inline.} =
  if int(r) < 0x80:
    if char(int(r)) in {'A'..'Z'}: Rune(int(r) + 32) else: r
  else: r.toLower

proc bonusAt*(prev, cur: Rune, atStart: bool): int =
  ## Position bonus for matching `cur` (preceded by `prev` unless `atStart`).
  if atStart: return BonusPath
  if int(prev) == ord('/'): return BonusPath
  let pl = prev.isLetter
  if not pl and not prev.isDigit: return BonusBoundary
  if pl and prev.isLower and cur.isUpper: return BonusCamel
  if pl and cur.isDigit: return BonusCamel
  0

proc initFuzzyMatcher*(pattern: string, smartCase = true): FuzzyMatcher =
  ## `smartCase = false` always ignores case.
  for r in pattern.runes:
    if smartCase and r.fold != r and r.isUpper: result.caseSensitive = true
    result.pattern.add r
  if not result.caseSensitive:
    for r in result.pattern.mitems: r = r.fold
  for r in result.pattern:
    if int(r) >= 0x80:
      result.asciiPattern = ""
      return
    result.asciiPattern.add char(int(r))

func patternLen*(fm: FuzzyMatcher): int = fm.pattern.len

proc gapCost(g: int): int {.inline.} =
  if g <= 0: 0 else: GapStart + GapExt * (g - 1)

proc rejects(fm: FuzzyMatcher, text: string): bool =
  ## Cheap byte scan: true when `text` surely doesn't match. Gives up (false)
  ## at the first non-ASCII byte, since a non-ASCII letter can lower-case to
  ## an ASCII one (the Kelvin sign to `k`).
  let p = fm.asciiPattern
  if p.len == 0: return false
  var i = 0
  for c in text:
    if ord(c) >= 0x80: return false
    let f = if fm.caseSensitive or c notin {'A'..'Z'}: c else: char(ord(c) + 32)
    if f == p[i]:
      inc i
      if i == p.len: return false
  true

proc load(fm: var FuzzyMatcher, text: string) =
  fm.text.setLen(text.len)
  var ascii = true
  for i, c in text:
    if ord(c) >= 0x80:
      ascii = false
      break
    fm.text[i] = Rune(ord(c))
  if not ascii:
    fm.text.setLen(0)
    for r in text.runes: fm.text.add r
  fm.folded.setLen(fm.text.len)
  for i, r in fm.text: fm.folded[i] = (if fm.caseSensitive: r else: r.fold)

proc scorePositions(fm: FuzzyMatcher, pos: openArray[int]): int =
  ## The formula in the module header, for given positions.
  for i, j in pos:
    let b = bonusAt(if j > 0: fm.text[j - 1] else: Rune(0), fm.text[j], j == 0)
    result += Match + (if i == 0: b * FirstCharMul else: b)
    if i > 0:
      if j == pos[i - 1] + 1: result += Consecutive
      else: result += gapCost(j - pos[i - 1] - 1)

proc greedy(fm: FuzzyMatcher, first, last: int, positions: var seq[int]) =
  ## fzf v1: the first complete match, then shrunk from its end backwards.
  let p = fm.pattern
  var j = first
  var i = 0
  while i < p.len:
    while fm.folded[j] != p[i]: inc j
    inc i
    if i < p.len: inc j
  positions.setLen(p.len)
  i = p.high
  while i >= 0:
    while fm.folded[j] != p[i]: dec j
    positions[i] = j
    dec i
    dec j

template valid(x: int32): bool = x > NegInf div 2

proc run(fm: var FuzzyMatcher, text: string, score: var int, positions: var seq[int],
         wantPositions: bool): bool =
  let p = fm.pattern
  positions.setLen(0)
  if p.len == 0:
    score = 0
    return true
  if fm.rejects(text): return false
  fm.load(text)
  let t = fm.folded
  let n = t.len
  if p.len > n: return false
  # window: first possible start .. last possible end; the greedy forward
  # scan tells whether there is a match at all
  var first = 0
  while first < n and t[first] != p[0]: inc first
  var j = first
  var i = 0
  while j < n and i < p.len:
    if t[j] == p[i]: inc i
    inc j
  if i < p.len: return false
  var last = n - 1
  while t[last] != p[^1]: dec last
  let w = last - first + 1
  if p.len * w > MaxCells:
    fm.greedy(first, last, positions)
    score = fm.scorePositions(positions)
    if not wantPositions: positions.setLen(0)
    return true

  fm.bonus.setLen(w)
  for c in 0 ..< w:
    let j = first + c
    fm.bonus[c] = int32 bonusAt(if j > 0: fm.text[j - 1] else: Rune(0), fm.text[j], j == 0)
  fm.m.setLen(p.len * w)
  template M(i, c: int): var int32 = fm.m[(i) * w + (c)]
  for c in 0 ..< w:
    M(0, c) = (if t[first + c] == p[0]: int32(Match) + fm.bonus[c] * FirstCharMul
               else: NegInf)
  for i in 1 ..< p.len:
    var r = NegInf                    # best M(i-1, k) + gap for k <= c - 2
    for c in 0 ..< w:
      if c >= 2:
        let prev = M(i - 1, c - 2)
        r = max(r + GapExt, (if prev.valid: prev + GapStart else: NegInf))
      var best = NegInf
      if t[first + c] == p[i]:
        if c >= 1 and M(i - 1, c - 1).valid: best = M(i - 1, c - 1) + Consecutive
        if r.valid and r > best: best = r
      M(i, c) = (if best.valid: best + int32(Match) + fm.bonus[c] else: NegInf)
  var endC = -1
  var top = NegInf
  for c in 0 ..< w:
    if M(p.high, c).valid and M(p.high, c) > top:
      top = M(p.high, c)
      endC = c
  score = int(top)
  if wantPositions:
    positions.setLen(p.len)
    var c = endC
    for i in countdown(p.high, 1):
      positions[i] = first + c
      let s = M(i, c) - int32(Match) - fm.bonus[c]
      if c >= 1 and M(i - 1, c - 1).valid and M(i - 1, c - 1) + Consecutive == s:
        dec c
      else:
        var k = c - 2
        while not (M(i - 1, k).valid and M(i - 1, k) + int32(gapCost(c - k - 1)) == s):
          dec k
        c = k
    positions[0] = first + c
  true

proc match*(fm: var FuzzyMatcher, text: string, score: var int,
            positions: var seq[int]): bool =
  ## Whether `text` matches the pattern; if so `score` is the best score and
  ## `positions` the matched code-point indexes of a best alignment.
  fm.run(text, score, positions, true)

proc score*(fm: var FuzzyMatcher, text: string, score: var int): bool =
  ## Like `match` without the positions.
  var none: seq[int]
  fm.run(text, score, none, false)

proc fuzzyFilter*(pattern: string, items: openArray[string], smartCase = true): seq[FuzzyHit] =
  ## Items that match, best first: higher score, then shorter text, then
  ## earlier in `items`.
  var fm = initFuzzyMatcher(pattern, smartCase)
  for k, it in items:
    var s: int
    if fm.score(it, s): result.add FuzzyHit(index: k, score: s, textLen: it.len)
  result.sort(proc (a, b: FuzzyHit): int =
    if a.score != b.score: return cmp(b.score, a.score)
    if a.textLen != b.textLen: return cmp(a.textLen, b.textLen)
    cmp(a.index, b.index))

## Line diff (Myers and patience) and unified-diff output, for the git
## gutter, reviewing agent hunks, crash recovery and external-change diffs.
##
## New in the Nim core (the Python editor has none). The result is a list of
## `Hunk`s: the changed regions, in order, never touching each other; the
## lines between them are equal.
##
## * `daMyers`: Myers' O((N+M)D) algorithm with the linear-space middle-snake
##   bisection (as in diff-match-patch), after trimming the common prefix and
##   suffix. The edit script is minimal (tests/test_voidcore_diff.py at the
##   repo root checks it against an LCS table) unless the work budget
##   (`maxCost` snake steps) runs out: then the remaining ranges are reported
##   as plain replacements, so a diff of two huge unrelated files stays fast.
## * `daPatience`: anchors on lines that occur exactly once on both sides
##   (longest increasing run of them), recursing between anchors and using
##   Myers where there are no unique lines. Usually reads better for code
##   (functions stay whole).
##
## Lines are interned to ints first, so the algorithms compare ints. The
## same algorithms work on any token ids (`diffIds`), e.g. code points for an
## in-line diff (`diffChars`).
##
## `unifiedDiff` formats hunks exactly like Python's `difflib.unified_diff`
## with `lineterm=""` (lines joined with "\n").

import std/[tables, unicode]

type
  DiffAlgorithm* = enum daMyers, daPatience

  Hunk* = object
    ## Lines [aStart, aEnd) of a are replaced by lines [bStart, bEnd) of b.
    aStart*, aEnd*, bStart*, bEnd*: int

  Differ = object
    a, b: seq[int]
    hunks: seq[Hunk]
    v1, v2: seq[int]
    budget: int               ## snake steps left before giving up on minimality

const DefaultMaxCost* = 50_000_000

func `==`*(x, y: Hunk): bool =
  x.aStart == y.aStart and x.aEnd == y.aEnd and x.bStart == y.bStart and x.bEnd == y.bEnd

proc emit(d: var Differ, aLo, aHi, bLo, bHi: int) =
  ## Report [aLo, aHi) -> [bLo, bHi) as changed, merging with the last hunk.
  if aLo == aHi and bLo == bHi: return
  if d.hunks.len > 0 and d.hunks[^1].aEnd == aLo and d.hunks[^1].bEnd == bLo:
    d.hunks[^1].aEnd = aHi
    d.hunks[^1].bEnd = bHi
  else:
    d.hunks.add Hunk(aStart: aLo, aEnd: aHi, bStart: bLo, bEnd: bHi)

proc trim(d: Differ, aLo, aHi, bLo, bHi: var int) {.inline.} =
  while aLo < aHi and bLo < bHi and d.a[aLo] == d.b[bLo]:
    inc aLo
    inc bLo
  while aLo < aHi and bLo < bHi and d.a[aHi - 1] == d.b[bHi - 1]:
    dec aHi
    dec bHi

proc myers(d: var Differ, aLo0, aHi0, bLo0, bHi0: int)

proc bisect(d: var Differ, aLo, aHi, bLo, bHi: int) =
  ## Find the middle snake of a[aLo..aHi) vs b[bLo..bHi) (both non-empty,
  ## first and last elements differ) and recurse on both sides of it.
  let n = aHi - aLo
  let m = bHi - bLo
  let maxD = (n + m + 1) div 2
  let vOff = maxD
  let vLen = 2 * maxD
  if d.v1.len < vLen + 2:
    d.v1.setLen(vLen + 2)
    d.v2.setLen(vLen + 2)
  for i in 0 ..< vLen + 2:
    d.v1[i] = -1
    d.v2[i] = -1
  d.v1[vOff + 1] = 0
  d.v2[vOff + 1] = 0
  let delta = n - m
  let front = delta mod 2 != 0
  var k1start, k1end, k2start, k2end = 0
  for dd in 0 ..< maxD:
    if d.budget <= 0: break
    var k1 = -dd + k1start
    while k1 <= dd - k1end:
      let k1o = vOff + k1
      var x1 = if k1 == -dd or (k1 != dd and d.v1[k1o - 1] < d.v1[k1o + 1]): d.v1[k1o + 1]
               else: d.v1[k1o - 1] + 1
      var y1 = x1 - k1
      let s1 = x1
      while x1 < n and y1 < m and d.a[aLo + x1] == d.b[bLo + y1]:
        inc x1
        inc y1
      d.budget -= 1 + x1 - s1
      d.v1[k1o] = x1
      if x1 > n: k1end += 2
      elif y1 > m: k1start += 2
      elif front:
        let k2o = vOff + delta - k1
        if k2o >= 0 and k2o < vLen and d.v2[k2o] != -1:
          if x1 >= n - d.v2[k2o]:
            d.myers(aLo, aLo + x1, bLo, bLo + y1)
            d.myers(aLo + x1, aHi, bLo + y1, bHi)
            return
      k1 += 2
    var k2 = -dd + k2start
    while k2 <= dd - k2end:
      let k2o = vOff + k2
      var x2 = if k2 == -dd or (k2 != dd and d.v2[k2o - 1] < d.v2[k2o + 1]): d.v2[k2o + 1]
               else: d.v2[k2o - 1] + 1
      var y2 = x2 - k2
      let s2 = x2
      while x2 < n and y2 < m and d.a[aHi - 1 - x2] == d.b[bHi - 1 - y2]:
        inc x2
        inc y2
      d.budget -= 1 + x2 - s2
      d.v2[k2o] = x2
      if x2 > n: k2end += 2
      elif y2 > m: k2start += 2
      elif not front:
        let k1o = vOff + delta - k2
        if k1o >= 0 and k1o < vLen and d.v1[k1o] != -1:
          let x1 = d.v1[k1o]
          let y1 = vOff + x1 - k1o
          if x1 >= n - x2:
            d.myers(aLo, aLo + x1, bLo, bLo + y1)
            d.myers(aLo + x1, aHi, bLo + y1, bHi)
            return
      k2 += 2
  # no overlap (only when the budget ran out): replace the whole range
  d.emit(aLo, aHi, bLo, bHi)

proc myers(d: var Differ, aLo0, aHi0, bLo0, bHi0: int) =
  var (aLo, aHi, bLo, bHi) = (aLo0, aHi0, bLo0, bHi0)
  d.trim(aLo, aHi, bLo, bHi)
  if aLo == aHi or bLo == bHi or d.budget <= 0:
    d.emit(aLo, aHi, bLo, bHi)
    return
  d.bisect(aLo, aHi, bLo, bHi)

proc patience(d: var Differ, aLo0, aHi0, bLo0, bHi0: int) =
  var (aLo, aHi, bLo, bHi) = (aLo0, aHi0, bLo0, bHi0)
  d.trim(aLo, aHi, bLo, bHi)
  if aLo == aHi or bLo == bHi:
    d.emit(aLo, aHi, bLo, bHi)
    return
  # lines that occur once in each range: id -> (count a, pos a, count b, pos b)
  var seen = initTable[int, (int, int, int, int)]()
  for i in aLo ..< aHi:
    let e = seen.getOrDefault(d.a[i], (0, 0, 0, 0))
    seen[d.a[i]] = (e[0] + 1, i, e[2], e[3])
  for j in bLo ..< bHi:
    if d.b[j] in seen:
      let e = seen[d.b[j]]
      seen[d.b[j]] = (e[0], e[1], e[2] + 1, j)
  var pairs: seq[(int, int)]              # (pos a, pos b) in a order
  for i in aLo ..< aHi:
    let e = seen.getOrDefault(d.a[i], (0, 0, 0, 0))
    if e[0] == 1 and e[2] == 1: pairs.add (i, e[3])
  if pairs.len == 0:
    d.myers(aLo, aHi, bLo, bHi)
    return
  # longest increasing subsequence of the b positions (patience sorting)
  var tails: seq[int]                     # index into pairs of each pile's top
  var back = newSeq[int](pairs.len)
  for k, (_, bj) in pairs:
    var lo = 0
    var hi = tails.len
    while lo < hi:
      let mid = (lo + hi) div 2
      if pairs[tails[mid]][1] < bj: lo = mid + 1 else: hi = mid
    back[k] = (if lo > 0: tails[lo - 1] else: -1)
    if lo == tails.len: tails.add k else: tails[lo] = k
  var anchors = newSeq[(int, int)](tails.len)
  var k = tails[^1]
  for i in countdown(anchors.high, 0):
    anchors[i] = pairs[k]
    k = back[k]
  var pa = aLo
  var pb = bLo
  for (ai, bj) in anchors:
    d.patience(pa, ai, pb, bj)
    pa = ai + 1
    pb = bj + 1
  d.patience(pa, aHi, pb, bHi)

proc diffIds*(a, b: sink seq[int], algo = daMyers, maxCost = DefaultMaxCost): seq[Hunk] =
  ## Changed regions between two sequences of token ids.
  var d = Differ(a: a, b: b, budget: maxCost)
  case algo
  of daMyers: d.myers(0, d.a.len, 0, d.b.len)
  of daPatience: d.patience(0, d.a.len, 0, d.b.len)
  d.hunks

proc diff*(a, b: openArray[string], algo = daMyers, maxCost = DefaultMaxCost): seq[Hunk] =
  ## Changed regions between two lists of lines.
  var ids = initTable[string, int]()
  var ia = newSeq[int](a.len)
  var ib = newSeq[int](b.len)
  for i, s in a: ia[i] = ids.mgetOrPut(s, ids.len)
  for i, s in b: ib[i] = ids.mgetOrPut(s, ids.len)
  diffIds(ia, ib, algo, maxCost)

proc diffChars*(a, b: string, algo = daMyers): seq[Hunk] =
  ## In-line diff: hunk positions are code-point indexes.
  var ia, ib: seq[int]
  for r in a.runes: ia.add int(r)
  for r in b.runes: ib.add int(r)
  diffIds(ia, ib, algo)

# --- unified output (difflib.unified_diff, lineterm="") -----------------------

type
  OpTag = enum otEqual, otReplace, otDelete, otInsert
  Opcode = tuple[tag: OpTag, i1, i2, j1, j2: int]

proc opcodes(hunks: openArray[Hunk], na, nb: int): seq[Opcode] =
  var i = 0
  var j = 0
  for h in hunks:
    if h.aStart > i: result.add (otEqual, i, h.aStart, j, h.bStart)
    let tag = if h.aStart == h.aEnd: otInsert elif h.bStart == h.bEnd: otDelete
              else: otReplace
    result.add (tag, h.aStart, h.aEnd, h.bStart, h.bEnd)
    i = h.aEnd
    j = h.bEnd
  if i < na or j < nb: result.add (otEqual, i, na, j, nb)

proc formatRange(start, stop: int): string =
  var beginning = start + 1
  let length = stop - start
  if length == 1: return $beginning
  if length == 0: dec beginning
  $beginning & "," & $length

proc unifiedDiff*(a, b: openArray[string], hunks: openArray[Hunk], fromFile = "",
                  toFile = "", context = 3): string =
  ## `hunks` (from `diff(a, b)`) as a unified diff, byte for byte what
  ## `"\n".join(difflib.unified_diff(a, b, fromFile, toFile, n=context,
  ## lineterm=""))` prints for the same changes. Empty when nothing changed.
  var codes = opcodes(hunks, a.len, b.len)
  if codes.len == 0: codes.add (otEqual, 0, 1, 0, 1)
  let n = context
  if codes[0].tag == otEqual:
    let c = codes[0]
    codes[0] = (otEqual, max(c.i1, c.i2 - n), c.i2, max(c.j1, c.j2 - n), c.j2)
  if codes[^1].tag == otEqual:
    let c = codes[^1]
    codes[^1] = (otEqual, c.i1, min(c.i2, c.i1 + n), c.j1, min(c.j2, c.j1 + n))
  var groups: seq[seq[Opcode]]
  var group: seq[Opcode]
  for c0 in codes:
    var c = c0
    if c.tag == otEqual and c.i2 - c.i1 > 2 * n:
      group.add (otEqual, c.i1, min(c.i2, c.i1 + n), c.j1, min(c.j2, c.j1 + n))
      groups.add group
      group = @[]
      c.i1 = max(c.i1, c.i2 - n)
      c.j1 = max(c.j1, c.j2 - n)
    group.add c
  if group.len > 0 and not (group.len == 1 and group[0].tag == otEqual):
    groups.add group
  var lines: seq[string]
  for g in groups:
    if g.len == 0: continue          # difflib yields an empty first group too
    if lines.len == 0:
      lines.add "--- " & fromFile
      lines.add "+++ " & toFile
    lines.add "@@ -" & formatRange(g[0].i1, g[^1].i2) & " +" &
              formatRange(g[0].j1, g[^1].j2) & " @@"
    for c in g:
      if c.tag == otEqual:
        for i in c.i1 ..< c.i2: lines.add " " & a[i]
        continue
      if c.tag in {otReplace, otDelete}:
        for i in c.i1 ..< c.i2: lines.add "-" & a[i]
      if c.tag in {otReplace, otInsert}:
        for j in c.j1 ..< c.j2: lines.add "+" & b[j]
  var total = 0
  for l in lines: total += l.len + 1
  result = newStringOfCap(total)
  for i, l in lines:
    if i > 0: result.add '\n'
    result.add l

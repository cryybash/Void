## Rope benchmarks (P4 spike). One case per process so peak RSS is clean.
##   bench <case> <file>      cases: load edits typing random getline replace find regex snapshot
## Prints one line: `<case> key=value ...` (times in seconds).

import std/[monotimes, random, os, strutils, algorithm, posix]
import regex
import rope, changeset

proc now(): float = getMonoTime().ticks.float / 1e9

proc maxRssKb(): int =
  var ru: Rusage
  discard getrusage(RUSAGE_SELF, ru.addr)
  ru.ru_maxrss.int

proc median(xs: seq[float]): float =
  let s = xs.sorted
  s[s.len div 2]

# ------------------------------------------------------------------ search helpers

proc findLiteral(r: Rope, pat: string): seq[int] =
  ## Byte offsets of all non-overlapping matches, across leaf seams.
  let m = pat.len
  var base = 0
  var tail = ""            # last m-1 bytes of the text seen so far
  var nextFree = 0         # first byte offset a new match may start at
  for lf in r.leaves:
    let t = lf.text
    if tail.len > 0 and m > 1:
      var win = tail
      win.addChars t.toOpenArray(0, min(t.len, m - 1) - 1)
      var i = win.find(pat)
      while i >= 0 and i < tail.len:
        let at = base - tail.len + i
        if at >= nextFree:
          result.add at
          nextFree = at + m
        i = win.find(pat, i + 1)
    var i = t.find(pat, max(0, nextFree - base))
    while i >= 0:
      result.add base + i
      nextFree = base + i + m
      i = t.find(pat, i + m)
    if m > 1:
      if t.len >= m - 1: tail = t[t.len - (m - 1) .. ^1]
      else:
        tail.add t
        if tail.len > m - 1: tail = tail[tail.len - (m - 1) .. ^1]
    base += t.len

proc toPositions(r: Rope, offs: seq[int]): (seq[(int, int)], seq[int]) =
  ## Sorted byte offsets -> (row, col in code points) and char offsets, one pass.
  ## ASCII leaves (chars == bytes per the summary) skip per-byte decoding.
  var res: seq[(int, int)] = newSeqOfCap[(int, int)](offs.len)
  var chars = newSeqOfCap[int](offs.len)
  var k = 0
  var base = 0
  var row = 0
  var col = 0
  var ch = 0
  for lf in r.leaves:
    let t = lf.text
    let ascii = lf.sum.chars == lf.sum.bytes
    var j = 0
    template walkTo(stop: int) =
      if ascii:
        let nl = countNewlines(t.toOpenArray(j, stop - 1))
        if nl > 0:
          row += nl
          var q = stop - 1
          while t[q] != '\n': dec q
          col = stop - q - 1
        else:
          col += stop - j
        ch += stop - j
        j = stop
      else:
        while j < stop:
          let c = t[j]
          if c == '\n':
            inc row; col = 0; inc ch
          elif (uint8(c) and 0xC0) != 0x80:
            inc col; inc ch
          inc j
    while k < offs.len and offs[k] < base + t.len:
      walkTo(offs[k] - base)
      res.add (row, col)
      chars.add ch
      inc k
    walkTo(t.len)
    base += t.len
  (res, chars)

proc findRegex(r: Rope, pat: Regex2): seq[int] =
  ## Byte offsets of matches; each window ends at a line break so no line is cut.
  var base = 0          # byte offset of `carry` start
  var carry = ""
  for lf in r.leaves:
    let t = lf.text
    let lastNl = t.rfind('\n')
    if lastNl < 0:
      carry.add t
      continue
    var win = move carry
    win.addChars t.toOpenArray(0, lastNl)
    for m in findAll(win, pat):
      result.add base + m.boundaries.a
    base += win.len
    carry = t[lastNl + 1 .. ^1]
  if carry.len > 0:
    for m in findAll(carry, pat):
      result.add base + m.boundaries.a

# ------------------------------------------------------------------ cases

type Rev = object
  before, after: Rope
  cs: ChangeSet
  cursorBefore, cursorAfter: int

proc caseEdits(path: string, n: int) =
  ## N single-char inserts at (500000, 0), each its own undo step; then N undos, N redos.
  let base = fromFile(path)
  var tEdit, tAll: seq[float]
  for rep in 0 ..< 5:
    var r = base
    var revs: seq[Rev]
    var cursor = r.posToChar(500_000, 0)
    let t0 = now()
    for i in 0 ..< n:
      let p = r.posToChar(500_000, 0)
      let cs = single(r.charLen, p, p, "x")
      let after = r.apply(cs)
      let cb = cursor
      cursor = cs.mapPos(cursor, biasLeft)
      revs.add Rev(before: r, after: after, cs: cs, cursorBefore: cb, cursorAfter: cursor)
      r = after
    let t1 = now()
    var i = revs.high
    while i >= 0:                       # undo: restore the snapshot, cursor to where it started
      r = revs[i].before
      cursor = revs[i].cursorBefore
      dec i
    for rv in revs:                     # redo
      r = rv.after
      cursor = rv.cursorAfter
    let t2 = now()
    doAssert r.line(500_000).startsWith(repeat('x', n))
    tEdit.add t1 - t0
    tAll.add t2 - t0
  echo "edits n=", n, " edit=", median(tEdit), " all=", median(tAll)

proc caseTyping(path: string) =
  ## Type 10k chars in the middle (newline every 60), fetching 50 visible
  ## lines after every key (the text a frame needs). Per-key cost.
  var r = fromFile(path)
  var row = 500_000
  var col = 10
  const keys = 10_000
  var lat: seq[float]
  let t0 = now()
  for i in 0 ..< keys:
    let k0 = now()
    let b = r.posToByte(row, col)
    if i mod 60 == 59:
      r = r.replace(b, b, "\n"); inc row; col = 0
    else:
      r = r.replace(b, b, "y"); inc col
    var bytes = 0
    for vr in row - 25 ..< row + 25: bytes += r.line(vr).len
    doAssert bytes > 0
    lat.add now() - k0
  let total = now() - t0
  lat.sort
  echo "typing keys=", keys, " perkey=", total / keys, " p50=", lat[lat.len div 2],
       " p99=", lat[lat.len * 99 div 100], " max=", lat[^1]

proc caseRandom(path: string, n: int) =
  var r = fromFile(path)
  var rng = initRand(1)
  let lines = r.lineCount
  let t0 = now()
  for i in 0 ..< n:
    let row = rng.rand(lines - 2)
    let b = r.posToByte(row, rng.rand(40))
    r = r.replace(b, b, "x")
  let dt = now() - t0
  let st = r.check()
  echo "random n=", n, " total=", dt, " per_s=", n.float / dt, " leaves=", st.leaves,
       " height=", st.height, " underfull=", st.underfullLeaves, " rss_kb=", maxRssKb()

proc caseGetline(path: string, n: int) =
  let r = fromFile(path)
  var rng = initRand(2)
  let lines = r.lineCount
  var total = 0
  let t0 = now()
  for i in 0 ..< n: total += r.line(rng.rand(lines - 1)).len
  let dt = now() - t0
  doAssert total > 0
  echo "getline n=", n, " per=", dt / n.float

proc caseReplace(path: string) =
  let base = fromFile(path)
  var ts: seq[float]
  var count = 0
  for rep in 0 ..< 5:
    let t0 = now()
    let offs = findLiteral(base, "foo")
    let t1 = now()
    let (_, chars) = toPositions(base, offs)
    let t2 = now()
    var cs: ChangeSet                 # built directly, as :s would
    var pos = 0
    for c in chars:
      cs.retain(c - pos); cs.delete(3); cs.insert("bar"); pos = c + 3
    cs.retain(base.charLen - pos)
    let t3 = now()
    let r = base.apply(cs)
    ts.add now() - t0
    if existsEnv("PHASES"):
      echo "  find=", t1-t0, " pos=", t2-t1, " build=", t3-t2, " apply=", now()-t3
    count = chars.len
    doAssert r.len == base.len and r.line(0).contains("bar")
  echo "replace matches=", count, " time=", median(ts)

proc caseFind(path: string) =
  let r = fromFile(path)
  var ts, tr: seq[float]
  var n, nr = 0
  let pat = re2(r"\bip\w+m\b")
  for rep in 0 ..< 5:
    var t0 = now()
    let (pos, _) = toPositions(r, findLiteral(r, "ipsum"))
    ts.add now() - t0
    n = pos.len
    t0 = now()
    let (pos2, _) = toPositions(r, findRegex(r, pat))
    tr.add now() - t0
    nr = pos2.len
  echo "find literal_matches=", n, " literal=", median(ts), " regex_matches=", nr, " regex=", median(tr)

proc caseLoad(path: string) =
  let t0 = now()
  let r = fromFile(path)
  let dt = now() - t0
  let st = r.check()
  echo "load time=", dt, " rss_kb=", maxRssKb(), " bytes=", r.len, " leaves=", st.leaves,
       " height=", st.height

proc caseSnapshot(path: string) =
  ## Keep a snapshot per edit (undo history) for 100k edits: memory growth.
  var r = fromFile(path)
  let rss0 = maxRssKb()
  var snaps: seq[Rope]
  var rng = initRand(3)
  let lines = r.lineCount
  let t0 = now()
  for i in 0 ..< 100_000:
    snaps.add r
    let b = r.posToByte(rng.rand(lines - 2), rng.rand(40))
    r = r.replace(b, b, "x")
  let dt = now() - t0
  echo "snapshot edits=100000 time=", dt, " rss_before_kb=", rss0, " rss_after_kb=", maxRssKb(),
       " snaps=", snaps.len

proc caseHistory(path: string) =
  ## 100k random edits kept as undo history WITHOUT snapshots: each revision
  ## stores its changeset + inverse only. Then undo all by applying inverses.
  var r = fromFile(path)
  let orig = r
  let rss0 = maxRssKb()
  var hist: seq[(ChangeSet, ChangeSet)]
  var rng = initRand(3)
  let lines = r.lineCount
  let t0 = now()
  for i in 0 ..< 100_000:
    let c = r.posToChar(rng.rand(lines - 2), rng.rand(40))
    let cs = single(r.charLen, c, c, "x")
    let inv = cs.invert(r)
    r = r.apply(cs)
    if not existsEnv("NOHIST"): hist.add (cs, inv)
  let t1 = now()
  let rss1 = maxRssKb()
  for i in countdown(hist.high, 0): r = r.apply(hist[i][1])
  let t2 = now()
  if hist.len > 0: doAssert r.len == orig.len and r.line(12345) == orig.line(12345)
  echo "history edits=100000 time=", t1 - t0, " undo_all=", t2 - t1, " rss_before_kb=", rss0,
       " rss_after_kb=", rss1

when isMainModule:
  let args = commandLineParams()
  let (c, path) = (args[0], args[1])
  case c
  of "load": caseLoad(path)
  of "edits": caseEdits(path, 200)
  of "typing": caseTyping(path)
  of "random": caseRandom(path, 1_000_000)
  of "getline": caseGetline(path, 1_000_000)
  of "replace": caseReplace(path)
  of "find": caseFind(path)
  of "snapshot": caseSnapshot(path)
  of "history": caseHistory(path)
  else: quit "unknown case " & c

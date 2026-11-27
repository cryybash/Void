## voidcore rope benchmarks (ported from spike/rope/bench.nim). One case per process so peak RSS is clean.
##   bench <case> <file>      cases: load open save edits typing random getline replace find regex snapshot
##                            history, and through `Document`: docedits doctyping docsubst dochistory,
##                            search subst (SearchState), syntax <file.py> (highlighter),
##                            fuzzy - (200k synthetic paths), diff <file> (line diff),
##                            editor <file> (keys through the Nim Editor)
## Prints one line: `<case> key=value ...` (times in seconds).

import std/[monotimes, random, os, strutils, algorithm, posix]
import regex
import voidcore/[rope, changeset, document, fileio, textwidth, textobjects, search, syntax, fuzzy, diff,
                 editor]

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
    let ascii = lf.summary.chars == lf.summary.bytes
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

proc caseOpen(path: string) =
  ## loadFile: the real open (encoding and line-ending detection, UTF-8 check).
  let t0 = now()
  let (r, fmt) = loadFile(path)
  let dt = now() - t0
  echo "open time=", dt, " rss_kb=", maxRssKb(), " bytes=", r.len, " lines=", r.lineCount,
       " fmt=", fmt.describe.replace(" ", "_")

proc caseSave(path: string) =
  ## saveFile of the loaded text to a temp file next to the input (fsync included).
  let (r, fmt) = loadFile(path)
  let outp = path & ".bench-save"
  let t0 = now()
  saveFile(outp, r, fmt)
  let dt = now() - t0
  removeFile(outp)
  echo "save time=", dt, " rss_kb=", maxRssKb(), " bytes=", r.len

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

# ------------------------------------------------------------------ Document cases

proc caseDocEdits(path: string, n: int) =
  ## Like `edits`, through Document (undo steps, an anchor and a listener):
  ## N inserts at (500000, 0), each its own step; then N undos and N redos.
  let base = fromFile(path)
  var tEdit, tAll: seq[float]
  for rep in 0 ..< 5:
    let d = newDocument(base)
    let mark = d.anchor((600_000, 3))
    var heard = 0
    discard d.addListener(proc (e: Edit, stop: Pos) = inc heard)
    let t0 = now()
    for i in 0 ..< n: d.insert((500_000, 0), "x", cursor = some((500_000, 0)))
    let t1 = now()
    for i in 0 ..< n: discard d.undo()
    for i in 0 ..< n: discard d.redo()
    let t2 = now()
    doAssert d[500_000].startsWith(repeat('x', n)) and mark.pos == (600_000, 3)
    doAssert heard == 3 * n
    tEdit.add t1 - t0
    tAll.add t2 - t0
  echo "docedits n=", n, " edit=", median(tEdit), " all=", median(tAll)

proc caseDocTyping(path: string) =
  ## `typing` through Document: one insert session (one undo step), 50 lines
  ## fetched per key.
  let d = newDocument(fromFile(path))
  var row = 500_000
  var col = 10
  const keys = 10_000
  var lat: seq[float]
  d.begin(cursor = some((row, col)))
  let t0 = now()
  for i in 0 ..< keys:
    let k0 = now()
    if i mod 60 == 59:
      d.insert((row, col), "\n"); inc row; col = 0
    else:
      d.insert((row, col), "y"); inc col
    var bytes = 0
    for vr in row - 25 ..< row + 25: bytes += d[vr].len
    doAssert bytes > 0
    lat.add now() - k0
  let total = now() - t0
  discard d.commit()
  doAssert d.current.edits.len == 1      # typing coalesced into one edit
  lat.sort
  echo "doctyping keys=", keys, " perkey=", total / keys, " p50=", lat[lat.len div 2],
       " p99=", lat[lat.len * 99 div 100], " max=", lat[^1]

proc caseDocSubst(path: string) =
  ## :%s/foo/bar/g the way Void does it: find the lines, replace them as one
  ## LineBlock step. Then undo and redo it.
  let base = fromFile(path)
  var ts, tu, tr: seq[float]
  var count = 0
  for rep in 0 ..< 5:
    let d = newDocument(base)
    let t0 = now()
    var rows: seq[int]
    var texts: seq[string]
    var row = 0
    for ln in d.lines:
      if ln.contains("foo"):
        rows.add row
        texts.add ln.replace("foo", "bar")
      inc row
    count = d.replaceLines(rows, texts)
    let t1 = now()
    discard d.undo()
    let t2 = now()
    discard d.redo()
    let t3 = now()
    ts.add t1 - t0; tu.add t2 - t1; tr.add t3 - t2
    doAssert d[rows[0]].contains("bar")
  echo "docsubst lines=", count, " time=", median(ts), " undo=", median(tu), " redo=", median(tr)

proc caseSearch(path: string) =
  ## SearchState.findAll over the whole document: literal, regex, \<word\>,
  ## caseless; and findNext from the top for a pattern near the end.
  let d = newDocument(fromFile(path))
  var line = "search"
  for (name, q, ic) in [("literal", "ipsum", false), ("regex", r"\bip\w+m\b", false),
                        ("word", r"\<ipsum\>", false), ("caseless", "ipsum", true),
                        ("none", "zzzq", false)]:
    let s = newSearchState(ignorecase = ic)
    var ts: seq[float]
    for rep in 0 ..< 5:
      let t0 = now()
      s.findAll(d, q)
      ts.add now() - t0
    line.add " " & name & "=" & $median(ts) & " (" & $s.matches.len & ")"
  echo line

proc caseSubst(path: string) =
  ## :%s/foo/bar/g through SearchState.substitute (literal fast path), and a
  ## regex substitute with a group; each on a fresh document.
  let base = fromFile(path)
  var line = "subst"
  for (name, q, repl) in [("literal", "foo", "bar"), ("regex", r"f(o+)", r"b\1r")]:
    var ts: seq[float]
    var n = 0
    for rep in 0 ..< 5:
      let d = newDocument(base)
      let s = newSearchState()
      let t0 = now()
      n = s.substitute(d, q, repl)
      ts.add now() - t0
    line.add " " & name & "=" & $median(ts) & " (" & $n & ")"
  echo line

proc caseDocHistory(path: string) =
  ## 100k random single-char inserts, each its own undo step (maxUndo off):
  ## memory per step; then undo all.
  let d = newDocument(fromFile(path), maxUndo = 0)
  let line = d[12345]
  let rss0 = maxRssKb()
  var rng = initRand(3)
  let lines = d.len
  let t0 = now()
  for i in 0 ..< 100_000:
    let row = rng.rand(lines - 2)
    d.insert((row, min(rng.rand(40), d.lineLen(row))), "x")
  let t1 = now()
  let rss1 = maxRssKb()
  while d.undo().isSome: discard
  let t2 = now()
  doAssert d[12345] == line
  echo "dochistory edits=100000 time=", t1 - t0, " undo_all=", t2 - t1, " rss_before_kb=", rss0,
       " rss_after_kb=", rss1, " bytes_per_step=", (rss1 - rss0) * 1024 div 100_000

proc perCall(name: string, n: int, body: proc (i: int)) =
  var lat: seq[float]
  for i in 0 ..< n:
    let t = now()
    body(i)
    lat.add now() - t
  lat.sort
  echo "  ", name.alignLeft(22), " p50=", formatFloat(lat[lat.len div 2] * 1e6, ffDecimal, 2),
       " us  p99=", formatFloat(lat[lat.len * 99 div 100] * 1e6, ffDecimal, 2), " us"

proc caseMotions(path: string) =
  ## One motion per "key" at random rows of the big file, a fresh line cache
  ## each time (as the editor will use them), plus long jumps.
  let d = newDocument(fromFile(path))
  var rng = initRand(7)
  var rows: seq[int]
  for i in 0 ..< 20_000: rows.add rng.rand(d.bottom - 1)
  echo "motions lines=", d.len
  for name in ["word_forward", "word_backward", "word_end", "down", "line_end",
               "find_char_forward", "match_pair"]:
    let m = motionNamed(name)
    perCall(name, rows.len, proc (i: int) =
      var c = initLineCache(d)
      discard m(c, cursorAt((rows[i], 7)), initContext(ch = "o")))
  for (name, n) in [("word_forward", 100_000), ("word_backward", 100_000)]:
    let m = motionNamed(name)
    let count = n
    perCall(name & " x" & $count, 20, proc (i: int) =
      var c = initLineCache(d)
      discard m(c, cursorAt((500_000, 0)), initContext(count = count)))
  # % over a block spanning 100k lines (no brackets inside)
  var lines = @["{"]
  for i in 0 ..< 100_000: lines.add "    lorem ipsum dolor sit amet"
  lines.add "}"
  let blk = newDocument(lines)
  perCall("match_pair 100k lines", 20, proc (i: int) =
    var c = initLineCache(blk)
    doAssert c.matchPair(cursorAt((0, 0)), initContext()).get.pos == (100_001, 0))

proc caseTextObjects(path: string) =
  ## Per key on the big file for the objects that stay on the line; the
  ## others scan until they find a boundary, which in this file (no ".",
  ## brackets or blank lines) is the whole file: timed 3x as the worst case,
  ## then per key on a prose/code document with normal boundaries.
  let d = newDocument(fromFile(path))
  var rng = initRand(7)
  var pos: seq[Pos]
  for i in 0 ..< 20_000: pos.add (rng.rand(d.bottom - 1), rng.rand(40))
  echo "textobjects lines=", d.len
  for name in ["word", "WORD", "double_quote"]:
    let o = textObjectNamed(name)
    perCall(name, pos.len, proc (i: int) =
      var c = initLineCache(d)
      discard o(c, pos[i], 1, true, none(Selection)))
  for name in ["sentence", "paragraph", "paren", "tag"]:
    let o = textObjectNamed(name)
    perCall(name & " (whole file)", 3, proc (i: int) =
      var c = initLineCache(d)
      discard o(c, pos[i], 1, true, none(Selection)))
  var lines: seq[string]
  for i in 0 ..< 20_000:
    lines.add "This is sentence " & $i & ". It has (some words, [nested]) here!"
    lines.add "    call(f(x), \"text\") <b>bold " & $i & "</b> and more."
    if i mod 3 == 2: lines.add ""
  let prose = newDocument(lines)
  var ppos: seq[Pos]
  for i in 0 ..< 20_000:
    let r = rng.rand(prose.bottom - 1)
    ppos.add (r, rng.rand(max(prose.lineLen(r) - 1, 0)))
  echo "textobjects prose/code lines=", prose.len
  for name in ["sentence", "paragraph"]:
    let o = textObjectNamed(name)
    perCall(name, ppos.len, proc (i: int) =
      var c = initLineCache(prose)
      discard o(c, ppos[i], 1, true, none(Selection)))
  # outside any parens, i( scans back to the top of the file (Vim and the
  # Python spec do too): 200 keys, not 20000
  let paren = textObjectNamed("paren")
  perCall("paren", 200, proc (i: int) =
    var c = initLineCache(prose)
    discard paren(c, ppos[i], 1, true, none(Selection)))

proc caseWidth(path: string) =
  ## displayWidth / xToCol over every line, ASCII and CJK.
  let d = newDocument(fromFile(path))
  var lines: seq[string]
  for ln in d.lines: lines.add ln
  var cjk: seq[string]
  for i in 0 ..< 100_000: cjk.add "中文テキスト\tmixed é width 한국어 " & $i
  for (name, ls) in [("ascii", lines), ("cjk+tab", cjk)]:
    var bytes = 0
    for l in ls: bytes += l.len
    var acc = 0
    let t0 = now()
    for l in ls: acc += displayWidth(l, 8)
    let t1 = now()
    for l in ls: acc += xToCol(l, 30, 8)
    let t2 = now()
    doAssert acc > 0
    echo "width ", name, " lines=", ls.len, " width_total=", t1 - t0, " (",
         formatFloat(bytes.float / (t1 - t0) / 1e9, ffDecimal, 2), " GB/s) xToCol_total=", t2 - t1

proc caseSyntax(path: string) =
  ## Highlighter on a Python file repeated to 1M lines: lex everything from
  ## the top, then per key (insert at row 500k + tokens of a 50-line view),
  ## then far jumps after an edit at the top (resync + 50 lines).
  let src = readFile(path).splitLines
  var lines: seq[string]
  while lines.len < 1_000_000: lines.add src
  lines.setLen(1_000_000)
  var bytes = 0
  for l in lines: bytes += l.len + 1
  let d = newDocument(lines)
  lines = @[]
  let h = newHighlighter(d, langPython)
  var toks: seq[Token]
  var n = 0
  let t0 = now()
  for r in 0 ..< d.len:
    h.tokens(r, toks)
    n += toks.len
  let t1 = now()
  echo "syntax lines=", d.len, " tokens=", n, " lex_all=", t1 - t0, " (",
       formatFloat(bytes.float / (t1 - t0) / 1e6, ffDecimal, 1), " MB/s)"
  perCall("key + 50 lines", 2000, proc (i: int) =
    d.insert((500_000, 0), "x")
    for r in 500_000 ..< 500_050: h.tokens(r, toks))
  var rng = initRand(3)
  perCall("far jump + 50 lines", 2000, proc (i: int) =
    d.insert((0, 0), "x")
    let r = rng.rand(10_000 .. 900_000)
    for k in r ..< r + 50: h.tokens(k, toks))

proc caseFuzzy() =
  ## File-finder queries over 200k synthetic paths (a big monorepo).
  const words = ["src", "core", "editor", "motions", "test", "util", "render", "buffer",
                 "view", "lsp", "client", "server", "config", "plugin", "agent", "syntax"]
  var rng = initRand(5)
  var paths: seq[string]
  for i in 0 ..< 200_000:
    var p = ""
    for k in 0 ..< rng.rand(1 .. 4): p.add words[rng.rand(words.high)] & "/"
    p.add words[rng.rand(words.high)] & "_" & $rng.rand(999) & [".nim", ".py", ".rs"][rng.rand(2)]
    paths.add p
  echo "fuzzy paths=", paths.len
  for q in ["e", "ed", "edmo", "srcedmot", "cfgplg12", "zzzz", "Editor"]:
    let t0 = now()
    let hits = fuzzyFilter(q, paths)
    echo "  ", q.alignLeft(10), " hits=", ($hits.len).alignLeft(7), " time=",
         formatFloat((now() - t0) * 1e3, ffDecimal, 1), " ms"

proc caseDiff(path: string) =
  ## Diff the file against a copy with 1000 scattered edits (git gutter after
  ## a session), and two unrelated 100k-line files (worst case, budget).
  let d = newDocument(fromFile(path))
  var a: seq[string]
  for l in d.lines: a.add l
  var b = a
  var rng = initRand(4)
  for k in 0 ..< 1000:
    let p = rng.rand(b.high)
    case rng.rand(2)
    of 0: b[p] = "changed " & $k
    of 1: b.insert("new " & $k, p)
    else: b.delete(p)
  echo "diff lines=", a.len
  for algo in DiffAlgorithm:
    let t0 = now()
    let hs = diff(a, b, algo)
    echo "  ", ($algo).alignLeft(11), " 1000 edits: hunks=", hs.len, " time=",
         formatFloat((now() - t0) * 1e3, ffDecimal, 1), " ms"
  var x, y: seq[string]
  for i in 0 ..< 100_000:
    x.add "x" & $rng.rand(1_000_000)
    y.add "y" & $rng.rand(1_000_000)
  for i in countup(0, 99_999, 7): y[i] = x[i]      # a few common lines
  for algo in DiffAlgorithm:
    let t0 = now()
    let hs = diff(x, y, algo)
    echo "  ", ($algo).alignLeft(11), " unrelated 100k: hunks=", hs.len, " time=",
         formatFloat((now() - t0) * 1e3, ffDecimal, 1), " ms"

proc caseEditor(path: string) =
  ## Keys through the whole Editor (mode layer, keymap trie, operators,
  ## registers, undo steps, ".") at row 500k of the big file. Per key, plus
  ## 50 lines fetched as a frame would (compare: spike 21.5 us for typing +
  ## fetch, Python app ~52 us per key + frame).
  let ed = newEditor()
  ed.addTab(newTab(newDocument(fromFile(path))))
  ed.cursor.pos = (500_000, 5)
  echo "editor lines=", ed.doc.len
  proc frame() =
    let row = ed.cursor.row
    var bytes = 0
    for vr in max(row - 25, 0) ..< min(row + 25, ed.doc.len): bytes += ed.doc[vr].len
    doAssert bytes >= 0
  proc keys(name, notation: string, reps: int) =
    let ks = parseKeys(notation)
    var lat: seq[float]
    for _ in 0 ..< reps:
      for k in ks:
        let t = now()
        ed.handleKey(k)
        frame()
        lat.add now() - t
    lat.sort
    echo "  ", name.alignLeft(26), " keys=", lat.len, " p50=",
         formatFloat(lat[lat.len div 2] * 1e6, ffDecimal, 2), " us  p99=",
         formatFloat(lat[lat.len * 99 div 100] * 1e6, ffDecimal, 2), " us  max=",
         formatFloat(lat[^1] * 1e6, ffDecimal, 1), " us"
  keys("typing (insert mode)", "i" & "lorem ipsum ".repeat(400) & "<Esc>", 1)
  keys("typing with <CR> + indent", "o" & "x = 1:<CR>y<CR>".repeat(200) & "<Esc>", 1)
  keys("motions j k w b e $ 0", "jjkkwwbbee$0", 500)
  keys("x u", "xu", 1000)
  keys("dd p (linewise)", "ddp", 500)
  keys("ciw + text + . repeat", "ciwfoo<Esc>w.w.", 200)
  keys("diw dd u u", "diwdduu", 300)
  keys("visual Vjjd u", "Vjjdu", 300)
  keys("f/t/; motions", "fo;;tl,", 500)
  ed.cursor.pos = (500_000, 0)
  keys("/ipsum<CR> then n", "/ipsum<CR>nnnn", 20)
  keys(":s on one line + u", ":s/o/0/g<CR>u", 100)
  echo "  rss_mb before :%s=", maxRssKb() div 1024
  var t = now()
  ed.feed(":%s/ipsum/IPSUM/g<CR>")
  echo "  :%s/ipsum/IPSUM/g (whole file) ", formatFloat(now() - t, ffDecimal, 3), " s"
  t = now()
  ed.feed("u")
  echo "  u (undo it)                    ", formatFloat(now() - t, ffDecimal, 3), " s"
  echo "  rss_mb=", maxRssKb() div 1024

when isMainModule:
  let args = commandLineParams()
  let (c, path) = (args[0], if args.len > 1: args[1] else: "")
  case c
  of "load": caseLoad(path)
  of "open": caseOpen(path)
  of "save": caseSave(path)
  of "edits": caseEdits(path, 200)
  of "typing": caseTyping(path)
  of "random": caseRandom(path, 1_000_000)
  of "getline": caseGetline(path, 1_000_000)
  of "replace": caseReplace(path)
  of "find": caseFind(path)
  of "snapshot": caseSnapshot(path)
  of "history": caseHistory(path)
  of "docedits": caseDocEdits(path, 200)
  of "doctyping": caseDocTyping(path)
  of "docsubst": caseDocSubst(path)
  of "dochistory": caseDocHistory(path)
  of "search": caseSearch(path)
  of "subst": caseSubst(path)
  of "motions": caseMotions(path)
  of "textobjects": caseTextObjects(path)
  of "width": caseWidth(path)
  of "syntax": caseSyntax(path)
  of "fuzzy": caseFuzzy()
  of "diff": caseDiff(path)
  of "editor": caseEditor(path)
  else: quit "unknown case " & c

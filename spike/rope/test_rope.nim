## Property tests: rope + changeset against a plain string model.
## nim c -r -d:LeafMax=16 -d:MaxKids=4 test_rope.nim   (tiny nodes = deep trees)

import std/[random, unittest, strutils, unicode, os]
import rope, changeset

const Alphabet = ["a", "b", "c", "\n", "é", "€", "𝄞", "xyz", "\n\n", " "]

proc randText(rng: var Rand, maxPieces: int): string =
  for _ in 0 ..< rng.rand(maxPieces):
    result.add rng.sample(Alphabet)

proc runeOffsets(s: string): seq[int] =
  ## byte offset of each code point, plus len at the end
  var i = 0
  while i < s.len:
    result.add i
    i += runeLenAt(s, i)
  result.add s.len

proc charLenStr(s: string): int = s.runeLen

proc modelSlice(s: string, c0, c1: int): string =
  let offs = runeOffsets(s)
  s[offs[c0] ..< offs[c1]]

proc modelReplace(s: string, c0, c1: int, t: string): string =
  let offs = runeOffsets(s)
  s[0 ..< offs[c0]] & t & s[offs[c1] .. ^1]

proc modelPos(s: string, c: int): (int, int) =
  let head = modelSlice(s, 0, c)
  let row = head.count('\n')
  let lastNl = head.rfind('\n')
  let col = if lastNl < 0: head.runeLen else: head[lastNl+1 .. ^1].runeLen
  (row, col)

proc checkAgainst(r: Rope, s: string) =
  discard r.check()
  check $r == s
  check r.len == s.len
  check r.charLen == s.charLenStr
  let lines = s.split('\n')
  check r.lineCount == lines.len
  for i, ln in lines:
    check r.line(i) == ln
  # metric round trips at every code point
  let offs = runeOffsets(s)
  for c in 0 ..< offs.len:
    check r.charToByte(c) == offs[c]
    check r.byteToChar(offs[c]) == c
    let (row, col) = r.charToPos(c)
    check (row, col) == modelPos(s, c)
    check r.posToChar(row, col) == c

suite "rope":
  test "SWAR summarize == byte-by-byte reference":
    proc naive(s: string): Summary =
      result.bytes = s.len
      var astral = 0
      for c in s:
        let b = uint8(c)
        if c == '\n': inc result.lines
        if (b and 0xC0) != 0x80: inc result.chars
        if b >= 0xF0: inc astral
      result.utf16 = result.chars + astral
    var rng = initRand(99)
    for round in 0 ..< 3000:
      var s = newString(rng.rand(40))
      for i in 0 ..< s.len: s[i] = char(rng.rand(255))
      if rng.rand(2) == 0:               # bias toward the interesting bytes
        for i in 0 ..< s.len:
          if rng.rand(3) == 0: s[i] = rng.sample(['\n', '\x80', '\xBF', '\xC0', '\xF0', '\xFF', '\x0B', '\x09'])
      for off in 0 .. min(7, s.len):     # every alignment
        check summarize(s.toOpenArray(off, s.high)) == naive(s[off .. ^1])

  test "empty and small":
    let e = fromString("")
    checkAgainst(e, "")
    checkAgainst(fromString("a\nb"), "a\nb")
    checkAgainst(fromString("\n"), "\n")

  test "build from big text":
    var rng = initRand(7)
    var s = ""
    for _ in 0 ..< 3000: s.add rng.sample(Alphabet)
    let r = fromString(s)
    checkAgainst(r, s)
    let st = r.check()
    check st.underfullLeaves == 0

  test "fromFile streams and matches":
    var rng = initRand(9)
    var s = ""
    for _ in 0 ..< 20000: s.add rng.sample(Alphabet)
    let path = "rope_test_file.tmp"
    writeFile(path, s)
    let r = fromFile(path)
    checkAgainst(r, s)
    removeFile(path)

  test "random replaces vs model; snapshots stay intact":
    var rng = initRand(42)
    for round in 0 ..< 30:
      var s = randText(rng, 200)
      var r = fromString(s)
      var history: seq[(Rope, string)]
      for step in 0 ..< 120:
        let n = s.charLenStr
        let c0 = rng.rand(n)
        let c1 = min(n, c0 + (if rng.rand(3) == 0: rng.rand(n) else: rng.rand(4)))
        let t = randText(rng, if rng.rand(10) == 0: 80 else: 3)
        history.add (r, s)
        r = r.replace(r.charToByte(c0), r.charToByte(c1), t)
        s = modelReplace(s, c0, c1, t)
        discard r.check()
        check $r == s
      checkAgainst(r, s)
      for (old, olds) in history:       # persistence: every old version unchanged
        check $old == olds

  test "split/join keep shape healthy under long typing":
    var r = fromString("")
    var s = ""
    var rng = initRand(3)
    for i in 0 ..< 5000:
      let c = rng.rand(s.charLenStr)
      let t = rng.sample(Alphabet)
      r = r.replace(r.charToByte(c), r.charToByte(c), t)
      s = modelReplace(s, c, c, t)
    checkAgainst(r, s)
    let st = r.check()
    echo "  shape after 5000 random inserts: ", st

suite "changeset":
  proc randEdits(rng: var Rand, n: int): seq[CharEdit] =
    var pos = 0
    while pos <= n and rng.rand(4) != 0:
      let start = pos + rng.rand(max(0, min(5, n - pos)))
      if start > n: break
      let stop = min(n, start + rng.rand(3))
      result.add CharEdit(start: start, stop: stop, text: randText(rng, 2))
      pos = stop + 1
      if pos > n: break

  test "apply (per edit and linear) == model; invert restores":
    var rng = initRand(11)
    for round in 0 ..< 400:
      let s = randText(rng, 60)
      let r = fromString(s)
      let n = s.charLenStr
      let edits = randEdits(rng, n)
      let cs = fromEdits(n, edits)
      var want = s
      for i in countdown(edits.high, 0):
        want = modelReplace(want, edits[i].start, edits[i].stop, edits[i].text)
      check cs.lenAfter == want.charLenStr
      let a = r.apply(cs)
      check $a == want
      discard a.check()
      # force the linear path too
      var big = cs
      while big.ops.len <= BulkOps: big.ops.add Op(kind: opRetain, n: 0)
      let b = r.apply(big)
      check $b == want
      discard b.check()
      let inv = cs.invert(r)
      check $a.apply(inv) == s
      check $r == s                       # old version untouched

  test "linear apply on a large text (substitute-like)":
    var s = ""
    for i in 0 ..< 3000: s.add "line " & $i & " foo bar\n"
    let r = fromString(s)
    var edits: seq[CharEdit]
    var idx = s.find("foo")
    while idx >= 0:
      edits.add CharEdit(start: idx, stop: idx + 3, text: "quux")   # ASCII: bytes == chars
      idx = s.find("foo", idx + 3)
    let cs = fromEdits(s.len, edits)
    let a = r.apply(cs)
    check $a == s.replace("foo", "quux")
    let st = a.check()
    check st.underfullLeaves == 0

  test "mapPos vs brute force":
    var rng = initRand(5)
    for round in 0 ..< 300:
      let s = randText(rng, 30)
      let n = s.charLenStr
      let edits = randEdits(rng, n)
      let cs = fromEdits(n, edits)
      for p in 0 .. n:
        # brute force: walk the edits
        var shift = 0
        var expL, expR = -1
        for e in edits:
          let ins = e.text.charLenStr
          if p < e.start: break
          if p == e.start and e.stop == e.start:
            expL = p + shift; expR = p + shift + ins; break
          if p == e.start:
            expL = p + shift; expR = p + shift + ins
            if e.stop > e.start: expR = p + shift   # inside deletion start: deleted -> start
            break
          if p < e.stop:
            expL = e.start + shift; expR = e.start + shift; break
          shift += ins - (e.stop - e.start)
        if expL < 0:
          expL = p + shift; expR = p + shift
        check cs.mapPos(p, biasLeft) == expL
        check cs.mapPos(p, biasRight) == expR
      var ps = newSeq[int](n + 1)
      for i in 0 .. n: ps[i] = i
      cs.mapSorted(ps, biasRight)
      for i in 0 .. n: check ps[i] == cs.mapPos(i, biasRight)
      # shape inverse maps back positions outside changes
      let back = cs.invertShape()
      check back.lenBefore == cs.lenAfter and back.lenAfter == cs.lenBefore

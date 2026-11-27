## Rope property tests against a plain string model.
## Run at the real sizes and at -d:LeafMax=16 -d:MaxKids=4 (deep trees).

import std/[random, strutils, unicode, os]
import unittest2
import voidcore/rope
import ./model

proc checkAgainst(r: Rope, s: string) =
  discard r.check()
  check $r == s
  check r.len == s.len
  check r.charLen == s.charLenStr
  let lines = s.split('\n')
  check r.lineCount == lines.len
  var longest = 0
  for ln in lines: longest = max(longest, ln.runeLen)
  check r.longestLine == longest
  var i = 0
  for ln in r.lines:
    check ln == lines[i]
    inc i
  check i == lines.len
  var c = 0
  for row, ln in lines:
    check r.line(row) == ln
    var buf = "<"
    r.addLine(row, buf)
    check buf == "<" & ln
    check r.lineLen(row) == ln.runeLen
    check r.lineToChar(row) == c
    c += ln.runeLen + 1
  # metric round trips at every code point
  let offs = runeOffsets(s)
  for c in 0 ..< offs.len:
    check r.charToByte(c) == offs[c]
    check r.byteToChar(offs[c]) == c
    let (row, col) = r.charToPos(c)
    check (row, col) == modelPos(s, c)
    check r.posToChar(row, col) == c
    check r.posToByte(row, col) == offs[c]

suite "summary":
  test "SWAR summarize == byte-by-byte reference":
    proc naive(s: string): Summary =
      result.bytes = s.len
      var astral = 0
      var cur = 0
      var seenNl = false
      for c in s:
        let b = uint8(c)
        if c == '\n':
          inc result.lines
          if not seenNl: result.first = cur
          seenNl = true
          result.longest = max(result.longest, cur)
          cur = 0
        elif (b and 0xC0) != 0x80:
          inc cur
        if (b and 0xC0) != 0x80: inc result.chars
        if b >= 0xF0: inc astral
      result.utf16 = result.chars + astral
      if not seenNl: result.first = cur
      result.last = cur
      result.longest = max(result.longest, cur)
    var rng = initRand(99)
    for round in 0 ..< 3000:
      var s = newString(rng.rand(40))
      for i in 0 ..< s.len: s[i] = char(rng.rand(255))
      if rng.rand(2) == 0:               # bias toward the interesting bytes
        for i in 0 ..< s.len:
          if rng.rand(3) == 0: s[i] = rng.sample(['\n', '\x80', '\xBF', '\xC0', '\xF0', '\xFF', '\x0B', '\x09'])
      for off in 0 .. min(7, s.len):     # every alignment
        check summarize(s.toOpenArray(off, s.high)) == naive(s[off .. ^1])

  test "summary is a monoid over concatenation":
    var rng = initRand(17)
    for round in 0 ..< 2000:
      let a = randText(rng, 8)
      let b = randText(rng, 8)
      check summarize(a) + summarize(b) == summarize(a & b)
      check Summary() + summarize(a) == summarize(a)
      check summarize(a) + Summary() == summarize(a)

suite "rope":
  test "empty and small":
    checkAgainst(fromString(""), "")
    checkAgainst(fromString("a\nb"), "a\nb")
    checkAgainst(fromString("\n"), "\n")
    checkAgainst(fromString("é\n𝄞x\n"), "é\n𝄞x\n")

  test "build from big text":
    var rng = initRand(7)
    var s = ""
    for _ in 0 ..< 3000: s.add rng.sample(Alphabet)
    let r = fromString(s)
    checkAgainst(r, s)
    check r.check().underfullLeaves == 0

  test "builder in random pieces == fromString":
    var rng = initRand(8)
    for round in 0 ..< 50:
      var s = ""
      var b: RopeBuilder
      for _ in 0 ..< rng.rand(200):
        let t = randText(rng, 30)
        s.add t
        b.add t
      checkAgainst(b.finish(), s)

  test "fromFile streams and matches":
    var rng = initRand(9)
    var s = ""
    for _ in 0 ..< 20000: s.add rng.sample(Alphabet)
    let path = getTempDir() / "voidcore_rope_test.tmp"
    writeFile(path, s)
    defer: removeFile(path)
    checkAgainst(fromFile(path), s)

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
        check r.longestLine == summarize(s).longest
      checkAgainst(r, s)
      for (old, olds) in history:       # persistence: every old version unchanged
        check $old == olds

  test "concat and sliceRope":
    var rng = initRand(21)
    for round in 0 ..< 200:
      let a = randText(rng, 120)
      let b = randText(rng, 120)
      checkAgainst(fromString(a) & fromString(b), a & b)
      let s = a & b
      let offs = runeOffsets(s)
      let i = rng.rand(offs.high)
      let j = i + rng.rand(offs.high - i)
      checkAgainst(fromString(s).sliceRope(offs[i], offs[j]), s[offs[i] ..< offs[j]])

  test "posToByte past the leaf where the line starts":
    # long lines cross leaves: the fallback path must agree
    var s = ""
    for i in 0 ..< 50: s.add repeat("é𝄞ab", 100 + i) & "\n"
    let r = fromString(s)
    let lines = s.split('\n')
    for row, ln in lines:
      let base = runeOffsets(s)[r.lineToChar(row)]
      let lo = runeOffsets(ln)
      for col in [0, min(1, lo.high), lo.high div 2, lo.high]:
        check r.posToByte(row, col) == base + lo[col]

  test "split/join keep shape healthy under long typing":
    var r = fromString("")
    var s = ""
    var rng = initRand(3)
    for i in 0 ..< 5000:
      let c = rng.rand(s.charLenStr)
      let t = rng.sample(Alphabet)
      r = r.insert(r.charToByte(c), t)
      s = modelReplace(s, c, c, t)
    checkAgainst(r, s)
    let st = r.check()
    check st.leaves > 0

  test "linesAt and replaceLines (per-row and one-pass) match a model":
    var rng = initRand(17)
    for round in 0 ..< 300:
      let n = 1 + rng.rand(400)
      var lines = newSeq[string](n)
      for i in 0 ..< n: lines[i] = randText(rng, 6).replace("\n", "")
      let r = fromString(lines.join("\n"))
      var rows: seq[int]
      var texts: seq[string]
      let p = [0.01, 0.2, 0.9, 1.0][rng.rand(3)]
      for i in 0 ..< n:
        if rng.rand(1.0) < p or (i == n - 1 and rng.rand(1) == 0):
          rows.add i
          texts.add randText(rng, 4).replace("\n", "")
      var want: seq[string]
      for row in rows: want.add lines[row]
      check r.linesAt(rows) == want
      var expected = lines
      for k, row in rows: expected[row] = texts[k]
      checkAgainst(r.replaceLines(rows, texts), expected.join("\n"))

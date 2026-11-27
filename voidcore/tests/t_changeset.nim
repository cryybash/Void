## Changeset property tests: apply, invert, compose, transform, mapping.

import std/[random, strutils]
import unittest2
import voidcore/[rope, changeset]
import ./model

proc randEdits(rng: var Rand, n: int): seq[CharEdit] =
  var pos = 0
  while pos <= n and rng.rand(4) != 0:
    let start = pos + rng.rand(max(0, min(5, n - pos)))
    if start > n: break
    let stop = min(n, start + rng.rand(3))
    result.add CharEdit(start: start, stop: stop, text: randText(rng, 2))
    pos = stop + 1
    if pos > n: break

proc modelApply(s: string, edits: openArray[CharEdit]): string =
  result = s
  for i in countdown(edits.high, 0):
    result = modelReplace(result, edits[i].start, edits[i].stop, edits[i].text)

proc applyStr(s: string, cs: ChangeSet): string = $fromString(s).apply(cs)

proc normalForm(cs: ChangeSet): bool =
  ## no empty ops, no equal neighbours, no insert directly before a delete
  for i, op in cs.ops:
    if op.n == 0 and op.tlen == 0: return false
    if i > 0:
      if cs.ops[i-1].kind == op.kind: return false
      if cs.ops[i-1].kind == opInsert and op.kind == opDelete: return false
  true

suite "changeset":
  test "apply (per edit and linear) == model; invert restores":
    var rng = initRand(11)
    for round in 0 ..< 400:
      let s = randText(rng, 60)
      let r = fromString(s)
      let n = s.charLenStr
      let edits = randEdits(rng, n)
      let cs = fromEdits(n, edits)
      check normalForm(cs)
      let want = modelApply(s, edits)
      check cs.lenAfter == want.charLenStr
      let a = r.apply(cs)
      check $a == want
      discard a.check()
      var big = cs                         # force the linear path too
      while big.ops.len <= BulkOps: big.ops.add Op(kind: opRetain, n: 0)
      let b = r.apply(big)
      check $b == want
      discard b.check()
      let inv = cs.invert(r)
      check $a.apply(inv) == s
      check $r == s                        # old version untouched
      var back: seq[CharEdit]              # edits iterator round-trips
      for e in cs.edits: back.add e
      check $r.apply(fromEdits(n, back)) == want

  test "linear apply on a large text (substitute-like)":
    var s = ""
    for i in 0 ..< 3000: s.add "line " & $i & " foo bar\n"
    let r = fromString(s)
    var edits: seq[CharEdit]
    var idx = s.find("foo")
    while idx >= 0:
      edits.add CharEdit(start: idx, stop: idx + 3, text: "quux")   # ASCII: bytes == chars
      idx = s.find("foo", idx + 3)
    let a = r.apply(fromEdits(s.len, edits))
    check $a == s.replace("foo", "quux")
    check a.check().underfullLeaves == 0

  test "identity":
    check identity(5).isIdentity
    check not single(5, 1, 2, "").isIdentity
    check applyStr("hello", identity(5)) == "hello"

  test "compose == applying one after the other":
    var rng = initRand(13)
    for round in 0 ..< 1000:
      let s = randText(rng, 40)
      let a = fromEdits(s.charLenStr, randEdits(rng, s.charLenStr))
      let mid = applyStr(s, a)
      let b = fromEdits(mid.charLenStr, randEdits(rng, mid.charLenStr))
      let ab = a.compose(b)
      check normalForm(ab)
      check ab.lenBefore == a.lenBefore and ab.lenAfter == b.lenAfter
      check applyStr(s, ab) == applyStr(mid, b)
      # composing with the inverse gives back the original text
      let undo = a.compose(a.invert(fromString(s)))
      check applyStr(s, undo) == s

  test "compose is associative":
    var rng = initRand(14)
    for round in 0 ..< 500:
      let s = randText(rng, 30)
      let a = fromEdits(s.charLenStr, randEdits(rng, s.charLenStr))
      let s1 = applyStr(s, a)
      let b = fromEdits(s1.charLenStr, randEdits(rng, s1.charLenStr))
      let s2 = applyStr(s1, b)
      let c = fromEdits(s2.charLenStr, randEdits(rng, s2.charLenStr))
      check applyStr(s, a.compose(b).compose(c)) == applyStr(s, a.compose(b.compose(c)))

  test "transform converges (TP1) and keeps each side's change":
    var rng = initRand(15)
    for round in 0 ..< 1000:
      let s = randText(rng, 40)
      let n = s.charLenStr
      let a = fromEdits(n, randEdits(rng, n))
      let b = fromEdits(n, randEdits(rng, n))
      for aFirst in [true, false]:
        let a2 = transform(a, b, aFirst)
        let b2 = transform(b, a, not aFirst)
        check normalForm(a2) and normalForm(b2)
        check a2.lenBefore == b.lenAfter and b2.lenBefore == a.lenAfter
        let viaB = applyStr(applyStr(s, b), a2)
        let viaA = applyStr(applyStr(s, a), b2)
        check viaB == viaA
        check b.compose(a2).lenAfter == a.compose(b2).lenAfter

  test "transform against an identity is the identity":
    var rng = initRand(16)
    for round in 0 ..< 300:
      let s = randText(rng, 30)
      let n = s.charLenStr
      let a = fromEdits(n, randEdits(rng, n))
      check applyStr(s, transform(a, identity(n), true)) == applyStr(s, a)
      check transform(identity(n), a, true).isIdentity

  test "transform: concurrent inserts at one spot follow aFirst":
    let a = single(4, 2, 2, "A")
    let b = single(4, 2, 2, "B")
    check applyStr(applyStr("abcd", b), transform(a, b, true)) == "abABcd"
    check applyStr(applyStr("abcd", b), transform(a, b, false)) == "abBAcd"

  test "transform: agent edit made against an older version (rebase)":
    # user deletes "the " while an agent replaced "fox" with "cat"
    let s = "the quick fox"
    let user = single(13, 0, 4, "")
    let agent = single(13, 10, 13, "cat")
    let rebased = transform(agent, user, false)
    check applyStr(applyStr(s, user), rebased) == "quick cat"

  test "mapPos vs brute force":
    var rng = initRand(5)
    for round in 0 ..< 300:
      let s = randText(rng, 30)
      let n = s.charLenStr
      let edits = randEdits(rng, n)
      let cs = fromEdits(n, edits)
      for p in 0 .. n:
        var shift = 0
        var expL, expR = -1
        for e in edits:
          let ins = e.text.charLenStr
          if p < e.start: break
          if p == e.start and e.stop == e.start:
            expL = p + shift; expR = p + shift + ins; break
          if p == e.start:
            expL = p + shift; expR = p + shift
            break
          if p < e.stop:
            expL = e.start + shift; expR = e.start + shift; break
          shift += ins - (e.stop - e.start)
        if expL < 0:
          expL = p + shift; expR = p + shift
        check cs.mapPos(p, biasLeft) == expL
        check cs.mapPos(p, biasRight) == expR
      for bias in [biasLeft, biasRight]:
        var ps = newSeq[int](n + 1)
        for i in 0 .. n: ps[i] = i
        cs.mapSorted(ps, bias)
        for i in 0 .. n: check ps[i] == cs.mapPos(i, bias)

  test "mapPos: end of a replaced range goes after the new text":
    let cs = single(6, 2, 4, "XYZ")      # ab[cd]ef -> abXYZef
    check cs.mapPos(4, biasLeft) == 5
    check cs.mapPos(4, biasRight) == 5
    check cs.mapPos(2, biasLeft) == 2
    check cs.mapPos(3, biasRight) == 2   # inside the deletion -> its start

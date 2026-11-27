## Line diff. tests/test_voidcore_diff.py (repo root) checks minimality
## against an LCS table and the unified output against difflib; these are
## readable cases plus applying random diffs back.

import std/random
import unittest2
import voidcore/diff

proc apply(a, b: seq[string], hs: seq[Hunk]): seq[string] =
  var i = 0
  for h in hs:
    result.add a[i ..< h.aStart]
    result.add b[h.bStart ..< h.bEnd]
    i = h.aEnd
  result.add a[i .. ^1]

suite "diff":
  test "basic hunks":
    check diff(@["a", "b", "c"], @["a", "b", "c"]).len == 0
    check diff(@[], @["x"]) == @[Hunk(aStart: 0, aEnd: 0, bStart: 0, bEnd: 1)]
    check diff(@["a", "b", "c", "d"], @["a", "x", "c", "d", "e"]) == @[
      Hunk(aStart: 1, aEnd: 2, bStart: 1, bEnd: 2), Hunk(aStart: 4, aEnd: 4, bStart: 4, bEnd: 5)]

  test "random edits apply back (both algorithms)":
    var rng = initRand(9)
    for round in 0 ..< 300:
      var a: seq[string]
      for i in 0 ..< rng.rand(200): a.add $rng.rand(30)
      var b = a
      for k in 0 ..< rng.rand(10):
        let p = rng.rand(b.len)
        case rng.rand(2)
        of 0: b.insert($rng.rand(40), p)
        of 1:
          if p < b.len: b.delete(p)
        else:
          if p < b.len: b[p] = "x"
      for algo in DiffAlgorithm:
        check apply(a, b, diff(a, b, algo)) == b

  test "budget: still a valid script":
    var a, b: seq[string]
    for i in 0 ..< 3000: a.add $(i * 2)
    for i in 0 ..< 3000: b.add $(i * 3)
    let hs = diff(a, b, maxCost = 500)
    check apply(a, b, hs) == b

  test "unified output":
    let a = @["a", "b", "c"]
    let b = @["a", "B", "c", "d"]
    check unifiedDiff(a, b, diff(a, b), "x", "y") ==
      "--- x\n+++ y\n@@ -1,3 +1,4 @@\n a\n-b\n+B\n c\n+d"
    check unifiedDiff(a, a, diff(a, a)) == ""

  test "chars":
    check diffChars("kitten", "sitting") == @[
      Hunk(aStart: 0, aEnd: 1, bStart: 0, bEnd: 1), Hunk(aStart: 4, aEnd: 5, bStart: 4, bEnd: 5),
      Hunk(aStart: 6, aEnd: 6, bStart: 6, bEnd: 7)]

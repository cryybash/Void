## Fuzzy matcher. tests/test_voidcore_fuzzy.py (repo root) checks scores
## against a brute force over every alignment; these are readable cases.

import unittest2
import voidcore/fuzzy

proc m(pattern, text: string, smart = true): (bool, int, seq[int]) =
  var fm = initFuzzyMatcher(pattern, smart)
  var s: int
  var pos: seq[int]
  let ok = fm.match(text, s, pos)
  (ok, s, pos)

suite "fuzzy":
  test "subsequence or nothing":
    check m("abc", "a_b_c")[0]
    check not m("abc", "acb")[0]
    check not m("abcd", "abc")[0]
    check m("", "anything") == (true, 0, newSeq[int]())

  test "prefers boundaries and runs":
    check m("mot", "void/edit/motions.py")[2] == @[10, 11, 12]
    check m("fb", "foo_bar")[2] == @[0, 4]
    check m("gc", "getColor")[2] == @[0, 3]
    # a consecutive run beats scattered path boundaries
    check m("mot", "void/edit/motions.py")[1] > m("mot", "a/m/o/t")[1]

  test "smart case":
    check not m("Foo", "foo")[0]
    check m("foo", "FOO")[0]
    check m("Foo", "foo", smart = false)[0]
    # the ASCII prefilter must not reject text that folds to ASCII
    check m("k", "\u212A")[0]                # KELVIN SIGN lower-cases to k

  test "filter order":
    # a.nim and tests/a_test.nim tie (start of a path component): shorter first
    let items = ["src/ba.nim", "a.nim", "tests/a_test.nim", "xyz"]
    var order: seq[int]
    for h in fuzzyFilter("a", items): order.add h.index
    check order == @[1, 2, 0]

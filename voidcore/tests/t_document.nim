## Document: the edit API, changesets, the undo tree and anchors.
## Ports tests/test_document.py; the differential test (tests/test_voidcore_doc.py
## at the repo root) runs random sessions against the Python Document too.

import std/[algorithm, random, sequtils, strutils, unicode]
import unittest2
import voidcore/[rope, document]
import ./model

proc doc(text: string): Document = newDocument(text)

proc lines(d: Document): seq[string] =
  for ln in d.lines: result.add ln

suite "document: editing":
  test "insert returns end position":
    let d = doc("abc")
    check d.insert((0, 1), "XY") == (0, 3)
    check d.text == "aXYbc"

  test "insert multiline":
    let d = doc("abc")
    check d.insert((0, 1), "1\n22\n3") == (2, 1)
    check d.lines == @["a1", "22", "3bc"]

  test "code points, not bytes":
    let d = doc("é€𝄞x")
    check d.insert((0, 3), "ü") == (0, 4)
    check d.lineLen(0) == 5
    check d.delete((0, 1), (0, 3)) == "€𝄞"
    check d.text == "éüx"

  test "delete across lines returns removed text":
    let d = doc("ab\ncd\nef")
    check d.delete((0, 1), (2, 1)) == "b\ncd\ne"
    check d.lines == @["af"]

  test "delete lines middle, end and all":
    let d = doc("a\nb\nc")
    check d.deleteLines(1, 1) == @["b"]
    check d.lines == @["a", "c"]
    d.deleteLines(1, 1)
    check d.lines == @["a"]
    d.deleteLines(0, 0)
    check d.lines == @[""]

  test "insert lines before and append":
    let d = doc("a\nb")
    d.insertLines(1, ["x", "y"])
    check d.lines == @["a", "x", "y", "b"]
    d.insertLines(4, ["z"])
    check d.lines == @["a", "x", "y", "b", "z"]

  test "bad range rejected":
    let d = doc("abc")
    for (s, e) in [((0, 4), (0, 4)), ((1, 0), (1, 0)), ((0, 2), (0, 1))]:
      expect ValueError:
        d.replace(s, e, "x")
    check d.text == "abc" and not d.canUndo

  test "reading helpers":
    let d = newDocument(["ab", "  c", ""])
    check d.len == 3 and d.bottom == 2
    check d[1] == "  c" and d[^1] == ""
    check d.endPos == (2, 0)
    check d.getText((0, 1), (1, 2)) == "b\n  "
    check d.clamp((9, 9)) == (2, 0)
    check d.clamp((-1, 5)) == (0, 2)
    check newDocument(newSeq[string]()).lines == @[""]

suite "document: undo steps":
  test "each apply is one undo step":
    let d = doc("abc")
    d.insert((0, 0), "1")
    d.insert((0, 0), "2")
    check d.text == "21abc"
    d.undo()
    check d.text == "1abc"
    d.undo()
    check d.text == "abc"
    check d.undo().isNone

  test "transaction groups edits":
    let d = doc("abc")
    d.begin(cursor = some((0, 0)))
    d.insert((0, 0), "x")
    d.insert((0, 1), "y")
    d.delete((0, 2), (0, 3))
    d.commit(cursor = some((0, 2)))
    check d.text == "xybc"
    check d.undo() == some((0, 0))
    check d.text == "abc"
    check d.redo() == some((0, 0))     # Vim: redo also goes to where the change started
    check d.text == "xybc"
    check d.current.cursorAfter == some((0, 2))

  test "undo/redo far from the change goes to first non-blank of first changed row":
    let d = doc("a\nb\nc\nd\n  e")
    d.begin(cursor = some((0, 0)))
    d.insert((4, 3), "x")
    d.commit()
    check d.undo() == some((4, 2))
    check d.redo() == some((4, 2))

  test "first non-blank uses Python's whitespace (NBSP, ideographic space)":
    let d = doc("a\nb\nc\n 　\tz")
    d.begin(cursor = some((0, 0)))
    d.insert((3, 4), "x")
    d.commit()
    check d.undo() == some((3, 3))

  test "nested transactions make one step":
    let d = doc("")
    d.begin()
    d.insert((0, 0), "a")
    d.begin()
    d.insert((0, 1), "b")
    d.commit()
    d.insert((0, 2), "c")
    d.commit()
    d.undo()
    check d.text == ""

  test "empty transaction leaves no step and keeps redo":
    let d = doc("a")
    d.insert((0, 1), "b")
    d.undo()
    let rev = d.rev
    d.begin()
    d.commit()
    d.replace((0, 0), (0, 1), "a")    # same text: not a change
    check d.rev == rev
    check d.canRedo
    d.redo()
    check d.text == "ab"

  test "typing is coalesced":
    let d = doc("")
    d.begin()
    for i, ch in "hello":
      d.insert((0, i), $ch)
    d.commit()
    check d.current.edits.len == 1
    check d.current.edits[0].edit.text == "hello"
    check d.current.inverse[0].edit.stop == (0, 5)
    d.undo()
    check d.text == ""

  test "undo tree keeps old branch":
    let d = doc("")
    d.insert((0, 0), "a")
    d.undo()
    d.insert((0, 0), "b")
    check d.children(d.root).len == 2
    d.undo()
    d.redo()
    check d.text == "b"

  test "modified tracks saved revision":
    let d = doc("a")
    check not d.modified
    d.insert((0, 0), "x")
    check d.modified
    d.markSaved()
    check not d.modified
    d.undo()
    check d.modified
    d.redo()
    check not d.modified

  test "open transaction with edits counts as modified":
    let d = doc("a")
    d.begin()
    check not d.modified
    d.insert((0, 0), "x")
    check d.modified and d.inTransaction
    d.commit()
    check d.modified and not d.inTransaction

  test "history is pruned at maxUndo":
    let d = newDocument("", maxUndo = 5)
    for i in 0 ..< 20:
      d.insert((0, i), "x")
    var steps = 0
    while d.undo().isSome: inc steps
    check steps == 5
    check d.text == "x".repeat(15)

  test "pruning frees dropped revisions, branches included":
    let d = newDocument("", maxUndo = 5)
    for i in 0 ..< 50:
      d.insert((0, 0), "x")
      if i mod 3 == 0:                 # leave a side branch behind
        d.undo()
        d.insert((0, 0), "y")
    check d.revisionCount <= 5 + 1 + 2
    check d.parent(d.root) == nil
    var steps = 0
    while d.undo().isSome: inc steps
    check steps == 5

  test "undo does not copy the document":
    let d = newDocument(newSeqWith(10_000, "x".repeat(80)))
    d.insert((5000, 0), "y")
    check d.current.edits.len == 1 and d.current.inverse.len == 1

  test "join adds to the newest step":
    let d = doc("abc")
    d.insert((0, 0), "1")
    let r = d.rev
    d.begin(join = true)
    d.insert((0, 3), "2")
    d.commit()
    check d.rev == r
    d.undo()
    check d.text == "abc"

  test "join after undo starts a new step":
    let d = doc("abc")
    d.insert((0, 0), "1")
    d.insert((0, 0), "2")
    d.undo()                           # current has a child now
    d.begin(join = true)
    d.insert((0, 0), "3")
    d.commit()
    check d.text == "31abc"
    d.undo()
    check d.text == "1abc"

  test "origin and cursor setters":
    let d = doc("abc")
    d.begin(origin = "agent:1", cursor = some((0, 2)))
    d.setCursorBefore((0, 3))          # still empty: allowed
    d.insert((0, 3), "x")
    d.setCursorBefore((0, 0))          # has edits: ignored
    d.setCursorAfter((0, 4))
    let r = d.commit()
    check r != nil and r.origin == "agent:1"
    check r.cursorBefore == some((0, 3)) and r.cursorAfter == some((0, 4))
    d.setCursorAfter((0, 1))
    check d.current.cursorAfter == some((0, 1))
    check d.commit() == nil            # nothing open

  test "undo closes an open transaction first":
    let d = doc("abc")
    d.begin()
    d.begin()
    d.insert((0, 0), "x")
    check d.undo().isSome
    check d.text == "abc" and not d.inTransaction

suite "document: anchors and listeners":
  test "mapPos basic":
    let e = initEdit((0, 2), (0, 4), "XYZ")
    let stop = (0, 5)
    check mapPos((0, 1), e, stop) == (0, 1)
    check mapPos((0, 3), e, stop) == (0, 2)
    check mapPos((0, 3), e, stop, stickRight = true) == (0, 5)
    check mapPos((0, 6), e, stop) == (0, 7)
    check mapPos((1, 6), e, stop) == (1, 6)

  test "anchor follows line insertions":
    let d = doc("a\nb\nc")
    let mark = d.anchor((2, 0))
    d.insertLines(0, ["new"])
    check mark.pos == (3, 0)
    d.deleteLines(0, 1)
    check mark.pos == (1, 0)
    d.undo()
    check mark.pos == (3, 0)
    d.dropAnchor(mark)
    check d.anchorCount == 0
    d.undo()
    check mark.pos == (3, 0)           # no longer moved

  test "listeners get every edit and can be removed":
    let d = doc("abc")
    var seen: seq[(Edit, Pos)]
    let id = d.addListener(proc (e: Edit, stop: Pos) = seen.add (e, stop))
    d.insert((0, 1), "X\nY")
    check seen == @[(initEdit((0, 1), (0, 1), "X\nY"), (1, 1))]
    d.undo()
    check seen[^1] == (initEdit((0, 1), (1, 1), ""), (0, 1))
    d.removeListener(id)
    d.redo()
    check seen.len == 2

suite "document: bulk line replacement":
  test "replaceLines is one compact undo step":
    let d = doc("a\nb\nc\nd")
    check d.replaceLines([0, 2, 3], ["A", "C", "d"]) == 2   # unchanged "d" dropped
    check d.lines == @["A", "b", "C", "d"]
    let node = d.current
    check node.edits.len == 1 and node.edits[0].kind == ckBlock
    check node.edits[0].blk.rows == @[0, 2]
    check node.edits[0].blk.sharesData(node.inverse[0].blk)
    d.undo()
    check d.lines == @["a", "b", "c", "d"]
    d.redo()
    check d.lines == @["A", "b", "C", "d"]

  test "replaceLines with no change leaves no step":
    let d = doc("a\nb")
    check d.replaceLines([0, 1], ["a", "b"]) == 0
    check not d.canUndo and not d.modified

  test "replaceLines mixed with edits in one step undoes in order":
    let d = doc("ab\ncd")
    d.begin()
    d.insert((0, 1), "X")
    d.replaceLines([0, 1], ["Q", "R"])
    d.insert((1, 1), "\nZ")
    d.commit()
    check d.lines == @["Q", "R", "Z"]
    d.undo()
    check d.lines == @["ab", "cd"]
    d.redo()
    check d.lines == @["Q", "R", "Z"]

  test "replaceLines notifies plain and bulk listeners":
    let d = doc("one\ntwo\nthree")
    var plain: seq[(Edit, Pos)]
    var bulk: seq[LineBlock]
    discard d.addListener(proc (e: Edit, stop: Pos) = plain.add (e, stop))
    discard d.addListener(proc (e: Edit, stop: Pos) = discard,
                          proc (b: LineBlock) = bulk.add b)
    d.replaceLines([0, 2], ["1", "3"])
    check plain == @[(initEdit((0, 0), (0, 3), "1"), (0, 1)),
                     (initEdit((2, 0), (2, 5), "3"), (2, 1))]
    check bulk.len == 1 and bulk[0].rows == @[0, 2]
    d.undo()
    check plain[^1][0].text == "three" and bulk[^1].newLines == @["one", "three"]

  test "replaceLines maps anchors on changed rows only":
    let d = doc("hello\nworld")
    let onChanged = d.anchor((0, 4))
    let endOfChanged = d.anchor((0, 5))
    let untouched = d.anchor((1, 3))
    d.replaceLines([0], ["hi"])
    check onChanged.pos == (0, 0)
    check endOfChanged.pos == (0, 2)
    check untouched.pos == (1, 3)

  test "replaceLines (rope, both paths) matches a model":
    var rng = initRand(5)
    for round in 0 ..< 300:
      let n = 1 + rng.rand(200)
      var lines = newSeq[string](n)
      for i in 0 ..< n: lines[i] = randText(rng, 3).replace("\n", "")
      let d = newDocument(lines)
      var rows: seq[int]
      var texts: seq[string]
      let p = rng.rand(1.0)
      for i in 0 ..< n:
        if rng.rand(1.0) < p:
          rows.add i
          texts.add randText(rng, 3).replace("\n", "")
      var expected = lines
      var changed = 0
      for k, r in rows:
        if expected[r] != texts[k]: inc changed
        expected[r] = texts[k]
      check d.replaceLines(rows, texts) == changed
      check d.lines == expected
      discard d.rope.check()
      d.undo()
      check d.lines == lines
      d.redo()
      check d.lines == expected

# ------------------------------------------------------------------ properties

proc offset(d: Document, p: Pos): int = d.rope.posToChar(p.row, p.col)

proc nthPos(d: Document, n: int): Pos =
  ## The n-th position in the document (wrapping).
  d.rope.charToPos(n mod (d.rope.charLen + 1))

suite "document: properties":
  test "edits match a string model; undo all restores every state":
    var rng = initRand(42)
    for round in 0 ..< 600:
      let initial = randText(rng, 8)
      let d = newDocument(initial)
      var model = initial
      var states = @[model]
      var openTxn = false
      var lastRev = d.rev
      for _ in 0 ..< rng.rand(30):
        let group = rng.rand(1) == 1
        if group and not openTxn:
          d.begin()
          openTxn = true
        let start = d.nthPos(rng.rand(10_000))
        let s = d.offset(start)
        let stop = d.nthPos(s + min(rng.rand(6), model.runeLen - s))
        let e = d.offset(stop)
        let text = randText(rng, 2)
        d.replace(start, stop, text)
        model = modelReplace(model, s, e, text)
        check d.text == model
        if openTxn and not group:
          d.commit()
          openTxn = false
        if not openTxn and d.rev != lastRev:
          states.add model
          lastRev = d.rev
      if openTxn:
        d.commit()
        if d.rev != lastRev: states.add model
      var seen = @[d.text]
      while d.undo().isSome: seen.add d.text
      check d.text == initial
      seen.reverse()
      check seen == states
      while d.redo().isSome: discard
      check d.text == model

  test "anchor matches an offset model":
    var rng = initRand(7)
    for round in 0 ..< 600:
      let d = newDocument(randText(rng, 8))
      let a = d.anchor(d.nthPos(rng.rand(10_000)))
      var off = d.offset(a.pos)
      for _ in 0 ..< rng.rand(30):
        let start = d.nthPos(rng.rand(10_000))
        let s = d.offset(start)
        let stop = d.nthPos(s + min(rng.rand(6), d.rope.charLen - s))
        let e = d.offset(stop)
        let text = randText(rng, 2)
        if d.getText(start, stop) == text: continue
        d.replace(start, stop, text)
        if off >= e and not (off == s and s == e):
          off += text.runeLen - (e - s)
        elif off > s:
          off = s
        check d.offset(a.pos) == off

  test "listener sees a consistent stream (replaying it rebuilds the text)":
    var rng = initRand(3)
    for round in 0 ..< 300:
      let initial = randText(rng, 8)
      let d = newDocument(initial)
      var mirror = newDocument(initial)
      discard d.addListener(proc (e: Edit, stop: Pos) =
        mirror.replace(e.start, e.stop, e.text))
      for _ in 0 ..< rng.rand(20):
        case rng.rand(3)
        of 0: discard d.undo()
        of 1: discard d.redo()
        else:
          let start = d.nthPos(rng.rand(10_000))
          let stop = d.nthPos(min(d.offset(start) + rng.rand(4), d.rope.charLen))
          discard d.replace(start, stop, randText(rng, 2))
        check mirror.text == d.text

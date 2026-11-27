## Changesets over a rope (CodeMirror 6 / Helix model).
##
## A changeset is a list of Retain / Delete / Insert ops over the *old* text,
## in code points. Applying it to a rope gives a new rope (the old one
## survives). It can be inverted against the old rope, composed with a later
## changeset, transformed (rebased) against a concurrent one, and positions
## (cursors, marks, agent hunks) are mapped through it with a bias.
##
## Normal form: no zero-length ops, neighbours of the same kind merged, and a
## delete always comes before an insert at the same place (so "replace" is
## delete-then-insert).

import ./rope

type
  OpKind* = enum opRetain, opDelete, opInsert

  Op* = object
    kind*: OpKind
    n*: int            ## length in code points (for inserts: of the text)
    tpos*, tlen*: int  ## inserted bytes: `text[tpos ..< tpos+tlen]` (opInsert)

  ChangeSet* = object
    ops*: seq[Op]
    text*: string      ## all inserted text, in order (one buffer, not a string per op)
    lenBefore*, lenAfter*: int   ## code points

  Bias* = enum biasLeft, biasRight

  CharEdit* = object
    start*, stop*: int    ## code points in the old text, [start, stop)
    text*: string

# ------------------------------------------------------------------ building

proc add(cs: var ChangeSet, op: Op) =
  if op.n == 0 and op.tlen == 0: return
  if cs.ops.len > 0 and cs.ops[^1].kind == op.kind:
    cs.ops[^1].n += op.n
    cs.ops[^1].tlen += op.tlen      # inserts are appended in order: contiguous
  elif op.kind == opDelete and cs.ops.len > 0 and cs.ops[^1].kind == opInsert:
    # keep delete-before-insert: deleting and inserting at one spot commute
    if cs.ops.len >= 2 and cs.ops[^2].kind == opDelete:
      cs.ops[^2].n += op.n
    else:
      cs.ops.insert(op, cs.ops.len - 1)
  else:
    cs.ops.add op

template insText*(cs: ChangeSet, op: Op): untyped =
  cs.text.toOpenArray(op.tpos, op.tpos + op.tlen - 1)

proc retain*(cs: var ChangeSet, n: int) =
  cs.add Op(kind: opRetain, n: n); cs.lenBefore += n; cs.lenAfter += n

proc delete*(cs: var ChangeSet, n: int) =
  cs.add Op(kind: opDelete, n: n); cs.lenBefore += n

proc insert*(cs: var ChangeSet, text: openArray[char]) =
  if text.len == 0: return
  let n = charCount(text)
  let at = cs.text.len
  cs.text.addChars text
  cs.add Op(kind: opInsert, n: n, tpos: at, tlen: text.len); cs.lenAfter += n

proc identity*(n: int): ChangeSet =
  result.retain(n)

func isIdentity*(cs: ChangeSet): bool =
  for op in cs.ops:
    if op.kind != opRetain: return false
  true

proc fromEdits*(lenBefore: int, edits: openArray[CharEdit]): ChangeSet =
  ## Edits sorted by start, not overlapping, all against the same old text.
  var pos = 0
  for e in edits:
    doAssert e.start >= pos and e.stop >= e.start and e.stop <= lenBefore,
      "edits must be sorted, disjoint and inside the text"
    result.retain(e.start - pos)
    result.delete(e.stop - e.start)
    result.insert(e.text)
    pos = e.stop
  result.retain(lenBefore - pos)

proc single*(lenBefore, start, stop: int, text: string): ChangeSet =
  fromEdits(lenBefore, [CharEdit(start: start, stop: stop, text: text)])

iterator edits*(cs: ChangeSet): CharEdit =
  ## The changes as edits against the old text (sorted, disjoint).
  var pos = 0
  var i = 0
  while i < cs.ops.len:
    if cs.ops[i].kind == opRetain:
      pos += cs.ops[i].n
      inc i
      continue
    var e = CharEdit(start: pos, stop: pos)
    while i < cs.ops.len and cs.ops[i].kind != opRetain:
      if cs.ops[i].kind == opDelete: e.stop += cs.ops[i].n
      else: e.text.addChars cs.insText(cs.ops[i])
      inc i
    pos = e.stop
    yield e

# ------------------------------------------------------------------ apply

const BulkOps* = 64   ## above this many ops, rebuild linearly instead of per edit

proc applyLinear(r: Rope, cs: ChangeSet): Rope =
  ## One pass over the old leaves; O(n) bytes copied, O(1) per op.
  var outp: RopeBuilder
  var leafList: seq[Node]
  for lf in r.leaves: leafList.add lf
  var leafIt = 0
  var bpos = 0          # byte position inside leafList[leafIt]
  var cleft = if leafList.len > 0: leafList[0].summary.chars else: 0  # chars left in it
  template advance(n0: int, copy: bool) =
    var n = n0
    while n > 0:
      let lf {.cursor.} = leafList[leafIt]
      if n >= cleft:
        if copy: outp.add lf.text.toOpenArray(bpos, lf.text.high)
        n -= cleft
        inc leafIt
        bpos = 0
        cleft = if leafIt < leafList.len: leafList[leafIt].summary.chars else: 0
      else:
        var j = bpos
        if lf.summary.chars == lf.summary.bytes:   # ASCII leaf: chars are bytes
          j += n
        else:
          var k = 0
          let t = lf.text.len
          while k < n:
            inc j
            while j < t and (uint8(lf.text[j]) and 0xC0) == 0x80: inc j
            inc k
        if copy: outp.add lf.text.toOpenArray(bpos, j - 1)
        bpos = j
        cleft -= n
        n = 0
  for op in cs.ops:
    case op.kind
    of opRetain: advance(op.n, true)
    of opDelete: advance(op.n, false)
    of opInsert: outp.add cs.insText(op)
  outp.finish()

proc applyPerEdit(r: Rope, cs: ChangeSet): Rope =
  result = r
  var pos = 0   # code points in the new text, so far
  var i = 0
  while i < cs.ops.len:
    let op = cs.ops[i]
    case op.kind
    of opRetain:
      pos += op.n
      inc i
    of opDelete, opInsert:
      var del = 0
      var ins = ""
      var insN = 0
      while i < cs.ops.len and cs.ops[i].kind != opRetain:
        if cs.ops[i].kind == opDelete: del += cs.ops[i].n
        else:
          ins.addChars cs.insText(cs.ops[i])
          insN += cs.ops[i].n
        inc i
      let a = result.charToByte(pos)
      let b = if del == 0: a else: result.charToByte(pos + del)
      result = result.replace(a, b, ins)
      pos += insN

proc apply*(r: Rope, cs: ChangeSet): Rope =
  doAssert cs.lenBefore == r.charLen, "changeset length mismatch"
  if cs.ops.len > BulkOps: applyLinear(r, cs) else: applyPerEdit(r, cs)

# ------------------------------------------------------------------ invert

proc invert*(cs: ChangeSet, before: Rope): ChangeSet =
  ## Inverse changeset (takes the deleted text from the old rope).
  var pos = 0
  for op in cs.ops:
    case op.kind
    of opRetain:
      result.retain(op.n); pos += op.n
    of opDelete:
      result.insert(before.charSlice(pos, pos + op.n)); pos += op.n
    of opInsert:
      result.delete(op.n)

# ------------------------------------------------------------------ compose / transform

type OpCursor = object
  ## Walks a changeset's ops, consuming them in pieces.
  i: int
  used: int       ## code points of ops[i] already consumed
  usedBytes: int  ## bytes of an insert's text already consumed

func done(c: OpCursor, cs: ChangeSet): bool {.inline.} = c.i >= cs.ops.len
func kind(c: OpCursor, cs: ChangeSet): OpKind {.inline.} = cs.ops[c.i].kind
func rem(c: OpCursor, cs: ChangeSet): int {.inline.} = cs.ops[c.i].n - c.used

proc take(c: var OpCursor, cs: ChangeSet, n: int): (int, int) =
  ## Consume `n` code points of the current op; for an insert, returns the
  ## byte range of the consumed text inside `cs.text`.
  let op = cs.ops[c.i]
  var a, b: int
  if op.kind == opInsert:
    a = op.tpos + c.usedBytes
    b = a
    let stop = op.tpos + op.tlen
    var k = 0
    while k < n and b < stop:
      inc b
      while b < stop and (uint8(cs.text[b]) and 0xC0) == 0x80: inc b
      inc k
    c.usedBytes += b - a
  c.used += n
  if c.used >= op.n:
    inc c.i
    c.used = 0
    c.usedBytes = 0
  (a, b)

proc compose*(a, b: ChangeSet): ChangeSet =
  ## One changeset doing `a` then `b` (`b` is over a's output).
  doAssert a.lenAfter == b.lenBefore, "compose: length mismatch"
  var ca, cb: OpCursor
  while not (ca.done(a) and cb.done(b)):
    if not ca.done(a) and ca.kind(a) == opDelete:
      result.delete(ca.rem(a))
      discard ca.take(a, ca.rem(a))
    elif not cb.done(b) and cb.kind(b) == opInsert:
      let (x, y) = cb.take(b, cb.rem(b))
      result.insert(b.text.toOpenArray(x, y - 1))
    else:
      doAssert not ca.done(a) and not cb.done(b), "compose: ran out of ops"
      let n = min(ca.rem(a), cb.rem(b))
      let ka = ca.kind(a)
      let kb = cb.kind(b)
      let (x, y) = ca.take(a, n)
      discard cb.take(b, n)
      if ka == opRetain:
        if kb == opRetain: result.retain(n) else: result.delete(n)
      elif kb == opRetain:                   # inserted by a, kept by b
        result.insert(a.text.toOpenArray(x, y - 1))
      # inserted by a, deleted by b: nothing

proc transform*(a, b: ChangeSet, aFirst: bool): ChangeSet =
  ## Rebase `a` over `b` (both against the same text): the result applies
  ## after `b` and makes the same change `a` did. When both insert at one
  ## spot, `aFirst` puts a's text before b's. Convergence:
  ## `b.compose(transform(a, b, f))` == `a.compose(transform(b, a, not f))`.
  doAssert a.lenBefore == b.lenBefore, "transform: length mismatch"
  var ca, cb: OpCursor
  while not (ca.done(a) and cb.done(b)):
    let aIns = not ca.done(a) and ca.kind(a) == opInsert
    let bIns = not cb.done(b) and cb.kind(b) == opInsert
    if aIns and (aFirst or not bIns):
      let (x, y) = ca.take(a, ca.rem(a))
      result.insert(a.text.toOpenArray(x, y - 1))
    elif bIns:
      result.retain(cb.rem(b))
      discard cb.take(b, cb.rem(b))
    else:
      doAssert not ca.done(a) and not cb.done(b), "transform: ran out of ops"
      let n = min(ca.rem(a), cb.rem(b))
      let ka = ca.kind(a)
      let kb = cb.kind(b)
      discard ca.take(a, n)
      discard cb.take(b, n)
      if kb == opRetain:
        if ka == opRetain: result.retain(n) else: result.delete(n)
      # b deleted it: a's retain or delete there has nothing left to act on

# ------------------------------------------------------------------ mapping

proc mapPos*(cs: ChangeSet, pos: int, bias = biasRight): int =
  ## Map a code-point offset in the old text to the new text.
  ## Inside a deleted range -> start of the deletion. At a pure insertion
  ## point biasLeft stays before the inserted text, biasRight goes after it.
  ## The end of a replaced range always goes after the new text.
  var old = 0
  var nw = 0
  var prevDel = false
  for op in cs.ops:
    case op.kind
    of opRetain:
      if pos < old + op.n: return nw + (pos - old)
      old += op.n; nw += op.n
    of opDelete:
      if pos < old + op.n: return nw
      old += op.n
    of opInsert:
      if pos == old and bias == biasLeft and not prevDel: return nw
      nw += op.n
    prevDel = op.kind == opDelete
  nw + (pos - old)

proc mapSorted*(cs: ChangeSet, positions: var openArray[int], bias = biasRight) =
  ## Map many sorted positions in one pass (anchors, search hits).
  var old = 0
  var nw = 0
  var k = 0
  var prevDel = false
  for op in cs.ops:
    case op.kind
    of opRetain:
      while k < positions.len and positions[k] < old + op.n:
        positions[k] = nw + (positions[k] - old); inc k
      old += op.n; nw += op.n
    of opDelete:
      while k < positions.len and positions[k] < old + op.n:
        positions[k] = nw; inc k
      old += op.n
    of opInsert:
      if bias == biasLeft and not prevDel:
        while k < positions.len and positions[k] == old:
          positions[k] = nw; inc k
      nw += op.n
    prevDel = op.kind == opDelete
  while k < positions.len:
    positions[k] = nw + (positions[k] - old); inc k

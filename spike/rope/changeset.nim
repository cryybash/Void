## Changesets over a rope (P4 spike, throwaway). CodeMirror 6 / Helix model.
##
## A changeset is a list of Retain/Delete/Insert ops over the *old* text, in
## code points. It is applied to a rope (persistent: the old rope survives),
## it can be inverted against the old rope, and positions (cursors, marks,
## agent hunks) are mapped through it with a left/right bias.
##
## Undo in this design restores the old root snapshot (O(1)); the inverse is
## only needed to map anchors back, and mapping needs lengths only.

import rope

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

func charCount*(s: openArray[char]): int =
  for c in s:
    if (uint8(c) and 0xC0) != 0x80: inc result

# ------------------------------------------------------------------ building

proc add(cs: var ChangeSet, op: Op) =
  if op.n == 0 and op.tlen == 0: return
  if cs.ops.len > 0 and cs.ops[^1].kind == op.kind:
    cs.ops[^1].n += op.n
    cs.ops[^1].tlen += op.tlen      # inserts are appended in order: contiguous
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

proc fromEdits*(lenBefore: int, edits: openArray[CharEdit]): ChangeSet =
  ## Edits sorted by start, not overlapping, all against the same old text.
  var pos = 0
  for e in edits:
    assert e.start >= pos and e.stop >= e.start and e.stop <= lenBefore
    result.retain(e.start - pos)
    result.delete(e.stop - e.start)
    result.insert(e.text)
    pos = e.stop
  result.retain(lenBefore - pos)

proc single*(lenBefore, start, stop: int, text: string): ChangeSet =
  fromEdits(lenBefore, [CharEdit(start: start, stop: stop, text: text)])

# ------------------------------------------------------------------ apply

const BulkOps* = 64   ## above this many ops, rebuild linearly instead of per edit

type LeafSink = object
  cur: string
  leaves: seq[Node]

proc flushFull(s: var LeafSink) =
  ## Emit leaves while two leaves' worth is buffered; the rest moves to the
  ## front in place (the buffer keeps its capacity: no realloc per leaf).
  const target = LeafMax - 4
  if s.cur.len < 2 * target: return
  var start = 0
  while s.cur.len - start >= 2 * target:
    var stop = start + target
    while stop > start and not isBoundary(s.cur, stop): dec stop
    var t = newString(stop - start)
    copyMem(t[0].addr, s.cur[start].addr, stop - start)
    s.leaves.add newLeaf(move t)
    start = stop
  let rest = s.cur.len - start
  if rest > 0: moveMem(s.cur[0].addr, s.cur[start].addr, rest)
  s.cur.setLen(rest)

proc put(s: var LeafSink, data: openArray[char]) =
  s.cur.addChars data
  s.flushFull()

proc finish(s: var LeafSink): Rope =
  leavesFrom(s.cur, s.leaves)
  Rope(root: buildTree(move s.leaves))

proc applyLinear(r: Rope, cs: ChangeSet): Rope =
  ## One pass over the old leaves; O(n) bytes copied, O(1) per op.
  var outp: LeafSink
  var leafIt = 0
  var leafList = newSeqOfCap[Node](if r.root.isNil: 0 else: r.root.sum.bytes div (LeafMax div 2) + 1)
  for lf in r.leaves: leafList.add lf
  var bpos = 0          # byte position inside leafList[leafIt]
  var cleft = if leafList.len > 0: leafList[0].sum.chars else: 0  # chars left in current leaf
  template advance(n0: int, copy: bool) =
    var n = n0
    while n > 0:
      let lf = leafList[leafIt]
      if n >= cleft:
        if copy: outp.put lf.text.toOpenArray(bpos, lf.text.high)
        n -= cleft
        inc leafIt
        bpos = 0
        cleft = if leafIt < leafList.len: leafList[leafIt].sum.chars else: 0
      else:
        var j = bpos
        if lf.sum.chars == lf.sum.bytes:   # ASCII leaf: chars are bytes
          j += n
        else:
          var k = 0
          let t = lf.text.len
          while k < n:
            inc j
            while j < t and (uint8(lf.text[j]) and 0xC0) == 0x80: inc j
            inc k
        if copy: outp.put lf.text.toOpenArray(bpos, j - 1)
        bpos = j
        cleft -= n
        n = 0
  for op in cs.ops:
    case op.kind
    of opRetain: advance(op.n, true)
    of opDelete: advance(op.n, false)
    of opInsert: outp.put cs.insText(op)
  outp.finish()

proc applyPerEdit(r: Rope, cs: ChangeSet): Rope =
  result = r
  var pos = 0   # code points in the new text
  var i = 0
  while i < cs.ops.len:
    let op = cs.ops[i]
    case op.kind
    of opRetain:
      pos += op.n
      inc i
    of opDelete, opInsert:
      # merge a delete+insert pair into one replace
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
  assert cs.lenBefore == r.charLen, "changeset length mismatch"
  if cs.ops.len > BulkOps: applyLinear(r, cs) else: applyPerEdit(r, cs)

# ------------------------------------------------------------------ invert / map

proc invert*(cs: ChangeSet, before: Rope): ChangeSet =
  ## Inverse changeset (needs the deleted text from the old rope).
  var pos = 0
  for op in cs.ops:
    case op.kind
    of opRetain:
      result.retain(op.n); pos += op.n
    of opDelete:
      let a = before.charToByte(pos)
      let b = before.charToByte(pos + op.n)
      result.insert(before.slice(a, b)); pos += op.n
    of opInsert:
      result.delete(op.n)

proc invertShape*(cs: ChangeSet): ChangeSet =
  ## Inverse without texts: enough to map positions back (anchors on undo).
  for op in cs.ops:
    case op.kind
    of opRetain: result.retain(op.n)
    of opDelete:
      result.ops.add Op(kind: opInsert, n: op.n)   # tlen 0: text not kept
      result.lenAfter += op.n
    of opInsert: result.delete(op.n)

proc mapPos*(cs: ChangeSet, pos: int, bias = biasRight): int =
  ## Map a code-point offset in the old text to the new text.
  ## Inside a deleted range -> start of the deletion. At an insertion point
  ## biasLeft stays before the inserted text, biasRight goes after it.
  ## The end of a replaced range stays with the following text (after the
  ## inserted text) whatever the bias.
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

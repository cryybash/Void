## The text model: a Document, the edits that change it and its undo tree.
##
## A port of `void/core/document.py`, which is the spec: keep the semantics
## exact (the differential tests run both side by side).
##
## * Positions are `(row, col)` with `col` counted in code points.
## * An `Edit` replaces the text between `start` and `stop` with `text`
##   (Python calls `stop` `end`, a keyword in Nim).
## * A changeset is a list of edits applied in order; each edit's positions
##   are in the coordinates of the document *after* the edits before it.
## * Applying an edit records its inverse, so undo never copies the text.
## * Edits made inside one transaction become one undo step (`Revision`).
##   A transaction that changes nothing leaves no trace, so a no-op command
##   never throws away redo history. Replacing text with itself is no edit.
## * Undo history is a tree: undoing and then changing starts a new branch.
## * `Anchor`s (marks, other views' cursors) move through every edit.
##
## Differences forced by the language, not by design:
## * anchors are dropped explicitly (`dropAnchor`); Python uses a WeakSet;
## * listeners are removed by the id `addListener` returns;
## * revision ids count per document (Python: per process); only equality
##   with `savedRev` matters;
## * "no position" is `none(Pos)` instead of `None`;
## * the undo tree links revisions by id through the document (`parent`,
##   `children`, `redoChild` take the document): a tree of refs pointing
##   both ways would be a cycle for ORC to collect, and pruning frees
##   dropped revisions at once.

import std/[algorithm, options, strutils, tables, times, unicode]
import ./rope, ./fileformat, ./chars

export options

type
  Pos* = tuple[row, col: int]

  Edit* = object
    start*, stop*: Pos
    text*: string

  BlockData = ref object
    rows: seq[int]
    lines: array[2, seq[string]]   ## [old, new] of the forward block

  LineBlock* = object
    ## Whole-line replacements stored compactly, like Vim's undo entries: a
    ## substitute over a million lines is one record. The inverse block
    ## shares the same data with old and new swapped.
    data: BlockData
    flipped: bool

  ChangeKind* = enum ckEdit, ckBlock

  Change* = object
    ## One entry of `Revision.edits` / `.inverse`: an `Edit` or a `LineBlock`.
    case kind*: ChangeKind
    of ckEdit: edit*: Edit
    of ckBlock: blk*: LineBlock

  Revision* = ref object
    ## One undo step: the changes it made, their inverse, the cursor.
    id*: int
    parentId*: int            ## -1 for the root
    childIds*: seq[int]       ## branches, oldest first
    edits*: seq[Change]
    inverse*: seq[Change]     ## inverse of edits[i] at [i]; undo applies them in reverse
    origin*: string           ## "user", "reload", later "agent:<id>"
    cursorBefore*, cursorAfter*: Option[Pos]
    time*: float
    depth*: int
    redoId*: int              ## the branch redo follows from here (-1: none)

  Anchor* = ref object
    ## A position that follows the text around it.
    pos*: Pos
    stickRight*: bool

  Listener* = proc (e: Edit, insertedEnd: Pos) {.closure.}
  BulkListener* = proc (b: LineBlock) {.closure.}

  ListenerEntry = object
    id: int
    fn: Listener
    bulk: BulkListener

  Document* = ref object
    rope: Rope
    path*: string
    fmt*: FileFormat
    maxUndo*: int
    root, current: Revision
    revs: Table[int, Revision]   ## every revision in the tree, by id
    savedRev*: int
    anchors: seq[Anchor]
    listeners: seq[ListenerEntry]
    txn: Revision            ## undo step being built
    txnDepth: int
    nextId: int
    nextListener: int

# ------------------------------------------------------------------ edits and positions

func isNoop*(e: Edit): bool {.inline.} = e.start == e.stop and e.text.len == 0

func initEdit*(start, stop: Pos, text: string): Edit {.inline.} =
  Edit(start: start, stop: stop, text: text)

func endOfInsert*(start: Pos, text: string): Pos =
  ## Position just after `text` once it is inserted at `start`.
  var last = -1
  var nl = 0
  for i, ch in text:
    if ch == '\n':
      inc nl
      last = i
  if nl == 0:
    (start.row, start.col + charCount(text))
  else:
    (start.row + nl, charCount(text.toOpenArray(last + 1, text.high)))

func mapPos*(pos: Pos, e: Edit, insertedEnd: Pos, stickRight = false): Pos =
  ## Where `pos` ends up after `e` (whose inserted text ends at `insertedEnd`).
  ## Before the edit: unchanged; after it: shifted. Inside the replaced
  ## range, or exactly at its start: the edit's start (or the end of the
  ## inserted text with `stickRight`).
  if pos < e.start: return pos
  if pos < e.stop or pos == e.start:
    return (if stickRight: insertedEnd else: e.start)
  if pos.row == e.stop.row:
    return (insertedEnd.row, insertedEnd.col + pos.col - e.stop.col)
  (pos.row + insertedEnd.row - e.stop.row, pos.col)

# ------------------------------------------------------------------ line blocks

proc initLineBlock*(rows: sink seq[int], old, new: sink seq[string]): LineBlock =
  assert rows.len == old.len and rows.len == new.len
  LineBlock(data: BlockData(rows: rows, lines: [old, new]))

func rows*(b: LineBlock): lent seq[int] {.inline.} = b.data.rows
func oldLines*(b: LineBlock): lent seq[string] {.inline.} = b.data.lines[ord(b.flipped)]
func newLines*(b: LineBlock): lent seq[string] {.inline.} = b.data.lines[1 - ord(b.flipped)]
func len*(b: LineBlock): int {.inline.} = b.data.rows.len
func start*(b: LineBlock): Pos {.inline.} = (b.data.rows[0], 0)

func inverted*(b: LineBlock): LineBlock =
  LineBlock(data: b.data, flipped: not b.flipped)

func sharesData*(a, b: LineBlock): bool = a.data == b.data

iterator edits*(b: LineBlock): Edit =
  ## The block as plain per-line edits (allocates: avoid on hot paths).
  for i in 0 ..< b.len:
    yield Edit(start: (b.rows[i], 0), stop: (b.rows[i], charCount(b.oldLines[i])),
               text: b.newLines[i])

proc editAt*(b: LineBlock, row: int): Option[(Edit, Pos)] =
  ## The edit for `row` and the end of its new text, or none if the row
  ## didn't change.
  let i = lowerBound(b.rows, row)
  if i < b.len and b.rows[i] == row:
    let n = b.newLines[i]
    return some((Edit(start: (row, 0), stop: (row, charCount(b.oldLines[i])), text: n),
                 (row, charCount(n))))
  none((Edit, Pos))

func toChange*(e: Edit): Change {.inline.} = Change(kind: ckEdit, edit: e)
func toChange*(b: LineBlock): Change {.inline.} = Change(kind: ckBlock, blk: b)

# ------------------------------------------------------------------ construction

proc newRevision(d: Document, parent: Revision, origin: string): Revision =
  ## A revision not yet in the tree (`commit` adds it).
  var id = 0
  if parent != nil:
    inc d.nextId
    id = d.nextId
  Revision(id: id, parentId: (if parent.isNil: -1 else: parent.id), origin: origin,
           time: epochTime(), redoId: -1,
           depth: if parent.isNil: 0 else: parent.depth + 1)

proc newDocument*(r: Rope, path = "", fmt = initFileFormat(), maxUndo = 1000): Document =
  result = Document(rope: r, path: path, fmt: fmt, maxUndo: maxUndo)
  result.root = result.newRevision(nil, "user")
  result.revs[0] = result.root
  result.current = result.root
  result.savedRev = result.root.id

proc newDocument*(text = "", path = "", fmt = initFileFormat(), maxUndo = 1000): Document =
  newDocument(fromString(text), path, fmt, maxUndo)

proc newDocument*(lines: openArray[string], path = "", fmt = initFileFormat(),
                  maxUndo = 1000): Document =
  var b: RopeBuilder
  for i, ln in lines:
    if i > 0: b.add "\n"
    b.add ln
  newDocument(b.finish(), path, fmt, maxUndo)

# ------------------------------------------------------------------ reading

func rope*(d: Document): Rope {.inline.} =
  ## The current text; an O(1) snapshot that later edits don't change.
  d.rope

func len*(d: Document): int {.inline.} = d.rope.lineCount
func bottom*(d: Document): int {.inline.} = d.rope.lineCount - 1

proc `[]`*(d: Document, row: int): string = d.rope.line(row)
proc `[]`*(d: Document, row: BackwardsIndex): string = d.rope.line(d.len - int(row))

proc lineLen*(d: Document, row: int): int = d.rope.lineLen(row)

proc endPos*(d: Document): Pos = (d.bottom, d.lineLen(d.bottom))

proc text*(d: Document): string = $d.rope

iterator lines*(d: Document): string =
  for ln in d.rope.lines: yield ln

proc toByte(d: Document, p: Pos): int {.inline.} = d.rope.posToByte(p.row, p.col)

proc getText*(d: Document, start, stop: Pos): string =
  d.rope.slice(d.toByte(start), d.toByte(stop))

proc clamp*(d: Document, pos: Pos): Pos =
  let row = max(0, min(pos.row, d.bottom))
  (row, max(0, min(pos.col, d.lineLen(row))))

# ------------------------------------------------------------------ revisions / saved state

func root*(d: Document): Revision {.inline.} = d.root
func current*(d: Document): Revision {.inline.} = d.current
func rev*(d: Document): int {.inline.} = d.current.id

func modified*(d: Document): bool =
  if d.txn != nil and d.txn.edits.len > 0:
    return true     # an open step (e.g. an insert session) has changed text
  d.current.id != d.savedRev

proc markSaved*(d: Document) = d.savedRev = d.current.id

func inTransaction*(d: Document): bool {.inline.} = d.txn != nil
func canUndo*(d: Document): bool {.inline.} = d.current != d.root

func revision*(d: Document, id: int): Revision =
  ## The revision with this id, or nil (never existed, or pruned).
  d.revs.getOrDefault(id, nil)

func parent*(d: Document, r: Revision): Revision {.inline.} = d.revision(r.parentId)
func redoChild*(d: Document, r: Revision): Revision {.inline.} = d.revision(r.redoId)
func children*(d: Document, r: Revision): seq[Revision] =
  for id in r.childIds: result.add d.revision(id)
func revisionCount*(d: Document): int = d.revs.len

func canRedo*(d: Document): bool {.inline.} = d.redoChild(d.current) != nil

# ------------------------------------------------------------------ anchors and listeners

proc anchor*(d: Document, pos: Pos, stickRight = false): Anchor =
  result = Anchor(pos: pos, stickRight: stickRight)
  d.anchors.add result

proc dropAnchor*(d: Document, a: Anchor) =
  let i = d.anchors.find(a)
  if i >= 0: d.anchors.del(i)

func anchorCount*(d: Document): int = d.anchors.len

proc addListener*(d: Document, fn: Listener, bulk: BulkListener = nil): int =
  ## `fn(edit, insertedEnd)` runs after every applied edit. `bulk(block)`, if
  ## given, runs once instead of `fn` per line when many whole lines are
  ## replaced at once (substitute). Returns an id for `removeListener`.
  inc d.nextListener
  d.listeners.add ListenerEntry(id: d.nextListener, fn: fn, bulk: bulk)
  d.nextListener

proc restoreHistory*(d: Document, revs: seq[Revision], currentId: int) =
  ## Replace the undo tree with one read back from disk (persistent undo):
  ## `revs[i].id == i`, `revs[0]` is the root (`parentId == -1`), every
  ## other revision's parent comes before it and lists it in `childIds`;
  ## `currentId` is the revision whose text the document holds now (it is
  ## marked saved). Raises ValueError (and changes nothing) if the tree
  ## doesn't hold together. Only for a document with no open transaction.
  if d.txn != nil: raise newException(ValueError, "a change is in progress")
  if revs.len == 0 or currentId notin 0 ..< revs.len:
    raise newException(ValueError, "broken history")
  for i, r in revs:
    if r.isNil or r.id != i: raise newException(ValueError, "broken history")
    if i == 0:
      if r.parentId != -1: raise newException(ValueError, "broken history")
    elif r.parentId notin 0 ..< i or i notin revs[r.parentId].childIds:
      raise newException(ValueError, "broken history")
    if r.edits.len != r.inverse.len: raise newException(ValueError, "broken history")
    for c in r.childIds:
      if c notin 1 ..< revs.len or revs[c].parentId != i:
        raise newException(ValueError, "broken history")
    if r.redoId != -1 and r.redoId notin r.childIds:
      raise newException(ValueError, "broken history")
  d.revs.clear()
  for r in revs:
    r.depth = if r.parentId < 0: 0 else: revs[r.parentId].depth + 1
    d.revs[r.id] = r
  d.root = revs[0]
  d.current = revs[currentId]
  d.savedRev = currentId
  d.nextId = revs.high

proc removeListener*(d: Document, id: int) =
  for i, l in d.listeners:
    if l.id == id:
      d.listeners.delete(i)
      return

proc notify(d: Document, e: Edit, insertedEnd: Pos) =
  for a in d.anchors:
    a.pos = mapPos(a.pos, e, insertedEnd, a.stickRight)
  for l in d.listeners:
    l.fn(e, insertedEnd)

proc notifyLines(d: Document, b: LineBlock) =
  for a in d.anchors:
    let hit = b.editAt(a.pos.row)
    if hit.isSome:
      a.pos = mapPos(a.pos, hit.get[0], hit.get[1], a.stickRight)
  for l in d.listeners:
    if l.bulk != nil:
      l.bulk(b)
    else:
      for e in b.edits:
        l.fn(e, (e.start.row, charCount(e.text)))

# ------------------------------------------------------------------ the primitive that changes text

proc applyRawBytes(d: Document, e: Edit, a, b: int): (Edit, Pos) =
  ## Replace bytes [a, b) (= e.start ..< e.stop). Returns (inverse, inserted end).
  let removed = d.rope.slice(a, b)
  d.rope = d.rope.replace(a, b, e.text)
  let insertedEnd = endOfInsert(e.start, e.text)
  d.notify(e, insertedEnd)
  (Edit(start: e.start, stop: insertedEnd, text: removed), insertedEnd)

proc applyRaw(d: Document, e: Edit): (Edit, Pos) =
  let a = d.toByte(e.start)
  let b = if e.stop == e.start: a else: d.toByte(e.stop)
  d.applyRawBytes(e, a, b)

proc applyBlock(d: Document, b: LineBlock) =
  d.rope = d.rope.replaceLines(b.rows, b.newLines)
  d.notifyLines(b)

proc applyAny(d: Document, c: Change): (int, int) =
  ## Apply an Edit or a LineBlock; returns the (first, last) rows it touched.
  case c.kind
  of ckBlock:
    d.applyBlock(c.blk)
    (c.blk.rows[0], c.blk.rows[^1])
  of ckEdit:
    let (_, stop) = d.applyRaw(c.edit)
    (c.edit.start.row, stop.row)

proc cursorFor(d: Document, node: Revision, top, bottom: int): Pos =
  ## Where undo/redo of `node` leaves the cursor (Vim's rule): back where the
  ## change started if that is within a line of the changed rows, else the
  ## first non-blank of the first changed row.
  if node.cursorBefore.isSome:
    let before = node.cursorBefore.get
    if top - 1 <= before.row and before.row <= bottom + 1:
      return d.clamp(before)
  let row = min(top, d.bottom)
  (row, firstNonBlank(d[row]))

proc check(d: Document, e: Edit) =
  let (r1, c1) = e.start
  let (r2, c2) = e.stop
  if not (0 <= r1 and r1 <= r2 and r2 <= d.bottom) or (r1 == r2 and c1 > c2):
    raise newException(ValueError, "bad edit range " & $e.start & ".." & $e.stop)
  if not (0 <= c1 and c1 <= d.lineLen(r1) and 0 <= c2 and c2 <= d.lineLen(r2)):
    raise newException(ValueError, "bad edit range " & $e.start & ".." & $e.stop)

# ------------------------------------------------------------------ transactions (one undo step)

proc prune(d: Document)

proc begin*(d: Document, origin = "user", cursor = none(Pos), join = false) =
  ## Open an undo step, or join the one already open. With `join`, edits are
  ## added to the current step instead of starting a new one (Vim's
  ## :undojoin), provided it is the newest leaf of the tree.
  inc d.txnDepth
  if d.txn != nil: return
  let node = d.current
  let p = d.parent(node)
  if join and node != d.root and node.childIds.len == 0 and p != nil:
    p.childIds.delete(p.childIds.find(node.id))   # commit adds it back
    d.current = p
    d.txn = node
    return
  d.txn = d.newRevision(d.current, origin)
  d.txn.cursorBefore = cursor

proc commit*(d: Document, cursor = none(Pos)): Revision {.discardable.} =
  ## Close the innermost transaction; the outermost one records the step
  ## (returned; nil when nothing was recorded).
  if d.txnDepth == 0: return nil
  dec d.txnDepth
  let txn = d.txn
  assert txn != nil
  if cursor.isSome: txn.cursorAfter = cursor
  if d.txnDepth > 0: return nil
  d.txn = nil
  if txn.edits.len == 0: return nil
  if txn.cursorBefore.isNone:
    let first = txn.edits[0]
    txn.cursorBefore = some(if first.kind == ckEdit: first.edit.start else: first.blk.start)
  if txn.cursorAfter.isNone:
    txn.cursorAfter = txn.cursorBefore
  let parent = d.parent(txn)
  parent.childIds.add txn.id
  parent.redoId = txn.id
  d.revs[txn.id] = txn
  d.current = txn
  d.prune()
  txn

proc setCursorBefore*(d: Document, cursor: Pos) =
  ## Where the open step "started" (a, A, I move the cursor first, as in Vim).
  if d.txn != nil and d.txn.edits.len == 0:
    d.txn.cursorBefore = some(cursor)

proc setCursorAfter*(d: Document, cursor: Pos) =
  ## Where the cursor ended up for the open (or just closed) step.
  if d.txn != nil:
    d.txn.cursorAfter = some(cursor)
  elif d.current != d.root:
    d.current.cursorAfter = some(cursor)

proc prune(d: Document) =
  ## Forget the oldest steps once the history is deeper than maxUndo.
  if d.maxUndo <= 0: return
  let excess = (d.current.depth - d.root.depth) - d.maxUndo
  if excess <= 0: return
  var node = d.current
  while node.depth - d.root.depth > excess:
    node = d.parent(node)
  # `node` becomes the new root: its state is now the oldest reachable one.
  # Forget everything not under it (its ancestors and their other branches).
  var stack = @[d.root.id]
  while stack.len > 0:
    let id = stack.pop()
    if id == node.id: continue
    var r: Revision
    if d.revs.pop(id, r):
      stack.add r.childIds
  node.parentId = -1
  node.edits = @[]
  node.inverse = @[]
  d.root = node

# ------------------------------------------------------------------ applying changes

proc record(d: Document, e, inverse: Edit) =
  let txn = d.txn
  if txn.edits.len > 0 and txn.edits[^1].kind == ckEdit:
    let prev = txn.edits[^1].edit
    let prevInv = txn.inverse[^1].edit
    # Typing: a pure insertion right where the previous one ended
    if prev.start == prev.stop and e.start == e.stop and prevInv.text.len == 0 and
        inverse.text.len == 0 and e.start == prevInv.stop:
      txn.edits[^1].edit.text.add e.text
      txn.inverse[^1].edit.stop = inverse.stop
      return
  txn.edits.add e.toChange
  txn.inverse.add inverse.toChange

proc apply*(d: Document, edits: openArray[Edit], origin = "user",
            cursor = none(Pos)): Option[Pos] {.discardable.} =
  ## Apply a changeset. Returns the end of the last edit's inserted text.
  ## Inside a transaction the edits join it; otherwise they form their own
  ## undo step. `cursor` is the cursor before the change, used when this
  ## call opens the step.
  let own = d.txn == nil
  if own: d.begin(origin, cursor)
  try:
    for e in edits:
      d.check(e)
      if e.isNoop: continue
      let a = d.toByte(e.start)
      let b = if e.stop == e.start: a else: d.toByte(e.stop)
      if b - a == e.text.len and d.rope.slice(a, b) == e.text:
        result = some(endOfInsert(e.start, e.text))
        continue    # replacing text with itself changes nothing
      let (inverse, stop) = d.applyRawBytes(e, a, b)
      result = some(stop)
      d.record(e, inverse)
  finally:
    if own: d.commit()

proc replace*(d: Document, start, stop: Pos, text: string, origin = "user",
              cursor = none(Pos)): Pos {.discardable.} =
  let r = d.apply([Edit(start: start, stop: stop, text: text)], origin, cursor)
  if r.isSome: r.get else: endOfInsert(start, text)

proc insert*(d: Document, pos: Pos, text: string, origin = "user",
             cursor = none(Pos)): Pos {.discardable.} =
  d.replace(pos, pos, text, origin, cursor)

proc delete*(d: Document, start, stop: Pos, origin = "user",
             cursor = none(Pos)): string {.discardable.} =
  ## Delete the range; returns the deleted text.
  result = d.getText(start, stop)
  d.replace(start, stop, "", origin, cursor)

proc setLine*(d: Document, row: int, text: string, origin = "user", cursor = none(Pos)) =
  d.replace((row, 0), (row, d.lineLen(row)), text, origin, cursor)

proc insertLines*(d: Document, at: int, newLines: openArray[string], origin = "user",
                  cursor = none(Pos)) =
  ## Insert whole lines before row `at` (at == len appends).
  if newLines.len == 0: return
  var body = ""
  for i, ln in newLines:
    if i > 0: body.add '\n'
    body.add ln
  if at >= d.len:
    let last = d.bottom
    d.insert((last, d.lineLen(last)), "\n" & body, origin, cursor)
  else:
    d.insert((at, 0), body & "\n", origin, cursor)

proc deleteLines*(d: Document, first, last: int, origin = "user",
                  cursor = none(Pos)): seq[string] {.discardable.} =
  ## Delete rows first..last inclusive; the document keeps at least one line.
  let stop = min(last, d.bottom)
  if first <= stop:
    result = d.getText((first, 0), (stop, d.lineLen(stop))).split('\n')
  if first == 0 and last >= d.bottom:
    discard d.replace((0, 0), d.endPos, "", origin, cursor)
  elif last >= d.bottom:
    let prev = first - 1
    discard d.replace((prev, d.lineLen(prev)), d.endPos, "", origin, cursor)
  else:
    discard d.replace((first, 0), (last + 1, 0), "", origin, cursor)

proc replaceLinesFrom*(d: Document, rows: sink seq[int], oldLines, newLines: sink seq[string],
                       origin = "user", cursor = none(Pos)): int {.discardable.} =
  ## `replaceLines` for a caller that already holds the current text of
  ## `rows` (`oldLines`, e.g. substitute's whole-document pass): the lines
  ## aren't read again, and the three seqs become the undo record as they are.
  doAssert rows.len == newLines.len and rows.len == oldLines.len
  var k = 0
  for i in 0 ..< rows.len:
    if oldLines[i] != newLines[i]:      # drop lines that don't change
      if k != i:
        rows[k] = rows[i]
        oldLines[k] = move oldLines[i]
        newLines[k] = move newLines[i]
      inc k
  if k == 0: return 0
  rows.setLen(k)
  oldLines.setLen(k)
  newLines.setLen(k)
  result = k
  let own = d.txn == nil
  if own: d.begin(origin, cursor)
  try:
    let blk = initLineBlock(rows, oldLines, newLines)
    d.applyBlock(blk)
    d.txn.edits.add blk.toChange
    d.txn.inverse.add blk.inverted.toChange
  finally:
    if own: d.commit()

proc replaceLines*(d: Document, rows: openArray[int], newLines: openArray[string],
                   origin = "user", cursor = none(Pos)): int {.discardable.} =
  ## Replace whole lines: `rows` ascending, `newLines[i]` (no newlines)
  ## replaces row `rows[i]`. Returns the number of lines changed. The bulk
  ## path used by substitute: one compact undo record (`LineBlock`), applied
  ## in one pass; listeners hear about the whole batch once.
  doAssert rows.len == newLines.len
  d.replaceLinesFrom(@rows, d.rope.linesAt(rows), @newLines, origin, cursor)

# ------------------------------------------------------------------ undo / redo

proc closeOpenTxn(d: Document) =
  while d.txn != nil: discard d.commit()

proc undo*(d: Document): Option[Pos] {.discardable.} =
  ## Undo one step. Returns the cursor position to restore, or none.
  d.closeOpenTxn()
  let node = d.current
  if node == d.root: return none(Pos)
  var top = high(int)
  var bottom = -1
  for i in countdown(node.inverse.high, 0):
    let (first, last) = d.applyAny(node.inverse[i])
    top = min(top, first)
    bottom = max(bottom, last)
  let parent = d.parent(node)
  parent.redoId = node.id
  d.current = parent
  some(d.cursorFor(node, top, bottom))

proc redo*(d: Document): Option[Pos] {.discardable.} =
  ## Redo along the most recently used branch. Returns the cursor, or none.
  d.closeOpenTxn()
  let node = d.redoChild(d.current)
  if node == nil: return none(Pos)
  var top = high(int)
  var bottom = -1
  for c in node.edits:
    let (first, last) = d.applyAny(c)
    top = min(top, first)
    bottom = max(bottom, last)
  d.current = node
  some(d.cursorFor(node, top, bottom))

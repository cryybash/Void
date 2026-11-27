## Persistent B-tree rope.
##
## * `Rope` is a value: copying it is one `ref` copy, and every edit returns a
##   new rope (path copying), so any old rope is an O(1) snapshot.
## * Nodes are immutable and `{.acyclic.}` (ORC's cycle collector never scans
##   them). Their fields are private to this module.
## * Leaves hold UTF-8 chunks of at most `LeafMax` bytes, never split inside a
##   code point; all leaves are at the same depth.
## * Each node caches a `Summary`: bytes, code points, newlines, UTF-16 units,
##   and line-length data (first / last / longest line, in code points).
##
## Positions: byte offsets, code-point offsets ("chars"), or (row, col) with
## col in code points. Byte offsets passed in must be code-point boundaries.
##
## Compile-time knobs (tests use tiny nodes for deep trees):
## `-d:LeafMax=999 -d:MaxKids=16` (the G3 defaults).

import std/bitops

const
  LeafMax* {.intdefine.} = 999   ## 999: a leaf string fills 1/4 of an allocator page
  MaxKids* {.intdefine.} = 16
  LeafMin* = LeafMax div 2 - 8   ## even halves of LeafTarget+1 bytes, minus a code point
  LeafTarget* = LeafMax - 4      ## slack so a cut moved to a char boundary still fits

static:
  doAssert LeafMax >= 16 and MaxKids >= 4

type
  Summary* = object
    bytes*, chars*, lines*, utf16*: int
    first*: int     ## code points before the first newline (all of them if none)
    last*: int      ## code points after the last newline (all of them if none)
    longest*: int   ## code points in the longest line

  Node* {.acyclic.} = ref object
    sum: Summary
    case leaf: bool
    of true:
      data: string
    of false:
      height: int
      kids: seq[Node]

  Rope* = object
    root: Node   ## nil = empty text

# ------------------------------------------------------------------ summaries

func `+`*(a, b: Summary): Summary {.inline.} =
  ## Monoid: summary of the concatenation.
  result.bytes = a.bytes + b.bytes
  result.chars = a.chars + b.chars
  result.lines = a.lines + b.lines
  result.utf16 = a.utf16 + b.utf16
  result.first = if a.lines == 0: a.first + b.first else: a.first
  result.last = if b.lines == 0: a.last + b.last else: b.last
  result.longest = max(max(a.longest, b.longest), a.last + b.first)

proc c_memchr(s: pointer, c: cint, n: csize_t): pointer {.
  importc: "memchr", header: "<string.h>", noSideEffect.}

const
  lo7 = 0x7F7F7F7F7F7F7F7F'u64
  hi8 = 0x8080808080808080'u64
  nlRep = 0x0A0A0A0A0A0A0A0A'u64

func countCont(s: openArray[char], a, b: int): int =
  ## UTF-8 continuation bytes in s[a ..< b] (SWAR).
  var i = a
  while i + 8 <= b:
    var x: uint64
    copyMem(x.addr, s[i].unsafeAddr, 8)
    result += countSetBits(x and not (x shl 1) and hi8)
    i += 8
  while i < b:
    if (uint8(s[i]) and 0xC0) == 0x80: inc result
    inc i

func findNl(s: openArray[char], a: int): int {.inline.} =
  ## Index of the next '\n' at or after `a`, or -1.
  if a >= s.len: return -1
  let p = c_memchr(s[a].unsafeAddr, cint('\n'), csize_t(s.len - a))
  if p.isNil: -1 else: int(cast[uint](p) - cast[uint](s[0].unsafeAddr))

func summarize*(s: openArray[char]): Summary =
  ## Totals 8 bytes at a time (SWAR): newlines, continuation bytes, 4-byte
  ## lead bytes (a surrogate pair each in UTF-16); then line lengths.
  result.bytes = s.len
  var nl, cont, astral = 0
  var i = 0
  while i + 8 <= s.len:
    var x: uint64
    copyMem(x.addr, s[i].unsafeAddr, 8)
    let y = x xor nlRep
    let nz = ((y and lo7) + lo7) or y or lo7          # high bit clear only for '\n' bytes
    nl += countSetBits(not nz)
    cont += countSetBits(x and not (x shl 1) and hi8)  # 10xxxxxx
    astral += countSetBits(x and (x shl 1) and (x shl 2) and (x shl 3) and hi8)  # 1111xxxx
    i += 8
  while i < s.len:
    let b = uint8(s[i])
    if b == 0x0A: inc nl
    if (b and 0xC0) == 0x80: inc cont
    if b >= 0xF0: inc astral
    inc i
  result.lines = nl
  result.chars = s.len - cont
  result.utf16 = result.chars + astral
  if nl == 0:
    result.first = result.chars
    result.last = result.chars
    result.longest = result.chars
    return
  # line lengths: memchr between newlines; ASCII text needs no char count
  let ascii = cont == 0
  template seg(a, b: int): int =
    (if ascii: b - a else: b - a - countCont(s, a, b))
  var start = 0
  var j = findNl(s, 0)
  result.first = seg(0, j)
  result.longest = result.first
  start = j + 1
  while true:
    j = findNl(s, start)
    if j < 0: break
    result.longest = max(result.longest, seg(start, j))
    start = j + 1
  result.last = seg(start, s.len)
  result.longest = max(result.longest, result.last)

# ------------------------------------------------------------------ helpers

proc addChars*(s: var string, part: openArray[char]) {.inline.} =
  ## Nim 2.2 has no `add(string, openArray[char])`.
  if part.len == 0: return
  let old = s.len
  s.setLen(old + part.len)
  copyMem(s[old].addr, part[0].unsafeAddr, part.len)

func charCount*(s: openArray[char]): int =
  ## Code points in UTF-8 text.
  s.len - countCont(s, 0, s.len)

func countNewlines*(s: openArray[char]): int =
  var i = 0
  while i + 8 <= s.len:
    var x: uint64
    copyMem(x.addr, s[i].unsafeAddr, 8)
    let y = x xor nlRep
    result += countSetBits(not (((y and lo7) + lo7) or y or lo7))
    i += 8
  while i < s.len:
    if s[i] == '\n': inc result
    inc i

func isBoundary*(s: openArray[char], i: int): bool {.inline.} =
  i <= 0 or i >= s.len or (uint8(s[i]) and 0xC0) != 0x80

func charsToBytes(s: openArray[char], start, n: int): int {.inline.} =
  ## Byte index after advancing `n` code points from `start` (clamped to len).
  var j = start
  var k = 0
  let t = s.len
  while j < t and k < n:
    inc j
    while j < t and (uint8(s[j]) and 0xC0) == 0x80: inc j
    inc k
  j

# ------------------------------------------------------------------ nodes

func height(n: Node): int {.inline.} =
  if n.leaf: 0 else: n.height

func summary*(n: Node): Summary {.inline.} = n.sum
func isLeaf*(n: Node): bool {.inline.} = n.leaf
func text*(n: Node): lent string {.inline.} =
  ## A leaf's text (leaves only).
  n.data

proc newLeaf(s: sink string): Node =
  let sm = summarize(s)
  result = Node(leaf: true, sum: sm)
  result.data = s

proc newBranch(kids: sink seq[Node]): Node =
  var sm = kids[0].sum
  for i in 1 .. kids.high: sm = sm + kids[i].sum
  let h = height(kids[0]) + 1
  result = Node(leaf: false, height: h, sum: sm)
  result.kids = kids

# ------------------------------------------------------------------ rope basics

func len*(r: Rope): int {.inline.} =
  ## Length in bytes.
  if r.root.isNil: 0 else: r.root.sum.bytes

func charLen*(r: Rope): int {.inline.} =
  if r.root.isNil: 0 else: r.root.sum.chars

func lineCount*(r: Rope): int {.inline.} =
  ## Number of lines (newlines + 1), like a list of lines.
  if r.root.isNil: 1 else: r.root.sum.lines + 1

func summary*(r: Rope): Summary {.inline.} =
  if r.root.isNil: Summary() else: r.root.sum

func longestLine*(r: Rope): int {.inline.} =
  ## Code points in the longest line.
  r.summary.longest

func isEmpty*(r: Rope): bool {.inline.} = r.root.isNil

func sameRoot*(a, b: Rope): bool {.inline.} =
  ## True when both are the same snapshot (O(1)).
  a.root == b.root

# ------------------------------------------------------------------ building

proc leavesFrom(s: openArray[char], dst: var seq[Node]) =
  ## Cut `s` into evenly sized leaves (each <= LeafMax, never mid code point).
  if s.len == 0: return
  let n = (s.len + LeafTarget - 1) div LeafTarget
  var start = 0
  for i in 1..n:
    var stop = if i == n: s.len else: s.len * i div n
    while stop > start and not isBoundary(s, stop): dec stop
    if stop > start:
      var t = newStringUninit(stop - start)
      copyMem(t[0].addr, s[start].unsafeAddr, stop - start)
      dst.add newLeaf(move t)
    start = stop

proc buildTree(leaves: sink seq[Node]): Node =
  ## Balanced tree over leaves (all at height 0); groups are evenly sized.
  if leaves.len == 0: return nil
  var level = leaves
  while level.len > 1:
    let groups = (level.len + MaxKids - 1) div MaxKids
    var next = newSeqOfCap[Node](groups)
    var start = 0
    for g in 1..groups:
      let stop = level.len * g div groups
      next.add newBranch(level[start ..< stop])
      start = stop
    level = move next
  result = level[0]

proc fromString*(s: openArray[char]): Rope =
  var leaves: seq[Node]
  leavesFrom(s, leaves)
  Rope(root: buildTree(move leaves))

type RopeBuilder* = object
  ## Appends text in any pieces and cuts it into leaves as it goes; the
  ## buffer keeps its capacity (no realloc per leaf).
  cur: string
  leaves: seq[Node]

proc flushFull(b: var RopeBuilder, keep = 0) =
  ## Cut full leaves off the front, never touching the last `keep` bytes.
  if b.cur.len - keep < 2 * LeafTarget: return
  var start = 0
  while b.cur.len - keep - start >= 2 * LeafTarget:
    var stop = start + LeafTarget
    while stop > start and not isBoundary(b.cur, stop): dec stop
    var t = newStringUninit(stop - start)
    copyMem(t[0].addr, b.cur[start].addr, stop - start)
    b.leaves.add newLeaf(move t)
    start = stop
  let rest = b.cur.len - start
  if rest > 0: moveMem(b.cur[0].addr, b.cur[start].addr, rest)
  b.cur.setLen(rest)

proc add*(b: var RopeBuilder, data: openArray[char]) =
  b.cur.addChars data
  b.flushFull()

proc buffer*(b: var RopeBuilder): var string {.inline.} =
  ## The text not yet cut into leaves, for loaders that read or rewrite in
  ## place (no extra copy). It must stay valid UTF-8 up to the last `keep`
  ## bytes passed to `flush`; call `flush` after growing it.
  b.cur

proc flush*(b: var RopeBuilder, keep = 0) {.inline.} =
  ## Cut full leaves from `buffer`, leaving its last `keep` bytes alone.
  b.flushFull(keep)

proc cutLeaves*(b: var RopeBuilder, s: openArray[char]): int =
  ## Cut full leaves from the front of `s` (valid UTF-8) straight into the
  ## builder, leaving fewer than 2*LeafTarget bytes; returns the bytes used.
  ## For loaders with their own read buffer. `buffer` must be empty.
  assert b.cur.len == 0
  var start = 0
  while s.len - start >= 2 * LeafTarget:
    var stop = start + LeafTarget
    while stop > start and not isBoundary(s, stop): dec stop
    var t = newStringUninit(stop - start)
    copyMem(t[0].addr, s[start].unsafeAddr, stop - start)
    b.leaves.add newLeaf(move t)
    start = stop
  start

proc finish*(b: var RopeBuilder): Rope =
  leavesFrom(b.cur, b.leaves)
  b.cur.setLen(0)
  Rope(root: buildTree(move b.leaves))

proc fromFile*(path: string): Rope =
  ## Stream the file in 4 MB blocks into one reused buffer; peak memory is the
  ## rope plus that buffer. Bytes are taken as they are (no decoding).
  const Block = 4 shl 20
  var f = open(path)
  defer: f.close()
  var leaves = newSeqOfCap[Node](max(16, int(getFileSize(f) div LeafTarget) + 1))
  var data = newString(Block + 2 * LeafTarget)
  var have = 0                      # bytes of `data` in use
  while true:
    let got = f.readBuffer(data[have].addr, Block)
    if got <= 0: break
    have += got
    var start = 0
    while have - start >= 2 * LeafTarget:
      var stop = start + LeafTarget
      while stop > start and not isBoundary(data.toOpenArray(0, have - 1), stop): dec stop
      var t = newStringUninit(stop - start)
      copyMem(t[0].addr, data[start].addr, stop - start)
      leaves.add newLeaf(move t)
      start = stop
    let rest = have - start
    if rest > 0: moveMem(data[0].addr, data[start].addr, rest)
    have = rest
  leavesFrom(data.toOpenArray(0, have - 1), leaves)
  Rope(root: buildTree(move leaves))

# ------------------------------------------------------------------ join / split

proc pack(kids: sink seq[Node]): seq[Node] =
  if kids.len <= MaxKids:
    result = @[newBranch(kids)]
  else:
    let mid = kids.len div 2
    result = @[newBranch(kids[0 ..< mid]), newBranch(kids[mid .. ^1])]

proc joinSame(a, b: Node): seq[Node] =
  ## Join two nodes of the same height into one or two nodes of that height,
  ## repairing the seam (underfull leaves/nodes are merged or rebalanced).
  if a.leaf:
    let total = a.sum.bytes + b.sum.bytes
    if total <= LeafMax:
      var s = newStringOfCap(total)
      s.add a.data
      s.add b.data
      return @[newLeaf(move s)]
    if a.sum.bytes < LeafMin or b.sum.bytes < LeafMin:
      let s = a.data & b.data
      var mid = s.len div 2
      while not isBoundary(s, mid): dec mid
      return @[newLeaf(s[0 ..< mid]), newLeaf(s[mid .. ^1])]
    return @[a, b]
  let seam = joinSame(a.kids[^1], b.kids[0])
  var kids = newSeqOfCap[Node](a.kids.len + b.kids.len + 1)
  for i in 0 ..< a.kids.high: kids.add a.kids[i]
  for s in seam: kids.add s
  for i in 1 .. b.kids.high: kids.add b.kids[i]
  pack(move kids)

proc appendTo(a, b: Node): seq[Node] =
  ## height(a) > height(b): hang b off a's right spine.
  let last = a.kids[^1]
  let sub = if height(last) == height(b): joinSame(last, b) else: appendTo(last, b)
  var kids = newSeqOfCap[Node](a.kids.len + 1)
  for i in 0 ..< a.kids.high: kids.add a.kids[i]
  for s in sub: kids.add s
  pack(move kids)

proc prependTo(a, b: Node): seq[Node] =
  ## height(b) > height(a): hang a off b's left spine.
  let first = b.kids[0]
  let sub = if height(first) == height(a): joinSame(a, first) else: prependTo(a, first)
  var kids = newSeqOfCap[Node](b.kids.len + 1)
  for s in sub: kids.add s
  for i in 1 .. b.kids.high: kids.add b.kids[i]
  pack(move kids)

proc collapse(n: Node): Node =
  result = n
  while not result.isNil and not result.leaf and result.kids.len == 1:
    result = result.kids[0]

proc join(a, b: Node): Node =
  if a.isNil: return b
  if b.isNil: return a
  let ha = height(a)
  let hb = height(b)
  let parts =
    if ha == hb: joinSame(a, b)
    elif ha > hb: appendTo(a, b)
    else: prependTo(a, b)
  if parts.len == 1: parts[0] else: newBranch(parts)

proc split(n: Node, at: int): (Node, Node) =
  ## Split at byte offset `at` (must be a char boundary).
  if n.isNil: return (nil, nil)
  if at <= 0: return (nil, n)
  if at >= n.sum.bytes: return (n, nil)
  if n.leaf:
    return (newLeaf(n.data[0 ..< at]), newLeaf(n.data[at .. ^1]))
  var off = at
  var i = 0
  while off >= n.kids[i].sum.bytes:
    off -= n.kids[i].sum.bytes
    inc i
  var left, right: Node
  if off == 0:
    left = if i > 0: newBranch(n.kids[0 ..< i]) else: nil
    right = newBranch(n.kids[i .. ^1])
  else:
    let (l, r) = split(n.kids[i], off)
    left = if i > 0: join(newBranch(n.kids[0 ..< i]), l) else: l
    right = if i < n.kids.high: join(r, newBranch(n.kids[i+1 .. ^1])) else: r
  (collapse(left), collapse(right))

proc `&`*(a, b: Rope): Rope =
  Rope(root: collapse(join(a.root, b.root)))

proc sliceRope*(r: Rope, a, b: int): Rope =
  ## Bytes [a, b) as a rope sharing r's leaves where it can.
  let (_, rest) = split(r.root, a)
  let (mid, _) = split(rest, b - a)
  Rope(root: collapse(mid))

# ------------------------------------------------------------------ editing

proc editFast(n: Node, a, b: int, text: openArray[char]): Node =
  ## Path-copy edit when [a, b) lies inside one leaf and the result fits.
  ## Returns nil when the general split/join path is needed.
  if n.leaf:
    let newLen = n.data.len - (b - a) + text.len
    if newLen < 1 or newLen > LeafMax: return nil
    var s = newStringOfCap(newLen)
    s.addChars n.data.toOpenArray(0, a - 1)
    s.addChars text
    s.addChars n.data.toOpenArray(b, n.data.high)
    return newLeaf(move s)
  var off = 0
  for i in 0 .. n.kids.high:
    let kb = n.kids[i].sum.bytes
    if b <= off + kb:
      if a < off: return nil
      let nk = editFast(n.kids[i], a - off, b - off, text)
      if nk.isNil: return nil
      var kids = n.kids
      kids[i] = nk
      return newBranch(move kids)
    off += kb
  nil

proc replace*(r: Rope, a, b: int, text: openArray[char]): Rope =
  ## Replace bytes [a, b) with `text`. Offsets must be char boundaries.
  assert 0 <= a and a <= b and b <= r.len
  if a == b and text.len == 0: return r
  if not r.root.isNil:
    let n = editFast(r.root, a, b, text)
    if not n.isNil: return Rope(root: n)
  let (left, rest) = split(r.root, a)
  let (_, right) = split(rest, b - a)
  var mid: Node = nil
  if text.len > 0:
    var leaves: seq[Node]
    leavesFrom(text, leaves)
    mid = buildTree(move leaves)
  Rope(root: collapse(join(join(left, mid), right)))

proc insert*(r: Rope, at: int, text: openArray[char]): Rope {.inline.} =
  r.replace(at, at, text)

proc delete*(r: Rope, a, b: int): Rope {.inline.} =
  r.replace(a, b, [])

# ------------------------------------------------------------------ metrics
# Read paths use {.cursor.} locals: no reference-count traffic.

proc charToByte*(r: Rope, c: int): int =
  ## Byte offset of code point `c` (clamped to the end).
  var n {.cursor.} = r.root
  if n.isNil: return 0
  var c = c
  while not n.leaf:
    var i = 0
    while i < n.kids.high and c >= n.kids[i].sum.chars:
      c -= n.kids[i].sum.chars
      result += n.kids[i].sum.bytes
      inc i
    n = n.kids[i]
  if n.sum.chars == n.sum.bytes: result += min(c, n.data.len)   # ASCII leaf
  else: result += charsToBytes(n.data, 0, c)

proc byteToChar*(r: Rope, b: int): int =
  var n {.cursor.} = r.root
  if n.isNil: return 0
  var b = b
  while not n.leaf:
    var i = 0
    while i < n.kids.high and b >= n.kids[i].sum.bytes:
      b -= n.kids[i].sum.bytes
      result += n.kids[i].sum.chars
      inc i
    n = n.kids[i]
  let e = min(b, n.data.len)
  result += e - countCont(n.data, 0, e)

type LineLoc = object
  byteOff, charOff: int   ## where the line starts
  leafOff: int            ## its byte offset inside `leaf`
  leaf {.cursor.}: Node   ## leaf holding the line start (nil for an empty rope)

proc locateLine(r: Rope, row: int): LineLoc =
  ## One descent to the start of line `row` (clamped to the end).
  var n {.cursor.} = r.root
  if n.isNil: return
  if row <= 0:
    while not n.leaf: n = n.kids[0]
    result.leaf = n
    return
  var row = row
  if row > n.sum.lines:
    result.byteOff = n.sum.bytes
    result.charOff = n.sum.chars
    return
  while not n.leaf:
    var i = 0
    while i < n.kids.high and row > n.kids[i].sum.lines:
      row -= n.kids[i].sum.lines
      result.byteOff += n.kids[i].sum.bytes
      result.charOff += n.kids[i].sum.chars
      inc i
    n = n.kids[i]
  result.leaf = n
  var j = -1
  for _ in 1 .. row:
    j = findNl(n.data, j + 1)
  # j >= 0: the descent guarantees `row` newlines in this leaf
  result.leafOff = j + 1
  result.byteOff += j + 1
  result.charOff += j + 1 - countCont(n.data, 0, j + 1)

proc lineToByte*(r: Rope, row: int): int =
  ## Byte offset where line `row` starts (clamped to the end).
  r.locateLine(row).byteOff

proc lineToChar*(r: Rope, row: int): int =
  ## Code-point offset where line `row` starts (clamped to the end).
  r.locateLine(row).charOff

proc byteToLine*(r: Rope, b: int): int =
  var n {.cursor.} = r.root
  if n.isNil: return 0
  var b = b
  while not n.leaf:
    var i = 0
    while i < n.kids.high and b >= n.kids[i].sum.bytes:
      b -= n.kids[i].sum.bytes
      result += n.kids[i].sum.lines
      inc i
    n = n.kids[i]
  result += countNewlines(n.data.toOpenArray(0, min(b, n.data.len) - 1))

proc charToLine*(r: Rope, c: int): int =
  r.byteToLine(r.charToByte(c))

# ------------------------------------------------------------------ text access

proc addSlice(n: Node, a, b: int, dst: var string) =
  if n.leaf:
    let lo = max(a, 0)
    let hi = min(b, n.data.len)
    if hi > lo: dst.addChars n.data.toOpenArray(lo, hi - 1)
    return
  var off = 0
  for k in n.kids:
    let kb = k.sum.bytes
    if off + kb > a and off < b: addSlice(k, a - off, b - off, dst)
    off += kb
    if off >= b: break

proc addSlice*(r: Rope, a, b: int, dst: var string) =
  ## Append bytes [a, b) to `dst`.
  if r.root.isNil or b <= a: return
  addSlice(r.root, a, b, dst)

proc slice*(r: Rope, a, b: int): string =
  ## Bytes [a, b).
  if r.root.isNil or b <= a: return ""
  result = newStringOfCap(b - a)
  addSlice(r.root, a, b, result)

proc charSlice*(r: Rope, a, b: int): string =
  ## Code points [a, b).
  r.slice(r.charToByte(a), r.charToByte(b))

proc `$`*(r: Rope): string = r.slice(0, r.len)

proc lineRange*(r: Rope, row: int): (int, int) =
  ## Byte range of line `row` without its newline.
  let s = r.lineToByte(row)
  let e = if row < r.lineCount - 1: r.lineToByte(row + 1) - 1 else: r.len
  (s, e)

proc addLine*(r: Rope, row: int, dst: var string) =
  ## Append line `row` (without its newline) to `dst`: one descent when the
  ## line ends inside the leaf where it starts (the usual case).
  let loc = r.locateLine(row)
  if not loc.leaf.isNil:
    template s: untyped = loc.leaf.data
    let j = findNl(s, loc.leafOff)
    if j >= 0:
      dst.addChars s.toOpenArray(loc.leafOff, j - 1)
      return
  let (a, b) = r.lineRange(row)
  r.addSlice(a, b, dst)

proc line*(r: Rope, row: int): string =
  r.addLine(row, result)

proc lineLen*(r: Rope, row: int): int =
  ## Code points in line `row` (without the newline).
  let s = r.lineToChar(row)
  let e = if row < r.lineCount - 1: r.lineToChar(row + 1) - 1 else: r.charLen
  e - s

# ------------------------------------------------------------------ (row, col) in code points

proc posToChar*(r: Rope, row, col: int): int =
  ## Code-point offset of (row, col). `col` is not clamped to the line.
  r.locateLine(row).charOff + col

proc posToByte*(r: Rope, row, col: int): int =
  ## Byte offset of (row, col): one descent when the column lies in the
  ## leaf where the line starts (the usual case).
  let loc = r.locateLine(row)
  if loc.leaf.isNil: return loc.byteOff
  template s: untyped = loc.leaf.data
  if loc.leaf.sum.chars == loc.leaf.sum.bytes:   # ASCII leaf
    if loc.leafOff + col <= s.len: return loc.byteOff + col
  else:
    var j = loc.leafOff
    var k = 0
    while j < s.len and k < col:
      inc j
      while j < s.len and (uint8(s[j]) and 0xC0) == 0x80: inc j
      inc k
    if k == col: return loc.byteOff + (j - loc.leafOff)
  r.charToByte(loc.charOff + col)

proc charToPos*(r: Rope, c: int): (int, int) =
  ## (row, col) of code point `c` (clamped to the end).
  var n {.cursor.} = r.root
  if n.isNil: return (0, 0)
  var c = min(max(c, 0), n.sum.chars)
  let c0 = c
  var row = 0
  while not n.leaf:
    var i = 0
    while i < n.kids.high and c >= n.kids[i].sum.chars:
      c -= n.kids[i].sum.chars
      row += n.kids[i].sum.lines
      inc i
    n = n.kids[i]
  let j = charsToBytes(n.data, 0, c)
  # last newline before j inside this leaf?
  var k = j - 1
  while k >= 0 and n.data[k] != '\n': dec k
  if k >= 0:
    row += countNewlines(n.data.toOpenArray(0, k))
    let col = (j - k - 1) - countCont(n.data, k + 1, j)
    return (row, col)
  (row, c0 - r.lineToChar(row))

# ------------------------------------------------------------------ iteration

iterator leaves*(r: Rope): Node =
  ## Leaves in order (use `text` / `summary` on them).
  if not r.root.isNil:
    var stack = @[(r.root, 0)]
    while stack.len > 0:
      let (n, i) = stack[^1]
      if n.leaf:
        discard stack.pop()
        yield n
      elif i < n.kids.len:
        stack[^1][1] = i + 1
        stack.add (n.kids[i], 0)
      else:
        discard stack.pop()

iterator lines*(r: Rope): string =
  ## Every line, without newlines (lineCount items).
  var cur = ""
  for lf in r.leaves:
    var start = 0
    while true:
      let j = findNl(lf.data, start)
      if j < 0:
        cur.addChars lf.data.toOpenArray(start, lf.data.high)
        break
      cur.addChars lf.data.toOpenArray(start, j - 1)
      yield cur
      cur.setLen(0)
      start = j + 1
  yield cur

# ------------------------------------------------------------------ bulk line replacement

const BulkLines* = 64   ## above this many rows, `linesAt` / `replaceLines` make one pass

proc linesAt*(r: Rope, rows: openArray[int]): seq[string] =
  ## The text of lines `rows` (ascending, distinct, in range). Many rows: one
  ## pass over the leaves, skipping leaves with no wanted line.
  result = newSeqOfCap[string](rows.len)
  if rows.len <= BulkLines:
    for row in rows: result.add r.line(row)
    return
  var k = 0
  var row = 0
  var cur = ""
  block scan:
    for lf in r.leaves:
      if row + lf.sum.lines < rows[k]:     # wanted line starts in a later leaf
        row += lf.sum.lines
        continue
      template s: untyped = lf.data
      var i = 0
      while true:
        let j = findNl(s, i)
        let want = rows[k] == row
        if want:
          cur.addChars s.toOpenArray(i, (if j < 0: s.len else: j) - 1)
        if j < 0: break
        if want:
          result.add move(cur)
          cur = ""
          inc k
          if k == rows.len: break scan
        inc row
        i = j + 1
  if k < rows.len and rows[k] == row:     # the last line (no newline after it)
    result.add move(cur)
    inc k
  assert k == rows.len, "linesAt: row out of range"

proc replaceLines*(r: Rope, rows: openArray[int], texts: openArray[string]): Rope =
  ## Replace whole lines: `texts[i]` (no newlines) becomes line `rows[i]`.
  ## `rows` ascending and distinct. Few rows: one path-copying edit each;
  ## many (`:%s`): one linear pass over the leaves.
  assert rows.len == texts.len
  if rows.len <= BulkLines:
    result = r
    for i, row in rows:
      let (s, e) = result.lineRange(row)
      result = result.replace(s, e, texts[i])
    return
  var b: RopeBuilder
  var k = 0
  var row = 0
  var repl = rows[0] == 0     # is the current line being replaced?
  if repl:
    b.add texts[0]
    k = 1
  for lf in r.leaves:
    template s: untyped = lf.data
    var i = 0
    while i < s.len:
      let j = findNl(s, i)
      if j < 0:
        if not repl: b.add s.toOpenArray(i, s.high)
        break
      if repl: b.add "\n"
      else: b.add s.toOpenArray(i, j)       # the line's rest and its newline
      inc row
      repl = k < rows.len and rows[k] == row
      if repl:
        b.add texts[k]
        inc k
      i = j + 1
  assert k == rows.len, "replaceLines: row out of range"
  b.finish()

# ------------------------------------------------------------------ checks (tests)

type TreeStats* = object
  height*, leaves*, nodes*, minLeaf*, maxLeaf*, underfullLeaves*, underfullNodes*: int

proc check*(r: Rope): TreeStats =
  ## Verify invariants; raise on violation. Returns shape statistics.
  result.minLeaf = high(int)
  if r.root.isNil: return
  result.height = height(r.root)
  proc walk(n: Node, depth: int, st: var TreeStats, isRoot: bool) =
    inc st.nodes
    if n.leaf:
      doAssert depth == st.height, "leaves at different depths"
      doAssert n.data.len > 0, "empty leaf"
      doAssert n.data.len <= LeafMax, "leaf over LeafMax"
      doAssert isBoundary(n.data, 0), "leaf starts mid code point"
      doAssert summarize(n.data) == n.sum, "leaf summary"
      inc st.leaves
      st.minLeaf = min(st.minLeaf, n.data.len)
      st.maxLeaf = max(st.maxLeaf, n.data.len)
      if n.data.len < LeafMin and not isRoot: inc st.underfullLeaves
    else:
      doAssert n.kids.len >= 1 and n.kids.len <= MaxKids, "kid count"
      doAssert not isRoot or n.kids.len >= 2, "single-kid root"
      var sm = n.kids[0].sum
      for i in 1 .. n.kids.high: sm = sm + n.kids[i].sum
      for k in n.kids:
        doAssert height(k) == n.height - 1, "kid height"
        walk(k, depth + 1, st, false)
      doAssert sm == n.sum, "branch summary"
      if n.kids.len < MaxKids div 2 and not isRoot: inc st.underfullNodes
  walk(r.root, 0, result, true)

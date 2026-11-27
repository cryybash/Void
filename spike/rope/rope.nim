## Persistent B-tree rope (P4 spike, throwaway).
##
## * Immutable nodes; every edit path-copies, so a snapshot is one `ref`.
## * Leaves hold UTF-8 chunks of at most `LeafMax` bytes, never split inside a
##   code point; all leaves are at the same depth.
## * Each node caches a `Summary` (bytes, code points, newlines, UTF-16 units).
## * Nodes are `{.acyclic.}` so ORC's cycle collector never scans them.
##
## Compile-time knobs: `-d:LeafMax=1024 -d:MaxKids=16`.

import std/bitops

const
  LeafMax* {.intdefine.} = 999   ## 999: a leaf string fills 1/4 of an allocator page
  MaxKids* {.intdefine.} = 16
  LeafMin* = LeafMax div 2 - 8   ## even halves of LeafTarget+1 bytes, minus a code point
  LeafTarget = LeafMax - 4   ## slack so a cut moved to a char boundary still fits

static:
  doAssert LeafMax >= 16 and MaxKids >= 4

type
  Summary* = object
    bytes*, chars*, lines*, utf16*: int

  Node* {.acyclic.} = ref object
    sum*: Summary
    case isLeaf*: bool
    of true:
      text*: string
    of false:
      height*: int
      kids*: seq[Node]

  Rope* = object
    root*: Node   ## nil = empty text

# ------------------------------------------------------------------ basics

func `+`*(a, b: Summary): Summary {.inline.} =
  Summary(bytes: a.bytes + b.bytes, chars: a.chars + b.chars,
          lines: a.lines + b.lines, utf16: a.utf16 + b.utf16)

func summarize*(s: openArray[char]): Summary =
  ## Counts 8 bytes at a time (SWAR): newlines, UTF-8 continuation bytes and
  ## 4-byte lead bytes (each is a surrogate pair in UTF-16).
  const
    lo7 = 0x7F7F7F7F7F7F7F7F'u64
    hi = 0x8080808080808080'u64
    nlRep = 0x0A0A0A0A0A0A0A0A'u64
  result.bytes = s.len
  var nl, cont, astral = 0
  var i = 0
  while i + 8 <= s.len:
    var x: uint64
    copyMem(x.addr, s[i].unsafeAddr, 8)
    let y = x xor nlRep
    let nz = ((y and lo7) + lo7) or y or lo7          # high bit clear only for '\n' bytes
    nl += countSetBits(not nz)
    cont += countSetBits(x and not (x shl 1) and hi)  # 10xxxxxx
    astral += countSetBits(x and (x shl 1) and (x shl 2) and (x shl 3) and hi)  # 1111xxxx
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

proc addChars*(s: var string, part: openArray[char]) {.inline.} =
  if part.len == 0: return
  let old = s.len
  s.setLen(old + part.len)
  copyMem(s[old].addr, part[0].unsafeAddr, part.len)

func countNewlines*(s: openArray[char]): int =
  const
    lo7 = 0x7F7F7F7F7F7F7F7F'u64
    nlRep = 0x0A0A0A0A0A0A0A0A'u64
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

func height*(n: Node): int {.inline.} =
  if n.isLeaf: 0 else: n.height

proc newLeaf*(s: sink string): Node =
  let sm = summarize(s)
  result = Node(isLeaf: true, sum: sm)
  result.text = s

proc newBranch*(kids: sink seq[Node]): Node =
  var sm: Summary
  for k in kids: sm = sm + k.sum
  let h = height(kids[0]) + 1
  result = Node(isLeaf: false, height: h, sum: sm)
  result.kids = kids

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

# ------------------------------------------------------------------ building

proc leavesFrom*(s: openArray[char], dst: var seq[Node]) =
  ## Cut `s` into evenly sized leaves (each <= LeafMax, never mid code point).
  if s.len == 0: return
  let n = (s.len + LeafTarget - 1) div LeafTarget
  var start = 0
  for i in 1..n:
    var stop = if i == n: s.len else: s.len * i div n
    while stop > start and not isBoundary(s, stop): dec stop
    if stop > start:
      var t = newString(stop - start)
      copyMem(t[0].addr, s[start].unsafeAddr, stop - start)
      dst.add newLeaf(move t)
    start = stop

proc buildTree*(leaves: sink seq[Node]): Node =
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

proc fromFile*(path: string): Rope =
  ## Stream the file in 4 MB blocks into one reused buffer; peak memory is the
  ## rope plus that buffer.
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
      var t = newString(stop - start)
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
  if a.isLeaf:
    let total = a.sum.bytes + b.sum.bytes
    if total <= LeafMax:
      var s = newStringOfCap(total)
      s.add a.text
      s.add b.text
      return @[newLeaf(move s)]
    if a.sum.bytes < LeafMin or b.sum.bytes < LeafMin:
      let s = a.text & b.text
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
  while not result.isNil and not result.isLeaf and result.kids.len == 1:
    result = result.kids[0]

proc join*(a, b: Node): Node =
  if a.isNil: return b
  if b.isNil: return a
  let ha = height(a)
  let hb = height(b)
  let parts =
    if ha == hb: joinSame(a, b)
    elif ha > hb: appendTo(a, b)
    else: prependTo(a, b)
  if parts.len == 1: parts[0] else: newBranch(parts)

proc split*(n: Node, at: int): (Node, Node) =
  ## Split at byte offset `at` (must be a char boundary).
  if n.isNil: return (nil, nil)
  if at <= 0: return (nil, n)
  if at >= n.sum.bytes: return (n, nil)
  if n.isLeaf:
    return (newLeaf(n.text[0 ..< at]), newLeaf(n.text[at .. ^1]))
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

# ------------------------------------------------------------------ editing

proc editFast(n: Node, a, b: int, text: openArray[char]): Node =
  ## Path-copy edit when [a, b) lies inside one leaf and the result fits.
  ## Returns nil when the general split/join path is needed.
  if n.isLeaf:
    let newLen = n.text.len - (b - a) + text.len
    if newLen < 1 or newLen > LeafMax: return nil
    var s = newStringOfCap(newLen)
    s.addChars n.text.toOpenArray(0, a - 1)
    s.addChars text
    s.addChars n.text.toOpenArray(b, n.text.high)
    return newLeaf(move s)
  var off = 0
  for i in 0 .. n.kids.high:
    let kb = n.kids[i].sum.bytes
    if b <= off + kb:
      if a < off: return nil
      let nk = editFast(n.kids[i], a - off, b - off, text)
      if nk.isNil: return nil
      var kids = n.kids
      let old = kids[i].sum
      kids[i] = nk
      result = Node(isLeaf: false, height: n.height)
      result.sum = Summary(bytes: n.sum.bytes - old.bytes + nk.sum.bytes,
                           chars: n.sum.chars - old.chars + nk.sum.chars,
                           lines: n.sum.lines - old.lines + nk.sum.lines,
                           utf16: n.sum.utf16 - old.utf16 + nk.sum.utf16)
      result.kids = move kids
      return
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

# ------------------------------------------------------------------ metrics

proc charToByte*(r: Rope, c: int): int =
  var n {.cursor.} = r.root   # read path: no reference-count traffic
  if n.isNil: return 0
  var c = c
  while not n.isLeaf:
    var i = 0
    while i < n.kids.high and c >= n.kids[i].sum.chars:
      c -= n.kids[i].sum.chars
      result += n.kids[i].sum.bytes
      inc i
    n = n.kids[i]
  var j = 0
  var cnt = 0
  let t = n.text.len
  while j < t and cnt < c:
    inc j
    while j < t and (uint8(n.text[j]) and 0xC0) == 0x80: inc j
    inc cnt
  result += j

proc byteToChar*(r: Rope, b: int): int =
  var n {.cursor.} = r.root   # read path: no reference-count traffic
  if n.isNil: return 0
  var b = b
  while not n.isLeaf:
    var i = 0
    while i < n.kids.high and b >= n.kids[i].sum.bytes:
      b -= n.kids[i].sum.bytes
      result += n.kids[i].sum.chars
      inc i
    n = n.kids[i]
  for j in 0 ..< min(b, n.text.len):
    if (uint8(n.text[j]) and 0xC0) != 0x80: inc result

proc lineToByte*(r: Rope, row: int): int =
  ## Byte offset where line `row` starts (clamped to the end).
  if row <= 0 or r.root.isNil: return 0
  var n {.cursor.} = r.root   # read path: no reference-count traffic
  var row = row
  if row > n.sum.lines: return n.sum.bytes
  while not n.isLeaf:
    var i = 0
    while i < n.kids.high and row > n.kids[i].sum.lines:
      row -= n.kids[i].sum.lines
      result += n.kids[i].sum.bytes
      inc i
    n = n.kids[i]
  var cnt = 0
  for j in 0 .. n.text.high:
    if n.text[j] == '\n':
      inc cnt
      if cnt == row: return result + j + 1
  result + n.text.len

proc byteToLine*(r: Rope, b: int): int =
  var n {.cursor.} = r.root   # read path: no reference-count traffic
  if n.isNil: return 0
  var b = b
  while not n.isLeaf:
    var i = 0
    while i < n.kids.high and b >= n.kids[i].sum.bytes:
      b -= n.kids[i].sum.bytes
      result += n.kids[i].sum.lines
      inc i
    n = n.kids[i]
  for j in 0 ..< min(b, n.text.len):
    if n.text[j] == '\n': inc result

proc addSlice(n: Node, a, b: int, dst: var string) =
  if n.isLeaf:
    let lo = max(a, 0)
    let hi = min(b, n.text.len)
    if hi > lo: dst.addChars n.text.toOpenArray(lo, hi - 1)
    return
  var off = 0
  for k in n.kids:
    let kb = k.sum.bytes
    if off + kb > a and off < b: addSlice(k, a - off, b - off, dst)
    off += kb
    if off >= b: break

proc slice*(r: Rope, a, b: int): string =
  ## Bytes [a, b).
  if r.root.isNil or b <= a: return ""
  result = newStringOfCap(b - a)
  addSlice(r.root, a, b, result)

proc `$`*(r: Rope): string = r.slice(0, r.len)

proc lineRange*(r: Rope, row: int): (int, int) =
  ## Byte range of line `row` without its newline.
  let s = r.lineToByte(row)
  let e = if row < r.lineCount - 1: r.lineToByte(row + 1) - 1 else: r.len
  (s, e)

proc line*(r: Rope, row: int): string =
  let (s, e) = r.lineRange(row)
  r.slice(s, e)

# ------------------------------------------------------------------ (row, col) in code points

proc posToChar*(r: Rope, row, col: int): int =
  r.byteToChar(r.lineToByte(row)) + col

proc charToPos*(r: Rope, c: int): (int, int) =
  let b = r.charToByte(c)
  let row = r.byteToLine(b)
  (row, c - r.byteToChar(r.lineToByte(row)))

proc posToByte*(r: Rope, row, col: int): int =
  r.charToByte(r.posToChar(row, col))

# ------------------------------------------------------------------ iteration

iterator leaves*(r: Rope): Node =
  if not r.root.isNil:
    var stack = @[(r.root, 0)]
    while stack.len > 0:
      let (n, i) = stack[^1]
      if n.isLeaf:
        discard stack.pop()
        yield n
      elif i < n.kids.len:
        stack[^1][1] = i + 1
        stack.add (n.kids[i], 0)
      else:
        discard stack.pop()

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
    if n.isLeaf:
      doAssert depth == st.height, "leaves at different depths"
      doAssert n.text.len > 0, "empty leaf"
      doAssert n.text.len <= LeafMax, "leaf over LeafMax"
      doAssert isBoundary(n.text, 0), "leaf starts mid code point"
      doAssert summarize(n.text) == n.sum, "leaf summary"
      inc st.leaves
      st.minLeaf = min(st.minLeaf, n.text.len)
      st.maxLeaf = max(st.maxLeaf, n.text.len)
      if n.text.len < LeafMin and not isRoot: inc st.underfullLeaves
    else:
      doAssert n.kids.len >= 1 and n.kids.len <= MaxKids, "kid count"
      doAssert not isRoot or n.kids.len >= 2, "single-kid root"
      var sm: Summary
      for k in n.kids:
        doAssert height(k) == n.height - 1, "kid height"
        sm = sm + k.sum
        walk(k, depth + 1, st, false)
      doAssert sm == n.sum, "branch summary"
      if n.kids.len < MaxKids div 2 and not isRoot: inc st.underfullNodes
  walk(r.root, 0, result, true)

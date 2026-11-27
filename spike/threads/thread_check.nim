## P4 threading check: can a worker read a rope snapshot while the main
## thread keeps editing (path copying shares nodes between versions)?
##
##   nim c -d:release --mm:orc       -d:reader=naive  thread_check.nim
##   nim c -d:release --mm:orc       -d:reader=cursor thread_check.nim
##   nim c -d:release --mm:atomicArc -d:reader=naive  thread_check.nim
## add `-d:useMalloc --passC:-fsanitize=thread --passL:-fsanitize=thread` for TSan.
##
## naive:  the worker uses the normal rope API (copies refs -> touches the
##         shared nodes' reference counts from two threads).
## cursor: the worker walks with {.cursor.} locals only (never touches a
##         reference count); the main thread keeps the snapshot alive.

import std/[random, os, monotimes, times, strutils, typedthreads]
import ../rope/rope

const reader {.strdefine.} = "naive"

var snap: Rope            # set before the worker starts; main keeps it alive
var expectBytes, expectLines: int

proc walkCursor(root: Node): (int, int) =
  ## Iterative DFS with cursor locals: no reference count changes.
  var stack: seq[(ptr Node, int)]
  var rootVar {.cursor.} = root
  stack.add (rootVar.addr, 0)
  var bytes, lines = 0
  while stack.len > 0:
    let top = stack[^1]
    let n {.cursor.} = top[0][]
    if n.isLeaf:
      bytes += n.text.len
      for c in n.text:
        if c == '\n': inc lines
      discard stack.pop()
    elif top[1] < n.kids.len:
      stack[^1][1] = top[1] + 1
      stack.add (n.kids[top[1]].unsafeAddr, 0)
    else:
      discard stack.pop()
  (bytes, lines)

proc worker(rounds: int) {.thread.} =
  {.cast(gcsafe).}:
    var rng = initRand(7)
    for i in 0 ..< rounds:
      when reader == "cursor":
        let (b, l) = walkCursor(snap.root)
        doAssert b == expectBytes and l == expectLines, "snapshot changed under the reader"
      else:
        var bytes = 0
        for lf in snap.leaves: bytes += lf.text.len          # ref copies
        doAssert bytes == expectBytes, "snapshot changed under the reader"
        for k in 0 ..< 2000:
          discard snap.line(rng.rand(snap.lineCount - 1))   # more ref copies

when isMainModule:
  let path = if paramCount() > 0: paramStr(1) else: "../../bench/.data/1m_lines.txt"
  let edits = if paramCount() > 1: parseInt(paramStr(2)) else: 200_000
  snap = fromFile(path)
  expectBytes = snap.len
  expectLines = snap.lineCount - 1
  var th: Thread[int]
  let t0 = getMonoTime()
  createThread(th, worker, 8)
  # main thread: keep editing a version that shares almost all nodes with snap,
  # and drop each old version (reference counts of shared nodes go up/down).
  var r = snap
  var rng = initRand(1)
  let lines = r.lineCount
  for i in 0 ..< edits:
    let b = r.posToByte(rng.rand(lines - 2), rng.rand(40))
    r = r.replace(b, b, "x")
    if i mod 5000 == 0: r = snap                      # release the whole chain again
  joinThread(th)
  doAssert snap.len == expectBytes
  echo "ok reader=", reader, " mm=", (when defined(gcAtomicArc): "atomicArc" else: "orc"),
       " secs=", (getMonoTime() - t0).inMilliseconds.float / 1000

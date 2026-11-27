## Same cases as bench.nim against moe's rope and piece table (GPL-3, not
## vendored: compile with --path:<moe>/src/moepkg/buffer_backends).
##   bench_moe <rope|piece> <case> <file>

import std/[monotimes, random, os, algorithm, posix, strutils]
import rope as moerope
import piece_table

proc now(): float = getMonoTime().ticks.float / 1e9

proc maxRssKb(): int =
  var ru: Rusage
  discard getrusage(RUSAGE_SELF, ru.addr)
  ru.ru_maxrss.int

proc median(xs: seq[float]): float =
  let s = xs.sorted
  s[s.len div 2]

template cases(T: typedesc, make: untyped, kind: string, c: string, path: string) =
  case c
  of "load":
    let t0 = now()
    let b {.inject.} = make(readFile(path))
    echo "load time=", now() - t0, " rss_kb=", maxRssKb(), " lines=", b.lineCount
  of "edits":
    var tEdit, tAll: seq[float]
    for rep in 0 ..< 5:
      let b = make(readFile(path))
      when T is PieceTable:
        var snaps: seq[PieceTableSnapshot]
      let t0 = now()
      for i in 0 ..< 200:
        when T is PieceTable: snaps.add b.takeSnapshot()
        b.insertIntoLine(500_000, 0, "x")
      let t1 = now()
      when T is PieceTable:
        let fin = b.takeSnapshot()
        for i in countdown(snaps.high, 0): b.restoreSnapshot(snaps[i])
        b.restoreSnapshot(fin)        # redo all (snapshots of the "after" states)
      let t2 = now()
      doAssert b.getLine(500_000).startsWith("xxxx")
      tEdit.add t1 - t0
      tAll.add t2 - t0
    echo "edits n=200 edit=", median(tEdit), " all=", median(tAll),
         (when T is PieceTable: "" else: " (no undo API)")
  of "typing":
    let b = make(readFile(path))
    var row = 500_000
    var col = 10
    const keys = 10_000
    var lat: seq[float]
    let t0 = now()
    for i in 0 ..< keys:
      let k0 = now()
      if i mod 60 == 59:
        b.insertIntoLine(row, col, "\n"); inc row; col = 0
      else:
        b.insertIntoLine(row, col, "y"); inc col
      var bytes = 0
      for vr in row - 25 ..< row + 25: bytes += b.getLine(vr).len
      doAssert bytes > 0
      lat.add now() - k0
    let total = now() - t0
    lat.sort
    echo "typing keys=", keys, " perkey=", total / keys, " p50=", lat[lat.len div 2],
         " p99=", lat[lat.len * 99 div 100], " max=", lat[^1]
  of "random":
    let b = make(readFile(path))
    var rng = initRand(1)
    let lines = b.lineCount
    let n = 1_000_000
    let t0 = now()
    for i in 0 ..< n:
      b.insertIntoLine(rng.rand(lines - 2), rng.rand(40), "x")
    let dt = now() - t0
    echo "random n=", n, " total=", dt, " per_s=", n.float / dt, " rss_kb=", maxRssKb()
  of "getline":
    let b = make(readFile(path))
    var rng = initRand(2)
    let lines = b.lineCount
    var total = 0
    let n = 1_000_000
    let t0 = now()
    for i in 0 ..< n: total += b.getLine(rng.rand(lines - 1)).len
    echo "getline n=", n, " per=", (now() - t0) / n.float
  of "snapshot":
    when T is PieceTable:
      let b = make(readFile(path))
      let rss0 = maxRssKb()
      var snaps: seq[PieceTableSnapshot]
      var rng = initRand(3)
      let lines = b.lineCount
      let t0 = now()
      for i in 0 ..< 100_000:
        snaps.add b.takeSnapshot()
        b.insertIntoLine(rng.rand(lines - 2), rng.rand(40), "x")
      echo "snapshot edits=100000 time=", now() - t0, " rss_before_kb=", rss0,
           " rss_after_kb=", maxRssKb()
    else:
      echo "snapshot n/a"
  else: quit "unknown case"

when isMainModule:
  let a = commandLineParams()
  if a[0] == "rope": cases(moerope.Rope, moerope.newRope, "rope", a[1], a[2])
  else: cases(PieceTable, newPieceTable, "piece", a[1], a[2])

## Undo history kept across sessions (Vim's 'undofile'). The port of
## `void/core/undofile.py`, which is the spec; same file format and names, so
## either build reads the other's.
##
## Owner decision D8: opt-in, off by default (`persistent_undo = false`),
## since the history holds deleted text. When on:
## * written on every save, one owner-only file per edited file in
##   `$XDG_STATE_HOME/void/undo/` (0700 / 0600), named by a hash of the path;
## * capped to the newest `persistent_undo_max_steps` steps before the save;
## * discarded when the file changed outside Void (size, mtime or text hash
##   differ from when it was saved), and deleted when unreadable;
## * files untouched for `persistent_undo_max_age_days` are deleted;
## * never written or read for `sensitive_paths` (the caller checks).
##
## The tree is stored whole (branches too): nodes with their parent, edits
## and inverse edits (`["e", r1, c1, r2, c2, text]` or `["b", rows, old,
## new]`), origin, cursors and time.

import std/[json, options, os, tables, times]
import ../voidcore/[document, fileio, sha256]
import ./state

const UndoVersion* = 1

proc undoDir*(): string = stateDir() / "undo"

proc undoPath*(path: string): string = undoDir() / sha256hex(path)[0 ..< 32] & ".json"

proc encChange(c: Change): JsonNode =
  case c.kind
  of ckBlock:
    var rows = newJArray()
    for r in c.blk.rows: rows.add %r
    %*["b", rows, c.blk.oldLines, c.blk.newLines]
  of ckEdit:
    let e = c.edit
    %*["e", e.start.row, e.start.col, e.stop.row, e.stop.col, e.text]

proc posJson(p: Option[Pos]): JsonNode =
  if p.isNone: newJNull() else: %*[p.get.row, p.get.col]

proc write*(d: Document, maxSteps: int) =
  ## Save `d`'s undo tree (call right after the file was written).
  var root = d.current
  for _ in 0 ..< maxSteps:            # keep maxSteps steps behind the saved state
    let p = d.parent(root)
    if p == nil: break
    root = p
  var nodes = newJArray()
  var stack = @[root]
  while stack.len > 0:
    let node = stack.pop()
    let isRoot = node == root
    var edits = newJArray()
    var inverse = newJArray()
    if not isRoot:
      for c in node.edits: edits.add encChange(c)
      for c in node.inverse: inverse.add encChange(c)
    let redo = d.redoChild(node)
    nodes.add %*{
      "id": node.id,
      "parent": (if isRoot or node.parentId < 0: newJNull() else: %node.parentId),
      "edits": edits, "inverse": inverse, "origin": node.origin,
      "before": posJson(node.cursorBefore), "after": posJson(node.cursorAfter),
      "time": node.time,
      "redo": (if redo == nil: newJNull() else: %redo.id)}
    let kids = d.children(node)
    for i in countdown(kids.high, 0): stack.add kids[i]
  let sig = fileSignature(d.path)
  if sig.isNone: raise newException(OSError, d.path & ": not found")
  let data = %*{"void_undo": UndoVersion, "path": d.path, "size": sig.get.size,
                "mtime_ns": sig.get.mtimeNs, "hash": sha256hex(d.text),
                "root": root.id, "current": d.current.id, "nodes": nodes}
  writePrivate(undoPath(d.path), $data)

proc forget*(path: string) =
  discard tryRemoveFile(undoPath(path))

proc bad() {.noreturn.} = raise newException(ValueError, "broken history")

proc getI(n: JsonNode): int =
  if n.isNil or n.kind != JInt: bad()
  n.getInt

proc getS(n: JsonNode): string =
  if n.isNil or n.kind != JString: bad()
  n.str

proc decChange(n: JsonNode): Change =
  if n.kind != JArray or n.len == 0: bad()
  case n[0].getS
  of "e":
    if n.len != 6: bad()
    initEdit((n[1].getI, n[2].getI), (n[3].getI, n[4].getI), n[5].getS).toChange
  of "b":
    if n.len != 4 or n[1].kind != JArray or n[2].kind != JArray or n[3].kind != JArray: bad()
    var rows: seq[int]
    var old, nw: seq[string]
    for x in n[1]: rows.add x.getI
    for x in n[2]: old.add x.getS
    for x in n[3]: nw.add x.getS
    if rows.len == 0 or rows.len != old.len or rows.len != nw.len: bad()
    initLineBlock(rows, old, nw).toChange
  else: bad()

proc decPos(n: JsonNode): Option[Pos] =
  if n.isNil or n.kind == JNull: return none(Pos)
  if n.kind != JArray or n.len != 2: bad()
  some((n[0].getI, n[1].getI))

proc rebuild(d: Document, data: JsonNode) =
  let nodes = data{"nodes"}
  if nodes.isNil or nodes.kind != JArray or nodes.len == 0: bad()
  var byId: Table[int, int]          # id in the file -> index here
  var revs: seq[Revision]
  for n in nodes:                    # parents come before their children
    if n.kind != JObject: bad()
    let fileId = n{"id"}.getI
    if fileId in byId: bad()
    let p = n{"parent"}
    var parent = -1
    if p.isNil or p.kind != JNull:
      let pid = p.getI
      if pid notin byId: bad()
      parent = byId[pid]
    if (parent < 0) != (revs.len == 0): bad()   # exactly one root, first
    let r = Revision(id: revs.len, parentId: parent, origin: n{"origin"}.getS,
                     redoId: -1, cursorBefore: decPos(n{"before"}),
                     cursorAfter: decPos(n{"after"}))
    let t = n{"time"}
    if t.isNil or t.kind notin {JInt, JFloat}: bad()
    r.time = t.getFloat
    let edits = n{"edits"}
    let inverse = n{"inverse"}
    if edits.isNil or inverse.isNil or edits.kind != JArray or inverse.kind != JArray: bad()
    for e in edits: r.edits.add decChange(e)
    for e in inverse: r.inverse.add decChange(e)
    if parent >= 0: revs[parent].childIds.add r.id
    byId[fileId] = r.id
    revs.add r
  for n in nodes:
    let redo = n{"redo"}
    if redo.isNil or redo.kind == JNull: continue
    let rid = redo.getI
    if rid notin byId: bad()
    revs[byId[n{"id"}.getI]].redoId = byId[rid]
  let cur = data{"current"}.getI
  if cur notin byId: bad()
  d.restoreHistory(revs, byId[cur])

proc load*(d: Document): bool =
  ## Restore the undo tree saved for `d` (just loaded from its file). True if
  ## restored. A history that no longer matches the file is deleted.
  let file = undoPath(d.path)
  if not fileExists(file): return false
  try:
    let data = parseFile(file)
    if data.kind != JObject or data{"void_undo"}.getInt(-1) != UndoVersion or
        data{"path"}.getStr != d.path:
      raise newException(ValueError, "not this file's history")
    let sig = fileSignature(d.path)
    if sig.isNone or data{"size"}.getI != sig.get.size or
        data{"mtime_ns"}.getI != sig.get.mtimeNs:
      raise newException(ValueError, "file changed outside Void")
    if data{"hash"}.getS != sha256hex(d.text):
      raise newException(ValueError, "file changed outside Void")
    d.rebuild(data)
  except CatchableError:
    forget(d.path)
    return false
  true

proc cleanup*(maxAgeDays: int) =
  ## Delete histories of files not saved for `maxAgeDays`.
  let cutoff = epochTime() - float(maxAgeDays) * 86400
  for file in walkFiles(undoDir() / "*.json"):
    try:
      if getLastModificationTime(file).toUnixFloat < cutoff: discard tryRemoveFile(file)
    except CatchableError:
      discard

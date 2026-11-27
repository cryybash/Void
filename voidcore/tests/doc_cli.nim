## Test-only driver for the differential test (tests/test_voidcore_doc.py at
## the repo root): reads one JSON command per line on stdin, runs it on a
## Document and prints one JSON line with the result and the full state.
## Not part of the library; nothing here touches the disk or the network.

import std/[json, options]
import voidcore/document

proc toJ(p: Pos): JsonNode = %[p.row, p.col]
proc toJ(p: Option[Pos]): JsonNode = (if p.isSome: toJ(p.get) else: newJNull())
proc pos(j: JsonNode): Pos = (j[0].getInt, j[1].getInt)
proc optPos(j: JsonNode, key: string): Option[Pos] =
  if j.hasKey(key) and j[key].kind != JNull: some(pos(j[key])) else: none(Pos)

proc toJ(e: Edit): JsonNode = %*{"e": [toJ(e.start), toJ(e.stop), e.text]}
proc toJ(b: LineBlock): JsonNode = %*{"b": [b.rows, b.oldLines, b.newLines]}
proc toJ(c: Change): JsonNode =
  if c.kind == ckEdit: toJ(c.edit) else: toJ(c.blk)

proc state(d: Document, anchors: seq[Anchor]): JsonNode =
  var lines = newJArray()
  for ln in d.lines: lines.add %ln
  let cur = d.current
  var edits = newJArray()
  var inv = newJArray()
  for c in cur.edits: edits.add toJ(c)
  for c in cur.inverse: inv.add toJ(c)
  var anc = newJArray()
  for a in anchors: anc.add toJ(a.pos)
  %*{"lines": lines, "rev": d.rev, "saved": d.savedRev, "root": d.root.id,
     "modified": d.modified, "can_undo": d.canUndo, "can_redo": d.canRedo,
     "in_txn": d.inTransaction, "anchors": anc,
     "cur": {"edits": edits, "inverse": inv, "origin": cur.origin,
             "cb": toJ(cur.cursorBefore), "ca": toJ(cur.cursorAfter),
             "depth": cur.depth, "children": d.children(cur).len,
             "redo": (if d.redoChild(cur).isNil: newJNull() else: %cur.redoId)}}

proc main() =
  var d = newDocument()
  var anchors: seq[Anchor]
  var events = newJArray()
  proc hook(d: Document) =
    let plain = proc (e: Edit, stop: Pos) =
      events.add %*["edit", toJ(e), toJ(stop)]
    let withBulk = proc (e: Edit, stop: Pos) =
      events.add %*["bulk-edit", toJ(e), toJ(stop)]
    let bulk = proc (b: LineBlock) =
      events.add %*["bulk", toJ(b)]
    discard d.addListener(plain)
    discard d.addListener(withBulk, bulk)
  var line: string
  while stdin.readLine(line):
    let j = parseJson(line)
    let op = j["op"].getStr
    let origin = j{"origin"}.getStr("user")
    let cursor = optPos(j, "cursor")
    var res = newJNull()
    var err = newJNull()
    events = newJArray()
    try:
      case op
      of "new":
        var ls: seq[string]
        for x in j["lines"]: ls.add x.getStr
        d = newDocument(ls, maxUndo = j{"max_undo"}.getInt(1000))
        anchors = @[]
        hook(d)
      of "apply":
        var es: seq[Edit]
        for x in j["edits"]: es.add initEdit(pos(x[0]), pos(x[1]), x[2].getStr)
        res = toJ(d.apply(es, origin, cursor))
      of "replace":
        res = toJ(d.replace(pos(j["start"]), pos(j["end"]), j["text"].getStr, origin, cursor))
      of "insert":
        res = toJ(d.insert(pos(j["start"]), j["text"].getStr, origin, cursor))
      of "delete":
        res = %d.delete(pos(j["start"]), pos(j["end"]), origin, cursor)
      of "set_line":
        d.setLine(j["row"].getInt, j["text"].getStr, origin, cursor)
      of "insert_lines":
        var ls: seq[string]
        for x in j["lines"]: ls.add x.getStr
        d.insertLines(j["at"].getInt, ls, origin, cursor)
      of "delete_lines":
        res = %d.deleteLines(j["first"].getInt, j["last"].getInt, origin, cursor)
      of "replace_lines":
        var rows: seq[int]
        var ls: seq[string]
        for x in j["rows"]: rows.add x.getInt
        for x in j["lines"]: ls.add x.getStr
        res = %d.replaceLines(rows, ls, origin, cursor)
      of "begin":
        d.begin(origin, cursor, j{"join"}.getBool(false))
      of "commit":
        let r = d.commit(cursor)
        res = (if r.isNil: newJNull() else: %r.id)
      of "undo": res = toJ(d.undo())
      of "redo": res = toJ(d.redo())
      of "mark_saved": d.markSaved()
      of "anchor":
        anchors.add d.anchor(pos(j["pos"]), j{"stick"}.getBool(false))
      of "set_cursor_before": d.setCursorBefore(pos(j["pos"]))
      of "set_cursor_after": d.setCursorAfter(pos(j["pos"]))
      of "get_text": res = %d.getText(pos(j["start"]), pos(j["end"]))
      of "clamp": res = toJ(d.clamp(pos(j["pos"])))
      else: err = %("unknown op " & op)
    except ValueError:
      err = %"ValueError"
    var outp = state(d, anchors)
    outp["result"] = res
    outp["error"] = err
    outp["events"] = events
    stdout.writeLine($outp)
    stdout.flushFile()

main()

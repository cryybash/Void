## Test-only driver for tests/test_voidcore_editor.py (repo root): one JSON
## session per line on stdin, the editor's end state as one JSON line out.
##
##   {"lines": [...], "row": R, "col": C, "keys": [raw key, ...]}
##     -> {"lines", "row", "col", "hint", "mode", "modified", "running",
##         "cmdline", "registers", "messages", "query", "selection", "pager",
##         "can_undo", "can_redo"}
##
## Raw keys are what the Python FakeScreen would deliver; they go through
## `readKeys` like the Python key reader. An exception gives {"error": msg}.

import std/[json, options]
import voidcore/[editor, headless]

proc state(ed: Editor): JsonNode =
  let t = ed.activeTab
  var lines = newJArray()
  for l in t.doc.lines: lines.add %l
  var regs = newJArray()
  for (name, ls, kind) in ed.registers.contents():
    regs.add %*[name, ls, $kind]
  var msgs = newJArray()
  for (kind, text) in ed.messages:
    msgs.add %*[$kind, text]
  let c = t.view.cursor
  let sel = t.view.selection
  %*{"lines": lines, "row": c.row, "col": c.col, "hint": c.colHint, "mode": $ed.mode,
     "modified": t.doc.modified, "running": ed.running, "cmdline": ed.cmdline,
     "registers": regs, "messages": msgs, "query": ed.search.query,
     "selection": [sel.active, $sel.mode, sel.anchorRow, sel.anchorCol],
     "pager": ed.pager.isSome, "can_undo": t.doc.canUndo, "can_redo": t.doc.canRedo}

proc main() =
  var line: string
  while stdin.readLine(line):
    let j = parseJson(line)
    var res: JsonNode
    try:
      var lines: seq[string]
      for l in j["lines"].getElems: lines.add l.getStr
      let ed = newHeadless(lines, j["row"].getInt, j["col"].getInt)
      var raw: seq[string]
      for k in j["keys"].getElems: raw.add k.getStr
      for k in readKeys(raw):
        if not ed.running: break
        ed.handleKey(k)
      res = state(ed)
      ed.close()
    except CatchableError as e:
      res = %*{"error": e.msg}
    stdout.writeLine($res)
    stdout.flushFile()

main()

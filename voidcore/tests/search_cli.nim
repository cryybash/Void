## Test-only driver for tests/test_voidcore_search.py (repo root): one JSON
## command per line on stdin, one JSON line out.
##
##   {"op": "batch", "lines": [...], "ignorecase": b, "smartcase": b,
##    "queries": [Q, ...]} -> {"results": [R, ...]}
##
## Each query runs on a fresh document made from `lines` (except "session",
## which keeps one document and one SearchState through its steps):
##   ["compile", q, smart]            -> {"caseless": b, "literal": s, "approx": b} | "error"
##   ["spans", q]                     -> [[[s, e], ...] per line] | "error"
##   ["findall", q, rows|null, first] -> [[r, c, e], ...] | "error"
##   ["findnext", q, r, c, forward]   -> [r, c] | null | "error"
##   ["subst", q, repl, rows|null, every, countOnly]
##       -> [count, lines, linesChanged, lastRow, undoOk] | "error"
##   ["confirm", q, repl, rows|null, every, steps]   steps: "y" "n" "a"
##       -> [n, lines, replacedCount, lastRow] | "error"
##   ["motion", name, r, c, count, ops]   ops: [[q, direction] | null]  a search first
##       -> [r, c] | null | "error"
##   ["literal", text, w0, w1] -> pattern;  ["template", repl] -> text
##   ["split", text, sep] -> [...];  ["upper", q] -> b

import std/[json, options, strutils]
import voidcore/[document, search, motions]

proc rowsArg(j: JsonNode): Option[seq[int]] =
  if j.kind == JNull: return none(seq[int])
  var rs: seq[int]
  for x in j.getElems: rs.add x.getInt
  some(rs)

proc linesOf(d: Document): JsonNode =
  result = newJArray()
  for i in 0 ..< d.len: result.add %d[i]

proc run(q: JsonNode, lines: seq[string], ic, sc: bool): JsonNode =
  let s = newSearchState(ic, sc)
  let d = newDocument(lines)
  case q[0].getStr
  of "compile":
    let p = s.compile(q[1].getStr, q[2].getBool)
    %*{"caseless": p.caseless, "literal": p.literal, "approx": p.approx}
  of "spans":
    let p = s.compile(q[1].getStr)
    var res = newJArray()
    for l in lines:
      var sp = newJArray()
      for (a, e) in p.lineSpans(l): sp.add %*[a, e]
      res.add sp
    res
  of "findall":
    s.findAll(d, some(q[1].getStr), rowsArg(q[2]), q[3].getBool)
    var res = newJArray()
    for i, m in s.matches: res.add %*[m.row, m.col, s.ends[i]]
    res
  of "findnext":
    s.setQuery(q[1].getStr)
    let f = s.findNext(d, (q[2].getInt, q[3].getInt), q[4].getBool)
    if f.isNone: newJNull() else: %*[f.get.row, f.get.col]
  of "subst":
    let n = s.substitute(d, q[1].getStr, q[2].getStr, rowsArg(q[3]), q[4].getBool,
                         q[5].getBool)
    let after = linesOf(d)
    while d.canUndo: discard d.undo()
    var undoOk = d.len == lines.len
    if undoOk:
      for i, l in lines:
        if d[i] != l: undoOk = false
    %*[n, after, s.linesChanged, s.lastRow, undoOk]
  of "confirm":
    let n = s.startConfirm(d, q[1].getStr, q[2].getStr, rowsArg(q[3]), q[4].getBool)
    if n > 0:
      for step in q[5].getElems:
        case step.getStr
        of "y":
          if not s.replaceCurrent(d): break
        of "n":
          if not s.skipCurrent(): break
        of "a":
          discard s.replaceRemaining(d)
          break
    %*[n, linesOf(d), s.replacedCount, s.lastRow]
  of "motion":
    var c = initLineCache(d)
    var pos = (q[2].getInt, q[3].getInt)
    let ctx = initContext(count = q[4].getInt, search = s)
    for op in q[5].getElems:
      if op.kind != JNull:
        s.findAll(d, op[0].getStr)
        s.direction = op[1].getInt
    let t = motionNamed(q[1].getStr)(c, cursorAt(pos), ctx)
    if t.isNone: newJNull() else: %*[t.get.pos.row, t.get.pos.col]
  of "literal": %literalPattern(q[1].getStr, (q[2].getBool, q[3].getBool))
  of "template": %makeTemplate(q[1].getStr)
  of "split": %splitUnescaped(q[1].getStr, q[2].getStr[0])
  of "upper": %hasUpper(q[1].getStr)
  else: %"unknown query"

proc main() =
  var line: string
  while stdin.readLine(line):
    let j = parseJson(line)
    var lines: seq[string]
    for l in j["lines"].getElems: lines.add l.getStr
    let ic = j{"ignorecase"}.getBool
    let sc = j{"smartcase"}.getBool
    var results = newJArray()
    for q in j["queries"].getElems:
      try:
        results.add run(q, lines, ic, sc)
      except PatternError as e:
        # the one nim-regex limitation the test allows: tell it apart
        results.add %(if "counted repeat" in e.msg: "error: lookaround repeat" else: "error")
      except CatchableError, Defect:
        results.add %("crash: " & getCurrentExceptionMsg())
    stdout.writeLine($(%*{"results": results}))
    stdout.flushFile()

main()

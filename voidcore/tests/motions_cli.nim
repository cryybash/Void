## Test-only driver for tests/test_voidcore_motions.py (repo root): one JSON
## command per line on stdin, one JSON line out.
##
##   {"op": "classes"} -> {"classes": "swp..."}  charClass of every code point
##   {"op": "batch", "lines": [...], "queries": [Q, ...]} -> {"results": [R, ...]}
##
## Queries on the document `lines`:
##   ["motion", name, row, col, hint, count, explicit, op, char, repeat]
##       -> null | [row, col, kind, keep_hint, to_end]
##   ["object", name, row, col, count, inner, sel]   (sel: null | [ar, ac, cr, cc])
##       -> null | [sr, sc, er, ec, kind, vr, vc, adjust]   (v = visual end)
##   ["wuc", row, col] -> null | [start, end]
## A query that raises gives "error".

import std/[json, options, unicode]
import voidcore/[document, motions, textobjects]

proc motionQuery(c: var LineCache, q: JsonNode): JsonNode =
  let name = q[1].getStr
  let cur = cursorAt((q[2].getInt, q[3].getInt), q[4].getInt)
  let ctx = initContext(q[5].getInt, q[6].getBool, q[7].getBool, q[8].getStr)
  let found = if q[9].getBool: repeatFind(name, c, cur, ctx)
              else: motionNamed(name)(c, cur, ctx)
  if found.isNone: return newJNull()
  let t = found.get
  %*[t.pos.row, t.pos.col, $t.kind, t.keepHint, t.toEnd]

proc objectQuery(c: var LineCache, q: JsonNode): JsonNode =
  let sel = if q[6].kind == JNull: none(Selection)
            else: some(((q[6][0].getInt, q[6][1].getInt), (q[6][2].getInt, q[6][3].getInt)))
  let found = textObjectNamed(q[1].getStr)(c, (q[2].getInt, q[3].getInt), q[4].getInt,
                                           q[5].getBool, sel)
  if found.isNone: return newJNull()
  let o = found.get
  let v = o.visualEnd(c)
  %*[o.start.row, o.start.col, o.stop.row, o.stop.col, $o.kind, v.row, v.col, o.adjust]

proc main() =
  var line: string
  while stdin.readLine(line):
    let j = parseJson(line)
    var res: JsonNode
    case j["op"].getStr
    of "classes":
      var s = newString(0x110000)
      for o in 0 ..< 0x110000:
        s[o] = (case charClass(Rune(o))
                of ccSpace: 's'
                of ccWord: 'w'
                of ccPunct: 'p')
      res = %*{"classes": s}
    of "batch":
      var lines: seq[string]
      for l in j["lines"].getElems: lines.add l.getStr
      let d = newDocument(lines)
      var c = initLineCache(d)
      var results = newJArray()
      for q in j["queries"].getElems:
        try:
          case q[0].getStr
          of "motion": results.add c.motionQuery(q)
          of "object": results.add c.objectQuery(q)
          of "wuc":
            let w = wordUnderCursor(c.line(q[1].getInt), q[2].getInt)
            results.add(if w.isNone: newJNull() else: %*[w.get[0], w.get[1]])
          else: results.add %"unknown query"
        except CatchableError, Defect:
          results.add %"error"
      res = %*{"results": results}
    else:
      res = %*{"error": "unknown op"}
    stdout.writeLine($res)
    stdout.flushFile()

main()

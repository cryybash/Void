## Test-only driver for tests/test_voidcore_width.py (repo root): one JSON
## command per line on stdin, one JSON line out.
##
##   {"op": "table"}  -> {"widths": "1112..."}  charWidth of every code point
##   {"op": "line", "text": T, "tab": N, "start": S, "views": [[startX, viewX, width], ...]}
##     -> {"width": displayWidth(T, N, S), "col_to_x": [...], "x_to_col": [...],
##         "render": [[offset, visible, endX], ...]}

import std/[json, unicode]
import voidcore/textwidth

proc main() =
  var line: string
  while stdin.readLine(line):
    let j = parseJson(line)
    var res: JsonNode
    case j["op"].getStr
    of "table":
      var s = newString(0x110000)
      for o in 0 ..< 0x110000:
        s[o] = char(ord('0') + charWidth(Rune(o)))
      res = %*{"widths": s}
    of "line":
      let t = j["text"].getStr
      let tab = j["tab"].getInt
      let n = t.runeLen
      let total = displayWidth(t, tab)
      var c2x, x2c, rend = newJArray()
      for c in 0 .. n + 1: c2x.add %colToX(t, c, tab)
      for x in 0 .. total + 2: x2c.add %xToCol(t, x, tab)
      for v in j["views"].getElems:
        let r = renderSegment(t, v[0].getInt, v[1].getInt, v[2].getInt, tab)
        rend.add %*[r.offset, r.visible, r.endX]
      res = %*{"width": displayWidth(t, tab, j["start"].getInt), "col_to_x": c2x,
               "x_to_col": x2c, "render": rend}
    else:
      res = %*{"error": "unknown op"}
    stdout.writeLine($res)
    stdout.flushFile()

main()

## Test-only driver for tests/test_voidcore_diff.py (repo root): one JSON
## command per line on stdin, one JSON line out.
##
##   {"op": "diff", "a": [...], "b": [...], "algo": "myers"|"patience", "max_cost": N?}
##     -> {"hunks": [[aStart, aEnd, bStart, bEnd], ...]}
##   {"op": "chars", "a": S, "b": S} -> {"hunks": [...]}  (code points)
##   {"op": "unified", "a": [...], "b": [...], "hunks": [...], "from": F, "to": T, "n": N}
##     -> {"text": S}

import std/json
import voidcore/diff

proc strs(j: JsonNode): seq[string] =
  for x in j: result.add x.getStr

proc toJson(hs: seq[Hunk]): JsonNode =
  result = newJArray()
  for h in hs: result.add %*[h.aStart, h.aEnd, h.bStart, h.bEnd]

proc main() =
  var line: string
  while stdin.readLine(line):
    let j = parseJson(line)
    var res: JsonNode
    case j["op"].getStr
    of "diff":
      let algo = if j["algo"].getStr == "patience": daPatience else: daMyers
      let cost = if j.hasKey("max_cost"): j["max_cost"].getInt else: DefaultMaxCost
      res = %*{"hunks": toJson(diff(strs(j["a"]), strs(j["b"]), algo, cost))}
    of "chars":
      res = %*{"hunks": toJson(diffChars(j["a"].getStr, j["b"].getStr))}
    of "unified":
      var hs: seq[Hunk]
      for h in j["hunks"]:
        hs.add Hunk(aStart: h[0].getInt, aEnd: h[1].getInt, bStart: h[2].getInt,
                    bEnd: h[3].getInt)
      res = %*{"text": unifiedDiff(strs(j["a"]), strs(j["b"]), hs, j["from"].getStr,
                                   j["to"].getStr, j["n"].getInt)}
    else:
      res = %*{"error": "unknown op"}
    stdout.writeLine($res)
    stdout.flushFile()

main()

## Test-only driver for tests/test_voidcore_fuzzy.py (repo root): one JSON
## command per line on stdin, one JSON line out.
##
##   {"op": "match", "pattern": P, "smart": B, "texts": [...]}
##     -> {"results": [[matched, score, positions], ...]}
##   {"op": "filter", "pattern": P, "items": [...]} -> {"order": [index...], "scores": [...]}
##   {"op": "consts"} -> the scoring constants

import std/json
import voidcore/fuzzy

proc main() =
  var line: string
  while stdin.readLine(line):
    let j = parseJson(line)
    var res: JsonNode
    case j["op"].getStr
    of "match":
      var fm = initFuzzyMatcher(j["pattern"].getStr, j["smart"].getBool)
      var outs = newJArray()
      for t in j["texts"]:
        var s: int
        var pos: seq[int]
        let ok = fm.match(t.getStr, s, pos)
        var s2: int
        doAssert fm.score(t.getStr, s2) == ok
        doAssert not ok or s2 == s
        outs.add %*[ok, (if ok: s else: 0), pos]
      res = %*{"results": outs}
    of "filter":
      var items: seq[string]
      for t in j["items"]: items.add t.getStr
      var order, scores = newJArray()
      for h in fuzzyFilter(j["pattern"].getStr, items):
        order.add %h.index
        scores.add %h.score
      res = %*{"order": order, "scores": scores}
    of "consts":
      res = %*{"match": Match, "gap_start": GapStart, "gap_ext": GapExt,
               "path": BonusPath, "boundary": BonusBoundary, "camel": BonusCamel,
               "consecutive": Consecutive, "first_mul": FirstCharMul,
               "max_cells": MaxCells}
    else:
      res = %*{"error": "unknown op"}
    stdout.writeLine($res)
    stdout.flushFile()

main()

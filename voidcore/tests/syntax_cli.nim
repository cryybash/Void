## Test-only driver for tests/test_voidcore_syntax.py (repo root): one JSON
## command per line on stdin, one JSON line out. Colours are Python's
## (void/config/colors.py); states are Python's (null, "comment",
## ["string", delim]).
##
##   {"op": "classes"} -> {"alpha": "0101...", "digit": "..."} for every code point
##   {"op": "detect", "name": N} -> {"lang": "python" | null}
##   {"op": "tok", "text": T, "lang": L, "state": S} -> {"tokens": [[text, color]...], "state": S}
##   {"op": "doc", "lines": [...], "lang": L, "sync": N, "ops": [...]}
##     ops: ["edit", r1, c1, r2, c2, text] | ["lines", rows, new_lines] | ["undo"] |
##          ["redo"] | ["tok", row]  -> {"tokens": [tokens of each "tok" op]}

import std/[json, strutils, unicode]
import voidcore/[document, syntax]

const pyColor: array[TokenKind, int] = [8, 1, 2, 3, 4, 5, 6, 10, 11, 21]

proc stateFromJson(j: JsonNode): LexState =
  if j.kind == JNull: NoState
  elif j.kind == JString: InComment
  else: inString(j[1].getStr[0])

proc stateToJson(s: LexState): JsonNode =
  case s.kind
  of lkNone: newJNull()
  of lkComment: %"comment"
  of lkString: %*["string", repeat($s.quote, 3)]

proc toksJson(line: string, toks: seq[Token]): JsonNode =
  result = newJArray()
  for t in toks:
    result.add %*[line[t.start ..< t.stop], pyColor[t.kind]]

proc langOf(j: JsonNode): Lang =
  if j.kind == JNull: langNone else: parseLang(j.getStr)

proc main() =
  var line: string
  while stdin.readLine(line):
    let j = parseJson(line)
    var res: JsonNode
    case j["op"].getStr
    of "classes":
      var a = newString(0x110000)
      var d = newString(0x110000)
      for o in 0 ..< 0x110000:
        a[o] = (if Rune(o).isPyAlpha: '1' else: '0')
        d[o] = (if Rune(o).isPyDigit: '1' else: '0')
      res = %*{"alpha": a, "digit": d}
    of "detect":
      let l = detectLanguage(j["name"].getStr)
      res = %*{"lang": (if l == langNone: newJNull() else: %l.langName)}
    of "tok":
      let t = j["text"].getStr
      let (toks, st) = tokenize(t, langOf(j["lang"]), stateFromJson(j["state"]))
      res = %*{"tokens": toksJson(t, toks), "state": stateToJson(st)}
    of "doc":
      var lines: seq[string]
      for l in j["lines"]: lines.add l.getStr
      let d = newDocument(lines)
      let h = newHighlighter(d, langOf(j["lang"]), j["sync"].getInt)
      var outs = newJArray()
      var toks: seq[Token]
      for op in j["ops"]:
        case op[0].getStr
        of "edit":
          d.replace((op[1].getInt, op[2].getInt), (op[3].getInt, op[4].getInt), op[5].getStr)
        of "lines":
          var rows: seq[int]
          var nl: seq[string]
          for r in op[1]: rows.add r.getInt
          for l in op[2]: nl.add l.getStr
          d.replaceLines(rows, nl)
        of "undo": discard d.undo()
        of "redo": discard d.redo()
        of "tok":
          h.tokens(op[1].getInt, toks)
          outs.add toksJson(h.lastLine, toks)
      h.close()
      res = %*{"tokens": outs}
    else:
      res = %*{"error": "unknown op"}
    stdout.writeLine($res)
    stdout.flushFile()

main()

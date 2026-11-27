## Test-only driver for tests/test_voidcore_fileio.py (repo root): reads one
## JSON command per line on stdin, runs it through voidcore's fileio and
## prints one JSON line. Touches only the paths the test gives it.
##
##   {"op": "load", "path": P, "default": true}  -> {"lines": [...], "fmt": {...}}
##   {"op": "save", "path": P, "lines": [...], "fmt": {...}} -> {"ok": true}
##   {"op": "sig", "path": P}                     -> {"sig": [mtime_ns, size, ino, dev] | null}
## Errors come back as {"error": message}.

import std/[json, options]
import voidcore/[rope, fileio]

proc toJ(f: FileFormat): JsonNode =
  %*{"encoding": f.encoding, "newline": f.newline, "final_newline": f.finalNewline,
     "mixed_newlines": f.mixedNewlines}

proc fmtOf(j: JsonNode): FileFormat =
  FileFormat(encoding: j["encoding"].getStr, newline: j["newline"].getStr,
             finalNewline: j["final_newline"].getBool,
             mixedNewlines: j["mixed_newlines"].getBool)

proc main() =
  var line: string
  while stdin.readLine(line):
    let j = parseJson(line)
    var res: JsonNode
    try:
      case j["op"].getStr
      of "load":
        let (r, fmt) = loadFile(j["path"].getStr, j{"default"}.getBool(true))
        var ls = newJArray()
        for ln in r.lines: ls.add %ln
        res = %*{"lines": ls, "fmt": toJ(fmt)}
      of "save":
        var b: RopeBuilder
        for i, ln in j["lines"].getElems:
          if i > 0: b.add "\n"
          b.add ln.getStr
        saveFile(j["path"].getStr, b.finish(), fmtOf(j["fmt"]))
        res = %*{"ok": true}
      of "sig":
        let s = fileSignature(j["path"].getStr)
        res = if s.isNone: %*{"sig": nil}
              else: %*{"sig": [s.get.mtimeNs, s.get.size, s.get.ino, s.get.dev]}
      else:
        res = %*{"error": "unknown op"}
    except FileOpenError, FileSaveError:
      res = %*{"error": getCurrentExceptionMsg()}
    stdout.writeLine($res)
    stdout.flushFile()

main()

## Runs the conformance suite (tests/conformance/*.toml at the repo root)
## against the Nim editor: the same cases `python -m void --headless-test`
## runs against the Python one.
##
##   conformance FILE...           run the cases, print failures and a summary
##                                 (exit 1 if any case fails)
##   conformance --json FILE...    one JSON line per case: what the editor did
##   conformance --dump FILE...    the cases as parsed, as JSON (checked against
##                                 Python's tomllib by tests/test_voidcore_conformance.py)
##
## The case files use a small part of TOML, read here without a dependency:
## `[[case]]` tables, comments, and `key = value` with basic, literal and
## multi-line strings, booleans and integers.

import std/[json, os, strutils, unicode]
import voidcore/[editor, headless]

type
  TomlError = object of ValueError

  Case = object
    file: string
    fields: JsonNode      ## key -> string / bool / int

proc fail(path: string, line: int, msg: string) {.noreturn.} =
  raise newException(TomlError, path & ":" & $line & ": " & msg)

proc parseToml(path, src: string): seq[Case] =
  ## The `[[case]]` tables of a file.
  var i = 0
  var line = 1
  var current: JsonNode = nil

  proc peek(k = 0): char = (if i + k < src.len: src[i + k] else: '\0')
  proc skipSpace() =
    while peek() in {' ', '\t'}: inc i
  proc skipComment() =
    if peek() == '#':
      while i < src.len and src[i] != '\n': inc i
  proc endOfLine() =
    skipSpace()
    skipComment()
    if i < src.len:
      if src[i] == '\r' and peek(1) == '\n': inc i
      if src[i] != '\n': fail(path, line, "expected the end of the line")
      inc i
      inc line

  proc hexEscape(n: int): string =
    if i + n > src.len: fail(path, line, "short \\u escape")
    let hex = src[i ..< i + n]
    for c in hex:
      if c notin HexDigits: fail(path, line, "bad \\u escape")
    i += n
    let code = parseHexInt(hex)
    if code > 0x10FFFF or code in 0xD800 .. 0xDFFF: fail(path, line, "bad code point")
    $Rune(code)

  proc escape(multi: bool): string =
    ## After a backslash in a basic string.
    let c = peek()
    inc i
    case c
    of 'b': "\b"
    of 't': "\t"
    of 'n': "\n"
    of 'f': "\f"
    of 'r': "\r"
    of 'e': "\x1b"
    of '"': "\""
    of '\\': "\\"
    of 'u': hexEscape(4)
    of 'U': hexEscape(8)
    else:
      if multi and c in {' ', '\t', '\r', '\n'}:
        # a line-ending backslash trims the whitespace and newlines after it
        dec i
        var j = i
        while j < src.len and src[j] in {' ', '\t'}: inc j
        if j < src.len and (src[j] == '\n' or (src[j] == '\r' and j + 1 < src.len and
                                                src[j + 1] == '\n')):
          i = j
          while i < src.len and src[i] in {' ', '\t', '\r', '\n'}:
            if src[i] == '\n': inc line
            inc i
          ""
        else:
          fail(path, line, "bad escape")
      else:
        fail(path, line, "bad escape \\" & c)

  proc checkChar(c: char) =
    if (c < ' ' and c notin {'\t', '\n', '\r'}) or c == '\x7f':
      fail(path, line, "control character in a string")

  proc stringValue(): string =
    let q = peek()
    let multi = peek(1) == q and peek(2) == q
    if multi:
      i += 3
      if peek() == '\n':
        inc i
        inc line
      elif peek() == '\r' and peek(1) == '\n':
        i += 2
        inc line
      while true:
        if i >= src.len: fail(path, line, "unterminated string")
        let c = src[i]
        if c == q and peek(1) == q and peek(2) == q:
          # up to two more quotes may end the content
          var n = 3
          while n < 5 and peek(n) == q: inc n
          for _ in 0 ..< n - 3: result.add q
          i += n
          return
        if c == '\\' and q == '"':
          inc i
          result.add escape(true)
          continue
        if c == '\r' and peek(1) == '\n':
          result.add '\n'
          i += 2
          inc line
          continue
        if c == '\n': inc line
        elif c == '\r': fail(path, line, "bare carriage return")
        checkChar(c)
        result.add c
        inc i
    else:
      inc i
      while true:
        if i >= src.len or src[i] == '\n': fail(path, line, "unterminated string")
        let c = src[i]
        if c == q:
          inc i
          return
        if c == '\\' and q == '"':
          inc i
          result.add escape(false)
          continue
        if c == '\r': fail(path, line, "carriage return in a string")
        checkChar(c)
        result.add c
        inc i

  proc value(): JsonNode =
    case peek()
    of '"', '\'':
      %stringValue()
    of 't':
      if src.continuesWith("true", i):
        i += 4
        %true
      else: fail(path, line, "bad value")
    of 'f':
      if src.continuesWith("false", i):
        i += 5
        %false
      else: fail(path, line, "bad value")
    of '-', '+', '0'..'9':
      var j = i
      if src[j] in {'-', '+'}: inc j
      while j < src.len and src[j] in {'0'..'9', '_'}: inc j
      let text = src[i ..< j].replace("_", "")
      i = j
      try: %parseInt(text)
      except ValueError: fail(path, line, "bad number")
    else:
      fail(path, line, "unsupported value")

  while i < src.len:
    skipSpace()
    let c = peek()
    if c in {'\n', '\r', '#', '\0'}:
      endOfLine()
      continue
    if c == '[':
      if not src.continuesWith("[[", i): fail(path, line, "only [[case]] tables are supported")
      i += 2
      skipSpace()
      var j = i
      while j < src.len and src[j] in {'a'..'z', 'A'..'Z', '0'..'9', '_', '-'}: inc j
      let name = src[i ..< j]
      i = j
      skipSpace()
      if not src.continuesWith("]]", i): fail(path, line, "bad table header")
      i += 2
      if name != "case": fail(path, line, "unknown table [[" & name & "]]")
      result.add Case(file: path, fields: newJObject())
      current = result[^1].fields
      endOfLine()
      continue
    var j = i
    while j < src.len and src[j] in {'a'..'z', 'A'..'Z', '0'..'9', '_', '-'}: inc j
    if j == i: fail(path, line, "expected a key")
    let key = src[i ..< j]
    i = j
    skipSpace()
    if peek() != '=': fail(path, line, "expected =")
    inc i
    skipSpace()
    if current == nil: fail(path, line, "key outside a [[case]] table")
    if key in current: fail(path, line, "duplicate key " & key)
    current[key] = value()
    endOfLine()

proc loadCases(paths: seq[string]): seq[Case] =
  for p in paths:
    result.add parseToml(p, readFile(p))

proc str(c: Case, key: string, default = ""): string =
  if key in c.fields: c.fields[key].getStr else: default

proc runCase(c: Case): (HeadlessResult, seq[string]) =
  ## The editor's end state and what differs from the case's expectations.
  let marker = c.str("marker", CursorMarker)
  let res = runKeys(c.str("before"), c.str("keys"), marker)
  var problems: seq[string]
  let got = res.text(marker)
  let want = c.str("after")
  if got != want:
    problems.add "text:\n  expected " & escapeJson(want) & "\n  got      " & escapeJson(got)
  if "mode" in c.fields and res.mode != c.fields["mode"].getStr:
    problems.add "mode: expected " & c.fields["mode"].getStr & ", got " & res.mode
  if "modified" in c.fields and res.modified != c.fields["modified"].getBool:
    problems.add "modified: expected " & $c.fields["modified"].getBool & ", got " &
                 $res.modified
  (res, problems)

proc main(): int =
  var args = commandLineParams()
  var mode = "run"
  if args.len > 0 and args[0] in ["--json", "--dump"]:
    mode = args[0][2 .. ^1]
    args = args[1 .. ^1]
  if args.len == 0:
    stderr.writeLine "usage: conformance [--json|--dump] FILE..."
    return 2
  let cases = loadCases(args)
  case mode
  of "dump":
    for c in cases:
      var j = copy(c.fields)
      j["_file"] = %c.file
      echo $j
  of "json":
    for c in cases:
      var j = %*{"file": c.file, "name": c.str("name")}
      try:
        let (res, problems) = runCase(c)
        j["text"] = %res.text(c.str("marker", CursorMarker))
        j["mode"] = %res.mode
        j["modified"] = %res.modified
        j["running"] = %res.running
        j["ok"] = %(problems.len == 0)
      except CatchableError as e:
        j["error"] = %e.msg
      echo $j
  else:
    var passed, failed, xfailed, xpassed = 0
    for c in cases:
      var ok: bool
      var msg: string
      try:
        let (_, problems) = runCase(c)
        ok = problems.len == 0
        msg = problems.join("\n")
      except CatchableError as e:
        ok = false
        msg = "error: " & e.msg
      if c.str("xfail").len > 0:
        if ok:
          inc xpassed
          echo "XPASS ", c.file, ": ", c.str("name")
        else:
          inc xfailed
      elif ok:
        inc passed
      else:
        inc failed
        echo "FAIL  ", c.file, ": ", c.str("name"), "\n", msg
    echo passed, " passed, ", failed, " failed, ", xfailed, " xfailed, ", xpassed, " xpassed"
    if failed > 0: return 1
  0

when isMainModule:
  quit(main())

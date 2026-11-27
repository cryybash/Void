## Headless driver: run key sequences against the editor without a terminal.
##
## A port of `void/headless.py`, used by the conformance runner
## (tests/conformance.nim runs tests/conformance/*.toml) and the
## differential tests. Keys go through `readKeys`, which does what the
## Python key reader (`void/ui/input.py` `read_key`) does to a queue of
## keys: an ESC followed by `[200~` starts a bracketed paste (one paste key
## up to `ESC [201~`), ESC `[I` / `[O` are focus events, anything else after
## an ESC is put back.

import std/[strutils, unicode]
import ./editor

const
  CursorMarker* = "|"
  PasteBegin = "[200~"
  PasteEnd = "\x1b[201~"

type
  HeadlessResult* = object
    lines*: seq[string]
    row*, col*: int
    mode*: string
    modified*, running*: bool

proc splitCursor*(text: string, marker = CursorMarker): (seq[string], int, int) =
  ## (lines, row, col) from text holding exactly one marker.
  if text.count(marker) != 1:
    raise newException(ValueError,
                       "text must contain exactly one cursor marker '" & marker & "'")
  var lines = text.split('\n')
  for row, line in lines:
    let i = line.find(marker)
    if i >= 0:
      let col = line[0 ..< i].runeLen
      lines[row] = line[0 ..< i] & line[i + marker.len .. ^1]
      return (lines, row, col)
  raise newException(ValueError, "unreachable")

proc joinCursor*(lines: openArray[string], row, col: int, marker = CursorMarker): string =
  var all = @lines
  let line = all[row].toRunes
  let c = min(col, line.len)
  all[row] = $line[0 ..< c] & marker & $line[c .. ^1]
  all.join("\n")

proc text*(r: HeadlessResult, marker = CursorMarker): string =
  joinCursor(r.lines, r.row, r.col, marker)

func isSpecial(k: string): bool = k.len > 0 and runeLenAt(k, 0) < k.len

proc readKeys*(raw: openArray[string]): seq[string] =
  ## The keys the editor receives from a queue of raw keys (see above).
  var i = 0
  while i < raw.len:
    let k = raw[i]
    inc i
    if k != "\x1b":
      result.add k
      continue
    var pending: seq[string]
    while pending.len < PasteBegin.len:
      if i >= raw.len: break          # nothing waiting: a plain ESC
      let nxt = raw[i]
      inc i
      pending.add nxt
      if nxt.isSpecial or not PasteBegin.startsWith(pending.join("")):
        break
    let joined = pending.join("")
    if joined == PasteBegin:
      var text, tail: string
      var done = false
      while i < raw.len:
        let ch = raw[i]
        inc i
        if ch.isSpecial: continue     # a special key inside a paste can't be text
        tail.add ch
        if PasteEnd.startsWith(tail):
          if tail == PasteEnd:
            done = true
            break
          continue
        text.add tail
        tail = ""
      if not done:
        return    # the keys ran out inside the paste (Python: KeysExhausted)
      result.add pasteKey(text.replace("\r\n", "\n").replace("\r", "\n"))
    elif joined == "[I":
      result.add FocusIn
    elif joined == "[O":
      result.add FocusOut
    else:
      result.add "\x1b"
      i -= pending.len               # put the extra keys back

proc runKeys*(before, keys: string, marker = CursorMarker,
              settings = defaultSettings()): HeadlessResult =
  ## Run `keys` (Vim notation) against `before`, return the end state.
  let (lines, row, col) = splitCursor(before, marker)
  let ed = newHeadless(lines, row, col, settings)
  defer: ed.close()
  for k in readKeys(parseKeys(keys)):
    if not ed.running: break
    ed.handleKey(k)
  let t = ed.activeTab
  var all: seq[string]
  for line in t.doc.lines: all.add line
  HeadlessResult(lines: all, row: t.view.cursor.row, col: t.view.cursor.col,
                 mode: $ed.mode, modified: t.doc.modified, running: ed.running)

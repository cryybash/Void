## Operators (d, y, c, >, <) and put (p, P), applied to a Region; registers.
##
## A port of `void/edit/operators.py` (the spec). A Region is what an
## operator acts on. It comes from a motion (`d3w`), from a doubled operator
## key (`dd`, linewise) or from a visual selection, so the same operator code
## serves normal and visual mode.
##
## The system clipboard (`"+`, `"*`) goes through a `Clipboard` the front
## end supplies; without one those registers are ordinary registers. Nothing
## here touches the terminal or runs a program.

import std/[options, strutils, tables, unicode]
import ./document, ./chars, ./view, ./motions

type
  RegionKind* = enum rkChar = "char", rkLine = "line", rkBlock = "block"

  Region* = object
    kind*: RegionKind
    start*: Pos   ## char: start; line: (firstRow, 0); block: (top, left)
    stop*: Pos    ## char: exclusive end; line: (lastRow, 0); block: (bottom, right) inclusive

  RegContent* = tuple[lines: seq[string], kind: RegionKind]

  Clipboard* = ref object
    ## The system clipboard, supplied by the front end. `copy` and `paste`
    ## raise on failure (the message lands in `Registers.error`).
    copy*: proc (text, selection: string, osc52: bool)
    paste*: proc (selection: string): string

  Registers* = ref object
    ## Vim's registers.
    ##
    ## * `""` (unnamed) is whichever register was written last; `p` reads it.
    ## * `"0` the last yank; `"1`-`"9` deletes that span lines (shifted
    ##   down), `"-` deletes within one line, `"a`-`"z` named (`"A`-`"Z`
    ##   append), `"_` black hole, `"/ "% ":` read-only (search, file name,
    ##   ex command).
    ## * `"+` / `"*`: the system clipboard through `clipboard`. The
    ##   `clipboardMode` "yank" also copies plain yanks there, "all" every
    ##   yank and delete; never when `syncAllowed` is off (sensitive paths).
    ##
    ## The editor sets `target` (the `"x` typed before the command) and
    ## `forceOne` (delete by `%`, `n`, `*`...: Vim always uses `"1`) before
    ## each command.
    regs*: Table[string, RegContent]
    unnamed*: string
    target*: string          ## "" = none
    forceOne*: bool
    syncAllowed*: bool
    special*: Table[string, proc (): string]
    clipboard*: Clipboard
    clipboardMode*: string   ## "off", "yank" or "all"
    osc52*: bool
    error*: string           ## "" = none
    clipLast: Table[string, string]

func rows*(r: Region): Slice[int] = r.start.row .. r.stop.row

# -- regions ------------------------------------------------------------------

proc regionFromMotion*(d: Document, origin: Pos, t: Target, op = "",
                       adjust = true): Region =
  ## The region an operator `op` covers from `origin` to a motion's target.
  ##
  ## Vim's special cases for multi-line characterwise motions:
  ## - `:h exclusive-linewise`: an exclusive motion ending in column 0 ends
  ##   at the end of the previous line instead, and becomes linewise when it
  ##   started at or before the first non-blank;
  ## - `:h d` (delete only): with only blanks before the start and nothing
  ##   but blanks after the end, the delete becomes linewise.
  ##
  ## `adjust=false` skips the first rule (Vim does for `it`/`at`).
  var a = min(origin, t.pos)
  var b = max(origin, t.pos)
  if t.kind == tkLinewise:
    return Region(kind: rkLine, start: (a.row, 0), stop: (b.row, 0))
  if t.kind == tkInclusive:
    b = (b.row, min(b.col + 1, d.lineLen(b.row)))
  elif adjust and a.row < b.row and b.col == 0:
    if a.col <= firstNonBlank(d[a.row]):
      return Region(kind: rkLine, start: (a.row, 0), stop: (b.row - 1, 0))
    b = (b.row - 1, d.lineLen(b.row - 1))
  if op == "delete" and a.row < b.row and isPyBlankLine(d[a.row].runeSlice(0, a.col)) and
      isPyBlankLine(d[b.row].runeSlice(b.col)):
    return Region(kind: rkLine, start: (a.row, 0), stop: (b.row, 0))
  Region(kind: rkChar, start: a, stop: b)

proc regionFromLines*(d: Document, row, count: int): Region =
  Region(kind: rkLine, start: (row, 0), stop: (min(row + count - 1, d.bottom), 0))

proc regionFromSelection*(d: Document, s: ViewSelection, c: Cursor): Region =
  var (sRow, sCol, eRow, eCol) = s.getRange(c)
  if s.mode == smLine:
    return Region(kind: rkLine, start: (sRow, 0), stop: (eRow, 0))
  if s.mode == smBlock:
    return Region(kind: rkBlock, start: (sRow, sCol), stop: (eRow, eCol))
  if c.colHint == EndOfLine and (c.row, c.col) == (eRow, eCol):
    eCol = d.lineLen(eRow)             # after $ the selection takes the line break (Vim)
  let n = d.lineLen(eRow)
  let stop = if eCol >= n and eRow < d.bottom: (eRow + 1, 0)   # ends on the line break
             else: (eRow, min(eCol + 1, n))
  Region(kind: rkChar, start: (sRow, sCol), stop: stop)

# -- registers ----------------------------------------------------------------

const
  Letters = "abcdefghijklmnopqrstuvwxyz"
  WritableRegisters* = Letters & "ABCDEFGHIJKLMNOPQRSTUVWXYZ" & "0123456789" & "\"-_+*"
  ReadonlyRegisters* = "/%:."

func isRegisterName*(k: string): bool =
  k.len == 1 and (k[0] in WritableRegisters or k[0] in ReadonlyRegisters)

func isReadonlyRegister*(k: string): bool = k.len == 1 and k[0] in ReadonlyRegisters

func isUpperName(k: string): bool = k.len == 1 and k[0] in {'A'..'Z'}
func lowerName(k: string): string =
  if k.isUpperName: $chr(ord(k[0]) + 32) else: k

proc clipboardText*(lines: seq[string], kind: RegionKind): string =
  ## Register contents as clipboard text: linewise text ends with a newline.
  for i, l in lines:
    if i > 0: result.add '\n'
    result.add l
  if kind == rkLine: result.add '\n'

proc splitNl*(s: string): seq[string] =
  ## Python's `s.split("\n")`.
  var cur = ""
  for ch in s:
    if ch == '\n':
      result.add cur
      cur = ""
    else:
      cur.add ch
  result.add cur

proc fromClipboardText*(text: string): RegContent =
  ## Clipboard text as (lines, kind): a final newline makes it linewise (Vim).
  if text.len > 0 and text[^1] == '\n':
    return (splitNl(text[0 ..< ^1]), rkLine)
  (splitNl(text), rkChar)

proc newRegisters*(clipboard: Clipboard = nil, clipboardMode = "off",
                   osc52 = false): Registers =
  Registers(unnamed: "0", syncAllowed: true, clipboard: clipboard,
            clipboardMode: clipboardMode, osc52: osc52)

proc copyTo(r: Registers, selection: string, lines: seq[string], kind: RegionKind) =
  r.regs[selection] = (lines, kind)
  if r.clipboard == nil: return
  let text = clipboardText(lines, kind)
  try:
    r.clipboard.copy(text, selection, r.osc52)
    r.clipLast[selection] = text
  except CatchableError as e:
    r.error = "Clipboard: " & e.msg

proc write(r: Registers, name: string, lines: seq[string], kind: RegionKind) =
  let low = lowerName(name)
  var lines = lines
  var kind = kind
  if name.isUpperName and low in r.regs:
    let (oldLines, oldKind) = r.regs[low]
    if kind == rkLine:
      lines = oldLines & lines
      kind = rkLine
    elif oldKind == rkChar:
      lines = oldLines[0 ..< ^1] & @[oldLines[^1] & lines[0]] & lines[1 .. ^1]
    else:
      lines = oldLines & lines
      kind = oldKind
  r.regs[low] = (lines, kind)
  r.unnamed = low
  if low == "+" or low == "*":
    r.copyTo(low, lines, kind)

proc store*(r: Registers, lines: seq[string], kind: RegionKind, op: string) =
  ## Store yanked (`op="yank"`) or deleted text by Vim's rules.
  var name = r.target
  if name == "\"": name = ""
  if name == "_": return
  let appending = name.isUpperName
  if name.len > 0:
    r.write(name, lines, kind)
  if op == "yank":
    if name.len == 0:
      r.regs["0"] = (lines, kind)
      r.unnamed = "0"
  else:
    if kind == rkLine or lines.len > 1 or r.forceOne:
      for n in countdown(9, 2):
        let prev = $(n - 1)
        if prev in r.regs:
          r.regs[$n] = r.regs[prev]
      r.regs["1"] = (lines, kind)
      if not appending:
        r.unnamed = "1"
    if name.len == 0 and kind != rkLine and lines.len == 1:
      r.regs["-"] = (lines, kind)
      r.unnamed = "-"
  if name.len == 0 and r.syncAllowed:
    if r.clipboardMode == "all" or (r.clipboardMode == "yank" and op == "yank"):
      r.copyTo("+", lines, kind)

proc set*(r: Registers, lines: seq[string], kind: RegionKind) =
  ## Store text the way a yank does.
  r.store(lines, kind, "yank")

proc pasteFrom(r: Registers, selection: string, quiet = false): Option[RegContent] =
  ## The clipboard's contents, or none to use the register's own copy (no
  ## clipboard, or it still holds what Void put there).
  if r.clipboard == nil: return
  var text: string
  try:
    text = r.clipboard.paste(selection)
  except CatchableError as e:
    if not quiet: r.error = "Clipboard: " & e.msg
    return
  if selection in r.clipLast and text == r.clipLast[selection] and selection in r.regs:
    return
  some fromClipboardText(text)

proc get*(r: Registers): RegContent =
  ## (lines, kind) of the target register (the unnamed one by default).
  var name = r.target
  if name.len == 0 or name == "\"":
    if r.clipboardMode == "all":
      let pasted = r.pasteFrom("+", quiet = true)
      if pasted.isSome: return pasted.get
    name = r.unnamed
  name = lowerName(name)
  if name == "+" or name == "*":
    let pasted = r.pasteFrom(name)
    if pasted.isSome: return pasted.get
  if name in r.special:
    let text = r.special[name]()
    return ((if text.len > 0: splitNl(text) else: @[]), rkChar)
  if name == "_":
    return (@[], rkChar)
  r.regs.getOrDefault(name, (newSeq[string](), rkChar))

proc contents*(r: Registers): seq[(string, seq[string], RegionKind)] =
  ## (name, lines, kind) of every stored register, for :registers. Never
  ## reads the system clipboard.
  for ch in "\"0123456789-" & Letters & "+*":
    let name = $ch
    let key = if name == "\"": r.unnamed else: name
    if key in r.regs:
      let (lines, kind) = r.regs[key]
      result.add (name, lines, kind)
  for ch in "/%:":
    let name = $ch
    if name in r.special:
      let text = r.special[name]()
      if text.len > 0:
        result.add (name, splitNl(text), rkChar)

# -- reading a region ---------------------------------------------------------

proc blockCols(n, left, right: int): (int, int) {.inline.} =
  (min(left, n), min(right + 1, n))

proc regionText*(d: Document, region: Region): RegContent =
  ## The region's contents as (lines, register kind).
  case region.kind
  of rkLine:
    var lines: seq[string]
    for row in region.rows: lines.add d[row]
    (lines, rkLine)
  of rkBlock:
    var pieces: seq[string]
    for row in region.rows:
      let line = d[row]
      let (a, b) = blockCols(line.runeLen, region.start.col, region.stop.col)
      pieces.add line.runeSlice(a, b)
    (pieces, rkBlock)
  of rkChar:
    (splitNl(d.getText(region.start, region.stop)), rkChar)

func isEmpty(r: Region): bool = r.kind == rkChar and r.start == r.stop

# -- operators ----------------------------------------------------------------
# Each takes (doc, cursor, registers, region, visual) and returns true to
# switch to insert mode.

type Operator* = proc (d: Document, c: Cursor, regs: Registers, region: Region,
                       visual: bool): bool {.closure.}

proc opDelete*(d: Document, c: Cursor, regs: Registers, region: Region,
               visual = false): bool {.discardable.} =
  if region.isEmpty: return false
  let (lines, kind) = regionText(d, region)
  regs.store(lines, kind, "delete")
  case region.kind
  of rkLine:
    let first = region.start.row
    d.deleteLines(first, region.stop.row)
    let row = min(first, d.bottom)
    c.pos = (row, firstNonBlank(d[row]))
  of rkBlock:
    for row in region.rows:
      let (a, b) = blockCols(d.lineLen(row), region.start.col, region.stop.col)
      if a < b:
        d.delete((row, a), (row, b))
    c.pos = region.start
  of rkChar:
    d.delete(region.start, region.stop)
    c.pos = region.start
  c.clamp(d)
  false

proc opYank*(d: Document, c: Cursor, regs: Registers, region: Region,
             visual = false): bool {.discardable.} =
  if region.isEmpty: return false
  let (lines, kind) = regionText(d, region)
  regs.store(lines, kind, "yank")
  if region.kind == rkLine:
    c.pos = (region.start.row, if visual: 0 else: c.col)
  else:
    c.pos = region.start
  c.clamp(d)
  false

proc opChange*(d: Document, c: Cursor, regs: Registers, region: Region,
               visual = false, keepIndent = false): bool {.discardable.} =
  ## c: delete the region and insert. Linewise (cc, S) keeps the first
  ## line's indent when `keepIndent` (Vim with 'autoindent').
  if region.kind == rkLine:
    let (lines, kind) = regionText(d, region)
    regs.store(lines, kind, "delete")
    let (first, last) = (region.start.row, region.stop.row)
    let line = d[first]
    let indent = if keepIndent: line.runeSlice(0, firstNonBlank(line)) else: ""
    d.replace((first, 0), (last, d.lineLen(last)), indent)
    c.pos = (first, indent.runeLen)
    return true
  opDelete(d, c, regs, region, visual)
  c.pos = region.start
  true

proc indentRows(d: Document, rows: Slice[int], indentStr: string, direction: int) =
  let width = indentStr.len
  for row in rows:
    let line = d[row]
    if direction > 0:
      if line.len > 0:
        d.insert((row, 0), indentStr)
      continue
    var remove: int
    if line.len >= width and line[0 ..< width] == indentStr:
      remove = width
    elif line.len > 0 and line[0] == '\t':
      remove = 1
    else:
      var spaces = 0
      while spaces < line.len and line[spaces] == ' ': inc spaces
      remove = min(spaces, width)
    if remove > 0:
      d.delete((row, 0), (row, remove))

proc makeIndentOp*(indentStr: string, direction: int): Operator =
  result = proc (d: Document, c: Cursor, regs: Registers, region: Region,
                 visual: bool): bool =
    let first = region.start.row
    indentRows(d, region.rows, indentStr, direction)
    c.pos = (first, firstNonBlank(d[first]))
    false

# -- put ----------------------------------------------------------------------

proc put*(d: Document, c: Cursor, regs: Registers, after: bool, count = 1): bool =
  ## Paste the register the way it was yanked (vim's p / P), `count` times.
  ## Returns true if it changed.
  var (lines, kind) = regs.get()
  if lines.len == 0 or (lines == @[""] and kind != rkLine):
    return false
  if count > 1:
    case kind
    of rkLine:
      var all: seq[string]
      for _ in 0 ..< count: all.add lines
      lines = all
    of rkBlock:
      for p in lines.mitems:
        let piece = p
        p = ""
        for _ in 0 ..< count: p.add piece
    of rkChar:
      let text = clipboardText(lines, rkChar)
      var all = ""
      for _ in 0 ..< count: all.add text      # repeated back to back
      lines = splitNl(all)

  if kind == rkLine:
    let at = if after: c.row + 1 else: c.row
    d.insertLines(at, lines)
    c.pos = (at, firstNonBlank(d[at]))
    return true

  let n = d.lineLen(c.row)
  var col = if after and n > 0: c.col + 1 else: c.col
  if kind == rkBlock:
    for i, piece in lines:
      let row = c.row + i
      if row > d.bottom:
        d.insertLines(d.bottom + 1, [""])
      let cur = d.lineLen(row)
      if cur < col:
        d.insert((row, cur), spaces(col - cur))
      d.insert((row, col), piece)
    c.pos = (c.row, col)
    return true

  col = min(col, n)
  let startRow = c.row
  let stop = d.insert((startRow, col), clipboardText(lines, rkChar))
  if stop.row == startRow:
    c.pos = (startRow, max(stop.col - 1, 0))   # on the last pasted character
  else:
    c.pos = (startRow, col)                    # multi-line: at the start
  true


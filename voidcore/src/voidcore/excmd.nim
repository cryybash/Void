## Ex command-line ranges: `:5`, `:.,$`, `:%`, `:'<,'>`, `:.+2,$-1`.
##
## A port of `void/modes/excmd.py`. `parseRange` splits the range off a
## command and turns it into rows (0-based). It knows nothing about the
## commands themselves (see `runCommand` in editor.nim).

import std/[strutils, tables, unicode]
import ./document, ./chars

type
  ExError* = object of ValueError
    ## A bad range; the message is shown as is.

  ExRange* = object
    first*, last*: int
    rest*: string        ## the command after the range
    ranged*: bool        ## a range was given

proc exError(msg: string) {.noreturn.} =
  raise newException(ExError, msg)

proc number(cmd: string, i: var int): int =
  ## Digits at cmd[i..] (ASCII only, as in Vim).
  while i < cmd.len and cmd[i] in Digits:
    result = result * 10 + (ord(cmd[i]) - ord('0'))
    inc i

proc address(cmd: string, i: var int, d: Document, row: int,
             marks: Table[string, int]): (bool, int) =
  ## One address at cmd[i..]: (found, row); `i` moves past it.
  var found = false
  var base = 0
  if i < cmd.len:
    let ch = cmd[i]
    if ch in Digits:
      base = number(cmd, i) - 1
      found = true
    elif ch == '.':
      base = row
      found = true
      inc i
    elif ch == '$':
      base = d.bottom
      found = true
      inc i
    elif ch == '\'' and i + 1 < cmd.len:
      let n = runeLenAt(cmd, i + 1)
      let mark = cmd[i + 1 ..< i + 1 + n]
      if mark notin marks:
        exError("E20: Mark not set: '" & mark)
      base = marks[mark]
      found = true
      i += 1 + n
  while i < cmd.len and cmd[i] in {'+', '-'}:
    let sign = if cmd[i] == '+': 1 else: -1
    var j = i + 1
    let step = if j < cmd.len and cmd[j] in Digits: number(cmd, j) else: 1
    i = j
    if not found:
      base = row
      found = true
    base += sign * step
  (found, base)

proc parseRange*(cmd: string, d: Document, row: int,
                 marks = initTable[string, int]()): ExRange =
  ## The rows a command applies to and the command after the range.
  ##
  ## Without a range both rows are the cursor's. Rows past the end raise
  ## ExError (E16), except for a lone address (`:999` goes to the last line,
  ## as in interactive Vim): then `last` is clamped.
  var a = 0
  while a < cmd.len and cmd[a] in {' ', ':'}: inc a
  let cmd = cmd[a .. ^1]
  if cmd.startsWith("%"):
    return ExRange(first: 0, last: d.bottom, rest: pyLstrip(cmd[1 .. ^1]), ranged: true)
  var i = 0
  var row = row
  var (hasFirst, first) = address(cmd, i, d, row, marks)
  var last = first
  var hasLast = hasFirst
  if i < cmd.len and cmd[i] in {',', ';'}:
    if not hasFirst:
      first = row
      hasFirst = true
    if cmd[i] == ';':
      row = first
    inc i
    (hasLast, last) = address(cmd, i, d, row, marks)
    if not hasLast:
      last = row
  if not hasFirst:
    return ExRange(first: row, last: row, rest: cmd, ranged: false)
  let rest = pyLstrip(cmd[i .. ^1])
  if rest.len == 0:                 # a lone address: go to that line
    return ExRange(first: first, last: max(0, min(last, d.bottom)), rest: rest, ranged: true)
  if not (first in 0 .. d.bottom and last in 0 .. d.bottom):
    exError("E16: Invalid range")
  if first > last:
    swap(first, last)               # Vim asks; swapping is what it offers
  ExRange(first: first, last: last, rest: rest, ranged: true)

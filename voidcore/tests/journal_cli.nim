## Test driver for `tests/test_voidcore_journal.py` (repo root): opens FILE in
## the real editor + Files (state under $XDG_STATE_HOME), feeds each KEYS
## argument in turn and prints one JSON line per argument: the buffer text,
## whether it is modified and the last message. Then exits without `:q`, like
## a crash, so a journal it wrote stays behind.
##
##   journal_cli [--undo] [--max-steps N] [--swap-mb N] FILE KEYS...

import std/[json, os, strutils]
import voidcore/editor
import voidui/[config, files]

var s = config.defaultSettings()
var args = commandLineParams()
while args.len > 0 and args[0].startsWith("--"):
  case args[0]
  of "--undo": s.persistentUndo = true
  of "--max-steps":
    s.persistentUndoMaxSteps = parseInt(args[1])
    args.delete(0)
  of "--swap-mb":
    s.swapMaxMb = parseInt(args[1])
    args.delete(0)
  else: quit("unknown option " & args[0], 2)
  args.delete(0)
let ed = newEditor()
let f = newFiles(ed, s)
doAssert f.openFile(args[0]) != nil
for keys in args[1 .. ^1]:
  ed.feed(keys)
  echo $(%*{"text": ed.doc.text, "modified": ed.doc.modified, "message": ed.lastMessage})
quit(0)

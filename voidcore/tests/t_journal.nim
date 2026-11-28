## The crash journal (`voidui/journal.nim`) and persistent undo
## (`voidui/undofile.nim`) through the real editor + Files, as the Python
## tests do (`tests/test_swap.py`, `tests/test_undofile.py`). A "crash" is an
## editor dropped without `:q`, which leaves its journal behind.

import std/[json, options, os, posix, random, sequtils, strutils, times]
import unittest2
import voidcore/[document, editor, sha256]
import voidui/[config, files, journal, state, undofile]

let tmp = getTempDir() / "voidjournal-test-" & $getCurrentProcessId()
removeDir(tmp)
createDir(tmp)
let stateHome = tmp / "state"
putEnv("XDG_STATE_HOME", stateHome)
var counter = 0

proc freshDir(): string =
  inc counter
  result = tmp / "case" & $counter
  createDir(result)
  removeDir(stateHome)

proc swapFiles(): seq[string] =
  for f in walkFiles(swapDir() / "*.jsonl"): result.add f

proc undoFiles(): seq[string] =
  for f in walkFiles(undoDir() / "*.json"): result.add f

proc open(path: string, s = config.defaultSettings()): (Editor, Files) =
  let ed = newEditor()
  let f = newFiles(ed, s)
  if path.len > 0: discard f.openFile(path)
  else: ed.addTab(f.newFileTab())
  (ed, f)

proc text(ed: Editor): string = ed.doc.text

proc errors(ed: Editor): seq[string] =
  for (k, t) in ed.messages:
    if k == mkError: result.add t

proc modeOf(path: string): int =
  var st: Stat
  doAssert stat(path.cstring, st) == 0
  st.st_mode.int and 0o777

proc undoOn(): Settings =
  result = config.defaultSettings()
  result.persistentUndo = true

suite "sha256":
  test "matches hashlib":
    check sha256hex("") == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
    check sha256hex("abc") == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
    check sha256hex(repeat('a', 1000)) ==
      "41edece42d63e8d9bf515a9ba6932e1c20cbc9f5a5d134645adb5db1b9737ea3"

suite "crash journal":
  test "on by default; :w deletes it; :q deletes it":
    check config.defaultSettings().swapJournal
    let dir = freshDir()
    writeFile(dir / "a.txt", "hello\n")
    let (ed, _) = open(dir / "a.txt")
    ed.feed("x")
    check swapFiles().len == 1
    ed.feed(":w<CR>")
    check swapFiles().len == 0
    ed.feed("x")
    check swapFiles().len == 1
    ed.feed(":q!<CR>")
    check swapFiles().len == 0
    ed.close()

  test "off writes nothing":
    let dir = freshDir()
    writeFile(dir / "a.txt", "hello\n")
    var s = config.defaultSettings()
    s.swapJournal = false
    let (ed, _) = open(dir / "a.txt", s)
    ed.feed("xx")
    check not dirExists(swapDir())
    ed.close()

  test "owner-only, and the name hides the path":
    let dir = freshDir()
    writeFile(dir / "plain-name.txt", "hello\n")
    discard umask(0o022)
    let (ed, _) = open(dir / "plain-name.txt")
    ed.feed("x")
    let files = swapFiles()
    check files.len == 1
    check modeOf(files[0]) == 0o600
    check modeOf(swapDir()) == 0o700
    check "plain" notin files[0]
    check files[0].extractFilename ==
      sha256hex(normalizePath(dir / "plain-name.txt"))[0 ..< 32] & ".jsonl"
    ed.close()

  test "closing a tab deletes its journal":
    let dir = freshDir()
    writeFile(dir / "a.txt", "a\n")
    writeFile(dir / "b.txt", "b\n")
    let (ed, f) = open(dir / "a.txt")
    discard f.openFile(dir / "b.txt")
    ed.feed("x")
    check swapFiles().len == 1
    ed.feed(":tabc!<CR>")
    check swapFiles().len == 0
    check ed.tabs.len == 1
    ed.close()

  test "recover restores the crashed buffer as one undo step":
    let dir = freshDir()
    writeFile(dir / "a.txt", "one\ntwo\nthree\n")
    block:
      let (ed, _) = open(dir / "a.txt")
      ed.feed("ddjAX<Esc>uu:%s/t/T/g<CR>Gonew<Esc>")
      let want = ed.text
      let (ed2, _) = open(dir / "a.txt")      # the first one "crashed"
      check ed2.errors.anyIt("crash" in it)
      check ed2.text == "one\ntwo\nthree"
      ed2.feed(":recover<CR>")
      check ed2.text == want
      check ed2.doc.modified
      ed2.feed("u")
      check ed2.text == "one\ntwo\nthree"
      check swapFiles().allIt(not it.endsWith(".recover.jsonl"))
      ed2.feed(":q!<CR>")
      check swapFiles().len == 0
      ed.close()
      ed2.close()

  test ":discard deletes the leftover":
    let dir = freshDir()
    writeFile(dir / "a.txt", "hello\n")
    let (ed, _) = open(dir / "a.txt")
    ed.feed("x")
    let (ed2, _) = open(dir / "a.txt")
    check swapFiles().anyIt(it.endsWith(".recover.jsonl"))
    ed2.feed(":discard<CR>")
    check ed2.text == "hello"
    check swapFiles().allIt(not it.endsWith(".recover.jsonl"))
    ed2.feed(":recover<CR>")
    check ed2.lastMessage == "Nothing to recover for this file"
    ed.close()
    ed2.close()

  test "a file changed after the crash refuses to recover":
    let dir = freshDir()
    writeFile(dir / "a.txt", "hello\n")
    let (ed, _) = open(dir / "a.txt")
    ed.feed("x")
    writeFile(dir / "a.txt", "jello\n")        # same size: the signature catches it
    let (ed2, _) = open(dir / "a.txt")
    ed2.feed(":recover<CR>")
    check ed2.lastMessage.startsWith("Can't recover: the file changed on disk")
    check ed2.text == "jello"
    ed.close()
    ed2.close()

  test "recover refuses an edited buffer":
    let dir = freshDir()
    writeFile(dir / "a.txt", "hello\n")
    let (ed, _) = open(dir / "a.txt")
    ed.feed("x")
    let (ed2, _) = open(dir / "a.txt")
    ed2.feed("x:recover<CR>")
    check ed2.lastMessage.startsWith("Can't recover")
    check ed2.text == "ello"
    ed.close()
    ed2.close()

  test "an older journal with a text hash still recovers":
    let dir = freshDir()
    writeFile(dir / "a.txt", "abc\n")
    let path = normalizePath(dir / "a.txt")
    ensurePrivateDir(swapDir())
    writeFile(recoverPath(path), $(%*{"void_swap": 1, "path": path, "pid": 1,
                                      "base": sha256hex("abc")}) & "\n" &
                                 """["e",0,1,0,2,"Z"]""" & "\n")
    let (ed, _) = open(dir / "a.txt")
    ed.feed(":recover<CR>")
    check ed.text == "aZc"
    ed.close()

  for name in [".env", "server.key", "my_secret.txt", ".ENV"]:
    test "never journals a sensitive file: " & name:
      let dir = freshDir()
      writeFile(dir / name, "token\n")
      let (ed, _) = open(dir / name)
      ed.feed("x")
      check swapFiles().len == 0
      ed.close()

  test "an unnamed buffer is journaled once named":
    let dir = freshDir()
    let (ed, _) = open("")
    ed.feed("ihi<Esc>")
    check swapFiles().len == 0
    ed.feed(":w " & dir / "n.txt" & "<CR>")
    ed.feed("x")
    check swapFiles().len == 1
    check swapFiles()[0].extractFilename.startsWith(
      sha256hex(normalizePath(dir / "n.txt"))[0 ..< 32])
    ed.close()

  test ":saveas moves the journal to the new name":
    let dir = freshDir()
    writeFile(dir / "a.txt", "hello\n")
    let (ed, _) = open(dir / "a.txt")
    ed.feed("x")
    ed.feed(":saveas " & dir / "b.txt" & "<CR>")
    check swapFiles().len == 0
    ed.feed("x")
    check swapFiles().len == 1
    check swapFiles()[0].extractFilename.startsWith(
      sha256hex(normalizePath(dir / "b.txt"))[0 ..< 32])
    ed.close()

  test "a file open in another running Void is not journaled":
    let dir = freshDir()
    writeFile(dir / "a.txt", "hello\n")
    let path = normalizePath(dir / "a.txt")
    ensurePrivateDir(swapDir())
    let theirs = $(%*{"void_swap": 1, "path": path, "pid": 1, "disk": nil}) & "\n"
    writeFile(journalPath(path), theirs)     # pid 1 is always alive
    let (ed, _) = open(dir / "a.txt")
    check ed.errors.anyIt("open in another Void (pid 1)" in it)
    ed.feed("x")
    check readFile(journalPath(path)) == theirs
    ed.close()

  test "after a failed write the journal restarts as a snapshot (no lost edits)":
    let dir = freshDir()
    writeFile(dir / "a.txt", "one\ntwo\nthree\n")
    let (ed, _) = open(dir / "a.txt")
    ed.feed("x")                                # journal open: header + one edit
    let file = swapFiles()[0]
    var jfd = -1
    for kind, link in walkDir("/proc/self/fd"):
      try:
        if expandSymlink(link) == file: jfd = parseInt(link.extractFilename)
      except OSError: discard
    check jfd >= 0
    let full = posix.open("/dev/full", O_WRONLY)
    check dup2(full, cint(jfd)) >= 0           # the disk is "full" for the next write
    discard posix.close(full)
    ed.feed("jx")                               # this write fails: edit lost on disk
    ed.feed("jx")                               # disk back: must not log only this one
    let want = ed.text
    let (ed2, _) = open(dir / "a.txt")
    ed2.feed(":recover<CR>")
    check ed2.text == want
    ed.close()
    ed2.close()

  test "a second crash keeps the first crash's unrecovered changes":
    let dir = freshDir()
    writeFile(dir / "a.txt", "hello\n")
    let (ed1, _) = open(dir / "a.txt")
    ed1.feed("x")                               # crash 1
    let (ed2, _) = open(dir / "a.txt")          # leftover -> .recover, ignored
    ed2.feed("Aworld<Esc>")                     # crash 2
    let second = ed2.text
    let (ed3, _) = open(dir / "a.txt")
    check ed3.errors.anyIt("earlier crash were kept in" in it)
    let older = swapFiles().filterIt(".recover-" in it)
    check older.len == 1
    ed3.feed(":recover<CR>")
    check ed3.text == second
    check readJournal(older[0])[1].len == 1     # crash 1's edit is still there
    ed1.close()
    ed2.close()
    ed3.close()

  test "a torn last line is ignored":
    let dir = freshDir()
    writeFile(dir / "a.txt", "hello\n")
    let (ed, _) = open(dir / "a.txt")
    ed.feed("xx")
    let file = swapFiles()[0]
    let f = open(file, fmAppend)
    f.write("""["e",0,0,0,""")
    f.close()
    let (ed2, _) = open(dir / "a.txt")
    ed2.feed(":recover<CR>")
    check ed2.text == "llo"
    ed.close()
    ed2.close()

  test "compaction keeps recovery working":
    let dir = freshDir()
    writeFile(dir / "a.txt", "start\n")
    var s = config.defaultSettings()
    s.swapMaxMb = 1
    let (ed, _) = open(dir / "a.txt", s)
    let big = repeat("0123456789", 30_000)    # 300 KB a line
    for i in 0 ..< 5: ed.doc.insert((ed.doc.bottom, 0), big & "\n")
    let want = ed.text
    let size = getFileSize(swapFiles()[0])
    check size < 3 * 1024 * 1024
    check readFile(swapFiles()[0]).splitLines()[0].contains("\"snap\"")
    let (ed2, _) = open(dir / "a.txt")
    ed2.feed(":recover<CR>")
    check ed2.text == want
    ed.close()
    ed2.close()

  test "a substitute bigger than the cap goes straight to a snapshot":
    let dir = freshDir()
    var lines: seq[string]
    for i in 0 ..< 30_000: lines.add "row " & $i & " alpha beta gamma delta \"q\" \\ end"
    writeFile(dir / "a.txt", lines.join("\n") & "\n")
    var s = config.defaultSettings()
    s.swapMaxMb = 1
    let (ed, _) = open(dir / "a.txt", s)
    ed.feed("x:%s/a/A/g<CR>")
    let want = ed.text
    let log = readFile(swapFiles()[0]).splitLines()
    check log[0].contains("\"snap\":[")
    check log.len == 2 and log[1] == ""        # the snapshot only: no edit log after it
    ed.feed("ix<Esc>")                         # later edits append after the snapshot
    let want2 = ed.text
    check readFile(swapFiles()[0]).splitLines().len == 3
    let (ed2, _) = open(dir / "a.txt")
    ed2.feed(":recover<CR>")
    check ed2.text == want2 and want2 != want
    ed.close()
    ed2.close()

  test "random edits, undo, redo and substitutes replay exactly":
    var r = initRand(7)
    let keys = ["x", "dd", "p", "u", "<C-r>", "oab c<Esc>", "Ixy<Esc>", ":%s/a/AA/g<CR>",
                "J", "j", "k", "w", "~", "rZ", "yyP", ":2,3d<CR>", "Aé\u{1F600}<Esc>"]
    for round in 0 ..< 20:
      let dir = freshDir()
      writeFile(dir / "a.txt", "alpha beta\ngamma\n\tdelta a\nend\n")
      let (ed, _) = open(dir / "a.txt")
      for _ in 0 ..< 40: ed.feed(r.sample(keys))
      let want = ed.text
      let (ed2, _) = open(dir / "a.txt")
      if ed.doc.rev != 0 or swapFiles().len > 0:
        ed2.feed(":recover<CR>")
      check ed2.text == want
      ed.close()
      ed2.close()

  test "cleanup deletes only old leftovers of dead Voids":
    discard freshDir()
    ensurePrivateDir(swapDir())
    let old = swapDir() / "old.recover.jsonl"
    let oldLive = swapDir() / "live.jsonl"
    let fresh = swapDir() / "new.recover.jsonl"
    writeFile(old, "{}\n")
    writeFile(oldLive, $(%*{"void_swap": 1, "pid": 1}) & "\n")
    writeFile(fresh, "{}\n")
    let past = getTime() - initDuration(days = 10)
    setLastModificationTime(old, past)
    setLastModificationTime(oldLive, past)
    journal.cleanup(7)
    check not fileExists(old)
    check fileExists(oldLive)
    check fileExists(fresh)

suite "persistent undo":
  test "off by default writes nothing":
    check not config.defaultSettings().persistentUndo
    let dir = freshDir()
    writeFile(dir / "a.txt", "hello\n")
    let (ed, _) = open(dir / "a.txt")
    ed.feed("x:w<CR>")
    check not dirExists(undoDir())
    ed.close()

  test "history survives reopening":
    let dir = freshDir()
    writeFile(dir / "a.txt", "hello\n")
    block:
      let (ed, _) = open(dir / "a.txt", undoOn())
      ed.feed("xx:w<CR>Aend<Esc>:w<CR>:q<CR>")
      ed.close()
    let (ed, _) = open(dir / "a.txt", undoOn())
    check ed.text == "lloend"
    check not ed.doc.modified
    ed.feed("u")
    check ed.text == "llo"
    ed.feed("u")
    check ed.text == "ello"
    ed.feed("u")
    check ed.text == "hello"
    ed.feed("<C-r><C-r><C-r>")
    check ed.text == "lloend"
    check not ed.doc.modified
    ed.close()

  test "branches and substitute blocks round trip":
    let dir = freshDir()
    writeFile(dir / "a.txt", "a\nb a\nc\n")
    block:
      let (ed, _) = open(dir / "a.txt", undoOn())
      ed.feed(":%s/a/X/g<CR>ux:w<CR>")      # branch: substitute undone, then x
      ed.close()
    let (ed, _) = open(dir / "a.txt", undoOn())
    check ed.text == "\nb a\nc"
    ed.feed("u")
    check ed.text == "a\nb a\nc"
    let kids = ed.doc.children(ed.doc.current)
    check kids.len == 2
    check kids[0].edits.len == 1 and kids[0].edits[0].kind == ckBlock   # the substitute
    check kids[0].edits[0].blk.newLines == @["X", "b X"]
    check kids[0].inverse[0].blk.newLines == @["a", "b a"]
    check ed.doc.redoChild(ed.doc.current) == kids[1]                   # redo follows x
    ed.feed("<C-r>")
    check ed.text == "\nb a\nc"
    check not ed.doc.modified
    ed.close()

  test "files are owner-only":
    let dir = freshDir()
    writeFile(dir / "a.txt", "hello\n")
    discard umask(0o022)
    let (ed, _) = open(dir / "a.txt", undoOn())
    ed.feed("x:w<CR>")
    check undoFiles().len == 1
    check modeOf(undoFiles()[0]) == 0o600
    check modeOf(undoDir()) == 0o700
    ed.close()

  test "an external change discards the history":
    let dir = freshDir()
    writeFile(dir / "a.txt", "hello\n")
    block:
      let (ed, _) = open(dir / "a.txt", undoOn())
      ed.feed("x:w<CR>")
      ed.close()
    writeFile(dir / "a.txt", "other\n")
    let (ed, _) = open(dir / "a.txt", undoOn())
    check not ed.doc.canUndo
    check undoFiles().len == 0
    ed.close()

  test "same text but a touched file is discarded":
    let dir = freshDir()
    writeFile(dir / "a.txt", "hello\n")
    block:
      let (ed, _) = open(dir / "a.txt", undoOn())
      ed.feed("x:w<CR>")
      ed.close()
    setLastModificationTime(dir / "a.txt", getTime() + initDuration(seconds = 5))
    let (ed, _) = open(dir / "a.txt", undoOn())
    check not ed.doc.canUndo
    ed.close()

  test "the history is capped":
    let dir = freshDir()
    writeFile(dir / "a.txt", "abcdef\n")
    var s = undoOn()
    s.persistentUndoMaxSteps = 2
    block:
      let (ed, _) = open(dir / "a.txt", s)
      ed.feed("xxxx:w<CR>")
      ed.close()
    let (ed, _) = open(dir / "a.txt", s)
    ed.feed("uuuu")
    check ed.text == "cdef"
    ed.close()

  for name in [".env", "id_rsa", "x.pem"]:
    test "never for a sensitive file: " & name:
      let dir = freshDir()
      writeFile(dir / name, "k\n")
      let (ed, _) = open(dir / name, undoOn())
      ed.feed("x:w<CR>")
      check not dirExists(undoDir()) or undoFiles().len == 0
      ed.close()

  test "a corrupt history is ignored and removed":
    let dir = freshDir()
    writeFile(dir / "a.txt", "hello\n")
    let path = normalizePath(dir / "a.txt")
    for junk in ["{", "[]", """{"void_undo":1}""", "null"]:
      writePrivate(undoPath(path), junk)
      let (ed, _) = open(dir / "a.txt", undoOn())
      check not ed.doc.canUndo
      check not fileExists(undoPath(path))
      ed.close()

  test "a broken tree is rejected and changes nothing":
    let dir = freshDir()
    writeFile(dir / "a.txt", "hello\n")
    block:
      let (ed, _) = open(dir / "a.txt", undoOn())
      ed.feed("xx:w<CR>")
      ed.close()
    let path = normalizePath(dir / "a.txt")
    var data = parseFile(undoPath(path))
    data["nodes"][2]["parent"] = %12345
    writePrivate(undoPath(path), $data)
    let (ed, _) = open(dir / "a.txt", undoOn())
    check not ed.doc.canUndo
    check ed.text == "llo"
    ed.close()

  test "a history for another path is rejected":
    let dir = freshDir()
    writeFile(dir / "a.txt", "hello\n")
    writeFile(dir / "b.txt", "hello\n")
    block:
      let (ed, _) = open(dir / "a.txt", undoOn())
      ed.feed("x:w<CR>")
      ed.close()
    writeFile(dir / "b.txt", "ello\n")
    copyFile(undoPath(normalizePath(dir / "a.txt")), undoPath(normalizePath(dir / "b.txt")))
    let (ed, _) = open(dir / "b.txt", undoOn())
    check not ed.doc.canUndo
    ed.close()

  test "old histories are cleaned up":
    discard freshDir()
    ensurePrivateDir(undoDir())
    writeFile(undoDir() / "old.json", "{}")
    writeFile(undoDir() / "new.json", "{}")
    setLastModificationTime(undoDir() / "old.json", getTime() - initDuration(days = 40))
    undofile.cleanup(30)
    check not fileExists(undoDir() / "old.json")
    check fileExists(undoDir() / "new.json")

  test "undo after reopening, then a new edit, keeps working":
    let dir = freshDir()
    writeFile(dir / "a.txt", "hello\n")
    block:
      let (ed, _) = open(dir / "a.txt", undoOn())
      ed.feed("xx:w<CR>")
      ed.close()
    let (ed, _) = open(dir / "a.txt", undoOn())
    ed.feed("uAZ<Esc>")
    check ed.text == "elloZ"
    ed.feed("uu")
    check ed.text == "hello"
    ed.feed(":w<CR>")
    ed.close()
    let (ed2, _) = open(dir / "a.txt", undoOn())
    ed2.feed("<C-r><C-r>")
    check ed2.text == "elloZ"
    ed2.close()

removeDir(tmp)

## File load/save: formats, round trips, errors, atomic save. Ports the
## behaviour of void/core/fileio.py (tests/test_voidcore_fileio.py at the repo
## root compares both on random files). The tiny-node run also uses
## -d:LoadBlock=5, so every block boundary case (split CRLF, split code
## point, BOM) comes up.

import std/[os, options, posix, random, sequtils, strutils, tempfiles]
import unittest2
import voidcore/[rope, document, fileio]

proc lines(r: Rope): seq[string] =
  for ln in r.lines: result.add ln

proc load(data: string, default = true): (seq[string], FileFormat) =
  let (r, fmt) = loadBytes(data, default)
  (r.lines, fmt)

proc fmtOf(enc = "utf-8", nl = "\n", final = true, mixed = false): FileFormat =
  FileFormat(encoding: enc, newline: nl, finalNewline: final, mixedNewlines: mixed)

let tmp = createTempDir("voidcore_fileio_", "")

suite "fileio: loading formats":
  test "plain LF with final newline":
    check load("one\ntwo\n") == (@["one", "two"], fmtOf())

  test "no final newline":
    check load("abc") == (@["abc"], fmtOf(final = false))
    check load("a\nb") == (@["a", "b"], fmtOf(final = false))

  test "empty file uses the default":
    check load("") == (@[""], fmtOf(final = true))
    check load("", default = false) == (@[""], fmtOf(final = false))

  test "a lone newline is one empty line":
    check load("\n") == (@[""], fmtOf())
    check load("\n\n") == (@["", ""], fmtOf())

  test "CRLF":
    check load("one\r\ntwo\r\n") == (@["one", "two"], fmtOf(nl = "\r\n"))
    check load("a\r\nb") == (@["a", "b"], fmtOf(nl = "\r\n", final = false))
    check load("\r\n") == (@[""], fmtOf(nl = "\r\n"))

  test "CRLF file keeps other carriage returns":
    check load("a\r\r\nb\rc\r\n") == (@["a\r", "b\rc"], fmtOf(nl = "\r\n"))

  test "mixed endings keep every CR in the text":
    check load("a\r\nb\nc\r\n") == (@["a\r", "b", "c\r"], fmtOf(mixed = true))
    check load("a\nb\r\n") == (@["a", "b\r"], fmtOf(mixed = true))

  test "lone CR is not a line break":
    check load("a\rb\r") == (@["a\rb\r"], fmtOf(final = false))

  test "form feed and other separators stay in the line":
    check load("a\x0cb\x1c\xe2\x80\xa8c\n") == (@["a\x0cb\x1c c"], fmtOf())

  test "BOM":
    check load("\xEF\xBB\xBFhi\n") == (@["hi"], fmtOf(enc = "utf-8-sig"))
    check load("\xEF\xBB\xBF") == (@[""], fmtOf(enc = "utf-8-sig"))
    check load("\xEF\xBB\xBF", default = false) == (@[""], fmtOf(enc = "utf-8-sig", final = false))

  test "invalid UTF-8 reads as latin-1":
    check load("caf\xe9\n") == (@["café"], fmtOf(enc = "latin-1"))

  test "BOM with invalid UTF-8 reads the whole file as latin-1":
    check load("\xEF\xBB\xBFcaf\xe9\n") == (@["ï»¿café"], fmtOf(enc = "latin-1"))

  test "strict UTF-8: overlong, surrogate, past U+10FFFF, truncated":
    for bad in ["\xC0\xAF", "\xE0\x80\xAF", "\xED\xA0\x80", "\xF4\x90\x80\x80",
                "\xF5\x80\x80\x80", "\xE2\x82", "x\xF0\x9F\x98", "\x80"]:
      check load(bad)[1].encoding == "latin-1"
    for good in ["\xC2\x80", "\xE0\xA0\x80", "\xED\x9F\xBF", "\xEE\x80\x80",
                 "\xF0\x90\x80\x80", "\xF4\x8F\xBF\xBF", "\xF0\x9F\x98\x80"]:
      check load(good)[1].encoding == "utf-8"

  test "NUL in the first 8 KB is binary; later is text":
    expect FileOpenError: discard load("ab\0c")
    expect FileOpenError: discard load(repeat('a', 8191) & "\0")
    check load(repeat('a', 8192) & "\0")[0] == @[repeat('a', 8192) & "\0"]

  test "binary check survives a restart (invalid UTF-8 or mixed endings first)":
    expect FileOpenError: discard load("\xff" & repeat('a', 100) & "\0")
    expect FileOpenError: discard load("a\r\nb\n" & repeat('a', 100) & "\0")

  test "mixed endings found late, after a CRLF start":
    var s = ""
    for i in 0 ..< 300: s.add "line " & $i & "\r\n"
    s.add "bare\nend\r\n"
    let (ls, fmt) = load(s)
    check fmt == fmtOf(mixed = true)
    check ls.len == 302
    check ls[0] == "line 0\r" and ls[300] == "bare" and ls[301] == "end\r"

  test "invalid UTF-8 found late, after CRLF":
    var s = ""
    for i in 0 ..< 300: s.add "é " & $i & "\r\n"
    s.add "\xff\r\n"
    let (ls, fmt) = load(s)
    check fmt == fmtOf(enc = "latin-1", nl = "\r\n")
    check ls[0] == "Ã© 0" and ls[300] == "ÿ"

suite "fileio: encoding":
  test "round trip of every format":
    # (an empty file, BOM or not, takes the trailing-newline default instead)
    for data in ["one\ntwo\n", "abc", "\n", "a\r\nb\r\n", "a\r\nb", "a\r\nb\nc",
                 "\xEF\xBB\xBFhi\n", "caf\xe9\r\n", "\xEF\xBB\xBF\xff\n", "a\rb",
                 "x\r\r\n", "\r\n\r\n", "é€𝄞\n"]:
      let (r, fmt) = loadBytes(data)
      check encodeText(r, fmt) == data

  test "random bytes round trip exactly":
    var rng = initRand(5)
    const pieces = ["\n", "\r\n", "\r", "a", "bc", "é", "€", "𝄞", "\xff", "\xe9",
                    "\xEF\xBB\xBF", "\xED\xA0\x80", "\xC0", "  ", "\t"]
    for round in 0 ..< 2000:
      var s = ""
      for _ in 0 ..< rng.rand(40): s.add rng.sample(pieces)
      if s.len == 0 or s == "\xEF\xBB\xBF": continue   # empty: takes the default
      let (r, fmt) = loadBytes(s)
      check encodeText(r, fmt) == s

  test "an empty buffer with a final newline is one newline":
    check encodeText(Rope(), fmtOf()) == "\n"
    check encodeText(Rope(), fmtOf(final = false)) == ""

  test "edited text is written in the file's format":
    check encodeText(fromString("a\nb"), fmtOf(nl = "\r\n")) == "a\r\nb\r\n"
    check encodeText(fromString("é"), fmtOf(enc = "latin-1", final = false)) == "\xe9"
    check encodeText(fromString("x"), fmtOf(enc = "utf-8-sig")) == "\xEF\xBB\xBFx\n"

  test "latin-1 can't hold some text: Python's message":
    try:
      discard encodeText(fromString("a€𝄞b€"), fmtOf(enc = "latin-1"))
      check false
    except FileSaveError as e:
      check e.msg == "can't save as latin-1: the text contains '€𝄞'"
    try:
      discard encodeText(fromString(" "), fmtOf(enc = "latin-1"))
      check false
    except FileSaveError as e:
      check e.msg == "can't save as latin-1: the text contains '\\u2028'"

  test "a run of bad characters across leaves":
    let s = "a" & repeat("€", 2000) & "b"
    try:
      discard encodeText(fromString(s), fmtOf(enc = "latin-1"))
      check false
    except FileSaveError as e:
      check e.msg == "can't save as latin-1: the text contains '" & repeat("€", 2000) & "'"

suite "fileio: files on disk":
  test "loadFile matches loadBytes":
    let p = tmp / "same.txt"
    var rng = initRand(11)
    for round in 0 ..< 50:
      var s = ""
      for _ in 0 ..< rng.rand(3000): s.add rng.sample(["a", "\n", "\r\n", "é", "\xff"])
      writeFile(p, s)
      let (a, fa) = loadFile(p)
      let (b, fb) = loadBytes(s)
      check $a == $b and fa == fb

  test "missing file is an empty buffer":
    let (r, fmt) = loadFile(tmp / "nope.txt")
    check r.lines == @[""] and fmt == fmtOf()
    check loadFile(tmp / "nope.txt", false)[1].finalNewline == false

  test "directory, binary and unreadable files are refused":
    try:
      discard loadFile(tmp)
      check false
    except FileOpenError as e:
      check e.msg == "is a directory: " & tmp
    let bin = tmp / "bin.dat"
    writeFile(bin, "\x7fELF\0\0")
    try:
      discard loadFile(bin)
      check false
    except FileOpenError as e:
      check e.msg == "binary file, not opened: " & bin
    if geteuid() != 0:
      let locked = tmp / "locked.txt"
      writeFile(locked, "secret")
      setFilePermissions(locked, {})
      try:
        discard loadFile(locked)
        check false
      except FileOpenError as e:
        check e.msg == "permission denied: " & locked
      removeFile(locked)

  test "save writes atomically and leaves no temp file":
    let d = createTempDir("save_", "", tmp)
    let p = d / "a.txt"
    saveFile(p, fromString("x\ny"), fmtOf(nl = "\r\n"))
    check readFile(p) == "x\r\ny\r\n"
    check toSeq(walkDir(d)).len == 1

  test "new files get 0666 minus umask; existing files keep their mode":
    let d = createTempDir("mode_", "", tmp)
    let old = umask(0o022)
    defer: discard umask(old)
    let p = d / "new.txt"
    saveFile(p, fromString("a"), fmtOf())
    var st: Stat
    check stat(p.cstring, st) == 0
    check (st.st_mode and 0o777) == 0o644
    check chmod(p.cstring, 0o751) == 0
    saveFile(p, fromString("b"), fmtOf())
    check stat(p.cstring, st) == 0
    check (st.st_mode and 0o7777) == 0o751
    check readFile(p) == "b\n"

  test "saving through a symlink keeps the link":
    let d = createTempDir("link_", "", tmp)
    writeFile(d / "real.txt", "old\n")
    createSymlink("real.txt", d / "link.txt")
    saveFile(d / "link.txt", fromString("new"), fmtOf())
    check symlinkExists(d / "link.txt")
    check readFile(d / "real.txt") == "new\n"
    createSymlink("future.txt", d / "dangling.txt")
    saveFile(d / "dangling.txt", fromString("born"), fmtOf())
    check symlinkExists(d / "dangling.txt")
    check readFile(d / "future.txt") == "born\n"

  test "a hard-linked file is written in place (stays one file)":
    let d = createTempDir("hard_", "", tmp)
    writeFile(d / "a.txt", "long old contents\n")
    check link((d / "a.txt").cstring, (d / "b.txt").cstring) == 0
    saveFile(d / "a.txt", fromString("new"), fmtOf())
    check readFile(d / "b.txt") == "new\n"
    check readFile(d / "a.txt") == "new\n"

  test "save errors are readable and change nothing":
    let d = createTempDir("err_", "", tmp)
    try:
      saveFile(d / "nope" / "x.txt", fromString("x"), fmtOf())
      check false
    except FileSaveError as e:
      check e.msg == "directory does not exist: " & d / "nope"
    try:
      saveFile(d, fromString("x"), fmtOf())
      check false
    except FileSaveError as e:
      check e.msg == "is a directory: " & d
    writeFile(d / "l1.txt", "keep\n")
    expect FileSaveError:
      saveFile(d / "l1.txt", fromString("€"), fmtOf(enc = "latin-1"))
    check readFile(d / "l1.txt") == "keep\n"
    if geteuid() != 0:
      let ro = createTempDir("ro_", "", d)
      writeFile(ro / "f.txt", "keep\n")
      setFilePermissions(ro, {fpUserRead, fpUserExec})
      try:
        saveFile(ro / "f.txt", fromString("x"), fmtOf())
        check false
      except FileSaveError as e:
        check e.msg == "permission denied: can't write in " & ro
      setFilePermissions(ro, {fpUserRead, fpUserWrite, fpUserExec})
      check readFile(ro / "f.txt") == "keep\n"
      check toSeq(walkDir(ro)).len == 1

  test "fileSignature: none when missing, changes on write":
    let p = tmp / "sig.txt"
    check fileSignature(p).isNone
    writeFile(p, "a")
    let a = fileSignature(p)
    check a.isSome and a.get.size == 1
    saveFile(p, fromString("abc"), fmtOf())
    let b = fileSignature(p)
    check b.isSome and b != a and b.get.size == 4

  test "openDocument and save":
    let p = tmp / "doc.txt"
    writeFile(p, "one\r\ntwo\r\n")
    let d = openDocument(p)
    check d.len == 2 and d.fmt.newline == "\r\n" and d.path == p
    discard d.insert((1, 3), "!")
    check d.modified
    d.save()
    check not d.modified
    check readFile(p) == "one\r\ntwo!\r\n"
    expect FileSaveError: newDocument("x").save()

removeDir(tmp)

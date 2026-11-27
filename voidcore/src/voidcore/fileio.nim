## Loading and saving files without changing anything the user didn't edit.
##
## A port of `void/core/fileio.py`, which is the spec (the differential test
## `tests/test_voidcore_fileio.py` at the repo root runs both on random files):
##
## * `loadFile` remembers the line ending, final newline, BOM and encoding;
##   `saveFile` writes them back the same way, atomically (temp file + rename),
##   so a failed save never truncates or empties the original.
## * Only "\n" separates lines. If every "\n" is part of a "\r\n" the file is
##   CRLF and the '\r's are dropped from the text; with mixed endings every
##   '\r' stays in the line text, so each ending is written back as it was.
## * Text that isn't valid UTF-8 (Python's strict rules: no overlong forms,
##   surrogates or code points past U+10FFFF) is read as latin-1, which
##   round-trips every byte exactly.
## * A NUL in the first 8 KB means a binary file: not opened.
##
## The rope holds the lines joined by "\n", without the final newline.
## Loading streams the file in blocks straight into the rope's leaves (peak
## memory: the rope plus one block). It decides the encoding and the line
## ending as it goes and starts over in the rare cases where a guess was wrong
## (invalid UTF-8 after valid text; a bare "\n" after the first newline was
## "\r\n"), so plain UTF-8 files with either ending are read once.
##
## One deliberate difference from the Python of v0.3.0b1, fixed there too: a
## file starting with a UTF-8 BOM but holding invalid UTF-8 is read as
## latin-1 (BOM bytes included, so they round-trip); Python used to crash.
##
## Privacy: this module reads and writes only the path it is given (plus a
## temp file next to it, removed on failure). It keeps no copies.

import std/[options, os, posix, unicode]
import unicodedb/properties
import ./rope, ./fileformat, ./document

export fileformat

type
  FileOpenError* = object of CatchableError
    ## The file can't be opened as text. The message is user-facing.
  FileSaveError* = object of CatchableError
    ## The file couldn't be written. The message is user-facing.

  FileSignature* = tuple[mtimeNs: int64, size: int64, ino: uint64, dev: uint64]
    ## What a file looks like on disk right now (`fileSignature`).

const
  BinarySniffBytes* = 8192
  LoadBlock* {.intdefine.} = 4 shl 20   ## bytes per read (tests use tiny blocks)
  WriteBlock = 1 shl 20

static:
  doAssert LoadBlock >= 4   # the first read must see a whole BOM

proc c_memchr(s: pointer, c: cint, n: csize_t): pointer {.
  importc: "memchr", header: "<string.h>", noSideEffect.}

proc findByte(s: openArray[char], c: char, a, b: int): int {.inline.} =
  ## Index of `c` in s[a ..< b], or -1.
  if a >= b: return -1
  let p = c_memchr(s[a].unsafeAddr, cint(c), csize_t(b - a))
  if p.isNil: -1 else: int(cast[uint](p) - cast[uint](s[0].unsafeAddr))

proc errText(code: cint): string = $strerror(code)

proc findHigh(s: openArray[char], a, b: int): int =
  ## Index of the first byte >= 0x80 in s[a ..< b], or -1.
  const hi8 = 0x8080808080808080'u64
  var i = a
  while i + 8 <= b:
    var x: uint64
    copyMem(x.addr, s[i].unsafeAddr, 8)
    if (x and hi8) != 0: break
    i += 8
  while i < b:
    if uint8(s[i]) >= 0x80: return i
    inc i
  -1

# ------------------------------------------------------------------ UTF-8 check

type Restart = object of CatchableError   ## internal: a guess was wrong, read again

func contRange(lead: uint8): (uint8, uint8) {.inline.} =
  ## Allowed range of the byte after `lead` (Python's strict decoder).
  case lead
  of 0xE0: (0xA0'u8, 0xBF'u8)   # no overlong 3-byte forms
  of 0xED: (0x80'u8, 0x9F'u8)   # no surrogates
  of 0xF0: (0x90'u8, 0xBF'u8)   # no overlong 4-byte forms
  of 0xF4: (0x80'u8, 0x8F'u8)   # nothing past U+10FFFF
  else: (0x80'u8, 0xBF'u8)

proc validUtf8(s: openArray[char], a, b: int, eof: bool): int =
  ## Checks s[a ..< b]; returns where the checked part ends: `b`, or the start
  ## of an incomplete sequence at the end (more bytes may complete it).
  ## Raises Restart on invalid UTF-8.
  const hi8 = 0x8080808080808080'u64
  var i = a
  while i < b:
    while i + 32 <= b:                      # ASCII fast path, 32 bytes a step
      var x: array[4, uint64]
      copyMem(x.addr, s[i].unsafeAddr, 32)
      if ((x[0] or x[1] or x[2] or x[3]) and hi8) != 0: break
      i += 32
    while i + 8 <= b:
      var x: uint64
      copyMem(x.addr, s[i].unsafeAddr, 8)
      if (x and hi8) != 0: break
      i += 8
    if i >= b: break
    let c = uint8(s[i])
    if c < 0x80:
      inc i
      continue
    let n =
      if c >= 0xC2 and c <= 0xDF: 2
      elif c >= 0xE0 and c <= 0xEF: 3
      elif c >= 0xF0 and c <= 0xF4: 4
      else: raise newException(Restart, "invalid lead byte")
    let (lo, hi) = contRange(c)
    for k in 1 ..< n:
      if i + k >= b:
        if eof: raise newException(Restart, "truncated sequence")
        return i                            # wait for the rest
      let d = uint8(s[i + k])
      if (k == 1 and (d < lo or d > hi)) or (k > 1 and (d and 0xC0) != 0x80):
        raise newException(Restart, "invalid continuation byte")
    i += n
  b

# ------------------------------------------------------------------ loading

type
  NlMode = enum nlUnknown, nlStrip, nlKeep   ## strip = CRLF file; keep = LF or mixed

  Pass = object
    latin1: bool
    mode: NlMode
    bom: bool
    lf, crlf: int    ## counts while the mode is open; later only "> 0" is kept
    any: bool        ## any text (after the BOM)
    finalNl: bool    ## the text ended with a newline (dropped from the rope)

  Reader = proc (dst: pointer, n: int): int {.closure.}
    ## Fills dst with up to n bytes; fewer only at the end of the input.

proc scanNewlines(p: var Pass, s: var string, a, b: int): int =
  ## Line-ending pass over s[a ..< b]: counts "\n" and "\r\n", decides the
  ## mode at the first newline and, for a CRLF file, drops each '\r' before a
  ## '\n' (compacting in place). Returns the new end of the range.
  ## The byte before `a` is never a '\r' still waiting for its '\n' (callers
  ## hold a trailing '\r' back until the next block).
  ## Only `lf > 0` and `crlf > 0` matter afterwards, so an LF file (keep mode)
  ## just looks for a first "\r\n" (one memchr per '\r', rare in LF files)
  ## and stops scanning once it has one: the file is then mixed.
  if p.mode == nlKeep:
    if p.lf == 0 and findByte(s, '\n', a, b) >= 0:
      p.lf = 1                   # keep mode forced by a restart: still need "any"
    if p.crlf == 0:
      var k = findByte(s, '\r', a, b)
      while k >= 0:
        if k + 1 < b and s[k + 1] == '\n':
          p.crlf = 1
          break
        k = findByte(s, '\r', k + 1, b)
    return b
  var w = a
  var i = a
  while true:
    let j = findByte(s, '\n', i, b)
    let stop = if j < 0: b else: j + 1
    var n = stop - i
    if j >= 0:
      let isCrlf = j > a and s[j - 1] == '\r'
      inc p.lf
      if isCrlf: inc p.crlf
      if p.mode == nlUnknown:
        p.mode = if isCrlf: nlStrip else: nlKeep
      elif p.mode == nlStrip and not isCrlf:
        raise newException(Restart, "mixed line endings")
      if p.mode == nlStrip:
        if w != i and n > 2: moveMem(s[w].addr, s[i].addr, n - 2)
        w += n - 2
        s[w] = '\n'
        inc w
        i = stop
        continue
    if w != i and n > 0: moveMem(s[w].addr, s[i].addr, n)
    w += n
    i = stop
    if j < 0: return w

proc addLatin1(dst: var string, s: openArray[char], a, b: int) =
  ## Append s[a ..< b] read as latin-1 (each byte one code point), as UTF-8.
  var extra = 0
  for i in a ..< b:
    if uint8(s[i]) >= 0x80: inc extra
  var w = dst.len
  dst.setLen(w + (b - a) + extra)
  if extra == 0:
    if b > a: copyMem(dst[w].addr, s[a].unsafeAddr, b - a)
    return
  for i in a ..< b:
    let c = uint8(s[i])
    if c < 0x80:
      dst[w] = char(c)
      inc w
    else:
      dst[w] = char(0xC0'u8 or (c shr 6))
      dst[w + 1] = char(0x80'u8 or (c and 0x3F))
      w += 2

proc sniff(s: openArray[char], a, b: int, seen: var int, path: string) =
  ## Raise for a NUL in the first BinarySniffBytes raw bytes.
  if seen < BinarySniffBytes:
    let stop = min(b, a + BinarySniffBytes - seen)
    if findByte(s, '\0', a, stop) >= 0:
      raise newException(FileOpenError, "binary file, not opened: " & path)
  seen += b - a

proc loadPass(p: var Pass, read: Reader, path: string): Rope =
  ## One pass over the input with the decisions in `p`; raises Restart.
  ## UTF-8: blocks are read into one fixed buffer, fixed up in place (CRLF)
  ## and checked, and leaves are cut straight from it (as `fromFile` does).
  var bld: RopeBuilder
  var data = newStringUninit(LoadBlock + 2 * LeafTarget + 8)
  var have = 0                 # bytes in `data`
  var crDone = 0               # end of the line-ending pass
  var valDone = 0              # end of the UTF-8 check (UTF-8 only)
  var seen = 0                 # raw bytes looked at by the binary sniff
  var start = true
  while true:
    let got = read(data[have].addr, LoadBlock)
    let old = have
    have += got
    let eof = got < LoadBlock
    sniff(data, old, have, seen, path)   # every pass: a restart may come early
    if start:
      start = false
      if not p.latin1 and have >= 3 and data[0] == '\xEF' and data[1] == '\xBB' and
          data[2] == '\xBF':
        p.bom = true
        if have > 3: moveMem(data[0].addr, data[3].addr, have - 3)
        have -= 3
      p.any = have > 0
    # line endings: hold a trailing '\r' back until we see what follows it
    let limit = if not eof and have > crDone and data[have - 1] == '\r': have - 1
                else: have
    let held = have - limit
    let w = scanNewlines(p, data, crDone, limit)
    if held > 0: data[w] = '\r'
    have = w + held
    crDone = w
    var used: int
    if p.latin1:
      bld.buffer.addLatin1(data, 0, crDone)
      bld.flush()
      used = crDone
    else:
      valDone = validUtf8(data, valDone, crDone, eof)
      used = bld.cutLeaves(data.toOpenArray(0, valDone - 1))
      if eof:
        bld.add data.toOpenArray(used, valDone - 1)
        used = valDone
    if used > 0:
      if have > used: moveMem(data[0].addr, data[used].addr, have - used)
      have -= used
      crDone -= used
      valDone = max(valDone - used, 0)
    if eof: break
  if p.lf > 0 and bld.buffer.len > 0 and bld.buffer[^1] == '\n':
    bld.buffer.setLen(bld.buffer.len - 1)
    p.finalNl = true
  bld.finish()

proc decode(read: Reader, rewind: proc () {.closure.}, trailingNewlineDefault: bool,
            path: string): (Rope, FileFormat) =
  var p: Pass
  var rope: Rope
  while true:
    let keep = p
    try:
      rope = loadPass(p, read, path)
      break
    except Restart as e:
      # a wrong guess: read again with what we learned (at most twice)
      p = Pass(latin1: keep.latin1, mode: keep.mode)
      if e.msg == "mixed line endings": p.mode = nlKeep
      else: p.latin1 = true
      rewind()
  var fmt = initFileFormat()
  fmt.encoding = if p.latin1: "latin-1" elif p.bom: "utf-8-sig" else: "utf-8"
  if p.lf == 0:
    fmt.finalNewline = if p.any: false else: trailingNewlineDefault
  else:
    fmt.newline = if p.mode == nlStrip: "\r\n" else: "\n"
    fmt.mixedNewlines = p.mode == nlKeep and p.crlf > 0
    fmt.finalNewline = p.finalNl
  (rope, fmt)

proc loadBytes*(data: string, trailingNewlineDefault = true, path = ""): (Rope, FileFormat) =
  ## What `loadFile` makes of a file holding `data`. Raises FileOpenError for
  ## binary data.
  var pos = 0
  let read = proc (dst: pointer, n: int): int =
    result = min(n, data.len - pos)
    if result > 0: copyMem(dst, data[pos].unsafeAddr, result)
    pos += result
  decode(read, proc () = pos = 0, trailingNewlineDefault, path)

proc loadFile*(path: string, trailingNewlineDefault = true): (Rope, FileFormat) =
  ## Return (text, format). A missing file gives an empty buffer.
  ## Raises FileOpenError for directories, unreadable files and binary files.
  if dirExists(path):
    raise newException(FileOpenError, "is a directory: " & path)
  let fd = posix.open(path.cstring, O_RDONLY or O_CLOEXEC)
  if fd < 0:
    let code = errno
    if code == ENOENT: return (Rope(), initFileFormat(trailingNewlineDefault))
    if code == EACCES or code == EPERM:
      raise newException(FileOpenError, "permission denied: " & path)
    raise newException(FileOpenError, "can't read (" & errText(code) & "): " & path)
  defer: discard posix.close(fd)
  let read = proc (dst: pointer, n: int): int =
    var got = 0
    while got < n:
      let r = posix.read(fd, cast[pointer](cast[uint](dst) + uint(got)), n - got)
      if r == 0: break
      if r < 0:
        let code = errno
        if code == EINTR: continue
        raise newException(FileOpenError, "can't read (" & errText(code) & "): " & path)
      got += r
    got
  let rewind = proc () =
    if lseek(fd, 0, SEEK_SET) < 0:
      raise newException(FileOpenError, "can't read (" & errText(errno) & "): " & path)
  decode(read, rewind, trailingNewlineDefault, path)

# ------------------------------------------------------------------ saving

type
  WriteFailed = object of CatchableError   ## internal: carries errno
    code: cint

  Sink = object
    fd: cint          ## -1: collect in `buf` only (encodeText)
    buf: string
    total: int

proc raiseWrite(code: cint) {.noreturn.} =
  var e = newException(WriteFailed, $strerror(code))
  e.code = code
  raise e

proc drain(w: var Sink) =
  if w.fd < 0: return
  var done = 0
  while done < w.buf.len:
    let r = posix.write(w.fd, w.buf[done].addr, w.buf.len - done)
    if r < 0:
      let code = errno
      if code == EINTR: continue
      raiseWrite(code)
    done += r
  w.total += w.buf.len
  w.buf.setLen(0)

proc put(w: var Sink, s: openArray[char], a, b: int) {.inline.} =
  if b > a:
    w.buf.addChars s.toOpenArray(a, b - 1)
    if w.fd >= 0 and w.buf.len >= WriteBlock: w.drain()

proc putEncoded(w: var Sink, s: openArray[char], a, b: int, latin1: bool) =
  ## s[a ..< b] (UTF-8, no newlines) in the file's encoding.
  if not latin1 or findHigh(s, a, b) < 0:
    w.put(s, a, b)
    return
  var i = a
  while i < b:
    let c = uint8(s[i])
    if c < 0x80:
      w.buf.add char(c)
      inc i
    else:                                   # checked: U+0080..U+00FF, two bytes
      w.buf.add char(((c and 0x1F) shl 6) or (uint8(s[i + 1]) and 0x3F))
      i += 2
  if w.fd >= 0 and w.buf.len >= WriteBlock: w.drain()

proc writeText(w: var Sink, r: Rope, fmt: FileFormat) =
  ## The bytes of the file: lines joined by fmt.newline, encoded.
  let latin1 = fmt.encoding == "latin-1"
  if fmt.encoding == "utf-8-sig": w.put("\xEF\xBB\xBF", 0, 3)
  let plain = fmt.newline == "\n"
  for lf in r.leaves:
    let s = lf.text
    if plain and not latin1:
      w.put(s, 0, s.len)
      continue
    var i = 0
    while true:
      let j = findByte(s, '\n', i, s.len)
      let stop = if j < 0: s.len else: j
      w.putEncoded(s, i, stop, latin1)
      if j < 0: break
      w.put(fmt.newline, 0, fmt.newline.len)
      i = j + 1
  if fmt.finalNewline: w.put(fmt.newline, 0, fmt.newline.len)
  w.drain()

const nonPrintable = ctgCc + ctgCf + ctgCs + ctgCo + ctgCn + ctgZl + ctgZp + ctgZs
  ## Python's str.isprintable() is false for these (space aside)

func pyRepr(s: string): string =
  ## Python's repr() of a str holding only code points above U+00FF.
  const hex = "0123456789abcdef"
  result = "'"
  for r in s.runes:
    let c = int(r)
    if unicodeCategory(r) in nonPrintable:
      let digits = if c <= 0xFFFF: 4 else: 8
      result.add(if digits == 4: "\\u" else: "\\U")
      for k in countdown(digits - 1, 0): result.add hex[(c shr (4 * k)) and 0xF]
    else:
      result.add r.toUTF8
  result.add '\''

proc checkEncodable(r: Rope, fmt: FileFormat) =
  ## Raise FileSaveError like Python's encode(): the first run of characters
  ## the encoding can't hold. Only latin-1 can fail (UTF-8 holds all text).
  if fmt.encoding notin ["utf-8", "utf-8-sig", "latin-1"]:
    raise newException(FileSaveError, "can't save as " & fmt.encoding & ": unknown encoding")
  if fmt.encoding != "latin-1": return
  var bad = ""
  for lf in r.leaves:                      # leaves never split a code point
    let s = lf.text
    var i = if bad.len > 0: 0 else: -1
    if i < 0:
      for k in 0 ..< s.len:
        if uint8(s[k]) >= 0xC4:            # lead byte of a code point > U+00FF
          i = k
          break
      if i < 0: continue
    while i < s.len:
      let n = s.runeLenAt(i)
      if s.runeAt(i).int <= 0xFF:
        raise newException(FileSaveError,
          "can't save as " & fmt.encoding & ": the text contains " & pyRepr(bad))
      bad.add s[i ..< i + n]
      i += n
  if bad.len > 0:
    raise newException(FileSaveError,
      "can't save as " & fmt.encoding & ": the text contains " & pyRepr(bad))

proc encodeText*(r: Rope, fmt: FileFormat): string =
  ## The bytes `saveFile` writes. Raises FileSaveError if the encoding can't
  ## hold the text.
  checkEncodable(r, fmt)
  var w = Sink(fd: -1)
  w.writeText(r, fmt)
  move w.buf

proc realTarget(path: string): string =
  ## Python's os.path.realpath (non-strict): follow symlinks, even a dangling
  ## one, so saving writes through the link and keeps it.
  var p = absolutePath(path)
  for _ in 0 ..< 40:
    if not symlinkExists(p): break
    let t = expandSymlink(p)
    p = if t.isAbsolute: t else: p.parentDir / t
  p = p.normalizedPath
  var buf = newString(4096)   # PATH_MAX on Linux
  if posix.realpath(p.cstring, buf.cstring) != nil:
    buf.setLen(buf.cstring.len)
    return buf
  let dir = p.parentDir
  if posix.realpath(dir.cstring, buf.cstring) != nil:
    buf.setLen(buf.cstring.len)
    return buf / p.extractFilename
  p

proc fsyncDir(dir: string) =
  let fd = posix.open(dir.cstring, O_RDONLY or O_CLOEXEC)
  if fd < 0: return
  discard fsync(fd)
  discard posix.close(fd)

proc mkstemps(tmpl: cstring, suffixlen: cint): cint {.importc, header: "<stdlib.h>".}
proc c_rename(a, b: cstring): cint {.importc: "rename", header: "<stdio.h>".}

proc saveFile*(path: string, r: Rope, fmt: FileFormat) =
  ## Write the text to `path` atomically (temp file in the same directory,
  ## fsync, rename, fsync the directory), keeping the old file's mode and
  ## owner. A file with several hard links is rewritten in place instead, so
  ## it stays one file. Raises FileSaveError with a readable message.
  checkEncodable(r, fmt)
  template fail(msg: string) = raise newException(FileSaveError, msg)
  let target = realTarget(path)
  let dir = block:
    let d = target.parentDir
    if d.len == 0: "." else: d
  if not dirExists(dir): fail("directory does not exist: " & dir)
  if dirExists(target): fail("is a directory: " & path)

  var st: Stat
  var exists = true
  if stat(target.cstring, st) < 0:
    let code = errno
    if code != ENOENT: fail("can't save " & path & ": " & errText(code))
    exists = false

  if exists and st.st_nlink > 1:
    let fd = posix.open(target.cstring, O_WRONLY or O_CLOEXEC)
    if fd < 0: fail("can't save " & path & ": " & errText(errno))
    try:
      var w = Sink(fd: fd)
      w.writeText(r, fmt)
      if ftruncate(fd, Off(w.total)) < 0: raiseWrite(errno)
      if fsync(fd) < 0: raiseWrite(errno)
    except WriteFailed as e:
      discard posix.close(fd)
      fail("can't save " & path & ": " & e.msg)
    discard posix.close(fd)
    return

  const suffix = ".void-tmp"
  var tmp = dir / ("." & target.extractFilename & ".XXXXXX" & suffix)
  let fd = mkstemps(tmp.cstring, cint(suffix.len))   # creates it 0600
  if fd < 0:
    let code = errno
    if code == EACCES or code == EPERM:
      fail("permission denied: can't write in " & dir)
    fail("can't save " & path & ": " & errText(code))
  var fdOpen = true
  try:
    var w = Sink(fd: fd)
    w.writeText(r, fmt)
    if fsync(fd) < 0: raiseWrite(errno)
    fdOpen = false
    if posix.close(fd) < 0: raiseWrite(errno)
    if exists:
      if chmod(tmp.cstring, st.st_mode and Mode(0o7777)) < 0: raiseWrite(errno)
      if chown(tmp.cstring, st.st_uid, st.st_gid) < 0 and errno notin [EPERM, EACCES]:
        raiseWrite(errno)
    else:
      let mask = umask(0)
      discard umask(mask)
      if chmod(tmp.cstring, Mode(0o666) and not mask) < 0: raiseWrite(errno)
    if c_rename(tmp.cstring, target.cstring) < 0: raiseWrite(errno)
  except WriteFailed as e:
    if fdOpen: discard posix.close(fd)
    discard unlink(tmp.cstring)
    fail("can't save " & path & ": " & e.msg)
  fsyncDir(dir)

proc fileSignature*(path: string): Option[FileSignature] =
  ## What the file on disk looks like right now, cheaply: (mtime in ns, size,
  ## inode, device), or none if it doesn't exist or can't be read. Equal
  ## signatures mean "very probably unchanged"; a different one means "look".
  var st: Stat
  if stat(path.cstring, st) < 0: return none(FileSignature)
  some((mtimeNs: int64(st.st_mtim.tv_sec) * 1_000_000_000 + int64(st.st_mtim.tv_nsec),
        size: int64(st.st_size), ino: uint64(st.st_ino), dev: uint64(st.st_dev)))

# ------------------------------------------------------------------ documents

proc openDocument*(path: string, trailingNewlineDefault = true, maxUndo = 1000): Document =
  ## Load `path` into a new Document (a missing file gives an empty one).
  let (r, fmt) = loadFile(path, trailingNewlineDefault)
  newDocument(r, path, fmt, maxUndo)

proc save*(d: Document) =
  ## Write the document to its own path in its own format and mark it saved.
  ## To write a copy elsewhere, call `saveFile(path, d.rope, d.fmt)`.
  if d.path.len == 0: raise newException(FileSaveError, "no file name")
  saveFile(d.path, d.rope, d.fmt)
  d.markSaved()

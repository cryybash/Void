## Crash-recovery journal: the unsaved edits of a file, appended as they
## happen. The port of `void/core/swap.py`, which is the spec; the file
## format and names are the same, so either build recovers the other's.
##
## Controlled by `swap_journal` (on by default, like Vim's swap files: the
## owner's choice, 2026-11-26). Privacy rules:
## * One owner-only file (0600) per edited file in `$XDG_STATE_HOME/void/swap/`
##   (0700), named by a hash so the directory listing doesn't show paths.
## * Created at the first unsaved edit, deleted when the buffer is saved,
##   closed or Void exits normally; only a crash leaves one behind. Leftovers
##   older than `swap_max_age_days` are deleted.
## * Never written for files matching `sensitive_paths` (the caller checks).
## * Capped: past `swap_max_mb` the edit log is replaced by one snapshot.
##
## Format (JSON lines): a header `{"void_swap": 1, "path", "pid", "time",
## "disk"}` (`disk` = the stat signature [mtime_ns, size, ino, dev] of the
## file the edits start from, null if it didn't exist) or `"snap": [lines]`
## after compaction (older Python journals: `"base"`, a hash of that text);
## then one entry per applied edit, undo and redo included:
## `["e", r1, c1, r2, c2, text]` or `["b", rows, new_lines]`.

import std/[json, options, os, posix, strutils, times]
import ../voidcore/[document, fileio, sha256]
import ./state

const JournalVersion* = 1

type
  Journal* = ref object
    doc: Document
    file*: string
    disk*: Option[FileSignature]
    maxBytes: int
    limit: int
    fd: cint
    size: int
    listener: int
    lost: bool                ## a write failed: the next write must be a snapshot

  FoundKind* = enum fkNone, fkInUse, fkStale
  Found* = object
    kind*: FoundKind
    pid*: int          ## fkInUse: the Void that owns it
    file*: string      ## fkStale: the .recover file to replay
    older*: string     ## fkStale: an earlier crash's .recover kept aside ("" = none)

  RecoverError* = object of CatchableError

proc swapDir*(): string = stateDir() / "swap"

proc pathHash*(path: string): string = sha256hex(path)[0 ..< 32]

proc journalPath*(path: string): string = swapDir() / pathHash(path) & ".jsonl"

proc recoverPath*(path: string): string = swapDir() / pathHash(path) & ".recover.jsonl"

proc textHash*(d: Document): string = sha256hex(d.text)

proc pidAlive*(pid: int): bool =
  if pid <= 0: return false
  if posix.kill(Pid(pid), 0) == 0: return true
  errno == EPERM

proc sigJson(sig: Option[FileSignature]): JsonNode =
  if sig.isNone: return newJNull()
  let s = sig.get
  %*[s.mtimeNs, s.size, BiggestInt(s.ino), BiggestInt(s.dev)]

# -- writing ------------------------------------------------------------------------

proc closeFd(j: Journal) =
  if j.fd >= 0:
    discard posix.close(j.fd)
    j.fd = -1

proc writeAll(j: Journal, text: string) =
  var off = 0
  while off < text.len:
    let n = posix.write(j.fd, text[off].unsafeAddr, text.len - off)
    if n < 0:
      if errno == EINTR: continue
      raiseOSError(osLastError(), j.file)
    off += n
  j.size += text.len

proc writeHeader(j: Journal, snapshot: bool) =
  ## The first line. A snapshot is streamed out in ~1 MB pieces: it can be
  ## as big as the buffer, and a JsonNode per line was slow.
  var h = "{\"void_swap\":" & $JournalVersion & ",\"path\":"
  h.add escapeJson(j.doc.path)
  h.add ",\"pid\":" & $int(getpid()) & ",\"time\":" & $int(epochTime())
  if not snapshot:
    h.add ",\"disk\":" & $sigJson(j.disk) & "}\n"
    j.writeAll(h)
    return
  h.add ",\"snap\":["
  var first = true
  for line in j.doc.lines:
    if not first: h.add ','
    first = false
    escapeJson(line, h)
    if h.len >= 1 shl 20:
      j.writeAll(h)
      h.setLen 0
  h.add "]}\n"
  j.writeAll(h)

proc open(j: Journal, snapshot: bool) =
  ensurePrivateDir(swapDir())
  let fd = posix.open(j.file.cstring, O_WRONLY or O_CREAT or O_TRUNC or O_APPEND or O_CLOEXEC,
                      Mode(state.FileMode))
  if fd < 0: raiseOSError(osLastError(), j.file)
  discard fchmod(fd, Mode(state.FileMode))
  j.fd = fd
  j.size = 0
  j.writeHeader(snapshot)

proc compact(j: Journal) =
  ## Replace the edit log with one snapshot of the current text.
  j.closeFd()
  j.open(snapshot = true)
  j.limit = max(j.maxBytes, 2 * j.size)

proc append(j: Journal, entry: string) =
  try:
    if j.lost:
      # an earlier write failed: the log on disk misses edits, so a header
      # claiming "starts from the file" plus new entries would replay wrong.
      # The text already holds this edit: a snapshot covers it.
      j.compact()
      j.lost = false
      return
    if j.fd < 0: j.open(snapshot = false)
    j.writeAll(entry)
    if j.size > j.limit: j.compact()
  except OSError:
    j.closeFd()              # a full disk must never stop editing
    j.lost = true

proc editEntry*(e: Edit): string =
  result = "[\"e\"," & $e.start.row & "," & $e.start.col & "," & $e.stop.row & "," &
           $e.stop.col & ","
  escapeJson(e.text, result)
  result.add "]\n"

proc blockSize(b: LineBlock): int =
  ## About how many bytes `blockEntry(b)` takes (escapes not counted).
  result = 16
  for i, line in b.newLines: result += line.len + 3 + 8

proc blockEntry*(b: LineBlock): string =
  result = "[\"b\",["
  for i, r in b.rows:
    if i > 0: result.add ','
    result.add $r
  result.add "],["
  for i, line in b.newLines:
    if i > 0: result.add ','
    escapeJson(line, result)
  result.add "]]\n"

proc newJournal*(d: Document, maxBytes: int, disk: Option[FileSignature]): Journal =
  ## Start journaling every edit of `d` (`disk`: the signature of the file
  ## the buffer holds, taken before it was read). Nothing is written until
  ## the first edit.
  let j = Journal(doc: d, file: journalPath(d.path), disk: disk, maxBytes: maxBytes,
                  limit: maxBytes, fd: -1)
  j.listener = d.addListener(
    proc (e: Edit, insertedEnd: Pos) = j.append(editEntry(e)),
    proc (b: LineBlock) =
      # a block that would push the log past its cap anyway (a whole-file
      # :s) goes straight to a snapshot: the text is already changed here
      if j.size + blockSize(b) > j.limit:
        try:
          j.compact()
          j.lost = false
        except OSError:
          j.closeFd()
          j.lost = true
      else:
        j.append(blockEntry(b)))
  j

proc removeFile(j: Journal) =
  j.closeFd()
  discard tryRemoveFile(j.file)

proc saved*(j: Journal, disk: Option[FileSignature]) =
  ## The buffer now matches the file: nothing to recover any more.
  j.removeFile()
  j.disk = disk
  j.limit = j.maxBytes
  j.lost = false

proc close*(j: Journal) =
  ## The buffer is closed or Void exits normally: delete the journal.
  if j.doc != nil:
    j.doc.removeListener(j.listener)
    j.doc = nil
  j.removeFile()

func isOpen*(j: Journal): bool = j.fd >= 0

# -- finding and replaying journals ---------------------------------------------------

proc readJournal*(file: string): (JsonNode, seq[JsonNode]) =
  ## (header, entries); a torn last line (the crash) and anything after it
  ## is dropped. Raises IOError/OSError or ValueError ("not a Void journal").
  let lines = readFile(file).split('\n')
  var header: JsonNode
  try:
    header = parseJson(lines[0])
  except JsonParsingError:
    raise newException(ValueError, "not a Void journal")
  if header.kind != JObject or header{"void_swap"}.getInt(-1) != JournalVersion:
    raise newException(ValueError, "not a Void journal")
  var entries: seq[JsonNode]
  for line in lines[1 .. ^1]:
    if line.len == 0: continue
    try:
      entries.add parseJson(line)
    except JsonParsingError:
      break
  (header, entries)

proc checkExisting*(path: string): Found =
  ## A journal left for `path`: fkInUse when another running Void owns it,
  ## fkStale for one left by a crash (renamed to the .recover file so this
  ## session can journal again), else fkNone.
  let file = journalPath(path)
  let rec = recoverPath(path)
  if not fileExists(file):
    return if fileExists(rec): Found(kind: fkStale, file: rec) else: Found(kind: fkNone)
  var pid = 0
  try:
    pid = readJournal(file)[0]{"pid"}.getInt(0)
  except CatchableError:
    discard
  if pid != int(getpid()) and pidAlive(pid):
    return Found(kind: fkInUse, pid: pid)
  var older = ""
  try:
    if fileExists(rec):
      # an earlier crash's changes were never recovered or discarded: keep
      # them beside it instead of overwriting them
      older = rec[0 ..< rec.len - ".recover.jsonl".len] & ".recover-" &
              $int(getLastModificationTime(rec).toUnixFloat) & ".jsonl"
      moveFile(rec, older)
    moveFile(file, rec)
  except OSError:
    return Found(kind: fkNone)
  Found(kind: fkStale, file: rec, older: older)

proc getPos(e: JsonNode, i: int): int =
  let n = e[i]
  if n.kind != JInt: raise newException(ValueError, "bad entry")
  n.getInt

proc applyEntry(d: Document, e: JsonNode) =
  if e.kind != JArray or e.len == 0 or e[0].kind != JString:
    raise newException(ValueError, "bad entry")
  case e[0].str
  of "e":
    if e.len != 6 or e[5].kind != JString: raise newException(ValueError, "bad entry")
    d.replace((e.getPos(1), e.getPos(2)), (e.getPos(3), e.getPos(4)), e[5].str)
  of "b":
    if e.len != 3 or e[1].kind != JArray or e[2].kind != JArray or e[1].len != e[2].len:
      raise newException(ValueError, "bad entry")
    var rows: seq[int]
    var lines: seq[string]
    for i in 0 ..< e[1].len:
      let rn = e[1][i]
      let ln = e[2][i]
      if rn.kind != JInt or ln.kind != JString or '\n' in ln.str:
        raise newException(ValueError, "bad entry")
      let r = rn.getInt
      if r < 0 or r > d.bottom or (rows.len > 0 and r <= rows[^1]):
        raise newException(ValueError, "row out of range")
      rows.add r
      lines.add ln.str
    if rows.len > 0: d.replaceLines(rows, lines)
  else:
    raise newException(ValueError, "bad entry")

proc sameSig(j: JsonNode, sig: Option[FileSignature]): bool =
  if j.kind == JNull: return sig.isNone
  if sig.isNone or j.kind != JArray or j.len != 4: return false
  for x in j:
    if x.kind != JInt: return false
  let s = sig.get
  j[0].getBiggestInt == s.mtimeNs and j[1].getBiggestInt == s.size and
    uint64(j[2].getBiggestInt) == s.ino and uint64(j[3].getBiggestInt) == s.dev

proc recover*(d: Document, file: string): int =
  ## Replay a journal onto `d` (which holds the file as on disk) as one undo
  ## step. Returns the number of edits replayed. Raises RecoverError.
  var header: JsonNode
  var entries: seq[JsonNode]
  try:
    (header, entries) = readJournal(file)
  except CatchableError as e:
    raise newException(RecoverError, "can't read the journal: " & e.msg)
  var ok: bool
  if header.hasKey("snap"):
    ok = header["snap"].kind == JArray
  elif header.hasKey("disk"):        # the file is the one the edits started from
    ok = sameSig(header["disk"], fileSignature(d.path)) and not d.modified
  else:                              # older journals: a hash of that text
    ok = header{"base"}.getStr == textHash(d)
  if not ok:
    raise newException(RecoverError, "the file changed on disk after the crash (or the " &
                       "buffer was edited); the journal no longer applies")
  let rev = d.rev
  d.begin(origin = "recover", cursor = some((0, 0)))
  try:
    if header.hasKey("snap"):
      var lines: seq[string]
      for x in header["snap"]:
        if x.kind != JString: raise newException(ValueError, "bad snapshot")
        lines.add x.str
      d.replace((0, 0), d.endPos, lines.join("\n"))
    for e in entries: d.applyEntry(e)
  except CatchableError as e:        # positions that don't fit: undo what was applied
    discard d.commit()
    if d.rev != rev: d.undo()
    raise newException(RecoverError, "the journal doesn't match the file (" & e.msg & ")")
  discard d.commit()
  entries.len

proc cleanup*(maxAgeDays: int) =
  ## Delete leftover journals older than `maxAgeDays` whose Void is gone.
  let cutoff = epochTime() - float(maxAgeDays) * 86400
  for file in walkFiles(swapDir() / "*.jsonl"):
    try:
      if getLastModificationTime(file).toUnixFloat >= cutoff: continue
      var pid = 0
      if not file.endsWith(".recover.jsonl"):
        try: pid = readJournal(file)[0]{"pid"}.getInt(0)
        except CatchableError: discard
      if not pidAlive(pid): discard tryRemoveFile(file)
    except CatchableError:
      discard

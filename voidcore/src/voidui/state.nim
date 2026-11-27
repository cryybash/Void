## Void's private state directory, `$XDG_STATE_HOME/void` (`void/core/state.py`).
##
## Everything Void keeps about the user (recent files, the crash journal,
## persistent undo) goes through here: directories 0700, files 0600, whatever
## the umask says. Paths matching `sensitive_paths` are never recorded.

import std/[json, os, posix]
import ../voidcore/agent   # isSensitive (the same rule the agent host uses)

export isSensitive

const
  DirMode* = 0o700
  FileMode* = 0o600

proc stateDir*(): string =
  let x = getEnv("XDG_STATE_HOME")
  (if x.len > 0: x else: getHomeDir() / ".local" / "state") / "void"

proc ensurePrivateDir*(path: string) =
  ## Create `path` (and parents) and make sure it is owner-only.
  createDir(path)
  var st: Stat
  if stat(path.cstring, st) == 0 and (st.st_mode.int and 0o077) != 0:
    discard chmod(path.cstring, Mode(DirMode))

proc writePrivate*(path, text: string) =
  ## Atomically write `text` to `path` as an owner-only file.
  ensurePrivateDir(path.parentDir)
  let tmp = path & ".tmp"
  let fd = posix.open(tmp.cstring, O_WRONLY or O_CREAT or O_TRUNC or O_CLOEXEC, Mode(FileMode))
  if fd < 0: raiseOSError(osLastError(), tmp)
  try:
    var off = 0
    while off < text.len:
      let n = posix.write(fd, text[off].unsafeAddr, text.len - off)
      if n < 0:
        if errno == EINTR: continue
        raiseOSError(osLastError(), tmp)
      off += n
    discard fchmod(fd, Mode(FileMode))   # an older tmp file may have had other bits
  except CatchableError:
    discard posix.close(fd)
    discard tryRemoveFile(tmp)
    raise
  discard posix.close(fd)
  moveFile(tmp, path)

# -- recent files ---------------------------------------------------------------

proc recentPath*(): string = stateDir() / "recent.json"

proc readRecent*(): seq[string] =
  try:
    let j = parseFile(recentPath())
    if j.kind == JArray:
      for x in j:
        if x.kind == JString: result.add x.str
  except CatchableError:
    discard

proc addRecentFile*(path: string, maxFiles: int, sensitive: openArray[string]) =
  ## Put `path` first in the recent list (capped). A sensitive file is never
  ## recorded: which secrets you open is private too.
  if maxFiles <= 0 or isSensitive(path, sensitive): return
  let full = absolutePath(path)
  var files = @[full]
  for f in readRecent():
    if f != full and files.len < maxFiles: files.add f
  try:
    writePrivate(recentPath(), $(%files))
  except CatchableError:
    discard               # a convenience: never fail an open over it

## The system clipboard for the `"+` and `"*` registers (and, if the user
## turns it on, the `clipboard` setting's automatic copy). The port of
## `void/core/clipboard.py`, which is the spec.
##
## Privacy rules (owner decision 2026-11-26):
## * Nothing here runs unless the user asks for a clipboard register: the
##   tool is looked up at first use, never at start-up.
## * Tools run without a shell; the text goes in on stdin (never on a command
##   line other processes can read); each call has a timeout.
## * OSC 52 (copy through the terminal, works over SSH) is used only when the
##   `osc52` setting is on, and only to copy: the clipboard is never read
##   through the terminal.
##
## `"+` is the clipboard, `"*` the primary selection where one exists (X11,
## Wayland); on macOS both are the one pasteboard.

import std/[base64, monotimes, os, posix, times]
import ../voidcore/operators

const
  TimeoutMs* = 2000          ## per tool call
  Osc52Max* = 100_000        ## bytes of base64; many terminals drop more

type
  ClipboardError* = object of CatchableError

  Provider* = object
    name*: string
    copyPlus*, copyStar*, pastePlus*, pasteStar*: seq[string]

var
  osc52Writer*: proc (data: string)   ## raw bytes to the terminal; nil = no terminal
  provider: Provider
  detected = false

proc providers(): seq[(string, Provider)] =
  ## (what the session needs, provider), in order of preference.
  @[("darwin", Provider(name: "pbcopy", copyPlus: @["pbcopy"], copyStar: @["pbcopy"],
                        pastePlus: @["pbpaste"], pasteStar: @["pbpaste"])),
    ("WAYLAND_DISPLAY", Provider(name: "wl-copy", copyPlus: @["wl-copy"],
        copyStar: @["wl-copy", "--primary"], pastePlus: @["wl-paste", "--no-newline"],
        pasteStar: @["wl-paste", "--no-newline", "--primary"])),
    ("DISPLAY", Provider(name: "xclip",
        copyPlus: @["xclip", "-selection", "clipboard", "-in"],
        copyStar: @["xclip", "-selection", "primary", "-in"],
        pastePlus: @["xclip", "-selection", "clipboard", "-out"],
        pasteStar: @["xclip", "-selection", "primary", "-out"])),
    ("DISPLAY", Provider(name: "xsel", copyPlus: @["xsel", "--clipboard", "--input"],
        copyStar: @["xsel", "--primary", "--input"],
        pastePlus: @["xsel", "--clipboard", "--output"],
        pasteStar: @["xsel", "--primary", "--output"]))]

proc detect*(): Provider =
  ## The first usable provider for this session (name "" if none).
  for (needs, p) in providers():
    if needs == "darwin":
      when not defined(macosx): continue
    elif getEnv(needs).len == 0:
      continue
    if findExe(p.copyPlus[0]).len > 0 and findExe(p.pastePlus[0]).len > 0:
      return p

proc current*(): Provider =
  if not detected:
    provider = detect()
    detected = true
  provider

proc reset*() =
  ## Forget the detected provider (tests; or after the environment changed).
  detected = false
  provider = Provider()

const NoTool = "no clipboard tool found (install wl-clipboard, xclip or xsel" &
               ", or set osc52 = true to copy through the terminal)"

proc run*(argv: seq[string], input: string, capture: bool, timeoutMs = TimeoutMs): string =
  ## Run `argv` (no shell) with `input` on stdin and stderr to /dev/null;
  ## stdout is returned if `capture`, else goes to /dev/null (copy tools fork
  ## a process that keeps serving the selection: a pipe would never close).
  ## Raises ClipboardError on failure, a non-zero exit or the timeout.
  let exe = findExe(argv[0])
  if exe.len == 0: raise newException(ClipboardError, argv[0] & " not found")
  var inPipe, outPipe: array[2, cint]
  if pipe(inPipe) != 0: raise newException(ClipboardError, "pipe failed")
  if capture and pipe(outPipe) != 0:
    discard close(inPipe[0]); discard close(inPipe[1])
    raise newException(ClipboardError, "pipe failed")
  for fd in [inPipe[0], inPipe[1]]: discard fcntl(fd, F_SETFD, FD_CLOEXEC)
  if capture:
    for fd in [outPipe[0], outPipe[1]]: discard fcntl(fd, F_SETFD, FD_CLOEXEC)
  let cargs = allocCStringArray(argv)
  let devnull = "/dev/null".cstring
  let cexe = exe.cstring
  let pid = fork()
  if pid == 0:
    # only fds 0-2 may stay open: a copy of the stdin pipe's write end here
    # would keep the tool from ever seeing the end of its input
    discard dup2(inPipe[0], 0)
    let null = posix.open(devnull, O_RDWR)
    if capture: discard dup2(outPipe[1], 1) else: discard dup2(null, 1)
    discard dup2(null, 2)
    for fd in [inPipe[0], inPipe[1], null]:
      if fd > 2: discard close(fd)
    if capture:
      for fd in [outPipe[0], outPipe[1]]:
        if fd > 2: discard close(fd)
    discard execv(cexe, cargs)
    exitnow(127)
  deallocCStringArray(cargs)
  discard close(inPipe[0])
  if capture: discard close(outPipe[1])
  if pid < 0:
    discard close(inPipe[1])
    if capture: discard close(outPipe[0])
    raise newException(ClipboardError, "fork failed")
  let deadline = getMonoTime() + initDuration(milliseconds = timeoutMs)
  proc left(): cint = cint(max(0, (deadline - getMonoTime()).inMilliseconds))
  var timedOut = false
  # write the input, never blocking past the deadline
  discard fcntl(inPipe[1], F_SETFL, fcntl(inPipe[1], F_GETFL) or O_NONBLOCK)
  var off = 0
  while off < input.len:
    var pfd = TPollfd(fd: inPipe[1], events: POLLOUT)
    if poll(pfd.addr, 1, left()) <= 0:
      timedOut = true
      break
    let n = write(inPipe[1], input[off].unsafeAddr, input.len - off)
    if n < 0:
      if errno in [EINTR, EAGAIN]: continue
      break                          # the tool closed stdin: let its exit status speak
    off += n
  discard close(inPipe[1])
  if capture:
    var buf: array[16384, char]
    while not timedOut:
      var pfd = TPollfd(fd: outPipe[0], events: POLLIN)
      if poll(pfd.addr, 1, left()) <= 0:
        timedOut = true
        break
      let n = read(outPipe[0], buf[0].addr, buf.len)
      if n < 0 and errno == EINTR: continue
      if n <= 0: break
      let start = result.len
      result.setLen(start + n)
      copyMem(result[start].addr, buf[0].addr, n)
    discard close(outPipe[0])
  var status: cint
  if timedOut: discard kill(pid, SIGKILL)   # hung on its pipes: never wait on it blind
  while true:
    let r = waitpid(pid, status, if timedOut: 0 else: WNOHANG)
    if r == pid: break
    if r < 0 and errno != EINTR: break
    if not timedOut and left() == 0:
      timedOut = true
      discard kill(pid, SIGKILL)
      continue
    if r == 0: sleep(5)
  if timedOut:
    raise newException(ClipboardError, argv[0] & " timed out")
  if not WIFEXITED(status) or WEXITSTATUS(status) != 0:
    raise newException(ClipboardError, argv[0] & " failed (exit status " &
                       $WEXITSTATUS(status) & ")")

proc osc52*(text: string) =
  if osc52Writer == nil: raise newException(ClipboardError, "OSC 52 needs a terminal")
  let data = encode(text)
  if data.len > Osc52Max:
    raise newException(ClipboardError, "too much text for OSC 52 (" & $data.len & " bytes)")
  osc52Writer("\e]52;c;" & data & "\a")

proc copy*(text: string, selection = "+", useOsc52 = false) =
  ## Put `text` on the system clipboard. Raises ClipboardError.
  let p = current()
  if p.name.len == 0:
    if useOsc52 and osc52Writer != nil:
      osc52(text)
      return
    raise newException(ClipboardError, NoTool)
  try:
    discard run(if selection == "*": p.copyStar else: p.copyPlus, text, capture = false)
  except ClipboardError as e:
    raise newException(ClipboardError, p.name & " failed: " & e.msg)
  if useOsc52 and osc52Writer != nil: osc52(text)

proc paste*(selection = "+"): string =
  ## The system clipboard's text. Raises ClipboardError.
  let p = current()
  if p.name.len == 0: raise newException(ClipboardError, NoTool)
  try:
    result = run(if selection == "*": p.pasteStar else: p.pastePlus, "", capture = true)
  except ClipboardError as e:
    raise newException(ClipboardError, p.name & " failed: " & e.msg)

proc systemClipboard*(): Clipboard =
  ## The hook for `Registers.clipboard`.
  Clipboard(copy: proc (text, selection: string, osc52: bool) = copy(text, selection, osc52),
            paste: proc (selection: string): string = paste(selection))

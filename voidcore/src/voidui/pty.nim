## Child programs in a pseudo-terminal (the agent panel runs Arwen's own REPL
## this way, so everything she does in her terminal works the same in Void).
##
## `spawn` forks the command with the PTY as its stdin/stdout/stderr and, if
## asked, one end of a private socketpair as fd 3 (`VOID_AGENT_FD=3`): the
## Void Agent Protocol runs over it, apart from what she prints. Nothing goes
## through the filesystem or the network.

import std/[os, posix, sequtils, strutils, termios]

const SIGWINCH* = 28.cint   ## Linux; std/posix doesn't export it

type
  Child* = object
    pid*: Pid
    master*: cint          ## the PTY (her terminal), non-blocking
    side*: cint            ## our end of the protocol socketpair (-1: none)
    exited*: bool
    status*: int           ## exit code, or -signal

var
  O_CLOEXEC_VAL {.importc: "O_CLOEXEC", header: "<fcntl.h>".}: cint
  TIOCSCTTY {.importc, header: "<sys/ioctl.h>".}: culong
  TIOCSWINSZ {.importc, header: "<sys/ioctl.h>".}: culong
  SOCK_CLOEXEC {.importc, header: "<sys/socket.h>".}: cint

proc posix_openpt(flags: cint): cint {.importc, header: "<stdlib.h>".}
proc grantpt(fd: cint): cint {.importc, header: "<stdlib.h>".}
proc unlockpt(fd: cint): cint {.importc, header: "<stdlib.h>".}
proc ptsname(fd: cint): cstring {.importc, header: "<stdlib.h>".}

proc setNonBlocking*(fd: cint) =
  let fl = fcntl(fd, F_GETFL)
  discard fcntl(fd, F_SETFL, fl or O_NONBLOCK)

proc setWinSize*(fd: cint, cols, rows: int) =
  var ws: IOctl_WinSize
  ws.ws_col = uint16(max(cols, 1))
  ws.ws_row = uint16(max(rows, 1))
  discard ioctl(fd, TIOCSWINSZ, ws.addr)

proc spawn*(command: string, args: seq[string], cwd: string, cols, rows: int,
            extraEnv: seq[(string, string)] = @[], sideChannel = true): Child =
  ## Start `command` in a new PTY of cols x rows. Raises OSError if it can't.
  let exe = if '/' in command: expandTilde(command) else: findExe(command)
  if exe.len == 0 or not fileExists(exe) or access(exe.cstring, X_OK) != 0:
    raise newException(OSError, "command not found: " & command)
  let master = posix_openpt(O_RDWR or O_NOCTTY or O_CLOEXEC_VAL)
  if master < 0: raiseOSError(osLastError(), "posix_openpt")
  if grantpt(master) != 0 or unlockpt(master) != 0:
    discard close(master)
    raiseOSError(osLastError(), "grantpt")
  let slaveName = $ptsname(master)
  setWinSize(master, cols, rows)
  var pair: array[2, cint] = [-1.cint, -1]
  if sideChannel:
    if socketpair(AF_UNIX, SOCK_STREAM or SOCK_CLOEXEC, 0, pair) != 0:
      discard close(master)
      raiseOSError(osLastError(), "socketpair")
  # everything the child needs is built before fork: after it, only exec-safe calls
  var argv = @[command] & args
  let cargv = allocCStringArray(argv)
  var env: seq[string]
  let drop = ["VOID_AGENT_FD", "VOID_AGENT_PROTOCOL", "TERM", "COLORTERM", "COLUMNS", "LINES"]
  for k, v in envPairs():
    if k notin drop and not extraEnv.anyIt(it[0] == k): env.add k & "=" & v
  env.add "TERM=xterm-256color"
  env.add "COLORTERM=truecolor"
  if sideChannel:
    env.add "VOID_AGENT_FD=3"
    env.add "VOID_AGENT_PROTOCOL=2"
  for (k, v) in extraEnv: env.add k & "=" & v
  let cenv = allocCStringArray(env)
  let cexe = exe.cstring
  let cslave = slaveName.cstring
  let ccwd = cwd.cstring
  let pid = fork()
  if pid < 0:
    deallocCStringArray(cargv)
    deallocCStringArray(cenv)
    raiseOSError(osLastError(), "fork")
  if pid == 0:
    # child
    discard setsid()
    let slave = posix.open(cslave, O_RDWR)
    if slave < 0: exitnow(127)
    discard ioctl(slave, TIOCSCTTY, 0)
    discard dup2(slave, 0)
    discard dup2(slave, 1)
    discard dup2(slave, 2)
    if slave > 2: discard close(slave)
    if sideChannel:
      discard dup2(pair[1], 3)          # dup2 clears close-on-exec on fd 3
    var sa: Sigaction                   # default signal handling for the child
    sa.sa_handler = SIG_DFL
    for sig in [SIGINT, SIGQUIT, SIGTSTP, SIGTTIN, SIGTTOU, SIGCHLD, SIGPIPE, SIGWINCH]:
      discard sigaction(sig, sa, nil)
    var empty, old: Sigset
    discard sigemptyset(empty)
    discard sigprocmask(SIG_SETMASK, empty, old)
    discard chdir(ccwd)
    discard execve(cexe, cargv, cenv)
    exitnow(127)
  # parent
  deallocCStringArray(cargv)
  deallocCStringArray(cenv)
  if sideChannel:
    discard close(pair[1])
    setNonBlocking(pair[0])
  setNonBlocking(master)
  Child(pid: pid, master: master, side: pair[0])

proc poll*(c: var Child): bool =
  ## Reap the child if it exited; true if it is (now) gone.
  if c.exited: return true
  var st: cint
  let r = waitpid(c.pid, st, WNOHANG)
  if r == c.pid:
    c.exited = true
    c.status = if WIFEXITED(st): int(WEXITSTATUS(st))
               elif WIFSIGNALED(st): -int(WTERMSIG(st)) else: -1
  c.exited

proc readSome*(fd: cint, buf: var string, max = 65536): int =
  ## Read what's there (non-blocking). >0 bytes read, 0 nothing now, -1 closed.
  if fd < 0: return -1
  let start = buf.len
  buf.setLen(start + max)
  let n = posix.read(fd, buf[start].addr, max)
  buf.setLen(start + (if n > 0: n else: 0))
  if n > 0: return n
  if n == 0: return -1
  if errno == EAGAIN or errno == EWOULDBLOCK or errno == EINTR: return 0
  -1

proc writeSome*(fd: cint, data: var string): bool =
  ## Write as much of `data` as the fd takes now and drop it from `data`.
  ## False if the fd is broken.
  while data.len > 0:
    let n = posix.write(fd, data[0].addr, data.len)
    if n > 0:
      data = data[n .. ^1]
    elif n < 0 and errno == EINTR:
      continue
    elif n < 0 and (errno == EAGAIN or errno == EWOULDBLOCK):
      return true
    else:
      return false
  true

proc terminate*(c: var Child, hard = false) =
  ## Ask the child to stop (SIGHUP, like closing a terminal); SIGKILL if `hard`.
  if c.exited or c.pid <= 0: return
  discard kill(c.pid, if hard: SIGKILL else: SIGHUP)

proc close*(c: var Child) =
  if c.master >= 0:
    discard posix.close(c.master)
    c.master = -1
  if c.side >= 0:
    discard posix.close(c.side)
    c.side = -1

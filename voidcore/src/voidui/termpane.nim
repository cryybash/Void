## The inline terminal (Ctrl-/): your shell in a pseudo-terminal, in a pane
## under the text. The Python build ran one command at a time; this is a
## real terminal (full-screen programs, job control, colours), drawn by the
## same VT emulator as Arwen's panel.
##
## Keys: Ctrl-/ shows the pane and gives it the focus, and from the pane
## hides it again (the shell keeps running; `exit` ends it). Everything else
## goes to the shell while it has the focus. Shift-PageUp/Down and the wheel
## scroll its history. Ex: `:term` (show), `:term hide`, `:term stop`.
##
## Privacy: the shell gets no buffer text and no agent socket; its output
## lives only in memory (the scrollback), never on disk.

import std/[os, posix, strutils]
import ./term, ./vt, ./pty, ./theme, ./draw

type
  TermPane* = ref object
    visible*, focused*: bool
    running*: bool
    child: Child
    vt*: Vt
    ptyOut: string
    scroll*: int
    rect*: Rect
    note*: string
    height*: int                ## rows of terminal (the title row comes on top)
    shell*: string

const ToggleKey* = "\x1f"       ## Ctrl-/ (terminals send it as Ctrl-_, 0x1f)

proc newTermPane*(height: int, shell = ""): TermPane =
  let sh = if shell.len > 0: shell
           elif getEnv("SHELL").len > 0: getEnv("SHELL")
           else: "/bin/sh"
  TermPane(height: max(height, 3), shell: sh, vt: newVt(80, 10),
           child: Child(master: -1, side: -1))

proc fds*(p: TermPane): seq[cint] =
  if p.running and p.child.master >= 0: result.add p.child.master

proc wantsWrite*(p: TermPane): seq[cint] =
  if p.running and p.ptyOut.len > 0 and p.child.master >= 0: result.add p.child.master

proc flushOut*(p: TermPane) =
  if p.running and p.child.master >= 0 and p.ptyOut.len > 0:
    discard writeSome(p.child.master, p.ptyOut)

proc start*(p: TermPane, cols, rows: int): bool =
  if p.running: return true
  p.vt = newVt(max(cols, 10), max(rows, 2))
  p.ptyOut.setLen 0
  p.scroll = 0
  try:
    p.child = spawn(p.shell, @[], getCurrentDir(), max(cols, 10), max(rows, 2),
                    extraEnv = @[("VOID_TERMINAL", "1")], sideChannel = false)
  except OSError as e:
    p.note = "Can't start the shell '" & p.shell & "': " & e.msg
    return false
  p.running = true
  p.note = ""
  true

proc stop*(p: TermPane) =
  if not p.running: return
  p.child.terminate()
  for i in 0 ..< 20:
    if p.child.poll(): break
    discard usleep(10_000)
  if not p.child.exited:
    p.child.terminate(hard = true)
    discard p.child.poll()
  p.child.close()
  p.running = false
  p.focused = false

proc childGone(p: TermPane) =
  discard p.child.poll()
  p.child.close()
  p.running = false
  p.focused = false
  p.visible = false
  let code = p.child.status
  p.note = "The shell exited" & (if code == 0: "" elif code < 0: " (signal " & $(-code) & ")"
                                 else: " (status " & $code & ")") & ". Ctrl-/ starts a new one."

proc readable*(p: TermPane, fd: cint): bool =
  if not p.running or fd != p.child.master: return false
  var buf = ""
  let n = readSome(fd, buf)
  if n > 0:
    p.vt.feed(buf)
    let replies = p.vt.takeReplies()
    if replies.len > 0: p.ptyOut.add replies
    if p.scroll > 0: p.scroll = 0
    return true
  if n < 0:
    p.childGone()
    return true
  false

proc tick*(p: TermPane): bool =
  if p.running and p.child.poll():
    p.childGone()
    return true
  false

proc resize*(p: TermPane, cols, rows: int) =
  let c = max(cols, 10)
  let r = max(rows, 2)
  if c == p.vt.w and r == p.vt.h: return
  p.vt.resize(c, r)
  if p.running: setWinSize(p.child.master, c, r)

proc keyEvent*(p: TermPane, e: Event) =
  if not p.running or e.kind == evMouse: return
  if e.kind in {evFocusIn, evFocusOut} and not p.vt.focusEvents: return
  if e.kind == evPaste and not p.vt.bracketedPaste:
    p.ptyOut.add e.text
    return
  var bytes = e.keyBytes
  if p.vt.appCursor and e.kind == evKey and e.mods == {} and
      e.key in {kUp, kDown, kLeft, kRight, kHome, kEnd}:
    bytes = "\eO" & bytes[^1]
  p.ptyOut.add bytes
  p.scroll = 0

proc scrollBy*(p: TermPane, n: int) =
  p.scroll = clamp(p.scroll + n, 0, p.vt.scrollback.len)

proc toggle*(p: TermPane, cols: int): string =
  ## Ctrl-/. Returns an error to show, or "".
  if p.focused:
    p.focused = false
    p.visible = false
    return ""
  p.visible = true
  if not p.running and not p.start(cols, p.height):
    p.visible = false
    return p.note
  p.focused = true
  ""

proc exCommand*(p: TermPane, cmd: string, cols: int): (bool, string) =
  ## :term [hide|stop]. (handled, error to show).
  let parts = cmd.strip.split(maxsplit = 1)
  if parts.len == 0 or parts[0] notin ["term", "terminal"]: return (false, "")
  let rest = if parts.len > 1: parts[1].strip else: ""
  case rest
  of "":
    p.focused = false
    return (true, p.toggle(cols))
  of "hide":
    p.visible = false
    p.focused = false
  of "stop":
    p.stop()
    p.visible = false
  else:
    return (true, "Usage: :term [hide|stop]")
  (true, "")

proc draw*(p: TermPane, g: var Grid, r: Rect, th: Theme): (int, int) =
  ## Title row + the shell's screen. Returns its cursor when focused.
  p.rect = r
  result = (-1, -1)
  if r.w < 4 or r.h < 2: return
  let ts = if p.focused: th.styles[rPanelTitle] else: th.styles[rStatus]
  g.fill(r.x, r.y, r.w, ts.fg, ts.bg, ts.attrs)
  var title = " Terminal · " & p.shell.extractFilename
  if p.scroll > 0: title.add " · scrolled back " & $p.scroll
  title.add (if p.focused: "  [Ctrl-/: hide] " else: "  [Ctrl-/: focus] ")
  g.put(r.x, r.y, title, ts.fg, ts.bg, ts.attrs, maxX = r.x + r.w)
  let body = Rect(x: r.x, y: r.y + 1, w: r.w, h: r.h - 1)
  for y in body.y ..< body.y + body.h: g.fill(body.x, y, body.w)
  p.resize(body.w, body.h)
  p.vt.blit(g, body.x, body.y, body.w, body.h, p.scroll)
  if p.focused and p.scroll == 0 and p.vt.cursorVisible:
    let (cx, cy) = p.vt.cursor
    result = (body.x + cx, body.y + cy)

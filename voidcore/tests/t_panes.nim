## The inline terminal (Ctrl-/), the file finder (Ctrl-F) and the mouse in
## the text, through the whole App with no terminal: bytes go through the
## input parser into `handleEvent`, frames are read back as text.

import std/[monotimes, os, posix, sequtils, strutils, times, unicode]
import unittest2
import voidcore/editor
import voidui/[app, config, term, termpane, finder]

let tmp = getTempDir() / "voidpanes-test-" & $getCurrentProcessId()
removeDir(tmp)
createDir(tmp)
putEnv("XDG_STATE_HOME", tmp / "state")
putEnv("SHELL", "/bin/sh")
putEnv("PS1", "$ ")
putEnv("ENV", "")

proc rowText(g: Grid, y: int): string =
  for x in 0 ..< g.w:
    let c = g.at(x, y)
    if c.ch > 0: result.add $Rune(c.ch)
    elif c.ch < 0: result.add g.clusters[-c.ch - 1]
  result = result.strip(leading = false)

proc screen(a: App): seq[string] =
  let (g, _, _) = a.frame()
  for y in 0 ..< g.h: result.add g.rowText(y)

proc newTestApp(cols = 80, rows = 20): App =
  var errors: seq[string]
  let s = loadSettings(tmp / "none.toml", errors)
  result = newApp(s, errors, cols, rows)

proc send(a: App, bytes: string) =
  var p: Parser
  p.feed(bytes.toOpenArray(0, bytes.high))
  for e in p.events(flush = true): a.handleEvent(e)

proc pump(a: App, want: string, timeoutMs = 4000): bool =
  ## Let the shell run until `want` shows on the screen.
  let deadline = getMonoTime() + initDuration(milliseconds = timeoutMs)
  while getMonoTime() < deadline:
    a.term.flushOut()
    for fd in a.term.fds:
      var pfd = TPollfd(fd: fd, events: POLLIN)
      if posix.poll(pfd.addr, 1, 20) > 0: discard a.term.readable(fd)
    discard a.term.tick()
    if want in a.screen.join("\n"): return true
    if not a.term.running and a.term.fds.len == 0: discard posix.poll(nil, 0, 20)
  false

proc done(a: App) =
  ## Clean up without touching the real terminal (`finish` leaves raw mode).
  a.term.stop()

  a.ed.close()

proc click(x, y: int): string = "\e[<0;" & $(x + 1) & ";" & $(y + 1) & "M"
proc wheel(up: bool, x, y: int): string =
  "\e[<" & (if up: "64" else: "65") & ";" & $(x + 1) & ";" & $(y + 1) & "M"

suite "inline terminal (Ctrl-/)":
  test "runs a real shell under the text; keys go to it, not the buffer":
    writeFile(tmp / "a.txt", "hello\n")
    let a = newTestApp()
    a.openArgs(@[tmp / "a.txt"])
    a.send("\x1f")
    check a.term.visible and a.term.focused and a.term.running
    check a.pump("$")
    a.send("echo hi-$((1+2))\r")
    check a.pump("hi-3")
    let s = a.screen
    check s.anyIt(it.startsWith(" Terminal · sh"))
    check s[^1].contains("NORMAL")            # the status row stays at the bottom
    check a.ed.doc.text == "hello"
    a.send("\x1f")                            # hide: the editor has the keys again
    check not a.term.visible and not a.term.focused and a.term.running
    a.send("x")
    check a.ed.doc.text == "ello"
    a.send("\x1f")                            # back: same shell, same history
    check a.term.focused
    check a.pump("hi-3")
    a.send("exit\r")
    check a.pump("NORMAL")
    for i in 0 ..< 50:
      if not a.term.running: break
      discard a.pump("@@never@@", 20)
    check not a.term.running and not a.term.visible
    a.done()

  test "Ctrl-T in a focused shell is the shell's; in the editor it changes the theme":
    let a = newTestApp()
    a.openArgs(@[])
    a.send("\x1f")
    check a.term.focused and a.pump("$")
    let before = a.theme.name
    a.send("\x14")                            # bash/readline: transpose; not a theme switch
    check a.theme.name == before and a.term.focused
    a.send("\x1f")
    check not a.term.focused
    a.send("\x14")
    check a.theme.name != before and a.ed.lastMessage.startsWith("Theme: ")
    a.done()

  test "Ctrl-A goes to a focused shell (line start), not to Arwen's panel":
    let a = newTestApp()
    a.openArgs(@[])
    a.send("\x1f")
    check a.pump("$")
    a.send("\x01")
    check a.term.focused and not a.panel.visible and not a.panel.focused
    a.send("\x1f")                            # out of the shell, Ctrl-A is hers again
    check not a.term.focused
    a.done()

  test "a shell pane with no room loses the keys instead of typing blind":
    writeFile(tmp / "b.txt", "hello\n")
    let a = newTestApp()
    a.openArgs(@[tmp / "b.txt"])
    a.send("\x1f")
    check a.pump("$") and a.term.focused
    a.rows = 5                                 # too short for the pane
    a.send("x")
    check not a.term.focused
    check a.ed.doc.text == "ello"              # the key went to the visible editor
    a.done()

  test "the shell gets no agent socket and no buffer text":
    let a = newTestApp()
    a.openArgs(@[])
    a.send("\x1f")
    check a.pump("$")
    # every expected word only appears in the output, never in the typed line
    a.send("echo A=${VOID_AGENT_FD:-no}ne T=$VOID_TERMINAL; [ -e /proc/$$/fd/3 ] && echo HAS''3 || echo NO''3\r")
    check a.pump("NO3")
    let shown = a.screen.join("\n")
    check shown.contains("A=none T=1")
    check not shown.contains("HAS3")
    a.term.stop()
    a.done()

  test ":term shows it, :term stop ends it":
    let a = newTestApp()
    a.openArgs(@[])
    a.send(":term\r")
    check a.term.running and a.term.focused
    a.send("\x1f")
    a.send(":term stop\r")
    check not a.term.running and not a.term.visible
    a.done()

  test "Ctrl-/ reports a shell that can't start":
    let a = newTestApp()
    a.openArgs(@[])
    a.term.shell = tmp / "no-such-shell"
    a.send("\x1f")
    check not a.term.visible and not a.term.focused
    check "Can't start the shell" in a.ed.lastMessage
    a.done()

suite "file finder (Ctrl-F)":
  setup:
    let root = tmp / "proj"
    removeDir(root)
    createDir(root / "docs")
    createDir(root / "src" / "deep")
    createDir(root / "node_modules" / "pkg")
    createDir(root / ".hidden")
    writeFile(root / "docs" / "readme.md", "read me\n")
    writeFile(root / "src" / "main.nim", "echo 1\n")
    writeFile(root / "src" / "deep" / "util.nim", "proc u() = discard\n")
    writeFile(root / "node_modules" / "pkg" / "readme.md", "vendored\n")
    writeFile(root / ".hidden" / "secret.txt", "x\n")
    writeFile(root / ".dotfile", "x\n")
    writeFile(root / "top.txt", "top\n")
    setCurrentDir(root)

  test "browses folders and opens a file":
    let a = newTestApp()
    a.openArgs(@[])
    a.send("\x06")
    check a.finder.visible and a.finder.focused
    check a.finder.entries == @["../", "docs/", "node_modules/", "src/", "top.txt"]
    check a.screen.anyIt(it.contains("│ Files"))
    a.send("jjj")                              # src/
    check a.finder.entries[a.finder.selected] == "src/"
    a.send("k")                                # node_modules/
    a.send("k\r")                              # docs/, Enter goes in
    check a.finder.cwd.endsWith("docs")
    check a.finder.entries == @["../", "readme.md"]
    a.send("j\r")                              # readme.md
    check a.ed.doc.text == "read me"
    check not a.finder.visible and not a.finder.focused
    a.done()

  test "h goes up, . shows hidden files, Esc gives the keys back":
    let a = newTestApp()
    a.openArgs(@[])
    a.send("\x06")
    a.send(".")
    check ".hidden/" in a.finder.entries and ".dotfile" in a.finder.entries
    a.send("h")
    check a.finder.cwd == tmp
    a.send("\e")
    check a.finder.visible and not a.finder.focused
    a.send("\x06")                             # focus again
    check a.finder.focused
    a.send("\x06")                             # and hide
    check not a.finder.visible
    a.done()

  test "/ finds files anywhere below, fuzzily, skipping vendored folders":
    let a = newTestApp()
    a.openArgs(@[])
    a.send("\x06/rdm")
    check a.finder.querying
    check a.finder.hits[0] == "docs/readme.md"
    check a.finder.hits.allIt(not it.startsWith("node_modules") and not it.startsWith("."))
    a.send("\x7f\x7f\x7f")
    check a.finder.hits.len == 4                # every project file, query empty
    a.send("utl")
    check a.finder.hits[0] == "src/deep/util.nim"
    a.send("\r")
    check a.ed.doc.text == "proc u() = discard"
    check a.ed.doc.path.endsWith("src/deep/util.nim")
    a.done()

  test "Esc ends the query first, then leaves the panel":
    let a = newTestApp()
    a.openArgs(@[])
    a.send("\x06/x\e")
    check not a.finder.querying and a.finder.focused
    a.send("\e")
    check not a.finder.focused
    a.done()

suite "mouse in the text":
  test "a click puts the cursor there; the gutter and past the end are ignored":
    writeFile(tmp / "m.txt", "first line\n\tsecond\nthird\n")
    let a = newTestApp()
    a.openArgs(@[tmp / "m.txt"])
    discard a.screen
    let x0 = a.area.text.x + a.area.gutter
    let y0 = a.area.text.y
    a.send(click(x0 + 6, y0))
    check a.ed.cursor.pos == (0, 6)
    a.send(click(x0 + 2, y0 + 1))           # inside the tab's 4 columns: the tab
    check a.ed.cursor.pos == (1, 0)
    a.send(click(x0 + 5, y0 + 1))           # "\tsecond": s at 4, e at 5
    check a.ed.cursor.pos == (1, 2)
    a.send(click(x0 + 40, y0 + 2))          # past the end: the last character
    check a.ed.cursor.pos == (2, 4)
    a.send(click(0, y0))                    # the gutter
    check a.ed.cursor.pos == (2, 4)
    a.send(click(x0, y0 + 10))              # below the text
    check a.ed.cursor.pos == (2, 4)
    a.done()

  test "the wheel scrolls; the cursor follows only when it leaves the screen":
    var lines: seq[string]
    for i in 0 ..< 200: lines.add "line " & $i
    writeFile(tmp / "long.txt", lines.join("\n") & "\n")
    let a = newTestApp(rows = 12)
    a.openArgs(@[tmp / "long.txt"])
    discard a.screen
    a.send(wheel(false, 5, 3))
    discard a.screen
    check a.ed.view.viewport.row == 3
    check a.ed.cursor.row == 3
    a.send(wheel(true, 5, 3))
    discard a.screen
    check a.ed.view.viewport.row == 0
    check a.ed.cursor.row == 3               # still on screen: stays
    for i in 0 ..< 100: a.send(wheel(false, 5, 3))
    discard a.screen
    check a.ed.view.viewport.row == 200 - a.ed.view.viewport.nRows
    a.done()

removeDir(tmp)

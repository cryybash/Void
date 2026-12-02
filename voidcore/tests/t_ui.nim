## The front end without a terminal: config, files and tabs, whole frames
## (drawn into a grid and read back as text), the review keys and user keybinds.

import std/[json, options, os, sequtils, strutils, tables, times, unicode]
import unittest2
import voidcore/[agent, editor]
import voidui/[app, config, files, hud, panel, term, theme]

let tmp = getTempDir() / "voidui-test-" & $getCurrentProcessId()
createDir(tmp)
putEnv("XDG_STATE_HOME", tmp / "state")

proc rowText(g: Grid, y: int): string =
  for x in 0 ..< g.w:
    let c = g.at(x, y)
    if c.ch > 0: result.add $Rune(c.ch)
    elif c.ch < 0: result.add g.clusters[-c.ch - 1]
  result = result.strip(leading = false)

proc screen(a: App): seq[string] =
  let (g, _, _) = a.frame()
  for y in 0 ..< g.h: result.add g.rowText(y)

proc newTestApp(toml = "", cols = 80, rows = 12): App =
  let path = tmp / "config-" & $cols & "-" & $toml.len & ".toml"
  writeFile(path, toml)
  var errors: seq[string]
  let s = loadSettings(path, errors)
  result = newApp(s, errors, cols, rows)

proc click(x, y: int): string = "\e[<0;" & $(x + 1) & ";" & $(y + 1) & "M"
proc wheelDown(x, y: int): string = "\e[<65;" & $(x + 1) & ";" & $(y + 1) & "M"

proc send(a: App, bytes: string) =
  var p: Parser
  p.feed(bytes.toOpenArray(0, bytes.high))
  for e in p.events(flush = true): a.handleEvent(e)

proc feed(a: App, keys: string) =
  for k in parseKeys(keys): a.ed.handleKey(k)

suite "config":
  test "defaults, values, and every problem reported":
    var errors: seq[string]
    let p = tmp / "c1.toml"
    writeFile(p, """
indent_width = 2
show_hud = "yes"
bogus = 1
clipboard = "sometimes"
sensitive_paths = ["*.key"]
[keys.normal]
"<C-s>" = "command:write"
"x" = 3
[keys.weird]
a = "b"
[agent]
command = "my-arwen"
panel = "left"
panel_size = 50
review = false
nope = true
""")
    let s = loadSettings(p, errors)
    check s.indentWidth == 2
    check s.showHud                               # bad type: default kept
    check s.clipboard == "off"
    check s.sensitivePaths == @["*.key"]
    check s.keys["normal"]["<C-s>"] == "command:write"
    check "x" notin s.keys["normal"]
    check s.agent.command == "my-arwen" and s.agent.panelSize == 50 and not s.agent.review
    check s.agent.panel == "right"
    let all = errors.join("\n")
    for want in ["'show_hud' should be bool", "unknown setting 'bogus'",
                 "'clipboard' must be one of", "[keys.weird]: unknown mode",
                 "\"x\" should be a string", "[agent] 'panel' must be one of",
                 "[agent] unknown setting 'nope'"]:
      check want in all
  test "bad TOML: defaults and one clear error":
    var errors: seq[string]
    let p = tmp / "c2.toml"
    writeFile(p, "indent_width = = 3\n")
    let s = loadSettings(p, errors)
    check s.indentWidth == 4 and errors.len == 1 and "using default settings" in errors[0]
  test "missing file: defaults, no errors":
    var errors: seq[string]
    discard loadSettings(tmp / "none.toml", errors)
    check errors.len == 0

suite "files and tabs":
  test ":w, :saveas, :e!, :tabc, recent files skip secrets":
    let a = newTestApp()
    let p = tmp / "f1.txt"
    writeFile(p, "hello\n")
    a.openArgs(@[p])
    a.feed("Aworld<Esc>:w<CR>")
    check readFile(p) == "helloworld\n"
    check not a.ed.doc.modified
    a.feed(":saveas " & tmp & "/f2.txt<CR>")
    check readFile(tmp / "f2.txt") == "helloworld\n"
    check a.ed.doc.path.endsWith("f2.txt")
    a.feed("x:e<CR>")
    check "unsaved changes" in a.ed.lastMessage
    a.feed(":e!<CR>")
    check a.ed.doc[0] == "helloworld"
    writeFile(tmp / ".env", "SECRET=1\n")
    a.feed(":e " & tmp & "/.env<CR>")
    check a.ed.tabs.len == 2
    let recent = readFile(tmp / "state" / "void" / "recent.json")
    check "f1.txt" in recent and ".env" notin recent
    when defined(posix):
      check (getFilePermissions(tmp / "state" / "void" / "recent.json") *
             {fpGroupRead, fpOthersRead}).card == 0
    a.feed(":tabc<CR>")
    check a.ed.tabs.len == 1
    a.feed(":tabc<CR>")
    check "last tab" in a.ed.lastMessage
  test ":tabnew opens a blank tab; :tabnew FILE always a new tab":
    let a = newTestApp()
    let p = tmp / "t1.txt"
    writeFile(p, "one\n")
    a.openArgs(@[p])
    a.feed(":tabnew<CR>")
    check a.ed.tabs.len == 2 and a.ed.doc.path == ""
    a.feed(":tabnew " & p & "<CR>")
    check a.ed.tabs.len == 3 and a.ed.doc.path.endsWith("t1.txt")
  test "a file changed on disk: autoread when clean, a prompt when modified":
    let a = newTestApp()
    let p = tmp / "ext.txt"
    writeFile(p, "a\nb\n")
    a.openArgs(@[p])
    sleep(20)
    writeFile(p, "a\nB\nc\n")
    check a.files.checkExternal()
    check a.ed.doc[1] == "B" and a.ed.doc.len == 3
    a.feed("u")
    check a.ed.doc[1] == "b"                      # the reload is one undo step
    sleep(20)
    writeFile(p, "other\n")
    check a.files.checkExternal()
    check a.files.filePrompt != nil
    a.files.filePromptKey("k")
    check a.ed.doc[1] == "b"
    a.feed(":w<CR>")
    check readFile(p) == "a\nb\n"
  test ":wq with another modified tab refuses; :q! quits":
    let a = newTestApp()
    a.openArgs(@[tmp / "q1.txt", tmp / "q2.txt"])
    a.feed("ix<Esc>gtiy<Esc>:wq<CR>")
    check a.ed.running and "Other tabs" in a.ed.lastMessage
    a.feed(":q!<CR>")
    check not a.ed.running

suite "HUD, splash and [colors]":
  test "the HUD shows mode, file type, clock and time on this tab":
    let a = newTestApp(cols = 70, rows = 8)
    var now = 1_000_000.0 * 60 + 5             # 5 s past a minute
    a.clock = proc (): float = now
    let p = tmp / "hud.py"
    writeFile(p, "x = 1\n")
    a.openArgs(@[p])
    var s = a.screen
    check s[1].contains("╭") and s[1].endsWith("╮") and s[3].contains("╰")
    check s[2].contains("NORMAL") and s[2].contains(".py") and s[2].contains("0s")
    let clock = now.fromUnixFloat.local.format("HH:mm")
    check s[2].contains(clock)
    now += 75
    a.send("i")
    s = a.screen
    check s[2].contains("INSERT") and s[2].contains("1m")
    a.ed.close()

  test "the HUD wakes the loop only when its text changes":
    check secondsUntilChange(60.0 * 100 + 10, 60.0 * 100 + 10) == 1.01  # first minute: each second
    check abs(secondsUntilChange(60.0 * 100 + 30, 60.0 * 90) - 30.01) < 1e-6  # then each minute
    check elapsedText(59) == "59s" and elapsedText(61) == "1m" and elapsedText(3725) == "1h2m"

  test "an open pager stops the HUD timer (no busy loop)":
    let a = newTestApp(cols = 70, rows = 8)
    a.openArgs(@[])
    discard a.screen
    check a.hudDue > 0
    a.feed(":messages<CR>")
    discard a.screen
    check a.hudDue == 0
    a.ed.close()

  test "show_hud = false draws none":
    let a = newTestApp("show_hud = false\n", cols = 70, rows = 8)
    a.openArgs(@[])
    check not a.screen.join("\n").contains("╭")
    a.ed.close()

  test "the splash: recent files, q quits, other keys go to the editor":
    let a = newTestApp(cols = 80, rows = 30)
    let r1 = tmp / "recent-one.txt"
    writeFile(r1, "one\n")
    discard a.files.openFile(r1)              # recorded as recent
    a.ed.close()
    let b = newTestApp(cols = 80, rows = 30)
    b.openArgs(@[], splash = true)
    check b.splash
    var s = b.screen.join("\n")
    check "A terminal text editor" in s and "Recent Files" in s and "[1] recent-one.txt" in s
    b.send("1")
    check not b.splash and b.ed.tabs.len == 1 and b.ed.doc.text == "one"
    b.ed.close()
    let c = newTestApp(cols = 80, rows = 30)
    c.openArgs(@[], splash = true)
    c.send("ihi\e")                          # i closes it and starts typing
    check not c.splash and c.ed.doc.text == "hi"
    c.ed.close()
    let d = newTestApp(cols = 80, rows = 30)
    d.openArgs(@[], splash = true)
    d.send("q")
    check not d.ed.running
    d.ed.close()
    let e = newTestApp(cols = 80, rows = 30)
    e.openArgs(@[], splash = true)
    e.send("\x06")
    check not e.splash and e.finder.visible and e.finder.focused
    e.ed.close()

  test "[colors] overrides theme colours; mistakes are reported":
    let a = newTestApp("""
[colors]
keyword = "#ff8800 bold italic"
status = "#000000 on #abcdef"
comment = "on #112233"
search = "default on #445566 reverse"
nonsense = "#123456"
string = "red"
number = 5
""")
    let th = a.theme
    check th.styles[rKeyword].fg == hex"#ff8800" and th.styles[rKeyword].attrs == {aBold, aItalic}
    check th.styles[rStatus].fg == hex"#000000" and th.styles[rStatus].bg == hex"#abcdef"
    check th.styles[rComment].bg == hex"#112233" and aItalic in th.styles[rComment].attrs
    check th.styles[rSearch].fg.isDefault and th.styles[rSearch].attrs == {aReverse}
    check th.styles[rString] == builtinTheme("void")[0].styles[rString]
    let errs = a.ed.messages.mapIt(it[1]).join("\n")
    check "[colors] unknown colour 'nonsense'" in errs
    check "[colors] 'string' should look like" in errs
    check "[colors] 'number' should be a string" in errs
    a.ed.close()

suite "themes (Ctrl-T, :theme, the system theme)":
  test "Ctrl-T cycles every theme in order and says which":
    let a = newTestApp()
    check a.theme.name == "void"              # no config, no system theme
    var seen: seq[string]
    for i in 0 ..< ThemeOrder.len:
      a.send("\x14")
      seen.add a.theme.name
      check a.ed.lastMessage == "Theme: " & a.theme.label
    check seen[0] == "void-light" and seen[^1] == "void"     # wrapped round
    check seen.len == 13 and "moonsilk" in seen and "widow" in seen and "parchment" in seen
    a.ed.close()

  test "gwen-swarm palettes paint the page; void keeps the terminal's colours":
    let a = newTestApp()
    a.ed.handleKey("i")
    for k in "x": a.ed.handleKey($k)
    a.ed.handleKey("\x1b")
    var (g, _, _) = a.frame()
    check g.cells.allIt(it.bg.isDefault or it.bg != hex"#0e0c16")
    check a.setTheme("moonsilk")
    (g, _, _) = a.frame()
    check g.cells.allIt(not it.bg.isDefault and not it.fg.isDefault)
    check g.at(g.w - 1, 5).bg == hex"#0e0c16"       # an empty text row: the page colour
    check a.theme.styles[rKeyword].fg == hex"#c9b6f0"
    for name in ThemeOrder:                  # every theme readable on its page
      let th = builtinTheme(name)[0]
      if not th.bg.isDefault:
        check contrast(th.fg, th.bg) >= 4.5
        check contrast(th.styles[rComment].fg, th.bg) >= 3.0
    a.ed.close()

  test ":theme NAME, :theme next/prev, :theme lists, unknown names are errors":
    let a = newTestApp()
    a.openArgs(@[])                          # a blank tab: ex commands need one
    a.feed(":theme widow<CR>")
    check a.theme.name == "widow" and a.ed.lastMessage == "Theme: Widow"
    a.feed(":theme prev<CR>")
    check a.theme.name == "spiderman"
    a.feed(":theme next<CR>")
    check a.theme.name == "widow"
    a.feed(":theme<CR>")
    check "Theme: Widow (widow)" in a.ed.lastMessage and "moonsilk" in a.ed.lastMessage
    a.feed(":theme nope<CR>")
    check a.theme.name == "widow" and "Unknown theme 'nope'" in a.ed.lastMessage
    a.feed(":colorscheme parchment<CR>")
    check a.theme.name == "parchment"
    a.ed.close()

  test "[colors] still apply after a switch":
    let a = newTestApp("[colors]\nkeyword = \"#ff8800\"\n")
    check a.theme.styles[rKeyword].fg == hex"#ff8800"
    a.send("\x14")
    check a.theme.name == "void-light" and a.theme.styles[rKeyword].fg == hex"#ff8800"
    a.ed.close()

  test "the system theme link picks the start-up theme; config wins":
    let dir = tmp / "state" / "theme"
    createDir(dir)
    createDir(tmp / "themes" / "stardrift")
    removeFile(dir / "current")
    createSymlink(tmp / "themes" / "stardrift", dir / "current")
    check systemTheme() == "stardrift"
    var a = newTestApp()
    check a.theme.name == "stardrift"
    a.ed.close()
    a = newTestApp("theme = \"void-light\"\n")
    check a.theme.name == "void-light"
    a.ed.close()
    removeFile(dir / "current")
    createSymlink(tmp / "themes" / "not-a-theme", dir / "current")
    check systemTheme() == ""                # unknown name (or dangling): ignored
    a = newTestApp()
    check a.theme.name == "void" and a.ed.messages.len == 0
    a.ed.close()
    removeFile(dir / "current")
    check systemTheme() == ""

  test "Ctrl-/ arrives as 0x1f from legacy and kitty-protocol terminals":
    var p: Parser
    for bytes in ["\x1f", "\e[47;5u"]:
      p.feed(bytes.toOpenArray(0, bytes.high))
      let evs = p.events(flush = true)
      check evs.len == 1 and evs[0].toKeys == @["\x1f"]

suite "frames":
  test "tab bar, gutter, text, status":
    let a = newTestApp("show_hud = false\n", cols = 60, rows = 6)
    let p = tmp / "frame.py"
    writeFile(p, "def f():\n    return 1\n")
    a.openArgs(@[p])
    let s = a.screen
    check s[0].strip == "frame.py"
    check s[1] == "1 def f():"
    check s[2].startsWith("2 ") and "return 1" in s[2]
    check "-- NORMAL --" in s[5] and "Ln 1, Col 1" in s[5]
  test "messages show until the next key; the prompt line":
    let a = newTestApp(cols = 60, rows = 6)
    a.openArgs(@[])
    a.feed(":nonsense<CR>")
    check "Not an editor command" in a.screen[5]
    a.feed(":")
    check a.screen[4] == ":"

  test "user keybinds apply; bad ones are reported":
    let a = newTestApp("""
[keys.normal]
"H" = "motion:line_first_non_blank"
"Q" = "command:no_such_thing"
"<bad>" = "command:write"
""")
    a.openArgs(@[])
    a.feed("i  x<Esc>$H")
    check a.ed.cursor.col == 2
    let msgs = a.ed.messages.mapIt(it[1]).join("\n")
    check "unknown command 'no_such_thing'" in msgs and "unknown key name" in msgs

suite "agent review in the editor":
  proc connected(a: App): AgentHost =
    let h = newAgentHost(a.ed, root = tmp)
    a.panel.attachHost(h)
    let init = parseJson(h.outbox[0])
    h.receive($(%*{"jsonrpc": "2.0", "id": init["id"],
                   "result": {"name": "arwen", "model": {"name": "m", "local": true}}}))
    h.flush()
    h

  proc propose(h: AgentHost, text: string, id = 50) =
    h.flush()
    var doc = 0
    for line in h.outbox:
      let m = parseJson(line)
      if m{"method"}.getStr == "void/didOpen": doc = m["params"]["doc"]["id"].getInt
    h.receive($(%*{"jsonrpc": "2.0", "id": id, "method": "buffer/propose",
                   "params": {"doc": doc, "text": text}}))

  proc answer(h: AgentHost, id = 50): JsonNode =
    h.flush()
    for line in h.outbox:
      let m = parseJson(line)
      if m{"id"}.getInt(-1) == id and m.hasKey("result"): return m["result"]
    nil

  test "review mode: the screen locks; Y r S and the A button decide; then it unlocks":
    let a = newTestApp(cols = 100, rows = 10)
    let p = tmp / "rev.txt"
    writeFile(p, "one\ntwo\nthree\nfour\n")
    a.openArgs(@[p])
    let h = a.connected()
    h.propose("ONE\ntwo\nTHREE\nfour\nfive")      # three hunks: 1, 3, and an added line
    a.updateReview()
    check a.reviewLock
    var s = a.screen
    check "Arwen's change 1 of 3" in s[0] and "A Accept all" in s[0] and "Q Quit" in s[0]
    a.cols = 44                                # a narrow terminal: short labels, all six buttons
    let bar = a.screen[0]
    check "A all" in bar and "Q quit" in bar and "Arwen's change" notin bar
    check a.reviewButtons.len == 6
    a.cols = 100
    check "- one" in s[1] and "+ ONE" in s[2]
    check "- three" in s[4] and "+ THREE" in s[5]
    check "+ five" in s[7]
    a.send("xdd:ihello")                       # locked: nothing reaches the editor
    check a.ed.doc.text == "one\ntwo\nthree\nfour" and a.ed.mode == emNormal
    check a.ed.lastMessage == ReviewHelp
    a.send(click(60, 3))                       # a click in the text does nothing either
    check a.ed.cursor.row == 0
    a.send("Y")
    check a.ed.doc[0] == "ONE" and a.ed.cursor.row == 2   # on to the next change
    a.send("S")                                # skip: the line added after the last row
    check a.ed.cursor.row == 3
    a.send("S")                                # wraps round
    check a.ed.cursor.row == 2
    a.send("r")
    check a.ed.doc[2] == "three"
    check a.reviewLock and h.pendingCount == 1
    var ax = -1
    for (x0, x1, key) in a.reviewButtons:
      if key == "A": ax = x0 + 1
    check ax > 0
    a.send(click(ax, 0))                       # the "A Accept all" button
    check h.pendingCount == 0 and not a.reviewLock
    check a.ed.doc.len == 5 and a.ed.doc[4] == "five"
    let res = h.answer()
    check res["accepted"].getInt == 2 and res["rejected"].getInt == 1
    check res["note"].getStr == AfterRejectNote          # a rejection: she must ask why
    check readFile(p) == "ONE\ntwo\nthree\nfour\nfive\n"
    a.send("x")                                # unlocked: keys edit again
    check a.ed.doc[a.ed.cursor.row] != "three" or a.ed.doc.text != "ONE\ntwo\nthree\nfour\nfive"
    a.ed.close()

  test "Q closes the review rejecting everything left; all accepted sends no note":
    let a = newTestApp(cols = 100, rows = 10)
    let p = tmp / "rev2.txt"
    writeFile(p, "a\nb\nc\n")
    a.openArgs(@[p])
    let h = a.connected()
    h.propose("A\nb\nC", id = 61)
    a.updateReview()
    a.send("Y")                                 # one accepted, then quit
    a.send("Q")
    check not a.reviewLock and h.pendingCount == 0
    let r1 = h.answer(61)
    check r1["accepted"].getInt == 1 and r1["rejected"].getInt == 1 and r1.hasKey("note")
    check "Arwen will ask what you want instead" in a.ed.lastMessage
    h.propose("A\nB\nc", id = 62)
    a.updateReview()
    a.send("A")
    let r2 = h.answer(62)
    check r2["accepted"].getInt == 1 and not r2.hasKey("note")
    h.propose("x\ny\nz", id = 63)
    a.updateReview()
    a.send("R")
    check h.answer(63)["rejected"].getInt > 0 and not a.reviewLock
    a.ed.close()

  test "the lock waits until the user stops typing, and takes the focus from panes":
    let a = newTestApp(cols = 100, rows = 10)
    let p = tmp / "rev3.txt"
    writeFile(p, "one\n")
    a.openArgs(@[p])
    let h = a.connected()
    a.send("A")                                 # insert mode at the end of the line
    h.propose("ONE", id = 70)
    a.updateReview()
    check not a.reviewLock                      # never cut off mid-typing
    a.send("!!")
    check a.ed.doc[0] == "one!!"
    a.send("\e")
    h.flush()                                   # the app loop does this every turn
    a.updateReview()
    check a.reviewLock                          # Esc: now the review takes the screen
    a.ed.close()

  test "letters typed into her panel when the lock engages don't decide hunks":
    let a = newTestApp(cols = 100, rows = 10)
    var now = 100.0
    a.clock = proc (): float = now
    let p = tmp / "rev4.txt"
    writeFile(p, "one\ntwo\n")
    a.openArgs(@[p])
    let h = a.connected()
    a.panel.focused = true                      # the user is typing to her
    a.lastPaneKey = now - 0.1                   # ... right now
    h.propose("ONE\ntwo", id = 80)
    a.updateReview()
    check a.reviewLock and not a.panel.focused
    a.send("R")                                 # "Really, ..." cut off: not reject-all
    now += 0.3
    a.send("e")
    check h.pendingCount == 1 and a.ed.lastMessage == ReviewHelp
    now += ReviewGraceSecs + 0.1                # a pause: now keys are review keys
    a.send("Y")
    check h.pendingCount == 0 and a.ed.doc[0] == "ONE"
    a.panel.focused = true                      # her panel focused but idle: no grace
    a.lastPaneKey = now - 5
    h.propose("one\nTWO", id = 83)
    a.updateReview()
    check a.reviewLock
    a.send("A")
    check h.pendingCount == 0 and a.ed.doc[1] == "TWO"
    a.ed.close()

  test "a proposal closed unseen gets the close note, not 'why did you reject'":
    let a = newTestApp(cols = 100, rows = 10)
    let p = tmp / "rev5.txt"
    let q = tmp / "rev5b.txt"
    writeFile(p, "one\n")
    writeFile(q, "other\n")
    a.openArgs(@[p, q])
    let h = a.connected()
    h.propose("OTHER", id = 81)                 # lands on rev5b.txt (the last opened)
    h.flush()
    check h.pendingCount == 1
    a.ed.goToTab(1)
    discard a.files.closeTab(force = true)      # closed unseen (as :tabc! does)
    check a.ed.tabs.len == 1
    let res = h.answer(81)
    check res != nil and res.hasKey("closed")
    check res["note"].getStr == AfterCloseNote
    a.ed.close()

  test "scrolling during review doesn't change which hunk Y/r decide":
    let a = newTestApp(cols = 100, rows = 10)
    let p = tmp / "rev6.txt"
    var lines: seq[string]
    for i in 0 ..< 60: lines.add "line" & $i
    writeFile(p, lines.join("\n") & "\n")
    a.openArgs(@[p])
    let h = a.connected()
    var changed = lines
    changed[0] = "FIRST"
    changed[20] = "SECOND"
    h.propose(changed.join("\n"), id = 82)
    a.updateReview()
    check a.reviewLock and a.ed.cursor.row == 0
    a.send("S")                                 # on to the hunk at row 20
    check a.ed.cursor.row == 20
    for _ in 0 ..< 8: a.send(wheelDown(10, 5))  # read past it: the cursor leaves it
    check a.ed.cursor.row > 20
    a.send("r")                                 # rejects row 20, not the unseen row 0
    check a.ed.doc[20] == "line20" and h.pendingCount == 1
    a.send("Y")
    check a.ed.doc[0] == "FIRST" and h.pendingCount == 0
    a.ed.close()

  test "no agent: the review commands say so":
    let a = newTestApp()
    a.openArgs(@[])
    a.feed(":accept<CR>")
    check "No changes from Arwen" in a.ed.lastMessage
    check not a.reviewLock
  test "panel commands without a running agent":
    let a = newTestApp("[agent]\ncommand = \"/nonexistent/arwen-x\"\n")
    a.openArgs(@[])
    a.feed(":arwen<CR>")
    check "Can't start" in a.ed.lastMessage
    check a.panel.visible and not a.panel.running
    a.feed(":arwen voice<CR>")
    check "isn't connected" in a.ed.lastMessage
    a.feed(":arwen hide<CR>")
    check not a.panel.visible

  test "no model: the title says so and the editor says it once":
    let a = newTestApp()
    a.openArgs(@[])
    let h = newAgentHost(a.ed)
    h.initialized = true
    h.modelName = ""
    a.panel.attachHost(h)
    check "no model" in a.panel.title()
    check a.panel.tick()
    check "no model" in a.ed.lastMessage
    check not a.panel.tick()                  # warned once, not every tick
    h.modelName = "qwen"
    h.modelLocal = true
    check "no model" notin a.panel.title()
    check "qwen" in a.panel.title()

## The front end without a terminal: config, files and tabs, whole frames
## (drawn into a grid and read back as text), the review keys and user keybinds.

import std/[json, options, os, sequtils, strutils, tables, unicode]
import unittest2
import voidcore/[agent, editor]
import voidui/[app, config, files, panel, term, theme]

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

suite "frames":
  test "tab bar, gutter, text, status":
    let a = newTestApp(cols = 60, rows = 6)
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

  test "hunks are drawn inline; ga gr ]h gA work; :hunks lists them":
    let a = newTestApp(cols = 60, rows = 10)
    let p = tmp / "rev.txt"
    writeFile(p, "one\ntwo\nthree\nfour\n")
    a.openArgs(@[p])
    let h = a.connected()
    h.propose("ONE\ntwo\nTHREE\nfour\nfive")      # three hunks: 1, 3, and an added line
    let s = a.screen
    check "- one" in s[1] and "+ ONE" in s[2]
    check "- three" in s[4] and "+ THREE" in s[5]
    check "+ five" in s[7]
    check "proposes 3 changes" in a.ed.lastMessage
    a.ed.cursor.pos = (0, 0)
    a.feed("ga")
    check a.ed.doc[0] == "ONE"
    a.feed("]h")
    check a.ed.cursor.row == 2
    a.feed("gr")
    check a.ed.doc[2] == "three"
    a.feed(":hunks<CR>")
    check a.ed.pager.isSome
    a.feed("<Esc>gA")
    check a.ed.doc.len == 5 and a.ed.doc[4] == "five"
    check h.pendingCount == 0
    check readFile(p) == "ONE\ntwo\nthree\nfour\nfive\n"   # saved: nothing of the user's unsaved
  test "no agent: the review keys say so":
    let a = newTestApp()
    a.openArgs(@[])
    a.feed("ga")
    check "No changes from Arwen" in a.ed.lastMessage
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

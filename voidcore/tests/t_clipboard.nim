## The system clipboard (`voidui/clipboard.nim`) with fake tools on PATH, as
## `tests/test_clipboard.py` does for the Python build: copy/paste for both
## selections, the `clipboard` modes, text on stdin (never argv), timeouts,
## a tool that leaves a daemon behind, and OSC 52 only when asked.

import std/[base64, monotimes, os, strutils, times]
import unittest2
import voidcore/editor
import voidui/clipboard

let tmp = getTempDir() / "voidclip-test-" & $getCurrentProcessId()
removeDir(tmp)
let bin = tmp / "bin"
createDir(bin)
putEnv("CLIPDIR", tmp)
putEnv("PATH", bin & ":/usr/bin:/bin")
delEnv("WAYLAND_DISPLAY")
putEnv("DISPLAY", ":99")

proc fakeXclip(body = "") =
  ## xclip that keeps each selection in $CLIPDIR/<selection> and logs its argv.
  writeFile(bin / "xclip", """#!/bin/sh
echo "$@" >> "$CLIPDIR/log"
""" & body & """
sel=$2
case "$3" in
  -in) cat > "$CLIPDIR/$sel" ;;
  -out) cat "$CLIPDIR/$sel" 2>/dev/null ;;
esac
""")
  setFilePermissions(bin / "xclip", {fpUserRead, fpUserWrite, fpUserExec})
  discard tryRemoveFile(tmp / "log")
  clipboard.reset()

proc noTools() =
  discard tryRemoveFile(bin / "xclip")
  clipboard.reset()

proc editorWith(mode = "off", osc = false): Editor =
  var s = editor.defaultSettings()
  s.clipboard = mode
  s.osc52 = osc
  result = newEditor(s)
  result.registers.clipboard = systemClipboard()
  result.addTab(newTab(@["one", "two"]))

proc log(): string =
  try: readFile(tmp / "log") except IOError: ""

suite "clipboard":
  test "\"+yy copies linewise text, \"+p pastes what the tool holds":
    fakeXclip()
    let ed = editorWith()
    ed.feed("\"+yy")
    check readFile(tmp / "clipboard") == "one\n"
    check ed.lastMessage == ""
    writeFile(tmp / "clipboard", "from outside")
    ed.feed("j\"+p")
    check ed.doc.text == "one\ntfrom outsidewo"

  test "\"* is the primary selection":
    fakeXclip()
    let ed = editorWith()
    ed.feed("\"*yy")
    check readFile(tmp / "primary") == "one\n"
    check ed.lastMessage == ""

  test "off: plain yanks never run a tool; nothing is looked up at start":
    fakeXclip()
    let ed = editorWith("off")
    ed.feed("yyjddp")
    check log() == ""

  test "yank mode copies plain yanks, not deletes":
    fakeXclip()
    discard tryRemoveFile(tmp / "clipboard")
    let ed = editorWith("yank")
    ed.feed("jdd")
    check not fileExists(tmp / "clipboard")
    ed.feed("yy")
    check readFile(tmp / "clipboard") == "one\n"

  test "the text goes on stdin, never on the command line":
    fakeXclip()
    let ed = editorWith()
    ed.feed("cwsecretword<Esc>\"+yy")
    check readFile(tmp / "clipboard") == "secretword\n"
    check "secretword" notin log()
    check "-selection clipboard -in" in log()

  test "a tool that hangs times out":
    fakeXclip("sleep 10\n")
    let ed = editorWith()
    let t0 = getMonoTime()
    ed.feed("\"+yy")
    let took = (getMonoTime() - t0).inMilliseconds
    check took >= TimeoutMs - 100 and took < TimeoutMs + 1500
    check "timed out" in ed.lastMessage

  test "a paste from a tool that never answers times out too (killed, not waited on)":
    fakeXclip("sleep 10\n")
    let ed = editorWith()
    let t0 = getMonoTime()
    ed.feed("\"+p")
    let took = (getMonoTime() - t0).inMilliseconds
    check took < TimeoutMs + 1500
    check "timed out" in ed.lastMessage

  test "a tool that leaves a daemon serving the selection doesn't block":
    fakeXclip("(sleep 5) &\n")
    let ed = editorWith()
    let t0 = getMonoTime()
    ed.feed("\"+yy")
    check (getMonoTime() - t0).inMilliseconds < 500
    check readFile(tmp / "clipboard") == "one\n"
    check ed.lastMessage == ""

  test "a failing tool is reported":
    fakeXclip("exit 3\n")
    let ed = editorWith()
    ed.feed("\"+yy")
    check "xclip failed" in ed.lastMessage

  test "no tool: an error, unless OSC 52 is on":
    noTools()
    var sent: seq[string]
    clipboard.osc52Writer = proc (d: string) = sent.add d
    let ed = editorWith()
    ed.feed("\"+yy")
    check "no clipboard tool found" in ed.lastMessage
    check sent.len == 0
    let ed2 = editorWith(osc = true)
    ed2.feed("\"+yy")
    check sent == @["\e]52;c;" & encode("one\n") & "\a"]
    ed2.feed("\"+p")                       # never read through the terminal
    check "no clipboard tool found" in ed2.lastMessage
    clipboard.osc52Writer = nil

  test "OSC 52 refuses more than terminals take, and needs a terminal":
    noTools()
    clipboard.osc52Writer = nil
    expect ClipboardError: copy("x", useOsc52 = true)
    clipboard.osc52Writer = proc (d: string) = discard
    expect ClipboardError: copy(repeat('x', Osc52Max), useOsc52 = true)
    clipboard.osc52Writer = nil

removeDir(tmp)

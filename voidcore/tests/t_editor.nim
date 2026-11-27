## The editor layer: keymap, ex ranges, registers, the headless key reader
## and the Editor. tests/test_voidcore_editor.py (repo root) runs random key
## sessions against the Python editor and the whole conformance suite; these
## are readable cases plus what only the Nim API has (hooks, close).

import std/[options, tables]
import unittest2
import voidcore/[editor, headless, excmd]

proc run(before, keys: string): string = runKeys(before, keys).text

suite "keymap":
  test "parse Vim notation":
    check parseKeys("ab<Esc>") == @["a", "b", "\x1b"]
    check parseKeys("<CR><BS><Del>") == @["\n", "\x7f", "KEY_DC"]
    check parseKeys("<C-v><C-r>") == @["\x16", "\x12"]
    check parseKeys("<Up><Home><F5>") == @["KEY_UP", "KEY_HOME", "KEY_F(5)"]
    check parseKeys("<lt>x<>") == @["<", "x", "<", ">"]
    check parseKeys("中<Space>") == @["中", " "]
    expect KeyNameError: discard parseKeys("<Bogus>")

  test "trie lookup, bind, unbind":
    let m = newKeymap([("gg", "motion:goto_first_line"), ("x", "command:delete_char")])
    check m.lookup(["g"]) == ("", true)
    check m.lookup(["g", "g"]) == ("motion:goto_first_line", false)
    check m.lookup(["q"]) == ("", false)
    m.bind("gx", "command:x")
    check m.lookup(["g"]) == ("", true)
    check m.unbind("gg")
    check not m.unbind("zz")
    check m.lookup(["g", "g"]) == ("", false)

  test "default maps":
    let maps = defaultKeymaps()
    check maps.normal.lookup(["d"])[0] == "operator:delete"
    check maps.visual.lookup(["x"])[0] == "operator:delete"
    check maps.textobject.lookup(["i", "("])[0] == "textobject:inner_paren"
    check maps.insert.lookup(["KEY_BACKSPACE"])[0] == "command:insert_backspace"

suite "ex ranges":
  let d = newDocument(@["a", "b", "c", "d", "e"])
  test "addresses":
    check parseRange("%d", d, 2) == ExRange(first: 0, last: 4, rest: "d", ranged: true)
    check parseRange(".,$y", d, 2) == ExRange(first: 2, last: 4, rest: "y", ranged: true)
    check parseRange(".+1;+1d", d, 0) == ExRange(first: 1, last: 2, rest: "d", ranged: true)
    check parseRange("4,2d", d, 0) == ExRange(first: 1, last: 3, rest: "d", ranged: true)
    check parseRange("99", d, 0) == ExRange(first: 98, last: 4, rest: "", ranged: true)
    check parseRange("w", d, 3) == ExRange(first: 3, last: 3, rest: "w", ranged: false)
  test "errors":
    expect ExError: discard parseRange("9d", d, 0)
    expect ExError: discard parseRange("'<d", d, 0)
    check parseRange("'<,'>d", d, 0, {"<": 1, ">": 3}.toTable).last == 3

suite "registers":
  test "yank, delete, append, numbered shift":
    let r = newRegisters()
    r.store(@["one"], rkLine, "delete")
    r.store(@["two"], rkLine, "delete")
    check r.regs["1"].lines == @["two"]
    check r.regs["2"].lines == @["one"]
    r.target = "a"
    r.store(@["x"], rkChar, "yank")
    r.target = "A"
    r.store(@["y"], rkChar, "yank")
    check r.regs["a"] == (@["xy"], rkChar)
    r.target = "_"
    r.store(@["gone"], rkChar, "delete")
    check r.regs["a"] == (@["xy"], rkChar)

  test "a clipboard hook gets + and its failures become messages":
    var copied: seq[string]
    proc copy(text, sel: string, osc52: bool) =
      if text == "fail": raise newException(IOError, "no tool")
      copied.add sel & ":" & text
    proc paste(sel: string): string = "from outside\n"
    let clip = Clipboard(copy: copy, paste: paste)
    let r = newRegisters(clip)
    r.target = "+"
    r.store(@["hi"], rkChar, "yank")
    check copied == @["+:hi"]
    r.target = "+"
    check r.get() == (@["from outside"], rkLine)
    r.store(@["fail"], rkChar, "yank")
    check r.error == "Clipboard: no tool"

suite "headless key reader":
  test "paste, focus, plain escape":
    let paste = @["\x1b", "[", "2", "0", "0", "~", "a", "\r", "\n", "b",
                  "\x1b", "[", "2", "0", "1", "~", "x"]
    check readKeys(paste) == @[pasteKey("a\nb"), "x"]
    check readKeys(@["\x1b", "[", "I", "\x1b", "[", "O"]) == @[FocusIn, FocusOut]
    check readKeys(@["\x1b", "[", "2", "x"]) == @["\x1b", "[", "2", "x"]
    check readKeys(@["\x1b", "KEY_DC"]) == @["\x1b", "KEY_DC"]
    # the keys run out inside a paste: it is lost (as in Python)
    check readKeys(@["a", "\x1b", "[", "2", "0", "0", "~", "b"]) == @["a"]

  test "cursor markers":
    check splitCursor("ab\nc|d") == (@["ab", "cd"], 1, 1)
    check joinCursor(["中文"], 0, 1) == "中|文"
    expect ValueError: discard splitCursor("none")

suite "editor":
  test "operators, counts, dot":
    check run("foo b|ar baz", "dw") == "foo b|baz"
    check run("foo |bar baz", "dw") == "foo |baz"
    check run("|a b c d e", "d2w.") == "|e"
    check run("|abc", "3x") == "|"
    check run("a|bc", "~~") == "aB|C"
    check run("|straße", "4l~") == "straß|e"     # "ß".swapcase() is "SS": kept

  test "insert, auto-pair, auto-indent":
    check run("|", "iif x:<CR>y<Esc>") == "if x:\n    |y"
    check run("|", "i(a<Esc>") == "(|a)"
    check run("|x", "i\"<Esc>") == "|\"x"            # no pair before a word
    check run("| x", "i\"<Esc>") == "|\"\" x"
    check run("a|b", "i<CR><Esc>") == "a\n|b"

  test "visual and registers":
    check run("|one two", "vey$p") == "one twoon|e"
    check run("|a\nb\nc", "Vjd") == "|c"
    check run("|ab\ncd", "<C-v>jd") == "|b\nd"
    check run("|x y", "\"ayiww\"ap") == "x y|x"

  test "search and substitute":
    check run("|foo bar foo", "/foo<CR>") == "foo bar |foo"
    check run("|a a\na", ":%s/a/b/g<CR>") == "b b\n|b"
    check run("|a a", "/a/c/gc<CR>yn") == "|c a"
    check run("|aXb", ":s§X§-§<CR>") == "|a-b"

  test "undo, redo, modified":
    let r = runKeys("|abc", "xxu")
    check r.text == "|bc"
    check r.modified
    check runKeys("|abc", "xu").modified == false

  test "unknown ex commands go to the hook, else an error":
    let ed = newHeadless(@["abc"])
    ed.feed(":w<CR>")
    check ed.lastMessage == "Not an editor command: w"
    var seen: seq[string]
    ed.exHook = proc (e: Editor, cmd: string): bool =
      seen.add cmd
      cmd == "w"
    ed.feed(":w<CR>:e<CR>")
    check seen == @["w", "e"]
    check ed.lastMessage == "Not an editor command: e"
    ed.close()

  test "quit and the pager":
    let ed = newHeadless(@["abc"])
    ed.feed("x:q<CR>")
    check ed.running
    ed.feed(":reg<CR>")
    check ed.pager.isSome
    ed.feed("j")                     # any key closes the pager
    check ed.pager.isNone
    check ed.cursor.pos == (0, 0)
    ed.feed(":q!<CR>x")
    check not ed.running
    check ed.doc.text == "bc"        # keys after quitting are ignored
    ed.close()

  test "message history is capped":
    let ed = newHeadless(@["abc"])
    for _ in 0 ..< MaxHistory + 50: ed.feed(":nope<CR>")
    check ed.messages.len == MaxHistory
    ed.close()

  test "close detaches the view":
    let ed = newHeadless(@["abc"])
    let d = ed.doc
    let c = ed.cursor
    ed.feed("$")
    ed.close()
    d.insert((0, 0), "xx")
    check c.pos == (0, 2)            # no longer follows the document

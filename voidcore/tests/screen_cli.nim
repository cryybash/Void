## Replay terminal output (stdin) through the VT emulator and print the
## screen as text: `screen_cli COLS ROWS < bytes`. Used by the pty tests.
import std/[os, strutils]
import voidui/vt

let cols = parseInt(paramStr(1))
let rows = parseInt(paramStr(2))
let v = newVt(cols, rows, scrollback = 0)
v.feed(stdin.readAll())
for y in 0 ..< rows: echo v.text(y)
let (cx, cy) = v.cursor
echo "@cursor ", cx, " ", cy, " visible=", v.cursorVisible

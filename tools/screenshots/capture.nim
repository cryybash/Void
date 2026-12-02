## Screenshot scenes for the README: drives the real Nim front end (the same
## `App` the `void` binary runs) with no terminal, and writes each frame as
## JSON cells (text, colours, attributes, cursor) for render.py to draw.
## Nothing goes to a terminal or the GPU; config and state live in a temp dir,
## so your recent files and journal are never touched.
##
##   tools/screenshots/make.sh   (builds this, runs it, renders the PNGs)

import std/[json, monotimes, os, posix, strutils, times, unicode]
import voidui/[app, config, term, termpane]

let root = currentSourcePath().parentDir
let sample = root / "aurora"
let tmp = getTempDir() / "void-screenshots-" & $getCurrentProcessId()
createDir(tmp)
putEnv("XDG_STATE_HOME", tmp / "state")     # recent files, journal: thrown away
putEnv("XDG_CONFIG_HOME", tmp / "config")
putEnv("SHELL", "/bin/sh")
putEnv("PS1", "aurora $ ")
putEnv("ENV", "")

const Cols = 160
const Rows = 40

proc hexOf(c: Color): JsonNode =
  if c.isDefault: newJNull()
  else: %("#" & toHex(int(uint32(c) and 0xFFFFFF), 6).toLowerAscii)

proc dump(a: App, name, outDir: string) =
  let (g, cursor, shape) = a.frame()
  var rows = newJArray()
  for y in 0 ..< g.h:
    var row = newJArray()
    for x in 0 ..< g.w:
      let c = g.at(x, y)
      let text = if c.ch > 0: $Rune(c.ch) elif c.ch < 0: g.clusters[-c.ch - 1] else: ""
      var attrs = newJArray()
      for at in c.attrs: attrs.add %($at)
      row.add %*[text, hexOf(c.fg), hexOf(c.bg), attrs]
    rows.add row
  let j = %*{"name": name, "w": g.w, "h": g.h, "cursor": [cursor[0], cursor[1]],
             "shape": shape, "theme": a.theme.name, "rows": rows}
  writeFile(outDir / name & ".json", $j)
  echo "captured ", name, " (", a.theme.name, ")"

proc send(a: App, bytes: string) =
  var p: Parser
  p.feed(bytes.toOpenArray(0, bytes.high))
  for e in p.events(flush = true): a.handleEvent(e)

proc pump(a: App, want: string, timeoutMs = 4000) =
  ## Let the shell pane run until `want` is on the screen.
  let deadline = getMonoTime() + initDuration(milliseconds = timeoutMs)
  while getMonoTime() < deadline:
    a.term.flushOut()
    for fd in a.term.fds:
      var pfd = TPollfd(fd: fd, events: POLLIN)
      if posix.poll(pfd.addr, 1, 20) > 0: discard a.term.readable(fd)
    discard a.term.tick()
    let (g, _, _) = a.frame()
    var s = ""
    for c in g.cells:
      if c.ch > 0: s.add $Rune(c.ch)
    if want in s: return
  quit "timed out waiting for " & want

proc scene(theme: string, files: seq[string]): App =
  var errors: seq[string]
  let s = loadSettings(tmp / "none.toml", errors)
  result = newApp(s, errors, Cols, Rows)
  discard result.setTheme(theme)
  result.openArgs(files)

proc main() =
  let outDir = if paramCount() >= 1: paramStr(1) else: tmp / "out"
  createDir(outDir)
  setCurrentDir(sample)                       # tab and status paths read "src/..."
  let all = @["src/aurora.nim", "src/server.rs", "web/dashboard.ts", "worker/worker.go",
              "db/schema.sql", "scripts/report.py"]

  # 1. The start screen
  block:
    let a = scene("moonsilk", @[])
    a.splash = true
    a.splashRecent = @["~/projects/aurora/src/aurora.nim", "~/projects/aurora/src/server.rs",
                       "~/projects/aurora/web/dashboard.ts", "~/projects/aurora/worker/worker.go",
                       "~/projects/aurora/db/schema.sql", "~/.config/void/config.toml"]
    a.dump("01-splash", outDir)

  # 2. Nim, six tabs, the file finder open (widow)
  block:
    let a = scene("widow", all)
    a.send("21G")
    a.send("\x06")                             # Ctrl-F: the finder
    a.send("jj")                               # pick a file in it
    a.send("\x1b")                             # Esc: keys back to the text, finder stays
    a.dump("02-nim-finder", outDir)

  # 3. Rust with a search (moonsilk)
  block:
    let a = scene("moonsilk", @["src/server.rs", "src/aurora.nim", "web/dashboard.ts"])
    a.send("/Status\r")
    a.send("n")
    a.dump("03-rust-search", outDir)

  # 4. TypeScript with the shell pane (stardrift)
  block:
    let a = scene("stardrift", @["web/dashboard.ts", "src/server.rs", "worker/worker.go"])
    a.send("26G")
    a.send("\x1f")                             # Ctrl-/: the shell
    a.pump("aurora $")
    a.send("ls -R src web db\r")
    a.pump("schema.sql")
    a.dump("04-typescript-terminal", outDir)
    a.term.stop()

  # 5. Go with a visual block selected (nullroute)
  block:
    let a = scene("nullroute", @["worker/worker.go", "db/schema.sql", "scripts/report.py"])
    a.send("36G")
    a.send("V")
    a.send("jjjjjjjjjjjj")
    a.dump("05-go-visual", outDir)

  # 6. SQL in the light theme (parchment)
  block:
    let a = scene("parchment", @["db/schema.sql", "scripts/report.py", "src/aurora.nim"])
    a.send("20G")
    a.dump("06-sql-light", outDir)

  # 7. The same Python file in four themes (render.py tiles them)
  for theme in ["void", "graphite", "phosphor", "spiderman"]:
    let a = scene(theme, @["scripts/report.py", "src/aurora.nim"])
    a.send("27G")
    a.dump("theme-" & theme, outDir)

main()
removeDir(tmp)

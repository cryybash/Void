## Terminal-layer demo for the pty test: raw mode + alt screen, shows the
## last parsed events, redraws on SIGWINCH, quits on `q`. Blocks in poll()
## when idle (no timers), with a 25 ms ESC timeout only while a sequence is
## incomplete.

import std/[posix, unicode]
import term

const SIGWINCH = 28.cint   # Linux; std/posix does not export it

var winch {.volatile.}: bool

proc onWinch(sig: cint) {.noconv.} = winch = true

proc draw(r: var Renderer, g: var Grid, log: seq[string]) =
  g.clear()
  g.put(0, 0, "Void terminal spike — q quits", rgb(255, 255, 255), rgb(40, 40, 120), {aBold})
  g.put(0, 1, "wide: 漢字 🎉  combining: é  undercurl:", rgb(200, 200, 200))
  g.put(40, 1, "oops", rgb(255, 200, 200), attrs = {aUndercurl}, ul = rgb(255, 0, 0))
  for i, line in log:
    if 3 + i >= g.h - 1: break
    g.put(0, 3 + i, line)
  g.put(0, g.h - 1, "EVENTS " & $log.len & " SIZE " & $g.w & "x" & $g.h, rgb(0, 0, 0), rgb(180, 180, 180))
  let bytes = r.render(g)
  discard write(1, bytes.cstring, bytes.len)

proc main() =
  var raw = enterRaw(0)
  discard write(1, EnterSeq.cstring, EnterSeq.len)
  var sa: Sigaction
  sa.sa_handler = onWinch
  discard sigaction(SIGWINCH, sa, nil)
  var (w, h) = termSize()
  var r = newRenderer(w, h)
  var g = newGrid(w, h)
  var p: Parser
  var log: seq[string]
  draw(r, g, log)
  var buf: array[4096, char]
  var running = true
  while running:
    var fds = [TPollfd(fd: 0, events: POLLIN)]
    let timeout = if p.pending: 25.cint else: -1.cint
    let n = poll(fds[0].addr, 1, timeout)
    if winch:
      winch = false
      (w, h) = termSize()
      g = newGrid(w, h)
      r.invalidate()
      log.add "<Resize " & $w & "x" & $h & ">"
    var evs: seq[Event]
    if n > 0:
      let got = read(0, buf[0].addr, buf.len)
      if got <= 0: break
      p.feed(buf.toOpenArray(0, got - 1))
      evs = p.events()
    elif n == 0:
      evs = p.events(flush = true)            # ESC timeout
    for e in evs:
      if e.kind == evKey and e.key == kChar and e.ch == Rune('q') and e.mods == {}:
        running = false
      log.add $e
    if log.len > 50: log = log[^50 .. ^1]
    draw(r, g, log)
  discard write(1, LeaveSeq.cstring, LeaveSeq.len)
  raw.leaveRaw(0)

main()

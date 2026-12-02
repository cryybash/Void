## The floating HUD (top right of the text) and the splash screen shown when
## Void starts without a file. Ports of `void/ui/aesthetics.py` and
## `void/ui/splash.py` (the splash's letter-rain animation is not ported: the
## logo is drawn at once).
##
## HUD: mode · file type · clock · time on this tab, in a rounded box. It
## asks for a redraw only when that text changes (`secondsUntilChange`), so
## an idle Void still sleeps.

import std/[math, os, strutils, times, unicode]
import ../voidcore/editor
import ./term, ./theme, ./draw, ./state

const
  Logo* = [
    "██╗   ██╗ ██████╗ ██╗██████╗ ",
    "██║   ██║██╔═══██╗██║██╔══██╗",
    "██║   ██║██║   ██║██║██║  ██║",
    "╚██╗ ██╔╝██║   ██║██║██║  ██║",
    " ╚████╔╝ ╚██████╔╝██║██████╔╝",
    "  ╚═══╝   ╚═════╝ ╚═╝╚═════╝ "]
  Hints = [
    "i  Insert Mode       /  Search",
    "o  Open Line Below   n  Next Match",
    ":w Save             :q  Quit",
    "Ctrl+/  Terminal    Ctrl+F  File Finder",
    "Ctrl+T  Theme       Ctrl+A  Arwen",
    "Y/r  Accept/Reject Arwen's changes"]

# -- HUD ---------------------------------------------------------------------------

proc modeLabel*(m: EditorMode): string =
  case m
  of emNormal: " NORMAL "
  of emInsert: " INSERT "
  of emVisual: " VISUAL "
  of emVisualLine: " V-LINE "
  of emVisualBlock: " V-BLOCK "
  of emCommand: " COMMAND "
  of emSearch: " SEARCH "

proc fileType*(path: string): string =
  let ext = path.splitFile.ext
  if path.len == 0 or ext.len == 0: "txt" else: ext[1 .. ^1]

proc elapsedText*(seconds: int): string =
  if seconds < 60: $seconds & "s"
  elif seconds < 3600: $(seconds div 60) & "m"
  else: $(seconds div 3600) & "h" & $((seconds mod 3600) div 60) & "m"

proc secondsUntilChange*(now, start: float): float =
  ## How long until the clock or the elapsed time next changes.
  let untilClock = 60 - floorMod(now, 60.0)
  let elapsed = now - start
  let step = if elapsed < 60: 1.0 else: 60.0
  min(untilClock, step - floorMod(elapsed, step)) + 0.01

proc hudText*(mode: EditorMode, path: string, now, start: float): string =
  let clock = now.fromUnixFloat.local.format("HH:mm")
  modeLabel(mode) & " │ ." & fileType(path) & " │ " & clock & " │ " &
    elapsedText(int(now - start)) & " "

proc drawHud*(g: var Grid, rightX, y: int, mode: EditorMode, path: string,
              now, start: float, th: Theme) =
  ## The box, its right edge at `rightX` - 1. Skipped if it doesn't fit.
  let label = modeLabel(mode)
  let rest = " │ ." & fileType(path) & " │ " & now.fromUnixFloat.local.format("HH:mm") &
             " │ " & elapsedText(int(now - start)) & " "
  let inner = label.len + rest.runeLen
  let w = inner + 2
  let x = rightX - w - 1
  if x < 0 or y + 2 >= g.h: return
  let border = th.styles[rPanelBorder].fg
  g.put(x, y, "╭" & "─".repeat(w - 2) & "╮", border)
  g.fill(x + 1, y + 1, w - 2)
  g.put(x, y + 1, "│", border)
  let ms = th.styles[if mode == emInsert: rSearchCur
                     elif mode in {emVisual, emVisualLine, emVisualBlock}: rVisual
                     elif mode in {emCommand, emSearch}: rSearch
                     else: rStatusMode]
  let cx = g.put(x + 1, y + 1, label, ms.fg, ms.bg, ms.attrs + {aBold})
  g.put(cx, y + 1, rest, th.styles[rDim].fg)
  g.put(x + w - 1, y + 1, "│", border)
  g.put(x, y + 2, "╰" & "─".repeat(w - 2) & "╯", border)

# -- splash ------------------------------------------------------------------------

proc recentForSplash*(maxShown: int): seq[string] =
  for f in readRecent():
    if result.len >= maxShown: break
    if fileExists(f): result.add f

proc center(g: var Grid, y: int, text: string, fg = DefaultColor, attrs: set[Attr] = {}) =
  let x = max(0, g.w div 2 - text.runeLen div 2)
  g.put(x, y, text, fg, attrs = attrs)

proc drawSplash*(g: var Grid, th: Theme, recent: seq[string]) =
  let logoW = Logo[0].runeLen
  var y = max(0, g.h div 3 - Logo.len div 2)
  let lx = max(0, g.w div 2 - logoW div 2)
  for line in Logo:
    g.put(lx, y, line, th.styles[rFuncName].fg, attrs = {aBold})
    inc y
  y += 2
  g.center(y, "A terminal text editor", th.styles[rDim].fg)
  y += 2
  g.center(y, "Keybinds", attrs = {aBold})
  inc y
  for h in Hints:
    g.center(y, h, th.styles[rDim].fg)
    inc y
  inc y
  if recent.len > 0:
    g.center(y, "Recent Files", attrs = {aBold})
    inc y
    for i, f in recent:
      g.center(y, "  [" & $(i + 1) & "] " & f.extractFilename & "  " & f.parentDir,
               th.styles[rFuncName].fg)
      inc y
    inc y
  g.center(y, "Ctrl+F browse files  |  Enter new file  |  : command  |  q quit",
           th.styles[rDim].fg)

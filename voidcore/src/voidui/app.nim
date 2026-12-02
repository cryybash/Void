## The Nim front end: terminal set-up, layout, the event loop and key routing
## around `voidcore`'s Editor (the port of `void/app.py`).
##
## Event loop: poll() on the terminal, a self-pipe for SIGWINCH and the agent
## panel's child (her terminal and the protocol socket). Draws only when
## something changed, handles every key that is already waiting before it
## draws again, and otherwise sleeps: no timer runs unless it has to (the
## Esc timeout while a sequence is half read, the file check, the agent).

import std/[json, options, os, posix, strutils, tables, times, unicode]
import ../voidcore/[agent, editor, search, textwidth]
import ./term, ./config, ./files, ./theme, ./draw, ./panel, ./pty, ./clipboard, ./termpane,
       ./finder, ./hud

const
  EscTimeoutMs = 25
  Version* = "0.4.0-dev"

type
  App* = ref object
    ed*: Editor
    files*: Files
    panel*: AgentPanel
    term*: TermPane            ## Ctrl-/
    finder*: Finder            ## Ctrl-F
    settings*: Settings
    theme*: Theme
    renderer: Renderer
    parser: Parser
    cols*, rows*: int
    dirty*: bool
    msgMark: int              ## messages before the last key; newer ones show
    lastCheck: float
    raw: RawMode
    area*: EditorArea         ## where the text was drawn last (mouse clicks)
    splash*: bool             ## the start screen (Void started without a file)
    splashRecent*: seq[string]
    hudTab: Tab               ## the HUD's timer restarts on another tab
    hudStart*: float
    hudDue*: float            ## when the HUD's text changes next
    clock*: proc (): float    ## epochTime (tests set it)
    reviewLock*: bool         ## Arwen's changes have the screen (review mode)
    reviewGrace*: float       ## until then, keys are still the pane typing that was cut off
    lastPaneKey*: float       ## when a key last went to her panel or the shell
    reviewButtons*: seq[(int, int, string)]   ## clickable [x0, x1) on row 0 -> review key
    outBuf: string

var wakeFds: array[2, cint] = [-1.cint, -1]

proc onWinch(sig: cint) {.noconv.} =
  if wakeFds[1] >= 0:
    var b = 'w'
    discard posix.write(wakeFds[1], b.addr, 1)

# -- set-up ---------------------------------------------------------------------------

proc editorSettings(s: Settings): EditorSettings =
  result = editor.defaultSettings()
  result.autoIndent = s.autoIndent
  result.autoPair = s.autoPair
  result.incsearch = s.incsearch
  result.indentWidth = s.indentWidth
  result.ignorecase = s.ignorecase
  result.smartcase = s.smartcase
  result.maxUndo = s.maxUndo
  result.clipboard = s.clipboard
  result.osc52 = s.osc52


proc focusOnly(app: App, which: string) =
  ## One pane has the keys at a time: "panel", "term", "finder" or "" (the editor).
  app.panel.focused = which == "panel" and app.panel.running
  app.term.focused = which == "term" and app.term.running
  app.finder.focused = which == "finder" and app.finder.visible

proc termShow(app: App): string =
  app.term.visible = true
  if not app.term.running and not app.term.start(max(app.cols - 2, 10), app.term.height):
    app.term.visible = false
    return app.term.note
  app.focusOnly("term")
  ""

proc termAction(app: App, action: string): string =
  ## editor/term from Arwen: the shell pane, without the user's Ctrl-/.
  case action
  of "show":
    result = app.termShow()
  of "hide":
    let had = app.term.focused
    app.term.visible = false
    if had: app.focusOnly("")
  of "toggle":
    if app.term.visible: result = app.termAction("hide")
    else: result = app.termShow()
  of "stop":
    let had = app.term.focused
    app.term.stop()
    app.term.visible = false
    if had: app.focusOnly("")
  else:
    result = "action must be show, hide, toggle or stop"

proc setTheme*(app: App, name: string): bool =
  ## Switch to built-in theme `name` (then the user's [colors] on top).
  let (th, known) = builtinTheme(name)
  if not known: return false
  app.theme = th
  for role, value in app.settings.colors:
    discard app.theme.override(role, value)
  app.dirty = true
  true

proc cycleTheme*(app: App, direction = 1) =
  ## Ctrl-T: the next theme in `ThemeOrder`, like gwen-swarm's.
  discard app.setTheme(nextTheme(app.theme.name, direction))
  app.ed.notify("Theme: " & app.theme.label)

proc themeCommand(app: App, cmd: string): (bool, string) =
  ## :theme (show the current one and the list) | :theme NAME | :theme next/prev
  let parts = cmd.strip.split(maxsplit = 1)
  if parts.len == 0 or parts[0] notin ["theme", "colorscheme", "colo"]: return (false, "")
  let arg = if parts.len > 1: parts[1].strip else: ""
  case arg
  of "":
    app.ed.notify("Theme: " & app.theme.label & " (" & app.theme.name & ")  ·  " &
                  ThemeOrder.join(" "))
  of "next": app.cycleTheme(1)
  of "prev", "previous": app.cycleTheme(-1)
  else:
    if not app.setTheme(arg):
      return (true, "Unknown theme '" & arg & "' (known: " & ThemeOrder.join(", ") & ")")
    app.ed.notify("Theme: " & app.theme.label)
  (true, "")

proc newApp*(settings: Settings, errors: seq[string], cols = 80, rows = 24): App =
  let ed = newEditor(editorSettings(settings))
  let app = App(ed: ed, settings: settings, cols: cols, rows: rows, dirty: true,
                renderer: newRenderer(cols, rows, detectColorDepth()),
                clock: proc (): float = epochTime())
  let wanted = if settings.theme.len > 0: settings.theme else: systemTheme()
  var (th, known) = builtinTheme(wanted)
  app.theme = th
  if not known:
    ed.error("config.toml: unknown theme '" & settings.theme & "' (using void)")
  for role, value in settings.colors:
    let err = app.theme.override(role, value)
    if err.len > 0: ed.error("config.toml: " & err)
  var binds: seq[(string, seq[(string, string)])]
  for mode, table in settings.keys:
    var list: seq[(string, string)]
    for lhs, rhs in table: list.add (lhs, rhs)
    binds.add (mode, list)
  for e in errors: ed.error(e)
  for e in ed.applyUserKeys(binds): ed.error(e)
  ed.registers.clipboard = systemClipboard()   # tools looked up at first "+/"* use
  app.files = newFiles(ed, settings)
  app.panel = newAgentPanel(ed, app.files, settings)
  app.term = newTermPane(settings.terminalHeight)
  app.finder = newFinder(settings.fileFinderWidth)
  app.panel.paneHook = proc (): JsonNode =
    ## the panes she can see and drive (void/state "panes")
    %*{"panel": {"visible": app.panel.visible, "focused": app.panel.focused},
       "terminal": {"visible": app.term.visible, "running": app.term.running,
                    "focused": app.term.focused}}
  app.panel.termHook = proc (action: string): string = app.termAction(action)
  app.panel.onShow = proc () = app.splash = false
  let a = app
  let fileHook = ed.exHook
  ed.exHook = proc (e: Editor, cmd: string): bool =
    if a.panel.exCommand(cmd, a.cols, a.rows): return true
    let (themeDone, themeErr) = a.themeCommand(cmd)
    if themeDone:
      if themeErr.len > 0: e.error(themeErr)
      return true
    let (done, err) = a.term.exCommand(cmd, a.cols)
    if done:
      if err.len > 0: e.error(err)
      if a.term.focused: a.focusOnly("term")
      return true
    fileHook(e, cmd)
  app.files.beforeQuit = proc () =
    a.panel.stop()
    a.term.stop()
  app

# -- layout and drawing ---------------------------------------------------------------

proc panelRect(app: App): Rect =
  let p = app.panel
  if not p.visible: return Rect()
  if p.cfg.panel == "bottom":
    let h = clamp(p.cfg.panelSize, 5, max(app.rows - 6, 5))
    Rect(x: 0, y: app.rows - 1 - h, w: app.cols, h: h)
  else:
    let w = clamp(p.cfg.panelSize, 20, max(app.cols - 30, 20))
    Rect(x: app.cols - w, y: 1, w: w, h: app.rows - 2)

proc currentMessage(app: App): Option[(MessageKind, string)] =
  if app.ed.messages.len > app.msgMark: some(app.ed.messages[^1]) else: none((MessageKind, string))

type Layout = object
  editorW, textH: int
  panel, finder, term: Rect

proc layout(app: App): Layout =
  ## Arwen's panel on the right (or at the bottom), the finder in a column
  ## right of the text, the terminal under the text; the status row last.
  let pr = app.panelRect
  result.panel = pr
  var editorW = if app.panel.visible and app.panel.cfg.panel != "bottom": app.cols - pr.w - 1
                else: app.cols
  var textBottom = if app.panel.visible and app.panel.cfg.panel == "bottom": pr.y
                   else: app.rows - 1
  if app.finder.visible:
    let fw = clamp(app.finder.width, 12, max(editorW - 21, 12))
    if editorW - fw - 1 >= 10:
      editorW -= fw + 1
      result.finder = Rect(x: editorW + 1, y: 1, w: fw, h: textBottom - 1)
  if app.term.visible:
    let th = min(app.term.height + 1, textBottom - 4)
    if th >= 2:
      result.term = Rect(x: 0, y: textBottom - th, w: editorW, h: th)
      textBottom -= th
  result.editorW = editorW
  result.textH = textBottom - 1

proc drawReviewBar(app: App, g: var Grid, width: int) =
  ## Row 0 while reviewing: a button per review key (always, they come
  ## first in the space), then where we are if there is room for it.
  let th = app.theme
  let bar = th.styles[rHunkCur]
  let btn = th.styles[rStatusMode]
  g.fill(0, 0, width, bar.fg, bar.bg, bar.attrs)
  const Full = [("A", "Accept all"), ("Y", "Accept"), ("r", "Reject"),
                ("R", "Reject all"), ("S", "Skip"), ("Q", "Quit")]
  const Short = [("A", "all"), ("Y", "ok"), ("r", "no"), ("R", "none"), ("S", "skip"),
                 ("Q", "quit")]
  proc widthOf(bs: openArray[(string, string)]): int =
    for (key, label) in bs: result += key.len + 1 + label.len + 1
  let buttons = if widthOf(Full) <= width: @Full else: @Short
  let buttonsW = widthOf(buttons)
  let (k, n, name) = app.panel.reviewPosition()
  let head = " Arwen's change " & $k & " of " & $n & " · " & name & "  "
  var x = 0
  if head.runeLen + buttonsW <= width:
    x = g.put(0, 0, head, bar.fg, bar.bg, bar.attrs + {aBold}, maxX = width)
  app.reviewButtons.setLen 0
  for (key, label) in buttons:
    let text = key & " " & label
    if x + text.len > width: break
    let x0 = x
    x = g.put(x, 0, text, btn.fg, btn.bg, btn.attrs + {aBold}, maxX = width)
    app.reviewButtons.add (x0, x, key)
    x += 1

proc frame*(app: App): (Grid, (int, int), string) =
  ## Draw everything into a fresh grid: (grid, cursor, cursor shape).
  var g = newGrid(app.cols, app.rows)
  let ed = app.ed
  if app.splash:
    drawSplash(g, app.theme, app.splashRecent)
    g.paintPage(app.theme)
    return (g, (-1, -1), CursorBlock)
  let lay = app.layout
  let pr = lay.panel
  let editorW = lay.editorW
  let textH = lay.textH
  var cursor = (-1, -1)
  app.hudDue = 0                    # set again below only if the HUD is drawn
  if ed.tabs.len > 0:
    drawTabBar(g, ed, app.theme, editorW)
    var area = EditorArea(text: Rect(x: 0, y: 1, w: editorW, h: max(textH, 1)),
                          status: app.rows - 1)
    var extra = ""
    if app.panel.host != nil:
      let n = app.panel.host.pendingCount
      if n > 0: extra = "Arwen: " & $n & " to review"
    let decor = app.panel.decor(ed.doc)
    cursor = drawEditor(g, ed, area, app.theme, app.settings, app.currentMessage,
                        app.cols, extra, decor)
    app.area = area
    if app.reviewLock:
      app.drawReviewBar(g, editorW)
      cursor = (-1, -1)
    if app.settings.showHud and ed.pager.isNone:
      let now = app.clock()
      if app.hudTab != ed.activeTab:
        app.hudTab = ed.activeTab
        app.hudStart = now
      drawHud(g, editorW, 1, ed.mode, ed.doc.path, now, app.hudStart, app.theme)
      app.hudDue = now + secondsUntilChange(now, app.hudStart)
    if app.files.filePrompt != nil: cursor = (-1, -1)
  if lay.finder.w > 0:
    app.finder.draw(g, lay.finder, app.theme)
    if app.finder.focused: cursor = (-1, -1)
  if lay.term.w > 0:
    let tc = app.term.draw(g, lay.term, app.theme)
    if app.term.focused: cursor = tc
  if app.panel.visible:
    if app.panel.cfg.panel != "bottom":
      for y in 1 ..< app.rows - 1:
        g.put(pr.x - 1, y, "│", app.theme.styles[rPanelBorder].fg)
    let pc = app.panel.draw(g, pr, app.theme)
    if app.panel.focused: cursor = pc
  let shape = if app.panel.focused or app.term.focused: CursorBlock
              elif ed.mode == emInsert: CursorBar else: CursorBlock
  g.paintPage(app.theme)
  (g, cursor, shape)

proc draw(app: App) =
  let (g, cursor, shape) = app.frame()
  app.outBuf.add app.renderer.render(g, cursor, shape)
  app.dirty = false

proc flushOut(app: App) =
  if app.outBuf.len > 0:
    discard writeSome(1, app.outBuf)
    if app.outBuf.len > 0:             # terminal is slow: wait for it
      var pfd = TPollfd(fd: 1, events: POLLOUT)
      while app.outBuf.len > 0:
        discard posix.poll(pfd.addr, 1, 100)
        if not writeSome(1, app.outBuf): break

# -- mouse in the text ---------------------------------------------------------------

proc scrollText(app: App, n: int) =
  ## The wheel: move the view by `n` lines; the cursor moves only if it
  ## would leave the screen.
  let ed = app.ed
  if ed.tabs.len == 0 or ed.mode notin {emNormal, emInsert} or ed.pager.isSome: return
  let v = ed.view
  let d = ed.doc
  let h = max(v.viewport.nRows, 1)
  v.viewport.row = clamp(v.viewport.row + n, 0, max(d.bottom - h + 1, 0))
  let row = clamp(v.cursor.row, v.viewport.row, min(v.viewport.row + h - 1, d.bottom))
  if row != v.cursor.row:
    let line = d[row]
    let last = if ed.mode == emInsert: line.runeLen else: max(line.runeLen - 1, 0)
    v.cursor.setKeepHint(row, min(v.cursor.colHint, last))

proc clickText(app: App, x, y: int, lay: Layout) =
  ## A click in the text puts the cursor there (normal and insert mode).
  let ed = app.ed
  let a = app.area
  if ed.tabs.len == 0 or ed.mode notin {emNormal, emInsert} or ed.pager.isSome: return
  if x < a.text.x or x >= a.text.x + a.text.w or y < a.text.y or y >= a.text.y + a.text.h:
    return
  let idx = a.rowY.find(y)
  if idx < 0: return                       # a virtual line (Arwen's hunk) or past the end
  let d = ed.doc
  let row = ed.view.viewport.row + idx
  if row > d.bottom: return
  let target = x - a.text.x - a.gutter + ed.view.viewport.col
  if target < 0: return                    # the gutter
  let line = d[row]
  var col = 0
  var dx = 0
  for r in line.runes:
    let nx = advance(r, dx, app.settings.tabWidth)
    if nx > target: break
    dx = nx
    inc col
  let last = if ed.mode == emInsert: line.runeLen else: max(line.runeLen - 1, 0)
  ed.view.cursor.pos = (row, min(col, last))

# -- keys -----------------------------------------------------------------------------

proc editorKey(app: App, k: string) =
  let ed = app.ed
  if k == "KEY_FOCUS_IN":
    if app.files.checkExternal(): app.dirty = true
    return
  if k == "KEY_FOCUS_OUT": return
  app.msgMark = ed.messages.len       # a message stays up until the next key
  if ed.pager.isSome:
    ed.pager = none(seq[(MessageKind, string)])
    return
  if app.files.filePrompt != nil:
    app.files.filePromptKey(k)
    return
  if k == "KEY_F(9)" and app.panel.host != nil and app.panel.host.initialized:
    discard app.panel.host.voice("ptt")   # push-to-talk from the editor too
    return
  if ed.tabs.len == 0: return
  ed.handleKey(k)

proc splashKey(app: App, e: Event): bool =
  ## A key on the start screen. True: it was the splash's own key.
  if e.kind != evKey: return true
  let keys = e.toKeys
  if keys.len != 1: return false
  let k = keys[0]
  if k.len == 1 and k[0] in {'1'..'9'}:
    let i = ord(k[0]) - ord('1')
    if i < app.splashRecent.len:
      app.splash = false
      let blank = app.ed.activeTab
      if app.files.openFile(app.splashRecent[i]) != nil and blank != nil and
          blank.isUnnamed and not blank.doc.modified and app.ed.tabs.len > 1:
        app.ed.closeTab(app.ed.tabs.find(blank))
    return true
  case k
  of "q":
    app.splash = false
    app.ed.running = false
  of "\n", " ", "\x1b":
    app.splash = false
  of ThemeKey:
    app.cycleTheme()             # the start screen stays
  of finder.ToggleKey:
    app.splash = false
    app.finder.show()
    app.focusOnly("finder")
  else:
    app.splash = false
    return false             # any other key: straight to the editor (":" included)
  true

const ReviewGraceSecs* = 0.6  ## typing gap that ends a cut-off pane message

proc updateReview*(app: App) =
  ## Lock the screen when Arwen's changes wait (once the editor is idle, so
  ## typing is never cut off mid-insert); unlock when all are decided.
  let p = app.panel
  if app.reviewLock and not p.reviewing:
    app.reviewLock = false
    p.shown = (nil, -1)
    app.reviewButtons.setLen 0
    app.dirty = true
  elif not app.reviewLock and p.reviewing and app.ed.idle and not app.splash and
      app.files.filePrompt == nil and app.ed.tabs.len > 0:
    app.reviewLock = true
    if (app.panel.focused or app.term.focused) and
        app.clock() - app.lastPaneKey < ReviewGraceSecs:
      # The user is typing into her panel or the shell: the next letters are
      # that text, not review keys (R/A/Y would decide hunks unseen).
      app.reviewGrace = app.clock() + ReviewGraceSecs
    app.focusOnly("")
    p.shown = (nil, -1)             # start from the hunk at the cursor
    let (pr, i) = p.currentHunk
    p.showHunk(pr, i)
    app.ed.notify(ReviewHelp)
    app.dirty = true

proc reviewEvent(app: App, e: Event) =
  ## Review mode has the screen: only the review keys and buttons do anything;
  ## the wheel and PageUp/PageDown scroll so the changes can be read.
  let p = app.panel
  case e.kind
  of evMouse:
    case e.mouse
    of mWheelUp: app.scrollText(-3)
    of mWheelDown: app.scrollText(3)
    of mPress:
      if e.y == 0:
        for (x0, x1, key) in app.reviewButtons:
          if e.x >= x0 and e.x < x1:
            discard p.reviewKey(key)
            break
    else: discard
  of evKey:
    if e.key in {kPageUp, kPageDown} and e.mods == {}:
      let h = max(app.ed.view.viewport.nRows - 2, 1)
      app.scrollText(if e.key == kPageUp: -h else: h)
      return
    let keys = e.toKeys
    app.msgMark = app.ed.messages.len
    let now = app.clock()
    if now < app.reviewGrace:
      app.reviewGrace = now + ReviewGraceSecs
      app.ed.notify(ReviewHelp)
      return
    if keys.len != 1 or not p.reviewKey(keys[0]):
      app.ed.notify(ReviewHelp)
  else: discard

proc handleEventInner(app: App, e: Event)

proc handleEvent*(app: App, e: Event) =
  app.dirty = true
  app.updateReview()
  if app.reviewLock:
    app.reviewEvent(e)
  else:
    app.handleEventInner(e)
  app.updateReview()

proc handleEventInner(app: App, e: Event) =
  let p = app.panel
  if app.splash:
    if e.kind in {evFocusIn, evFocusOut}: return
    if app.splashKey(e): return
  let t = app.term
  let f = app.finder
  if e.kind == evMouse:
    let lay = app.layout
    proc inside(r: Rect): bool =
      r.w > 0 and e.x >= r.x and e.x < r.x + r.w and e.y >= r.y and e.y < r.y + r.h
    let inPanel = p.visible and inside(lay.panel)
    let inTerm = t.visible and inside(lay.term)
    let inFinder = f.visible and inside(lay.finder)
    case e.mouse
    of mWheelUp:
      if inPanel: p.scrollBy(3)
      elif inTerm: t.scrollBy(3)
      elif inFinder: discard f.key("KEY_UP")
      else: app.scrollText(-3)
    of mWheelDown:
      if inPanel: p.scrollBy(-3)
      elif inTerm: t.scrollBy(-3)
      elif inFinder: discard f.key("KEY_DOWN")
      else: app.scrollText(3)
    of mPress:
      if inPanel: app.focusOnly(if p.running: "panel" else: "")
      elif inTerm: app.focusOnly(if t.running: "term" else: "")
      elif inFinder: app.focusOnly("finder")
      else:
        app.focusOnly("")
        app.clickText(e.x, e.y, lay)
    else: discard
    return
  let keys = e.toKeys
  if t.focused and app.layout.term.w == 0:
    app.focusOnly("")               # pane got no room: never type into a hidden shell
  if keys == @[termpane.ToggleKey] and not p.focused:   # in her panel it is hers
    if not t.focused: app.focusOnly("")
    let err = t.toggle(app.layout.editorW)
    if err.len > 0: app.ed.error(err)
    if t.focused: app.focusOnly("term")
    return
  if t.focused:                    # before Ctrl-A: the shell needs it (line start)
    if e.kind == evKey and e.mods == {mShift} and e.key in {kPageUp, kPageDown}:
      t.scrollBy(if e.key == kPageUp: max(t.rect.h - 2, 1) else: -max(t.rect.h - 2, 1))
      return
    app.lastPaneKey = app.clock()
    t.keyEvent(e)
    return
  if keys == @[panel.ToggleKey]:
    if p.focused: p.focused = false
    else:
      p.showFocus(app.panelRect.w, max(app.panelRect.h - 1, 3))
      if p.focused: app.focusOnly("panel")
    return
  if p.focused:
    if e.kind == evKey and e.mods == {mShift} and e.key in {kPageUp, kPageDown}:
      p.scrollBy(if e.key == kPageUp: max(p.rect.h - 2, 1) else: -max(p.rect.h - 2, 1))
      return
    app.lastPaneKey = app.clock()
    p.keyEvent(e)
    return
  if keys == @[ThemeKey]:          # not in her panel or the shell: theirs there
    app.cycleTheme()
    return
  if keys == @[finder.ToggleKey]:
    if f.focused:
      f.visible = false
      app.focusOnly("")
    else:
      f.show()
      app.focusOnly("finder")
    return
  if f.focused:
    for k in keys:
      case f.key(k)
      of frBlur: app.focusOnly("")
      of frOpen:
        if app.files.openFile(f.opened) != nil:
          f.visible = false
          app.focusOnly("")
      of frNone: discard
    return
  for k in keys:
    if not app.ed.running: break
    app.editorKey(k)

# -- main loop ------------------------------------------------------------------------

proc resizeIfNeeded(app: App): bool =
  let (c, r) = termSize(1)
  if c == app.cols and r == app.rows: return false
  app.cols = c
  app.rows = r
  app.renderer.invalidate()
  true

proc run*(app: App) =
  let ed = app.ed
  var buf = newString(65536)
  while ed.running:
    if app.panel.running: app.panel.flushOut()
    if app.term.running: app.term.flushOut()
    if app.dirty:
      app.draw()
      app.flushOut()
    var fds = @[TPollfd(fd: 0, events: POLLIN), TPollfd(fd: wakeFds[0], events: POLLIN)]
    for fd in app.panel.fds:
      var ev = POLLIN
      if fd in app.panel.wantsWrite: ev = ev or POLLOUT
      fds.add TPollfd(fd: fd, events: ev)
    for fd in app.term.fds:
      var ev = POLLIN
      if fd in app.term.wantsWrite: ev = ev or POLLOUT
      fds.add TPollfd(fd: fd, events: ev)
    var timeout = -1
    if app.parser.pending: timeout = EscTimeoutMs
    let interval = app.settings.fileCheckInterval
    if interval > 0 and ed.tabs.len > 0:
      let left = int((app.lastCheck + interval.float - epochTime()) * 1000)
      timeout = if timeout < 0: max(left, 0) else: min(timeout, max(left, 0))
    if app.panel.running or app.term.running:
      timeout = if timeout < 0: 500 else: min(timeout, 500)
    if app.settings.showHud and app.hudDue > 0 and not app.splash:
      let left = max(int((app.hudDue - epochTime()) * 1000), 0)
      timeout = if timeout < 0: left else: min(timeout, left)
    let n = posix.poll(fds[0].addr, Tnfds(fds.len), timeout.cint)
    if n < 0 and errno != EINTR: break
    if interval > 0 and epochTime() - app.lastCheck >= interval.float:
      app.lastCheck = epochTime()
      if ed.tabs.len > 0 and app.files.checkExternal(): app.dirty = true
    if app.panel.tick(): app.dirty = true
    app.updateReview()
    if app.settings.showHud and app.hudDue > 0 and epochTime() >= app.hudDue:
      app.dirty = true                # the clock or the time on this tab changed
    if app.term.tick():
      app.dirty = true
      if app.term.note.len > 0: app.ed.notify(app.term.note)
    if n <= 0:
      if app.parser.pending:       # Esc timeout: a lone ESC is the Esc key
        for e in app.parser.events(flush = true): app.handleEvent(e)
      continue
    if (fds[1].revents and POLLIN) != 0:
      var b: array[64, char]
      discard posix.read(wakeFds[0], b[0].addr, b.len)
      if app.resizeIfNeeded(): app.dirty = true
    for i in 2 ..< fds.len:
      if (fds[i].revents and (POLLIN or POLLHUP or POLLERR)) != 0:
        if app.panel.readable(fds[i].fd):
          app.dirty = true
          app.updateReview()
        elif app.term.readable(fds[i].fd):
          app.dirty = true
          if not app.term.running and app.term.note.len > 0: app.ed.notify(app.term.note)
    if (fds[0].revents and POLLIN) != 0:
      let got = posix.read(0, buf[0].addr, buf.len)
      if got > 0:
        app.parser.feed(buf.toOpenArray(0, got - 1))
        for e in app.parser.events(): app.handleEvent(e)
      elif got == 0:
        break                       # the terminal went away
    elif (fds[0].revents and (POLLHUP or POLLERR)) != 0:
      break

proc start*(app: App) =
  ## Raw mode, the alternate screen, signals.
  discard pipe(wakeFds)
  for fd in wakeFds:
    setNonBlocking(fd)
    discard fcntl(fd, F_SETFD, FD_CLOEXEC)
  var sa: Sigaction
  sa.sa_handler = onWinch
  discard sigemptyset(sa.sa_mask)
  discard sigaction(SIGWINCH, sa, nil)
  signal(SIGPIPE, SIG_IGN)
  app.raw = enterRaw(0)
  let a = app
  clipboard.osc52Writer = proc (data: string) = a.outBuf.add data   # only if osc52 = true
  app.outBuf.add EnterSeq
  discard app.resizeIfNeeded()
  app.flushOut()

proc finish*(app: App) =
  clipboard.osc52Writer = nil
  app.panel.stop()
  app.term.stop()
  app.outBuf.add LeaveSeq
  app.flushOut()
  app.raw.leaveRaw(0)
  app.ed.close()

proc openArgs*(app: App, paths: seq[string], splash = false) =
  ## Open the files named on the command line. With no file and `splash`,
  ## show the start screen (the real program; tests skip it).
  for p in paths:
    discard app.files.openFile(p)
  if app.ed.tabs.len == 0:
    app.ed.addTab(app.files.newFileTab())
    if splash and paths.len == 0:
      app.splash = true
      app.splashRecent = recentForSplash(app.settings.maxRecentDisplay)
  if paths.len > 1: app.ed.goToTab(0)

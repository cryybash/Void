## The Nim front end: terminal set-up, layout, the event loop and key routing
## around `voidcore`'s Editor (the port of `void/app.py`).
##
## Event loop: poll() on the terminal, a self-pipe for SIGWINCH and the agent
## panel's child (her terminal and the protocol socket). Draws only when
## something changed, handles every key that is already waiting before it
## draws again, and otherwise sleeps: no timer runs unless it has to (the
## Esc timeout while a sequence is half read, the file check, the agent).

import std/[options, os, posix, strutils, tables, times]
import ../voidcore/[agent, editor, search]
import ./term, ./config, ./files, ./theme, ./draw, ./panel, ./pty

const
  EscTimeoutMs = 25
  Version* = "0.4.0-dev"

type
  App* = ref object
    ed*: Editor
    files*: Files
    panel*: AgentPanel
    settings*: Settings
    theme*: Theme
    renderer: Renderer
    parser: Parser
    cols*, rows*: int
    dirty*: bool
    msgMark: int              ## messages before the last key; newer ones show
    lastCheck: float
    raw: RawMode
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

const HunkKeys = [("ga", "ex:accept"), ("gr", "ex:reject"), ("gA", "ex:accept!"),
                  ("gR", "ex:reject!"), ("]h", "ex:hunknext"), ("[h", "ex:hunkprev")]

proc newApp*(settings: Settings, errors: seq[string], cols = 80, rows = 24): App =
  let ed = newEditor(editorSettings(settings))
  let app = App(ed: ed, settings: settings, cols: cols, rows: rows, dirty: true,
                renderer: newRenderer(cols, rows, detectColorDepth()))
  var (th, known) = builtinTheme(settings.theme)
  app.theme = th
  if not known:
    ed.error("config.toml: unknown theme '" & settings.theme & "' (using void)")
  for (k, a) in HunkKeys: ed.keymaps.normal.bind(k, a)
  var binds: seq[(string, seq[(string, string)])]
  for mode, table in settings.keys:
    var list: seq[(string, string)]
    for lhs, rhs in table: list.add (lhs, rhs)
    binds.add (mode, list)
  for e in errors: ed.error(e)
  for e in ed.applyUserKeys(binds): ed.error(e)
  app.files = newFiles(ed, settings)
  app.panel = newAgentPanel(ed, app.files, settings)
  let a = app
  let fileHook = ed.exHook
  ed.exHook = proc (e: Editor, cmd: string): bool =
    case cmd
    of "hunknext": return a.panel.hunkKey("next")
    of "hunkprev": return a.panel.hunkKey("prev")
    else: discard
    if a.panel.exCommand(cmd, a.cols, a.rows): return true
    fileHook(e, cmd)
  app.files.beforeQuit = proc () = a.panel.stop()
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

proc frame*(app: App): (Grid, (int, int), string) =
  ## Draw everything into a fresh grid: (grid, cursor, cursor shape).
  var g = newGrid(app.cols, app.rows)
  let ed = app.ed
  let pr = app.panelRect
  let editorW = if app.panel.visible and app.panel.cfg.panel != "bottom": app.cols - pr.w - 1
                else: app.cols
  let textH = (if app.panel.visible and app.panel.cfg.panel == "bottom": pr.y else: app.rows - 1) - 1
  var cursor = (-1, -1)
  if ed.tabs.len > 0:
    drawTabBar(g, ed, app.theme, editorW)
    var area = EditorArea(text: Rect(x: 0, y: 1, w: editorW, h: max(textH, 1)),
                          status: app.rows - 1)
    var extra = ""
    if app.panel.host != nil:
      let n = app.panel.host.pendingCount
      if n > 0: extra = "Arwen: " & $n & " to review (ga/gr)"
    let decor = app.panel.decor(ed.doc)
    cursor = drawEditor(g, ed, area, app.theme, app.settings, app.currentMessage,
                        app.cols, extra, decor)
    if app.files.filePrompt != nil: cursor = (-1, -1)
  if app.panel.visible:
    if app.panel.cfg.panel != "bottom":
      for y in 1 ..< app.rows - 1:
        g.put(pr.x - 1, y, "│", app.theme.styles[rPanelBorder].fg)
    let pc = app.panel.draw(g, pr, app.theme)
    if app.panel.focused: cursor = pc
  let shape = if app.panel.focused: CursorBlock
              elif ed.mode == emInsert: CursorBar else: CursorBlock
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

proc handleEvent*(app: App, e: Event) =
  let p = app.panel
  app.dirty = true
  if e.kind == evMouse:
    let pr = app.panelRect
    let inPanel = p.visible and e.x >= pr.x and e.x < pr.x + pr.w and e.y >= pr.y and
                  e.y < pr.y + pr.h
    case e.mouse
    of mWheelUp: (if inPanel: p.scrollBy(3))
    of mWheelDown: (if inPanel: p.scrollBy(-3))
    of mPress:
      if inPanel and p.running: p.focused = true
      elif not inPanel: p.focused = false
    else: discard
    return
  let keys = e.toKeys
  if keys == @[ToggleKey]:
    if p.focused: p.focused = false
    else: p.showFocus(app.panelRect.w, max(app.panelRect.h - 1, 3))
    return
  if p.focused:
    if e.kind == evKey and e.mods == {mShift} and e.key in {kPageUp, kPageDown}:
      p.scrollBy(if e.key == kPageUp: max(p.rect.h - 2, 1) else: -max(p.rect.h - 2, 1))
      return
    p.keyEvent(e)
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
    if app.dirty:
      app.draw()
      app.flushOut()
    var fds = @[TPollfd(fd: 0, events: POLLIN), TPollfd(fd: wakeFds[0], events: POLLIN)]
    for fd in app.panel.fds:
      var ev = POLLIN
      if fd in app.panel.wantsWrite: ev = ev or POLLOUT
      fds.add TPollfd(fd: fd, events: ev)
    var timeout = -1
    if app.parser.pending: timeout = EscTimeoutMs
    let interval = app.settings.fileCheckInterval
    if interval > 0 and ed.tabs.len > 0:
      let left = int((app.lastCheck + interval.float - epochTime()) * 1000)
      timeout = if timeout < 0: max(left, 0) else: min(timeout, max(left, 0))
    if app.panel.running:
      timeout = if timeout < 0: 500 else: min(timeout, 500)
    let n = posix.poll(fds[0].addr, Tnfds(fds.len), timeout.cint)
    if n < 0 and errno != EINTR: break
    if interval > 0 and epochTime() - app.lastCheck >= interval.float:
      app.lastCheck = epochTime()
      if ed.tabs.len > 0 and app.files.checkExternal(): app.dirty = true
    if app.panel.tick(): app.dirty = true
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
        if app.panel.readable(fds[i].fd): app.dirty = true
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
  app.outBuf.add EnterSeq
  discard app.resizeIfNeeded()
  app.flushOut()

proc finish*(app: App) =
  app.panel.stop()
  app.outBuf.add LeaveSeq
  app.flushOut()
  app.raw.leaveRaw(0)
  app.ed.close()

proc openArgs*(app: App, paths: seq[string]) =
  for p in paths:
    discard app.files.openFile(p)
  if app.ed.tabs.len == 0:
    app.ed.addTab(app.files.newFileTab())
  if paths.len > 1: app.ed.goToTab(0)

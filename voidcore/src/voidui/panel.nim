## The agent panel: Arwen's own REPL, live inside Void.
##
## There is one Arwen. Void runs her real terminal harness (the configured
## `[agent] command`, `arwen` by default) in a pseudo-terminal and draws its
## screen in a side or bottom panel, so everything she does standalone works
## here unchanged: chat, slash commands, modes, subagents, research, skills,
## memory, model switching, her voice and her ears (F9 push-to-talk and the
## "Gwen" wake word run in her own process; Void only forwards keys).
##
## On top of that, a private socketpair (fd 3 in her process,
## `VOID_AGENT_FD=3`) carries the Void Agent Protocol (`docs/agent-protocol.md`,
## host: `voidcore/agent.nim`): she sees the open buffers live, and her file
## edits arrive as hunks the user accepts or rejects in the editor.
##
## Keys: Ctrl-A shows the panel / moves the focus between the editor and her.
## F9 in the editor = push-to-talk. When she proposes changes the screen is
## locked in review mode until each is decided (the app routes keys and
## clicks to `reviewKey`): A accept all, Y accept this one, r reject this one,
## R reject all, S skip to the next, Q quit (rejects the rest). Ex: :arwen [text],
## :arwen model [name]|hide|show|restart|stop|ptt|voice|wake|mute,
## :accept[!], :reject[!], :hunks. She brings her own model; Void only shows
## which one she reports (or "no model") and never picks one for her.

import std/[json, options, os, posix, sequtils, strutils, tables]
import ../voidcore/[agent, editor, textwidth]
import ./term, ./vt, ./pty, ./config, ./files, ./theme, ./draw

type
  AgentPanel* = ref object
    cfg*: AgentConfig
    settings: Settings
    ed: Editor
    files: Files
    visible*, focused*: bool
    shown*: (Proposal, int)   ## the hunk the review last showed (Y/r act on it)
    child: Child
    running*: bool
    vt*: Vt
    host*: AgentHost
    sideIn, sideOut, ptyOut: string
    scroll*: int              ## lines scrolled back into her history
    rect*: Rect               ## where the panel was last drawn
    note*: string             ## why she isn't running (shown in the panel)
    exitShown: bool
    noModelWarned: bool       ## the "she has no model" status line was shown
    paneHook*: proc (): JsonNode {.closure.}         ## panes for void/state
    termHook*: proc (action: string): string {.closure.}  ## editor/term
    onShow*: proc () {.closure.}     ## a buffer was opened/shown: leave the splash
    lastHookError: string

const ToggleKey* = "\x01"    ## Ctrl-A

proc newAgentPanel*(ed: Editor, files: Files, settings: Settings): AgentPanel =
  AgentPanel(cfg: settings.agent, settings: settings, ed: ed, files: files,
             vt: newVt(80, 24), child: Child(master: -1, side: -1))

proc hostSettings(p: AgentPanel): AgentSettings =
  result = defaultAgentSettings()
  result.name = "arwen"
  result.allowRemote = p.cfg.allowRemote
  result.allowKeys = p.cfg.allowKeys
  result.allowEx = p.cfg.allowEx
  result.sensitivePaths = p.settings.sensitivePaths
  result.maxSyncBytes = p.cfg.maxSyncBytes
  result.review = p.cfg.review
  result.saveAccepted = p.cfg.saveAccepted

proc fds*(p: AgentPanel): seq[cint] =
  if p.running:
    if p.child.master >= 0: result.add p.child.master
    if p.child.side >= 0: result.add p.child.side

proc wantsWrite*(p: AgentPanel): seq[cint] =
  if p.running:
    if p.ptyOut.len > 0 and p.child.master >= 0: result.add p.child.master
    if p.sideOut.len > 0 and p.child.side >= 0: result.add p.child.side

proc reportHookError(p: AgentPanel, e: ref CatchableError) =
  if p.host != nil: p.host.logEvent("error", "void bridge: " & e.msg)
  if e.msg != p.lastHookError:          # once per distinct problem, on the status line
    p.lastHookError = e.msg
    p.ed.error("Arwen bridge: " & e.msg)

proc flushOut*(p: AgentPanel) =
  ## Hand the host's messages to her and write what is queued.
  if p.host != nil:
    try:
      p.host.flush()
    except CatchableError as e:          # never let a hook take the editor down
      p.reportHookError(e)
    for line in p.host.outbox:
      p.sideOut.add line
      p.sideOut.add '\n'
    p.host.outbox.setLen 0
  if not p.running: return
  if p.child.side >= 0 and p.sideOut.len > 0:
    if not writeSome(p.child.side, p.sideOut):
      discard posix.close(p.child.side)
      p.child.side = -1
      p.sideOut.setLen 0
  if p.child.master >= 0 and p.ptyOut.len > 0:
    discard writeSome(p.child.master, p.ptyOut)

proc attachHost*(p: AgentPanel, h: AgentHost) =
  ## Use `h` as the agent host, with the editor's file hooks.
  p.host = h
  let panel = p
  p.host.openHook = proc (path: string): Document =
    let t = panel.files.openFile(path)
    if t == nil: nil
    else:
      if panel.onShow != nil: panel.onShow()
      t.doc
  p.host.saveHook = proc (d: Document): bool =
    for t in panel.ed.tabs:
      if t.doc == d: return panel.files.saveTab(t)
    false
  p.host.openNewHook = proc (path: string): Document =
    ## open a file (or a blank buffer) in a new tab, for `editor/open`
    if path.len == 0:
      let t = panel.files.newFileTab()
      panel.ed.openTab(t)
      if panel.onShow != nil: panel.onShow()
      return t.doc
    let t = panel.files.openFileNew(path)
    if t == nil: nil
    else:
      if panel.onShow != nil: panel.onShow()
      t.doc
  p.host.saveAsHook = proc (d: Document, path: string, force: bool): bool =
    for t in panel.ed.tabs:
      if t.doc == d: return panel.files.saveAs(t, path)
    false
  p.host.closeHook = proc (index: int, force: bool): (bool, string) =
    panel.files.closeTabAt(index, force)
  p.host.termHook = proc (action: string): string =
    if panel.termHook == nil: "this editor has no terminal pane"
    else: panel.termHook(action)
  p.host.paneHook = proc (): JsonNode =
    if panel.paneHook == nil: newJObject() else: panel.paneHook()
  p.host.onProposal = proc (pr: Proposal) =
    # show it: switch to the buffer and put the cursor on the first hunk
    for i, t in panel.ed.tabs:
      if t.doc == pr.doc:
        if panel.ed.idle: panel.ed.goToTab(i)
        break
    if panel.ed.idle and panel.ed.doc == pr.doc and pr.hunks.len > 0:
      panel.ed.cursor.pos = (min(pr.hunks[0].oldRange[0], pr.doc.bottom), 0)

proc start*(p: AgentPanel, cols, rows: int): bool =
  ## Start her REPL (if it isn't running). False, with `note` set, if it can't.
  if p.running: return true
  if not p.cfg.enabled:
    p.note = "The agent is turned off ([agent] enabled = false in config.toml)."
    return false
  p.vt = newVt(max(cols, 10), max(rows, 3))
  p.sideIn.setLen 0
  p.sideOut.setLen 0
  p.ptyOut.setLen 0
  p.exitShown = false
  p.noModelWarned = false
  try:
    p.child = spawn(p.cfg.command, p.cfg.args, getCurrentDir(), max(cols, 10), max(rows, 3))
  except OSError as e:
    p.note = "Can't start '" & p.cfg.command & "': " & e.msg &
             "\nSet [agent] command in config.toml (:config)."
    p.running = false
    return false
  p.running = true
  p.note = ""
  p.attachHost(newAgentHost(p.ed, p.hostSettings(), root = getCurrentDir()))
  p.flushOut()
  true

proc stop*(p: AgentPanel, hard = false) =
  if not p.running: return
  if p.host != nil:
    p.host.shutdown()
    p.flushOut()
  p.child.terminate(hard)
  for i in 0 ..< 50:                      # give her a moment to save and exit
    if p.child.poll(): break
    discard usleep(10_000)
  if not p.child.exited:
    p.child.terminate(hard = true)
    discard p.child.poll()
  p.child.close()
  p.running = false
  p.host = nil

proc childGone(p: AgentPanel) =
  discard p.child.poll()
  p.child.close()
  p.running = false
  if p.host != nil:
    p.host.shutdown()
    p.host = nil
  p.focused = false
  let code = p.child.status
  p.note = "Arwen exited" & (if code == 0: "" elif code < 0: " (signal " & $(-code) & ")"
                             else: " (status " & $code & ")") &
           ". Ctrl-A or :arwen starts her again."

proc readable*(p: AgentPanel, fd: cint): bool =
  ## Data from her (screen output or protocol lines). True if the screen changed.
  if not p.running: return false
  if fd == p.child.master:
    var buf = ""
    let n = readSome(fd, buf)
    if n > 0:
      p.vt.feed(buf)
      let replies = p.vt.takeReplies()
      if replies.len > 0: p.ptyOut.add replies
      if p.scroll > 0: p.scroll = 0         # new output: back to the live screen
      return true
    if n < 0:
      p.childGone()
      return true
  elif fd == p.child.side:
    let n = readSome(fd, p.sideIn)
    if n < 0:
      discard posix.close(p.child.side)
      p.child.side = -1
      return false
    var changed = false
    while true:
      let nl = p.sideIn.find('\n')
      if nl < 0: break
      let line = p.sideIn[0 ..< nl]
      p.sideIn = p.sideIn[nl + 1 .. ^1]
      if p.host != nil:
        try:
          p.host.receive(line)
        except CatchableError as e:      # a bad request must not crash Void
          p.reportHookError(e)
        changed = true
    if p.sideIn.len > 16 * 1024 * 1024:   # a line that never ends: drop it
      p.sideIn.setLen 0
    return changed
  false

proc tick*(p: AgentPanel): bool =
  ## Periodic check (child exit, a model appearing or going away).
  ## True if something changed.
  if p.running and p.child.poll():
    p.childGone()
    return true
  if p.host != nil and p.host.initialized:
    if not p.host.hasModel:
      if not p.noModelWarned:
        p.noModelWarned = true
        p.ed.notify("Arwen has no model yet, so she can't answer. Pull one with " &
                    "ollama, then :arwen model <name> (or her /model).")
        return true
    else:
      p.noModelWarned = false
  false

proc resize*(p: AgentPanel, cols, rows: int) =
  let c = max(cols, 10)
  let r = max(rows, 3)
  if c == p.vt.w and r == p.vt.h: return
  p.vt.resize(c, r)
  if p.running: setWinSize(p.child.master, c, r)

proc sendLine*(p: AgentPanel, text: string) =
  ## Type a line into her REPL, as if the user did (pasted, then Enter).
  if not p.running: return
  if p.vt.bracketedPaste: p.ptyOut.add "\e[200~" & text & "\e[201~\r"
  else: p.ptyOut.add text.replace("\n", " ") & "\r"

proc keyEvent*(p: AgentPanel, e: Event) =
  ## A key while the panel has the focus: straight to her terminal.
  if not p.running: return
  if e.kind == evMouse: return
  if e.kind in {evFocusIn, evFocusOut} and not p.vt.focusEvents: return
  if e.kind == evPaste and not p.vt.bracketedPaste:
    p.ptyOut.add e.text
    return
  var bytes = e.keyBytes
  if p.vt.appCursor and e.kind == evKey and e.mods == {} and
      e.key in {kUp, kDown, kLeft, kRight, kHome, kEnd}:
    bytes = "\eO" & bytes[^1]
  p.ptyOut.add bytes
  p.scroll = 0

proc scrollBy*(p: AgentPanel, n: int) =
  p.scroll = clamp(p.scroll + n, 0, p.vt.scrollback.len)

# -- review: what the editor shows and the commands ----------------------------------

proc decor*(p: AgentPanel, d: Document): Decor =
  ## Hunks waiting in `d`: old lines struck through, new lines below them.
  if p.host == nil: return
  let ed = p.ed
  var (cur, curIdx) = if ed.tabs.len > 0 and ed.doc == d: p.host.hunkAt(d, ed.cursor.row)
                      else: (nil, -1)
  let (sp, si) = p.shown            # in review: highlight what Y/r act on
  if sp != nil and sp in p.host.proposals and si in 0 ..< sp.hunks.len and
      sp.hunks[si].status == hsPending:
    (cur, curIdx) = (sp, si)
  for pr in p.host.proposalsFor(d):
    for i, k in pr.hunks:
      if k.status != hsPending: continue
      let (a, b) = k.oldRange
      let current = pr == cur and i == curIdx
      for r in a ..< min(b, d.len):
        result.rowRole[r] = rHunkDel
        result.marks[r] = ("-", if current: rHunkCur else: rHunkDel)
      var lines: seq[VirtualLine]
      for j, l in k.newLines:
        lines.add VirtualLine(text: l, role: rHunkAdd,
                              mark: (if current and j == 0 and b == a: "+>" else: "+"))
      if k.newLines.len == 0 and b == a: continue
      let at = if b > a: min(b, d.len) else: a
      result.before.mgetOrPut(at, @[]).add lines

proc hunkKey*(p: AgentPanel, action: string): bool =
  ## :accept[!] / :reject[!] / :hunks (the review keys are `reviewKey`). True: handled.
  let ed = p.ed
  if ed.tabs.len == 0: return false
  if p.host == nil or p.host.pendingCount == 0:
    ed.error("No changes from Arwen waiting here")
    return true
  let d = ed.doc
  case action
  of "accept", "reject":
    let (pr, i) = p.host.hunkAt(d, ed.cursor.row)
    if pr == nil:
      ed.error("No change from Arwen in this buffer (:hunks lists them)")
      return true
    let (a, _) = pr.hunks[i].oldRange
    let ok = p.host.decide(pr, i, accept = action == "accept")
    if not ok and action == "accept":
      ed.error("That change no longer fits (you edited those lines): rejected it with gr")
    else:
      ed.cursor.pos = (min(a, d.bottom), 0)
      ed.notify((if action == "accept": "Accepted" else: "Rejected") & " (" &
                $p.host.pendingCount & " left)")
  of "accept-all", "reject-all":
    var n = 0
    for pr in p.host.proposalsFor(d):
      n += p.host.decideAll(pr, accept = action == "accept-all")
    ed.notify((if action == "accept-all": "Accepted " else: "Rejected ") & $n &
              " change" & (if n == 1: "" else: "s"))
  of "next", "prev":
    var best = -1
    for pr in p.host.proposalsFor(d):
      for k in pr.hunks:
        if k.status != hsPending: continue
        let a = min(k.oldRange[0], d.bottom)
        if action == "next" and a > ed.cursor.row and (best < 0 or a < best): best = a
        if action == "prev" and a < ed.cursor.row and (best < 0 or a > best): best = a
    if best < 0:
      # wrap, or another buffer that has hunks
      for pr in p.host.proposals:
        if pr.doc != d:
          for i, t in ed.tabs:
            if t.doc == pr.doc:
              ed.goToTab(i)
              return true
      ed.notify("No more changes in this direction")
    else:
      ed.cursor.pos = (best, 0)
  of "list":
    var lines: seq[(MessageKind, string)]
    for pr in p.host.proposals:
      let name = if pr.doc.path.len > 0: extractFilename(pr.doc.path) else: "[No Name]"
      lines.add (mkInfo, name & (if pr.label.len > 0: ": " & pr.label else: ""))
      for i, k in pr.hunks:
        let (a, b) = k.oldRange
        lines.add (mkInfo, "  " & $(i + 1) & ". lines " & $(a + 1) & "-" & $max(a + 1, b) &
                   ": -" & $k.oldLines.len & " +" & $k.newLines.len & "  " & $k.status)
    ed.pager = some(lines)
  else: return false
  true

# -- review mode: the screen is locked until every change is decided ---------------

const
  ReviewKeys* = ["A", "Y", "r", "R", "S", "Q"]
  ReviewHelp* = "Review Arwen's changes: A accept all · Y accept · r reject · " &
                "R reject all · S skip · Q quit (rejects the rest)"

proc reviewing*(p: AgentPanel): bool =
  ## Changes of hers are waiting for a decision.
  p.host != nil and p.host.pendingCount > 0

proc pendingHunks(p: AgentPanel): seq[(Proposal, int)] =
  for pr in p.host.proposals:
    for i, k in pr.hunks:
      if k.status == hsPending: result.add (pr, i)

proc currentHunk*(p: AgentPanel): (Proposal, int) =
  ## The hunk under review: the one last shown (scrolling to read around it
  ## must not change which hunk Y/r decide), else the one at the cursor,
  ## else the first waiting.
  let ed = p.ed
  if p.host == nil: return (nil, -1)
  let (sp, si) = p.shown
  if sp != nil and sp in p.host.proposals and si in 0 ..< sp.hunks.len and
      sp.hunks[si].status == hsPending:
    return (sp, si)
  if ed.tabs.len > 0:
    let (pr, i) = p.host.hunkAt(ed.doc, ed.cursor.row)
    if pr != nil: return (pr, i)
  let all = p.pendingHunks
  if all.len > 0: all[0] else: (nil, -1)

proc showHunk*(p: AgentPanel, pr: Proposal, i: int) =
  ## Switch to the hunk's buffer and put the cursor on it.
  let ed = p.ed
  if pr == nil: return
  p.shown = (pr, i)
  for ti, t in ed.tabs:
    if t.doc == pr.doc:
      ed.goToTab(ti)
      break
  if ed.doc == pr.doc:
    ed.cursor.pos = (min(pr.hunks[i].oldRange[0], pr.doc.bottom), 0)

proc showNext(p: AgentPanel, after: (Proposal, int)) =
  ## Show the first waiting hunk after `after` (in proposal, then hunk order),
  ## wrapping round to the first.
  let all = p.pendingHunks
  if all.len == 0: return
  let key = (p.host.proposals.find(after[0]), after[1])
  var pick = all[0]
  for h in all:
    if (p.host.proposals.find(h[0]), h[1]) > key:
      pick = h
      break
  p.showHunk(pick[0], pick[1])

proc reviewPosition*(p: AgentPanel): (int, int, string) =
  ## (number of the current hunk among those waiting, how many wait, its file).
  let all = p.pendingHunks
  let cur = p.currentHunk
  for j, h in all:
    if h[0] == cur[0] and h[1] == cur[1]:
      let name = if cur[0].doc.path.len > 0: cur[0].doc.path.extractFilename else: "[new]"
      return (j + 1, all.len, name)
  (0, all.len, "")

proc decideEverything(p: AgentPanel, accept: bool): int =
  for pr in p.host.proposals.toSeq:
    result += p.host.decideAll(pr, accept)

proc reviewKey*(p: AgentPanel, k: string): bool =
  ## A key while the review has the screen. True if it was a review key.
  if k notin ReviewKeys or not p.reviewing: return false
  let ed = p.ed
  let cur = p.currentHunk
  case k
  of "Y", "r":
    let (pr, i) = cur
    if pr == nil: return true
    let ok = p.host.decide(pr, i, accept = k == "Y")
    if not ok and k == "Y":
      ed.error("That change no longer fits (those lines changed): left it out")
    else:
      ed.notify((if k == "Y": "Accepted" else: "Rejected") & " (" &
                $p.host.pendingCount & " left)")
    p.showNext(cur)
  of "S":
    if p.host.pendingCount > 1: p.showNext(cur)
    else: ed.notify("That is the only change left: accept (Y) or reject (r) it")
  of "A":
    let n = p.decideEverything(accept = true)
    ed.notify("Accepted " & $n & " change" & (if n == 1: "" else: "s"))
  of "R", "Q":
    let n = p.decideEverything(accept = false)
    ed.notify((if k == "Q": "Closed the review: rejected " else: "Rejected ") & $n &
              " change" & (if n == 1: "" else: "s") & ". Arwen will ask what you want instead.")
  if p.reviewing and k != "S":
    let (pr, i) = p.currentHunk
    if pr != nil and (ed.tabs.len == 0 or ed.doc != pr.doc): p.showHunk(pr, i)
  true

proc showFocus*(p: AgentPanel, cols, rows: int) =
  ## Ctrl-A: show the panel and give it the focus, starting her if needed.
  p.visible = true
  if not p.running:
    discard p.start(cols, rows)
  p.focused = p.running

proc exCommand*(p: AgentPanel, cmd: string, cols, rows: int): bool =
  ## :arwen ..., :accept, :reject, :hunks. False: not ours.
  let ed = p.ed
  let parts = cmd.strip.split(maxsplit = 1)
  if parts.len == 0: return false
  let name = parts[0]
  let rest = if parts.len > 1: parts[1].strip else: ""
  case name
  of "accept": return p.hunkKey("accept")
  of "accept!", "acceptall": return p.hunkKey("accept-all")
  of "reject": return p.hunkKey("reject")
  of "reject!", "rejectall": return p.hunkKey("reject-all")
  of "hunks": return p.hunkKey("list")
  of "arwen", "agent":
    if rest == "model" or rest.startsWith("model "):
      # She owns the model; Void just types her own /model into her REPL, so
      # switching works without leaving Void and without a Void setting.
      if not p.running:
        p.visible = true
        if not p.start(cols, rows):
          ed.error(p.note.splitLines()[0])
          return true
      p.visible = true
      let arg = if rest.len > 5: rest[5 .. ^1].strip else: ""
      p.sendLine(if arg.len == 0: "/model" else: "/model " & arg)
      return true
    case rest
    of "":
      p.showFocus(cols, rows)
      if not p.running: ed.error(p.note.splitLines()[0])
    of "hide":
      p.visible = false
      p.focused = false
    of "show":
      p.visible = true
    of "stop", "quit":
      p.stop()
      p.note = "Arwen was stopped. Ctrl-A or :arwen starts her again."
    of "restart":
      p.stop()
      p.visible = true
      discard p.start(cols, rows)
      p.focused = p.running
    of "ptt", "listen", "voice", "mute", "wake", "talk":
      if p.host == nil or not p.host.initialized:
        ed.error("Arwen isn't connected to Void (start her with Ctrl-A; her --void " &
                 "bridge must be on)")
        return true
      let action = case rest
        of "ptt", "listen", "talk": "ptt"
        of "voice": "voice-toggle"
        of "mute": "stop"
        else: "wake-toggle"
      discard p.host.voice(action)
    else:
      if not p.running:
        p.visible = true
        if not p.start(cols, rows):
          ed.error(p.note.splitLines()[0])
          return true
      p.visible = true
      p.sendLine(rest)
    return true
  else:
    return false

# -- drawing -------------------------------------------------------------------------

proc title*(p: AgentPanel): string =
  ## The panel's top row: Arwen, her model (or "no model"), changes waiting.
  result = " Arwen"
  if p.host != nil and p.host.initialized:
    if p.host.hasModel:
      result.add " · " & p.host.modelName & (if p.host.modelLocal: "" else: " (not local)")
    else:
      result.add " · no model"
    let n = p.host.pendingCount
    if n > 0: result.add " · " & $n & " change" & (if n == 1: "" else: "s") & " to review"
  elif p.running:
    result.add " · terminal only (no Void bridge)"
  if p.scroll > 0: result.add " · scrolled back " & $p.scroll
  result.add (if p.focused: "  [Ctrl-A: editor] " else: "  [Ctrl-A: talk] ")

proc draw*(p: AgentPanel, g: var Grid, r: Rect, th: Theme): (int, int) =
  ## Draw into `r` (title row + her screen). Returns her cursor when focused.
  p.rect = r
  result = (-1, -1)
  if r.w < 4 or r.h < 2: return
  let ts = if p.focused: th.styles[rPanelTitle] else: th.styles[rStatus]
  g.fill(r.x, r.y, r.w, ts.fg, ts.bg, ts.attrs)
  g.put(r.x, r.y, p.title, ts.fg, ts.bg, ts.attrs, maxX = r.x + r.w)
  let body = Rect(x: r.x, y: r.y + 1, w: r.w, h: r.h - 1)
  for y in body.y ..< body.y + body.h: g.fill(body.x, y, body.w)
  if not p.running:
    var y = body.y + 1
    let msg = if p.note.len > 0: p.note else: "Ctrl-A starts Arwen here (" & p.cfg.command & ")."
    for line in msg.splitLines:
      if y >= body.y + body.h: break
      g.put(body.x + 1, y, line, th.styles[rDim].fg, maxX = body.x + body.w)
      inc y
    # her last screen stays readable after she exits
    if p.vt.scrollback.len > 0 or p.vt.text(0).len > 0:
      p.vt.blit(g, body.x, y + 1, body.w, body.y + body.h - y - 1, p.scroll)
    return
  p.resize(body.w, body.h)
  p.vt.blit(g, body.x, body.y, body.w, body.h, p.scroll)
  if p.focused and p.scroll == 0 and p.vt.cursorVisible:
    let (cx, cy) = p.vt.cursor
    result = (body.x + cx, body.y + cy)

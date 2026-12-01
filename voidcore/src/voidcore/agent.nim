## Agent host: a local coding agent (Arwen) living inside Void.
##
## The agent runs as its own process. This module is the editor's side of
## the Void Agent Protocol (`docs/agent-protocol.md` at the repo root):
## JSON-RPC 2.0, one JSON object per line, positions `[row, col]` in code
## points. It does no I/O: the front end writes each `outbox` line to the
## agent's stdin, hands every line the agent prints to `receive`, and calls
## `flush` after each key it handles (and on its timer). `flush` keeps the
## agent's mirror of every open buffer exact (`void/didOpen`,
## `void/didChange` with every edit in order, `void/didClose`) and tells it
## the editor state (`void/state`: mode, active buffer, cursor, selection).
##
## The agent can read buffers, edit them (one undo step per request, origin
## `agent:<name>`, rebased over the user's edits since the version it saw),
## run ex commands and keys as one undo step, and switch tabs. Requests that
## would mix with what the user is typing wait until the editor is idle.
##
## Privacy (owner rules): text of a file matching `sensitivePaths` never goes
## to the agent, and while the agent's model is not local (or the agent
## hasn't said), no buffer text goes out unless `allowRemote` is on. Nothing
## here touches the network or the disk.

import std/[algorithm, json, options, os, sequtils, strutils, tables, unicode]
import ./editor, ./rope, ./diff

export editor

const
  ProtocolVersion* = 2
  MaxPendingChanges = 4096   ## edits between two flushes before the text is resent instead
  MaxDeferred = 64           ## requests waiting for the editor to be idle
  MaxReadLines* = 100_000    ## lines one buffer/read returns at most

  ErrParse* = -32700
  ErrInvalidRequest* = -32600
  ErrMethodNotFound* = -32601
  ErrInvalidParams* = -32602
  ErrForbidden* = -32001     ## a privacy rule or a setting says no
  ErrConflict* = -32002      ## the range changed since `baseVersion`: read again
  ErrUnknownDoc* = -32003
  ErrNotReady* = -32004      ## before the `initialize` handshake finished
  ErrBusy* = -32005          ## too many requests waiting for the editor
  MaxProposals = 64          ## proposals waiting for the user at once

  QuitCommands = ["q", "q!", "quit", "quit!", "qa", "qa!", "qall", "qall!", "quitall",
                  "quitall!", "wq", "wq!", "x", "x!", "xit", "exit", "wqa", "wqall",
                  "xa", "xall", "cq", "cq!"]

type
  AgentSettings* = object
    name*: string               ## undo steps are tagged "agent:<name>"
    allowRemote*: bool          ## send buffer text to a model that isn't local
    allowKeys*: bool            ## editor/keys
    allowEx*: bool              ## editor/ex
    sensitivePaths*: seq[string]
    maxSyncBytes*: int          ## bigger buffers aren't mirrored (read on demand)
    maxLog*: int                ## edits remembered per buffer for rebasing
    maxTranscript*: int
    review*: bool               ## buffer/propose waits for the user (false: applied at once)
    saveAccepted*: bool         ## write the file once every hunk is decided

  Access* = enum
    acFull = "full"             ## mirrored: text on open and every change
    acOnDemand = "on-demand"    ## too big to mirror: read with buffer/read
    acNone = "none"             ## no text at all

  LogEntry = object
    version: int
    edit: Edit                  ## positions only (text dropped)
    insEnd: Pos

  DocState = ref object
    id: int
    doc: Document
    listener: int
    version: int                ## +1 per edit (undo and redo too)
    floor: int                  ## oldest version an edit can be rebased from
    log: seq[LogEntry]
    changes: seq[JsonNode]      ## edits not sent yet
    changeBytes: int
    dirty, resync: bool
    path: string
    access: Access
    reason: string

  HunkStatus* = enum
    hsPending = "pending", hsAccepted = "accepted", hsRejected = "rejected",
    hsStale = "stale"           ## the user changed those lines: can't be applied

  ReviewHunk* = ref object
    ## One change the agent proposes: buffer rows `oldLines` become `newLines`.
    ## The rows follow the user's edits through two anchors.
    oldLines*, newLines*: seq[string]
    status*: HunkStatus
    first: Anchor               ## start of the first old row (an insertion: where it goes)
    last: Anchor                ## end of the last old row (nil for an insertion)
    atEnd: bool                 ## an insertion after the last row

  Proposal* = ref object
    ## A `buffer/propose` request: its hunks wait for the user's accept/reject.
    id*: int
    doc*: Document
    label*: string
    hunks*: seq[ReviewHunk]
    reqId: JsonNode
    wasModified: bool           ## the buffer had unsaved user changes when it came

  TranscriptEntry* = tuple[kind, text: string]
    ## kind: "user", "text", "thinking", "tool", "final", "error", "info"

  AgentHost* = ref object
    ed*: Editor
    settings*: AgentSettings
    outbox*: seq[string]        ## lines for the agent's stdin (front end drains it)
    initialized*: bool
    agentName*, agentVersion*, modelName*: string
    modelLocal*: bool           ## what the agent says; false until it says so
    busy*: bool                 ## a prompt is running
    status*: string             ## last agent/status text
    transcript*: seq[TranscriptEntry]
    docs: seq[DocState]
    nextDocId, nextReqId: int
    pending: Table[int, string] ## our request id -> method
    deferred: seq[JsonNode]
    lastState: JsonNode
    draining: bool
    confirmId: JsonNode         ## the agent/confirm request waiting for the user
    question*: string           ## its text ("" = none): the panel asks y/N
    proposals*: seq[Proposal]   ## waiting for the user, oldest first
    nextProposal: int
    openHook*: proc (path: string): Document {.closure.}
      ## open (or switch to) a file for a proposal; nil: refuse paths
    openNewHook*: proc (path: string): Document {.closure.}
      ## open a file (or, with "", a blank buffer) in a new tab; nil: refused
    saveHook*: proc (d: Document): bool {.closure.}
      ## write a buffer whose hunks were accepted; false: it failed
    saveAsHook*: proc (d: Document, path: string, force: bool): bool {.closure.}
      ## save a buffer as another path (the tab takes it); false: failed
    closeHook*: proc (index: int, force: bool): (bool, string) {.closure.}
      ## close tab `index`: (closed, why not)
    termHook*: proc (action: string): string {.closure.}
      ## "show" / "hide" / "toggle" / "stop" the terminal pane; "" = done
    paneHook*: proc (): JsonNode {.closure.}
      ## front-end panes for `void/state` ("panes": panel, terminal)
    onProposal*: proc (p: Proposal) {.closure.}   ## a new proposal arrived (show it)

func defaultSensitivePaths*(): seq[string] =
  @[".env", ".env.*", "*.key", "*.pem", "id_rsa*", "id_ed25519*", "*secret*"]

func defaultAgentSettings*(): AgentSettings =
  AgentSettings(name: "arwen", allowRemote: false, allowKeys: true, allowEx: true,
                sensitivePaths: defaultSensitivePaths(), maxSyncBytes: 8 shl 20,
                maxLog: 10_000, maxTranscript: 2000, review: true, saveAccepted: true)

# ------------------------------------------------------------------ sensitive paths

proc matchClass(pat: string, i: int, ch: char): (bool, bool, int) =
  ## `[...]` at pat[i]: (closed, matched, index after `]`).
  var j = i + 1
  var negate = false
  if j < pat.len and pat[j] == '!':
    negate = true
    inc j
  var close = j
  if close < pat.len and pat[close] == ']': inc close   # `[]...]`: literal ]
  while close < pat.len and pat[close] != ']': inc close
  if close >= pat.len: return (false, false, i)
  var hit = false
  var k = j
  while k < close:
    if k + 2 < close and pat[k + 1] == '-':
      if pat[k] <= ch and ch <= pat[k + 2]: hit = true
      k += 3
    else:
      if pat[k] == ch: hit = true
      inc k
  (true, hit != negate, close + 1)

proc fnmatch*(s, pat: string): bool =
  ## Shell-style match like Python's `fnmatchcase`: `*`, `?` (one code point),
  ## `[abc]`, `[a-z]`, `[!x]` (classes are byte-wise).
  var si, pi = 0
  var starP = -1
  var starS = 0
  while si < s.len:
    var stepped = false
    if pi < pat.len:
      case pat[pi]
      of '*':
        starP = pi
        starS = si
        inc pi
        continue
      of '?':
        si += max(1, runeLenAt(s, si))
        inc pi
        stepped = true
      of '[':
        let (closed, hit, nxt) = matchClass(pat, pi, s[si])
        if closed:
          if hit:
            inc si
            pi = nxt
            stepped = true
        elif s[si] == '[':
          inc si
          inc pi
          stepped = true
      else:
        if pat[pi] == s[si]:
          inc si
          inc pi
          stepped = true
    if stepped: continue
    if starP < 0: return false
    pi = starP + 1
    inc starS
    si = starS
  while pi < pat.len and pat[pi] == '*': inc pi
  pi == pat.len

proc isSensitive*(path: string, patterns: openArray[string]): bool =
  ## `void.core.state.is_sensitive`: a pattern matches the file name, or the
  ## whole absolute path when it contains "/"; case is ignored.
  if path.len == 0 or patterns.len == 0: return false
  let full = unicode.toLower(normalizedPath(absolutePath(expandTilde(path))))
  let name = extractFilename(full)
  for p in patterns:
    let pat = unicode.toLower(expandTilde(p))
    if fnmatch(if '/' in pat: full else: name, pat): return true
  false

# ------------------------------------------------------------------ sending

proc send(h: AgentHost, msg: JsonNode) =
  msg["jsonrpc"] = %"2.0"
  h.outbox.add $msg

proc notify(h: AgentHost, meth: string, params: JsonNode) =
  h.send(%*{"method": meth, "params": params})

proc request(h: AgentHost, meth: string, params: JsonNode): int =
  inc h.nextReqId
  h.pending[h.nextReqId] = meth
  h.send(%*{"id": h.nextReqId, "method": meth, "params": params})
  h.nextReqId

proc respond(h: AgentHost, id, res: JsonNode) =
  if id != nil: h.send(%*{"id": id, "result": res})

proc respondError(h: AgentHost, id: JsonNode, code: int, text: string, data: JsonNode = nil) =
  if id == nil: return    # a notification gets no answer
  var err = %*{"code": code, "message": text}
  if data != nil: err["data"] = data
  h.send(%*{"id": id, "error": err})

proc log(h: AgentHost, kind, text: string) =
  h.transcript.add (kind, text)
  if h.transcript.len > h.settings.maxTranscript:
    h.transcript.delete(0 ..< h.transcript.len - h.settings.maxTranscript)

proc logEvent*(h: AgentHost, kind, text: string) =
  ## Record a line for the agent panel (the front end reports hook errors).
  h.log(kind, text)

func posJson(p: Pos): JsonNode = %*[p.row, p.col]

proc parsePos(n: JsonNode): Option[Pos] =
  if n != nil and n.kind == JArray and n.len == 2 and n[0].kind == JInt and n[1].kind == JInt:
    some((n[0].getInt, n[1].getInt))
  else:
    none(Pos)

func inBounds(d: Document, p: Pos): bool =
  0 <= p.row and p.row <= d.bottom and 0 <= p.col and p.col <= d.lineLen(p.row)

# ------------------------------------------------------------------ buffers

proc hasModel*(h: AgentHost): bool =
  ## The agent reported a model. False: none installed/selected, so she can't
  ## answer and gets no buffer text (`docs/agent-protocol.md`).
  h.modelName.len > 0

proc accessFor(h: AgentHost, d: Document): (Access, string) =
  if isSensitive(d.path, h.settings.sensitivePaths):
    (acNone, "sensitive path")
  elif not h.hasModel:
    (acNone, "the agent has no model yet")
  elif not h.modelLocal and not h.settings.allowRemote:
    (acNone, "the agent's model is not local (agent allow_remote is off)")
  elif d.rope.len > h.settings.maxSyncBytes:
    (acOnDemand, "larger than agent max_sync_bytes")
  else:
    (acFull, "")

proc onEdit(h: AgentHost, ds: DocState, e: Edit, insEnd: Pos) =
  inc ds.version
  ds.dirty = true
  ds.log.add LogEntry(version: ds.version, edit: Edit(start: e.start, stop: e.stop), insEnd: insEnd)
  if ds.log.len > h.settings.maxLog:
    let drop = max(1, h.settings.maxLog div 2)
    ds.floor = ds.log[drop - 1].version
    ds.log.delete(0 ..< drop)
  if ds.access != acFull or ds.resync: return
  ds.changeBytes += e.text.len
  if ds.changes.len >= MaxPendingChanges or ds.changeBytes > h.settings.maxSyncBytes:
    ds.resync = true          # cheaper to send the whole text once
    ds.changes.setLen(0)
    ds.changeBytes = 0
  else:
    ds.changes.add %*{"start": posJson(e.start), "end": posJson(e.stop), "text": e.text}

proc stateOf(h: AgentHost, d: Document): DocState =
  for ds in h.docs:
    if ds.doc == d: return ds
  nil

proc docById(h: AgentHost, n: JsonNode): DocState =
  if n == nil or n.kind != JInt: return nil
  for ds in h.docs:
    if ds.id == n.getInt: return ds
  nil

proc meta(ds: DocState): JsonNode =
  result = %*{"id": ds.id, "path": ds.doc.path,
              "name": (if ds.doc.path.len > 0: extractFilename(ds.doc.path) else: "[No Name]"),
              "version": ds.version, "lines": ds.doc.len, "modified": ds.doc.modified,
              "access": $ds.access}
  if ds.reason.len > 0: result["reason"] = %ds.reason

proc sendOpen(h: AgentHost, ds: DocState) =
  var p = %*{"doc": ds.meta}
  if ds.access == acFull: p["text"] = %ds.doc.text
  ds.changes.setLen(0)
  ds.changeBytes = 0
  ds.dirty = false
  ds.resync = false
  h.notify("void/didOpen", p)

proc track(h: AgentHost, d: Document) =
  inc h.nextDocId
  let ds = DocState(id: h.nextDocId, doc: d, path: d.path)
  (ds.access, ds.reason) = h.accessFor(d)
  let host = h
  ds.listener = d.addListener(proc (e: Edit, insEnd: Pos) = host.onEdit(ds, e, insEnd))
  h.docs.add ds
  h.sendOpen(ds)

proc selectionJson(h: AgentHost, withText: bool): JsonNode =
  let ed = h.ed
  let sel = ed.view.selection
  if not sel.active: return newJNull()
  let (r1, c1, r2, c2) = sel.getRange(ed.cursor)
  result = %*{"mode": $sel.mode, "start": [r1, c1], "end": [r2, c2]}
  if withText and sel.mode != smBlock:
    let d = ed.doc
    let text =
      if sel.mode == smLine:
        var ls: seq[string]
        for r in r1 .. min(r2, d.bottom): ls.add d[r]
        ls.join("\n")
      else:
        d.getText(d.clamp((r1, c1)), d.clamp((r2, c2 + 1)))
    result["text"] = %text

proc pendingCount*(h: AgentHost): int

proc statePayload(h: AgentHost): JsonNode =
  let ed = h.ed
  result = %*{"mode": $ed.mode, "activeDoc": newJNull(), "cursor": newJNull(),
              "selection": newJNull(), "modified": newJArray(),
              "tabs": newJArray(), "activeTab": newJNull(), "pending": %h.pendingCount}
  for ds in h.docs:
    if ds.doc.modified: result["modified"].add %ds.id
  for t in ed.tabs:
    let ds = h.stateOf(t.doc)
    result["tabs"].add(if ds == nil: newJNull() else: %ds.id)
  if ed.tabs.len > 0: result["activeTab"] = %ed.activeIndex
  if h.paneHook != nil:                  # the front end's panes, when it has a UI
    try:
      let panes = h.paneHook()
      if panes != nil and panes.kind == JObject: result["panes"] = panes
    except CatchableError:
      discard
  if ed.tabs.len == 0: return
  let ds = h.stateOf(ed.doc)
  if ds != nil: result["activeDoc"] = %ds.id
  result["cursor"] = posJson(ed.cursor.pos)
  result["selection"] = h.selectionJson(withText = false)
  if ed.mode in {emCommand, emSearch}: result["cmdline"] = %ed.cmdline

proc fullState*(h: AgentHost): JsonNode =
  ## Editor state plus every buffer's metadata (the void/getState answer).
  result = h.statePayload()
  result["docs"] = newJArray()
  for ds in h.docs: result["docs"].add ds.meta
  result["agent"] = %*{"model": h.modelName, "local": h.modelLocal,
                       "allowRemote": h.settings.allowRemote}

proc closeProposals(h: AgentHost, d: Document, reason: string)

proc sync(h: AgentHost) =
  ## Bring the agent's view up to date (no deferred requests are run).
  if not h.initialized: return
  var live: seq[Document]
  for t in h.ed.tabs:
    if t.doc notin live: live.add t.doc
  var i = 0
  var gone: seq[Document]
  while i < h.docs.len:
    let ds = h.docs[i]
    if ds.doc notin live:
      ds.doc.removeListener(ds.listener)
      h.notify("void/didClose", %*{"doc": ds.id})
      h.docs.delete(i)
      gone.add ds.doc
    else:
      inc i
  for d in gone: h.closeProposals(d, "the buffer was closed")
  for d in live:
    if h.stateOf(d) == nil: h.track(d)
  for ds in h.docs:
    let (acc, why) = h.accessFor(ds.doc)
    if acc != ds.access or why != ds.reason or ds.doc.path != ds.path or ds.resync:
      (ds.access, ds.reason, ds.path) = (acc, why, ds.doc.path)
      h.sendOpen(ds)          # a fresh start: new path, new access or too many edits
    elif ds.dirty:
      var p = %*{"doc": ds.id, "version": ds.version}
      if ds.access == acFull: p["changes"] = %ds.changes
      ds.changes.setLen(0)
      ds.changeBytes = 0
      ds.dirty = false
      h.notify("void/didChange", p)
  let st = h.statePayload()
  if h.lastState == nil or st != h.lastState:
    h.lastState = st
    h.notify("void/state", st)

# ------------------------------------------------------------------ requests from the agent

proc rebase(ds: DocState, base: int, s, t: var Pos): bool =
  ## Map the range [s, t) the agent saw at version `base` to now. False when
  ## a later edit touched it (the agent must read the text again).
  for en in ds.log:
    if en.version <= base: continue
    let e = en.edit
    if e.start == e.stop:              # an insertion
      if s < e.start and e.start < t: return false
    elif s == t:                       # the agent inserts
      if e.start < s and s < e.stop: return false
    elif max(s, e.start) < min(t, e.stop):
      return false
    let empty = s == t
    s = mapPos(s, e, en.insEnd, stickRight = true)
    t = if empty: s else: mapPos(t, e, en.insEnd, stickRight = false)
  true

proc runAsAgent(h: AgentHost, body: proc ()): JsonNode =
  ## Run editor commands for the agent as one undo step tagged with the
  ## agent; returns the messages (and pager lines) they produced.
  let ed = h.ed
  let saved = move ed.messages
  ed.messages = @[]
  let d = if ed.tabs.len > 0: ed.doc else: nil
  if d != nil: d.begin("agent:" & h.settings.name, some(ed.cursor.pos))
  var quitBlocked = false
  try:
    body()
  finally:
    var tries = 0
    while ed.tabs.len > 0 and not ed.idle and ed.pager.isNone and tries < 4:
      ed.handleKey("\x1b")    # back to normal mode: the step must not stay open
      inc tries
    if not ed.running:
      ed.running = true       # the agent never closes the editor
      quitBlocked = true
    if d != nil: d.commit()
  result = %*{"mode": $ed.mode, "messages": newJArray()}
  for (kind, text) in ed.messages:
    result["messages"].add %*{"kind": $kind, "text": text}
  if ed.pager.isSome:
    var lines = newJArray()
    for (_, text) in ed.pager.get: lines.add %text
    result["pager"] = lines
    ed.pager = none(seq[(MessageKind, string)])
  if quitBlocked: result["quitBlocked"] = %true
  let fresh = move ed.messages
  ed.messages = saved
  for m in fresh: ed.notify(m[1], m[0])

proc exName(cmd: string): string =
  var i = 0
  while i < cmd.len and cmd[i] in {'0'..'9', '.', ',', ';', '$', '%', '\'', '<', '>', '+',
                                   '-', ' ', ':'}:
    inc i
  var j = i
  while j < cmd.len and cmd[j] in {'a'..'z', 'A'..'Z'}: inc j
  if j < cmd.len and cmd[j] == '!': inc j
  cmd[i ..< j]

proc handleEdit(h: AgentHost, id, params: JsonNode): bool =
  let ds = h.docById(params{"doc"})
  if ds == nil:
    h.respondError(id, ErrUnknownDoc, "no such buffer"); return true
  if ds.access == acNone:
    h.respondError(id, ErrForbidden, "buffer text is withheld: " & ds.reason); return true
  let d = ds.doc
  if d.inTransaction: return false     # the user is in the middle of a change
  let base = params{"baseVersion"}.getInt(-1)
  if base < 0 or base > ds.version:
    h.respondError(id, ErrInvalidParams, "baseVersion must be 0.." & $ds.version); return true
  if base < ds.floor:
    h.respondError(id, ErrConflict, "baseVersion is too old: read the buffer again",
                   %*{"version": ds.version}); return true
  let list = params{"edits"}
  if list == nil or list.kind != JArray or list.len == 0:
    h.respondError(id, ErrInvalidParams, "edits: a non-empty list"); return true
  var edits: seq[(Pos, Pos, string, int)]
  for i, e in list.elems:
    let s = parsePos(e{"start"})
    let t = if e{"end"} == nil: s else: parsePos(e{"end"})
    let text = e{"text"}
    if s.isNone or t.isNone or text == nil or text.kind != JString or t.get < s.get:
      h.respondError(id, ErrInvalidParams, "edit " & $i & ": needs start <= end and text")
      return true
    edits.add (s.get, t.get, text.getStr, i)
  edits.sort(proc (a, b: (Pos, Pos, string, int)): int = cmp(a[0], b[0]))
  for i in 1 ..< edits.len:
    if edits[i][0] < edits[i - 1][1] or (edits[i][0] == edits[i - 1][0] and
                                         edits[i - 1][0] == edits[i - 1][1]):
      h.respondError(id, ErrInvalidParams, "edits overlap"); return true
  for e in edits.mitems:
    if not ds.rebase(base, e[0], e[1]):
      h.respondError(id, ErrConflict, "edit " & $e[3] & " overlaps a change made since " &
                     "version " & $base & ": read the buffer again", %*{"version": ds.version})
      return true
    if not d.inBounds(e[0]) or not d.inBounds(e[1]):
      h.respondError(id, ErrInvalidParams, "edit " & $e[3] & " is outside the buffer")
      return true
  d.begin("agent:" & h.settings.name)
  try:
    for i in countdown(edits.high, 0):   # bottom up: earlier positions stay valid
      discard d.apply([initEdit(edits[i][0], edits[i][1], edits[i][2])])
  finally:
    d.commit()
  let label = params{"label"}.getStr
  if label.len > 0: h.ed.notify(h.settings.name & ": " & label)
  h.sync()
  h.respond(id, %*{"version": ds.version})
  true

proc handleRead(h: AgentHost, id, params: JsonNode) =
  let ds = h.docById(params{"doc"})
  if ds == nil: h.respondError(id, ErrUnknownDoc, "no such buffer"); return
  if ds.access == acNone:
    h.respondError(id, ErrForbidden, "buffer text is withheld: " & ds.reason); return
  let d = ds.doc
  let first = params{"start"}.getInt(0)
  var last = params{"end"}.getInt(d.len)
  if first < 0 or first > d.len or last < first:
    h.respondError(id, ErrInvalidParams, "start/end out of range (0.." & $d.len & ")"); return
  last = min(last, d.len)
  let truncated = last - first > MaxReadLines
  if truncated: last = first + MaxReadLines
  var lines = newJArray()
  for r in first ..< last: lines.add %d[r]
  h.respond(id, %*{"version": ds.version, "start": first, "end": last, "total": d.len,
                   "lines": lines, "truncated": truncated})

# ------------------------------------------------------------------ editor control

proc tabIds(h: AgentHost): JsonNode =
  result = newJArray()
  for t in h.ed.tabs:
    let ds = h.stateOf(t.doc)
    result.add(if ds == nil: newJNull() else: %ds.id)

proc samePath(a, b: string): bool =
  if a.len == 0 or b.len == 0: return false
  let na = normalizedPath(absolutePath(expandTilde(a)))
  let nb = normalizedPath(absolutePath(expandTilde(b)))
  if na == nb: return true
  try: sameFile(a, b)
  except OSError: false

proc openTarget(h: AgentHost, path: string, newTab: bool): Document =
  ## Open `path` ("" = a blank buffer) and return its Document; nil: failed.
  if path.len == 0:
    if h.openNewHook == nil: return nil
    return h.openNewHook("")
  h.sync()                             # existing tabs are known: reuse them
  if not newTab and h.ed.tabs.len > 0:
    for i, t in h.ed.tabs:
      if samePath(t.doc.path, path):
        h.ed.goToTab(i)
        return t.doc
  if newTab or h.ed.tabs.len == 0:
    if h.openNewHook == nil: return nil
    return h.openNewHook(path)
  if h.openHook == nil: return nil
  h.openHook(path)

proc handleOpen(h: AgentHost, id, params: JsonNode): bool =
  ## editor/open {path?, newTab?}: open a file (or a blank buffer) in a tab.
  if id == nil:
    h.respondError(id, ErrInvalidRequest, "editor/open is a request"); return true
  let path = params{"path"}.getStr.strip
  let newTab = params{"newTab"}.getBool(false)
  if path.len == 0 and not newTab:
    h.respondError(id, ErrInvalidParams, "path or newTab"); return true
  if path.len > 0 and isSensitive(path, h.settings.sensitivePaths):
    h.respondError(id, ErrForbidden, "sensitive path: Void doesn't open it for the agent")
    return true
  if not h.ed.idle: return false
  let before = h.ed.tabs.len
  let d = h.openTarget(path, newTab or path.len == 0)
  if d == nil:
    h.respondError(id, ErrInvalidParams,
                   "can't open " & (if path.len == 0: "a new tab" else: path))
    return true
  h.sync()
  let ds = h.stateOf(d)
  if ds == nil:
    h.respondError(id, ErrUnknownDoc, "the buffer is not open"); return true
  h.respond(id, %*{"opened": h.ed.tabs.len > before, "doc": ds.meta,
                   "activeDoc": ds.id, "tabs": h.tabIds})
  true

proc handleTab(h: AgentHost, id, params: JsonNode): bool =
  ## editor/tab {action: new|next|prev|close|select, path?, doc?, index?, force?}
  if id == nil:
    h.respondError(id, ErrInvalidRequest, "editor/tab is a request"); return true
  let action = params{"action"}.getStr("new")
  if action == "new":
    var p = %*{"newTab": true}
    if params{"path"} != nil and params{"path"}.kind == JString:
      p["path"] = params{"path"}
    return h.handleOpen(id, p)
  if not h.ed.idle: return false
  var ok = true
  var note = ""
  case action
  of "next":
    if h.ed.tabs.len > 1: h.ed.nextTab()
    else: (ok, note) = (false, "there is only one tab")
  of "prev":
    if h.ed.tabs.len > 1: h.ed.prevTab()
    else: (ok, note) = (false, "there is only one tab")
  of "close":
    if h.ed.tabs.len <= 1:
      (ok, note) = (false, "the last tab can't be closed (use :q)")
    elif h.closeHook == nil:
      h.respondError(id, ErrForbidden, "this editor can't close tabs for the agent")
      return true
    else:
      (ok, note) = h.closeHook(h.ed.activeIndex, params{"force"}.getBool(false))
  of "select":
    var idx = -1
    let indexN = params{"index"}
    if indexN != nil and indexN.kind == JInt:
      idx = indexN.getInt
    elif params{"doc"} != nil:
      let ds = h.docById(params{"doc"})
      if ds != nil:
        for i, t in h.ed.tabs:
          if t.doc == ds.doc: idx = i; break
    elif params{"path"}.getStr.len > 0:
      let path = params{"path"}.getStr
      for i, t in h.ed.tabs:
        if samePath(t.doc.path, path): idx = i; break
    if idx in 0 ..< h.ed.tabs.len: h.ed.goToTab(idx)
    else: (ok, note) = (false, "no such tab")
  else:
    h.respondError(id, ErrInvalidParams, "action: new|next|prev|close|select")
    return true
  h.sync()
  let ds = if h.ed.tabs.len > 0: h.stateOf(h.ed.doc) else: nil
  var res = newJObject()
  res["ok"] = %ok
  res["activeDoc"] = if ds == nil: newJNull() else: %ds.id
  res["tabs"] = h.tabIds
  if note.len > 0: res["note"] = %note
  h.respond(id, res)
  true

proc handleSave(h: AgentHost, id, params: JsonNode): bool =
  ## editor/save {path?, doc?, force?}: write a buffer (as a new path when
  ## `path` is given; the tab takes it).
  if id == nil:
    h.respondError(id, ErrInvalidRequest, "editor/save is a request"); return true
  var ds: DocState
  if params{"doc"} != nil: ds = h.docById(params{"doc"})
  elif h.ed.tabs.len > 0: ds = h.stateOf(h.ed.doc)
  if ds == nil:
    h.respondError(id, ErrUnknownDoc, "no such buffer"); return true
  if ds.access == acNone:
    h.respondError(id, ErrForbidden, "buffer text is withheld: " & ds.reason); return true
  let path = params{"path"}.getStr.strip
  if path.len > 0 and isSensitive(path, h.settings.sensitivePaths):
    h.respondError(id, ErrForbidden, "sensitive path: Void doesn't write it for the agent")
    return true
  if not h.ed.idle or ds.doc.inTransaction: return false
  var saved = false
  if path.len > 0:
    if h.saveAsHook == nil:
      h.respondError(id, ErrForbidden, "this editor can't save as a new path for the agent")
      return true
    saved = h.saveAsHook(ds.doc, path, params{"force"}.getBool(false))
  else:
    if h.saveHook == nil:
      h.respondError(id, ErrForbidden, "this editor can't save for the agent"); return true
    saved = h.saveHook(ds.doc)
  h.sync()
  var res = newJObject()
  res["saved"] = %saved
  res["doc"] = ds.meta
  res["path"] = %ds.doc.path
  if not saved: res["note"] = %"the save failed (Void says why on its message line)"
  h.respond(id, res)
  true

proc handleTerm(h: AgentHost, id, params: JsonNode) =
  ## editor/term {action}: show / hide / toggle / stop the shell pane.
  if h.termHook == nil:
    h.respondError(id, ErrForbidden, "this editor has no terminal pane"); return
  let action = params{"action"}.getStr("toggle")
  var note = ""
  try: note = h.termHook(action)
  except CatchableError as e: note = e.msg
  h.sync()
  h.respond(id, %*{"ok": note.len == 0, "action": action, "note": note})

# ------------------------------------------------------------------ review (accept / reject)

proc docLines(d: Document): seq[string] =
  for l in d.lines: result.add l

proc oldRange*(k: ReviewHunk): (int, int) =
  ## Buffer rows [first, last) the hunk replaces now (first == last: it
  ## inserts before that row; first == the line count: after the last row).
  let s = k.first.pos.row
  if k.atEnd: return (s + 1, s + 1)
  if k.last == nil: return (s, s)
  (s, k.last.pos.row + 1)

proc stillApplies(k: ReviewHunk, d: Document): bool =
  ## The rows under the hunk are what the agent saw (else the user changed them).
  if k.first.pos.col != 0 and not k.atEnd: return false
  if k.atEnd:
    return k.first.pos == d.endPos
  if k.last == nil: return true
  let (a, b) = k.oldRange
  if b - a != k.oldLines.len or b > d.len: return false
  if k.last.pos.col != d.lineLen(b - 1): return false
  for i in 0 ..< k.oldLines.len:
    if d[a + i] != k.oldLines[i]: return false
  true

proc dropAnchors(p: Proposal) =
  for k in p.hunks:
    if k.first != nil: p.doc.dropAnchor(k.first)
    if k.last != nil: p.doc.dropAnchor(k.last)
    k.first = nil
    k.last = nil

const AfterRejectNote* =
  "The user did not accept all of your changes. Stop here: do not write, edit or " &
  "propose any code again now. Ask the user why they rejected it and what they want " &
  "instead, then wait for their answer before changing anything."

const AfterCloseNote* =
  "The file was closed (or Void is quitting) before the user decided, so none of " &
  "your pending changes were applied; nobody rejected them. Don't redo them on " &
  "your own: ask the user whether they still want them, then wait for their answer."

proc resultJson(h: AgentHost, p: Proposal, saved: bool, reason = ""): JsonNode =
  var acc, rej, stale = 0
  var list = newJArray()
  for i, k in p.hunks:
    case k.status
    of hsAccepted: inc acc
    of hsRejected: inc rej
    of hsStale: inc stale
    of hsPending: discard
    list.add %*{"index": i, "status": $k.status, "old": k.oldLines.len, "new": k.newLines.len}
  let ds = h.stateOf(p.doc)
  result = %*{"accepted": acc, "rejected": rej, "stale": stale, "hunks": list,
              "saved": saved, "version": (if ds != nil: ds.version else: -1)}
  if reason.len > 0: result["closed"] = %reason
  if reason.len > 0:                  # closed unseen: not a rejection
    result["note"] = %AfterCloseNote
  elif rej + stale > 0:
    result["note"] = %AfterRejectNote

proc finish(h: AgentHost, p: Proposal, reason = "") =
  ## Every hunk is decided (or the buffer went away): answer the request.
  var saved = false
  if reason.len == 0 and h.settings.saveAccepted and not p.wasModified and
      h.saveHook != nil and p.hunks.anyIt(it.status == hsAccepted) and p.doc.modified:
    saved = h.saveHook(p.doc)
  p.dropAnchors()
  let i = h.proposals.find(p)
  if i >= 0: h.proposals.delete(i)
  h.sync()
  h.respond(p.reqId, h.resultJson(p, saved, reason))
  var acc = 0
  for k in p.hunks:
    if k.status == hsAccepted: inc acc
  if reason.len == 0:
    h.log("info", "review done: " & $acc & " of " & $p.hunks.len & " accepted" &
          (if saved: ", saved" else: ""))

proc decided(p: Proposal): bool = p.hunks.allIt(it.status != hsPending)

proc refresh*(h: AgentHost) =
  ## Mark hunks whose lines the user changed as stale; finish proposals that
  ## have nothing left to decide.
  for p in h.proposals.toSeq:
    for k in p.hunks:
      if k.status == hsPending and not k.stillApplies(p.doc): k.status = hsStale
    if p.decided: h.finish(p)

proc applyHunk(h: AgentHost, p: Proposal, k: ReviewHunk): bool =
  let d = p.doc
  if not k.stillApplies(d):
    k.status = hsStale
    return false
  let (a, b) = k.oldRange
  let new = k.newLines.join("\n")
  var start, stop: Pos
  var text: string
  if k.atEnd or (k.oldLines.len == 0 and a >= d.len):
    (start, stop, text) = (d.endPos, d.endPos, "\n" & new)
  elif k.oldLines.len == 0:
    (start, stop, text) = ((a, 0), (a, 0), new & "\n")
  elif b < d.len:
    (start, stop, text) = ((a, 0), (b, 0), (if k.newLines.len > 0: new & "\n" else: ""))
  elif a > 0:                       # replaces the last rows of the buffer
    (start, stop, text) = ((a - 1, d.lineLen(a - 1)), d.endPos,
                           (if k.newLines.len > 0: "\n" & new else: ""))
  else:                             # the whole buffer
    (start, stop, text) = ((0, 0), d.endPos, new)
  d.begin("agent:" & h.settings.name)
  try:
    d.replace(start, stop, text, origin = "agent:" & h.settings.name)
  finally:
    d.commit()
  k.status = hsAccepted
  true

proc decide*(h: AgentHost, p: Proposal, index: int, accept: bool): bool {.discardable.} =
  ## Accept or reject one hunk. False if it couldn't be applied (stale).
  if index notin 0 ..< p.hunks.len or p notin h.proposals: return false
  let k = p.hunks[index]
  if k.status != hsPending: return false
  result = true
  if accept: result = h.applyHunk(p, k)
  else: k.status = hsRejected
  h.refresh()

proc decideAll*(h: AgentHost, p: Proposal, accept: bool): int {.discardable.} =
  ## Accept or reject every pending hunk (bottom up, so rows stay put).
  ## Returns how many were applied or rejected.
  if p notin h.proposals: return 0
  for i in countdown(p.hunks.high, 0):
    let k = p.hunks[i]
    if k.status != hsPending: continue
    if accept:
      if h.applyHunk(p, k): inc result
    else:
      k.status = hsRejected
      inc result
  h.refresh()

proc proposalsFor*(h: AgentHost, d: Document): seq[Proposal] =
  for p in h.proposals:
    if p.doc == d: result.add p

proc hunkAt*(h: AgentHost, d: Document, row: int): (Proposal, int) =
  ## The pending hunk at (or nearest below) `row` in `d`; (nil, -1) if none.
  var best = high(int)
  result = (nil, -1)
  for p in h.proposals:
    if p.doc != d: continue
    for i, k in p.hunks:
      if k.status != hsPending: continue
      let (a, b) = k.oldRange
      let dist = if row >= a and row < max(b, a + 1): 0 elif a >= row: a - row + 1
                 else: high(int) - 1
      if dist < best:
        best = dist
        result = (p, i)

proc pendingCount*(h: AgentHost): int =
  for p in h.proposals:
    for k in p.hunks:
      if k.status == hsPending: inc result

proc makeHunks(d: Document, newLines: seq[string]): seq[ReviewHunk] =
  let old = d.docLines
  for hk in diff(old, newLines, daPatience):
    let k = ReviewHunk(oldLines: old[hk.aStart ..< hk.aEnd],
                       newLines: newLines[hk.bStart ..< hk.bEnd])
    if hk.aStart < hk.aEnd:
      k.first = d.anchor((hk.aStart, 0), stickRight = true)
      k.last = d.anchor((hk.aEnd - 1, d.lineLen(hk.aEnd - 1)), stickRight = false)
    elif hk.aStart < old.len:
      k.first = d.anchor((hk.aStart, 0), stickRight = true)
    else:
      k.first = d.anchor(d.endPos, stickRight = false)
      k.atEnd = true
    result.add k

proc handlePropose(h: AgentHost, id, params: JsonNode): bool =
  ## buffer/propose {doc | path, text, baseVersion?, label?}: the agent's new
  ## text for a whole buffer, shown as hunks to accept or reject. The answer
  ## comes when every hunk is decided.
  if id == nil:
    h.respondError(id, ErrInvalidRequest, "buffer/propose is a request"); return true
  let textN = params{"text"}
  if textN == nil or textN.kind != JString:
    h.respondError(id, ErrInvalidParams, "text: the buffer's new text"); return true
  var ds = h.docById(params{"doc"})
  let path = params{"path"}.getStr
  if ds == nil and params{"doc"} != nil:
    h.respondError(id, ErrUnknownDoc, "no such buffer"); return true
  if ds == nil:
    if path.len == 0:
      h.respondError(id, ErrInvalidParams, "doc or path"); return true
    if isSensitive(path, h.settings.sensitivePaths):
      h.respondError(id, ErrForbidden, "sensitive path: Void doesn't edit it for the agent")
      return true
    let full = absolutePath(expandTilde(path))
    for t in h.ed.tabs:
      if t.doc.path == full or (t.doc.path.len > 0 and sameFile(t.doc.path, full)):
        h.sync()
        ds = h.stateOf(t.doc)
        break
    if ds == nil:
      if not h.ed.idle: return false   # opening a tab mid-command would confuse the user
      if h.openHook == nil:
        h.respondError(id, ErrForbidden, "this editor can't open files for the agent"); return true
      let d = h.openHook(full)
      if d == nil:
        h.respondError(id, ErrInvalidParams, "can't open " & path); return true
      h.sync()
      ds = h.stateOf(d)
      if ds == nil:
        h.respondError(id, ErrInvalidParams, "can't open " & path); return true
  if ds.access == acNone:
    h.respondError(id, ErrForbidden, "buffer text is withheld: " & ds.reason); return true
  let d = ds.doc
  if d.inTransaction: return false     # the user is in the middle of a change
  let base = params{"baseVersion"}
  if base != nil and base.kind == JInt and base.getInt != ds.version:
    h.respondError(id, ErrConflict, "the buffer changed since version " & $base.getInt &
                   ": read it again", %*{"version": ds.version}); return true
  if h.proposals.len >= MaxProposals:
    h.respondError(id, ErrBusy, "too many proposals waiting for the user"); return true
  let newLines = textN.getStr.split('\n')
  inc h.nextProposal
  let p = Proposal(id: h.nextProposal, doc: d, label: params{"label"}.getStr, reqId: id,
                   wasModified: d.modified)
  p.hunks = makeHunks(d, newLines)
  h.proposals.add p
  if p.hunks.len == 0:
    h.finish(p)                         # nothing to change
    return true
  let name = if d.path.len > 0: extractFilename(d.path) else: "[No Name]"
  h.log("info", "proposes " & $p.hunks.len & " change" & (if p.hunks.len == 1: "" else: "s") &
        " to " & name & (if p.label.len > 0: ": " & p.label else: ""))
  if not h.settings.review:
    h.decideAll(p, accept = true)       # review off: applied at once
    return true
  h.ed.notify(h.settings.name & " proposes " & $p.hunks.len & " change" &
              (if p.hunks.len == 1: "" else: "s") & " to " & name &
              " (A accept all, Y accept, r reject, R reject all, S skip, Q quit)")
  if h.onProposal != nil: h.onProposal(p)
  true

proc closeProposals(h: AgentHost, d: Document, reason: string) =
  for p in h.proposals.toSeq:
    if p.doc == d:
      for k in p.hunks:
        if k.status == hsPending: k.status = hsRejected
      h.finish(p, reason)

proc dispatch(h: AgentHost, msg: JsonNode): bool =
  ## Handle a request or notification from the agent. False: it has to wait
  ## until the editor is idle (kept in `deferred`).
  let id = msg{"id"}
  let meth = msg{"method"}.getStr
  let params = if msg{"params"} != nil and msg{"params"}.kind == JObject: msg{"params"}
               else: newJObject()
  let ed = h.ed
  if not h.initialized:
    h.respondError(id, ErrNotReady, "initialize has not finished"); return true
  case meth
  of "void/getState":
    h.sync()
    h.respond(id, h.fullState())
  of "buffer/read":
    h.handleRead(id, params)
  of "buffer/edit":
    return h.handleEdit(id, params)
  of "buffer/propose":
    return h.handlePropose(id, params)
  of "editor/open":
    return h.handleOpen(id, params)
  of "editor/tab":
    return h.handleTab(id, params)
  of "editor/save":
    return h.handleSave(id, params)
  of "editor/term":
    h.handleTerm(id, params)
  of "editor/ex":
    if not h.settings.allowEx:
      h.respondError(id, ErrForbidden, "editor/ex is turned off"); return true
    let cmd = params{"command"}.getStr.strip.strip(trailing = false, chars = {':'})
    if cmd.len == 0:
      h.respondError(id, ErrInvalidParams, "command: an ex command"); return true
    if exName(cmd) in QuitCommands:
      h.respondError(id, ErrForbidden, "the agent can't quit Void"); return true
    if ed.tabs.len == 0:
      h.respondError(id, ErrForbidden, "no buffer is open (use editor/open first)")
      return true
    if not ed.idle: return false
    let res = h.runAsAgent(proc () = ed.runCommand(cmd))
    h.sync()
    h.respond(id, res)
  of "editor/keys":
    if not h.settings.allowKeys:
      h.respondError(id, ErrForbidden, "editor/keys is turned off"); return true
    var keys: seq[string]
    try:
      keys = parseKeys(params{"keys"}.getStr)
    except KeyNameError as e:
      h.respondError(id, ErrInvalidParams, e.msg); return true
    if keys.len == 0:
      h.respondError(id, ErrInvalidParams, "keys: Vim key notation"); return true
    if ed.tabs.len == 0:
      h.respondError(id, ErrForbidden, "no buffer is open (use editor/open first)")
      return true
    if not ed.idle: return false
    let res = h.runAsAgent(proc () =
      for k in keys:
        if ed.running: ed.handleKey(k))
    h.sync()
    h.respond(id, res)
  of "editor/focus":
    let ds = h.docById(params{"doc"})
    if ds == nil: h.respondError(id, ErrUnknownDoc, "no such buffer"); return true
    if not ed.idle: return false
    for i, t in ed.tabs:
      if t.doc == ds.doc:
        ed.goToTab(i)
        break
    h.sync()
    h.respond(id, %*{"activeDoc": ds.id})
  of "editor/notify":
    let text = params{"text"}.getStr
    if text.len > 0:
      ed.notify(h.settings.name & ": " & text,
                if params{"kind"}.getStr == "error": mkError else: mkInfo)
    h.respond(id, newJNull())
  of "agent/output":
    let kind = params{"kind"}.getStr("text")
    let text = params{"text"}.getStr
    if h.transcript.len > 0 and h.transcript[^1].kind == kind and kind in ["text", "thinking"]:
      h.transcript[^1].text.add text       # streamed tokens join the last entry
    else:
      h.log(kind, text)
  of "agent/status":
    h.status = params{"text"}.getStr
  of "agent/confirm":
    if h.confirmId != nil:
      h.respondError(id, ErrBusy, "another question is waiting"); return true
    if id == nil:
      h.respondError(id, ErrInvalidRequest, "agent/confirm is a request"); return true
    h.confirmId = id
    h.question = params{"text"}.getStr("Allow it?")
    h.log("info", "asks: " & h.question)
  of "agent/model":
    h.modelName = params{"name"}.getStr(h.modelName)
    h.modelLocal = params{"local"}.getBool(false)
    if h.hasModel:
      h.log("info", "model: " & h.modelName &
            (if h.modelLocal: " (local)" else: " (not local)"))
    else:
      h.log("info", "model: none (she won't answer until you add one)")
    h.sync()                  # access may change: buffers are re-sent or withheld
    h.respond(id, newJNull())
  else:
    h.respondError(id, ErrMethodNotFound, "unknown method " & meth)
  true

proc drain(h: AgentHost) =
  if h.draining or h.deferred.len == 0: return
  h.draining = true
  try:
    let waiting = move h.deferred
    h.deferred = @[]
    for m in waiting:
      if not h.dispatch(m): h.deferred.add m
  finally:
    h.draining = false

proc flush*(h: AgentHost) =
  ## Call after each key and on the front end's timer: sends what changed and
  ## runs requests that were waiting for the editor to be idle.
  h.refresh()
  h.sync()
  h.drain()

proc handleResponse(h: AgentHost, msg: JsonNode) =
  let idn = msg{"id"}
  if idn.kind != JInt: return
  var meth: string
  if not h.pending.pop(idn.getInt, meth): return
  let err = msg{"error"}
  if err != nil:
    let text = err{"message"}.getStr("error")
    h.log("error", meth & ": " & text)
    if meth == "agent/prompt": h.busy = false
    if meth == "initialize": h.status = "failed: " & text
    return
  let res = msg{"result"}
  case meth
  of "initialize":
    h.agentName = res{"name"}.getStr("agent")
    h.agentVersion = res{"version"}.getStr
    h.modelName = res{"model"}{"name"}.getStr
    h.modelLocal = res{"model"}{"local"}.getBool(false)
    h.initialized = true
    h.status = "ready"
    h.notify("initialized", newJObject())
    if h.hasModel:
      h.log("info", h.agentName & " connected, model " & h.modelName &
            (if h.modelLocal: " (local)" else: " (not local: buffer text withheld" &
             (if h.settings.allowRemote: ", but allow_remote is on)" else: ")")))
    else:
      h.log("info", h.agentName & " connected with no model yet " &
            "(she won't answer until you add one: :arwen model)")
    h.flush()
  of "agent/prompt":
    h.busy = false
    let text = res{"text"}.getStr
    if text.len > 0: h.log("final", text)
  else:
    discard

proc receive*(h: AgentHost, line: string) =
  ## One line the agent printed.
  let s = line.strip
  if s.len == 0: return
  var msg: JsonNode
  try:
    msg = parseJson(s)
  except JsonParsingError, ValueError:
    h.send(%*{"id": newJNull(), "error": {"code": ErrParse, "message": "not JSON"}})
    return
  if msg.kind != JObject:
    h.send(%*{"id": newJNull(), "error": {"code": ErrInvalidRequest, "message": "not an object"}})
    return
  if msg{"method"} == nil:
    if msg{"id"} != nil: h.handleResponse(msg)
    return
  if not h.dispatch(msg):
    if h.deferred.len >= MaxDeferred:
      h.respondError(msg{"id"}, ErrBusy, "too many requests waiting for the editor")
    else:
      h.deferred.add msg

# ------------------------------------------------------------------ the editor side

proc newAgentHost*(ed: Editor, settings = defaultAgentSettings(),
                   root = getCurrentDir()): AgentHost =
  ## Starts the handshake (`initialize` is the first line in `outbox`).
  result = AgentHost(ed: ed, settings: settings, status: "starting")
  discard result.request("initialize", %*{
    "protocolVersion": ProtocolVersion,
    "client": {"name": "void", "version": "0.4.0-dev"},
    "root": root,
    "privacy": {"allowRemote": settings.allowRemote,
                "sensitivePaths": settings.sensitivePaths},
    "capabilities": {"methods": ["void/getState", "buffer/read", "buffer/edit",
                                 "buffer/propose", "editor/open", "editor/tab",
                                 "editor/save", "editor/term", "editor/ex",
                                 "editor/keys", "editor/focus", "editor/notify",
                                 "agent/output", "agent/status", "agent/model",
                                 "agent/confirm"],
                     "keys": settings.allowKeys, "ex": settings.allowEx,
                     "review": settings.review}})

proc prompt*(h: AgentHost, text: string): int =
  ## Ask the agent something; returns the request id (0: not connected).
  ## The context says where the user is; buffer text is the agent's mirror.
  if not h.initialized: return 0
  h.flush()
  var ctx = h.statePayload()
  let ed = h.ed
  if ed.tabs.len > 0:
    let ds = h.stateOf(ed.doc)
    ctx["selection"] = h.selectionJson(withText = ds != nil and ds.access != acNone)
  h.busy = true
  h.log("user", text)
  h.request("agent/prompt", %*{"text": text, "context": ctx})

proc answer*(h: AgentHost, allow: bool) =
  ## The user's answer to `question`.
  if h.confirmId == nil: return
  h.respond(h.confirmId, %*{"allow": allow})
  h.log("info", (if allow: "allowed" else: "declined"))
  h.confirmId = nil
  h.question = ""

const VoiceActions* = ["ptt", "voice-on", "voice-off", "voice-toggle", "wake-on",
                       "wake-off", "wake-toggle", "stop"]

proc voice*(h: AgentHost, action: string): bool {.discardable.} =
  ## Drive the agent's own voice and ears (Arwen's /voice and /listen):
  ## push-to-talk toggle, spoken replies on/off, wake word on/off, stop talking.
  if not h.initialized or action notin VoiceActions: return false
  h.notify("agent/voice", %*{"action": action})
  true

proc cancel*(h: AgentHost) =
  if h.busy: h.notify("agent/cancel", newJObject())

proc shutdown*(h: AgentHost) =
  ## Tell the agent to exit and stop following the buffers.
  for p in h.proposals: p.dropAnchors()
  h.proposals.setLen(0)
  h.notify("exit", newJObject())
  for ds in h.docs: ds.doc.removeListener(ds.listener)
  h.docs.setLen(0)
  h.initialized = false

proc docId*(h: AgentHost, d: Document): int =
  ## The protocol id of a buffer (0: not tracked yet).
  let ds = h.stateOf(d)
  if ds == nil: 0 else: ds.id

## The agent host (Void Agent Protocol) against a fake agent that keeps its
## own mirror of every buffer from void/didOpen + void/didChange, exactly as
## Arwen will. The main property: after any key session (edits, undo, redo,
## substitute, agent edits) the mirror equals the buffer.

import std/[json, options, random, sequtils, strutils, tables, unicode]
import unittest2
import voidcore/[agent, headless]

type Fake = ref object
  mirror: Table[int, seq[string]]
  versions: Table[int, int]
  access: Table[int, string]
  state: JsonNode
  responses: Table[int, JsonNode]
  requests: seq[JsonNode]
  closed: seq[int]
  nextId: int

proc applyEdit(lines: var seq[string], s, t: JsonNode, text: string) =
  let (sr, sc, tr, tc) = (s[0].getInt, s[1].getInt, t[0].getInt, t[1].getInt)
  let head = lines[sr].runeSubStr(0, sc)
  let tail = lines[tr].runeSubStr(tc)
  let repl = (head & text & tail).split('\n')
  lines[sr .. tr] = repl

proc pump(f: Fake, h: AgentHost) =
  let lines = move h.outbox
  h.outbox = @[]
  for line in lines:
    check '\n' notin line
    let m = parseJson(line)
    check m["jsonrpc"].getStr == "2.0"
    if m{"method"} == nil:
      f.responses[m["id"].getInt] = m
      continue
    let p = m["params"]
    case m["method"].getStr
    of "void/didOpen":
      let id = p["doc"]["id"].getInt
      f.versions[id] = p["doc"]["version"].getInt
      f.access[id] = p["doc"]["access"].getStr
      if p{"text"} != nil: f.mirror[id] = p["text"].getStr.split('\n')
      else: f.mirror.del id
    of "void/didChange":
      let id = p["doc"].getInt
      f.versions[id] = p["version"].getInt
      if p{"changes"} != nil:
        for c in p["changes"]:
          f.mirror[id].applyEdit(c["start"], c["end"], c["text"].getStr)
    of "void/didClose":
      f.closed.add p["doc"].getInt
      f.mirror.del p["doc"].getInt
    of "void/state":
      f.state = p
    else:
      f.requests.add m

proc call(f: Fake, h: AgentHost, meth: string, params: JsonNode): int =
  inc f.nextId
  h.receive($(%*{"jsonrpc": "2.0", "id": 1000 + f.nextId, "method": meth, "params": params}))
  f.pump(h)
  1000 + f.nextId

proc answer(f: Fake, h: AgentHost, id: int): JsonNode =
  f.responses.getOrDefault(id)

proc connect(ed: Editor, local = true, settings = defaultAgentSettings()): (AgentHost, Fake) =
  let h = newAgentHost(ed, settings, root = "/tmp/project")
  let f = Fake()
  f.pump(h)
  check f.requests.len == 1 and f.requests[0]["method"].getStr == "initialize"
  let init = f.requests[0]
  check init["params"]["protocolVersion"].getInt == ProtocolVersion
  check init["params"]["root"].getStr == "/tmp/project"
  f.requests.setLen(0)
  h.receive($(%*{"jsonrpc": "2.0", "id": init["id"],
                 "result": {"name": "arwen", "version": "3.0.0",
                            "model": {"name": "qwen36-35b-a3b-heretic", "local": local}}}))
  f.pump(h)
  check h.initialized
  (h, f)

proc lines(d: Document): seq[string] =
  for l in d.lines: result.add l

proc checkMirror(f: Fake, h: AgentHost) =
  for t in h.ed.tabs:
    let id = h.docId(t.doc)
    check id > 0
    if f.access[id] == "full":
      check f.mirror[id] == t.doc.lines

proc keys(ed: Editor, h: AgentHost, f: Fake, notation: string) =
  for k in parseKeys(notation):
    ed.handleKey(k)
    h.flush()
    f.pump(h)

suite "sensitive paths (void.core.state.is_sensitive)":
  test "fnmatch":
    check fnmatch(".env", ".env")
    check fnmatch(".env.local", ".env.*")
    check not fnmatch(".env", ".env.*")
    check fnmatch("server.key", "*.key")
    check fnmatch("my_secret.txt", "*secret*")
    check fnmatch("id_rsa.pub", "id_rsa*")
    check fnmatch("a1", "a[0-9]")
    check not fnmatch("ab", "a[!b]")
    check fnmatch("x[", "x[")
    check fnmatch("é", "?")
  test "isSensitive":
    let pats = defaultSensitivePaths()
    check isSensitive("/home/u/proj/.env", pats)
    check isSensitive("/home/u/proj/.ENV", pats)
    check isSensitive("/x/My_Secret.txt", pats)
    check not isSensitive("/x/main.py", pats)
    check not isSensitive("", pats)
    check isSensitive("/srv/keys/a.txt", ["/srv/keys/*"])
    check not isSensitive("/srv/other/a.txt", ["/srv/keys/*"])

suite "handshake and mirror":
  test "open, state, every edit in order":
    let ed = newHeadless(@["one", "two", "three"], 1, 0)
    let (h, f) = connect(ed)
    check f.mirror.len == 1
    check f.state["mode"].getStr == "normal"
    check f.state["cursor"] == %*[1, 0]
    f.checkMirror(h)
    ed.keys(h, f, "ddpu<C-r>:%s/e/E/g<CR>uOnew<Esc>J")
    f.checkMirror(h)
    check f.versions[1] == h.fullState()["docs"][0]["version"].getInt
    ed.keys(h, f, "vj")
    check f.state["mode"].getStr == "visual"
    check f.state["selection"]["mode"].getStr == "char"

  test "random key sessions keep the mirror exact":
    var rng = initRand(7)
    let pieces = ["x", "dd", "p", "P", "u", "<C-r>", "ofoo bar<Esc>", "J", ">>", "<<",
                  "ciwZé<Esc>", "yyp", ":%s/o/0/g<CR>", ":s/a/<CR>", "w", "j", "k", "G", "gg",
                  "Ahi<CR>there<Esc>", "3x", "dw", ".", "~", "vjd", "<C-v>jlx", "rq",
                  "i中<Esc>", ":2,3d<CR>", "xu"]
    for session in 0 ..< 40:
      let ed = newHeadless(@["alpha beta", "  gamma", "delta épsilon", "", "zeta"], 0, 0)
      let (h, f) = connect(ed)
      for step in 0 ..< 60:
        ed.keys(h, f, pieces[rng.rand(pieces.high)])
        if ed.mode != emNormal: ed.keys(h, f, "<Esc>")
      f.checkMirror(h)
      h.shutdown()
      ed.close()

  test "a second tab opens, closing it closes":
    let ed = newHeadless(@["a"], 0, 0)
    let (h, f) = connect(ed)
    ed.addTab(newTab(@["b1", "b2"], path = "/p/b.txt"))
    h.flush(); f.pump(h)
    check f.mirror.len == 2
    check f.state["activeDoc"].getInt == 2
    ed.tabs[1].close()
    ed.tabs.delete(1)
    ed.activeIndex = 0
    h.flush(); f.pump(h)
    check f.closed == @[2]

suite "agent requests":
  test "buffer/read":
    let ed = newHeadless(@["l0", "l1", "l2", "l3"], 0, 0)
    let (h, f) = connect(ed)
    let r = f.answer(h, f.call(h, "buffer/read", %*{"doc": 1, "start": 1, "end": 3}))
    check r["result"]["lines"] == %*["l1", "l2"]
    check r["result"]["total"].getInt == 4
    check f.answer(h, f.call(h, "buffer/read", %*{"doc": 9}))["error"]["code"].getInt == ErrUnknownDoc

  test "buffer/edit is one agent undo step":
    let ed = newHeadless(@["def f():", "    return 1", "x = f()"], 2, 0)
    let (h, f) = connect(ed)
    let r = f.answer(h, f.call(h, "buffer/edit", %*{"doc": 1, "baseVersion": 0, "label": "fix", "edits": [
      {"start": [1, 11], "end": [1, 12], "text": "2"},
      {"start": [0, 6], "end": [0, 6], "text": "n"}]}))
    check r["result"]["version"].getInt == 2
    check ed.doc.lines == @["def f(n):", "    return 2", "x = f()"]
    check ed.doc.current.origin == "agent:arwen"
    check ed.lastMessage == "arwen: fix"
    f.checkMirror(h)
    ed.keys(h, f, "u")
    check ed.doc.lines == @["def f():", "    return 1", "x = f()"]
    f.checkMirror(h)

  test "stale edits are rebased over the user's, overlapping ones refused":
    let ed = newHeadless(@["a", "b", "c", "d"], 0, 0)
    let (h, f) = connect(ed)
    ed.keys(h, f, "Otop<Esc>")           # user adds a line above while the agent thinks
    var r = f.answer(h, f.call(h, "buffer/edit", %*{"doc": 1, "baseVersion": 0,
      "edits": [{"start": [2, 0], "end": [2, 1], "text": "C"}]}))
    check r{"result"} != nil
    check ed.doc.lines == @["top", "a", "b", "C", "d"]
    ed.keys(h, f, "Gx")                  # user deletes the "d"
    r = f.answer(h, f.call(h, "buffer/edit", %*{"doc": 1, "baseVersion": 0,
      "edits": [{"start": [3, 0], "end": [3, 1], "text": "D"}]}))
    check r["error"]["code"].getInt == ErrConflict
    check ed.doc.lines == @["top", "a", "b", "C", ""]
    f.checkMirror(h)

  test "bad edits":
    let ed = newHeadless(@["abc"], 0, 0)
    let (h, f) = connect(ed)
    proc code(e: JsonNode): int = f.answer(h, f.call(h, "buffer/edit", e))["error"]["code"].getInt
    check code(%*{"doc": 1, "baseVersion": 5, "edits": [{"start": [0, 0], "text": ""}]}) == ErrInvalidParams
    check code(%*{"doc": 1, "baseVersion": 0, "edits": [{"start": [0, 9], "text": "x"}]}) == ErrInvalidParams
    check code(%*{"doc": 1, "baseVersion": 0, "edits": [{"start": [0, 0], "end": [0, 2], "text": ""},
                                                       {"start": [0, 1], "end": [0, 3], "text": ""}]}) == ErrInvalidParams
    check code(%*{"doc": 1, "baseVersion": 0, "edits": []}) == ErrInvalidParams
    check ed.doc.lines == @["abc"]

  test "requests wait while the user is typing":
    let ed = newHeadless(@["hello"], 0, 5)
    let (h, f) = connect(ed)
    ed.keys(h, f, "a world")
    let id = f.call(h, "buffer/edit", %*{"doc": 1, "baseVersion": 0,
                                         "edits": [{"start": [0, 0], "end": [0, 1], "text": "H"}]})
    check f.answer(h, id) == nil         # deferred: the insert step is open
    ed.keys(h, f, "<Esc>")
    check f.answer(h, id){"result"} != nil
    check ed.doc.lines == @["Hello world"]
    ed.keys(h, f, "u")                   # the agent's step goes first, then the user's
    check ed.doc.lines == @["hello world"]
    ed.keys(h, f, "u")
    check ed.doc.lines == @["hello"]
    f.checkMirror(h)

  test "editor/ex and editor/keys run as one agent step; quitting is refused":
    let ed = newHeadless(@["foo foo", "bar"], 0, 0)
    let (h, f) = connect(ed)
    var r = f.answer(h, f.call(h, "editor/ex", %*{"command": ":%s/foo/baz/g"}))
    check r["result"]["mode"].getStr == "normal"
    check ed.doc.lines == @["baz baz", "bar"]
    check ed.doc.current.origin == "agent:arwen"
    r = f.answer(h, f.call(h, "editor/keys", %*{"keys": "jA!<CR>more"}))   # no <Esc>: closed for it
    check r["result"]["mode"].getStr == "normal"
    check ed.doc.lines == @["baz baz", "bar!", "more"]
    ed.keys(h, f, "u")
    check ed.doc.lines == @["baz baz", "bar"]
    check f.answer(h, f.call(h, "editor/ex", %*{"command": "qa!"}))["error"]["code"].getInt == ErrForbidden
    r = f.answer(h, f.call(h, "editor/keys", %*{"keys": ":q!<CR>"}))
    check r["result"]["quitBlocked"].getBool
    check ed.running
    r = f.answer(h, f.call(h, "editor/ex", %*{"command": "messages"}))
    check r["result"]{"pager"} != nil
    check ed.pager.isNone
    check f.answer(h, f.call(h, "editor/keys", %*{"keys": "<Bogus>"}))["error"]["code"].getInt == ErrInvalidParams
    f.checkMirror(h)

  test "settings can turn keys and ex off":
    var s = defaultAgentSettings()
    s.allowKeys = false
    s.allowEx = false
    let ed = newHeadless(@["a"], 0, 0)
    let (h, f) = connect(ed, settings = s)
    check f.answer(h, f.call(h, "editor/keys", %*{"keys": "x"}))["error"]["code"].getInt == ErrForbidden
    check f.answer(h, f.call(h, "editor/ex", %*{"command": "d"}))["error"]["code"].getInt == ErrForbidden
    check ed.doc.lines == @["a"]

  test "requests before the handshake are refused":
    let ed = newHeadless(@["a"], 0, 0)
    let h = newAgentHost(ed)
    let f = Fake()
    f.pump(h)
    check f.answer(h, f.call(h, "buffer/read", %*{"doc": 1}))["error"]["code"].getInt == ErrNotReady
    h.receive("not json")
    check parseJson(h.outbox[^1])["error"]["code"].getInt == ErrParse

suite "privacy":
  test "a sensitive file's text never goes out":
    let ed = newHeadless(@["API_KEY=hunter2"], 0, 0)
    ed.doc.path = "/p/.env"
    let (h, f) = connect(ed)
    check f.access[1] == "none"
    check 1 notin f.mirror
    ed.keys(h, f, "xx")
    for line in h.outbox: check "hunter2" notin line
    check f.answer(h, f.call(h, "buffer/read", %*{"doc": 1}))["error"]["code"].getInt == ErrForbidden
    check f.answer(h, f.call(h, "buffer/edit", %*{"doc": 1, "baseVersion": 0,
      "edits": [{"start": [0, 0], "text": "x"}]}))["error"]["code"].getInt == ErrForbidden

  test "a model that isn't local gets no buffer text unless allowed":
    let ed = newHeadless(@["private code"], 0, 0)
    let h = newAgentHost(ed)
    let f = Fake()
    var sent: seq[string]
    f.pump(h)
    h.receive($(%*{"jsonrpc": "2.0", "id": 1, "result": {"name": "arwen",
                   "model": {"name": "router/x", "local": false}}}))
    sent.add h.outbox
    f.pump(h)
    check f.access[1] == "none"
    ed.keys(h, f, "x")
    sent.add h.outbox
    discard f.call(h, "editor/keys", %*{"keys": "vy"})
    discard f.call(h, "void/getState", newJObject())
    discard h.prompt("what is this?")
    sent.add h.outbox
    f.pump(h)
    for line in sent: check "rivate" notin line
    discard f.call(h, "agent/model", %*{"name": "qwen", "local": true})
    check f.access[1] == "full"
    check f.mirror[1] == @["rivate code"]

  test "the agent doesn't say: treated as not local":
    let ed = newHeadless(@["secret sauce"], 0, 0)
    let h = newAgentHost(ed)
    let f = Fake()
    f.pump(h)
    h.receive($(%*{"jsonrpc": "2.0", "id": 1, "result": {"name": "x"}}))
    f.pump(h)
    check f.access[1] == "none"

  test "no model: initialized, but she gets no buffer text":
    let ed = newHeadless(@["secret sauce"], 0, 0)
    let h = newAgentHost(ed)
    let f = Fake()
    f.pump(h)
    h.receive($(%*{"jsonrpc": "2.0", "id": 1, "result": {"name": "arwen",
                   "model": {"name": "", "local": false}}}))
    f.pump(h)
    check h.initialized and not h.hasModel
    check f.access[1] == "none"
    check f.mirror.getOrDefault(1).len == 0
    check "no model" in h.transcript[^1].text

  test "a model appearing later starts the mirror; one going away stops it":
    let ed = newHeadless(@["secret sauce"], 0, 0)
    let (h, f) = connect(ed, local = true)
    check h.hasModel and f.access[1] == "full"
    discard f.call(h, "agent/model", %*{"name": "", "local": false})
    check not h.hasModel and f.access[1] == "none"
    check f.mirror.getOrDefault(1).len == 0
    discard f.call(h, "agent/model", %*{"name": "m", "local": true})
    check h.hasModel and f.access[1] == "full"

suite "prompts":
  test "prompt, streamed output, final answer, cancel":
    let ed = newHeadless(@["one", "two"], 0, 0)
    let (h, f) = connect(ed)
    ed.keys(h, f, "vj")
    let id = h.prompt("explain this")
    f.pump(h)
    check h.busy
    let req = f.requests[^1]
    check req["method"].getStr == "agent/prompt"
    check req["params"]["text"].getStr == "explain this"
    check req["params"]["context"]["selection"]["text"].getStr == "one\nt"
    discard f.call(h, "agent/output", %*{"kind": "text", "text": "It is "})
    discard f.call(h, "agent/output", %*{"kind": "text", "text": "a list."})
    discard f.call(h, "agent/output", %*{"kind": "tool", "text": "buffer/read"})
    discard f.call(h, "agent/status", %*{"text": "thinking"})
    check h.status == "thinking"
    h.cancel()
    f.pump(h)
    check f.requests[^1]["method"].getStr == "agent/cancel"
    h.receive($(%*{"jsonrpc": "2.0", "id": id, "result": {"text": "It is a list."}}))
    check not h.busy
    let kinds = h.transcript.mapIt(it.kind)
    check kinds[^4 .. ^1] == @["user", "text", "tool", "final"]
    check h.transcript[^3].text == "It is a list."

  test "agent/confirm waits for the user's answer":
    let ed = newHeadless(@["a"], 0, 0)
    let (h, f) = connect(ed)
    let id = f.call(h, "agent/confirm", %*{"text": "Run rm -rf build/?"})
    check h.question == "Run rm -rf build/?"
    check f.answer(h, id) == nil
    check f.answer(h, f.call(h, "agent/confirm", %*{"text": "again"}))["error"]["code"].getInt == ErrBusy
    h.answer(false)
    f.pump(h)
    check f.answer(h, id)["result"]["allow"].getBool == false
    check h.question == ""

suite "editor control (open / tab / save / term)":
  proc addNewTab(ed: Editor, path: string, lines = @["from disk"]): Document =
    let t = newTab(lines, path = path)
    ed.addTab(t)
    t.doc

  test "editor/open opens a file in a new tab and void/state lists the tabs":
    let ed = newHeadless(@["a"], 0, 0)
    let (h, f) = connect(ed)
    h.openHook = proc (path: string): Document =
      for i, t in ed.tabs:
        if t.doc.path == path:
          ed.goToTab(i)
          return t.doc
      ed.addNewTab(path)
    h.openNewHook = proc (path: string): Document =
      if path.len == 0: ed.addNewTab("", @[""]) else: ed.addNewTab(path)
    var r = f.answer(h, f.call(h, "editor/open", %*{"path": "/tmp/project/x.py", "newTab": true}))
    check r{"result"} != nil
    check r["result"]["opened"].getBool
    check ed.tabs.len == 2 and ed.doc.path == "/tmp/project/x.py"
    check r["result"]["doc"]["path"].getStr == "/tmp/project/x.py"
    check f.state["tabs"].len == 2
    check f.state["activeTab"].getInt == 1
    check f.state["pending"].getInt == 0
    # an existing file is switched to, not opened twice
    r = f.answer(h, f.call(h, "editor/open", %*{"path": "/tmp/project/x.py"}))
    check not r["result"]["opened"].getBool and ed.tabs.len == 2
    # no path: a blank tab
    r = f.answer(h, f.call(h, "editor/open", %*{"newTab": true}))
    check r["result"]["opened"].getBool and ed.tabs.len == 3 and ed.doc.path == ""
    check f.answer(h, f.call(h, "editor/open", %*{"path": "/tmp/project/.env"}))[
      "error"]["code"].getInt == ErrForbidden

  test "editor/tab next, prev, select and close":
    let ed = newHeadless(@["a"], 0, 0)
    let (h, f) = connect(ed)
    h.openNewHook = proc (path: string): Document = ed.addNewTab(path)
    h.closeHook = proc (index: int, force: bool): (bool, string) =
      if ed.tabs[index].doc.modified and not force: return (false, "unsaved changes")
      ed.closeTab(index)
      (true, "")
    discard f.call(h, "editor/tab", %*{"action": "new", "path": "/tmp/project/b.py"})
    check ed.tabs.len == 2
    var r = f.answer(h, f.call(h, "editor/tab", %*{"action": "prev"}))
    check r["result"]["ok"].getBool and ed.activeIndex == 0
    r = f.answer(h, f.call(h, "editor/tab", %*{"action": "next"}))
    check r["result"]["ok"].getBool and ed.activeIndex == 1
    r = f.answer(h, f.call(h, "editor/tab", %*{"action": "select", "path": "/tmp/project/b.py"}))
    check r["result"]["ok"].getBool and ed.activeIndex == 1
    r = f.answer(h, f.call(h, "editor/tab", %*{"action": "select", "index": 0}))
    check r["result"]["ok"].getBool and ed.activeIndex == 0
    r = f.answer(h, f.call(h, "editor/tab", %*{"action": "select", "index": 9}))
    check not r["result"]["ok"].getBool and r["result"]["note"].getStr.len > 0
    r = f.answer(h, f.call(h, "editor/tab", %*{"action": "close", "force": true}))
    check r["result"]["ok"].getBool and ed.tabs.len == 1

  test "editor/save writes a buffer, and saves as a new path":
    let ed = newHeadless(@["a"], 0, 0)
    let (h, f) = connect(ed)
    var saved: seq[string]
    h.saveHook = proc (d: Document): bool =
      saved.add(d.path)
      true
    h.saveAsHook = proc (d: Document, path: string, force: bool): bool =
      saved.add(path)
      d.path = path
      true
    var r = f.answer(h, f.call(h, "editor/save", %*{}))
    check r["result"]["saved"].getBool and saved == @[""]
    r = f.answer(h, f.call(h, "editor/save", %*{"path": "/tmp/project/b.py"}))
    check r["result"]["saved"].getBool and saved[^1] == "/tmp/project/b.py"
    check r["result"]["doc"]["path"].getStr == "/tmp/project/b.py"
    check f.answer(h, f.call(h, "editor/save", %*{"doc": 99}))["error"]["code"].getInt == ErrUnknownDoc
    check f.answer(h, f.call(h, "editor/save", %*{"path": "/tmp/project/.env"}))[
      "error"]["code"].getInt == ErrForbidden

  test "editor/term asks the front end":
    let ed = newHeadless(@["a"], 0, 0)
    let (h, f) = connect(ed)
    var actions: seq[string]
    h.termHook = proc (action: string): string =
      actions.add(action)
      ""
    let r = f.answer(h, f.call(h, "editor/term", %*{"action": "show"}))
    check r["result"]["ok"].getBool
    check actions == @["show"]

  test "with no buffer open the editor requests are refused (no crash)":
    let ed = newEditor()                 # the splash screen: no tabs
    let (h, f) = connect(ed)
    check f.state["tabs"].len == 0
    check f.state["activeDoc"] == newJNull()
    check f.answer(h, f.call(h, "editor/ex", %*{"command": "w"}))[
      "error"]["code"].getInt == ErrForbidden
    check f.answer(h, f.call(h, "editor/keys", %*{"keys": "x"}))[
      "error"]["code"].getInt == ErrForbidden
    check f.answer(h, f.call(h, "editor/save", %*{}))["error"]["code"].getInt == ErrUnknownDoc

suite "review (buffer/propose, accept / reject)":
  proc propose(f: Fake, h: AgentHost, doc: int, text: string, base = -1): int =
    var p = %*{"doc": doc, "text": text, "label": "test"}
    if base >= 0: p["baseVersion"] = %base
    f.call(h, "buffer/propose", p)

  test "hunks wait; accept and reject each; the answer comes at the end":
    let ed = newHeadless(@["a", "b", "c", "d", "e"])
    let (h, f) = connect(ed)
    let id = h.docId(ed.doc)
    let req = f.propose(h, id, "a\nB\nc\nd\ne\nf", base = f.versions[id])
    check f.answer(h, req) == nil                 # waiting for the user
    check h.proposals.len == 1 and h.proposals[0].hunks.len == 2
    check ed.doc.lines == @["a", "b", "c", "d", "e"]   # nothing applied yet
    let p = h.proposals[0]
    check h.decide(p, 0, accept = true)
    check ed.doc.lines == @["a", "B", "c", "d", "e"]
    check ed.doc.current.origin == "agent:arwen"
    f.pump(h)
    check f.answer(h, req) == nil
    check h.decide(p, 1, accept = false)
    f.pump(h)
    let res = f.answer(h, req)
    check res != nil
    check res["result"]["accepted"].getInt == 1 and res["result"]["rejected"].getInt == 1
    check h.proposals.len == 0
    check ed.doc.lines == @["a", "B", "c", "d", "e"]
    ed.keys(h, f, "u")
    check ed.doc.lines == @["a", "b", "c", "d", "e"]   # one undo step per accepted hunk
    f.checkMirror(h)
    check ed.doc.anchorCount == 0                      # anchors are dropped

  test "hunks follow the user's edits; a changed hunk goes stale":
    let ed = newHeadless(@["one", "two", "three", "four"])
    let (h, f) = connect(ed)
    let id = h.docId(ed.doc)
    let req = f.propose(h, id, "one\nTWO\nthree\nFOUR")
    let p = h.proposals[0]
    ed.keys(h, f, "ggOnew<Esc>")                   # a line above both hunks
    check p.hunks[0].oldRange == (2, 3)
    ed.keys(h, f, "Gciwchanged<Esc>")              # the user rewrites "four"
    check p.hunks[1].status == hsStale
    check h.decide(p, 0, accept = true)
    check ed.doc.lines == @["new", "one", "TWO", "three", "changed"]
    f.pump(h)
    let res = f.answer(h, req)
    check res["result"]["accepted"].getInt == 1 and res["result"]["stale"].getInt == 1

  test "accept all, insertions at the start and the end, deleting lines":
    for (before, after) in [(@["x"], "a\nx\nz"), (@["a", "b", "c"], "b"),
                            (@["a", "b"], ""), (@[""], "new\ntext"),
                            (@["keep", "drop1", "drop2"], "keep"),
                            (@["1", "2", "3", "4", "5", "6"], "0\n1\n3\n4\nx\n6\n7")]:
      let ed = newHeadless(before)
      let (h, f) = connect(ed)
      let req = f.propose(h, h.docId(ed.doc), after)
      if h.proposals.len > 0:
        check h.decideAll(h.proposals[0], accept = true) > 0
      check ed.doc.lines == after.split('\n')
      f.pump(h)
      check f.answer(h, req)["result"] != nil
      f.checkMirror(h)

  test "reject all leaves the buffer alone; identical text answers at once":
    let ed = newHeadless(@["a", "b"])
    let (h, f) = connect(ed)
    let id = h.docId(ed.doc)
    let same = f.propose(h, id, "a\nb")
    check f.answer(h, same)["result"]["hunks"].len == 0
    discard f.propose(h, id, "x\ny\nz")
    h.decideAll(h.proposals[0], accept = false)
    check ed.doc.lines == @["a", "b"] and not ed.doc.modified

  test "a stale baseVersion is refused; a path opens through the hook; sensitive refused":
    let ed = newHeadless(@["a"])
    let (h, f) = connect(ed)
    let id = h.docId(ed.doc)
    ed.keys(h, f, "x")
    let old = f.call(h, "buffer/propose", %*{"doc": id, "text": "q", "baseVersion": 0})
    check f.answer(h, old)["error"]["code"].getInt == ErrConflict
    var opened: seq[string]
    h.openHook = proc (path: string): Document =
      opened.add path
      let t = newTab(@["from disk"], path = path)
      ed.addTab(t)
      t.doc
    let r = f.call(h, "buffer/propose", %*{"path": "/tmp/project/new.py", "text": "from disk\nmore"})
    check opened == @["/tmp/project/new.py"]
    check h.proposals.len == 1 and h.proposals[0].doc.path == "/tmp/project/new.py"
    check f.answer(h, r) == nil
    let s = f.call(h, "buffer/propose", %*{"path": "/tmp/project/.env", "text": "SECRET=1"})
    check f.answer(h, s)["error"]["code"].getInt == ErrForbidden
    check opened.len == 1

  test "save after review only when the user had nothing unsaved; closing answers":
    let ed = newHeadless(@["a"])
    let (h, f) = connect(ed)
    var saves = 0
    h.saveHook = proc (d: Document): bool =
      inc saves
      d.markSaved()
      true
    let id = h.docId(ed.doc)
    let r1 = f.propose(h, id, "b")
    h.decideAll(h.proposals[0], accept = true)
    f.pump(h)
    check saves == 1 and f.answer(h, r1)["result"]["saved"].getBool
    ed.keys(h, f, "x")                              # unsaved user change
    discard f.propose(h, id, "c")
    h.decideAll(h.proposals[0], accept = true)
    check saves == 1                                # not written behind the user's back
    let t2 = newTab(@["z"])
    ed.addTab(t2)
    h.flush()
    f.pump(h)
    let r3 = f.propose(h, h.docId(t2.doc), "zz")
    ed.closeTab(1)
    h.flush()
    f.pump(h)
    check f.answer(h, r3)["result"]["closed"].getStr.len > 0

  test "review off applies at once; voice actions are sent":
    var st = defaultAgentSettings()
    st.review = false
    let ed = newHeadless(@["a"])
    let (h, f) = connect(ed, settings = st)
    let r = f.propose(h, h.docId(ed.doc), "b")
    check ed.doc.lines == @["b"]
    check f.answer(h, r)["result"]["accepted"].getInt == 1
    check h.voice("ptt") and not h.voice("bogus")
    f.pump(h)
    check f.requests[^1]["method"].getStr == "agent/voice"
    check f.requests[^1]["params"]["action"].getStr == "ptt"

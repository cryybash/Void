## The Editor: modes, keys, registers, search, the pending operator/count and
## the record for `.`, with no UI.
##
## A port of the key-handling half of `void/modes/editor.py` (the spec):
## normal, insert, visual (char/line/block), the `:` command line and the
## `/` `?` search prompt, counts, registers, operators, text objects, `.`,
## undo/redo, substitute (`:s`, `/find/repl/g`, confirm) and ranged ex
## commands. Keys come in through `handleKey`; nothing here draws or reads
## the terminal, so the headless conformance runner and the tests drive the
## same code the front end will.
##
## Left to the front end (P6), as hooks or not at all:
## * files, tabs' file names, the crash journal, persistent undo, external
##   change checks: ex commands the editor doesn't know go to `exHook`
##   (`:w`, `:e`, `:saveas`, `:recover`...); without one they are errors;
## * the inline terminal (Ctrl-T) and the file finder (Ctrl-F): unbound here;
## * the system clipboard: `Registers.clipboard`;
## * bracketed paste arrives as one key made with `keymap.pasteKey`.
##
## Differences from Python: a count is ASCII digits only (Python took any
## Unicode digit and then crashed in `int()`; fixed there too).

import std/[options, sequtils, strutils, tables, unicode]
import ./document, ./chars, ./view, ./motions, ./textobjects, ./search, ./keymap,
       ./operators, ./excmd

export document, view, keymap, operators

type
  EditorMode* = enum
    emNormal = "normal", emInsert = "insert", emVisual = "visual",
    emVisualLine = "visual-line", emVisualBlock = "visual-block",
    emCommand = "command", emSearch = "search"

  EditorSettings* = object
    autoIndent*, autoPair*, incsearch*: bool
    indentWidth*: int
    ignorecase*, smartcase*: bool
    maxUndo*: int
    clipboard*: string     ## "off", "yank", "all"
    osc52*: bool

  Tab* = ref object
    ## A tab shows one document through one view.
    doc*: Document
    view*: View
    ui*: RootRef             ## the front end's own data (file state, highlighter...)

  PendingOp = object
    name: string
    keys: seq[string]
    count: int              ## 0 = none typed

  VisualSize = object
    ## The size of a visual area, for repeating an operator with `.`.
    mode: SelMode
    lines: int
    cols: int               ## -1: to the end of the line (after `$`)

  Change = object
    count: string
    keys: seq[string]
    visual: Option[VisualSize]

  MessageKind* = enum mkInfo = "info", mkError = "error"

  ExHook* = proc (ed: Editor, cmd: string): bool {.closure.}
    ## Runs an ex command the editor doesn't know; false: not handled.

  Editor* = ref object
    tabs*: seq[Tab]
    activeIndex*: int
    mode*: EditorMode
    settings*: EditorSettings
    indentStr: string
    registers*: Registers
    lastEx*: string          ## last ex command, for the ": register
    search*: SearchState
    searchPreview*: Option[Pattern]   ## pattern being typed (incremental highlight)
    keymaps*: Keymaps
    operatorTable: Table[string, Operator]
    running*: bool
    cmdline*: string         ## text typed after ':' or '/'
    pager*: Option[seq[(MessageKind, string)]]  ## lines shown until a key is pressed
    messages*: seq[(MessageKind, string)]       ## every message, oldest first
    exHook*: ExHook
    onEnterTab*: proc (ed: Editor) {.closure.}   ## after switching to another tab
    searchForward*: bool
    visualMarks*: Table[string, int]   ## '< and '> rows of the last visual area
    insSeq: seq[string]      ## insert-mode keys that may start a mapping (jk)
    insStart: Option[Pos]
    searchOrigin: Option[(Pos, int)]
    lastSub: Option[(string, string)]
    searchOp: Option[(PendingOp, int, bool)]
    # normal-mode command being typed
    seqKeys: seq[string]
    count: string
    op: Option[PendingOp]
    charWait: Option[(string, string)]   ## (kind, name) waiting for a character
    charArg: string
    reg: string              ## "x typed for this command ("" = none)
    regWait: bool
    lastFind*: Option[(string, string)]  ## (motion name, char) of the last f/t/F/T
    autoIndentAt: Option[(int, string)]  ## indent o / O / <CR> inserted
    aiPrev: Option[(int, string)]
    insertDoc: Document      ## undo step left open while in insert mode
    # recording for "."
    recOn: bool
    rec: seq[string]
    recDoc: Document
    recRev: int
    recVisual: Option[VisualSize]
    lastChange: Option[Change]
    replaying: bool

  CommandProc = proc (ed: Editor, count: int, explicit: bool) {.nimcall.}

const
  VisualModes = {emVisual, emVisualLine, emVisualBlock}
  CharMotions = ["find_char_forward", "find_char_backward", "till_char_forward",
                 "till_char_backward"]
  CharCommands = ["replace_char"]
  RegOneMotions = ["match_pair", "search_next", "search_prev", "search_word_forward",
                   "search_word_backward", "search_text_forward", "search_text_backward"]
  ExCommands = [("write", "w"), ("write_force", "w!"), ("quit", "q"), ("quit_force", "q!"),
                ("quit_all", "qa"), ("quit_all_force", "qa!"), ("write_quit", "wq"),
                ("write_all", "wa"), ("write_quit_all", "wqa"), ("reload", "e"),
                ("check_files", "checktime")]
  AutoPairs = [("(", ")"), ("[", "]"), ("{", "}"), ("\"", "\""), ("'", "'")]
  FocusIn* = "KEY_FOCUS_IN"
  FocusOut* = "KEY_FOCUS_OUT"

var commands: Table[string, CommandProc]   # filled at the end of the module
var noUndoStep: seq[string]

func defaultSettings*(): EditorSettings =
  EditorSettings(autoIndent: true, autoPair: true, incsearch: true, indentWidth: 4,
                 maxUndo: 1000, clipboard: "off")

func modeFor(s: SelMode): EditorMode =
  case s
  of smLine: emVisualLine
  of smBlock: emVisualBlock
  else: emVisual

# -- small helpers ----------------------------------------------------------------

func isOneChar(k: string): bool {.inline.} =
  ## Python's `len(k) == 1` for a key string.
  k.len > 0 and runeLenAt(k, 0) == k.len

proc isText*(k: string): bool =
  ## Keys that insert themselves: printable characters, Tab and pastes.
  if isPaste(k): return true
  k.isOneChar and (k == "\t" or k.runeAt(0).isPyPrintable)

func isCharArg(k: string): bool = k.isOneChar and k != "\x1b" and not isPaste(k)

proc pairOf(k: string): string =
  for (a, b) in AutoPairs:
    if a == k: return b

proc isCloser(k: string): bool =
  for (_, b) in AutoPairs:
    if b == k: return true

proc isWordChar(ch: string): bool =
  ch.len > 0 and ch.runeAt(0).isPyAlnum or ch == "_"

proc charAt(line: string, col: int): string =
  ## Python's `line[col]` for 0 <= col < len, else "".
  if col < 0: return ""
  line.runeSlice(col, col + 1)

func pyIsSpace(s: string): bool =
  ## Python's `s.isspace()`: non-empty and all whitespace.
  if s.len == 0: return false
  for r in s.runes:
    if not r.isPySpace: return false
  true

proc pyRstrip(s: string): string =
  let rs = s.toRunes
  var b = rs.len
  while b > 0 and rs[b - 1].isPySpace: dec b
  $rs[0 ..< b]

proc indentForNewLine(ed: Editor, line: string): string =
  ## Indentation for a line after `line`: same indent, one more after ':'.
  result = line.runeSlice(0, firstNonBlank(line))
  if pyRstrip(line).endsWith(":"):
    result.add ed.indentStr

proc plural(n: int, word: string, many = ""): string =
  $n & " " & (if n == 1: word elif many.len > 0: many else: word & "s")

# -- messages ---------------------------------------------------------------------

const MaxHistory* = 200   ## messages kept for :messages

proc notify*(ed: Editor, text: string, kind = mkInfo) =
  ed.messages.add (kind, text)
  if ed.messages.len > MaxHistory:
    ed.messages.delete(0)

proc error*(ed: Editor, text: string) = ed.notify(text, mkError)

proc lastMessage*(ed: Editor): string =
  if ed.messages.len > 0: ed.messages[^1][1] else: ""

# -- tabs -------------------------------------------------------------------------

proc newTab*(d: Document): Tab =
  Tab(doc: d, view: newView(d))

proc newTab*(lines: openArray[string], path = "", maxUndo = 1000): Tab =
  newTab(newDocument(if lines.len > 0: @lines else: @[""], path = path, maxUndo = maxUndo))

proc close*(t: Tab) = t.view.close()

func activeTab*(ed: Editor): Tab =
  if ed.tabs.len > 0: ed.tabs[ed.activeIndex] else: nil

func doc*(ed: Editor): Document {.inline.} = ed.tabs[ed.activeIndex].doc
func view*(ed: Editor): View {.inline.} = ed.tabs[ed.activeIndex].view
func cursor*(ed: Editor): Cursor {.inline.} = ed.tabs[ed.activeIndex].view.cursor

proc resetPending(ed: Editor)
proc finishInsert(ed: Editor)

proc addTab*(ed: Editor, t: Tab) =
  ed.tabs.add t
  ed.activeIndex = ed.tabs.high

proc leaveTab(ed: Editor) =
  if ed.tabs.len > 0:
    ed.view.selection.reset()
  if ed.mode != emNormal:
    ed.finishInsert()
    ed.mode = emNormal

proc enteredTab(ed: Editor) =
  ed.search.reset()
  ed.resetPending()
  if ed.onEnterTab != nil: ed.onEnterTab(ed)

proc goToTab*(ed: Editor, index: int) =
  if index in 0 ..< ed.tabs.len and index != ed.activeIndex:
    ed.leaveTab()
    ed.activeIndex = index
    ed.enteredTab()

proc openTab*(ed: Editor, t: Tab) =
  ## Add a tab and switch to it (what opening a file does).
  if ed.tabs.len > 0: ed.leaveTab()
  ed.addTab(t)
  ed.enteredTab()

proc closeTab*(ed: Editor, index: int) =
  ## Remove a tab (the caller checked it may go). The last tab can't be closed.
  if index notin 0 ..< ed.tabs.len or ed.tabs.len <= 1: return
  let active = index == ed.activeIndex
  if active: ed.leaveTab()
  ed.tabs[index].close()
  ed.tabs.delete(index)
  if index < ed.activeIndex or ed.activeIndex >= ed.tabs.len:
    ed.activeIndex = max(0, ed.activeIndex - 1)
  if active: ed.enteredTab()

proc nextTab*(ed: Editor) =
  if ed.tabs.len > 1: ed.goToTab((ed.activeIndex + 1) mod ed.tabs.len)

proc prevTab*(ed: Editor) =
  if ed.tabs.len > 1: ed.goToTab((ed.activeIndex - 1 + ed.tabs.len) mod ed.tabs.len)

proc modified*(ed: Editor): bool = ed.tabs.len > 0 and ed.doc.modified

func idle*(ed: Editor): bool =
  ## Normal mode with nothing half typed (no count, operator, register,
  ## pending key or pager): a whole command can run without mixing with the
  ## user's keys. The agent host waits for this before driving the editor.
  ed.mode == emNormal and ed.seqKeys.len == 0 and ed.count.len == 0 and
    ed.op.isNone and ed.charWait.isNone and ed.reg.len == 0 and not ed.regWait and
    ed.pager.isNone

# -- construction -----------------------------------------------------------------

proc newEditor*(settings = defaultSettings()): Editor =
  let ed = Editor(mode: emNormal, settings: settings, running: true, searchForward: true,
                  keymaps: defaultKeymaps())
  ed.indentStr = spaces(settings.indentWidth)
  ed.registers = newRegisters(clipboardMode = settings.clipboard, osc52 = settings.osc52)
  ed.search = newSearchState(settings.ignorecase, settings.smartcase)
  let e = ed     # the closures below hold the editor: break the cycle with `close`
  ed.registers.special["/"] = proc (): string = e.search.query
  ed.registers.special["%"] = proc (): string =
    if e.tabs.len == 0: "" else: e.activeTab.doc.path
  ed.registers.special[":"] = proc (): string = e.lastEx
  let keepIndent = settings.autoIndent
  ed.operatorTable = {
    "delete": Operator(proc (d: Document, c: Cursor, r: Registers, g: Region,
                             v: bool): bool = opDelete(d, c, r, g, v)),
    "yank": proc (d: Document, c: Cursor, r: Registers, g: Region, v: bool): bool =
      opYank(d, c, r, g, v),
    "change": proc (d: Document, c: Cursor, r: Registers, g: Region, v: bool): bool =
      opChange(d, c, r, g, v, keepIndent),
    "indent": makeIndentOp(ed.indentStr, 1),
    "dedent": makeIndentOp(ed.indentStr, -1),
  }.toTable
  ed

proc close*(ed: Editor) =
  ## Free the editor: tabs stop following their documents, and the register
  ## callbacks let go of the editor.
  for t in ed.tabs: t.close()
  ed.registers.special.clear()
  ed.exHook = nil
  ed.onEnterTab = nil

# -- normal mode ------------------------------------------------------------------

proc resetPending(ed: Editor) =
  ed.seqKeys.setLen(0)
  ed.count = ""
  ed.op = none(PendingOp)
  ed.charWait = none((string, string))
  ed.reg = ""
  ed.regWait = false

proc takeCount(ed: Editor): (int, bool) =
  ## (count, explicit) combining the operator's count and the motion's.
  let typed = if ed.count.len > 0: parseInt(ed.count) else: 0
  ed.count = ""
  let opCount = if ed.op.isSome: ed.op.get.count else: 0
  if typed == 0 and opCount == 0:
    return (1, false)
  (max(typed, 1) * max(opCount, 1), true)

proc cancel(ed: Editor) =
  ed.resetPending()
  ed.recOn = false

proc clampNormal(ed: Editor) =
  ## Normal mode: the cursor sits on a character, never past the last one.
  let c = ed.cursor
  let n = ed.doc.lineLen(c.row)
  if c.col >= n and c.col > 0:
    c.setKeepHint(c.row, max(n - 1, 0))

proc regs(ed: Editor, regOne = false): Registers =
  ## The registers, set up for the command being run.
  result = ed.registers
  result.target = ed.reg
  result.forceOne = regOne
  result.syncAllowed = true

proc registerError(ed: Editor) =
  if ed.registers.error.len > 0:
    ed.error(ed.registers.error)
    ed.registers.error = ""

proc registerKey(ed: Editor, k: string): bool =
  ## Handle `"x` (choose a register for the next command). True if `k` was used.
  if ed.regWait:
    ed.regWait = false
    if isRegisterName(k):
      ed.reg = k
    else:
      ed.cancel()
    return true
  if k == "\"" and ed.seqKeys.len == 0 and ed.op.isNone:
    ed.regWait = true
    return true
  false

# -- "." ---------------------------------------------------------------------------

proc startRecord(ed: Editor) =
  if ed.replaying: return
  ed.recVisual = none(VisualSize)
  ed.recOn = true
  ed.rec.setLen(0)
  ed.recDoc = ed.doc
  ed.recRev = ed.doc.rev

proc record(ed: Editor, k: string) =
  if ed.recOn and not ed.replaying:
    ed.rec.add k

proc saveChange(ed: Editor) =
  var i = 0
  while i < ed.rec.len and isPyDigitAscii(ed.rec[i]): inc i
  ed.lastChange = some Change(count: ed.rec[0 ..< i].join(""), keys: ed.rec[i .. ^1],
                              visual: ed.recVisual)

proc endCommand(ed: Editor) =
  ## A normal-mode command finished: keep it for "." if it changed text.
  ed.resetPending()
  if not ed.recOn or ed.replaying:
    return
  if ed.mode == emInsert:
    return            # keep recording until the insert session ends
  if ed.tabs.len > 0 and ed.doc == ed.recDoc and ed.doc.rev != ed.recRev:
    ed.saveChange()
  ed.recOn = false

# -- motions, operators, commands ---------------------------------------------------

proc motion(ed: Editor, name: string, count: int, explicit: bool, op = false,
            ch = ""): Option[Target] =
  var c = initLineCache(ed.doc)
  let cur = cursorAt(ed.cursor.pos, ed.cursor.colHint)
  if name in ["repeat_find", "repeat_find_reverse"]:
    if ed.lastFind.isNone: return
    var (found, ch) = ed.lastFind.get
    if name == "repeat_find_reverse":
      found = findReverse(found)
    return repeatFind(found, c, cur, initContext(count, explicit, op, ch))
  if name in CharMotions:
    ed.lastFind = some((name, ch))
  motionNamed(name)(c, cur, initContext(count, explicit, op, ch, ed.search))

proc move(ed: Editor, name: string, count = 1, explicit = false, ch = "") =
  let found = ed.motion(name, count, explicit, ch = ch)
  if found.isNone: return
  let t = found.get
  if t.keepHint:
    ed.cursor.setKeepHint(t.pos.row, t.pos.col)
  elif t.toEnd:
    ed.cursor.setToEnd(t.pos.row, t.pos.col)
  else:
    ed.cursor.pos = t.pos

proc enterInsert(ed: Editor) =
  ## Switch to insert mode, keeping the command's undo step open until <Esc>.
  ed.insertDoc = ed.doc
  ed.mode = emInsert
  ed.insSeq.setLen(0)
  ed.insStart = none(Pos)

proc finishInsert(ed: Editor) =
  let d = ed.insertDoc
  ed.insertDoc = nil
  if d != nil:
    let same = ed.tabs.len > 0 and ed.doc == d
    discard d.commit(cursor = if same: some(ed.cursor.pos) else: none(Pos))

proc applyOperator(ed: Editor, name: string, region: Region, visual = false,
                   start = none(Pos), regOne = false) =
  ## Run an operator as one undo step. `start` is where the change "begins"
  ## for undo/redo (Vim: the start of the operated text); default the cursor.
  let (d, c) = (ed.doc, ed.cursor)
  if name in ["delete", "yank", "change"] and isReadonlyRegister(ed.reg):
    ed.error("Invalid register name: \"" & ed.reg)
    ed.op = none(PendingOp)
    return
  d.begin(cursor = some(if start.isSome: start.get else: c.pos))
  let toInsert = ed.operatorTable[name](d, c, ed.regs(regOne), region, visual)
  ed.registerError()
  if toInsert:
    ed.enterInsert()
    let line = d[c.row]
    if region.kind == rkLine and pyIsSpace(line):
      ed.autoIndentAt = some((c.row, line))      # cc kept the indent
  else:
    let n = d.lineLen(c.row)
    if c.col >= n and n > 0:
      c.col = n - 1
    discard d.commit(cursor = some(c.pos))
  ed.op = none(PendingOp)

proc operate(ed: Editor, opName, motionName: string, count: int, explicit: bool) =
  ## An operator over a motion from a command (D = d$, C = c$, X = dh...).
  let t = ed.motion(motionName, count, explicit, op = true)
  if t.isSome:
    let region = regionFromMotion(ed.doc, ed.cursor.pos, t.get, opName)
    ed.applyOperator(opName, region, start = some(min(ed.cursor.pos, t.get.pos)))

proc runChange(ed: Editor, fn: proc ()) =
  ## Run `fn` as one undo step.
  let d = ed.doc
  d.begin(cursor = some(ed.cursor.pos))
  try:
    fn()
  finally:
    discard d.commit(cursor = some(ed.cursor.pos))

proc runCommandNamed(ed: Editor, name: string, count: int, explicit: bool) =
  let fn = commands[name]
  if name in noUndoStep:
    fn(ed, count, explicit)
    return
  let d = ed.doc
  d.begin(cursor = some(ed.cursor.pos))
  try:
    fn(ed, count, explicit)
  finally:
    if ed.mode == emInsert and ed.insertDoc == d:
      discard   # the undo step stays open for the insert session
    else:
      let same = ed.tabs.len > 0 and ed.doc == d
      discard d.commit(cursor = if same: some(ed.cursor.pos) else: none(Pos))

proc runCommand*(ed: Editor, cmd: string)
proc openSearch(ed: Editor, forward: bool)

proc runExBinding(ed: Editor, cmd: string) =
  ## An `ex:CMD` keybind: run the ex command as if typed after `:`.
  ed.recOn = false                    # "." never repeats ex commands (Vim)
  ed.runCommand(cmd)

proc textObject(ed: Editor, name: string, count: int,
                sel = none(textobjects.Selection)): Option[TextObj] =
  ## The text object `name` ("inner_word", "a_paren"...) at the cursor.
  let i = name.find('_')
  let (kind, obj) = (name[0 ..< i], name[i + 1 .. ^1])
  var c = initLineCache(ed.doc)
  textObjectNamed(obj)(c, ed.cursor.pos, count, kind == "inner", sel)

proc operateTextObject(ed: Editor, name: string) =
  ## diw, ca", yi(...: the pending operator over a text object.
  let (count, _) = ed.takeCount()
  let obj = ed.textObject(name, count)
  if obj.isNone:
    ed.op = none(PendingOp)          # Vim beeps; the operator is cancelled
    return
  let o = obj.get
  let opName = ed.op.get.name
  let region = regionFromMotion(ed.doc, o.start, target(o.stop, o.kind), opName,
                                adjust = o.adjust)
  ed.applyOperator(opName, region, start = some(o.start))

proc selectTextObject(ed: Editor, name: string, count: int) =
  ## viw, va(, vip...: set the visual selection to a text object (or grow it).
  let (sel, c) = (ed.view.selection, ed.cursor)
  let anchor = sel.anchor
  let current = if anchor == c.pos: none(textobjects.Selection)
                else: some((anchor, c.pos))
  let obj = ed.textObject(name, count, current)
  if obj.isNone: return
  let o = obj.get
  if o.kind == tkLinewise:
    sel.mode = smLine
    if sel.anchorRow != o.start.row:
      sel.anchor = o.start
    c.pos = o.stop
  else:
    sel.mode = smChar
    sel.anchor = o.start
    var lc = initLineCache(ed.doc)
    c.pos = o.visualEnd(lc)
  ed.mode = modeFor(sel.mode)

proc dispatch(ed: Editor, kind, name: string, ch = "") =
  ## Run a motion (alone or completing an operator) or a command.
  let (count, explicit) = ed.takeCount()
  if kind == "motion":
    if ed.op.isSome:
      var name = name
      if name == "word_forward" and ed.op.get.name == "change":
        name = "change_word"
      let t = ed.motion(name, count, explicit, op = true, ch = ch)
      if t.isSome:
        let opName = ed.op.get.name
        let region = regionFromMotion(ed.doc, ed.cursor.pos, t.get, opName)
        ed.applyOperator(opName, region, start = some(min(ed.cursor.pos, t.get.pos)),
                         regOne = name in RegOneMotions)
    else:
      ed.move(name, count, explicit, ch)
  elif kind == "ex":
    if ed.op.isSome:
      ed.cancel()
      return
    ed.runExBinding(name)
  elif ed.op.isSome and name in ["search_prompt", "search_prompt_backward"]:
    # d/foo<CR>: the search is the operator's motion; "." keeps recording
    # through the prompt
    ed.searchOp = some((ed.op.get, count, explicit))
    ed.op = none(PendingOp)
    ed.openSearch(name == "search_prompt")
    return
  elif ed.op.isSome:
    ed.cancel()
    return
  else:
    ed.charArg = ch
    if name in ["undo", "redo"]:
      ed.recOn = false     # u / <C-r> change text but "." never repeats them
    ed.runCommandNamed(name, count, explicit)
  ed.endCommand()

proc pasteText(ed: Editor, text: string) =
  ## Insert pasted text verbatim: no auto-indent, no auto-pairing.
  ed.cursor.pos = ed.doc.insert(ed.cursor.pos, text)

proc confirmStep(ed: Editor, k: string)

proc normalKey(ed: Editor, key: string) =
  let idle = ed.seqKeys.len == 0 and ed.count.len == 0 and ed.op.isNone and
             ed.charWait.isNone and ed.reg.len == 0 and not ed.regWait
  if idle:
    if ed.search.confirming and key in ["y", "n", "a", "q"]:
      ed.confirmStep(key)
      return
    if isPaste(key):
      let text = pastedText(key)
      if text.len > 0:
        ed.runChange(proc () = ed.pasteText(text))
      return
    ed.startRecord()
  ed.record(key)
  # anywhere else a paste is just its text (Python's Paste is a str)
  let k = if isPaste(key): pastedText(key) else: key

  if ed.charWait.isSome:
    let (kind, name) = ed.charWait.get
    ed.charWait = none((string, string))
    if isCharArg(k):
      ed.dispatch(kind, name, k)
    else:
      ed.cancel()
    return

  if ed.registerKey(k):
    return

  if ed.seqKeys.len == 0 and isPyDigitAscii(k) and (k != "0" or ed.count.len > 0):
    ed.count.add k
    return

  ed.seqKeys.add k
  if ed.op.isSome and ed.seqKeys == ed.op.get.keys:
    # operator key doubled (dd, yy, >>): whole lines
    let (n, _) = ed.takeCount()
    let opName = ed.op.get.name
    if opName != "yank":        # dd, cc, >> start from the first non-blank (Vim)
      ed.cursor.col = firstNonBlank(ed.doc[ed.cursor.row])
    let region = regionFromLines(ed.doc, ed.cursor.row, n)
    ed.applyOperator(opName, region)
    ed.endCommand()
    return

  if ed.op.isSome:
    # operator pending: text objects (iw, a", i(...) come first
    let (binding, more) = ed.keymaps.textobject.lookup(ed.seqKeys)
    if binding.len > 0:
      ed.seqKeys.setLen(0)
      ed.operateTextObject(binding.splitBinding[1])
      ed.endCommand()
      return
    if more:
      return
  let (binding, more) = ed.keymaps.normal.lookup(ed.seqKeys)
  if binding.len == 0:
    if not more:
      ed.cancel()
    return
  let (kind, name) = binding.splitBinding
  let keys = ed.seqKeys
  ed.seqKeys.setLen(0)

  if kind == "operator":
    if ed.op.isSome:
      ed.cancel()
      return
    let count = if ed.count.len > 0: parseInt(ed.count) else: 0
    ed.count = ""
    ed.op = some PendingOp(name: name, keys: keys, count: count)
    return
  if name in CharMotions or name in CharCommands:
    ed.charWait = some((kind, name))    # the count stays pending until the char
    return
  ed.dispatch(kind, name)

# -- repeat --------------------------------------------------------------------------

proc handleKey*(ed: Editor, k: string)

proc reselect(ed: Editor, size: VisualSize) =
  ## Select an area of `size` (from `visualSize`) starting at the cursor.
  let (d, c, sel) = (ed.doc, ed.cursor, ed.view.selection)
  sel.start(size.mode, c)
  let row = min(c.row + size.lines - 1, d.bottom)
  let last = max(d.lineLen(row) - 1, 0)
  if size.cols < 0:
    c.setToEnd(row, last)
  elif size.mode == smLine:
    c.setKeepHint(row, min(c.col, last))
  elif size.mode == smBlock or size.lines == 1:
    c.pos = (row, min(c.col + size.cols - 1, last))
  else:
    c.pos = (row, min(size.cols, last))
  ed.mode = modeFor(size.mode)

proc repeat(ed: Editor, count: int, explicit: bool) =
  if ed.lastChange.isNone: return
  var ch = ed.lastChange.get
  var countStr = ch.count
  if explicit:
    countStr = $count
  if ch.keys.len > 1 and ch.keys[0] == "\"" and ch.keys[1].len == 1 and
      ch.keys[1][0] in {'1'..'8'}:
    # "1p... : each "." takes the next numbered register (Vim)
    ch.keys[1] = $(parseInt(ch.keys[1]) + 1)
    ed.lastChange = some Change(count: countStr, keys: ch.keys, visual: ch.visual)
  ed.recOn = false
  ed.replaying = true
  try:
    if ch.visual.isSome:
      ed.reselect(ch.visual.get)
      countStr = ""
    for c in countStr: ed.handleKey($c)
    for k in ch.keys: ed.handleKey(k)
  finally:
    ed.replaying = false

# -- insert mode -------------------------------------------------------------------

proc insertChar(ed: Editor, k: string) =
  let (d, c) = (ed.doc, ed.cursor)
  let line = d[c.row]
  let nxt = line.charAt(c.col)
  let prev = line.charAt(c.col - 1)
  var text = k
  if ed.settings.autoPair:
    if isCloser(k) and nxt == k:
      c.col = c.col + 1      # typing a closer that's already there steps over it
      return
    let pair = pairOf(k)
    if pair.len > 0:
      let doPair =
        if k in ["\"", "'"]: not isWordChar(prev) and not isWordChar(nxt)
        else: nxt == "" or pyIsSpace(nxt) or isCloser(nxt) or nxt in [",", ";", ":"]
      if doPair:
        text = k & pair
  let (row, col) = c.pos
  d.insert((row, col), text)
  c.pos = (row, col + 1)

proc insertKey(ed: Editor, k: string) =
  # any key typed after an automatic indent makes it the user's
  ed.aiPrev = ed.autoIndentAt
  ed.autoIndentAt = none((int, string))
  if isPaste(k):
    let text = pastedText(k)
    if text.len > 0: ed.pasteText(text)
    return
  let keys = ed.insSeq & @[k]
  let (binding, more) = ed.keymaps.insert.lookup(keys)
  if more:
    # maybe the start of a mapping like "jk": type the key as usual and take
    # it back if the mapping completes
    if ed.insSeq.len == 0:
      ed.insStart = some(ed.cursor.pos)
    ed.insSeq = keys
    if k.isOneChar and isText(k):
      ed.insertChar(k)
    return
  let pending = ed.insSeq
  let start = ed.insStart
  ed.insSeq.setLen(0)
  ed.insStart = none(Pos)
  if binding.len == 0 and pending.len > 0:
    ed.insertKey(k)                  # not a mapping after all: the typed text stays
    return
  if binding.len > 0:
    if pending.len > 0 and start.isSome and start.get < ed.cursor.pos:
      ed.doc.delete(start.get, ed.cursor.pos)
      ed.cursor.pos = start.get
    let (kind, name) = binding.splitBinding
    if kind == "motion":
      ed.move(name)
    elif kind == "ex":
      ed.runExBinding(name)
    else:
      commands[name](ed, 1, false)
    return
  if k.isOneChar and isText(k):
    ed.insertChar(k)
  # anything else (F-keys, unknown control chars...) is ignored

# -- visual mode -------------------------------------------------------------------

proc visualSize(ed: Editor): VisualSize =
  ## (mode, line count, columns) of the selection, for repeating with "."
  ## (Vim's redo_VIsual): columns is the width on one line (or a block), the
  ## end column on the last line otherwise, -1 after $.
  let (sel, c) = (ed.view.selection, ed.cursor)
  let (sRow, sCol, eRow, eCol) = sel.getRange(c)
  let lines = eRow - sRow + 1
  let cols = if c.colHint == EndOfLine: -1
             elif sel.mode == smBlock or lines == 1: eCol - sCol + 1
             else: eCol
  VisualSize(mode: sel.mode, lines: lines, cols: cols)

proc visual(ed: Editor, kind: SelMode) =
  let sel = ed.view.selection
  if ed.mode in VisualModes:
    if sel.mode == kind:
      sel.reset()
      ed.mode = emNormal
      return
    sel.mode = kind
  else:
    sel.start(kind, ed.cursor)
  ed.mode = modeFor(kind)

proc visualKey(ed: Editor, key: string) =
  let k = if isPaste(key): pastedText(key) else: key
  if ed.charWait.isSome:
    let (_, name) = ed.charWait.get
    ed.charWait = none((string, string))
    if isCharArg(k):
      let (count, explicit) = ed.takeCount()
      ed.move(name, count, explicit, k)
    ed.resetPending()
    return
  if ed.registerKey(k):
    return
  if ed.seqKeys.len == 0 and isPyDigitAscii(k) and (k != "0" or ed.count.len > 0):
    ed.count.add k
    return
  ed.seqKeys.add k
  block:
    let (binding, more) = ed.keymaps.textobject.lookup(ed.seqKeys)
    if binding.len > 0:
      ed.seqKeys.setLen(0)
      let (count, _) = ed.takeCount()
      ed.selectTextObject(binding.splitBinding[1], count)
      ed.resetPending()
      return
    if more:
      return
  let (binding, more) = ed.keymaps.visual.lookup(ed.seqKeys)
  if binding.len == 0:
    if not more:
      ed.resetPending()
    return
  let keys = ed.seqKeys
  ed.seqKeys.setLen(0)
  let (kind, name) = binding.splitBinding
  let (count, explicit) = ed.takeCount()
  if kind == "motion" and name in CharMotions:
    ed.charWait = some((kind, name))
    ed.count = if explicit: $count else: ""
    return
  if kind == "ex":
    let region = regionFromSelection(ed.doc, ed.view.selection, ed.cursor)
    ed.visualMarks = {"<": region.start.row, ">": region.stop.row}.toTable
    ed.view.selection.reset()
    ed.mode = emNormal
    ed.runExBinding(name)
    return
  if kind == "motion":
    ed.move(name, count, explicit)
  elif kind == "operator":
    let sel = ed.view.selection
    let size = ed.visualSize()
    let region = regionFromSelection(ed.doc, sel, ed.cursor)
    let start = if region.kind == rkLine: min(sel.anchor, ed.cursor.pos) else: region.start
    sel.reset()
    ed.mode = emNormal
    # record for ".": the operator (and any text typed after c) is replayed on
    # an area of the same size at the cursor (Vim)
    ed.startRecord()
    if ed.recOn:
      if ed.reg.len > 0:
        ed.rec.add "\""
        ed.rec.add ed.reg
      ed.rec.add keys
      ed.recVisual = some(size)
    ed.applyOperator(name, region, visual = true, start = some(start))
    ed.endCommand()
  else:
    commands[name](ed, count, explicit)
  ed.resetPending()

# -- command line and search prompt -------------------------------------------------

proc searchParts(text: string): (string, Option[string], string) =
  ## (pattern, replacement, flag) of what was typed after / or ?.
  ## `find/repl/g` and `find/repl/gc` are Void's replace-all forms; in
  ## anything else an unescaped / ends the pattern (Vim's offset, ignored).
  let parts = splitUnescaped(text)
  if parts.len == 3 and parts[2] in ["g", "gc"]:
    return (parts[0], some(parts[1]), parts[2])
  (parts[0], none(string), "")

func pyPatternEmpty(query: string): bool =
  ## Python's compiled `pattern.pattern` is empty: the query is only \c / \C.
  var i = 0
  while i < query.len:
    if query[i] == '\\' and i + 1 < query.len and query[i + 1] in {'c', 'C'}:
      i += 2
    else:
      return false
  true

proc openSearch(ed: Editor, forward: bool) =
  ed.mode = emSearch
  ed.cmdline = ""
  ed.searchForward = forward
  ed.searchOrigin = some((ed.cursor.pos, ed.cursor.colHint))

proc incsearch(ed: Editor) =
  ## Show the matches of the pattern being typed and jump to the next one; an
  ## unfinished or invalid pattern just shows nothing (yet).
  ed.searchPreview = none(Pattern)
  if ed.searchOrigin.isNone: return
  let origin = ed.searchOrigin.get
  ed.cursor.pos = origin[0]
  if not ed.settings.incsearch or ed.cmdline.len == 0:
    return
  let query = searchParts(ed.cmdline)[0]
  var pattern: Pattern
  try:
    pattern = ed.search.compile(query)
  except PatternError:
    return
  if pyPatternEmpty(query):
    return
  ed.searchPreview = some(pattern)
  let found = ed.search.findNext(ed.doc, origin[0], ed.searchForward, some(pattern))
  if found.isSome:
    ed.cursor.pos = found.get

proc endIncsearch(ed: Editor) =
  let origin = ed.searchOrigin
  ed.searchPreview = none(Pattern)
  ed.searchOrigin = none((Pos, int))
  if origin.isSome:
    let (p, hint) = origin.get
    ed.cursor.restore(p.row, p.col, hint)

proc cancelPrompt(ed: Editor) =
  if ed.mode == emSearch:
    ed.endIncsearch()
  if ed.searchOp.isSome:
    ed.searchOp = none((PendingOp, int, bool))
    ed.cancel()
  ed.mode = emNormal
  ed.cmdline = ""

proc operatorSearch(ed: Editor, text: string) =
  ## Finish d/pattern<CR> (any operator): operate up to the match (exclusive).
  let (op, count, explicit) = ed.searchOp.get
  ed.searchOp = none((PendingOp, int, bool))
  let (d, s) = (ed.doc, ed.search)
  var pattern = searchParts(text)[0]
  if pattern.len == 0: pattern = s.query
  try:
    if pattern.len == 0:
      raise newException(PatternError, "E35: No previous regular expression")
    s.findAll(d, pattern)
  except PatternError as e:
    ed.error(e.msg)
    ed.cancel()
    return
  s.direction = if ed.searchForward: 1 else: -1
  if s.matches.len == 0:
    ed.error("E486: Pattern not found: " & pattern)
    ed.cancel()
    return
  ed.op = some(op)
  let t = ed.motion("search_next", count, explicit, op = true)
  if t.isSome:
    let region = regionFromMotion(d, ed.cursor.pos, t.get, op.name)
    ed.applyOperator(op.name, region, start = some(min(ed.cursor.pos, t.get.pos)),
                     regOne = true)
  ed.endCommand()

proc replacePrompt(ed: Editor, pattern, replacement, flag: string) =
  ## /find/repl/g (replace all) and /find/repl/gc (ask at each match).
  let (d, s) = (ed.doc, ed.search)
  var count = 0
  try:
    if flag == "gc":
      if s.startConfirm(d, pattern, replacement) > 0:
        ed.cursor.pos = s.matches[0]
      else:
        ed.error("E486: Pattern not found: " & pattern)
      return
    ed.runChange(proc () = count = s.substitute(d, pattern, replacement))
  except PatternError as e:
    ed.error(e.msg)
    return
  if count > 0:
    ed.notify(plural(count, "substitution"))
  else:
    ed.error("E486: Pattern not found: " & pattern)

proc runSearch(ed: Editor, query: string) =
  let (d, s) = (ed.doc, ed.search)
  var (pattern, replacement, flag) = searchParts(query)
  if pattern.len == 0:
    if query.len == 0 or replacement.isNone:
      pattern = s.query               # / alone repeats the last search (Vim)
    if pattern.len == 0:
      if query.len > 0:
        ed.error("E35: No previous regular expression")
      return
  if replacement.isSome:
    ed.replacePrompt(pattern, replacement.get, flag)
    return
  try:
    s.findAll(d, pattern)
  except PatternError as e:
    ed.error(e.msg)
    return
  s.direction = if ed.searchForward: 1 else: -1
  if s.matches.len == 0:
    ed.error("E486: Pattern not found: " & pattern)
    return
  ed.move("search_next")

proc promptKey(ed: Editor, key: string) =
  let paste = isPaste(key)
  let k = if paste: pastedText(key) else: key
  if k == "\n":
    let text = ed.cmdline
    let mode = ed.mode
    ed.mode = emNormal
    ed.cmdline = ""
    if mode == emCommand:
      let t = pyStrip(text)
      if t.len > 0:
        ed.runCommand(t)
    else:
      ed.endIncsearch()
      if ed.searchOp.isSome:
        ed.operatorSearch(text)
      else:
        ed.runSearch(text)
    return
  if k == "KEY_BACKSPACE" or k == "\x7f":
    if ed.cmdline.len == 0:
      ed.cancelPrompt()
      return
    let rs = ed.cmdline.toRunes
    ed.cmdline = $rs[0 ..< ^1]
  elif k == "\x1b":
    ed.cancelPrompt()
    return
  elif paste or isText(k):
    let nl = k.find('\n')
    ed.cmdline.add(if nl >= 0: k[0 ..< nl] else: k)
  else:
    return
  if ed.mode == emSearch:
    ed.incsearch()

proc confirmStep(ed: Editor, k: string) =
  ## One y/n/a/q answer while confirming /find/replace/gc.
  ##
  ## Every answer is its own transaction, joined onto the step the previous
  ## answer made, so the whole session undoes in one go.
  let (d, s) = (ed.doc, ed.search)
  let join = s.confirmRev >= 0 and s.confirmRev == d.rev
  let revBefore = d.rev
  var more = false
  d.begin(cursor = some(ed.cursor.pos), join = join)
  try:
    case k
    of "y":
      more = s.replaceCurrent(d)
    of "n":
      more = s.skipCurrent()
    of "a":
      if s.replaceRemaining(d) > 0:
        let row = s.lastRow
        ed.cursor.pos = (row, firstNonBlank(d[row]))
      more = false
    else:
      more = false
    if more:
      ed.cursor.pos = s.current.get
    elif k in ["y", "n"] and s.replacedCount > 0:
      let row = s.lastRow             # ran out of matches (Vim)
      ed.cursor.pos = (row, firstNonBlank(d[row]))
  finally:
    discard d.commit(cursor = some(ed.cursor.pos))
  if d.rev != revBefore:
    s.confirmRev = d.rev     # this answer started the session's step
  if not more:
    let count = s.replacedCount
    s.reset()
    ed.notify(plural(count, "substitution"))

# -- ex commands --------------------------------------------------------------------

proc matchSubstitute(rest: string): Option[(Option[string], string)] =
  ## Python's `(?:s|substitute)(?:([^\w\s"|\\])(.*)|\s*()$)` at the start of
  ## `rest`: (delimiter or none for a bare :s, body).
  for name in ["s", "substitute"]:
    if not rest.startsWith(name): continue
    let after = rest[name.len .. ^1]
    if after.len > 0:
      let r = after.runeAt(0)
      if not r.isPyWord and not r.isPySpace and $r notin ["\"", "|", "\\"]:
        let n = r.size
        return some((some(after[0 ..< n]), after[n .. ^1]))
    if pyStrip(after).len == 0:
      return some((none(string), ""))
  none((Option[string], string))

proc matchLineOp(rest: string): Option[(string, string)] =
  ## Python's `(d|de|...|delete|y|...|yank|>+|<+)\s*([a-zA-Z0-9"+*_-])?$`
  ## (re.match): (command, register or "").
  const names = ["d", "de", "del", "dele", "delet", "delete", "y", "ya", "yan", "yank"]
  var candidates: seq[string]
  for n in names: candidates.add n
  for ch in ['>', '<']:
    var i = 0
    while i < rest.len and rest[i] == ch: inc i
    if i > 0: candidates.add rest[0 ..< i]
  for name in candidates:
    if not rest.startsWith(name): continue
    let tail = pyLstrip(rest[name.len .. ^1])
    if tail.len == 0:
      return some((name, ""))
    if tail.len == 1 and tail[0] in {'a'..'z', 'A'..'Z', '0'..'9', '"', '+', '*', '_', '-'}:
      return some((name, tail))
  none((string, string))

proc substituteCmd(ed: Editor, first, last: int, delim: Option[string], body: string) =
  ## :[range]s/pattern/replacement/[flags]: flags g (every match in a line),
  ## c (confirm), i / I (ignore / match case), n (count only), e (no error
  ## when nothing matches). Any non-word character can be the delimiter. A
  ## bare :s repeats the last one without its flags.
  let (d, s) = (ed.doc, ed.search)
  var pattern, replacement, flags: string
  if delim.isNone:
    if ed.lastSub.isNone or pyStrip(body).len > 0:
      ed.error(if ed.lastSub.isNone: "E35: No previous substitute"
               else: "E488: Trailing characters: " & pyStrip(body))
      return
    (pattern, replacement) = ed.lastSub.get
  else:
    let sep = delim.get
    let parts = splitUnescaped(body, sep.runeAt(0))
    if parts.len > 3:
      ed.error("E488: Trailing characters: " & parts[3 .. ^1].join(sep))
      return
    pattern = parts[0]
    replacement = if parts.len > 1: parts[1] else: ""
    flags = if parts.len > 2: pyStrip(parts[2]) else: ""
    var bad = ""
    for r in flags.runes:
      if $r notin ["g", "c", "i", "I", "n", "e", "&"]: bad.add r
    if bad.len > 0:
      ed.error("E488: Trailing characters: " & bad)
      return
    if pattern.len == 0:
      pattern = s.query
      if pattern.len == 0:
        ed.error("E35: No previous regular expression")
        return
  ed.lastSub = some((pattern, replacement))
  let typed = pattern
  if 'i' in flags:
    pattern = "\\c" & pattern
  elif 'I' in flags:
    pattern = "\\C" & pattern
  # the whole document: none takes the chunked whole-document path (same
  # result; a 1M-row list would search line by line)
  let rows = if first == 0 and last == d.bottom: none(seq[int])
             else: some(toSeq(first .. last))
  let every = 'g' in flags
  var count = 0
  try:
    if 'n' in flags:
      let n = s.substitute(d, pattern, replacement, rows, every, countOnly = true)
      ed.notify(plural(n, "match", "matches"))
      s.setQuery(typed)
      return
    if 'c' in flags:
      if s.startConfirm(d, pattern, replacement, rows, every) > 0:
        ed.cursor.pos = s.matches[0]
      elif 'e' notin flags:
        ed.error("E486: Pattern not found: " & typed)
      return
    ed.runChange(proc () =
      count = s.substitute(d, pattern, replacement, rows, every)
      if count > 0:
        let row = s.lastRow
        ed.cursor.pos = (row, firstNonBlank(d[row])))
    s.setQuery(typed)          # n now searches for it (Vim)
  except PatternError as e:
    ed.error(e.msg)
    return
  if count > 0:
    ed.notify(plural(count, "substitution") & " on " & plural(s.linesChanged, "line"))
  elif 'e' notin flags:
    ed.error("E486: Pattern not found: " & typed)

proc rangedCommand(ed: Editor, first, last: int, rest: string) =
  ## Commands after a range: none (go to the line), d, y, > and <.
  let d = ed.doc
  if rest.len == 0:
    ed.cursor.pos = (last, firstNonBlank(d[last]))
    return
  let m = matchLineOp(rest)
  if m.isNone:
    ed.error("E492: Not an editor command (with a range): " & rest)
    return
  let (name, reg) = m.get
  let region = Region(kind: rkLine, start: (first, 0), stop: (last, 0))
  if name[0] in {'<', '>'}:
    ed.cursor.pos = (first, 0)
    ed.applyOperator(if name[0] == '>': "indent" else: "dedent", region)
    ed.cursor.pos = (last, firstNonBlank(d[last]))
    return
  ed.reg = reg
  try:
    if name.startsWith("y"):
      let pos = ed.cursor.pos
      ed.applyOperator("yank", region)
      ed.cursor.pos = pos
    else:
      ed.cursor.pos = (first, 0)
      ed.applyOperator("delete", region)
      let row = min(first, d.bottom)
      ed.cursor.pos = (row, firstNonBlank(d[row]))
  finally:
    ed.reg = ""

proc registerListing(ed: Editor): seq[(MessageKind, string)] =
  ## Lines for :registers (internal copies only: never reads the clipboard).
  result.add (mkInfo, "Type Name Content")
  for (name, lines, kind) in ed.registers.contents():
    let k = case kind
            of rkChar: "c"
            of rkLine: "l"
            of rkBlock: "b"
    let text = lines.join("^J") & (if kind == rkLine: "^J" else: "")
    result.add (mkInfo, "  " & k & "  \"" & name & "   " & text.runeSlice(0, 200))

proc unsavedNames(tabs: seq[Tab]): string =
  tabs.mapIt(if it.doc.path.len > 0: it.doc.path else: "[new]").join(", ")

proc runCommand*(ed: Editor, cmd: string) =
  ## Run an ex command (what was typed after `:`).
  ed.lastEx = cmd
  var r: ExRange
  try:
    r = parseRange(cmd, ed.doc, ed.cursor.row, ed.visualMarks)
  except ExError as e:
    ed.error(e.msg)
    return
  let sub = matchSubstitute(r.rest)
  if sub.isSome:
    ed.substituteCmd(r.first, r.last, sub.get[0], sub.get[1])
    return
  if r.ranged or matchLineOp(r.rest).isSome:
    ed.rangedCommand(r.first, r.last, r.rest)
    return
  if ed.exHook != nil and ed.exHook(ed, cmd):
    return
  case cmd
  of "q", "qa", "qall":
    let unsaved = ed.tabs.filterIt(it.doc.modified)
    if unsaved.len > 0:
      ed.error("No write since last change: " & unsavedNames(unsaved) &
               " (add ! to override)")
    else:
      ed.running = false
  of "q!", "qa!", "qall!":
    ed.running = false
  of "tabn", "tabnext":
    ed.nextTab()
  of "tabp", "tabprev":
    ed.prevTab()
  of "reg", "registers", "di", "display":
    ed.pager = some(ed.registerListing())
  of "messages", "mes":
    ed.pager = some(if ed.messages.len > 0: ed.messages
                    else: @[(mkInfo, "(no messages)")])
  else:
    ed.error("Not an editor command: " & cmd)

# -- top-level key routing ----------------------------------------------------------

proc handleKey*(ed: Editor, k: string) =
  ## Feed one key (see keymap.nim for how keys are spelled).
  if k.len == 0 or k == "KEY_RESIZE" or k == FocusIn or k == FocusOut:
    return
  if ed.pager.isSome:
    ed.pager = none(seq[(MessageKind, string)])
    return
  if ed.tabs.len == 0:
    return
  case ed.mode
  of emCommand, emSearch:
    if ed.searchOp.isSome:
      ed.record(k)
    ed.promptKey(k)
  of emInsert:
    ed.record(k)
    ed.insertKey(k)
  of emVisual, emVisualLine, emVisualBlock:
    ed.visualKey(k)
  of emNormal:
    ed.normalKey(k)
  if ed.mode == emNormal and ed.tabs.len > 0:
    ed.clampNormal()

proc feed*(ed: Editor, notation: string) =
  ## Send keys written in Vim notation, until the editor quits.
  for k in parseKeys(notation):
    if not ed.running: break
    ed.handleKey(k)

# ------------------------------------------------------------------------------
#  Commands: name -> proc(editor, count, explicitCount)
# ------------------------------------------------------------------------------

proc cmdDeleteChar(ed: Editor, count: int, explicit: bool) =
  let c = ed.cursor
  let n = ed.doc.lineLen(c.row)
  if c.col >= n: return
  ed.applyOperator("delete", Region(kind: rkChar, start: c.pos,
                                    stop: (c.row, min(c.col + count, n))))

proc put(ed: Editor, count: int, after: bool) =
  let r = ed.regs()
  if not put(ed.doc, ed.cursor, r, after, count):
    if r.error.len == 0:
      let name = if ed.reg.len > 0 and ed.reg != "\"": ed.reg else: "\""
      ed.error("Nothing in register " & name)
  ed.registerError()

proc cmdPutAfter(ed: Editor, count: int, explicit: bool) = ed.put(count, true)
proc cmdPutBefore(ed: Editor, count: int, explicit: bool) = ed.put(count, false)

proc cmdInsert(ed: Editor, count: int, explicit: bool) = ed.enterInsert()

proc insertAt(ed: Editor, col: int) =
  ed.cursor.col = col
  ed.doc.setCursorBefore(ed.cursor.pos)
  ed.enterInsert()

proc cmdAppend(ed: Editor, count: int, explicit: bool) =
  ## a: insert after the character under the cursor.
  let c = ed.cursor
  ed.insertAt(min(c.col + 1, ed.doc.lineLen(c.row)))

proc cmdAppendEnd(ed: Editor, count: int, explicit: bool) =
  ## A: insert at the end of the line.
  ed.insertAt(ed.doc.lineLen(ed.cursor.row))

proc cmdInsertFirstNonBlank(ed: Editor, count: int, explicit: bool) =
  ## I: insert before the first non-blank character.
  ed.insertAt(firstNonBlank(ed.doc[ed.cursor.row]))

proc cmdInsertLineStart(ed: Editor, count: int, explicit: bool) =
  ## gI: insert in column 0.
  ed.insertAt(0)

proc openLine(ed: Editor, below: bool) =
  let (d, row) = (ed.doc, ed.cursor.row)
  var indent = ""
  if ed.settings.autoIndent:
    let line = d[row]
    indent = if below: ed.indentForNewLine(line) else: line.runeSlice(0, firstNonBlank(line))
  let at = if below: row + 1 else: row
  d.insertLines(at, [indent])
  ed.cursor.pos = (at, indent.runeLen)
  ed.enterInsert()
  if indent.len > 0:
    ed.autoIndentAt = some((at, indent))

proc cmdOpenBelow(ed: Editor, count: int, explicit: bool) = ed.openLine(true)
proc cmdOpenAbove(ed: Editor, count: int, explicit: bool) = ed.openLine(false)

proc cmdChangeToEnd(ed: Editor, count: int, explicit: bool) =
  ed.operate("change", "line_end", count, explicit)
proc cmdDeleteToEnd(ed: Editor, count: int, explicit: bool) =
  ed.operate("delete", "line_end", count, explicit)
proc cmdSubstituteChar(ed: Editor, count: int, explicit: bool) =
  ed.operate("change", "right", count, explicit)
proc cmdDeleteCharBefore(ed: Editor, count: int, explicit: bool) =
  ed.operate("delete", "left", count, explicit)
proc cmdSubstituteLine(ed: Editor, count: int, explicit: bool) =
  ed.applyOperator("change", regionFromLines(ed.doc, ed.cursor.row, count))
proc cmdYankLine(ed: Editor, count: int, explicit: bool) =
  ed.applyOperator("yank", regionFromLines(ed.doc, ed.cursor.row, count))

proc cmdReplaceChar(ed: Editor, count: int, explicit: bool) =
  ## r{char}: replace `count` characters with {char}; r<CR> splits the line.
  let (d, c, ch) = (ed.doc, ed.cursor, ed.charArg)
  let (row, col) = c.pos
  if col + count > d.lineLen(row):
    return                     # not enough characters: Vim does nothing
  if ch == "\n":
    d.replace((row, col), (row, col + count), "\n")
    c.pos = (row + 1, 0)
    return
  d.replace((row, col), (row, col + count), ch.repeat(count))
  c.col = col + count - 1

proc join(ed: Editor, count: int, spaces: bool) =
  ## J (spaces) / gJ: join `count` lines (at least two).
  let (d, c) = (ed.doc, ed.cursor)
  let row = c.row
  let joins = min(max(count, 2) - 1, d.bottom - row)
  var col = c.col
  for _ in 0 ..< joins:
    let cur = d[row]
    let nxt = d[row + 1]
    let curLen = cur.runeLen
    if not spaces:
      d.replace((row, curLen), (row + 1, 0), "")
      col = curLen
      continue
    var strip = 0
    while strip < nxt.len and nxt[strip] in {' ', '\t'}: inc strip
    let rest = nxt[strip .. ^1]
    var sep = ""
    if rest.len == 0 or cur.len == 0 or rest.startsWith(")"):
      sep = ""
    elif cur[^1] in {' ', '\t'}:
      sep = ""                  # cursor on the joined text (Vim)
    else:
      sep = " "
    col = curLen
    d.replace((row, curLen), (row + 1, strip), sep)
  if joins > 0:
    c.col = col

proc cmdJoinLines(ed: Editor, count: int, explicit: bool) = ed.join(count, true)
proc cmdJoinLinesRaw(ed: Editor, count: int, explicit: bool) = ed.join(count, false)

proc cmdToggleCase(ed: Editor, count: int, explicit: bool) =
  ## ~: switch the case of `count` characters and move past them.
  let (d, c) = (ed.doc, ed.cursor)
  let (row, col) = c.pos
  let line = d[row].toRunes
  if line.len == 0: return
  let stop = min(col + count, line.len)
  var text = ""
  for i in col ..< stop: text.add swapCharCase(line[i])
  d.replace((row, col), (row, stop), text)
  c.col = min(stop, line.len - 1)

proc cmdUndo(ed: Editor, count: int, explicit: bool) =
  for _ in 0 ..< count:
    let p = ed.doc.undo()
    if p.isNone: break
    ed.cursor.pos = p.get

proc cmdRedo(ed: Editor, count: int, explicit: bool) =
  for _ in 0 ..< count:
    let p = ed.doc.redo()
    if p.isNone: break
    ed.cursor.pos = p.get

proc scroll(ed: Editor, half: bool, direction: int) =
  let (d, c) = (ed.doc, ed.cursor)
  template vp: untyped = ed.view.viewport
  var amount: int
  if half:
    amount = vp.nRows div 2
    vp.row = max(0, min(vp.row + amount * direction, d.bottom))
  else:
    amount = max(vp.nRows - 1, 1)
    vp.row = max(0, min(vp.row + amount * direction, max(d.bottom - vp.nRows + 1, 0)))
  let row = max(0, min(c.row + amount * direction, d.bottom))
  c.setKeepHint(row, min(c.colHint, d.lineLen(row)))

proc cmdHalfPageDown(ed: Editor, count: int, explicit: bool) = ed.scroll(true, 1)
proc cmdHalfPageUp(ed: Editor, count: int, explicit: bool) = ed.scroll(true, -1)
proc cmdPageDown(ed: Editor, count: int, explicit: bool) = ed.scroll(false, 1)
proc cmdPageUp(ed: Editor, count: int, explicit: bool) = ed.scroll(false, -1)

proc dropUntouchedIndent(ed: Editor): bool =
  ## Remove an automatic indent the user typed nothing after (Vim's autoindent).
  let ai = ed.aiPrev
  ed.aiPrev = none((int, string))
  if ai.isNone: return false
  let (d, c) = (ed.doc, ed.cursor)
  let (row, indent) = ai.get
  if c.row == row and row <= d.bottom and d[row] == indent:
    d.delete((row, 0), (row, indent.runeLen))
    c.col = 0
    return true
  false

proc cmdInsertExit(ed: Editor, count: int, explicit: bool) =
  ## <Esc>: back to normal mode; the cursor steps left onto the last typed char.
  discard ed.dropUntouchedIndent()
  let c = ed.cursor
  if c.col > 0:
    c.col = c.col - 1
  ed.mode = emNormal
  ed.finishInsert()
  ed.endCommand()

proc cmdInsertNewline(ed: Editor, count: int, explicit: bool) =
  let (d, c) = (ed.doc, ed.cursor)
  let pending = ed.aiPrev
  if ed.dropUntouchedIndent():
    # the unused indent leaves the line it was on but carries over to the new
    # line (Vim): "o<CR>x" gives an empty line, then an indented x
    let (row, indent) = pending.get
    c.pos = d.insert((row, 0), "\n" & indent)
    ed.autoIndentAt = some((c.row, indent))
    return
  let (row, col) = c.pos
  if not ed.settings.autoIndent:
    c.pos = d.insert((row, col), "\n")
    return
  if col == 0:
    # at the start of a line: just open a blank line above, no indent
    d.insert((row, 0), "\n")
    c.pos = (row + 1, 0)
    return
  let indent = ed.indentForNewLine(d[row].runeSlice(0, col))
  c.pos = d.insert((row, col), "\n" & indent)
  if indent.len > 0 and c.col == d.lineLen(c.row):
    ed.autoIndentAt = some((c.row, indent))

proc cmdInsertBackspace(ed: Editor, count: int, explicit: bool) =
  let (d, c) = (ed.doc, ed.cursor)
  let (row, col) = c.pos
  if (row, col) == (0, 0):
    return
  let line = d[row]
  let n = line.runeLen
  let before = line.runeSlice(0, col)
  let width = ed.settings.indentWidth
  if ed.settings.autoPair and 0 < col and col < n and
      pairOf(line.charAt(col - 1)).len > 0 and pairOf(line.charAt(col - 1)) == line.charAt(col):
    d.delete((row, col - 1), (row, col + 1))     # inside an empty pair: both halves
    c.pos = (row, col - 1)
  elif pyIsSpace(before) and before.runeLen >= width:
    var remove = before.runeLen mod width
    if remove == 0: remove = width
    d.delete((row, col - remove), (row, col))    # back to the previous indent level
    c.pos = (row, col - remove)
  elif col > 0:
    d.delete((row, col - 1), (row, col))
    c.pos = (row, col - 1)
  else:
    let prev = d.lineLen(row - 1)
    d.delete((row - 1, prev), (row, 0))
    c.pos = (row - 1, prev)

proc cmdInsertDelete(ed: Editor, count: int, explicit: bool) =
  let d = ed.doc
  let (row, col) = ed.cursor.pos
  if col < d.lineLen(row):
    d.delete((row, col), (row, col + 1))
  elif row < d.bottom:
    d.delete((row, col), (row + 1, 0))

proc runEx(ed: Editor, cmd: string) =
  ## A command that runs an ex command (bindable: command:write...). From
  ## insert mode the insert's undo step is closed first and a new one opened
  ## after, so a save in the middle of typing leaves the buffer saved.
  if ed.mode == emInsert:
    ed.finishInsert()
    ed.runCommand(cmd)
    if ed.running and ed.tabs.len > 0:
      ed.doc.begin(cursor = some(ed.cursor.pos))
      ed.enterInsert()
  else:
    ed.runCommand(cmd)

proc cmdWrite(ed: Editor, count: int, explicit: bool) = ed.runEx("w")
proc cmdWriteForce(ed: Editor, count: int, explicit: bool) = ed.runEx("w!")
proc cmdQuit(ed: Editor, count: int, explicit: bool) = ed.runEx("q")
proc cmdQuitForce(ed: Editor, count: int, explicit: bool) = ed.runEx("q!")
proc cmdQuitAll(ed: Editor, count: int, explicit: bool) = ed.runEx("qa")
proc cmdQuitAllForce(ed: Editor, count: int, explicit: bool) = ed.runEx("qa!")
proc cmdWriteQuit(ed: Editor, count: int, explicit: bool) = ed.runEx("wq")
proc cmdWriteAll(ed: Editor, count: int, explicit: bool) = ed.runEx("wa")
proc cmdWriteQuitAll(ed: Editor, count: int, explicit: bool) = ed.runEx("wqa")
proc cmdReload(ed: Editor, count: int, explicit: bool) = ed.runEx("e")
proc cmdCheckFiles(ed: Editor, count: int, explicit: bool) = ed.runEx("checktime")

proc cmdCommandLine(ed: Editor, count: int, explicit: bool) =
  ed.mode = emCommand
  ed.cmdline = ""

proc cmdSearchPrompt(ed: Editor, count: int, explicit: bool) = ed.openSearch(true)
proc cmdSearchPromptBackward(ed: Editor, count: int, explicit: bool) = ed.openSearch(false)

proc cmdVisualCommandLine(ed: Editor, count: int, explicit: bool) =
  ## : in visual mode: an ex command over the selected lines (:'<,'>).
  let region = regionFromSelection(ed.doc, ed.view.selection, ed.cursor)
  ed.visualMarks = {"<": region.start.row, ">": region.stop.row}.toTable
  ed.view.selection.reset()
  ed.mode = emCommand
  ed.cmdline = "'<,'>"

proc cmdVisualExit(ed: Editor, count: int, explicit: bool) =
  ed.view.selection.reset()
  ed.mode = emNormal

proc cmdRepeat(ed: Editor, count: int, explicit: bool) = ed.repeat(count, explicit)
proc cmdVisualChar(ed: Editor, count: int, explicit: bool) = ed.visual(smChar)
proc cmdVisualLine(ed: Editor, count: int, explicit: bool) = ed.visual(smLine)
proc cmdVisualBlock(ed: Editor, count: int, explicit: bool) = ed.visual(smBlock)
proc cmdClearSearch(ed: Editor, count: int, explicit: bool) = ed.search.reset()
proc cmdNextTab(ed: Editor, count: int, explicit: bool) = ed.nextTab()
proc cmdPrevTab(ed: Editor, count: int, explicit: bool) = ed.prevTab()

commands = {
  "delete_char": CommandProc(cmdDeleteChar),
  "put_after": cmdPutAfter,
  "put_before": cmdPutBefore,
  "insert": cmdInsert,
  "append": cmdAppend,
  "append_end": cmdAppendEnd,
  "insert_first_non_blank": cmdInsertFirstNonBlank,
  "insert_line_start": cmdInsertLineStart,
  "change_to_end": cmdChangeToEnd,
  "delete_to_end": cmdDeleteToEnd,
  "substitute_char": cmdSubstituteChar,
  "substitute_line": cmdSubstituteLine,
  "delete_char_before": cmdDeleteCharBefore,
  "yank_line": cmdYankLine,
  "replace_char": cmdReplaceChar,
  "join_lines": cmdJoinLines,
  "join_lines_raw": cmdJoinLinesRaw,
  "toggle_case": cmdToggleCase,
  "open_below": cmdOpenBelow,
  "open_above": cmdOpenAbove,
  "undo": cmdUndo,
  "redo": cmdRedo,
  "repeat": cmdRepeat,
  "visual_char": cmdVisualChar,
  "visual_line": cmdVisualLine,
  "visual_block": cmdVisualBlock,
  "visual_exit": cmdVisualExit,
  "command_line": cmdCommandLine,
  "write": cmdWrite,
  "write_force": cmdWriteForce,
  "quit": cmdQuit,
  "quit_force": cmdQuitForce,
  "quit_all": cmdQuitAll,
  "quit_all_force": cmdQuitAllForce,
  "write_quit": cmdWriteQuit,
  "write_all": cmdWriteAll,
  "write_quit_all": cmdWriteQuitAll,
  "reload": cmdReload,
  "check_files": cmdCheckFiles,
  "search_prompt": cmdSearchPrompt,
  "search_prompt_backward": cmdSearchPromptBackward,
  "visual_command_line": cmdVisualCommandLine,
  "clear_search": cmdClearSearch,
  "next_tab": cmdNextTab,
  "prev_tab": cmdPrevTab,
  "half_page_down": cmdHalfPageDown,
  "half_page_up": cmdHalfPageUp,
  "page_down": cmdPageDown,
  "page_up": cmdPageUp,
  "insert_exit": cmdInsertExit,
  "insert_newline": cmdInsertNewline,
  "insert_backspace": cmdInsertBackspace,
  "insert_delete": cmdInsertDelete,
}.toTable

# commands that manage undo themselves or change no text
noUndoStep = @["undo", "redo", "repeat", "next_tab", "prev_tab", "command_line",
               "search_prompt", "search_prompt_backward", "visual_command_line",
               # operator shortcuts: applyOperator opens and closes the step itself
               "change_to_end", "delete_to_end", "substitute_char", "substitute_line",
               "delete_char_before", "yank_line"]
for (name, _) in ExCommands: noUndoStep.add name

proc commandNames*(): seq[string] =
  ## Every command a keybind can name.
  for name in commands.keys: result.add name

# -- headless helpers ---------------------------------------------------------------

proc newHeadless*(lines: openArray[string], row = 0, col = 0,
                  settings = defaultSettings()): Editor =
  ## An editor with one tab holding `lines`, the cursor at (row, col).
  result = newEditor(settings)
  let t = newTab(lines, maxUndo = settings.maxUndo)
  t.view.cursor.pos = (row, col)
  result.addTab(t)

# -- user keybinds ------------------------------------------------------------------

proc applyUserKeys*(ed: Editor, table: openArray[(string, seq[(string, string)])]): seq[string] =
  ## Layer [keys.normal] / [keys.visual] / [keys.insert] from config.toml on
  ## the default keymaps (`apply_user_keys` in Python). Returns the problems
  ## (bad key names, unknown kinds or names); the other bindings still apply.
  let cmds = commandNames()
  for (mode, binds) in table:
    for (lhs, rhs) in binds:
      let where = "config.toml: [keys." & mode & "] \"" & lhs & "\""
      try:
        if parseKeys(lhs).len == 0:
          result.add where & ": no keys"
          continue
      except KeyNameError as e:
        result.add where & ": " & e.msg
        continue
      if rhs == "nop" or rhs.len == 0:
        ed.keymaps[mode].unbind(lhs)
        continue
      let colon = rhs.find(':')
      let kind = if colon >= 0: rhs[0 ..< colon] else: rhs
      let name = if colon >= 0: rhs[colon + 1 .. ^1] else: ""
      case kind
      of "ex":
        if name.strip.len == 0:
          result.add where & ": ex: needs a command, like ex:w"
          continue
      of "motion", "operator", "command", "textobject":
        var known: bool
        case kind
        of "motion":
          known = motionNamed(name) != nil or name in ["repeat_find", "repeat_find_reverse"]
        of "operator": known = name in ed.operatorTable
        of "command": known = name in cmds
        else:
          let u = name.find('_')
          let obj = if u > 0 and name[0 ..< u] in ["inner", "a"]: name[u + 1 .. ^1] else: name
          known = obj in textObjectTable
        if not known:
          result.add where & ": unknown " & kind & " '" & name &
                     "' (see void/config/keybinds.md)"
          continue
        if mode == "insert" and kind in ["operator", "textobject"]:
          result.add where & ": " & kind & "s can't be used in insert mode"
          continue
      else:
        result.add where & ": \"" & rhs & "\" should be motion:, operator:, " &
                   "command:, textobject: or ex:"
        continue
      let target = if kind == "textobject": "textobject" else: mode
      ed.keymaps[target].bind(lhs, rhs)

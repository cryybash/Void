## Files and tabs: the file half of `void/modes/editor.py` (the spec).
##
## Opening, saving (`:w`, `:w NAME`, `:saveas`, `:wq`, `:x`, `:wa`, `:wqa`),
## reloading (`:e`, `:e!`, autoread), closing tabs (`:tabc`), external-change
## checks (`:checktime`, focus, a timer, before `:w`) with the load/keep
## prompt, recent files, the crash journal (`journal.nim`: `:recover`,
## `:discard`) and persistent undo (`undofile.nim`, opt-in). The editor core
## sends every ex command it doesn't know to `exHook`; `install` plugs this
## module in.

import std/[options, os, strutils, unicode]
import ../voidcore/[editor, fileio, syntax]
import ./config, ./state, ./journal, ./undofile

type
  TabInfo* = ref object of RootObj
    ## The front end's data for one tab (`Tab.ui`).
    disk*: Option[FileSignature]   ## the file as last read, written or acknowledged
    highlighter*: Highlighter
    hlLang*: Lang
    journal*: Journal              ## crash-recovery journal, if on for this file
    recoverFile*: string           ## journal a crash left for this file (:recover)

  Files* = ref object
    ed*: Editor
    settings*: Settings
    filePrompt*: Tab               ## asking "load the file or keep yours?"
    beforeQuit*: proc ()           ## the app's cleanup on a normal exit
    swapCleaned, undoCleaned: bool  ## old leftovers deleted once per session

const NewFileName* = "[new]"

proc info*(t: Tab): TabInfo =
  if t.ui == nil: t.ui = TabInfo(hlLang: Lang.low)
  TabInfo(t.ui)

proc normalizePath*(path: string): string =
  ## Absolute, symlink-resolved path ("" stays "" = an unnamed buffer).
  if path.len == 0 or path == NewFileName: return ""
  let p = absolutePath(expandTilde(path))
  try:
    result = expandFilename(p)        # resolves symlinks; fails if missing
  except OSError:
    let dir = p.parentDir
    try: result = expandFilename(dir) / p.extractFilename
    except OSError: result = normalizedPath(p)

func isUnnamed*(t: Tab): bool = t.doc.path.len == 0

proc displayPath*(t: Tab): string =
  ## For the status bar: relative to the working directory when inside it, ~ for home.
  if t.isUnnamed: return NewFileName
  let path = t.doc.path
  let cwd = getCurrentDir()
  if path.startsWith(cwd & "/"): return path[cwd.len + 1 .. ^1]
  let home = getHomeDir().strip(leading = false, chars = {'/'})
  if home.len > 0 and path.startsWith(home & "/"): return "~" & path[home.len .. ^1]
  path

proc displayName*(t: Tab): string =
  let name = if t.isUnnamed: NewFileName else: t.doc.path.extractFilename
  if t.doc.modified: "● " & name else: name

proc newFileTab*(f: Files, path = "", lines: seq[string] = @[]): Tab =
  let d = newDocument(if lines.len > 0: lines else: @[""], path = normalizePath(path),
                      fmt = initFileFormat(f.settings.trailingNewline),
                      maxUndo = f.settings.maxUndo)
  newTab(d)

proc findTab*(f: Files, path: string): int =
  let target = normalizePath(path)
  if target.len == 0: return -1
  for i, t in f.ed.tabs:
    if t.doc.path == target: return i
  -1

proc loadTab*(f: Files, path: string): Tab =
  ## Open a file as a new Tab, or report why it can't be opened (nil).
  let full = normalizePath(path)
  let sig = fileSignature(full)       # before reading: a change after is seen later
  var d: Document
  try:
    d = openDocument(full, f.settings.trailingNewline, f.settings.maxUndo)
  except FileOpenError as e:
    f.ed.error(e.msg)
    return nil
  except OSError as e:
    f.ed.error(path & ": " & e.msg)
    return nil
  result = newTab(d)
  result.info.disk = sig
  if d.fmt.encoding == "latin-1":
    f.ed.notify(result.displayPath & ": not valid UTF-8, opened as latin-1 " &
                "(it will be saved as latin-1)")
  addRecentFile(full, f.settings.maxRecentFiles, f.settings.sensitivePaths)

# -- persistent undo (opt-in) ----------------------------------------------------------

proc undoFileOk(f: Files, t: Tab): bool =
  f.settings.persistentUndo and not t.isUnnamed and
    not isSensitive(t.doc.path, f.settings.sensitivePaths)

proc loadUndo(f: Files, t: Tab) =
  if not f.undoFileOk(t): return
  if not f.undoCleaned:
    f.undoCleaned = true
    undofile.cleanup(f.settings.persistentUndoMaxAgeDays)
  if fileExists(t.doc.path): discard undofile.load(t.doc)

proc saveUndo(f: Files, t: Tab) =
  if not f.undoFileOk(t): return
  try:
    undofile.write(t.doc, f.settings.persistentUndoMaxSteps)
  except CatchableError as e:
    f.ed.error("Couldn't save the undo history: " & e.msg)

# -- crash-recovery journal --------------------------------------------------------------

proc closeJournal*(t: Tab) =
  let info = t.info
  if info.journal != nil:
    info.journal.close()
    info.journal = nil

proc journalSaved(t: Tab) =
  if t.info.journal != nil: t.info.journal.saved(t.info.disk)

proc attachJournal*(f: Files, t: Tab) =
  ## Start journaling the tab's unsaved edits (if `swap_journal` is on), and
  ## report a journal a crash left behind for the file.
  if not f.settings.swapJournal or t.isUnnamed or t.info.journal != nil or
      isSensitive(t.doc.path, f.settings.sensitivePaths):
    return
  if not f.swapCleaned:
    f.swapCleaned = true
    journal.cleanup(f.settings.swapMaxAgeDays)
  let found = checkExisting(t.doc.path)
  case found.kind
  of fkInUse:
    f.ed.error("\"" & t.displayPath & "\" is open in another Void (pid " & $found.pid &
               "); not journaling it here")
    return
  of fkStale:
    t.info.recoverFile = found.file
    f.ed.error("\"" & t.displayPath & "\": unsaved changes from a crash were found. " &
               ":recover restores them, :discard deletes them")
    if found.older.len > 0:
      f.ed.error("Changes from an earlier crash were kept in " & found.older)
  of fkNone: discard
  t.info.journal = newJournal(t.doc, f.settings.swapMaxMb * 1024 * 1024, t.info.disk)

proc renamed(f: Files, t: Tab) =
  ## The tab's file name changed (:saveas, :w NAME): journal under the new name.
  t.closeJournal()
  f.attachJournal(t)

proc recoverCmd(f: Files, t: Tab, discardIt: bool) =
  let file = t.info.recoverFile
  if file.len == 0:
    f.ed.error("Nothing to recover for this file")
    return
  if not discardIt:
    var n: int
    try:
      n = recover(t.doc, file)
    except RecoverError as e:
      f.ed.error("Can't recover: " & e.msg)
      return
    t.view.cursor.clamp(t.doc)
    f.ed.notify("\"" & t.displayPath & "\": recovered " & $n & " change" &
                (if n != 1: "s" else: "") & " (u undoes it; :w to keep it)")
  discard tryRemoveFile(file)
  t.info.recoverFile = ""
  if discardIt: f.ed.notify("Crash journal deleted")

proc openFile*(f: Files, path: string): Tab =
  ## Switch to the file's tab, opening it if needed. nil if it can't be opened.
  let existing = f.findTab(path)
  if existing >= 0:
    f.ed.goToTab(existing)
    return f.ed.activeTab
  let t = f.loadTab(path)
  if t == nil: return nil
  f.ed.openTab(t)
  f.loadUndo(t)
  f.attachJournal(t)
  t

proc openFileNew*(f: Files, path: string): Tab =
  ## Open `path` in a new tab even when the file is already open (nil: failed).
  let t = f.loadTab(path)
  if t == nil: return nil
  f.ed.openTab(t)
  f.loadUndo(t)
  f.attachJournal(t)
  t

# -- external changes ---------------------------------------------------------------

proc sameAsBuffer(f: Files, t: Tab): bool =
  try:
    let (r, fmt) = loadFile(t.doc.path, f.settings.trailingNewline)
    fmt == t.doc.fmt and $r == t.doc.text
  except CatchableError:
    false

proc diskChanged(f: Files, t: Tab): bool =
  if t.isUnnamed: return false
  let sig = fileSignature(t.doc.path)
  sig.isSome and sig != t.info.disk

proc reloadTab*(f: Files, t: Tab, quiet = false): bool =
  ## Replace the buffer with the file on disk as one undo step. Only the lines
  ## that differ change, so the cursor and marks stay put.
  let sig = fileSignature(t.doc.path)
  var lines: seq[string]
  var fmt: FileFormat
  try:
    let (r, fm) = loadFile(t.doc.path, f.settings.trailingNewline)
    fmt = fm
    let fresh = newDocument(r)
    for line in fresh.lines: lines.add line
  except CatchableError as e:
    f.ed.error("Can't reload: " & e.msg)
    return false
  let d = t.doc
  let pos = t.view.cursor.pos
  var old: seq[string]
  for line in d.lines: old.add line
  var top = 0
  let limit = min(old.len, lines.len)
  while top < limit and old[top] == lines[top]: inc top
  var bottom = 0
  while bottom < limit - top and old[old.len - 1 - bottom] == lines[lines.len - 1 - bottom]:
    inc bottom
  if top < old.len or top < lines.len:
    let mid = lines[top ..< lines.len - bottom]
    if bottom > 0:                       # rows after the change survive
      var text = ""
      for l in mid: text.add l & "\n"
      d.replace((top, 0), (old.len - bottom, 0), text, origin = "reload")
    elif top < old.len and mid.len > 0:  # change runs to the end
      d.replace((top, 0), d.endPos, mid.join("\n"), origin = "reload")
    elif top > 0:                        # rows only added or dropped at the end
      var text = ""
      for l in mid: text.add "\n" & l
      d.replace((top - 1, old[top - 1].runeLen), d.endPos, text, origin = "reload")
    else:
      d.replace((0, 0), d.endPos, lines.join("\n"), origin = "reload")
  d.fmt = fmt
  d.markSaved()
  t.info.disk = sig
  t.journalSaved()
  t.view.cursor.pos = pos               # same line and column, like Vim
  t.view.cursor.clamp(d)
  if not quiet:
    f.ed.notify("\"" & t.displayPath & "\" changed on disk: reloaded (u undoes it)")
  true

proc filePromptMessage(f: Files, t: Tab) =
  f.ed.error("\"" & t.displayPath & "\" changed on disk and has unsaved changes here: " &
             "[l]oad the file (u undoes it) or [k]eep yours?")

proc checkExternal*(f: Files, only: seq[Tab] = @[]): bool =
  ## Look for files changed on disk by another program. An unmodified buffer
  ## is reloaded (`autoread`; one undo step); a modified one asks. Never while
  ## the user is typing: checked again later. True if anything happened.
  let ed = f.ed
  if ed.mode != emNormal or f.filePrompt != nil or ed.pager.isSome: return false
  let tabs = if only.len > 0: only else: ed.tabs
  for t in tabs:
    if t.isUnnamed: continue
    let sig = fileSignature(t.doc.path)
    if sig == t.info.disk: continue
    if sig.isNone:
      t.info.disk = sig
      result = true
      ed.error("\"" & t.displayPath & "\" was deleted on disk " &
               "(the buffer is kept; :w writes it again)")
      continue
    if not t.doc.modified and f.sameAsBuffer(t):
      t.info.disk = sig                 # touched, or rewritten with the same text
      t.journalSaved()
      continue
    result = true
    if not t.doc.modified and f.settings.autoread:
      discard f.reloadTab(t)
      continue
    f.filePrompt = t
    f.filePromptMessage(t)
    break                               # one question at a time

proc filePromptKey*(f: Files, k: string) =
  let t = f.filePrompt
  if k in ["l", "L"]:
    f.filePrompt = nil
    discard f.reloadTab(t)
  elif k in ["k", "K", "\x1b"]:
    f.filePrompt = nil
    t.info.disk = fileSignature(t.doc.path)   # acknowledged: :w may overwrite it
    f.ed.notify("Kept your version of \"" & t.displayPath & "\" (:w overwrites the file)")
  elif k notin [FocusIn, FocusOut]:
    f.filePromptMessage(t)

# -- saving -------------------------------------------------------------------------

proc writeFile(f: Files, path: string, d: Document): bool =
  if path.len == 0:
    f.ed.error("No file name (use :saveas <name>)")
    return false
  try:
    saveFile(path, d.rope, d.fmt)
    true
  except FileSaveError as e:
    f.ed.error("Save failed: " & e.msg)
    false
  except CatchableError as e:
    f.ed.error("Save failed: " & e.msg)
    false

proc saveTab*(f: Files, t: Tab, force = false): bool =
  if not force and f.diskChanged(t) and not (not t.doc.modified and f.sameAsBuffer(t)):
    f.ed.error("\"" & t.displayPath & "\" changed on disk since Void read it " &
               "(:w! overwrites it, :e! loads it)")
    return false
  if not f.writeFile(t.doc.path, t.doc): return false
  t.info.disk = fileSignature(t.doc.path)
  t.doc.markSaved()
  t.journalSaved()
  f.saveUndo(t)
  let extra = t.doc.fmt.describe()
  f.ed.notify("\"" & t.displayPath & "\" written, " & $t.doc.len & "L" &
              (if extra.len > 0: " [" & extra & "]" else: ""))
  true

proc saveAs*(f: Files, t: Tab, name: string): bool =
  ## Save the buffer as `name`; the tab takes that path (Vim's :saveas).
  let full = normalizePath(name)
  if full.len == 0:
    f.ed.error("No file name")
    return false
  let old = t.doc.path
  t.doc.path = full
  if not f.writeFile(full, t.doc):
    t.doc.path = old
    return false
  t.info.disk = fileSignature(full)
  t.doc.markSaved()
  t.journalSaved()
  f.saveUndo(t)
  addRecentFile(full, f.settings.maxRecentFiles, f.settings.sensitivePaths)
  f.renamed(t)
  let extra = t.doc.fmt.describe()
  f.ed.notify("\"" & full & "\" written, " & $t.doc.len & "L" &
              (if extra.len > 0: " [" & extra & "]" else: ""))
  true

proc writeTo(f: Files, t: Tab, name: string) =
  ## :w NAME. An unnamed buffer takes the name; otherwise a copy is written
  ## and the buffer keeps its own file and modified state (Vim).
  if t.isUnnamed:
    t.doc.path = normalizePath(name)
    if f.saveTab(t):
      addRecentFile(t.doc.path, f.settings.maxRecentFiles, f.settings.sensitivePaths)
      f.renamed(t)
    else:
      t.doc.path = ""
    return
  if f.writeFile(normalizePath(name), t.doc):
    f.ed.notify("\"" & name & "\" written, " & $t.doc.len & "L")

proc unsavedNames(tabs: seq[Tab]): string =
  var names: seq[string]
  for t in tabs: names.add t.displayPath
  names.join(", ")

proc quit(f: Files) =
  for t in f.ed.tabs: t.closeJournal()     # a normal exit leaves nothing to recover
  if f.beforeQuit != nil: f.beforeQuit()
  f.ed.running = false

proc closeTabAt*(f: Files, index: int, force = false): (bool, string) =
  ## Close tab `index` (the agent's editor/tab). (closed, why not).
  let ed = f.ed
  if index notin 0 ..< ed.tabs.len: return (false, "no such tab")
  let t = ed.tabs[index]
  if ed.tabs.len <= 1: return (false, "the last tab can't be closed (use :q)")
  if t.doc.modified and not force:
    return (false, "\"" & t.displayPath & "\" has unsaved changes (add ! to override)")
  if t.info.highlighter != nil: t.info.highlighter.close()
  t.closeJournal()
  ed.closeTab(index)
  (true, "")

proc closeTab*(f: Files, force = false): bool =
  let (ok, why) = f.closeTabAt(f.ed.activeIndex, force)
  if not ok: f.ed.error(why)
  ok

proc modifiedTabs(f: Files): seq[Tab] =
  for t in f.ed.tabs:
    if t.doc.modified: result.add t

proc exCommand*(f: Files, cmd: string): bool =
  ## The ex commands about files and tabs. false: not ours.
  let ed = f.ed
  if ed.tabs.len == 0: return false
  let t = ed.activeTab
  var others: seq[Tab]
  for o in ed.tabs:
    if o != t and o.doc.modified: others.add o
  result = true
  case cmd
  of "w", "w!":
    discard f.saveTab(t, force = cmd == "w!")
  of "wq", "x", "wq!", "x!":
    if (cmd[0] == 'x' and not t.doc.modified) or f.saveTab(t, force = cmd.endsWith("!")):
      if others.len > 0:
        ed.error("Other tabs have unsaved changes: " & unsavedNames(others) &
                 " (:wqa to save all, :qa! to discard)")
      else:
        f.quit()
  of "q", "qa", "qall":
    let unsaved = f.modifiedTabs()
    if unsaved.len > 0:
      ed.error("No write since last change: " & unsavedNames(unsaved) & " (add ! to override)")
    else:
      f.quit()
  of "q!", "qa!", "qall!":
    f.quit()
  of "wa", "wall", "wqa", "wqall", "xa", "xall":
    var failed: seq[Tab]
    for m in f.modifiedTabs():
      if not f.saveTab(m): failed.add m
    if cmd notin ["wa", "wall"]:
      if failed.len > 0:
        ed.error("Not quitting; couldn't save: " & unsavedNames(failed))
      else:
        f.quit()
  of "tabc", "tabclose", "tabc!", "tabclose!":
    discard f.closeTab(force = cmd.endsWith("!"))
  of "tabnew", "tabnew!":
    f.ed.openTab(f.newFileTab())       # a blank [No Name] tab
  of "e", "edit", "e!", "edit!":
    if t.isUnnamed:
      ed.error("No file name")
    elif t.doc.modified and not cmd.endsWith("!"):
      ed.error("\"" & t.displayPath & "\" has unsaved changes (:e! discards them)")
    elif f.reloadTab(t, quiet = true):
      ed.notify("\"" & t.displayPath & "\" reloaded, " & $t.doc.len & "L")
  of "checkt", "checktime":
    if not f.checkExternal():
      ed.notify("No files changed on disk")
  of "config":
    let p = configPath()
    if not fileExists(p):
      try:
        createDir(p.parentDir)
        writeFile(p, "# Void config. Every setting: docs/configuration.md in the Void repository\n" &
                    "# (https://github.com/cryybash/Void/blob/main/docs/configuration.md)\n")
      except CatchableError as e:
        ed.error("Can't create " & p & ": " & e.msg)
        return
    discard f.openFile(p)
  of "recover", "rec":
    f.recoverCmd(t, discardIt = false)
  of "discard":
    f.recoverCmd(t, discardIt = true)
  else:
    if cmd.startsWith("w ") and cmd[2 .. ^1].strip.len > 0:
      f.writeTo(t, cmd[2 .. ^1].strip)
    elif cmd.startsWith("tabnew "):
      let path = cmd.split(' ', 1)[1].strip
      if path.len > 0: discard f.openFileNew(path)
    elif cmd.startsWith("e ") or cmd.startsWith("edit "):
      let path = cmd.split(' ', 1)[1].strip
      if path.len > 0: discard f.openFile(path)
    elif cmd.startsWith("saveas "):
      let name = cmd[7 .. ^1].strip
      if name.len > 0:
        let old = t.doc.path
        t.doc.path = normalizePath(name)
        if f.saveTab(t):
          addRecentFile(t.doc.path, f.settings.maxRecentFiles, f.settings.sensitivePaths)
          f.renamed(t)
        else:
          t.doc.path = old
    else:
      result = false

proc install*(f: Files) =
  ## Route the editor's unknown ex commands here; check files on tab switches.
  let files = f
  f.ed.exHook = proc (ed: Editor, cmd: string): bool = files.exCommand(cmd)
  f.ed.onEnterTab = proc (ed: Editor) =
    if ed.tabs.len > 0: discard files.checkExternal(@[ed.activeTab])

proc newFiles*(ed: Editor, settings: Settings): Files =
  result = Files(ed: ed, settings: settings)
  result.install()

## The file finder (Ctrl-F): a panel on the right that browses the folders
## like the Python build's (j/k, Enter, h, `.` hidden files, r refresh) and,
## new here, finds any file under the folder by typing `/` and a fuzzy query
## (`voidcore/fuzzy.nim`, fzf-style scores).
##
## Keys while it has the focus: j/k or the arrows move, PageUp/PageDown jump,
## Enter opens a file or enters a folder, h/Left goes up, `.` shows hidden
## files, r re-reads the folder, `/` starts a query (typing filters, Backspace
## deletes, Enter opens the best hit, Esc ends the query), Esc gives the focus
## back to the editor. Ctrl-F from the panel hides it.
##
## Privacy: the listing is read when asked and kept in memory only.

import std/[algorithm, os, strutils, unicode]
import ../voidcore/fuzzy
import ./term, ./theme, ./draw

const
  ToggleKey* = "\x06"        ## Ctrl-F
  MaxProjectFiles* = 100_000
  SkipDirs = [".git", ".hg", ".svn", "node_modules", "__pycache__", ".venv", "venv",
              ".mypy_cache", ".pytest_cache", ".tox", "nimcache", "target", "dist", "build"]

type
  FinderResult* = enum frNone, frBlur, frOpen
  Finder* = ref object
    visible*, focused*: bool
    width*: int
    cwd*: string
    showHidden*: bool
    entries*: seq[string]      ## browsing: "../", "dir/", "file"
    selected*: int
    top: int
    querying*: bool
    query*: string
    project: seq[string]       ## every file under `projectRoot` (relative), read on `/`
    projectRoot: string
    truncated: bool
    hits*: seq[string]         ## query results, best first
    opened*: string            ## frOpen: the file to open
    rect*: Rect

proc refresh*(f: Finder) =
  var dirs, files: seq[string]
  try:
    for kind, path in walkDir(f.cwd, relative = true):
      if not f.showHidden and path.startsWith("."): continue
      case kind
      of pcDir, pcLinkToDir: dirs.add path & "/"
      else: files.add path
  except OSError:
    discard
  dirs.sort()
  files.sort()
  f.entries = @["../"] & dirs & files
  f.selected = 0
  f.top = 0

proc newFinder*(width: int, cwd = getCurrentDir()): Finder =
  Finder(width: max(width, 12), cwd: cwd)

proc loadProject(f: Finder) =
  if f.projectRoot == f.cwd and f.project.len > 0: return
  f.project.setLen 0
  f.truncated = false
  f.projectRoot = f.cwd
  var stack = @[""]
  while stack.len > 0 and not f.truncated:
    let rel = stack.pop()
    var subdirs: seq[string]
    try:
      for kind, name in walkDir(f.cwd / rel, relative = true):
        if not f.showHidden and name.startsWith("."): continue
        let path = if rel.len > 0: rel & "/" & name else: name
        case kind
        of pcDir:
          if name notin SkipDirs: subdirs.add path
        of pcLinkToDir: discard          # no cycles through links
        else:
          f.project.add path
          if f.project.len >= MaxProjectFiles:
            f.truncated = true
            break
    except OSError:
      discard
    subdirs.sort(order = SortOrder.Descending)
    stack.add subdirs
  f.project.sort()

proc filter(f: Finder) =
  f.hits.setLen 0
  f.selected = 0
  f.top = 0
  if f.query.len == 0:
    f.hits = f.project[0 ..< min(f.project.len, 500)]
    return
  for h in fuzzyFilter(f.query, f.project):
    f.hits.add f.project[h.index]
    if f.hits.len >= 500: break

proc show*(f: Finder) =
  if not f.visible:
    f.visible = true
    f.refresh()
  f.focused = true

proc count(f: Finder): int = (if f.querying: f.hits.len else: f.entries.len)

proc move(f: Finder, n: int) =
  f.selected = clamp(f.selected + n, 0, max(f.count - 1, 0))

proc up(f: Finder) =
  f.cwd = f.cwd.parentDir
  f.querying = false
  f.refresh()

proc enter(f: Finder): FinderResult =
  if f.querying:
    if f.hits.len == 0: return frNone
    f.opened = f.projectRoot / f.hits[f.selected]
    return frOpen
  if f.entries.len == 0: return frNone
  let e = f.entries[f.selected]
  if e == "../":
    f.up()
  elif e.endsWith("/"):
    f.cwd = f.cwd / e[0 ..< ^1]
    f.refresh()
  else:
    f.opened = f.cwd / e
    return frOpen
  frNone

proc key*(f: Finder, k: string): FinderResult =
  ## One key while the panel has the focus.
  case k
  of "KEY_DOWN": f.move(1)
  of "KEY_UP": f.move(-1)
  of "KEY_NPAGE": f.move(10)
  of "KEY_PPAGE": f.move(-10)
  of "\n", "\r": return f.enter()
  of "\x1b":
    if f.querying:
      f.querying = false
      f.selected = 0
      f.top = 0
    else:
      return frBlur
  else:
    if f.querying:
      if k == "\x7f" or k == "\b":
        if f.query.len > 0:             # drop the last code point
          var i = f.query.high
          while i > 0 and (ord(f.query[i]) and 0xC0) == 0x80: dec i
          f.query.setLen i
        f.filter()
      elif k.len > 0 and k[0] >= ' ' and not k.startsWith("KEY_") and not k.startsWith("\x1b"):
        f.query.add k
        f.filter()
      return frNone
    case k
    of "j": f.move(1)
    of "k": f.move(-1)
    of "h", "KEY_LEFT", "-": f.up()
    of "l", "KEY_RIGHT": return f.enter()
    of ".":
      f.showHidden = not f.showHidden
      f.project.setLen 0
      f.refresh()
    of "r":
      f.project.setLen 0
      f.refresh()
    of "/":
      f.querying = true
      f.query = ""
      f.loadProject()
      f.filter()
    else: discard
  frNone

proc draw*(f: Finder, g: var Grid, r: Rect, th: Theme) =
  f.rect = r
  if r.w < 4 or r.h < 3: return
  for y in r.y ..< r.y + r.h:
    g.fill(r.x, y, r.w)
    g.put(r.x - 1, y, "│", th.styles[rPanelBorder].fg)
  let ts = if f.focused: th.styles[rPanelTitle] else: th.styles[rStatus]
  g.fill(r.x, r.y, r.w, ts.fg, ts.bg, ts.attrs)
  g.put(r.x, r.y, " Files" & (if f.focused: "  [Esc: editor]" else: ""), ts.fg, ts.bg,
        ts.attrs, maxX = r.x + r.w)
  let name = f.cwd.extractFilename
  g.put(r.x + 1, r.y + 1, (if name.len > 0: name else: f.cwd) & "/", th.styles[rDim].fg,
        maxX = r.x + r.w)
  var listTop = r.y + 2
  if f.querying:
    var line = "/" & f.query
    if f.truncated: line.add "  (first " & $MaxProjectFiles & " files)"
    g.put(r.x + 1, listTop, line, th.styles[rSearch].fg, maxX = r.x + r.w)
    inc listTop
  let rows = r.y + r.h - listTop
  if rows <= 0: return
  let items = if f.querying: f.hits else: f.entries
  if f.selected >= f.top + rows: f.top = f.selected - rows + 1
  if f.selected < f.top: f.top = f.selected
  for i in 0 ..< rows:
    let idx = f.top + i
    if idx >= items.len: break
    let e = items[idx]
    let y = listTop + i
    if idx == f.selected and f.focused:
      let st = th.styles[rVisual]
      g.fill(r.x, y, r.w, st.fg, st.bg, st.attrs)
      g.put(r.x + 1, y, e, st.fg, st.bg, st.attrs, maxX = r.x + r.w)
    elif e.endsWith("/"):
      g.put(r.x + 1, y, e, th.styles[rKeyword].fg, attrs = {aBold}, maxX = r.x + r.w)
    else:
      g.put(r.x + 1, y, e, maxX = r.x + r.w)

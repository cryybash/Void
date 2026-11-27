## Drawing the editor into a cell grid: tab bar, gutter, syntax-coloured
## lines, indent guides, search matches, the matching bracket, the visual
## selection, the status bar, the `:` / `/` prompt and the message pager.
## A port of `void/ui/display.py` + `draw_editor` in `void/app.py`.
##
## Extra layers the Python app doesn't have are drawn by their own modules
## on top (agent hunks: `review.nim`, the agent panel: `panel.nim`).

import std/[options, strutils, tables, unicode]
import ../voidcore/[editor, search, syntax, textwidth]
import ./term, ./theme, ./config, ./files

type
  Rect* = object
    x*, y*, w*, h*: int

  EditorArea* = object
    ## Where the text of the active tab is drawn, as laid out for this frame.
    text*: Rect          ## the text rows (gutter included)
    gutter*: int         ## gutter width
    status*: int         ## status bar row
    rowY*: seq[int]      ## screen row of buffer row vp.row + i (-1: not shown)

  VirtualLine* = object
    ## A line drawn between buffer lines that isn't in the buffer (a proposed hunk).
    text*: string
    role*: Role
    mark*: string        ## gutter mark ("+")

  Decor* = object
    ## Extra layers for the active buffer (agent hunks).
    rowRole*: Table[int, Role]                 ## restyle whole buffer rows
    marks*: Table[int, (string, Role)]         ## gutter mark per buffer row
    before*: Table[int, seq[VirtualLine]]      ## virtual lines above a row (row = len: at the end)

const Pairs = [('(', ')', 1), (')', '(', -1), ('[', ']', 1), (']', '[', -1),
               ('{', '}', 1), ('}', '{', -1)]

proc paint(g: var Grid, x, y: int, s: string, style: Style, maxX = -1): int {.discardable.} =
  g.put(x, y, s, style.fg, style.bg, style.attrs, maxX = maxX)

proc restyle(g: var Grid, x, y, w: int, s: Style, keepBg = false) =
  g.style(x, y, w, s.fg, s.bg, s.attrs, keepFg = s.fg.isDefault, keepBg = keepBg or s.bg.isDefault)

func lineNumWidth*(d: Document): int = len($d.len) + 1

proc xOfByte(line: string, b: int, tabWidth: int): int {.inline.} =
  displayWidth(line.toOpenArray(0, min(b, line.len) - 1), tabWidth)

proc spanToScreen(line: string, startCol, endCol: int, area: EditorArea, viewCol,
                  tabWidth: int): (int, int) =
  ## Screen x range [a, b) of code points startCol ..< endCol (clipped; a >= b: hidden).
  let x0 = colToX(line, startCol, tabWidth)
  let x1 = colToX(line, endCol, tabWidth)
  let left = area.text.x + area.gutter
  let right = area.text.x + area.text.w
  (max(left, left + x0 - viewCol), min(right, left + x1 - viewCol))

proc scrollTo*(vp: var Viewport, d: Document, c: Cursor, gutter, margin, tabWidth: int): int =
  ## Move the view so the cursor is visible (never moves the cursor). Returns
  ## the cursor's display column. `Viewport.scroll_to` in Python.
  if c.row < vp.row: vp.row = c.row
  elif c.row > vp.row + vp.nRows - 1: vp.row = c.row - vp.nRows + 1
  let maxRow = max(d.bottom - vp.nRows + 1, 0)
  if vp.row > maxRow: vp.row = maxRow
  let usable = max(vp.nCols - gutter, 1)
  let m = min(margin, max((usable - 1) div 2, 0))
  result = colToX(d[c.row], c.col, tabWidth)
  if result - vp.col >= usable - m: vp.col = result - usable + m + 1
  elif result - vp.col < m: vp.col = max(result - m, 0)

func roleOf(k: TokenKind): Role =
  case k
  of tkNormal: rNormal
  of tkKeyword: rKeyword
  of tkString: rString
  of tkComment: rComment
  of tkNumber: rNumber
  of tkBuiltin: rBuiltin
  of tkDecorator: rDecorator
  of tkDefinition: rDefinition
  of tkFuncName: rFuncName
  of tkBool: rBool

proc highlighterFor(t: Tab): Highlighter =
  let lang = detectLanguage(t.doc.path)
  let info = t.info
  if info.highlighter == nil or info.hlLang != lang:
    if info.highlighter != nil: info.highlighter.close()
    info.highlighter = newHighlighter(t.doc, lang)
    info.hlLang = lang
  info.highlighter

proc layoutRows(area: var EditorArea, d: Document, vp: var Viewport, cursorRow: int,
                decor: Decor): seq[(int, int)] =
  ## Screen rows for the buffer rows and virtual lines from vp.row down:
  ## (buffer row, -1) or (row the virtual line sits above, its index). The
  ## view scrolls further down if virtual lines would push the cursor out.
  proc build(area: var EditorArea, top: int): seq[(int, int)] =
    area.rowY.setLen 0
    var row = top
    while result.len < area.text.h and row <= d.len:
      if row in decor.before:
        for vi in 0 ..< decor.before[row].len:
          if result.len >= area.text.h: break
          result.add (row, vi)
      if row == d.len or result.len >= area.text.h: break
      area.rowY.add area.text.y + result.len
      result.add (row, -1)
      inc row
  result = build(area, vp.row)
  while cursorRow - vp.row >= area.rowY.len and vp.row < cursorRow:
    inc vp.row
    result = build(area, vp.row)

proc drawTabBar*(g: var Grid, ed: Editor, th: Theme, width: int) =
  g.fill(0, 0, width)
  var x = 0
  for i, t in ed.tabs:
    let name = " " & t.displayName & " "
    let w = displayWidth(name, 1)
    if x + w >= width: break
    let s = if i == ed.activeIndex: th.styles[rTabActive] else: th.styles[rTabInactive]
    g.paint(x, 0, name, s)
    x += w

proc leadingIndent(line: string): int =
  ## Code points of leading whitespace (Python: len(line) - len(line.lstrip())).
  for r in line.runes:
    if not r.isWhiteSpace: break
    inc result

proc isBlank(line: string): bool =
  for r in line.runes:
    if not r.isWhiteSpace: return false
  true

proc contextIndent(d: Document, row: int): int =
  ## The indent a blank line belongs to: from the nearest non-blank lines.
  result = 0
  for look in row + 1 ..< min(row + 50, d.len):
    let l = d[look]
    if not l.isBlank:
      result = l.leadingIndent
      break
  for look in countdown(row - 1, max(row - 50, 0)):
    let l = d[look]
    if not l.isBlank:
      let above = l.leadingIndent
      result = if result > 0: min(result, above) else: above
      break

proc drawIndentGuides(g: var Grid, d: Document, vp: Viewport, c: Cursor, area: EditorArea,
                      th: Theme, tabWidth: int) =
  # the indent level the cursor belongs to, and how far that block reaches
  var activeLevel = -1
  let cline = d[c.row]
  let cIndent = if not cline.isBlank: cline.leadingIndent else: contextIndent(d, c.row)
  if cIndent > 0: activeLevel = (cIndent - 1) div tabWidth
  if c.col mod tabWidth == 0:
    let gl = c.col div tabWidth
    let lineIndent = if not cline.isBlank: cline.leadingIndent else: cIndent
    if gl < lineIndent div tabWidth: activeLevel = gl
  var top, bot = -1
  if activeLevel >= 0:
    let need = (activeLevel + 1) * tabWidth
    top = c.row
    for row in countdown(c.row - 1, max(0, c.row - 2000)):
      let l = d[row]
      if not l.isBlank and l.leadingIndent < need: break
      top = row
    bot = c.row
    for row in c.row + 1 ..< min(d.len, c.row + 2000):
      let l = d[row]
      if not l.isBlank and l.leadingIndent < need: break
      bot = row
  let left = area.text.x + area.gutter
  let right = area.text.x + area.text.w
  for i in 0 ..< area.rowY.len:
    let row = vp.row + i
    let line = d[row]
    let blankLine = line.isBlank
    let indent = if not blankLine: line.leadingIndent else: contextIndent(d, row)
    let indentX = if not blankLine: colToX(line, indent, tabWidth) else: indent
    for level in 0 ..< indentX div tabWidth:
      let x = level * tabWidth
      let sx = left + x - vp.col
      if sx < left or sx >= right: continue
      let ci = xToCol(line, x, tabWidth)
      if ci < line.runeLen:
        let ch = line.runeAtPos(ci)
        if ch != Rune(' ') and ch != Rune('\t'): continue
      let active = level == activeLevel and row >= top and row <= bot
      let s = if active: th.styles[rIndentActive] else: th.styles[rIndent]
      g.paint(sx, area.rowY[i], "│", s)

proc drawSearch(g: var Grid, ed: Editor, d: Document, vp: Viewport, area: EditorArea,
                th: Theme, tabWidth: int) =
  let s = ed.search
  var pat: Pattern
  var current = none(Pos)
  if ed.searchPreview.isSome:
    pat = ed.searchPreview.get
  elif s.active and s.pattern.isSome:
    pat = s.pattern.get
    current = s.current
  else:
    return
  for i in 0 ..< area.rowY.len:
    let row = vp.row + i
    let line = d[row]
    for (a, b) in pat.lineSpans(line):
      let (x0, x1) = spanToScreen(line, a, max(b, a + 1), area, vp.col, tabWidth)
      if x1 <= x0: continue
      let role = if current.isSome and current.get == (row, a): rSearchCur else: rSearch
      g.restyle(x0, area.rowY[i], x1 - x0, th.styles[role])

proc drawMatchingPair(g: var Grid, d: Document, vp: Viewport, c: Cursor, area: EditorArea,
                      th: Theme, tabWidth: int) =
  let line = d[c.row]
  if c.col >= line.runeLen: return
  let ch = line.runeAtPos(c.col)
  var mr, mc = -1
  for (open, close, dir) in Pairs:
    if ch != Rune(open): continue
    var depth = 0
    var r = c.row
    var col = c.col
    var budget = 200_000               # never scan a huge file on every frame
    block scan:
      while r >= 0 and r < d.len:
        let s = d[r].toRunes
        if col < 0: col = s.len - 1
        while col >= 0 and col < s.len:
          dec budget
          if budget <= 0: break scan
          if s[col] == Rune(open): inc depth
          elif s[col] == Rune(close):
            dec depth
            if depth == 0:
              mr = r
              mc = col
              break scan
          col += dir
        r += dir
        col = if dir == 1: 0 else: -1
    break
  if mr < 0 and (ch == Rune('"') or ch == Rune('\'')):
    let s = line.toRunes
    var before = 0
    for i in 0 ..< c.col:
      if s[i] == ch: inc before
    if before mod 2 == 0:
      for i in c.col + 1 ..< s.len:
        if s[i] == ch:
          mr = c.row; mc = i; break
    else:
      for i in countdown(c.col - 1, 0):
        if s[i] == ch:
          mr = c.row; mc = i; break
  if mr < 0: return
  for (r, col) in [(mr, mc), (c.row, c.col)]:
    let i = r - vp.row
    if i < 0 or i >= area.rowY.len: continue
    let (x0, x1) = spanToScreen(d[r], col, col + 1, area, vp.col, tabWidth)
    if x1 > x0: g.restyle(x0, area.rowY[i], x1 - x0, th.styles[rMatchPair])

proc drawSelection(g: var Grid, d: Document, view: View, area: EditorArea, th: Theme,
                   tabWidth: int) =
  let sel = view.selection
  if not sel.active: return
  let vp = view.viewport
  let c = view.cursor
  let (ar, ac, cr, cc) = (sel.anchorRow, sel.anchorCol, c.row, c.col)
  let s = th.styles[rVisual]
  for i in 0 ..< area.rowY.len:
    let row = vp.row + i
    let y = area.rowY[i]
    let line = d[row]
    let n = line.runeLen
    var a, b: int
    case sel.mode
    of smChar, smNone:
      let (sr, sc, er, ec) = if (ar, ac) <= (cr, cc): (ar, ac, cr, cc) else: (cr, cc, ar, ac)
      if row < sr or row > er: continue
      a = if row == sr: sc else: 0
      b = if row == er: min(ec, n - 1) else: n - 1
    of smLine:
      if row < min(ar, cr) or row > max(ar, cr): continue
      a = 0
      b = n - 1
      let (x0, _) = spanToScreen(line, n, n, area, vp.col, tabWidth)
      let right = area.text.x + area.text.w
      if right > x0: g.restyle(x0, y, right - x0, s)
    of smBlock:
      if row < min(ar, cr) or row > max(ar, cr): continue
      a = min(ac, cc)
      b = min(max(ac, cc), n - 1)
    if b < a: continue
    let (x0, x1) = spanToScreen(line, a, min(b + 1, n), area, vp.col, tabWidth)
    if x1 > x0: g.restyle(x0, y, x1 - x0, s)

proc drawLines(g: var Grid, t: Tab, area: EditorArea, rows: seq[(int, int)], th: Theme,
               s: Settings, decor: Decor) =
  let d = t.doc
  let vp = t.view.viewport
  let hl = highlighterFor(t)
  var toks: seq[Token]
  let left = area.text.x + area.gutter
  let width = area.text.w - area.gutter
  for i, (row, vi) in rows:
    let y = area.text.y + i
    if vi >= 0:                                   # a virtual line (a proposed hunk)
      let v = decor.before[row][vi]
      let st = th.styles[v.role]
      g.fill(area.text.x, y, area.text.w, st.fg, st.bg, st.attrs)
      if area.gutter > 0:
        g.paint(area.text.x, y, align(v.mark, area.gutter - 1) & " ", st)
      let seg = renderSegment(v.text, 0, vp.col, width, s.tabWidth)
      g.paint(left + seg.offset, y, seg.visible, st, maxX = left + width)
      continue
    if s.showLineNumbers or row in decor.marks:
      if row in decor.marks:
        let (mark, role) = decor.marks[row]
        g.paint(area.text.x, y, align(mark, max(area.gutter - 1, 1)) & " ", th.styles[role],
                maxX = left)
      else:
        let num = align($(row + 1), area.gutter - 1) & " "
        g.paint(area.text.x, y, num,
                th.styles[if row == t.view.cursor.row: rLineNumCur else: rLineNum])
    hl.tokens(row, toks)
    let line = hl.lastLine
    let seg = renderSegment(line, 0, vp.col, width, s.tabWidth)
    var base = th.styles[rNormal]
    if row == t.view.cursor.row:
      base.attrs = base.attrs + th.styles[rCursorLine].attrs
      if not th.styles[rCursorLine].bg.isDefault: base.bg = th.styles[rCursorLine].bg
      if not base.bg.isDefault: g.fill(left, y, width, bg = base.bg)
    g.paint(left + seg.offset, y, seg.visible, base, maxX = left + width)
    for tk in toks:
      if tk.kind == tkNormal: continue
      let x0 = xOfByte(line, tk.start.int, s.tabWidth) - vp.col
      let x1 = xOfByte(line, tk.stop.int, s.tabWidth) - vp.col
      let a = max(x0, 0)
      let b = min(x1, width)
      if b > a:
        var st = th.styles[roleOf(tk.kind)]
        st.attrs = st.attrs + base.attrs
        g.restyle(left + a, y, b - a, st)
    if row in decor.rowRole:
      let st = th.styles[decor.rowRole[row]]
      g.style(left, y, width, st.fg, st.bg, st.attrs, keepFg = st.fg.isDefault,
              keepBg = st.bg.isDefault)

proc drawStatus*(g: var Grid, ed: Editor, t: Tab, y, width: int, th: Theme,
                 message: Option[(MessageKind, string)], displayCol: int, extra = "") =
  if message.isSome:
    let (kind, text) = message.get
    let s = th.styles[if kind == mkError: rError else: rStatus]
    g.fill(0, y, width, s.fg, s.bg, s.attrs)
    g.paint(0, y, " " & text, s, maxX = width)
    return
  let s = th.styles[rStatus]
  g.fill(0, y, width, s.fg, s.bg, s.attrs)
  let mode = " -- " & ($ed.mode).toUpperAscii & " -- "
  var x = g.paint(0, y, mode, th.styles[rStatusMode])
  let search = ed.search
  var info = ""
  if search.confirming:
    info = "Replace with '" & search.replacement & "'? (y/n/a/q) " & search.matchInfo()
  elif search.active:
    info = search.matchInfo(t.doc)
  var left = " " & t.displayPath & (if t.doc.modified: " [+]" else: "")
  if info.len > 0: left.add "  " & info
  if extra.len > 0: left.add "  " & extra
  let right = "Ln " & $(t.view.cursor.row + 1) & ", Col " & $(displayCol + 1) & " "
  let rw = displayWidth(right, 1)
  x = g.paint(x, y, left, s, maxX = max(x, width - rw - 1))
  g.paint(max(width - rw, x + 1), y, right, s, maxX = width)

proc drawPager*(g: var Grid, lines: seq[(MessageKind, string)], area: Rect, th: Theme) =
  let shown = lines[max(0, lines.len - max(area.h - 1, 1)) .. ^1]
  let top = area.y + area.h - shown.len - 1
  for i, (kind, text) in shown:
    g.fill(area.x, top + i, area.w)
    let st = if kind == mkError: Style(fg: th.styles[rError].bg, attrs: {aBold})
             else: th.styles[rNormal]
    g.paint(area.x, top + i, text, st, maxX = area.x + area.w)
  g.fill(area.x, area.y + area.h - 1, area.w)
  g.paint(area.x, area.y + area.h - 1, "Press any key to continue", th.styles[rNormal],
          maxX = area.x + area.w)

proc drawEditor*(g: var Grid, ed: Editor, area: var EditorArea, th: Theme, s: Settings,
                 message: Option[(MessageKind, string)], statusWidth: int,
                 statusExtra = "", decor = Decor()): (int, int) =
  ## Draw the active tab in `area.text` and the status bar; returns the
  ## cursor's screen position, or (-1, -1) when it shouldn't show.
  let t = ed.activeTab
  let d = t.doc
  t.view.viewport.nRows = area.text.h
  t.view.viewport.nCols = area.text.w
  area.gutter = if s.showLineNumbers: lineNumWidth(d) else: 0
  if decor.marks.len > 0: area.gutter = max(area.gutter, 3)
  let cursorX = t.view.viewport.scrollTo(d, t.view.cursor, area.gutter, s.scrollMargin,
                                         s.tabWidth)
  let rows = layoutRows(area, d, t.view.viewport, t.view.cursor.row, decor)
  let vp = t.view.viewport
  drawLines(g, t, area, rows, th, s, decor)
  if s.showIndentGuides:
    drawIndentGuides(g, d, vp, t.view.cursor, area, th, s.tabWidth)
  drawSearch(g, ed, d, vp, area, th, s.tabWidth)
  drawMatchingPair(g, d, vp, t.view.cursor, area, th, s.tabWidth)
  drawSelection(g, d, t.view, area, th, s.tabWidth)
  drawStatus(g, ed, t, area.status, statusWidth, th, message, cursorX, statusExtra)
  if ed.pager.isSome:
    drawPager(g, ed.pager.get, area.text, th)
    return (-1, -1)
  if ed.mode in {emCommand, emSearch}:
    let prefix = if ed.mode == emCommand: ":" elif ed.searchForward: "/" else: "?"
    let y = area.text.y + area.text.h - 1
    g.fill(area.text.x, y, area.text.w)
    let endX = g.paint(area.text.x, y, prefix & ed.cmdline, th.styles[rNormal],
                       maxX = area.text.x + area.text.w)
    return (min(endX, area.text.x + area.text.w - 1), y)
  let ci = t.view.cursor.row - vp.row
  let sy = if ci >= 0 and ci < area.rowY.len: area.rowY[ci] else: area.text.y
  let sx = area.text.x + clamp(area.gutter + cursorX - vp.col, 0, area.text.w - 1)
  (sx, sy)

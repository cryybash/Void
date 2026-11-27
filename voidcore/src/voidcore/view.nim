## A View is one window onto a Document: its own cursor, selection and scroll.
##
## A port of `void/core/view.py`. Several views may show the same document
## (split windows later); each keeps its cursor where it belongs because the
## document moves it through every edit (a listener). Call `close` when the
## view goes away: the listener holds the cursor.

import ./document

const EndOfLine* = 1 shl 62
  ## `colHint` after `$`: "the end of whatever line I'm on".

type
  Cursor* = ref object
    ## A position plus the column vertical motion tries to return to.
    row*: int
    colv: int
    hint: int

  Viewport* = object
    ## The scroll position and size of the text area the view is drawn in.
    nRows*, nCols*: int
    row*, col*: int

  SelMode* = enum smNone = "", smChar = "char", smLine = "line", smBlock = "block"

  ViewSelection* = ref object
    ## Visual-mode selection: an anchor plus the view's cursor.
    active*: bool
    mode*: SelMode
    anchorRow*, anchorCol*: int

  View* = ref object
    doc*: Document
    cursor*: Cursor
    viewport*: Viewport
    selection*: ViewSelection
    listener: int

# -- cursor ---------------------------------------------------------------------

proc newCursor*(row = 0, col = 0, colHint = -1): Cursor =
  Cursor(row: row, colv: col, hint: (if colHint < 0: col else: colHint))

func col*(c: Cursor): int {.inline.} = c.colv
func colHint*(c: Cursor): int {.inline.} = c.hint
func pos*(c: Cursor): Pos {.inline.} = (c.row, c.colv)

proc `col=`*(c: Cursor, col: int) {.inline.} =
  ## Setting the column also sets the remembered column.
  c.colv = col
  c.hint = col

proc `pos=`*(c: Cursor, p: Pos) {.inline.} =
  c.row = p.row
  c.col = p.col

proc setKeepHint*(c: Cursor, row, col: int) =
  ## Move without changing the remembered column (j, k, Ctrl-D...).
  c.row = row
  c.colv = col

proc restore*(c: Cursor, row, col, colHint: int) =
  ## Put back a saved position and remembered column (incsearch cancel).
  c.row = row
  c.colv = col
  c.hint = colHint

proc setToEnd*(c: Cursor, row, col: int) =
  ## Move and make later vertical motion stick to the end of each line ($).
  c.row = row
  c.colv = col
  c.hint = EndOfLine

proc clamp*(c: Cursor, d: Document) =
  c.row = max(0, min(c.row, d.bottom))
  c.colv = min(c.hint, d.lineLen(c.row))

# -- viewport -------------------------------------------------------------------

func initViewport*(nRows = 22, nCols = 79): Viewport =
  Viewport(nRows: nRows, nCols: nCols)

func bottom*(v: Viewport): int = v.row + v.nRows - 1

# -- selection ------------------------------------------------------------------

proc start*(s: ViewSelection, mode: SelMode, c: Cursor) =
  s.active = true
  s.mode = mode
  s.anchorRow = c.row
  s.anchorCol = c.col

proc reset*(s: ViewSelection) =
  s.active = false
  s.mode = smNone
  s.anchorRow = 0
  s.anchorCol = 0

func anchor*(s: ViewSelection): Pos {.inline.} = (s.anchorRow, s.anchorCol)

proc `anchor=`*(s: ViewSelection, p: Pos) {.inline.} =
  s.anchorRow = p.row
  s.anchorCol = p.col

func getRange*(s: ViewSelection, c: Cursor): (int, int, int, int) =
  ## (startRow, startCol, endRow, endCol), ends inclusive.
  let (ar, ac) = (s.anchorRow, s.anchorCol)
  let (cr, cc) = (c.row, c.col)
  case s.mode
  of smChar, smNone:
    if (ar, ac) <= (cr, cc): (ar, ac, cr, cc) else: (cr, cc, ar, ac)
  of smLine:
    (min(ar, cr), 0, max(ar, cr), 0)
  of smBlock:
    (min(ar, cr), min(ac, cc), max(ar, cr), max(ac, cc))

# -- view -----------------------------------------------------------------------

proc newView*(d: Document, row = 0, col = 0): View =
  let c = newCursor(row, col)
  result = View(doc: d, cursor: c, viewport: initViewport(),
                selection: ViewSelection())
  proc onEdit(e: Edit, insertedEnd: Pos) =
    let new = mapPos(c.pos, e, insertedEnd)
    if new != c.pos: c.pos = new
  proc onLines(b: LineBlock) =
    let hit = b.editAt(c.row)
    if hit.isSome:
      let (e, stop) = hit.get
      onEdit(e, stop)
  result.listener = d.addListener(onEdit, onLines)

proc close*(v: View) =
  ## Stop following the document's edits.
  if v.listener >= 0:
    v.doc.removeListener(v.listener)
    v.listener = -1

proc clamp*(v: View) = v.cursor.clamp(v.doc)

## Colour themes. Colours are 24-bit; the renderer turns them into 256 or 16
## colours on terminals without truecolor. `DefaultColor` = the terminal's own.
##
## Built in: "void" (dark, the Python app's colours in truecolor) and
## "void-light", picked with `theme = "..."` in config.toml. `override`
## changes single colours (a `[theme.colors]` table is still to come).

import std/[strutils, tables]
import ./term

type
  Role* = enum
    rNormal, rKeyword, rString, rComment, rNumber, rBuiltin, rDecorator, rDefinition,
    rFuncName, rBool, rLineNum, rLineNumCur, rStatus, rStatusMode, rTabActive,
    rTabInactive, rSearch, rSearchCur, rCursorLine, rVisual, rIndent, rIndentActive,
    rMatchPair, rError, rPanel, rPanelTitle, rPanelBorder, rHunkAdd, rHunkDel,
    rHunkCur, rAgentEdit, rDim

  Style* = object
    fg*, bg*: Color
    attrs*: set[Attr]

  Theme* = object
    name*: string
    styles*: array[Role, Style]

func st(fg = DefaultColor, bg = DefaultColor, attrs: set[Attr] = {}): Style =
  Style(fg: fg, bg: bg, attrs: attrs)

func hex*(s: string): Color =
  ## "#rrggbb" -> colour (DefaultColor if it isn't one).
  let h = s.strip
  if h.len != 7 or h[0] != '#': return DefaultColor
  try:
    let v = parseHexInt(h[1 .. ^1])
    rgb((v shr 16) and 255, (v shr 8) and 255, v and 255)
  except ValueError:
    DefaultColor

proc voidDark(): Theme =
  result.name = "void"
  let s = addr result.styles
  s[rNormal] = st()
  s[rKeyword] = st(hex"#e06c75")
  s[rString] = st(hex"#98c379")
  s[rComment] = st(hex"#7f9f7f", attrs = {aItalic})
  s[rNumber] = st(hex"#e5c07b")
  s[rBuiltin] = st(hex"#c678dd")
  s[rDecorator] = st(hex"#d19a66")
  s[rDefinition] = st(hex"#f0a0ff")
  s[rFuncName] = st(hex"#56d4dd")
  s[rBool] = st(hex"#d19a66")
  s[rLineNum] = st(hex"#5c6370")
  s[rLineNumCur] = st(hex"#abb2bf", attrs = {aBold})
  s[rStatus] = st(hex"#1e2127", hex"#abb2bf")
  s[rStatusMode] = st(hex"#1e2127", hex"#61afef", {aBold})
  s[rTabActive] = st(hex"#1e2127", hex"#56d4dd", {aBold})
  s[rTabInactive] = st(hex"#7f848e")
  s[rSearch] = st(hex"#1e2127", hex"#e5c07b")
  s[rSearchCur] = st(hex"#1e2127", hex"#98c379", {aBold})
  s[rCursorLine] = st(attrs = {aBold})
  s[rVisual] = st(hex"#1e2127", hex"#61afef")
  s[rIndent] = st(hex"#3b4048")
  s[rIndentActive] = st(hex"#61afef")
  s[rMatchPair] = st(hex"#ffd75f", attrs = {aBold, aUnderline})
  s[rError] = st(hex"#ffffff", hex"#be5046")
  s[rPanel] = st()
  s[rPanelTitle] = st(hex"#1e2127", hex"#c678dd", {aBold})
  s[rPanelBorder] = st(hex"#4b5263")
  s[rHunkAdd] = st(bg = hex"#24372a")
  s[rHunkDel] = st(hex"#e06c75", hex"#3a2327", {aStrike})
  s[rHunkCur] = st(hex"#1e2127", hex"#e5c07b", {aBold})
  s[rAgentEdit] = st(hex"#c678dd")
  s[rDim] = st(hex"#7f848e")

proc voidLight(): Theme =
  result = voidDark()
  result.name = "void-light"
  let s = addr result.styles
  s[rKeyword] = st(hex"#a626a4")
  s[rString] = st(hex"#50a14f")
  s[rComment] = st(hex"#a0a1a7", attrs = {aItalic})
  s[rNumber] = st(hex"#986801")
  s[rBuiltin] = st(hex"#c18401")
  s[rDecorator] = st(hex"#986801")
  s[rDefinition] = st(hex"#e45649")
  s[rFuncName] = st(hex"#4078f2")
  s[rBool] = st(hex"#986801")
  s[rLineNum] = st(hex"#9d9d9f")
  s[rLineNumCur] = st(hex"#383a42", attrs = {aBold})
  s[rStatus] = st(hex"#fafafa", hex"#383a42")
  s[rIndent] = st(hex"#d3d3d3")
  s[rHunkAdd] = st(bg = hex"#ddf4dd")
  s[rHunkDel] = st(hex"#a0302a", hex"#f8dddd", {aStrike})

proc builtinTheme*(name: string): (Theme, bool) =
  case name
  of "void", "": (voidDark(), true)
  of "void-light": (voidLight(), true)
  else: (voidDark(), false)

const RoleNames = {
  "normal": rNormal, "keyword": rKeyword, "string": rString, "comment": rComment,
  "number": rNumber, "builtin": rBuiltin, "decorator": rDecorator,
  "definition": rDefinition, "function": rFuncName, "bool": rBool,
  "line_number": rLineNum, "line_number_current": rLineNumCur, "status": rStatus,
  "status_mode": rStatusMode, "tab_active": rTabActive, "tab_inactive": rTabInactive,
  "search": rSearch, "search_current": rSearchCur, "visual": rVisual,
  "indent_guide": rIndent, "indent_active": rIndentActive, "match_pair": rMatchPair,
  "error": rError, "panel_title": rPanelTitle, "panel_border": rPanelBorder,
  "hunk_add": rHunkAdd, "hunk_delete": rHunkDel, "hunk_current": rHunkCur,
  "agent_edit": rAgentEdit}.toTable

const AttrNames = {"bold": aBold, "dim": aDim, "italic": aItalic, "underline": aUnderline,
                   "undercurl": aUndercurl, "reverse": aReverse, "strike": aStrike}.toTable

proc colourOk(word: string, c: var Color): bool =
  if word == "default":
    c = DefaultColor
    return true
  c = hex(word)
  not c.isDefault

proc override*(t: var Theme, key, value: string): string =
  ## Apply one `[colors]` entry: `"#fg"`, `"#fg on #bg"`, `"on #bg"`, any of
  ## them followed by attributes (`bold italic underline undercurl dim
  ## reverse strike`), or just attributes. `default` means the terminal's
  ## own colour. Returns "" or an error message (nothing is changed then).
  const Usage = " should look like \"#rrggbb\", \"#rrggbb on #rrggbb\" or \"#rrggbb bold\""
  if key notin RoleNames:
    var names: seq[string]
    for n, _ in RoleNames: names.add n
    return "[colors] unknown colour '" & key & "' (known: " & names.join(", ") & ")"
  let words = value.toLowerAscii.splitWhitespace
  if words.len == 0: return "[colors] '" & key & "'" & Usage
  var style = t.styles[RoleNames[key]]
  var i = 0
  var c: Color
  if words[i] != "on" and colourOk(words[i], c):
    style.fg = c
    inc i
  if i < words.len and words[i] == "on":
    if i + 1 >= words.len or not colourOk(words[i + 1], c):
      return "[colors] '" & key & "'" & Usage
    style.bg = c
    i += 2
  var attrs: set[Attr]
  var anyAttr = false
  while i < words.len:
    if words[i] notin AttrNames: return "[colors] '" & key & "'" & Usage
    attrs.incl AttrNames[words[i]]
    anyAttr = true
    inc i
  if anyAttr: style.attrs = attrs
  t.styles[RoleNames[key]] = style
  ""

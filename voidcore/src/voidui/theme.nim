## Colour themes. Colours are 24-bit; the renderer turns them into 256 or 16
## colours on terminals without truecolor. `DefaultColor` = the terminal's own.
##
## Built in: "void" (dark, the Python app's colours in truecolor),
## "void-light", and the eleven palettes of gwen-swarm's TUI (moonsilk,
## graphite, parchment, dark, neon, stardrift, nullroute, phosphor,
## fernlight, spiderman, widow), which paint their own background. Ctrl-T
## cycles them in `ThemeOrder`, `:theme NAME` picks one, `theme = "..."` in
## config.toml sets the start-up one; without it Void follows the system
## theme (`$XDG_STATE_HOME/theme/current`, a symlink whose name is a theme,
## as gwen-swarm does) and falls back to "void". `override` changes single
## colours (`[colors]`).

import std/[math, os, strutils, tables]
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
    label*: string             ## the name shown in "Theme: ..."
    fg*, bg*: Color            ## page colours; DefaultColor = the terminal's own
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
  result.label = "Void"
  result.fg = DefaultColor
  result.bg = DefaultColor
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
  result.label = "Void Light"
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

# --- gwen-swarm's palettes ----------------------------------------------------------
# Copied from gwen-swarm's tui/tokens.py (its semantic tokens, in the same
# order as `PaletteToken`), in its THEME_ORDER.

type
  PaletteToken = enum
    pVoid, pBase, pRaised, pOverlay, pLine, pLineStrong, pInk, pInkMuted, pInkFaint,
    pInkGhost, pSilk, pSilkBright, pMint, pMintDim, pIce, pAmber, pSand, pRose, pCrit

const GwenPalettes = [
  ("moonsilk", "Moonsilk", true, ["#0e0c16", "#14121f", "#1a1728", "#211d31", "#2c2740", "#413a5c", "#ece9f6", "#b6b0c9", "#847d9e", "#655e80", "#c9b6f0", "#e3d6ff", "#93d9b8", "#4a7a63", "#9ccfd8", "#e8c07d", "#c9a86a", "#ee8fa8", "#e5637f"]),
  ("graphite", "Graphite", true, ["#0b0d10", "#111418", "#171b21", "#1f242c", "#2a3039", "#3b434f", "#e8ecf2", "#aeb7c4", "#7f8a99", "#5c6675", "#b9c6e6", "#d7e1f7", "#8fd6b4", "#3f725b", "#92cfe0", "#e6bf7c", "#c6a96f", "#ef8fa0", "#e25f78"]),
  ("parchment", "Parchment", false, ["#f7f2e8", "#efe8da", "#e7ddcc", "#ddd0bb", "#d2c4ae", "#b8a78c", "#2b2620", "#5c5348", "#6b6154", "#a89a85", "#6a4f98", "#5d4389", "#1f6b4d", "#7fb89c", "#1f5f78", "#7a4f12", "#6f4c1f", "#8e2f47", "#8a233c"]),
  ("dark", "Dark", true, ["#08080f", "#0d0c16", "#0f0e1a", "#171427", "#1d1a30", "#272340", "#e5e7eb", "#9aa4b2", "#4b5563", "#1d1a30", "#7c3aed", "#a78bfa", "#34d399", "#0f8a5f", "#22d3ee", "#f97316", "#eab308", "#fb7185", "#ef4444"]),
  ("neon", "Neon Purple", true, ["#1a1b2e", "#16172a", "#12132a", "#1e1b3a", "#2d1b69", "#3b2d7a", "#e0d4ff", "#94a3b8", "#475569", "#2d1b69", "#7c3aed", "#a78bfa", "#2dd4bf", "#0d9488", "#38bdf8", "#f97316", "#eab308", "#fb7185", "#ef4444"]),
  ("stardrift", "Stardrift", true, ["#0b0a18", "#100f22", "#14122a", "#1d1b3d", "#2b2955", "#3d3a6a", "#dcdcf5", "#8f93c9", "#5d5f8a", "#2b2955", "#a68bff", "#c8b8ff", "#7cf0c5", "#3b8a6a", "#6be3ff", "#ffb36b", "#ffe2a0", "#ff87a8", "#ff5c8a"]),
  ("nullroute", "Nullroute", true, ["#0a0e14", "#0e1420", "#121a28", "#18212d", "#243040", "#344050", "#c8d3e0", "#7a8a9a", "#4d5b6e", "#243040", "#5ce1e6", "#7ee787", "#7ee787", "#3a7a44", "#5ce1e6", "#f0c674", "#f7da9e", "#ff94a0", "#ff6e7f"]),
  ("phosphor", "Phosphor", true, ["#020802", "#041005", "#061808", "#0a2a12", "#0f4d1f", "#145c28", "#33ff66", "#22aa44", "#145c28", "#0f4d1f", "#33ff66", "#88ffaa", "#33ff66", "#1a8833", "#33ccaa", "#ccff33", "#e6ff88", "#ffc84a", "#ffb000"]),
  ("fernlight", "Fernlight", true, ["#11160f", "#161c14", "#1b221a", "#222b1e", "#2f3a29", "#3a4a32", "#e4e2d0", "#9aa08a", "#6b7560", "#2f3a29", "#9cb380", "#b7c9a8", "#9cb380", "#5a7a4a", "#7fb5a0", "#e6c178", "#f0d6a0", "#f4c2cf", "#d0675a"]),
  ("spiderman", "Spiderman", true, ["#070a18", "#0c1020", "#0f1530", "#1a2550", "#253368", "#3a4370", "#e8e8f0", "#8a8ea0", "#3a4370", "#253368", "#e62429", "#ff5a5f", "#5fbf8a", "#2a7a4a", "#4aa3d6", "#e0b13e", "#f2cd6b", "#e0608a", "#e62429"]),
  ("widow", "Widow", true, ["#000000", "#0a0a0a", "#111111", "#1a1a1a", "#2a2a2a", "#3a3a3a", "#d4d4d4", "#8a8a8a", "#3a3a3a", "#2a2a2a", "#ff1e3c", "#ff5c70", "#8fa88f", "#4a6a4a", "#7f9a9a", "#c9a66b", "#e0c08a", "#ff5c70", "#ff1e3c"]),
]

func channels(c: Color): (int, int, int) =
  let v = uint32(c)
  (int((v shr 16) and 255), int((v shr 8) and 255), int(v and 255))

func luminance(c: Color): float =
  ## WCAG 2.1 relative luminance (gwen-swarm's `contrast_ratio`).
  func lin(x: int): float =
    let v = x.float / 255
    if v <= 0.03928: v / 12.92 else: pow((v + 0.055) / 1.055, 2.4)
  let (r, g, b) = c.channels
  0.2126 * lin(r) + 0.7152 * lin(g) + 0.0722 * lin(b)

func contrast*(a, b: Color): float =
  let (x, y) = (luminance(a), luminance(b))
  (max(x, y) + 0.05) / (min(x, y) + 0.05)

func blend(a, b: Color, t: float): Color =
  ## `t` of `a` over `b`.
  let (ar, ag, ab) = a.channels
  let (br, bg, bb) = b.channels
  func mix(x, y: int): int = int(round(x.float * t + y.float * (1 - t)))
  rgb(mix(ar, br), mix(ag, bg), mix(ab, bb))

proc fromPalette(name, label: string, colours: array[PaletteToken, string]): Theme =
  ## A Void theme from a gwen-swarm palette: surfaces for the chrome, ink for
  ## text, the accents for syntax. Faint ink that is too dim on the page
  ## (some of the expressive palettes) falls back to the muted ink.
  var p: array[PaletteToken, Color]
  for t in PaletteToken: p[t] = hex(colours[t])
  let page = p[pVoid]
  let faint = if contrast(p[pInkFaint], page) >= 3.0: p[pInkFaint] else: p[pInkMuted]
  let ghost = if contrast(p[pInkGhost], page) >= 2.0: p[pInkGhost] else: faint
  result.name = name
  result.label = label
  result.fg = p[pInk]
  result.bg = page
  let s = addr result.styles
  s[rNormal] = st()
  s[rKeyword] = st(p[pSilk])
  s[rString] = st(p[pMint])
  s[rComment] = st(faint, attrs = {aItalic})
  s[rNumber] = st(p[pAmber])
  s[rBuiltin] = st(p[pIce])
  s[rDecorator] = st(p[pSand])
  s[rDefinition] = st(p[pRose], attrs = {aBold})
  s[rFuncName] = st(p[pSilkBright])
  s[rBool] = st(p[pAmber])
  s[rLineNum] = st(ghost)
  s[rLineNumCur] = st(p[pInk], attrs = {aBold})
  s[rStatus] = st(p[pInkMuted], p[pRaised])
  s[rStatusMode] = st(page, p[pSilk], {aBold})
  s[rTabActive] = st(page, p[pSilkBright], {aBold})
  s[rTabInactive] = st(faint, p[pBase])
  s[rSearch] = st(page, p[pSand])
  s[rSearchCur] = st(page, p[pMint], {aBold})
  s[rCursorLine] = st(attrs = {aBold})
  s[rVisual] = st(p[pInk], p[pLineStrong])
  s[rIndent] = st(p[pLine])
  s[rIndentActive] = st(p[pSilk])
  s[rMatchPair] = st(p[pAmber], attrs = {aBold, aUnderline})
  s[rError] = st(page, p[pCrit], {aBold})
  s[rPanel] = st()
  s[rPanelTitle] = st(page, p[pSilk], {aBold})
  s[rPanelBorder] = st(p[pLineStrong])
  s[rHunkAdd] = st(bg = blend(p[pMint], page, 0.16))
  s[rHunkDel] = st(p[pCrit], blend(p[pCrit], page, 0.16), {aStrike})
  s[rHunkCur] = st(page, p[pAmber], {aBold})
  s[rAgentEdit] = st(p[pSilkBright])
  s[rDim] = st(faint)

const ThemeKey* = "\x14"         ## Ctrl-T: next theme (gwen-swarm's key)

const ThemeOrder* = block:
  ## Ctrl-T's cycle: Void's two, then gwen-swarm's in its order.
  var a = @["void", "void-light"]
  for (name, _, _, _) in GwenPalettes: a.add name
  a

proc builtinTheme*(name: string): (Theme, bool) =
  case name
  of "void", "": return (voidDark(), true)
  of "void-light": return (voidLight(), true)
  else: discard
  for (n, label, _, colours) in GwenPalettes:
    if n == name:
      var c: array[PaletteToken, string]
      for t in PaletteToken: c[t] = colours[ord(t)]
      return (fromPalette(n, label, c), true)
  (voidDark(), false)

proc nextTheme*(current: string, direction = 1): string =
  ## The theme after `current` in `ThemeOrder` (wraps; unknown -> the first).
  let i = ThemeOrder.find(current)
  if i < 0: return ThemeOrder[0]
  ThemeOrder[(i + direction + ThemeOrder.len) mod ThemeOrder.len]

proc systemThemeLink*(): string =
  ## `$XDG_STATE_HOME/theme/current` (default ~/.local/state/theme/current).
  let x = getEnv("XDG_STATE_HOME")
  (if x.len > 0: x else: getHomeDir() / ".local/state") / "theme" / "current"

proc systemTheme*(link = systemThemeLink()): string =
  ## The desktop's theme, as gwen-swarm reads it: the name of the directory
  ## `link` points to, if Void has a theme by that name; else "". Only a
  ## readlink: nothing is read from the target.
  try:
    let name = expandSymlink(link).strip(leading = false, chars = {'/'}).extractFilename
    if name in ThemeOrder: name else: ""
  except OSError:
    ""

proc paintPage*(g: var Grid, th: Theme) =
  ## Give every cell drawn in the terminal's own colours the theme's page
  ## colours (a no-op for themes that keep the terminal's).
  if th.fg.isDefault and th.bg.isDefault: return
  for c in g.cells.mitems:
    if c.bg.isDefault: c.bg = th.bg
    if c.fg.isDefault: c.fg = th.fg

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

## Keymaps: key sequences to actions, one layer per mode.
##
## A port of `void/modes/keymap.py` (the spec). Keys are written in Vim
## notation ("dd", "<C-d>", "<Left>", "gg") and arrive as strings: one
## character, or a curses-style name for special keys ("KEY_DC",
## "KEY_LEFT"). A binding is a string "kind:name":
##
##   motion:NAME      a motion (motions.nim); f / t / F / T wait for a character
##   operator:NAME    waits for a motion (or its own key again for whole lines)
##   command:NAME     an editor command (editor.nim); r waits for a character
##   textobject:NAME  inner_X / a_X (textobjects.nim); after an operator or in
##                    visual mode
##   ex:CMD           (user keybinds) an ex command
##
## Operator-pending mode has no table of its own: it accepts every motion
## bound in normal mode.
##
## Differences from Python: `<C-x>` lowers a non-ASCII letter with Nim's
## simple case mapping (Python's `str.lower` can give two characters and
## then crashes), and `<F12>` takes ASCII digits only.

import std/[strutils, tables, unicode]

type
  KeyNameError* = object of ValueError
    ## An unknown key name in Vim notation.

  KeyNode = ref object
    children: OrderedTable[string, KeyNode]
    binding: string            ## "" = none

  Keymap* = ref object
    ## A trie of key sequences for one mode.
    root: KeyNode

const
  KeyEsc* = "\x1b"
  KeyEnter* = "\n"
  KeyBs* = "\x7f"
  PasteStart* = "\x1b[200~"
    ## A key starting with this is pasted text (the rest of the string),
    ## as bracketed paste delivers it; Python uses a `Paste` str subclass.

let namedKeys = {
  "esc": "\x1b", "cr": "\n", "enter": "\n", "bs": "\x7f", "del": "KEY_DC",
  "tab": "\t", "up": "KEY_UP", "down": "KEY_DOWN", "left": "KEY_LEFT",
  "right": "KEY_RIGHT", "home": "KEY_HOME", "end": "KEY_END",
  "pageup": "KEY_PPAGE", "pagedown": "KEY_NPAGE", "resize": "KEY_RESIZE",
  "lt": "<", "space": " ",
}.toTable

func pasteKey*(text: string): string = PasteStart & text
func isPaste*(k: string): bool {.inline.} = k.len >= PasteStart.len and k.startsWith(PasteStart)
func pastedText*(k: string): string = k[PasteStart.len .. ^1]

proc parseKeys*(notation: string): seq[string] =
  ## Turn Vim-style key notation into the key strings the editor receives.
  var i = 0
  while i < notation.len:
    if notation[i] == '<':
      var j = i + 1
      while j < notation.len and notation[j] notin {'<', '>'}: inc j
      if j < notation.len and notation[j] == '>' and j > i + 1:
        let name = notation[i + 1 ..< j]
        let lower = unicode.toLower(name)   # Python's str.lower()
        if lower in namedKeys:
          result.add namedKeys[lower]
        elif lower.startsWith("c-") and name.runeLen == 3:
          let ch = name.runeAtPos(2).toLower
          result.add $Rune(int(ch) and 0x1F)
        elif lower.len in 2..3 and lower[0] == 'f' and
            lower[1 .. ^1].allCharsInSet({'0'..'9'}):
          result.add "KEY_F(" & lower[1 .. ^1] & ")"
        else:
          raise newException(KeyNameError, "unknown key name <" & name & ">")
        i = j + 1
        continue
    let n = runeLenAt(notation, i)
    result.add notation[i ..< i + n]
    i += n

# -- the trie -------------------------------------------------------------------

proc bindKeys*(m: Keymap, keys: openArray[string], action: string) =
  var node = m.root
  for k in keys:
    node = node.children.mgetOrPut(k, KeyNode())
  node.binding = action

proc `bind`*(m: Keymap, keys, action: string) =
  ## Bind `keys` (Vim notation) to `action`.
  m.bindKeys(parseKeys(keys), action)

proc unbind*(m: Keymap, keys: string): bool {.discardable.} =
  ## Remove the binding of `keys` (longer bindings starting with it stay).
  var node = m.root
  for k in parseKeys(keys):
    node = node.children.getOrDefault(k, nil)
    if node == nil: return false
  result = node.binding.len > 0
  node.binding = ""

proc lookup*(m: Keymap, keys: openArray[string]): (string, bool) =
  ## (binding or "", is a prefix of a longer sequence) for a key sequence.
  var node = m.root
  for k in keys:
    node = node.children.getOrDefault(k, nil)
    if node == nil: return ("", false)
  (node.binding, node.children.len > 0)

proc alias*(m: Keymap, key, existing: string) =
  ## Make the one-key sequence `key` share `existing`'s node.
  m.root.children[key] = m.root.children[existing]

iterator items*(m: Keymap): (seq[string], string) =
  var stack = @[(m.root, newSeq[string]())]
  while stack.len > 0:
    let (node, prefix) = stack.pop
    if node.binding.len > 0: yield (prefix, node.binding)
    var kids: seq[(KeyNode, seq[string])]
    for k, child in node.children: kids.add (child, prefix & k)
    for i in countdown(kids.high, 0): stack.add kids[i]

proc newKeymap*(bindings: openArray[(string, string)] = []): Keymap =
  result = Keymap(root: KeyNode())
  for (keys, action) in bindings: result.bind(keys, action)

func splitBinding*(b: string): (string, string) =
  ## "kind:name" -> (kind, name).
  let i = b.find(':')
  if i < 0: (b, "") else: (b[0 ..< i], b[i + 1 .. ^1])

# -- the default tables ---------------------------------------------------------

const
  Movement = [
    ("h", "motion:left"), ("l", "motion:right"), ("j", "motion:down"), ("k", "motion:up"),
    ("<Left>", "motion:left_wrap"), ("<Right>", "motion:right_wrap"),
    ("<Down>", "motion:down"), ("<Up>", "motion:up"),
    ("w", "motion:word_forward"), ("b", "motion:word_backward"), ("e", "motion:word_end"),
    ("0", "motion:line_start"), ("<Home>", "motion:line_start"),
    ("^", "motion:line_first_non_blank"), ("$", "motion:line_end"),
    ("<End>", "motion:line_end"), ("G", "motion:goto_last_line"),
    ("gg", "motion:goto_first_line"), ("n", "motion:search_next"),
    ("N", "motion:search_prev"), ("*", "motion:search_word_forward"),
    ("#", "motion:search_word_backward"), ("g*", "motion:search_text_forward"),
    ("g#", "motion:search_text_backward"), ("f", "motion:find_char_forward"),
    ("F", "motion:find_char_backward"), ("t", "motion:till_char_forward"),
    ("T", "motion:till_char_backward"), (";", "motion:repeat_find"),
    (",", "motion:repeat_find_reverse"), ("%", "motion:match_pair"),
    ("<C-d>", "command:half_page_down"), ("<C-u>", "command:half_page_up"),
    ("<PageUp>", "command:page_up"), ("<PageDown>", "command:page_down"),
  ]

  NormalOnly = [
    ("d", "operator:delete"), ("y", "operator:yank"), ("c", "operator:change"),
    (">", "operator:indent"), ("<lt>", "operator:dedent"),
    ("x", "command:delete_char"), ("<Del>", "command:delete_char"),
    ("p", "command:put_after"), ("P", "command:put_before"),
    ("i", "command:insert"), ("a", "command:append"), ("A", "command:append_end"),
    ("I", "command:insert_first_non_blank"), ("gI", "command:insert_line_start"),
    ("C", "command:change_to_end"), ("D", "command:delete_to_end"),
    ("s", "command:substitute_char"), ("S", "command:substitute_line"),
    ("X", "command:delete_char_before"), ("Y", "command:yank_line"),
    ("r", "command:replace_char"), ("J", "command:join_lines"),
    ("gJ", "command:join_lines_raw"), ("~", "command:toggle_case"),
    ("o", "command:open_below"), ("O", "command:open_above"),
    ("u", "command:undo"), ("<C-r>", "command:redo"), (".", "command:repeat"),
    ("v", "command:visual_char"), ("V", "command:visual_line"),
    ("<C-v>", "command:visual_block"), (":", "command:command_line"),
    ("/", "command:search_prompt"), ("?", "command:search_prompt_backward"),
    ("<Esc>", "command:clear_search"), ("gt", "command:next_tab"),
    ("gT", "command:prev_tab"),
  ]

  VisualOnly = [
    (":", "command:visual_command_line"), ("<Esc>", "command:visual_exit"),
    ("v", "command:visual_char"), ("V", "command:visual_line"),
    ("<C-v>", "command:visual_block"), ("d", "operator:delete"),
    ("x", "operator:delete"), ("y", "operator:yank"), ("c", "operator:change"),
    (">", "operator:indent"), ("<lt>", "operator:dedent"),
  ]

  ObjectKeys = [
    ("w", "word"), ("W", "WORD"), ("s", "sentence"), ("p", "paragraph"),
    ("\"", "double_quote"), ("'", "single_quote"), ("`", "backtick"),
    ("(", "paren"), (")", "paren"), ("b", "paren"),
    ("{", "brace"), ("}", "brace"), ("B", "brace"),
    ("[", "bracket"), ("]", "bracket"),
    ("<lt>", "angle"), (">", "angle"), ("t", "tag"),
  ]

  Insert = [
    ("<Esc>", "command:insert_exit"), ("<Left>", "motion:left_wrap"),
    ("<Right>", "motion:right_wrap"), ("<Up>", "motion:up"), ("<Down>", "motion:down"),
    ("<Home>", "motion:line_start"), ("<End>", "motion:line_end_insert"),
    ("<PageUp>", "command:page_up"), ("<PageDown>", "command:page_down"),
    ("<CR>", "command:insert_newline"), ("<BS>", "command:insert_backspace"),
    ("<Del>", "command:insert_delete"), ("<C-d>", "command:insert_delete"),
  ]

proc textObjectBindings*(): seq[(string, string)] =
  for (key, name) in ObjectKeys:
    for (prefix, kind) in [("i", "inner"), ("a", "a")]:
      result.add (prefix & key, "textobject:" & kind & "_" & name)

type Keymaps* = object
  normal*, visual*, insert*, textobject*: Keymap

proc `[]`*(m: Keymaps, mode: string): Keymap =
  case mode
  of "normal": m.normal
  of "visual": m.visual
  of "insert": m.insert
  of "textobject": m.textobject
  else: raise newException(KeyNameError, "unknown keymap " & mode)

proc defaultKeymaps*(): Keymaps =
  result.normal = newKeymap(@Movement & @NormalOnly)
  result.visual = newKeymap(@Movement & @VisualOnly)
  result.insert = newKeymap(Insert)
  result.textobject = newKeymap(textObjectBindings())
  # KEY_BACKSPACE (from curses) is another spelling of <BS>
  result.insert.alias("KEY_BACKSPACE", "\x7f")

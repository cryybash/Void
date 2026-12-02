## Stateful line tokenizer and per-document highlighter.
##
## A port of `void/ui/syntax.py`, which is the spec: for every line, language
## and start state the tokens and end state are the same as Python's
## (tests/test_voidcore_syntax.py at the repo root checks it on random lines
## and on documents edited through the `Highlighter`).
##
## Differences from Python:
## * tokens are byte ranges of the line plus a `TokenKind` instead of
##   `(text, color)` pairs; the kinds map one to one onto Python's colours;
## * `tokenize` fills a caller-owned `seq[Token]` so drawing a line allocates
##   nothing;
## * a lexer state is a small value (`LexState`) instead of a tuple;
## * `Highlighter` stores no ref to itself in the document (the listener
##   captures only the state cache), so there is no ref cycle.
##
## Every delimiter is ASCII, so scanning runs over UTF-8 bytes: an ASCII byte
## never occurs inside a multi-byte character. Only the character classes
## (`isalpha`, `isalnum`, `isdigit`) decode code points, with Python's
## Unicode meaning.

import std/unicode
import unicodedb/[properties, types]
import ./chars, ./document, ./rope, ./syntax_langs
export syntax_langs.Lang

type
  TokenKind* = enum
    tkNormal, tkKeyword, tkString, tkComment, tkNumber, tkBuiltin,
    tkDecorator, tkDefinition, tkFuncName, tkBool

  Token* = object
    start*, stop*: int32      ## byte range in the line
    kind*: TokenKind

  LexKind* = enum
    lkNone       ## nothing open
    lkComment    ## inside /* */
    lkString     ## inside a triple-quoted string (`quote` x 3)

  LexState* = object
    kind*: LexKind
    quote*: char

  WordClass = enum wcKeyword, wcDefinition, wcBuiltin, wcBool

  LangConfig = object
    extensions: seq[string]
    words: array[1 .. 24, seq[(string, WordClass)]]   ## by length, first match wins
    comment: string
    blockOpen, blockClose: string                     ## "" = no block comments
    delims: set[char]
    multiline: bool

const
  NoState* = LexState(kind: lkNone)
  InComment* = LexState(kind: lkComment)
  SyncLines* = 1000

func inString*(quote: char): LexState {.inline.} = LexState(kind: lkString, quote: quote)

# --- language tables (generated from void/ui/syntax.py) ---------------------

proc addWords(c: var LangConfig, ws: openArray[string], cls: WordClass) =
  for w in ws:
    doAssert w.len in c.words.low .. c.words.high
    var dup = false
    for (x, _) in c.words[w.len]:
      if x == w: dup = true
    if not dup:                     # Python checks keywords, definitions, builtins, booleans in order
      c.words[w.len].add (w, cls)

proc makeLang(spec: LangSpec): LangConfig =
  result.extensions = spec.extensions
  result.addWords(spec.keywords, wcKeyword)
  result.addWords(spec.definitions, wcDefinition)
  result.addWords(spec.builtins, wcBuiltin)
  result.addWords(spec.booleans, wcBool)
  result.comment = spec.comment
  result.blockOpen = spec.blockOpen
  result.blockClose = spec.blockClose
  result.delims = spec.delims
  result.multiline = spec.multiline

let langs = block:
  var a: array[succ(langNone) .. Lang.high, LangConfig]
  for l in succ(langNone) .. Lang.high: a[l] = makeLang(LangSpecs[l])
  a

proc detectLanguage*(filename: string): Lang =
  ## Language from the file name's ending (`langNone` if unknown); the
  ## first language with a matching ending wins, as in Python.
  for lang in succ(langNone) .. Lang.high:
    for ext in langs[lang].extensions:
      if filename.len >= ext.len and filename[^ext.len .. ^1] == ext:
        return lang
  langNone

func langName*(lang: Lang): string =
  if lang == langNone: "" else: LangSpecs[lang].name

func parseLang*(name: string): Lang =
  for l in Lang:
    if l != langNone and l.langName == name: return l
  langNone

# --- character classes (Python's str methods) --------------------------------

proc runeAt(s: openArray[char], i: int): (Rune, int) {.inline.} =
  ## Code point starting at byte `i` and its byte length.
  let c = s[i]
  if ord(c) < 0x80: return (Rune(ord(c)), 1)
  var r: Rune
  var n = i
  fastRuneAt(s, n, r, true)
  (r, n - i)

proc runeBefore(s: openArray[char], i: int): Rune {.inline.} =
  ## Code point ending just before byte `i` (i > 0).
  if ord(s[i - 1]) < 0x80: return Rune(ord(s[i - 1]))
  var j = i - 1
  while j > 0 and (ord(s[j]) and 0xC0) == 0x80: dec j
  runeAt(s, j)[0]

func isAsciiAlpha(c: char): bool {.inline.} = c in {'a'..'z', 'A'..'Z'}

proc isPyAlpha*(r: Rune): bool =
  ## Python's `str.isalpha()`: category L*.
  let o = int(r)
  if o < 0x80: return isAsciiAlpha(char(o))
  r.unicodeCategory in ctgL

proc isPyDigit*(r: Rune): bool =
  ## Python's `str.isdigit()`: Numeric_Type Decimal or Digit.
  let o = int(r)
  if o < 0x80: return o >= ord('0') and o <= ord('9')
  if o > 0x10FFFF: return false
  let t = r.unicodeTypes
  utmDecimal in t or utmDigit in t

# --- tokenizer ---------------------------------------------------------------

func startsAt(s: openArray[char], pat: string, i: int): bool {.inline.} =
  if pat.len == 0 or i + pat.len > s.len: return false
  for k in 0 ..< pat.len:
    if s[i + k] != pat[k]: return false
  true

func findTriple(s: openArray[char], q: char, i: int): int =
  ## Python's `s.find(q * 3, i)`.
  var j = max(i, 0)
  while j + 3 <= s.len:
    if s[j] == q and s[j + 1] == q and s[j + 2] == q: return j
    inc j
  -1

func findFrom(s: openArray[char], pat: string, i: int): int =
  ## Python's `s.find(pat, i)` in bytes.
  var j = max(i, 0)
  while j + pat.len <= s.len:
    if s.startsAt(pat, j): return j
    inc j
  -1

proc classify(c: var LangConfig | LangConfig, s: openArray[char], a, b: int): (bool, WordClass) {.inline.} =
  let n = b - a
  if n < c.words.low or n > c.words.high: return (false, wcKeyword)
  for (w, cls) in c.words[n]:
    if w[0] == s[a] and equalMem(unsafeAddr w[0], unsafeAddr s[a], n):
      return (true, cls)
  (false, wcKeyword)

func isNameFollows(s: openArray[char], a, b: int): bool =
  for w in NameFollows:
    if w.len == b - a and s.startsAt(w, a): return true
  false

template add(toks: var seq[Token], a, b: int, k: TokenKind) =
  toks.add Token(start: int32(a), stop: int32(b), kind: k)

proc skipWordChars(s: openArray[char], j: int, extra: set[char]): int {.inline.} =
  ## Advance over `isalnum()` characters and `extra`.
  result = j
  while result < s.len:
    let c = s[result]
    if ord(c) < 0x80:
      if c in {'a'..'z', 'A'..'Z', '0'..'9'} or c in extra: inc result
      else: break
    else:
      let (r, n) = runeAt(s, result)
      if r.isPyAlnum: result += n
      else: break

proc tokenizeFString(s: openArray[char], i: int, quote: char, toks: var seq[Token]): int =
  ## Python's `_tokenize_fstring`; returns the byte after the f-string.
  toks.add(i, i + 1, tkString)                 # opening quote
  var j = i + 1
  while j < s.len:
    if s[j] == '\\' and j + 1 < s.len:
      let n = 1 + runeAt(s, j + 1)[1]
      toks.add(j, j + n, tkString)
      j += n
      continue
    if s[j] == quote:
      toks.add(j, j + 1, tkString)
      inc j
      break
    if s[j] == '{':
      var depth = 1
      var k = j + 1
      while k < s.len and depth > 0:
        if s[k] == '{': inc depth
        elif s[k] == '}': dec depth
        inc k
      toks.add(j, j + 1, tkKeyword)
      if depth == 0:
        toks.add(j + 1, k - 1, tkNormal)
        toks.add(k - 1, k, tkKeyword)
      else:
        toks.add(j + 1, k, tkNormal)            # unclosed: the rest is the expression
      j = k
      continue
    let strStart = j
    while j < s.len and s[j] != quote and s[j] != '{' and
          not (s[j] == '\\' and j + 1 < s.len):
      inc j
    toks.add(strStart, j, tkString)
  j

proc tokenize*(s: openArray[char], lang: Lang, state: LexState,
               toks: var seq[Token]): LexState =
  ## Tokens of line `s` (cleared first) starting inside `state`; returns the
  ## state the next line starts in. Python's `tokenize`.
  toks.setLen(0)
  if lang == langNone:
    toks.add(0, s.len, tkNormal)
    return NoState
  template c: untyped = langs[lang]     # no copy of the word tables
  let hasBlock = c.blockOpen.len > 0
  var i = 0

  # Continue a construct left open by the previous line
  if state.kind == lkComment and hasBlock:
    let e = s.findFrom(c.blockClose, 0)
    if e == -1:
      toks.add(0, s.len, tkComment)
      return InComment
    i = e + c.blockClose.len
    toks.add(0, i, tkComment)
  elif state.kind == lkString:
    let e = s.findTriple(state.quote, 0)
    if e == -1:
      toks.add(0, s.len, tkString)
      return state
    i = e + 3
    toks.add(0, i, tkString)

  while i < s.len:
    let ch = s[i]
    if hasBlock and s.startsAt(c.blockOpen, i):
      let e = s.findFrom(c.blockClose, i + c.blockOpen.len)
      if e == -1:
        toks.add(i, s.len, tkComment)
        return InComment
      let j = e + c.blockClose.len
      toks.add(i, j, tkComment)
      i = j
      continue
    if s.startsAt(c.comment, i):
      toks.add(i, s.len, tkComment)
      break

    # f-string prefix
    if ch == 'f' and lang == langPython and i + 1 < s.len and s[i + 1] in c.delims and
        (i == 0 or (let p = s.runeBefore(i); not p.isPyAlnum and int(p) != ord('_'))):
      toks.add(i, i + 1, tkString)
      inc i
      continue

    # strings
    if ch in c.delims:
      let quote = ch
      let isFString = i > 0 and s[i - 1] == 'f' and lang == langPython
      if i + 2 < s.len and s[i + 1] == quote and s[i + 2] == quote:
        let e = s.findTriple(quote, i + 3)
        if e == -1:
          toks.add(i, s.len, tkString)
          if c.multiline:
            return inString(quote)
          break
        toks.add(i, e + 3, tkString)
        i = e + 3
        continue
      if not isFString:
        var j = i + 1
        while j < s.len:
          if s[j] == '\\' and j + 1 < s.len:
            j += 2       # the escaped char's other bytes are never a quote or '\'
            continue
          if s[j] == quote:
            inc j
            break
          inc j
        toks.add(i, j, tkString)
        i = j
        continue
      i = tokenizeFString(s, i, quote, toks)
      continue

    # decorators / preprocessor directives
    if ch == '@' and (i == 0 or s[i - 1] in {' ', '\t'}):
      let j = skipWordChars(s, i + 1, {'_', '.'})
      toks.add(i, j, tkDecorator)
      i = j
      continue
    if ch == '#' and c.comment != "#" and (i == 0 or s[i - 1] in {' ', '\t'}):
      let j = skipWordChars(s, i + 1, {'_'})
      toks.add(i, j, tkDecorator)
      i = j
      continue

    let (r, rn) = runeAt(s, i)

    # numbers
    if r.isPyDigit and (i == 0 or not s.runeBefore(i).isPyAlnum):
      var j = i
      while j < s.len:
        let (q, qn) = runeAt(s, j)
        if q.isPyDigit or (int(q) < 0x80 and char(int(q)) in
            {'.', 'x', 'X', 'o', 'O', 'b', 'B', '_', 'a'..'f', 'A'..'F'}):
          j += qn
        else:
          break
      toks.add(i, j, tkNumber)
      i = j
      continue

    # words: keywords, definitions, builtins, booleans
    if r.isPyAlpha or ch == '_':
      var j = skipWordChars(s, i, {'_'})
      let (found, cls) = c.classify(s, i, j)
      if not found:
        toks.add(i, j, tkNormal)
      else:
        case cls
        of wcKeyword: toks.add(i, j, tkKeyword)
        of wcBuiltin: toks.add(i, j, tkBuiltin)
        of wcBool: toks.add(i, j, tkBool)
        of wcDefinition:
          toks.add(i, j, tkDefinition)
          if isNameFollows(s, i, j):     # colour the name after class/def/fn...
            var k = j
            while k < s.len and s[k] == ' ':
              toks.add(k, k + 1, tkNormal)
              inc k
            if k < s.len and (runeAt(s, k)[0].isPyAlpha or s[k] == '_'):
              let nameStart = k
              k = skipWordChars(s, k, {'_'})
              toks.add(nameStart, k, tkFuncName)
            j = k
      i = j
      continue

    # anything else: one character
    toks.add(i, i + rn, tkNormal)
    i += rn
  NoState

proc tokenize*(line: string, lang: Lang, state = NoState): (seq[Token], LexState) =
  var toks: seq[Token]
  let st = tokenize(line.toOpenArray(0, line.high), lang, state, toks)
  (toks, st)

# --- per-document highlighter ------------------------------------------------

type
  StateCache = ref object
    states: seq[LexState]       ## states[i] = state at the start of line i
    winStart: int               ## sync window: win[i] = state at the start of
    win: seq[LexState]          ## line winStart + i, assuming none at winStart

  Highlighter* = ref object
    ## Tokens for a document's lines with multi-line strings and comments.
    ## The start state of each line is cached; an edit drops the cached states
    ## below the edited line. Far jumps resync from `syncLines` above the
    ## target instead of lexing the whole file (Vim's `syn sync minlines`),
    ## once: the states go into a second cache (the sync window) that the
    ## rows below reuse and extend.
    doc: Document
    lang*: Lang
    syncLines*: int
    cache: StateCache
    listener: int
    buf: string
    scratch: seq[Token]

proc invalidate(c: StateCache, row: int) =
  if c.states.len > row + 1: c.states.setLen(row + 1)
  if row < c.winStart: c.win.setLen(0)
  elif c.win.len > row + 1 - c.winStart: c.win.setLen(row + 1 - c.winStart)

proc newHighlighter*(doc: Document, lang: Lang, syncLines = SyncLines): Highlighter =
  let cache = StateCache(states: @[NoState])
  result = Highlighter(doc: doc, lang: lang, syncLines: syncLines, cache: cache,
                       listener: -1)
  if lang != langNone:
    result.listener = doc.addListener(
      proc (e: Edit, insertedEnd: Pos) = cache.invalidate(e.start.row),
      proc (b: LineBlock) = cache.invalidate(b.rows[0]))

proc close*(h: Highlighter) =
  if h.listener >= 0:
    h.doc.removeListener(h.listener)
    h.listener = -1

func cachedLines*(h: Highlighter): int = h.cache.states.len

proc loadLine(h: Highlighter, row: int) {.inline.} =
  h.buf.setLen(0)
  h.doc.rope.addLine(row, h.buf)

proc lexLine(h: Highlighter, row: int, state: LexState): LexState {.inline.} =
  h.loadLine(row)
  tokenize(h.buf.toOpenArray(0, h.buf.high), h.lang, state, h.scratch)

proc startState*(h: Highlighter, row: int): LexState =
  let states = h.cache
  if row < states.states.len:
    return states.states[row]
  if row - states.states.len > h.syncLines:
    let c = h.cache
    if c.win.len == 0 or row < c.winStart or row - (c.winStart + c.win.len) >= h.syncLines:
      c.winStart = row - h.syncLines
      c.win.setLen(0)
      c.win.add NoState
    while c.winStart + c.win.len <= row:
      let st = h.lexLine(c.winStart + c.win.len - 1, c.win[^1])
      c.win.add st
    return c.win[row - c.winStart]
  while states.states.len <= row:
    let r = states.states.len - 1
    let st = h.lexLine(r, states.states[r])
    states.states.add st
  states.states[row]

proc tokens*(h: Highlighter, row: int, toks: var seq[Token]) =
  ## Tokens of line `row` (byte ranges into `h.line(row)`).
  let st = if h.lang == langNone: NoState else: h.startState(row)
  h.loadLine(row)
  discard tokenize(h.buf.toOpenArray(0, h.buf.high), h.lang, st, toks)

proc tokens*(h: Highlighter, row: int): seq[Token] =
  h.tokens(row, result)

proc lastLine*(h: Highlighter): lent string =
  ## The text of the line the last `tokens` call lexed.
  h.buf

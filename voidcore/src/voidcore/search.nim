## Search and replace: patterns, the search state, substitute.
##
## A port of `void/modes/search.py`, which is the spec (the differential test
## tests/test_voidcore_search.py runs both on random documents and patterns).
##
## Patterns are Python `re` syntax (decision D9) plus Vim's `\<` `\>` (word
## start / end) and `\c` `\C` (ignore / match case). nim-regex is close to
## Python `re`; `translate` rewrites the rest so a pattern means the same in
## both. What still differs (the "gaps", each a `PatternError` or a
## documented difference; tests/test_voidcore_search.py lists them):
##
## * no backreferences (`\1`, `(?P=name)`), no atomic groups `(?>...)`, no
##   possessive quantifiers (`a*+`), no conditionals `(?(1)a|b)`, no
##   `\N{NAME}`: these raise `PatternError` ("... not supported");
## * repetition counts above 32767 are an error (Python allows more);
## * group names are ASCII (`[_0-9a-zA-Z]`); Python allows any identifier;
## * case-insensitive matching follows nim-regex's case folding: the same as
##   Python's for everything we tried except `İ` (U+0130) and a few
##   characters inside ranges (`(?i)[à-ÿ]` also matches `ß`);
## * a negated class escape inside brackets (`[\W]`, `[\S]`) uses
##   nim-regex's definition (`\W` there treats combining marks as word
##   characters; Python doesn't); outside brackets `\w \W \s \S \b \B \<
##   \>` are rewritten to Python's exact classes;
## * after an empty match Python retries at the same place for a non-empty
##   one (`a??` on "a" finds "" and then "a"); nim-regex moves on;
## * nim-regex extras are accepted: `\p{Greek}` / `\P{..}` classes,
##   `\x{263A}`, `\z`, `[[:alpha:]]`-style classes are *not* (`[` inside a
##   class is literal, as in Python).
##
## Matches never cross a line break. Columns are code points.

import std/[math, options, strutils, tables, unicode]
import pkg/regex
import pkg/regex/nfatype except Regex2   # toRegex: group count and names
import ./document, ./rope

export options

type
  PatternError* = object of ValueError
    ## The pattern or the replacement is not valid; the message says why.

  Pattern* = object
    ## A compiled search pattern.
    query*: string        ## what the user typed
    exact*, fast*: string ## the nim-regex texts it became (see `translate`)
    caseless*: bool
    literal*: string      ## non-empty: plain case-sensitive text (fast paths)
    folded*: string       ## non-empty: plain ASCII text, ignoring case (lower-cased)
    windowSafe*: bool     ## can be searched over many lines at once
    approx*: bool         ## the exact variant didn't compile (see `compilePattern`)
    re, reFast: Regex2    ## exact (any text) / fast (ASCII text)
    groups: int           ## capture groups
    names: Table[string, int]

  TemplateKind = enum tkText, tkGroup

  TemplatePart = object
    case kind: TemplateKind
    of tkText: text: string
    of tkGroup: group: int        ## 0 = the whole match

  Template* = seq[TemplatePart]

proc patternError(msg: string) {.noreturn.} =
  raise newException(PatternError, msg)

# ------------------------------------------------------------------ smartcase

proc hasUpper*(query: string): bool =
  ## Vim's smartcase test: an upper-case letter not right after a backslash.
  var i = 0
  while i < query.len:
    if query[i] == '\\':
      i += 1
      if i < query.len: i += runeLenAt(query, i)
      continue
    let r = runeAt(query, i)
    if r.isUpper: return true
    i += runeLenAt(query, i)

# ------------------------------------------------------------------ translation
#
# `translate` writes two nim-regex texts for one Python pattern:
#
# * `exact`: Python's classes spelled out (`\w` = `[\p{L}\p{N}_]`, `\b` as
#   lookarounds over that class, `\s` = str.isspace()), right on any text;
# * `fast`: nim-regex's own `\w`, `\b`; the same matches on pure-ASCII text
#   (where the class definitions agree) and much faster.
#
# Both are written so that nothing can ever match a line break: `\n` is
# added to negated classes, `\s` leaves it out, `.` never matches it (the
# `s` flag is dropped), `^ $ \A \Z` become multi-line anchors. Inside one
# line that changes nothing (a line has no line break), and it lets a search
# run over many lines at once with exactly the per-line results. Where the
# translator can't promise that (`\p{..}`, hex escapes, a positive class
# that could hold a line break), `windowSafe` is false and the search goes
# line by line.

const
  WordBody = "\\p{L}\\p{N}_"            ## Python's \w: str.isalnum() or "_"
  WordBodyAscii = "a-zA-Z0-9_"
  # str.isspace() without the line break
  SpaceBody = "\\t\\x0b-\\r\\x1c-\\x20\\x{85}\\x{a0}\\x{1680}\\x{2000}-\\x{200a}" &
              "\\x{2028}\\x{2029}\\x{202f}\\x{205f}\\x{3000}"
  SpaceBodyAscii = " \\t\\x0b-\\r"
  PySpecial = {'.', '^', '$', '*', '+', '?', '{', '}', '[', ']', '\\', '|', '(', ')'}
  OctDigits = {'0'..'7'}
  WordChars = {'a'..'z', 'A'..'Z', '0'..'9', '_'}

proc hexEsc(code: int): string = "\\x{" & toHex(code, if code > 0xFFFF: 6 else: 4) & "}"

type
  Mark = (int, int)           ## an index into (exact, fast)

  Translator = object
    src: string
    i: int
    ex, fa: string            ## exact and fast output
    caseFlag: int             ## -1 none, 0 \C, 1 \c
    verbose, ascii: seq[bool] ## per open group (index 0: the whole pattern)
    groupStarts: seq[Mark]    ## where each open group's "(" is
    lastAtom: Mark            ## where the last repeatable item starts; (-1, -1) none
    lastWordLit: bool         ## the last item is a single ASCII word character
    atStart: bool             ## nothing but global flags seen yet
    windowSafe: bool
    globalCaseless: bool      ## a leading "(?i)"
    names: seq[string]        ## group names so far

const NoAtom: Mark = (-1, -1)

proc error(t: Translator, msg: string) {.noreturn.} =
  patternError("invalid pattern: " & msg)

proc peek(t: Translator, k = 0): char =
  if t.i + k < t.src.len: t.src[t.i + k] else: '\0'

proc mark(t: Translator): Mark = (t.ex.len, t.fa.len)

proc both(t: var Translator, s: string) =
  t.ex.add s
  t.fa.add s

proc emit(t: var Translator, exact, fast: string) =
  t.ex.add exact
  t.fa.add fast

proc literalRune(t: var Translator, at: int, lineBreakOk = false): string =
  ## The character at `src[at]` as a literal; notes a line break.
  let c = t.src[at]
  if c == '\n' and not lineBreakOk: t.windowSafe = false
  if ord(c) < 0x80:
    if c in WordChars: $c else: hexEsc(ord(c))
  else:
    t.src[at ..< at + runeLenAt(t.src, at)]

proc octal(t: var Translator, first: int, maxDigits: int): int =
  ## Up to `maxDigits` octal digits, the first already read.
  result = first
  var n = 1
  while n < maxDigits and t.peek in OctDigits:
    result = result * 8 + (ord(t.peek) - ord('0'))
    inc t.i
    inc n

proc octalChar(t: var Translator, v: int): string =
  if v > 0o377: t.error("octal escape value outside of range 0-0o377")
  if v == 10: t.windowSafe = false
  hexEsc(v)

proc escapeArg(t: var Translator, c: char): string =
  ## `\x \u \U \p \P` with their digits / braces, as they are (nim-regex
  ## checks them; `\x{..}` and `\p{..}` are nim-regex extras). Any of them
  ## could be a line break, so the search goes line by line.
  t.windowSafe = false
  result = "\\" & c
  if t.peek == '{' and c in {'x', 'p', 'P'}:
    let close = t.src.find('}', t.i)
    if close < 0: t.error("missing }")
    result.add t.src[t.i .. close]
    t.i = close + 1
    return
  let n = case c
          of 'x': 2
          of 'u': 4
          of 'U': 8
          else: 1
  for _ in 0 ..< n:
    if t.i >= t.src.len or (c in {'x', 'u', 'U'} and t.peek notin HexDigits):
      t.error("incomplete escape \\" & c)
    result.add t.src[t.i]
    inc t.i

proc parseClass(t: var Translator) =
  ## t.i is on "[". A "[" inside is literal (as in Python, unlike POSIX
  ## classes); a negated class also leaves out the line break.
  t.lastAtom = t.mark
  t.lastWordLit = false
  let open = t.i
  inc t.i
  t.both "["
  var negated = false
  if t.peek == '^':
    negated = true
    t.both "^"
    inc t.i
  var prevCode = -1        # code of the last single character, -1 if not one
  var rangeFrom = -1       # after "x-": the range's first code
  template single(code: int) =
    if rangeFrom >= 0:
      if rangeFrom <= 10 and code >= 10 and not negated: t.windowSafe = false
      rangeFrom = -1
      prevCode = -1
    else:
      prevCode = code
  template other() =
    if rangeFrom >= 0 and not negated: t.windowSafe = false
    rangeFrom = -1
    prevCode = -1
  if t.peek == ']':              # a "]" right after "[" or "[^" is literal
    t.both "\\]"
    prevCode = ord(']')
    inc t.i
  while true:
    if t.i >= t.src.len:
      t.i = open
      t.error("unterminated character set")
    let c = t.src[t.i]
    case c
    of ']':
      inc t.i
      if negated: t.both "\\n"
      t.both "]"
      return
    of '-':
      t.both "-"
      inc t.i
      if prevCode >= 0 and t.peek != ']': rangeFrom = prevCode
      prevCode = -1
    of '\\':
      inc t.i
      if t.i >= t.src.len:
        t.i = open
        t.error("unterminated character set")
      let e = t.src[t.i]
      let ascii = t.ascii[^1]
      inc t.i
      case e
      of 'w':
        t.emit(if ascii: WordBodyAscii else: WordBody, if ascii: WordBodyAscii else: "\\w")
        other()
      of 's':
        t.both(if ascii: SpaceBodyAscii else: SpaceBody)
        other()
      of 'd':
        t.both(if ascii: "0-9" else: "\\d")
        other()
      of 'W', 'S', 'D':
        # nim-regex's own classes (they include the line break)
        if not negated: t.windowSafe = false
        t.both "\\" & e
        other()
      of 'b':
        t.both "\\x{0008}"
        single(8)
      of 'a', 'f', 'n', 'r', 't', 'v':
        let code = case e
                   of 'a': 7
                   of 'f': 12
                   of 'n': 10
                   of 'r': 13
                   of 't': 9
                   else: 11
        if code == 10 and not negated: t.windowSafe = false
        t.both hexEsc(code)
        single(code)
      of 'x', 'u', 'U', 'p', 'P':
        let s = t.escapeArg(e)
        t.both s
        other()
      of '0'..'7':
        let v = t.octal(ord(e) - ord('0'), 3)
        t.both t.octalChar(v)
        single(v)
      of '8', '9': t.error("bad escape \\" & e)
      else:
        if e in {'a'..'z', 'A'..'Z'}: t.error("bad escape \\" & e)
        let at = t.i - 1
        t.both t.literalRune(at, lineBreakOk = negated)
        single(int(runeAt(t.src, at)))
        t.i = at + runeLenAt(t.src, at)
    else:
      let code = int(runeAt(t.src, t.i))
      t.both t.literalRune(t.i, lineBreakOk = negated)
      single(code)
      t.i += runeLenAt(t.src, t.i)

proc parseRepeat(t: Translator): Option[(int, int, int)] =
  ## A `{m}`, `{m,}`, `{,n}`, `{m,n}` at t.i: (lo, hi or -1, length).
  var j = t.i + 1
  var lo, hi = -1
  var a = j
  while j < t.src.len and t.src[j] in Digits: inc j
  if j > a: lo = parseInt(t.src[a ..< j])
  if j < t.src.len and t.src[j] == '}':
    if lo < 0: return none((int, int, int))
    return some((lo, lo, j + 1 - t.i))
  if j >= t.src.len or t.src[j] != ',': return none((int, int, int))
  inc j
  a = j
  while j < t.src.len and t.src[j] in Digits: inc j
  if j > a: hi = parseInt(t.src[a ..< j])
  if j >= t.src.len or t.src[j] != '}': return none((int, int, int))
  some((max(lo, 0), hi, j + 1 - t.i))

proc afterRepeat(t: var Translator) =
  ## Lazy "?" passes through; possessive "+" is not supported.
  if t.peek == '?':
    t.both "?"
    inc t.i
  elif t.peek == '+':
    patternError("invalid pattern: possessive quantifiers are not supported")
  t.lastAtom = NoAtom
  t.lastWordLit = false

proc flagLetters(t: var Translator, letters: string, add, remove: var string,
                 verbose, ascii: var bool) =
  ## `m` and `s` are dropped: inside one line they change nothing (and the
  ## translation needs `^ $` multi-line and `.` never matching "\n").
  var neg = false
  for ch in letters:
    case ch
    of '-': neg = true
    of 'i':
      if neg: remove.add ch else: add.add ch
    of 'm', 's': discard
    of 'x': verbose = not neg
    of 'a':
      if neg: t.error("bad inline flag: cannot turn off flag 'a'")
      ascii = true
    of 'u':
      if neg: t.error("bad inline flag: cannot turn off flag 'u'")
    of 'L': t.error("bad inline flag: cannot use 'L' flag with a str pattern")
    else: t.error("unknown flag")

proc openGroup(t: var Translator, text: string, verbose, ascii: bool) =
  t.groupStarts.add t.mark
  t.both text
  t.verbose.add verbose
  t.ascii.add ascii
  t.atStart = false
  t.lastAtom = NoAtom
  t.lastWordLit = false

proc parseGroup(t: var Translator) =
  ## t.i is on "(".
  let v = t.verbose[^1]
  let a = t.ascii[^1]
  if t.peek(1) != '?':
    inc t.i
    t.openGroup("(", v, a)
    return
  let kind = t.peek(2)
  case kind
  of ':', '=', '!':
    t.i += 3
    t.openGroup("(?" & kind, v, a)
  of '<':
    let k2 = t.peek(3)
    if k2 notin {'=', '!'}: t.error("unknown extension ?<" & k2)
    t.i += 4
    t.openGroup("(?<" & k2, v, a)
  of 'P':
    if t.peek(3) == '<':
      let close = t.src.find('>', t.i + 4)
      if close < 0: t.error("missing >, unterminated name")
      let name = t.src[t.i + 4 ..< close]
      if name.len == 0: t.error("missing group name")
      if name[0] in Digits or not name.allCharsInSet(WordChars):
        t.error("bad character in group name '" & name & "'")
      if name in t.names: t.error("redefinition of group name '" & name & "'")
      t.names.add name
      t.i = close + 1
      t.openGroup("(?P<" & name & ">", v, a)
    elif t.peek(3) == '=':
      patternError("invalid pattern: backreferences are not supported")
    else:
      t.error("unknown extension ?P" & t.peek(3))
  of '#':
    let close = t.src.find(')', t.i)
    if close < 0: t.error("missing ), unterminated comment")
    t.i = close + 1              # a comment changes nothing (not even lastAtom)
  of '>':
    patternError("invalid pattern: atomic groups are not supported")
  of '(':
    patternError("invalid pattern: conditional groups are not supported")
  else:
    # flags: "(?aiLmsux)" (global, only at the start) or "(?imsx-imsx:...)"
    var j = t.i + 2
    while j < t.src.len and t.src[j] in {'a', 'i', 'L', 'm', 's', 'u', 'x', '-'}: inc j
    if j >= t.src.len or j == t.i + 2 or t.src[j] notin {')', ':'}:
      t.i = j
      t.error(if j >= t.src.len: "missing -, : or )" else: "unknown extension")
    let letters = t.src[t.i + 2 ..< j]
    var add, remove = ""
    var verbose = v
    var ascii = a
    if t.src[j] == ')':
      if '-' in letters: t.error("missing :")
      if not t.atStart:
        t.error("global flags not at the start of the expression")
      t.flagLetters(letters, add, remove, verbose, ascii)
      t.verbose[0] = verbose
      t.ascii[0] = ascii
      if 'i' in add: t.globalCaseless = true
      if add.len > 0: t.both "(?" & add & ")"
      t.i = j + 1
      return
    t.flagLetters(letters, add, remove, verbose, ascii)
    t.i = j + 1
    t.openGroup("(?" & add & (if remove.len > 0: "-" & remove else: "") & ":",
                verbose, ascii)

proc nextIsWordLit(t: Translator): bool =
  ## The pattern goes on with a plain ASCII word character that must match
  ## (no quantifier after it that could skip it).
  t.peek in WordChars and t.peek(1) notin {'*', '?', '{'} and not t.verbose[^1]

proc escape(t: var Translator) =
  ## t.i is on the backslash.
  if t.i + 1 >= t.src.len:
    t.error("bad escape (end of pattern)")
  let c = t.src[t.i + 1]
  let ascii = t.ascii[^1]
  t.i += 2
  let w = if ascii: WordBodyAscii else: WordBody
  let wf = if ascii: "[" & WordBodyAscii & "]" else: "\\w"
  t.lastAtom = t.mark
  let wasWordLit = t.lastWordLit
  t.lastWordLit = false
  case c
  of '<':
    # word start: a word character follows and none comes before
    if t.nextIsWordLit:
      t.emit("(?<![" & w & "])", if ascii: "(?<![" & w & "])" else: "\\b")
    else:
      t.emit("(?<![" & w & "])(?=[" & w & "])",
             if ascii: "(?<![" & w & "])(?=[" & w & "])" else: "\\b(?=\\w)")
    t.lastAtom = NoAtom
  of '>':
    if wasWordLit:
      t.emit("(?![" & w & "])", if ascii: "(?![" & w & "])" else: "\\b")
    else:
      t.emit("(?<=[" & w & "])(?![" & w & "])",
             if ascii: "(?<=[" & w & "])(?![" & w & "])" else: "\\b(?<=\\w)")
    t.lastAtom = NoAtom
  of 'c': t.caseFlag = 1; t.lastAtom = NoAtom
  of 'C': t.caseFlag = 0; t.lastAtom = NoAtom
  of 'w': t.emit("[" & w & "]", wf)
  of 'W': t.emit("[^" & w & "\\n]", if ascii: "[^" & w & "\\n]" else: "[^\\w\\n]")
  of 's': t.both "[" & (if ascii: SpaceBodyAscii else: SpaceBody) & "]"
  of 'S': t.both "[^" & (if ascii: SpaceBodyAscii else: SpaceBody) & "\\n]"
  of 'd': t.both(if ascii: "[0-9]" else: "\\d")
  of 'D': t.both(if ascii: "[^0-9\\n]" else: "[^\\d\\n]")
  of 'b', 'B':
    let fast = if ascii: "" elif c == 'b': "\\b" else: "\\B"
    let wc = "[" & w & "]"
    let exact = if c == 'B': "(?:(?<=" & wc & ")(?=" & wc & ")|(?<!" & wc & ")(?!" & wc & "))"
                else: "(?:(?<=" & wc & ")(?!" & wc & ")|(?<!" & wc & ")(?=" & wc & "))"
    t.emit(exact, if fast.len > 0: fast else: exact)
    t.lastAtom = NoAtom
  of 'A': t.both "^"; t.lastAtom = NoAtom
  of 'Z', 'z': t.both "$"; t.lastAtom = NoAtom
  of 'a', 'f', 'n', 'r', 't', 'v':
    let code = case c
               of 'a': 7
               of 'f': 12
               of 'n': 10
               of 'r': 13
               of 't': 9
               else: 11
    if code == 10: t.windowSafe = false
    t.both hexEsc(code)
  of 'x', 'u', 'U', 'p', 'P':
    let s = t.escapeArg(c)
    t.both s
  of 'N': patternError("invalid pattern: \\N{...} is not supported")
  of '0':
    t.both t.octalChar(t.octal(0, 3))
  of '1'..'9':
    if c in OctDigits and t.peek in OctDigits and t.peek(1) in OctDigits:
      t.both t.octalChar(t.octal(ord(c) - ord('0'), 3))
    else:
      patternError("invalid pattern: backreferences are not supported")
  else:
    if c in {'a'..'z', 'A'..'Z'}:
      t.i -= 2
      t.error("bad escape \\" & c)
    let at = t.i - 1
    t.both t.literalRune(at)
    t.i = at + runeLenAt(t.src, at)

proc translate*(query: string): tuple[exact, fast: string, caseFlag: int,
                                      windowSafe, globalCaseless: bool] =
  ## The nim-regex texts for a Python-syntax pattern (with `\< \> \c \C`),
  ## the case flag it set (-1 none, 0 `\C` match case, 1 `\c` ignore case)
  ## and whether it can be searched over many lines at once. Compile both
  ## with `regexMultiline`. Raises PatternError.
  var t = Translator(src: query, caseFlag: -1, verbose: @[false], ascii: @[false],
                     lastAtom: NoAtom, atStart: true, windowSafe: true)
  while t.i < t.src.len:
    let c = t.src[t.i]
    if t.verbose[^1]:
      if c in Whitespace:
        inc t.i
        continue
      if c == '#':
        t.i = t.src.len
        break
    case c
    of '\\':
      t.escape()
      t.atStart = false
    of '[':
      t.parseClass()
      t.atStart = false
    of '(':
      t.parseGroup()
    of ')':
      if t.groupStarts.len == 0: t.error("unbalanced parenthesis")
      t.both ")"
      inc t.i
      t.lastAtom = t.groupStarts.pop()
      t.lastWordLit = false
      discard t.verbose.pop()
      discard t.ascii.pop()
    of '{':
      let rep = t.parseRepeat()
      if rep.isNone:
        t.lastAtom = t.mark
        t.lastWordLit = false
        t.both "\\{"
        inc t.i
      else:
        let (lo, hi, n) = rep.get
        if t.lastAtom == NoAtom: t.error("nothing to repeat")
        if hi >= 0 and lo > hi: t.error("min repeat greater than max repeat")
        if hi == 0:
          # nim-regex makes X{0} match nothing at all; Python matches "".
          # Keep X (its groups keep their numbers) but never let it match.
          let (a, b) = t.lastAtom
          let atomE = t.ex[a .. ^1]
          let atomF = t.fa[b .. ^1]
          t.ex.setLen(a)
          t.fa.setLen(b)
          t.emit("(?:(?=a)(?=b)" & atomE & ")?", "(?:(?=a)(?=b)" & atomF & ")?")
        elif hi < 0: t.both "{" & $lo & ",}"
        else: t.both "{" & $lo & "," & $hi & "}"
        t.i += n
        t.afterRepeat()
      t.atStart = false
    of '*', '+', '?':
      if t.lastAtom == NoAtom: t.error("nothing to repeat")
      t.both $c
      inc t.i
      t.afterRepeat()
      t.atStart = false
    of '}', ']':
      t.lastAtom = t.mark
      t.lastWordLit = false
      t.both "\\" & c
      inc t.i
      t.atStart = false
    of '^', '$', '|':
      t.both $c
      inc t.i
      t.lastAtom = NoAtom
      t.lastWordLit = false
      t.atStart = false
    of '.':
      t.lastAtom = t.mark
      t.lastWordLit = false
      t.both "."
      inc t.i
      t.atStart = false
    else:
      t.lastAtom = t.mark
      t.both t.literalRune(t.i)
      t.lastWordLit = c in WordChars
      t.i += runeLenAt(t.src, t.i)
      t.atStart = false
  if t.groupStarts.len > 0:
    t.error("missing ), unterminated subpattern")
  (t.ex, t.fa, t.caseFlag, t.windowSafe, t.globalCaseless)

proc plainText(query: string): string =
  ## The plain text `query` matches, if it has no regex syntax (besides
  ## `\c`/`\C`); else "".
  # (built in a local: `return ""` over a half-built `result` leaked under
  # ORC in Nim 2.2.14, found by ASan)
  var text = ""
  var i = 0
  while i < query.len:
    let c = query[i]
    if c == '\\' and i + 1 < query.len and query[i + 1] in {'c', 'C'}:
      i += 2
      continue
    if c in PySpecial or c == '\n': return
    text.add c
    inc i
  result = move text

proc literalOf(query: string, caseless: bool): string =
  ## The plain text for the case-sensitive fast paths, or "".
  if not caseless: result = plainText(query)

proc foldedOf(query: string, caseless: bool): string =
  ## Lower-cased plain ASCII text for the ignore-case fast path, or "".
  ## (On ASCII text an ASCII letter only ever matches its two cases.)
  if not caseless: return
  let text = plainText(query)
  for c in text:
    if ord(c) >= 0x80: return
  result = text.toLowerAscii

proc compileRegex(text: string, flags: RegexFlags): Regex2 =
  ## nim-regex 0.26.1 fails an internal assertion (a Defect) on a lookaround
  ## inside a counted repeat, e.g. `((?<=a)x){2}`: report it like an error.
  try:
    result = re2(text, flags)
  except RegexError as e:
    patternError("invalid pattern: " & e.msg.splitLines()[0])
  except Defect:
    patternError("invalid pattern: a lookaround inside a counted repeat {n} " &
                 "is not supported")

proc compilePattern*(query: string, ignorecase = false, smartcase = false): Pattern =
  ## The compiled pattern for what the user typed. Raises PatternError.
  ##
  ## If only the exact variant fails (its `\b \< \>` are lookarounds, the
  ## fast one's aren't: `(\bx){2}`), the fast variant is used on all text
  ## and `approx` is set: there `\w \b \< \>` follow nim-regex's word
  ## class (combining marks count as word characters; Python: not).
  let tr = translate(query)
  var caseless = if tr.caseFlag >= 0: tr.caseFlag == 1
                 else: ignorecase and not (smartcase and hasUpper(query))
  let flags = if caseless: {regexMultiline, regexCaseless} else: {regexMultiline}
  result.query = query
  result.exact = tr.exact
  result.fast = tr.fast
  result.caseless = caseless or tr.globalCaseless
  result.literal = literalOf(query, caseless)
  result.folded = foldedOf(query, caseless)
  result.windowSafe = tr.windowSafe
  try:
    result.re = compileRegex(tr.exact, flags)
    result.reFast = if tr.fast == tr.exact: result.re else: compileRegex(tr.fast, flags)
  except PatternError:
    if tr.fast == tr.exact: raise
    result.reFast = compileRegex(tr.fast, flags)
    result.re = result.reFast
    result.approx = true
  let r = result.re.toRegex
  result.groups = r.groupsCount
  for name, idx in r.namedGroups: result.names[name] = idx + 1

proc literalPattern*(text: string, wholeWord = (false, false)): string =
  ## The pattern text that searches for `text` literally (for * and #);
  ## escapes like Python's `re.escape`.
  const special = {'\t', '\n', '\v', '\f', '\r', ' ', '#', '$', '&', '(', ')', '*', '+',
                   '-', '.', '?', '[', '\\', ']', '^', '{', '|', '}', '~'}
  if wholeWord[0]: result.add "\\<"
  for ch in text:
    if ch in special: result.add '\\'
    result.add ch
  if wholeWord[1]: result.add "\\>"

# ------------------------------------------------------------------ matching

func isAscii(s: string): bool =
  for c in s:
    if ord(c) >= 0x80: return false
  true

proc toCols(s: string, ascii: bool, b: int, at: var (int, int)): int =
  ## Byte offset `b` -> code point column; `at` = (byte, col) cursor that
  ## only moves forward (matches come in order).
  if ascii: return b
  if b < at[0]: at = (0, 0)
  var (i, col) = at
  while i < b:
    if (ord(s[i]) and 0xC0) != 0x80: inc col
    inc i
  at = (b, col)
  col

proc toByteOff(s: string, col: int): int =
  ## Byte offset of column `col`, or -1 past the end of the line.
  var c = 0
  while result < s.len and c < col:
    result += runeLenAt(s, result)
    inc c
  if c < col: result = -1

template regexFor(p: Pattern, ascii: bool): Regex2 =
  ## The fast variant gives the same matches on ASCII text.
  if ascii: p.reFast else: p.re

iterator spans*(p: Pattern, line: string): (int, int) =
  ## (start, end) code-point columns of every match in `line`, in order.
  let ascii = line.isAscii
  var at = (0, 0)
  for b in findAllBounds(line, p.regexFor(ascii)):
    let s = toCols(line, ascii, b.a, at)
    let e = toCols(line, ascii, b.b + 1, at)
    yield (s, e)

proc lineSpans*(p: Pattern, line: string): seq[(int, int)] =
  for sp in p.spans(line): result.add sp

proc contains*(p: Pattern, line: string): bool =
  if p.literal.len > 0: return line.contains(p.literal)
  line.contains(p.regexFor(line.isAscii))

proc matchAt(p: Pattern, line: string, col: int, m: var RegexMatch2): bool =
  ## Python's `pattern.match(line, col)`: a match starting exactly at `col`.
  let b = toByteOff(line, col)
  if b < 0: return false
  if not find(line, p.regexFor(line.isAscii), m, b): return false
  m.boundaries.a == b

# ------------------------------------------------------------------ templates

proc makeTemplate*(replacement: string): string =
  ## A replacement in `re` template syntax, with `\0` meaning the whole match.
  var i = 0
  while i < replacement.len:
    let ch = replacement[i]
    if ch == '\\' and i + 1 < replacement.len:
      let nxt = replacement[i + 1]
      if nxt == '0' and not (i + 2 < replacement.len and replacement[i + 2] in Digits):
        result.add "\\g<0>"
      else:
        result.add ch
        result.add nxt
      i += 2
    else:
      result.add ch
      inc i

proc parseTemplate*(p: Pattern, tmpl: string): Template =
  ## Python's `re` template parser: `\1`, `\g<1>`, `\g<name>`, octal
  ## escapes, `\n` and the other C escapes. Raises PatternError.
  var lit = ""
  template flush() =
    if lit.len > 0:
      result.add TemplatePart(kind: tkText, text: lit)
      lit = ""
  proc bad(msg: string) {.noreturn.} = patternError("invalid replacement: " & msg)
  proc addGroup(res: var Template, lit: var string, idx: int) =
    if idx > p.groups: bad("invalid group reference " & $idx)
    if lit.len > 0:
      res.add TemplatePart(kind: tkText, text: lit)
      lit = ""
    res.add TemplatePart(kind: tkGroup, group: idx)
  var i = 0
  let s = tmpl
  while i < s.len:
    let ch = s[i]
    if ch != '\\':
      lit.add ch
      inc i
      continue
    if i + 1 >= s.len: bad("bad escape (end of pattern)")
    let c = s[i + 1]
    i += 2
    case c
    of 'g':
      if i >= s.len or s[i] != '<': bad("missing <")
      let close = s.find('>', i + 1)
      if close < 0: bad("missing >, unterminated name")
      let name = s[i + 1 ..< close]
      if name.len == 0: bad("missing group name")
      i = close + 1
      if name.allCharsInSet(Digits):
        addGroup(result, lit, parseInt(name))
      else:
        if name[0] in Digits or not name.allCharsInSet({'a'..'z', 'A'..'Z', '0'..'9', '_'}):
          bad("bad character in group name '" & name & "'")
        if name notin p.names: bad("unknown group name '" & name & "'")
        addGroup(result, lit, p.names[name])
    of '0':
      var v = 0
      var n = 0
      while n < 2 and i < s.len and s[i] in OctDigits:
        v = v * 8 + ord(s[i]) - ord('0')
        inc i
        inc n
      lit.add Rune(v and 0xff).toUTF8
    of '1'..'9':
      var digits = $c
      var octal = false
      if i < s.len and s[i] in Digits:
        digits.add s[i]
        inc i
        if c in OctDigits and digits[1] in OctDigits and i < s.len and s[i] in OctDigits:
          digits.add s[i]
          inc i
          octal = true
          let v = parseOctInt(digits)
          if v > 0o377: bad("octal escape value \\" & digits & " outside of range 0-0o377")
          lit.add Rune(v).toUTF8
      if not octal: addGroup(result, lit, parseInt(digits))
    of 'a': lit.add '\a'
    of 'b': lit.add '\b'
    of 'f': lit.add '\f'
    of 'n': lit.add '\n'
    of 'r': lit.add '\r'
    of 't': lit.add '\t'
    of 'v': lit.add '\v'
    of '\\': lit.add '\\'
    else:
      if c in {'a'..'z', 'A'..'Z'}: bad("bad escape \\" & c)
      lit.add '\\'
      lit.add c
  flush()

proc expand(t: Template, line: string, m: RegexMatch2): string =
  for part in t:
    case part.kind
    of tkText: result.add part.text
    of tkGroup:
      let b = if part.group == 0: m.boundaries else: m.group(part.group - 1)
      if b.a >= 0 and b.b >= b.a: result.add line[b]

proc subLine(p: Pattern, t: Template, line: string, every: bool): (string, int) =
  ## Python's `pattern.subn(template, line, count=0 if every else 1)`.
  var res = ""
  var last = 0
  var n = 0
  for m in findAll(line, p.regexFor(line.isAscii)):
    let a = m.boundaries.a
    let b = m.boundaries.b + 1
    res.addChars line.toOpenArray(last, a - 1)
    res.add expand(t, line, m)
    last = b
    inc n
    if not every: break
  if n == 0: return (line, 0)
  res.addChars line.toOpenArray(last, line.high)
  (res, n)

func splitUnescaped*(text: string, sep = '/'): seq[string] =
  ## Split on `sep` where it isn't escaped with a backslash; `\/` becomes `/`.
  var cur = ""
  var i = 0
  while i < text.len:
    let ch = text[i]
    if ch == '\\' and i + 1 < text.len:
      if text[i + 1] == sep: cur.add sep
      else: cur.add text[i .. i + 1]
      i += 2
      continue
    if ch == sep:
      result.add cur
      cur = ""
    else:
      cur.add ch
    inc i
  result.add cur

proc splitUnescaped*(text: string, sep: Rune): seq[string] =
  ## `splitUnescaped` with any character as the separator (`:s` takes any
  ## non-word character as its delimiter).
  if int(sep) < 0x80: return splitUnescaped(text, char(int(sep)))
  let s = $sep
  var cur = ""
  var i = 0
  while i < text.len:
    if text[i] == '\\' and i + 1 < text.len:
      let n = runeLenAt(text, i + 1)
      if text.continuesWith(s, i + 1): cur.add s
      else: cur.add text[i .. i + n]
      i += 1 + n
      continue
    if text.continuesWith(s, i):
      result.add cur
      cur = ""
      i += s.len
    else:
      let n = runeLenAt(text, i)
      cur.add text[i ..< i + n]
      i += n
  result.add cur

# ------------------------------------------------------------------ whole-document search

const ChunkBytes = 1 shl 16   ## search this much text (whole lines) per call

template forChunks(r: Rope, body: untyped) =
  ## Run `body` on runs of whole lines: `chunk` ends with a line break,
  ## except the `final` one (the last line, maybe empty); `chunkRow` is its
  ## first row; `chunkAscii` is true when it has no byte >= 0x80.
  var buf = ""
  var bufAscii = true
  var nextRow = 0
  for lf in r.leaves:
    let leafAscii = lf.summary.chars == lf.summary.bytes
    buf.add lf.text
    bufAscii = bufAscii and leafAscii
    if buf.len >= ChunkBytes:
      let nl = buf.rfind('\n')
      if nl >= 0:
        var rest = buf[nl + 1 .. ^1]
        buf.setLen(nl + 1)
        block:
          let chunk {.inject.} = move buf
          let chunkAscii {.inject.} = bufAscii
          let chunkRow {.inject.} = nextRow
          let final {.inject.} = false
          nextRow += countNewlines(chunk)
          body
        buf = move rest
        bufAscii = leafAscii
  block:
    let chunk {.inject.} = move buf
    let chunkAscii {.inject.} = bufAscii
    let chunkRow {.inject.} = nextRow
    let final {.inject.} = true
    body

type PosWalker = object
  ## Byte offsets in a chunk (ascending) -> (row, col), one forward pass.
  row, lineStart, at, col: int
  ascii: bool

proc initWalker(row: int, ascii: bool): PosWalker =
  PosWalker(row: row, ascii: ascii)

proc toPos(w: var PosWalker, s: string, b: int): Pos =
  while w.at < b:             # (find's `last` = -1 would mean "to the end")
    let j = s.find('\n', w.at, b - 1)
    if j < 0: break
    inc w.row
    w.lineStart = j + 1
    w.at = j + 1
    w.col = 0
  if w.ascii:
    w.at = b
    return (w.row, b - w.lineStart)
  var i = w.at
  while i < b:
    if (ord(s[i]) and 0xC0) != 0x80: inc w.col
    inc i
  w.at = b
  (w.row, w.col)

proc runesIn(s: string, a, b: int, ascii: bool): int =
  if ascii: return b - a
  for i in a ..< b:
    if (ord(s[i]) and 0xC0) != 0x80: inc result

proc findInDocument(p: Pattern, r: Rope, firstOnly: bool,
                    matches: var seq[Pos], ends: var seq[int]) =
  ## Every match in the document, in order, searching many lines per call.
  ## Needs `p.literal` or `p.windowSafe`.
  var lastRow = -1
  template found(w: var PosWalker, chunk: string, a, b: int, ascii: bool) =
    let pos = w.toPos(chunk, a)
    if not (firstOnly and pos.row == lastRow):
      matches.add pos
      ends.add pos.col + runesIn(chunk, a, b, ascii)
      lastRow = pos.row
  forChunks(r):
    var w = initWalker(chunkRow, chunkAscii)
    if p.literal.len > 0:
      let n = p.literal.len
      var i = chunk.find(p.literal)
      while i >= 0:
        found(w, chunk, i, i + n, chunkAscii)
        i = chunk.find(p.literal, i + n)        # matches never overlap
    elif p.folded.len > 0 and chunkAscii:
      let low = chunk.toLowerAscii
      let n = p.folded.len
      var i = low.find(p.folded)
      while i >= 0:
        found(w, chunk, i, i + n, true)
        i = low.find(p.folded, i + n)
    else:
      for bd in findAllBounds(chunk, p.regexFor(chunkAscii)):
        if bd.a >= chunk.len and not final: break   # the next chunk's first line
        found(w, chunk, bd.a, bd.b + 1, chunkAscii)

# ------------------------------------------------------------------ the search state

type
  SearchState* = ref object
    query*: string
    pattern*: Option[Pattern]
    smart*: bool            ## smartcase applies (not for * and #, as in Vim)
    matches*: seq[Pos]      ## (row, col) of every match, in order
    ends*: seq[int]         ## end column of each match
    matchIndex*: int
    active*: bool           ## highlight matches
    confirming*: bool
    replacement*: string
    tmpl*: string
    replacedCount*: int
    confirmRev*: int        ## -1: none
    direction*: int         ## n searches forward (1: / *) or backward (-1: ? #)
    lastRow*: int           ## last line a substitute changed (for the cursor)
    linesChanged*: int
    ignorecase*, smartcase*: bool   ## the settings
    parsed: Template
    keyDoc: Document        ## (document, revision, pattern) the matches are for
    keyRev, keySerial: int
    serial: int

proc reset*(s: SearchState) =
  let (ic, sc, serial) = (s.ignorecase, s.smartcase, s.serial)
  s[] = SearchState()[]
  s.ignorecase = ic
  s.smartcase = sc
  s.serial = serial + 1
  s.smart = true
  s.matchIndex = -1
  s.confirmRev = -1
  s.direction = 1
  s.keyRev = -1

proc newSearchState*(ignorecase = false, smartcase = false): SearchState =
  result = SearchState(ignorecase: ignorecase, smartcase: smartcase)
  result.reset()

proc compile*(s: SearchState, query: string, smart = true): Pattern =
  compilePattern(query, s.ignorecase, if smart: s.smartcase else: false)

proc setQuery*(s: SearchState, query: string, smart = true) =
  ## Compile and remember `query` (raises PatternError, keeping the old one).
  let p = s.compile(query, smart)
  s.query = query
  s.pattern = some(p)
  s.smart = smart
  inc s.serial
  s.keyDoc = nil

proc setKey(s: SearchState, d: Document, whole: bool) =
  if whole:
    s.keyDoc = d
    s.keyRev = d.rev
    s.keySerial = s.serial
  else:
    s.keyDoc = nil

proc isFresh*(s: SearchState, d: Document): bool =
  s.pattern.isSome and s.keyDoc == d and s.keyRev == d.rev and s.keySerial == s.serial

proc scan(s: SearchState, d: Document, rows: Option[seq[int]], firstOnly: bool) =
  let p = s.pattern.get
  var matches: seq[Pos]
  var ends: seq[int]
  if rows.isNone and (p.literal.len > 0 or p.windowSafe):
    p.findInDocument(d.rope, firstOnly, matches, ends)
  else:
    template addLine(row: int, line: string) =
      for (a, e) in p.spans(line):
        matches.add (row, a)
        ends.add e
        if firstOnly: break
    if rows.isNone:
      var row = 0
      for line in d.rope.lines:
        addLine(row, line)
        inc row
    else:
      for row in rows.get: addLine(row, d[row])
  s.matches = move matches
  s.ends = move ends

proc findAll*(s: SearchState, d: Document, query = none(string), rows = none(seq[int]),
              firstOnly = false, smart = true) =
  ## Find every match (of `query`, or of the current pattern) in `rows`
  ## (default: the whole document). An empty query turns searching off.
  if query.isSome:
    if query.get.len == 0:
      s.query = ""
      s.pattern = none(Pattern)
      inc s.serial
      s.matches = @[]
      s.ends = @[]
      s.matchIndex = -1
      s.active = false
      return
    s.setQuery(query.get, smart)
  s.matchIndex = -1
  if s.pattern.isNone:
    s.matches = @[]
    s.ends = @[]
    return
  s.scan(d, rows, firstOnly)
  s.active = true
  s.setKey(d, rows.isNone)

proc findAll*(s: SearchState, d: Document, query: string, smart = true) {.inline.} =
  s.findAll(d, some(query), smart = smart)

proc ensure*(s: SearchState, d: Document) =
  ## Search again if the document changed since the matches were found.
  if s.pattern.isSome and not s.isFresh(d):
    s.findAll(d)

proc lineSpans*(s: SearchState, line: string): seq[(int, int)] =
  ## (start, end) of each match in one line, for drawing.
  if s.pattern.isSome: result = s.pattern.get.lineSpans(line)

proc findNext*(s: SearchState, d: Document, pos: Pos, forward = true,
               pattern = none(Pattern)): Option[Pos] =
  ## The first match after (or before) `pos`, wrapping, found lazily line by
  ## line (incremental search on any file size).
  let p = if pattern.isSome: pattern.get
          elif s.pattern.isSome: s.pattern.get
          else: return none(Pos)
  let n = d.len
  let (row, col) = pos
  for i in 0 .. n:
    let r = floorMod(if forward: row + i else: row - i, n)
    let line = d[r]
    if not p.contains(line): continue
    var best = -1
    for (a, _) in p.spans(line):
      let ok = i == n or i > 0 or (if forward: a > col else: a < col)
      if ok:
        best = a
        if forward: break
    if best >= 0: return some((r, best))
  none(Pos)

proc nextFrom*(s: SearchState, pos: Pos): Option[Pos] =
  ## First match after `pos` (wrapping); makes it the current match.
  if s.matches.len == 0: return none(Pos)
  for i, m in s.matches:
    if m > pos:
      s.matchIndex = i
      return some(m)
  s.matchIndex = 0
  some(s.matches[0])

proc prevFrom*(s: SearchState, pos: Pos): Option[Pos] =
  ## Last match before `pos` (wrapping); makes it the current match.
  if s.matches.len == 0: return none(Pos)
  for i in countdown(s.matches.high, 0):
    if s.matches[i] < pos:
      s.matchIndex = i
      return some(s.matches[i])
  s.matchIndex = s.matches.high
  some(s.matches[^1])

proc current*(s: SearchState): Option[Pos] =
  if s.matchIndex >= 0 and s.matchIndex < s.matches.len: some(s.matches[s.matchIndex])
  else: none(Pos)

proc matchInfo*(s: SearchState, d: Document = nil): string =
  if d != nil and s.keyDoc != nil and not s.isFresh(d):
    return ""                  # text changed since: n searches again
  if s.matches.len == 0: return "[no matches]"
  if s.matchIndex < 0: return "[" & $s.matches.len & "]"
  "[" & $(s.matchIndex + 1) & "/" & $s.matches.len & "]"

# ------------------------------------------------------------------ replacing

type SubResult = object
  rows: seq[int]
  old, new: seq[string]
  count: int

proc subInDocument(p: Pattern, r: Rope, plain: bool, repl: string, t: Template,
                   tmplError: string, every: bool): SubResult =
  ## Substitute over the whole document, many lines per search call: each
  ## changed line is built once from the text between its matches. `plain`:
  ## a literal pattern replaced by `repl` as it is, no regex; otherwise the
  ## template `t` is expanded. `tmplError` (a bad template)
  ## is raised at the first match, as Python does. Needs `p.literal` or
  ## `p.windowSafe`.
  forChunks(r):
    var row = chunkRow
    var at = 0                  # bytes before `at` are counted into `row`
    var lineStart = 0
    var curRow = -1             # the line being rebuilt: bytes curStart ..< curEnd
    var curStart, curEnd = 0
    var copied = 0
    var nw = ""
    template finishLine() =
      if curRow >= 0:
        nw.addChars chunk.toOpenArray(copied, curEnd - 1)
        result.rows.add curRow
        result.old.add chunk[curStart ..< curEnd]
        result.new.add move nw
        curRow = -1
    template onMatch(a, b: int, expansion: untyped) =
      while at < a:
        let j = chunk.find('\n', at, a - 1)
        if j < 0: break
        inc row
        lineStart = j + 1
        at = j + 1
      at = a
      if row != curRow:
        finishLine()
        curRow = row
        curStart = lineStart
        curEnd = chunk.find('\n', a)
        if curEnd < 0: curEnd = chunk.len
        nw = newStringOfCap(curEnd - curStart + 32)
        copied = lineStart
        nw.addChars chunk.toOpenArray(copied, a - 1)
        nw.add expansion
        copied = b
        inc result.count
      elif every:
        nw.addChars chunk.toOpenArray(copied, a - 1)
        nw.add expansion
        copied = b
        inc result.count
    if plain:
      let n = p.literal.len
      var i = chunk.find(p.literal)
      while i >= 0:
        onMatch(i, i + n, repl)
        i = chunk.find(p.literal, i + n)
    else:
      for m in findAll(chunk, p.regexFor(chunkAscii)):
        let bd = m.boundaries
        if bd.a >= chunk.len and not final: break   # the next chunk's first line
        if tmplError.len > 0: patternError(tmplError)
        onMatch(bd.a, bd.b + 1, expand(t, chunk, m))
    finishLine()

proc applySubstitute(s: SearchState, d: Document, rows: sink seq[int],
                     old, newLines: sink seq[string]) =
  ## Lines that stay single lines become one `LineBlock`; a replacement
  ## with a line break is applied as ordinary edits, bottom-up.
  var breaks = 0
  var multi = false
  for k, text in newLines:
    if text != old[k]: inc s.linesChanged
    let nl = text.count('\n')
    breaks += nl
    if nl > 0: multi = true
  s.lastRow = rows[^1] + breaks
  if multi:
    d.begin()
    try:
      for k in countdown(rows.high, 0):
        let r = rows[k]
        d.replace((r, 0), (r, d.lineLen(r)), newLines[k])
    finally:
      discard d.commit()
  else:
    d.replaceLinesFrom(rows, old, newLines)

proc substitute*(s: SearchState, d: Document, query, replacement: string,
                 rows = none(seq[int]), every = true, countOnly = false,
                 smart = true): int =
  ## Replace the matches of `query` in `rows` (default: all) in one pass:
  ## every match in a line, or only the first (`every=false`). Returns the
  ## number of replacements (only counted with `countOnly`).
  ##
  ## Lines that stay single lines go to the document as one compact undo
  ## record (`LineBlock`); a replacement with a line break is applied as
  ## ordinary edits, bottom-up. Raises PatternError for a bad pattern or
  ## replacement (a bad replacement only when something matches, as in
  ## Python).
  s.reset()
  if query.len == 0: return 0
  let p = s.compile(query, smart)
  let tmpl = makeTemplate(replacement)
  # Python's plain-text path: same result, and `lines_changed` counts every
  # line holding the text unless the text replaces itself
  let plain = p.literal.len > 0 and '\\' notin replacement and every and not countOnly
  var t: Template
  var tmplError = ""
  try:
    t = p.parseTemplate(tmpl)
  except PatternError as e:
    tmplError = e.msg
  if rows.isNone and (p.literal.len > 0 or p.windowSafe):
    var res = p.subInDocument(d.rope, plain, replacement, t, tmplError, every)
    if res.rows.len == 0: return 0
    if countOnly: return res.count
    if plain:
      s.linesChanged = if p.literal != replacement: res.rows.len else: 0
      s.lastRow = res.rows[^1]
      d.replaceLinesFrom(move res.rows, move res.old, move res.new)
    else:
      s.applySubstitute(d, move res.rows, move res.old, move res.new)
    return res.count
  var rs: seq[int]
  var old: seq[string]
  if rows.isNone:
    var row = 0
    for line in d.rope.lines:
      if p.contains(line):
        rs.add row
        old.add line
      inc row
  else:
    for r in rows.get:
      let line = d[r]
      if p.contains(line):
        rs.add r
        old.add line
  if rs.len == 0: return 0
  if tmplError.len > 0: patternError(tmplError)
  var newLines = newSeqOfCap[string](rs.len)
  var count = 0
  for line in old:
    let (text, n) = p.subLine(t, line, every)
    newLines.add text
    count += n
  if countOnly: return count
  if plain:
    s.linesChanged = if p.literal != replacement: rs.len else: 0
    s.lastRow = rs[^1]
    d.replaceLinesFrom(rs, old, newLines)
  else:
    s.applySubstitute(d, rs, old, newLines)
  count

proc replaceAll*(s: SearchState, d: Document, replacement: string): int =
  ## Replace every match of the current pattern. Returns the match count.
  if s.matches.len == 0 or s.pattern.isNone: return 0
  s.substitute(d, s.query, replacement, smart = s.smart)

proc startConfirm*(s: SearchState, d: Document, query, replacement: string,
                   rows = none(seq[int]), every = true, smart = true): int =
  ## Begin a confirmed replace (`/find/repl/gc`, `:s///c`). Returns the
  ## number of matches to ask about. Raises PatternError.
  let tmpl = makeTemplate(replacement)
  s.findAll(d, some(query), rows, firstOnly = not every, smart = smart)
  s.parsed = s.pattern.get.parseTemplate(tmpl)      # catches bad escapes early
  s.replacement = replacement
  s.tmpl = tmpl
  if s.matches.len > 0:
    s.confirming = true
    s.matchIndex = 0
    s.confirmRev = -1
    s.replacedCount = 0
  s.matches.len

# Confirm mode walks forward through the match list found at the start.
# Replacing a match shifts the later matches; nothing is searched again, so a
# replacement containing the pattern can never be matched.

proc replaceAt(s: SearchState, d: Document, i: int): Option[(int, int, string)] =
  let (row, col) = s.matches[i]
  let line = d[row]
  var m: RegexMatch2
  if not s.pattern.get.matchAt(line, col, m): return
  let new = expand(s.parsed, line, m)
  var at = (0, 0)
  let stop = toCols(line, line.isAscii, m.boundaries.b + 1, at)
  d.replace((row, col), (row, stop), new)
  some((row, stop, new))

proc shiftAfter(s: SearchState, i, row, oldEnd: int, new: string, col: int) =
  ## Move the matches after index `i` past a replacement on `row`.
  let breaks = new.count('\n')
  let newLen = new.runeLen
  let tail = if breaks > 0: new[new.rfind('\n') + 1 .. ^1].runeLen else: 0
  let delta = newLen - (oldEnd - col)
  for j in i ..< s.matches.len:
    let (r, c) = s.matches[j]
    let e = s.ends[j]
    if r == row:
      if breaks > 0:
        s.matches[j] = (row + breaks, c - oldEnd + tail)
        s.ends[j] = e - oldEnd + tail
      else:
        s.matches[j] = (r, c + delta)
        s.ends[j] = e + delta
    elif breaks > 0:
      s.matches[j] = (r + breaks, c)

proc replaceCurrent*(s: SearchState, d: Document): bool =
  ## Replace the current match. Returns true while matches remain.
  let i = s.matchIndex
  let col = s.matches[i].col
  let done = s.replaceAt(d, i)
  s.matches.delete(i)
  s.ends.delete(i)
  if done.isSome:
    let (row, stop, new) = done.get
    inc s.replacedCount
    s.lastRow = row + new.count('\n')
    s.shiftAfter(i, row, stop, new, col)
  s.matchIndex < s.matches.len

proc skipCurrent*(s: SearchState): bool =
  ## Move past the current match. Returns true while matches remain.
  inc s.matchIndex
  s.matchIndex < s.matches.len

proc replaceRemaining*(s: SearchState, d: Document): int =
  ## Replace the current match and every one after it (not skipped ones).
  if s.matchIndex < s.matches.len:
    s.lastRow = s.matches[^1].row
  for i in countdown(s.matches.high, s.matchIndex):
    if s.replaceAt(d, i).isSome: inc result
  s.replacedCount += result
  s.matches.setLen(s.matchIndex)
  s.ends.setLen(s.matchIndex)

## Character predicates with Python's exact meaning, for the ported editing
## code (motions, text objects, first non-blank). The Python spec calls
## `str.isspace()`, `str.isalnum()` and the regex `\w`; these return the same
## for every code point (tests/test_voidcore_motions.py checks all of them
## when Python's Unicode version equals unicodedb's).
##
## Also `RuneLine`: a line decoded to code points, which is how the ported
## code indexes columns.

import std/unicode
import unicodedb/[properties, types, casing]

func isPySpace*(r: Rune): bool =
  ## Python's `str.isspace()`: bidi class WS, B or S, or category Zs.
  case int(r)
  of 0x09..0x0D, 0x1C..0x20, 0x85, 0xA0, 0x1680, 0x2000..0x200A,
     0x2028, 0x2029, 0x202F, 0x205F, 0x3000: true
  else: false

proc isPyAlnum*(r: Rune): bool =
  ## Python's `str.isalnum()` for one character: a letter (L*) or a number
  ## (Nd, Nl, No).
  let o = int(r)
  if o < 0x80:
    return (o >= ord('0') and o <= ord('9')) or (o >= ord('a') and o <= ord('z')) or
           (o >= ord('A') and o <= ord('Z'))
  r.unicodeCategory in ctgL + ctgNd + ctgNl + ctgNo

proc isPyWord*(r: Rune): bool {.inline.} =
  ## Regex `\w` / identifier character: alnum or `_`.
  int(r) == ord('_') or r.isPyAlnum

func isBlank*(r: Rune): bool {.inline.} =
  ## Vim's `vim_iswhite`: space or tab only.
  int(r) == 0x20 or int(r) == 0x09

type RuneLine* = seq[Rune]

func firstNonBlank*(line: openArray[Rune]): int =
  ## Length of `line.lstrip()` removed (Python whitespace).
  while result < line.len and line[result].isPySpace: inc result

proc firstNonBlank*(line: string): int =
  for r in line.runes:
    if not r.isPySpace: return
    inc result

# -- for the editor layer ------------------------------------------------------

proc isPyPrintable*(r: Rune): bool =
  ## Python's `str.isprintable()` for one character: not a control, format,
  ## surrogate, private-use, unassigned or separator character (the space
  ## U+0020 is printable).
  if int(r) == 0x20: return true
  if int(r) < 0x80: return int(r) > 0x20 and int(r) < 0x7F
  r.unicodeCategory notin ctgCc + ctgCf + ctgCs + ctgCo + ctgCn + ctgZl + ctgZp + ctgZs

proc isPyUpper*(r: Rune): bool {.inline.} =
  ## Python's `Py_UNICODE_ISUPPER` (the Uppercase property).
  utmUppercase in r.unicodeTypes

proc isPyLower*(r: Rune): bool {.inline.} =
  ## Python's `Py_UNICODE_ISLOWER` (the Lowercase property).
  utmLowercase in r.unicodeTypes

proc pySwapCase*(r: Rune): string =
  ## Python's `ch.swapcase()` for one character (full case mappings, so the
  ## result can be longer: "ß" gives "SS").
  if r.isPyUpper:
    for x in lowerCase(r): result.add x
  elif r.isPyLower:
    for x in upperCase(r): result.add x
  else:
    result.add r

proc swapCharCase*(r: Rune): string =
  ## Switch the case of one character for `~`; a character whose swapped
  ## form is longer ("ß") stays as it is.
  result = pySwapCase(r)
  if result.runeLen != 1: result = $r

func isPyDigitAscii*(s: string): bool {.inline.} =
  ## A count key: one ASCII digit (Vim takes no other digits).
  s.len == 1 and s[0] in {'0'..'9'}

proc pyStrip*(s: string): string =
  ## Python's `str.strip()`: drop leading and trailing Unicode whitespace.
  let rs = s.toRunes
  var a = 0
  var b = rs.len
  while a < b and rs[a].isPySpace: inc a
  while b > a and rs[b - 1].isPySpace: dec b
  $rs[a ..< b]

proc pyLstrip*(s: string): string =
  let rs = s.toRunes
  var a = 0
  while a < rs.len and rs[a].isPySpace: inc a
  $rs[a .. ^1]

proc isPyBlankLine*(s: string): bool =
  ## Python's `not s.strip()`: empty or only whitespace.
  for r in s.runes:
    if not r.isPySpace: return false
  true

proc runeSlice*(s: string, a: int, b = int.high): string =
  ## Python's `s[a:b]` for 0 <= a, with columns in code points.
  var i = 0
  var col = 0
  while i < s.len and col < a:
    i += runeLenAt(s, i)
    inc col
  var j = i
  while j < s.len and col < b:
    j += runeLenAt(s, j)
    inc col
  s[i ..< j]

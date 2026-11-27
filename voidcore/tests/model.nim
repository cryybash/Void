## Plain-string reference model shared by the property tests.

import std/[random, strutils, unicode]

const Alphabet* = ["a", "b", "c", "\n", "é", "€", "𝄞", "xyz", "\n\n", " "]

proc randText*(rng: var Rand, maxPieces: int): string =
  for _ in 0 ..< rng.rand(maxPieces):
    result.add rng.sample(Alphabet)

proc runeOffsets*(s: string): seq[int] =
  ## byte offset of each code point, plus len at the end
  var i = 0
  while i < s.len:
    result.add i
    i += runeLenAt(s, i)
  result.add s.len

proc charLenStr*(s: string): int = s.runeLen

proc modelSlice*(s: string, c0, c1: int): string =
  let offs = runeOffsets(s)
  s[offs[c0] ..< offs[c1]]

proc modelReplace*(s: string, c0, c1: int, t: string): string =
  let offs = runeOffsets(s)
  s[0 ..< offs[c0]] & t & s[offs[c1] .. ^1]

proc modelPos*(s: string, c: int): (int, int) =
  let head = modelSlice(s, 0, c)
  let row = head.count('\n')
  let lastNl = head.rfind('\n')
  let col = if lastNl < 0: head.runeLen else: head[lastNl+1 .. ^1].runeLen
  (row, col)

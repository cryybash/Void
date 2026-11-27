## How a file was stored on disk, so saving writes it back the same way.
## Mirrors `void.core.fileio.FileFormat`; detection, load and save are in
## `fileio.nim`.

import std/strutils

type
  FileFormat* = object
    encoding*: string       ## "utf-8", "utf-8-sig" (BOM) or "latin-1"
    newline*: string        ## "\n" or "\r\n"
    finalNewline*: bool     ## the file ends with a newline
    mixedNewlines*: bool    ## CRLF and LF both present; '\r' kept in line text

func initFileFormat*(finalNewline = true): FileFormat =
  FileFormat(encoding: "utf-8", newline: "\n", finalNewline: finalNewline)

func describe*(f: FileFormat): string =
  var parts: seq[string]
  if f.encoding != "utf-8": parts.add f.encoding
  if f.newline == "\r\n": parts.add "CRLF"
  if f.mixedNewlines: parts.add "mixed line endings"
  if not f.finalNewline: parts.add "no final newline"
  parts.join(", ")

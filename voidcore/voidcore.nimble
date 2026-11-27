# Package

version       = "0.1.0"
author        = "cryybash"
description   = "Void editor: the core (rope, document, undo tree, motions, search, editor modes; no UI) and the terminal front end (src/voidui, binary void)"
license       = "MIT"
srcDir        = "src"

# Dependencies (pinned; see HANDOFF.md §2.2)

requires "nim >= 2.2.14 & < 2.3.0"
requires "regex == 0.26.1"
requires "unicodedb == 0.13.2"
requires "unittest2 == 0.2.5"
requires "parsetoml == 0.7.2"   # front end config (P6)

# Tasks

import std/[algorithm, os, strutils]

const testFlags = "--hints:off --warnings:off"

proc caseFiles(): string =
  ## The conformance suite at the repo root, in a fixed order.
  var files: seq[string]
  for f in listFiles("../tests/conformance"):
    if f.endsWith(".toml"): files.add f
  files.sort()
  files.join(" ")

proc runTests(extra: string) =
  for f in listFiles("tests"):
    let name = f.extractFilename
    if name.startsWith("t_") and name.endsWith(".nim"):
      exec "nim c -r " & testFlags & " " & extra & " --outdir:tests/bin " & f
  # the conformance suite through the Nim editor
  exec "nim c " & testFlags & " " & extra & " --outdir:tests/bin tests/conformance.nim"
  exec "tests/bin/conformance " & caseFiles()

task test, "Run the tests (default sizes, then tiny nodes for deep trees)":
  # -d:release keeps bounds checks and assertions on
  runTests("-d:release")
  runTests("-d:release -d:LeafMax=16 -d:MaxKids=4 -d:LoadBlock=5 --nimcache:nimcache/small")

task app, "Build the front end: bin/void (release)":
  exec "nim c -d:release " & testFlags & " -o:bin/void src/voidapp.nim"

task conformance, "Run tests/conformance/*.toml (repo root) through the Nim editor":
  exec "nim c -d:release " & testFlags & " --outdir:tests/bin tests/conformance.nim"
  exec "tests/bin/conformance " & caseFiles()

task testDebug, "Run the tests in a debug build":
  runTests("")

task sanitize, "Run the tests under ASan + UBSan (debug build)":
  putEnv("LSAN_OPTIONS", "suppressions=" & thisDir() & "/tests/lsan.supp:print_suppressions=0")
  runTests("-d:useMalloc --debugger:native --passC:-fsanitize=address,undefined " &
           "--passC:-fno-omit-frame-pointer --passL:-fsanitize=address,undefined " &
           "--nimcache:nimcache/asan")

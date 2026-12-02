## `void`, the Nim build of the editor (P6; the Python app stays the main
## editor until gate G4).
##
##   void [FILE...]      edit files
##   void --version
##   void --help

import std/[os, strutils, terminal]
import voidui/[app, config]

proc usage() =
  echo """usage: void [FILE...]

A Vim-style terminal editor (Nim build, """ & Version & """).

Ctrl-A    Arwen's panel: start her / move the focus between the editor and her
Her changes lock the screen until decided: A accept all, Y accept, r reject,
          R reject all, S skip, Q quit (rejects the rest); or click the buttons
Ctrl-/    your shell in a pane;  Ctrl-F  file finder (/ = fuzzy search)
Ctrl-T    next colour theme (:theme NAME picks one, :theme lists them)
F9        push-to-talk with Arwen (in the editor and in her panel)
:arwen TEXT   say something to her;  :arwen hide|restart|voice|wake
Config: ~/.config/void/config.toml (:config)"""

proc main() =
  var files: seq[string]
  for a in commandLineParams():
    case a
    of "--version", "-V":
      echo "void " & Version & " (nim)"
      return
    of "--help", "-h":
      usage()
      return
    else:
      if a.startsWith("-") and a != "-" and not fileExists(a):
        stderr.writeLine "void: unknown option " & a & " (see --help)"
        quit 2
      files.add a
  if not (isatty(stdin) and isatty(stdout)):
    stderr.writeLine "void: needs a terminal"
    quit 1
  var errors: seq[string]
  let settings = loadSettings(configPath(), errors)
  let a = newApp(settings, errors)
  a.openArgs(files, splash = true)
  a.start()
  try:
    a.run()
  except CatchableError as e:
    a.finish()
    stderr.writeLine "void: " & e.msg & "\n" & e.getStackTrace()
    quit 1
  except Defect as e:
    a.finish()
    stderr.writeLine "void: internal error: " & e.msg & "\n" & e.getStackTrace()
    quit 70
  a.finish()

when isMainModule:
  main()

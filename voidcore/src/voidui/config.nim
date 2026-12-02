## Settings: defaults overlaid with `~/.config/void/config.toml`.
##
## The same keys, defaults and checks as `void/config/settings.py` (one
## config file serves both builds), plus the `[agent]` table for Arwen.
## Bad TOML, unknown keys and wrong types are reported in `errors` (shown at
## start-up and kept in :messages); the default is used for any value that
## can't be.

import std/[os, strutils, tables]
import parsetoml

type
  AgentConfig* = object
    enabled*: bool
    command*: string          ## her REPL, run in a pseudo-terminal in the panel
    args*: seq[string]
    allowRemote*: bool        ## send buffer text to a model that isn't local
    allowKeys*, allowEx*: bool
    maxSyncBytes*: int
    review*: bool             ## her edits arrive as hunks to accept or reject
    saveAccepted*: bool       ## write the file once every hunk is decided
    panel*: string            ## "right" or "bottom"
    panelSize*: int           ## columns (right) or rows (bottom)

  Settings* = object
    indentWidth*, tabWidth*, maxUndo*, terminalHeight*, fileFinderWidth*: int
    subprocessTimeout*, scrollMargin*, maxRecentFiles*, maxRecentDisplay*: int
    showIndentGuides*, showHud*, splashAnimation*, showLineNumbers*: bool
    autoIndent*, autoPair*, trailingNewline*, autoread*: bool
    fileCheckInterval*: int
    ignorecase*, smartcase*, incsearch*: bool
    sensitivePaths*: seq[string]
    clipboard*: string
    osc52*: bool
    swapJournal*: bool
    swapMaxMb*, swapMaxAgeDays*: int
    persistentUndo*: bool
    persistentUndoMaxSteps*, persistentUndoMaxAgeDays*: int
    keys*: OrderedTable[string, OrderedTable[string, string]]  ## mode -> keys -> action
    theme*: string
    colors*: OrderedTable[string, string]   ## [colors]: role -> "#fg on #bg bold"
    agent*: AgentConfig

const
  KeyModes* = ["normal", "visual", "insert"]
  DefaultSensitive* = [".env", ".env.*", "*.key", "*.pem", "id_rsa*", "id_ed25519*",
                       "*secret*"]

proc defaultAgentConfig*(): AgentConfig =
  AgentConfig(enabled: true, command: "arwen", allowRemote: false, allowKeys: true,
              allowEx: true, maxSyncBytes: 8 * 1024 * 1024, review: true,
              saveAccepted: true, panel: "right", panelSize: 70)

proc defaultSettings*(): Settings =
  Settings(indentWidth: 4, tabWidth: 4, maxUndo: 1000, terminalHeight: 10,
           fileFinderWidth: 30, subprocessTimeout: 30, scrollMargin: 5,
           maxRecentFiles: 20, maxRecentDisplay: 8, showIndentGuides: true, showHud: true,
           splashAnimation: true, showLineNumbers: true, autoIndent: true, autoPair: true,
           trailingNewline: true, autoread: true, fileCheckInterval: 2,
           incsearch: true, sensitivePaths: @DefaultSensitive, clipboard: "off",
           swapJournal: true, swapMaxMb: 32, swapMaxAgeDays: 7,
           persistentUndoMaxSteps: 1000, persistentUndoMaxAgeDays: 30,
           theme: "", agent: defaultAgentConfig())   # "": the system theme, else void

proc configDir*(): string =
  let x = getEnv("XDG_CONFIG_HOME")
  (if x.len > 0: x else: getHomeDir() / ".config") / "void"

proc configPath*(): string = configDir() / "config.toml"

# -- checking values ------------------------------------------------------------

proc show(v: TomlValueRef): string =
  case v.kind
  of TomlValueKind.String: "'" & v.stringVal & "'"
  of TomlValueKind.Int: $v.intVal
  of TomlValueKind.Float: $v.floatVal
  of TomlValueKind.Bool: (if v.boolVal: "True" else: "False")
  of TomlValueKind.Array: "a list"
  of TomlValueKind.Table: "a table"
  else: "a " & ($v.kind).toLowerAscii

type Loader = object
  errors: seq[string]
  prefix: string

proc err(L: var Loader, msg: string) = L.errors.add "config.toml: " & L.prefix & msg

proc getBool(L: var Loader, key: string, v: TomlValueRef, dst: var bool) =
  if v.kind == TomlValueKind.Bool: dst = v.boolVal
  else: L.err("'" & key & "' should be bool, got " & v.show & " (using " &
              (if dst: "True" else: "False") & ")")

proc getInt(L: var Loader, key: string, v: TomlValueRef, dst: var int, minimum = low(int)) =
  if v.kind != TomlValueKind.Int:
    L.err("'" & key & "' should be int, got " & v.show & " (using " & $dst & ")")
  elif v.intVal < minimum:
    L.err("'" & key & "' must be at least " & $minimum & " (using " & $dst & ")")
  else:
    dst = int(v.intVal)

proc getStr(L: var Loader, key: string, v: TomlValueRef, dst: var string,
            choices: openArray[string] = []) =
  if v.kind != TomlValueKind.String:
    L.err("'" & key & "' should be str, got " & v.show & " (using '" & dst & "')")
  elif choices.len > 0 and v.stringVal notin choices:
    L.err("'" & key & "' must be one of " & choices.join(", ") & " (using '" & dst & "')")
  else:
    dst = v.stringVal

proc getStrList(L: var Loader, key: string, v: TomlValueRef, dst: var seq[string]) =
  if v.kind == TomlValueKind.Array:
    var out1: seq[string]
    for item in v.arrayVal:
      if item.kind != TomlValueKind.String:
        L.err("'" & key & "' should be list, got " & v.show & " (using the default)")
        return
      out1.add item.stringVal
    dst = out1
  else:
    L.err("'" & key & "' should be list, got " & v.show & " (using the default)")

proc loadKeys(L: var Loader, v: TomlValueRef, s: var Settings) =
  if v.kind != TomlValueKind.Table:
    L.err("'keys' should be a table like [keys.normal]")
    return
  for mode, table in v.tableVal.pairs:
    if mode notin KeyModes:
      L.err("[keys." & mode & "]: unknown mode (use " & KeyModes.join(", ") & ")")
      continue
    if table.kind != TomlValueKind.Table:
      L.err("[keys." & mode & "] should be a table")
      continue
    var good: OrderedTable[string, string]
    for lhs, rhs in table.tableVal.pairs:
      if rhs.kind != TomlValueKind.String:
        L.err("[keys." & mode & "] \"" & lhs & "\" should be a string like " &
              "\"command:write\", got " & rhs.show)
        continue
      good[lhs] = rhs.stringVal
    s.keys[mode] = good

proc loadAgent(L: var Loader, v: TomlValueRef, a: var AgentConfig) =
  if v.kind != TomlValueKind.Table:
    L.err("'agent' should be a table: [agent]")
    return
  L.prefix = "[agent] "
  for key, val in v.tableVal.pairs:
    case key
    of "enabled": L.getBool(key, val, a.enabled)
    of "command": L.getStr(key, val, a.command)
    of "args": L.getStrList(key, val, a.args)
    of "allow_remote": L.getBool(key, val, a.allowRemote)
    of "keys": L.getBool(key, val, a.allowKeys)
    of "ex": L.getBool(key, val, a.allowEx)
    of "max_sync_bytes": L.getInt(key, val, a.maxSyncBytes, 0)
    of "review": L.getBool(key, val, a.review)
    of "save_accepted": L.getBool(key, val, a.saveAccepted)
    of "panel": L.getStr(key, val, a.panel, ["right", "bottom"])
    of "panel_size": L.getInt(key, val, a.panelSize, 10)
    else: L.err("unknown setting '" & key & "' (ignored)")
  L.prefix = ""

proc applyToml*(s: var Settings, t: TomlValueRef, errors: var seq[string]) =
  var L = Loader()
  for key, v in t.tableVal.pairs:
    case key
    of "indent_width": L.getInt(key, v, s.indentWidth, 1)
    of "tab_width": L.getInt(key, v, s.tabWidth, 1)
    of "max_undo": L.getInt(key, v, s.maxUndo, 1)
    of "terminal_height": L.getInt(key, v, s.terminalHeight, 3)
    of "file_finder_width": L.getInt(key, v, s.fileFinderWidth, 10)
    of "subprocess_timeout": L.getInt(key, v, s.subprocessTimeout, 0)
    of "scroll_margin": L.getInt(key, v, s.scrollMargin, 0)
    of "max_recent_files": L.getInt(key, v, s.maxRecentFiles, 0)
    of "max_recent_display": L.getInt(key, v, s.maxRecentDisplay, 0)
    of "file_check_interval": L.getInt(key, v, s.fileCheckInterval, 0)
    of "swap_max_mb": L.getInt(key, v, s.swapMaxMb, 1)
    of "swap_max_age_days": L.getInt(key, v, s.swapMaxAgeDays, 1)
    of "persistent_undo_max_steps": L.getInt(key, v, s.persistentUndoMaxSteps, 1)
    of "persistent_undo_max_age_days": L.getInt(key, v, s.persistentUndoMaxAgeDays, 1)
    of "show_indent_guides": L.getBool(key, v, s.showIndentGuides)
    of "show_hud": L.getBool(key, v, s.showHud)
    of "splash_animation": L.getBool(key, v, s.splashAnimation)
    of "show_line_numbers": L.getBool(key, v, s.showLineNumbers)
    of "auto_indent": L.getBool(key, v, s.autoIndent)
    of "auto_pair": L.getBool(key, v, s.autoPair)
    of "trailing_newline": L.getBool(key, v, s.trailingNewline)
    of "autoread": L.getBool(key, v, s.autoread)
    of "ignorecase": L.getBool(key, v, s.ignorecase)
    of "smartcase": L.getBool(key, v, s.smartcase)
    of "incsearch": L.getBool(key, v, s.incsearch)
    of "osc52": L.getBool(key, v, s.osc52)
    of "swap_journal": L.getBool(key, v, s.swapJournal)
    of "persistent_undo": L.getBool(key, v, s.persistentUndo)
    of "clipboard": L.getStr(key, v, s.clipboard, ["off", "yank", "all"])
    of "sensitive_paths": L.getStrList(key, v, s.sensitivePaths)
    of "theme": L.getStr(key, v, s.theme)
    of "colors":
      if v.kind != TomlValueKind.Table:
        L.err("'colors' should be a table: [colors]")
      else:
        for role, c in v.tableVal.pairs:
          if c.kind != TomlValueKind.String:
            L.err("[colors] '" & role & "' should be a string like \"#rrggbb\"")
          else:
            s.colors[role] = c.stringVal
    of "keys": L.loadKeys(v, s)
    of "agent": L.loadAgent(v, s.agent)
    else: L.err("unknown setting '" & key & "' (ignored)")
  errors.add L.errors

proc loadSettings*(path = configPath(), errors: var seq[string]): Settings =
  result = defaultSettings()
  if not fileExists(path): return
  var t: TomlValueRef
  try:
    t = parsetoml.parseFile(path)
  except IOError, OSError:
    errors.add "config.toml: can't read it: " & getCurrentExceptionMsg()
    return
  except CatchableError:
    errors.add "config.toml: " & getCurrentExceptionMsg().splitLines()[0] &
               " (using default settings)"
    return
  if t.kind != TomlValueKind.Table: return
  result.applyToml(t, errors)

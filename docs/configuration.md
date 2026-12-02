# Configuration

Void reads one file: `~/.config/void/config.toml` (or
`$XDG_CONFIG_HOME/void/config.toml`). Both builds read the same file. Run
`:config` inside Void to open it; it is created if it doesn't exist.

Everything is optional: a missing file, or a missing key, means the default.
Mistakes never stop Void from starting. Bad TOML, an unknown key, a wrong
type or a value out of range is reported at start-up (and kept in
`:messages`), and the default is used for that one value.

```toml
# ~/.config/void/config.toml: a small example
indent_width = 2
ignorecase = true
smartcase = true
clipboard = "yank"
theme = "void-light"

[keys.insert]
"jk" = "command:insert_exit"

[colors]
comment = "#7f848e italic"

[agent]
panel = "bottom"
panel_size = 15
```

Changes take effect the next time Void starts.

---

## Editing

| Key | Type | Default | Meaning |
|-----|------|---------|---------|
| `indent_width` | int ≥ 1 | `4` | Spaces per indent level (`>`, `<`, auto-indent, `<BS>` in leading space) |
| `tab_width` | int ≥ 1 | `4` | Display width of a tab character |
| `auto_indent` | bool | `true` | New lines keep the indent (one level more after a line ending in `:`) |
| `auto_pair` | bool | `true` | Typing `(` `[` `{` `"` `'` also inserts the closing character |
| `trailing_newline` | bool | `true` | Files are saved ending with a newline |
| `max_undo` | int ≥ 1 | `1000` | Undo steps kept per buffer (oldest dropped first) |

## Display

| Key | Type | Default | Meaning |
|-----|------|---------|---------|
| `show_line_numbers` | bool | `true` | Line numbers in the gutter |
| `show_indent_guides` | bool | `true` | Vertical guides through indentation, the current block highlighted |
| `show_hud` | bool | `true` | Floating HUD at the top right: mode, file type, clock, time on this tab |
| `splash_animation` | bool | `true` | Letter-rain animation on the splash (Python build; the Nim splash draws at once) |
| `scroll_margin` | int ≥ 0 | `5` | Lines kept visible above and below the cursor |
| `theme` | string | system, else `"void"` | Nim build: `"void"`, `"void-light"`, `"moonsilk"`, `"graphite"`, `"parchment"`, `"dark"`, `"neon"`, `"stardrift"`, `"nullroute"`, `"phosphor"`, `"fernlight"`, `"spiderman"`, `"widow"`. Unset: the system theme (the name `$XDG_STATE_HOME/theme/current` links to, as gwen-swarm reads it) if Void has it, else `"void"`. `Ctrl-T` / `:theme` change it for the session. The gwen-swarm themes paint their own background. |

## Search

| Key | Type | Default | Meaning |
|-----|------|---------|---------|
| `ignorecase` | bool | `false` | Searches ignore case |
| `smartcase` | bool | `false` | With `ignorecase`: a pattern with an upper-case letter matches case exactly |
| `incsearch` | bool | `true` | Highlight and jump to matches while the pattern is typed |

Pattern syntax is described in [keys.md](keys.md#search-patterns).

## Files

| Key | Type | Default | Meaning |
|-----|------|---------|---------|
| `autoread` | bool | `true` | Reload a buffer with no unsaved changes when its file changes on disk (one undo step). A buffer you changed always asks first. |
| `file_check_interval` | int ≥ 0 | `2` | Seconds between checks for files changed on disk (`0` = only on focus, tab switch and `:w`). Only `stat()` is used. |
| `max_recent_files` | int ≥ 0 | `20` | Recent files remembered (`0` = keep none) |
| `max_recent_display` | int ≥ 0 | `8` | Recent files shown on the splash |

## Panes

| Key | Type | Default | Meaning |
|-----|------|---------|---------|
| `terminal_height` | int ≥ 3 | `10` | Rows of the shell pane (`<C-t>`) |
| `file_finder_width` | int ≥ 10 | `30` | Columns of the file finder (`<C-f>`) |
| `subprocess_timeout` | int ≥ 0 | `30` | Python build: seconds before a terminal command is stopped |

## Clipboard

| Key | Type | Default | Meaning |
|-----|------|---------|---------|
| `clipboard` | `"off"` / `"yank"` / `"all"` | `"off"` | `off`: only `"+` and `"*` touch the system clipboard. `yank`: plain yanks are copied there too. `all`: every yank and delete goes there, and `p` reads from it. |
| `osc52` | bool | `false` | Copy through the terminal (OSC 52) when no clipboard tool is installed, e.g. over SSH. Void never reads the clipboard this way. |

The system clipboard needs one of `wl-copy`/`wl-paste` (Wayland), `xclip`
or `xsel` (X11), or `pbcopy`/`pbpaste` (macOS). Text goes to the tool on
standard input, never on its command line. Nothing from a file matching
`sensitive_paths` is copied automatically.

## Privacy and recovery

| Key | Type | Default | Meaning |
|-----|------|---------|---------|
| `sensitive_paths` | list of strings | see below | Files whose text Void never copies anywhere on its own |
| `swap_journal` | bool | `true` | Crash-recovery journal of unsaved edits |
| `swap_max_mb` | int ≥ 1 | `32` | Size at which a journal is compacted into one snapshot |
| `swap_max_age_days` | int ≥ 1 | `7` | Leftover journals older than this are deleted |
| `persistent_undo` | bool | `false` | Keep undo history across sessions (opt-in: it holds deleted text) |
| `persistent_undo_max_steps` | int ≥ 1 | `1000` | Undo steps kept on disk per file |
| `persistent_undo_max_age_days` | int ≥ 1 | `30` | Histories not used for this long are deleted |

`sensitive_paths` defaults to
`[".env", ".env.*", "*.key", "*.pem", "id_rsa*", "id_ed25519*", "*secret*"]`.
A pattern matches the file name, or the whole path if it contains `/`. A
sensitive file is never journaled, never kept in undo history, never
copied to the clipboard automatically, never added to recent files, and
never shown to Arwen. Setting the list replaces the defaults, so include
them if you want to keep them.

What each of these stores, and where, is in [privacy.md](privacy.md).

---

## `[keys.normal]`, `[keys.visual]`, `[keys.insert]`

Your own keybinds, as `"keys" = "kind:name"`. The full format and every
bindable name are in [keys.md](keys.md#your-own-keybinds).

```toml
[keys.normal]
"<C-s>" = "command:write"
"<Space>w" = "ex:w"
"Q" = "nop"
```

---

## `[colors]` (Nim build)

Override any colour of the theme. A value is a foreground, optionally
`on` a background, optionally followed by attributes; or only attributes.
Colours are `#rrggbb` or `default` (the terminal's own colour). Attributes:
`bold`, `dim`, `italic`, `underline`, `undercurl`, `reverse`, `strike`.

```toml
[colors]
keyword = "#c678dd bold"
comment = "#5c6370 italic"
search = "#000000 on #e5c07b"
visual = "on #3e4451"
status = "bold"
```

| Name | What it colours |
|------|-----------------|
| `normal` | Text |
| `keyword` `string` `comment` `number` `builtin` `decorator` `definition` `function` `bool` | Syntax highlighting |
| `line_number` `line_number_current` | Gutter |
| `status` `status_mode` | Status bar, and its mode label |
| `tab_active` `tab_inactive` | Tab bar |
| `search` `search_current` | Search matches, and the current one |
| `visual` | Visual selection |
| `indent_guide` `indent_active` | Indent guides, and the current block's |
| `match_pair` | The bracket matching the one under the cursor |
| `error` | Error messages |
| `panel_title` `panel_border` | Pane titles and borders |
| `hunk_add` `hunk_delete` `hunk_current` | Arwen's proposed changes, and the one under review |
| `agent_edit` | Lines Arwen changed |

An unknown name or a malformed value is reported, and that entry is
ignored. In terminals without true colour, colours are mapped to the
nearest of 256 (or 16).

---

## `[agent]` (Nim build)

How Void runs Arwen, the local coding agent. See [arwen.md](arwen.md).

| Key | Type | Default | Meaning |
|-----|------|---------|---------|
| `enabled` | bool | `true` | `false`: `<C-a>` and `:arwen` do nothing |
| `command` | string | `"arwen"` | Her program, run in a pseudo-terminal in the panel (found on `PATH`) |
| `args` | list of strings | `[]` | Arguments for `command` |
| `allow_remote` | bool | `false` | Let buffer text reach her if her model is **not** local. Off: she sees no buffer text unless she reports a local model. |
| `keys` | bool | `true` | Let her send keys to the editor |
| `ex` | bool | `true` | Let her run ex commands (never quitting Void) |
| `max_sync_bytes` | int ≥ 0 | `8388608` | Buffers bigger than this (bytes) are not mirrored to her |
| `review` | bool | `true` | Her edits arrive as changes you accept or reject |
| `save_accepted` | bool | `true` | Write the file once every change is decided (only if you had no unsaved changes of your own) |
| `panel` | `"right"` / `"bottom"` | `"right"` | Where her panel goes |
| `panel_size` | int ≥ 10 | `70` | Panel width (right) or height (bottom) |

There is deliberately **no model setting** here. Arwen owns her model: pull
whatever you like with Ollama and pick it with `:arwen model <name>` (or her
`/model`), or set `ARWEN_MODEL` before starting Void. With no model she
simply doesn't answer; the editor is unaffected. Void never downloads,
selects or starts a model. See [arwen.md](arwen.md#models-bring-your-own).

---

## Environment

| Variable | Effect |
|----------|--------|
| `XDG_CONFIG_HOME` | Where `void/config.toml` is looked for (default `~/.config`) |
| `XDG_STATE_HOME` | Where Void keeps its private state (default `~/.local/state`) |
| `SHELL` | The shell run in the `<C-t>` pane |
| `COLORTERM` | `truecolor` / `24bit` turns on 24-bit colour |
| `TERM` | Used to pick 256 or 16 colours when true colour isn't announced |
| `WAYLAND_DISPLAY`, `DISPLAY` | Which clipboard tool is used |

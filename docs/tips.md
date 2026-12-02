# Tips, workflows and troubleshooting

Things worth knowing that don't fit in a key table. The keys themselves are
in [keys.md](keys.md).

## Editing faster

**Think in operator + motion.** `d`, `c`, `y`, `>`, `<` combine with every
motion and text object, so learning one new motion gives you five new
commands.

| You want to | Type |
|-------------|------|
| Change the word under the cursor | `ciw` |
| Change everything inside the quotes / parentheses | `ci"` / `ci(` (works from anywhere inside) |
| Delete up to the next comma | `dt,` |
| Delete to the next `)` | `dt)` |
| Delete up to a search match | `d/pattern<CR>` |
| Copy a paragraph | `yap` |
| Indent a block | `>ip` (or `>i{` inside braces) |
| Re-indent three times | `>ip..` |
| Swap two characters | `xp` |
| Swap two lines | `ddp` |
| Duplicate a line | `yyp` |
| Join the next three lines | `4J` |
| Switch the case of three letters | `3~` |
| Delete a line without touching the registers | `"_dd` |
| Paste the last *yank* even after deleting since | `"0p` |
| Paste an older delete | `"2p`, `"3p`... |

**Let `.` do the work.** Make the change once, move, press `.`:

- `ciwfoo<Esc>` then `n.` `n.` replaces the next matches one by one,
  letting you skip any with `n`.
- `A;<Esc>` then `j.` `j.` adds semicolons line by line.

**Counts multiply.** `3dw`, `d3w` and `3.` all work; `5G` goes to line 5,
`50%` to the middle of the file.

**Search is regex.** `/\<foo\>` finds the whole word `foo`; `/foo\c` ignores
case for this search; `/^\s*$` finds blank lines; `/(TODO|FIXME)` finds
either.

**Substitute with confirmation.** `:%s/old/new/gc` shows each match: `y`,
`n`, `a` (all the rest), `q`. `:%s/x//gn` counts matches without changing
anything. `:'<,'>s/a/b/g` works on the lines you selected (press `:` in
visual mode). Groups: `:%s/(\w+) = (\w+)/\2 = \1/` swaps the sides.

**Quick replace-all.** In the search prompt, `/old/new/g` replaces every
match in the file; `/old/new/gc` asks at each.

**Visual block.** `<C-v>`, move to make a rectangle, then `d`, `y`, `c`,
`>`. Handy for columns of aligned text.

## Undo you can trust

- Everything from entering insert mode to `<Esc>` is one undo step; a whole
  `:%s` is one step; a recovery after a crash is one step.
- Undo is a tree: undo a few steps, make a new change, and the old future
  is still kept in another branch.
- `u` puts the cursor back where the change happened.
- Turn on `persistent_undo = true` to keep undo history after closing a
  file. It is stored owner-only, capped, and thrown away if the file was
  changed by something else; it holds deleted text, which is why it is off
  by default.

## Files and tabs

- `:e FILE` and `:tabnew FILE` open a file in a new tab; `gt`/`gT` switch.
  Opening a file that is already open switches to its tab.
- `:w NAME` writes a copy; `:saveas NAME` renames the buffer too.
- `:wa` saves every tab; `:wqa` saves and quits; `:qa!` quits discarding
  everything.
- Void keeps a file's line endings (LF/CRLF), encoding (UTF-8, with or
  without BOM, latin-1 fallback) and final newline exactly as they were.
- Saves are atomic: a crash or full disk during `:w` never leaves half a file.

**Files changed by another program** (a `git checkout`, a formatter): an
unchanged buffer reloads by itself, and `u` brings the old text back. If
you changed it too, Void asks: `l` loads the file (your version is one `u`
away), `k` keeps yours. `:w` refuses to overwrite a file that changed on
disk since you opened it; `:w!` overrides.

## Crash recovery

The crash journal is on by default. If Void, your terminal or your machine
dies, open the file again:

- `:recover` restores the unsaved edits (one undo step).
- `:discard` deletes them.

If you crash again before deciding, the earlier leftover is kept beside
the new one, and Void tells you where. A file open in another running Void
isn't journaled twice; you are warned instead.

## The panes

- **Shell (`<C-t>`)** is a real terminal: run `git log`, `htop`, `less`, a
  test watcher. Hide it with `<C-t>` and the program keeps running. All
  control keys go to the shell, including `<C-a>` (start of line in bash and
  zsh).
- **File finder (`<C-f>`)**: `/` then a few letters of any path finds files
  anywhere under the folder, best match first (letters may be spread out:
  `docnim` finds `voidcore/src/voidcore/document.nim`). `.` shows dotfiles.
- **Arwen (`<C-a>`)**: see [arwen.md](arwen.md). Ask her about the code you
  have open; she sees your unsaved text and your cursor. Her changes wait
  for `A`/`Y`/`r`/`R`.

## Clipboard

- `"+y` copies to the system clipboard, `"+p` pastes from it; `"*` is the
  X11/Wayland primary selection.
- `clipboard = "yank"` sends every plain yank to the clipboard too;
  `clipboard = "all"` makes the clipboard the default register.
- Over SSH with no clipboard tool, `osc52 = true` lets `"+y` copy through
  your terminal (if it supports OSC 52).
- To copy from the screen with the terminal's own selection, hold `Shift`
  while dragging.

## Make it yours

```toml
[keys.normal]
"<Space>w" = "ex:w"                       # leader-style ex commands
"<Space>q" = "ex:q"
"H" = "motion:line_first_non_blank"
"L" = "motion:line_end"
"<C-s>" = "command:write"

[keys.insert]
"jk" = "command:insert_exit"
"<C-s>" = "command:write"

[keys.visual]
"<Space>s" = "ex:s/\\s+$//e"             # strip trailing space in the selection
```

Colours: `Ctrl-T` to try the themes, `theme = "moonsilk"` (or any of them) to keep one, then adjust single roles in `[colors]`
([configuration.md](configuration.md#colors-nim-build)).

## Performance notes

- The Nim build keeps text in a rope: opening, editing and searching a
  100 MB file are all faster than Vim on the same machine (see
  [`bench/`](../bench) and `spike/REPORT.md`).
- An idle Void uses no CPU: it sleeps until a key, a pane's output or a
  timer arrives, and the HUD wakes it only when its text changes.
- Syntax highlighting resumes from cached state, so jumping to the end of a
  huge file doesn't re-scan everything.

## Troubleshooting

| Problem | Fix |
|---------|-----|
| Colours look wrong or washed out | Your terminal may not announce true colour: set `COLORTERM=truecolor`, or use a 256-colour `TERM` |
| `<Esc>` feels slow inside tmux | `set -sg escape-time 10` in `~/.tmux.conf` |
| Void doesn't notice outside changes when switching windows | Enable focus events (tmux: `set -g focus-events on`); the timer still checks every `file_check_interval` seconds |
| `"+y` says no clipboard tool | Install `wl-clipboard` (Wayland) or `xclip`/`xsel` (X11), or set `osc52 = true` |
| Mouse clicks do nothing | Your terminal must support SGR mouse reporting; inside tmux, `set -g mouse on` |
| A setting seems ignored | Check `:messages` for a config error; the default is used for a bad value |
| "unsaved changes from a crash were found" | `:recover` or `:discard`; nothing is applied until you choose |
| "is open in another Void" | Another running Void has that file; edit it there, or close it there first |
| Arwen won't start | See [arwen.md](arwen.md#troubleshooting) |

## FAQ

**Is Void a Vim clone?** No. It uses Vim's language of motions and
operators because it is the fastest way to edit text, and checks that
language against real Vim. What it builds on top (panes, an agent with
review, mouse, a modern UI) is its own.

**Does it support Vimscript or Lua plugins?** No. A Python scripting and
plugin layer is planned.

**Does it phone home?** No. Not for updates, not for crash reports, not
for anything. See [privacy.md](privacy.md).

**Which platforms?** Linux is tested in CI. macOS should work for the Python
build; the Nim build is Linux-first for now.

**Why two builds?** The Python build proved the design; the Nim build is
the fast, long-term editor, and the Python one is kept as its reference
until the Nim build becomes the default at 1.0.

# Getting started

## Two builds

Void exists in two builds that share the same behaviour, the same config
file and the same crash-recovery files:

| | Nim build (`void`) | Python build (`void-py`) |
|---|---|---|
| Status | The new editor (0.4.0-dev); will become the default at 1.0 | The original (0.3.0b1), kept working |
| Needs | Nim 2.2.x to build; a single static binary to run | Python 3.11+ (standard library only) |
| Extras | Arwen's agent panel, a real shell pane, fuzzy file finder, mouse, themes | |
| Speed | Opens a 100 MB file in under 0.1 s | About 3× slower on huge files |

The Vim editing core is identical: both run the same 558 conformance cases,
and the Nim build is tested key-for-key against the Python one.

## Install the Nim build

Requirements: Linux, a C compiler, and **Nim 2.2.x** (2.2.14 is tested;
2.4 is not supported yet). The easiest way to get it is
[choosenim](https://github.com/nim-lang/choosenim):

```bash
choosenim 2.2.14
```

Then:

```bash
git clone https://github.com/cryybash/Void.git
cd Void/voidcore
nimble install -y --depsOnly     # pinned: regex, unicodedb, parsetoml, unittest2
nimble app                       # builds voidcore/bin/void
ln -s "$PWD/bin/void" ~/.local/bin/void
```

Other ways:

- `nimble dist` builds a static, stripped binary and
  `dist/void-VERSION-linux-ARCH.tar.gz`, which you can copy to any Linux
  machine.
- Arch Linux: `packaging/arch/PKGBUILD` packages that tarball
  (`void-editor-bin`); see the comment at its top.

## Install the Python build

Requirements: Python 3.11 or newer. No other dependencies.

```bash
git clone https://github.com/cryybash/Void.git
cd Void
uv tool install .      # recommended; or: pipx install .   or: pip install .
```

This installs a `void` command running the Python build. To keep both
builds side by side, skip the install and use a small wrapper as `void-py`
instead:

```bash
printf '#!/bin/sh\nexec uv run --project %s python -m void "$@"\n' "$PWD" > ~/.local/bin/void-py
chmod +x ~/.local/bin/void-py
```

Without uv: `python3 -m void FILE` from the repository root.

## Terminal

Any modern terminal works. For the best result use one with true colour,
bracketed paste, focus events and SGR mouse reporting: kitty, foot,
alacritty, WezTerm, Ghostty, GNOME Terminal, Konsole, iTerm2 and recent
xterm all qualify. Inside tmux, add `set -g focus-events on` and
`set -ga terminal-overrides ",*:Tc"`.

## First five minutes

```bash
void notes.md          # open (or create) a file
void a.py b.py         # several files, one tab each
void                   # the splash: recent files, 1-9 to open one
```

1. You start in **normal mode**. Move with `h j k l` (or the arrows),
   `w`/`b` by words, `gg`/`G` to the top/bottom.
2. Press `i` to type, `<Esc>` to stop typing.
3. `u` undoes, `<C-r>` redoes.
4. `:w` saves, `:q` quits, `:wq` does both. `:q!` quits without saving.
5. `/word` searches, `n` finds the next match.
6. `dd` deletes a line, `p` puts it back below; `yy` copies a line.
7. `ciw` changes the word under the cursor; `.` repeats that on the next one.

Then try the panes:

- `<C-f>`: the file finder. `/` and a few letters find any file in the
  project; `<CR>` opens it.
- `<C-t>`: your shell under the text. `<C-t>` again hides it.
- `<C-a>`: Arwen, if you have her installed ([arwen.md](arwen.md)). Void
  ships no model and has no model setting: bring your own Ollama model and
  pick it with `:arwen model <name>`. Without one everything else still
  works; she simply doesn't answer.

`:messages` shows anything Void told you that you missed.

## Configure

`:config` opens `~/.config/void/config.toml`. A starting point:

```toml
indent_width = 4
ignorecase = true
smartcase = true
clipboard = "yank"        # plain yanks also go to the system clipboard

[keys.insert]
"jk" = "command:insert_exit"

[keys.normal]
"<C-s>" = "command:write"
```

Every setting is in [configuration.md](configuration.md).

## If Void crashes

Your unsaved edits are journaled. Open the file again and Void says
unsaved changes were found: `:recover` brings them back (one `u` undoes the
recovery), `:discard` throws them away.

## Next

- [keys.md](keys.md): every key and command
- [tips.md](tips.md): workflows, tricks and troubleshooting
- [privacy.md](privacy.md): what Void stores and why you can trust it

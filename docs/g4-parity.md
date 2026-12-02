# G4 parity checklist: Nim build vs Python build

Gate G4 makes the Nim build (`voidcore/bin/void`) the main editor and starts
1.0. It needs the owner's explicit yes. This list is what the yes is about.
Status as of session 16 (2026-11-27).

## Same behaviour, tested against the Python build

| Area | Nim | How it is checked |
|---|---|---|
| Vim editing (motions, operators, text objects, registers, visual, `.`, undo tree, search, `:s`) | done | 558/558 conformance cases; 2000 random key sessions vs Python (`test_voidcore_editor.py`) |
| Document, undo, file formats (CRLF, BOM, latin-1, final newline) | done | differential tests (`test_voidcore_doc.py`, `test_voidcore_fileio.py`) |
| Files and tabs (`:w :e :saveas :wq :x :wa :tabc`, external changes, autoread, load/keep prompt) | done | `t_ui.nim`, pty tests |
| Every ex command of the Python build | done | name check over `void/modes/editor.py` (46 names, none missing) |
| Crash journal (on by default, `:recover`, `:discard`) | done | `t_journal.nim`; journals cross-recover between the builds (`test_voidcore_journal.py`); a real SIGKILL in a pty |
| Persistent undo (opt-in) | done | `t_journal.nim`; histories cross-load between the builds |
| Clipboard `"+ "*`, `clipboard = off/yank/all`, OSC 52 opt-in | done | `t_clipboard.nim` with fake tools |
| Config file (same keys, same errors), user keybinds | done | `t_ui.nim` |
| Privacy (0700/0600 state, sensitive paths skipped, no network) | done | journal/undo/recent tests; the shell and finder keep nothing on disk |

## Different on purpose (better in Nim)

| Area | Python | Nim |
|---|---|---|
| Terminal (Python Ctrl-T, Nim Ctrl-/) | one command at a time, `!` for no timeout | a real shell in a PTY pane (full-screen programs, job control) |
| Ctrl-F finder | folder browser | the same browser plus `/` fuzzy search of the whole tree |
| Mouse | none | click places the cursor; the wheel scrolls text, panes and the finder |
| Colours | fixed | 13 themes (Ctrl-T, `:theme`, `theme =`, follows the system theme) plus a `[colors]` table |
| Agent | none | Arwen's panel (Ctrl-A); her changes lock the screen in review mode (A accept all, Y accept, r reject, R reject all, S skip, Q quit, or the bar's buttons); after a rejection she asks why |
| Splash | unknown keys ignored | unknown keys close it and go to the editor |

## Not ported (decide at G4)

- The splash's letter-rain animation (`splash_animation`): the Nim splash draws the logo at once.
- `SnapshotReader` for background threads: no background reader exists yet.

## Speed

`bench/editors.py` runs both builds, Vim, Neovim and nano end to end in a
pty; results in `bench/results/*-editors*.md`.

## Packaging

`cd voidcore && nimble dist` makes a static, stripped binary and
`dist/void-VERSION-linux-ARCH.tar.gz`; `packaging/arch/PKGBUILD` packages it
(`void-editor-bin`). Not published anywhere.

# Changelog

All work below was committed and tagged `v0.3.0-alpha.1` (owner commits only
when they ask). The working Python v0.2.0 is preserved as tag
`python-baseline-v0.2.0`, branch `python-legacy` and a wheel in `dist/baseline/`.

## v0.3.0-alpha.1 — first part of the Nim rewrite + overhaul

Phases 0–1 complete, Phase 2 (restructure) steps 1–5 done. Version scheme from
here: alpha while the Python app is being reworked (P2–P3), beta once P3's vim
fundamentals and crash recovery land, 1.0 when the Nim build becomes the main
editor (gate G4). Package version `0.3.0a1`, git tag `v0.3.0-alpha.1`.

### Phase 2: restructure (steps 1–5 of 6 done)

### Architecture (replaces the old `core/buffer.py`, `core/editing.py`, `core/tab.py`, `modes/keybinds.py`, `modes/vim_motions.py`, `modes/visual.py`)
- **`void/core/document.py` — Document.** Owns text (list of lines), path, file
  format and the undo tree. Every change goes through `Document.apply()` (helpers
  `replace / insert / delete / set_line / insert_lines / delete_lines`).
  - Edits are `Edit(start, end, text)` with `(row, col)` positions in code points;
    a changeset is a list applied in order.
  - Applying an edit records its inverse, so **undo never copies the file**
    (the old snapshot undo copied every line on every edit).
  - **Undo tree**: undo then a new change starts a branch; redo follows the most
    recently used branch. Revisions carry `origin` ("user" now; "agent:<id>" later),
    cursor before/after and a timestamp.
  - **Transactions**: `begin()/commit()` group edits into one undo step (nested
    calls join). Empty transactions leave no trace, so a no-op command never
    destroys redo history. Replacing text with identical text is not an edit.
  - `begin(join=True)` = Vim's `:undojoin` (used by `/gc` confirm-replace).
  - Consecutive typed characters are coalesced into one Edit.
  - **Anchors** (`doc.anchor(pos)`) and **listeners** (`doc.add_listener`) are
    moved/notified through every edit (views' cursors, the highlighter).
  - `modified` = current revision ≠ saved revision, or an open step has edits.
  - History is pruned to `max_undo` steps by re-rooting the tree.
- **`void/core/view.py` — View.** One window onto a Document: `Cursor` (with the
  remembered column for j/k), `Viewport` (was `app.Window`; scroll + size,
  `scroll_to`), `Selection` (visual anchor/mode). Each tab has its own View, so
  the single shared cursor copied in and out of tabs is gone.
- **`void/edit/motions.py`** — motions as pure functions `(doc, cursor, ctx) -> Target`
  with kind exclusive / inclusive / linewise. One table serves normal mode,
  operator-pending mode and visual mode.
- **`void/edit/operators.py`** — `Region` (char / line / block), operators
  delete, yank, change, indent, dedent, and put (p/P) honouring char/line/block
  registers. `Registers` (only the unnamed register so far).
- **`void/modes/keymap.py`** — a trie per mode from key sequences (Vim notation,
  `parse_keys`) to bindings `"motion:NAME" | "operator:NAME" | "command:NAME"`.
  Operator-pending mode accepts every motion bound in normal mode.
- **`void/modes/editor.py`** — the `Editor` owns tabs, mode, registers, search,
  pending count/operator and the `.` record. `Editor.handle_key(k)` is the only
  entry point for keys. `:` and `/` are editor modes (`cmdline` text) instead of
  nested key loops that drew to the screen; `:messages` is a `pager` state.
  The module globals `search_state`, `visual_state`, `clipboard`, `pending_op`
  no longer exist.
- **`void/modes/search.py`** — SearchState without UI; replacements go through
  the Document so they are undoable changesets.
- **`void/ui/syntax.py`** — stateful lexer `tokenize(line, lang, state) -> (tokens, end_state)`;
  Python triple-quoted strings and `/* */` comments (C, C++, Rust, JS) now span
  lines. `Highlighter` caches per-line start states, invalidates from the edited
  line down, and resyncs from 1000 lines above on far jumps.
- **`void/ui/screen.py`** — `CursesScreen` (wraps stdscr) and `FakeScreen`
  (character grid + key queue) so frames can be tested headless. Drawing code
  gets colours via `screen.color(pair)` instead of `curses.color_pair`.
- **`void/ui/eventloop.py`** — the main loop sleeps in `selectors` on stdin,
  the terminal panel's pipes, timers and a self-pipe (`wake()`, thread-safe).
  It redraws only when something happened. The HUD timer fires only when its
  clock/elapsed text changes; the spinner ticks only while a command runs.
  SIGWINCH is handled in Python (wakes the loop, `resizeterm`), so a resize
  redraws immediately even while idle.
- **`void/core/textwidth.py`** moved from `ui/` (core must not import ui).
- **`void/core/recent.py`** — recent files moved out of the splash screen.
- **`void/app.py`** is now only curses setup, layout, drawing and the main loop.
- **`void/headless.py`** — `make_editor`, `feed`, `run_keys` drive the real Editor
  without a terminal (tests, conformance, bench).

### New behaviour (free with the new grammar)
- Counts everywhere: `3j`, `2dd`, `d2d`, `2d3w` (counts multiply), `3x`, `5G`, `5gg`, `2u`.
- Operator + any motion: `dj`, `dk`, `yw`, `y$`, `d2G`, `dn`, `de`, `>G`...
- `c` operator (`cw` uses Vim's rule: keeps the space after the word; `cc`, `c$`).
- `>>` / `<<` and `>`/`<` with motions. `e` motion.
- `.` repeats the last change including the text typed in its insert session;
  `3.` replaces the count.
- `gg` now works in visual mode (it was ignored before).

### Behaviour changes made on purpose (conformance cases updated)
- After a linewise delete (`dd`, `dG`, `dgg`, `Vd`) the cursor goes to the first
  non-blank of the line it lands on (was: kept column / column 0 / (0,0)).
- After any operator, a cursor left past the last character is moved onto it
  (`d$`, `dw` at end of line, visual deletes), as in Vim.
- `o`/`O` and the text typed after them are one undo step (was two).
- `b` at the start of a line goes to the previous line's last word (was: last char).
- Visual `>`/`<` put the cursor on the first non-blank of the top line.
- `>` does not indent empty lines (Vim behaviour).
- `max_undo` default raised from 100 to 1000 (steps are now tiny).

### Fixed while restructuring
- `/gc` confirm-replace no longer keeps an undo step open between keypresses;
  leaving confirm mode early (Esc) cannot make later edits join it.

### Tests
- 309 pytest tests (was ~170), 162 conformance cases (was 65), all green.
- New: `test_document.py` (unit + hypothesis: undo-all restores, anchors match an
  offset model), `test_properties.py` (random key sessions: undo-all restores the
  original and redo returns; cursor always inside the document — also stress-run
  at 5000 examples × 80 keys), `test_editor.py` (routing, ex commands, tabs),
  `test_screen.py` (frames on FakeScreen, event loop), multi-line lexer tests,
  pty test that a resize redraws without a keypress.
- Conformance files: `editing.toml`, `motions.toml`, `search.toml`, `visual.toml`,
  `undo.toml`, `grammar.toml`.
- `coverage` added to the `dev` extra. Core coverage: document 96%, view 95%,
  motions 96%, operators 99%, editor ~90%, search 92%, syntax 87%.

### Performance (bench/results/2026-11-26-phase2.md)
- 200 edits on a 1M-line file: 2.00 s → 9.6 ms; with undo/redo: 3.65 s → 10.9 ms.
- Keystroke + frame build on 1M lines: 428 µs → 68 µs. Peak RSS on 100 MB: 519 → 320 MB.
- Replace-all is now Vim-style: `Document.replace_lines` (one edit per changed line,
  inverse = old line, one pass) with bulk listener notification (`add_listener(fn, bulk=…)`,
  `LineChanges`); `Edit` became a `NamedTuple`. 1M lines: replace ~2.1 s, undo ~0.65 s.
- **Regression still open:** that is still ~6× slower than P1's 343 ms (see HANDOFF.md §2).

## Phase 1 — stabilise (done)
Every item has a regression test or conformance case.
- Input via `get_wch()` (UTF-8 intact); key-name normalisation; special keys never
  inserted as text; Home/End/PgUp/PgDn work; `ESCDELAY=25`; bracketed paste
  (pasted text skips auto-pair/indent); cursor shape reset on exit.
- Splash: tuple-unpack crash fixed, safe redraw on resize, `:` opens command line,
  animation sleeps between frames.
- Opening files: directories, permission and decode errors reported; binary files
  (NUL bytes) refused; non-UTF-8 opened as latin-1 and saved as latin-1 (D7).
- Atomic save (temp file in same dir, fsync, `os.replace`, keeps mode/owner,
  errors in the status bar, buffer stays modified on failure, missing dir message).
- Line endings LF/CRLF/mixed, final newline, UTF-8 BOM and encoding preserved byte for byte.
- `:q`/`:wq` check all tabs; `:q!`/`:qa!`; `:tabc` refuses unsaved (`:tabc!`);
  `:wa`, `:wqa`, `:x`; tab paths absolute and compared by realpath.
- Terminal panel: own cwd (no `os.chdir`), `cd`/`cd ~`/`cd -`; stdout+stderr drained
  with selectors; timeout enforced from the main loop; process groups killed on quit;
  `!!cmd` runs without a timeout, Ctrl-C kills.
- Search: non-overlapping matches, one-pass replace, `/gc` can't loop.
- Colours fall back for 16/8/no-colour terminals.
- Layout: panels shrink the editable area; the view scrolls to the cursor (never
  the reverse); one `display_width()` for tabs, wide and combining chars (stdlib
  `unicodedata`, no `wcwidth` dependency).
- Clipboard keeps char/line/block type; auto-pair skips existing closers, no
  quote pairing after word chars, backspace in an empty pair deletes both.
- Config errors collected and shown once and in `:messages`; recent files moved
  to `$XDG_STATE_HOME/void/recent.json` (migrated).
- Main loop blocks on input; tokenizer keyword sets are frozensets.

## Phase 0 — safety net (done)
Backup tag/branch/wheel; package moved into `void/` (`void.app:main_entry`,
`python -m void`); pytest + hypothesis dev env with uv; data-driven conformance
suite with `python -m void --headless-test`; `bench/run.py` with baseline numbers;
GitHub Actions CI (Linux, Python 3.11 and 3.14).

# Changelog

Every section below is committed and tagged (latest: `v0.3.0-beta.1`), except
"Unreleased", which is in the working tree only. The working Python v0.2.0 is preserved as tag
`python-baseline-v0.2.0`, branch `python-legacy` and a wheel in `dist/baseline/`.

## Unreleased — Phase 4: Nim spike + agent-eval harness (committed locally, not pushed or tagged)

No change to the editor itself (`void/`); all new code is throwaway spike
code or a dev tool.

- **Nim spike** (`spike/`, report `spike/REPORT.md`, Nim 2.2.14):
  - Persistent B-tree rope and changesets, with property tests at four node sizes.
  - A leaf-size / allocator sweep. 999-byte leaves pack 4 per allocator page:
    load 100 MB 77 ms (Vim 92), RSS 120 MB (Vim 139), 200 edits + undo + redo
    0.3 ms (Vim 1.2), `:%s` 139 ms (Vim 399), regex find-all 230 ms (Vim 415).
  - A threading check under ThreadSanitizer: plain ORC with ref-copying readers
    races; cursor-only readers and `atomicArc` are clean.
  - Its own terminal layer: input parser, cell grid, diff renderer (15 µs per
    one-cell frame), VT-model tests and a pty test.
  - parsetoml reads Void's config exactly as `tomllib` does.
  - Recommendation for gate G3: GO. **Owner said yes (2026-11-26)**: P5 builds
    the Nim core on this design.
  - Design decisions carried into P5: 999-byte leaves (4 per allocator page;
    1024 B leaves waste ~30% memory, 2048 B ~2×), 16 children per node; undo
    stores changesets + inverses (~420 B/step), not root snapshots (~2 KB/step);
    single-threaded core, other threads read snapshots through cursor-only code
    or get copies.
  - The comparison with moe's rope/piece tree was skipped: it couldn't change the
    decision, and running downloaded GPL code wasn't worth it (adapter kept).
- **Agent-eval harness** (`tools/agent_eval/`, Python, not shipped):
  - 32 edit tasks on Void's own code, frozen at `v0.3.0-beta.1`.
  - Four edit formats (`str_replace` tool calls, SEARCH/REPLACE blocks, whole
    function, whole file), thinking on/off, and context sizes 8k–32k.
  - Measures valid-edit rate, AST-level correctness, optional behaviour tests,
    latency and tokens/s.
  - Talks to a local llama.cpp server only (loopback, no proxies).
  - Tested against a fake server (`tests/test_agent_eval.py`, 82 tests).
  - Not run against a real model yet: llama.cpp is reserved for the owner's own
    tests until they say go.
- **Environment**: Nim upgraded to 2.2.14 (choosenim); the agent backend for P7
  is now llama.cpp (was Ollama), default model
  `Abiray/Qwen3.6-35B-A3B-heretic-Q4_K_M-GGUF:Q4_K_M`.
- **Docs**: HANDOFF.md rewritten for the start of P5; CLAUDE.md, README updated.

## v0.3.0b1 — Phase 3: Vim fundamentals (tag `v0.3.0-beta.1`)

Package version `0.3.0b1` (beta: P3's Vim fundamentals and crash recovery
are in), tagged `v0.3.0-beta.1`.

Every Vim behaviour is a conformance case checked against real Vim 9.2 by
`tests/vim_oracle.py`: 556 cases, all 525 that Vim can run agree; 31 test
Void-only behaviour (or oracle artifacts) and carry `vim = "reason"`.
907 pytest tests.

- **Regex search** (`void/modes/search.py` rewritten): patterns are Python
  `re` syntax plus Vim's `\<` / `\>` and `\c` / `\C`; settings `ignorecase`
  and `smartcase` (Vim semantics; `*`/`#` use ignorecase but never
  smartcase, and put `\<word\>` in `"/`); `?` searches backward; `/<CR>` and
  `?<CR>` repeat the last pattern; `\/` escapes a slash; invalid patterns
  report the regex error and keep the previous search.
- **Incremental search** (`incsearch = true`): matches are highlighted and
  the cursor jumps while you type; `<Esc>` restores the cursor and its
  remembered column. Large files stay fast: the jump scans lazily from the
  cursor and highlighting runs only over the visible lines (the old drawing
  code walked every match in the file on every frame).
- **`n` after edits** searches the current text again (matches used to go
  stale after an edit); the `[i/N]` count hides itself while stale.
- **Operator + search**: `d/foo<CR>`, `c?bar<CR>`, `y/x<CR>`, repeatable with `.`.
- **`:s`** (`:[range]s/pat/rep/[flags]`): flags `g c i I n e`, any
  punctuation as delimiter, empty pattern = last search, bare `:s` repeats,
  `\1` / `\g<name>` / `\0` in the replacement, `\n` splits lines; one undo
  step; cursor on the last changed line (Vim); sets the search pattern for
  `n`. Confirm mode (`c`) shares Void's `y/n/a/q` prompt and now handles
  variable-length matches and line breaks; when the matches run out the
  cursor goes to the last changed line, like Vim. Void's `/find/repl/g`
  prompt syntax still works (now with regex).
- **Ex ranges** (`void/modes/excmd.py`): `N`, `.`, `$`, `%`, `'<,'>`,
  offsets (`.+2`, `$-1`), `A,B` and `A;B`; `:[range]d [x]`, `:[range]y [x]`,
  `:[range]>` / `<`, a bare range goes to its last line; `:` in visual mode
  opens `:'<,'>`. Errors use Vim's numbers (E16, E20, E35, E486, E488, E492).
- **Files changed outside Void** are detected (stat signature: mtime, size,
  inode, device) on terminal focus (focus reporting, `ESC [ I`, also
  ncurses' `kxIN`), on tab switch, before `:w`, and every
  `file_check_interval` (2) seconds; a touch with the same text is ignored.
  An unmodified buffer reloads (`autoread = true`) as **one undo step**
  touching only the lines that differ, with the cursor kept; a modified
  buffer asks `[l]oad / [k]eep`; a deleted file is reported once and `:w`
  writes it again. `:w` refuses to overwrite a file changed since it was
  read (`:w!` does); new `:e` / `:e!` (reload, discard), `:checktime`,
  `:wq!` / `:x!`. Checks never interrupt insert mode or a pending command.
  The timer doesn't push idle CPU up (pty test).
- **User keybinds** from `config.toml` (approved schema): `[keys.normal]`,
  `[keys.visual]`, `[keys.insert]` with `motion:` / `operator:` / `command:` /
  `textobject:` values plus `ex:CMD` (any ex command) and `nop` (unbind).
  Bad names or keys are reported at startup and skipped. Multi-key insert
  mappings (`"jk" = "command:insert_exit"`) type the first key and take it
  back when the mapping completes. New bindable commands `write`,
  `write_force`, `quit`, `quit_force`, `quit_all`, `quit_all_force`,
  `write_quit`, `write_all`, `write_quit_all`, `reload`, `check_files`; from
  insert mode `write` closes the insert's undo step first so the buffer is
  really saved. `void/config/keybinds.md` rewritten as the full reference
  (every bindable name; a test keeps it complete).
- **Bench**: sections 4–6 report the median of 5 runs, plus a regex search row.


- **Text objects** (`void/edit/textobjects.py`, a step-by-step port of Vim's
  algorithms): `iw aw iW aW`, `is as`, `ip ap`, quotes `i" a" i' a' i\` a\``,
  brackets `i( a( ib ab i) a)`, `i{ a{ iB aB i} a}`, `i[ a[ i] a]`, `i< a< i> a>`
  (multi-line, counts pick outer levels, `i{` on a block whose braces sit on
  their own lines is linewise, the next block on the line when not inside one),
  tags `it at`. Work after every operator (`ciw`, `ya"`, `>ip`, `.` repeats
  them) and in visual mode (`viw`, `va(`; `vawaw`, `vi(i(` and `vipip` grow the
  selection). New binding kind `textobject:inner_NAME` / `textobject:a_NAME`
  in the `textobject` keymap, looked up only after an operator or in visual
  mode, so plain `i` / `a` still insert. 149 new cases (`textobjects.toml`).
- **`*` `#` `g*` `g#`**: search for the word under (or after) the cursor,
  whole-word for `*`/`#` (`\<word\>`, only where the text starts/ends with a
  keyword char), with count, wrapping; after `#`, `n` searches backward and
  `N` forward (Vim). `d*` etc. work as motions. 23 cases (`search_word.toml`).
- **`.` repeats visual operators** on an area of the same size at the cursor
  (Vim's redo_VIsual: same line count, same width on one line or in a block,
  same end column on a multi-line char selection, to the line end after `$`);
  `vc` replays the typed text too. 10 cases (`visual_repeat.toml`).
- **Registers** (Vim's rules): `"a`-`"z`, `"A`-`"Z` append (char text
  joins, linewise wins), `"0` last yank, `"1`-`"9` deletes spanning lines
  (shifted), `"-` deletes within a line, `%`/`n`/`*` deletes always use `"1`,
  `"_` black hole, `""`, read-only `"/` `"%` `":` (writing one is an error),
  `"x` before or after a count, in visual mode too; `.` repeats with the
  register and `"1p...` walks `"2`, `"3`...; `:reg` / `:di` lists them; empty
  register reports "Nothing in register x". 37 cases (`registers.toml`).
- **System clipboard** (owner decision: off by default, like Vim): `"+` /
  `"*` (clipboard / primary selection) through `wl-copy`/`wl-paste`, `xclip`,
  `xsel` or `pbcopy`/`pbpaste` (`void/core/clipboard.py`): looked up at first
  use, never at startup; no shell, text on stdin, 2 s timeout; a missing or
  failing tool gives a message and never interrupts the edit (the register
  keeps its own copy). Settings `clipboard = "off" | "yank" | "all"` and
  `osc52 = false` (copy through the terminal; never reads). Automatic copying
  never happens from a `sensitive_paths` file; explicit `"+y` still works.
  `:reg` never reads the clipboard. Tests use fake tools and can't reach the
  real clipboard (`tests/test_registers.py`, 27 tests).
- **Crash-recovery journal** (`void/core/swap.py`), **on by default** like
  Vim's swap files (owner decision; `swap_journal = false` turns it off). Every applied edit (undo/redo and
  substitute blocks included) is appended to an owner-only file in
  `$XDG_STATE_HOME/void/swap/` named by a hash (no paths in the listing),
  created at the first unsaved edit, deleted on save, tab close and normal
  exit; compacted into one snapshot past `swap_max_mb` (32); leftovers older
  than `swap_max_age_days` (7) are deleted; never for `sensitive_paths`. On
  opening a file a crash left a journal for: a message, then `:recover`
  (replays it as one undo step, refused if the file changed since) or
  `:discard`. A file open in another running Void isn't journaled twice.
  19 tests + a pty test that `kill -9`s Void and recovers.
- **Persistent undo** (`void/core/undofile.py`), opt-in per D8
  (`persistent_undo = false`). When on: the whole undo tree (branches,
  `LineBlock` steps, cursors, origins) is written on every save to an
  owner-only file in `$XDG_STATE_HOME/void/undo/` and restored when the file
  is opened again; capped to `persistent_undo_max_steps` (1000) steps before
  the save; thrown away (and deleted) if the file's size, mtime or text
  changed outside Void or the history is unreadable; histories older than
  `persistent_undo_max_age_days` (30) are deleted; never for
  `sensitive_paths`. 14 tests (`tests/test_undofile.py`).
- **Fix: `u` / `<C-r>` were recorded for `.`**, so `.` after an undo undid
  again instead of repeating the last change.
- **Visual selections take the line break** after `$` and on an empty line
  (`v$d` joins lines, `vd` on an empty line deletes it), as in Vim.

- **New motions**: `f F t T` (wait for a character), `;` `,` (a repeated `t`/`T`
  skips the adjacent match), `%` (matching `()[]{}`, searches forward on the
  line, works across lines), `N%` (go to N percent of the file).
- **New commands**: `a A I gI`, `C D s S X Y`, `r{char}` (with count; `r<CR>`
  splits the line), `J` / `gJ` (Vim's space rules), `~`, counted `p`/`P`,
  `:42` / `:$`, `:w NAME` (an unnamed buffer takes the name; otherwise writes
  a copy and keeps the buffer's own file and modified state).
- **Auto-indent** on `o` / `O` / `cc` / `S`; an indent you leave without typing
  is removed on `<Esc>` or `<CR>` and carried to the next line (Vim).
- **Deliberate behaviour change: Vim-correct normal-mode cursor.** The cursor
  never sits past the last character in normal mode (`l` stops on it), `<Esc>`
  from insert steps left, `$` then `j`/`k` stays at the end of each line, `dd`/`cc`
  start from the first non-blank. 22 old cases that pinned the old cursor were
  updated to Vim's results.
- **Undo/redo cursor** now follows Vim: both go to where the change started
  (redo used to go to where it ended).
- **Vim's multi-line operator rules** (`:h exclusive-linewise`, and `d` becoming
  linewise when only blanks surround the region): `2d$` from column 0 now
  deletes whole lines like Vim.
- **Privacy**: new `void/core/state.py`; everything Void stores about the user
  is owner-only (dirs 0700, files 0600, regardless of umask). The recent-files
  list used to be world-readable under the default umask; it is tightened on
  the next write. A test asserts nothing in `void/` imports networking modules.
- New test files: `tests/conformance/find.toml` (41), `commands.toml` (68),
  `tests/test_privacy.py`, `:w NAME` tests in `test_files.py`.
- New dev tools: `tests/vim_oracle.py` (checks every conformance case against
  real Vim; cases testing Void-only behaviour carry `vim = "reason"`) and
  `tests/vim_casegen.py` (generates cases whose expected results come from Vim).

Decisions recorded during P3:
- **Privacy first** is a standing owner rule: no telemetry or unrequested
  network calls, owner-only stored state, privacy-reducing features opt-in.
- **System clipboard: off by default**, like Vim and Neovim. `y`/`p` use
  Void's own register; the clipboard is reached with `"+` / `"*`. OSC 52 (copy
  over SSH through the terminal) only when `osc52 = true`. Planned setting
  `clipboard = "off" | "yank" | "all"`; buffers whose path looks sensitive
  (`.env`, keys, secrets) never sync automatically.
- **`sensitive_paths` setting (implemented)**: `[".env", ".env.*", "*.key",
  "*.pem", "id_rsa*", "id_ed25519*", "*secret*"]` by default, checked with
  `void.core.state.is_sensitive(path)`. Void never copies text from these files
  on its own (clipboard sync, crash-recovery journal, saved undo history, AI
  agent context). The config loader now also validates list settings.
- **Crash recovery on by default** (2026-11-26): the journal is owner-only,
  deleted on save and normal exit and never written for sensitive files, so
  the owner accepted it as a default like Vim's swap files.
- **D9: regex flavour is Python's `re`** (the recommendation, which nim-regex
  follows too), plus Vim's `\<` `\>` `\c` `\C`.

## v0.3.0-alpha.1 — first part of the Nim rewrite + overhaul

Phases 0–1 complete, Phase 2 (restructure) steps 1–5 done at the tag; step 6 (replace-all speed-up) finished after it. Version scheme from
here: alpha while the Python app is being reworked (P2–P3), beta once P3's vim
fundamentals and crash recovery land, 1.0 when the Nim build becomes the main
editor (gate G4). Package version `0.3.0a1`, git tag `v0.3.0-alpha.1`.

Decisions recorded for upcoming work: user keybinds in `config.toml` as
`[keys.normal] "<C-s>" = "command:write"` (approved); undo history across
sessions will be **opt-in** (`persistent_undo = false` by default).

### Phase 2: restructure (done; step 6 landed in `v0.3.0-beta.1`)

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
- Replace-all is now Vim-style: `/find/repl/g` fuses find and replace (`str.replace` on
  each line containing the query; no match list is built), and
  `Document.replace_lines(rows, new_lines)` stores the whole change as one compact
  `LineBlock` undo record (rows + old lines + new lines, shared with its inverse)
  instead of an `Edit` and an inverse per line. Listeners get the block once
  (`add_listener(fn, bulk=…)`); `Edit` became a `NamedTuple`.
  **1M lines: replace 171 ms (Vim 244 ms, P1 343 ms, worst during P2 80 s); undo/redo 13 ms.**
  `Revision.edits`/`.inverse` may now hold `LineBlock`s as well as `Edit`s.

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

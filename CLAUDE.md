# CLAUDE.md — Void

Void is a vim-style terminal text editor (curses, Python today), being reworked
in phases into a fast Nim editor with a local AI coding agent and IDE features.
**Start every session by reading `HANDOFF.md`**: it has the exact resume point,
open issues and next steps. `CHANGELOG.md` lists everything changed since v0.2.0.

## Vision
The "in-between" editor: Vim/Neovim speed and keyboard flow, plus features
normally only in heavyweight IDEs, plus things no terminal editor does.
Concrete goals: every review bug fixed, full vim fundamentals, a rope buffer
core in Nim, a live-buffer local agent (Arwen, the owner's own), LSP/tree-sitter/splits/PTY terminal,
a Python scripting/plugin layer, and finally beating the fastest terminal
editors in a published benchmark.

## Rules from the owner (must follow)
- **Privacy first, everywhere.** No telemetry or network calls Void wasn't asked
  to make (the agent is Arwen, a local child process; her model runs on this PC). Everything Void stores about the user
  (swap journal, persistent undo, recent files, history, agent context) lives
  under `$XDG_STATE_HOME/void/` with 0700 dirs / 0600 files, is capped and
  cleaned up, and skips sensitive paths (`.env`, `*.key`, `*secret*`, configurable).
  Anything that keeps extra user text on disk is opt-in (the owner made one
  exception: the crash journal is on by default, like Vim). Clipboard/OSC 52,
  shell, agent and plugins never send buffer text anywhere unasked. Test it.
- **Never commit or push unless asked.** Tag `v0.3.0-beta.1` (pkg `0.3.0b1`, P3) is pushed;
  P4 `22ce1e9`, P5 `61c3121`, P6 part 1 `2e03e64`, and P6 part 2 + the session-17
  audit fixes and docs are pushed (2026-11-27). 1.0 at G4.
- **The agent is Arwen** (`~/crybash/agents`, the owner's own local coding
  agent; Ollama on this PC with the Qwen3.6-35B-A3B heretic MoE). One Arwen,
  two front doors: Void runs her real REPL in a PTY panel and adds the editor
  over the Void Agent Protocol v2 on her fd 3 (`docs/agent-protocol.md`);
  her edits are hunks the user accepts or rejects. Her repo: the owner
  approved the session-15 additive edits (`void_bridge.py`, hooks in
  `tools.py`/`arwen.py`; committed + pushed at the owner's request) and the
  session-16 one (ask-after-reject text in `void_bridge.py` + a test;
  committed + pushed in session 17 with the owner's own voice/REPL work as a
  separate commit); another Claude session works on her REPL (`arwen_ui.py`);
  **ask before any other change or commit there**; her tests (`venv/bin/python -m unittest discover tests`)
  and `venv/bin/python -m bench.run --verify` must stay green. Don't start
  the real Arwen unasked (she speaks aloud, uses the GPU). Void never starts
  its own model server (VRAM is full) and never runs the P4 eval harness unasked.
- **Never touch the backups**: tag `python-baseline-v0.2.0`, branch `python-legacy`, `dist/baseline/`.
- Work continuously phase to phase (test, then move on). Explicit yes needed only
  at gate **G4** (Nim build becomes the main editor). **G3 = yes** (rope design,
  2026-11-26). **G2 is decided: full Nim rewrite**, with Python
  kept where it clearly wins (tooling, eval harness, scripting/plugin language).
  Don't reopen G2.
- Use **uv**: `uv run --extra dev pytest -q`. CI: GitHub Actions, Linux, Py 3.11 + 3.14.
- Runtime deps: stdlib only. Dev deps (pytest, hypothesis, coverage) are fine.
- Every behaviour change gets a test; every vim behaviour gets a conformance case.
- Syntax tables: edit `void/ui/syntax.py` / `syntax_langs.py`, then run
  `tools/gen_syntax_tables.py` (Nim's `syntax_langs.nim` is generated).
- Never write Python through an unquoted bash heredoc (backticks execute). Use Write.

## Phases (plan: `~/.claude/plans/zesty-greeting-minsky-of-2fd01ea9-fa1d-4b6b-8d71-0404fcfcc5aa.md`)
| Phase | What | State |
|---|---|---|
| P0 | Safety net: backups, `void/` package, tests, conformance format, bench, CI | done |
| P1 | Stabilise: all crash/data-loss/regular bugs from the review | done |
| P2 | Restructure: Document/View/Editor, changeset undo tree, keymap trie, highlighter, Screen, event loop | done |
| P3 | Vim fundamentals (text objects, f/t, %, *, a/A/I, r, J…), clipboard, swap journal, external-change detection, regex search, user keybinds | done |
| P4 | Nim spike (rope vs piece tree) + agent eval harness → gate G3 | done: spike + `spike/REPORT.md`, **G3 = yes**; eval harness built (`tools/agent_eval/`), not needed now that Arwen is the agent |
| P5 | Nim core library `voidcore` with the same Document API; Nim conformance runner | **done**, `61c3121` pushed (2026-11-27): rope, changesets, Document, file I/O, widths, motions, text objects, search/replace, highlighter, fuzzy, diff, and the editor mode layer (keymap, operators, registers, Editor); 558/558 conformance cases through the Nim runner; every part differential-tested vs Python; all §2.4 targets hold |
| P6 | Nim front end, themes, agent panel, switch-over → gate G4 | **nearly done**: part 1 pushed (2e03e64); part 2 (session 16) + audit fixes and docs (session 17) pushed: crash journal, persistent undo, clipboard, Ctrl-T shell, Ctrl-F finder, mouse, HUD, splash, `[colors]`, `bench/editors.py`, `nimble dist` + PKGBUILD. Parity checklist `docs/g4-parity.md`; next: G4 (owner's yes) |
| P7 | Arwen in Void | **working end to end** (pushed): PTY panel (Ctrl-A), accept/reject review (`buffer/propose`; locks the screen: A Y r R S Q + buttons; after a reject she asks why), voice keys (F9, `:arwen voice/wake`); her side `void_bridge.py` |
| P8 | IDE features + Python scripting layer (nimpy / JSON-RPC plugins) | |
| P9 | Unique features the owner picks; then benchmark vs Vim/Neovim/Helix/Kakoune/Micro/nano/Emacs/dte/kibi | |

## Tech stack
Python ≥3.11 + curses (stdlib); pytest + hypothesis + coverage; TOML config
(`~/.config/void/config.toml`, `tomllib`); state in `$XDG_STATE_HOME/void/`.
Nim 2.2.14 (via choosenim, `~/.nimble/bin`; Arch's 2.4.x is too new) for the
rewrite: nim-regex 0.26.1, unicodedb 0.13.2, parsetoml 0.7.2 (installed in `~/.nimble`, P6). GPU: an
RTX 5070 Ti (16 GB); since 2026-11-27 the agent is Arwen (her own Ollama setup).

## Architecture (Python, after P2)
Layers, lower never imports higher: `core` ← `edit` ← `modes` ← `ui` / `app`.

```
void/
  app.py            curses setup, layout, draw_editor/draw_frame, main_loop (event loop), main_entry
  __main__.py       `python -m void [file]`, `--headless-test FILES` runs conformance TOML
  headless.py       make_editor / feed / run_keys: drive the real Editor with no terminal
  core/document.py  Document: lines, path, fmt, undo tree. ALL edits via apply()/replace()/insert()/delete()
  core/view.py      Cursor (pos, col_hint), Viewport (scroll_to), Selection, View (cursor follows edits)
  core/fileio.py    load/atomic save; keeps LF/CRLF, final newline, BOM, encoding (latin-1 fallback)
  core/textwidth.py display width: tabs, wide, combining chars
  core/recent.py    recent files
  core/state.py     private state dir (0700/0600), is_sensitive(path)
  core/clipboard.py "+/"* via wl-copy/xclip/xsel/pbcopy (lazy), OSC 52 hook
  core/swap.py      crash-recovery journal (JSON lines of applied edits; on by default), recover, cleanup
  core/undofile.py  persistent undo tree (opt-in), written on save, checked against the file
  edit/motions.py   MOTIONS: (doc, cursor, MotionContext) -> Target(pos, kind exclusive|inclusive|linewise)
  edit/textobjects.py TEXT_OBJECTS: (doc, pos, count, inner, sel) -> TextObj (Vim's algorithms)
  edit/operators.py Region(char|line|block), op_delete/yank/change/indent, put, Registers
  modes/keymap.py   parse_keys (Vim notation) + Keymap trie (bind/unbind); NORMAL/VISUAL/INSERT tables
  modes/editor.py   Editor (tabs, mode, registers, search, count/operator, "." record, external-change
                    checks, user keybinds via apply_user_keys), Tab (.disk signature), COMMANDS, ex commands
  modes/excmd.py    ex ranges: parse_range (N . $ % '<,'> offsets, A,B / A;B)
  modes/search.py   regex patterns (Python re + \< \> \c \C), SearchState (find_all/ensure/find_next,
                    substitute with rows/flags, confirm), plain-text fast paths
  ui/syntax.py      LANGUAGES, stateful tokenize(line, lang, state), Highlighter (state cache per doc
                    + sync window for far jumps)
  ui/display.py     drawing helpers (tab bar, gutter, lines, status bar, selections)
  ui/screen.py      CursesScreen, FakeScreen (grid, for frame tests)
  ui/eventloop.py   selectors on stdin + terminal pipes + timers + self-pipe wake(); SIGWINCH via wake
  ui/input.py       read_key (get_wch, bracketed paste -> Paste, focus events FOCUS_IN/OUT)
  ui/messages.py    status message + :messages history
  ui/splash.py, ui/aesthetics.py (HUD)   features/terminal.py (inline shell), features/file_finder.py
voidcore/           P5 Nim core (no UI): rope, changeset, document, fileio, textwidth, motions,
                    textobjects, search, syntax, fuzzy, diff, keymap, view, excmd, operators,
                    editor (the whole mode layer; files/terminal/clipboard are P6 hooks), headless,
                    agent (Void Agent Protocol host for Arwen: mirror, tools, privacy; no I/O);
                    tests/conformance.nim runs the suite; tests/*_cli.nim drive the differential tests
spike/              P4 throwaway Nim: rope/ (rope + changeset + bench), threads/, term/ (terminal
                    layer for P6), toml/; REPORT.md has every number and decision
voidcore/src/voidui/ P6 front end (Nim): term (input parser, grid, diff renderer), vt (terminal emulator
                    for programs in a pane), pty (spawn + agent socket on fd 3), config (parsetoml), state,
                    files (file/tab ex commands, external changes), theme, draw (frame, virtual lines),
                    panel (Arwen's PTY panel + review keys), app (poll loop, layout, mouse),
                    journal (crash journal), undofile (persistent undo), clipboard, termpane
                    (Ctrl-/ shell), finder (Ctrl-F), hud (HUD + splash); src/voidapp.nim = `void`
                    (the shell's `void` is a symlink to voidcore/bin/void; `void-py` = Python)
tools/agent_eval/   eval harness for the local LLM (Python dev tool, not packaged; fake server in tests)
```

### Key design points
- **Document is the contract for the Nim core (P5): keep its semantics exact.**
  `Edit(start, end, text)`, positions `(row, col)` in code points; a changeset is
  applied in order; each applied edit stores its inverse (undo never copies the
  file); `begin()/commit()` group edits into one undo step (`Revision`) and nest;
  empty steps vanish (a no-op never kills redo); identical replacement is not an
  edit; `begin(join=True)` = undojoin; undo tree with branches; `origin` per
  revision (`"user"`, later `"agent:<id>"`); anchors and listeners mapped through
  every edit; `max_undo` (default 1000) prunes by re-rooting. Bulk whole-line
  replacement (`replace_lines(rows, new_lines)`, substitute) is stored as one
  `LineBlock` (rows + old + new lines), so `Revision.edits`/`.inverse` hold
  `Edit`s or `LineBlock`s; bulk listeners get the block once.
- **Key flow**: `Editor.handle_key(k)` → pager / terminal (Python Ctrl-T; Nim Ctrl-/, Ctrl-T = theme) / Ctrl-F finder /
  mode. Normal: count digits → `_seq` trie lookup → `operator:` sets a pending op
  (doubling the key = linewise lines), `motion:` moves or completes the operator
  via `region_from_motion`, `command:` runs inside a doc transaction. Commands
  that enter insert (i, o, c…) leave the step open until `<Esc>` → one undo step.
  `.` records keys of the last text-changing command (including insert text).
- `:` and `/` are editor modes (`ed.cmdline`); nothing in `modes/` draws or reads the terminal.
- Undo and redo both go to the step's `cursor_before` (where the change started) when it is within a line of the changed rows, else to the first non-blank of the first changed row (Vim). `cursor_after` is kept for later use (sessions, agent).
- After any operator the cursor is clamped onto the last char; linewise deletes
  land on the first non-blank (Vim rules).
- Main loop: draw only when dirty; drain waiting keys before redrawing; otherwise
  `EventLoop.wait()` (HUD timer only when its text changes; spinner only while a
  command runs). Idle CPU ≈ 0 (pty test asserts it).

## Testing
- `uv run --extra dev pytest -q` → 1157 pass, 3 skipped (~105 s; `test_voidnim_pty.py` runs the Nim
  binary in a pty with `tests/agent_fixtures/fake_agent.py` (~15 s); the 3 exact all-code-point checks need Python 3.14; pty smoke tests ~30 s of it;
  `test_agent_eval.py` ~10 s).
  Fast loop: `--ignore=tests/test_smoke_pty.py`.
- Conformance: `tests/conformance/*.toml` (558 cases: editing, motions, find, commands, search,
  search_word, visual, visual_repeat, undo, grammar, textobjects, registers, regex), implementation-neutral so the Nim build reuses them.
  Format: `before = "foo b|ar"` (`|` = cursor), `keys = "ciwX<Esc>"` (Vim
  notation), `after`, optional `mode`, `modified`, strict `xfail = "reason"`,
  `vim = "reason"` (Void-only: the Vim oracle skips it).
- Vim oracle: `tests/vim_oracle.py` checks every case against real Vim;
  `tests/vim_casegen.py SPEC.py OUT.toml` generates new cases from Vim.
  CLI: `uv run --extra dev python -m void --headless-test tests/conformance/*.toml`.
- Property tests: `test_document.py` (edits vs string model, undo-all, anchors),
  `test_properties.py` (random key sessions: undo-all restores, cursor in bounds).
- Frame tests on `FakeScreen` (`test_screen.py`); pty end-to-end
  (`test_smoke_pty.py`; chunks `RESIZE`, `IDLE`, `MARK`).
- Scratch scripts must set `os.environ["HOME"] = tempfile.mkdtemp()` before
  importing `void` (settings read `~` at import).
- Bench: `uv run --extra dev python bench/run.py --label NAME` → `bench/results/`.
- Nim core: `cd voidcore && nimble test` (release, real + tiny node sizes, includes the
  conformance suite through `tests/conformance.nim`), `nimble conformance`, `nimble sanitize` (ASan/UBSan).
  Differential: `tests/test_voidcore_doc.py` runs random sessions on the Python and Nim
  Documents, `tests/test_voidcore_fileio.py` random byte files through both loaders/savers,
  `tests/test_voidcore_width.py` / `test_voidcore_motions.py` widths, motions and text
  objects, `tests/test_voidcore_search.py` patterns (nim-regex vs `re`), find, substitute,
  confirm, search motions, `tests/test_voidcore_syntax.py` tokenizer + highlighter vs
  `void/ui/syntax.py`, `test_voidcore_fuzzy.py` (brute-force oracle), `test_voidcore_diff.py`
  (LCS minimality, difflib format) and `test_voidcore_editor.py` (2000 random key sessions +
  every conformance case through both editors; Nim TOML reader vs tomllib)
  (all skip without `nim`; CI sets `VOIDCORE_REQUIRE_NIM=1`).

## Nim spike numbers (core only, 999 B leaves; spike/rope/results.md)
open 100 MB 77 ms (Vim 92), RSS 120 MB (Vim 139), 200 edits+undo+redo 0.3 ms
(Vim 1.2), typing+50 line fetch 21.5 µs/key, :%s 139 ms (Vim 399), find 46 ms
(Vim 135), regex find 230 ms (Vim 415). These are the bars P5 must keep.

## Current numbers, Nim core (end of P5, 1M-line / 100 MB files; CHANGELOG.md "P5 wrap-up")
open 100 MB 84–89 ms, RSS 128 MB; 200 edits+undo+redo 0.81 ms; typing + 50-line fetch
8.1 µs/key (Document), 10–14 µs/key through the whole Editor; :%s 170 ms (173 via the
editor); find 39 ms; regex 192 ms. All under the spike bars' Vim columns.

## Current numbers, Python app (end of P3, 1M-line file unless noted; bench/results/2026-11-26-phase3.md)
keystroke + frame ~52 µs warm (P2 68 µs cold); 200 edits 8–13 ms; open 100 MB
~260 ms (Vim 91); RSS 321 MB (Vim 139); replace-all 0.6× Vim's time; literal
find-all 2× Vim, regex find-all 3.3× Vim.

## Immediate next steps (details in HANDOFF.md §2)
1. HANDOFF.md §2.1: run it with the owner (the real Arwen), then
   G4 (`docs/g4-parity.md`). G4 needs their yes.
2. Sessions 14–17 are committed and pushed in both repos. Commit or push
   only when asked. User docs live in `docs/` (keys, configuration, tips,
   arwen, privacy, architecture): update them with any user-visible change.

## Open decisions for the owner
G4 (later); unique-feature
picks (rec. #1, #2, #3, #13, #16 in the plan). Settled 2026-11-27: review
(accept/reject) for Arwen's edits (D4), `:w` writes without pending hunks (D10).
Decided 2026-11-26: swap journal on by default; D9 = Python `re` syntax; Nim
2.2.14; G3 = yes; moe comparison skipped. 2026-11-27: P5 pushed; agent = Arwen.

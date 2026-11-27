# CLAUDE.md — Void

Void is a vim-style terminal text editor (curses, Python today), being reworked
in phases into a fast Nim editor with a local AI coding agent and IDE features.
**Start every session by reading `HANDOFF.md`**: it has the exact resume point,
open issues and next steps. `CHANGELOG.md` lists everything changed since v0.2.0.

## Vision
The "in-between" editor: Vim/Neovim speed and keyboard flow, plus features
normally only in heavyweight IDEs, plus things no terminal editor does.
Concrete goals: every review bug fixed, full vim fundamentals, a rope buffer
core in Nim, a live-buffer Ollama agent, LSP/tree-sitter/splits/PTY terminal,
a Python scripting/plugin layer, and finally beating the fastest terminal
editors in a published benchmark.

## Rules from the owner (must follow)
- **Never commit or push unless asked.** Last commit/tag: `v0.3.0-alpha.1` (pkg `0.3.0a1`); alpha until P3, beta after P3, 1.0 at G4.
- **Never touch the backups**: tag `python-baseline-v0.2.0`, branch `python-legacy`, `dist/baseline/`.
- Work continuously phase to phase (test, then move on). Explicit yes needed only
  at gates **G3** (Nim rope/piece tree replaces the buffer core) and **G4** (Nim
  build becomes the main editor). **G2 is decided: full Nim rewrite**, with Python
  kept where it clearly wins (tooling, eval harness, scripting/plugin language).
  Don't reopen G2.
- Use **uv**: `uv run --extra dev pytest -q`. CI: GitHub Actions, Linux, Py 3.11 + 3.14.
- Runtime deps: stdlib only. Dev deps (pytest, hypothesis, coverage) are fine.
- Every behaviour change gets a test; every vim behaviour gets a conformance case.
- Never write Python through an unquoted bash heredoc (backticks execute). Use Write.

## Phases (plan: `~/.claude/plans/zesty-greeting-minsky-of-2fd01ea9-fa1d-4b6b-8d71-0404fcfcc5aa.md`)
| Phase | What | State |
|---|---|---|
| P0 | Safety net: backups, `void/` package, tests, conformance format, bench, CI | done |
| P1 | Stabilise: all crash/data-loss/regular bugs from the review | done |
| P2 | Restructure: Document/View/Editor, changeset undo tree, keymap trie, highlighter, Screen, event loop | **steps 1–5 done; step 6 partly** |
| P3 | Vim fundamentals (text objects, f/t, %, *, a/A/I, r, J…), clipboard, swap journal, external-change detection, regex search, user keybinds | next |
| P4 | Nim spike (rope vs piece tree) + agent eval harness → gate G3 | |
| P5 | Nim core library with the same Document API; Nim conformance runner | |
| P6 | Nim front end, themes, switch-over → gate G4 | |
| P7 | Ollama agent editing the live buffer (default model `hf.co/OBLITERATUS/Gemma-4-12B-OBLITERATED:Q8_0`, swappable via `:model` + config) | |
| P8 | IDE features + Python scripting layer (nimpy / JSON-RPC plugins) | |
| P9 | Unique features the owner picks; then benchmark vs Vim/Neovim/Helix/Kakoune/Micro/nano/Emacs/dte/kibi | |

## Tech stack
Python ≥3.11 + curses (stdlib); pytest + hypothesis + coverage; TOML config
(`~/.config/void/config.toml`, `tomllib`); state in `$XDG_STATE_HOME/void/`.
Future: Nim 2.2.x (installed 2.0.8 is outdated), nim-regex, unicodedb; Ollama on
an RTX 5070 Ti (16 GB).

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
  edit/motions.py   MOTIONS: (doc, cursor, MotionContext) -> Target(pos, kind exclusive|inclusive|linewise)
  edit/operators.py Region(char|line|block), op_delete/yank/change/indent, put, Registers
  modes/keymap.py   parse_keys (Vim notation) + Keymap trie; NORMAL/VISUAL/INSERT tables
  modes/editor.py   Editor (owns tabs, mode, registers, search, count/operator, "." record), Tab, COMMANDS, ex commands
  modes/search.py   SearchState (find, n/N, replace all, /gc confirm)
  ui/syntax.py      LANGUAGES, stateful tokenize(line, lang, state), Highlighter (state cache per doc)
  ui/display.py     drawing helpers (tab bar, gutter, lines, status bar, selections)
  ui/screen.py      CursesScreen, FakeScreen (grid, for frame tests)
  ui/eventloop.py   selectors on stdin + terminal pipes + timers + self-pipe wake(); SIGWINCH via wake
  ui/input.py       read_key (get_wch, bracketed paste -> Paste)
  ui/messages.py    status message + :messages history
  ui/splash.py, ui/aesthetics.py (HUD)   features/terminal.py (inline shell), features/file_finder.py
```

### Key design points
- **Document is the contract for the Nim core (P5): keep its semantics exact.**
  `Edit(start, end, text)`, positions `(row, col)` in code points; a changeset is
  applied in order; each applied edit stores its inverse (undo never copies the
  file); `begin()/commit()` group edits into one undo step (`Revision`) and nest;
  empty steps vanish (a no-op never kills redo); identical replacement is not an
  edit; `begin(join=True)` = undojoin; undo tree with branches; `origin` per
  revision (`"user"`, later `"agent:<id>"`); anchors and listeners mapped through
  every edit; `max_undo` (default 1000) prunes by re-rooting.
- **Key flow**: `Editor.handle_key(k)` → pager / Ctrl-T terminal / Ctrl-F finder /
  mode. Normal: count digits → `_seq` trie lookup → `operator:` sets a pending op
  (doubling the key = linewise lines), `motion:` moves or completes the operator
  via `region_from_motion`, `command:` runs inside a doc transaction. Commands
  that enter insert (i, o, c…) leave the step open until `<Esc>` → one undo step.
  `.` records keys of the last text-changing command (including insert text).
- `:` and `/` are editor modes (`ed.cmdline`); nothing in `modes/` draws or reads the terminal.
- Undo restores the step's `cursor_before`; redo restores `cursor_after`.
- After any operator the cursor is clamped onto the last char; linewise deletes
  land on the first non-blank (Vim rules).
- Main loop: draw only when dirty; drain waiting keys before redrawing; otherwise
  `EventLoop.wait()` (HUD timer only when its text changes; spinner only while a
  command runs). Idle CPU ≈ 0 (pty test asserts it).

## Testing
- `uv run --extra dev pytest -q` → 309 pass (~30 s; pty smoke tests ~25 s of it).
  Fast loop: `--ignore=tests/test_smoke_pty.py`.
- Conformance: `tests/conformance/*.toml` (162 cases: editing, motions, search,
  visual, undo, grammar), implementation-neutral so the Nim build reuses them.
  Format: `before = "foo b|ar"` (`|` = cursor), `keys = "ciwX<Esc>"` (Vim
  notation), `after`, optional `mode`, `modified`, strict `xfail = "reason"`.
  CLI: `uv run --extra dev python -m void --headless-test tests/conformance/*.toml`.
- Property tests: `test_document.py` (edits vs string model, undo-all, anchors),
  `test_properties.py` (random key sessions: undo-all restores, cursor in bounds).
- Frame tests on `FakeScreen` (`test_screen.py`); pty end-to-end
  (`test_smoke_pty.py`; chunks `RESIZE`, `IDLE`, `MARK`).
- Scratch scripts must set `os.environ["HOME"] = tempfile.mkdtemp()` before
  importing `void` (settings read `~` at import).
- Bench: `uv run --extra dev python bench/run.py --label NAME` → `bench/results/`.

## Current numbers (P2, 1M-line file unless noted; bench/results/2026-11-26-phase2.md)
keystroke + frame 68 µs (P1 428 µs); 200 edits 9.6 ms (P1 2.0 s); open 100 MB
271 ms (Vim 92); RSS 320 MB (Vim 139). **Open regression: replace-all ~2.1 s
(P1 343 ms)**, half-fixed with Vim-style bulk line replace (`Document.replace_lines`,
bulk listeners). Remaining steps (fuse find+replace with `str.replace`, compact
line-block undo record) are in HANDOFF §2 item 1.

## Immediate next steps (details in HANDOFF.md)
1. Finish the replace-all speed-up (HANDOFF §2 item 1: fused `str.replace`, compact undo block).
2. Keybind config schema is APPROVED (`[keys.normal] "<C-s>" = "command:write"`); implement in P3. D8 pending.
3. Update CHANGELOG / memory `void-progress.md`; then start P3: text objects
   (`void/edit/textobjects.py`, `textobject:` binding kind), f/t/;/, (pending-char
   state), `%`, `*`/`#`, a/A/I/C/D/r/J, `:42`, auto-indent on o/O, Vim-correct
   normal-mode cursor clamping + Esc step-left (update cases), named + system
   clipboard registers, swap journal from Document revisions, external-change
   detection (event-loop timer), regex search + smartcase + incremental highlight,
   user keybinds via `Keymap.bind`.

## Open decisions for the owner
G3, G4 (later); D4 agent freedom (rec. write-and-review); D5 agent after Nim (rec.);
D8 persist undo (rec. yes via journal); D9 regex flavour (rec. Python-style);
D10 `:w` with pending agent hunks (rec. ask); clipboard as unnamed register?;
unique-feature picks (rec. #1, #2, #3, #13, #16 in the plan); Nim 2.2.x.

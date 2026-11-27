# HANDOFF — Void editor rework

Written 2026-11-26 at the end of a session that stopped mid-Phase 2 at the
owner's request. Read this, then `CLAUDE.md`, then continue at **"Do this next"**.
You should not need to explore the repo to get going.

---

## 1. Where things stand (one paragraph)

The master plan has phases P0–P9. **P0 and P1 are done.** **P2 (restructure)
is mostly done: steps 1–5 of 6 are complete; step 6 is half done.** The Python
editor now runs on a new architecture: Document (changesets + undo tree) /
View / Editor, keymap trie with counts, operator+motion grammar and `.`,
stateful highlighter, Screen abstraction, event loop. **309 pytest tests and
162 conformance cases pass.** One performance regression is open (replace-all
on huge files, see §5). Committed and pushed as `v0.3.0-alpha.1`; later work stays uncommitted until asked (§3).

Verify the state in 30 seconds:

```bash
cd /home/crybash/crybash/pythonprojects/Void
uv run --extra dev pytest -q                                   # expect 309 passed (~30 s; pty tests are most of it)
uv run --extra dev python -m void --headless-test tests/conformance/*.toml   # expect 162 passed, 0 failed
```

---

## 2. Do this next (in order)

### P2 step 6 — finish the phase

1. **Finish the replace-all speed-up (open issue #1 in §5). Half done.**
   The owner's direction: do it the way fast editors do (Vim saves each changed
   line once for undo and builds each new line in one pass; Helix/Kakoune apply
   one changeset in one sweep). **Done so far (end of session, tests green):**
   - `Document.replace_lines(changes)` (bulk whole-line replace, one Edit per
     changed line, inverse = old line, one pass).
   - Bulk listener protocol: `doc.add_listener(fn, bulk=callback)`; bulk
     callbacks get a `LineChanges` (rows ascending + edits, `edit_at(row)` via
     bisect) **once per batch**. View (`_on_lines`) and Highlighter (`_on_lines`)
     use it; anchors are mapped only on changed rows.
   - `Edit` is now a `NamedTuple` (was a frozen dataclass: slow to construct).
   - `_notify` skips iterating the anchor WeakSet when it's empty; single-row
     edits assign `lines[r]` directly.
   - `SearchState.replace_all` builds each changed line once and calls `replace_lines`.
   - **Result on 1M lines: replace ~2.1 s (was 7 s, P1 343 ms, Vim 243 ms); undo
     ~0.65 s; redo ~0.65 s.**
   **Profile of what remains (cProfile, 5.3 s profiled ≈ 2.1 s real):**
   building 2M `Edit` tuples (edit + inverse per line) ≈ 1.5 s profiled;
   the `replace_lines` loop itself ≈ 0.8 s; `find_all` ≈ 1.5 s profiled.
   **Next steps, in order:**
   a. Fuse find + replace for `/g`: per line `if query in line: new =
      line.replace(query, repl)` (C speed; `str.replace` is already
      non-overlapping left-to-right, same semantics as `find_all`). Count
      matches with `line.count(query)`. Skip `find_all` entirely for `/g`.
   b. Store the bulk undo record compactly like Vim's `u_entry`: give `Revision`
      an optional "line block" record (`rows` list + `old_lines` list + new
      lines) instead of 2M `Edit` objects. Undo/redo then assign lines directly
      and send one bulk notification. `Revision.edits` / `.inverse` stay for
      normal edits; the journal and agent code in P3/P7 must handle both kinds
      (or expand the block lazily).
   c. Re-measure with the snippet in §8, target ≤ ~500 ms replace and undo.
      Then rerun `bench/run.py --label phase2` (keep the "Note added after this
      run" paragraph's history).
   Tests to keep green: `tests/test_search.py`, conformance `search.toml`,
   `undo.toml` (gc cases), `test_document.py` properties. Consider adding a
   property test for `replace_lines` (undo restores; anchors on changed rows map).
2. **Keymap/config schema: APPROVED by the owner (2026-11-26).** Implement it in
   P3 exactly as below. (Original note:) The plan's P2 lists this under
   "Needed from you": the keymap decides what user keybinds will look like in
   P3. Proposed schema (matches `void/modes/keymap.py` exactly):
   ```toml
   [keys.normal]
   "<C-s>" = "command:write"     # bindings are "motion:NAME" | "operator:NAME" | "command:NAME"
   "H"     = "motion:line_first_non_blank"
   [keys.visual]
   [keys.insert]
   "jk"    = "command:insert_exit"
   ```
   Names come from `MOTIONS` (`void/edit/motions.py`), `Editor.operators` and
   `COMMANDS` (`void/modes/editor.py`). Some ex commands (`:w`) aren't keymap
   commands yet; P3 adds `command:write` etc. so they can be bound.
3. **D8** (persistent undo): pros/cons were explained to the owner on
   2026-11-26; their answer may be in the conversation or memory. If not
   recorded, ask again. Not blocking until the P3 journal work.
4. **Record the phase**: update `CHANGELOG.md`, the memory file
   `void-progress.md` (§9), and `bench/results`. Everything up to this point is
   committed, pushed to `origin/main` and tagged `v0.3.0-alpha.1`
   (pyproject `0.3.0a1`). Later commits only when the owner asks.

### Then P3 — vim fundamentals + core editor features (still in Python)

The owner's standing instruction is **continuous work: test each phase and go
straight into the next without waiting for approval** (except gates G3/G4).
P3 scope from the plan:
- Vim: `a A I`, `cw cc C D` (`cw`/`cc` exist now; add `C`, `D`), `r`, `J`,
  `>> <<` (done), `e` (done), `f F t T ; ,`, `%`, `*` and `#`, counts everywhere
  (mostly done; `p` ignores its count), `.` (done), text objects
  `iw aw i" a" i( a( i{ a{ i[ a[ it at ip ap`, `:w name`, `:wa` (done), `:qa`
  (done), `:wqa` (done), `:42`, auto-indent on `o`/`O`. About 300+ conformance
  cases in total.
- **Deliberate behaviour change planned for P3** (noted in the conformance file
  headers): the normal-mode cursor may still sit one past the last character
  (`l` at the end of a line, `<Esc>` from insert doesn't step left, `x`-style
  paths). Make it Vim-correct in one go (clamp in normal mode; Esc steps left)
  and update the affected cases. After an *operator* this is already fixed.
- Text objects: add a `textobject:NAME` binding kind under `i`/`a` prefixes in
  operator-pending and visual layers; implement them as functions returning a
  `Region` in `void/edit/textobjects.py`.
- `f/t` need a "waits for a character argument" binding: add a pending-char state
  in `Editor._normal_key` (the `_seq` machinery handles prefixes, not arguments).
- System clipboard (`+`/`*` registers via wl-copy/xclip/xsel/pbcopy, OSC 52
  fallback; option to make it the unnamed register: ask the owner the default).
  Extend `Registers` in `void/edit/operators.py` to named registers.
- Swap / crash recovery: an append-only **changeset journal** per file in
  `$XDG_STATE_HOME/void/swap/`. Document listeners + revisions are exactly what
  to serialise. The same journal later feeds saved undo (D8), sessions and the
  agent's recent-edits context.
- External-change detection (mtime/size/inode on focus, timer and before save;
  reload clean buffers, prompt for modified). The event loop has timers for this.
- Search: regex (D9 recommendation: Python-style, same flavour as nim-regex),
  `\c`/`\C`, smartcase, incremental highlight while typing (the `/` prompt is
  now an editor mode, so `_prompt_key` can update matches live), `:s` with flags.
- User keybinds + settings in TOML on top of the keymap (`Keymap.bind`).

### After P3 (unchanged from the plan)
- **P4**: Nim spike (rope vs piece tree with real numbers) + agent-evaluation
  harness (local Ollama models, edit formats, context size; check tool-calling
  support of the default model). Ends at **gate G3** (buffer core choice):
  needs the owner's explicit yes.
- **P5**: Nim core library (Document/undo-tree/anchors API *unchanged* from
  `void/core/document.py`) + Nim runner for the same conformance TOML files.
- **P6**: Nim front end, truecolor themes, switch-over. **Gate G4** before Nim
  replaces Python as the main editor: explicit yes required.
- **P7**: Ollama coding agent editing the live buffer (revisions with
  `origin="agent:<id>"`, anchors, one `u` reverts an agent turn).
- **P8**: IDE features (splits, PTY terminal, fuzzy finder, LSP, tree-sitter,
  mouse, palette, git gutter/blame, sessions) + **Python scripting/plugin layer**
  on the Nim core (nimpy and/or out-of-process JSON-RPC).
- **P9**: unique features the owner picks. Recommended: #1, #2, #3, #13, #16
  from the brainstorm in the plan file.
- **Final**: benchmark against Vim, Neovim, Helix, Kakoune, Micro, nano,
  Emacs -nw, dte, kibi… with `bench/run.py`'s suite.

---

## 3. Owner preferences and rules (important)

- **Never commit or push unless asked.** All work stays uncommitted in the
  working tree. (Commits, if asked: end the message with
  `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`.)
- **Never touch the backups**: tag `python-baseline-v0.2.0` (commit fa7bbcb),
  branch `python-legacy`, wheel in `dist/baseline/`. No rewriting or force-pushing.
- **Work continuously** through phases; only gates **G3** (Nim rope/piece tree
  replacing the buffer core) and **G4** (Nim build becoming the main editor)
  need an explicit one-word yes. **G2 is decided: full Nim rewrite.** Python
  stays where it clearly beats Nim (dev tooling, eval harness) and as the
  editor's scripting/plugin language. Don't reopen this decision: the owner was
  annoyed when it was misread as a request for a hybrid.
- Use **uv** (`.venv` is git-ignored; `uv run --extra dev ...`). CI is GitHub
  Actions, Linux only (`.github/workflows/tests.yml`, Python 3.11 + 3.14).
- Agent model default (P7): `hf.co/OBLITERATUS/Gemma-4-12B-OBLITERATED:Q8_0`.
  It must be swappable from Ollama's installed models (`:model` picker +
  `config.toml` key, saved immediately, warning + picker if missing).
- Dev-only dependencies are OK (pytest, hypothesis, coverage, hyperfine).
  Runtime is stdlib-only so far (D6: `wcwidth` was *not* added; `unicodedata` is used).
- `hyperfine` is not installed; benchmarks use Python timing.
- The owner wants clear progress reports: what was done, what changed on
  purpose, what's left.

---

## 4. Architecture you are inheriting (P2 state)

Layering (lower never imports higher): `core` ← `edit` ← `modes` ← `ui`/`app`.
(`modes/editor.py` imports `ui.messages` and `ui.input.Paste/is_text`: small
pragmatic exceptions. Move them to core if they bother you.)

| File | Role |
|---|---|
| `void/core/document.py` | `Document`, `Edit`, `Revision` (undo-tree node), `Anchor`, `map_pos`, `end_of_insert`. The edit API the Nim core must reproduce. |
| `void/core/view.py` | `Cursor` (`pos`, `col_hint`, `set_keep_hint`, `clamp`), `Viewport` (`scroll_to`), `Selection`, `View` (listens to its doc to map the cursor). |
| `void/core/fileio.py` | `load_file`/`save_file`/`FileFormat`/`new_file_format` (P1: atomic save, line endings, encoding). |
| `void/core/textwidth.py` | `char_width`, `display_width`, `col_to_x`, `x_to_col`, `render_segment`. |
| `void/core/recent.py` | `read_recent`, `add_recent_file`. |
| `void/edit/motions.py` | `MOTIONS` dict; `MotionContext(count, explicit_count, op, search)`; `Target(pos, kind, keep_hint)`. Special: `word_forward` under an operator stops at end of line; `change_word` (cw rule); `line_end` with op = rest of line. |
| `void/edit/operators.py` | `Region`, `region_from_motion/lines/selection`, `Registers`, `op_delete/op_yank/op_change/make_indent_op`, `put`. Operator signature `(doc, cursor, registers, region, visual) -> "insert" or None`. |
| `void/modes/keymap.py` | `parse_keys` (Vim notation, shared with conformance), `Keymap` trie (`bind`, `lookup -> (binding, is_prefix)`), `NORMAL`/`VISUAL`/`INSERT` tables, `default_keymaps()`. |
| `void/modes/editor.py` | `Tab` (doc + view + UI-owned `highlighter`), `save`, `load_tab`, `normalize_path`, `Editor`, `COMMANDS`, `_NO_UNDO_STEP`. |
| `void/modes/search.py` | `SearchState` (`find_all`, `next_from`, `prev_from`, `replace_all`, `replace_current`, `skip_current`, `replace_remaining`, `confirm_rev`). |
| `void/ui/syntax.py` | `LANGUAGES`, `detect_language`, `tokenize`, `tokenize_line`, `IN_COMMENT`, `Highlighter`. |
| `void/ui/display.py` | draw helpers (take `stdscr` = a Screen). Param names `search_state`/`visual_state` are just old names for `ed.search`/`view.selection`. |
| `void/ui/screen.py` | `CursesScreen`, `FakeScreen` (`row_text`, `text`, `attr_at`, `color(n) = n << 8`), `KeysExhausted`. |
| `void/ui/eventloop.py` | `EventLoop` (`watch`, `set_watched`, `wake`, `set_timer`, `wait`). |
| `void/ui/input.py` | `read_key(screen, timeout_ms)`, `Paste`, `is_text`, bracketed-paste constants. |
| `void/app.py` | `draw_editor`, `draw_frame`, `layout`, `main_loop`, `run`, `main_entry`, cursor-shape escapes. |
| `void/headless.py` | `split_cursor`, `join_cursor`, `make_editor`, `feed`, `run_keys`, `run_case`, `load_cases`, `_patched_curses`, CLI `main`. |

### How a key flows
`app.main_loop` → `read_key(screen, 0)` → `Editor.handle_key(k)`:
pager → Ctrl-T / terminal focus → Ctrl-F / finder focus → by mode:
- **normal** (`_normal_key`): confirm-replace answers (y/n/a/q while
  `search.confirming`), Paste, count digits, then `_seq` lookup in the normal
  keymap. An operator binding sets `_op = _PendingOp(name, keys, count)`; the
  same keys again = linewise on `count` lines; a motion with `_op` →
  `region_from_motion` → `_apply_operator`; a command → `_run_command`
  (wrapped in a doc transaction unless in `_NO_UNDO_STEP`).
- **insert** (`_insert_key`): insert keymap (Esc/arrows/CR/BS/Del), else text
  with auto-pair. The undo step opened by the command that entered insert (`i`,
  `o`, `c…`) stays open (`_insert_doc`) until `insert_exit` commits it.
- **visual*** (`_visual_key`): counts, visual keymap; operators act on
  `region_from_selection`.
- **command/search** (`_prompt_key`): edits `cmdline`; Enter runs
  `run_command` / `_run_search`.

`.` repeat: `_start_record` when a normal command starts from idle, `_record`
every key (insert keys too), `_end_command` saves `last_change =
(count_str, keys)` if the doc revision changed; replay through `handle_key`
with `_replaying`.

Undo cursor rules: undo → `cursor_before` of the step; redo → `cursor_after`.

### Conformance case format (`tests/conformance/*.toml`)
```toml
[[case]]
name = "ciw replaces word"     # unique per file
before = "foo b|ar baz"        # "|" marks the cursor (override with marker = "…")
keys = "ciwqux<Esc>"           # Vim notation: <Esc> <CR> <BS> <Del> <Tab> <C-x> <lt> <Left>…
after = "foo qu|x baz"
mode = "normal"                # optional
modified = true                # optional
xfail = "reason"               # optional; strict (an XPASS fails the run)
```
Workflow used this session for new cases: probe current behaviour with a
scratch script calling `void.headless.run_keys`, review each result against
Vim, pin correct ones, and add known bugs as strict `xfail`.

---

## 5. Open issues / known gaps (prioritised)

1. **Replace-all is still ~6× slower than P1** on 1M lines (~2.1 s vs 343 ms;
   it was 80 s, then 7 s, this session). Partly fixed with Vim-style bulk
   line replacement; remaining work and the profile are in §2 item 1.
2. Normal-mode cursor can sit past the last char (`l`, `<Esc>` not stepping
   left, `<End>`/`$` fine). Planned P3 change, see §2.
3. `p`/`P` ignore counts. Only the unnamed register exists.
4. `.` doesn't repeat visual-mode operations (Vim does, on the same-size region).
5. Large-file opening: `open + quit 100 MB` is 2.9× Vim; RSS 320 MB vs 139 MB.
   List-of-str storage is the limit, and it is the Nim rope's job (P5), not
   Python's.
6. `Highlighter` re-tokenises visible lines every frame (no token cache). Fine
   so far (68 µs/keystroke on 1M lines incl. frame build).
7. `InlineTerminal(window)` still takes an unused `window` argument (passed `None`).
8. `modes/editor.py` imports from `ui` (`messages`, `input`); see §4.
9. Coverage gaps: `core/fileio.py` 73% (rare OS-error paths), `ui/display.py`
   draw details. Overall 78% excluding the splash screen.
10. `uv.lock` appeared (created by `uv run`); untracked. Ask the owner whether
    to keep it in the repo.
11. Pyright in the IDE sometimes reports "import could not be resolved" for
    new modules (stale index); the tests are the truth.

---

## 6. Gotchas learned this session

- **Never write Python files through an unquoted bash heredoc** (`<<EOF`):
  backticks in docstrings run as shell commands. This happened once: `` `fd` ``
  executed the fd file finder and pasted a file listing into a source file.
  Use the Write tool, or quoted `<<'EOF'`.
- The HUD's 1-second clock tick wakes the loop and can mask event-loop bugs.
  Disable it (`show_hud = false` in the test HOME's config) when testing wake-ups.
- `tests/conftest.py` points `HOME` at a temp dir before importing `void`
  (settings and recent files resolve from `~` at import time). Scratch scripts
  must do the same: `os.environ["HOME"] = tempfile.mkdtemp()` before importing.
- `settings` is a module-level dict read at import (`void/config/keys.py`
  copies some values into constants like `INDENT_STR`); tests monkeypatch
  `settings` items directly.
- pty smoke tests (`tests/test_smoke_pty.py`) take ~25 s of the 30 s run.
  The harness supports chunks `"RESIZE"`, `"IDLE"` (measures CPU) and `"MARK"`
  (snapshots output). Use `-k` or `--ignore=tests/test_smoke_pty.py` for fast loops.
- `FakeScreen` raises `KeysExhausted` when keys run out (blocking read) and
  `curses.error` on a non-blocking read with no keys. `read_key` relies on that.
- The bench script overwrites the results file for the same date+label.

---

## 7. Files changed this session (all uncommitted)

New: `void/core/{document,view,recent}.py`, `void/edit/{__init__,motions,operators}.py`,
`void/modes/{editor,keymap}.py`, `void/ui/{screen,eventloop}.py`,
`tests/{test_document,test_properties,test_editor,test_screen}.py`,
`tests/conformance/{visual,undo,grammar}.toml`, `CHANGELOG.md`, `HANDOFF.md`, `CLAUDE.md`,
`bench/results/2026-11-26-phase2.md`.
Moved: `void/ui/textwidth.py` → `void/core/textwidth.py`.
Deleted: `void/core/{buffer,editing,tab}.py`, `void/modes/{keybinds,vim_motions,visual}.py`,
`tests/test_buffer.py`.
Rewritten/edited: `void/app.py`, `void/headless.py`, `void/modes/search.py`,
`void/ui/{syntax,display,aesthetics,splash}.py`, `void/features/terminal.py` (`fds()`),
`void/config/{settings.py,keybinds.md}` (max_undo 1000, docs), `README.md`
(structure tree, quick reference), `pyproject.toml` (coverage extra + config),
`bench/run.py` (Editor API), tests ported: `test_undo`, `test_files`, `test_phase1`,
`test_search`, `test_tokenizer` (+ multi-line), `test_smoke_pty` (+ resize test, MARK),
`conftest.py` (fixtures removed), conformance `editing.toml`/`motions.toml` (updated cases).

---

## 8. Useful commands

```bash
uv run --extra dev pytest -q --ignore=tests/test_smoke_pty.py      # fast (~3 s)
uv run --extra dev pytest -q tests/test_conformance.py
uv run --extra dev coverage run -m pytest -q --ignore=tests/test_smoke_pty.py && uv run --extra dev coverage report
uv run --extra dev python bench/run.py --label <label>              # minutes; writes bench/results/<date>-<label>.md
uv run void somefile.py                                             # run the editor
```

Quick perf check (replace-all regression):
```bash
uv run --extra dev python - <<'EOF'
import os, tempfile, time; os.environ["HOME"] = tempfile.mkdtemp()
from void.headless import make_editor, feed
ed = make_editor([f"lorem ipsum foo dolor {i} foo" for i in range(1_000_000)])
t = time.perf_counter(); feed(ed, "/foo/bar/g<CR>"); print("replace", time.perf_counter() - t)
t = time.perf_counter(); feed(ed, "u"); print("undo", time.perf_counter() - t)
EOF
```

Probe behaviour for new conformance cases:
```python
import os, tempfile; os.environ["HOME"] = tempfile.mkdtemp()
from void.headless import run_keys
r = run_keys("foo |bar", "dw"); print(r.text(), r.mode, r.modified)
```

---

## 9. Context files outside the repo

- Master plan (full detail of every phase, decisions D3–D10, brainstorm,
  sources): `~/.claude/plans/zesty-greeting-minsky-of-2fd01ea9-fa1d-4b6b-8d71-0404fcfcc5aa.md`
- Memory (auto-loaded): `~/.claude/projects/-home-crybash-crybash-pythonprojects-Void/memory/`
  - `void-master-plan.md`: phases, gates, owner rules
  - `void-progress.md`: resume point, **update it when you finish a step**

Decisions still open for the owner: G3, G4 (later), D4 (agent freedom;
recommend "write and review"), D5 (agent after Nim; recommended), D8 (undo
persistence; recommend yes), D9 (regex flavour; recommend Python-style), D10
(`:w` with pending agent hunks; recommend ask), clipboard default, unique
features pick, Nim version (recommend 2.2.x; installed is 2.0.8, outdated).

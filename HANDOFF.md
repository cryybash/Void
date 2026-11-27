# HANDOFF — Void editor rework (start of P4)

Written 2026-11-26 at the end of the session that **finished P3**. Read this,
then `CLAUDE.md`, then start at **§2 "Do this next"**. History of P0–P3 is in
`CHANGELOG.md` (P3 is the `v0.3.0b1` section).

---

## 1. Where things stand

Phases P0–P9 (plan file in §9). **P0, P1, P2, P3 done.** Package version is
`0.3.0b1` (beta), committed and tagged **`v0.3.0-beta.1`** (not pushed). The
owner commits, tags and pushes only when asked.

Verify in a minute:

```bash
cd /home/crybash/crybash/pythonprojects/Void
uv run --extra dev pytest -q                                                 # 907 passed (~40 s)
uv run --extra dev python -m void --headless-test tests/conformance/*.toml   # 556 passed, 0 failed
uv run --extra dev python tests/vim_oracle.py tests/conformance/*.toml       # 525 agree, 0 differ, 31 skipped
```

### P3 in one paragraph (details: CHANGELOG)
Vim fundamentals, all checked against Vim 9.2: f/t/;/, % N%, a A I gI C D s S
X Y r J gJ ~, counted p, Vim-correct normal-mode cursor and undo cursor, all
text objects, `*` `#` `g*` `g#`, `.` for visual ops, registers + clipboard
(off by default), crash journal (**on by default**, owner decision this
session), persistent undo (opt-in), **external-change detection**
(`autoread`, focus events, timer, `:e` `:e!` `:w!` `:checktime`), **regex
search** (Python `re` + `\<` `\>` `\c` `\C`, `?`, incsearch, ignorecase /
smartcase), **`:s` with ranges and flags**, ex ranges for `d y > <`, `:` from
visual, `d/pat` (operator + search), **user keybinds** from `config.toml`
(`[keys.normal]` etc., `ex:` kind, `nop`, insert `jk` mappings, bindable
`command:write`...). Docs: `void/config/keybinds.md` (full reference, a test
keeps it complete), README, default config template.

---

## 2. Do this next

The owner's standing instruction: work continuously, test each step, move on;
an explicit yes is needed only at gates G3 and G4.

1. **Done 2026-11-26 (owner said yes):** Nim **2.2.14** installed and selected
   with choosenim (`~/.nimble/bin/nim`; 2.0.8 and 2.2.8 toolchains still in
   `~/.choosenim`; Arch's `nim` is 2.4.2, too new). P3 committed and tagged
   **`v0.3.0-beta.1`** (not pushed).
   **Agent backend changed: llama.cpp, not Ollama.** Default model
   `Abiray/Qwen3.6-35B-A3B-heretic-Q4_K_M-GGUF:Q4_K_M` (35B MoE, A3B, fits in
   the 16 GB GPU). **HANDS OFF:** the owner is running their own tests on
   llama.cpp with the GPU maxed out. Do not start, stop, configure, query,
   download for, or benchmark llama.cpp or any model, and don't run any GPU
   work, until the owner explicitly says go. They will set it up with us soon.
2. **P4 Nim spike** (throwaway code under `spike/`, plan §Phase 4): minimal
   persistent rope + changeset with mapping; leaf-size benchmarks vs moe's rope,
   a piece table and the Python app on the `bench/` suite; ORC threading check
   (`--mm:atomicArc` or copy-before-handoff); terminal layer prototype (raw
   mode, input parser incl. bracketed paste + focus events, cell-grid diff
   renderer, truecolor/undercurl) vs illwill / Celina; check `parsetoml` reads
   the current config (including `[keys.*]` tables).
3. **P4 agent-eval harness** (Python dev tool, not shipped, `tools/agent_eval/`
   or similar): ~30 realistic edit tasks from this repo; formats `str_replace`
   tool call, search/replace blocks, whole-function, whole-file; measure
   valid-edit rate, correctness, latency, tokens/s at context 8k/16k/32k,
   thinking on/off. Talks only to a local llama.cpp server (its
   OpenAI-compatible / native HTTP API on localhost; privacy rule). Build and
   test it against a fake server; **real runs only after the owner's go**.
4. Report with numbers → **gate G3** (rope go/no-go + parameters). G2 is
   already decided (full Nim rewrite); don't reopen it.

### Workflow for new Vim behaviour (used for all P3 cases)
1. Write a scratch spec in the session scratchpad: `CASES = [(name, before, keys), ...]`.
2. `uv run --extra dev python tests/vim_casegen.py SPEC.py` → prints where Void
   differs from Vim. Fix Void until 0 differ (or tag an oracle artifact).
3. `... vim_casegen.py SPEC.py tests/conformance/NEW.toml`, then run pytest
   and `tests/vim_oracle.py` over all files.

Oracle artifacts (tag the case `vim = "reason"` and set `after` by hand):
- A Vim beep (failed command) flushes the remaining typed keys.
- The oracle runs Vim in `-es` (Ex) mode: `:99` past the end is E16 there
  (interactive Vim goes to the last line), and **`:s///c` prompts differently**
  (check confirm behaviour in a real Vim in a pty; a snippet that does this is
  easy: spawn `vim -u NONE` on a pty, send keys, `:call writefile(...)`).
- Vim can't start with the cursor past the end of a line; use `a`/`A`.
- Vim drops an untouched autoindent on leaving insert; type something after `<CR>`.
- In key strings write `<lt>` for a literal `<` before a word (`\<lt>foo\>`).
- Void-only behaviour: `/find/repl/g` prompt, auto-pairs, literal `<Tab>`,
  smart indent after `:`, backspace by indent level, `<Resize>`, **Python regex
  syntax** (`+ | ( ) {}` are special; Vim needs `\+` etc.).

---

## 3. Decisions in force (owner-approved)

- **Privacy first (applies to every project).** No telemetry or unrequested
  network calls (P7 agent = local llama.cpp server). All stored user state goes through
  `void.core.state.write_private` / `ensure_private_dir` (0700/0600), is capped
  and cleaned up, and skips sensitive paths. Anything that keeps extra copies of
  user text on disk is opt-in, **except the crash journal** (below). Test every
  privacy behaviour (`tests/test_privacy.py`).
- **Crash journal ON by default (2026-11-26, owner accepted the recommendation).**
  `swap_journal = true`; owner-only, deleted on save / tab close / normal exit,
  never for `sensitive_paths`, compacted past `swap_max_mb`, leftovers deleted
  after `swap_max_age_days`. The journal header stores the file's stat
  signature (`"disk"`), not a text hash (cheaper; older `"base"` journals still
  recover).
- **D9 regex flavour: Python `re`** (the recommendation; nim-regex follows the
  same syntax) plus Vim's `\<` `\>` `\c` `\C`. Recorded as decided while
  finishing P3 under "go ahead and finish P3"; mention it to the owner.
- **Clipboard: default OFF, like Vim/Neovim.** `"+`/`"*` registers;
  `clipboard = "off" | "yank" | "all"`; OSC 52 only with `osc52 = true` (copy
  only); no auto-sync from sensitive paths.
- **`sensitive_paths`** (`void.core.state.is_sensitive`): clipboard auto-sync,
  swap journal, persistent undo and the P7 agent context must skip them.
- **User keybind schema** (implemented): `[keys.normal|visual|insert]`,
  values `motion:` `operator:` `command:` `textobject:` `ex:` or `nop`.
- **D8: persistent undo opt-in**, off by default.
- **G2: full Nim rewrite.** Don't reopen it.
- **Versioning**: beta after P3 (now `0.3.0b1`), 1.0 at G4.

- **Nim 2.2.14** (choosenim), **P3 tagged `v0.3.0-beta.1`**, **agent backend
  llama.cpp** with model `Abiray/Qwen3.6-35B-A3B-heretic-Q4_K_M-GGUF:Q4_K_M`
  (all owner, 2026-11-26). D9 was told to the owner.

Still open for the owner: when llama.cpp is free for Void; extra models for
the eval; G3, G4 (later); D4 agent freedom (rec. write-and-review);
D5 agent after Nim (rec.); D10 `:w` with pending agent hunks (rec. ask);
unique-feature picks (rec. #1, #2, #3, #13, #16 in the plan); keep `uv.lock`?

---

## 4. Owner rules

- **Never commit or push unless asked.** (If asked: end messages with
  `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`.)
- **Never touch the backups**: tag `python-baseline-v0.2.0` (fa7bbcb), branch
  `python-legacy`, `dist/baseline/`. No rewriting history or force-pushing.
- Explicit yes needed only at **G3** and **G4**.
- **uv** only (`uv run --extra dev ...`). CI: GitHub Actions, Linux, Py 3.11 + 3.14.
- Runtime deps: stdlib only. Dev deps fine (pytest, hypothesis, coverage).
- Every behaviour change gets a test; every Vim behaviour a conformance case,
  checked with the Vim oracle.
- Agent model default (P7): `hf.co/OBLITERATUS/Gemma-4-12B-OBLITERATED:Q8_0`,
  swappable (`:model` picker + `config.toml`).
- Progress reports: what was done, what changed on purpose, what's left.

---

## 5. Architecture (end of P3)

Layering (lower never imports higher): `core` ← `edit` ← `modes` ← `ui`/`app`
(`modes/editor.py` imports `ui.messages` and `ui.input`: known exception;
`modes/search.py` reads `config.settings`).

| File | Role |
|---|---|
| `void/core/document.py` | `Document`, `Edit`, `LineBlock`, `Revision`, `Anchor`, `map_pos`. The API the Nim core must reproduce. |
| `void/core/view.py` | `Cursor` (`pos`, `col_hint`, `set_keep_hint`, `set_to_end`, `restore`, `clamp`), `Viewport`, `Selection`, `View`. |
| `void/core/state.py` | Owner-only state dir/files, `is_sensitive(path)`. |
| `void/core/fileio.py` | Load / atomic save, line endings, encoding, **`file_signature(path)`** (mtime_ns, size, ino, dev). |
| `void/core/swap.py` | Crash journal (`Journal(doc, max_bytes, disk=)`, `saved(disk)`, `recover`, `check_existing`, `cleanup`). |
| `void/core/undofile.py` | Persistent undo (opt-in). |
| `void/core/clipboard.py` | `"+`/`"*` providers, OSC 52 hook. |
| `void/edit/motions.py` | `MOTIONS`; `search_next/prev` call `search.ensure(doc)`; `*`/`#` build `\<word\>` via `search.literal`. |
| `void/edit/textobjects.py` | `TEXT_OBJECTS` (Vim algorithm port). |
| `void/edit/operators.py` | `Region`, `region_from_*`, `Registers`, operators, `put`. |
| `void/modes/keymap.py` | `parse_keys`, `Keymap` trie (`bind`, **`unbind`**, `lookup`), tables. |
| `void/modes/search.py` | **Rewritten.** `compile_pattern`, `literal_pattern`, `make_template`, `split_unescaped`, `PatternError`; `SearchState` (`set_query`, `find_all(doc, query, rows, first_only, smart)`, `ensure`, `line_spans`, `find_next` (lazy, incsearch), `substitute(... rows, every, count_only)`, `start_confirm`, confirm steps; plain-text fast paths via `str.find`/`str.replace`). |
| `void/modes/excmd.py` | **New.** `parse_range(cmd, doc, row, marks) -> (first, last, rest, ranged)`, `ExError`. |
| `void/modes/editor.py` | `Tab` (`.disk` signature), `Editor`: external changes (`check_external`, `reload_tab`, `file_prompt`), search prompt (`_open_search`, `_incsearch`, `_run_search`, `_operator_search`), `run_command` (ranges → `_substitute` / `_ranged_command`), `apply_user_keys`, `_EX_COMMANDS`, `COMMANDS`. |
| `void/ui/input.py` | `read_key`, bracketed paste, **focus events** (`FOCUS_IN/OUT`, also ncurses `kxIN`/`kxOUT`). |
| `void/ui/eventloop.py` | `set_timer(name, delay, keep=False)` (`keep` for periodic checks). |
| `void/ui/display.py` | `draw_search_highlights` draws only visible lines (preview pattern while typing). |
| `void/app.py` | Main loop: `filecheck` timer, focus keys never clear messages, `?` prompt prefix. |

### Key flow additions in P3 (late)
- `handle_key`: focus keys → `check_external()`; then pager; then
  `file_prompt` (`l`/`k`); then the usual routing. Search mode records keys
  while an operator waits for `d/pat<CR>` (`_search_op`).
- `check_external` runs only in normal mode with nothing pending; reload is
  one undo step (`origin="reload"`) touching only differing lines.
- Insert mode: `_ins_seq` / `_ins_start` hold a possible multi-key mapping
  (`jk`): the first key is typed, then removed if the mapping completes.

### Conformance case format
Unchanged (see `tests/conformance/*.toml`). Files: editing, motions, find,
commands, grammar, search, search_word, undo, visual, visual_repeat,
textobjects, registers, **regex** (new: regex search, `?`, `:s`, ranges).

---

## 6. Known gaps (not blockers)

1. Large files: open 100 MB is 2.9× Vim, RSS 321 MB vs 139 MB (list-of-str;
   fixed by the Nim rope in P5). Regex find-all on 1M lines is ~3.3× Vim.
2. Text objects in visual mode with a selection bigger than one char: quotes,
   sentences, tags re-select from the cursor instead of growing.
3. Not done from Vim: `".` register, visual `p` (replace selection), search
   offsets (`/foo/e`), multi-line regex matches, `\r` in `:s` replacements
   (Void uses Python's `\n`), `:g`, `&`/`g&`, search/command history, `gv`.
4. "Keep yours" after an outside change + a crash: the journal's base is the
   old file, so `:recover` refuses (same as before; a snapshot would fix it).
5. `modes/editor.py` imports from `ui` (messages, input); `InlineTerminal(window)`
   takes an unused argument.
6. Pyright shows Optional-access warnings and stale "import could not be
   resolved" for new modules; the tests are the truth.

---

## 7. Gotchas

- **Never write Python through an unquoted bash heredoc** (`<<EOF`): backticks
  run as shell commands. Use the Write tool or `<<'EOF'`.
- Scratch scripts must set `os.environ["HOME"] = tempfile.mkdtemp()` before
  importing `void`. `tests/conftest.py` does this for pytest.
- `headless.make_editor(lines, row, col)` takes a **list** of lines; use
  `split_cursor(text)` for `"fo|o"` strings.
- `settings` is a module-level dict; tests monkeypatch its items
  (`settings["keys"]` for keybind tests).
- The crash journal is on by default now: tests that assert "nothing written
  to the state dir" must look at the specific subdirectory.
- HUD's 1 s clock can mask event-loop bugs; `show_hud = false` when testing wake-ups.
- pty smoke tests are ~30 s of the 40 s run; fast loop:
  `--ignore=tests/test_smoke_pty.py` (~3 s). pty test chunks may be callables
  (run between keys, e.g. to change a file behind the editor's back).
- `FakeScreen` raises `KeysExhausted` when keys run out.
- TOML cases may use single-quoted literals; regex edits of case files must
  handle both quote styles.
- The bench overwrites the results file for the same date + label; the
  keystroke row now warms up 20 keys first (the first frame pays a one-time
  GC pass, which made the cold number look like a 2× regression).

---

## 8. Useful commands

```bash
uv run --extra dev pytest -q --ignore=tests/test_smoke_pty.py      # fast (~3 s)
uv run --extra dev python -m void --headless-test tests/conformance/*.toml
uv run --extra dev python tests/vim_oracle.py tests/conformance/*.toml [-v]
uv run --extra dev python tests/vim_casegen.py SPEC.py [OUT.toml]
uv run --extra dev coverage run -m pytest -q --ignore=tests/test_smoke_pty.py && uv run --extra dev coverage report
uv run --extra dev python bench/run.py --label <label>              # ~5 min
uv run void somefile.py
```

---

## 9. Context outside the repo

- Master plan: `~/.claude/plans/zesty-greeting-minsky-of-2fd01ea9-fa1d-4b6b-8d71-0404fcfcc5aa.md`
- Global owner rules: `~/.claude/CLAUDE.md` (privacy first).
- Memory: `~/.claude/projects/-home-crybash-crybash-pythonprojects-Void/memory/`
  (`void-progress.md` = resume point; `privacy-first.md`; `void-master-plan.md`).

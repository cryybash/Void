# HANDOFF — Void editor rework (P6 nearly done: the Nim build has everything the Python build has; G4 next; see §2)

Written 2026-11-26 at the end of session 6 (P4 Nim spike + agent-eval harness);
§2.3 updated each session since (latest: session 13, 2026-11-27, milestone 9 +
P5 wrap-up: **P5 is done**; session 14, 2026-11-27: P5 committed + pushed
(`61c3121`), Arwen agent host + protocol built (committed in session 15); **session 15,
2026-11-27: P6 started — the Nim front end runs, Arwen's panel with
accept/reject review and voice keys works end to end, protocol v2, Arwen's
side wired in her repo with the owner's OK; committed at the owner's request
in both repos (Void: "P6 (part 1)", the commit after 61c3121; Arwen:
`35795bb feat(void)`, after a59cd4a); **both pushed** at the owner's
request (2026-11-27; Arwen's push also published her 34 earlier local
commits to her private repo)**); **session 16, 2026-11-27: P6 part 2 —
crash journal, persistent undo, clipboard, Ctrl-T shell, Ctrl-F finder,
mouse, HUD, splash, `[colors]`, editor bench, packaging; `void` in the shell
now runs the Nim build; then (owner's request) **review mode locks the screen**
(A Y r R S Q + clickable buttons, the ga/gr/gA/gR/]h/[h keys are gone) and
**after a rejection Arwen asks why** instead of rewriting (Void's `note` in
the `buffer/propose` reply + an owner-approved edit to her `void_bridge.py`).**
**Session 17, 2026-11-27: code audit of P6 part 2 (9 fixes, each tested),
complete docs (`docs/`, CONTRIBUTING, SECURITY, CODE_OF_CONDUCT, GitHub
templates), LICENSE.txt = plain Apache 2.0 + `NOTICE`; sessions 16 + 17
committed and pushed in both repos at the owner's request (Arwen: the
bridge change, and separately the owner's own voice + "Evenstar" REPL work,
which another Claude session made).**
**Session 19, 2026-12-01: bring your own model (owner's request).** Void
ships no model and never picks one; the model is Arwen's. `:arwen model
[NAME]` types her own `/model` without leaving the editor. An **empty model
name** from her is a normal state, not an error: the panel title says
`· no model`, the status line says it once, she gets no buffer text, and the
mirror resumes by itself when a model appears. `docs/agent-protocol.md`
defines it. Arwen's side: `llm.model_available()`, no startup exit when
Ollama or the model is missing, one clear turn refusal, and the Void bridge
reports `{"name": "", "local": false}`. Her repo is now public with a clean
history, Apache-2.0, and rewritten README/SETUP/DEVELOPMENT/SECURITY.
**Session 18, 2026-11-28: Arwen can drive the editor (owner's request) —
`editor/open`, `editor/tab`, `editor/save`, `editor/term`, `void/state`
tabs/panes; `:tabnew`; her side (approved, additive) has the matching tools
and `run_file`/`cwd`; no-buffer requests are refused instead of waiting.
See CHANGELOG.md "Arwen drives the editor".**
**Read this file top to bottom, then `CLAUDE.md`, then start at §2.** History
is in `CHANGELOG.md`; the P4 numbers and reasoning are in `spike/REPORT.md`.

---

## 0. Thirty-second summary

- Void is a Vim-style terminal editor. Today it is Python + curses (`void/`), a
  working beta (`0.3.0b1`). It is being rewritten in **Nim** in phases P0–P9
  (plan in §9).
- **P0–P3 done** (tagged and pushed `v0.3.0-beta.1`). **P4 done except the
  real model runs**: the Nim spike proved the buffer design, and the
  agent-eval harness is built but not run.
- **Gate G3 = YES (owner, 2026-11-26):** build the Nim core (P5) on the
  persistent B-tree rope with changesets. **P5 is done** (session 13): the
  `voidcore/` package passes all 558 conformance cases through its own
  editor layer and every differential test against Python. Committed and
  pushed (`61c3121`, 2026-11-27).
- **The agent is Arwen** (owner, 2026-11-27): the owner's own local coding
  agent. One Arwen, two front doors: Void runs her real REPL in a PTY panel
  and adds the editor over a socketpair on her fd 3 (protocol v2,
  `docs/agent-protocol.md`). Her edits are hunks the user accepts/rejects.
  **Her repo (`~/crybash/agents`)**: the owner approved small additive edits
  (session 15): `void_bridge.py`, hooks in `tools.py`/`arwen.py`, a new test
  file, one bug fix (the wake word); committed and pushed there at the
  owner's request. Session 16 (owner approved): `void_bridge.py` `_describe`
  asks-after-reject text + `ASK_AFTER_REJECT`, one test in
  `tests/test_void_bridge.py`; committed and pushed in session 17 (the
  owner said "you can touch arwen" and asked for both repos to be
  committed and pushed). Another Claude session works on her REPL
  (`arwen_ui.py`); ask before further changes to her files.
- **P6 is in progress** (§2): `voidcore/src/voidui/` + `src/voidapp.nim`,
  binary `voidcore/bin/void` (`nimble app`).
- The P4 commit (`22ce1e9`) is pushed to `origin/main` (owner asked, 2026-11-26).

Verify the tree in about a minute:

```bash
cd ~/crybash/pythonprojects/Void
uv run --extra dev pytest -q                                                 # 1161 passed, 3 skipped (~109 s)
uv run --extra dev python -m void --headless-test tests/conformance/*.toml   # 558 passed, 0 failed
uv run --extra dev python tests/vim_oracle.py tests/conformance/*.toml       # 527 agree, 0 differ, 31 skipped
nim --version                                                                # 2.2.14 (choosenim)
cd voidcore && nimble test        # 296 Nim tests + 558 conformance cases, x 2 node sizes (~1 min)
cd voidcore && nimble app && bin/void somefile.py    # the Nim build (P6)
cd ~/crybash/agents && venv/bin/python -m unittest discover tests   # Arwen: 251 OK
cd spike/rope && nim c -r --hints:off -d:LeafMax=16 -d:MaxKids=4 test_rope.nim   # 9 OK
```

---

## 1. Where things stand

| Phase | State |
|---|---|
| P0 safety net, P1 bug fixes, P2 restructure, P3 Vim fundamentals | done, tag `v0.3.0-beta.1` (pushed) |
| P4 Nim spike | **done**: `spike/` + `spike/REPORT.md`; G3 = yes |
| P4 agent-eval harness | **built, tested against a fake server, never run** (`tools/agent_eval/`) |
| P5 Nim core library `voidcore` | **done**, commit `61c3121` (pushed) |
| Agent host (Arwen) | **committed** (session 15): `agent.nim` (protocol v2, review) + 25 tests |
| P6 Nim front end + switch-over | **in progress**, part 1 pushed (2e03e64) (§2); gate G4 needs the owner's yes |
| P7 agent = Arwen in Void | **working end to end** (panel, review, voice keys); her side: `void_bridge.py` |
| P8 IDE features + Python scripting, P9 unique features + benchmark | later |

Versions: Python package `0.3.0b1`; 1.0 when the Nim build becomes the main
editor (G4). Nim **2.2.14** via choosenim (`~/.nimble/bin/nim`). Arch's
`nim` package is 2.4.2: do not use it (2.4.x had ARC/ORC destructor
regressions; the plan pins 2.2.x).

---

## 2. NOW: P6, the Nim front end (session 16 status)

**Resume here.** Sessions 15–17 are committed and pushed (session 17: the
audit fixes and the docs, CHANGELOG.md top section). Commit/push new work
only when the owner asks.

### 2.0 What exists
- `voidcore/src/voidapp.nim` -> `voidcore/bin/void` (`cd voidcore && nimble app`):
  `void [FILE...]`, `--version`, `--help`.
- `voidcore/src/voidui/`: `term.nim` (raw mode, input parser -> editor key
  strings / child key bytes, grid, diff renderer, 256/16 fallback),
  `vt.nim` (VT emulator for programs in a pane), `pty.nim` (spawn with the
  agent socket on fd 3), `config.nim` (parsetoml; `Settings`, `[agent]`),
  `state.nim` (0700/0600, recent files), `files.nim` (file/tab ex commands,
  external changes), `theme.nim`, `draw.nim` (the frame; `Decor` = virtual
  lines + row styles + gutter marks), `panel.nim` (Arwen's panel, review
  keys, `:arwen`), `app.nim` (poll loop, layout, key routing).
- Keys: **Ctrl-A** = start Arwen / move the focus editor <-> her panel
  (everything else goes to her while she has it; Shift-PageUp/Down and the
  wheel scroll her history); **review mode** (her proposals lock the screen: A accept all, Y accept, r reject, R reject all, S skip, Q quit, or click the bar's buttons); **F9** in the
  editor = her push-to-talk. Ex: `:arwen [TEXT|hide|show|stop|restart|ptt|voice|wake|mute]`,
  `:accept[!]`, `:reject[!]`, `:hunks`.
- Config (`~/.config/void/config.toml`, shared with Python):
  `[agent] enabled command args allow_remote keys ex max_sync_bytes review
  save_accepted panel ("right"/"bottom") panel_size`, `theme = "void"|"void-light"`.
- Tests: `voidcore/tests/t_term.nim`, `t_ui.nim`, `t_agent.nim` (review
  suite), `tests/screen_cli.nim` (replays output through the VT, prints the
  screen); `tests/test_voidnim_pty.py` + `tests/agent_fixtures/fake_agent.py`.
- Session 16 added: `journal.nim` (crash journal, `:recover`/`:discard`,
  same format + names as Python), `undofile.nim` (persistent undo, opt-in),
  `../voidcore/sha256.nim`, `clipboard.nim` (`Registers.clipboard` hook,
  OSC 52 via `osc52Writer`), `termpane.nim` (Ctrl-T shell, `:term`),
  `finder.nim` (Ctrl-F, `/` fuzzy), `hud.nim` (HUD + splash); mouse clicks
  and wheel in `app.nim`; `[colors]` in `config.nim`/`theme.nim`;
  `Document.restoreHistory`; review mode (`panel.nim` `reviewKey`,
  `currentHunk`, `showHunk`; `app.nim` `updateReview`, `reviewEvent`,
  `drawReviewBar`; `agent.nim` `AfterRejectNote` -> `note`). Tests `t_journal`, `t_clipboard`, `t_panes`,
  `tests/journal_cli.nim` + `tests/test_voidcore_journal.py` (cross-build).
  Checklist for G4: `docs/g4-parity.md`. Bench: `bench/editors.py`.
  Packaging: `nimble dist`, `packaging/arch/PKGBUILD`.
- Session 18 added: `editor/open`/`editor/tab`/`editor/save`/`editor/term` in
  `agent.nim` (`openNewHook`, `saveAsHook`, `closeHook`, `termHook`,
  `paneHook`), `files.nim` `openFileNew`/`saveAs`/`closeTabAt` and `:tabnew`,
  `panel.nim` hook wiring, `app.nim` `termAction` + `panes` in `void/state`;
  `void_bridge.py` editor methods + context, `tools.py` `add_void_tools()`
  + `run_file` + `cwd`; her tests. Protocol: `docs/agent-protocol.md`
  "editor/open … editor/term".
- The shell command `void` = symlink `~/.local/bin/void` -> `voidcore/bin/void`
  (rebuild with `nimble app`); `void-py` runs the Python editor.

### 2.1 Next steps (P6, in this order unless the owner says otherwise)
1. Run it for real with the owner: `void file` (the Nim build), Ctrl-A
   starts the real Arwen (loads her voice, uses Ollama). **Don't start the
   real Arwen unasked** (it can speak out loud and uses the GPU); the fake
   agent and her real bridge without a model are what the tests use.
2. Commits are done (sessions 16 + 17 pushed in both repos). Ask the owner
   about **G4**
   (`docs/g4-parity.md`: what is the same, better, not ported). Open small
   choices for them: port the splash's letter-rain animation or drop it;
   `[colors]` name (not `[theme.colors]`: `theme` is a string key).
3. After G4 (owner's yes): make the Nim build the packaged default
   (pyproject entry point / README / CI release job), version 1.0, then P8
   (IDE features + Python scripting layer).
4. Perf follow-ups if wanted: see the bench results (`bench/results/*-editors.md`).

### 2.2 Design notes worth keeping
- **Review mode** (owner, session 16): when any of her changes wait, the
  app locks as soon as the editor is idle (never mid-insert; the proposal
  itself already waits for that). While locked only `A` (accept all), `Y`
  (accept the current hunk), `r` (reject it), `R` (reject all), `S` (skip to
  the next, wrapping), `Q` (close the review, rejecting the rest) and the
  same buttons on row 0 (`reviewButtons`; short labels on narrow screens)
  do anything; the wheel and PageUp/PageDown only scroll so the change can
  be read; every other key shows the help, every other click is ignored,
  Ctrl-A/Ctrl-T/Ctrl-F included; panes lose the focus. The "current" hunk is
  the one at the cursor (`hunkAt`), so what is highlighted is what Y/r act
  on. The lock lifts when nothing is pending. `:accept[!]` `:reject[!]`
  `:hunks` still exist as ex commands.
- **After a rejection she asks** (owner, session 16): any reply with a
  rejected/stale hunk or a closed buffer carries `note` =
  `agent.AfterRejectNote` ("stop, don't write code, ask why and what they
  want instead, wait"); her bridge puts it in the tool result verbatim
  (fallback text `ASK_AFTER_REJECT` in `void_bridge.py`). Change the wording
  on Void's side.
- Review hunks never change the buffer until accepted. `:w` writes the
  buffer as it is (D10 settled). Save after review only if the user had no
  unsaved changes when the proposal came.
- Proposals for a file that isn't open wait until the editor is idle, then
  open it (`openHook` -> `Files.openFile`); `onProposal` jumps to the first
  hunk when idle.
- Her `edit_file` blocks until the user decides (that is the review); Ctrl-C
  in her panel interrupts it like any tool.
- The bridge withholds nothing itself: Void decides access (sensitive paths,
  model locality); the bridge reports the model honestly (Ollama = local,
  9router = not).

## 2-old. P5, the Nim core library (done; kept for reference)

### 2.1 Goal (plan §Phase 5)
A `voidcore` Nim package with **no UI and no I/O beyond file load/save**,
reproducing the Python `Document` contract exactly. Contents:
- persistent B-tree rope with summaries;
- changesets, mapping and composition;
- undo tree with origins, groups and `savedRev`;
- anchors with bias;
- file-format detection and round-trip (line endings, BOM, final newline,
  latin-1 fallback);
- grapheme and display width (`unicodedb`);
- motions and text objects over the rope;
- search/replace (`nim-regex`);
- stateful incremental tokenizer/highlighter;
- the fuzzy matcher;
- a Myers/patience diff.

**Excludes:** UI, config, plugins. Cut if needed: UTF-16 summaries
(compute on demand), highlighters other than Python.

### 2.2 Parameters fixed by G3 (from `spike/REPORT.md`; don't re-litigate)
- **Leaves ≤ 999 bytes, 16 children per node, `--mm:orc`, Nim's own
  allocator.** 999 packs 4 leaf strings per 4 KB allocator page; 1024 and
  2048 waste 30–100% (measured: RSS 120 MB vs 151 / 212 MB for a 100 MB file).
- Nodes are immutable and `{.acyclic.}`; edits path-copy; leaves never split
  a code point; all leaves at one depth; joins repair the seam; a fast path
  edits inside one leaf.
- **Undo history stores changesets + inverses (~420 B/step), not root
  snapshots (~2 KB/step).** Take snapshots on demand (agent, background
  parse, maybe the last few revisions). Undo = apply the inverse.
- **Single-threaded core.** Other threads get either a `SnapshotReader`
  whose procs use only `{.cursor.}` locals over a pinned root (keep a TSan
  test for it in CI; see `spike/threads/thread_check.nim`), or a plain copy
  of the text. Ordinary ref-copying code reading a snapshot from another
  thread **races** under ORC (TSan: 57 races + SIGSEGV). `atomicArc` is the
  fallback (+65% on typing, cycle collector off globally).
- Hot read paths (`charToByte`, `lineToByte`, …) use `{.cursor.}` locals.
- Changesets: retain/delete/insert over **code points**. Inserted text goes
  in one buffer per changeset. Apply per edit for ≤ 64 ops, else one linear
  rebuild (`:%s`). `mapPos` bias rule: at a pure insertion point left stays
  before and right goes after; the **end of a replaced range always goes
  after the new text**. `mapSorted` maps many anchors in one pass.

### 2.3 Suggested milestones (each: tests green + bench vs targets)

**Status (session 13, 2026-11-27): milestones 1–9 and the wrap-up done,
uncommitted.** `voidcore/` builds; `cd voidcore && nimble test` (173 tests +
the conformance suite, x 2 node sizes, ~1 min), `nimble conformance` and
`nimble sanitize` pass; CI job `voidcore` (not yet run on GitHub) also runs
the nine differential tests (doc, fileio, width, motions, search, syntax,
fuzzy, diff, editor). Bench: `nim c -d:release
-o:bench/bench bench/bench.nim` then `bench/bench <case>
../bench/.data/<file>` (Document cases: `docedits doctyping docsubst
dochistory`; `search subst`; `syntax <file.py>`, `fuzzy`, `diff <file>`);
numbers in CHANGELOG.md.
- Milestone 3: `src/voidcore/document.nim` (+ `fileformat.nim`); the
  module header lists the four API differences Nim forces (explicit
  `dropAnchor`, listener ids, per-document revision ids, undo tree linked
  by id via `d.parent/children/redoChild`, no ref cycles).
- Milestone 4: `tests/test_voidcore_doc.py` (repo root) drives
  `voidcore/tests/doc_cli.nim` against the Python Document.
- Milestone 5: `src/voidcore/fileio.nim` (`loadFile`, `loadBytes`,
  `saveFile`, `encodeText`, `fileSignature`, `openDocument`, `save`);
  `tests/t_fileio.nim`; `tests/test_voidcore_fileio.py` (repo root) drives
  `voidcore/tests/fileio_cli.nim` (built with `-d:LoadBlock=5` and tiny
  nodes) against `void/core/fileio.py`. Bench cases `open`, `save`: open
  100 MB 85–92 ms (Vim 92), RSS 128 MB. Fixed in Python too: BOM + invalid
  UTF-8 crashed `load_file`; now latin-1.
- Not done from milestone 2: a `SnapshotReader` (+ TSan test) — do it when
  the first background reader appears.
- Milestone 6: `src/voidcore/{textwidth,chars,motions,textobjects}.nim`;
  `tests/t_textwidth.nim`, `tests/t_motions.nim`; differential
  `tests/test_voidcore_width.py` (drives `voidcore/tests/width_cli.nim`) and
  `tests/test_voidcore_motions.py` (drives `voidcore/tests/motions_cli.nim`).
  Exact all-code-point checks run only on Python 3.14 (Unicode 16.0, same
  as unicodedb); the project venv is 3.12, so run them with
  `UV_PROJECT_ENVIRONMENT=<scratch dir> uv run --python 3.14 --extra dev pytest ...`
  (don't pass `--python 3.14` without it: uv rebuilds `.venv`). Bench cases
  `motions`, `textobjects`, `width`; numbers in CHANGELOG.md.
  Perf follow-ups if they ever
  matter: `is` worst case 1.5 s on a 1M-line file with no sentence end
  (per-char cost in `findsent`); `i(` outside parens scans to the file top
  like Vim (3 ms/key on 47k lines); `it` joins the whole text like Python.
- Milestone 7: `src/voidcore/search.nim` (patterns, `SearchState`,
  substitute, confirm) + the search motions in `motions.nim`
  (`MotionContext.search`); `tests/t_search.nim`; differential
  `tests/test_voidcore_search.py` (drives `voidcore/tests/search_cli.nim`).
  The module header lists the nim-regex gaps; CHANGELOG.md has the parity
  work, the design (exact + ASCII-fast regex pair, line-break-free
  translation so whole-document search runs over 64 KB chunks) and numbers
  (find 40 ms, regex 216 ms, `:%s` 164 ms on 1M lines). Python fix:
  `start_confirm` let `IndexError` escape for `\g<unknown>`.
  Possible follow-up: `:%s` spends most of its time allocating the
  `LineBlock`'s 2M line strings; a packed block format would help if needed.
- Milestone 8 (session 12): `src/voidcore/syntax.nim` (all five
  languages, `Highlighter` with a sync window), `fuzzy.nim` (new: exact
  DP alignment, fzf-style scores), `diff.nim` (new: Myers + patience,
  `unifiedDiff` = difflib's format); `Rope.addLine` (one-descent line
  fetch). Tests `t_syntax/t_fuzzy/t_diff.nim`; differential
  `tests/test_voidcore_syntax.py` (vs `void/ui/syntax.py`),
  `test_voidcore_fuzzy.py` (vs a brute-force oracle: Python has no fuzzy
  matcher), `test_voidcore_diff.py` (LCS minimality, difflib format).
  Python fixes: the f-string lexer hung on `f"a\` at end of line; far
  jumps resynced 1000 lines per visible row (~180 ms per key at row 500k).
  Follow-ups if they matter: a one-letter fuzzy query on 200k paths is
  88 ms (mostly the sort: narrow the previous hits incrementally in the
  picker); diffing 1M lines spends most of its 196 ms interning strings.
- Milestone 9 (session 13): decided to **port the mode layer now** (the
  suite exercises all of it and P6 needs exactly this code):
  `src/voidcore/{keymap,view,excmd,operators,editor,headless}.nim`; runner
  `tests/conformance.nim` (own TOML-subset reader, checked against
  tomllib) passes **558/558**; differential `tests/test_voidcore_editor.py`
  (2000 random key sessions + every case vs the Python editor);
  `tests/t_editor.nim`; `bench editor` (~10–14 µs per key incl. a 50-line
  fetch; `:%s` 173 ms). What the editor leaves to P6 is listed at the top of
  `editor.nim`: files/tabs' names/journal/persistent undo/external changes
  (unknown ex commands go to `Editor.exHook`), terminal + finder, the
  clipboard (`Registers.clipboard` hook), paste arrives as `pasteKey`.
  Python fixes: special key after ESC lost in headless runs
  (`FakeScreen.unget_key`); non-ASCII digit crashed counts; ex range
  numbers ASCII-only.
- P5 wrap-up: every §2.4 target holds (numbers in CHANGELOG.md).
  Deferred by plan: `SnapshotReader` + TSan test (first background
  reader), UTF-16 summaries (cut).
**Resume at: ask the owner about committing P5** (they said they would ask
at the end of P5; don't commit unasked), **then start P6** (§2.5).

1. **Package skeleton.** `voidcore/` at the repo root (`voidcore.nimble`,
   `src/voidcore/*.nim`, `tests/`). Pin Nim 2.2.14 in the nimble file. Deps:
   `regex` 0.26.1 and `unicodedb` 0.13.2 (both already in `~/.nimble/pkgs2`);
   `parsetoml` 0.7.2 later, for P6. The plan says `unittest2` (0.2.5
   installed); `std/unittest` is fine if you'd rather add nothing. Add a
   GitHub Actions job (install Nim 2.2.14, run the Nim tests, plus an
   ASan/UBSan debug build).
2. **Rope + changeset, ported from `spike/rope/`** and cleaned up:
   - separate `Rope` (value) from `Node`;
   - add the longest-line summary;
   - add changeset `compose` and `transform`/rebase (P7 needs rebase for
     agent edits made against an older version);
   - combine the three tree descents used by (row, col) → byte into one
     (spike: 0.5 M random inserts/s);
   - keep the property tests (run them at `-d:LeafMax=16 -d:MaxKids=4` too).
3. **`Document` with the exact Python semantics** (`void/core/document.py`
   is the spec; CLAUDE.md "Key design points" lists them):
   - `Edit(start, end, text)` at (row, col) in code points, applied in
     order; each applied edit stores its inverse;
   - `begin()/commit()` nest; empty steps vanish (a no-op never kills redo);
     an identical replacement is not an edit; `begin(join=True)` = undojoin;
   - undo tree with branches, `origin` per revision, `max_undo` pruning by
     re-rooting;
   - `LineBlock` bulk whole-line replacement (one block, listeners get it
     once); anchors and listeners mapped through every edit;
   - `modified` = `rev != savedRev` (an open transaction with edits counts);
   - `cursor_before` / `cursor_after` per revision.
4. **Differential tests:**
   - a small test-only Nim CLI that reads JSON-lines commands on stdin
     (apply / begin / commit / undo / redo / anchors…) and prints state;
   - a Python pytest drives random sessions (hypothesis) against both the
     Nim CLI and `void.core.document.Document` and checks they agree after
     every step.
5. **File I/O parity** with `void/core/fileio.py`: LF/CRLF/mixed, final
   newline, BOM, latin-1 fallback, atomic save keeping mode bits, binary
   sniff, `file_signature`. Streaming load straight into leaves
   (spike `fromFile`).
6. **Width / graphemes** (unicodedb) matching `void/core/textwidth.py`, then
   **motions and text objects** over the rope (`void/edit/motions.py`,
   `textobjects.py` are the spec).
7. **Search / replace with nim-regex.** D9 says patterns are Python `re`
   syntax plus `\<` `\>` `\c` `\C`, so check nim-regex parity with Python
   `re` on the `tests/conformance/regex.toml` patterns and list any gaps.
   Plain-text fast paths as in `void/modes/search.py`.
8. **Tokenizer/highlighter** (stateful per line, like `void/ui/syntax.py`),
   **fuzzy matcher**, **diff**.
9. **A headless Nim driver** that runs `tests/conformance/*.toml` (format in
   CLAUDE.md). The conformance cases exercise normal/insert/visual-mode key
   handling, so the driver needs a minimal mode layer on top of the core:
   either port `modes/keymap.py` + the needed parts of `modes/editor.py`
   now, or run motions/operators directly and leave the full mode layer to
   P6. Decide when you get there; the goal is "the core passes the
   conformance suite".
10. Benchmarks after each milestone against the plan's targets (§2.4).

### 2.4 Targets and the numbers to beat (1M-line / 100 MB files in `bench/.data`)
| | spike (core only) | Python P3 | Vim 9.2 |
|---|---|---|---|
| open 100 MB | 77 ms | 262 ms | 92 ms |
| peak RSS 100 MB | 120 MB | 321 MB | 139 MB |
| 200 edits + 200 undo + 200 redo | 0.3 ms | 9.5 ms | 1.2 ms |
| typing + fetch 50 lines, per key | 21.5 µs | ~52–63 µs (key + frame) | |
| `:%s/foo/bar/g` | 139 ms | 195 ms | 399 ms |
| find all `ipsum` | 46 ms | 314 ms | 135 ms |
| regex `\bip\w+m\b` | 230 ms | 1.25 s | 415 ms |

The real `Document` adds undo bookkeeping, anchors and listeners on top of
the spike, so expect some slowdown, but stay well under Vim.
`spike/rope/run_bench.py` writes a full table; `bench/run.py` runs the
Python app + Vim.

### 2.5 After P5: P6, the Nim front end
P6 wraps `voidcore`'s `Editor` (already the whole mode layer: keys in,
state out, no I/O) in a terminal program. Still to build, from the Python
`ui/` + `app.py` + the file half of `modes/editor.py`: the main loop and
drawing (gutter, status bar, tab bar, selections, search highlights,
syntax colours through `syntax.nim`'s `Highlighter`), file open/save
through `fileio.nim` behind `Editor.exHook` (`:w :e :saveas :wq :x :wa`
...), tabs with file names, the crash journal and persistent undo (both
under `$XDG_STATE_HOME/void/`, 0700/0600, privacy rules in §4), external
change checks, the clipboard tool hook, the inline terminal (Ctrl-T) and
file finder (Ctrl-F, with `fuzzy.nim`), config (parsetoml) and user
keybinds (`keymap.nim` has bind/unbind; port `apply_user_keys`). Keep the
conformance runner green and add pty smoke tests like
`tests/test_smoke_pty.py`. The terminal layer starts from
`spike/term/term.nim`:
- raw mode and an input parser (keys + modifiers, SS3/CSI, kitty `CSI u`,
  bracketed paste, focus, SGR mouse, ESC timeout);
- a cell grid with wide chars, clusters, truecolor and undercurl;
- a diff renderer with synchronized output, about 15 µs per one-cell frame.

**Agent panel (Arwen) is part of P6**: spawn the configured agent command
(`[agent] command = "arwen --void"`, `enabled`, `allow_remote = false`,
`keys`, `ex`, `max_sync_bytes`) as a child in the project root, pipe its
stdout into the event loop (a pipe like the terminal's), write
`AgentHost.outbox` to its stdin, call `flush` after each key and on the
timer. Draw a side/bottom panel from `transcript` (kinds user / text /
thinking / tool / final / error / info), `status`, `busy`; a prompt line
(`:agent <text>` or a key), Esc = `cancel`, `question` → y/N → `answer`.
Agent-edited lines can be marked through the undo origin. If the child dies,
show its stderr tail, never block typing.

Celina (MIT) is the reference for kitty-keyboard and Ghostty quirks; illwill
is too limited. parsetoml reads the config exactly as Python's `tomllib`
does (`spike/toml/`). **G4 (switch-over) needs the owner's explicit yes.**

---

## 3. The agent: Arwen (owner decision, 2026-11-27)

**Owner's requirements for P6 + the Arwen panel (2026-11-27, session 14) —
all built in session 15 (see §2 and CHANGELOG.md):**
1. **Accept/reject (review) mode is required**: Arwen's edits arrive as
   pending hunks the user accepts or rejects, not applied straight. (The
   current `buffer/edit` applies directly as an undo step: extend the protocol
   + `agent.nim` with proposals/hunks, accept/reject per hunk and all.) The
   owner says Arwen "should have all of that built in already": read her code
   (`~/crybash/agents`) to see what review/diff machinery she has, and reuse it.
2. **One Arwen, two front doors**: there is only one Arwen; she runs either in
   her own terminal harness or inside Void ("her text-editor harness"). Void
   is a text editor / coding-harness hybrid. Everything she can do standalone
   she must be able to do in Void (tools, modes, /commands, subagents,
   research, skills, memory, model switching).
3. **A REPL in Void** to talk to her directly (her full chat, slash commands
   included), not only one-shot prompts.
4. **Voice and ears must keep working** (she has full TTS + speech input for
   real conversations); Void must not break or interfere with them.
5. **Her standalone harness must not be harmed** by the integration: any change
   on her side has to be additive (e.g. a `--void` entry that reuses her
   existing loop), with her tests (`venv/bin/python -m unittest discover tests`)
   and bench (`venv/bin/python -m bench.run --verify`) staying green.
6. Owner confirmed (session 15) small additive edits to her repo; done:
   `void_bridge.py`, `tests/test_void_bridge.py`, hooks in `tools.py` and
   `arwen.py`, plus the wake-word fix (a second `EARS = Ears(...)` dropped
   `on_command`). Committed there at the owner's request (only these files;
   pushed). Commit nothing else of theirs unasked.
7. Owner (session 15): "she needs to talk in Void too", "her voice to talk
   toggle as well, saying 'gwen' should wake her": done via `agent/voice`
   (F9 / `:arwen voice|wake|mute`) calling her own /voice, /listen, F9 code;
   the wake word runs in her process as before (now actually acting on it).


- The owner chose to wire **Arwen**, their own local coding agent, into Void
  instead of Void driving a model itself. Arwen lives in `~/crybash/agents`
  (Python 3.14 venv, `arwen` launcher in `~/.local/bin`, config
  `~/.config/arwen/`). Default model: Ollama `qwen36-35b-a3b-heretic:latest`
  (the same Qwen3.6-35B-A3B heretic MoE the plan picked). Ollama runs on this
  PC (its Tailscale address is this machine) and keeps the
  model loaded (~13.6 GB of the 16 GB VRAM), so **Void must not start a
  second llama.cpp server**: it reaches the model only through Arwen.
- Her repo: only the session-15 and session-16 additive edits are approved; ask before
  more. The owner said no more Ollama/llama.cpp work is needed for Void.
- Arwen also has opt-in 9router (cloud) models; Void withholds all buffer
  text from any model Arwen reports as not local (`allow_remote` opt-in).
- **Done on Void's side** (session 14, committed with P6 part 1): `docs/agent-protocol.md` (the spec,
  with a checklist of what Arwen needs: a `--void` stdio mode, mirror,
  tools mapped to `buffer/edit` etc., `agent/model` on `/model`,
  `agent/confirm` for her safety prompts) and `voidcore/src/voidcore/agent.nim`
  (host, tests `voidcore/tests/t_agent.nim`).
- **Left**: the panel and child process in P6 (§2.5); Arwen's `--void` mode
  when the owner wants it (they may do it themselves or ask).
- `tools/agent_eval/` (P4 harness) stays as it is; it was for picking an edit
  format for an in-house agent and is not needed while Arwen does the agent
  work. Don't run it unasked.

---

## 4. Decisions in force (owner-approved)

- **Privacy first, every project.** No telemetry or unrequested network
  calls (the agent is Arwen, a local child process; her model runs on this PC).
  - User state goes through `void.core.state.write_private` /
    `ensure_private_dir` (0700/0600), is capped and cleaned up, and skips
    `sensitive_paths`.
  - Anything that keeps extra copies of user text on disk is opt-in, except
    the crash journal.
  - Test it (`tests/test_privacy.py`). The Nim core must keep all of this.
- **Crash journal ON by default** (`swap_journal = true`): owner-only;
  deleted on save, tab close and normal exit; never for sensitive paths;
  compacted past `swap_max_mb`; leftovers deleted after `swap_max_age_days`.
- **Persistent undo opt-in** (D8). **Clipboard off by default** (`"+`/`"*`,
  `clipboard = off|yank|all`, OSC 52 only with `osc52 = true`, copy only).
- **D9 regex = Python `re` syntax** + `\<` `\>` `\c` `\C` (owner informed).
- **User keybinds**: `[keys.normal|visual|insert]`, values `motion:`
  `operator:` `command:` `textobject:` `ex:` or `nop`.
- **G2: full Nim rewrite**, Python kept for tooling, the eval harness and
  the scripting/plugin layer (P8). Don't reopen.
- **G3: yes** (2026-11-26), parameters in §2.2.
- **moe comparison: skipped** (owner left it to us; the rope beats every
  target, so it couldn't change the decision, and running unvetted GPL code
  wasn't worth it). The adapter `spike/rope/bench_moe.nim` stays if ever
  wanted.
- Nim 2.2.14. **Agent = Arwen** over the Void Agent Protocol (2026-11-27);
  agent edits are undoable steps with origin `agent:arwen`.

**Open for the owner:**
- G4 (later);
- D4 settled by the owner: review (accept/reject) is required; `review =
  false` exists as an option. D10 settled: `:w` writes the buffer without
  pending hunks;
- (pushing done for sessions 15–17 in both repos);
- the Tailscale IP that was in this file (pushed in 2e03e64) was removed in
  session 17; scrubbing it from git history needs a force-push: the owner's call;
- `voidcore.nimble` said `license = "MIT"`; corrected to Apache-2.0 to match
  LICENSE.txt (session 16) — mention it to the owner;
- unique-feature picks (rec. #1, #2, #3, #13, #16 in the plan);
- whether to keep `uv.lock` committed;

---

## 5. Owner rules

- **Never commit or push unless asked.** Commit messages end with
  `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`. Commit straight
  to `main` (that's how all releases were done).
- **Never touch the backups**: tag `python-baseline-v0.2.0` (fa7bbcb), branch
  `python-legacy`, `dist/baseline/`. No history rewrites, no force-push.
- Work continuously phase to phase; explicit yes needed only at gates
  (G4 next).
- **uv** only for Python (`uv run --extra dev ...`). CI: GitHub Actions,
  Linux, Py 3.11 + 3.14. Python runtime deps: stdlib only.
- Every behaviour change gets a test; every Vim behaviour a conformance case
  checked with the Vim oracle.
- **Don't run downloaded third-party code without the owner's OK.** The
  session's safety classifier blocks it too.
- Progress reports: what was done, what changed on purpose, what's left;
  plain language.

---

## 6. Repository map

```
void/                Python editor (the spec for the Nim build); architecture in CLAUDE.md
voidcore/src/voidui/ P6 front end: term vt pty config state files theme draw panel app;
                     src/voidapp.nim = the `void` binary (nimble app -> bin/void)
voidcore/            P5 Nim core: src/voidcore/{rope,changeset,document,fileformat,fileio,
                     textwidth,chars,motions,textobjects,search,syntax,fuzzy,diff,
                     keymap,view,excmd,operators,editor,headless}.nim,
                     tests/t_*.nim + {doc,fileio,width,motions,search,syntax,fuzzy,diff,editor}_cli.nim
                     (differential drivers), tests/conformance.nim (suite runner), bench/
tests/               pytest (1099), conformance/*.toml (558 cases), vim_oracle.py, vim_casegen.py,
                     test_agent_eval.py (harness vs fake server)
bench/run.py         Python app vs Vim benchmarks -> bench/results/*.md (data in bench/.data, git-ignored)
spike/               P4 throwaway Nim code + REPORT.md (binaries git-ignored by spike/.gitignore)
  rope/              rope.nim, changeset.nim, test_rope.nim, bench.nim, run_bench.py, results.md,
                     bench_moe.nim (unused adapter)
  threads/           thread_check.nim (ORC/atomicArc + TSan)
  term/              term.nim (terminal layer), test_term.nim, demo.nim, pty_test.py
  toml/              toml_check.nim/.py (parsetoml vs tomllib)
tools/agent_eval/    eval harness (Python dev tool, not packaged): tasks.py, formats.py, checks.py,
                     client.py, runner.py, fake_server.py, fixtures/ (frozen files), README.md
```

---

## 7. Gotchas

**Python**
- Never write Python through an unquoted bash heredoc (`<<EOF`): backticks
  run. Use the Write tool or `<<'EOF'`.
- Scratch scripts set `os.environ["HOME"] = tempfile.mkdtemp()` before
  importing `void` (settings read `~` at import); `tests/conftest.py` does it
  for pytest.
- `headless.make_editor(lines, row, col)` takes a list; `split_cursor("fo|o")`
  for case strings.
- The crash journal is on by default: "nothing written" tests must look at a
  specific state subdirectory.
- pty smoke tests are ~30 s of the run; fast loop:
  `--ignore=tests/test_smoke_pty.py`.
- Oracle artifacts (tag with `vim = "reason"`):
  - a Vim beep flushes the remaining keys;
  - `-es` mode differs for `:99` and `:s///c`;
  - Vim can't start with the cursor past the end of a line;
  - Vim drops an untouched autoindent;
  - write `<lt>` for a literal `<`;
  - Void-only behaviour: Python regex syntax, auto-pairs, the `/find/repl/g`
    prompt.

**Nim**
- Nim 2.2 has no `string.add(openArray[char])`: use the
  `addChars` helper (copyMem) in `spike/rope/rope.nim`.
- `std/posix` doesn't export `SIGWINCH`: define `28.cint` (Linux).
- Use `--nimblePath:<dir>/pkgs2` to compile against a separate nimble dir
  (`--nimbleDir` is a nimble flag, not a nim flag).
- `-d:release` builds under UBSan report "load of null pointer" in Nim's own
  `*nimErr_` check (runtime/strutils), never in our code. Run sanitizers on
  debug builds.
- A module named `rope` next to a dependency's `rope` resolves to the local
  file first; import dependencies with a path (`buffer_backends/rope`).
- Benchmarks: one case per process (peak RSS is monotonic). The spike's
  random-insert case is fragmentation-sensitive.
- **ORC leak in Nim 2.2.14 (2)**: `return ""` after `result.add ...` leaks
  the half-built string (`proc f(q: string): string = (for c in q: (if c ==
  '.': return ""); result.add c)`; ASan: 11 bytes). Build into a local and
  assign `result` at the end, or use a bare `return` when `result` is still
  empty (`search.nim` `plainText`).
- **nim-regex 0.26.1** fails an internal assertion (a `Defect`, not a
  `RegexError`) on a lookaround inside a counted repeat: `((?<=a)x){2}`,
  `((?=a)){2}`. `search.nim` `compileRegex` catches it. Its `findAll` with
  `start` treats `^`/lookbehind like Python's `pos` (good), and strutils
  `find(s, c, start, last)` reads `last = -1` as "to the end": guard empty
  ranges.
- **ORC leak in Nim 2.2.14**: a `{.discardable.}` proc returning a `ref`,
  called as the one-line body of a `while` (`while c: d.commit()`), leaks
  the result. Write `discard` explicitly (repro in session 8: plain
  statement and explicit discard are fine).
- `lent` can't return an `if` expression; index an array instead
  (`LineBlock.oldLines`).
- `let c = someGlobalArray[i]` **copies** the object (seqs and strings
  inside it too): in a hot proc that ran per line it cost more than the
  lexing. Use `template c: untyped = someGlobalArray[i]` (`syntax.nim`).
- An `openArray` parameter can't be bound to a `let`; name the parameter
  what the body uses instead.
- `include`, `out` are keywords: don't name variables after the Python ones
  (`textobjects.nim` uses `around` for Python's `include`).
- A closure can't capture a `lent` loop variable (`for (a, b) in [...]`):
  copy it to a `let` first.
- The Write tool turns `\uXXXX` escapes into literal (often invisible)
  characters; check new test files and rewrite them as escapes.
- The pytest that builds Nim must pass the real `HOME` to `nim`:
  `tests/conftest.py` points HOME at a temp dir, which hides choosenim's
  toolchain.
- Don't name an exception `KeyError` (or any system name): every module
  that imports yours gets "ambiguous identifier" (`keymap.nim` uses
  `KeyNameError`).
- The editor's register callbacks (`"/ "% ":`) close over the `Editor`;
  call `ed.close()` when done (it also detaches the views' listeners).
  ORC would collect the cycle anyway, but `close` makes it immediate.
- Read `spike/REPORT.md` §5 for smaller notes.

**P6 front end**
- `std/posix` has no `SIGWINCH` (28) and no `TIOCSWINSZ`/`TIOCSCTTY`
  (`importc` them from `<sys/ioctl.h>`, see `pty.nim`); `IOctl_WinSize` is in
  `std/termios`.
- After `fork()` the child may only make exec-safe calls: build argv/envp
  (`allocCStringArray`) before forking.
- parsetoml 0.7.2 leaks one string per quoted key under ORC (the
  return-after-result leak above); `nimble sanitize` excuses exactly
  `parsetoml::parseName` via `tests/lsan.supp`.
- pty tests: capture the screen **before** quitting (Void leaves the alt
  screen on exit, so the replayed screen is blank afterwards); scripts that
  set `HOME` to a temp dir must not use `~` for real paths.
- Write tool + Unicode: write decomposed characters as escapes in tests
  (`"e\xcc\x81"`), it may normalise them.

**Harness**
- The harness tasks are frozen: if fixtures move to a new tag, re-run
  `make_fixtures.py` and the task validation tests.

---

## 8. Useful commands

```bash
# Python
uv run --extra dev pytest -q --ignore=tests/test_smoke_pty.py      # fast (~13 s incl. harness)
uv run --extra dev python -m void --headless-test tests/conformance/*.toml
uv run --extra dev python tests/vim_oracle.py tests/conformance/*.toml [-v]
uv run --extra dev python tests/vim_casegen.py SPEC.py [OUT.toml]
uv run --extra dev python bench/run.py --label <label>              # ~5 min, Python app vs Vim
uv run void somefile.py
# Nim spike
cd spike/rope && nim c -r -d:LeafMax=16 -d:MaxKids=4 test_rope.nim
python3 spike/rope/run_bench.py                                    # leaf sweep -> spike/rope/results.md
cd spike/term && nim c -r test_term.nim && nim c -d:release demo.nim && python3 pty_test.py ./demo
# Nim core
cd voidcore && nimble test && nimble conformance && nimble sanitize
nim c -d:release -o:bench/bench bench/bench.nim && bench/bench editor ../bench/.data/1m_lines.txt
cd voidcore && nim c -r -d:release --outdir:tests/bin tests/t_agent.nim   # agent host only
cd voidcore && nimble app && bin/void FILE                                 # the Nim build
uv run --extra dev pytest -q tests/test_voidnim_pty.py                     # Nim app in a pty (~15 s)
# Arwen (owner's repo: read, don't edit) — docs/agent-protocol.md is the contract
# Agent eval (P4 harness; not needed while Arwen is the agent; don't run unasked)
```

---

## 9. Context outside the repo

- Master plan: `~/.claude/plans/zesty-greeting-minsky-of-2fd01ea9-fa1d-4b6b-8d71-0404fcfcc5aa.md`
  (P5 section = §2.1 here; P7 agent design, the unique-feature brainstorm).
- Global owner rules: `~/.claude/CLAUDE.md` (privacy first).
- Memory: `~/.claude/projects/-home-crybash-crybash-pythonprojects-Void/memory/`
  (`void-progress.md` = resume point, `arwen-agent.md`,
  `privacy-first.md`, `void-master-plan.md`).

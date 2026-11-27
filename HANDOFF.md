# HANDOFF — Void editor rework (start of P5)

Written 2026-11-26 at the end of session 6 (P4 Nim spike + agent-eval harness).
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
  persistent B-tree rope with changesets. **You are starting P5.**
- **Hard rule right now: do not touch llama.cpp, any model or the GPU** until
  the owner says go (§3).
- The P4 work is committed locally, **not pushed** (the owner said commit,
  don't push).

Verify the tree in about a minute:

```bash
cd /home/crybash/crybash/pythonprojects/Void
uv run --extra dev pytest -q                                                 # 989 passed (~50 s)
uv run --extra dev python -m void --headless-test tests/conformance/*.toml   # 556 passed, 0 failed
uv run --extra dev python tests/vim_oracle.py tests/conformance/*.toml       # 525 agree, 0 differ, 31 skipped
nim --version                                                                # 2.2.14 (choosenim)
cd spike/rope && nim c -r --hints:off -d:LeafMax=16 -d:MaxKids=4 test_rope.nim   # 9 OK
```

---

## 1. Where things stand

| Phase | State |
|---|---|
| P0 safety net, P1 bug fixes, P2 restructure, P3 Vim fundamentals | done, tag `v0.3.0-beta.1` (pushed) |
| P4 Nim spike | **done**: `spike/` + `spike/REPORT.md`; G3 = yes |
| P4 agent-eval harness | **built, tested against a fake server, never run** (`tools/agent_eval/`) |
| P5 Nim core library `voidcore` | **next (you)** |
| P6 Nim front end + switch-over | gate G4 needs the owner's yes |
| P7 local-LLM agent (llama.cpp) | after Nim (D5, recommended) |
| P8 IDE features + Python scripting, P9 unique features + benchmark | later |

Versions: Python package `0.3.0b1`; 1.0 when the Nim build becomes the main
editor (G4). Nim **2.2.14** via choosenim (`~/.nimble/bin/nim`). Arch's
`nim` package is 2.4.2: do not use it (2.4.x had ARC/ORC destructor
regressions; the plan pins 2.2.x).

---

## 2. Do this next: P5, the Nim core library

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

### 2.5 After P5
P6 (Nim front end) starts from `spike/term/term.nim`, our own terminal layer:
- raw mode and an input parser (keys + modifiers, SS3/CSI, kitty `CSI u`,
  bracketed paste, focus, SGR mouse, ESC timeout);
- a cell grid with wide chars, clusters, truecolor and undercurl;
- a diff renderer with synchronized output, about 15 µs per one-cell frame.

Celina (MIT) is the reference for kitty-keyboard and Ghostty quirks; illwill
is too limited. parsetoml reads the config exactly as Python's `tomllib`
does (`spike/toml/`). **G4 (switch-over) needs the owner's explicit yes.**

---

## 3. llama.cpp / agent: HANDS OFF until the owner says go

- **The owner switched the agent backend from Ollama to llama.cpp**
  (2026-11-26). The default model will be
  `Abiray/Qwen3.6-35B-A3B-heretic-Q4_K_M-GGUF:Q4_K_M` (35B MoE, ~3B active,
  fits the owner's 16 GB RTX 5070 Ti).
- The owner is running their own experiments with llama.cpp and the GPU fully
  loaded. **Do not start, stop, configure, query (not even a health check),
  download for, or benchmark llama.cpp or any model, and run no GPU work,
  until the owner explicitly says go.** When they do, ask how they launch
  `llama-server` (port, `-c`, flags, router mode) instead of guessing.
- The owner may also run the same model through **Ollama** for another
  project. Both servers each load their own copy into VRAM, so they must not
  hold the model at the same time (Ollama keeps a model loaded ~5 min after
  use; `ollama stop <model>` frees it). Results can differ between the two
  (chat template, sampling defaults, context size, tool-call parsing): the
  eval measures the llama.cpp setup.
- **Agent-eval harness** (`tools/agent_eval/`, see its README):
  - 32 edit tasks on Void's own code, frozen at `v0.3.0-beta.1` in
    `fixtures/`;
  - formats `tool` (`str_replace` calls), `blocks` (SEARCH/REPLACE),
    `function`, `file`; thinking off/on via
    `chat_template_kwargs.enable_thinking`; `--context 0,8k,16k,32k`;
  - metrics: valid edit, AST-equal correctness, optional `--run-tests`
    behaviour tests (they execute model-written code), latency, tok/s;
  - the client refuses non-loopback hosts and ignores HTTP proxies;
  - tested only against `fake_server.py` (oracle / noisy / sloppy).
  
  When the owner says go:
  1. run a small subset first;
  2. then the full matrix;
  3. add the summary to `spike/REPORT.md` (or a P4 eval report);
  4. P7 picks the edit format and thinking setting from the results.

---

## 4. Decisions in force (owner-approved)

- **Privacy first, every project.** No telemetry or unrequested network
  calls (the agent is a local llama.cpp server).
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
- Nim 2.2.14; agent backend llama.cpp; default model above.

**Open for the owner:**
- when llama.cpp is free for Void;
- extra models for the eval;
- G4 (later);
- D4 agent freedom (rec. write-and-review), D5 agent after Nim (rec.),
  D10 `:w` with pending agent hunks (rec. ask);
- unique-feature picks (rec. #1, #2, #3, #13, #16 in the plan);
- whether to keep `uv.lock` committed;
- whether to push the P4 commit.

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
tests/               pytest (989), conformance/*.toml (556 cases), vim_oracle.py, vim_casegen.py,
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
- Read `spike/REPORT.md` §5 for smaller notes.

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
# Agent eval (ONLY after the owner's go)
uv run python -m tools.agent_eval --base-url http://127.0.0.1:8080 --tasks msg-warning --formats tool
```

---

## 9. Context outside the repo

- Master plan: `~/.claude/plans/zesty-greeting-minsky-of-2fd01ea9-fa1d-4b6b-8d71-0404fcfcc5aa.md`
  (P5 section = §2.1 here; P7 agent design, the unique-feature brainstorm).
- Global owner rules: `~/.claude/CLAUDE.md` (privacy first).
- Memory: `~/.claude/projects/-home-crybash-crybash-pythonprojects-Void/memory/`
  (`void-progress.md` = resume point, `llama-cpp-hands-off.md`,
  `privacy-first.md`, `void-master-plan.md`).

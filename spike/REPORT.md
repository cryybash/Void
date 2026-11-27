# P4 spike report: Nim buffer core, threading, terminal layer, TOML

2026-11-26 · Nim 2.2.14 (choosenim) · x86_64, 28 CPUs, Linux 7.3 · everything
under `spike/` is throwaway code; P5 rewrites it properly as `voidcore`.

**Gate G3: the owner said YES (2026-11-26).** The recommendation was GO on the persistent B-tree rope with
changesets, with these parameters: leaves of at most **999 bytes**, **16
children** per node, `--mm:orc`, a single-threaded core, and workers that read
pinned snapshots through a cursor-only API (or get copies). Numbers below.

The agent-eval half of P4 is not done: llama.cpp is reserved for the owner's
own tests until they say go (see HANDOFF.md).

---

## 1. Rope + changesets (`spike/rope/`)

What was built (~600 lines):
- `rope.nim`: persistent B-tree rope. Immutable `{.acyclic.}` nodes, path
  copying, all leaves at one depth, leaves never split a code point. Each node
  caches bytes / code points / newlines / UTF-16 units. Join/split repair the
  seams (small neighbours are merged or rebalanced), and a fast path edits
  inside one leaf without split/join. Streaming `fromFile` (4 MB blocks, one
  reused buffer). Leaf summaries count 8 bytes at a time (SWAR).
- `changeset.nim`: retain/delete/insert over code points (CodeMirror 6 /
  Helix model). Inserted text lives in one buffer per changeset. Supports
  apply (per edit for small changesets, a single linear rebuild above 64 ops,
  e.g. `:%s`), invert, `mapPos` with left/right bias, and `mapSorted` for many
  anchors in one pass.
- `test_rope.nim`: property tests against a string model at four node sizes
  (16 B leaves / 4 kids up to the real sizes) covering metrics round trips at
  every code point, old snapshots unchanged after 120 edits, apply ==
  model, invert restores, mapPos vs brute force, SWAR == byte-by-byte. Clean
  under AddressSanitizer + UBSan (debug builds).

### Numbers (1M-line / 100 MB files from `bench/.data`; full table: `rope/results.md`)

| | Nim rope (999 B leaves) | Python Void (P3) | Vim 9.2 |
|---|---|---|---|
| load 100 MB (core only) | **77 ms** | 262 ms | 92 ms |
| peak RSS, 100 MB | **120 MB** | 321 MB | 139 MB |
| 200 single-char edits, each an undo step | **0.3 ms** | 8.3 ms | 0.74 ms |
| … + 200 undos + 200 redos | **0.3 ms** | 9.5 ms | 1.2 ms |
| typing: insert + fetch 50 visible lines, per key | **21.5 µs** (p99 26) | ~52–63 µs key+frame | |
| replace all `foo`→`bar` (1M matches) | **139 ms** | 195 ms | 399 ms |
| find all `ipsum` → (row, col) list | **46 ms** | 314 ms | 135 ms |
| regex `\bip\w+m\b` (nim-regex 0.26) | **230 ms** | 1.25 s | 415 ms |
| random single-char inserts at (row, col) | 0.51 M/s | | |
| random line fetch | 0.8 µs | | |

Every plan target for the buffer core is met, including the two the plan
expected to miss ("within 2× of Vim" on `:%s` and regex): both are faster
than Vim here. Caveats: these are buffer-core numbers, so P6's UI, highlighter
and terminal output come on top. Vim's numbers include its own overheads.

### Leaf size: why 999 and not 1024
Nim's allocator packs small blocks into 4 KB pages with ~4032 usable bytes. A
1024-byte leaf string needs a 1040-byte cell, so only 3 fit per page (~1.3×
waste), and a 2048-byte leaf gets a page to itself (~2×). Leaf sizes that pack
exactly (487 = 8/page, 999 = 4/page, 2007 = 2/page) win clearly:

| leaf max | RSS 100 MB | typing/key | find literal |
|---|---|---|---|
| 487 | 135 MB | 16.6 µs | 56 ms |
| **999** | **120 MB** | 21.5 µs | **46 ms** |
| 1024 | 151 MB | 35.2 µs | 58 ms |
| 2007 | 114 MB | 36.1 µs | 47 ms |
| 2048 | 212 MB | 37.0 µs | 58 ms |
| 999 + glibc malloc | 121 MB | 28.3 µs | 50 ms |

999 gives the best RSS, load and search, and typing is still under 1/40 of a
millisecond. 487 is the alternative if keystroke latency ever matters more
than ~15 MB. Keep Nim's allocator (glibc malloc was slower everywhere).

### Design finding: undo steps should store changesets, not snapshots
Keeping a root snapshot per undo step costs one path copy each (~2 KB per edit:
**+200 MB after 100k scattered edits**). Storing only the changeset + its
inverse costs **~420 B per step** (+41 MB per 100k, measured against the same
edits without history), and undoing all 100k by applying inverses takes
0.16 s. So, in P5:
- `Revision` keeps changeset + inverse, as the Python `Document` does today.
  Snapshots are taken on demand: for the agent, a background parse, or the
  last few revisions for instant undo.
- Compact changeset encoding (varint ops, shared text) should bring a step
  toward ~50 B. Insert-mode sessions are already one step, so real histories
  are far smaller than 100k.
- Separately, scattered edits on a freshly loaded file grow memory (+46 MB per
  100k edits on 52 MB) because full leaves split on first touch. That's
  normal for B-tree ropes; a periodic background "repack" of a quiet document
  could recover it if it ever matters.

### Not measured: moe's rope and piece tree
moe (GPL-3, a Nim vim-like editor) has a persistent red-black piece tree with
O(1) snapshots, which is exactly the plan's fallback design. An adapter is
ready (`rope/bench_moe.nim`, never vendors moe's code), but **compiling and
running the downloaded moe code was blocked by the session's safety
classifier**, correctly so, since it is third-party code nobody approved
running. The owner left the call to us, and we **skipped it**: the rope already beats
every target, so the comparison could only confirm the choice. The adapter
stays in case it's ever wanted.

---

## 2. Threading under ORC (`spike/threads/thread_check.nim`)

A worker reads a snapshot while the main thread makes 30k–200k edits that
share nodes with it, under ThreadSanitizer:

| reader | result |
|---|---|
| ORC, normal rope API (copies refs) | **unsafe**: 57 TSan data races on reference counts, then SIGSEGV |
| ORC, cursor-only walk (`{.cursor.}` locals, main keeps the snapshot alive) | clean |
| `--mm:atomicArc`, normal API | clean |

`atomicArc` costs (999 B leaves): typing+frame text 21 → 35 µs/key (+65%),
random inserts −15%, edits +15%, load and replace about the same. It also
turns off the cycle collector for the whole program.

**Recommendation:** ORC with a single-threaded core. Threads get either (a) a
`SnapshotReader` whose procs use only cursor locals over a pinned root
(TSan-checked in CI), for things like a background tree-sitter parse, or (b) a
plain copy of the text they need (the agent's context is a string anyway).
Keep `atomicArc` as the fallback if (a) proves fragile. Moving the hot read
paths to cursors also made ORC slightly faster (22 → 21 µs/key).

---

## 3. Terminal layer (`spike/term/`)

Our own, ~480 lines: raw mode (termios), alt screen, and an input parser that
covers keys, Ctrl/Alt/Shift/Super modifiers, SS3 and CSI forms, F1–F12,
kitty/fixterms `CSI u`, bracketed paste (arrives whole, escapes kept), focus
events and SGR mouse (press/release/drag/wheel + mods). An ESC timeout applies
only while a sequence is incomplete. The cell grid handles wide chars,
grapheme clusters, truecolor fg/bg, undercurl and underline colour, and the
diff renderer wraps output in synchronized-output markers (`?2026`).

Tests (`test_term.nim`, `pty_test.py`):
- 36 real byte sequences, whole and fed one byte at a time.
- Incomplete sequences wait until more bytes arrive or the ESC timeout fires.
- 200 random grids × 8 frames (diffs and full repaints) **replayed on a VT
  model equal the target**.
- End-to-end in a real pty (14 checks): keys, the lone-ESC timeout, Alt/Ctrl,
  paste, focus, mouse, resize via SIGWINCH, modes switched on and back off,
  **idle CPU 0 ticks/s**.

Speed (200×60 truecolor, release): full repaint 1.1 ms / 225 KB; a one-cell
change 15 µs / 79 bytes. A row-level `equalMem` fast path took the diff from
47 to 15 µs.

**Choice: write our own** (this prototype becomes P6's base).
- **illwill** has no truecolor, undercurl, bracketed paste, focus events,
  synchronized output or wide-char support.
- **Celina** (MIT, by moe's author) has all of those, but it is a 21k-line
  Ratatui-style framework with widgets and async backends. Void needs only the
  bottom layer and its own event loop. Celina's escape-sequence logic (kitty
  keyboard details, Ghostty quirks) is a good MIT-licensed reference when
  extending the parser.

---

## 4. TOML (`spike/toml/`)

parsetoml 0.7.2 (installed into a scratch nimble dir, not `~/.nimble`) gives
**identical results to Python's `tomllib`** on 8 files: Void's default config
template, the keybinds.md example (`[keys.*]` with `<C-s>`, `<space>w`, `jk`),
and edge cases (backslash, `'<lt>'`, non-ASCII keys, dotted keys, inline
tables, hex and `1_000`, multi-line arrays with comments, literal and
multi-line strings, `\u`/`\U` escapes). Errors carry `file(line:col)`
(sometimes one line late for an unterminated string). Use it in P5/P6.

---

## 5. Notes for P5

- `-d:release` builds under UBSan report "load of null pointer" in Nim's own
  error-flag check (`*nimErr_`, in `strutils` and generated code), never in
  rope code; debug builds are clean and nothing crashes. Re-check on the next
  Nim patch and keep sanitizer runs on debug builds in CI.
- The spike's random-insert path does three tree descents per (row, col)
  (`lineToByte` → `byteToChar` → `charToByte`). A combined descent would
  roughly double the 0.5 M/s; not needed for the targets.
- Not built (as planned): mmap / lazy loading, the longest-line summary,
  changeset composition / transform (P7, for agent edits), grapheme widths via
  unicodedb (the spike uses a small width table).

## How to rerun

```bash
cd spike/rope && nim c -r -d:LeafMax=16 -d:MaxKids=4 test_rope.nim   # also try the defaults
python3 spike/rope/run_bench.py                                       # writes spike/rope/results.md
cd spike/threads && nim c -r -d:release --mm:orc -d:reader=cursor thread_check.nim
cd spike/term && nim c -r test_term.nim && nim c -d:release demo.nim && python3 pty_test.py ./demo
cd spike/toml && nim c -d:release --nimblePath:<dir>/pkgs2 toml_check.nim && python3 toml_check.py ./toml_check
```

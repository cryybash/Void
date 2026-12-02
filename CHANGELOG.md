# Changelog

Every section below is committed (tagged up to `v0.3.0-beta.1`). The
"Unreleased" sections are P6 (part 1 2e03e64; part 2 and the session-17
audit fixes and documentation after it). The working Python v0.2.0 is preserved as tag
`python-baseline-v0.2.0`, branch `python-legacy` and a wheel in `dist/baseline/`.

## Unreleased — 29 languages, themes, Ctrl-/ terminal

Session 20 (2026-12-01).

- **Syntax highlighting for 29 languages** (was 5): Nim, TypeScript (its
  own table now; `.ts` was JavaScript), Java, C#, Go, SQL (either case),
  PHP, Kotlin, Swift, Ruby, R, Dart, Lua, shell (bash/zsh/fish, PKGBUILD,
  rc files), HTML/XML, CSS/SCSS, Scala, Perl, Haskell, Zig, Elixir, JSON,
  TOML, YAML. New comment styles: `--`, `--[[ ]]`, `{- -}`, `#[ ]#`,
  `<!-- -->`, and languages with no line comment. The tables live in
  `void/ui/syntax_langs.py`; the Nim core's `syntax_langs.nim` is generated
  from them (`tools/gen_syntax_tables.py`, checked by a test) so the two
  highlighters can't drift; the differential test covers every language.
- **Themes like gwen-swarm's**: its eleven palettes are built in next to
  void and void-light and paint their own background. **Ctrl-T** cycles
  them ("Theme: Moonsilk"), `:theme NAME` / `:theme next|prev` / `:theme`
  (list); `:colorscheme` is an alias. With no `theme =` in config.toml Void
  follows the system theme link (`$XDG_STATE_HOME/theme/current`), as
  gwen-swarm does. `[colors]` overrides apply on top of every theme. The
  choice is not written anywhere.
- **The shell pane moved to Ctrl-/** (terminals send 0x1f; the kitty
  keyboard protocol's Ctrl-/ maps to it too). Inside the shell, Ctrl-T is
  the shell's. The Python build keeps Ctrl-T for its terminal.

## Unreleased — bring your own model (no model is a normal state)

Session 19 (2026-12-01). Void ships no model and never picks one. The model
belongs to Arwen, so a Void user can install any Ollama model (or configure
a 9router gateway) without touching Void, and Void still works with no model
at all.

- **`:arwen model` / `:arwen model NAME`** types her own `/model` into her
  REPL: list the models or switch, without leaving the editor and without a
  Void setting. Her choice stays in her config.
- **No model is shown, not guessed**: the panel title reads `· no model`
  and the status line says it once when she connects without one. An empty
  `model.name` in the handshake (or a later `agent/model`) starts the
  buffer sync again automatically when she gets one.
- **No buffer text without a model**: an agent with no model gets `access:
  "none"` (`reason: "the agent has no model yet"`), like a non-local model.
- **Protocol**: `model.name == ""` is now defined in
  `docs/agent-protocol.md` as "no model available right now".
- **Docs**: [arwen.md](docs/arwen.md) and
  [configuration.md](docs/configuration.md) explain bringing your own model
  and running without one; there is deliberately no `[agent] model` key.

## Unreleased — Arwen drives the editor (tabs, Save As, running files)

Session 18 (2026-11-28). The owner asked for Arwen to be able to control the
editor when asked, to sense the user's own tab/terminal changes, and to save a
specific tab's file anywhere and run files from separate directories.

- **Agent protocol** (`docs/agent-protocol.md`): new `editor/open`,
  `editor/tab`, `editor/save`, `editor/term`; `void/state` now carries
  `tabs`, `activeTab`, `pending` (hunks waiting) and `panes` (terminal and
  panel visibility/focus). She notices manual tab switches and terminal
  opens through those. `editor/save` with `path` is Save As: the tab takes
  the new path.
- **`:tabnew`** opens a blank tab; **`:tabnew FILE`** always opens a new tab
  (it used to reuse the file's tab). `:tabc`/`:tabn`/`:tabp` are unchanged.
- **Arwen's side** (her repo; additive, only while her Void bridge is
  attached, tests added): `open_file`, `new_tab`, `switch_tab`, `close_tab`,
  `save_file` (Save As, per tab), `open_terminal`, `run_editor_command`;
  `run_file` and a `cwd` argument on `run_shell`/`run_python`.
  `run_file` refuses a buffer that has unsaved changes in Void. Standalone
  Arwen never sees the editor tools.
- **No-buffer hardening**: with no buffer open (the start screen),
  `editor/ex`/`editor/keys` now answer `-32001` instead of waiting forever,
  `editor/save` says there is no buffer, `void/state` is safe with zero
  tabs, and an agent-opened tab now replaces the splash. Hook errors can no
  longer escape into the event loop (they are logged and shown once).

## Unreleased — Code audit fixes, documentation, repository hygiene

Session 17 (2026-11-27). A code review of P6 part 2 found nine problems;
all are fixed, each with a test.

- **Idle CPU with a pager open** (Nim): with the HUD on, `:messages` or
  `:reg` left open spun the loop at 100 % CPU (the HUD timer was never
  moved on while the HUD wasn't drawn). The timer is now cleared whenever
  the HUD isn't drawn.
- **Clipboard tool that never answers** (Nim): a paste (or a big copy)
  from a tool that hung on its pipes froze Void until the tool exited; the
  tool is now killed at the timeout before Void waits for it.
- **Review keys typed by accident**: when her review locked the screen
  while you were typing into Arwen's panel or the shell, the next letters
  (`R`eally..., `A`...) could reject or accept her changes unseen. Keys
  typed in that burst now only show the help; after a short pause they are
  review keys again.
- **Crash journal lost earlier edits after a failed write** (both builds):
  after one write error (say, a full disk) the next edit started a fresh
  journal claiming to start from the file on disk, so `:recover` replayed
  only the later edits. After a failed write the journal now restarts as a
  snapshot of the whole buffer.
- **`<C-a>` in the shell pane**: it always toggled Arwen's panel, so bash
  and zsh never got start-of-line. A focused shell now gets every key but
  `<C-t>`.
- **Review after scrolling**: scrolling past the hunk under review made
  `Y`/`r` act on the first hunk in the file. The review now remembers the
  hunk it showed (and highlights that one) until you decide or skip.
- **A closed proposal is not a rejection**: closing the file (or quitting)
  before deciding told Arwen "ask why they rejected it". It now gets its
  own note (`AfterCloseNote`): nothing was applied, nobody rejected it, ask
  whether they still want it (`docs/agent-protocol.md`).
- **A second crash overwrote the first one's leftovers** (both builds): an
  unrecovered `.recover` journal is now kept beside the new one
  (`<hash>.recover-<time>.jsonl`) and its path is shown.
- **Typing into a hidden shell**: when the window got too short to show the
  shell pane, keys still went to it unseen. The editor now takes the keys
  back.

Documentation, written to be complete: `docs/README.md` (index),
`docs/getting-started.md`, `docs/keys.md` (every key, mouse action and ex
command, cheat sheet), `docs/tips.md` (workflows, troubleshooting, FAQ),
`docs/configuration.md` (every setting, `[colors]`, `[agent]`),
`docs/arwen.md`, `docs/privacy.md`, `docs/architecture.md`. New
`CONTRIBUTING.md`, `SECURITY.md`, `CODE_OF_CONDUCT.md` (Contributor
Covenant 2.1), issue and pull-request templates, Dependabot for the CI
actions, `.editorconfig`. The README covers both builds and links the
docs. `LICENSE.txt` is now the plain Apache 2.0 text (so GitHub detects
it) and the copyright line moved to `NOTICE`, which `nimble dist` and the
PKGBUILD now ship. `:config` (Nim) points new config files at
`docs/configuration.md`.

## Unreleased — P6 part 2: journal, undo file, clipboard, terminal, finder, HUD, splash, packaging

Session 16 (2026-11-27). The Nim build now has everything the Python build
has (checklist: `docs/g4-parity.md`); G4 still needs the owner's yes.

- **`void` on the command line** runs the Nim build: `~/.local/bin/void` is
  a symlink to `voidcore/bin/void` (each `nimble app` updates it);
  `~/.local/bin/void-py` runs the Python editor. The old `uv tool` install
  (0.2.0) was broken (stale entry point) and was removed.
- **Crash journal** (`voidui/journal.nim`, port of `void/core/swap.py`): on
  by default, one 0600 file per edited file in `$XDG_STATE_HOME/void/swap/`
  (0700), named by sha256 of the path, deleted on save, tab close and normal
  exit, never for sensitive paths, compacted past `swap_max_mb`, leftovers
  of dead Voids deleted after `swap_max_age_days`; a file open in another
  running Void is not journaled. `:recover` replays it as one undo step,
  `:discard` deletes it. **Same format and names as Python**: either build
  recovers the other's journals (tested both ways). New
  `voidcore/sha256.nim` (checked against hashlib) for the names.
- **Persistent undo** (`voidui/undofile.nim`, opt-in, D8): written on `:w`,
  capped, dropped when the file changed outside Void, branches and
  substitute blocks kept; the histories also load across the builds.
  `Document.restoreHistory` (new) validates the tree before using it.
- **Clipboard** (`voidui/clipboard.nim`): `"+`/`"*` through
  wl-copy/xclip/xsel/pbcopy, looked up at first use, no shell, text on
  stdin, 2 s timeout; OSC 52 copy only with `osc52 = true`. Fixed while
  testing: the tool's stdin pipe leaked into the child, so every copy waited
  for the timeout.
- **Ctrl-T terminal** (`voidui/termpane.nim`): your `$SHELL` in a real PTY
  under the text (same VT as Arwen's panel), no agent socket, output only in
  memory. Ctrl-T shows/focuses/hides it; `:term`, `:term hide`, `:term stop`.
- **Ctrl-F finder** (`voidui/finder.nim`): the Python folder browser (j/k,
  Enter, h, `.`, r) plus `/` = fuzzy search of every file below (fzf-style
  scores from `fuzzy.nim`, vendored/VCS folders skipped, 100k-file cap).
- **Mouse**: a click places the cursor in the text; the wheel scrolls the
  text (the cursor follows only when it would leave the screen), Arwen's
  panel, the terminal and the finder.
- **HUD** (mode · file type · clock · time on this tab, top right) and the
  **splash** (logo, keybinds, recent files 1-9, q, Ctrl-F, `:`; other keys
  go straight to the editor). The HUD wakes the loop only when its text
  changes: idle CPU stays ~0 (pty test). The splash's letter-rain animation
  is not ported.
- **`[colors]`** table: `role = "#fg"`, `"#fg on #bg"`, `"on #bg"`, plus
  `bold italic underline undercurl dim reverse strike`, `default`. (It is
  `[colors]`, not `[theme.colors]`: `theme` is already a string key.) The
  Python build accepts the table and ignores it.
- **Review mode locks the screen** (owner's request): when Arwen proposes
  changes, as soon as the editor is idle (never mid-typing) only the review
  keys and the buttons on the review bar (row 0) work; other keys show the
  help, other clicks do nothing; the wheel and PageUp/PageDown scroll to
  read. New keys: `A` accept all, `Y` accept, `r` reject, `R` reject all,
  `S` skip, `Q` close the review rejecting the rest. **ga gr gA gR ]h [h
  are gone** (`:accept[!]`, `:reject[!]`, `:hunks` stay as ex commands).
- **After a rejection Arwen asks why** instead of writing code again: the
  `buffer/propose` reply carries `note` (protocol doc updated) whenever
  anything was rejected, stale or closed, and her bridge
  (`~/crybash/agents/void_bridge.py`, owner-approved edit, uncommitted)
  puts it in her tool result; its own fallback text says the same, and the
  old "or try a different approach" is gone. Her tests 152 -> 153, bench
  `--verify` OK.
- **Bench**: `bench/editors.py` times Void (Nim), Void (Python), Vim,
  Neovim and nano end to end in a pty (start-up, 100 MB open + RSS,
  keystroke latency, jump to end, replace all).
- **Packaging**: `nimble dist` (static, stripped binary + tarball),
  `packaging/arch/PKGBUILD` (`void-editor-bin`). `voidcore.nimble` license
  corrected to Apache-2.0 (it said MIT; the project is Apache-2.0).
- Journal speed: a whole-file `:s` bigger than `swap_max_mb` now goes
  straight to a (streamed) snapshot instead of logging the block and then
  compacting: replace-all on 1M lines 472 -> 303 ms end to end (no journal:
  178 ms).
- Bench (`bench/results/2026-11-27-editors.md`, pty 120x40, stock configs):

  | | Void (Nim) | Void (Python) | Vim 9.2 | Neovim 0.12 | nano 9.3 |
  |---|---|---|---|---|---|
  | start-up, small file | 7.5 ms | 42.9 ms | 32.5 ms | 137 ms | 7.6 ms |
  | open 100 MB | 106 ms | 232 ms | 106 ms | 217 ms | 288 ms |
  | peak RSS, 100 MB | 126 MB | 321 MB | 147 MB | 138 MB | 251 MB |
  | keystroke, median / p95 | 0.5 / 0.7 ms | 1.0 / 1.3 ms | 0.4 / 0.6 ms | 1.0 / 1.3 ms | 0.2 / 0.4 ms |
  | jump to end, 1M lines | 0.9 ms | 1.9 ms | 0.7 ms | 1.5 ms | 0.9 ms |
  | replace all, 1M lines | 303 ms | 435 ms | 328 ms | 1.05 s | 319 ms |

- Tests: Nim `t_journal` (37), `t_clipboard` (10), `t_panes` (10), `t_ui`
  (+7, the review tests rewritten for the lock) -> 296 Nim tests per node size + 558 conformance, ASan/UBSan clean;
  pytest 1110 -> 1155 (`test_voidcore_journal.py` 42 cross-build; pty tests
  for a real SIGKILL + recover, Ctrl-T, Ctrl-F, idle CPU on the splash and
  with the HUD).

## Unreleased — P6 started: the Nim front end + Arwen's panel with accept/reject (2e03e64, pushed)

Session 15 (2026-11-27). The Nim build is now a usable editor (`cd voidcore
&& nimble app` -> `voidcore/bin/void`), and Arwen runs inside it.

- **Design: one Arwen, two front doors** (owner's requirements). Void runs
  her real REPL (`[agent] command`, default `arwen`) in a pseudo-terminal in
  a side (or bottom) panel, so everything she does standalone works in Void
  unchanged: chat, slash commands, modes, subagents, research, skills,
  memory, `/model`, her safety prompts, her voice and ears. The protocol
  moved from her stdin/stdout to a **private socketpair on her fd 3**
  (`VOID_AGENT_FD=3`). Protocol **v2** (`docs/agent-protocol.md`).
- **Review (accept/reject)**, required by the owner: new `buffer/propose`
  (her whole new text for a buffer, or a path Void opens). Void diffs it
  into hunks (patience), draws them inline (old lines struck through, new
  lines as virtual lines below), and answers only when every hunk is
  decided. `ga`/`gr` accept/reject at the cursor, `gA`/`gR` all, `]h`/`[h`
  move, `:accept[!]`, `:reject[!]`, `:hunks`. Accepted hunk = one undo step
  `agent:arwen`; hunks follow the user's edits (anchors) and go **stale** if
  the user changes their lines. Once all are decided Void saves the file if
  something was accepted **and** the user had no unsaved changes then
  (`save_accepted`); otherwise it stays unsaved (D10 settled this way: `:w`
  writes the buffer without pending hunks). `[agent] review = false` applies
  at once. Sensitive paths refused (`-32001`).
- **Voice**: `agent/voice` (Void -> her): F9 in the editor = push-to-talk
  (what she hears is sent as a turn), `:arwen voice` (spoken replies),
  `:arwen wake` (the "Gwen" wake word), `:arwen mute`. In her panel F9 is
  forwarded to her own REPL binding.
- **Arwen's repo** (owner approved additive edits, 2026-11-27; nothing
  committed there): new `void_bridge.py` (inert without `VOID_AGENT_FD`:
  handshake, buffer mirror, honest model locality incl. `/model` switches,
  proposals, voice actions, system-prompt context block), `tools.py`
  (`read_file`/`edit_file` read the live buffer; `edit_file`/`write_file`
  propose through the bridge, else unchanged), `arwen.py` (attach in
  `main()`, `_void_voice`, the context block). **Bug fixed in her standalone
  harness**: a second bare `EARS = Ears(...)` near `main()` replaced the
  configured one, dropping `on_command`, so "Gwen ..." was heard but never
  acted on. Her suite: 141 -> 152 tests, all green; `bench.run --verify`
  green. Committed in her repo at the owner's request (only these files).
- **Front end** (`voidcore/src/voidui/`, binary from `src/voidapp.nim`):
  - `term.nim`: the spike's terminal layer grown up: widths from
    `textwidth` (same table as the cursor), no orphaned wide-char halves,
    256/16-colour fallback (`COLORTERM`/`TERM`), cursor shape, editor key
    strings (curses names) and xterm key bytes for child programs, OSC/DCS
    replies skipped, paste size guard.
  - `vt.nim`: a VT100/xterm emulator for her REPL: cursor motion, erase,
    insert/delete, scroll regions, alt screen, SGR 16/256/truecolor +
    undercurl, autowrap with pending wrap, wide/combining, DEC line drawing,
    DSR/DA replies (prompt_toolkit waits for the cursor report), title,
    capped scrollback (Shift-PageUp, mouse wheel).
  - `pty.nim`: spawn in a PTY with the socketpair on fd 3, env scrubbed of
    stale Void variables, resize, reap; command checked before forking.
  - `config.nim` (parsetoml 0.7.2, same keys and messages as
    `settings.py`, plus `[agent]` and `theme`), `state.nim` (0700/0600,
    recent files), `files.nim` (`:w :w NAME :saveas :wq :x :wa :wqa :e :e!
    :tabc :checktime :config`, autoread + load/keep prompt, external-change
    checks on focus/timer/tab switch/`:w`), `theme.nim` ("void",
    "void-light"), `draw.nim` (tab bar, gutter, syntax colours, indent
    guides, search + incsearch, matching pair, visual modes, status, prompt,
    pager, virtual lines), `panel.nim`, `app.nim` (poll loop: stdin,
    SIGWINCH self-pipe, her PTY + socket; draws only when dirty; idle CPU 0).
  - `Editor`: `Tab.ui`, `openTab`, `closeTab`, `onEnterTab`,
    `applyUserKeys` (user keybinds, Python's rules and messages).
- **Privacy**: sensitive files never enter the recent-files list (Nim and,
  now, Python); the agent socket is a socketpair (no file, no port); her
  screen and the review state live in memory only.
- Python: `theme` and `[agent]` accepted in config.toml (the file is shared).
- Tests: Nim `t_term` (22: parser, keys, renderer replayed through the VT,
  VT behaviour, fuzz), `t_agent` +7 review tests (25), `t_ui` (12: config,
  files, frames, review keys, keybinds); `tests/test_voidnim_pty.py` (9, the
  real binary in a pty: edit/save, resize, idle CPU, accept/reject + save,
  unsaved work not written, non-local model gets no text, `.env` never
  sent, voice keys, missing command) with `tests/agent_fixtures/fake_agent.py`;
  Python 1099 -> 1110. `nimble test` green at both node sizes (558/558
  conformance); `nimble sanitize` with a one-function LSan suppression for
  parsetoml's `parseName` (the Nim 2.2.14 return-after-result leak,
  `tests/lsan.supp`).
- Not yet in the Nim build (P6 continues): crash journal, persistent undo,
  clipboard tools/OSC 52, inline terminal (Ctrl-T, can now reuse pty+vt),
  file finder (Ctrl-F), splash, HUD, mouse clicks in the text, a
  `[theme.colors]` table, packaging.

## Unreleased — Arwen inside Void: agent host + protocol (committed with P6 part 1)

- Decision (owner, 2026-11-27): the in-editor agent is **Arwen**, the owner's
  own local coding agent (`~/crybash/agents`, default model the same
  Qwen3.6-35B-A3B heretic MoE, served by Ollama on this PC). Void doesn't run
  its own llama.cpp server (two copies of the model don't fit in 16 GB).
  Arwen's code is the owner's and stays untouched until they say so.
- `docs/agent-protocol.md`: the Void Agent Protocol v1. JSON-RPC 2.0 over the
  agent's stdin/stdout, one object per line, `[row, col]` in code points.
  Live context (`void/didOpen`/`didChange`/`didClose`/`state`), tools
  (`buffer/read`, `buffer/edit`, `editor/ex`, `editor/keys`, `editor/focus`,
  `editor/notify`, `void/getState`), prompts (`agent/prompt`, streamed
  `agent/output`, `agent/status`, `agent/model`, `agent/confirm`,
  `agent/cancel`, `exit`), and what Arwen needs to add (a `--void` mode).
- `voidcore/src/voidcore/agent.nim`: the editor side, no I/O (front end
  pumps `outbox`/`receive`, calls `flush` after each key). Keeps the agent's
  mirror of every buffer exact (each edit in order, undo/redo/`:s` included;
  a full resend after 4096 edits or 8 MB); agent edits are one undo step
  with origin `agent:arwen`, rebased over the user's edits since the version
  the agent saw (refused with a conflict if they touch the same text);
  ex/keys run as one agent step and always end in normal mode; quitting
  Void is refused; requests wait while the user is typing.
  Privacy: no text from `sensitive_paths` files ever; no buffer text at all
  while the agent's model isn't local (or unreported) unless `allow_remote`.
- `Editor.idle` (normal mode, nothing half typed).
- `voidcore/tests/t_agent.nim`: 18 tests against a fake agent with its own
  mirror (40 random key sessions x 60 steps checked edit for edit),
  rebase/conflict, deferral, privacy (no withheld text in any outgoing line),
  handshake, prompt/stream/cancel/confirm; mutation-checked; clean under
  ASan/UBSan.

## Phase 5: Nim core library `voidcore` (commit 61c3121, pushed)

- `voidcore/` nimble package (Nim 2.2.14, ORC; deps pinned: regex 0.26.1,
  unicodedb 0.13.2, unittest2 0.2.5). Tasks: `nimble test` (release build at
  the real node sizes and at 16 B leaves / 4 kids), `nimble testDebug`,
  `nimble sanitize` (ASan + UBSan debug build). New CI job `voidcore`.
- Rope ported from the spike and cleaned up: node fields private behind
  `Rope`; summaries now carry first / last / longest line length
  (`longestLine`, `lineLen`); one tree descent for (row, col) -> byte / char
  (`locateLine`); `lineToChar`, `charToLine`, `lines` iterator, `&`,
  `sliceRope`, `RopeBuilder`.
- Changesets: `compose`, `transform` (rebase, for agent edits made against
  an older version), `edits` iterator, `identity`; normal form keeps delete
  before insert. Property tests: compose == sequential apply, associativity,
  transform convergence (TP1), mapPos vs brute force.
- Bench (`voidcore/bench/bench.nim`, same cases as the spike; spike numbers
  from the same run in brackets): load 100 MB 78 ms (70–77), RSS 128 MB
  (122), 200 edits 0.19 ms, typing 17.6 µs/key (21.5), random inserts
  0.60 M/s (0.51), line fetch 0.74 µs (0.8), `:%s` 132 ms (139), find 44 ms
  (46), regex 221 ms (230). Load/RSS cost is the longest-line summary.
- **Milestone 3: `Document`** (`voidcore/src/voidcore/document.nim`), a port
  of `void/core/document.py` with the same semantics: (row, col) edits in
  code points applied in order, inverses recorded per edit, nested
  `begin`/`commit`, empty steps vanish, identical replacement is no edit,
  `begin(join=true)`, typing coalescing, undo tree with branches and
  `redoChild`, `origin`, `cursorBefore`/`cursorAfter` and Vim's undo-cursor
  rule (first non-blank uses Python's whitespace set), `maxUndo` pruning by
  re-rooting, `modified` with an open step, `LineBlock` bulk replacement
  (shared old/new data with its inverse; bulk listeners get it once),
  anchors and listeners. `FileFormat` type (`fileformat.nim`; load/save
  comes in milestone 5). Rope gains `linesAt` and `replaceLines` (per row
  for ≤ 64 rows, else one pass over the leaves).
  - Differences forced by Nim, documented in the module: anchors are dropped
    explicitly (`dropAnchor`), listeners are removed by id, revision ids
    count per document, and the undo tree links revisions by id through
    the document (`d.parent(r)`, `d.children(r)`, `d.redoChild(r)`), so it
    has no ref cycles: pruning frees dropped revisions at once and ORC's
    cycle collector has nothing to do. (The first version used parent
    refs; LeakSanitizer caught the cycle.)
  - Tests: `tests/t_document.nim` (37: every `test_document.py` case plus
    property tests against a string model, anchors against an offset model,
    a listener-replay check, `replaceLines` on both rope paths).
- **Milestone 4: differential test** `tests/test_voidcore_doc.py`: hypothesis
  sessions (edits, `apply` changesets with bad ranges, typing runs,
  transactions with join/origin/cursors, undo/redo, bulk line replacement,
  anchors, `maxUndo` 1/3/1000) run on the Python `Document` and, through the
  test-only `voidcore/tests/doc_cli.nim` (JSON lines on stdin), on the Nim
  one; text, results, errors, listener events, anchors and the current undo
  step must match after every step. Mutation-checked: it catches a broken
  typing merge and a wrong whitespace set. Skips without `nim` locally;
  the CI `voidcore` job runs it with `VOIDCORE_REQUIRE_NIM=1`.
- Bench, Document cases on the 1M-line file (rope-only case in brackets):
  200 edits + 200 undo + 200 redo 0.83 ms (0.22; Vim 1.2, Python 9.5),
  typing 18.0 µs/key (17.4), `:%s/foo/bar/g` on 1M lines 236 ms of which
  ~135 ms is the bench's naive per-line scan + `strutils.replace` (search is
  milestone 7) and ~100 ms `replaceLines`; undo 44 ms, redo 47 ms (Python
  195 ms, Vim 399). 100k-step history 905 B/step (875 for bare changesets).

- **Milestone 5: file I/O** (`voidcore/src/voidcore/fileio.nim`), a port of
  `void/core/fileio.py`: `loadFile` / `loadBytes` (LF, CRLF, mixed endings
  with '\r' kept in the text, final newline, BOM, strict UTF-8 with latin-1
  fallback, NUL-in-first-8-KB binary check, the same user-facing error
  messages), `saveFile` (atomic: temp file in the same directory, fsync,
  rename, directory fsync; keeps mode and owner; new files 0666 & ~umask;
  writes through symlinks, even dangling ones; hard-linked files rewritten
  in place), `encodeText`, `fileSignature`, plus `openDocument` and
  `save(Document)`. Loading streams 4 MB blocks into one fixed buffer and
  cuts leaves straight from it; it decides encoding and line ending as it
  goes and reads again only when a guess was wrong (invalid UTF-8 after
  valid text, or a bare LF after a CRLF start). An LF file only looks for a
  first "\r\n" (memchr on '\r'), not at every newline.
  - `RopeBuilder` gains `buffer`/`flush(keep)` and `cutLeaves`; leaf copies
    use `newStringUninit` (no zero fill).
  - Tests: `tests/t_fileio.nim` (33; the tiny-node run also uses
    `-d:LoadBlock=5`, so CRLFs, code points and the BOM get split between
    reads) and the differential test `tests/test_voidcore_fileio.py`
    (hypothesis byte files through both loaders and savers, late restarts,
    errors, links/modes, signatures; mutation-checked: it catches a
    validator that lets surrogates through). The CI `voidcore` job runs it.
  - Bench (`bench open|save`, 100 MB file): open 85–92 ms (raw `fromFile`
    80–88 in the same runs; Vim 92, Python 262), RSS 128 MB; CRLF open
    ~97 ms; worst case, invalid UTF-8 in the last byte (read twice), 200 ms;
    save 34 ms (CRLF 39, latin-1 81), fsync included.
- **Fixed (Python too):** a file starting with a UTF-8 BOM but holding
  invalid UTF-8 crashed `load_file` with `UnicodeDecodeError`; it now reads
  as latin-1 (BOM bytes become text, so it round-trips exactly). Test in
  `tests/test_files.py`.
- **Milestone 6: widths, graphemes, motions, text objects.**
  - `textwidth.nim`, a port of `void/core/textwidth.py`: `charWidth`,
    `displayChar`, `advance`, `displayWidth`, `colToX`, `xToCol`,
    `renderSegment` (UTF-8 in, code point columns). Same per-code-point
    widths as Python on all 0x110000 code points (checked exactly when
    Python's Unicode version is unicodedb's 16.0, i.e. Python 3.14 as in CI;
    Python 3.12's Unicode 15.0 differs on 189 code points whose East Asian
    Width changed in 16.0). BMP widths come from a 64 KB table built when the
    module loads (0.5 ms, read-only after, so any thread may read it).
    Also `graphemeEnd` / `graphemeStart` / `graphemes` (UAX #29 extended
    clusters with documented approximations: unicodedb has no
    Grapheme_Cluster_Break or Extended_Pictographic data) for the P6
    renderer; motions still move by code point, like Python.
  - `chars.nim`: Python's `isspace` / `isalnum` / `\w` for one code point
    (all code points checked against Python 3.14), `firstNonBlank`;
    `document.nim` now uses it.
  - `motions.nim`, a port of `void/edit/motions.py`: every motion except the
    search ones (`n N * # g* g#`, which need milestone 7's search state),
    `repeatFind` (`;` `,`), `wordUnderCursor`, lookup by the Python names
    (`motionNamed`). Text is read through a `LineCache` (64 decoded lines;
    the first miss loads one line, later misses an aligned block of 16 with
    one rope slice).
  - `textobjects.nim`, a port of `void/edit/textobjects.py`: word / WORD,
    sentence, paragraph, quotes, blocks, tags, with visual-selection
    extension and `visualEnd`; lookup by name (`textObjectNamed`). The tag
    object's two regexes are matched by hand in Python's backtracking order;
    its case-insensitive name compare uses `toLower` (Python also folds a
    few special pairs such as U+017F).
  - Tests: `tests/t_textwidth.nim` (16), `tests/t_motions.nim` (14), and
    the differential tests `tests/test_voidcore_width.py` (every code point,
    random lines through all width functions) and
    `tests/test_voidcore_motions.py` (every motion and text object at every
    position of random and realistic documents, with counts, operator
    pending, find characters and visual selections; a 200-line document for
    the line cache; neither side may raise). Mutation-checked: a one-character
    change to quote pairing fails 4 tests. Both run in the CI `voidcore` job.
  - Bench (`bench motions|textobjects|width`, 1M-line file, a fresh line
    cache per key; Python spec in brackets): a motion per key 0.9 µs (1.3),
    `100w` across 100k words 3.1 ms (36), `%` over 100k lines 11 ms (91),
    `iw`/`i"` 1 µs, `is`/`ip` on prose 3–4 µs; worst cases that scan the
    whole 1M-line file because no boundary exists: `ip` 0.15 s (0.19), `i(`
    0.2 s (1.9), `it` 0.24 s, `is` 1.5 s. On code, `i(` outside any parens
    scans back to the top of the file (as Vim and Python do): 3 ms per key
    on a 47k-line file. Widths: 3.9 GB/s ASCII, 1.5 GB/s CJK with tabs.
- **Fixed (Python too):** `;` repeating a `T` from column 0 searched the
  whole line (`rfind(ch, 0, -1)` reads -1 as "from the end") and could jump
  right; Vim stays put. Two new cases in `tests/conformance/find.toml`
  (checked against Vim).

- **Milestone 7: search and replace** (`voidcore/src/voidcore/search.nim`),
  a port of `void/modes/search.py`: `compilePattern` (Python `re` syntax +
  `\<` `\>` `\c` `\C`, ignorecase/smartcase), `SearchState` (`findAll` over
  the document / rows / first per line, `ensure`, `isFresh`, `findNext`
  wrapping both ways, `nextFrom`/`prevFrom`, `matchInfo`, `substitute`,
  `replaceAll`, confirm mode `startConfirm`/`replaceCurrent`/`skipCurrent`/
  `replaceRemaining`), `literalPattern` (exactly `re.escape`'s set),
  `makeTemplate`, `splitUnescaped`, Python's template parser (`\1`,
  `\g<name>`, octal, `\n`...; a bad template is an error only when something
  matches, as in Python). And the search motions `n N * # g* g#` in
  `motions.nim` (`MotionContext.search`).
  - **nim-regex vs Python `re` parity.** Every pattern in
    `tests/conformance/regex.toml` matches identically. A translator rewrites
    the rest so a pattern means the same: `\w \W \s \S \b \B \< \>` become
    Python's exact classes (`str.isalnum()`/`_`, `str.isspace()`; nim-regex
    counts combining marks as word characters and has no U+001C–1F in `\s`),
    `{,n}`, `X{0}` (nim-regex matched nothing), literal `{` / `}` / `]`,
    `[` inside a class (POSIX classes in nim-regex), `[\b]`, octal escapes,
    `(?#...)`, verbose `(?x)`, `(?a)`, global flags only at the start,
    duplicate group names. **Remaining gaps** (each a `PatternError` or
    documented in the module): no backreferences, atomic groups,
    possessive quantifiers, conditionals or `\N{..}`; repeat counts over
    32767; ASCII group names; `İ` and a few characters in caseless ranges
    fold differently; `[\W]`/`[\S]` inside brackets use nim-regex's class;
    after an empty match Python retries at the same place for a non-empty
    one (`a*?`), nim-regex moves on; nim-regex 0.26.1 fails an internal
    assertion on a lookaround inside a counted repeat (`((?<=a)x){2}`):
    reported as a `PatternError`, or, when only Void's exact `\b`/`\<`/`\>`
    lookarounds cause it, the pattern runs with nim-regex's word class
    (`approx`). `\B` matches an empty line, as in Python 3.14 (not 3.12).
    nim-regex extras `\p{Greek}`, `\x{263A}`, `\z` are accepted.
  - **Speed.** Each pattern compiles to two regexes: the exact one and a
    fast one with nim-regex's own `\w`/`\b`, used on ASCII text where the
    two agree (the exact `\b` lookarounds cost 3x). Both are written so
    nothing can match a line break (it is added to negated classes, `\s`
    leaves it out, `^ $ \A \Z` are multi-line anchors), which changes nothing
    inside a line and lets a whole-document search run over 64 KB chunks of
    whole lines with exactly the per-line results (per-line calls cost
    ~240 ns of nim-regex overhead each). Plain text skips the regex
    (`find` over the chunk), and so does ignorecase plain ASCII text on
    ASCII chunks (lower-cased compare). `:%s` builds each changed line once
    from the match offsets in its chunk and hands the old lines it already
    holds to the new `Document.replaceLinesFrom` (in place, no copies;
    `replaceLines` now calls it, `initLineBlock` takes `sink` seqs).
  - Bench (`bench search|subst`, 1M-line file; spike / Python / Vim in
    brackets): find all `ipsum` 40 ms (46 / 314 / 135), `\bip\w+m\b` 216 ms
    (230 / 1250 / 415), `\<ipsum\>` 183 ms, ignorecase `ipsum` 65 ms, no
    match 21 ms; `:%s/foo/bar/g` 164 ms with its undo record (139 without
    one / 195 / 399), `:%s/f(o+)/b\1r/g` 397 ms. 100 MB file: 81 ms literal,
    433 ms regex. What's left in `:%s` is allocating 2M line strings for the
    `LineBlock` (old and new); a packed block format would cut it if needed.
  - Tests: `tests/t_search.nim` (15) and the differential test
    `tests/test_voidcore_search.py` (19): random patterns from the supported
    syntax on random lines (ASCII, Latin, combining marks, CJK, odd spaces)
    with ignorecase/smartcase, comparing compile errors and case, spans,
    find-all (document / rows / first only), find-next, substitute (count,
    text, lines changed, last row, undo), confirm sessions and the search
    motions; ~97% of queries are compared exactly, the rest fall to the
    empty-match oracle. Plus the regex.toml patterns, a 6000-line document
    across chunk seams, the helpers and the gaps. In the CI `voidcore` job.
- **Fixed (Python):** `start_confirm` let `IndexError` escape for
  `\g<name>` with an unknown group (`:s/b/\g<nope>/c` crashed the editor);
  now a `PatternError` (test in `tests/test_regex_search.py`). Found by the
  differential test.
- Found with ASan: in Nim 2.2.14 (ORC), `return ""` after `result.add`
  leaks the half-built string (minimal repro in HANDOFF.md gotchas).
- **Milestone 8a: tokenizer and highlighter** (`voidcore/src/voidcore/syntax.nim`),
  a port of `void/ui/syntax.py` for all five languages (Python, C, C++,
  Rust, JavaScript): `tokenize` (stateful per line: `/* */` comments and
  Python triple-quoted strings carry over), `detectLanguage`, and
  `Highlighter` (per-document start-state cache cut back by every edit,
  bulk `LineBlock` and undo/redo through the document's listeners).
  Tokens are byte ranges + a `TokenKind` filled into a caller-owned seq,
  so drawing a line allocates nothing; scanning runs over UTF-8 bytes and
  only the character classes decode code points, with Python's meaning
  (`isalpha`, `isalnum`, `isdigit` exact on all 0x110000 code points under
  Python 3.14).
  - Tests: `tests/t_syntax.nim` (9; the cache always equals a fresh lex
    after random edits/undo/redo) and the differential
    `tests/test_voidcore_syntax.py` (30): 3000 random lines from fragments
    that hit every branch x every language x every start state, documents
    edited through both highlighters with a small sync distance, the
    character classes. In the CI `voidcore` job.
  - Bench (`bench syntax <file.py>`, Void's `editor.py` repeated to 1M
    lines): lex everything 0.76 s (Python ~7 s), one key + a 50-line view
    38 µs, far jump + 50 lines 0.45 ms.
- **Fixed (Python): the editor froze** on a line ending in `f"...\`: the
  f-string lexer stopped on a backslash with nothing after it and never
  advanced (typing `print(f"a\` hung Void on the next redraw). Test in
  `tests/test_tokenizer.py`. Found while porting.
- **Fixed (Python): typing after a jump into a big file was slow.** Past
  the state cache, every visible row resynced `SYNC_LINES` (1000) lines on
  its own, so a 50-row frame lexed 50,000 lines: ~180 ms per key at row
  500k of a 1M-line Python file. The resync now runs once into a second
  cache (the sync window) that the rows below reuse and extend and edits
  cut back: < 1 ms per key. As a bonus every row on screen agrees about
  an open string/comment (before, rows resyncing from different starts
  could disagree). Same design in Nim (far jump 46 ms -> 0.45 ms). Tests in
  `tests/test_tokenizer.py`.
- `Rope.addLine(row, dst)`: one descent when the line ends inside the leaf
  it starts in (the usual case); `Rope.line` uses it. `Document` typing +
  50-line fetch went from 18.0 to 8.2 µs per key.
- **Milestone 8b: fuzzy matcher** (`voidcore/src/voidcore/fuzzy.nim`), new
  (the Python editor has none): fzf-style scoring (match, start-of-component
  / boundary / camelCase bonuses, consecutive bonus, affine gap penalty,
  first character x2), smart case, positions in code points for
  highlighting. The best alignment is exact (dynamic programming over the
  window between the first possible start and the last possible end); past
  2^20 cells it falls back to fzf v1's greedy alignment. An ASCII byte
  prefilter rejects most non-matches without decoding (it gives up on
  non-ASCII text: the Kelvin sign folds to `k`). `fuzzyFilter` ranks by
  score, then shorter, then input order.
  - Tests: `tests/t_fuzzy.nim` (4) and `tests/test_voidcore_fuzzy.py` (12):
    the score must equal a brute force over every alignment (1500 random
    pattern/text sets), positions must spell the pattern and score that
    much; smart case, code points, finder ranking examples, the greedy
    fallback.
  - Bench (`bench fuzzy`, 200k synthetic paths): selective queries 8–14 ms,
    no match 7 ms, a one-letter query with 183k hits 88 ms (mostly the sort;
    a picker will narrow the previous hits as the query grows).
- **Milestone 8c: line diff** (`voidcore/src/voidcore/diff.nim`), new: Myers
  (linear-space middle-snake bisection after prefix/suffix trimming, minimal
  unless a work budget runs out, then plain replacement), patience (unique
  line anchors by LIS, Myers between), `diffIds` for any tokens,
  `diffChars` (in-line, code points), and `unifiedDiff` in
  `difflib.unified_diff`'s exact format.
  - Tests: `tests/t_diff.nim` (5) and `tests/test_voidcore_diff.py` (7):
    every script rebuilds `b`; Myers' cost equals the LCS table's minimum
    (2300 random cases); patience keeps a longest chain of unique anchors;
    the classic C-functions case reads as one hunk with patience; budget
    fallback; unified output byte-identical to difflib on difflib's own
    opcodes (600 cases, context 0–4).
  - Bench (`bench diff`, 1M-line file vs a copy with 1000 scattered edits):
    Myers 196 ms, patience 428 ms; two unrelated 100k-line files: Myers
    230 ms (budget), patience 27 ms.

- **Milestone 9: the editor layer and a Nim conformance runner.** Decision:
  port the mode layer now instead of driving motions/operators directly,
  because the conformance suite exercises it all (counts, registers, `.`,
  visual repeat, insert-mode auto-pairs/indent, `:s`, the search prompt)
  and P6 needs exactly this code; P6 adds only the terminal, drawing,
  files and tabs around it. New modules, each a port of its Python spec:
  - `keymap.nim` (`modes/keymap.py`): Vim notation parser, `Keymap` trie
    with bind/unbind, the default normal/visual/insert/text-object tables;
    a bracketed paste is one key made by `pasteKey` (Python: a `Paste`
    str subclass).
  - `view.nim` (`core/view.py`): `Cursor` (remembered column, `$`
    stickiness), `ViewSelection`, `Viewport`, `View` (cursor follows edits
    through a document listener; `close` detaches it).
  - `excmd.nim` (`modes/excmd.py`): ex ranges.
  - `operators.nim` (`edit/operators.py`): `Region` from motions, lines and
    selections (Vim's exclusive-linewise and `:h d` rules), `Registers`
    (unnamed, `0`, `1`-`9` shift, `-`, named + append, `_`, read-only
    `/ % :`; the system clipboard is a `Clipboard` hook the front end
    supplies, nil headless), delete/yank/change/indent/dedent, put
    (char/line/block, counts).
  - `editor.nim` (`modes/editor.py`, the key-handling half): normal,
    insert, visual char/line/block, `:` and `/` `?` prompts with
    incremental search, counts, `"x`, text objects, `.` (including visual
    repeat and the `"1p...` register walk), undo/redo, `:s` with every
    flag and confirm, `/find/repl/g(c)`, ranged `d y > <`, `:q` family,
    `:reg`, `:messages`, all 53 commands. Ex commands it doesn't know
    (`:w`, `:e`...) go to an `exHook` the front end will set; headless they
    are "Not an editor command". `newHeadless(lines, row, col)` builds one.
  - `headless.nim` (`headless.py`): cursor markers, `runKeys`, and
    `readKeys`, which does what `read_key` does to a key queue (ESC
    `[200~`...`ESC [201~` = paste, ESC `[I` / `[O` = focus, otherwise the
    peeked keys go back).
  - `chars.nim` gains Python-exact `isprintable`, upper/lower properties,
    `swapcase` (full case mappings), `strip`, code-point slicing.
  - Runner `voidcore/tests/conformance.nim`: `nimble conformance`, also
    run by `nimble test` (both node sizes) and `nimble sanitize`. Output
    and exit code match `python -m void --headless-test`; `--json` prints
    each case's end state, `--dump` the parsed cases. The case files are
    read by a small TOML-subset reader (no new dependency; strings in all
    four forms, booleans, integers, `[[case]]`). **Result: 558 of 558
    cases pass** (release, tiny nodes, ASan/UBSan, no leaks).
  - Tests: `tests/t_editor.nim` (18: keymap, ranges, registers with a
    clipboard hook, key reader, editor flows, `exHook`, message cap,
    `close`) and the differential `tests/test_voidcore_editor.py` (18):
    2000 random key sessions (motions, operators, text objects, registers,
    insert text with Unicode, visual modes, `.`, undo/redo, 41 ex commands
    including confirm and unusual delimiters, searches and replaces,
    pastes, focus events) run through both editors and must end in the
    same text, cursor and remembered column, mode, modified, running,
    command line, registers, messages, search query, selection, pager and
    undo/redo state; every conformance case must give the same end state
    in both (pass or fail alike); the TOML reader must equal `tomllib` on
    all case files. Mutation-checked: an auto-pair rule, the `J` spacing
    rule and the normal-mode cursor clamp each fail it. In the CI
    `voidcore` job.
  - Bench (`bench editor`, row 500k of the 1M-line file, each key plus a
    50-line fetch as a frame would do): typing 13.7 µs/key p50 (18.6 p99),
    motions 10 µs, `x u` 11 µs, `ciw` + `.` 10 µs (34 p99), `Vjjd u`
    9.4 µs; `/ipsum<CR>` 40 ms (a whole-file find), `n` microseconds;
    `:%s/ipsum/IPSUM/g` through the editor 173 ms (Vim 399), its undo
    55 ms. The Python app is ~52 µs per key + frame.
  - A whole-file range (`:%s`) passes no row list to `substitute`, so it
    takes the chunked whole-document path: first version 845 ms.
- **Fixed (Python): a special key right after ESC was lost in headless
  runs.** `read_key` peeks after ESC for a paste or focus sequence and puts
  the peeked keys back; a special key (`KEY_DC`) went back through
  `curses.ungetch`, which can't reach `FakeScreen`, so `<Esc><Del>` in a
  conformance case or test dropped the `<Del>`. `FakeScreen.unget_key`
  now takes it (the real terminal path is unchanged). Test in
  `tests/test_headless.py`.
- **Fixed (Python): a non-ASCII digit crashed the editor.** Counts took any
  `str.isdigit()` character, and `int("²")` then raised. Counts are ASCII
  digits now (as in Vim; Nim the same), and so are ex range numbers
  (`excmd.py`; Python's `\d` matched other scripts' digits). Test in
  `tests/test_headless.py`.
- **P5 wrap-up: the core against the §2.4 targets** (1M-line / 100 MB files,
  2026-11-27; spike / Vim 9.2 in brackets): open 100 MB 84–89 ms (77 / 92),
  RSS 128 MB (120 / 139); 200 edits + undo + redo 0.81 ms (0.3 / 1.2);
  typing + 50-line fetch 8.1 µs/key through `Document`, 13.7 µs through the
  whole editor (21.5); `:%s/foo/bar/g` 170 ms core, 173 ms through `:%s`
  (139 / 399); find all 39 ms (46 / 135); regex `\bip\w+m\b` 192 ms
  (230 / 415). Every target holds; the `Document` undo bookkeeping costs
  `:%s` ~30 ms over the bare rope. Not done, by plan: the `SnapshotReader`
  (with its TSan test) waits for the first background reader (P7 agent or
  a background parse); UTF-16 summaries were cut (compute on demand).

## Phase 4: Nim spike + agent-eval harness (commit 22ce1e9, pushed, not tagged)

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

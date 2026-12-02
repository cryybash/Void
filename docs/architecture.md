# Architecture

How Void is put together, for contributors. Start with
[CONTRIBUTING.md](../CONTRIBUTING.md) for the workflow and the tests.

## Overview

```
                ┌──────────────────────────────────────────────┐
  terminal ───► │ front end: input parser, layout, panes,      │ ──► terminal
  (keys, mouse, │ renderer (diff of cell grids), event loop    │     (escape codes)
   paste, focus)└───────────────┬──────────────────────────────┘
                                │ keys as strings ("dd", "<C-d>")
                ┌───────────────▼──────────────────────────────┐
                │ Editor: modes, keymap trie, counts,          │
                │ operators, registers, "." repeat, ex         │
                └───────────────┬──────────────────────────────┘
                                │ motions / text objects / search
                ┌───────────────▼──────────────────────────────┐
                │ Document: text + undo tree; every change is  │
                │ an Edit(start, end, text) applied in order   │
                └──────────────────────────────────────────────┘
```

The layers only depend downward. The editor never draws or reads the
terminal, so the whole editor runs headless in tests: feed keys, read the
text and cursor back.

Both builds have the same layers. The Python build (`void/`) came first;
the Nim build (`voidcore/`) reimplements it with the same semantics and is
tested against it.

## The Document contract

`Document` is the contract both builds keep exactly.

- Positions are `(row, col)` in code points. An edit is
  `Edit(start, end, text)`: replace the range with `text`.
- A changeset is applied in order. Each applied edit stores its inverse, so
  undo never copies the file.
- `begin()`/`commit()` group edits into one undo step (a `Revision`) and
  nest. Empty steps vanish (a no-op never kills redo). An identical
  replacement is not an edit. `begin(join=true)` joins with the previous
  step.
- The undo history is a tree with branches. Each revision records its
  `origin` (`"user"`, `"agent:arwen"`) and the cursor before and after.
- Anchors and listeners are mapped through every edit. The crash journal,
  the agent mirror and the views are all listeners.
- `max_undo` prunes the oldest steps by re-rooting the tree.
- Bulk whole-line replacements (`:s`) are stored as one `LineBlock` instead
  of thousands of edits, and listeners receive the block once.

In Nim the text lives in a rope (B-tree of ~1 KB leaves with line-count
summaries), so opening, editing and line lookup stay fast on 100 MB files.

## Key flow

`Editor.handleKey(k)` routes a key to the pager, a prompt or the current
mode. In normal mode: count digits, then a lookup in the keymap trie.

- `operator:` sets a pending operator; typing it twice means whole lines.
- `motion:` moves, or completes the pending operator through
  `region_from_motion` (exclusive / inclusive / linewise, Vim's rules).
- `command:` runs inside a document transaction. Commands that enter insert
  mode leave the step open until `<Esc>`, so a whole insert is one undo
  step.
- `.` replays the recorded keys of the last change, including typed text.

`:` and `/` are editor modes (the command line is editor state); ex ranges
are parsed in `excmd`.

## Nim build (`voidcore/`)

```
voidcore/src/voidcore/   the core library, no UI
  rope.nim               rope (B-tree), line index, slices
  changeset.nim          Edit, LineBlock, inverses
  document.nim           Document: undo tree, anchors, listeners
  fileio.nim             load/save: line endings, BOM, encoding, atomic writes
  textwidth.nim          display width (tabs, wide, combining), unicodedb
  motions.nim            every motion as a pure function
  textobjects.nim        Vim's text-object algorithms
  search.nim             patterns (nim-regex + Vim's \< \> \c \C), :s, confirm
  syntax.nim             stateful tokenizer + highlighter cache
  fuzzy.nim, diff.nim    fuzzy file matching, line diff (for agent hunks)
  keymap.nim, view.nim, excmd.nim, operators.nim, editor.nim
                         the mode layer: the whole Editor
  agent.nim              Void Agent Protocol host (no I/O): mirror, proposals,
                         hunks, access rules
  headless.nim           drive an Editor without a terminal
voidcore/src/voidui/     the terminal front end
  term.nim               raw mode, input parser, cell grid, diff renderer
  vt.nim                 VT100/xterm emulator for programs in a pane
  pty.nim                spawn in a pseudo-terminal (+ the agent socket on fd 3)
  app.nim                poll loop, layout, key and mouse routing, review lock
  draw.nim, theme.nim    frame drawing, themes (Ctrl-T cycles; gwen-swarm palettes) and [colors]
  files.nim              file/tab ex commands, external-change detection
  config.nim, state.nim  config.toml, private state dir (0700/0600)
  journal.nim            crash journal (same format as Python's)
  undofile.nim           persistent undo
  clipboard.nim          system clipboard tools, OSC 52
  panel.nim              Arwen's panel and review keys
  termpane.nim           the Ctrl-/ shell pane
  finder.nim             the Ctrl-F file finder
  hud.nim                HUD and splash
voidcore/src/voidapp.nim the `void` binary
voidcore/tests/          t_*.nim unit tests, conformance.nim, *_cli.nim helpers
                         for the differential tests
```

The poll loop sleeps in `poll()` on the terminal, the panes' PTYs, the
agent socket and a self-pipe (for `SIGWINCH`), with a timeout only when
something is due (the escape-key timeout, the file-check interval, the HUD
clock). It draws only when something changed, and the renderer writes only
the cells that differ from the last frame.

## Python build (`void/`)

```
void/core/      document, view, fileio, textwidth, recent, state, clipboard, swap, undofile
void/edit/      motions, textobjects, operators
void/modes/     keymap, editor, excmd, search
void/ui/        syntax, display, screen (curses + FakeScreen), eventloop, input, messages,
                splash, aesthetics (HUD)
void/features/  terminal (inline shell), file_finder
void/app.py     curses setup, layout, main loop
void/headless.py
```

Layers: `core` ← `edit` ← `modes` ← `ui` / `app`; a lower layer never
imports a higher one. Runtime dependencies: the standard library only.

## The agent

Arwen is a separate process. Void runs her REPL in a pseudo-terminal in the
panel and talks to her over a socketpair passed as her fd 3: JSON-RPC 2.0,
one object per line. Void mirrors buffers to her (subject to the access
rules), and her edits come back as proposals that Void splits into hunks
for review. Full specification: [agent-protocol.md](agent-protocol.md).

## Testing strategy

- **Conformance suite** (`tests/conformance/*.toml`, 558 cases): the
  implementation-neutral definition of Vim behaviour, run by both builds
  and checked against real Vim (`tests/vim_oracle.py`).
- **Differential tests** (`tests/test_voidcore_*.py`): random sessions,
  files and patterns run through both builds, which must agree exactly.
- **Property tests** (hypothesis): edits against a string model, undo-all
  restores the original, the cursor stays in bounds.
- **Frame and PTY tests**: rendered frames on a fake screen; the real
  binaries in a pseudo-terminal, including idle-CPU checks.
- **Sanitizers**: the Nim tests also run under ASan and UBSan.

## Further reading

- `spike/REPORT.md`: the rope vs piece-table spike and the numbers behind
  the Nim design.
- `CHANGELOG.md`: what changed, release by release.
- [g4-parity.md](g4-parity.md): Nim vs Python, feature by feature.

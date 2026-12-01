# Privacy

Void is private by design. This page lists everything it stores, every
process it starts, and every way text can leave the editor, so you can
check the claims instead of trusting them.

## The short version

- **No telemetry, analytics, crash reporting or update checks.** Void makes
  no network connections of its own.
- **Your files are yours.** Apart from your own files, everything Void keeps
  lives under `$XDG_STATE_HOME/void/` (default `~/.local/state/void/`), in
  owner-only directories (`0700`) and files (`0600`), with size and age
  limits, cleaned up automatically.
- **Anything that keeps extra copies of your text is opt-in**, with one
  exception that matches Vim: the crash-recovery journal is on by default,
  and deleted as soon as you save or quit normally.
- **Sensitive files are never copied anywhere automatically.** Files that
  match `sensitive_paths` (by default `.env`, `.env.*`, `*.key`, `*.pem`,
  `id_rsa*`, `id_ed25519*`, `*secret*`) are never journaled, never kept in
  undo history, never added to recent files, never copied to the clipboard
  without you asking, and never shown to Arwen.

## What is stored, and where

| What | Where | When | Limits |
|------|-------|------|--------|
| Recent files (paths only) | `state/void/recent.json` | On open | `max_recent_files` (20); `0` keeps none |
| Crash-recovery journal (your unsaved edits) | `state/void/swap/<hash>.jsonl` | While a buffer has unsaved changes (`swap_journal`, **on**) | Deleted on save, close and normal exit; compacted at `swap_max_mb`; leftovers deleted after `swap_max_age_days` |
| Persistent undo history (includes deleted text) | `state/void/undo/<hash>.json` | On save (`persistent_undo`, **off**) | `persistent_undo_max_steps`; deleted after `persistent_undo_max_age_days`, or when the file changed elsewhere |
| Your settings | `~/.config/void/config.toml` | Only when you write it (`:config`) | |

File names in `swap/` and `undo/` are hashes, so a directory listing
doesn't reveal which files you edited. Directories are created `0700` and
files `0600`, whatever your `umask` is.

Nothing else is written: no logs, no history of commands or searches, no
cache. The shell pane's scrollback, the file finder's listing, the registers
and Arwen's panel history live in memory only and are gone when Void exits.

## Processes Void starts

| Process | When | What it gets |
|---------|------|--------------|
| `wl-copy`/`wl-paste`, `xclip`, `xsel` or `pbcopy`/`pbpaste` | Only when the clipboard is used (`"+`, `"*`, or the `clipboard` setting) | The copied text on standard input, never on its command line |
| Your `$SHELL` | When you press `<C-t>` | No buffer text, no agent socket; a normal terminal |
| Arwen (`[agent] command`) | Only when you press `<C-a>` or run `:arwen` | See below |

Void never starts a model server, a language server, or anything else on
its own.

## Arwen, the local agent

Arwen runs on your machine. Void talks to her over a private socket handed
to her process (file descriptor 3), never over the network. What she can
see is decided by Void, not by her:

- She sees the text of open buffers only while she has a model that is local.
  If she reports no model, a model that isn't local, or doesn't say, she gets
  **no buffer text** unless you set `[agent] allow_remote = true`.
- She never sees a sensitive file, or a buffer bigger than
  `[agent] max_sync_bytes`.
- Her edits are proposals. Nothing changes in your buffer until you accept
  it, and she can't quit Void.
- `[agent] keys = false` and `[agent] ex = false` take away her ability to
  send keys or run ex commands; `[agent] enabled = false` turns her off.

The protocol is documented in [agent-protocol.md](agent-protocol.md).

## The clipboard

With the default `clipboard = "off"`, the system clipboard is used only when
you name `"+` or `"*`. OSC 52 (copying through the terminal, useful over
SSH) is off unless you set `osc52 = true`, and Void never *reads* the
clipboard through the terminal. `:reg` shows Void's registers without
reading the system clipboard.

## Checking it yourself

- `ls -la ~/.local/state/void ~/.local/state/void/*` shows everything Void
  keeps, with permissions.
- `strace -f -e trace=network void FILE` shows that the editor opens no
  network sockets.
- The privacy behaviour is covered by tests: permissions, sensitive paths,
  clean-up, limits, and the agent's access rules (`tests/test_swap.py`,
  `tests/test_undofile.py`, `voidcore/tests/t_journal.nim`,
  `voidcore/tests/t_agent.nim`, among others).

Found something that contradicts this page? Please report it as described
in [SECURITY.md](../SECURITY.md).

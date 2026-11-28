# Arwen in Void

*Nim build.* Arwen is a local coding agent: a separate program with its own
interactive REPL, voice and memory, whose language model runs on your own
machine. Void doesn't contain a model. It runs Arwen's REPL in a panel and
lets her work on your open buffers, with every change she makes waiting
for your approval.

There is one Arwen with two front doors: in her own terminal she is a
chat-and-tools agent; inside Void she is the same agent, plus she can see
your buffers live and propose edits to them.

## Setting up

1. Install Arwen so that `arwen` is on your `PATH` (or point
   `[agent] command` at her launcher). She brings her own model setup.
2. Start Void and press `<C-a>`. Her panel opens on the right and her REPL
   starts in it. `<C-a>` again moves you back to the editor.

To put the panel at the bottom, or change its size:

```toml
[agent]
panel = "bottom"
panel_size = 15
```

Any other program can sit in the panel too (`[agent] command`); if it
doesn't speak the protocol it is simply a terminal program there.

## Talking to her

- Type in her panel as you would in her own terminal: chat, slash commands,
  everything her REPL does. `<C-c>` interrupts her.
- From the editor: `:arwen explain this function` sends the text as if typed.
- Voice: `<F9>` is push-to-talk (in the editor and in her panel);
  `:arwen voice` turns her spoken replies on or off, `:arwen wake` toggles
  wake-word listening, `:arwen mute` stops her speaking. Her voice and ears
  run in her own process.

## What she sees

While connected, Void mirrors to her the open buffers (including unsaved
text), which one is active, where your cursor and selection are, and the
mode you're in. Void decides what she may see:

- Only while her model is **local**. A model she reports as not local gets no
  buffer text unless you set `[agent] allow_remote = true`.
- Never a file matching `sensitive_paths`, never a buffer larger than
  `[agent] max_sync_bytes`.

## Reviewing her changes

When she edits a file, the change doesn't touch your buffer. Instead:

1. The file opens (or comes to the front) when you're not typing.
2. Her changes appear in place, split into hunks: removed lines struck
   through (`-`), new lines below them (`+`). The hunk under review is
   highlighted.
3. **The screen locks** in review mode. The top row shows the buttons:

| Key | Action |
|-----|--------|
| `A` | Accept all |
| `Y` | Accept this hunk, go to the next |
| `r` | Reject this hunk, go to the next |
| `R` | Reject all |
| `S` | Skip to the next hunk (wraps round) |
| `Q` | Quit the review, rejecting what is left |

Scroll with the wheel or `<PageUp>`/`<PageDown>` to read around a change;
the highlighted hunk stays the one `Y`/`r` act on. Everything else is
blocked until you've decided, then the lock lifts by itself.

4. When everything is decided, she is told exactly what you accepted. If you
   accepted something and had no unsaved changes of your own when she
   proposed, Void writes the file (`[agent] save_accepted`).

**After a rejection she stops and asks.** Whenever you reject anything, she
is told not to write code again right away but to ask you why and what you
want instead, and to wait for your answer. If a file is closed before you
decided, she is told nothing was applied (and nobody rejected it), and asks
whether you still want the change.

If you edit lines a hunk touches before deciding, that hunk becomes stale
and can't be applied; she is told so.

Prefer to decide later? Review mode can also be driven by ex commands:
`:accept`, `:reject` (the hunk at the cursor), `:accept!`, `:reject!` (all),
`:hunks` (list). `[agent] review = false` turns review off entirely.

## Limits on what she can do

- Her edits are always proposals (with `review` on).
- She can send keys and run ex commands (`[agent] keys`, `[agent] ex`) but
  can never quit Void; those run as one undo step tagged as hers.
- She can't see or touch the shell pane.

## Troubleshooting

| Symptom | Likely cause |
|---------|--------------|
| `<C-a>` shows "Can't start 'arwen'" | `arwen` isn't on `PATH`; set `[agent] command` |
| The panel works but she can't see buffers | Her Void bridge isn't on, or her model isn't reported as local |
| `<F9>` says she isn't connected | She is running without the bridge (`VOID_AGENT_FD` not used) |
| A change shows as stale | You edited those lines after she proposed |

For implementers: the wire protocol is in [agent-protocol.md](agent-protocol.md).

# Agent eval harness (P4, dev tool, not shipped)

Measures how well a local model edits Void's code, so P7 can pick the edit
format and settings for the live-buffer agent. It talks **only to a local
llama.cpp server** (`llama-server`, loopback addresses only, HTTP proxies
ignored). The prompts contain this repository's files and nothing else.

> **Do not run it until the owner says the GPU / llama.cpp is free for Void.**
> Everything here was built and tested against `fake_server.py`.

## What it measures

32 realistic edits to Void's own code (`tasks.py`), frozen at the tag in
`fixtures/TAG`. They span module constants, new functions/methods, method
edits, multi-place renames, long-file edits in `editor.py` (~25k tokens) and a
TOML conformance case. Each task runs in four **edit formats**:

| format | the model… |
|---|---|
| `tool` | calls `str_replace(path, old_str, new_str)` (multi-turn; errors are reported back) |
| `blocks` | writes SEARCH/REPLACE blocks |
| `function` | returns the whole new function / method / class (22 tasks have a unit) |
| `file` | returns the whole new file |

These run with **thinking off/on** (`chat_template_kwargs.enable_thinking`,
Qwen-style) and at several **context sizes** (`--context 0,8k,16k,32k`: the
prompt is padded with other repo files; tasks that can't fit are reported as
"too big", not as failures).

Per row: **valid** (an edit applied and the file still parses), **correct**
(same AST as the reference, ignoring formatting, comments and docstrings),
**tests passed** (optional behaviour tests, so equivalent solutions count),
median latency, tokens/s (llama.cpp `timings`), output and prompt tokens, and
failed tool calls.

## Run (after the owner's go)

```bash
# llama-server must already run with a context at least as big as the largest --context
uv run python -m tools.agent_eval --base-url http://127.0.0.1:8080 --label qwen36-35b \
    --formats tool,blocks,function,file --think off,on --context 0,8k,16k,32k
# add --run-tests to also run behaviour tests (executes model-written code in a temp dir)
# add --model NAME when the server runs several models (router mode)
```

Results go to `tools/agent_eval/results/<date>-<label>/` (`summary.md`,
`attempts.jsonl` with every attempt, `meta.json`). That folder is git-ignored.
Full matrix: 32 tasks × 4 formats × 2 × 4 = up to 1024 requests; start with
`--tasks` / `--formats` subsets.

## Files

- `tasks.py`: tasks + reference edits; `fixtures/` (frozen files) made by `make_fixtures.py`
- `formats.py`: prompts and reply parsing/applying per format
- `checks.py`: AST / TOML comparison, optional behaviour tests
- `client.py`: llama.cpp client (loopback only)
- `runner.py` / `__main__.py`: the matrix, summary
- `fake_server.py`: oracle / noisy / sloppy fake server for `tests/test_agent_eval.py`

"""Run the eval matrix (tasks x formats x thinking x context) against a local
llama.cpp server and write attempts.jsonl + summary.md.

    uv run python -m tools.agent_eval --base-url http://127.0.0.1:8080 \\
        [--model NAME] [--formats tool,blocks,function,file] [--think off,on] \\
        [--context 8k,16k,32k] [--tasks id,id...] [--repeat 1] [--run-tests] [--label NAME]

Only run with the owner's go: it keeps the GPU busy for a long time.
"""

import argparse
import datetime
import json
import os
import statistics
import sys
import time

from tools.agent_eval import checks, formats
from tools.agent_eval.client import ClientError, LlamaClient
from tools.agent_eval.tasks import FIXTURES, TASKS, TASKS_BY_ID, expected_text, fixture_text

HERE = os.path.dirname(os.path.abspath(__file__))
MAX_TOOL_ROUNDS = 6
CONTEXT_FILES = [  # padding for the context-size runs, in order
    "void/modes/editor.py", "void/core/document.py", "void/core/fileio.py",
    "void/core/view.py", "void/core/textwidth.py", "void/core/clipboard.py",
    "void/ui/eventloop.py", "void/core/state.py", "void/core/recent.py",
    "void/modes/excmd.py", "void/ui/messages.py", "void/config/settings.py",
]


def parse_ctx(s):
    s = s.strip().lower()
    return int(float(s[:-1]) * 1024) if s.endswith("k") else int(s)


def build_context(task, budget_tokens, count_tokens):
    """Other fixture files (whole) until about `budget_tokens` tokens."""
    parts, used = [], 0
    for path in CONTEXT_FILES:
        if path == task["path"] or used >= budget_tokens:
            continue
        text = f"File `{path}`:\n```python\n{fixture_text(path)}```\n"
        n = count_tokens(text)
        if used + n > budget_tokens:
            # take the head of the file to fill the rest
            keep = int(len(text) * (budget_tokens - used) / max(n, 1))
            if keep > 200:
                parts.append(text[:keep] + "\n(…truncated)\n```\n")
                used = budget_tokens
            continue
        parts.append(text)
        used += n
    return "\n".join(parts), used


def _usage(resp):
    u = resp.get("usage") or {}
    t = resp.get("timings") or {}
    return {
        "prompt_tokens": u.get("prompt_tokens") or t.get("prompt_n") or 0,
        "completion_tokens": u.get("completion_tokens") or t.get("predicted_n") or 0,
        "predicted_ms": t.get("predicted_ms") or 0.0,
        "prompt_ms": t.get("prompt_ms") or 0.0,
        "latency": resp.get("_latency", 0.0),
    }


def _message(resp):
    try:
        return resp["choices"][0]["message"]
    except (KeyError, IndexError, TypeError):
        raise ClientError(f"unexpected response: {str(resp)[:200]}") from None


THINK_BUDGET = 4096   # output tokens reserved for reasoning when thinking is on


def output_budget(client, task, fmt, think, original):
    """Output tokens to reserve in a fixed context: what the answer needs."""
    if fmt == "file":
        need = int(client.count_tokens(original) * 1.1) + 512
    elif fmt == "function":
        need = 2048
    else:
        need = 1024
    return need + (THINK_BUDGET if think else 0)


def run_attempt(client, task, fmt, think, ctx_tokens, max_tokens, run_tests):
    rec = {"task": task["id"], "format": fmt, "think": think, "context": ctx_tokens,
           "valid": False, "correct": False, "test": None, "error": None, "tool_errors": 0,
           "rounds": 0, "prompt_tokens": 0, "completion_tokens": 0, "latency": 0.0,
           "predicted_ms": 0.0, "reasoning_chars": 0}
    if fmt == "function" and not task["unit"]:
        rec["error"] = "n/a"
        return rec
    original = fixture_text(task["path"])
    base_msgs = formats.build_messages(task, fmt, original)
    base_tokens = client.count_tokens(base_msgs[0]["content"] + base_msgs[1]["content"])
    pad = 0
    context = ""
    if ctx_tokens:
        room = ctx_tokens - output_budget(client, task, fmt, think, original) - base_tokens - 256
        if room < 0:
            rec["error"] = "too big for this context"
            return rec
        context, pad = build_context(task, room, client.count_tokens)
        # never ask for more output than the context has left
        max_tokens = max(256, min(max_tokens, ctx_tokens - base_tokens - pad - 128))
    rec["context_padding"] = pad
    messages = formats.build_messages(task, fmt, original, context)
    text = original
    try:
        if fmt == "tool":
            applied = 0
            for _ in range(MAX_TOOL_ROUNDS):
                resp = client.chat(messages, tools=[formats.STR_REPLACE_TOOL], think=think,
                                   max_tokens=max_tokens)
                _add_usage(rec, resp)
                msg = _message(resp)
                calls = msg.get("tool_calls") or []
                if not calls:
                    break
                messages.append({"role": "assistant", "content": msg.get("content") or "",
                                 "tool_calls": calls})
                for call in calls:
                    fn = call.get("function") or {}
                    try:
                        args = json.loads(fn.get("arguments") or "{}")
                    except json.JSONDecodeError:
                        args = None
                    if fn.get("name") != "str_replace":
                        new, err = None, f"unknown tool {fn.get('name')!r}"
                    else:
                        new, err = formats.apply_tool_call(text, task["path"], args)
                    if err:
                        rec["tool_errors"] += 1
                    else:
                        text, applied = new, applied + 1
                    messages.append({"role": "tool", "tool_call_id": call.get("id", ""),
                                     "content": f"error: {err}" if err else "ok"})
            if applied == 0:
                rec["error"] = "no successful str_replace call"
                text = None
        else:
            resp = client.chat(messages, think=think, max_tokens=max_tokens)
            _add_usage(rec, resp)
            reply = formats.strip_thinking(_message(resp).get("content") or "")
            if fmt == "blocks":
                text, rec["error"] = formats.apply_blocks(original, reply)
            elif fmt == "function":
                text, rec["error"] = formats.apply_function(original, reply, task["unit"])
            else:
                text, rec["error"] = formats.apply_file(reply)
    except ClientError as e:
        rec["error"] = f"server: {e}"
        text = None
    if text is not None:
        rec["valid"] = checks.parses(task["path"], text)
        if not rec["valid"]:
            rec["error"] = rec["error"] or "result does not parse"
        rec["correct"] = rec["valid"] and checks.same(task["path"], text, expected_text(task))
        if run_tests and rec["valid"] and task.get("test"):
            rec["test"], detail = checks.run_test(task, text)
            if not rec["test"]:
                rec["test_detail"] = detail
    return rec


def _add_usage(rec, resp):
    u = _usage(resp)
    rec["rounds"] += 1
    for k in ("prompt_tokens", "completion_tokens", "predicted_ms", "latency"):
        rec[k] += u[k]
    msg = (resp.get("choices") or [{}])[0].get("message") or {}
    rec["reasoning_chars"] += len(msg.get("reasoning_content") or "")


def summarize(records):
    """Rows per (format, think, context): rates and medians."""
    groups = {}
    for r in records:
        if r["error"] == "n/a":
            continue
        groups.setdefault((r["format"], r["think"], r["context"]), []).append(r)
    rows = []
    for (fmt, think, ctx), rs in sorted(groups.items(), key=lambda kv: str(kv[0])):
        ran = [r for r in rs if r["error"] != "too big for this context"]
        if not ran:
            continue
        tested = [r for r in ran if r["test"] is not None]
        tps = [r["completion_tokens"] / (r["predicted_ms"] / 1000) for r in ran if r["predicted_ms"]]
        rows.append({
            "format": fmt, "think": think, "context": ctx, "n": len(ran),
            "skipped_too_big": len(rs) - len(ran),
            "valid": sum(r["valid"] for r in ran) / len(ran),
            "correct": sum(r["correct"] for r in ran) / len(ran),
            "tests_passed": (sum(bool(r["test"]) for r in tested) / len(tested)) if tested else None,
            "latency_med": statistics.median(r["latency"] for r in ran),
            "tok_s_med": statistics.median(tps) if tps else None,
            "completion_med": statistics.median(r["completion_tokens"] for r in ran),
            "prompt_med": statistics.median(r["prompt_tokens"] for r in ran),
            "tool_errors": sum(r["tool_errors"] for r in ran),
        })
    return rows


def write_summary(path, rows, meta):
    with open(path, "w") as f:
        f.write(f"# Agent eval: {meta['label']} ({meta['date']})\n\n")
        for k in ("model", "server_n_ctx", "tasks", "repeat", "max_tokens", "run_tests"):
            f.write(f"- {k}: {meta.get(k)}\n")
        f.write("\n| format | think | context | n | valid | correct (AST) | tests passed | "
                "latency (med) | tok/s (med) | output tokens (med) | prompt tokens (med) | tool errors | too big |\n")
        f.write("|" + "---|" * 13 + "\n")
        for r in rows:
            tp = "" if r["tests_passed"] is None else f"{r['tests_passed']:.0%}"
            tok = "" if r["tok_s_med"] is None else f"{r['tok_s_med']:.1f}"
            f.write(f"| {r['format']} | {r['think']} | {r['context'] or 'file only'} | {r['n']} | "
                    f"{r['valid']:.0%} | {r['correct']:.0%} | {tp} | {r['latency_med']:.1f} s | {tok} | "
                    f"{r['completion_med']:.0f} | {r['prompt_med']:.0f} | {r['tool_errors']} | "
                    f"{r['skipped_too_big']} |\n")


def main(argv=None):
    ap = argparse.ArgumentParser(prog="python -m tools.agent_eval", description=__doc__,
                                 formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--base-url", required=True, help="local llama-server, e.g. http://127.0.0.1:8080")
    ap.add_argument("--model", default=None, help="model name (router mode); default: what the server runs")
    ap.add_argument("--formats", default=",".join(formats.FORMATS))
    ap.add_argument("--think", default="off,on", help="off,on (Qwen-style enable_thinking)")
    ap.add_argument("--context", default="0", help="e.g. 0,8k,16k,32k (0 = the file only)")
    ap.add_argument("--tasks", default="all")
    ap.add_argument("--repeat", type=int, default=1)
    ap.add_argument("--max-tokens", type=int, default=8192)
    ap.add_argument("--timeout", type=float, default=900.0, help="seconds per request")
    ap.add_argument("--run-tests", action="store_true",
                    help="also run behaviour tests (executes model-written code in a temp dir)")
    ap.add_argument("--label", default="run")
    ap.add_argument("--out", default=os.path.join(HERE, "results"))
    args = ap.parse_args(argv)

    client = LlamaClient(args.base_url, args.model, timeout=args.timeout)
    fmts = [f.strip() for f in args.formats.split(",") if f.strip()]
    for f in fmts:
        if f not in formats.FORMATS:
            ap.error(f"unknown format {f}")
    thinks = [{"on": True, "off": False}[t.strip()] for t in args.think.split(",")]
    ctxs = [parse_ctx(c) for c in args.context.split(",")]
    tasks = TASKS if args.tasks == "all" else [TASKS_BY_ID[t] for t in args.tasks.split(",")]
    n_ctx = client.n_ctx()
    if n_ctx and max(ctxs) > n_ctx:
        sys.exit(f"server context is {n_ctx} tokens; start llama-server with -c {max(ctxs)} or more")

    date = datetime.date.today().isoformat()
    outdir = os.path.join(args.out, f"{date}-{args.label}")
    os.makedirs(outdir, exist_ok=True)
    meta = {"label": args.label, "date": date, "model": args.model or "(server default)",
            "server_n_ctx": n_ctx, "tasks": len(tasks), "repeat": args.repeat,
            "max_tokens": args.max_tokens, "run_tests": args.run_tests,
            "fixtures": open(os.path.join(FIXTURES, "TAG")).read().strip()}
    records = []
    total = len(tasks) * len(fmts) * len(thinks) * len(ctxs) * args.repeat
    done = 0
    t0 = time.monotonic()
    with open(os.path.join(outdir, "attempts.jsonl"), "w") as log:
        for ctx in ctxs:
            for think in thinks:
                for fmt in fmts:
                    for task in tasks:
                        for rep in range(args.repeat):
                            rec = run_attempt(client, task, fmt, think, ctx, args.max_tokens,
                                              args.run_tests)
                            rec["repeat"] = rep
                            records.append(rec)
                            log.write(json.dumps(rec) + "\n")
                            log.flush()
                            done += 1
                            mark = ("n/a" if rec["error"] == "n/a" else
                                    "big" if rec["error"] == "too big for this context" else
                                    "ok " if rec["correct"] else "val" if rec["valid"] else "ERR")
                            print(f"[{done}/{total} {time.monotonic() - t0:6.0f}s] {mark} {fmt:8} "
                                  f"think={think!s:5} ctx={ctx:<6} {task['id']}"
                                  + (f"  ({rec['error']})" if rec["error"] and not rec["valid"] else ""),
                                  flush=True)
    rows = summarize(records)
    write_summary(os.path.join(outdir, "summary.md"), rows, meta)
    with open(os.path.join(outdir, "meta.json"), "w") as f:
        json.dump(meta, f, indent=1)
    print("wrote", outdir)
    return rows

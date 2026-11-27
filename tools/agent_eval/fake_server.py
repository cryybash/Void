"""A fake llama-server for testing the harness without a model or GPU.

Modes:
  oracle  answers every task correctly in whatever format was asked
  noisy   correct, but in awkward shapes a real model produces: "./" paths,
          extra prose around blocks, a method returned without its class
          indentation, a <think> block
  sloppy  wrong in each format: search text that isn't in the file, no code
          block, a file that doesn't parse, a tool call to a missing path
Serves /props, /tokenize and /v1/chat/completions on 127.0.0.1 only.
"""

import ast
import json
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

from tools.agent_eval import formats
from tools.agent_eval.tasks import TASKS, expected_text


def _task_for(prompt):
    for t in TASKS:
        if f"Task: {t['instruction']}" in prompt:
            return t
    raise KeyError("no task matches the prompt")


def _format_for(body, prompt):
    if body.get("tools"):
        return "tool"
    if "SEARCH/REPLACE" in prompt:
        return "blocks"
    if "complete new version of the" in prompt:
        return "function"
    return "file"


def _unit_source(text, unit):
    node = formats._find_unit(ast.parse(text), unit)
    first = min([d.lineno for d in node.decorator_list] + [node.lineno])
    return "".join(text.splitlines(keepends=True)[first - 1:node.end_lineno])


def line_edits(text, edits):
    """Reference edits widened to whole lines (SEARCH/REPLACE blocks are line-based)."""
    out = []
    for old, new in edits:
        i = text.index(old)
        a = text.rfind("\n", 0, i) + 1
        j = i + len(old)
        b = j if (j > 0 and text[j - 1] == "\n") else (text.find("\n", j) + 1 or len(text))
        search = text[a:b]
        replace = text[a:i] + new + text[j:b]
        out.append((search, replace))
        text = text[:a] + replace + text[b:]
    return out


def answer(body, mode):
    msgs = body["messages"]
    prompt = next(m["content"] for m in msgs if m["role"] == "user")
    task = _task_for(prompt)
    fmt = _format_for(body, prompt)
    think = (body.get("chat_template_kwargs") or {}).get("enable_thinking")
    lang = formats.lang_of(task["path"])
    path = ("./" if mode == "noisy" else "") + task["path"]
    if fmt == "tool":
        if msgs[-1]["role"] == "tool":
            return {"content": "Done."}
        if mode == "sloppy":
            edits = [("this text is not in the file", "x")]
        else:
            edits = task["edits"]
        calls = [{"id": f"call_{i}", "type": "function",
                  "function": {"name": "str_replace",
                               "arguments": json.dumps({"path": path, "old_str": o, "new_str": n})}}
                 for i, (o, n) in enumerate(edits)]
        return {"content": "", "tool_calls": calls}
    if mode == "sloppy":
        content = {"blocks": "<<<<<<< SEARCH\nnot in the file\n=======\nx\n>>>>>>> REPLACE",
                   "function": "def broken(:\n    pass",
                   "file": f"```{lang}\ndef broken(:\n```"}[fmt]
        return {"content": content}
    if fmt == "blocks":
        from tools.agent_eval.tasks import fixture_text
        content = "".join(f"<<<<<<< SEARCH\n{o}=======\n{n}>>>>>>> REPLACE\n\n"
                          for o, n in line_edits(fixture_text(task["path"]), task["edits"]))
        if mode == "noisy":
            content = "Here are the edits:\n\n" + content + "That's all."
    elif fmt == "function":
        src = _unit_source(expected_text(task), task["unit"])
        if mode == "noisy":
            import textwrap
            src = textwrap.dedent(src)
        content = f"```{lang}\n{src}```"
    else:
        content = f"```{lang}\n{expected_text(task)}```"
    if think or mode == "noisy":
        content = "<think>\nLet me look at the file first.\n</think>\n" + content
    return {"content": content}


class _Server(ThreadingHTTPServer):
    mode = "oracle"
    n_ctx = 65536
    requests: list = []


class _Handler(BaseHTTPRequestHandler):
    server: _Server

    def log_message(self, format, *args):
        pass

    def _send(self, obj, code=200):
        data = json.dumps(obj).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self):
        if self.path == "/props":
            self._send({"default_generation_settings": {"n_ctx": self.server.n_ctx}})
        else:
            self._send({"error": "not found"}, 404)

    def do_POST(self):
        body = json.loads(self.rfile.read(int(self.headers.get("Content-Length", 0))) or b"{}")
        self.server.requests.append((self.path, body))
        if self.path == "/tokenize":
            self._send({"tokens": list(range(len(body.get("content", "")) // 4))})
        elif self.path == "/v1/chat/completions":
            msg = {"role": "assistant", **answer(body, self.server.mode)}
            n_out = len(json.dumps(msg)) // 4
            self._send({"choices": [{"message": msg, "finish_reason": "stop"}],
                        "usage": {"prompt_tokens": 100, "completion_tokens": n_out},
                        "timings": {"predicted_n": n_out, "predicted_ms": n_out * 10.0,
                                    "prompt_n": 100, "prompt_ms": 50.0}})
        else:
            self._send({"error": "not found"}, 404)


class FakeLlamaServer:
    def __init__(self, mode="oracle", n_ctx=65536):
        self.httpd = _Server(("127.0.0.1", 0), _Handler)
        self.httpd.mode = mode
        self.httpd.n_ctx = n_ctx
        self.httpd.requests = []
        self.thread = threading.Thread(target=self.httpd.serve_forever, daemon=True)

    @property
    def url(self):
        return f"http://127.0.0.1:{self.httpd.server_address[1]}"

    @property
    def requests(self):
        return self.httpd.requests

    def __enter__(self):
        self.thread.start()
        return self

    def __exit__(self, *exc):
        self.httpd.shutdown()
        self.httpd.server_close()

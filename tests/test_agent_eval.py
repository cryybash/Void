"""The P4 agent-eval harness (tools/agent_eval), tested against a fake
llama-server on 127.0.0.1: no model, no GPU, nothing leaves the machine."""

import contextlib
import io
import json
import os
import sys
import textwrap

import pytest

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))

from tools.agent_eval import checks, formats  # noqa: E402
from tools.agent_eval.client import ClientError, LlamaClient, check_local  # noqa: E402
from tools.agent_eval.fake_server import FakeLlamaServer  # noqa: E402
from tools.agent_eval.runner import main as run_eval  # noqa: E402
from tools.agent_eval.tasks import TASKS, expected_text, fixture_text  # noqa: E402

# a small mix: module constant, new function, method edit, class unit, long file, TOML
SUBSET = "msg-max-history,msg-warning,view-clamp-col,el-cancel-timer,ed-count-cap,conf-2fa"


def run(srv, *extra, out):
    with contextlib.redirect_stdout(io.StringIO()):
        return run_eval(["--base-url", srv.url, "--out", str(out), *extra])


# ------------------------------------------------------------------ tasks

def test_task_ids_unique_and_count():
    ids = [t["id"] for t in TASKS]
    assert len(ids) == len(set(ids)) >= 30


@pytest.mark.parametrize("task", TASKS, ids=[t["id"] for t in TASKS])
def test_reference_edit_is_a_real_valid_change(task):
    original, expected = fixture_text(task["path"]), expected_text(task)
    assert checks.parses(task["path"], expected)
    assert not checks.same(task["path"], original, expected)
    if task["unit"]:
        from tools.agent_eval.fake_server import _unit_source
        assert _unit_source(original, task["unit"])


@pytest.mark.parametrize("task", [t for t in TASKS if t["test"]],
                         ids=[t["id"] for t in TASKS if t["test"]])
def test_behaviour_test_tells_expected_from_original(task):
    assert checks.run_test(task, expected_text(task))[0] is True
    assert checks.run_test(task, fixture_text(task["path"]))[0] is False


def test_ast_check_ignores_formatting_comments_and_docstrings():
    a = 'def f(x):\n    """doc"""\n    return x + 1\n'
    b = "def f(x):  # changed comment\n    return (x +\n            1)\n"
    assert checks.same("a.py", a, b)
    assert not checks.same("a.py", a, a.replace("+ 1", "+ 2"))
    assert not checks.same("a.py", a, "def f(:\n")


# ------------------------------------------------------------------ formats

def test_parse_blocks_and_apply():
    text = "a = 1\nb = 2\nc = 3\n"
    reply = ("Sure:\n<<<<<<< SEARCH\nb = 2\n=======\nb = 20\n>>>>>>> REPLACE\n"
             "<<<<<<< SEARCH\nc = 3\n=======\n>>>>>>> REPLACE\n")
    assert formats.apply_blocks(text, reply) == ("a = 1\nb = 20\n", None)
    assert formats.apply_blocks(text, "<<<<<<< SEARCH\nzzz\n=======\nx\n>>>>>>> REPLACE")[1] \
        == "search text not found"
    assert formats.apply_blocks("x\nx\n", "<<<<<<< SEARCH\nx\n=======\ny\n>>>>>>> REPLACE")[1] \
        == "search text found 2 times"
    assert formats.apply_blocks(text, "<<<<<<< SEARCH\nb = 2\n")[1] == "SEARCH block without ======="
    assert formats.apply_blocks(text, "no blocks here")[1] == "no SEARCH/REPLACE blocks"


def test_strip_thinking():
    assert formats.strip_thinking("<think>hmm\n</think>\nanswer") == "answer"
    assert formats.strip_thinking("dangling reasoning</think>answer") == "answer"
    assert formats.strip_thinking("plain") == "plain"


def test_apply_function_reindents_a_method_returned_without_its_class():
    text = textwrap.dedent("""\
        class A:
            @staticmethod
            def f(x):
                return x

            def g(self):
                return 1
        """)
    reply = "```python\n@staticmethod\ndef f(x):\n    return x * 2\n```"
    new, err = formats.apply_function(text, reply, "A.f")
    assert err is None
    assert new == text.replace("return x\n", "return x * 2\n")
    assert formats.apply_function(text, "no code", "A.f")[1] == "no code block"


def test_apply_tool_call_paths_and_errors():
    text = "x = 1\n"
    assert formats.apply_tool_call(text, "void/a.py", {"path": "./void/a.py", "old_str": "x = 1",
                                                       "new_str": "x = 2"}) == ("x = 2\n", None)
    assert "unknown path" in formats.apply_tool_call(text, "void/a.py",
                                                     {"path": "b.py", "old_str": "x", "new_str": "y"})[1]
    assert formats.apply_tool_call(text, "void/a.py", None)[1] == "arguments must be a JSON object"
    assert formats.apply_tool_call(text, "void/a.py", {"path": "void/a.py", "old_str": "",
                                                       "new_str": "y"})[1] == "empty search text"


# ------------------------------------------------------------------ client: privacy

@pytest.mark.parametrize("url", ["http://127.0.0.1:8080", "http://localhost:8080", "http://[::1]:8080",
                                 "http://127.0.0.2:9"])
def test_local_urls_accepted(url):
    check_local(url)


@pytest.mark.parametrize("url", ["http://example.com:8080", "http://10.0.0.5:8080",
                                 "http://192.168.1.2", "https://127.0.0.1:8080", "ftp://127.0.0.1",
                                 "http://localhost.evil.com"])
def test_non_local_urls_refused(url):
    with pytest.raises(ClientError):
        LlamaClient(url)


def test_client_ignores_http_proxy_env(monkeypatch):
    monkeypatch.setenv("http_proxy", "http://127.0.0.1:9")   # a dead proxy
    monkeypatch.setenv("HTTP_PROXY", "http://127.0.0.1:9")
    with FakeLlamaServer() as srv:
        assert LlamaClient(srv.url).n_ctx() == 65536


# ------------------------------------------------------------------ end to end with the fake server

@pytest.mark.parametrize("mode", ["oracle", "noisy"])
def test_correct_answers_score_100_percent_in_every_format(mode, tmp_path):
    with FakeLlamaServer(mode) as srv:
        rows = run(srv, "--tasks", SUBSET, "--think", "off,on", out=tmp_path)
    assert {r["format"] for r in rows} == set(formats.FORMATS)
    for r in rows:
        assert r["valid"] == 1.0 and r["correct"] == 1.0, r


def test_wrong_answers_score_zero(tmp_path):
    with FakeLlamaServer("sloppy") as srv:
        rows = run(srv, "--tasks", SUBSET, "--think", "off", out=tmp_path)
    for r in rows:
        assert r["valid"] == 0.0 and r["correct"] == 0.0, r


def test_requests_carry_thinking_switch_and_no_model_by_default(tmp_path):
    with FakeLlamaServer() as srv:
        run(srv, "--tasks", "msg-max-history", "--formats", "file", "--think", "off,on", out=tmp_path)
        chats = [b for p, b in srv.requests if p == "/v1/chat/completions"]
    assert [c["chat_template_kwargs"]["enable_thinking"] for c in chats] == [False, True]
    assert all("model" not in c and c["stream"] is False for c in chats)


def test_tool_format_is_multi_turn_and_reports_tool_results(tmp_path):
    with FakeLlamaServer() as srv:
        run(srv, "--tasks", "state-rename-dir-mode", "--formats", "tool", "--think", "off", out=tmp_path)
        chats = [b for p, b in srv.requests if p == "/v1/chat/completions"]
    assert len(chats) == 2                           # calls, then "done"
    tool_msgs = [m for m in chats[1]["messages"] if m["role"] == "tool"]
    assert [m["content"] for m in tool_msgs] == ["ok", "ok", "ok"]
    assert chats[0]["tools"][0]["function"]["name"] == "str_replace"


def test_context_padding_fits_the_context(tmp_path):
    with FakeLlamaServer() as srv:
        run(srv, "--tasks", "msg-warning,ed-count-cap", "--formats", "blocks,file", "--think", "off",
            "--context", "8k", out=tmp_path)
        chats = [b for p, b in srv.requests if p == "/v1/chat/completions"]
    for c in chats:
        prompt_tokens = sum(len(m["content"]) for m in c["messages"]) // 4   # the fake tokenizer
        assert prompt_tokens + c["max_tokens"] <= 8192
        assert "Other files from the repository" in c["messages"][1]["content"]
    attempts = [json.loads(line) for line in
                open(next(tmp_path.glob("*/attempts.jsonl")))]
    big = [a for a in attempts if a["error"] == "too big for this context"]
    assert {a["task"] for a in big} == {"ed-count-cap"}          # editor.py alone is > 8k
    assert all(a["context_padding"] > 0 for a in attempts if a["error"] is None)


def test_context_larger_than_server_refused(tmp_path):
    with FakeLlamaServer(n_ctx=4096) as srv, pytest.raises(SystemExit):
        run(srv, "--tasks", "msg-warning", "--context", "8k", out=tmp_path)


def test_behaviour_tests_only_run_when_asked(tmp_path):
    with FakeLlamaServer() as srv:
        run(srv, "--tasks", "msg-warning", "--formats", "file", "--think", "off", out=tmp_path / "a")
        run(srv, "--tasks", "msg-warning", "--formats", "file", "--think", "off", "--run-tests",
            out=tmp_path / "b")
    a = json.loads(next((tmp_path / "a").glob("*/attempts.jsonl")).read_text())
    b = json.loads(next((tmp_path / "b").glob("*/attempts.jsonl")).read_text())
    assert a["test"] is None and b["test"] is True


def test_summary_written(tmp_path):
    with FakeLlamaServer() as srv:
        run(srv, "--tasks", "msg-warning", "--formats", "tool", "--think", "off", "--label", "x",
            out=tmp_path)
    summary = next(tmp_path.glob("*-x/summary.md")).read_text()
    assert "| tool | False | file only | 1 | 100% | 100% |" in summary

"""Correctness checks for an edited file: AST equality (docstrings ignored),
TOML data equality, and optional behaviour tests run in a throwaway copy of
the fixtures package."""

import ast
import os
import shutil
import subprocess
import sys
import tempfile
import tomllib

from tools.agent_eval.tasks import FIXTURES


def _strip_docstrings(tree):
    for node in ast.walk(tree):
        if isinstance(node, (ast.Module, ast.ClassDef, ast.FunctionDef, ast.AsyncFunctionDef)):
            body = node.body
            if body and isinstance(body[0], ast.Expr) and isinstance(body[0].value, ast.Constant) \
                    and isinstance(body[0].value.value, str):
                node.body = body[1:] or [ast.Pass()]
    return tree


def normalized(path, text):
    """A comparable form of the file, or None if it doesn't parse."""
    try:
        if path.endswith(".py"):
            return ast.dump(_strip_docstrings(ast.parse(text)), annotate_fields=False)
        if path.endswith(".toml"):
            return repr(tomllib.loads(text))
    except (SyntaxError, ValueError, tomllib.TOMLDecodeError):
        return None
    return text.rstrip() + "\n"


def parses(path, text):
    return normalized(path, text) is not None


def same(path, a, b):
    na = normalized(path, a)
    return na is not None and na == normalized(path, b)


def run_test(task, text, timeout=30):
    """Run the task's behaviour test against a copy of the fixtures with this
    file replaced. Executes model-written code: only call with --run-tests.
    Returns (passed: bool | None, detail)."""
    if not task.get("test"):
        return None, "no test"
    tmp = tempfile.mkdtemp(prefix="void-agent-eval-")
    try:
        shutil.copytree(os.path.join(FIXTURES, "void"), os.path.join(tmp, "void"))
        with open(os.path.join(tmp, task["path"]), "w", encoding="utf-8") as f:
            f.write(text)
        home = os.path.join(tmp, "home")
        os.makedirs(home)
        env = {"HOME": home, "XDG_STATE_HOME": os.path.join(home, "state"),
               "PATH": os.environ.get("PATH", ""), "PYTHONDONTWRITEBYTECODE": "1"}
        r = subprocess.run([sys.executable, "-c", task["test"]], cwd=tmp, env=env,
                           capture_output=True, text=True, timeout=timeout)
        return r.returncode == 0, (r.stderr.strip().splitlines() or [""])[-1][:200]
    except subprocess.TimeoutExpired:
        return False, "timeout"
    finally:
        shutil.rmtree(tmp, ignore_errors=True)

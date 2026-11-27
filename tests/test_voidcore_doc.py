"""Differential test: the Nim `voidcore` Document against the Python one.

Random sessions (edits, transactions, undo/redo, bulk line replacement,
anchors, listeners, pruning) run on `void.core.document.Document` and, through
the test-only CLI `voidcore/tests/doc_cli.nim`, on the Nim port. After every
step the text, the result, the error, the listener events, the anchors and the
current undo step must agree.

Skipped when `nim` is not installed, unless VOIDCORE_REQUIRE_NIM=1 (CI).
"""

import json
import os
import pwd
import shutil
import subprocess
from pathlib import Path

import pytest
from hypothesis import HealthCheck, given, settings
from hypothesis import strategies as st

from void.core import document as pydoc
from void.core.document import Document, Edit, LineBlock

ROOT = Path(__file__).resolve().parent.parent
CORE = ROOT / "voidcore"

if shutil.which("nim") is None:
    if os.environ.get("VOIDCORE_REQUIRE_NIM") == "1":
        raise RuntimeError("nim not found but VOIDCORE_REQUIRE_NIM=1")
    pytest.skip("nim not installed", allow_module_level=True)


@pytest.fixture(scope="module")
def nimdoc(tmp_path_factory):
    out = tmp_path_factory.mktemp("voidcore-cli")
    subprocess.run(
        ["nim", "c", "-d:release", "--hints:off", "--warnings:off",
         f"--nimcache:{out / 'cache'}", f"--out:{out / 'doc_cli'}", "tests/doc_cli.nim"],
        cwd=CORE, check=True, capture_output=True,
        # conftest points HOME at a temp dir; choosenim's shim and nimble's
        # packages live under the real one (only the compiler sees it)
        env={**os.environ, "HOME": pwd.getpwuid(os.getuid()).pw_dir})
    proc = subprocess.Popen([str(out / "doc_cli")], stdin=subprocess.PIPE,
                            stdout=subprocess.PIPE, text=True, encoding="utf-8")
    yield proc
    assert proc.stdin is not None
    proc.stdin.close()
    proc.wait(timeout=10)


def _send(proc, cmd):
    proc.stdin.write(json.dumps(cmd) + "\n")
    proc.stdin.flush()
    line = proc.stdout.readline()
    assert line, "doc_cli exited"
    return json.loads(line)


# --- the Python side, producing the same JSON shape as doc_cli -------------------

def _p(pos):
    return None if pos is None else [pos[0], pos[1]]


def _change(c):
    if type(c) is LineBlock:
        return {"b": [list(c.rows), list(c.old), list(c.new)]}
    return {"e": [_p(c.start), _p(c.end), c.text]}


class PySide:
    def __init__(self):
        self.doc = Document([""])
        self.anchors = []
        self.events = []
        self.base = 0

    def norm(self, rid):
        return 0 if rid == 0 else rid - self.base

    def hook(self):
        ev = self.events
        self.doc.add_listener(lambda e, end: ev.append(["edit", _change(e), _p(end)]))
        self.doc.add_listener(lambda e, end: ev.append(["bulk-edit", _change(e), _p(end)]),
                              bulk=lambda b: ev.append(["bulk", _change(b)]))

    def run(self, cmd):
        d = self.doc
        op = cmd["op"]
        kw = {"origin": cmd.get("origin", "user")}
        cur = cmd.get("cursor")
        kw["cursor"] = tuple(cur) if cur is not None else None
        pos = lambda k: tuple(cmd[k])  # noqa: E731
        res, err = None, None
        self.events.clear()
        try:
            if op == "new":
                self.base = pydoc._next_id()      # ids of this doc start at base + 1
                self.doc = d = Document(cmd["lines"], max_undo=cmd.get("max_undo", 1000))
                self.anchors = []
                self.hook()
            elif op == "apply":
                es = [Edit(tuple(s), tuple(e), t) for s, e, t in cmd["edits"]]
                res = _p(d.apply(es, **kw))
            elif op == "replace":
                res = _p(d.replace(pos("start"), pos("end"), cmd["text"], **kw))
            elif op == "insert":
                res = _p(d.insert(pos("start"), cmd["text"], **kw))
            elif op == "delete":
                res = d.delete(pos("start"), pos("end"), **kw)
            elif op == "set_line":
                d.set_line(cmd["row"], cmd["text"], **kw)
            elif op == "insert_lines":
                d.insert_lines(cmd["at"], cmd["lines"], **kw)
            elif op == "delete_lines":
                res = d.delete_lines(cmd["first"], cmd["last"], **kw)
            elif op == "replace_lines":
                res = d.replace_lines(cmd["rows"], cmd["lines"], **kw)
            elif op == "begin":
                d.begin(origin=kw["origin"], cursor=kw["cursor"], join=cmd.get("join", False))
            elif op == "commit":
                r = d.commit(cursor=kw["cursor"])
                res = None if r is None else self.norm(r.id)
            elif op == "undo":
                res = _p(d.undo())
            elif op == "redo":
                res = _p(d.redo())
            elif op == "mark_saved":
                d.mark_saved()
            elif op == "anchor":
                self.anchors.append(d.anchor(pos("pos"), cmd.get("stick", False)))
            elif op == "set_cursor_before":
                d.set_cursor_before(pos("pos"))
            elif op == "set_cursor_after":
                d.set_cursor_after(pos("pos"))
            elif op == "get_text":
                res = d.get_text(pos("start"), pos("end"))
            elif op == "clamp":
                res = _p(d.clamp(pos("pos")))
            else:
                raise AssertionError(op)
        except ValueError:
            err = "ValueError"
        c = d.current
        return {
            "lines": list(d.lines), "rev": self.norm(d.rev), "saved": self.norm(d.saved_rev),
            "root": self.norm(d.root.id), "modified": d.modified, "can_undo": d.can_undo,
            "can_redo": d.can_redo, "in_txn": d.in_transaction,
            "anchors": [_p(a.pos) for a in self.anchors],
            "cur": {"edits": [_change(x) for x in c.edits],
                    "inverse": [_change(x) for x in c.inverse],
                    "origin": c.origin, "cb": _p(c.cursor_before), "ca": _p(c.cursor_after),
                    "depth": c.depth, "children": len(c.children),
                    "redo": None if c.redo_child is None else self.norm(c.redo_child.id)},
            "result": res, "error": err, "events": list(self.events),
        }


# --- random sessions -------------------------------------------------------------

ALPHA = "ab\né€𝄞  "
_text = st.text(alphabet=ALPHA, max_size=5)
_line = st.text(alphabet=ALPHA.replace("\n", ""), max_size=4)
_n = st.integers(0, 1000)
_cursor = st.none() | st.tuples(st.integers(0, 6), st.integers(0, 6))
_origin = st.sampled_from(["user", "user", "agent:1"])

# Raw steps; positions are turned into (mostly valid) ones against the current text.
_step = st.one_of(
    st.tuples(st.just("replace"), _n, _n, _n, _n, _text, _cursor, _origin),
    st.tuples(st.just("insert"), _n, _n, _text, _cursor),
    st.tuples(st.just("type"), _text), st.tuples(st.just("type"), _text),
    st.tuples(st.just("delete"), _n, _n, _n, _n),
    st.tuples(st.just("apply"), st.lists(st.tuples(_n, _n, _n, _n, _text), max_size=4), _cursor),
    st.tuples(st.just("set_line"), _n, _line),
    st.tuples(st.just("insert_lines"), _n, st.lists(_line, max_size=3)),
    st.tuples(st.just("delete_lines"), _n, _n),
    st.tuples(st.just("replace_lines"), st.lists(st.tuples(_n, _line), max_size=5)),
    st.tuples(st.just("begin"), _cursor, st.booleans(), _origin),
    st.tuples(st.just("commit"), _cursor),
    st.tuples(st.just("undo")), st.tuples(st.just("undo")),
    st.tuples(st.just("redo")),
    st.tuples(st.just("mark_saved")),
    st.tuples(st.just("anchor"), _n, _n, st.booleans()),
    st.tuples(st.just("set_cursor_before"), _cursor.filter(bool)),
    st.tuples(st.just("set_cursor_after"), _cursor.filter(bool)),
    st.tuples(st.just("get_text"), _n, _n, _n, _n),
    st.tuples(st.just("clamp"), st.integers(-2, 20), st.integers(-2, 20)),
)


def _pos(lines, r, c, slack=0):
    """A position from raw ints; `slack` lets some fall just outside the text."""
    row = r % (len(lines) + slack)
    width = len(lines[row]) if row < len(lines) else 0
    return [row, c % (width + 1 + slack)]


def _cmd(step, lines, last_end):
    op = step[0]
    if op == "type":
        # insert where the last edit ended: typing, which coalesces in one step
        start = last_end if last_end is not None else _pos(lines, 0, 0)
        row = min(start[0], len(lines) - 1)
        return {"op": "insert", "start": [row, min(start[1], len(lines[row]))],
                "text": step[1].replace("\n", "") or "a"}
    if op == "replace":
        _, r1, c1, r2, c2, text, cur, origin = step
        s = _pos(lines, r1, c1, slack=1 if r1 % 17 == 0 else 0)
        e = s if r2 % 3 == 0 else _pos(lines, r2, c2)
        if r2 % 7 != 0 and e < s:
            s, e = e, s                    # mostly ordered; sometimes backwards (error)
        return {"op": op, "start": s, "end": e, "text": text, "cursor": cur, "origin": origin}
    if op == "insert":
        _, r, c, text, cur = step
        return {"op": op, "start": _pos(lines, r, c), "text": text,
                "cursor": None if cur is None else list(cur)}
    if op in ("delete", "get_text"):
        _, r1, c1, r2, c2 = step
        s, e = sorted([_pos(lines, r1, c1), _pos(lines, r2, c2)])
        return {"op": op, "start": s, "end": e}
    if op == "apply":
        # edits apply in order; positions are only sometimes valid after earlier ones
        es = []
        for r1, c1, r2, c2, text in step[1]:
            s, e = sorted([_pos(lines, r1, c1), _pos(lines, r2, c2)])
            if r2 % 2:
                e = s
            es.append([s, e, text])
        return {"op": op, "edits": es, "cursor": None if step[2] is None else list(step[2])}
    if op == "set_line":
        return {"op": op, "row": step[1] % len(lines), "text": step[2]}
    if op == "insert_lines":
        return {"op": op, "at": step[1] % (len(lines) + 1), "lines": step[2]}
    if op == "delete_lines":
        first = step[1] % len(lines)
        return {"op": op, "first": first, "last": first + step[2] % (len(lines) - first + 1)}
    if op == "replace_lines":
        rows = {}
        for r, t in step[1]:
            rows[r % len(lines)] = t
        ks = sorted(rows)
        return {"op": op, "rows": ks, "lines": [rows[k] for k in ks]}
    if op == "begin":
        return {"op": op, "cursor": None if step[1] is None else list(step[1]),
                "join": step[2], "origin": step[3]}
    if op == "commit":
        return {"op": op, "cursor": None if step[1] is None else list(step[1])}
    if op == "anchor":
        return {"op": op, "pos": _pos(lines, step[1], step[2]), "stick": step[3]}
    if op in ("set_cursor_before", "set_cursor_after"):
        return {"op": op, "pos": list(step[1])}
    if op == "clamp":
        return {"op": op, "pos": [step[1], step[2]]}
    return {"op": op}


@settings(max_examples=400, deadline=None, suppress_health_check=[HealthCheck.too_slow])
@given(initial=st.lists(_line, min_size=1, max_size=5),
       max_undo=st.sampled_from([1000, 1000, 3, 1]),
       steps=st.lists(_step, max_size=40))
def test_nim_document_matches_python(nimdoc, initial, max_undo, steps):
    py = PySide()
    new = {"op": "new", "lines": initial, "max_undo": max_undo}
    assert _send(nimdoc, new) == py.run(new)
    last_end = None
    for step in steps:
        cmd = _cmd(step, py.doc.lines, last_end)
        want = py.run(cmd)
        got = _send(nimdoc, cmd)
        assert got == want, cmd
        if cmd["op"] in ("insert", "replace", "apply") and want["result"] is not None:
            last_end = want["result"]


def test_bulk_replace_lines_uses_the_linear_path(nimdoc):
    """More rows than the rope's per-row threshold (64): the one-pass rebuild."""
    py = PySide()
    lines = [f"l{i}é" for i in range(300)]
    new = {"op": "new", "lines": lines}
    assert _send(nimdoc, new) == py.run(new)
    for cmd in ({"op": "anchor", "pos": [150, 2], "stick": True},
                {"op": "replace_lines", "rows": list(range(0, 300, 2)),
                 "lines": [f"X{i}" for i in range(0, 300, 2)]},
                {"op": "undo"}, {"op": "redo"}):
        assert _send(nimdoc, cmd) == py.run(cmd), cmd

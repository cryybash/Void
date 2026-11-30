"""A stand-in for Arwen in the agent panel tests (no model, no audio).

Started by the Nim Void in its pseudo-terminal with the protocol socket on
fd 3 (VOID_AGENT_FD). It prints to its terminal like a REPL, answers the
handshake, and for every buffer Void opens proposes FAKE_AGENT_EDIT
("old=>new" replacements, comma-separated), then prints the result.
FAKE_AGENT_MODEL_LOCAL=0 makes it report a model that isn't local.
"""

import json
import os
import socket
import sys

print("fake agent ready", flush=True)
fd = os.environ.get("VOID_AGENT_FD")
if fd is None:
    print("no VOID_AGENT_FD", flush=True)
    sys.stdin.readline()
    sys.exit(3)
sock = socket.socket(fileno=int(fd))
local = os.environ.get("FAKE_AGENT_MODEL_LOCAL", "1") == "1"
edits = [e.split("=>", 1) for e in os.environ.get("FAKE_AGENT_EDIT", "").split(",") if "=>" in e]
open_path = os.environ.get("FAKE_AGENT_OPEN", "")
term_action = os.environ.get("FAKE_AGENT_TERM", "")
save_path = os.environ.get("FAKE_AGENT_SAVE", "")
report_tabs = os.environ.get("FAKE_AGENT_TABS", "") == "1"
state = {"tabs": -1}


def send(m):
    m["jsonrpc"] = "2.0"
    sock.sendall((json.dumps(m) + "\n").encode())


proposed = set()
for line in sock.makefile("rb"):
    m = json.loads(line)
    meth = m.get("method")
    if meth == "initialize":
        send({"id": m["id"], "result": {"name": "arwen", "version": "test",
                                        "model": {"name": "fake-model", "local": local}}})
    elif meth == "initialized":
        if open_path:                       # editor/open: a file in a new tab
            send({"id": 700, "method": "editor/open",
                  "params": {"path": os.path.abspath(open_path), "newTab": True}})
            print("OPENING", open_path, flush=True)
        if term_action:                     # editor/term: the shell pane
            send({"id": 701, "method": "editor/term", "params": {"action": term_action}})
            print("TERM", term_action, flush=True)
    elif meth == "void/state":
        n = len((m.get("params") or {}).get("tabs") or [])
        if report_tabs and n != state["tabs"]:
            state["tabs"] = n
            print("TABS", n, flush=True)
    elif meth == "void/didOpen":
        d = m["params"]["doc"]
        text = m["params"].get("text")
        print(f"OPEN {d['name']} access={d['access']} text={'yes' if text is not None else 'no'}",
              flush=True)
        if text is not None and edits and d["id"] not in proposed:
            proposed.add(d["id"])
            new = text
            for old, rep in edits:
                new = new.replace(old, rep)
            send({"id": 100 + d["id"], "method": "buffer/propose",
                  "params": {"doc": d["id"], "baseVersion": d["version"], "text": new}})
    elif meth == "agent/voice":
        print("VOICE", m["params"]["action"], flush=True)
    elif meth is None and m.get("id") in (700, 701):
        print("EDITORRESULT", m.get("id"), json.dumps(m.get("result") or {}), flush=True)
        if m.get("id") == 700 and save_path:       # give it text, then Save As
            doc = (m.get("result") or {}).get("doc") or {}
            if doc.get("id") is not None:
                send({"id": 702, "method": "buffer/edit",
                      "params": {"doc": doc["id"], "baseVersion": doc.get("version", 0),
                                 "edits": [{"start": [0, 0], "text": "saved by arwen"}]}})
                print("EDIT", flush=True)
    elif meth is None and m.get("id") == 702:
        if save_path:
            send({"id": 703, "method": "editor/save", "params": {"path": save_path}})
            print("SAVE", save_path, flush=True)
    elif meth is None and m.get("id") == 703:
        r = m.get("result") or {}
        print("SAVED", r.get("saved"), r.get("path"), flush=True)
    elif meth is None and m.get("id", 0) >= 100:
        r = m.get("result") or {}
        print(f"RESULT accepted={r.get('accepted')} rejected={r.get('rejected')} "
              f"saved={r.get('saved')} note={'yes' if r.get('note') else 'no'}", flush=True)

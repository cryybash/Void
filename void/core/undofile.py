# Copyright 2026 Bailey Lane-Beber
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
#     http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.

"""Undo history kept across sessions (Vim's 'undofile').

Owner decision D8: opt-in, off by default (`persistent_undo = false`), since
the history holds deleted text. When on:
* written on every save, as one owner-only file per edited file in
  `$XDG_STATE_HOME/void/undo/` (0700 / 0600), named by a hash of the path;
* capped to the newest `persistent_undo_max_steps` steps before the save;
* discarded when the file changed outside Void (size, mtime or text hash
  differ from when it was saved), and deleted when unreadable;
* files untouched for `persistent_undo_max_age_days` are deleted;
* never written or read for files matching `sensitive_paths` (the editor checks).

The tree is stored whole (branches too): nodes with their parent, edits and
inverse edits (`["e", r1, c1, r2, c2, text]` or `["b", rows, old, new]`),
origin, cursors and time.
"""

import glob
import hashlib
import json
import os
import time

from void.core import state
from void.core.document import Edit, LineBlock, Revision, _next_id

VERSION = 1


def undo_dir():
    return os.path.join(state.STATE_DIR, "undo")


def undo_path(path):
    name = hashlib.sha256(path.encode("utf-8", "surrogatepass")).hexdigest()[:32]
    return os.path.join(undo_dir(), name + ".json")


def text_hash(lines):
    return hashlib.sha256("\n".join(lines).encode("utf-8", "surrogatepass")).hexdigest()


def _file_stamp(path):
    st = os.stat(path)
    return st.st_size, st.st_mtime_ns


def _enc(item):
    if type(item) is LineBlock:
        return ["b", list(item.rows), list(item.old), list(item.new)]
    (r1, c1), (r2, c2) = item.start, item.end
    return ["e", r1, c1, r2, c2, item.text]


def _dec(data):
    if data[0] == "b":
        return LineBlock(list(data[1]), list(data[2]), list(data[3]))
    _, r1, c1, r2, c2, text = data
    return Edit((r1, c1), (r2, c2), text)


def _pos(p):
    return None if p is None else (p[0], p[1])


def write(doc, max_steps):
    """Save `doc`'s undo tree (call right after the file was written)."""
    root = doc.current
    for _ in range(max_steps):          # keep max_steps steps behind the saved state
        if root.parent is None:
            break
        root = root.parent
    nodes = []
    stack = [root]
    while stack:
        node = stack.pop()
        nodes.append({
            "id": node.id,
            "parent": None if node is root or node.parent is None else node.parent.id,
            "edits": [] if node is root else [_enc(e) for e in node.edits],
            "inverse": [] if node is root else [_enc(e) for e in node.inverse],
            "origin": node.origin,
            "before": node.cursor_before,
            "after": node.cursor_after,
            "time": node.time,
            "redo": node.redo_child.id if node.redo_child is not None else None,
        })
        stack.extend(reversed(node.children))
    size, mtime = _file_stamp(doc.path)
    data = {"void_undo": VERSION, "path": doc.path, "size": size, "mtime_ns": mtime,
            "hash": text_hash(doc.lines), "root": root.id, "current": doc.current.id,
            "nodes": nodes}
    state.write_private(undo_path(doc.path),
                        json.dumps(data, ensure_ascii=False, separators=(",", ":")))


def discard(path):
    try:
        os.unlink(undo_path(path))
    except OSError:
        pass


def load(doc):
    """Restore the undo tree saved for `doc` (just loaded from its file).
    Returns True if restored. A history that no longer matches the file is
    deleted."""
    file = undo_path(doc.path)
    if not os.path.exists(file):
        return False
    try:
        with open(file, encoding="utf-8") as f:
            data = json.load(f)
        if data.get("void_undo") != VERSION or data.get("path") != doc.path:
            raise ValueError("not this file's history")
        if (data["size"], data["mtime_ns"]) != _file_stamp(doc.path):
            raise ValueError("file changed outside Void")
        if data["hash"] != text_hash(doc.lines):
            raise ValueError("file changed outside Void")
        _rebuild(doc, data)
    except (OSError, ValueError, KeyError, TypeError, IndexError):
        discard(doc.path)
        return False
    return True


def _rebuild(doc, data):
    by_id = {}
    root = None
    for n in data["nodes"]:                 # parents come before their children
        parent = None if n["parent"] is None else by_id[n["parent"]]
        node = Revision(parent=parent, origin=n["origin"])
        if parent is None:
            node.id = _next_id()            # never reuse an id this session made
            node.depth = 0
            root = node
        else:
            parent.children.append(node)
        node.edits = [_dec(e) for e in n["edits"]]
        node.inverse = [_dec(e) for e in n["inverse"]]
        node.cursor_before = _pos(n["before"])
        node.cursor_after = _pos(n["after"])
        node.time = n["time"]
        by_id[n["id"]] = node
    for n in data["nodes"]:
        if n["redo"] is not None:
            by_id[n["id"]].redo_child = by_id[n["redo"]]
    if root is None or data["current"] not in by_id:
        raise ValueError("broken history")
    doc.root = root
    doc.current = by_id[data["current"]]
    doc.saved_rev = doc.current.id


def cleanup(max_age_days):
    """Delete histories of files not saved for `max_age_days`."""
    cutoff = time.time() - max_age_days * 86400
    for file in glob.glob(os.path.join(undo_dir(), "*.json")):
        try:
            if os.path.getmtime(file) < cutoff:
                os.unlink(file)
        except OSError:
            pass

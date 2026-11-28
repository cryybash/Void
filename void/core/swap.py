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

"""Crash-recovery journal: the unsaved edits of a file, appended as they happen.

Controlled by the `swap_journal` setting (on by default, like Vim's swap
files; the owner chose this on 2026-11-26). Privacy rules:
* One owner-only file (0600) per edited file in `$XDG_STATE_HOME/void/swap/`
  (0700), named by a hash so the directory listing doesn't show paths.
* Created at the first unsaved edit, deleted when the buffer is saved, closed
  or Void exits normally; only a crash leaves one behind. Leftovers older than
  `swap_max_age_days` are deleted.
* Never written for files matching `sensitive_paths` (the editor checks).
* Capped: past `swap_max_mb` the edit log is replaced by one snapshot.

Format (JSON lines): a header `{"void_swap": 1, "path", "pid", "disk"}` where
`disk` is the stat signature (`fileio.file_signature`) of the file the edits
start from (as last loaded or saved; null if it didn't exist), or
`"snap": [lines]` after compaction. (Older journals carry `"base"`, a hash of
that text, instead: hashing a 100 MB buffer on every open and save cost 70 ms
and 100 MB of peak memory, the signature costs one stat.) then one entry per applied
edit, in order, undo and redo included: `["e", r1, c1, r2, c2, text]` for an
`Edit`, `["b", rows, new_lines]` for a `LineBlock`. Replaying them on the base
text gives the buffer as it was at the crash.
"""

import glob
import hashlib
import json
import os
import time

from void.core import state
from void.core.fileio import file_signature

VERSION = 1


def swap_dir():
    return os.path.join(state.STATE_DIR, "swap")


def journal_path(path):
    name = hashlib.sha256(path.encode("utf-8", "surrogatepass")).hexdigest()[:32]
    return os.path.join(swap_dir(), name + ".jsonl")


def recover_path(path):
    return journal_path(path)[:-len(".jsonl")] + ".recover.jsonl"


def text_hash(lines):
    return hashlib.sha256("\n".join(lines).encode("utf-8", "surrogatepass")).hexdigest()


def _dumps(obj):
    return json.dumps(obj, ensure_ascii=False, separators=(",", ":")) + "\n"


def _pid_alive(pid):
    if not isinstance(pid, int) or pid <= 0:
        return False
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return False
    except PermissionError:
        return True
    return True


_STAT = object()       # "stat the file now"


def _sig_json(sig):
    return list(sig) if sig is not None else None


class Journal:
    """Appends every edit of one document to its journal file.

    `disk` is the signature of the file the buffer holds (the editor passes
    the one it took before reading the file); by default the file is stat'ed.
    """

    def __init__(self, doc, max_bytes=32 * 1024 * 1024, disk=_STAT):
        self.doc = doc
        self.file = journal_path(doc.path)
        self.disk = file_signature(doc.path) if disk is _STAT else disk
        self.max_bytes = max_bytes
        self._limit = max_bytes
        self._fd = None
        self._size = 0
        self._lost = False            # a write failed: the next write is a snapshot
        doc.add_listener(self._on_edit, self._on_block)

    # -- writing ------------------------------------------------------------------

    def _on_edit(self, edit, inserted_end):
        (r1, c1), (r2, c2) = edit.start, edit.end
        self._append(["e", r1, c1, r2, c2, edit.text])

    def _on_block(self, block):
        self._append(["b", list(block.rows), list(block.new)])

    def _open(self, header):
        state.ensure_private_dir(swap_dir())
        fd = os.open(self.file, os.O_WRONLY | os.O_CREAT | os.O_TRUNC | os.O_APPEND,
                     state.FILE_MODE)
        os.fchmod(fd, state.FILE_MODE)
        self._fd = fd
        self._size = 0
        self._write(_dumps(header))

    def _header(self, snapshot=False):
        h = {"void_swap": VERSION, "path": self.doc.path, "pid": os.getpid(),
             "time": int(time.time())}
        if snapshot:
            h["snap"] = list(self.doc.lines)
        else:
            h["disk"] = _sig_json(self.disk)
        return h

    def _write(self, text):
        assert self._fd is not None
        data = text.encode("utf-8", "surrogatepass")
        os.write(self._fd, data)
        self._size += len(data)

    def _append(self, entry):
        try:
            if self._lost:
                # an earlier write failed, so the log on disk misses edits: a
                # "starts from the file" header plus new entries would replay
                # wrong. The text already holds this edit; a snapshot covers it.
                self._compact()
                self._lost = False
                return
            if self._fd is None:
                self._open(self._header())
            self._write(_dumps(entry))
            if self._size > self._limit:
                self._compact()
        except OSError:
            self._close_fd()          # a full disk must never stop editing
            self._lost = True

    def _compact(self):
        """Replace the edit log with one snapshot of the current text."""
        self._close_fd()
        self._open(self._header(snapshot=True))
        self._limit = max(self.max_bytes, 2 * self._size)

    def _close_fd(self):
        if self._fd is not None:
            try:
                os.close(self._fd)
            except OSError:
                pass
            self._fd = None

    def _remove(self):
        self._close_fd()
        try:
            os.unlink(self.file)
        except FileNotFoundError:
            pass
        except OSError:
            pass

    # -- lifecycle -------------------------------------------------------------------

    def saved(self, disk=_STAT):
        """The buffer now matches the file: nothing to recover any more."""
        self._remove()
        self.disk = file_signature(self.doc.path) if disk is _STAT else disk
        self._limit = self.max_bytes
        self._lost = False

    def close(self):
        """The buffer is closed or Void exits normally: delete the journal."""
        self.doc.remove_listener(self._on_edit)
        self._remove()


# -- finding and replaying journals -------------------------------------------------

def read_journal(file):
    """(header, entries) of a journal; a torn last line (the crash) is dropped."""
    with open(file, encoding="utf-8", errors="surrogateescape") as f:
        lines = f.read().split("\n")
    header = json.loads(lines[0])
    if not isinstance(header, dict) or header.get("void_swap") != VERSION:
        raise ValueError("not a Void journal")
    entries = []
    for line in lines[1:]:
        if not line:
            continue
        try:
            entries.append(json.loads(line))
        except ValueError:
            break
    return header, entries


def check_existing(path):
    """Look for a journal left for `path`. Returns None, ("in_use", pid) when
    another running Void owns it, or ("stale", file) for one left by a crash
    (renamed to the .recover file so this session can journal again)."""
    file = journal_path(path)
    if not os.path.exists(file):
        rec = recover_path(path)
        return ("stale", rec) if os.path.exists(rec) else None
    try:
        header, _ = read_journal(file)
    except (OSError, ValueError):
        header = {}
    pid = header.get("pid")
    if pid != os.getpid() and _pid_alive(pid):
        return ("in_use", pid)
    rec = recover_path(path)
    older = None
    try:
        if os.path.exists(rec):
            # an earlier crash's changes were never recovered or discarded:
            # keep them beside it instead of overwriting them
            older = rec[:-len(".recover.jsonl")] + ".recover-%d.jsonl" % int(os.path.getmtime(rec))
            os.replace(rec, older)
        os.replace(file, rec)
    except OSError:
        return None
    return ("stale", rec, older) if older else ("stale", rec)


class RecoverError(Exception):
    pass


def recover(doc, file):
    """Replay a journal onto `doc` (which holds the file as on disk) as one
    undo step. Returns the number of edits replayed. Raises RecoverError."""
    try:
        header, entries = read_journal(file)
    except (OSError, ValueError) as e:
        raise RecoverError(f"can't read the journal: {e}") from None
    if "snap" in header:
        ok = True
    elif "disk" in header:       # the file is the one the edits started from
        ok = header["disk"] == _sig_json(file_signature(doc.path)) and not doc.modified
    else:                        # older journals: a hash of that text
        ok = header.get("base") == text_hash(doc.lines)
    if not ok:
        raise RecoverError("the file changed on disk after the crash (or the buffer "
                           "was edited); the journal no longer applies")
    rev = doc.rev
    doc.begin(origin="recover", cursor=(0, 0))
    try:
        if "snap" in header:
            doc.replace((0, 0), doc.end, "\n".join(header["snap"]))
        for e in entries:
            if e[0] == "e":
                _, r1, c1, r2, c2, text = e
                doc.replace((r1, c1), (r2, c2), text)
            elif e[0] == "b":
                doc.replace_lines(e[1], e[2])
    except Exception as e:      # positions that don't fit: undo what was applied
        doc.commit()
        if doc.rev != rev:
            doc.undo()
        raise RecoverError(f"the journal doesn't match the file ({e})") from None
    doc.commit()
    return len(entries)


def cleanup(max_age_days):
    """Delete leftover journals older than `max_age_days` whose Void is gone."""
    cutoff = time.time() - max_age_days * 86400
    for file in glob.glob(os.path.join(swap_dir(), "*.jsonl")):
        try:
            if os.path.getmtime(file) >= cutoff:
                continue
            pid = None
            if not file.endswith(".recover.jsonl"):
                try:
                    pid = read_journal(file)[0].get("pid")
                except (OSError, ValueError):
                    pass
            if not _pid_alive(pid):
                os.unlink(file)
        except OSError:
            pass

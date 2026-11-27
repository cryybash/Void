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

"""Void's private state directory ($XDG_STATE_HOME/void).

Everything Void keeps about the user (recent files, and later the swap
journal, persistent undo, history) goes through here, so it is readable by
the owner only: directories 0700, files 0600, whatever the umask says.
"""

import fnmatch
import os

STATE_HOME = os.environ.get("XDG_STATE_HOME") or os.path.expanduser("~/.local/state")
STATE_DIR = os.path.join(STATE_HOME, "void")

DIR_MODE = 0o700
FILE_MODE = 0o600


def ensure_private_dir(path):
    """Create `path` (and parents) and make sure it is owner-only."""
    os.makedirs(path, mode=DIR_MODE, exist_ok=True)
    if os.stat(path).st_mode & 0o077:
        os.chmod(path, DIR_MODE)


def write_private(path, text):
    """Atomically write `text` to `path` as an owner-only file."""
    ensure_private_dir(os.path.dirname(path))
    tmp = path + ".tmp"
    fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, FILE_MODE)
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            f.write(text)
        os.chmod(tmp, FILE_MODE)       # an older tmp file may have had other bits
        os.replace(tmp, path)
    except BaseException:
        try:
            os.unlink(tmp)
        except OSError:
            pass
        raise


def is_sensitive(path, patterns=None):
    """True if `path` matches a `sensitive_paths` pattern.

    Void never copies text from such files anywhere on its own: no clipboard
    auto-sync, crash-recovery journal, saved undo history or AI agent context.
    A pattern matches the file name, or the whole absolute path when it
    contains "/". Matching ignores case, so ".ENV" and "My_Secret.txt" count.
    """
    if patterns is None:
        from void.config.settings import settings
        patterns = settings["sensitive_paths"]
    if not path or not patterns:
        return False
    full = os.path.abspath(os.path.expanduser(path)).lower()
    name = os.path.basename(full)
    for pattern in patterns:
        pattern = os.path.expanduser(pattern).lower()
        target = full if "/" in pattern else name
        if fnmatch.fnmatchcase(target, pattern):
            return True
    return False

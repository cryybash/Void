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

"""Recently opened files, kept in $XDG_STATE_HOME/void/recent.json."""

import json
import os

from void.config.settings import settings
from void.core.state import STATE_DIR, ensure_private_dir, write_private

# Recent files live in the XDG state directory, owner-only (which files you
# edit is private). The old location is migrated on first use.
RECENT_FILES_PATH = os.path.join(STATE_DIR, "recent.json")
OLD_RECENT_FILES_PATH = os.path.expanduser("~/.void_recent_files.json")


def _migrate_recent_files():
    if os.path.exists(RECENT_FILES_PATH) or not os.path.exists(OLD_RECENT_FILES_PATH):
        return
    try:
        ensure_private_dir(os.path.dirname(RECENT_FILES_PATH))
        os.replace(OLD_RECENT_FILES_PATH, RECENT_FILES_PATH)
        os.chmod(RECENT_FILES_PATH, 0o600)
    except OSError:
        pass


def read_recent():
    _migrate_recent_files()
    try:
        with open(RECENT_FILES_PATH) as f:
            files = json.load(f)
    except (OSError, ValueError):
        return []
    return [f for f in files if isinstance(f, str)] if isinstance(files, list) else []


def add_recent_file(filepath):
    """Put `filepath` first in the recent list. A sensitive file (.env, keys...)
    is never recorded: which secrets you open is private too."""
    from void.core.state import is_sensitive
    if is_sensitive(filepath):
        return
    filepath = os.path.abspath(filepath)
    files = read_recent()
    if filepath in files:
        files.remove(filepath)
    files.insert(0, filepath)
    files = files[:settings["max_recent_files"]]
    try:
        write_private(RECENT_FILES_PATH, json.dumps(files))
    except OSError:
        pass  # recent files are a convenience; never fail an open over them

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

# Recent files live in the XDG state directory. The old location is migrated
# on first use.
_STATE_HOME = os.environ.get("XDG_STATE_HOME") or os.path.expanduser("~/.local/state")
RECENT_FILES_PATH = os.path.join(_STATE_HOME, "void", "recent.json")
OLD_RECENT_FILES_PATH = os.path.expanduser("~/.void_recent_files.json")


def _migrate_recent_files():
    if os.path.exists(RECENT_FILES_PATH) or not os.path.exists(OLD_RECENT_FILES_PATH):
        return
    try:
        os.makedirs(os.path.dirname(RECENT_FILES_PATH), exist_ok=True)
        os.replace(OLD_RECENT_FILES_PATH, RECENT_FILES_PATH)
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
    filepath = os.path.abspath(filepath)
    files = read_recent()
    if filepath in files:
        files.remove(filepath)
    files.insert(0, filepath)
    files = files[:settings["max_recent_files"]]
    try:
        os.makedirs(os.path.dirname(RECENT_FILES_PATH), exist_ok=True)
        tmp = RECENT_FILES_PATH + ".tmp"
        with open(tmp, "w") as f:
            json.dump(files, f)
        os.replace(tmp, RECENT_FILES_PATH)
    except OSError:
        pass  # recent files are a convenience; never fail an open over them

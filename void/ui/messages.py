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

"""Status-line messages and their history (shown by :messages).

The latest message stays on the status line until the next keypress.
Phase 2 moves this into the Editor object; it's a module for now so the
Phase 1 fixes can report errors without blocking on getkey().
"""

MAX_HISTORY = 200

_history = []      # list of (level, text)
_current = None    # (level, text) or None


def notify(text, level="info"):
    global _current
    _current = (level, text)
    _history.append((level, text))
    if len(_history) > MAX_HISTORY:
        del _history[0]


def error(text):
    notify(text, "error")


def current():
    return _current


def clear_current():
    global _current
    _current = None


def history():
    return list(_history)


def reset():
    """For tests."""
    global _current
    _current = None
    _history.clear()

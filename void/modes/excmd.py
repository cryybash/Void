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

"""Ex command-line ranges: `:5`, `:.,$`, `:%`, `:'<,'>`, `:.+2,$-1`.

`parse_range` splits the range off a command and turns it into rows (0-based).
It knows nothing about the commands themselves (see Editor.run_command).
"""

import re


class ExError(ValueError):
    """A bad range; the message is shown as is."""


_NUM = re.compile(r"[0-9]+")          # ASCII digits only (Vim)


def _address(cmd, i, doc, row, marks):
    """One address at cmd[i:]: (row or None if there is none, index after it)."""
    base = None
    if i < len(cmd):
        ch = cmd[i]
        m = _NUM.match(cmd, i)
        if m:
            base, i = int(m.group()) - 1, m.end()
        elif ch == ".":
            base, i = row, i + 1
        elif ch == "$":
            base, i = doc.bottom, i + 1
        elif ch == "'" and i + 1 < len(cmd):
            mark = cmd[i + 1]
            if mark not in marks:
                raise ExError(f"E20: Mark not set: '{mark}")
            base, i = marks[mark], i + 2
    while i < len(cmd) and cmd[i] in "+-":
        sign = 1 if cmd[i] == "+" else -1
        m = _NUM.match(cmd, i + 1)
        step = int(m.group()) if m else 1
        i = m.end() if m else i + 1
        base = (row if base is None else base) + sign * step
    return base, i


def parse_range(cmd, doc, row, marks=None):
    """(first, last, rest of the command, whether a range was given).

    Without a range both rows are the cursor's. Rows past the end raise
    ExError (E16), except for a lone address (`:999` goes to the last line,
    as in interactive Vim): then `last` is clamped and `first` is None-free.
    """
    marks = marks or {}
    cmd = cmd.lstrip(" :")
    if cmd.startswith("%"):
        return 0, doc.bottom, cmd[1:].lstrip(), True
    first, i = _address(cmd, 0, doc, row, marks)
    last = first
    if i < len(cmd) and cmd[i] in ",;":
        if first is None:
            first = row
        if cmd[i] == ";":
            row = first
        last, i = _address(cmd, i + 1, doc, row, marks)
        if last is None:
            last = row
    if first is None:
        return row, row, cmd, False
    rest = cmd[i:].lstrip()
    if not rest:                         # a lone address: go to that line
        return first, max(0, min(last, doc.bottom)), rest, True
    if not (0 <= first <= doc.bottom and 0 <= last <= doc.bottom):
        raise ExError("E16: Invalid range")
    if first > last:
        first, last = last, first        # Vim asks; swapping is what it offers
    return first, last, rest, True

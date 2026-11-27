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

"""Headless driver: run key sequences against the editor without a terminal.

Used by the conformance suite (tests/conformance/*.toml). The case format is
language-neutral on purpose so the future Nim build can run the same files.

Case fields:
    name    -- description
    before  -- initial buffer text; CURSOR_MARKER ("|") marks the cursor
    keys    -- keys in vim notation: plain chars plus <Esc>, <CR>, <BS>, <Del>,
               <Tab>, <Up>/<Down>/<Left>/<Right>, <C-x>, <lt> for a literal "<"
    after   -- expected buffer text with the cursor marker
    mode    -- optional expected mode after the keys ("normal", "insert", ...)
    modified -- optional expected modified flag
    xfail   -- optional reason string: known bug, expected to fail until fixed
    marker  -- optional override for the cursor marker character
"""

import contextlib
import curses
import sys

from void.modes.keymap import parse_keys  # noqa: F401  (re-exported for tests)
from void.ui.screen import FakeScreen, KeysExhausted  # noqa: F401  (re-exported)

CURSOR_MARKER = "|"


def split_cursor(text, marker=CURSOR_MARKER):
    """Return (lines, row, col) from text containing exactly one marker."""
    if text.count(marker) != 1:
        raise ValueError(f"text must contain exactly one cursor marker {marker!r}")
    lines = text.split("\n")
    for row, line in enumerate(lines):
        col = line.find(marker)
        if col != -1:
            lines[row] = line[:col] + line[col + len(marker):]
            return lines, row, col
    raise AssertionError("unreachable")


def join_cursor(lines, row, col, marker=CURSOR_MARKER):
    out = list(lines)
    line = out[row]
    out[row] = line[:col] + marker + line[col:]
    return "\n".join(out)


@contextlib.contextmanager
def _patched_curses():
    """Stub curses calls that require initscr() so editor code runs headless."""
    saved = {name: getattr(curses, name) for name in ("color_pair", "curs_set")}
    curses.color_pair = lambda n: 0
    curses.curs_set = lambda v: None
    try:
        yield
    finally:
        for name, fn in saved.items():
            setattr(curses, name, fn)


class Result:
    def __init__(self, lines, row, col, mode, modified, running):
        self.lines = lines
        self.row = row
        self.col = col
        self.mode = mode
        self.modified = modified
        self.running = running

    def text(self, marker=CURSOR_MARKER):
        return join_cursor(self.lines, self.row, self.col, marker)


def make_editor(lines, row=0, col=0, filename=None, rows=24, cols=80):
    """An Editor with one tab holding `lines`, sized like a rows x cols terminal."""
    from void.config.keys import NEW_FILE_NAME
    from void.features.file_finder import FileFinder
    from void.features.terminal import InlineTerminal
    from void.modes.editor import Editor, Tab

    ed = Editor(terminal=InlineTerminal(None), finder=FileFinder())
    tab = Tab.new(filename or NEW_FILE_NAME, list(lines))
    tab.view.cursor.pos = (row, col)
    tab.view.viewport.n_rows = rows - 2
    tab.view.viewport.n_cols = cols - 1
    ed.add_tab(tab)
    return ed


def feed(ed, keys, rows=24, cols=80):
    """Send keys (Vim notation) to an editor through the real key reader."""
    from void.ui.input import read_key

    screen = FakeScreen(parse_keys(keys), rows, cols)
    while ed.running:
        try:
            k = read_key(screen)
        except KeysExhausted:
            break
        ed.handle_key(k)


def run_keys(before, keys, marker=CURSOR_MARKER, filename=None, rows=24, cols=80):
    """Run `keys` (vim notation) against `before`, return a Result."""
    from void.ui import messages

    messages.reset()
    lines, row, col = split_cursor(before, marker)
    ed = make_editor(lines, row, col, filename, rows, cols)
    feed(ed, keys, rows, cols)
    tab = ed.active_tab
    assert tab is not None
    return Result(list(tab.doc.lines), tab.view.cursor.row, tab.view.cursor.col,
                  ed.mode, tab.modified, ed.running)


def run_case(case):
    """Run one conformance case dict; return (ok, message)."""
    marker = case.get("marker", CURSOR_MARKER)
    result = run_keys(case["before"], case["keys"], marker=marker)
    problems = []
    got = result.text(marker)
    if got != case["after"]:
        problems.append(f"text:\n  expected {case['after']!r}\n  got      {got!r}")
    if "mode" in case and result.mode != case["mode"]:
        problems.append(f"mode: expected {case['mode']!r}, got {result.mode!r}")
    if "modified" in case and result.modified != case["modified"]:
        problems.append(f"modified: expected {case['modified']!r}, got {result.modified!r}")
    return (not problems), "\n".join(problems)


def load_cases(paths):
    import tomllib

    cases = []
    for path in paths:
        with open(path, "rb") as f:
            data = tomllib.load(f)
        for case in data.get("case", []):
            case = dict(case)
            case["_file"] = str(path)
            cases.append(case)
    return cases


def main(argv):
    """`python -m void --headless-test FILE...`: run conformance files, print a summary."""
    cases = load_cases(argv)
    passed = failed = xfailed = xpassed = 0
    for case in cases:
        ok, msg = run_case(case)
        if case.get("xfail"):
            if ok:
                xpassed += 1
                print(f"XPASS {case['_file']}: {case['name']}")
            else:
                xfailed += 1
        elif ok:
            passed += 1
        else:
            failed += 1
            print(f"FAIL  {case['_file']}: {case['name']}\n{msg}")
    print(f"{passed} passed, {failed} failed, {xfailed} xfailed, {xpassed} xpassed")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))

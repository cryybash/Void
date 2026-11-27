"""The eval tasks: realistic edits to Void's own code, frozen at fixtures/TAG.

Each task has:
  id, path        file under fixtures/
  instruction     what the model is asked to do (precise, like a real request)
  edits           reference [(old, new)]: every `old` occurs exactly once in
                  the file, applied in order -> the expected file
  unit            "func", "Class.method" or "Class": what the whole-function
                  format asks the model to rewrite; None = format not applicable
  test            optional Python run against the edited package (fixtures
                  copy) to accept equivalent solutions; only with --run-tests,
                  because it executes model-written code

Correctness without tests: the edited file must equal the expected one as an
AST with docstrings removed (formatting, comments and docstrings don't count),
or for TOML parse to the same data.
"""

import os

HERE = os.path.dirname(os.path.abspath(__file__))
FIXTURES = os.path.join(HERE, "fixtures")


def fixture_text(path):
    with open(os.path.join(FIXTURES, path), encoding="utf-8") as f:
        return f.read()


def apply_reference(text, edits):
    for old, new in edits:
        n = text.count(old)
        if n != 1:
            raise ValueError(f"reference `old` found {n} times: {old[:60]!r}")
        text = text.replace(old, new)
    return text


def expected_text(task):
    return apply_reference(fixture_text(task["path"]), task["edits"])


def T(id, path, instruction, edits, unit=None, test=None):
    return {"id": id, "path": path, "instruction": instruction, "edits": edits,
            "unit": unit, "test": test}


TASKS = [
    # ---------------------------------------------------------------- void/ui/messages.py
    T("msg-max-history", "void/ui/messages.py",
      "Raise MAX_HISTORY from 200 to 500.",
      [("MAX_HISTORY = 200", "MAX_HISTORY = 500")],
      test="from void.ui import messages as m\nassert m.MAX_HISTORY == 500"),
    T("msg-warning", "void/ui/messages.py",
      'Add a `warning(text)` function directly after `error(text)` that calls '
      '`notify(text, "warning")`.',
      [('def error(text):\n    notify(text, "error")\n',
        'def error(text):\n    notify(text, "error")\n\n\ndef warning(text):\n    notify(text, "warning")\n')],
      test='from void.ui import messages as m\nm.warning("x")\nassert m.current() == ("warning", "x")'),
    T("msg-history-limit", "void/ui/messages.py",
      "Give `history()` an optional `limit=None` parameter. When it is given, return "
      "only the last `limit` entries (still as a new list); without it, behave as now.",
      [("def history():\n    return list(_history)\n",
        "def history(limit=None):\n    if limit is None:\n        return list(_history)\n"
        "    return _history[-limit:]\n")],
      unit="history",
      test="from void.ui import messages as m\nfor i in range(5): m.notify(str(i))\n"
           "assert m.history(2) == [('info', '3'), ('info', '4')]\nassert len(m.history()) == 5\n"
           "h = m.history(2); h.append(1); assert len(m.history()) == 5"),

    # ---------------------------------------------------------------- void/core/state.py
    T("state-fsync", "void/core/state.py",
      "In `write_private`, make sure the data reaches the disk before the rename: right "
      "after `f.write(text)`, call `f.flush()` and then `os.fsync(f.fileno())`.",
      [("            f.write(text)\n",
        "            f.write(text)\n            f.flush()\n            os.fsync(f.fileno())\n")],
      unit="write_private"),
    T("state-rename-dir-mode", "void/core/state.py",
      "Rename the constant `DIR_MODE` to `PRIVATE_DIR_MODE` everywhere in this file.",
      [("DIR_MODE = 0o700", "PRIVATE_DIR_MODE = 0o700"),
       ("os.makedirs(path, mode=DIR_MODE, exist_ok=True)",
        "os.makedirs(path, mode=PRIVATE_DIR_MODE, exist_ok=True)"),
       ("os.chmod(path, DIR_MODE)", "os.chmod(path, PRIVATE_DIR_MODE)")],
      test="from void.core import state\nassert state.PRIVATE_DIR_MODE == 0o700\n"
           "assert not hasattr(state, 'DIR_MODE')\nimport tempfile, os\n"
           "d = os.path.join(tempfile.mkdtemp(), 'x'); state.ensure_private_dir(d)\n"
           "assert os.stat(d).st_mode & 0o777 == 0o700"),
    T("state-ssh-dir", "void/core/state.py",
      "In `is_sensitive`, when patterns are configured, also treat every path inside a "
      "directory named `.ssh` (at any depth) as sensitive: after computing `name`, return "
      'True if `"/.ssh/"` is in `full`.',
      [("    name = os.path.basename(full)\n",
        '    name = os.path.basename(full)\n    if "/.ssh/" in full:\n        return True\n')],
      unit="is_sensitive",
      test="from void.core.state import is_sensitive as s\n"
           "assert s('/h/u/.ssh/config', ['*.key'])\nassert not s('/h/u/ssh/config', ['*.key'])\n"
           "assert s('/h/a.key', ['*.key'])"),

    # ---------------------------------------------------------------- void/core/recent.py
    T("recent-skip-missing", "void/core/recent.py",
      "`add_recent_file` should not record paths that don't exist on disk: right after "
      "making the path absolute, return early if `os.path.exists(filepath)` is false.",
      [("    filepath = os.path.abspath(filepath)\n",
        "    filepath = os.path.abspath(filepath)\n    if not os.path.exists(filepath):\n        return\n")],
      unit="add_recent_file",
      test="import os, tempfile\nfrom void.core import recent\n"
           "recent.add_recent_file('/no/such/file/xyz')\nassert recent.read_recent() == []\n"
           "p = os.path.join(tempfile.mkdtemp(), 'f'); open(p, 'w').close()\n"
           "recent.add_recent_file(p)\nassert recent.read_recent() == [p]"),
    T("recent-drop-deleted", "void/core/recent.py",
      "`read_recent` should leave out entries whose file no longer exists (keep the "
      "existing type checks).",
      [("    return [f for f in files if isinstance(f, str)] if isinstance(files, list) else []\n",
        "    return [f for f in files if isinstance(f, str) and os.path.exists(f)] "
        "if isinstance(files, list) else []\n")],
      unit="read_recent",
      test="import os, json, tempfile\nfrom void.core import recent, state\n"
           "p = os.path.join(tempfile.mkdtemp(), 'f'); open(p, 'w').close()\n"
           "state.write_private(recent.RECENT_FILES_PATH, json.dumps([p, '/gone/x', 3]))\n"
           "assert recent.read_recent() == [p]"),

    # ---------------------------------------------------------------- void/modes/excmd.py
    T("excmd-backwards", "void/modes/excmd.py",
      'In `parse_range`, when `first > last`, raise `ExError("E493: Backwards range given")` '
      "instead of swapping the two rows.",
      [("    if first > last:\n        first, last = last, first        # Vim asks; swapping is what it offers\n",
        '    if first > last:\n        raise ExError("E493: Backwards range given")\n')],
      unit="parse_range",
      test="from void.modes.excmd import parse_range, ExError\nclass D: bottom = 10\n"
           "try:\n    parse_range('5,3d', D(), 0)\n    raise SystemExit('no error')\n"
           "except ExError as e:\n    assert 'E493' in str(e)\n"
           "assert parse_range('3,5d', D(), 0)[:2] == (2, 4)"),
    T("excmd-rename-num", "void/modes/excmd.py",
      "Rename the module-level regex `_NUM` to `_NUMBER_RE` everywhere in this file.",
      [('_NUM = re.compile(r"\\d+")', '_NUMBER_RE = re.compile(r"\\d+")'),
       ("        m = _NUM.match(cmd, i)\n", "        m = _NUMBER_RE.match(cmd, i)\n"),
       ("        m = _NUM.match(cmd, i + 1)\n", "        m = _NUMBER_RE.match(cmd, i + 1)\n")],
      test="from void.modes import excmd\nassert hasattr(excmd, '_NUMBER_RE') and not hasattr(excmd, '_NUM')\n"
           "class D: bottom = 10\nassert excmd.parse_range('.+2,$-1d', D(), 0)[:2] == (2, 9)"),

    # ---------------------------------------------------------------- void/core/textwidth.py
    T("tw-word-joiner", "void/core/textwidth.py",
      "In `char_width`, also treat U+2060 (WORD JOINER) as zero width by adding `0x2060` "
      "at the end of the tuple of zero-width code points.",
      [("o in (0x200B, 0x200C, 0x200D, 0xFEFF)", "o in (0x200B, 0x200C, 0x200D, 0xFEFF, 0x2060)")],
      unit="char_width"),   # no test: U+2060 is category Cf, already width 0 at run time
    T("tw-del-glyph", "void/core/textwidth.py",
      "`display_char` should draw DEL (0x7F) as '␡' instead of '·'; all other control "
      "characters keep '·'.",
      [('    o = ord(ch)\n    if o < 0x20 or 0x7F <= o < 0xA0:\n        return "·"\n',
        '    o = ord(ch)\n    if o == 0x7F:\n        return "␡"\n    if o < 0x20 or 0x7F <= o < 0xA0:\n        return "·"\n')],
      unit="display_char",
      test="from void.core.textwidth import display_char as d\n"
           "assert d('\\x7f') == '␡' and d('\\x01') == '·' and d('\\x85') == '·' and d('a') == 'a'"),
    T("tw-line-width", "void/core/textwidth.py",
      "Add a function `line_width(line, tab_width)` directly after `col_to_x` that returns "
      "the display width of the whole line (use `display_width`).",
      [('    return display_width(line[:col], tab_width)\n',
        '    return display_width(line[:col], tab_width)\n\n\n'
        'def line_width(line, tab_width):\n    return display_width(line, tab_width)\n')],
      test="from void.core.textwidth import line_width\nassert line_width('a\\tb', 4) == 5\n"
           "assert line_width('漢x', 4) == 3"),

    # ---------------------------------------------------------------- void/core/view.py
    T("view-top", "void/core/view.py",
      "Add a read-only property `top` to `Viewport`, directly before the `bottom` "
      "property, that returns `self.row`.",
      [("    @property\n    def bottom(self):\n        return self.row + self.n_rows - 1\n",
        "    @property\n    def top(self):\n        return self.row\n\n"
        "    @property\n    def bottom(self):\n        return self.row + self.n_rows - 1\n")],
      unit="Viewport",
      test="from void.core.view import Viewport\nv = Viewport(10, 40, row=7)\nassert v.top == 7 and v.bottom == 16"),
    T("view-clamp-col", "void/core/view.py",
      "In `Cursor.clamp`, make sure the column is never negative: clamp it with "
      "`max(0, ...)` around the existing expression.",
      [("        self._col = min(self._col_hint, len(doc[self.row]))\n",
        "        self._col = max(0, min(self._col_hint, len(doc[self.row])))\n")],
      unit="Cursor.clamp",
      test="from void.core.view import Cursor\nclass D:\n    bottom = 0\n    def __getitem__(s, i): return 'abc'\n"
           "c = Cursor(0, 0, col_hint=-3)\nc.clamp(D())\nassert c.col == 0"),
    T("view-margin-default", "void/core/view.py",
      "Change the default `margin` of `Viewport.scroll_to` from 5 to 3.",
      [("def scroll_to(self, doc, cursor, gutter=0, margin=5, tab_width=4):",
        "def scroll_to(self, doc, cursor, gutter=0, margin=3, tab_width=4):")],
      unit="Viewport.scroll_to",
      test="import inspect\nfrom void.core.view import Viewport\n"
           "assert inspect.signature(Viewport.scroll_to).parameters['margin'].default == 3"),

    # ---------------------------------------------------------------- void/ui/eventloop.py
    T("el-cancel-timer", "void/ui/eventloop.py",
      "Add a method `cancel_timer(self, name)` to `EventLoop`, directly after `set_timer`, "
      "that removes the timer called `name` if there is one (no error if there isn't).",
      [("            self._timers[name] = time.monotonic() + max(delay, 0)\n",
        "            self._timers[name] = time.monotonic() + max(delay, 0)\n\n"
        "    def cancel_timer(self, name):\n        self._timers.pop(name, None)\n")],
      unit="EventLoop",
      test="from void.ui.eventloop import EventLoop\ne = EventLoop()\ne.set_timer('t', 10)\n"
           "e.cancel_timer('t'); e.cancel_timer('nope')\nassert e.wait(0) == set()\ne.close()"),
    T("el-has-timer", "void/ui/eventloop.py",
      "Add a method `has_timer(self, name)` to `EventLoop`, directly before `wait`, that "
      "returns whether a timer called `name` is pending.",
      [("    # -- waiting -----------------------------------------------------------------\n",
        "    def has_timer(self, name):\n        return name in self._timers\n\n"
        "    # -- waiting -----------------------------------------------------------------\n")],
      unit="EventLoop",
      test="from void.ui.eventloop import EventLoop\ne = EventLoop()\nassert not e.has_timer('t')\n"
           "e.set_timer('t', 10)\nassert e.has_timer('t')\ne.close()"),
    T("el-negative-wait", "void/ui/eventloop.py",
      "In `wait`, treat a negative `max_wait` as 0 (None still means no limit).",
      [("        timeout = max_wait\n",
        "        timeout = None if max_wait is None else max(max_wait, 0)\n")],
      unit="EventLoop.wait"),   # no test: selectors already treats a negative timeout as 0

    # ---------------------------------------------------------------- void/core/clipboard.py
    T("clip-timeout", "void/core/clipboard.py",
      "Change the clipboard tool TIMEOUT from 2.0 to 3.0 seconds.",
      [("TIMEOUT = 2.0               # seconds per tool call",
        "TIMEOUT = 3.0               # seconds per tool call")],
      test="from void.core import clipboard\nassert clipboard.TIMEOUT == 3.0"),
    T("clip-osc52-st", "void/core/clipboard.py",
      "End the OSC 52 sequence with ST (ESC backslash, `b\"\\x1b\\\\\"`) instead of BEL "
      "(`b\"\\x07\"`).",
      [('    writer(b"\\x1b]52;c;" + data + b"\\x07")\n',
        '    writer(b"\\x1b]52;c;" + data + b"\\x1b\\\\")\n')],
      unit="_osc52",
      test="from void.core import clipboard\nout = []\nclipboard.osc52_writer = out.append\n"
           "clipboard._osc52('hi')\nassert out == [b'\\x1b]52;c;aGk=\\x1b\\\\']"),
    T("clip-paste-crlf", "void/core/clipboard.py",
      '`paste` should convert CRLF line endings to LF in the text it returns.',
      [('    return out.stdout.decode("utf-8", errors="replace")\n',
        '    return out.stdout.decode("utf-8", errors="replace").replace("\\r\\n", "\\n")\n')],
      unit="paste"),

    # ---------------------------------------------------------------- void/core/fileio.py
    T("fio-describe-bom", "void/core/fileio.py",
      'In `FileFormat.describe`, show "BOM" for the "utf-8-sig" encoding instead of the '
      "encoding name (other non-UTF-8 encodings are still shown by name).",
      [('        if self.encoding != "utf-8":\n            parts.append(self.encoding)\n',
        '        if self.encoding == "utf-8-sig":\n            parts.append("BOM")\n'
        '        elif self.encoding != "utf-8":\n            parts.append(self.encoding)\n')],
      unit="FileFormat.describe",
      test="from void.core.fileio import FileFormat as F\nassert F(encoding='utf-8-sig').describe() == 'BOM'\n"
           "assert F(encoding='latin-1').describe() == 'latin-1'\nassert F().describe() == ''"),
    T("fio-newline-name", "void/core/fileio.py",
      'Add a property `newline_name` to `FileFormat`, directly before `describe`, that '
      'returns "CRLF" when `newline` is "\\r\\n" and "LF" otherwise.',
      [("    def describe(self):\n",
        '    @property\n    def newline_name(self):\n        return "CRLF" if self.newline == "\\r\\n" else "LF"\n\n'
        "    def describe(self):\n")],
      unit="FileFormat",
      test="from void.core.fileio import FileFormat as F\nassert F(newline='\\r\\n').newline_name == 'CRLF'\n"
           "assert F().newline_name == 'LF'"),
    T("fio-sniff-bytes", "void/core/fileio.py",
      "Increase BINARY_SNIFF_BYTES to 16384.",
      [("BINARY_SNIFF_BYTES = 8192", "BINARY_SNIFF_BYTES = 16384")],
      test="from void.core import fileio\nassert fileio.BINARY_SNIFF_BYTES == 16384"),

    # ---------------------------------------------------------------- void/core/document.py
    T("doc-iter", "void/core/document.py",
      "Add an `__iter__` method to `Document`, directly after `__getitem__`, that iterates "
      "over the document's lines.",
      [("    def __getitem__(self, index):\n        return self.lines[index]\n",
        "    def __getitem__(self, index):\n        return self.lines[index]\n\n"
        "    def __iter__(self):\n        return iter(self.lines)\n")],
      # Document is already iterable through __getitem__; check the new method exists
      test="from void.core.document import Document\nassert '__iter__' in Document.__dict__\n"
           "assert list(Document(['a', 'b'])) == ['a', 'b']"),
    T("doc-line-count", "void/core/document.py",
      "Add a read-only property `line_count` to `Document`, directly after the `bottom` "
      "property, that returns the number of lines.",
      [("    @property\n    def bottom(self):\n        return len(self.lines) - 1\n",
        "    @property\n    def bottom(self):\n        return len(self.lines) - 1\n\n"
        "    @property\n    def line_count(self):\n        return len(self.lines)\n")],
      test="from void.core.document import Document\nassert Document(['a', 'b', 'c']).line_count == 3"),
    T("doc-get-text-order", "void/core/document.py",
      "`Document.get_text` should accept its two positions in either order: if `start` "
      "comes after `end`, swap them before extracting the text.",
      [("    def get_text(self, start, end):\n        (r1, c1), (r2, c2) = start, end\n",
        "    def get_text(self, start, end):\n        (r1, c1), (r2, c2) = start, end\n        if (r1, c1) > (r2, c2):\n"
        "            (r1, c1), (r2, c2) = (r2, c2), (r1, c1)\n")],
      unit="Document.get_text",
      test="from void.core.document import Document\nd = Document(['hello', 'world'])\n"
           "assert d.get_text((1, 2), (0, 1)) == 'ello\\nwo' == d.get_text((0, 1), (1, 2))"),

    # ---------------------------------------------------------------- void/modes/editor.py (long file)
    T("ed-close-msg", "void/modes/editor.py",
      "In `Editor.close_tab`, change the message shown when closing the last tab to "
      "\"Can't close the last tab (use :q to quit)\".",
      [("messages.error(\"Can't close the last tab (use :q)\")",
        "messages.error(\"Can't close the last tab (use :q to quit)\")")],
      unit="Editor.close_tab"),
    T("ed-negative-tab", "void/modes/editor.py",
      "`Editor.go_to_tab` should accept negative indexes counting from the end (-1 is "
      "the last tab), like Python lists: add `len(self.tabs)` to a negative index first.",
      [("    def go_to_tab(self, index):\n",
        "    def go_to_tab(self, index):\n        if index < 0:\n            index += len(self.tabs)\n")],
      unit="Editor.go_to_tab"),
    T("ed-count-cap", "void/modes/editor.py",
      "In `Editor._take_count`, cap the combined count at 999999 (`min(..., 999_999)`) "
      "in the final return.",
      [("        return (typed or 1) * (op_count or 1), True\n",
        "        return min((typed or 1) * (op_count or 1), 999_999), True\n")],
      unit="Editor._take_count"),

    # ---------------------------------------------------------------- tests/conformance/find.toml
    T("conf-2fa", "tests/conformance/find.toml",
      'Append a new conformance case at the end of the file: name "2fa goes to the '
      'second a", before "|a b a b a", keys "2fa", after "a b a b |a".',
      [('before = "a|(b)c"\nkeys = "v%d"\nafter = "a|c"\n',
        'before = "a|(b)c"\nkeys = "v%d"\nafter = "a|c"\n\n[[case]]\nname = "2fa goes to the second a"\n'
        'before = "|a b a b a"\nkeys = "2fa"\nafter = "a b a b |a"\n')]),
]

TASKS_BY_ID = {t["id"]: t for t in TASKS}

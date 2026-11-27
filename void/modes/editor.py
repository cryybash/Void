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

"""The Editor: every piece of editor state has exactly one owner here.

* `Document` (core.document) owns text, path, file format, undo tree, revision.
* `View` (core.view) owns a cursor, selection and scroll over one document.
* `Editor` owns tabs, mode, registers, search, the pending operator/count and
  the record for `.`.

Keys come in through `Editor.handle_key`. Nothing here draws or reads the
terminal; the UI renders the editor's state and feeds it keys, which is what
lets the headless driver and the tests run the real editor.
"""

import os
from dataclasses import dataclass

from void.config.keys import INDENT_STR, INDENT_WIDTH, KEY_CTRL_F, KEY_CTRL_T, NEW_FILE_NAME
from void.config.settings import CONFIG_PATH, create_default_config, settings
from void.core.document import Document
from void.core.fileio import (FileOpenError, FileSaveError, load_file, new_file_format,
                              save_file)
from void.core.recent import add_recent_file
from void.core.view import View
from void.edit import operators as ops
from void.edit.motions import MOTIONS, MotionContext, first_non_blank
from void.modes.keymap import default_keymaps
from void.modes.search import SearchState
from void.ui import messages
from void.ui.input import Paste, is_text

VISUAL_MODES = {"char": "visual", "line": "visual-line", "block": "visual-block"}

AUTO_PAIRS = {"(": ")", "[": "]", "{": "}", '"': '"', "'": "'"}
CLOSERS = set(AUTO_PAIRS.values())
QUOTES = {'"', "'"}


def _is_word_char(ch):
    return bool(ch) and (ch.isalnum() or ch == "_")


def normalize_path(filename):
    """Absolute, symlink-resolved path, or the placeholder for unnamed buffers."""
    if not filename or filename == NEW_FILE_NAME:
        return NEW_FILE_NAME
    return os.path.realpath(os.path.expanduser(filename))


def indent_for_new_line(line):
    """Indentation for a line following `line`: same indent, one more after ':'."""
    indent = line[:len(line) - len(line.lstrip())]
    if line.rstrip().endswith(":"):
        indent += INDENT_STR
    return indent


# ------------------------------------------------------------------------------
#  Tabs
# ------------------------------------------------------------------------------

class Tab:
    """A tab shows one document through one view."""

    def __init__(self, doc, row=0, col=0):
        self.doc = doc
        self.view = View(doc, row, col)
        self.highlighter = None    # owned by the UI (void.ui.syntax.Highlighter)

    def close(self):
        self.view.close()
        if self.highlighter is not None:
            self.highlighter.close()
            self.highlighter = None

    @classmethod
    def new(cls, filename=NEW_FILE_NAME, lines=None, fmt=None):
        if fmt is None:
            fmt = new_file_format(settings["trailing_newline"])
        doc = Document(lines or [""], path=normalize_path(filename), fmt=fmt,
                       max_undo=settings["max_undo"])
        return cls(doc)

    @property
    def filename(self):
        return self.doc.path

    @filename.setter
    def filename(self, value):
        self.doc.path = normalize_path(value)

    @property
    def fmt(self):
        return self.doc.fmt

    @property
    def modified(self):
        return self.doc.modified

    @property
    def is_unnamed(self):
        return self.doc.path == NEW_FILE_NAME

    @property
    def display_path(self):
        """Path for the status bar: relative to cwd when inside it, ~ for home."""
        if self.is_unnamed:
            return NEW_FILE_NAME
        path = self.doc.path
        cwd = os.getcwd()
        if path.startswith(cwd + os.sep):
            return os.path.relpath(path, cwd)
        home = os.path.expanduser("~")
        if path.startswith(home + os.sep):
            return "~" + path[len(home):]
        return path

    @property
    def display_name(self):
        name = NEW_FILE_NAME if self.is_unnamed else os.path.basename(self.doc.path)
        return "● " + name if self.modified else name


def save(filename, doc, fmt=None):
    """Write a document to disk. Returns True on success.

    Errors are reported on the status line; the file on disk is never
    truncated by a failed save (see core/fileio.py).
    """
    if not filename or filename == NEW_FILE_NAME:
        messages.error("No file name (use :saveas <name>)")
        return False
    if fmt is None:
        fmt = new_file_format(settings["trailing_newline"])
    try:
        save_file(filename, doc.lines, fmt)
    except FileSaveError as e:
        messages.error(f"Save failed: {e}")
        return False
    return True


def load_tab(filepath):
    """Open a file as a new Tab, or report why it can't be opened and return None."""
    try:
        lines, fmt = load_file(filepath, settings["trailing_newline"])
    except FileOpenError as e:
        messages.error(str(e))
        return None
    tab = Tab.new(filepath, lines, fmt)
    if fmt.encoding == "latin-1":
        messages.notify(f"{tab.display_path}: not valid UTF-8, opened as latin-1 "
                        "(it will be saved as latin-1)")
    add_recent_file(tab.filename)
    return tab


# ------------------------------------------------------------------------------
#  Editor
# ------------------------------------------------------------------------------

@dataclass
class _PendingOp:
    name: str
    keys: tuple
    count: int | None


class Editor:
    def __init__(self, terminal=None, finder=None):
        self.tabs = []
        self.active_index = 0
        self.mode = "normal"
        self.registers = ops.Registers()
        self.search = SearchState()
        self.keymaps = default_keymaps()
        self.operators = {
            "delete": ops.op_delete,
            "yank": ops.op_yank,
            "change": ops.op_change,
            "indent": ops.make_indent_op(INDENT_STR, 1),
            "dedent": ops.make_indent_op(INDENT_STR, -1),
        }
        self.running = True
        self.terminal = terminal
        self.finder = finder
        self.terminal_focused = False
        self.finder_focused = False
        self.cmdline = ""          # text typed after ':' or '/'
        self.pager = None          # lines shown by :messages until a key is pressed
        self.on_tab_switch = []    # callbacks (the HUD resets its timer)

        # Normal-mode command being typed
        self._seq = []
        self._count = ""
        self._op = None
        # Undo step left open while in insert mode
        self._insert_doc = None
        # Recording for "."
        self._rec = None
        self._rec_rev = None
        self.last_change = None    # (count string, keys)
        self._replaying = False

    # -- tabs ------------------------------------------------------------------

    @property
    def active_tab(self):
        return self.tabs[self.active_index] if self.tabs else None

    @property
    def doc(self):
        return self.tabs[self.active_index].doc

    @property
    def view(self):
        return self.tabs[self.active_index].view

    @property
    def cursor(self):
        return self.tabs[self.active_index].view.cursor

    def add_tab(self, tab):
        self.tabs.append(tab)
        self.active_index = len(self.tabs) - 1

    def find_tab(self, filename):
        target = normalize_path(filename)
        if target == NEW_FILE_NAME:
            return -1
        for i, tab in enumerate(self.tabs):
            if tab.filename == target:
                return i
        return -1

    def modified_tabs(self):
        return [tab for tab in self.tabs if tab.modified]

    def go_to_tab(self, index):
        if 0 <= index < len(self.tabs) and index != self.active_index:
            self._leave_tab()
            self.active_index = index
            self._entered_tab()

    def next_tab(self):
        if len(self.tabs) > 1:
            self.go_to_tab((self.active_index + 1) % len(self.tabs))

    def prev_tab(self):
        if len(self.tabs) > 1:
            self.go_to_tab((self.active_index - 1) % len(self.tabs))

    def close_tab(self, force=False):
        tab = self.active_tab
        if tab.modified and not force:
            messages.error(f'"{tab.display_path}" has unsaved changes (add ! to override)')
            return False
        if len(self.tabs) <= 1:
            messages.error("Can't close the last tab (use :q)")
            return False
        self._leave_tab()
        tab.close()
        self.tabs.pop(self.active_index)
        self.active_index = min(self.active_index, len(self.tabs) - 1)
        self._entered_tab()
        return True

    def _leave_tab(self):
        if self.tabs:
            self.view.selection.reset()
        if self.mode != "normal":
            self._finish_insert()
            self.mode = "normal"

    def _entered_tab(self):
        self.search.reset()
        self._reset_pending()
        for fn in self.on_tab_switch:
            fn()

    def open_file(self, filepath):
        """Switch to the file's tab, opening it if needed. Returns the tab or None."""
        existing = self.find_tab(filepath)
        if existing != -1:
            self.go_to_tab(existing)
            return self.active_tab
        tab = load_tab(filepath)
        if tab is None:
            return None
        if self.tabs:
            self._leave_tab()
        self.add_tab(tab)
        self._entered_tab()
        return tab

    def save_tab(self, tab):
        if save(tab.filename, tab.doc, tab.fmt):
            tab.doc.mark_saved()
            extra = tab.fmt.describe()
            messages.notify(f'"{tab.display_path}" written, {len(tab.doc)}L'
                            + (f" [{extra}]" if extra else ""))
            return True
        return False

    # -- top-level key routing ----------------------------------------------------

    def handle_key(self, k):
        if k is None or k == "KEY_RESIZE":
            return

        if self.pager is not None:
            self.pager = None
            return

        if k == KEY_CTRL_T and self.terminal is not None:
            t = self.terminal
            if self.terminal_focused:
                t.visible = False
                self.terminal_focused = False
            else:
                t.visible = True
                self.terminal_focused = True
            return
        if self.terminal_focused:
            if self.terminal.handle_key(k) == "blur":
                self.terminal_focused = False
            return

        if k == KEY_CTRL_F and self.finder is not None:
            f = self.finder
            if self.finder_focused:
                f.visible = False
                self.finder_focused = False
            else:
                if not f.visible:
                    f.visible = True
                    f.refresh_files()
                self.finder_focused = True
            return
        if self.finder_focused:
            result = self.finder.handle_key(k)
            if result == "blur":
                self.finder_focused = False
            elif result and self.open_file(result) is not None:
                self.finder_focused = False
                self.finder.visible = False
            return

        if not self.tabs:
            return

        if self.mode in ("command", "search"):
            self._prompt_key(k)
        elif self.mode == "insert":
            self._record(k)
            self._insert_key(k)
        elif self.mode in VISUAL_MODES.values():
            self._visual_key(k)
        else:
            self._normal_key(k)

    # -- normal mode -----------------------------------------------------------------

    def _reset_pending(self):
        self._seq = []
        self._count = ""
        self._op = None

    def _take_count(self):
        """(count, explicit) combining the operator's count and the motion's."""
        typed = int(self._count) if self._count else None
        self._count = ""
        op_count = self._op.count if self._op else None
        if typed is None and op_count is None:
            return 1, False
        return (typed or 1) * (op_count or 1), True

    def _normal_key(self, k):
        idle = not self._seq and not self._count and self._op is None
        if idle:
            if self.search.confirming and k in ("y", "n", "a", "q"):
                self._confirm_step(k)
                return
            if isinstance(k, Paste):
                if k:
                    self._run_change(lambda: self._paste_text(k))
                return
            self._start_record()
        self._record(k)

        if not self._seq and len(k) == 1 and k.isdigit() and (k != "0" or self._count):
            self._count += k
            return

        self._seq.append(k)
        if self._op is not None and tuple(self._seq) == self._op.keys:
            # Operator key doubled (dd, yy, >>): whole lines
            seq_count, _ = self._take_count()
            region = ops.region_from_lines(self.doc, self.cursor.row, seq_count)
            self._apply_operator(self._op.name, region)
            self._end_command()
            return

        binding, more = self.keymaps["normal"].lookup(self._seq)
        if binding is None:
            if not more:
                self._cancel()
            return
        kind, name = binding.split(":", 1)
        keys = tuple(self._seq)
        self._seq = []

        if kind == "operator":
            if self._op is not None:
                self._cancel()
                return
            count = int(self._count) if self._count else None
            self._count = ""
            self._op = _PendingOp(name, keys, count)
            return

        count, explicit = self._take_count()
        if kind == "motion":
            if self._op is not None:
                if name == "word_forward" and self._op.name == "change":
                    name = "change_word"
                target = self._motion(name, count, explicit, op=True)
                if target is not None:
                    region = ops.region_from_motion(self.doc, self.cursor.pos, target)
                    self._apply_operator(self._op.name, region)
            else:
                self._move(name, count, explicit)
        elif self._op is not None:
            self._cancel()
            return
        else:
            self._run_command(name, count, explicit)
        self._end_command()

    def _cancel(self):
        self._reset_pending()
        self._rec = None

    def _motion(self, name, count, explicit, op=False):
        ctx = MotionContext(count=count, explicit_count=explicit, op=op, search=self.search)
        return MOTIONS[name](self.doc, self.cursor, ctx)

    def _move(self, name, count=1, explicit=False):
        target = self._motion(name, count, explicit)
        if target is None:
            return
        if target.keep_hint:
            self.cursor.set_keep_hint(*target.pos)
        else:
            self.cursor.pos = target.pos

    def _apply_operator(self, name, region, visual=False):
        doc, cursor = self.doc, self.cursor
        doc.begin(cursor=cursor.pos)
        new_mode = self.operators[name](doc, cursor, self.registers, region, visual)
        if new_mode == "insert":
            self._enter_insert()
        else:
            # Normal mode: the cursor sits on a character, never past the last one
            line = doc[cursor.row]
            if cursor.col >= len(line) > 0:
                cursor.col = len(line) - 1
            doc.commit(cursor=cursor.pos)
        self._op = None

    def _run_change(self, fn):
        """Run `fn` as one undo step."""
        doc, cursor = self.doc, self.cursor
        doc.begin(cursor=cursor.pos)
        try:
            fn()
        finally:
            doc.commit(cursor=self.cursor.pos)

    def _run_command(self, name, count, explicit):
        fn = COMMANDS[name]
        if name in _NO_UNDO_STEP:
            fn(self, count, explicit)
            return
        doc, start = self.doc, self.cursor.pos
        doc.begin(cursor=start)
        try:
            fn(self, count, explicit)
        finally:
            if self.mode == "insert" and self._insert_doc is doc:
                pass   # the undo step stays open for the insert session
            else:
                doc.commit(cursor=self.cursor.pos if self.tabs and self.doc is doc else None)

    # -- "." repeat -------------------------------------------------------------------

    def _start_record(self):
        if self._replaying:
            return
        self._rec = []
        self._rec_rev = (self.doc, self.doc.rev)

    def _record(self, k):
        if self._rec is not None and not self._replaying:
            self._rec.append(k)

    def _end_command(self):
        """A normal-mode command finished: keep it for "." if it changed text."""
        self._reset_pending()
        if self._rec is None or self._replaying:
            return
        if self.mode == "insert":
            return            # keep recording until the insert session ends
        doc, rev = self._rec_rev
        if self.tabs and self.doc is doc and doc.rev != rev:
            self._save_change()
        self._rec = None

    def _save_change(self):
        keys = self._rec
        i = 0
        while i < len(keys) and len(keys[i]) == 1 and keys[i].isdigit():
            i += 1
        self.last_change = ("".join(keys[:i]), keys[i:])

    def _repeat(self, count, explicit):
        if self.last_change is None:
            return
        count_str, keys = self.last_change
        if explicit:
            count_str = str(count)
        self._rec = None
        self._replaying = True
        try:
            for k in list(count_str) + list(keys):
                self.handle_key(k)
        finally:
            self._replaying = False

    # -- insert mode -----------------------------------------------------------------

    def _enter_insert(self):
        """Switch to insert mode, keeping the command's undo step open until <Esc>.

        Callers are inside a transaction already (a command or an operator), so
        "o" / "cw" / "i" and the text typed after them undo as one step.
        """
        self._insert_doc = self.doc
        self.mode = "insert"

    def _finish_insert(self):
        doc = self._insert_doc
        self._insert_doc = None
        if doc is not None:
            same = self.tabs and self.doc is doc
            doc.commit(cursor=self.cursor.pos if same else None)

    def _insert_key(self, k):
        if isinstance(k, Paste):
            if k:
                self._paste_text(k)
            return
        binding, _ = self.keymaps["insert"].lookup([k])
        if binding is not None:
            kind, name = binding.split(":", 1)
            if kind == "motion":
                self._move(name)
            else:
                COMMANDS[name](self, 1, False)
            return
        if len(k) == 1 and is_text(k):
            self._insert_char(k)
        # anything else (F-keys, unknown control chars...) is ignored

    def _paste_text(self, text):
        """Insert pasted text verbatim: no auto-indent, no auto-pairing."""
        self.cursor.pos = self.doc.insert(self.cursor.pos, str(text))

    def _insert_char(self, k):
        doc, cursor = self.doc, self.cursor
        line = doc[cursor.row]
        nxt = line[cursor.col] if cursor.col < len(line) else ""
        prev = line[cursor.col - 1] if cursor.col > 0 else ""
        text = k
        if settings["auto_pair"]:
            if k in CLOSERS and nxt == k:
                cursor.col += 1        # typing a closer that's already there steps over it
                return
            if k in AUTO_PAIRS:
                if k in QUOTES:
                    pair = not _is_word_char(prev) and not _is_word_char(nxt)
                else:
                    pair = nxt == "" or nxt.isspace() or nxt in CLOSERS or nxt in ",;:"
                if pair:
                    text = k + AUTO_PAIRS[k]
        row, col = cursor.pos
        doc.insert((row, col), text)
        cursor.pos = (row, col + 1)

    # -- visual mode -------------------------------------------------------------------

    def _visual_key(self, k):
        if not self._seq and len(k) == 1 and k.isdigit() and (k != "0" or self._count):
            self._count += k
            return
        self._seq.append(k)
        binding, more = self.keymaps["visual"].lookup(self._seq)
        if binding is None:
            if not more:
                self._reset_pending()
            return
        self._seq = []
        kind, name = binding.split(":", 1)
        count, explicit = self._take_count()
        if kind == "motion":
            self._move(name, count, explicit)
        elif kind == "operator":
            sel = self.view.selection
            region = ops.region_from_selection(self.doc, sel, self.cursor)
            sel.reset()
            self.mode = "normal"
            self._apply_operator(name, region, visual=True)
        else:
            COMMANDS[name](self, count, explicit)
        self._reset_pending()

    def _visual(self, kind):
        sel = self.view.selection
        if self.mode in VISUAL_MODES.values():
            if sel.mode == kind:
                sel.reset()
                self.mode = "normal"
                return
            sel.mode = kind
        else:
            sel.start(kind, self.cursor)
        self.mode = VISUAL_MODES[kind]

    # -- command line and search prompt ----------------------------------------------

    def _prompt_key(self, k):
        if k == "\n":
            text = self.cmdline
            mode = self.mode
            self.mode = "normal"
            self.cmdline = ""
            if mode == "command":
                text = text.strip()
                if text:
                    self.run_command(text)
            else:
                self._run_search(text)
        elif k in ("KEY_BACKSPACE", "\x7f"):
            if not self.cmdline:
                self.mode = "normal"
            else:
                self.cmdline = self.cmdline[:-1]
        elif k == "\x1b":
            self.mode = "normal"
            self.cmdline = ""
        elif is_text(k):
            self.cmdline += str(k).split("\n")[0]

    def _run_search(self, query):
        if not query:
            return
        doc, search = self.doc, self.search
        parts = query.split("/")
        if len(parts) == 3 and parts[2] in ("g", "gc"):
            find_text, replace_text, flag = parts
            search.find_all(doc, find_text)
            if not search.matches:
                messages.error(f"Pattern not found: {find_text}")
                return
            if flag == "gc":
                search.replacement = replace_text
                search.confirming = True
                search.match_index = 0
                search.confirm_rev = None
                self.cursor.pos = search.matches[0]
            else:
                count = 0

                def _replace():
                    nonlocal count
                    count = search.replace_all(doc, replace_text)
                self._run_change(_replace)
                messages.notify(f"{count} substitution{'s' if count != 1 else ''}")
        else:
            search.find_all(doc, query)
            if not search.matches:
                messages.error(f"Pattern not found: {query}")
            self._move("search_next")

    def _confirm_step(self, k):
        """One y/n/a/q answer while confirming /find/replace/gc."""
        doc, search = self.doc, self.search
        # Every answer is its own transaction, joined onto the step the previous
        # answer made, so the whole session undoes in one go. Nothing stays open
        # between keys, so leaving confirm mode any other way loses nothing.
        join = search.confirm_rev is not None and search.confirm_rev == doc.rev
        rev_before = doc.rev
        doc.begin(cursor=self.cursor.pos, join=join)
        try:
            if k == "y":
                more = search.replace_current(doc)
            elif k == "n":
                more = search.skip_current()
            elif k == "a":
                search.replace_remaining(doc)
                more = False
            else:  # q
                more = False
            if more:
                self.cursor.pos = search.current
        finally:
            doc.commit(cursor=self.cursor.pos)
        if doc.rev != rev_before:
            search.confirm_rev = doc.rev     # this answer started the session's step
        if not more:
            count = search.replaced_count
            search.reset()
            messages.notify(f"{count} substitution{'s' if count != 1 else ''}")

    # -- ex commands ----------------------------------------------------------------------

    def _unsaved_names(self, tabs):
        return ", ".join(t.display_path for t in tabs)

    def _quit(self):
        self.running = False

    def run_command(self, cmd):
        tab = self.active_tab
        others_unsaved = [t for t in self.tabs if t is not tab and t.modified]

        if cmd == "w":
            self.save_tab(tab)
        elif cmd in ("wq", "x"):
            if (cmd == "x" and not tab.modified) or self.save_tab(tab):
                if others_unsaved:
                    messages.error("Other tabs have unsaved changes: "
                                   f"{self._unsaved_names(others_unsaved)} "
                                   "(:wqa to save all, :qa! to discard)")
                else:
                    self._quit()
        elif cmd in ("q", "qa", "qall"):
            unsaved = self.modified_tabs()
            if unsaved:
                messages.error(f"No write since last change: {self._unsaved_names(unsaved)} "
                               "(add ! to override)")
            else:
                self._quit()
        elif cmd in ("q!", "qa!", "qall!"):
            self._quit()
        elif cmd in ("wa", "wall", "wqa", "wqall", "xa", "xall"):
            failed = [t for t in self.modified_tabs() if not self.save_tab(t)]
            if cmd not in ("wa", "wall"):
                if failed:
                    messages.error(f"Not quitting; couldn't save: {self._unsaved_names(failed)}")
                else:
                    self._quit()
        elif cmd in ("tabn", "tabnext"):
            self.next_tab()
        elif cmd in ("tabp", "tabprev"):
            self.prev_tab()
        elif cmd in ("tabc", "tabclose", "tabc!", "tabclose!"):
            self.close_tab(force=cmd.endswith("!"))
        elif cmd.startswith("e ") or cmd.startswith("tabnew "):
            filepath = cmd.split(" ", 1)[1].strip()
            if filepath:
                self.open_file(filepath)
        elif cmd.startswith("saveas "):
            new_filename = cmd[7:].strip()
            if new_filename:
                old = tab.filename
                tab.filename = new_filename
                if self.save_tab(tab):
                    add_recent_file(tab.filename)
                else:
                    tab.doc.path = old
        elif cmd in ("messages", "mes"):
            self.pager = messages.history() or [("info", "(no messages)")]
        elif cmd == "config":
            create_default_config()
            self.open_file(CONFIG_PATH)
        else:
            messages.error(f"Not an editor command: {cmd}")


# ------------------------------------------------------------------------------
#  Commands: name -> fn(editor, count, explicit_count)
# ------------------------------------------------------------------------------

def _delete_char(ed, count, explicit):
    doc, cursor = ed.doc, ed.cursor
    line = doc[cursor.row]
    if cursor.col >= len(line):
        return
    end = (cursor.row, min(cursor.col + count, len(line)))
    ops.op_delete(doc, cursor, ed.registers, ops.Region(ops.CHAR, cursor.pos, end))
    line = doc[cursor.row]
    if cursor.col >= len(line) and cursor.col > 0:
        cursor.col = len(line) - 1


def _put(after):
    def put(ed, count, explicit):
        ops.put(ed.doc, ed.cursor, ed.registers, after)
    return put


def _insert(ed, count, explicit):
    ed._enter_insert()


def _open_line(below):
    def open_line(ed, count, explicit):
        row = ed.cursor.row + 1 if below else ed.cursor.row
        ed.doc.insert_lines(row, [""])
        ed.cursor.pos = (row, 0)
        ed._enter_insert()
    return open_line


def _undo(ed, count, explicit):
    for _ in range(count):
        pos = ed.doc.undo()
        if pos is None:
            break
        ed.cursor.pos = pos


def _redo(ed, count, explicit):
    for _ in range(count):
        pos = ed.doc.redo()
        if pos is None:
            break
        ed.cursor.pos = pos


def _scroll(fraction, direction):
    def scroll(ed, count, explicit):
        doc, cursor, vp = ed.doc, ed.cursor, ed.view.viewport
        if fraction == "half":
            amount = vp.n_rows // 2
            vp.row = max(0, min(vp.row + amount * direction, doc.bottom))
        else:
            amount = max(vp.n_rows - 1, 1)
            vp.row = max(0, min(vp.row + amount * direction, max(doc.bottom - vp.n_rows + 1, 0)))
        row = max(0, min(cursor.row + amount * direction, doc.bottom))
        cursor.set_keep_hint(row, min(cursor.col_hint, len(doc[row])))
    return scroll


def _insert_exit(ed, count, explicit):
    ed.mode = "normal"
    ed._finish_insert()
    ed._end_command()


def _insert_newline(ed, count, explicit):
    doc, cursor = ed.doc, ed.cursor
    row, col = cursor.pos
    if not settings["auto_indent"]:
        cursor.pos = doc.insert((row, col), "\n")
        return
    if col == 0:
        # At the start of a line: just open a blank line above, no indent
        doc.insert((row, 0), "\n")
        cursor.pos = (row + 1, 0)
        return
    indent = indent_for_new_line(doc[row][:col])
    cursor.pos = doc.insert((row, col), "\n" + indent)


def _insert_backspace(ed, count, explicit):
    doc, cursor = ed.doc, ed.cursor
    row, col = cursor.pos
    if (row, col) == (0, 0):
        return
    line = doc[row]
    before = line[:col]
    if settings["auto_pair"] and 0 < col < len(line) and AUTO_PAIRS.get(line[col - 1]) == line[col]:
        doc.delete((row, col - 1), (row, col + 1))     # inside an empty pair: both halves
        cursor.pos = (row, col - 1)
    elif before and before.isspace() and len(before) >= INDENT_WIDTH:
        remove = len(before) % INDENT_WIDTH or INDENT_WIDTH
        doc.delete((row, col - remove), (row, col))    # back to the previous indent level
        cursor.pos = (row, col - remove)
    elif col > 0:
        doc.delete((row, col - 1), (row, col))
        cursor.pos = (row, col - 1)
    else:
        prev = len(doc[row - 1])
        doc.delete((row - 1, prev), (row, 0))
        cursor.pos = (row - 1, prev)


def _insert_delete(ed, count, explicit):
    doc, (row, col) = ed.doc, ed.cursor.pos
    if col < len(doc[row]):
        doc.delete((row, col), (row, col + 1))
    elif row < doc.bottom:
        doc.delete((row, col), (row + 1, 0))


def _command_line(ed, count, explicit):
    ed.mode = "command"
    ed.cmdline = ""


def _search_prompt(ed, count, explicit):
    ed.mode = "search"
    ed.cmdline = ""


def _visual_exit(ed, count, explicit):
    ed.view.selection.reset()
    ed.mode = "normal"


COMMANDS = {
    "delete_char": _delete_char,
    "put_after": _put(True),
    "put_before": _put(False),
    "insert": _insert,
    "open_below": _open_line(True),
    "open_above": _open_line(False),
    "undo": _undo,
    "redo": _redo,
    "repeat": lambda ed, count, explicit: ed._repeat(count, explicit),
    "visual_char": lambda ed, count, explicit: ed._visual("char"),
    "visual_line": lambda ed, count, explicit: ed._visual("line"),
    "visual_block": lambda ed, count, explicit: ed._visual("block"),
    "visual_exit": _visual_exit,
    "command_line": _command_line,
    "search_prompt": _search_prompt,
    "clear_search": lambda ed, count, explicit: ed.search.reset(),
    "next_tab": lambda ed, count, explicit: ed.next_tab(),
    "prev_tab": lambda ed, count, explicit: ed.prev_tab(),
    "half_page_down": _scroll("half", 1),
    "half_page_up": _scroll("half", -1),
    "page_down": _scroll("page", 1),
    "page_up": _scroll("page", -1),
    "insert_exit": _insert_exit,
    "insert_newline": _insert_newline,
    "insert_backspace": _insert_backspace,
    "insert_delete": _insert_delete,
}

# Commands that manage undo themselves or change no text
_NO_UNDO_STEP = {"undo", "redo", "repeat", "next_tab", "prev_tab", "command_line",
                 "search_prompt"}

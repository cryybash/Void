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
import re
from dataclasses import dataclass

from void.config.keys import INDENT_STR, INDENT_WIDTH, KEY_CTRL_F, KEY_CTRL_T, NEW_FILE_NAME
from void.config.settings import CONFIG_PATH, create_default_config, settings
from void.core import clipboard, swap, undofile
from void.core.document import Document
from void.core.fileio import (FileOpenError, FileSaveError, file_signature, load_file,
                              new_file_format, save_file)
from void.core.recent import add_recent_file
from void.core.state import is_sensitive
from void.core.view import END_OF_LINE, View
from void.edit import operators as ops
from void.edit.motions import (CHAR_MOTIONS, FIND_REVERSE, LINEWISE, MOTIONS, MotionContext,
                               Target, first_non_blank, repeat_find)
from void.edit.textobjects import TEXT_OBJECTS
from void.modes.keymap import default_keymaps, parse_keys
from void.modes.excmd import ExError, parse_range
from void.modes.search import PatternError, SearchState, split_unescaped
from void.ui import messages
from void.ui.input import FOCUS_IN, FOCUS_OUT, Paste, is_text

VISUAL_MODES = {"char": "visual", "line": "visual-line", "block": "visual-block"}

AUTO_PAIRS = {"(": ")", "[": "]", "{": "}", '"': '"', "'": "'"}
CLOSERS = set(AUTO_PAIRS.values())
QUOTES = {'"', "'"}
_DIGITS = "0123456789"     # count keys: ASCII digits only (int("²") would crash)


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
        self.journal = None        # crash-recovery journal (void.core.swap), if on
        self.recover_file = None   # journal a crash left for this file (:recover)
        # The file on disk as last read, written or acknowledged
        # (fileio.file_signature; None = it didn't exist)
        self.disk = None

    def close_journal(self):
        if self.journal is not None:
            self.journal.close()
            self.journal = None

    def close(self):
        self.close_journal()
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
    sig = file_signature(normalize_path(filepath))   # before reading: a change after is seen later
    try:
        lines, fmt = load_file(filepath, settings["trailing_newline"])
    except FileOpenError as e:
        messages.error(str(e))
        return None
    tab = Tab.new(filepath, lines, fmt)
    tab.disk = sig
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
        self.registers = ops.Registers(clipboard, settings)
        self.registers.special = {
            "/": lambda: self.search.query,
            "%": lambda: "" if self.active_tab.is_unnamed else self.active_tab.display_path,
            ":": lambda: self.last_ex,
        }
        self.last_ex = ""          # last ex command, for the ": register
        self.search = SearchState()
        self.keymaps = default_keymaps()
        self._ins_seq = []         # insert-mode keys that may start a mapping (jk)
        self._ins_start = None     # where the first of them was inserted
        self.operators = {
            "delete": ops.op_delete,
            "yank": ops.op_yank,
            "change": lambda *a: ops.op_change(*a, keep_indent=settings["auto_indent"]),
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
        self._swap_cleaned = False
        self._undo_cleaned = False
        self.file_prompt = None    # tab whose file changed on disk while modified here
        self.search_forward = True # the search prompt is / (True) or ? (False)
        self._search_origin = None # cursor when the search prompt opened (incsearch)
        self.visual_marks = {}     # '< and '> rows of the last visual area (for :'<,'>)
        self._last_sub = None      # (pattern, replacement) of the last :s, for a bare :s
        self._search_op = None     # (operator, count, explicit) waiting for d/pattern<CR>

        # Normal-mode command being typed
        self._seq = []
        self._count = ""
        self._op = None
        self._char_wait = None     # (kind, name) of a binding waiting for a character (f, t, r)
        self._char_arg = ""        # that character, for the command being run
        self._reg = None           # register typed with "x for this command
        self._reg_wait = False     # " typed, waiting for the register name
        self.last_find = None      # (motion name, char) of the last f/t/F/T, for ; and ,
        # Indent that o / O / <CR> inserted automatically: (row, indent), removed
        # again if the user leaves the line without typing anything on it (Vim)
        self._auto_indent = None
        self._ai_prev = None
        # Undo step left open while in insert mode
        self._insert_doc = None
        # Recording for "."
        self._rec = None
        self._rec_rev = None
        self._rec_visual = None    # size of the visual area a recorded operator used
        self.last_change = None    # (count string, keys, visual size or None)
        self._replaying = False
        for err in self.apply_user_keys(settings["keys"]):
            messages.error(err)

    # -- user keybinds ------------------------------------------------------------

    def apply_user_keys(self, table):
        """Layer [keys.normal] / [keys.visual] / [keys.insert] from config.toml
        on the default keymaps. Returns a list of problems (bad key names,
        unknown kinds or names); the other bindings still apply."""
        kinds = {"motion": {*MOTIONS, "repeat_find", "repeat_find_reverse"},
                 "operator": self.operators, "command": COMMANDS,
                 "textobject": TEXT_OBJECTS}
        errors = []
        for mode, binds in table.items():
            for lhs, rhs in binds.items():
                where = f'config.toml: [keys.{mode}] "{lhs}"'
                try:
                    if not parse_keys(lhs):
                        raise ValueError("no keys")
                except ValueError as e:
                    errors.append(f"{where}: {e}")
                    continue
                if rhs in ("nop", ""):
                    self.keymaps[mode].unbind(lhs)
                    continue
                kind, _, name = rhs.partition(":")
                if kind == "ex":
                    if not name.strip():
                        errors.append(f"{where}: ex: needs a command, like ex:w")
                        continue
                elif kind not in kinds:
                    errors.append(f'{where}: "{rhs}" should be motion:, operator:, '
                                  "command:, textobject: or ex:")
                    continue
                elif (name.partition("_")[2] if kind == "textobject" and
                      name.partition("_")[0] in ("inner", "a") else name) not in kinds[kind]:
                    errors.append(f"{where}: unknown {kind} '{name}' "
                                  "(see void/config/keybinds.md)")
                    continue
                if mode == "insert" and kind in ("operator", "textobject"):
                    errors.append(f"{where}: {kind}s can't be used in insert mode")
                    continue
                target = "textobject" if kind == "textobject" else mode
                self.keymaps[target].bind(lhs, rhs)
        return errors

    def _run_ex_binding(self, cmd):
        """An `ex:CMD` keybind: run the ex command as if typed after `:`."""
        self._rec = None                    # "." never repeats ex commands (Vim)
        self.run_command(cmd)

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
        if self.tabs:
            self.check_external([self.active_tab])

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
        self._load_undo(tab)
        self.attach_journal(tab)
        return tab

    # -- persistent undo (opt-in) ---------------------------------------------------

    def _undo_file_ok(self, tab):
        return (settings["persistent_undo"] and not tab.is_unnamed
                and not is_sensitive(tab.filename))

    def _load_undo(self, tab):
        if not self._undo_file_ok(tab):
            return
        if not self._undo_cleaned:
            self._undo_cleaned = True
            undofile.cleanup(settings["persistent_undo_max_age_days"])
        if os.path.exists(tab.filename):
            undofile.load(tab.doc)

    def _save_undo(self, tab):
        if not self._undo_file_ok(tab):
            return
        try:
            undofile.write(tab.doc, settings["persistent_undo_max_steps"])
        except OSError as e:
            messages.error(f"Couldn't save the undo history: {e.strerror or e}")

    # -- crash-recovery journal ---------------------------------------------------

    def attach_journal(self, tab):
        """Start journaling `tab`'s unsaved edits (if `swap_journal` is on), and
        report a journal a crash left behind for the file."""
        if (not settings["swap_journal"] or tab.is_unnamed or tab.journal is not None
                or is_sensitive(tab.filename)):
            return
        if not self._swap_cleaned:
            self._swap_cleaned = True
            swap.cleanup(settings["swap_max_age_days"])
        found = swap.check_existing(tab.filename)
        if found and found[0] == "in_use":
            messages.error(f'"{tab.display_path}" is open in another Void (pid {found[1]}); '
                           "not journaling it here")
            return
        if found:
            tab.recover_file = found[1]
            messages.error(f'"{tab.display_path}": unsaved changes from a crash were found. '
                           ":recover restores them, :discard deletes them")
            if len(found) > 2:
                messages.error(f"Changes from an earlier crash were kept in {found[2]}")
        tab.journal = swap.Journal(tab.doc, settings["swap_max_mb"] * 1024 * 1024,
                                   disk=tab.disk)

    def _renamed(self, tab):
        """The tab's file name changed (:saveas, :w NAME): journal under the new name."""
        tab.close_journal()
        self.attach_journal(tab)

    def _recover(self, tab, discard=False):
        file = tab.recover_file
        if file is None:
            messages.error("Nothing to recover for this file")
            return
        if not discard:
            try:
                n = swap.recover(tab.doc, file)
            except swap.RecoverError as e:
                messages.error(f"Can't recover: {e}")
                return
            tab.view.cursor.clamp(tab.doc)
            messages.notify(f'"{tab.display_path}": recovered {n} change{"s" if n != 1 else ""} '
                            "(u undoes it; :w to keep it)")
        try:
            os.unlink(file)
        except OSError:
            pass
        tab.recover_file = None
        if discard:
            messages.notify("Crash journal deleted")

    # -- files changed outside Void ---------------------------------------------

    def check_external(self, tabs=None):
        """Look for files changed on disk by another program (on terminal focus,
        a timer, a tab switch and before writing). An unmodified buffer is
        reloaded (`autoread`; one undo step, so u brings the old text back); a
        modified one asks whether to load the file or keep the buffer. Returns
        True if anything was reloaded or reported."""
        if self.mode != "normal" or self.file_prompt is not None or self.pager is not None:
            return False                    # never interrupt typing; checked again later
        changed = False
        for tab in self.tabs if tabs is None else tabs:
            if tab.is_unnamed:
                continue
            sig = file_signature(tab.filename)
            if sig == tab.disk:
                continue
            if sig is None:
                tab.disk = None
                changed = True
                messages.error(f'"{tab.display_path}" was deleted on disk '
                               "(the buffer is kept; :w writes it again)")
                continue
            if not tab.modified and self._same_as_buffer(tab):
                tab.disk = sig              # touched, or rewritten with the same text
                if tab.journal is not None:
                    tab.journal.saved(sig)
                continue
            changed = True
            if not tab.modified and settings["autoread"]:
                self.reload_tab(tab)
                continue
            self.file_prompt = tab
            self._file_prompt_message(tab)
            break                           # one question at a time
        return changed

    def _same_as_buffer(self, tab):
        try:
            lines, fmt = load_file(tab.filename, settings["trailing_newline"])
        except FileOpenError:
            return False
        return lines == tab.doc.lines and fmt == tab.fmt

    def _disk_changed(self, tab):
        """The file changed on disk since Void last read or wrote it."""
        if tab.is_unnamed:
            return False
        sig = file_signature(tab.filename)
        return sig != tab.disk and sig is not None

    def _file_prompt_message(self, tab):
        messages.error(f'"{tab.display_path}" changed on disk and has unsaved changes here: '
                       "[l]oad the file (u undoes it) or [k]eep yours?")

    def _file_prompt_key(self, k):
        tab = self.file_prompt
        if k in ("l", "L"):
            self.file_prompt = None
            self.reload_tab(tab)
        elif k in ("k", "K", "\x1b"):
            self.file_prompt = None
            tab.disk = file_signature(tab.filename)   # acknowledged: :w may overwrite it
            messages.notify(f'Kept your version of "{tab.display_path}" (:w overwrites the file)')
        elif k not in (FOCUS_IN, FOCUS_OUT):
            self._file_prompt_message(tab)

    def reload_tab(self, tab, quiet=False):
        """Replace the buffer with the file on disk as one undo step (only the
        lines that differ change, so the cursor and marks stay put)."""
        sig = file_signature(tab.filename)
        try:
            lines, fmt = load_file(tab.filename, settings["trailing_newline"])
        except FileOpenError as e:
            messages.error(f"Can't reload: {e}")
            return False
        doc = tab.doc
        pos = tab.view.cursor.pos
        old = doc.lines
        top = 0
        limit = min(len(old), len(lines))
        while top < limit and old[top] == lines[top]:
            top += 1
        bottom = 0
        while (bottom < limit - top
               and old[len(old) - 1 - bottom] == lines[len(lines) - 1 - bottom]):
            bottom += 1
        if top < len(old) or top < len(lines):
            mid = lines[top:len(lines) - bottom]
            if bottom:                              # rows after the change survive
                start, end = (top, 0), (len(old) - bottom, 0)
                text = "".join(line + "\n" for line in mid)
            elif top < len(old) and mid:            # change runs to the end
                start, end, text = (top, 0), doc.end, "\n".join(mid)
            elif top:                               # rows only added or dropped at the end
                start, end = (top - 1, len(old[top - 1])), doc.end
                text = "".join("\n" + line for line in mid)
            else:
                start, end, text = (0, 0), doc.end, "\n".join(lines)
            doc.replace(start, end, text, origin="reload")
        doc.fmt = fmt
        doc.mark_saved()
        tab.disk = sig
        if tab.journal is not None:
            tab.journal.saved(tab.disk)
        tab.view.cursor.pos = pos               # same line and column, like Vim
        tab.view.cursor.clamp(doc)
        if not quiet:
            messages.notify(f'"{tab.display_path}" changed on disk: reloaded (u undoes it)')
        return True

    def save_tab(self, tab, force=False):
        if not force and self._disk_changed(tab) and not (
                not tab.modified and self._same_as_buffer(tab)):
            messages.error(f'"{tab.display_path}" changed on disk since Void read it '
                           "(:w! overwrites it, :e! loads it)")
            return False
        if save(tab.filename, tab.doc, tab.fmt):
            tab.disk = file_signature(tab.filename)
            tab.doc.mark_saved()
            if tab.journal is not None:
                tab.journal.saved(tab.disk)
            self._save_undo(tab)
            extra = tab.fmt.describe()
            messages.notify(f'"{tab.display_path}" written, {len(tab.doc)}L'
                            + (f" [{extra}]" if extra else ""))
            return True
        return False

    # -- top-level key routing ----------------------------------------------------

    def handle_key(self, k):
        if k is None or k == "KEY_RESIZE":
            return

        if k in (FOCUS_IN, FOCUS_OUT):
            if k == FOCUS_IN:
                self.check_external()
            return

        if self.pager is not None:
            self.pager = None
            return

        if self.file_prompt is not None:
            self._file_prompt_key(k)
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
            if self._search_op is not None:
                self._record(k)
            self._prompt_key(k)
        elif self.mode == "insert":
            self._record(k)
            self._insert_key(k)
        elif self.mode in VISUAL_MODES.values():
            self._visual_key(k)
        else:
            self._normal_key(k)
        if self.mode == "normal" and self.tabs:
            self._clamp_normal()

    def _clamp_normal(self):
        """Normal mode: the cursor sits on a character, never past the last one.

        The remembered column is kept, so j/k after $ or on a short line still
        return to where they came from.
        """
        c = self.cursor
        n = len(self.doc[c.row])
        if c.col >= n and c.col > 0:
            c.set_keep_hint(c.row, max(n - 1, 0))

    # -- normal mode -----------------------------------------------------------------

    def _reset_pending(self):
        self._seq = []
        self._count = ""
        self._op = None
        self._char_wait = None
        self._reg = None
        self._reg_wait = False

    def _take_count(self):
        """(count, explicit) combining the operator's count and the motion's."""
        typed = int(self._count) if self._count else None
        self._count = ""
        op_count = self._op.count if self._op else None
        if typed is None and op_count is None:
            return 1, False
        return (typed or 1) * (op_count or 1), True

    @staticmethod
    def _is_char_arg(k):
        return isinstance(k, str) and len(k) == 1 and k != "\x1b"

    def _normal_key(self, k):
        idle = (not self._seq and not self._count and self._op is None
                and self._char_wait is None and self._reg is None and not self._reg_wait)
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

        if self._char_wait is not None:
            kind, name = self._char_wait
            self._char_wait = None
            if self._is_char_arg(k):
                self._dispatch(kind, name, k)
            else:
                self._cancel()
            return

        if self._register_key(k):
            return

        if not self._seq and len(k) == 1 and k in _DIGITS and (k != "0" or self._count):
            self._count += k
            return

        self._seq.append(k)
        if self._op is not None and tuple(self._seq) == self._op.keys:
            # Operator key doubled (dd, yy, >>): whole lines
            seq_count, _ = self._take_count()
            if self._op.name != "yank":     # dd, cc, >> start from the first non-blank (Vim)
                self.cursor.col = first_non_blank(self.doc[self.cursor.row])
            region = ops.region_from_lines(self.doc, self.cursor.row, seq_count)
            self._apply_operator(self._op.name, region)
            self._end_command()
            return

        if self._op is not None:
            # Operator pending: text objects (iw, a", i(...) come first
            binding, more = self.keymaps["textobject"].lookup(self._seq)
            if binding is not None:
                self._seq = []
                self._operate_textobject(binding.split(":", 1)[1])
                self._end_command()
                return
            if more:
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
        if name in CHAR_MOTIONS or name in CHAR_COMMANDS:
            self._char_wait = (kind, name)      # the count stays pending until the char
            return
        self._dispatch(kind, name)

    def _register_key(self, k):
        """Handle `"x` (choose a register for the next command). True if `k` was used."""
        if self._reg_wait:
            self._reg_wait = False
            if isinstance(k, str) and k in ops.REGISTER_NAMES:
                self._reg = k
            else:
                self._cancel()
            return True
        if k == '"' and not self._seq and self._op is None:
            self._reg_wait = True
            return True
        return False

    def _regs(self, reg_one=False):
        """The registers, set up for the command being run."""
        r = self.registers
        r.target = self._reg
        r.force_one = reg_one
        r.sync_allowed = not is_sensitive(self.doc.path)
        return r

    def _register_error(self):
        if self.registers.error:
            messages.error(self.registers.error)
            self.registers.error = None

    def _dispatch(self, kind, name, char=""):
        """Run a motion (alone or completing an operator) or a command."""
        count, explicit = self._take_count()
        if kind == "motion":
            if self._op is not None:
                if name == "word_forward" and self._op.name == "change":
                    name = "change_word"
                target = self._motion(name, count, explicit, op=True, char=char)
                if target is not None:
                    region = ops.region_from_motion(self.doc, self.cursor.pos, target,
                                                     self._op.name)
                    self._apply_operator(self._op.name, region,
                                         start=min(self.cursor.pos, target.pos),
                                         reg_one=name in REG_ONE_MOTIONS)
            else:
                self._move(name, count, explicit, char)
        elif kind == "ex":
            if self._op is not None:
                self._cancel()
                return
            self._run_ex_binding(name)
        elif self._op is not None and name in ("search_prompt", "search_prompt_backward"):
            # d/foo<CR>: the search is the operator's motion; "." keeps recording
            # through the prompt
            self._search_op = (self._op, count, explicit)
            self._op = None
            self._open_search(name == "search_prompt")
            return
        elif self._op is not None:
            self._cancel()
            return
        else:
            self._char_arg = char
            if name in ("undo", "redo"):
                self._rec = None            # u / <C-r> change text but "." never repeats them
            self._run_command(name, count, explicit)
        self._end_command()

    def _cancel(self):
        self._reset_pending()
        self._rec = None

    def _textobject(self, name, count, sel=None):
        """Find the text object `name` ("inner_word", "a_paren"...) at the cursor."""
        kind, obj = name.split("_", 1)
        return TEXT_OBJECTS[obj](self.doc, self.cursor.pos, count, kind == "inner", sel)

    def _operate_textobject(self, name):
        """diw, ca", yi(...: the pending operator over a text object."""
        count, _ = self._take_count()
        obj = self._textobject(name, count)
        if obj is None:
            self._op = None             # Vim beeps; the operator is cancelled
            return
        op = self._op.name
        region = ops.region_from_motion(self.doc, obj.start, Target(obj.end, obj.kind), op,
                                        adjust=obj.adjust)
        self._apply_operator(op, region, start=obj.start)

    def _select_textobject(self, name, count):
        """viw, va(, vip...: set the visual selection to a text object (or grow it)."""
        sel, cursor = self.view.selection, self.cursor
        anchor = sel.anchor
        current = None if anchor == cursor.pos else (anchor, cursor.pos)
        obj = self._textobject(name, count, current)
        if obj is None:
            return
        if obj.kind == LINEWISE:
            sel.mode = "line"
            if sel.anchor_row != obj.start[0]:
                sel.anchor_row, sel.anchor_col = obj.start
            cursor.pos = obj.end
        else:
            sel.mode = "char"
            sel.anchor_row, sel.anchor_col = obj.start
            cursor.pos = obj.visual_end(self.doc)
        self.mode = VISUAL_MODES[sel.mode]

    def _motion(self, name, count, explicit, op=False, char=""):
        if name in ("repeat_find", "repeat_find_reverse"):
            if self.last_find is None:
                return None
            found, char = self.last_find
            if name == "repeat_find_reverse":
                found = FIND_REVERSE[found]
            ctx = MotionContext(count=count, explicit_count=explicit, op=op, char=char)
            return repeat_find(found, self.doc, self.cursor, ctx)
        if name in CHAR_MOTIONS:
            self.last_find = (name, char)
        ctx = MotionContext(count=count, explicit_count=explicit, op=op, search=self.search,
                            char=char)
        return MOTIONS[name](self.doc, self.cursor, ctx)

    def _move(self, name, count=1, explicit=False, char=""):
        target = self._motion(name, count, explicit, char=char)
        if target is None:
            return
        if target.keep_hint:
            self.cursor.set_keep_hint(*target.pos)
        elif target.to_end:
            self.cursor.set_to_end(*target.pos)
        else:
            self.cursor.pos = target.pos

    def _operate(self, op_name, motion_name, count, explicit):
        """Apply an operator over a motion from a command (D = d$, C = c$, X = dh...)."""
        target = self._motion(motion_name, count, explicit, op=True)
        if target is not None:
            region = ops.region_from_motion(self.doc, self.cursor.pos, target, op_name)
            self._apply_operator(op_name, region, start=min(self.cursor.pos, target.pos))

    def _apply_operator(self, name, region, visual=False, start=None, reg_one=False):
        """Run an operator as one undo step. `start` is where the change "begins"
        for undo/redo (Vim: the start of the operated text); default the cursor.
        `reg_one`: the motion makes a delete always use register 1 (Vim)."""
        doc, cursor = self.doc, self.cursor
        if name in ("delete", "yank", "change") and self._reg in ops.READONLY_REGISTERS:
            messages.error(f'Invalid register name: "{self._reg}')
            self._op = None
            return
        doc.begin(cursor=start if start is not None else cursor.pos)
        new_mode = self.operators[name](doc, cursor, self._regs(reg_one), region, visual)
        self._register_error()
        if new_mode == "insert":
            self._enter_insert()
            line = doc[cursor.row]
            if region.kind == ops.LINE and line and line.isspace():
                self._auto_indent = (cursor.row, line)     # cc kept the indent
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
        self._rec_visual = None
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
        while i < len(keys) and len(keys[i]) == 1 and keys[i] in _DIGITS:
            i += 1
        self.last_change = ("".join(keys[:i]), keys[i:], self._rec_visual)

    def _repeat(self, count, explicit):
        if self.last_change is None:
            return
        count_str, keys, visual = self.last_change
        if explicit:
            count_str = str(count)
        if len(keys) > 1 and keys[0] == '"' and keys[1] in "12345678":
            # "1p... : each "." takes the next numbered register (Vim)
            keys = ['"', str(int(keys[1]) + 1)] + list(keys[2:])
            self.last_change = (count_str, keys, visual)
        self._rec = None
        self._replaying = True
        try:
            if visual is not None:
                self._reselect(visual)
                count_str = ""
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
        self._ins_seq, self._ins_start = [], None

    def _finish_insert(self):
        doc = self._insert_doc
        self._insert_doc = None
        if doc is not None:
            same = self.tabs and self.doc is doc
            doc.commit(cursor=self.cursor.pos if same else None)

    def _insert_key(self, k):
        # Any key typed after an automatic indent makes it the user's
        self._ai_prev, self._auto_indent = self._auto_indent, None
        if isinstance(k, Paste):
            if k:
                self._paste_text(k)
            return
        seq = self._ins_seq + [k]
        binding, more = self.keymaps["insert"].lookup(seq)
        if more:
            # Maybe the start of a mapping like "jk": type the key as usual and
            # take it back if the mapping completes
            if not self._ins_seq:
                self._ins_start = self.cursor.pos
            self._ins_seq = seq
            if len(k) == 1 and is_text(k):
                self._insert_char(k)
            return
        pending, start = self._ins_seq, self._ins_start
        self._ins_seq, self._ins_start = [], None
        if binding is None and pending:
            self._insert_key(k)             # not a mapping after all: the typed text stays
            return
        if binding is not None:
            if pending and start is not None and start < self.cursor.pos:
                self.doc.delete(start, self.cursor.pos)
                self.cursor.pos = start
            kind, name = binding.split(":", 1)
            if kind == "motion":
                self._move(name)
            elif kind == "ex":
                self._run_ex_binding(name)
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
        if self._char_wait is not None:
            _, name = self._char_wait
            self._char_wait = None
            if self._is_char_arg(k):
                count, explicit = self._take_count()
                self._move(name, count, explicit, k)
            self._reset_pending()
            return
        if self._register_key(k):
            return
        if not self._seq and len(k) == 1 and k in _DIGITS and (k != "0" or self._count):
            self._count += k
            return
        self._seq.append(k)
        binding, more = self.keymaps["textobject"].lookup(self._seq)
        if binding is not None:
            self._seq = []
            count, _ = self._take_count()
            self._select_textobject(binding.split(":", 1)[1], count)
            self._reset_pending()
            return
        if more:
            return
        binding, more = self.keymaps["visual"].lookup(self._seq)
        if binding is None:
            if not more:
                self._reset_pending()
            return
        keys = tuple(self._seq)
        self._seq = []
        kind, name = binding.split(":", 1)
        count, explicit = self._take_count()
        if kind == "motion" and name in CHAR_MOTIONS:
            self._char_wait = (kind, name)
            self._count = str(count) if explicit else ""
            return
        if kind == "ex":
            region = ops.region_from_selection(self.doc, self.view.selection, self.cursor)
            self.visual_marks = {"<": region.start[0], ">": region.end[0]}
            self.view.selection.reset()
            self.mode = "normal"
            self._run_ex_binding(name)
            return
        if kind == "motion":
            self._move(name, count, explicit)
        elif kind == "operator":
            sel = self.view.selection
            size = self._visual_size()
            region = ops.region_from_selection(self.doc, sel, self.cursor)
            start = min(sel.anchor, self.cursor.pos) if region.kind == ops.LINE else region.start
            sel.reset()
            self.mode = "normal"
            # Record for ".": the operator (and any text typed after c) is
            # replayed on an area of the same size at the cursor (Vim)
            self._start_record()
            if self._rec is not None:
                if self._reg is not None:
                    self._rec.extend(('"', self._reg))
                self._rec.extend(keys)
                self._rec_visual = size
            self._apply_operator(name, region, visual=True, start=start)
            self._end_command()
        else:
            COMMANDS[name](self, count, explicit)
        self._reset_pending()

    def _visual_size(self):
        """(mode, line count, columns) of the selection, for repeating with "."
        (Vim's redo_VIsual): columns is the width on one line (or a block), the
        end column on the last line otherwise, None after $."""
        sel, c = self.view.selection, self.cursor
        s_row, s_col, e_row, e_col = sel.get_range(c)
        lines = e_row - s_row + 1
        if c.col_hint == END_OF_LINE:
            cols = None
        elif sel.mode == "block" or lines == 1:
            cols = e_col - s_col + 1
        else:
            cols = e_col
        return sel.mode, lines, cols

    def _reselect(self, size):
        """Select an area of `size` (from _visual_size) starting at the cursor."""
        mode, lines, cols = size
        doc, c, sel = self.doc, self.cursor, self.view.selection
        sel.start(mode, c)
        row = min(c.row + lines - 1, doc.bottom)
        last = max(len(doc[row]) - 1, 0)
        if cols is None:
            c.set_to_end(row, last)
        elif mode == "line":
            c.set_keep_hint(row, min(c.col, last))
        elif mode == "block" or lines == 1:
            c.pos = (row, min(c.col + cols - 1, last))
        else:
            c.pos = (row, min(cols, last))
        self.mode = VISUAL_MODES[mode]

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
                self._end_incsearch()
                if self._search_op is not None:
                    self._operator_search(text)
                else:
                    self._run_search(text)
            return
        if k in ("KEY_BACKSPACE", "\x7f"):
            if not self.cmdline:
                self._cancel_prompt()
                return
            self.cmdline = self.cmdline[:-1]
        elif k == "\x1b":
            self._cancel_prompt()
            return
        elif is_text(k):
            self.cmdline += str(k).split("\n")[0]
        else:
            return
        if self.mode == "search":
            self._incsearch()

    def _cancel_prompt(self):
        if self.mode == "search":
            self._end_incsearch()
        if self._search_op is not None:
            self._search_op = None
            self._cancel()
        self.mode = "normal"
        self.cmdline = ""

    def _operator_search(self, text):
        """Finish d/pattern<CR> (any operator): operate up to the match (exclusive)."""
        op, count, explicit = self._search_op
        self._search_op = None
        doc, search = self.doc, self.search
        pattern = self._search_parts(text)[0] or search.query
        try:
            if not pattern:
                raise PatternError("E35: No previous regular expression")
            search.find_all(doc, pattern)
        except PatternError as e:
            messages.error(str(e))
            self._cancel()
            return
        search.direction = 1 if self.search_forward else -1
        if not search.matches:
            messages.error(f"E486: Pattern not found: {pattern}")
            self._cancel()
            return
        self._op = op
        target = self._motion("search_next", count, explicit, op=True)
        if target is not None:
            region = ops.region_from_motion(doc, self.cursor.pos, target, op.name)
            self._apply_operator(op.name, region, start=min(self.cursor.pos, target.pos),
                                 reg_one=True)
        self._end_command()

    def _open_search(self, forward):
        self.mode = "search"
        self.cmdline = ""
        self.search_forward = forward
        self._search_origin = (self.cursor.pos, self.cursor.col_hint)

    @staticmethod
    def _search_parts(text):
        """(pattern, replacement, flag) of what was typed after / or ?.
        `find/repl/g` and `find/repl/gc` are Void's replace-all forms; in
        anything else an unescaped / ends the pattern (Vim's offset, ignored)."""
        parts = split_unescaped(text)
        if len(parts) == 3 and parts[2] in ("g", "gc"):
            return parts[0], parts[1], parts[2]
        return parts[0], None, None

    def _incsearch(self):
        """Show the matches of the pattern being typed and jump to the next one;
        an unfinished or invalid pattern just shows nothing (yet)."""
        search, origin = self.search, self._search_origin
        search.preview = None
        if origin is None:
            return
        self.cursor.pos = origin[0]
        if not settings["incsearch"] or not self.cmdline:
            return
        try:
            from void.modes.search import compile_pattern
            pattern = compile_pattern(self._search_parts(self.cmdline)[0])
        except PatternError:
            return
        if not pattern.pattern:
            return
        search.preview = pattern
        found = search.find_next(self.doc, origin[0], self.search_forward, pattern)
        if found is not None:
            self.cursor.pos = found

    def _end_incsearch(self):
        origin = self._search_origin
        self.search.preview = None
        self._search_origin = None
        if origin is not None:
            self.cursor.restore(*origin[0], origin[1])

    def _run_search(self, query):
        doc, search = self.doc, self.search
        pattern, replacement, flag = self._search_parts(query)
        if not pattern:
            if not query or replacement is None:
                pattern = search.query          # / alone repeats the last search (Vim)
            if not pattern:
                if query:
                    messages.error("E35: No previous regular expression")
                return
        if replacement is not None:
            self._replace_prompt(pattern, replacement, flag)
            return
        try:
            search.find_all(doc, pattern)
        except PatternError as e:
            messages.error(str(e))
            return
        search.direction = 1 if self.search_forward else -1
        if not search.matches:
            messages.error(f"E486: Pattern not found: {pattern}")
            return
        self._move("search_next")

    def _replace_prompt(self, pattern, replacement, flag):
        """/find/repl/g (replace all) and /find/repl/gc (ask at each match)."""
        doc, search = self.doc, self.search
        try:
            if flag == "gc":
                if search.start_confirm(doc, pattern, replacement):
                    self.cursor.pos = search.matches[0]
                else:
                    messages.error(f"E486: Pattern not found: {pattern}")
                return
            count = 0

            def _replace():
                nonlocal count
                count = search.substitute(doc, pattern, replacement)
            self._run_change(_replace)
        except PatternError as e:
            messages.error(str(e))
            return
        if count:
            messages.notify(f"{count} substitution{'s' if count != 1 else ''}")
        else:
            messages.error(f"E486: Pattern not found: {pattern}")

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
                if search.replace_remaining(doc):
                    row = search.last_row
                    self.cursor.pos = (row, first_non_blank(doc[row]))
                more = False
            else:  # q
                more = False
            if more:
                self.cursor.pos = search.current
            elif k in ("y", "n") and search.replaced_count:
                row = search.last_row             # ran out of matches (Vim)
                self.cursor.pos = (row, first_non_blank(doc[row]))
        finally:
            doc.commit(cursor=self.cursor.pos)
        if doc.rev != rev_before:
            search.confirm_rev = doc.rev     # this answer started the session's step
        if not more:
            count = search.replaced_count
            search.reset()
            messages.notify(f"{count} substitution{'s' if count != 1 else ''}")

    # -- ex commands ----------------------------------------------------------------------

    def _substitute(self, first, last, delim, body):
        """:[range]s/pattern/replacement/[flags]: flags g (every match in a
        line), c (confirm), i / I (ignore / match case), n (count only), e (no
        error when nothing matches). Any non-word character can be the
        delimiter. A bare :s repeats the last one without its flags."""
        doc, search = self.doc, self.search
        if delim is None:
            if self._last_sub is None or body.strip():
                messages.error("E35: No previous substitute" if self._last_sub is None
                               else f"E488: Trailing characters: {body.strip()}")
                return
            pattern, replacement = self._last_sub
            flags = ""
        else:
            parts = split_unescaped(body, delim)
            if len(parts) > 3:
                messages.error(f"E488: Trailing characters: {delim.join(parts[3:])}")
                return
            pattern = parts[0]
            replacement = parts[1] if len(parts) > 1 else ""
            flags = parts[2].strip() if len(parts) > 2 else ""
            bad = "".join(ch for ch in flags if ch not in "gciIne&")
            if bad:
                messages.error(f"E488: Trailing characters: {bad}")
                return
            if not pattern:
                pattern = search.query
                if not pattern:
                    messages.error("E35: No previous regular expression")
                    return
        self._last_sub = (pattern, replacement)
        typed = pattern
        if "i" in flags:
            pattern = "\\c" + pattern
        elif "I" in flags:
            pattern = "\\C" + pattern
        rows = range(first, last + 1)
        every = "g" in flags
        try:
            if "n" in flags:
                n = search.substitute(doc, pattern, replacement, rows, every, count_only=True)
                messages.notify(f"{n} match{'es' if n != 1 else ''}")
                search.set_query(typed)
                return
            if "c" in flags:
                if search.start_confirm(doc, pattern, replacement, rows, every):
                    self.cursor.pos = search.matches[0]
                elif "e" not in flags:
                    messages.error(f"E486: Pattern not found: {typed}")
                return
            count = 0

            def _replace():
                nonlocal count
                count = search.substitute(doc, pattern, replacement, rows, every)
                if count:
                    row = search.last_row
                    self.cursor.pos = (row, first_non_blank(doc[row]))
            self._run_change(_replace)
            search.set_query(typed)          # n now searches for it (Vim)
        except PatternError as e:
            messages.error(str(e))
            return
        if count:
            lines = search.lines_changed
            messages.notify(f"{count} substitution{'s' if count != 1 else ''} on "
                            f"{lines} line{'s' if lines != 1 else ''}")
        elif "e" not in flags:
            messages.error(f"E486: Pattern not found: {typed}")

    def _ranged_command(self, first, last, rest):
        """Commands after a range: none (go to the line), d, y, > and <."""
        doc = self.doc
        if not rest:
            self.cursor.pos = (last, first_non_blank(doc[last]))
            return
        m = _LINE_OP.match(rest)
        if m is None:
            messages.error(f"E492: Not an editor command (with a range): {rest}")
            return
        name, reg = m.group(1), m.group(2)
        region = ops.Region(ops.LINE, (first, 0), (last, 0))
        if name[0] in "<>":
            self.cursor.pos = (first, 0)
            self._apply_operator("indent" if name[0] == ">" else "dedent", region)
            self.cursor.pos = (last, first_non_blank(doc[last]))
            return
        self._reg = reg
        try:
            if name.startswith("y"):
                pos = self.cursor.pos
                self._apply_operator("yank", region)
                self.cursor.pos = pos
            else:
                self.cursor.pos = (first, 0)
                self._apply_operator("delete", region)
                row = min(first, doc.bottom)
                self.cursor.pos = (row, first_non_blank(doc[row]))
        finally:
            self._reg = None

    def _write_to(self, tab, filename):
        """:w NAME. An unnamed buffer takes the name; otherwise a copy is written
        and the buffer keeps its own file and modified state (Vim)."""
        if tab.is_unnamed:
            tab.filename = filename
            if self.save_tab(tab):
                add_recent_file(tab.filename)
                self._renamed(tab)
            else:
                tab.doc.path = NEW_FILE_NAME
            return
        path = normalize_path(filename)
        if save(path, tab.doc, tab.fmt):
            messages.notify(f'"{filename}" written, {len(tab.doc)}L')

    def _register_listing(self):
        """Lines for :registers (internal copies only: never reads the clipboard)."""
        kinds = {ops.CHAR: "c", ops.LINE: "l", ops.BLOCK: "b"}
        rows = [("info", "Type Name Content")]
        for name, lines, kind in self.registers.contents():
            text = "^J".join(lines) + ("^J" if kind == ops.LINE else "")
            rows.append(("info", f'  {kinds[kind]}  "{name}   {text[:200]}'))
        return rows

    def _unsaved_names(self, tabs):
        return ", ".join(t.display_path for t in tabs)

    def _quit(self):
        for tab in self.tabs:
            tab.close_journal()            # a normal exit leaves nothing to recover
        self.running = False

    def run_command(self, cmd):
        self.last_ex = cmd
        tab = self.active_tab
        others_unsaved = [t for t in self.tabs if t is not tab and t.modified]

        try:
            first, last, rest, ranged = parse_range(cmd, self.doc, self.cursor.row,
                                                    self.visual_marks)
        except ExError as e:
            messages.error(str(e))
            return
        sub = _SUBSTITUTE.match(rest)
        if sub:
            self._substitute(first, last, sub.group(1), sub.group(2) or "")
            return
        if ranged or _LINE_OP.match(rest):
            self._ranged_command(first, last, rest)
            return

        if cmd in ("w", "w!"):
            self.save_tab(tab, force=cmd == "w!")
        elif cmd.startswith("w ") and cmd[2:].strip():
            self._write_to(tab, cmd[2:].strip())
        elif cmd in ("wq", "x", "wq!", "x!"):
            if (cmd[0] == "x" and not tab.modified) or self.save_tab(tab, force=cmd.endswith("!")):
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
        elif cmd in ("e", "edit", "e!", "edit!"):
            if tab.is_unnamed:
                messages.error("No file name")
            elif tab.modified and not cmd.endswith("!"):
                messages.error(f'"{tab.display_path}" has unsaved changes (:e! discards them)')
            else:
                self.reload_tab(tab, quiet=True)
                messages.notify(f'"{tab.display_path}" reloaded, {len(tab.doc)}L')
        elif cmd in ("checkt", "checktime"):
            if not self.check_external():
                messages.notify("No files changed on disk")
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
                    self._renamed(tab)
                else:
                    tab.doc.path = old
        elif cmd in ("recover", "rec"):
            self._recover(tab)
        elif cmd == "discard":
            self._recover(tab, discard=True)
        elif cmd in ("reg", "registers", "di", "display"):
            self.pager = self._register_listing()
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
    ed._apply_operator("delete", ops.Region(ops.CHAR, cursor.pos, end))


def _put(after):
    def put(ed, count, explicit):
        regs = ed._regs()
        if not ops.put(ed.doc, ed.cursor, regs, after, count):
            if not regs.error:
                name = ed._reg if ed._reg not in (None, '"') else '"'
                messages.error(f"Nothing in register {name}")
        ed._register_error()
    return put


def _insert(ed, count, explicit):
    ed._enter_insert()


def _append(ed, count, explicit):
    """a: insert after the character under the cursor."""
    c = ed.cursor
    c.col = min(c.col + 1, len(ed.doc[c.row]))
    ed.doc.set_cursor_before(c.pos)
    ed._enter_insert()


def _append_end(ed, count, explicit):
    """A: insert at the end of the line."""
    ed.cursor.col = len(ed.doc[ed.cursor.row])
    ed.doc.set_cursor_before(ed.cursor.pos)
    ed._enter_insert()


def _insert_first_non_blank(ed, count, explicit):
    """I: insert before the first non-blank character."""
    ed.cursor.col = first_non_blank(ed.doc[ed.cursor.row])
    ed.doc.set_cursor_before(ed.cursor.pos)
    ed._enter_insert()


def _insert_line_start(ed, count, explicit):
    """gI: insert in column 0."""
    ed.cursor.col = 0
    ed.doc.set_cursor_before(ed.cursor.pos)
    ed._enter_insert()


def _open_line(below):
    def open_line(ed, count, explicit):
        doc, row = ed.doc, ed.cursor.row
        indent = ""
        if settings["auto_indent"]:
            line = doc[row]
            indent = indent_for_new_line(line) if below else line[:first_non_blank(line)]
        at = row + 1 if below else row
        doc.insert_lines(at, [indent])
        ed.cursor.pos = (at, len(indent))
        ed._enter_insert()
        if indent:
            ed._auto_indent = (at, indent)
    return open_line


def _operate(op_name, motion_name):
    def cmd(ed, count, explicit):
        ed._operate(op_name, motion_name, count, explicit)
    return cmd


def _operate_lines(op_name):
    def cmd(ed, count, explicit):
        ed._apply_operator(op_name, ops.region_from_lines(ed.doc, ed.cursor.row, count))
    return cmd


def _replace_char(ed, count, explicit):
    """r{char}: replace `count` characters with {char}; r<CR> splits the line."""
    doc, c, ch = ed.doc, ed.cursor, ed._char_arg
    row, col = c.pos
    if col + count > len(doc[row]):
        return                     # not enough characters: Vim does nothing
    if ch == "\n":
        doc.replace((row, col), (row, col + count), "\n")
        c.pos = (row + 1, 0)
        return
    doc.replace((row, col), (row, col + count), ch * count)
    c.col = col + count - 1


def _join(spaces):
    """J (spaces=True) / gJ: join `count` lines (at least two)."""
    def join(ed, count, explicit):
        doc, c = ed.doc, ed.cursor
        row = c.row
        joins = min(max(count, 2) - 1, doc.bottom - row)
        col = c.col
        for _ in range(joins):
            cur, nxt = doc[row], doc[row + 1]
            if not spaces:
                doc.replace((row, len(cur)), (row + 1, 0), "")
                col = len(cur)
                continue
            rest = nxt.lstrip(" \t")
            if not rest or not cur or rest.startswith(")"):
                sep, col = "", len(cur)
            elif cur[-1] in " \t":
                sep, col = "", len(cur)     # cursor on the joined text (Vim)
            else:
                sep, col = " ", len(cur)
            doc.replace((row, len(cur)), (row + 1, len(nxt) - len(rest)), sep)
        if joins:
            c.col = col
    return join


def _swap_char_case(ch):
    swapped = ch.swapcase()
    return swapped if len(swapped) == 1 else ch     # "ß".swapcase() is "SS": keep it


def _toggle_case(ed, count, explicit):
    """~: switch the case of `count` characters and move past them."""
    doc, c = ed.doc, ed.cursor
    row, col = c.pos
    line = doc[row]
    if not line:
        return
    end = min(col + count, len(line))
    doc.replace((row, col), (row, end), "".join(map(_swap_char_case, line[col:end])))
    c.col = min(end, len(line) - 1)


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


def _drop_untouched_indent(ed):
    """Remove an automatic indent the user typed nothing after (Vim's autoindent)."""
    ai = ed._ai_prev
    ed._ai_prev = None
    if ai is None:
        return False
    doc, c = ed.doc, ed.cursor
    row, indent = ai
    if c.row == row and row <= doc.bottom and doc[row] == indent:
        doc.delete((row, 0), (row, len(indent)))
        c.col = 0
        return True
    return False


def _insert_exit(ed, count, explicit):
    """<Esc>: back to normal mode; the cursor steps left onto the last typed char."""
    _drop_untouched_indent(ed)
    c = ed.cursor
    if c.col > 0:
        c.col -= 1
    ed.mode = "normal"
    ed._finish_insert()
    ed._end_command()


def _insert_newline(ed, count, explicit):
    doc, cursor = ed.doc, ed.cursor
    pending = ed._ai_prev
    if _drop_untouched_indent(ed):
        # The unused indent leaves the line it was on but carries over to the
        # new line (Vim): "o<CR>x" gives an empty line, then an indented x
        row, indent = pending
        cursor.pos = doc.insert((row, 0), "\n" + indent)
        ed._auto_indent = (cursor.row, indent)
        return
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
    if indent and cursor.col == len(doc[cursor.row]):
        ed._auto_indent = (cursor.row, indent)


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


_SUBSTITUTE = re.compile(r"(?:s|substitute)(?:([^\w\s\"|\\])(.*)|\s*()$)")
_LINE_OP = re.compile(r"(d|de|del|dele|delet|delete|y|ya|yan|yank|>+|<+)\s*([a-zA-Z0-9\"+*_-])?$")


def _ex(cmd):
    """A command that runs an ex command (bindable: command:write, command:quit...).
    From insert mode the insert's undo step is closed first and a new one opened
    after, so a save in the middle of typing really leaves the buffer saved."""
    def run(ed, count, explicit):
        if ed.mode == "insert":
            ed._finish_insert()
            ed.run_command(cmd)
            if ed.running and ed.tabs:
                ed.doc.begin(cursor=ed.cursor.pos)
                ed._enter_insert()
        else:
            ed.run_command(cmd)
    return run


_EX_COMMANDS = {"write": "w", "write_force": "w!", "quit": "q", "quit_force": "q!",
                "quit_all": "qa", "quit_all_force": "qa!", "write_quit": "wq",
                "write_all": "wa", "write_quit_all": "wqa", "reload": "e", "check_files": "checktime"}


def _command_line(ed, count, explicit):
    ed.mode = "command"
    ed.cmdline = ""


def _search_prompt(forward):
    def prompt(ed, count, explicit):
        ed._open_search(forward)
    return prompt


def _visual_command_line(ed, count, explicit):
    """: in visual mode: an ex command over the selected lines (:'<,'>)."""
    region = ops.region_from_selection(ed.doc, ed.view.selection, ed.cursor)
    ed.visual_marks = {"<": region.start[0], ">": region.end[0]}
    ed.view.selection.reset()
    ed.mode = "command"
    ed.cmdline = "'<,'>"


def _visual_exit(ed, count, explicit):
    ed.view.selection.reset()
    ed.mode = "normal"


COMMANDS = {
    "delete_char": _delete_char,
    "put_after": _put(True),
    "put_before": _put(False),
    "insert": _insert,
    "append": _append,
    "append_end": _append_end,
    "insert_first_non_blank": _insert_first_non_blank,
    "insert_line_start": _insert_line_start,
    "change_to_end": _operate("change", "line_end"),
    "delete_to_end": _operate("delete", "line_end"),
    "substitute_char": _operate("change", "right"),
    "substitute_line": _operate_lines("change"),
    "delete_char_before": _operate("delete", "left"),
    "yank_line": _operate_lines("yank"),
    "replace_char": _replace_char,
    "join_lines": _join(True),
    "join_lines_raw": _join(False),
    "toggle_case": _toggle_case,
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
    **{name: _ex(cmd) for name, cmd in _EX_COMMANDS.items()},
    "search_prompt": _search_prompt(True),
    "search_prompt_backward": _search_prompt(False),
    "visual_command_line": _visual_command_line,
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
                 "search_prompt", "search_prompt_backward", "visual_command_line",
                 *_EX_COMMANDS,
                 # operator shortcuts: _apply_operator opens and closes the step itself
                 "change_to_end", "delete_to_end", "substitute_char", "substitute_line",
                 "delete_char_before", "yank_line"}

# A delete over these motions always goes to register 1, even within a line (Vim)
REG_ONE_MOTIONS = {"match_pair", "search_next", "search_prev", "search_word_forward",
                   "search_word_backward", "search_text_forward", "search_text_backward"}

# Commands that wait for one more key (its character is in Editor._char_arg)
CHAR_COMMANDS = {"replace_char"}

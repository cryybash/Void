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

"""Keymaps: key sequences to actions, one layer per mode.

Keys are written in Vim notation ("dd", "<C-d>", "<Left>", "gg"). A binding
is a string "kind:name":

    motion:NAME     a motion from void.edit.motions (moves; usable after an operator)
    operator:NAME   waits for a motion (or its own key again for whole lines)
    command:NAME    an editor command (void.modes.dispatch.COMMANDS)

Operator-pending mode has no table of its own: it accepts every motion bound
in normal mode, which is what makes "d" + any motion work.

User keybinds (Phase 3) will be layered on top with `Keymap.bind`.
"""

import re

_NAMED_KEYS = {
    "esc": "\x1b",
    "cr": "\n",
    "enter": "\n",
    "bs": "\x7f",
    "del": "KEY_DC",
    "tab": "\t",
    "up": "KEY_UP",
    "down": "KEY_DOWN",
    "left": "KEY_LEFT",
    "right": "KEY_RIGHT",
    "home": "KEY_HOME",
    "end": "KEY_END",
    "pageup": "KEY_PPAGE",
    "pagedown": "KEY_NPAGE",
    "resize": "KEY_RESIZE",
    "lt": "<",
    "space": " ",
}

_KEY_TOKEN = re.compile(r"<([^<>]+)>")


def parse_keys(notation):
    """Turn Vim-style key notation into the key strings the editor receives."""
    keys = []
    i = 0
    while i < len(notation):
        m = _KEY_TOKEN.match(notation, i)
        if m:
            name = m.group(1)
            lower = name.lower()
            if lower in _NAMED_KEYS:
                keys.append(_NAMED_KEYS[lower])
            elif lower.startswith("c-") and len(name) == 3:
                keys.append(chr(ord(name[2].lower()) & 0x1F))
            elif re.fullmatch(r"f\d{1,2}", lower):
                keys.append(f"KEY_F({lower[1:]})")
            else:
                raise ValueError(f"unknown key name <{name}>")
            i = m.end()
        else:
            keys.append(notation[i])
            i += 1
    return keys


class _Node:
    __slots__ = ("children", "binding")

    def __init__(self):
        self.children = {}
        self.binding = None


class Keymap:
    """A trie of key sequences for one mode."""

    def __init__(self, bindings=None):
        self.root = _Node()
        for keys, action in (bindings or {}).items():
            self.bind(keys, action)

    def bind(self, keys, action):
        node = self.root
        for k in parse_keys(keys):
            node = node.children.setdefault(k, _Node())
        node.binding = action

    def lookup(self, seq):
        """(binding or None, is_prefix_of_longer_sequence) for a key sequence."""
        node = self.root
        for k in seq:
            node = node.children.get(k)
            if node is None:
                return None, False
        return node.binding, bool(node.children)

    def items(self, node=None, prefix=()):
        node = node or self.root
        if node.binding is not None:
            yield prefix, node.binding
        for k, child in node.children.items():
            yield from self.items(child, prefix + (k,))


_MOVEMENT = {
    "h": "motion:left",
    "l": "motion:right",
    "j": "motion:down",
    "k": "motion:up",
    "<Left>": "motion:left_wrap",
    "<Right>": "motion:right_wrap",
    "<Down>": "motion:down",
    "<Up>": "motion:up",
    "w": "motion:word_forward",
    "b": "motion:word_backward",
    "e": "motion:word_end",
    "0": "motion:line_start",
    "<Home>": "motion:line_start",
    "^": "motion:line_first_non_blank",
    "$": "motion:line_end",
    "<End>": "motion:line_end",
    "G": "motion:goto_last_line",
    "gg": "motion:goto_first_line",
    "n": "motion:search_next",
    "N": "motion:search_prev",
    "<C-d>": "command:half_page_down",
    "<C-u>": "command:half_page_up",
    "<PageUp>": "command:page_up",
    "<PageDown>": "command:page_down",
}

NORMAL = {
    **_MOVEMENT,
    "d": "operator:delete",
    "y": "operator:yank",
    "c": "operator:change",
    ">": "operator:indent",
    "<lt>": "operator:dedent",
    "x": "command:delete_char",
    "<Del>": "command:delete_char",
    "p": "command:put_after",
    "P": "command:put_before",
    "i": "command:insert",
    "o": "command:open_below",
    "O": "command:open_above",
    "u": "command:undo",
    "<C-r>": "command:redo",
    ".": "command:repeat",
    "v": "command:visual_char",
    "V": "command:visual_line",
    "<C-v>": "command:visual_block",
    ":": "command:command_line",
    "/": "command:search_prompt",
    "<Esc>": "command:clear_search",
    "gt": "command:next_tab",
    "gT": "command:prev_tab",
}

VISUAL = {
    **_MOVEMENT,
    "<Esc>": "command:visual_exit",
    "v": "command:visual_char",
    "V": "command:visual_line",
    "<C-v>": "command:visual_block",
    "d": "operator:delete",
    "x": "operator:delete",
    "y": "operator:yank",
    "c": "operator:change",
    ">": "operator:indent",
    "<lt>": "operator:dedent",
}

# Insert mode: only special keys are bound; text is inserted directly.
INSERT = {
    "<Esc>": "command:insert_exit",
    "<Left>": "motion:left_wrap",
    "<Right>": "motion:right_wrap",
    "<Up>": "motion:up",
    "<Down>": "motion:down",
    "<Home>": "motion:line_start",
    "<End>": "motion:line_end_insert",
    "<PageUp>": "command:page_up",
    "<PageDown>": "command:page_down",
    "<CR>": "command:insert_newline",
    "<BS>": "command:insert_backspace",
    "<Del>": "command:insert_delete",
    "<C-d>": "command:insert_delete",
}


def default_keymaps():
    maps = {"normal": Keymap(NORMAL), "visual": Keymap(VISUAL), "insert": Keymap(INSERT)}
    # KEY_BACKSPACE (from curses) is another spelling of <BS>
    maps["insert"].root.children["KEY_BACKSPACE"] = maps["insert"].root.children["\x7f"]
    return maps

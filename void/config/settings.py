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

import os
import tomllib

CONFIG_DIR = os.path.expanduser("~/.config/void")
CONFIG_PATH = os.path.join(CONFIG_DIR, "config.toml")


DEFAULTS = {
    "indent_width": 4,
    "max_undo": 1000,
    "terminal_height": 10,
    "file_finder_width": 30,
    "subprocess_timeout": 30, # timer for when InlineTerminal is running 
    "show_indent_guides": True,
    "show_hud": True,
    "splash_animation": True,
    "scroll_margin": 5,
    "show_line_numbers": True,
    "tab_width": 4,
    "max_recent_files": 20,
    "max_recent_display": 8,
    "auto_indent": True,
    "auto_pair": True,
    "trailing_newline": True,
    # Files changed by another program: reload unmodified buffers on their own
    # (one undo step); a modified buffer always asks. Checked on terminal focus,
    # on tab switch, before :w and every file_check_interval seconds (0 = never
    # on a timer). Only stat() is used; nothing is read unless the file changed.
    "autoread": True,
    "file_check_interval": 2,
    # Search: patterns are Python regular expressions plus Vim's \< \> \c \C.
    "ignorecase": False,
    "smartcase": False,     # with ignorecase: an upper-case letter makes it exact
    "incsearch": True,      # highlight and jump while the pattern is typed
    # Privacy: files whose text Void never copies anywhere on its own (clipboard
    # auto-sync, crash-recovery journal, saved undo history, AI agent context).
    # Patterns match the file name, or the whole path if they contain "/".
    "sensitive_paths": [".env", ".env.*", "*.key", "*.pem", "id_rsa*",
                        "id_ed25519*", "*secret*"],
    # System clipboard: "off" (only the "+ / "* registers touch it), "yank"
    # (plain yanks are copied there too) or "all" (every yank and delete, and
    # p reads it). Never automatic from a sensitive file.
    "clipboard": "off",
    "osc52": False,         # copy through the terminal (OSC 52); never reads
    # Crash-recovery journal of unsaved edits (keeps a copy of unsaved text in
    # $XDG_STATE_HOME/void/swap/, owner-only, deleted on save and normal exit;
    # never for sensitive files). On by default, like Vim's swap files.
    "swap_journal": True,
    "swap_max_mb": 32,
    "swap_max_age_days": 7,
    # Undo history kept across sessions (holds deleted text, so opt-in)
    "persistent_undo": False,
    "persistent_undo_max_steps": 1000,
    "persistent_undo_max_age_days": 30,
    # User keybinds: {"normal" | "visual" | "insert": {keys: "kind:name"}},
    # from the [keys.normal] / [keys.visual] / [keys.insert] tables
    "keys": {},
    # Read by the Nim build only (same config file): its colour theme and the
    # [colors] and [agent] tables. Accepted here so they aren't reported.
    "theme": "void",
    "colors": {},
    "agent": {},
}

KEY_MODES = ("normal", "visual", "insert")

_CHOICES = {"clipboard": ("off", "yank", "all")}

# Default template for config generate

DEFAULT_CONFIG_TOML = """\

# Void Config

# Indentation
indent_width = 4
tab_width = 4

# Editing behavior
auto_indent = true
auto_pair = true
trailing_newline = true

# Files changed by another program: autoread reloads a buffer you haven't
# modified (u undoes it); a modified buffer always asks. Checked on terminal
# focus, tab switch, before :w, and every file_check_interval seconds (0 = off).
autoread = true
file_check_interval = 2

# Search (/ and ?, :s). Patterns are Python regular expressions, plus Vim's
# \< \> (word start/end) and \c / \C (ignore/match case for one pattern).
ignorecase = false
smartcase = false       # with ignorecase: a pattern with capitals matches case
incsearch = true        # highlight and jump to matches while typing

# UI Toggles
show_line_numbers = true
show_indent_guides = true
show_hud = true
splash_animation = true

# Panel Sizes
terminal_height = 10
file_finder_width = 30

# Limits
max_undo = 1000         # undo steps kept per file (each step stores only what changed)
subprocess_timeout = 30 # How long before InlineTerminal times out running process
scroll_margin = 5

# Recent Files
max_recent_files = 20
max_recent_display = 8

# Privacy: Void never copies text from these files anywhere on its own
# (clipboard sync, crash-recovery journal, saved undo history, AI agent).
# Matched against the file name (case-insensitive), or the full path if the
# pattern contains "/". Set to [] to turn it off.
sensitive_paths = [".env", ".env.*", "*.key", "*.pem", "id_rsa*", "id_ed25519*", "*secret*"]

# System clipboard. "off": only the "+ and "* registers use it ("+y, "+p).
# "yank": plain yanks are copied there too. "all": every yank and delete,
# and p pastes from it. Never automatic from a sensitive file.
clipboard = "off"
osc52 = false           # also copy through the terminal (works over SSH); never reads

# Crash recovery: journal unsaved edits so :recover can restore them after a
# crash (like Vim's swap files). The journal holds a copy of unsaved text in
# $XDG_STATE_HOME/void/swap/ (owner-only), is deleted on save and normal exit,
# and is never written for sensitive files. Set to false to turn it off.
swap_journal = true
swap_max_mb = 32        # past this the journal is compacted into one snapshot
swap_max_age_days = 7   # leftover journals older than this are deleted

# Keep undo history across sessions (saved on :w, restored when the file is
# opened unchanged). Off by default: the history holds deleted text. Stored
# owner-only in $XDG_STATE_HOME/void/undo/, never for sensitive files.
persistent_undo = false
persistent_undo_max_steps = 1000
persistent_undo_max_age_days = 30   # histories of files not saved for this long are deleted

# Keybinds: "keys" (Vim notation) = "kind:name". Kinds: motion, operator,
# command, textobject (normal/visual only), or ex (any : command). "nop"
# unbinds a key. All names are listed in void/config/keybinds.md.
# A key that starts longer bindings (g starts gg) hides them if you bind it.
[keys.normal]
# "<C-s>" = "command:write"
# "H" = "motion:line_first_non_blank"
# "L" = "motion:line_end"
# "<space>w" = "ex:w"

[keys.visual]
# "<C-s>" = "command:write"

[keys.insert]
# "jk" = "command:insert_exit"
# "<C-s>" = "command:write"
"""

# Problems found while loading the config, shown to the user at startup
# (and kept in :messages). Each is a plain sentence.
config_errors = []


def _type_ok(value, default):
    if isinstance(default, bool):
        return isinstance(value, bool)
    if isinstance(default, int):
        return isinstance(value, int) and not isinstance(value, bool)
    if isinstance(default, float):
        return isinstance(value, (int, float)) and not isinstance(value, bool)
    if isinstance(default, list):
        return isinstance(value, list) and all(isinstance(v, str) for v in value)
    return isinstance(value, type(default))


_MINIMUMS = {
    "indent_width": 1, "tab_width": 1, "max_undo": 1, "terminal_height": 3,
    "file_finder_width": 10, "subprocess_timeout": 0, "scroll_margin": 0,
    "max_recent_files": 0, "max_recent_display": 0, "file_check_interval": 0,
    "swap_max_mb": 1, "swap_max_age_days": 1,
    "persistent_undo_max_steps": 1, "persistent_undo_max_age_days": 1,
}


def _check_keys(value):
    """The [keys.*] tables, keeping only well-formed entries (names are checked
    by the editor, which knows the motions and commands)."""
    if not isinstance(value, dict):
        config_errors.append("config.toml: 'keys' should be a table like [keys.normal]")
        return {}
    out = {}
    for mode, table in value.items():
        if mode not in KEY_MODES:
            config_errors.append(f"config.toml: [keys.{mode}]: unknown mode "
                                 f"(use {', '.join(KEY_MODES)})")
            continue
        if not isinstance(table, dict):
            config_errors.append(f"config.toml: [keys.{mode}] should be a table")
            continue
        good = {}
        for lhs, rhs in table.items():
            if not isinstance(rhs, str):
                config_errors.append(f'config.toml: [keys.{mode}] "{lhs}" should be a '
                                     f'string like "command:write", got {rhs!r}')
                continue
            good[lhs] = rhs
        out[mode] = good
    return out


def load_config(path=None):
    """Defaults overlaid with the user's config.toml.

    Bad TOML, unknown keys and wrong value types are reported in
    config_errors instead of being ignored silently; the default is used for
    any value that can't be used.
    """
    path = path or CONFIG_PATH
    config_errors.clear()
    config = dict(DEFAULTS)
    if not os.path.exists(path):
        return config
    try:
        with open(path, "rb") as f:
            user = tomllib.load(f)
    except tomllib.TOMLDecodeError as e:
        config_errors.append(f"config.toml: {e} (using default settings)")
        return config
    except OSError as e:
        config_errors.append(f"config.toml: can't read it: {e.strerror or e}")
        return config

    for key, value in user.items():
        if key == "keys":
            config["keys"] = _check_keys(value)
            continue
        if key not in DEFAULTS:
            config_errors.append(f"config.toml: unknown setting '{key}' (ignored)")
            continue
        default = DEFAULTS[key]
        if not _type_ok(value, default):
            config_errors.append(
                f"config.toml: '{key}' should be {type(default).__name__}, "
                f"got {value!r} (using {default!r})")
            continue
        choices = _CHOICES.get(key)
        if choices is not None and value not in choices:
            config_errors.append(
                f"config.toml: '{key}' must be one of {', '.join(choices)} (using {default!r})")
            continue
        minimum = _MINIMUMS.get(key)
        if minimum is not None and value < minimum:
            config_errors.append(
                f"config.toml: '{key}' must be at least {minimum} (using {default!r})")
            continue
        config[key] = value
    return config


def create_default_config():
    os.makedirs(CONFIG_DIR, exist_ok=True)
    if not os.path.exists(CONFIG_PATH):
        with open(CONFIG_PATH, "w") as f:
            f.write(DEFAULT_CONFIG_TOML)


settings = load_config()

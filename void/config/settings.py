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
}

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
    return isinstance(value, type(default))


_MINIMUMS = {
    "indent_width": 1, "tab_width": 1, "max_undo": 1, "terminal_height": 3,
    "file_finder_width": 10, "subprocess_timeout": 0, "scroll_margin": 0,
    "max_recent_files": 0, "max_recent_display": 0,
}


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
        if key not in DEFAULTS:
            config_errors.append(f"config.toml: unknown setting '{key}' (ignored)")
            continue
        default = DEFAULTS[key]
        if not _type_ok(value, default):
            config_errors.append(
                f"config.toml: '{key}' should be {type(default).__name__}, "
                f"got {value!r} (using {default!r})")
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

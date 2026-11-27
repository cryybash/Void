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

"""The system clipboard, used only for the "+ and "* registers (and, if the
user turns it on, the `clipboard` setting's automatic copy).

Privacy rules (owner decision 2026-11-26):
* Nothing here runs unless the user asks for a clipboard register: the tool
  is looked up at first use, never at startup.
* Tools run without a shell, the text goes in on stdin (never on a command
  line other processes can read), each call has a timeout.
* OSC 52 (copy through the terminal, works over SSH) is used only when the
  `osc52` setting is on, and only to copy: the clipboard is never read
  through the terminal.

"+ is the clipboard, "* the primary selection where one exists (X11,
Wayland); on macOS both are the one pasteboard.
"""

import base64
import os
import shutil
import subprocess
import sys

TIMEOUT = 2.0               # seconds per tool call
OSC52_MAX = 100_000         # bytes of base64; many terminals drop more

# The UI installs a function that writes raw bytes to the terminal; without
# one (headless, tests) OSC 52 is unavailable.
osc52_writer = None


class ClipboardError(Exception):
    pass


# (name, needs, copy argv, paste argv) per selection: "+" clipboard, "*" primary
_PROVIDERS = [
    ("pbcopy", "darwin",
     {"+": ["pbcopy"], "*": ["pbcopy"]},
     {"+": ["pbpaste"], "*": ["pbpaste"]}),
    ("wl-copy", "WAYLAND_DISPLAY",
     {"+": ["wl-copy"], "*": ["wl-copy", "--primary"]},
     {"+": ["wl-paste", "--no-newline"], "*": ["wl-paste", "--no-newline", "--primary"]}),
    ("xclip", "DISPLAY",
     {"+": ["xclip", "-selection", "clipboard", "-in"],
      "*": ["xclip", "-selection", "primary", "-in"]},
     {"+": ["xclip", "-selection", "clipboard", "-out"],
      "*": ["xclip", "-selection", "primary", "-out"]}),
    ("xsel", "DISPLAY",
     {"+": ["xsel", "--clipboard", "--input"], "*": ["xsel", "--primary", "--input"]},
     {"+": ["xsel", "--clipboard", "--output"], "*": ["xsel", "--primary", "--output"]}),
]

_provider = None            # (name, copy argv, paste argv), detected once at first use
_detected = False


def detect():
    """The first usable provider for this session, or None."""
    for name, needs, copy, paste in _PROVIDERS:
        if needs == "darwin":
            if sys.platform != "darwin":
                continue
        elif not os.environ.get(needs):
            continue
        if shutil.which(copy["+"][0]) and shutil.which(paste["+"][0]):
            return name, copy, paste
    return None


def provider():
    global _provider, _detected
    if not _detected:
        _provider, _detected = detect(), True
    return _provider


def reset():
    """Forget the detected provider (tests; or after the environment changed)."""
    global _provider, _detected
    _provider, _detected = None, False


_NO_TOOL = ("no clipboard tool found (install wl-clipboard, xclip or xsel"
            ", or set osc52 = true to copy through the terminal)")


def _osc52(text):
    writer = osc52_writer
    if writer is None:
        raise ClipboardError("OSC 52 needs a terminal")
    data = base64.b64encode(text.encode("utf-8"))
    if len(data) > OSC52_MAX:
        raise ClipboardError(f"too much text for OSC 52 ({len(data)} bytes)")
    writer(b"\x1b]52;c;" + data + b"\x07")


def copy(text, selection="+", osc52=False):
    """Put `text` on the system clipboard. Raises ClipboardError."""
    p = provider()
    if p is None:
        if osc52 and osc52_writer is not None:
            _osc52(text)
            return
        raise ClipboardError(_NO_TOOL)
    try:
        # The tools fork a process that keeps serving the selection, so their
        # output goes to /dev/null rather than a pipe that would never close.
        subprocess.run(p[1][selection], input=text.encode("utf-8"), check=True,
                       stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                       timeout=TIMEOUT)
    except (OSError, subprocess.SubprocessError) as e:
        raise ClipboardError(f"{p[0]} failed: {e}") from None
    if osc52 and osc52_writer is not None:
        _osc52(text)


def paste(selection="+"):
    """The system clipboard's text. Raises ClipboardError."""
    p = provider()
    if p is None:
        raise ClipboardError(_NO_TOOL)
    try:
        out = subprocess.run(p[2][selection], capture_output=True, check=True,
                             timeout=TIMEOUT, stdin=subprocess.DEVNULL)
    except (OSError, subprocess.SubprocessError) as e:
        raise ClipboardError(f"{p[0]} failed: {e}") from None
    return out.stdout.decode("utf-8", errors="replace")

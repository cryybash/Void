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

import curses
import os
import selectors
import shlex
import signal
import subprocess
import time
from void.config.keys import TERMINAL_HEIGHT, SUBPROCESS_TIMEOUT, KEY_ESCAPE
from void.ui.display import safe_addstr
from void.ui.input import is_text

# Prefix a command with "!" to run it without the timeout (servers, watchers,
# long builds). Ctrl+C still kills it. subprocess_timeout = 0 disables the
# timeout for everything.
NO_TIMEOUT_PREFIX = "!"


class InlineTerminal:
    def __init__(self, window):
        self.spin_chars = "⠋⠙⠹⠸⠼⠴⠦⠧⠇⠏"
        self.spin_index = 0
        self.last_spin = time.time()
        self.visible = False
        self.output_lines = []
        self.input_buffer = ""
        self.history = []
        self.history_pos = -1
        self.height = TERMINAL_HEIGHT
        self.scroll_offset = 0
        # The panel's own working directory. The editor process never chdirs,
        # so relative paths elsewhere in the editor are unaffected.
        self.cwd = os.getcwd()
        self.prev_cwd = self.cwd
        self._running_proc = None
        self._proc_start = 0
        self._proc_timeout = None
        self._awaiting_input = False
        self._selector = None
        self._partial = {}

    def update_animation(self):
        now = time.time()
        if now - self.last_spin >= 0.1:
            self.spin_index = (self.spin_index + 1) % len(self.spin_chars)
            self.last_spin = now

    def toggle(self):
        self.visible = not self.visible

    @property
    def busy(self):
        return self._running_proc is not None

    def fds(self):
        """File descriptors of the running command's output pipes (for the event loop)."""
        if self._selector is None:
            return []
        return [key.fd for key in self._selector.get_map().values()]

    def get_editor_rows(self, total_rows):
        if self.visible:
            return total_rows - self.height
        return total_rows

    def _out(self, text):
        self.output_lines.append(text)

    def _change_dir(self, cmd):
        try:
            args = shlex.split(cmd)
        except ValueError as e:
            self._out(f"  cd: {e}")
            return
        if len(args) > 2:
            self._out("  cd: too many arguments")
            return
        target = args[1] if len(args) == 2 else "~"
        if target == "-":
            target = self.prev_cwd
        path = os.path.expandvars(os.path.expanduser(target))
        new_dir = os.path.abspath(os.path.join(self.cwd, path))
        if not os.path.exists(new_dir):
            self._out(f"  cd: no such directory: {target}")
        elif not os.path.isdir(new_dir):
            self._out(f"  cd: not a directory: {target}")
        elif not os.access(new_dir, os.X_OK):
            self._out(f"  cd: permission denied: {target}")
        else:
            self.prev_cwd, self.cwd = self.cwd, new_dir
            self._out(f"  -> {self.cwd}")

    def run_command(self, cmd):
        if not cmd.strip():
            return

        self.history.append(cmd)
        self.history_pos = -1
        self.input_buffer = ""
        stripped = cmd.strip()
        self._out(f"$ {cmd}")

        if stripped == "cd" or stripped.startswith("cd "):
            self._change_dir(stripped)
            self._scroll_to_bottom()
            return

        timeout = SUBPROCESS_TIMEOUT or None
        if stripped.startswith(NO_TIMEOUT_PREFIX):
            stripped = stripped[len(NO_TIMEOUT_PREFIX):].lstrip()
            timeout = None

        try:
            self._running_proc = subprocess.Popen(
                stripped,
                shell=True,
                stdin=subprocess.PIPE,
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
                cwd=self.cwd,
                start_new_session=True,  # own process group, so we can kill all of it
            )
        except OSError as e:
            self._out(f"  [error: {e}]")
            self._running_proc = None
            return

        self._proc_start = time.time()
        self._proc_timeout = timeout
        self._awaiting_input = False
        self._partial = {}
        self._selector = selectors.DefaultSelector()
        for stream in (self._running_proc.stdout, self._running_proc.stderr):
            os.set_blocking(stream.fileno(), False)
            self._selector.register(stream, selectors.EVENT_READ)
        self._scroll_to_bottom()

    def _drain(self):
        """Read whatever stdout/stderr have ready, without blocking."""
        got = False
        for key, _ in self._selector.select(timeout=0):
            stream = key.fileobj
            try:
                data = os.read(stream.fileno(), 65536)
            except BlockingIOError:
                continue
            except OSError:
                data = b""
            if not data:
                self._selector.unregister(stream)
                rest = self._partial.pop(stream, b"")
                if rest:
                    self._out("  " + rest.decode("utf-8", "replace"))
                continue
            got = True
            buf = self._partial.get(stream, b"") + data
            *lines, tail = buf.split(b"\n")
            self._partial[stream] = tail
            for line in lines:
                self._out("  " + line.decode("utf-8", "replace").rstrip("\r"))
        return got

    def _kill(self, note):
        proc = self._running_proc
        try:
            os.killpg(proc.pid, signal.SIGKILL)
        except (ProcessLookupError, PermissionError):
            pass
        try:
            proc.wait(timeout=2)
        except subprocess.TimeoutExpired:
            pass
        self._finish()
        self._out(f"  [{note}]")
        self._scroll_to_bottom()

    def _finish(self):
        if self._selector is not None:
            for key in list(self._selector.get_map().values()):
                rest = self._partial.pop(key.fileobj, b"")
                if rest:
                    self._out("  " + rest.decode("utf-8", "replace"))
            self._selector.close()
            self._selector = None
        proc = self._running_proc
        if proc is not None:
            for stream in (proc.stdin, proc.stdout, proc.stderr):
                try:
                    if stream:
                        stream.close()
                except OSError:
                    pass
        self._running_proc = None
        self._awaiting_input = False

    def poll_process(self):
        """Collect output and enforce the timeout. Called every main-loop pass,
        whether or not the panel is visible."""
        if self._running_proc is None:
            return

        if self._drain():
            self._scroll_to_bottom()

        retcode = self._running_proc.poll()
        if retcode is None:
            if self._proc_timeout and time.time() - self._proc_start > self._proc_timeout:
                self._kill(f"timed out after {self._proc_timeout}s "
                           f"(prefix the command with {NO_TIMEOUT_PREFIX} to run it without a limit)")
                return
            self._awaiting_input = True
            return

        # Finished: collect the last of the output
        while self._selector and self._selector.get_map() and self._drain():
            pass
        self._finish()
        if retcode != 0:
            self._out(f"  [exit code: {retcode}]")
        self._scroll_to_bottom()

    def shutdown(self):
        """Kill any running command (and its children). Called when Void exits."""
        if self._running_proc is not None:
            self._kill("killed")

    # user input to process's stdin
    def send_input(self, text):
        if self._running_proc and self._running_proc.stdin:
            try:
                self._running_proc.stdin.write((text + "\n").encode())
                self._running_proc.stdin.flush()
                self._awaiting_input = False
                self._scroll_to_bottom()
            except OSError:
                self._out("  [process closed its input]")

    def _scroll_to_bottom(self):
        visible_rows = self.height - 2
        if len(self.output_lines) > visible_rows:
            self.scroll_offset = len(self.output_lines) - visible_rows
        else:
            self.scroll_offset = 0

    def scroll_up(self):
        if self.scroll_offset > 0:
            self.scroll_offset -= 1

    def scroll_down(self):
        visible_rows = self.height - 2
        max_offset = max(len(self.output_lines) - visible_rows, 0)
        if self.scroll_offset < max_offset:
            self.scroll_offset += 1

    def history_up(self):
        if self.history:
            if self.history_pos == -1:
                self.history_pos = len(self.history) - 1
            elif self.history_pos > 0:
                self.history_pos -= 1
            self.input_buffer = self.history[self.history_pos]

    def history_down(self):
        if self.history_pos != -1:
            if self.history_pos < len(self.history) - 1:
                self.history_pos += 1
                self.input_buffer = self.history[self.history_pos]
            else:
                self.history_pos = -1
                self.input_buffer = ""

    def handle_key(self, k):
        if k == KEY_ESCAPE:
            return "blur"
        elif k == "\n":
            if self._awaiting_input and self._running_proc:
                self.send_input(self.input_buffer)
                self.input_buffer = ""
            else:
                self.run_command(self.input_buffer)
        elif k in ("KEY_BACKSPACE", "\x7f"):
            if self.input_buffer:
                self.input_buffer = self.input_buffer[:-1]
        elif k == "KEY_UP":
            if not self._awaiting_input:
                self.history_up()
        elif k == "KEY_DOWN":
            if not self._awaiting_input:
                self.history_down()
        elif k == "\x0e":  # Ctrl+N
            self.scroll_down()
        elif k == "\x10":  # Ctrl+P
            self.scroll_up()
        elif k == "\x03":  # Ctrl+C
            if self._running_proc:
                self._kill("killed")
                self.input_buffer = ""
        elif is_text(k):
            self.input_buffer += k.split("\n")[0]
        return None

    def draw(self, stdscr, start_row, n_cols):
        if not self.visible:
            return

        border = "_" * n_cols
        safe_addstr(stdscr, start_row, 0, border[:n_cols], curses.A_DIM)

        visible_rows = self.height - 2
        visible_output = self.output_lines[self.scroll_offset:self.scroll_offset + visible_rows]

        for i in range(visible_rows):
            row = start_row + 1 + i
            if row >= start_row + self.height - 1:
                break
            if i < len(visible_output):
                line = visible_output[i][:n_cols]
                safe_addstr(stdscr, row, 0, line, curses.A_DIM)
            else:
                safe_addstr(stdscr, row, 0, " " * n_cols)

        input_row = start_row + self.height - 1
        short_cwd = os.path.basename(self.cwd) or self.cwd

        if self._running_proc is not None:
            if self._awaiting_input:
                prompt = f" >> {self.input_buffer}"
            else:
                prompt = f" {short_cwd} $ [running...]"
        else:
            prompt = f" {short_cwd} $ {self.input_buffer}"
        safe_addstr(stdscr, input_row, 0, prompt[:n_cols])

        self.update_animation()
        label = f"$VOID {self.spin_chars[self.spin_index]} "
        safe_addstr(stdscr, input_row, n_cols - len(label), label, curses.A_DIM)

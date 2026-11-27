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

"""Waiting for something to happen: keys, subprocess output, timers, wake-ups.

The main loop blocks here instead of polling, so an idle editor uses no CPU.
Background work (LSP, the agent, file watchers) can call `wake()` from any
thread to get the loop to run and redraw.
"""

import os
import selectors
import time


class EventLoop:
    def __init__(self):
        self._sel = selectors.DefaultSelector()
        self._wake_r, self._wake_w = os.pipe()
        os.set_blocking(self._wake_r, False)
        os.set_blocking(self._wake_w, False)
        self._sel.register(self._wake_r, selectors.EVENT_READ, "wake")
        self._timers = {}            # name -> deadline (time.monotonic())

    def close(self):
        self._sel.close()
        os.close(self._wake_r)
        os.close(self._wake_w)

    # -- sources -------------------------------------------------------------

    def watch(self, fd, name):
        """Report `name` when the file descriptor becomes readable."""
        try:
            self._sel.register(fd, selectors.EVENT_READ, name)
        except KeyError:
            pass                     # already watched

    def unwatch(self, fd):
        try:
            self._sel.unregister(fd)
        except (KeyError, ValueError):
            pass

    def set_watched(self, fds, name):
        """Watch exactly these descriptors under `name` (e.g. a subprocess's pipes)."""
        current = {key.fd for key in self._sel.get_map().values() if key.data == name}
        wanted = set(fds)
        for fd in current - wanted:
            self.unwatch(fd)
        for fd in wanted - current:
            self.watch(fd, name)

    def wake(self):
        """Make wait() return. Safe from threads and signal handlers."""
        try:
            os.write(self._wake_w, b"\0")
        except OSError:
            pass                     # the pipe is full: a wake-up is already pending

    # -- timers ------------------------------------------------------------------

    def set_timer(self, name, delay, keep=False):
        """Fire `name` after `delay` seconds (None cancels it). With `keep`, a
        timer already running under that name is left as it is (for periodic
        checks that must not be pushed back by every loop iteration)."""
        if delay is None:
            self._timers.pop(name, None)
        elif keep and name in self._timers:
            return
        else:
            self._timers[name] = time.monotonic() + max(delay, 0)

    # -- waiting -----------------------------------------------------------------

    def wait(self, max_wait=None):
        """Block until something happens; returns the set of event names."""
        timeout = max_wait
        if self._timers:
            soonest = max(min(self._timers.values()) - time.monotonic(), 0)
            timeout = soonest if timeout is None else min(timeout, soonest)
        fired = set()
        for key, _ in self._sel.select(timeout):
            if key.data == "wake":
                try:
                    while os.read(self._wake_r, 4096):
                        pass
                except BlockingIOError:
                    pass
            fired.add(key.data)
        now = time.monotonic()
        for name, deadline in list(self._timers.items()):
            if deadline <= now:
                del self._timers[name]
                fired.add(name)
        return fired

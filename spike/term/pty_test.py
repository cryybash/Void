#!/usr/bin/env python3
"""End-to-end check of the terminal spike in a real pty.

    python3 spike/term/pty_test.py PATH/TO/demo

Sends keys, an escape-timeout Esc, Alt/Ctrl combos, bracketed paste, focus
events, SGR mouse and a resize; checks the events the demo reports, that the
terminal modes are switched on and back off, and that an idle demo uses ~0 CPU.
"""

import fcntl
import os
import pty
import select
import struct
import sys
import termios
import time


def set_size(fd, cols, rows):
    fcntl.ioctl(fd, termios.TIOCSWINSZ, struct.pack("HHHH", rows, cols, 0, 0))


def read_for(fd, secs):
    out = b""
    end = time.time() + secs
    while time.time() < end:
        r, _, _ = select.select([fd], [], [], 0.02)
        if r:
            try:
                out += os.read(fd, 65536)
            except OSError:
                break
    return out


def main():
    exe = sys.argv[1]
    pid, fd = pty.fork()
    if pid == 0:
        os.execv(exe, [exe])
    set_size(fd, 100, 30)
    os.kill(pid, 28)  # SIGWINCH so the demo picks up the size we set
    out = read_for(fd, 0.5)
    steps = [
        (b"a", "<a>"),
        (b"\x1b", "<Esc>"),                     # lone ESC: needs the timeout
        (b"\x1bx", "<A-x>"),
        (b"\x01", "<C-a>"),
        (b"\x1b[1;5C", "<C-Right>"),
        ("é".encode(), "<é>"),
        ("漢".encode(), "<漢>"),
        (b"\x1b[200~pasted\ntext\x1b[201~", "<Paste 11>"),
        (b"\x1b[I", "<FocusIn>"),
        (b"\x1b[O", "<FocusOut>"),
        (b"\x1b[<0;5;7M", "<Mouse Press 0 4,6>"),
        (b"\x1b[<64;1;1M", "<Mouse WheelUp 0 0,0>"),
    ]
    failures = []
    for data, want in steps:
        os.write(fd, data)
        got = read_for(fd, 0.15)
        out += got
        if want.encode() not in got:
            failures.append(f"{data!r}: expected {want} on screen")
    # resize
    set_size(fd, 120, 40)
    os.kill(pid, 28)
    got = read_for(fd, 0.3)
    out += got
    if b"<Resize 120x40>" not in got or b"SIZE 120x40" not in got:
        failures.append("resize not picked up")
    # idle CPU
    usage0 = open(f"/proc/{pid}/stat").read().split()
    time.sleep(1.0)
    usage1 = open(f"/proc/{pid}/stat").read().split()
    cpu_ticks = (int(usage1[13]) + int(usage1[14])) - (int(usage0[13]) + int(usage0[14]))
    if cpu_ticks > 2:
        failures.append(f"idle CPU {cpu_ticks} ticks in 1 s")
    os.write(fd, b"q")
    out += read_for(fd, 0.3)
    _, status = os.waitpid(pid, 0)
    for seq in [b"\x1b[?1049h", b"\x1b[?2004h", b"\x1b[?1004h", b"\x1b[?1006h", b"\x1b[?2026h",
                b"38;2;", b"4:3", b"58:2::255:0:0",
                b"\x1b[?2004l", b"\x1b[?1004l", b"\x1b[?1006l", b"\x1b[?1049l"]:
        if seq not in out:
            failures.append(f"missing {seq!r} in output")
    if not os.WIFEXITED(status) or os.WEXITSTATUS(status) != 0:
        failures.append(f"exit status {status}")
    print(f"pty test: {len(steps) + 2} checks, {len(failures)} failures; idle cpu ticks {cpu_ticks}; "
          f"{len(out)} bytes of output")
    for f in failures:
        print("  FAIL", f)
    sys.exit(1 if failures else 0)


if __name__ == "__main__":
    main()

"""End to end: the Nim front end (voidcore/src/voidapp.nim, binary `void`)
in a real pseudo-terminal, plus the agent panel with a fake agent.

Each test starts the binary with a private HOME / XDG dirs, types keys, and
reads the screen back through the Nim VT emulator (tests/screen_cli.nim).

Skipped when `nim` is not installed, unless VOIDCORE_REQUIRE_NIM=1 (CI).
"""

import fcntl
import os
import pwd
import select
import shutil
import struct
import subprocess
import sys
import termios
import time
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parent.parent
CORE = ROOT / "voidcore"
FAKE = ROOT / "tests" / "agent_fixtures" / "fake_agent.py"

if shutil.which("nim") is None:
    if os.environ.get("VOIDCORE_REQUIRE_NIM") == "1":
        raise RuntimeError("nim not found but VOIDCORE_REQUIRE_NIM=1")
    pytest.skip("nim not installed", allow_module_level=True)

_ENV = {**os.environ, "HOME": pwd.getpwuid(os.getuid()).pw_dir}   # choosenim's toolchain


def _build(out, source, name):
    subprocess.run(
        ["nim", "c", "-d:release", "--hints:off", "--warnings:off",
         f"--nimcache:{out / ('cache-' + name)}", f"--out:{out / name}", source],
        cwd=CORE, check=True, capture_output=True, env=_ENV)
    return out / name


@pytest.fixture(scope="module")
def bins(tmp_path_factory):
    out = tmp_path_factory.mktemp("voidnim")
    return {"void": _build(out, "src/voidapp.nim", "void"),
            "screen": _build(out, "tests/screen_cli.nim", "screen_cli")}


class Session:
    def __init__(self, bins, tmp_path, args, config="", cols=100, rows=24, env=None):
        self.bins, self.cols, self.rows = bins, cols, rows
        self.home = tmp_path / "home"
        cfg = self.home / ".config" / "void"
        cfg.mkdir(parents=True)
        (cfg / "config.toml").write_text(config)
        self.out = b""
        pid, fd = os.forkpty()
        if pid == 0:
            os.chdir(tmp_path)
            e = {"PATH": os.environ.get("PATH", ""), "HOME": str(self.home),
                 "XDG_CONFIG_HOME": str(self.home / ".config"),
                 "XDG_STATE_HOME": str(self.home / ".local" / "state"),
                 "TERM": "xterm-256color", **(env or {})}
            os.execve(str(bins["void"]), [str(bins["void"]), *args], e)
        self.pid, self.fd = pid, fd
        fcntl.ioctl(fd, termios.TIOCSWINSZ, struct.pack("HHHH", rows, cols, 0, 0))
        self.status = None
        self.drain(0.4)

    def drain(self, seconds):
        end = time.time() + seconds
        while time.time() < end:
            r, _, _ = select.select([self.fd], [], [], 0.03)
            if r:
                try:
                    self.out += os.read(self.fd, 65536)
                except OSError:
                    return

    def keys(self, *keys, wait=0.12):
        for k in keys:
            os.write(self.fd, k.encode() if isinstance(k, str) else k)
            self.drain(wait)

    def until(self, text, timeout=5.0):
        end = time.time() + timeout
        while time.time() < end:
            if text in "\n".join(self.screen()):
                return True
            self.drain(0.05)
        return False

    def screen(self):
        r = subprocess.run([str(self.bins["screen"]), str(self.cols), str(self.rows)],
                           input=self.out, capture_output=True, check=True)
        return r.stdout.decode().splitlines()

    def wait_exit(self, timeout=5.0):
        end = time.time() + timeout
        while time.time() < end:
            pid, st = os.waitpid(self.pid, os.WNOHANG)
            if pid:
                self.status = st
                self.drain(0.05)
                return os.waitstatus_to_exitcode(st)
            self.drain(0.05)
        return None

    def close(self):
        if self.status is None:
            try:
                os.kill(self.pid, 9)
                os.waitpid(self.pid, 0)
            except OSError:
                pass
        os.close(self.fd)


@pytest.fixture
def session(bins, tmp_path):
    made = []

    def make(*args, **kw):
        s = Session(bins, tmp_path, list(args), **kw)
        made.append(s)
        return s
    yield make
    for s in made:
        s.close()


def test_edit_save_quit(session, tmp_path):
    f = tmp_path / "a.txt"
    f.write_text("one\ntwo\n")
    s = session(str(f))
    assert s.until("-- NORMAL --")
    s.keys("j", "A", " 2", "\x1b", "gg", "O", "zero", "\x1b", ":wq\r")
    assert s.wait_exit() == 0
    assert f.read_text() == "zero\none\ntwo 2\n"


def test_screen_and_resize(session, tmp_path):
    f = tmp_path / "b.py"
    f.write_text("def f(x):\n    return x\n")
    s = session(str(f), cols=60, rows=8)
    assert s.until("Ln 1, Col 1")
    screen = s.screen()
    assert screen[0].strip() == "b.py"
    assert screen[1].startswith("1 def f(x):")
    fcntl.ioctl(s.fd, termios.TIOCSWINSZ, struct.pack("HHHH", 10, 70, 0, 0))
    os.kill(s.pid, 28)                      # SIGWINCH
    s.cols, s.rows = 70, 10
    s.drain(0.3)
    assert "-- NORMAL --" in s.screen()[9]


def test_idle_uses_no_cpu(session, tmp_path):
    s = session()
    assert s.until("-- NORMAL --")
    t0 = Path(f"/proc/{s.pid}/stat").read_text().split()
    time.sleep(1.0)
    t1 = Path(f"/proc/{s.pid}/stat").read_text().split()
    ticks = (int(t1[13]) + int(t1[14])) - (int(t0[13]) + int(t0[14]))
    assert ticks <= 2, f"{ticks} CPU ticks while idle"


def _agent_config(extra=""):
    return f'[agent]\ncommand = "{sys.executable}"\nargs = ["{FAKE}"]\npanel_size = 50\n{extra}'


def test_agent_panel_review_accept_and_reject(session, tmp_path):
    f = tmp_path / "c.txt"
    f.write_text("alpha\nbeta\ngamma\ndelta\n")
    s = session(str(f), config=_agent_config(), cols=120,
                env={"FAKE_AGENT_EDIT": "alpha=>ALPHA,delta=>DELTA"})
    assert s.until("-- NORMAL --")
    s.keys("\x01")                                  # Ctrl-A: start her, focus the panel
    assert s.until("fake agent ready")
    assert s.until("2 changes to review")
    assert s.until("+ ALPHA")
    s.keys("\x01", "gg", "ga", "]h", "gr")          # back to the editor; accept 1, reject 2
    assert s.until("RESULT accepted=1 rejected=1 saved=True")
    assert f.read_text() == "ALPHA\nbeta\ngamma\ndelta\n"
    s.keys(":q\r")
    assert s.wait_exit() == 0


def test_agent_review_keeps_the_users_unsaved_work_unsaved(session, tmp_path):
    f = tmp_path / "d.txt"
    f.write_text("one\ntwo\n")
    s = session(str(f), config=_agent_config(), cols=120, env={"FAKE_AGENT_EDIT": "two=>TWO"})
    assert s.until("-- NORMAL --")
    s.keys("Ax", "\x1b")                            # an unsaved change of the user's
    s.keys("\x01")
    assert s.until("1 change to review")
    s.keys("\x01", "gA")
    assert s.until("RESULT accepted=1 rejected=0 saved=False")
    assert f.read_text() == "one\ntwo\n"             # not written behind the user's back
    s.keys(":w\r")
    s.drain(0.2)
    assert f.read_text() == "onex\nTWO\n"


def test_agent_gets_no_text_from_a_model_that_is_not_local(session, tmp_path):
    f = tmp_path / "e.txt"
    f.write_text("private\n")
    s = session(str(f), config=_agent_config(), cols=120,
                env={"FAKE_AGENT_MODEL_LOCAL": "0", "FAKE_AGENT_EDIT": "private=>x"})
    s.keys("\x01")
    assert s.until("OPEN e.txt access=none text=no")
    assert "review" not in "\n".join(s.screen())


def test_agent_never_sees_a_sensitive_file(session, tmp_path):
    f = tmp_path / ".env"
    f.write_text("TOKEN=hunter2\n")
    s = session(str(f), config=_agent_config(), cols=120, env={"FAKE_AGENT_EDIT": "hunter2=>x"})
    s.keys("\x01")
    assert s.until("OPEN .env access=none text=no")
    assert f.read_text() == "TOKEN=hunter2\n"


def test_agent_voice_keys_and_exit(session, tmp_path):
    s = session(config=_agent_config(), cols=120)
    s.keys("\x01")
    assert s.until("fake agent ready")
    s.keys("\x01", "\x1b[20~")                       # F9 in the editor: push-to-talk
    assert s.until("VOICE ptt")
    s.keys(":arwen wake\r")
    assert s.until("VOICE wake-toggle")
    s.keys(":arwen stop\r")
    assert s.until("Arwen was stopped")
    s.keys(":q\r")
    assert s.wait_exit() == 0


def test_agent_missing_command_is_reported(session, tmp_path):
    s = session(config='[agent]\ncommand = "/nonexistent/arwen"\n', cols=120)
    s.keys("\x01")
    assert s.until("Can't start")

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
import signal
import stat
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
        cfg.mkdir(parents=True, exist_ok=True)     # a second session shares the home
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


def test_killed_void_leaves_a_journal_that_recovers(session, tmp_path):
    f = tmp_path / "a.txt"
    f.write_text("one\ntwo\n")
    s = session(str(f))
    assert s.until("-- NORMAL --")
    s.keys("dd", "A", " more", "\x1b")
    swap = s.home / ".local" / "state" / "void" / "swap"
    journals = list(swap.glob("*.jsonl"))
    assert len(journals) == 1
    assert stat.S_IMODE(journals[0].stat().st_mode) == 0o600
    assert stat.S_IMODE(swap.stat().st_mode) == 0o700
    os.kill(s.pid, signal.SIGKILL)                   # a crash: no cleanup runs
    os.waitpid(s.pid, 0)
    s.status = 0
    assert f.read_text() == "one\ntwo\n"
    s2 = session(str(f))
    assert s2.until("unsaved changes from a crash")
    s2.keys(":recover\r")
    assert s2.until("recovered")
    s2.keys(":wq\r")
    assert s2.wait_exit() == 0
    assert f.read_text() == "two more\n"
    assert list(swap.glob("*.jsonl")) == []          # saved and quit: nothing left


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


def _cpu_ticks(pid, seconds):
    t0 = Path(f"/proc/{pid}/stat").read_text().split()
    time.sleep(seconds)
    t1 = Path(f"/proc/{pid}/stat").read_text().split()
    return (int(t1[13]) + int(t1[14])) - (int(t0[13]) + int(t0[14]))


def test_idle_uses_no_cpu(session, tmp_path):
    s = session()                                    # no file: the splash
    assert s.until("A terminal text editor")
    ticks = _cpu_ticks(s.pid, 1.0)
    assert ticks <= 2, f"{ticks} CPU ticks while idle on the splash"
    s.keys("\r")
    assert s.until("-- NORMAL --")
    assert s.until("NORMAL  │")                        # the HUD, which ticks each second
    ticks = _cpu_ticks(s.pid, 1.0)
    assert ticks <= 2, f"{ticks} CPU ticks while idle"


def test_ctrl_t_cycles_the_colour_theme(session, tmp_path):
    f = tmp_path / "a.py"
    f.write_text("x = 1\n")
    s = session(str(f), env={"XDG_STATE_HOME": str(tmp_path / "state")})
    assert s.until("-- NORMAL --")
    s.keys("\x14")
    assert s.until("Theme: Void Light")
    s.keys("\x14")
    assert s.until("Theme: Moonsilk")
    s.keys(":q\r")
    assert s.wait_exit() == 0


def test_ctrl_slash_runs_a_shell_in_a_pane(session, tmp_path):
    f = tmp_path / "a.txt"
    f.write_text("text\n")
    s = session(str(f), env={"SHELL": "/bin/sh", "PS1": "$ ", "ENV": ""})
    assert s.until("-- NORMAL --")
    s.keys("\x1f")                                  # Ctrl-/ (sent as Ctrl-_)
    assert s.until("Terminal · sh")
    s.keys("echo pty-$((2+3))\r")
    assert s.until("pty-5")
    s.keys("\x1f", "x", ":wq\r")                    # hide it; x edits the buffer again
    assert s.wait_exit() == 0
    assert f.read_text() == "ext\n"


def test_ctrl_f_finds_and_opens_a_file(session, tmp_path):
    (tmp_path / "sub").mkdir()
    (tmp_path / "sub" / "target_file.txt").write_text("found me\n")
    s = session(str(tmp_path / "start.txt"))
    assert s.until("-- NORMAL --")
    s.keys("\x06")
    assert s.until("Files")
    s.keys("/", "tgtf", "\r")
    assert s.until("found me")
    s.keys(":q\r")
    assert s.wait_exit() == 0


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
    assert s.until("A Accept all")                  # review mode has the screen
    s.keys("x", "dd", "\x01")                       # locked: ignored, even Ctrl-A
    s.keys("Y", "r")                                # accept the first, reject the second
    assert s.until("RESULT accepted=1 rejected=1 saved=True note=yes")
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
    assert s.until("A Accept all")
    s.keys("A")
    assert s.until("RESULT accepted=1 rejected=0 saved=False note=no")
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


def test_agent_opens_a_tab_and_sees_manual_tabs(session, tmp_path):
    f = tmp_path / "start.txt"
    f.write_text("start\n")
    s = session(str(f), config=_agent_config(), cols=120,
                env={"FAKE_AGENT_OPEN": "made_by_arwen.py", "FAKE_AGENT_TABS": "1"})
    assert s.until("-- NORMAL --")
    s.keys("\x01")
    assert s.until("OPENING made_by_arwen.py")
    assert s.until("EDITORRESULT 700")               # editor/open answered
    assert s.until("made_by_arwen.py")               # its tab is in the tab bar
    assert s.until("TABS 2")                         # she sees the new tab
    s.keys("\x01")                                   # back to the editor
    s.keys(":e second.txt\r")                        # the user opens another tab
    assert s.until("TABS 3")                         # and she sees that too
    s.keys(":q\r")
    assert s.wait_exit() == 0


def test_agent_opens_a_tab_from_the_start_screen(session, tmp_path):
    s = session(config=_agent_config(), cols=120,
                env={"FAKE_AGENT_OPEN": "from_splash.py"})
    assert s.until("A terminal text editor")        # the splash
    s.keys("\x01")
    assert s.until("OPENING from_splash.py")
    assert s.until("EDITORRESULT 700")
    assert s.until("from_splash.py")                 # the tab replaced the splash
    assert s.until("-- NORMAL --")
    s.keys("\x01")                                   # back to the editor
    s.keys(":q\r")
    assert s.wait_exit() == 0


def test_agent_saves_a_tab_as_a_path(session, tmp_path):
    start = tmp_path / "s.txt"
    start.write_text("start\n")
    target = tmp_path / "out" / "copy.md"
    target.parent.mkdir()
    s = session(str(start), config=_agent_config(), cols=120,
                env={"FAKE_AGENT_OPEN": "work.py", "FAKE_AGENT_SAVE": str(target)})
    assert s.until("-- NORMAL --")
    s.keys("\x01")
    assert s.until("EDITORRESULT 700")
    assert s.until("SAVED True", timeout=8.0)        # editor/save answered
    assert target.read_text().strip() == "saved by arwen"
    s.keys("\x01")                                   # back to the editor
    s.keys(":q\r")
    assert s.wait_exit() == 0


def test_agent_opens_the_terminal(session, tmp_path):
    f = tmp_path / "t.txt"
    f.write_text("x\n")
    s = session(str(f), config=_agent_config(), cols=120,
                env={"SHELL": "/bin/sh", "PS1": "$ ", "ENV": "",
                     "FAKE_AGENT_TERM": "show"})
    assert s.until("-- NORMAL --")
    s.keys("\x01")
    assert s.until("TERM show")
    assert s.until("EDITORRESULT 701")
    assert s.until("Terminal · sh")
    s.keys("\x1f")                                   # Ctrl-/ hides it again
    s.keys(":q\r")
    assert s.wait_exit() == 0


def test_agent_missing_command_is_reported(session, tmp_path):
    s = session(config='[agent]\ncommand = "/nonexistent/arwen"\n', cols=120)
    s.keys("\x01")
    assert s.until("Can't start")

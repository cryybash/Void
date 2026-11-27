"""Launch the real editor in a pseudo-terminal, edit, save, quit.

This is the end-to-end check that the package starts, draws, takes keys and
writes files. It runs `python -m void` so it exercises the installed layout.
"""

import fcntl
import os
import pty
import select
import signal
import struct
import subprocess
import sys
import termios
import time

import pytest

pytestmark = pytest.mark.skipif(sys.platform == "win32", reason="needs a pty")


def _cpu_seconds(pid):
    """utime + stime of a process, from /proc (Linux)."""
    with open(f"/proc/{pid}/stat") as f:
        fields = f.read().rsplit(")", 1)[1].split()
    ticks = os.sysconf("SC_CLK_TCK")
    return (int(fields[11]) + int(fields[12])) / ticks


_last_cpu_seconds = 0.0
_marked_output = b""


def _screen_text(out):
    """Rough visible text of a curses byte stream: escapes and spaces removed
    (curses often replaces runs of spaces with cursor movement)."""
    import re

    text = re.sub(rb"\x1b\[[0-9;?]*[ -/]*[@-~]|\x1b[()][0-9A-Za-z]|\x1b[=>]", b"", out)
    return text.replace(b" ", b"").replace(b"\r", b"").replace(b"\n", b"")


def _run_editor(args, keys, home, timeout=15.0, term="xterm-256color", cwd=None):
    """Run the editor in a pty and send `keys` (strings) one chunk at a time.

    Special chunks: a callable is called (e.g. to change a file behind the
    editor's back), "RESIZE" changes the window size (SIGWINCH), "IDLE" waits
    3 seconds without input (used to measure idle CPU), "MARK" saves the
    output so far in _marked_output, "KILL" kills it with SIGKILL (a crash).
    """
    global _last_cpu_seconds, _marked_output
    cfg = os.path.join(str(home), ".config", "void")
    os.makedirs(cfg, exist_ok=True)
    cfg_file = os.path.join(cfg, "config.toml")
    if not os.path.exists(cfg_file):
        with open(cfg_file, "w") as f:
            f.write("splash_animation = false\n")  # deterministic tests
    master, slave = pty.openpty()
    fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", 24, 80, 0, 0))
    env = dict(os.environ, HOME=str(home), TERM=term, ESCDELAY="25")
    env.pop("XDG_CONFIG_HOME", None)
    proc = subprocess.Popen([sys.executable, "-m", "void", *args],
                            stdin=slave, stdout=slave, stderr=slave,
                            env=env, close_fds=True, start_new_session=True,
                            cwd=str(cwd) if cwd else None)
    os.close(slave)
    output = bytearray()

    def pump(seconds):
        end = time.monotonic() + seconds
        while time.monotonic() < end:
            ready, _, _ = select.select([master], [], [], 0.05)
            if ready:
                try:
                    output.extend(os.read(master, 65536))
                except OSError:
                    return

    try:
        pump(1.0)  # let it draw the first frame
        cpu_before = None
        for chunk in keys:
            if chunk == "RESIZE":
                fcntl.ioctl(master, termios.TIOCSWINSZ, struct.pack("HHHH", 30, 100, 0, 0))
                os.kill(proc.pid, signal.SIGWINCH)
                pump(0.5)
                continue
            if chunk == "KILL":                 # simulate a crash
                pump(0.3)
                proc.kill()
                proc.wait()
                return proc.returncode, bytes(output)
            if chunk == "MARK":
                pump(0.5)
                _marked_output = bytes(output)
                continue
            if chunk == "IDLE":
                pump(0.5)
                cpu_before = _cpu_seconds(proc.pid)
                pump(3.0)
                _last_cpu_seconds = _cpu_seconds(proc.pid) - cpu_before
                continue
            if callable(chunk):                 # act on the outside world (files)
                chunk()
                continue
            if proc.poll() is not None:
                break
            os.write(master, chunk.encode())
            pump(0.3)
        deadline = time.monotonic() + timeout
        while proc.poll() is None and time.monotonic() < deadline:
            pump(0.1)
        if proc.poll() is None:
            proc.kill()
            proc.wait()
            raise AssertionError(f"editor did not exit; output tail: {bytes(output[-500:])!r}")
        return proc.returncode, bytes(output)
    finally:
        os.close(master)


def test_open_edit_save_quit(tmp_path):
    target = tmp_path / "hello.txt"
    target.write_bytes(b"world\n")
    code, _ = _run_editor([str(target)], ["i", "hello ", "\x1b", ":wq\n"], home=tmp_path)
    assert code == 0
    assert target.read_bytes() == b"hello world\n"


def test_quit_without_changes(tmp_path):
    target = tmp_path / "same.txt"
    target.write_bytes(b"unchanged\n")
    code, _ = _run_editor([str(target)], [":q\n"], home=tmp_path)
    assert code == 0
    assert target.read_bytes() == b"unchanged\n"


def test_unedited_crlf_file_round_trips_byte_for_byte(tmp_path):
    target = tmp_path / "dos.txt"
    target.write_bytes(b"one\r\ntwo\r\n")
    code, _ = _run_editor([str(target)], [":w\n", ":q\n"], home=tmp_path)
    assert code == 0
    assert target.read_bytes() == b"one\r\ntwo\r\n"


def test_edit_crlf_file_keeps_crlf(tmp_path):
    target = tmp_path / "dos2.txt"
    target.write_bytes(b"one\r\ntwo\r\n")
    code, _ = _run_editor([str(target)], ["i", "X", "\x1b", ":wq\n"], home=tmp_path)
    assert code == 0
    assert target.read_bytes() == b"Xone\r\ntwo\r\n"


def test_opening_a_directory_does_not_crash(tmp_path):
    code, out = _run_editor([str(tmp_path)], [":q\n"], home=tmp_path)
    assert code == 0
    assert b"isadirectory" in _screen_text(out)


def test_binary_file_is_refused(tmp_path):
    target = tmp_path / "blob.bin"
    target.write_bytes(b"\x00\x01\x02garbage")
    code, out = _run_editor([str(target)], [":q\n"], home=tmp_path)
    assert code == 0
    assert target.read_bytes() == b"\x00\x01\x02garbage"


def test_eight_colour_terminal(tmp_path):
    target = tmp_path / "c.py"
    target.write_text("def f():\n    return 1\n")
    code, _ = _run_editor([str(target)], [":q\n"], home=tmp_path, term="xterm")  # 8 colours
    assert code == 0


def test_resize_during_splash(tmp_path):
    code, _ = _run_editor([], ["RESIZE", "q"], home=tmp_path)
    assert code == 0


def test_save_failure_keeps_editor_running(tmp_path):
    ro = tmp_path / "ro"
    ro.mkdir()
    target = ro / "f.txt"
    target.write_bytes(b"orig\n")
    ro.chmod(0o500)
    target.chmod(0o400)
    try:
        code, out = _run_editor([str(target)], ["i", "X", "\x1b", ":w\n", ":q!\n"], home=tmp_path)
    finally:
        ro.chmod(0o700)
        target.chmod(0o600)
    assert code == 0
    assert b"Savefailed" in _screen_text(out)
    assert target.read_bytes() == b"orig\n"


def test_idle_cpu_is_low(tmp_path):
    target = tmp_path / "idle.py"
    target.write_text("x = 1\n" * 200)
    code, _ = _run_editor([str(target)], ["IDLE", ":q\n"], home=tmp_path)
    assert code == 0
    assert _last_cpu_seconds < 0.5, f"used {_last_cpu_seconds:.2f}s CPU in ~3s idle"


def test_splash_without_colours(tmp_path):
    code, _ = _run_editor([], ["q"], home=tmp_path, term="vt100")
    assert code == 0


def test_splash_colon_opens_command_line(tmp_path):
    code, _ = _run_editor([], [":", "q\n"], home=tmp_path)
    assert code == 0


def test_terminal_panel_runs_command_and_quit_kills_it(tmp_path):
    target = tmp_path / "t.txt"
    target.write_text("x\n")
    keys = ["\x14", "echo hello-from-panel\n", "!sleep 60\n", "\x1b", ":q\n"]
    code, out = _run_editor([str(target)], keys, home=tmp_path)
    assert code == 0
    assert b"hello-from-panel" in _screen_text(out)


def test_file_finder_opens_file(tmp_path):
    (tmp_path / "pick.txt").write_text("picked\n")
    # Ctrl+F from the splash opens the finder; the list is "../", then pick.txt
    code, out = _run_editor([], ["\x06", "j", "\n", ":q\n"], home=tmp_path, cwd=tmp_path)
    assert code == 0
    assert b"picked" in _screen_text(out)


def test_splash_animation_can_be_skipped(tmp_path):
    cfg = tmp_path / ".config" / "void"
    cfg.mkdir(parents=True)
    (cfg / "config.toml").write_text("splash_animation = true\n")
    # first key skips the animation, second quits
    code, _ = _run_editor([], ["x", "q"], home=tmp_path)
    assert code == 0


def test_resize_while_editing_redraws_without_a_keypress(tmp_path):
    import re

    target = tmp_path / "a.txt"
    target.write_text("hello\n")
    cfg = tmp_path / ".config" / "void"
    cfg.mkdir(parents=True)
    # No HUD: its clock would wake the loop anyway and hide a missed resize
    (cfg / "config.toml").write_text("splash_animation = false\nshow_hud = false\n")
    code, _ = _run_editor([str(target)], ["RESIZE", "MARK", ":q\n"], home=tmp_path)
    assert code == 0
    rows = {int(r) for r in re.findall(rb"\x1b\[(\d+);\d+H", _marked_output)}
    assert max(rows) == 30, f"no redraw at the new size before any key: rows {sorted(rows)}"


def test_crash_journal_recovers_after_kill(tmp_path):
    cfg = tmp_path / ".config" / "void"
    cfg.mkdir(parents=True)
    (cfg / "config.toml").write_text("splash_animation = false\nswap_journal = true\n")
    target = tmp_path / "notes.txt"
    target.write_bytes(b"world\n")
    code, _ = _run_editor([str(target)], ["i", "hello ", "\x1b", "KILL"], home=tmp_path)
    assert code == -signal.SIGKILL
    assert target.read_bytes() == b"world\n"                 # never saved
    swap_dir = tmp_path / ".local" / "state" / "void" / "swap"
    assert len(list(swap_dir.glob("*.jsonl"))) == 1
    code, _ = _run_editor([str(target)], [":recover\n", ":wq\n"], home=tmp_path)
    assert code == 0
    assert target.read_bytes() == b"hello world\n"
    assert list(swap_dir.glob("*.jsonl")) == []              # saved and exited: nothing left


def test_file_changed_outside_is_reloaded_by_the_timer(tmp_path):
    target = tmp_path / "watched.txt"
    target.write_text("old\n")
    (tmp_path / ".config" / "void").mkdir(parents=True)
    (tmp_path / ".config" / "void" / "config.toml").write_text(
        "splash_animation = false\nfile_check_interval = 1\n")

    def change():
        time.sleep(0.05)
        target.write_text("new from elsewhere\n")

    code, _ = _run_editor([str(target)], [change, "IDLE", "A!\x1b", ":wq\n"], home=tmp_path)
    assert code == 0
    assert target.read_text() == "new from elsewhere!\n"
    assert _last_cpu_seconds < 0.5


def test_file_changed_outside_is_reloaded_on_focus(tmp_path):
    target = tmp_path / "focus.txt"
    target.write_text("old\n")
    (tmp_path / ".config" / "void").mkdir(parents=True)
    (tmp_path / ".config" / "void" / "config.toml").write_text(
        "splash_animation = false\nfile_check_interval = 0\n")

    def change():
        time.sleep(0.05)
        target.write_text("focused\n")

    code, out = _run_editor([str(target)], [change, "\x1b[I", "A!\x1b", ":wq\n"],
                            home=tmp_path)
    assert code == 0
    assert target.read_text() == "focused!\n"
    assert b"\x1b[?1004h" in out                       # focus reporting was turned on

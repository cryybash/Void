import os
import time

import pytest

from void.features.terminal import InlineTerminal


@pytest.fixture
def term(tmp_path):
    t = InlineTerminal(window=None)
    t.cwd = str(tmp_path)
    t.prev_cwd = str(tmp_path)
    yield t
    t.shutdown()


def _wait(term, seconds=5.0):
    end = time.time() + seconds
    while term.busy and time.time() < end:
        term.poll_process()
        time.sleep(0.01)
    term.poll_process()


def test_cd_does_not_change_process_cwd(term, tmp_path):
    (tmp_path / "sub").mkdir()
    before = os.getcwd()
    term.run_command("cd sub")
    assert term.cwd == str(tmp_path / "sub")
    assert os.getcwd() == before


def test_cd_alone_and_tilde_go_home(term):
    term.run_command("cd")
    assert term.cwd == os.path.expanduser("~")
    term.run_command("cd /")
    term.run_command("cd ~")
    assert term.cwd == os.path.expanduser("~")


def test_cd_dash_returns_to_previous(term, tmp_path):
    (tmp_path / "a").mkdir()
    term.run_command("cd a")
    term.run_command("cd -")
    assert term.cwd == str(tmp_path)


def test_cd_errors_are_reported_not_raised(term, tmp_path):
    (tmp_path / "file.txt").write_text("x")
    term.run_command("cd file.txt")
    term.run_command("cd nowhere")
    assert any("not a directory" in line for line in term.output_lines)
    assert any("no such directory" in line for line in term.output_lines)
    assert term.cwd == str(tmp_path)


def test_command_runs_in_panel_cwd(term, tmp_path):
    term.run_command("pwd")
    _wait(term)
    assert f"  {tmp_path}" in term.output_lines


def test_stdout_and_stderr_are_both_collected(term):
    term.run_command("echo out; echo err 1>&2")
    _wait(term)
    assert "  out" in term.output_lines
    assert "  err" in term.output_lines


def test_heavy_stderr_does_not_hang(term):
    # More than a pipe buffer (64 KiB) on stderr: must be drained while running
    term.run_command("head -c 300000 /dev/zero | tr '\\0' 'e' | fold -w 100 1>&2; echo done")
    _wait(term, seconds=10)
    assert not term.busy
    assert "  done" in term.output_lines


def test_timeout_kills_the_whole_process_group(term):
    term.run_command("sleep 30 & sleep 30")
    term._proc_timeout = 0.2
    _wait(term)
    assert not term.busy
    assert any("timed out" in line for line in term.output_lines)


def test_bang_prefix_disables_timeout(term):
    term.run_command("!sleep 0.1; echo ok")
    assert term._proc_timeout is None
    _wait(term)
    assert "  ok" in term.output_lines


def test_shutdown_kills_running_command(term):
    term.run_command("!sleep 30")
    assert term.busy
    term.shutdown()
    assert not term.busy


def test_nonzero_exit_code_reported(term):
    term.run_command("exit 3")
    _wait(term)
    assert "  [exit code: 3]" in term.output_lines


def test_file_finder_keeps_selection_visible(tmp_path):
    from void.features.file_finder import FileFinder
    from void.headless import FakeScreen

    for i in range(40):
        (tmp_path / f"f{i:02}.txt").write_text("")
    finder = FileFinder()
    finder.cwd = str(tmp_path)
    finder.refresh_files()
    n_rows = 15
    drawn = []

    class Recorder(FakeScreen):
        def addstr(self, row, col, text, attr=0):
            drawn.append((row, text))

    import curses
    for _ in range(30):
        finder.move_down()
    selected_name = finder.files[finder.selected]
    finder.visible = True
    old = curses.color_pair
    try:
        finder.draw(Recorder([]), 0, n_rows, row_offset=1)
    finally:
        curses.color_pair = old
    rows_with_selection = [r for r, t in drawn if selected_name in t]
    assert rows_with_selection, "selected entry was not drawn"
    assert rows_with_selection[0] < n_rows + 1

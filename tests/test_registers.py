"""System clipboard registers ("+ "*), the `clipboard` / `osc52` settings and
their privacy rules. Fake clipboard tools on PATH stand in for wl-copy /
wl-paste, so no test ever touches the real clipboard."""

import base64
import os
import stat

import pytest

from void.config.settings import settings
from void.core import clipboard
from void.headless import feed, make_editor
from void.ui import messages

FAKE_COPY = """#!/bin/sh
echo "$@" >> "$CLIP_DIR/copy.args"
case "$*" in *--primary*) f="$CLIP_DIR/primary" ;; *) f="$CLIP_DIR/clip" ;; esac
cat > "$f"
"""
FAKE_PASTE = """#!/bin/sh
echo "$@" >> "$CLIP_DIR/paste.args"
case "$*" in *--primary*) f="$CLIP_DIR/primary" ;; *) f="$CLIP_DIR/clip" ;; esac
[ -f "$f" ] && cat "$f"
"""


@pytest.fixture
def fake_clip(tmp_path, monkeypatch):
    """A Wayland session whose wl-copy / wl-paste are scripts writing to files."""
    bin_dir = tmp_path / "bin"
    bin_dir.mkdir()
    for name, body in (("wl-copy", FAKE_COPY), ("wl-paste", FAKE_PASTE)):
        path = bin_dir / name
        path.write_text(body)
        path.chmod(path.stat().st_mode | stat.S_IXUSR)
    monkeypatch.setenv("PATH", f"{bin_dir}{os.pathsep}{os.environ['PATH']}")
    monkeypatch.setenv("WAYLAND_DISPLAY", "wayland-test")
    monkeypatch.setenv("CLIP_DIR", str(tmp_path))
    clipboard.reset()

    class Clip:
        dir = tmp_path

        def text(self, name="clip"):
            p = tmp_path / name
            return p.read_text() if p.exists() else None

        def set(self, text, name="clip"):
            (tmp_path / name).write_text(text)

        def calls(self, kind):
            p = tmp_path / f"{kind}.args"
            return p.read_text().splitlines() if p.exists() else []
    return Clip()


def test_plus_yank_copies_to_the_clipboard(fake_clip):
    ed = make_editor(["one", "two"])
    feed(ed, '"+yy')
    assert fake_clip.text() == "one\n"            # linewise: ends with a newline


def test_plus_put_pastes_the_clipboard(fake_clip):
    fake_clip.set("from outside")
    ed = make_editor(["ab"])
    feed(ed, '"+p')
    assert ed.doc.lines == ["afrom outsideb"]


def test_clipboard_text_with_final_newline_pastes_linewise(fake_clip):
    fake_clip.set("line1\nline2\n")
    ed = make_editor(["x", "y"])
    feed(ed, '"+p')
    assert ed.doc.lines == ["x", "line1", "line2", "y"]


def test_star_is_the_primary_selection(fake_clip):
    ed = make_editor(["sel"])
    feed(ed, '"*yiw')
    assert fake_clip.text("primary") == "sel" and fake_clip.text() is None


def test_text_goes_on_stdin_never_on_the_command_line(fake_clip):
    ed = make_editor(["secret-ish words"])
    feed(ed, '"+yy')
    assert fake_clip.text() == "secret-ish words\n"
    assert all("secret" not in line for line in fake_clip.calls("copy"))


def test_block_yank_through_plus_stays_blockwise(fake_clip):
    ed = make_editor(["abc", "def", "ghi"])
    feed(ed, '<C-v>jl"+yG"+p')
    assert ed.doc.lines == ["abc", "def", "gabhi", " de"]


# -- the clipboard setting (default off) ----------------------------------------------

def test_default_never_touches_the_clipboard(fake_clip):
    assert settings["clipboard"] == "off"
    ed = make_editor(["one", "two"])
    feed(ed, "yyddpxu")
    assert fake_clip.calls("copy") == [] and fake_clip.calls("paste") == []


def test_clipboard_yank_copies_yanks_but_not_deletes(fake_clip, monkeypatch):
    monkeypatch.setitem(settings, "clipboard", "yank")
    ed = make_editor(["one", "two"])
    feed(ed, "yy")
    assert fake_clip.text() == "one\n"
    feed(ed, "jdd")
    assert fake_clip.text() == "one\n"
    feed(ed, "p")                               # "yank" never reads the clipboard
    assert fake_clip.calls("paste") == []


def test_clipboard_all_copies_deletes_and_pastes_from_it(fake_clip, monkeypatch):
    monkeypatch.setitem(settings, "clipboard", "all")
    ed = make_editor(["one", "two"])
    feed(ed, "dd")
    assert fake_clip.text() == "one\n"
    fake_clip.set("pasted")                     # another app copied something
    feed(ed, "p")
    assert ed.doc.lines == ["tpastedwo"]


def test_clipboard_all_keeps_void_own_register_when_unchanged(fake_clip, monkeypatch):
    monkeypatch.setitem(settings, "clipboard", "all")
    ed = make_editor(["abc", "def"])
    feed(ed, "<C-v>jly$p")                      # block yank, clipboard still holds it
    assert ed.doc.lines == ["abcab", "defde"]


def test_explicit_register_is_not_synced(fake_clip, monkeypatch):
    monkeypatch.setitem(settings, "clipboard", "all")
    ed = make_editor(["one"])
    feed(ed, '"ayy')
    assert fake_clip.text() is None


@pytest.mark.parametrize("name", [".env", "server.key", "my_secret_notes.txt"])
def test_sensitive_files_never_sync_automatically(fake_clip, monkeypatch, tmp_path, name):
    monkeypatch.setitem(settings, "clipboard", "all")
    ed = make_editor(["API_KEY=hunter2"], filename=str(tmp_path / name))
    feed(ed, "yyddu")
    assert fake_clip.text() is None and fake_clip.calls("copy") == []


def test_explicit_plus_still_works_in_a_sensitive_file(fake_clip, tmp_path):
    ed = make_editor(["API_KEY=hunter2"], filename=str(tmp_path / ".env"))
    feed(ed, '"+yy')
    assert fake_clip.text() == "API_KEY=hunter2\n"


# -- no tool, OSC 52 ----------------------------------------------------------------

def test_missing_tool_reports_and_keeps_an_internal_copy():
    ed = make_editor(["one", "two"])
    feed(ed, '"+yy')
    assert any("no clipboard tool" in text for _, text in messages.history())
    feed(ed, 'j"+p')                            # falls back to the register's own copy
    assert ed.doc.lines == ["one", "two", "one"]


def test_osc52_off_by_default_never_writes_to_the_terminal():
    written = []
    clipboard.osc52_writer = written.append
    ed = make_editor(["one"])
    feed(ed, '"+yy')
    assert written == []


def test_osc52_copies_through_the_terminal_when_turned_on(monkeypatch):
    monkeypatch.setitem(settings, "osc52", True)
    written = []
    clipboard.osc52_writer = written.append
    ed = make_editor(["héllo"])
    feed(ed, '"+yiw')
    assert written == [b"\x1b]52;c;" + base64.b64encode("héllo".encode()) + b"\x07"]


def test_osc52_never_reads_the_clipboard(monkeypatch):
    monkeypatch.setitem(settings, "osc52", True)
    written = []
    clipboard.osc52_writer = written.append
    ed = make_editor(["ab"])
    feed(ed, '"+p')
    assert written == [] and ed.doc.lines == ["ab"]


def test_tool_is_looked_up_only_when_a_clipboard_register_is_used(monkeypatch):
    calls = []
    monkeypatch.setattr(clipboard, "detect", lambda: calls.append(1))
    ed = make_editor(["one", "two"])
    feed(ed, "yyjpdd:reg<CR>x")
    assert calls == []
    feed(ed, '"+yy')
    assert calls == [1]


def test_failing_tool_does_not_interrupt_the_edit(fake_clip):
    (fake_clip.dir / "bin" / "wl-copy").write_text("#!/bin/sh\nexit 1\n")
    ed = make_editor(["one", "two"])
    feed(ed, '"+dd')
    assert ed.doc.lines == ["two"]
    assert any("Clipboard" in text for _, text in messages.history())


# -- other registers ----------------------------------------------------------------

def test_registers_listing_never_reads_the_clipboard(fake_clip):
    ed = make_editor(["one", "two"])
    feed(ed, '"+yyj"ayy:reg<CR>')
    assert fake_clip.calls("paste") == []
    text = "\n".join(t for _, t in ed.pager)
    assert '"a   two^J' in text and '"+   one^J' in text


def test_readonly_register_cannot_be_written():
    ed = make_editor(["one", "two"])
    feed(ed, '"%dd')
    assert ed.doc.lines == ["one", "two"] and not ed.doc.modified
    assert any("Invalid register" in t for _, t in messages.history())


def test_percent_register_is_the_file_name(tmp_path, monkeypatch):
    monkeypatch.chdir(tmp_path)
    ed = make_editor([""], filename=str(tmp_path / "notes.txt"))
    feed(ed, '"%p')
    assert ed.doc.lines == ["notes.txt"]


def test_colon_register_is_the_last_ex_command():
    ed = make_editor([""])
    feed(ed, ':tabn<CR>":p')
    assert ed.doc.lines == ["tabn"]


def test_empty_register_reports():
    ed = make_editor(["abc"])
    feed(ed, '"qp')
    assert ed.doc.lines == ["abc"]
    assert any("Nothing in register q" in t for _, t in messages.history())


def test_bad_clipboard_setting_is_reported(tmp_path):
    from void.config.settings import config_errors, load_config
    cfg = tmp_path / "config.toml"
    cfg.write_text('clipboard = "always"\n')
    loaded = load_config(str(cfg))
    assert loaded["clipboard"] == "off"
    assert any("clipboard" in e for e in config_errors)

"""Differential test: voidcore's file I/O (Nim) against void/core/fileio.py.

Random byte files (line endings, BOMs, valid and invalid UTF-8, NULs, lone
CRs) are loaded by both; lines, format and error must agree. Saving the
loaded text back must give the same bytes from both, and the original bytes
when the file wasn't empty. The Nim CLI is built with tiny read blocks and
nodes, so every block-boundary case (a CRLF or a code point split between two
reads, the BOM) is exercised.

Skipped when `nim` is not installed, unless VOIDCORE_REQUIRE_NIM=1 (CI).
"""

import json
import os
import pwd
import shutil
import subprocess
from pathlib import Path

import pytest
from hypothesis import HealthCheck, given, settings
from hypothesis import strategies as st

from void.core.fileio import (FileFormat, FileOpenError, FileSaveError, file_signature,
                              load_file, save_file)

ROOT = Path(__file__).resolve().parent.parent
CORE = ROOT / "voidcore"

if shutil.which("nim") is None:
    if os.environ.get("VOIDCORE_REQUIRE_NIM") == "1":
        raise RuntimeError("nim not found but VOIDCORE_REQUIRE_NIM=1")
    pytest.skip("nim not installed", allow_module_level=True)


@pytest.fixture(scope="module")
def nimio(tmp_path_factory):
    out = tmp_path_factory.mktemp("voidcore-fileio-cli")
    subprocess.run(
        ["nim", "c", "-d:release", "--hints:off", "--warnings:off",
         "-d:LoadBlock=5", "-d:LeafMax=16", "-d:MaxKids=4",
         f"--nimcache:{out / 'cache'}", f"--out:{out / 'fileio_cli'}", "tests/fileio_cli.nim"],
        cwd=CORE, check=True, capture_output=True,
        # conftest points HOME at a temp dir; choosenim lives under the real one
        env={**os.environ, "HOME": pwd.getpwuid(os.getuid()).pw_dir})
    proc = subprocess.Popen([str(out / "fileio_cli")], stdin=subprocess.PIPE,
                            stdout=subprocess.PIPE, text=True, encoding="utf-8")
    yield proc
    assert proc.stdin is not None
    proc.stdin.close()
    proc.wait(timeout=10)


def _send(proc, cmd):
    proc.stdin.write(json.dumps(cmd) + "\n")
    proc.stdin.flush()
    line = proc.stdout.readline()
    assert line, "fileio_cli exited"
    return json.loads(line)


def _fmt(f):
    return {"encoding": f.encoding, "newline": f.newline, "final_newline": f.final_newline,
            "mixed_newlines": f.mixed_newlines}


def _py_load(path, default=True):
    try:
        lines, fmt = load_file(str(path), default)
    except FileOpenError as e:
        return {"error": str(e)}
    return {"lines": lines, "fmt": _fmt(fmt)}


def _py_save(path, lines, fmt):
    try:
        save_file(str(path), lines, FileFormat(**fmt))
    except FileSaveError as e:
        return {"error": str(e)}
    return {"ok": True}


PIECES = [b"\n", b"\r\n", b"\r", b"a", b"bc", b" ", b"\t", b"\x0c",
          "é".encode(), "€".encode(), "𝄞".encode(), " ".encode(),
          b"\xef\xbb\xbf", b"\xff", b"\xe9", b"\xc0\xaf", b"\xed\xa0\x80", b"\xf4\x90\x80\x80",
          b"\xe2\x82", b"\x00"]

files = st.lists(st.sampled_from(PIECES), max_size=60).map(b"".join)


@settings(max_examples=400, deadline=None,
          suppress_health_check=[HealthCheck.function_scoped_fixture])
@given(data=files, bom=st.booleans(), default=st.booleans())
def test_load_and_save_agree(nimio, tmp_path, data, bom, default):
    if bom:
        data = b"\xef\xbb\xbf" + data
    src = tmp_path / "src.txt"
    src.write_bytes(data)
    py = _py_load(src, default)
    nim = _send(nimio, {"op": "load", "path": str(src), "default": default})
    assert nim == py
    if "error" in py:
        return
    a, b = tmp_path / "py.out", tmp_path / "nim.out"
    assert _py_save(a, py["lines"], py["fmt"]) == {"ok": True}
    assert _send(nimio, {"op": "save", "path": str(b), "lines": py["lines"],
                         "fmt": py["fmt"]}) == {"ok": True}
    assert a.read_bytes() == b.read_bytes()
    if data not in (b"", b"\xef\xbb\xbf"):      # empty files take the default
        assert b.read_bytes() == data


def test_long_files_with_late_surprises(nimio, tmp_path):
    # mixed endings or invalid UTF-8 far after the start make the Nim loader
    # read again; the result must still match
    cases = {
        "late-lf": b"x\r\n" * 3000 + b"bare\n" + b"y\r\n" * 10,
        "late-latin1": "é\r\n".encode() * 3000 + b"\xff\r\n",
        "late-both": b"a\r\n" * 2000 + b"b\n" + b"\xe9\n",
        "late-nul": b"a" * 9000 + b"\x00\n",
        "early-nul-after-restart": b"\xff" + b"a" * 100 + b"\x00",
    }
    for name, data in cases.items():
        p = tmp_path / name
        p.write_bytes(data)
        assert _send(nimio, {"op": "load", "path": str(p)}) == _py_load(p), name


def test_errors_agree(nimio, tmp_path):
    (tmp_path / "bin").write_bytes(b"\x7fELF\x00")
    for p in [tmp_path, tmp_path / "bin", tmp_path / "missing.txt"]:
        assert _send(nimio, {"op": "load", "path": str(p)}) == _py_load(p)
    fmt = _fmt(FileFormat(encoding="latin-1"))
    for lines in (["a€𝄞b€"], ["ok", "　x"]):
        out = tmp_path / "enc.txt"
        assert _send(nimio, {"op": "save", "path": str(out), "lines": lines, "fmt": fmt}) \
            == _py_save(out, lines, fmt)
    for target in [tmp_path / "nope" / "x.txt", tmp_path]:
        assert _send(nimio, {"op": "save", "path": str(target), "lines": ["x"],
                             "fmt": _fmt(FileFormat())}) \
            == _py_save(target, ["x"], _fmt(FileFormat()))


def test_save_keeps_links_and_modes_like_python(nimio, tmp_path):
    for side in ("py", "nim"):
        d = tmp_path / side
        d.mkdir()
        (d / "real.txt").write_text("old\n")
        (d / "link.txt").symlink_to("real.txt")
        (d / "mode.txt").write_text("m\n")
        (d / "mode.txt").chmod(0o751)
        (d / "h1.txt").write_text("hard\n")
        os.link(d / "h1.txt", d / "h2.txt")
        fmt = _fmt(FileFormat(newline="\r\n"))
        for name in ("link.txt", "mode.txt", "h1.txt", "new.txt"):
            if side == "py":
                assert _py_save(d / name, ["new"], fmt) == {"ok": True}
            else:
                assert _send(nimio, {"op": "save", "path": str(d / name), "lines": ["new"],
                                     "fmt": fmt}) == {"ok": True}
    for name in ("real.txt", "link.txt", "mode.txt", "h1.txt", "h2.txt", "new.txt"):
        a, b = tmp_path / "py" / name, tmp_path / "nim" / name
        assert a.read_bytes() == b.read_bytes() == b"new\r\n", name
        assert a.is_symlink() == b.is_symlink(), name
        assert a.stat().st_mode == b.stat().st_mode, name
    assert sorted(p.name for p in (tmp_path / "nim").iterdir()) == \
        sorted(p.name for p in (tmp_path / "py").iterdir())   # no temp files left


def test_signature_agrees(nimio, tmp_path):
    p = tmp_path / "sig.txt"
    assert _send(nimio, {"op": "sig", "path": str(p)}) == {"sig": None}
    p.write_bytes(b"abc")
    assert _send(nimio, {"op": "sig", "path": str(p)}) == {"sig": list(file_signature(str(p)))}

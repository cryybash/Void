"""Differential test: voidcore's textwidth (Nim) against void/core/textwidth.py.

* char_width of every code point (0..0x10FFFF), exactly. unicodedb holds
  Unicode 16.0, so this needs a Python with the same database (3.14, as in
  CI); older ones are skipped (Python 3.12's Unicode 15.0 differs on 189 code
  points whose East Asian Width changed in 16.0, e.g. U+2630).
* display_width / col_to_x / x_to_col / render_segment on random lines of
  tabs, controls, wide, combining and zero-width characters.

Skipped when `nim` is not installed, unless VOIDCORE_REQUIRE_NIM=1 (CI).
"""

import json
import os
import pwd
import shutil
import subprocess
import unicodedata
from pathlib import Path

import pytest
from hypothesis import HealthCheck, given, settings
from hypothesis import strategies as st

from void.core.textwidth import char_width, col_to_x, display_width, render_segment, x_to_col

ROOT = Path(__file__).resolve().parent.parent
CORE = ROOT / "voidcore"
UNICODEDB_VERSION = "16.0.0"

if shutil.which("nim") is None:
    if os.environ.get("VOIDCORE_REQUIRE_NIM") == "1":
        raise RuntimeError("nim not found but VOIDCORE_REQUIRE_NIM=1")
    pytest.skip("nim not installed", allow_module_level=True)


@pytest.fixture(scope="module")
def nimw(tmp_path_factory):
    out = tmp_path_factory.mktemp("voidcore-width-cli")
    subprocess.run(
        ["nim", "c", "-d:release", "--hints:off", "--warnings:off",
         f"--nimcache:{out / 'cache'}", f"--out:{out / 'width_cli'}", "tests/width_cli.nim"],
        cwd=CORE, check=True, capture_output=True,
        # conftest points HOME at a temp dir; choosenim lives under the real one
        env={**os.environ, "HOME": pwd.getpwuid(os.getuid()).pw_dir})
    proc = subprocess.Popen([str(out / "width_cli")], stdin=subprocess.PIPE,
                            stdout=subprocess.PIPE, text=True, encoding="utf-8")
    yield proc
    assert proc.stdin is not None
    proc.stdin.close()
    proc.wait(timeout=10)


def _send(proc, cmd):
    proc.stdin.write(json.dumps(cmd) + "\n")
    proc.stdin.flush()
    line = proc.stdout.readline()
    assert line, "width_cli exited"
    return json.loads(line)


@pytest.mark.skipif(unicodedata.unidata_version != UNICODEDB_VERSION,
                    reason=f"Python has Unicode {unicodedata.unidata_version}, "
                           f"unicodedb {UNICODEDB_VERSION}")
def test_every_code_point(nimw):
    nim = _send(nimw, {"op": "table"})["widths"]
    assert len(nim) == 0x110000
    differ = [o for o in range(0x110000) if int(nim[o]) != char_width(chr(o))]
    assert differ == [], [hex(o) for o in differ[:20]]


ALPHABET = ["a", "b", " ", "\t", "\x01", "\x7f", "\x85", "é", "e\u0301", "\u200D",
            "\uFE0F", "中", "가", "Ａ", "😀", "👩\u200D💻", "\u00AD", "·", "─"]

lines = st.lists(st.sampled_from(ALPHABET), max_size=12).map("".join)
views = st.lists(st.tuples(st.integers(0, 12), st.integers(0, 20), st.integers(0, 12)),
                 min_size=1, max_size=4)


@settings(max_examples=400, deadline=None,
          suppress_health_check=[HealthCheck.function_scoped_fixture])
@given(text=lines, tab=st.sampled_from([1, 2, 4, 8]), start=st.integers(0, 9), vs=views)
def test_lines_agree(nimw, text, tab, start, vs):
    nim = _send(nimw, {"op": "line", "text": text, "tab": tab, "start": start,
                       "views": [list(v) for v in vs]})
    total = display_width(text, tab)
    assert nim["width"] == display_width(text, tab, start)
    assert nim["col_to_x"] == [col_to_x(text, c, tab) for c in range(len(text) + 2)]
    assert nim["x_to_col"] == [x_to_col(text, x, tab) for x in range(total + 3)]
    assert nim["render"] == [list(render_segment(text, s, vx, vw, tab)) for s, vx, vw in vs]

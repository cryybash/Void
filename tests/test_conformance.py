"""Runs every case in tests/conformance/*.toml through the headless driver.

Cases with an `xfail` reason are known bugs: they are strict xfails, so the
test run fails (XPASS) as soon as a fix makes them pass, prompting removal of
the marker.
"""

import pathlib

import pytest

from void.headless import load_cases, run_case

CONFORMANCE_DIR = pathlib.Path(__file__).parent / "conformance"
CASES = load_cases(sorted(CONFORMANCE_DIR.glob("*.toml")))


def _param(case):
    marks = []
    if case.get("xfail"):
        marks.append(pytest.mark.xfail(reason=case["xfail"], strict=True))
    file = pathlib.Path(case["_file"]).stem
    return pytest.param(case, id=f"{file}::{case['name']}", marks=marks)


@pytest.mark.parametrize("case", [_param(c) for c in CASES])
def test_case(case):
    ok, message = run_case(case)
    assert ok, message


def test_cases_found():
    assert len(CASES) > 0


def test_case_names_unique():
    seen = set()
    for case in CASES:
        key = (case["_file"], case["name"])
        assert key not in seen, f"duplicate case name: {key}"
        seen.add(key)

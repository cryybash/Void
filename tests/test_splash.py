import curses

import pytest

from void.headless import FakeScreen, parse_keys


@pytest.fixture
def no_curses(monkeypatch):
    monkeypatch.setattr(curses, "color_pair", lambda _n: 0)
    monkeypatch.setattr(curses, "curs_set", lambda _v: None)
    monkeypatch.setattr(curses, "update_lines_cols", lambda: None)
    monkeypatch.setattr(curses, "init_pair", lambda *_a: None)
    monkeypatch.setattr(curses, "LINES", 24, raising=False)
    monkeypatch.setattr(curses, "COLS", 80, raising=False)


def _show(keys):
    from void.ui.splash import SplashScreen

    return SplashScreen().show(FakeScreen(parse_keys(keys)), animate=False)


def test_splash_quit(no_curses):
    assert _show("q") == "__quit__"


def test_splash_enter_returns_none(no_curses):
    assert _show("<CR>") is None


def test_splash_colon_requests_command(no_curses):
    assert _show(":") == "__command__"



def test_splash_survives_resize(no_curses):
    assert _show("<Resize>q") == "__quit__"

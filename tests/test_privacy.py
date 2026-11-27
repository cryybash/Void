"""Privacy: what Void stores about the user is owner-only."""

import json
import os
import stat

import pytest

from void.core import recent, state


def _mode(path):
    return stat.S_IMODE(os.stat(path).st_mode)


@pytest.fixture
def state_dir(tmp_path, monkeypatch):
    d = tmp_path / "state" / "void"
    monkeypatch.setattr(recent, "RECENT_FILES_PATH", str(d / "recent.json"))
    monkeypatch.setattr(recent, "OLD_RECENT_FILES_PATH", str(tmp_path / "old.json"))
    return d


def test_write_private_is_owner_only_despite_open_umask(tmp_path):
    old = os.umask(0)
    try:
        path = tmp_path / "a" / "b" / "f.txt"
        state.write_private(str(path), "secret")
    finally:
        os.umask(old)
    assert path.read_text() == "secret"
    assert _mode(path) == 0o600
    assert _mode(path.parent) == 0o700
    assert not (path.parent / "f.txt.tmp").exists()


def test_ensure_private_dir_tightens_an_existing_dir(tmp_path):
    d = tmp_path / "loose"
    d.mkdir(mode=0o755)
    os.chmod(d, 0o755)
    state.ensure_private_dir(str(d))
    assert _mode(d) == 0o700


def test_recent_files_list_is_owner_only(state_dir, tmp_path):
    old = os.umask(0o022)
    try:
        recent.add_recent_file(str(tmp_path / "x.txt"))
    finally:
        os.umask(old)
    path = state_dir / "recent.json"
    assert json.loads(path.read_text()) == [str(tmp_path / "x.txt")]
    assert _mode(path) == 0o600
    assert _mode(state_dir) == 0o700


def test_sensitive_files_never_enter_the_recent_list(state_dir, tmp_path):
    recent.add_recent_file(str(tmp_path / "notes.txt"))
    recent.add_recent_file(str(tmp_path / ".env"))
    recent.add_recent_file(str(tmp_path / "server.key"))
    assert recent.read_recent() == [str(tmp_path / "notes.txt")]


def test_world_readable_recent_list_becomes_private_on_next_write(state_dir, tmp_path):
    state_dir.mkdir(parents=True)
    path = state_dir / "recent.json"
    path.write_text("[]")
    os.chmod(path, 0o644)
    recent.add_recent_file(str(tmp_path / "y.txt"))
    assert _mode(path) == 0o600


def test_migrated_recent_list_is_owner_only(state_dir, tmp_path):
    old = tmp_path / "old.json"
    old.write_text("[]")
    os.chmod(old, 0o644)
    assert recent.read_recent() == []
    assert _mode(state_dir / "recent.json") == 0o600


def test_void_package_makes_no_network_imports():
    """No telemetry: nothing in void/ imports networking modules.

    P7's Ollama client (localhost by default) will be the one allowed module;
    add it here by name when it exists, never as a blanket exception.
    """
    root = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "void")
    banned = ("import socket", "import urllib", "from urllib", "import http", "from http",
              "import requests", "import ssl")
    for dirpath, _, files in os.walk(root):
        for name in files:
            if name.endswith(".py"):
                with open(os.path.join(dirpath, name), encoding="utf-8") as f:
                    src = f.read()
                for b in banned:
                    assert b not in src, f"{name} contains {b!r}"


# -- sensitive_paths ------------------------------------------------------------

@pytest.mark.parametrize("path", [
    ".env", "/proj/.env", "/proj/.env.local", "/proj/.ENV", "server.key", "/etc/ssl/cert.pem",
    "/home/u/.ssh/id_rsa", "/home/u/.ssh/id_ed25519.pub", "/proj/my_Secret_notes.txt",
    "/proj/secrets.yaml",
])
def test_default_sensitive_paths_match(path):
    from void.config.settings import DEFAULTS
    assert state.is_sensitive(path, DEFAULTS["sensitive_paths"])


@pytest.mark.parametrize("path", [
    "/proj/main.py", "/proj/environment.md", "/proj/keyboard.txt", "/proj/README", "",
    "/proj/env/settings.py",
])
def test_ordinary_files_are_not_sensitive(path):
    from void.config.settings import DEFAULTS
    assert not state.is_sensitive(path, DEFAULTS["sensitive_paths"])


def test_pattern_with_slash_matches_the_whole_path(tmp_path):
    vault = str(tmp_path / "vault")
    assert state.is_sensitive(os.path.join(vault, "notes.txt"), [vault + "/*"])
    assert not state.is_sensitive(str(tmp_path / "other" / "notes.txt"), [vault + "/*"])


def test_empty_list_turns_it_off():
    assert not state.is_sensitive("/proj/.env", [])


def test_is_sensitive_uses_settings_by_default(monkeypatch):
    from void.config.settings import settings
    monkeypatch.setitem(settings, "sensitive_paths", ["*.vault"])
    assert state.is_sensitive("/x/a.vault")
    assert not state.is_sensitive("/x/.env")


def test_config_rejects_non_string_patterns(tmp_path):
    from void.config import settings as cfg
    p = tmp_path / "config.toml"
    p.write_text("sensitive_paths = [1, 2]\n")
    loaded = cfg.load_config(str(p))
    assert loaded["sensitive_paths"] == cfg.DEFAULTS["sensitive_paths"]
    assert any("sensitive_paths" in e for e in cfg.config_errors)


def test_config_accepts_a_custom_list(tmp_path):
    from void.config import settings as cfg
    p = tmp_path / "config.toml"
    p.write_text('sensitive_paths = ["*.gpg"]\n')
    assert cfg.load_config(str(p))["sensitive_paths"] == ["*.gpg"]
    assert not cfg.config_errors


def test_default_config_template_parses_with_the_same_list():
    import tomllib
    from void.config import settings as cfg
    assert tomllib.loads(cfg.DEFAULT_CONFIG_TOML)["sensitive_paths"] == cfg.DEFAULTS["sensitive_paths"]

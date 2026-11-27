from void.config.settings import DEFAULTS, config_errors, load_config


def test_missing_file_gives_defaults(tmp_path):
    assert load_config(str(tmp_path / "none.toml")) == DEFAULTS
    assert config_errors == []


def test_valid_values_are_used(tmp_path):
    p = tmp_path / "c.toml"
    p.write_text("indent_width = 2\nshow_hud = false\n")
    cfg = load_config(str(p))
    assert cfg["indent_width"] == 2 and cfg["show_hud"] is False
    assert config_errors == []


def test_bad_toml_is_reported(tmp_path):
    p = tmp_path / "c.toml"
    p.write_text("indent_width = = 2\n")
    assert load_config(str(p)) == DEFAULTS
    assert len(config_errors) == 1 and "config.toml" in config_errors[0]


def test_wrong_type_is_reported_and_default_kept(tmp_path):
    p = tmp_path / "c.toml"
    p.write_text('indent_width = "four"\nshow_hud = 1\n')
    cfg = load_config(str(p))
    assert cfg["indent_width"] == DEFAULTS["indent_width"]
    assert cfg["show_hud"] is DEFAULTS["show_hud"]
    assert len(config_errors) == 2


def test_unknown_key_and_out_of_range(tmp_path):
    p = tmp_path / "c.toml"
    p.write_text("tab_widht = 4\ntab_width = 0\n")
    cfg = load_config(str(p))
    assert cfg["tab_width"] == DEFAULTS["tab_width"]
    assert any("unknown setting 'tab_widht'" in e for e in config_errors)
    assert any("'tab_width' must be at least 1" in e for e in config_errors)


def test_nim_only_settings_are_accepted(tmp_path):
    """theme and [agent] belong to the Nim build; the shared config file must
    not make the Python app complain about them."""
    cfg = tmp_path / "config.toml"
    cfg.write_text('theme = "void-light"\n[agent]\ncommand = "arwen"\nreview = true\n')
    conf = load_config(str(cfg))
    assert config_errors == []
    assert conf["agent"] == {"command": "arwen", "review": True}

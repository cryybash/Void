"""User keybinds from config.toml ([keys.normal] / [keys.visual] / [keys.insert])."""

import pytest

from void.config.settings import config_errors, load_config, settings
from void.headless import feed, make_editor as _make_editor, split_cursor
from void.modes.editor import COMMANDS
from void.ui import messages


def editor(text, keys):
    """An editor whose settings carry these user keybinds."""
    lines, row, col = split_cursor(text)
    settings["keys"] = keys
    try:
        return _make_editor(lines, row, col)
    finally:
        settings["keys"] = {}


def errors():
    return [t for level, t in messages.history() if level == "error"]


def test_config_schema_is_loaded(tmp_path):
    cfg = tmp_path / "config.toml"
    cfg.write_text('[keys.normal]\n"<C-s>" = "command:write"\n'
                   '[keys.insert]\n"jk" = "command:insert_exit"\n')
    loaded = load_config(str(cfg))
    assert loaded["keys"] == {"normal": {"<C-s>": "command:write"},
                              "insert": {"jk": "command:insert_exit"}}
    assert config_errors == []


def test_bad_config_shapes_are_reported(tmp_path):
    cfg = tmp_path / "config.toml"
    cfg.write_text('[keys.normall]\n"x" = "motion:left"\n'
                   '[keys.normal]\n"y" = 3\n"z" = "motion:left"\n')
    loaded = load_config(str(cfg))
    assert loaded["keys"] == {"normal": {"z": "motion:left"}}
    assert len(config_errors) == 2
    assert "unknown mode" in config_errors[0] and "should be a string" in config_errors[1]


def test_default_template_parses_cleanly(tmp_path):
    from void.config.settings import DEFAULT_CONFIG_TOML, DEFAULTS
    cfg = tmp_path / "config.toml"
    cfg.write_text(DEFAULT_CONFIG_TOML)
    loaded = load_config(str(cfg))
    assert config_errors == []
    assert loaded == DEFAULTS | {"keys": {"normal": {}, "visual": {}, "insert": {}}}


def test_normal_motion_binding():
    ed = editor("  a|bc", {"normal": {"H": "motion:line_first_non_blank"}})
    feed(ed, "H")
    assert ed.cursor.pos == (0, 2)


def test_operator_binding_works_with_motions():
    ed = editor("|abc def", {"normal": {"m": "operator:delete"}})
    feed(ed, "mw")
    assert ed.doc.lines == ["def"]
    feed(ed, "mm")                                   # doubled: whole line
    assert ed.doc.lines == [""]


def test_command_write_binding(tmp_path):
    f = tmp_path / "a.txt"
    f.write_text("x\n")
    settings["keys"] = {"normal": {"<C-s>": "command:write"},
                        "insert": {"<C-s>": "command:write"}}
    try:
        from void.modes.editor import Editor
        ed = Editor()
        ed.open_file(str(f))
    finally:
        settings["keys"] = {}
    feed(ed, "iab<C-s>")
    assert f.read_text() == "abx\n" and ed.mode == "insert"
    assert not ed.doc.modified                       # really saved mid-insert
    feed(ed, "c<Esc>")
    assert ed.doc.modified
    feed(ed, "<C-s>")
    assert f.read_text() == "abcx\n"
    feed(ed, "u")
    assert ed.doc.lines == ["abx"]                   # the save split the insert's undo


def test_ex_binding_and_visual_range():
    ed = editor("|a\na\na", {"normal": {"<space>s": "ex:%s/a/b/"},
                            "visual": {"S": "ex:'<,'>s/b/c/"}})
    feed(ed, "<space>s")
    assert ed.doc.lines == ["b", "b", "b"]
    feed(ed, "ggVjS")
    assert ed.doc.lines == ["c", "c", "b"] and ed.mode == "normal"


def test_insert_jk_exits_and_leaves_no_j():
    ed = editor("|", {"insert": {"jk": "command:insert_exit"}})
    feed(ed, "ihijk")
    assert ed.doc.lines == ["hi"] and ed.mode == "normal"
    feed(ed, "u")
    assert ed.doc.lines == [""]


def test_insert_j_alone_still_types():
    ed = editor("|", {"insert": {"jk": "command:insert_exit"}})
    feed(ed, "ijojx<Esc>")
    assert ed.doc.lines == ["jojx"]
    feed(ed, "Aj<Esc>")
    assert ed.doc.lines == ["jojxj"] and ed.mode == "normal"


def test_insert_jk_repeats_with_dot():
    ed = editor("|x\nx", {"insert": {"jk": "command:insert_exit"}})
    feed(ed, "Ayjk")
    feed(ed, "j.")
    assert ed.doc.lines == ["xy", "xy"]


def test_textobject_binding_goes_to_the_textobject_table():
    ed = editor("(a |b)", {"normal": {"ir": "textobject:inner_paren"}})
    feed(ed, "dir")
    assert ed.doc.lines == ["()"]


def test_repeat_find_is_bindable():
    ed = editor("|a,b,c", {"normal": {"<space>": "motion:repeat_find"}})
    assert errors() == []
    feed(ed, "f,<space>")
    assert ed.cursor.pos == (0, 3)


def test_nop_unbinds():
    ed = editor("a|bc", {"normal": {"x": "nop"}})
    feed(ed, "x")
    assert ed.doc.lines == ["abc"]


@pytest.mark.parametrize("binds,needle", [
    ({"normal": {"<Nope>": "motion:left"}}, "unknown key name"),
    ({"normal": {"Q": "motion:nowhere"}}, "unknown motion 'nowhere'"),
    ({"normal": {"Q": "fly:away"}}, "should be motion:"),
    ({"insert": {"Q": "operator:delete"}}, "can't be used in insert mode"),
    ({"normal": {"Q": "ex:"}}, "needs a command"),
    ({"normal": {"Q": "textobject:inner_nothing"}}, "unknown textobject"),
])
def test_bad_bindings_are_reported_and_skipped(binds, needle):
    ed = editor("|a", binds)
    assert any(needle in e for e in errors()), errors()
    feed(ed, "x")
    assert ed.doc.lines == [""]                      # the defaults still work


def test_every_command_listed_in_keybinds_doc():
    """void/config/keybinds.md documents every bindable name."""
    import os
    from void.edit.motions import MOTIONS
    from void.edit.textobjects import TEXT_OBJECTS
    from void.modes.editor import Editor
    doc = open(os.path.join(os.path.dirname(__file__), "..", "void", "config",
                            "keybinds.md")).read()
    names = [*COMMANDS, *MOTIONS, *Editor().operators, "repeat_find", "repeat_find_reverse",
             *(f"{kind}_{name}" for name in TEXT_OBJECTS for kind in ("inner", "a"))]
    missing = [n for n in names if f"`{n}`" not in doc]
    assert missing == []

"""Editor routing and commands that the conformance cases don't reach."""

from void.headless import feed, make_editor
from void.ui import messages
from void.ui.input import Paste


def test_ctrl_t_focuses_terminal_and_keys_go_there():
    ed = make_editor(["abc"])
    feed(ed, "<C-t>x")
    assert ed.terminal_focused and ed.terminal.visible
    assert ed.doc.lines == ["abc"]               # "x" went to the terminal input
    assert ed.terminal.input_buffer == "x"
    feed(ed, "<Esc>")                            # Esc hands focus back
    assert not ed.terminal_focused
    feed(ed, "x")
    assert ed.doc.lines == ["bc"]


def test_ctrl_f_toggles_the_finder():
    ed = make_editor(["abc"])
    feed(ed, "<C-f>")
    assert ed.finder_focused and ed.finder.visible
    feed(ed, "<C-f>")
    assert not ed.finder_focused and not ed.finder.visible


def test_finder_opens_a_file_in_a_new_tab(tmp_path):
    target = tmp_path / "f.txt"
    target.write_text("from finder\n")
    ed = make_editor(["abc"])
    feed(ed, "<C-f>")
    ed.finder.cwd = str(tmp_path)
    ed.finder.refresh_files()
    ed.finder.selected = ed.finder.files.index("f.txt")
    feed(ed, "<CR>")
    assert ed.doc.lines == ["from finder"] and len(ed.tabs) == 2
    assert not ed.finder_focused


def test_paste_in_normal_mode_is_one_undo_step():
    ed = make_editor(["ab"], 0, 1)
    ed.handle_key(Paste("X\nY"))
    assert ed.doc.lines == ["aX", "Yb"]
    feed(ed, "u")
    assert ed.doc.lines == ["ab"]


def test_e_and_tabnew_open_files_and_gt_switches(tmp_path):
    a, b = tmp_path / "a.txt", tmp_path / "b.txt"
    a.write_text("A\n")
    b.write_text("B\n")
    ed = make_editor(["start"])
    feed(ed, f":e {a}<CR>:tabnew {b}<CR>")
    assert [t.doc.lines for t in ed.tabs] == [["start"], ["A"], ["B"]]
    feed(ed, "gt")
    assert ed.doc.lines == ["start"]
    feed(ed, "gT")
    assert ed.doc.lines == ["B"]
    feed(ed, f":e {a}<CR>")                      # already open: switch, don't reopen
    assert len(ed.tabs) == 3 and ed.doc.lines == ["A"]


def test_saveas_renames_and_writes(tmp_path):
    target = tmp_path / "new.txt"
    ed = make_editor(["hello"])
    feed(ed, f":saveas {target}<CR>")
    assert target.read_text() == "hello\n"
    assert ed.active_tab.filename == str(target) and not ed.active_tab.modified


def test_saveas_failure_keeps_old_name(tmp_path):
    ed = make_editor(["hello"], filename=str(tmp_path / "keep.txt"))
    feed(ed, f":saveas {tmp_path / 'missing' / 'x.txt'}<CR>")
    assert ed.active_tab.filename == str(tmp_path / "keep.txt")


def test_switching_tabs_ends_insert_and_visual_mode(tmp_path):
    other = tmp_path / "o.txt"
    other.write_text("o\n")
    ed = make_editor(["abc"])
    feed(ed, f":tabnew {other}<CR>gT")
    feed(ed, "iX")
    ed.next_tab()
    assert ed.mode == "normal"
    ed.prev_tab()
    feed(ed, "u")
    assert ed.doc.lines == ["abc"]               # the insert was closed as one step
    feed(ed, "vl")
    ed.next_tab()
    assert ed.mode == "normal" and not ed.tabs[0].view.selection.active


def test_prompt_backspace_and_escape():
    ed = make_editor(["abc"])
    feed(ed, ":ab<BS>")
    assert ed.cmdline == "a"
    feed(ed, "<BS><BS>")                         # backspace on an empty prompt leaves it
    assert ed.mode == "normal"
    feed(ed, "/xyz<Esc>")
    assert ed.mode == "normal" and ed.cmdline == ""


def test_unknown_search_reports_error():
    messages.reset()
    ed = make_editor(["abc"])
    feed(ed, "/zzz<CR>")
    assert messages.current() == ("error", "E486: Pattern not found: zzz")


def test_page_down_and_up_move_view_and_cursor():
    ed = make_editor([str(i) for i in range(100)])
    feed(ed, "<PageDown>")
    vp = ed.view.viewport
    assert vp.row == vp.n_rows - 1 and ed.cursor.row == vp.n_rows - 1
    feed(ed, "<PageUp>")
    assert vp.row == 0 and ed.cursor.row == 0


def test_insert_without_auto_indent(monkeypatch):
    from void.config.settings import settings

    monkeypatch.setitem(settings, "auto_indent", False)
    ed = make_editor(["    if x:"], 0, 9)
    feed(ed, "i<CR>")
    assert ed.doc.lines == ["    if x:", ""]


def test_substitute_reports_count_or_not_found():
    messages.reset()
    ed = make_editor(["foo foo", "x foo"])
    feed(ed, "/foo/X/g<CR>")
    assert messages.current() == ("info", "3 substitutions")
    assert ed.doc.lines == ["X X", "x X"]
    feed(ed, "/zz/Y/g<CR>")
    assert messages.current() == ("error", "E486: Pattern not found: zz")
    assert ed.doc.lines == ["X X", "x X"]


def test_i_and_a_still_insert_without_an_operator():
    ed = make_editor(["foo bar"])
    feed(ed, "iX<Esc>")
    assert ed.doc.lines == ["Xfoo bar"] and ed.mode == "normal"
    feed(ed, "aY<Esc>")
    assert ed.doc.lines == ["XYfoo bar"]


def test_text_object_prefix_then_escape_cancels_the_operator():
    ed = make_editor(["foo bar"], 0, 4)
    feed(ed, "di<Esc>")
    assert ed.doc.lines == ["foo bar"] and ed.mode == "normal"
    assert ed._op is None and not ed._seq
    feed(ed, "x")                         # normal keys work again
    assert ed.doc.lines == ["foo ar"]


def test_failed_text_object_cancels_the_operator_and_changes_nothing():
    ed = make_editor(["no parens"], 0, 3)
    feed(ed, "di(")
    assert ed.doc.lines == ["no parens"] and not ed.doc.modified
    assert ed._op is None
    feed(ed, "u")                         # nothing to undo
    assert ed.doc.lines == ["no parens"]


def test_text_object_in_block_visual_becomes_charwise():
    ed = make_editor(["foo bar baz"], 0, 5)
    feed(ed, "<C-v>iw")
    assert ed.mode == "visual" and ed.view.selection.mode == "char"
    assert ed.view.selection.anchor == (0, 4) and ed.cursor.pos == (0, 6)


def test_ip_in_charwise_visual_becomes_linewise():
    ed = make_editor(["a", "b", "", "c"], 1, 0)
    feed(ed, "vip")
    assert ed.mode == "visual-line"
    assert ed.view.selection.anchor_row == 0 and ed.cursor.row == 1

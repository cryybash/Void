# Void — Keybind Reference

> The full, up-to-date reference for both builds (including the Nim build's
> panes, Arwen's review mode and the mouse) is [`docs/keys.md`](../../docs/keys.md).
> This page covers the Python build.

Void follows Vim: if you know a Vim key, it most likely does the same thing
here (every Vim behaviour Void has is checked against real Vim). Counts work
everywhere Vim allows them (`3w`, `2dd`, `5x`, `d2w`, `3.`).

Keys below are in Vim notation: `<C-r>` is Ctrl+R, `<CR>` Enter, `<Esc>`
Escape, `<BS>` Backspace, `<lt>` the `<` key.

---

## Modes

| Mode | Enter with | Description |
|------|-----------|-------------|
| **Normal** | `<Esc>` | Move, operate on text, issue commands. |
| **Insert** | `i a o I A O s S c C gI` | Type text. |
| **Visual** | `v` / `V` / `<C-v>` | Select characters / lines / a block, then operate. |
| **Command** | `:` | Ex commands (`:w`, `:%s/a/b/g`, `:3,7d`). |
| **Search** | `/` / `?` | Search forward / backward with a regular expression. |

Focus panels: `<C-t>` toggles the inline terminal, `<C-f>` the file finder.

---

## Normal Mode

### Moving

| Key | Action |
|-----|--------|
| `h` `j` `k` `l`, arrows | Left, down, up, right (arrows wrap at line ends) |
| `w` `b` `e` | Next word start, previous word start, word end |
| `0` / `<Home>` | Column 0 |
| `^` | First non-blank character |
| `$` / `<End>` | End of the line (stays at the end on `j`/`k`) |
| `gg` / `G` | First / last line (`5G`, `5gg`: line 5) |
| `N%` | N percent through the file |
| `%` | The bracket matching the one under or after the cursor |
| `f{c}` `F{c}` | Onto the next / previous `{c}` in the line |
| `t{c}` `T{c}` | Just before / after the next / previous `{c}` |
| `;` `,` | Repeat the last `f t F T` / in the other direction |
| `<C-d>` `<C-u>` | Half a page down / up |
| `<PageDown>` `<PageUp>` | A page down / up |

### Searching

| Key | Action |
|-----|--------|
| `/pattern<CR>` | Search forward (regular expression, see below) |
| `?pattern<CR>` | Search backward |
| `/<CR>` `?<CR>` | Repeat the last pattern forward / backward |
| `n` / `N` | Next match in / against the search direction |
| `*` / `#` | Whole word under the cursor, forward / backward |
| `g*` / `g#` | Same, without word boundaries |
| `<Esc>` | Turn off the match highlighting |
| `/find/repl/g` | Void's quick replace-all; `/find/repl/gc` asks at each match |

While typing a pattern, matches are highlighted and the cursor jumps to the
next one (`incsearch`); `<Esc>` puts the cursor back.

**Pattern syntax** is Python's `re` module, plus Vim's `\<` / `\>` (start /
end of a word) and `\c` / `\C` anywhere in the pattern (ignore / match case
for this search). `ignorecase` and `smartcase` work as in Vim. Matches never
cross a line break. Escape a `/` inside a pattern as `\/`.

### Editing

| Key | Action |
|-----|--------|
| `i` `a` | Insert before / after the cursor |
| `I` `A` | Insert at the first non-blank / end of the line |
| `gI` | Insert in column 0 |
| `o` `O` | Open a line below / above (keeps the indent) |
| `x` `X` | Delete the character under / before the cursor |
| `s` `S` | Substitute the character / the whole line |
| `C` `D` | Change / delete to the end of the line |
| `Y` | Yank the line |
| `r{c}` | Replace the character (`3rx`; `r<CR>` splits the line) |
| `J` `gJ` | Join lines with / without adding a space |
| `~` | Switch case and move right |
| `p` `P` | Put after / before (`3p` puts three times) |
| `u` / `<C-r>` | Undo / redo (the cursor returns where the change was) |
| `.` | Repeat the last change (also visual operations, `ciw`, `d/foo`) |

### Operators

Type an operator, then a motion or text object: `dw`, `c$`, `y2j`, `>ip`,
`d/foo<CR>`, `ct)`. Typing the operator twice works on whole lines (`dd`,
`cc`, `yy`, `>>`, `<lt><lt>`).

| Key | Operator |
|-----|----------|
| `d` | Delete |
| `c` | Change (delete, then insert) |
| `y` | Yank (copy) |
| `>` / `<lt>` | Indent / dedent lines |

### Text objects

After an operator or in visual mode. `i` = inner, `a` = with surroundings
(`a` takes the trailing space for words). Counts select outer levels (`d2i(`).

| Keys | Object |
|------|--------|
| `iw` `aw` / `iW` `aW` | word / WORD |
| `is` `as` | sentence |
| `ip` `ap` | paragraph |
| `i"` `a"` `i'` `a'` ``i` `` ``a` `` | quoted string (in the line) |
| `i(` `a(` (`ib` `i)`) | parentheses |
| `i{` `a{` (`iB` `i}`) | braces |
| `i[` `a[` (`i]`) | brackets |
| `i<lt>` `a<lt>` (`i>`) | angle brackets |
| `it` `at` | XML/HTML tag |

### Registers

Put `"x` before a command to use register `x`: `"ayy`, `"ap`, `"_dd`.

| Register | Holds |
|----------|-------|
| `""` | The last delete or yank (default) |
| `"a`–`"z` | Yours; `"A`–`"Z` append to them |
| `"0` | The last yank |
| `"1`–`"9` | The last nine multi-line deletes (shifted like Vim) |
| `"-` | The last small (within one line) delete |
| `"_` | Black hole: deletes without saving anything |
| `"+` `"*` | System clipboard (needs wl-copy, xclip, xsel or pbcopy) |
| `"/` `":` `"%` | Last search, last ex command, file name (read-only) |

The system clipboard is only used through `"+` / `"*` unless the `clipboard`
setting says otherwise; never automatically for files in `sensitive_paths`.

### Tabs

| Key | Action |
|-----|--------|
| `gt` / `gT` | Next / previous tab |

---

## Visual Mode

| Key | Action |
|-----|--------|
| `v` `V` `<C-v>` | Switch the selection kind, or leave if it's the current one |
| Any motion | Extend the selection (`w`, `3j`, `G`, `f,`, `%`...) |
| Text objects | Grow the selection (`viw`, `va(`, `vip`) |
| `d` / `x` | Delete the selection |
| `c` | Change the selection |
| `y` | Yank the selection |
| `>` / `<lt>` | Indent / dedent the lines |
| `:` | Ex command on the selected lines (`:'<,'>s/a/b/g`) |
| `<Esc>` | Leave visual mode |

---

## Insert Mode

| Key | Action |
|-----|--------|
| `<Esc>` | Back to normal mode (the cursor steps left, like Vim) |
| Arrows, `<Home>` `<End>` | Move |
| `<PageUp>` `<PageDown>` | Scroll a page |
| `<CR>` | New line, keeping the indent (one more after a `:`) |
| `<BS>` | Delete back (a whole indent level in leading space) |
| `<Del>` / `<C-d>` | Delete forward |
| `(` `[` `{` `"` `'` | Insert the closing pair too (`auto_pair`) |

An automatic indent you don't type on is removed when you leave the line.

---

## Command Mode (`:`)

| Command | Action |
|---------|--------|
| `:w` | Write (refuses if the file changed on disk; `:w!` overwrites) |
| `:w NAME` | Write a copy to NAME (an unnamed buffer takes the name) |
| `:saveas NAME` | Write to NAME and keep editing NAME |
| `:q` `:q!` | Quit (refuses with unsaved changes) / quit and discard |
| `:wq` `:x` | Write and quit (`:x` writes only if modified) |
| `:qa` `:wa` `:wqa` | Quit / write / write and quit, all tabs |
| `:e NAME` `:tabnew NAME` | Open a file in a tab |
| `:e` / `:e!` | Reload the file / reload and discard changes (undoable) |
| `:checktime` | Check all files for changes made outside Void |
| `:tabn` `:tabp` `:tabc` | Next / previous / close tab |
| `:N` | Go to line N (`:$` last line, `:.+3` three lines down) |
| `:[range]s/pat/rep/[flags]` | Substitute (see below) |
| `:[range]d [x]` | Delete lines (into register x) |
| `:[range]y [x]` | Yank lines |
| `:[range]>` `:[range]<lt>` | Indent / dedent lines |
| `:recover` `:discard` | Restore / delete unsaved changes left by a crash |
| `:reg` | Show the registers |
| `:messages` | Show past messages |
| `:config` | Open (and create) `~/.config/void/config.toml` |

**Ranges**: `N`, `.` (cursor line), `$` (last), `%` (all), `'<,'>` (last
visual selection), with offsets (`.+1`, `$-2`), as `A,B` or `A;B` (`B`
relative to `A`). Without a range, a command works on the cursor line.

**Substitute**: `:s/a/b/` first match on the line, `:%s/a/b/g` every match
in the file. Flags: `g` every match in a line, `c` confirm each (`y` `n` `a`
all, `q` quit), `i` / `I` ignore / match case, `n` only count, `e` no error
when nothing matches. Any punctuation can be the delimiter (`:s#/#-#`). An
empty pattern reuses the last search; a bare `:s` repeats the last
substitute. Replacement: `\1` `\g<name>` groups, `\0` the whole match,
`\n` a line break. The whole substitute is one undo step.

In the prompt: `<BS>` deletes (and cancels when empty), `<Esc>` cancels.

---

## Files changed outside Void

Void notices when another program changes an open file: on terminal focus,
when you switch tabs, before `:w`, and every `file_check_interval` seconds.
An unmodified buffer is reloaded (`autoread`; `u` brings the old text back).
If you changed the buffer too, Void asks: `l` loads the file (your version
stays one `u` away), `k` keeps yours.

---

## Terminal Panel (`<C-t>`)

| Key | Action |
|-----|--------|
| `<Esc>` | Return focus to the editor |
| `<CR>` | Run the command |
| `<BS>` | Delete the last character of the input |
| `<Up>` / `<Down>` | Previous / next command in the history |
| `<C-n>` / `<C-p>` | Scroll the output down / up |

`cd <path>` is handled by Void; other commands run through the shell and are
stopped after `subprocess_timeout` seconds (30 by default).

## File Finder Panel (`<C-f>`)

| Key | Action |
|-----|--------|
| `<Esc>` | Return focus to the editor |
| `j` `k` / arrows | Move the selection |
| `<CR>` | Open the file in a tab, or enter the directory |
| `h` | Up one directory |
| `.` | Show / hide dotfiles |
| `r` | Refresh |

## Splash Screen

| Key | Action |
|-----|--------|
| `1`–`9` | Open that recent file |
| `<CR>` / `<Space>` / `<Esc>` | Empty buffer |
| `q` | Quit |
| `<C-f>` | File finder |
| `:` | Command mode |

---

## Your own keybinds

In `~/.config/void/config.toml` (`:config` opens it):

```toml
[keys.normal]
"<C-s>"    = "command:write"
"H"        = "motion:line_first_non_blank"
"L"        = "motion:line_end"
"<space>w" = "ex:w"                 # any ex command
"Q"        = "nop"                  # unbind

[keys.visual]
"<C-s>" = "command:write"

[keys.insert]
"jk"    = "command:insert_exit"     # multi-key insert mappings work
"<C-s>" = "command:write"
```

Values are `kind:name`:

* `motion:NAME`: moves; after an operator it's that operator's range.
* `operator:NAME`: waits for a motion or text object (normal and visual only).
* `command:NAME`: an editor command.
* `textobject:inner_NAME` / `textobject:a_NAME`: in operator-pending and
  visual mode, whichever table you put it in.
* `ex:COMMAND`: runs `:COMMAND` (in visual mode over the selected lines).
* `nop`: removes the binding.

Problems (an unknown name, a bad key) are listed at startup; the rest of your
bindings still apply. Binding a key that starts longer bindings (binding `g`
when `gg` exists) hides the longer ones. In insert mode the first key of a
mapping like `jk` is typed as usual and taken back if the mapping completes.

### Bindable names

**Motions**

| Name | Default | What it does |
|------|---------|--------------|
| `left` `right` | `h` `l` | Left / right in the line |
| `up` `down` | `k` `j` | Up / down a line |
| `left_wrap` `right_wrap` | arrows | Left / right, wrapping at line ends |
| `line_start` | `0` | Column 0 |
| `line_first_non_blank` | `^` | First non-blank character |
| `line_end` | `$` | Last character (sticky for `j`/`k`) |
| `line_end_insert` | `<End>` (insert) | Just past the last character |
| `goto_first_line` `goto_last_line` | `gg` `G` | First / last line, or line N with a count |
| `word_forward` `word_backward` `word_end` | `w` `b` `e` | Words |
| `change_word` | (`cw`) | What `w` means after `c` (stops at the word end) |
| `search_next` `search_prev` | `n` `N` | Next match in / against the direction |
| `search_word_forward` `search_word_backward` | `*` `#` | Whole word under the cursor |
| `search_text_forward` `search_text_backward` | `g*` `g#` | Word under the cursor, anywhere |
| `find_char_forward` `find_char_backward` | `f` `F` | Onto a character (waits for it) |
| `till_char_forward` `till_char_backward` | `t` `T` | Up to a character (waits for it) |
| `repeat_find` `repeat_find_reverse` | `;` `,` | Repeat the last f/t/F/T |
| `match_pair` | `%` | Matching bracket, or N% |

**Operators**: `delete` (`d`), `change` (`c`), `yank` (`y`),
`indent` (`>`), `dedent` (`<lt>`).

**Text objects** (prefix with `inner_` or `a_`): `word`, `WORD`, `sentence`,
`paragraph`, `double_quote`, `single_quote`, `backtick`, `paren`, `brace`,
`bracket`, `angle`, `tag`. Every name: `inner_word` `a_word` `inner_WORD`
`a_WORD` `inner_sentence` `a_sentence` `inner_paragraph` `a_paragraph`
`inner_double_quote` `a_double_quote` `inner_single_quote` `a_single_quote`
`inner_backtick` `a_backtick` `inner_paren` `a_paren` `inner_brace` `a_brace`
`inner_bracket` `a_bracket` `inner_angle` `a_angle` `inner_tag` `a_tag`.

**Commands**

| Name | Default | What it does |
|------|---------|--------------|
| `insert` `append` | `i` `a` | Insert before / after the cursor |
| `insert_first_non_blank` `append_end` | `I` `A` | Insert at line start / end |
| `insert_line_start` | `gI` | Insert in column 0 |
| `open_below` `open_above` | `o` `O` | Open a line |
| `delete_char` `delete_char_before` | `x` `X` | Delete a character |
| `substitute_char` `substitute_line` | `s` `S` | Change a character / line |
| `change_to_end` `delete_to_end` | `C` `D` | Change / delete to the line end |
| `yank_line` | `Y` | Yank the line |
| `replace_char` | `r` | Replace characters (waits for one) |
| `join_lines` `join_lines_raw` | `J` `gJ` | Join lines |
| `toggle_case` | `~` | Switch case |
| `put_after` `put_before` | `p` `P` | Put |
| `undo` `redo` | `u` `<C-r>` | Undo / redo |
| `repeat` | `.` | Repeat the last change |
| `visual_char` `visual_line` `visual_block` | `v` `V` `<C-v>` | Visual modes |
| `visual_exit` | `<Esc>` (visual) | Leave visual mode |
| `visual_command_line` | `:` (visual) | Ex command over the selection |
| `command_line` | `:` | Command prompt |
| `search_prompt` `search_prompt_backward` | `/` `?` | Search prompt |
| `clear_search` | `<Esc>` | Turn off match highlighting |
| `next_tab` `prev_tab` | `gt` `gT` | Switch tabs |
| `half_page_down` `half_page_up` | `<C-d>` `<C-u>` | Scroll half a page |
| `page_down` `page_up` | `<PageDown>` `<PageUp>` | Scroll a page |
| `insert_exit` | `<Esc>` (insert) | Leave insert mode |
| `insert_newline` | `<CR>` (insert) | New line with indent |
| `insert_backspace` `insert_delete` | `<BS>` `<Del>` (insert) | Delete back / forward |
| `write` `write_force` | | `:w` / `:w!` (from insert mode too) |
| `quit` `quit_force` | | `:q` / `:q!` |
| `quit_all` `quit_all_force` | | `:qa` / `:qa!` |
| `write_quit` `write_all` `write_quit_all` | | `:wq` / `:wa` / `:wqa` |
| `reload` | | `:e` (reload the file) |
| `check_files` | | `:checktime` |

# Keys and commands

The complete reference for every key, mouse action and ex command in Void.
It describes the Nim build (`void`); where the Python build (`void-py`)
differs, a note says so. For workflows and tricks see [tips.md](tips.md);
for the settings named here see [configuration.md](configuration.md).

Void follows Vim. If you know a Vim key, it most likely does the same thing
here: every Vim behaviour Void has is checked against real Vim by the
conformance suite (558 cases). Counts work wherever Vim allows them (`3w`,
`2dd`, `5x`, `d2w`, `3.`).

**Notation** (Vim's): `<C-r>` is Ctrl+R, `<CR>` Enter, `<Esc>` Escape,
`<BS>` Backspace, `<Del>` Delete, `<Space>` the space bar, `<lt>` the `<`
key. `{c}` is any character you type next.

---

## Contents

1. [Cheat sheet](#cheat-sheet)
2. [Global keys](#global-keys)
3. [Modes](#modes)
4. [Normal mode](#normal-mode): moving, searching, editing, operators, text objects, registers, tabs
5. [Visual mode](#visual-mode)
6. [Insert mode](#insert-mode)
7. [Command mode](#command-mode-) and every ex command
8. [Search patterns and substitute](#search-patterns)
9. [Arwen's panel and review mode](#arwens-panel-ctrl-a)
10. [Shell pane](#shell-pane-ctrl-t)
11. [File finder](#file-finder-ctrl-f)
12. [Mouse](#mouse)
13. [Splash screen](#splash-screen)
14. [Prompts Void shows you](#prompts)
15. [Your own keybinds](#your-own-keybinds) and every bindable name

---

## Cheat sheet

```
GLOBAL                                   NORMAL: MOVE
Ctrl-A  Arwen's panel (start / focus)    h j k l      left down up right
Ctrl-/  shell pane (show / focus / hide) w b e        word start, back, end
Ctrl-T  next colour theme
Ctrl-F  file finder (/ = fuzzy)          0 ^ $        line start, first char, end
F9      push-to-talk with Arwen          gg G  5G     first, last, line 5
                                         f{c} t{c}    find / till char; ; , repeat
NORMAL: EDIT                             %            matching bracket
i a I A gI   insert                      Ctrl-D Ctrl-U  half page down / up
o O          open line below / above     * #          word under cursor
x X          delete char / char before   /re ?re n N  regex search
s S C D      substitute / change / del
r{c} ~ J gJ  replace, case, join         VISUAL
p P          put after / before          v V Ctrl-V   char / line / block
u Ctrl-R .   undo, redo, repeat          d y c > <    operate on selection
"a "+ "_     registers, clipboard, void  :            ex on selected lines
gt gT        next / previous tab
                                         REVIEW (Arwen's changes)
OPERATORS (+ motion or text object)      A  accept all     Y  accept this
d c y > <    dw ciw yi( >ip d/foo<CR>    r  reject this    R  reject all
dd cc yy     whole lines                 S  skip           Q  quit (reject rest)

EX                                       TEXT OBJECTS (i = inner, a = around)
:w :q :wq :x :q! :wa :qa :wqa            iw aw iW aW  word / WORD
:e FILE :tabnew FILE :tabc :tabn :tabp   is as ip ap  sentence / paragraph
:%s/a/b/g  :'<,'>s/a/b/gc  :3,7d         i" i' i`     quotes
:recover :discard :reg :messages         i( i{ i[ i<  brackets (also ib iB)
:arwen TEXT  :accept :reject :hunks      it at        HTML/XML tag
:term :config :checktime :saveas FILE
```

---

## Global keys

These work from the editor in every mode that isn't waiting for a
character (`f`, `r`, a prompt).

| Key | Action |
|-----|--------|
| `<C-a>` | Show Arwen's panel and give it the keys, starting her if needed. From her panel: back to the editor. |
| `<C-/>` | Show the shell pane and give it the keys, starting your shell if needed. From the pane: hide it (the shell keeps running). Terminals send it as `<C-_>`, which works too. |
| `<C-t>` | Next colour theme (Nim build); the status line says which. In the shell pane or Arwen's panel it is theirs. `:theme NAME` picks one, `:theme` lists them, `:theme next` / `:theme prev`. |
| `<C-f>` | Show the file finder and give it the keys. From the finder: hide it. |
| `<F9>` | Push-to-talk with Arwen (while she runs; she must be connected). |

Which pane has the keys is shown by its highlighted border; the editor's
cursor is hidden while a pane has them. Only one place has the keys at a
time. While her changes are under review, these keys do nothing (see
[review mode](#review-mode)).

*Python build:* no Arwen, no `<F9>`, no themes; its terminal is still on
`<C-t>` (one command at a time) and `<C-f>` is a folder browser without
fuzzy search.

---

## Modes

| Mode | Enter with | What it is for |
|------|------------|----------------|
| **Normal** | `<Esc>` | Move, operate on text, run commands. |
| **Insert** | `i a o I A O s S c C gI` | Type text. |
| **Visual** | `v` / `V` / `<C-v>` | Select characters / lines / a block, then operate. |
| **Command** | `:` | Ex commands (`:w`, `:%s/a/b/g`, `:3,7d`). |
| **Search** | `/` / `?` | Search forward / backward with a regular expression. |

The current mode is shown in the status bar (bottom left) and in the HUD
(top right).

---

## Normal mode

### Moving

| Key | Action |
|-----|--------|
| `h` `j` `k` `l` | Left, down, up, right |
| Arrows | The same; left/right wrap at line ends |
| `w` `b` `e` | Next word start, previous word start, word end |
| `0` / `<Home>` | Column 0 |
| `^` | First non-blank character |
| `$` / `<End>` | End of the line (stays at the end on `j`/`k`) |
| `gg` / `G` | First / last line; with a count, that line (`5G`, `5gg`) |
| `N%` | N percent through the file (`50%`: the middle) |
| `%` | The bracket matching the one under or after the cursor |
| `f{c}` `F{c}` | Onto the next / previous `{c}` in the line |
| `t{c}` `T{c}` | Just before / after the next / previous `{c}` |
| `;` `,` | Repeat the last `f t F T` / the same in the other direction |
| `<C-d>` `<C-u>` | Half a page down / up |
| `<PageDown>` `<PageUp>` | A page down / up |

### Searching

| Key | Action |
|-----|--------|
| `/pattern<CR>` | Search forward (regular expression, see [patterns](#search-patterns)) |
| `?pattern<CR>` | Search backward |
| `/<CR>` `?<CR>` | Repeat the last pattern forward / backward |
| `n` / `N` | Next match in / against the search direction |
| `*` / `#` | Whole word under the cursor, forward / backward |
| `g*` / `g#` | The same without word boundaries |
| `<Esc>` | Turn off the match highlighting |
| `/find/repl/g` | Void's quick replace-all; `/find/repl/gc` asks at each match |

While you type a pattern, matches are highlighted and the cursor jumps to
the next one (`incsearch`); `<Esc>` puts the cursor back where it was.

### Editing

| Key | Action |
|-----|--------|
| `i` `a` | Insert before / after the cursor |
| `I` `A` | Insert at the first non-blank / the end of the line |
| `gI` | Insert in column 0 |
| `o` `O` | Open a line below / above (keeps the indent) |
| `x` `X` / `<Del>` | Delete the character under / before the cursor |
| `s` `S` | Substitute the character / the whole line |
| `C` `D` | Change / delete to the end of the line |
| `Y` | Yank the line |
| `r{c}` | Replace the character (`3rx`; `r<CR>` splits the line) |
| `J` `gJ` | Join lines with / without adding a space |
| `~` | Switch case and move right |
| `p` `P` | Put after / before (`3p` puts three times) |
| `u` / `<C-r>` | Undo / redo (the cursor returns to where the change was) |
| `.` | Repeat the last change (also visual operations, `ciw`, `d/foo`, typed text) |

Undo is a tree: making a change after an undo starts a new branch and the
old one is kept. Everything from entering insert mode to `<Esc>` is one
undo step.

### Operators

Type an operator, then a motion or a text object: `dw`, `c$`, `y2j`, `>ip`,
`d/foo<CR>`, `ct)`. Type the operator twice to work on whole lines (`dd`,
`cc`, `yy`, `>>`, `<lt><lt>`); a count gives more lines (`3dd`).

| Key | Operator |
|-----|----------|
| `d` | Delete |
| `c` | Change (delete, then insert) |
| `y` | Yank (copy) |
| `>` / `<lt>` | Indent / dedent lines (by `indent_width`) |

### Text objects

After an operator or in visual mode. `i` = inner, `a` = with its
surroundings (for words, the trailing space). A count selects outer levels
(`d2i(` deletes inside the second enclosing parentheses).

| Keys | Object |
|------|--------|
| `iw` `aw` / `iW` `aW` | word / WORD (WORD = anything between spaces) |
| `is` `as` | sentence |
| `ip` `ap` | paragraph |
| `i"` `a"` `i'` `a'` ``i` `` ``a` `` | quoted string (within the line) |
| `i(` `a(` (also `ib` `i)`) | parentheses |
| `i{` `a{` (also `iB` `i}`) | braces |
| `i[` `a[` (also `i]`) | square brackets |
| `i<lt>` `a<lt>` (also `i>`) | angle brackets |
| `it` `at` | XML/HTML tag |

### Registers

Put `"x` before a command to use register `x`: `"ayy`, `"ap`, `"_dd`.

| Register | Holds |
|----------|-------|
| `""` | The last delete or yank (the default) |
| `"a`–`"z` | Yours; `"A`–`"Z` append to them |
| `"0` | The last yank |
| `"1`–`"9` | The last nine multi-line deletes (shifted like Vim) |
| `"-` | The last small (within one line) delete |
| `"_` | Black hole: deletes without saving anything |
| `"+` `"*` | System clipboard / primary selection (needs `wl-copy`, `xclip`, `xsel` or `pbcopy`) |
| `"/` `":` `"%` | Last search, last ex command, file name (read-only) |

The system clipboard is touched only through `"+` / `"*`, unless the
`clipboard` setting says otherwise, and never automatically for files in
`sensitive_paths`. `:reg` lists the registers without reading the system
clipboard.

### Tabs

| Key | Action |
|-----|--------|
| `gt` / `gT` | Next / previous tab |

Open more with `:e FILE`, `:tabnew FILE`, the file finder or the splash.

---

## Visual mode

| Key | Action |
|-----|--------|
| `v` `V` `<C-v>` | Switch the selection kind, or leave if it is the current one |
| Any motion | Extend the selection (`w`, `3j`, `G`, `f,`, `%`...) |
| Text objects | Grow the selection (`viw`, `va(`, `vip`) |
| `d` / `x` | Delete the selection |
| `c` | Change the selection |
| `y` | Yank the selection |
| `>` / `<lt>` | Indent / dedent the selected lines |
| `:` | Ex command on the selected lines (the prompt starts as `:'<,'>`) |
| `<Esc>` | Leave visual mode |

`.` after a visual operation repeats it on the same amount of text from the
cursor.

---

## Insert mode

| Key | Action |
|-----|--------|
| `<Esc>` | Back to normal mode (the cursor steps left, like Vim) |
| Arrows, `<Home>` `<End>` | Move |
| `<PageUp>` `<PageDown>` | Scroll a page |
| `<CR>` | New line, keeping the indent (one level more after a line ending in `:`) |
| `<BS>` | Delete back (a whole indent level inside leading spaces) |
| `<Del>` / `<C-d>` | Delete forward |
| `(` `[` `{` `"` `'` | Also insert the closing pair (`auto_pair`) |

An automatic indent you don't type on is removed when you leave the line.
Pasting into the terminal (bracketed paste) inserts the text as typed text,
in one undo step, without auto-indent or auto-pairs.

---

## Command mode (`:`)

In the prompt: `<BS>` deletes (and cancels when the prompt is empty),
`<Esc>` cancels, `<CR>` runs.

### Files and tabs

| Command | Action |
|---------|--------|
| `:w` | Write (refuses if the file changed on disk since you opened it; `:w!` overwrites) |
| `:w NAME` | Write a copy to NAME (an unnamed buffer takes the name) |
| `:saveas NAME` | Write to NAME and keep editing NAME |
| `:q` / `:q!` | Quit (refuses with unsaved changes) / quit and discard them |
| `:wq` `:x` | Write and quit (`:x` writes only if modified) |
| `:qa` `:wa` `:wqa` (`:xa`) | Quit / write / write and quit, all tabs |
| `:e NAME` | Open a file (or switch to it if open) |
| `:tabnew` / `:tabnew NAME` | New blank tab / new tab with NAME (always a new tab) |
| `:e` / `:e!` | Reload the file / reload and discard changes (undoable) |
| `:tabn` `:tabp` | Next / previous tab |
| `:tabc` / `:tabc!` | Close the tab / close it discarding changes |
| `:checktime` | Check every open file for changes made outside Void |
| `:config` | Open `~/.config/void/config.toml` (created if missing) |

### Lines and ranges

| Command | Action |
|---------|--------|
| `:N` | Go to line N (`:$` last line, `:.+3` three lines down) |
| `:[range]d [x]` | Delete lines (into register x) |
| `:[range]y [x]` | Yank lines |
| `:[range]>` `:[range]<lt>` | Indent / dedent lines |
| `:[range]s/pat/rep/[flags]` | Substitute (see [below](#substitute)) |

**Ranges**: `N`, `.` (the cursor line), `$` (the last), `%` (all), `'<,'>`
(the last visual selection), each with offsets (`.+1`, `$-2`), as `A,B` or
`A;B` (`B` counted from `A`). Without a range a command works on the
cursor line.

### Recovery, history, information

| Command | Action |
|---------|--------|
| `:recover` | Restore unsaved changes left by a crash (one undo step) |
| `:discard` | Delete those leftover changes |
| `:reg` (`:registers`, `:di`) | Show the registers |
| `:messages` (`:mes`) | Show past messages and errors (any key closes the list) |

### Arwen (Nim build)

| Command | Action |
|---------|--------|
| `:arwen` | Show her panel and focus it (starting her if needed) |
| `:arwen TEXT` | Send TEXT to her as if typed in her panel |
| `:arwen model` / `:arwen model NAME` | List her models / switch to NAME (her `/model`); she owns the model, Void stores none |
| `:arwen hide` / `:arwen show` | Hide / show her panel (she keeps running) |
| `:arwen stop` / `:arwen restart` | Stop her / restart her |
| `:arwen ptt` (`listen`, `talk`) | Push-to-talk, like `<F9>` |
| `:arwen voice` | Turn her spoken replies on or off |
| `:arwen wake` | Wake-word listening |
| `:arwen mute` | Stop her speaking now |
| `:accept` / `:reject` | Accept / reject her change at the cursor |
| `:accept!` / `:reject!` | Accept / reject all her waiting changes |
| `:hunks` | List her waiting changes |

`:agent` is another name for `:arwen`.

### Shell pane (Nim build)

| Command | Action |
|---------|--------|
| `:term` | Show the shell pane and focus it |
| `:term hide` | Hide it (the shell keeps running) |
| `:term stop` | End the shell |

---

## Search patterns

Patterns are Python `re` syntax in both builds (`\d`, `\w`, `(a|b)`,
`(?P<name>...)`, `.*?`), plus Vim's:

- `\<` and `\>`: start / end of a word (`\<if\>` matches `if`, not `diff`).
- `\c` / `\C` anywhere in the pattern: ignore / match case for this search.

`ignorecase` and `smartcase` work as in Vim (with both on, a pattern with an
upper-case letter matches case exactly). Matches never cross a line break.
Escape a `/` inside a pattern as `\/`.

### Substitute

`:s/a/b/` changes the first match on the line, `:%s/a/b/g` every match in
the file, `:'<,'>s/a/b/g` every match in the last visual selection.

| Flag | Meaning |
|------|---------|
| `g` | Every match in a line, not just the first |
| `c` | Confirm each: `y` yes, `n` no, `a` all the rest, `q` quit |
| `i` / `I` | Ignore / match case |
| `n` | Only count the matches, change nothing |
| `e` | No error when nothing matches |

Any punctuation can be the delimiter (`:s#/usr#/opt#`). An empty pattern
reuses the last search; a bare `:s` repeats the last substitute.
Replacement: `\1` or `\g<name>` for groups, `\0` the whole match, `\n` a
line break. The whole substitute is one undo step, and `n` afterwards
searches for the pattern.

---

## Arwen's panel (`<C-a>`)

*Nim build only.* Arwen is a local coding agent; her own interactive
program runs in this panel. See [arwen.md](arwen.md) for how she works with
your buffers.

| Key (panel focused) | Action |
|---------------------|--------|
| `<C-a>` | Back to the editor (she keeps running) |
| `<S-PageUp>` `<S-PageDown>` | Scroll her history |
| Mouse wheel over the panel | Scroll her history |
| `<F9>` | Push-to-talk |
| Anything else | Goes to her program, exactly as typed (including `<C-c>` to interrupt her) |

Click inside the panel to focus it, or in the text to go back to the editor.

Ask her to open a file or a new tab, switch tabs, save a tab's file to a path
you name, or show the terminal: while she runs inside Void she has editor
tools for exactly that (see [arwen.md](arwen.md#driving-the-editor)). Her
text edits still wait for your review.

### Review mode

When Arwen proposes changes to a file, the file opens (or comes to the
front), her changes appear in place (old lines struck through and marked
`-`, new lines below them marked `+`), and **the screen locks** until you
decide. The lock waits until the editor is idle: it never interrupts you in
the middle of typing.

| Key | Action |
|-----|--------|
| `A` | Accept all her waiting changes |
| `Y` | Accept the highlighted change, go to the next |
| `r` | Reject the highlighted change, go to the next |
| `R` | Reject all her waiting changes |
| `S` | Skip to the next change (wraps round) |
| `Q` | Close the review, rejecting everything left |
| `<PageUp>` `<PageDown>`, wheel | Scroll to read around the change (doesn't change which one is highlighted) |

The top row shows a button for each key; clicking a button is the same as
pressing it. Any other key just shows the help line; other clicks do
nothing. The lock lifts by itself when nothing is left to decide.

After any rejection Arwen stops and asks you why, and what you want
instead, before she writes code again. If you typed into her panel or the
shell when the review began, letters typed in that burst don't count as
review keys; pause briefly, then press one.

Her changes never touch the buffer until you accept them. Once everything
is decided, Void writes the file if you accepted something and you had no
unsaved changes of your own when she proposed (`[agent] save_accepted`).

---

## Shell pane (`<C-/>`)

*Nim build:* your login shell (`$SHELL`) in a real terminal under the text:
colours, full-screen programs (`htop`, `less`, `git log`), job control.

| Key (pane focused) | Action |
|--------------------|--------|
| `<C-/>` | Hide the pane, back to the editor (the shell keeps running) |
| `<S-PageUp>` `<S-PageDown>` | Scroll its history |
| Mouse wheel over the pane | Scroll its history |
| Anything else | Goes to the shell (including `<C-a>`, `<C-t>`, `<C-c>`, `<C-d>`) |

`exit` ends the shell and closes the pane. The shell gets no buffer text
and no agent socket, and its output is kept in memory only. If the window
gets too short to show the pane, the editor takes the keys back.

*Python build:* one command at a time; `<Esc>` back to the editor, `<CR>`
runs, `<Up>`/`<Down>` command history, `<C-n>`/`<C-p>` scroll the output.
`cd` is handled by Void; other commands are stopped after
`subprocess_timeout` seconds.

---

## File finder (`<C-f>`)

| Key (finder focused) | Action |
|----------------------|--------|
| `j` `k` / arrows | Move the selection |
| `<PageUp>` `<PageDown>` | Jump a page |
| `<CR>` | Open the file in a tab, or enter the folder |
| `h` / `<Left>` | Up one folder |
| `.` | Show / hide dotfiles |
| `r` | Re-read the folder |
| `/` | Fuzzy-find any file under this folder (Nim build) |
| `<Esc>` | Back to the editor (or end the query) |
| `<C-f>` | Hide the finder |

While querying: type to filter (best match first), `<BS>` deletes, `<CR>`
opens the best hit, `<Esc>` ends the query. Big and generated folders
(`.git`, `node_modules`, `.venv`, `target`, `build`...) are skipped; at most
100 000 files are listed. The listing lives in memory only.

---

## Mouse

*Nim build.* Void turns on mouse reporting in the terminal.

| Action | Where | Effect |
|--------|-------|--------|
| Click | Text | Put the cursor there (normal and insert mode) |
| Click | Arwen's panel / shell pane / finder | Focus it |
| Wheel | Text | Scroll three lines (the cursor moves only if it would leave the screen) |
| Wheel | Arwen's panel / shell pane | Scroll its history |
| Wheel | Finder | Move the selection |
| Click | Review buttons (top row) | Same as the key on the button |

To select text with the terminal's own selection (to copy it outside Void),
hold `Shift` while dragging; most terminals bypass mouse reporting then.

---

## Splash screen

Shown when Void starts without a file.

| Key | Action |
|-----|--------|
| `1`–`9` | Open that recent file |
| `<CR>` / `<Space>` / `<Esc>` | Empty buffer |
| `q` | Quit |
| `<C-f>` | File finder |
| Any other key | Close the splash and handle the key in the editor (`:` opens the prompt) |

*Python build:* other keys are ignored.

---

## Prompts

| Prompt | Keys |
|--------|------|
| A file changed on disk while you have unsaved changes | `l` load the file (your version stays one `u` away), `k` keep yours |
| `:s///c` confirm | `y` yes, `n` no, `a` all the rest, `q` quit |
| A list (`:messages`, `:reg`, `:hunks`) | Any key closes it |

---

## Your own keybinds

In `~/.config/void/config.toml` (`:config` opens it). Both builds read the
same file.

```toml
[keys.normal]
"<C-s>"    = "command:write"
"H"        = "motion:line_first_non_blank"
"L"        = "motion:line_end"
"<Space>w" = "ex:w"                 # any ex command
"Q"        = "nop"                  # unbind

[keys.visual]
"<C-s>" = "command:write"

[keys.insert]
"jk"    = "command:insert_exit"     # multi-key insert mappings work
"<C-s>" = "command:write"
```

Values are `kind:name`:

- `motion:NAME`: moves; after an operator it is that operator's range.
- `operator:NAME`: waits for a motion or text object (normal and visual only).
- `command:NAME`: an editor command.
- `textobject:inner_NAME` / `textobject:a_NAME`: in operator-pending and
  visual mode, whichever table you put it in.
- `ex:COMMAND`: runs `:COMMAND` (in visual mode over the selected lines).
- `nop`: removes the binding.

Problems (an unknown name, a bad key) are listed at start-up and kept in
`:messages`; the rest of your bindings still apply. Binding a key that
starts longer bindings (binding `g` when `gg` exists) hides the longer ones.
In insert mode the first key of a mapping like `jk` is typed as usual and
taken back if the mapping completes.

`<C-a>`, `<C-t>`, `<C-f>` and `<F9>` are handled before your keybinds and
can't be rebound yet.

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

**Operators**: `delete` (`d`), `change` (`c`), `yank` (`y`), `indent` (`>`),
`dedent` (`<lt>`).

**Text objects** (prefix with `inner_` or `a_`): `word`, `WORD`, `sentence`,
`paragraph`, `double_quote`, `single_quote`, `backtick`, `paren`, `brace`,
`bracket`, `angle`, `tag`.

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

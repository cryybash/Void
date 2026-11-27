# Void — Keybind Reference

---

## Modes

Void operates in three primary modes, plus several focus contexts.

| Mode | Description |
|------|-------------|
| **Normal** | Default mode. Navigate, delete, yank, search, and issue commands. |
| **Insert** | Text entry mode. Characters are inserted at the cursor. |
| **Command** | Entered with `:` from Normal mode. Execute editor commands. |

Focus contexts (overlay onto the current mode):

| Context | Toggle | Description |
|---------|--------|-------------|
| **Terminal** | `Ctrl+T` | Embedded shell panel at the bottom of the editor. |
| **File Finder** | `Ctrl+F` | Side panel for browsing and opening files. |

---

## Splash Screen

These binds are active on the startup splash screen before any file is open.

| Key | Action |
|-----|--------|
| `1`–`9` | Open the corresponding recent file |
| `Enter` or `Space` | Open an empty buffer |
| `Escape` | Open an empty buffer |
| `q` | Quit Void |
| `Ctrl+F` | Open the file finder |
| `:` | Enter command mode |
| Any key (during animation) | Skip the matrix rain animation |

---

## Normal Mode

### Cursor Movement

| Key | Action |
|-----|--------|
| `h` | Move left one character |
| `l` | Move right one character |
| `j` | Move down one line |
| `k` | Move up one line |
| `w` | Jump to the start of the next word |
| `b` | Jump to the start of the previous word |
| `e` | Jump to the end of the word |
| `0` | Move to the start of the line |
| `$` | Move to the end of the line |
| `^` | Move to the first non-whitespace character of the line |
| `gg` | Jump to the first line of the file (`5gg`: line 5) |
| `G` | Jump to the last line of the file (`5G`: line 5) |
| `Arrow Keys` | Move in the corresponding direction (also wraps across lines) |
| `Home` / `End` | Start / end of the line |
| `PageUp` / `PageDown` | Move by a screenful |

**Counts:** type a number before a motion or command to repeat it: `3j`, `2w`, `4x`, `3dd`.

### Scrolling

| Key | Action |
|-----|--------|
| `Ctrl+D` | Scroll down half a page (cursor moves with it) |
| `Ctrl+U` | Scroll up half a page (cursor moves with it) |

### Editing Actions

| Key | Action |
|-----|--------|
| `i` | Enter Insert mode at the cursor |
| `o` | Open a new line below the cursor and enter Insert mode |
| `O` | Open a new line above the cursor and enter Insert mode |
| `x` | Delete the character under the cursor |
| `p` | Paste after the cursor (after the current line for whole lines) |
| `P` | Paste before the cursor (before the current line for whole lines) |
| `u` | Undo the last change |
| `Ctrl+R` | Redo the last undone change |
| `.` | Repeat the last change (`3.` repeats it with a count of 3) |

### Operators

An operator waits for a motion and acts on the text it moves over. Any motion
above works, with counts: `d3w`, `2dd`, `cj`, `y$`, `>G`. Typing the operator
twice acts on whole lines (`dd`, `yy`, `cc`, `>>`, `<<`).

| Operator | Action |
|----------|--------|
| `d` | Delete (`dd` line, `dw` word, `d$` to end of line, `dG` to end of file...) |
| `y` | Yank (copy) (`yy` line, `yw` word...) |
| `c` | Change: delete, then Insert mode (`cw` keeps the space after the word, as in Vim) |
| `>` | Indent lines (`>>` current line) |
| `<` | Dedent lines (`<<` current line) |

After a whole-line delete the cursor goes to the first non-blank character of
the line it lands on.

### Search and Replace

| Key | Action |
|-----|--------|
| `/` | Open the search prompt |
| `n` | Jump to the next search match |
| `N` | Jump to the previous search match |
| `Escape` | Clear search highlights and reset search state |

**Search prompt syntax:**

| Pattern | Action |
|---------|--------|
| `/query` | Find all occurrences of "query" |
| `/find/replace/g` | Replace all occurrences of "find" with "replace" |
| `/find/replace/gc` | Replace with confirmation — prompts at each match |

**Confirmation prompt keys** (when using `/find/replace/gc`):

| Key | Action |
|-----|--------|
| `y` | Replace this match and move to the next |
| `n` | Skip this match and move to the next |
| `a` | Replace all remaining matches at once |
| `q` | Quit the replace operation |

### Tab Navigation

| Key | Action |
|-----|--------|
| `gt` | Switch to the next tab |
| `gT` | Switch to the previous tab |

### Command Mode

| Key | Action |
|-----|--------|
| `:` | Enter command mode |

**Available commands:**

| Command | Action |
|---------|--------|
| `:w` | Save the current file |
| `:wa` | Save every modified tab |
| `:q` / `:qa` | Quit (refuses if any tab has unsaved changes) |
| `:q!` / `:qa!` | Quit without saving |
| `:wq` | Save and quit (refuses if other tabs have unsaved changes) |
| `:x` | Like `:wq`, but only writes if there are changes |
| `:wqa` / `:xa` | Save every modified tab and quit |
| `:e <filepath>` | Open a file in a new tab (or switch to it if already open) |
| `:tabnew <filepath>` | Open a file in a new tab |
| `:saveas <filepath>` | Save under a new name |
| `:tabn` / `:tabnext` | Switch to the next tab |
| `:tabp` / `:tabprev` | Switch to the previous tab |
| `:tabc` / `:tabclose` | Close the current tab (`:tabc!` discards its changes) |
| `:messages` | Show recent messages and errors |
| `:config` | Generate a default config in a new tab |

**Inside the command/search prompt:**

| Key | Action |
|-----|--------|
| `Enter` | Execute the command / confirm the search |
| `Backspace` | Delete the last character (cancels if empty) |
| `Escape` | Cancel and return to Normal mode |

### Global Toggles

| Key | Action |
|-----|--------|
| `Ctrl+T` | Toggle the inline terminal (and focus it) |
| `Ctrl+F` | Toggle the file finder panel (and focus it) |

---

## Visual Mode

| Key | Action |
|-----|--------|
| `v` | Select characters |
| `V` | Select whole lines |
| `Ctrl+V` | Select a block (rectangle) |
| Any motion | Extend the selection (`w`, `3j`, `G`, `gg`, `$`...) |
| `d` / `x` | Delete the selection |
| `y` | Yank the selection |
| `c` | Change the selection (delete, then Insert mode) |
| `>` / `<` | Indent / dedent the selected lines |
| `v` / `V` / `Ctrl+V` | Switch selection kind, or leave if it's the current one |
| `Escape` | Leave Visual mode |

---

## Insert Mode

| Key | Action |
|-----|--------|
| `Escape` | Return to Normal mode |
| `Arrow Keys` | Move the cursor |
| `Enter` | Split the line at the cursor with auto-indentation |
| `Backspace` | Delete the character before the cursor (joins lines at col 0) |
| `Delete` / `Ctrl+D` | Delete the character under the cursor |
| `(`, `[`, `{`, `"`, `"` | Auto-insert the matching closing pair |
| Any printable key | Insert the character at the cursor |

**Auto-indentation behavior:**

- New lines inherit the indentation level of the line above.
- If the previous line ends with `:` (Python block), an extra 4-space indent is added.

---

## Terminal Panel

When the terminal panel is focused (toggled with `Ctrl+T`):

| Key | Action |
|-----|--------|
| `Escape` | Return focus to the editor |
| `Enter` | Execute the current command |
| `Backspace` | Delete the last character of the input |
| `Up Arrow` | Navigate to the previous command in history |
| `Down Arrow` | Navigate to the next command in history |
| `Ctrl+N` | Scroll terminal output down |
| `Ctrl+P` | Scroll terminal output up |
| Any printable key | Append to the command input |

**Built-in terminal behavior:**

- `cd <path>` is handled natively to change the working directory.
- All other commands run via the system shell with a 10-second timeout.

---

## File Finder Panel

When the file finder panel is focused (toggled with `Ctrl+F`):

| Key | Action |
|-----|--------|
| `Escape` | Return focus to the editor |
| `j` / `Down Arrow` | Move selection down |
| `k` / `Up Arrow` | Move selection up |
| `Enter` | Open the selected file in a new tab, or navigate into a directory |
| `.` | Toggle visibility of hidden files (dotfiles) |
| `h` | Go back a directory |
| `r` | Refresh file finder |

---

## Quick Reference Card

```
NORMAL                          INSERT
h j k l .... move cursor        Esc ........ back to Normal
w b e ...... word jump          Enter ...... new line (auto-indent)
0 $ ^ ...... line start/end     Backspace .. delete behind
gg / G ..... file top/bottom    ([{"" ...... auto-pair
Ctrl+D/U ... half-page scroll
                                TERMINAL (Ctrl+T)
i .......... enter Insert       Esc ........ back to editor
o / O ...... open line below/   Enter ...... run command
             above              Up/Down .... command history
x .......... delete char        Ctrl+N/P ... scroll output
d y c > < .. operator + motion
dd yy cc ... whole line         FILE FINDER (Ctrl+F)
3j 2dw ..... counts             j/k ........ navigate
. .......... repeat last change Enter ...... open / navigate
p / P ...... paste after/before h .......... go back a directory
u .......... undo               r .......... refresh file finder
Ctrl+R ..... redo              `.`.......... reveal hidden files
/ .......... search             COMMAND MODE (:)
n / N ...... next/prev match    :w  :q  :wq  :q!  :wa  :qa
gt / gT .... next/prev tab      :e  :tabnew  :tabn  :tabp
v V Ctrl+V . visual modes       :saveas  :messages  :config
```

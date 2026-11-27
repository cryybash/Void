<p align="center">
  <pre align="center">
██╗   ██╗ ██████╗ ██╗██████╗ 
██║   ██║██╔═══██╗██║██╔══██╗
██║   ██║██║   ██║██║██║  ██║
╚██╗ ██╔╝██║   ██║██║██║  ██║
 ╚████╔╝ ╚██████╔╝██║██████╔╝
  ╚═══╝   ╚═════╝ ╚═╝╚═════╝ 
  </pre>
  <em>A terminal text editor that refuses to pick a side.</em>
</p>

---


## What is Void?

Void is a terminal-native text editor built from scratch in Python with the curses library. Although inspired by Vim/Neovim, it does not aim to clone them. It shares a baseline with other terminal editors, that is necessary for a good user experience. After a baseline of a standard feature implementation, It WILL grow into it's own unique identity.

![Void Demo](assets/BLACKVOID.gif)

I have Vim motions as the current foundation of movement because I believe that language of movement is simply the fastest way to navigate and manipulate text. There are many features in both IDE's and terminal editors I plan to inherit because some things shouldn't change.

Tabbed editing. An embedded terminal. A file finder panel. Visual selection. Syntax highlighting. Find and replace with confirmation workflows. Auto-pairing. Auto-indentation. Undo history. A floating HUD and Custom configuration file. All of it running inside your terminal, all of it driven by the keyboard, and all of it just the beginning.

## Current State

**Void is a work in progress.** It has rough edges, I am VERY new to shipping any type of software let alone a tool of this scope. There are still plenty of missing features and things will or may break and my ideas aren't all concrete, but that's what it's all about. I want this to be something that it's users find truly useful, but I can't get there without going through the tribulations. This is an actively evolving project, not a polished release BY ANY MEANS. Things will be subject to change, improvement and outright being thrown out.

That being said -- it works. You can open files, edit them, save them, search through them, select and manipulate text visually, manage tabs, run shell commands, and navigate your filesystem without ever leaving the terminal or reaching for a mouse.

## Features

- **Vim motions** — `h` `j` `k` `l`, `w` `b` `e`, `gg` `G`, `f` `t` `;` `,`, `%`, `*` `#`, and more; every Vim behaviour is checked against real Vim
- **Operators and text objects** — `d` `c` `y` `>` `<` with any motion or text object (`ciw`, `da"`, `yi(`, `>ip`, `dit`, `d/foo`), counts, and `.` to repeat
- **Registers and clipboard** — `"a`–`"z`, numbered and small-delete registers, `"_`, and the system clipboard through `"+` / `"*` (off unless you ask)
- **Modal editing** — Normal, Insert, Visual, and Command modes
- **Visual mode** — Character (`v`), Line (`V`), and Block (`Ctrl+V`) selection with delete, yank, change, and indent operations
- **Tabbed buffers** — Open multiple files, switch between them with `gt`/`gT` or `:tabn`/`:tabp`
- **Integrated terminal** — Toggle an inline shell panel with `Ctrl+T`, run commands without leaving the editor
- **File finder** — Browse and open files from a side panel with `Ctrl+F`
- **Search and replace** — regex `/` and `?` with incremental highlighting, `ignorecase`/`smartcase`, `:s/pat/rep/gc` with ranges (`:%s`, `:'<,'>s`, `:3,7s`), and the quick `/find/replace/g` form
- **Crash recovery** — unsaved edits are journaled; after a crash `:recover` brings them back
- **Files changed outside Void** — detected and reloaded (undoable), or you're asked if you changed them too
- **Your own keybinds** — `[keys.normal]` etc. in `config.toml`, including `ex:` commands and insert mappings like `jk`
- **Syntax highlighting** — Token-based highlighting for Python, C++, C, Rust and JavaScript (more languages to come)
- **Auto-indentation** — Smart indent that respects Python block structures
- **Auto-pairing** — Brackets, braces, parentheses, and quotes auto-close in Insert mode
- **Undo/Redo** — Undo tree with `u` and `Ctrl+R`; optional undo history that survives restarts
- **Bracket matching** — Highlights the matching bracket or quote under the cursor
- **Indent guides** — Vertical guides drawn through indentation levels, with active block highlighting
- **Cursor line highlighting** — Visual emphasis on the current line
- **Floating HUD** — Mode indicator, filetype, clock, and session timer in a top-right overlay
- **Horizontal scrolling** — Smooth margin-based scrolling for long lines
- **Splash screen** — Animated matrix rain startup with recent file access and keybind hints
- **Recent files** — Tracks and surfaces your recently opened files on launch
- **Custom Config** -- Generate default .toml config file with `:config` 
- **Private by design** — no telemetry, no network calls; everything Void keeps about you lives owner-only in `$XDG_STATE_HOME/void/`, and files like `.env` or keys are never copied anywhere automatically (`sensitive_paths`)

![Editor Screenshot](assets/VOID11.png)

![Editor Screenshot](assets/VOID5.png)

## Installation

### Requirements

- Python 3.11+ (uv installs this automatically)
- A terminal emulator with color support


### From source
```bash
git clone https://github.com/cryybash/Void.git
cd Void
```


Then install with any of:
```bash
uv tool install .     # recommended
pipx install .        # alternative
pip install .         # if you don't have uv or pipx
```



### Usage
```bash
void               # Open with splash screen 
void myfile.py     # Open specific file type/extension 
```



## Keybinds

A full keybind reference is available in [`keybinds.md`](void/config/keybinds.md).
What changed since v0.2.0 (bug fixes, the new architecture, new keys) is in [`CHANGELOG.md`](CHANGELOG.md).

**Quick overview:**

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
/ ? ........ search (regex)     COMMAND MODE (:)
n / N ...... next/prev match    :w  :q  :wq  :q!  :wa  :qa
* # ........ word under cursor  :e  :e!  :tabnew  :tabn  :tabp
f t ; , .... find char          :%s/a/b/g  :'<,'>s  :3,7d
ciw da" yi( text objects        :recover  :reg  :checktime
"ayy "+p ... registers          :saveas  :messages  :config
gt / gT .... next/prev tab
v V Ctrl+V . visual modes
```

## Project Structure

```
Void/
├── void/
│   ├── app.py           Entry point: curses setup, layout, drawing, main loop
│   ├── __main__.py      `python -m void` (and `--headless-test` for conformance files)
│   ├── headless.py      Run keys against the editor without a terminal (tests, bench)
│   ├── config/
│   │   ├── keys.py      Named constants (keycodes, defaults, config values)
│   │   ├── settings.py  TOML config loading and defaults
│   │   ├── colors.py    Colour pair constants
│   │   └── keybinds.md  Keybind reference
│   ├── core/
│   │   ├── document.py  Text, path, file format; edits as changesets; undo tree; anchors
│   │   ├── view.py      Cursor, selection and scroll of one window onto a document
│   │   ├── fileio.py    Loading and atomic saving that keep line endings and encoding
│   │   ├── textwidth.py Display width of tabs, wide and combining characters
│   │   ├── recent.py    Recently opened files
│   │   ├── state.py     Private state directory (owner-only files), sensitive paths
│   │   ├── clipboard.py System clipboard tools ("+ and "* registers), OSC 52
│   │   ├── swap.py      Crash-recovery journal and :recover
│   │   └── undofile.py  Undo history kept across sessions (opt-in)
│   ├── edit/
│   │   ├── motions.py   Motions (h j k l w b e 0 ^ $ G gg f t % n N * ...) as pure functions
│   │   ├── textobjects.py Text objects (iw aw is ip i" i( it ...), ported from Vim
│   │   └── operators.py Operators (d y c > <), put and registers
│   ├── modes/
│   │   ├── editor.py    The Editor: tabs, modes, registers, counts, "." repeat, ex commands
│   │   ├── keymap.py    Key sequences -> actions, one layer per mode
│   │   ├── excmd.py     Ex command ranges (:3,7  :%  :'<,'>  :.+2)
│   │   └── search.py    Regex search, :s, confirm-replace
│   ├── ui/
│   │   ├── display.py   Line drawing, gutter, status bar
│   │   ├── syntax.py    Language detection and a stateful lexer (multi-line strings/comments)
│   │   ├── screen.py    Curses screen and an in-memory screen for tests
│   │   ├── eventloop.py Sleeps until input, command output, a timer or a wake-up
│   │   ├── input.py     Key reading, bracketed paste
│   │   ├── messages.py  Status-line messages and :messages history
│   │   ├── splash.py    Animated splash screen
│   │   └── aesthetics.py Floating HUD widget (mode label, clock, time-elapsed and filetype)
│   └── features/
│       ├── terminal.py  Inline terminal panel (subprocess, history, draw)
│       └── file_finder.py File browser panel
├── tests/               pytest suite and conformance cases
├── bench/               Benchmark scripts
├── spike/               Nim prototypes for the rewrite (rope, terminal layer) and their report
├── tools/agent_eval/    Test harness for the local AI agent (dev tool, not installed)
└── assets/
    └── ...              Logo images and demo GIF
```

## The Road Ahead

I believe there is a space "in-between" among text editors and IDE's, a space where my eyes are set. On one end, you have Vim/Neovim — fast, endlessly configurable, but quite minimal by design. On the other, you have full blown Dev environments(IDE's) that are rich with features, visually intuitive, but with heavy and inefficient mouse-driven workflows. I imagine Void filling a gap most would say does not exist, a gap in-between that takes the best from both worlds while not paying the consequences. I want to see how far you can really go with something like this. I want to push the boundaries of this space, why? Because I love a good, elegant tool, but most importantly...why not?


A few long term goals include rewriting performance critical parts in a systems language as the project grows. It will have broader language support, plugin architecture, user configuration files. It will also have features that have traditionally been reserved for heavyweight editors, but most excitingly, features you would not expect in a terminal based tool.

This is just the beginning of a project I am already deeply fond of :p 

v0.3.0b1 (beta): Vim fundamentals, crash recovery, regex search and user keybinds are in. The Nim prototype of the new buffer core is done and beats Vim on every buffer benchmark we run (opening a 100 MB file, memory, edit/undo/redo, replace-all, search; see [`spike/REPORT.md`](spike/REPORT.md)), so the real Nim core is being built next (see [`CHANGELOG.md`](CHANGELOG.md)).

---

<p align="center">
  <sub>Built from scratch. No dependencies. No compromises. Just the terminal.</sub>
</p>

## License

Void is licensed under the [Apache License v2.0](LICENSE.txt).

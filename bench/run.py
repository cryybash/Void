#!/usr/bin/env python3
"""Benchmark Void against Vim on the same machine.

Usage:
    python bench/run.py                 # default sizes, writes bench/results/<date>-<label>.md
    python bench/run.py --label nim-p5  # tag a run
    python bench/run.py --huge          # also a 1 GB file (slow, needs ~3 GB free RAM)

What is measured (see the plan's "as fast as Vim" targets):
  1. open + quit, small file and 100 MB file   -- wall time in a pty, both editors
  2. peak RSS for the 100 MB (and 1 GB) open    -- os.wait4 rusage, both editors
  3. per-keystroke cost in a 1M-line buffer     -- Void: key handling + frame build
                                                   (no terminal I/O); Vim: not
                                                   comparable, reported as n/a
  4. N single-char edits, N undos, N redos      -- each edit its own undo step
  5. :%s/foo/bar/g over 1M lines               -- Vim timed with reltime() inside vim -es
  6. literal search count over 1M lines        -- Vim: :%s/x//gn

Generated data lives in bench/.data (git-ignored). Results are Markdown tables
meant to be committed so later phases can be compared against this baseline.
"""

import argparse
import datetime
import os
import platform
import pty
import select
import shutil
import statistics
import subprocess
import sys
import tempfile
import time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
DATA = os.path.join(ROOT, "bench", ".data")
RESULTS = os.path.join(ROOT, "bench", "results")
LINE = "line {:07d} foo bar baz lorem ipsum dolor sit amet\n"  # ~50 bytes


# ---------------------------------------------------------------- data

def make_file(name, n_lines):
    os.makedirs(DATA, exist_ok=True)
    path = os.path.join(DATA, name)
    if not os.path.exists(path):
        with open(path, "w") as f:
            for i in range(n_lines):
                f.write(LINE.format(i))
    return path


def lines_for_bytes(n_bytes):
    return n_bytes // len(LINE.format(0))


# ---------------------------------------------------------------- pty runs

def _pty_open_quit(cmd, env, quit_keys):
    """Spawn cmd in a pty, send quit keys once it has drawn, return (seconds, maxrss_kb)."""
    pid, master = pty.fork()
    if pid == 0:
        os.execvpe(cmd[0], cmd, env)
    start = time.perf_counter()
    sent = False
    seen = 0
    status = None
    rusage = None
    while True:
        ready, _, _ = select.select([master], [], [], 0.01)
        if ready:
            try:
                chunk = os.read(master, 65536)
            except OSError:
                chunk = b""
            seen += len(chunk)
        if not sent and seen > 0:
            os.write(master, quit_keys)
            sent = True
        wpid, status, rusage = os.wait4(pid, os.WNOHANG)
        if wpid == pid:
            break
        if time.perf_counter() - start > 300:
            os.kill(pid, 9)
            raise RuntimeError(f"timeout: {cmd}")
    elapsed = time.perf_counter() - start
    os.close(master)
    return elapsed, rusage.ru_maxrss


def open_quit(editor, path, repeat):
    home = tempfile.mkdtemp(prefix="void-bench-home-")
    env = dict(os.environ, HOME=home, TERM="xterm-256color", ESCDELAY="25",
               LINES="24", COLUMNS="80")
    if editor == "void":
        cmd = [sys.executable, "-m", "void", path]
        env["PYTHONPATH"] = ROOT
    else:
        cmd = ["vim", "-u", "NONE", "-i", "NONE", "-n", path]
    times, rss = [], []
    for _ in range(repeat):
        t, m = _pty_open_quit(cmd, env, b":q!\r")
        times.append(t)
        rss.append(m)
    shutil.rmtree(home, ignore_errors=True)
    return statistics.median(times), max(rss)


# ---------------------------------------------------------------- vim -es timings

def vim_timed(path, setup, body):
    """Run `body` (Ex commands) inside vim -es on path; return seconds measured by reltime()."""
    out = tempfile.NamedTemporaryFile(delete=False, suffix=".txt")
    out.close()
    cmd = ["vim", "-u", "NONE", "-i", "NONE", "-n", "-es"]
    for c in setup:
        cmd += ["-c", c]
    cmd += ["-c", "let g:t = reltime()"]
    for c in body:
        cmd += ["-c", c]
    cmd += ["-c", f"call writefile([reltimefloat(reltime(g:t))], '{out.name}')", "-c", "qa!", path]
    subprocess.run(cmd, check=False, stdin=subprocess.DEVNULL,
                   stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    with open(out.name) as f:
        value = float(f.read().strip())
    os.unlink(out.name)
    return value


# ---------------------------------------------------------------- void headless timings

def void_buffer(path):
    with open(path) as f:
        return f.read().splitlines()


def void_session(lines, row=0):
    """An Editor with one tab around the given lines."""
    from void.headless import make_editor

    return make_editor(lines, row, 0, filename="bench.txt")


def void_keys(ed, keys, draw=False):
    """Feed keys; returns total seconds. Optionally build a frame after each key."""
    import contextlib
    import io

    from void.app import draw_editor
    from void.headless import FakeScreen, _patched_curses, parse_keys
    from void.ui import messages

    messages.reset()
    keys = parse_keys(keys)
    screen = FakeScreen([])
    start = time.perf_counter()
    with _patched_curses(), contextlib.redirect_stdout(io.StringIO()):
        for k in keys:
            ed.handle_key(k)
            if draw:
                draw_editor(screen, ed, ed.terminal, ed.finder, 80)
    return time.perf_counter() - start


# ---------------------------------------------------------------- report

def fmt(seconds):
    if seconds is None:
        return "n/a"
    if seconds < 1e-3:
        return f"{seconds * 1e6:.1f} µs"
    if seconds < 1:
        return f"{seconds * 1e3:.1f} ms"
    return f"{seconds:.2f} s"


def fmt_kb(kb):
    return "n/a" if kb is None else f"{kb / 1024:.0f} MB"


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--label", default="python-baseline")
    ap.add_argument("--huge", action="store_true", help="also run a 1 GB file")
    ap.add_argument("--edits", type=int, default=200, help="N for the edit/undo/redo benchmark")
    args = ap.parse_args()

    if not shutil.which("vim"):
        sys.exit("vim not found; it is the comparison baseline")
    os.environ["HOME"] = tempfile.mkdtemp(prefix="void-bench-home-")  # before importing void
    sys.path.insert(0, ROOT)

    small = make_file("small.txt", 100)
    million = make_file("1m_lines.txt", 1_000_000)
    big = make_file("100mb.txt", lines_for_bytes(100 * 1024 * 1024))
    files = [("100 MB", big)]
    if args.huge:
        files.append(("1 GB", make_file("1gb.txt", lines_for_bytes(1024 * 1024 * 1024))))

    rows = []

    def add(name, void_v, vim_v, unit="time"):
        f = fmt if unit == "time" else fmt_kb
        ratio = ""
        if void_v and vim_v:
            ratio = f"{void_v / vim_v:.1f}×"
        rows.append((name, f(void_v), f(vim_v), ratio))
        print(f"  {name}: void={f(void_v)} vim={f(vim_v)} {ratio}", flush=True)

    print("1-2. open + quit")
    v_t, _ = open_quit("void", small, 10)
    m_t, _ = open_quit("vim", small, 10)
    add("open + quit, 100-line file (median of 10)", v_t, m_t)
    for label, path in files:
        v_t, v_m = open_quit("void", path, 3)
        m_t, m_m = open_quit("vim", path, 3)
        add(f"open + quit, {label} file (median of 3)", v_t, m_t)
        add(f"peak RSS, {label} file", v_m, m_m, unit="kb")

    print("3. per-keystroke cost, 1M-line buffer")
    buf = void_buffer(million)
    sess = void_session(buf, row=500_000)
    void_keys(sess, "i")
    void_keys(sess, "x" * 20, draw=True)    # warm up: the first frame pays one-time costs
    n = 200
    per_key = void_keys(sess, "x" * n, draw=True) / n
    add("keystroke in insert mode + frame build, 1M lines (after 20 warm-up keys)",
        per_key, None)

    reps = 5
    med = statistics.median

    print(f"4. {args.edits} edits / undos / redos, 1M-line buffer (median of {reps})")
    n = args.edits
    t_edit, t_all = [], []
    for _ in range(reps):
        sess = void_session(void_buffer(million), row=500_000)
        e = void_keys(sess, "ix<Esc>" * n)
        t_edit.append(e)
        t_all.append(e + void_keys(sess, "u" * n) + void_keys(sess, "<C-r>" * n))
    setup = ["set undolevels=100000", "500000"]
    edits = f'for i in range({n}) | exe "normal! ix\\<Esc>" | let &ul = &ul | endfor'
    vim_edit = med(vim_timed(million, setup, [edits]) for _ in range(reps))
    vim_all = med(vim_timed(million, setup, [edits, f"for i in range({n}) | silent undo | endfor",
                                             f"for i in range({n}) | silent redo | endfor"])
                  for _ in range(reps))
    add(f"{n} single-char edits (each its own undo step), median of {reps}", med(t_edit), vim_edit)
    add(f"{n} edits + {n} undos + {n} redos, median of {reps}", med(t_all), vim_all)

    print(f"5. :%s/foo/bar/g over 1M lines (median of {reps})")
    t_rep = []
    for _ in range(reps):
        sess = void_session(void_buffer(million))
        t_rep.append(void_keys(sess, "/foo/bar/g<CR>"))
    vim_rep = med(vim_timed(million, [], ["silent %s/foo/bar/g"]) for _ in range(reps))
    add(f"replace all `foo`→`bar`, 1M lines, median of {reps}", med(t_rep), vim_rep)

    print(f"6. search over 1M lines (median of {reps})")
    from void.core.document import Document
    from void.modes.search import SearchState

    doc = Document(buf)
    t_find, t_regex = [], []
    for _ in range(reps):
        start = time.perf_counter()
        SearchState().find_all(doc, "ipsum")
        t_find.append(time.perf_counter() - start)
        start = time.perf_counter()
        SearchState().find_all(doc, r"\bip\w+m\b")
        t_regex.append(time.perf_counter() - start)
    vim_find = med(vim_timed(million, [], ["silent %s/ipsum//gn"]) for _ in range(reps))
    vim_regex = med(vim_timed(million, [], [r"silent %s/\<ip\w\+m\>//gn"]) for _ in range(reps))
    add(f"find all `ipsum`, 1M lines, median of {reps}", med(t_find), vim_find)
    add(f"find all regex `\\bip\\w+m\\b`, 1M lines, median of {reps}", med(t_regex), vim_regex)

    date = datetime.date.today().isoformat()
    os.makedirs(RESULTS, exist_ok=True)
    out = os.path.join(RESULTS, f"{date}-{args.label}.md")
    vim_ver = subprocess.run(["vim", "--version"], capture_output=True, text=True).stdout.splitlines()[0]
    with open(out, "w") as f:
        f.write(f"# Benchmark: {args.label} ({date})\n\n")
        f.write(f"- Machine: {platform.machine()}, {os.cpu_count()} CPUs, {platform.system()} {platform.release()}\n")
        f.write(f"- Python: {platform.python_version()}; {vim_ver}\n")
        f.write("- Vim runs with `-u NONE -i NONE -n` (no config, no viminfo, no swap file).\n")
        f.write("- Void edit/search timings run in-process through the headless driver "
                "(key handling + buffer work, no terminal output). Vim's are measured with "
                "`reltime()` inside `vim -es`.\n\n")
        f.write("| Benchmark | Void | Vim | Void ÷ Vim |\n|---|---|---|---|\n")
        for name, a, b, r in rows:
            f.write(f"| {name} | {a} | {b} | {r} |\n")
    print(f"\nwrote {out}")


if __name__ == "__main__":
    main()

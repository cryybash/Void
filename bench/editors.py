"""End-to-end editor comparison: every editor runs in a real pseudo-terminal
(120x40, TERM=xterm-256color, a private HOME, stock settings) and is timed
from the outside, the way a person feels it.

    uv run --extra dev python bench/editors.py [--label NAME] [--only void,vim,...]

Editors: void (the Nim build, voidcore/bin/void), void-py (the Python app),
vim --clean, nvim --clean, nano --ignorercfiles (whichever are installed).

Cases (data files in bench/.data, made by bench/run.py):
  startup    open small.txt, time until its text is on screen (median of 10)
  open100    open the 100 MB file: time to first screen + peak RSS (median of 3)
  keys       300 keystrokes in insert mode: key -> first byte drawn (median, p95)
  jumpend    1M-line file: go to the last line, time until it is drawn
  replace    1M lines: replace every "ipsum" with "IPSUM", time until the
             editor reports it done (nano: replace-all prompt)

Results go to bench/results/<date>-editors[-label].md. Nothing leaves the PC.
"""

import argparse
import datetime
import fcntl
import os
import select
import shutil
import statistics
import struct
import subprocess
import sys
import tempfile
import termios
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
DATA = ROOT / "bench" / ".data"
COLS, ROWS = 120, 40


def editors():
    out = {}
    nim = ROOT / "voidcore" / "bin" / "void"
    if nim.exists():
        out["void"] = {"cmd": [str(nim)], "quit": ":q!\r", "insert": "i", "esc": "\x1b",
                       "end": "G", "replace": ":%s/ipsum/IPSUM/g\r", "done": b"substitution"}
    py = ROOT / ".venv" / "bin" / "python"
    if py.exists():
        out["void-py"] = {"cmd": [str(py), "-m", "void"], "quit": ":q!\r", "insert": "i",
                          "esc": "\x1b", "end": "G", "replace": ":%s/ipsum/IPSUM/g\r",
                          "done": b"substitution", "cwd": str(ROOT)}
    if shutil.which("vim"):
        out["vim"] = {"cmd": ["vim", "--clean"], "quit": "\x1b:qa!\r", "insert": "i",
                      "esc": "\x1b", "end": "G", "replace": ":%s/ipsum/IPSUM/g\r",
                      "done": b"substitution"}
    if shutil.which("nvim"):
        out["nvim"] = {"cmd": ["nvim", "--clean"], "quit": "\x1b:qa!\r", "insert": "i",
                       "esc": "\x1b", "end": "G", "replace": ":%s/ipsum/IPSUM/g\r",
                       "done": b"substitution"}
    if shutil.which("nano"):
        out["nano"] = {"cmd": ["nano", "--ignorercfiles"], "quit": "\x18n", "insert": "",
                       "esc": "", "end": "\x1b/", "replace": ["\x1c", "ipsum\r", "IPSUM\r", "A"],
                       "done": b"Replaced"}
    return out


OPEN = []                       # ptys still running (closed if a case fails)


class Pty:
    def __init__(self, ed, path, home):
        self.out = b""
        OPEN.append(self)
        pid, fd = os.forkpty()
        if pid == 0:
            os.chdir(ed.get("cwd", str(home)))
            env = {"PATH": os.environ["PATH"], "HOME": str(home), "TERM": "xterm-256color",
                   "XDG_CONFIG_HOME": str(home / ".config"),
                   "XDG_STATE_HOME": str(home / ".state"), "XDG_DATA_HOME": str(home / ".data"),
                   "LANG": os.environ.get("LANG", "C.UTF-8"), "COLUMNS": str(COLS),
                   "LINES": str(ROWS)}
            os.execvpe(ed["cmd"][0], ed["cmd"] + [str(path)], env)
        self.pid, self.fd = pid, fd
        fcntl.ioctl(fd, termios.TIOCSWINSZ, struct.pack("HHHH", ROWS, COLS, 0, 0))
        self.t0 = time.perf_counter()

    def read(self, timeout):
        r, _, _ = select.select([self.fd], [], [], timeout)
        if not r:
            return b""
        try:
            data = os.read(self.fd, 1 << 20)
        except OSError:
            return b""
        self.out += data
        return data

    def wait_for(self, marker, timeout=60.0, since=0):
        """Seconds (from now) until `marker` shows in the output after `since`."""
        start = time.perf_counter()
        while time.perf_counter() - start < timeout:
            if marker in self.out[max(since - len(marker), 0):]:
                return time.perf_counter() - start
            self.read(0.005)
        raise TimeoutError(marker)

    def quiet(self, gap=0.05, limit=5.0):
        start = time.perf_counter()
        last = time.perf_counter()
        while time.perf_counter() - start < limit:
            if self.read(0.005):
                last = time.perf_counter()
            elif time.perf_counter() - last >= gap:
                return

    def send(self, keys):
        os.write(self.fd, keys.encode() if isinstance(keys, str) else keys)

    def peak_rss_kb(self):
        """Peak RSS of the editor and every process under it (Neovim's TUI
        and its server are separate processes)."""
        total = 0
        todo, seen = [self.pid], set()
        while todo:
            pid = todo.pop()
            if pid in seen:
                continue
            seen.add(pid)
            try:
                for line in Path(f"/proc/{pid}/status").read_text().splitlines():
                    if line.startswith("VmHWM:"):
                        total += int(line.split()[1])
                for task in Path(f"/proc/{pid}/task").iterdir():
                    kids = (task / "children").read_text().split()
                    todo.extend(int(k) for k in kids)
            except OSError:
                continue
        return total

    def close(self, quit_keys):
        if self in OPEN:
            OPEN.remove(self)
        try:
            self.send(quit_keys)
        except OSError:
            pass
        end = time.time() + 5
        while time.time() < end:
            self.read(0.02)
            pid, _ = os.waitpid(self.pid, os.WNOHANG)
            if pid:
                break
        else:
            os.kill(self.pid, 9)
            os.waitpid(self.pid, 0)
        os.close(self.fd)


def startup(ed, home, n=10):
    path = DATA / "small.txt"
    first = path.read_text().splitlines()[0][:20].encode()
    times = []
    for _ in range(n):
        p = Pty(ed, path, home)
        p.wait_for(first, timeout=20)
        times.append(time.perf_counter() - p.t0)
        p.quiet(0.05)
        p.close(ed["quit"])
    return statistics.median(times)


def open100(ed, home, n=3):
    path = DATA / "100mb.txt"
    first = path.open().readline()[:20].encode()
    times, rss = [], []
    for _ in range(n):
        p = Pty(ed, path, home)
        p.wait_for(first, timeout=120)
        times.append(time.perf_counter() - p.t0)
        p.quiet(0.3, limit=30)
        rss.append(p.peak_rss_kb())
        p.close(ed["quit"])
    return statistics.median(times), statistics.median(rss)


def keys(ed, home, n=300):
    path = Path(tempfile.mkdtemp(dir=home)) / "type.txt"
    path.write_text((DATA / "small.txt").read_text())
    p = Pty(ed, path, home)
    p.wait_for(path.read_text()[:20].encode(), timeout=20)
    p.quiet(0.2)
    if ed["insert"]:
        p.send(ed["insert"])
        p.quiet(0.1)
    lat = []
    for i in range(n):
        ch = "abcdefghijklmnopqrstuvwxyz"[i % 26]
        t = time.perf_counter()
        p.send(ch)
        while not p.read(1.0):
            if time.perf_counter() - t > 2:
                break
        lat.append(time.perf_counter() - t)
        p.quiet(0.01, limit=1)
    p.send(ed["esc"])
    p.close(ed["quit"])
    lat.sort()
    return statistics.median(lat), lat[int(len(lat) * 0.95)]


def jumpend(ed, home):
    path = DATA / "1m_lines.txt"
    last = b"999999"            # editors redraw only changed cells: the digits that differ
    p = Pty(ed, path, home)
    p.wait_for(b"line 0000000", timeout=60)
    p.quiet(0.3, limit=30)
    mark = len(p.out)
    p.send(ed["end"])
    t = p.wait_for(last, timeout=60, since=mark)
    p.quiet(0.1)
    p.close(ed["quit"])
    return t


def replace(ed, home):
    path = DATA / "1m_lines.txt"
    p = Pty(ed, path, home)
    p.wait_for(b"line 0000000", timeout=60)
    p.quiet(0.3, limit=30)
    steps = ed["replace"] if isinstance(ed["replace"], list) else [ed["replace"]]
    for s in steps[:-1]:
        p.send(s)
        p.quiet(0.15, limit=60)
    mark = len(p.out)
    start = time.perf_counter()
    p.send(steps[-1])
    p.wait_for(ed["done"], timeout=180, since=mark)
    t = time.perf_counter() - start
    p.quiet(0.2, limit=30)
    p.close(ed["quit"])
    return t


def fmt_t(s):
    if s is None:
        return "–"
    return f"{s * 1000:.1f} ms" if s < 1 else f"{s:.2f} s"


def fmt_kb(kb):
    return "–" if kb is None else f"{kb / 1024:.0f} MB"


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--label", default="")
    ap.add_argument("--only", default="")
    ap.add_argument("--cases", default="startup,open100,keys,jumpend,replace")
    args = ap.parse_args()
    for f in ("small.txt", "100mb.txt", "1m_lines.txt"):
        if not (DATA / f).exists():
            sys.exit(f"bench/.data/{f} missing: run bench/run.py once to make the data files")
    eds = editors()
    if args.only:
        eds = {k: v for k, v in eds.items() if k in args.only.split(",")}
    cases = args.cases.split(",")
    results = {}
    for name, ed in eds.items():
        home = Path(tempfile.mkdtemp(prefix=f"bench-{name}-"))
        r = results[name] = {}
        print(f"{name}:", flush=True)
        for case in cases:
            try:
                if case == "startup":
                    r["startup"] = startup(ed, home)
                elif case == "open100":
                    r["open100"], r["rss100"] = open100(ed, home)
                elif case == "keys":
                    r["keys"], r["keys95"] = keys(ed, home)
                elif case == "jumpend":
                    r["jumpend"] = jumpend(ed, home)
                elif case == "replace":
                    r["replace"] = replace(ed, home)
            except (TimeoutError, OSError) as e:
                print(f"  {case}: failed ({e!r})", flush=True)
                for p in list(OPEN):        # never leave an editor (and its swap file) behind
                    p.close(ed["quit"])
                continue
            shown = {k: v for k, v in r.items() if k.startswith(case[:4])}
            print("  " + ", ".join(f"{k}={fmt_kb(v) if k.startswith('rss') else fmt_t(v)}"
                                   for k, v in shown.items()), flush=True)
        shutil.rmtree(home, ignore_errors=True)

    rows = [("Start-up, small file (to first screen)", "startup", fmt_t),
            ("Open 100 MB file (to first screen)", "open100", fmt_t),
            ("Peak memory, 100 MB file", "rss100", fmt_kb),
            ("Keystroke to screen, median", "keys", fmt_t),
            ("Keystroke to screen, 95th percentile", "keys95", fmt_t),
            ("Jump to end of 1M lines", "jumpend", fmt_t),
            ("Replace all in 1M lines", "replace", fmt_t)]
    names = list(results)
    versions = {}
    for n, ed in eds.items():
        if n.startswith("void"):
            continue
        v = subprocess.run([ed["cmd"][0], "--version"], capture_output=True, text=True)
        versions[n] = (v.stdout or v.stderr).splitlines()[0].strip()
    md = [f"# Editor comparison ({datetime.date.today()})", "",
          f"Real pseudo-terminal {COLS}x{ROWS}, stock settings, private HOME; times are "
          "wall clock from outside the editor (lower is better).", "",
          "| | " + " | ".join(names) + " |", "|---|" + "---|" * len(names)]
    for title, key, f in rows:
        md.append(f"| {title} | " + " | ".join(f(results[n].get(key)) for n in names) + " |")
    md += ["", "Versions: " + "; ".join(f"{k}: {v}" for k, v in versions.items()), ""]
    text = "\n".join(md)
    print("\n" + text)
    out = ROOT / "bench" / "results" / (f"{datetime.date.today()}-editors"
                                        + (f"-{args.label}" if args.label else "") + ".md")
    out.write_text(text)
    print(f"wrote {out}")


if __name__ == "__main__":
    main()

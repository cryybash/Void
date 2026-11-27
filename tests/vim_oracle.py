"""Check conformance cases against real Vim (the oracle).

    uv run --extra dev python tests/vim_oracle.py tests/conformance/*.toml [-v]

Each case runs in `vim -N -u NONE` (no config) with 'autoindent' and a
4-space 'shiftwidth': the buffer is loaded, the cursor placed, the keys fed
with `feedkeys(keys, "tx")` (as if typed, so undo steps match), and the
resulting text and cursor are compared with the case's `after`.

Cases that test something Vim does differently on purpose (Void's `/find/repl/g`
prompt syntax, auto-pairs, Python-style indent after ':') carry
`vim = "reason"` and are skipped here. A case whose keys end in insert mode is
compared after Vim has left insert mode, so only its text is checked.

Not part of the pytest run (CI may not have Vim); run it when adding cases.
"""

import os
import shutil
import subprocess
import sys
import tempfile

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))

from void.headless import CURSOR_MARKER, join_cursor, load_cases, split_cursor  # noqa: E402


def _vim_string(keys):
    """Vim-notation keys as a double-quoted Vim string for :execute."""
    out = []
    i = 0
    while i < len(keys):
        ch = keys[i]
        if ch == "<":
            end = keys.find(">", i)
            if end != -1 and end > i + 1:
                out.append("\\" + keys[i:end + 1])
                i = end + 1
                continue
        if ch in '"\\':
            out.append("\\" + ch)
        else:
            out.append(ch)
        i += 1
    return '"' + "".join(out) + '"'


def run_vim(before, keys, marker=CURSOR_MARKER, vim="vim"):
    """(lines, row, col) after feeding `keys` to Vim, or raise RuntimeError."""
    lines, row, col = split_cursor(before, marker)
    with tempfile.TemporaryDirectory() as tmp:
        path = os.path.join(tmp, "buf.txt")
        out = os.path.join(tmp, "out.txt")
        with open(path, "w", encoding="utf-8") as f:
            f.write("\n".join(lines) + "\n")
        script = os.path.join(tmp, "s.vim")
        with open(script, "w", encoding="utf-8") as f:
            f.write("set nocompatible autoindent noswapfile undolevels=1000 encoding=utf-8\n")
            f.write("set shiftwidth=4 expandtab\n")      # Void's default indent: 4 spaces
            f.write("set nomore shortmess+=F\n")
            f.write(f"call setcursorcharpos({row + 1}, {col + 1})\n")
            # feedkeys "t": as if typed, so undo steps break between commands
            # like they do interactively ("x": run now and leave insert mode)
            f.write(f"silent! call feedkeys({_vim_string(keys)}, 'tx')\n")
            f.write(f"call writefile(getline(1, '$') + [line('.') . ' ' . charcol('.')], '{out}')\n")
            f.write("qa!\n")
        proc = subprocess.run([vim, "-N", "-u", "NONE", "-i", "NONE", "-n", "-es", "-S", script, path],
                              capture_output=True, text=True, timeout=10)
        if not os.path.exists(out):
            raise RuntimeError(f"vim produced no output: {proc.stderr.strip()}")
        with open(out, encoding="utf-8") as f:
            result = f.read().split("\n")
    if result and result[-1] == "":
        result.pop()
    r, c = result.pop().split()
    return result, int(r) - 1, int(c) - 1


def main(argv):
    verbose = "-v" in argv
    paths = [a for a in argv if a != "-v"]
    vim = shutil.which("vim")
    if vim is None:
        print("vim not found")
        return 2
    agree = differ = skipped = 0
    for case in load_cases(paths):
        name = f"{os.path.basename(case['_file'])}: {case['name']}"
        if case.get("vim"):
            skipped += 1
            if verbose:
                print(f"SKIP  {name} ({case['vim']})")
            continue
        marker = case.get("marker", CURSOR_MARKER)
        try:
            lines, row, col = run_vim(case["before"], case["keys"], marker, vim)
        except RuntimeError as e:
            differ += 1
            print(f"ERROR {name}: {e}")
            continue
        got = join_cursor(lines, row, col, marker)
        expected = case["after"]
        if case.get("mode") == "insert":
            got_text, want_text = "\n".join(lines), expected.replace(marker, "")
            ok = got_text == want_text
        else:
            ok = got == expected
        if ok:
            agree += 1
        else:
            differ += 1
            tag = " (xfail)" if case.get("xfail") else ""
            print(f"DIFF  {name}{tag}\n  keys  {case['keys']!r}\n  case  {expected!r}\n  vim   {got!r}")
    print(f"{agree} agree with Vim, {differ} differ, {skipped} skipped")
    return 1 if differ else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))

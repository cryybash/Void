"""Generate conformance cases whose expected results come from real Vim.

    uv run --extra dev python tests/vim_casegen.py SPEC.py [OUT.toml]

SPEC.py is a scratch file (keep it in the session scratchpad, not the repo)
defining:

    HEADER = "# Phase 3: text objects ..."           # optional file comment
    CASES = [
        ("ciw replaces the word", "foo b|ar baz", "ciwX<Esc>"),
        # optional 4th item: extra fields; "after" overrides Vim's answer
        # (then also give "vim" = reason, so tests/vim_oracle.py skips it)
        ("...", "...", "...", {"after": "...", "vim": "reason", "mode": "insert"}),
    ]

Each case runs through Vim (tests/vim_oracle.run_vim) and through Void
(void.headless.run_keys). Disagreements are printed: fix Void (or tag the case
when Vim's answer is an artifact of the oracle, see HANDOFF.md), rerun, and
only then write OUT.toml into tests/conformance/.
"""

import json
import os
import runpy
import sys
import tempfile

os.environ["HOME"] = tempfile.mkdtemp()     # before importing void (settings read ~)
HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.dirname(HERE))
sys.path.insert(0, HERE)

from void.headless import join_cursor, run_keys  # noqa: E402
from vim_oracle import run_vim  # noqa: E402


def toml_str(s):
    if "\n" in s:
        return '"""\n' + s.replace("\\", "\\\\").replace('"""', '\\"""') + '"""'
    return json.dumps(s, ensure_ascii=False)


def main(argv):
    if not argv:
        print(__doc__)
        return 2
    spec = runpy.run_path(argv[0])
    out = [spec["HEADER"].rstrip() + "\n"] if spec.get("HEADER") else []
    bad = 0
    for item in spec["CASES"]:
        name, before, keys = item[:3]
        extra = dict(item[3]) if len(item) > 3 else {}
        vl, vr, vc = run_vim(before, keys)
        vim = join_cursor(vl, vr, vc)
        want = extra.pop("after", vim)
        r = run_keys(before, keys)
        if r.text() != want:
            bad += 1
            print(f"DIFF {name}\n  keys {keys!r} before {before!r}\n"
                  f"  want {want!r} (vim {vim!r})\n  void {r.text()!r}  mode={r.mode}")
        lines = ["[[case]]", f"name = {toml_str(name)}", f"before = {toml_str(before)}",
                 f"keys = {toml_str(keys)}", f"after = {toml_str(want)}"]
        for k, v in extra.items():
            lines.append(f"{k} = {toml_str(v) if isinstance(v, str) else str(v).lower()}")
        out.append("\n".join(lines) + "\n")
    print(f"{len(spec['CASES'])} cases, {bad} differ")
    if len(argv) > 1:
        with open(argv[1], "w", encoding="utf-8") as f:
            f.write("\n".join(out))
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))

#!/usr/bin/env python3
"""Export the files the eval tasks edit, frozen at a tag, into fixtures/.

    python3 tools/agent_eval/make_fixtures.py [TAG]     # default v0.3.0-beta.1

The tasks' reference edits are written against these exact files, so they
must not follow the live code. Re-run only when deliberately moving the task
set to a new tag (and then re-check every task: `pytest tests/test_agent_eval.py`).
"""

import os
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
FIXTURES = os.path.join(HERE, "fixtures")

FILES = [
    "void/__init__.py",
    "void/config/__init__.py",
    "void/config/settings.py",
    "void/core/__init__.py",
    "void/core/state.py",
    "void/core/recent.py",
    "void/core/textwidth.py",
    "void/core/view.py",
    "void/core/document.py",
    "void/core/clipboard.py",
    "void/core/fileio.py",
    "void/ui/__init__.py",
    "void/ui/messages.py",
    "void/ui/eventloop.py",
    "void/modes/__init__.py",
    "void/modes/excmd.py",
    "void/modes/editor.py",
    "tests/conformance/find.toml",
]


def main():
    tag = sys.argv[1] if len(sys.argv) > 1 else "v0.3.0-beta.1"
    for path in FILES:
        data = subprocess.run(["git", "show", f"{tag}:{path}"], cwd=ROOT, check=True,
                              capture_output=True).stdout
        out = os.path.join(FIXTURES, path)
        os.makedirs(os.path.dirname(out), exist_ok=True)
        with open(out, "wb") as f:
            f.write(data)
    with open(os.path.join(FIXTURES, "TAG"), "w") as f:
        f.write(tag + "\n")
    print(f"exported {len(FILES)} files from {tag} into {FIXTURES}")


if __name__ == "__main__":
    main()

#!/usr/bin/env python3
"""Compare parsetoml (Nim) with tomllib on Void config files.

    python3 spike/toml/toml_check.py PATH/TO/toml_check_binary

Files: the default config template from void/config/settings.py, the keybind
example from void/config/keybinds.md, and edge cases Void users may write.
Nothing reads the owner's real config.
"""
import json
import os
import re
import subprocess
import sys
import tempfile
import tomllib

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))


def default_template():
    src = open(os.path.join(ROOT, "void", "config", "settings.py")).read()
    return re.search(r'DEFAULT_CONFIG_TOML = """\\\n(.*?)"""', src, re.S).group(1)


def keybind_example():
    md = open(os.path.join(ROOT, "void", "config", "keybinds.md")).read()
    block = md[md.index("[keys.normal]\n\"<C-s>\""):]
    return block[:block.index("```")]


EDGE = {
    "keys_specials": '[keys.normal]\n"<C-w>v" = "ex:vsplit"\n"\\\\" = "nop"\n\'<lt>\' = "motion:x"\n"ü" = "nop"\n',
    "dotted_and_inline": 'keys.normal."<C-s>" = "command:write"\nkeys.insert = { "jk" = "command:insert_exit" }\n',
    "numbers_and_comments": "indent_width = 0x10 # hex\nscroll_margin = 1_000\nx = 1.5e3\n",
    "multiline_array": 'sensitive_paths = [\n  ".env",  # comment\n  "*.key",\n]\n',
    "literal_strings": "a = 'C:\\path'\nb = '''multi\nline'''\n",
    "unicode_escape": 'a = "\\u00e9\\U0001F389"\n',
}


def tomllib_json(text):
    return json.loads(json.dumps(tomllib.loads(text)))


def normalize(nimjson):
    """parsetoml's toJson wraps every value as {"type": ..., "value": ...}."""
    if isinstance(nimjson, dict) and set(nimjson) == {"type", "value"}:
        t, v = nimjson["type"], nimjson["value"]
        if t == "integer":
            return int(v)
        if t == "float":
            return float(v)
        if t == "bool":
            return v in (True, "true")
        if t == "array":
            return [normalize(x) for x in v]
        return v
    if isinstance(nimjson, dict):
        return {k: normalize(v) for k, v in nimjson.items()}
    if isinstance(nimjson, list):
        return [normalize(x) for x in nimjson]
    return nimjson


def main():
    exe = sys.argv[1]
    files = {"default_template": default_template(), "keybinds_md_example": keybind_example(), **EDGE}
    tmp = tempfile.mkdtemp()
    bad = 0
    for name, text in files.items():
        path = os.path.join(tmp, name + ".toml")
        with open(path, "w") as f:
            f.write(text)
        out = subprocess.run([exe, path], capture_output=True, text=True).stdout.strip()
        want = tomllib_json(text)
        if out.startswith("ERROR") or not out:
            print(f"  {name}: parsetoml FAILED to parse: {out[:120]}")
            bad += 1
            continue
        got = normalize(json.loads(out))
        if got == want:
            print(f"  {name}: same as tomllib")
        else:
            bad += 1
            print(f"  {name}: DIFFERS\n    parsetoml: {json.dumps(got)[:300]}\n    tomllib:   {json.dumps(want)[:300]}")
    print(f"toml check: {len(files)} files, {bad} problems")


if __name__ == "__main__":
    main()

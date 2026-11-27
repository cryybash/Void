"""The four edit formats: prompt text, and turning a model reply into a new file.

  tool      the model calls `str_replace(path, old_str, new_str)` (multi-turn)
  blocks    SEARCH/REPLACE blocks in the reply
  function  the reply is the whole new function / method / class (`task.unit`)
  file      the reply is the whole new file

Every apply function returns (new_text, error); error is None on success.
"""

import ast
import re
import textwrap

FORMATS = ["tool", "blocks", "function", "file"]

SYSTEM = ("You are a careful coding agent working on Void, a Vim-style terminal text "
          "editor written in Python. You edit exactly what you are asked to and nothing "
          "else: no reformatting, no unrelated changes, no new comments.")

STR_REPLACE_TOOL = {
    "type": "function",
    "function": {
        "name": "str_replace",
        "description": "Replace one exact, unique occurrence of old_str in the file with new_str.",
        "parameters": {
            "type": "object",
            "properties": {
                "path": {"type": "string", "description": "File path as given in the prompt."},
                "old_str": {"type": "string",
                            "description": "Exact text to replace, including indentation; must occur exactly once."},
                "new_str": {"type": "string", "description": "Replacement text."},
            },
            "required": ["path", "old_str", "new_str"],
        },
    },
}


def lang_of(path):
    return "python" if path.endswith(".py") else "toml" if path.endswith(".toml") else ""


def format_instructions(task, fmt):
    if fmt == "tool":
        return ("Make the change by calling the `str_replace` tool. `old_str` must match the "
                "file exactly, including indentation, and occur exactly once, so include a "
                "few surrounding lines when needed. Use one call per separate change. When "
                "you are done, reply with a short confirmation and no tool call.")
    if fmt == "blocks":
        return ("Reply with one or more SEARCH/REPLACE blocks, exactly in this form:\n\n"
                "<<<<<<< SEARCH\n(lines copied exactly from the file)\n=======\n"
                "(the new lines)\n>>>>>>> REPLACE\n\n"
                "Each SEARCH part must match the file exactly, including indentation, and "
                "occur exactly once. Write nothing else.")
    if fmt == "function":
        kind = "class" if "." not in task["unit"] and task["unit"][:1].isupper() else "function"
        return (f"Reply with the complete new version of the {kind} `{task['unit']}` "
                f"(including any decorators) in a single ```{lang_of(task['path'])} code "
                "block, and nothing else.")
    if fmt == "file":
        return (f"Reply with the complete new file in a single ```{lang_of(task['path'])} "
                "code block, and nothing else.")
    raise ValueError(fmt)


def build_messages(task, fmt, file_text, context=""):
    lang = lang_of(task["path"])
    user = ""
    if context:
        user += ("Other files from the repository, for reference only (do not edit them):\n\n"
                 + context + "\n\n")
    user += (f"File `{task['path']}`:\n```{lang}\n{file_text}```\n\n"
             f"Task: {task['instruction']}\n\n{format_instructions(task, fmt)}")
    return [{"role": "system", "content": SYSTEM}, {"role": "user", "content": user}]


# ------------------------------------------------------------------ reply parsing

_THINK = re.compile(r"<think>.*?</think>", re.S)


def strip_thinking(text):
    """Drop <think>...</think> (and a dangling think with no opening tag)."""
    text = _THINK.sub("", text or "")
    if "</think>" in text:
        text = text.split("</think>", 1)[1]
    return text.strip("\n")


_FENCE = re.compile(r"^```[^\n`]*\n(.*?)^```[ \t]*$", re.S | re.M)


def code_blocks(text):
    return _FENCE.findall(text)


def parse_blocks(text):
    """SEARCH/REPLACE blocks -> [(search, replace)]; raises ValueError on a broken block."""
    blocks = []
    lines = text.split("\n")
    i = 0
    while i < len(lines):
        if lines[i].strip().startswith("<<<<<<<") and "SEARCH" in lines[i]:
            j = i + 1
            search = []
            while j < len(lines) and lines[j].strip() != "=======":
                search.append(lines[j]); j += 1
            if j >= len(lines):
                raise ValueError("SEARCH block without =======")
            k = j + 1
            replace = []
            while k < len(lines) and not (lines[k].strip().startswith(">>>>>>>") and "REPLACE" in lines[k]):
                replace.append(lines[k]); k += 1
            if k >= len(lines):
                raise ValueError("block without >>>>>>> REPLACE")
            blocks.append(("\n".join(search) + "\n" if search else "",
                           "\n".join(replace) + "\n" if replace else ""))
            i = k + 1
        else:
            i += 1
    return blocks


def replace_once(text, old, new):
    if not old:
        return None, "empty search text"
    n = text.count(old)
    if n == 0:
        return None, "search text not found"
    if n > 1:
        return None, f"search text found {n} times"
    return text.replace(old, new), None


def apply_blocks(text, reply):
    try:
        blocks = parse_blocks(reply)
    except ValueError as e:
        return None, str(e)
    if not blocks:
        return None, "no SEARCH/REPLACE blocks"
    for old, new in blocks:
        text, err = replace_once(text, old, new)
        if err:
            return None, err
    return text, None


def _find_unit(tree, unit):
    parts = unit.split(".")
    body = tree.body
    node = None
    for name in parts:
        node = next((n for n in body if isinstance(n, (ast.FunctionDef, ast.AsyncFunctionDef, ast.ClassDef))
                     and n.name == name), None)
        if node is None:
            return None
        body = node.body
    return node


def apply_function(text, reply, unit):
    blocks = code_blocks(reply)
    if not blocks:
        return None, "no code block"
    code = max(blocks, key=len)
    node = _find_unit(ast.parse(text), unit)
    if node is None:
        return None, f"unit {unit} not in the original"     # harness bug, not the model's
    first = min([d.lineno for d in node.decorator_list] + [node.lineno])
    indent = " " * node.col_offset
    new = textwrap.indent(textwrap.dedent(code).strip("\n") + "\n", indent,
                          lambda line: line.strip() != "")
    lines = text.splitlines(keepends=True)
    return "".join(lines[:first - 1]) + new + "".join(lines[node.end_lineno:]), None


def apply_file(reply):
    blocks = code_blocks(reply)
    if not blocks:
        return None, "no code block"
    return max(blocks, key=len), None


def apply_tool_call(text, path, args):
    """One str_replace call -> (new_text, error message for the model or None)."""
    if not isinstance(args, dict):
        return None, "arguments must be a JSON object"
    p = str(args.get("path", ""))
    if p.lstrip("./") != path and not path.endswith("/" + p.lstrip("./")):
        return None, f"unknown path {p!r}; the file is {path!r}"
    old, new = args.get("old_str"), args.get("new_str")
    if not isinstance(old, str) or not isinstance(new, str):
        return None, "old_str and new_str must be strings"
    return replace_once(text, old, new)

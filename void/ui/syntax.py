# Copyright 2026 Bailey Lane-Beber
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
#     http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.

from void.config.colors import (COLOR_KEYWORD, COLOR_STRING, COLOR_COMMENT,
                           COLOR_NUMBER, COLOR_BUILTIN, COLOR_DECORATOR,
                           COLOR_NORMAL, COLOR_DEFINITION, COLOR_FUNC_NAME,
                           COLOR_MATCH_BOOL)
from void.ui.syntax_langs import MORE_LANGUAGES, MORE_NAME_FOLLOWS

LANGUAGES = {
    "python": {
        "extensions": [".py"],
        "boolean": [
            "True", "False",
        ],

        "keywords": [
            "and", "as", "assert", "async", "await",
            "break", "continue", "del", "elif", "else",
            "finally", "for", "global", "if",
            "in", "is", "lambda", "nonlocal", "not", "or", "pass", "raise",
            "while", "with", "yield",
        ],
        "definitions": [
            "def", "class", "return", "import", "from", "None", "try", "except",
        ],
        "builtins": [
            "print", "len", "range", "int", "str", "float", "list", "dict",
            "set", "tuple", "bool", "input", "open", "type", "isinstance",
            "enumerate", "zip", "map", "filter", "sorted", "reversed",
            "abs", "max", "min", "sum", "any", "all", "hasattr", "getattr",
            "setattr", "super", "property", "staticmethod", "classmethod",
        ],
        "comment": "#",
        "string_delimiters": ["\"", "'"],
        "multiline_strings": True,
    },
    "c": {
        "extensions": [".c", ".h"],
        "boolean": [
            "true", "false",
        ],
        "keywords": [
            "auto", "break", "case", "const", "continue", "default", "do",
            "else", "enum", "extern", "for", "goto", "if", "inline",
            "register", "restrict", "return", "sizeof", "static", "switch",
            "typedef", "union", "volatile", "while",
            "NULL",
        ],
        "definitions": [
            "struct", "void", "int", "char", "float", "double", "long",
            "short", "unsigned", "signed", "include", "define", "ifdef",
            "ifndef", "endif", "pragma",
        ],
        "builtins": [
            "printf", "scanf", "malloc", "calloc", "realloc", "free",
            "memcpy", "memset", "strlen", "strcmp", "strcpy", "strcat",
            "fopen", "fclose", "fread", "fwrite", "fprintf", "fscanf",
            "exit", "abort", "atoi", "atof", "sizeof",
        ],
        "comment": "//",
        "block_comment": ("/*", "*/"),
        "string_delimiters": ["\"", "'"],
    },
    "cpp": {
        "extensions": [".cpp", ".cc", ".cxx", ".hpp", ".hxx", ".hh"],
        "boolean": [
            "true", "false",
        ],

        "keywords": [
            "alignas", "alignof", "auto", "break", "case", "catch", "const",
            "constexpr", "continue", "decltype", "default", "delete", "do",
            "dynamic_cast", "else", "enum", "explicit", "export", "extern",
            "for", "friend", "goto", "if", "inline", "mutable",
            "new", "noexcept", "nullptr", "operator", "private", "protected",
            "public", "register", "reinterpret_cast", "return", "sizeof",
            "static", "static_assert", "static_cast", "switch", "template",
            "this", "throw", "try", "typedef", "typeid", "typename",
            "union", "using", "virtual", "volatile", "while",
        ],
        "definitions": [
            "class", "struct", "namespace", "void", "int", "char", "float",
            "double", "long", "short", "unsigned", "signed", "bool",
            "string", "vector", "map", "set", "include", "define", "ifdef",
            "ifndef", "endif", "pragma",
        ],
        "builtins": [
            "std", "cout", "cin", "cerr", "endl", "string", "vector",
            "map", "set", "pair", "make_pair", "make_shared", "make_unique",
            "shared_ptr", "unique_ptr", "move", "forward", "swap",
            "sort", "find", "begin", "end", "size", "push_back", "emplace_back",
            "printf", "scanf", "malloc", "free",
        ],
        "comment": "//",
        "block_comment": ("/*", "*/"),
        "string_delimiters": ["\"", "'"],
    },
    "rust": {
        "extensions": [".rs"],
        "boolean": [
            "true", "false",
        ],

        "keywords": [
            "as", "async", "await", "break", "const", "continue", "crate",
            "dyn", "else", "extern", "for", "if", "in",
            "let", "loop", "match", "move", "mut", "pub", "ref",
            "return", "self", "Self", "static", "super",
            "unsafe", "where", "while", "yield",
        ],
        "definitions": [
            "fn", "struct", "enum", "trait", "impl", "mod", "type",
            "use", "macro_rules",
        ],
        "builtins": [
            "println", "print", "eprintln", "eprint", "format", "vec",
            "Box", "Rc", "Arc", "Cell", "RefCell", "Option", "Result",
            "Some", "None", "Ok", "Err", "String", "Vec", "HashMap",
            "HashSet", "BTreeMap", "BTreeSet", "Into", "From", "Clone",
            "Copy", "Debug", "Display", "Default", "Iterator", "IntoIterator",
            "unwrap", "expect", "map", "filter", "collect", "iter",
            "i8", "i16", "i32", "i64", "i128", "isize",
            "u8", "u16", "u32", "u64", "u128", "usize",
            "f32", "f64", "bool", "char", "str",
        ],
        "comment": "//",
        "block_comment": ("/*", "*/"),
        "string_delimiters": ["\""],
    },
    "javascript": {
        "extensions": [".js", ".jsx", ".mjs", ".cjs"],
        "boolean": [
            "true", "false",
        ],
        "keywords": [
            "await", "break", "case", "catch", "const", "continue",
            "debugger", "default", "delete", "do", "else", "export",
            "extends", "finally", "for", "if", "implements",
            "import", "in", "instanceof", "interface", "let", "new", "null",
            "of", "package", "private", "protected", "public", "return",
            "static", "super", "switch", "this", "throw", "try",
            "typeof", "undefined", "var", "void", "while", "with", "yield",
            "async",
        ],
        "definitions": [
            "function", "class", "from", "import", "export",
        ],
        "builtins": [
            "console", "log", "warn", "error", "info",
            "Math", "JSON", "Object", "Array", "String", "Number",
            "Boolean", "Date", "RegExp", "Map", "Set", "WeakMap", "WeakSet",
            "Promise", "Symbol", "Proxy", "Reflect",
            "parseInt", "parseFloat", "isNaN", "isFinite",
            "setTimeout", "setInterval", "clearTimeout", "clearInterval",
            "fetch", "require", "module", "exports",
            "document", "window", "globalThis",
            "push", "pop", "shift", "unshift", "splice", "slice",
            "map", "filter", "reduce", "forEach", "find", "findIndex",
            "includes", "indexOf", "join", "split", "replace", "match",
            "then", "catch", "finally", "resolve", "reject",
        ],
        "comment": "//",
        "block_comment": ("/*", "*/"),
        "string_delimiters": ["\"", "'", "`"],
    },
}

LANGUAGES.update(MORE_LANGUAGES)


# from file extension
def detect_language(filename):
    if filename is None:
        return None
        
    for lang, config in LANGUAGES.items():
        for ext in config["extensions"]:
            if filename.endswith(ext):
                return lang
    return None


_NAME_FOLLOWS = {
    "def", "class", "fn", "function", "struct", "enum",
    "trait", "namespace", "mod", "type", "union", "except",
} | MORE_NAME_FOLLOWS

def _tokenize_fstring(line, i, quote):
    tokens = [(quote, COLOR_STRING)]  # opening quote
    j = i + 1
    while j < len(line):
        if line[j] == "\\" and j + 1 < len(line):
            tokens.append((line[j:j+2], COLOR_STRING))
            j += 2
            continue
        if line[j] == quote:
            tokens.append((quote, COLOR_STRING))
            j += 1
            break
        if line[j] == "{":
            depth = 1
            k = j + 1
            while k < len(line) and depth > 0:
                if line[k] == "{":
                    depth += 1
                elif line[k] == "}":
                    depth -= 1
                k += 1
            tokens.append(("{", COLOR_KEYWORD))
            if depth == 0:
                tokens.append((line[j+1:k-1], COLOR_NORMAL))
                tokens.append(("}", COLOR_KEYWORD))
            else:
                # Unclosed brace: the rest of the line is the expression so far
                tokens.append((line[j+1:k], COLOR_NORMAL))
            j = k
            continue
        
        str_start = j

        # A backslash ends the run only when it escapes something; a lone one
        # at the end of the line is plain text (stopping on it never advanced
        # and hung the editor on lines like `f"a\`).
        while j < len(line) and line[j] != quote and line[j] != "{" and not (
                line[j] == "\\" and j + 1 < len(line)):
            j += 1
        tokens.append((line[str_start:j], COLOR_STRING))
    
    return tokens, j

_WORD_SETS = {}


def _word_sets(lang):
    """Keyword lists as frozensets, built once per language."""
    sets = _WORD_SETS.get(lang)
    if sets is None:
        config = LANGUAGES[lang]
        sets = (frozenset(config["keywords"]), frozenset(config.get("definitions", [])),
                frozenset(config["builtins"]), frozenset(config["boolean"]))
        _WORD_SETS[lang] = sets
    return sets


# for syntax highlighting
def tokenize_line(line, lang):
    """Tokens for one line on its own (no multi-line context)."""
    return tokenize(line, lang)[0]


# Lexer states carried from one line to the next
IN_COMMENT = ("comment",)


def _in_string(delim):
    return ("string", delim)


def tokenize(line, lang, state=None):
    """(tokens, end_state) for `line`, starting inside `state`.

    `state` is None, IN_COMMENT (inside /* */) or ("string", delim) (inside a
    Python triple-quoted string). The end state is what the next line starts in.
    """
    if lang is None:
        return [(line, COLOR_NORMAL)], None

    config = LANGUAGES.get(lang)
    if config is None:
        return [(line, COLOR_NORMAL)], None

    keywords, definitions, builtins, booleans = _word_sets(lang)
    comment = config["comment"]
    block = config.get("block_comment")
    multiline = config.get("multiline_strings", False)
    tokens = []
    i = 0

    # Continue a construct left open by the previous line
    if state == IN_COMMENT and block:
        end = line.find(block[1])
        if end == -1:
            return [(line, COLOR_COMMENT)], IN_COMMENT
        i = end + len(block[1])
        tokens.append((line[:i], COLOR_COMMENT))
    elif state is not None and state[0] == "string":
        delim = state[1]
        end = line.find(delim)
        if end == -1:
            return [(line, COLOR_STRING)], state
        i = end + len(delim)
        tokens.append((line[:i], COLOR_STRING))

    # [COMMENTS] - everything from comment char to end of line
    while i < len(line):
        if block and line.startswith(block[0], i):
            end = line.find(block[1], i + len(block[0]))
            if end == -1:
                tokens.append((line[i:], COLOR_COMMENT))
                return tokens, IN_COMMENT
            j = end + len(block[1])
            tokens.append((line[i:j], COLOR_COMMENT))
            i = j
            continue
        if comment and line.startswith(comment, i):
            tokens.append((line[i:], COLOR_COMMENT))
            break
      
                # [F-STRING] 
        if (line[i] == "f" and lang == "python"
                and i + 1 < len(line) and line[i+1] in config["string_delimiters"]
                and (i == 0 or not line[i-1].isalnum() and line[i-1] != "_")):
            tokens.append(("f", COLOR_STRING))
            i += 1
            
            continue

        # [STRINGS]
        if line[i] in config["string_delimiters"]:
            quote = line[i]
            is_fstring = (i > 0 and line[i-1] == "f" and lang == "python")

            if line[i:i+3] == quote * 3:
                end = line.find(quote * 3, i + 3)
                
                if end == -1:
                    tokens.append((line[i:], COLOR_STRING))
                    if multiline:
                        return tokens, _in_string(quote * 3)
                    break
                else:
                    tokens.append((line[i:end+3], COLOR_STRING))
                    i = end + 3
                    continue
            else:
                if not is_fstring:
                    j = i + 1
                    
                    while j < len(line):
                        if line[j] == "\\" and j + 1 < len(line):
                            j += 2
                            continue
                        if line[j] == quote:
                            j += 1
                            
                            break
                        j += 1
                    tokens.append((line[i:j], COLOR_STRING))
                    i = j
                    
                    continue
                else:
                    fstring_tokens, j = _tokenize_fstring(line, i, quote)
                    tokens.extend(fstring_tokens)
                    i = j
                    continue

        # [DECORATORS] / [PREPROCESSOR DIRECTIVES]
        if line[i] == "@" and (i == 0 or line[i-1] in " \t"):
            j = i + 1
            while j < len(line) and (line[j].isalnum() or line[j] in "_."):
                j += 1
            tokens.append((line[i:j], COLOR_DECORATOR))
            i = j
            continue
        if line[i] == "#" and config["comment"] != "#" and (i == 0 or line[i-1] in " \t"):
            j = i + 1
            while j < len(line) and (line[j].isalnum() or line[j] == "_"):
                j += 1
            tokens.append((line[i:j], COLOR_DECORATOR))
            i = j
            continue

        # [NUMBERS]
        if line[i].isdigit() and (i == 0 or not line[i-1].isalnum()):
            j = i
            while j < len(line) and (line[j].isdigit() or line[j] in ".xXoObB_abcdefABCDEF"):
                j += 1
            tokens.append((line[i:j], COLOR_NUMBER))
            i = j
            continue

        # [WORDS] - check for keywords, definitions, and builtins
        if line[i].isalpha() or line[i] == "_":
            j = i
            while j < len(line) and (line[j].isalnum() or line[j] == "_"):
                j += 1
            word = line[i:j]
            if word in keywords:
                tokens.append((word, COLOR_KEYWORD))
            elif word in definitions:
                tokens.append((word, COLOR_DEFINITION))
                
                # this is for coloring the names after a class/function
                if word in _NAME_FOLLOWS:
                    k = j
                    while k < len(line) and line[k] == " ":
                        tokens.append((" ", COLOR_NORMAL))
                        k += 1
                    if k < len(line) and (line[k].isalpha() or line[k] == "_"):
                        name_start = k
                        while k < len(line) and (line[k].isalnum() or line[k] == "_"):
                            k += 1
                        tokens.append((line[name_start:k], COLOR_FUNC_NAME))
                    j = k
            elif word in builtins:
                tokens.append((word, COLOR_BUILTIN))
            elif word in booleans:
                tokens.append((word, COLOR_MATCH_BOOL))            
            else:
                tokens.append((word, COLOR_NORMAL))
            i = j
            
            continue

        # ANYTHING ELSE - single character
        tokens.append((line[i], COLOR_NORMAL))
        i += 1

    return tokens, None


class Highlighter:
    """Tokens for a document's lines, with multi-line strings and comments.

    The lexer state at the start of each line is cached; an edit drops the
    cached states below the edited line. Far jumps resync from SYNC_LINES
    above the target instead of lexing the whole file (like Vim's
    `syn sync minlines`). The resync runs once: its states go into a second
    cache (the sync window) that the rows below reuse and extend, so a
    screenful after a jump lexes SYNC_LINES + its own rows, and every row of
    it agrees on what is open.
    """

    SYNC_LINES = 1000

    def __init__(self, doc, lang):
        self.doc = doc
        self.lang = lang
        self._states = [None]      # _states[i] = state at the start of line i
        self._win_start = 0        # sync window: _win[i] = state at the start
        self._win = []             # of line _win_start + i, assuming None at _win_start
        if lang is not None:
            doc.add_listener(self._on_edit, bulk=self._on_lines)

    def close(self):
        self.doc.remove_listener(self._on_edit)

    def _invalidate(self, row):
        del self._states[row + 1:]
        if row < self._win_start:
            self._win = []
        else:
            del self._win[row + 1 - self._win_start:]

    def _on_edit(self, edit, inserted_end):
        self._invalidate(edit.start[0])

    def _on_lines(self, changes):
        self._invalidate(changes.rows[0])

    def start_state(self, row):
        states, doc, lang = self._states, self.doc, self.lang
        if row < len(states):
            return states[row]
        if row - len(states) > self.SYNC_LINES:
            return self._far_state(row)
        while len(states) <= row:
            r = len(states) - 1
            states.append(tokenize(doc[r], lang, states[r])[1])
        return states[row]

    def _far_state(self, row):
        win, base = self._win, self._win_start
        if not win or row < base or row - (base + len(win)) >= self.SYNC_LINES:
            base = self._win_start = row - self.SYNC_LINES
            win = self._win = [None]
        doc, lang = self.doc, self.lang
        while base + len(win) <= row:
            win.append(tokenize(doc[base + len(win) - 1], lang, win[-1])[1])
        return win[row - base]

    def tokens(self, row):
        if self.lang is None:
            return [(self.doc[row], COLOR_NORMAL)]
        return tokenize(self.doc[row], self.lang, self.start_state(row))[0]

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

"""More languages for the highlighter (merged into `syntax.LANGUAGES`).

Same shape as the tables in `syntax.py`. Every word is at most 24 bytes
(the Nim core's tables are indexed by length). Lookups are case-sensitive,
so SQL lists both cases. The Nim tables are generated from these
(`tools/gen_syntax_tables.py`); a test checks they match.
"""


def _both_cases(words):
    out = []
    for w in words:
        for v in (w, w.upper()):
            if v not in out:
                out.append(v)
    return out


C_LIKE_COMMENTS = {"comment": "//", "block_comment": ("/*", "*/")}

MORE_LANGUAGES = {
    "nim": {
        "extensions": [".nim", ".nims", ".nimble"],
        "boolean": ["true", "false"],
        "keywords": [
            "addr", "and", "as", "asm", "bind", "block", "break", "case", "cast",
            "concept", "continue", "defer", "discard", "distinct", "div", "do",
            "elif", "else", "end", "except", "finally", "for", "if", "in",
            "interface", "is", "isnot", "mixin", "mod", "nil", "not", "notin",
            "of", "or", "out", "ptr", "raise", "ref", "return", "shl", "shr",
            "static", "try", "using", "when", "while", "xor", "yield", "result",
        ],
        "definitions": [
            "proc", "func", "method", "iterator", "template", "macro", "converter",
            "type", "object", "enum", "tuple", "var", "let", "const", "import",
            "from", "include", "export",
        ],
        "builtins": [
            "echo", "len", "add", "del", "inc", "dec", "high", "low", "ord", "chr",
            "new", "newSeq", "newString", "newTable", "toSeq", "items", "pairs",
            "assert", "doAssert", "quit", "repr", "sizeof", "isNil", "contains",
            "setLen", "debugEcho", "int", "int8", "int16", "int32", "int64",
            "uint", "uint8", "uint16", "uint32", "uint64", "float", "float32",
            "float64", "bool", "char", "string", "cstring", "pointer", "seq",
            "set", "array", "openArray", "varargs", "typedesc", "untyped",
            "typed", "auto", "void", "Natural", "Positive", "Table", "Option",
            "RootObj", "RootRef",
        ],
        "comment": "#",
        "block_comment": ("#[", "]#"),
        "string_delimiters": ["\"", "'"],
        "multiline_strings": True,
    },
    "typescript": {
        "extensions": [".ts", ".tsx", ".mts", ".cts"],
        "boolean": ["true", "false"],
        "keywords": [
            "abstract", "as", "asserts", "async", "await", "break", "case", "catch",
            "const", "continue", "debugger", "declare", "default", "delete", "do",
            "else", "export", "extends", "finally", "for", "if", "implements",
            "import", "in", "infer", "instanceof", "is", "keyof", "let", "new",
            "null", "of", "override", "private", "protected", "public", "readonly",
            "return", "satisfies", "static", "super", "switch", "this", "throw",
            "try", "typeof", "undefined", "unique", "var", "while", "with", "yield",
        ],
        "definitions": [
            "function", "class", "interface", "type", "enum", "namespace", "module",
            "from",
        ],
        "builtins": [
            "any", "unknown", "never", "void", "string", "number", "boolean",
            "bigint", "symbol", "object", "Record", "Partial", "Required",
            "Readonly", "Pick", "Omit", "Exclude", "Extract", "ReturnType",
            "Parameters", "Awaited", "console", "Math", "JSON", "Object", "Array",
            "String", "Number", "Boolean", "Date", "RegExp", "Map", "Set",
            "Promise", "Symbol", "Error", "parseInt", "parseFloat", "setTimeout",
            "setInterval", "fetch", "require", "document", "window", "globalThis",
        ],
        **C_LIKE_COMMENTS,
        "string_delimiters": ["\"", "'", "`"],
    },
    "java": {
        "extensions": [".java"],
        "boolean": ["true", "false"],
        "keywords": [
            "abstract", "assert", "break", "case", "catch", "const", "continue",
            "default", "do", "else", "extends", "final", "finally", "for", "goto",
            "if", "implements", "import", "instanceof", "native", "new", "null",
            "package", "private", "protected", "public", "return", "static",
            "strictfp", "super", "switch", "synchronized", "this", "throw",
            "throws", "transient", "try", "var", "volatile", "while", "yield",
            "sealed", "permits", "non",
        ],
        "definitions": [
            "class", "interface", "enum", "record", "void", "int", "long", "short",
            "byte", "char", "float", "double", "boolean",
        ],
        "builtins": [
            "String", "Object", "Integer", "Long", "Double", "Float", "Boolean",
            "Character", "Byte", "Short", "Math", "System", "List", "ArrayList",
            "Map", "HashMap", "Set", "HashSet", "Optional", "Stream", "Arrays",
            "Collections", "Exception", "RuntimeException", "Thread", "Override",
            "println", "printf", "out", "err",
        ],
        **C_LIKE_COMMENTS,
        "string_delimiters": ["\"", "'"],
        "multiline_strings": True,
    },
    "csharp": {
        "extensions": [".cs", ".csx"],
        "boolean": ["true", "false"],
        "keywords": [
            "abstract", "as", "async", "await", "base", "break", "case", "catch",
            "checked", "const", "continue", "default", "delegate", "do", "else",
            "event", "explicit", "extern", "finally", "fixed", "for", "foreach",
            "get", "goto", "if", "implicit", "in", "init", "is", "lock", "new",
            "null", "operator", "out", "override", "params", "private",
            "protected", "public", "readonly", "ref", "required", "return",
            "sealed", "set", "sizeof", "stackalloc", "static", "switch", "this",
            "throw", "try", "typeof", "unchecked", "unsafe", "using", "value",
            "var", "virtual", "volatile", "when", "where", "while", "yield",
        ],
        "definitions": [
            "class", "struct", "interface", "enum", "record", "namespace", "void",
            "int", "long", "short", "byte", "char", "float", "double", "decimal",
            "bool", "string", "object", "dynamic", "uint", "ulong",
        ],
        "builtins": [
            "Console", "WriteLine", "Write", "ReadLine", "String", "Object", "Math",
            "List", "Dictionary", "HashSet", "IEnumerable", "Task", "Func",
            "Action", "Exception", "Guid", "DateTime", "TimeSpan", "Linq",
            "Select", "Where", "ToList", "nameof",
        ],
        **C_LIKE_COMMENTS,
        "string_delimiters": ["\"", "'"],
        "multiline_strings": True,
    },
    "go": {
        "extensions": [".go"],
        "boolean": ["true", "false"],
        "keywords": [
            "break", "case", "chan", "const", "continue", "default", "defer",
            "else", "fallthrough", "for", "go", "goto", "if", "import", "map",
            "package", "range", "return", "select", "switch", "var", "nil", "iota",
        ],
        "definitions": ["func", "type", "struct", "interface"],
        "builtins": [
            "append", "cap", "clear", "close", "complex", "copy", "delete", "imag",
            "len", "make", "max", "min", "new", "panic", "print", "println",
            "real", "recover", "bool", "byte", "complex64", "complex128", "error",
            "float32", "float64", "int", "int8", "int16", "int32", "int64",
            "rune", "string", "uint", "uint8", "uint16", "uint32", "uint64",
            "uintptr", "any", "comparable", "fmt", "Println", "Printf", "Sprintf",
            "Errorf",
        ],
        **C_LIKE_COMMENTS,
        "string_delimiters": ["\"", "'", "`"],
    },
    "sql": {
        "extensions": [".sql"],
        "boolean": _both_cases(["true", "false", "null"]),
        "keywords": _both_cases([
            "select", "from", "where", "and", "or", "not", "in", "is", "like",
            "between", "exists", "join", "inner", "left", "right", "full",
            "outer", "cross", "on", "using", "group", "by", "order", "having",
            "limit", "offset", "union", "all", "distinct", "as", "asc", "desc",
            "insert", "into", "values", "update", "set", "delete", "returning",
            "case", "when", "then", "else", "end", "with", "recursive", "begin",
            "commit", "rollback", "transaction", "primary", "key", "foreign",
            "references", "unique", "default", "check", "constraint", "cascade",
            "if", "replace", "grant", "revoke",
        ]),
        "definitions": _both_cases([
            "create", "alter", "drop", "table", "view", "index", "function",
            "procedure", "trigger", "database", "schema", "type",
        ]),
        "builtins": _both_cases([
            "count", "sum", "avg", "min", "max", "coalesce", "nullif", "cast",
            "now", "lower", "upper", "length", "substr", "substring", "trim",
            "round", "abs", "int", "integer", "bigint", "smallint", "text",
            "varchar", "char", "boolean", "real", "float", "numeric", "decimal",
            "date", "time", "timestamp", "serial", "blob", "json", "jsonb",
        ]),
        "comment": "--",
        "block_comment": ("/*", "*/"),
        "string_delimiters": ["'", "\""],
    },
    "php": {
        "extensions": [".php", ".phtml"],
        "boolean": ["true", "false", "TRUE", "FALSE"],
        "keywords": [
            "abstract", "and", "as", "break", "case", "catch", "clone", "const",
            "continue", "declare", "default", "do", "echo", "else", "elseif",
            "empty", "enddeclare", "endfor", "endforeach", "endif", "endswitch",
            "endwhile", "extends", "final", "finally", "fn", "for", "foreach",
            "global", "goto", "if", "implements", "include", "include_once",
            "instanceof", "insteadof", "isset", "list", "match", "new", "null",
            "NULL", "or", "print", "private", "protected", "public", "readonly",
            "require", "require_once", "return", "static", "switch", "throw",
            "try", "unset", "use", "var", "while", "xor", "yield", "parent",
            "self",
        ],
        "definitions": [
            "function", "class", "interface", "trait", "enum", "namespace",
        ],
        "builtins": [
            "array", "string", "int", "float", "bool", "mixed", "void", "callable",
            "iterable", "object", "strlen", "count", "explode", "implode",
            "str_replace", "sprintf", "printf", "var_dump", "print_r",
            "array_map", "array_filter", "array_keys", "array_values",
            "in_array", "json_encode", "json_decode", "isset", "die", "exit",
        ],
        **C_LIKE_COMMENTS,
        "string_delimiters": ["\"", "'", "`"],
    },
    "kotlin": {
        "extensions": [".kt", ".kts"],
        "boolean": ["true", "false"],
        "keywords": [
            "as", "break", "by", "catch", "companion", "constructor", "continue",
            "crossinline", "data", "do", "else", "finally", "for", "get", "if",
            "import", "in", "init", "inline", "inner", "internal", "is", "lateinit",
            "null", "open", "operator", "out", "override", "package", "private",
            "protected", "public", "reified", "return", "sealed", "set", "super",
            "suspend", "this", "throw", "try", "typealias", "val", "var", "vararg",
            "when", "where", "while", "abstract", "annotation", "const", "enum",
            "final", "tailrec",
        ],
        "definitions": ["fun", "class", "interface", "object"],
        "builtins": [
            "println", "print", "listOf", "mutableListOf", "mapOf", "mutableMapOf",
            "setOf", "arrayOf", "emptyList", "lazy", "let", "also", "apply", "run",
            "with", "require", "check", "error", "TODO", "repeat", "String", "Int",
            "Long", "Double", "Float", "Boolean", "Char", "Unit", "Any", "Nothing",
            "List", "Map", "Set", "Array", "Pair",
        ],
        **C_LIKE_COMMENTS,
        "string_delimiters": ["\"", "'"],
        "multiline_strings": True,
    },
    "swift": {
        "extensions": [".swift"],
        "boolean": ["true", "false"],
        "keywords": [
            "as", "associatedtype", "async", "await", "break", "case", "catch",
            "continue", "default", "defer", "deinit", "do", "else", "fallthrough",
            "fileprivate", "for", "guard", "if", "import", "in", "init", "inout",
            "internal", "is", "let", "nil", "open", "operator", "override",
            "private", "public", "repeat", "rethrows", "return", "self", "Self",
            "some", "static", "subscript", "super", "switch", "throw", "throws",
            "try", "typealias", "var", "where", "while", "weak", "lazy", "mutating",
            "final", "convenience", "required",
        ],
        "definitions": [
            "func", "class", "struct", "enum", "protocol", "extension", "actor",
        ],
        "builtins": [
            "print", "debugPrint", "fatalError", "precondition", "assert", "min",
            "max", "abs", "zip", "stride", "map", "filter", "reduce", "Int",
            "Double", "Float", "String", "Bool", "Character", "Array",
            "Dictionary", "Set", "Optional", "Result", "Error", "Any", "AnyObject",
            "Void",
        ],
        **C_LIKE_COMMENTS,
        "string_delimiters": ["\""],
        "multiline_strings": True,
    },
    "ruby": {
        "extensions": [".rb", ".rake", ".gemspec", "Gemfile", "Rakefile"],
        "boolean": ["true", "false"],
        "keywords": [
            "alias", "and", "begin", "break", "case", "do", "else", "elsif", "end",
            "ensure", "for", "if", "in", "next", "nil", "not", "or", "redo",
            "rescue", "retry", "return", "self", "super", "then", "undef",
            "unless", "until", "when", "while", "yield", "__method__",
        ],
        "definitions": ["def", "class", "module"],
        "builtins": [
            "puts", "print", "p", "pp", "require", "require_relative", "include",
            "extend", "attr_accessor", "attr_reader", "attr_writer", "raise",
            "lambda", "proc", "loop", "each", "map", "select", "reject", "reduce",
            "new", "private", "protected", "public", "freeze", "to_s", "to_i",
            "Array", "Hash", "String", "Integer", "Float", "Symbol",
        ],
        "comment": "#",
        "string_delimiters": ["\"", "'", "`"],
    },
    "r": {
        "extensions": [".r", ".R", ".Rprofile"],
        "boolean": ["TRUE", "FALSE", "T", "F"],
        "keywords": [
            "if", "else", "repeat", "while", "for", "in", "next", "break",
            "return", "NULL", "NA", "NaN", "Inf", "NA_integer_", "NA_real_",
            "NA_character_",
        ],
        "definitions": ["function", "library", "require", "source"],
        "builtins": [
            "c", "list", "vector", "matrix", "data", "frame", "factor", "print",
            "cat", "paste", "paste0", "length", "nrow", "ncol", "sum", "mean",
            "median", "sd", "min", "max", "apply", "lapply", "sapply", "mapply",
            "seq", "rep", "names", "head", "tail", "summary", "str", "plot",
            "ggplot", "aes",
        ],
        "comment": "#",
        "string_delimiters": ["\"", "'"],
    },
    "dart": {
        "extensions": [".dart"],
        "boolean": ["true", "false"],
        "keywords": [
            "abstract", "as", "assert", "async", "await", "base", "break", "case",
            "catch", "const", "continue", "covariant", "default", "deferred", "do",
            "dynamic", "else", "export", "extends", "external", "factory", "final",
            "finally", "for", "get", "if", "implements", "import", "in", "interface",
            "is", "late", "library", "mixin", "new", "null", "on", "operator",
            "part", "required", "rethrow", "return", "sealed", "set", "show",
            "static", "super", "switch", "sync", "this", "throw", "try", "typedef",
            "var", "when", "while", "with", "yield",
        ],
        "definitions": ["class", "enum", "extension", "void"],
        "builtins": [
            "print", "int", "double", "num", "String", "bool", "List", "Map", "Set",
            "Future", "Stream", "Object", "Iterable", "Function", "Duration",
            "DateTime", "Widget", "BuildContext", "setState", "main",
        ],
        **C_LIKE_COMMENTS,
        "string_delimiters": ["\"", "'"],
        "multiline_strings": True,
    },
    "lua": {
        "extensions": [".lua"],
        "boolean": ["true", "false"],
        "keywords": [
            "and", "break", "do", "else", "elseif", "end", "for", "goto", "if",
            "in", "not", "or", "repeat", "return", "then", "until", "while", "nil",
        ],
        "definitions": ["function", "local"],
        "builtins": [
            "print", "pairs", "ipairs", "type", "tostring", "tonumber", "require",
            "error", "assert", "pcall", "xpcall", "select", "next", "rawget",
            "rawset", "setmetatable", "getmetatable", "unpack", "string", "table",
            "math", "io", "os", "coroutine", "vim",
        ],
        "comment": "--",
        "block_comment": ("--[[", "]]"),
        "string_delimiters": ["\"", "'"],
    },
    "shell": {
        "extensions": [".sh", ".bash", ".zsh", ".fish", ".ksh", ".bashrc",
                       ".bash_profile", ".zshrc", ".zprofile", ".profile",
                       "PKGBUILD", ".install", ".envrc"],
        "boolean": ["true", "false"],
        "keywords": [
            "if", "then", "else", "elif", "fi", "case", "esac", "for", "select",
            "while", "until", "do", "done", "in", "time", "coproc", "return",
            "break", "continue", "exit", "end", "begin", "switch", "not", "and",
            "or",
        ],
        "definitions": ["function", "local", "export", "declare", "readonly",
                        "alias", "set", "unset"],
        "builtins": [
            "echo", "printf", "read", "cd", "pwd", "source", "eval", "exec", "test",
            "shift", "trap", "wait", "kill", "jobs", "type", "command", "builtin",
            "getopts", "mkdir", "rm", "cp", "mv", "ls", "cat", "grep", "sed", "awk",
            "find", "xargs", "sort", "uniq", "head", "tail", "cut", "tr", "sudo",
            "git", "curl",
        ],
        "comment": "#",
        "string_delimiters": ["\"", "'", "`"],
    },
    "html": {
        "extensions": [".html", ".htm", ".xhtml", ".xml", ".svg", ".vue",
                       ".svelte"],
        "boolean": [],
        "keywords": [
            "html", "head", "body", "div", "span", "p", "a", "img", "ul", "ol", "li",
            "table", "tr", "td", "th", "thead", "tbody", "form", "input", "button",
            "label", "select", "option", "textarea", "h1", "h2", "h3", "h4", "h5",
            "h6", "header", "footer", "nav", "main", "section", "article", "aside",
            "meta", "link", "title", "br", "hr", "pre", "code", "em", "strong",
            "template", "slot", "svg", "path", "g", "canvas", "video", "audio",
            "iframe",
        ],
        "definitions": ["script", "style", "DOCTYPE", "doctype"],
        "builtins": [
            "id", "class", "href", "src", "alt", "type", "name", "value", "rel",
            "charset", "content", "width", "height", "lang", "onclick", "disabled",
            "placeholder", "action", "method",
        ],
        "comment": "",
        "block_comment": ("<!--", "-->"),
        "string_delimiters": ["\"", "'"],
    },
    "css": {
        "extensions": [".css", ".scss", ".sass", ".less"],
        "boolean": [],
        "keywords": [
            "important", "inherit", "initial", "unset", "none", "auto", "block",
            "inline", "flex", "grid", "absolute", "relative", "fixed", "sticky",
            "solid", "dashed", "hidden", "visible", "bold", "normal", "center",
            "left", "right", "top", "bottom", "transparent",
        ],
        "definitions": [
            "media", "import", "keyframes", "font", "face", "supports", "mixin",
            "include", "extend", "use", "root",
        ],
        "builtins": [
            "color", "background", "margin", "padding", "border", "display",
            "position", "width", "height", "font", "size", "weight", "family",
            "content", "transition", "transform", "opacity", "rgb", "rgba", "hsl",
            "var", "calc", "url", "min", "max",
        ],
        "comment": "",
        "block_comment": ("/*", "*/"),
        "string_delimiters": ["\"", "'"],
    },
    "scala": {
        "extensions": [".scala", ".sc"],
        "boolean": ["true", "false"],
        "keywords": [
            "abstract", "case", "catch", "do", "else", "extends", "final",
            "finally", "for", "forSome", "if", "implicit", "import", "lazy",
            "match", "new", "null", "override", "package", "private", "protected",
            "return", "sealed", "super", "this", "throw", "try", "val", "var",
            "while", "with", "yield", "given", "using", "then", "end", "export",
        ],
        "definitions": ["def", "class", "object", "trait", "type", "enum"],
        "builtins": [
            "println", "print", "List", "Map", "Set", "Seq", "Vector", "Option",
            "Some", "None", "Either", "Left", "Right", "Future", "Int", "Long",
            "Double", "String", "Boolean", "Unit", "Any", "Nothing",
        ],
        **C_LIKE_COMMENTS,
        "string_delimiters": ["\"", "'"],
        "multiline_strings": True,
    },
    "perl": {
        "extensions": [".pl", ".pm", ".t"],
        "boolean": [],
        "keywords": [
            "if", "elsif", "else", "unless", "while", "until", "for", "foreach",
            "do", "last", "next", "redo", "return", "my", "our", "local", "use",
            "no", "require", "package", "and", "or", "not", "eq", "ne", "lt", "gt",
            "le", "ge", "cmp", "undef", "wantarray",
        ],
        "definitions": ["sub"],
        "builtins": [
            "print", "printf", "say", "die", "warn", "open", "close", "chomp",
            "chop", "split", "join", "push", "pop", "shift", "unshift", "keys",
            "values", "each", "exists", "delete", "defined", "scalar", "ref",
            "bless", "map", "grep", "sort", "length", "substr", "sprintf",
        ],
        "comment": "#",
        "string_delimiters": ["\"", "'"],
    },
    "haskell": {
        "extensions": [".hs", ".lhs"],
        "boolean": ["True", "False"],
        "keywords": [
            "case", "of", "if", "then", "else", "let", "in", "where", "do",
            "deriving", "infix", "infixl", "infixr", "qualified", "as", "hiding",
            "forall", "mdo", "proc", "rec",
        ],
        "definitions": [
            "module", "import", "data", "type", "newtype", "class", "instance",
        ],
        "builtins": [
            "Int", "Integer", "Double", "Float", "Char", "String", "Bool", "Maybe",
            "Just", "Nothing", "Either", "Left", "Right", "IO", "Monad", "Functor",
            "Show", "Eq", "Ord", "map", "filter", "foldr", "foldl", "putStrLn",
            "print", "return", "pure", "show", "read", "head", "tail", "length",
            "fmap", "mapM_",
        ],
        "comment": "--",
        "block_comment": ("{-", "-}"),
        "string_delimiters": ["\""],
    },
    "zig": {
        "extensions": [".zig", ".zon"],
        "boolean": ["true", "false"],
        "keywords": [
            "addrspace", "align", "allowzero", "and", "anyframe", "asm", "async",
            "await", "break", "catch", "comptime", "const", "continue", "defer",
            "else", "errdefer", "export", "extern", "for", "if", "inline",
            "noalias", "noinline", "nosuspend", "null", "or", "orelse", "packed",
            "pub", "resume", "return", "suspend", "switch", "threadlocal", "try",
            "undefined", "unreachable", "usingnamespace", "var", "volatile",
            "while",
        ],
        "definitions": ["fn", "struct", "enum", "union", "error", "opaque", "test"],
        "builtins": [
            "std", "u8", "u16", "u32", "u64", "u128", "usize", "i8", "i16", "i32",
            "i64", "i128", "isize", "f16", "f32", "f64", "bool", "void",
            "noreturn", "type", "anyerror", "anytype", "anyopaque",
            "comptime_int", "comptime_float",
        ],
        "comment": "//",
        "string_delimiters": ["\"", "'"],
    },
    "elixir": {
        "extensions": [".ex", ".exs", ".heex"],
        "boolean": ["true", "false"],
        "keywords": [
            "do", "end", "fn", "case", "cond", "if", "else", "unless", "with",
            "for", "receive", "after", "try", "catch", "rescue", "raise", "when",
            "in", "and", "or", "not", "nil", "quote", "unquote", "import", "alias",
            "require", "use",
        ],
        "definitions": ["def", "defp", "defmodule", "defmacro", "defstruct",
                        "defprotocol", "defimpl"],
        "builtins": [
            "IO", "puts", "inspect", "Enum", "Map", "List", "String", "Kernel",
            "Agent", "Task", "GenServer", "Process", "spawn", "send", "self",
        ],
        "comment": "#",
        "string_delimiters": ["\"", "'"],
        "multiline_strings": True,
    },
    "json": {
        "extensions": [".json", ".jsonc", ".json5", ".geojson", ".ipynb"],
        "boolean": ["true", "false"],
        "keywords": ["null"],
        "definitions": [],
        "builtins": [],
        **C_LIKE_COMMENTS,
        "string_delimiters": ["\""],
    },
    "toml": {
        "extensions": [".toml", "Cargo.lock", "uv.lock"],
        "boolean": ["true", "false"],
        "keywords": ["inf", "nan"],
        "definitions": [],
        "builtins": [],
        "comment": "#",
        "string_delimiters": ["\"", "'"],
        "multiline_strings": True,
    },
    "yaml": {
        "extensions": [".yaml", ".yml"],
        "boolean": ["true", "false", "True", "False", "yes", "no", "on", "off"],
        "keywords": ["null"],
        "definitions": [],
        "builtins": [],
        "comment": "#",
        "string_delimiters": ["\"", "'"],
    },
}

# Names that follow these definition words are coloured as names
MORE_NAME_FOLLOWS = {
    "proc", "func", "fun", "method", "iterator", "template", "macro",
    "converter", "interface", "record", "protocol", "extension", "actor",
    "sub", "defp", "defmodule", "defmacro", "module", "data", "newtype",
}

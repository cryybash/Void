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

"""Search and replace state. All replacements go through the document's edit API.

Patterns are Python `re` syntax (decision D9: Python-style, which nim-regex
also follows), plus a few Vim conveniences:

* `\\<` and `\\>`: start / end of a word (what `*` searches for).
* `\\c` / `\\C` anywhere: ignore / match case for this pattern.
* Otherwise `ignorecase`, and with it `smartcase` (an upper-case letter in the
  pattern makes it case-sensitive), as in Vim.

Matches never cross a line break. Replacements are `re` templates: `\\1`,
`\\g<name>`, `\\0` or `\\g<0>` for the whole match, `\\n` splits the line.
"""

import re

from void.config.settings import settings


class PatternError(ValueError):
    """The pattern or the replacement is not valid; the message says why."""


def _has_upper(query):
    """Vim's smartcase test: an upper-case letter not right after a backslash."""
    i = 0
    while i < len(query):
        if query[i] == "\\":
            i += 2
            continue
        if query[i].isupper():
            return True
        i += 1
    return False


def compile_pattern(query, ignorecase=None, smartcase=None):
    """The compiled pattern for what the user typed. Raises PatternError."""
    if ignorecase is None:
        ignorecase = settings["ignorecase"]
    if smartcase is None:
        smartcase = settings["smartcase"]
    out = []
    case = None
    i = 0
    while i < len(query):
        ch = query[i]
        if ch == "\\" and i + 1 < len(query):
            nxt = query[i + 1]
            if nxt == "<":
                out.append(r"\b(?=\w)")
            elif nxt == ">":
                out.append(r"\b(?<=\w)")
            elif nxt == "c":
                case = True
            elif nxt == "C":
                case = False
            else:
                out.append(ch + nxt)
            i += 2
        else:
            out.append(ch)
            i += 1
    if case is None:
        case = ignorecase and not (smartcase and _has_upper(query))
    try:
        return re.compile("".join(out), re.IGNORECASE if case else 0)
    except re.error as e:
        raise PatternError(f"invalid pattern: {e.msg}") from None
    except (OverflowError, RecursionError):
        raise PatternError("invalid pattern: too complex") from None


def literal_pattern(text, whole_word=(False, False)):
    """The pattern text that searches for `text` literally (for * and #)."""
    return ((r"\<" if whole_word[0] else "") + re.escape(text)
            + (r"\>" if whole_word[1] else ""))


def make_template(replacement):
    """A replacement in `re` template syntax, with `\\0` meaning the whole match."""
    out = []
    i = 0
    while i < len(replacement):
        ch = replacement[i]
        if ch == "\\" and i + 1 < len(replacement):
            nxt = replacement[i + 1]
            out.append(r"\g<0>" if nxt == "0" and not replacement[i + 2:i + 3].isdigit()
                       else ch + nxt)
            i += 2
        else:
            out.append(ch)
            i += 1
    return "".join(out)


def split_unescaped(text, sep="/"):
    """Split on `sep` where it isn't escaped with a backslash; `\\/` becomes `/`."""
    parts, cur = [], []
    i = 0
    while i < len(text):
        ch = text[i]
        if ch == "\\" and i + 1 < len(text):
            if text[i + 1] == sep:
                cur.append(sep)
            else:
                cur.append(text[i:i + 2])
            i += 2
            continue
        if ch == sep:
            parts.append("".join(cur))
            cur = []
        else:
            cur.append(ch)
        i += 1
    parts.append("".join(cur))
    return parts


_SPECIAL = set(".^$*+?{}[]\\|()")


def _literal_text(pattern):
    """The plain text a compiled pattern matches, if it has no regex syntax and
    is case-sensitive (then str methods give the same matches, much faster)."""
    text = pattern.pattern
    if pattern.flags & re.IGNORECASE or not text or any(ch in _SPECIAL for ch in text):
        return None
    return text


class SearchState:
    def __init__(self):
        self.reset()

    def reset(self):
        self.query = ""
        self.pattern = None
        self.smart = True          # smartcase applies (not for * and #, as in Vim)
        self.matches = []          # (row, col) of every match, in order
        self.ends = []             # end column of each match
        self.match_index = -1
        self.active = False        # highlight matches
        self.confirming = False
        self.replacement = ""
        self.template = ""
        self.replaced_count = 0
        self.confirm_rev = None    # undo step the confirm session is building
        self.direction = 1         # n searches forward (/, *) or backward (?, #)
        self.preview = None        # pattern being typed (incremental highlight)
        self._key = None           # (document, revision, pattern) the matches are for
        self.last_row = 0          # last line a substitute changed (for the cursor)
        self.lines_changed = 0

    # -- the pattern -----------------------------------------------------------

    literal = staticmethod(literal_pattern)

    def set_query(self, query, smart=True):
        """Compile and remember `query` (raises PatternError, keeping the old one)."""
        pattern = compile_pattern(query, smartcase=None if smart else False)
        self.query, self.pattern, self.smart = query, pattern, smart
        self._key = None

    def _doc_key(self, doc):
        return (id(doc), doc.rev, self.pattern)

    def find_all(self, doc, query=None, rows=None, first_only=False, smart=True):
        """Find every match (of `query`, or of the current pattern) in `rows`
        (default: the whole document). An empty query turns searching off."""
        if query is not None:
            if not query:
                self.query, self.pattern = "", None
                self.matches, self.ends = [], []
                self.match_index = -1
                self.active = False
                return
            self.set_query(query, smart)
        self.match_index = -1
        if self.pattern is None:
            self.matches, self.ends = [], []
            return
        search, finditer = self.pattern.search, self.pattern.finditer
        lines = doc.lines
        matches, ends = [], []
        literal = _literal_text(self.pattern)
        if literal is not None:          # plain text: str.find, several times faster
            self._find_literal(lines, literal, rows, first_only, matches, ends)
            self.matches, self.ends = matches, ends
            self.active = True
            self._key = self._doc_key(doc) if rows is None else None
            return
        for row in range(len(lines)) if rows is None else rows:
            line = lines[row]
            if search(line) is None:
                continue
            for m in finditer(line):
                matches.append((row, m.start()))
                ends.append(m.end())
                if first_only:
                    break
        self.matches, self.ends = matches, ends
        self.active = True
        self._key = self._doc_key(doc) if rows is None else None

    @staticmethod
    def _find_literal(lines, text, rows, first_only, matches, ends):
        n = len(text)
        if rows is None:
            rows = [i for i, line in enumerate(lines) if text in line]
        for row in rows:
            line = lines[row]
            col = line.find(text)
            while col != -1:
                matches.append((row, col))
                ends.append(col + n)
                if first_only:
                    break
                col = line.find(text, col + n)        # matches never overlap

    def ensure(self, doc):
        """Search again if the document changed since the matches were found."""
        if self.pattern is not None and self._key != self._doc_key(doc):
            self.find_all(doc)

    def is_fresh(self, doc):
        return self.pattern is not None and self._key == self._doc_key(doc)

    def line_spans(self, line, pattern=None):
        """(start, end) of each match in one line, for drawing."""
        pattern = pattern or self.pattern
        if pattern is None:
            return []
        return [(m.start(), m.end()) for m in pattern.finditer(line)]

    def find_next(self, doc, pos, forward=True, pattern=None):
        """The first match after (or before) `pos`, wrapping, found lazily line
        by line (incremental search on any file size). Returns (row, col) or None."""
        pattern = pattern or self.pattern
        if pattern is None:
            return None
        lines = doc.lines
        n = len(lines)
        row, col = pos
        for i in range(n + 1):
            r = (row + i if forward else row - i) % n
            line = lines[r]
            if pattern.search(line) is None:
                continue
            starts = [m.start() for m in pattern.finditer(line)]
            if forward:
                hits = [c for c in starts if i or c > col] if i < n else starts
                if hits:
                    return (r, hits[0])
            else:
                hits = [c for c in starts if i or c < col] if i < n else starts
                if hits:
                    return (r, hits[-1])
        return None

    # -- moving between matches ------------------------------------------------

    def next_from(self, pos):
        """First match after `pos` (wrapping); makes it the current match."""
        if not self.matches:
            return None
        for i, m in enumerate(self.matches):
            if m > pos:
                self.match_index = i
                return m
        self.match_index = 0
        return self.matches[0]

    def prev_from(self, pos):
        """Last match before `pos` (wrapping); makes it the current match."""
        if not self.matches:
            return None
        for i in range(len(self.matches) - 1, -1, -1):
            if self.matches[i] < pos:
                self.match_index = i
                return self.matches[i]
        self.match_index = len(self.matches) - 1
        return self.matches[-1]

    @property
    def current(self):
        if 0 <= self.match_index < len(self.matches):
            return self.matches[self.match_index]
        return None

    def match_info(self, doc=None):
        if doc is not None and self._key is not None and not self.is_fresh(doc):
            return ""                  # text changed since: n searches again
        if not self.matches:
            return "[no matches]"
        if self.match_index < 0:
            return f"[{len(self.matches)}]"
        return f"[{self.match_index + 1}/{len(self.matches)}]"

    # -- replacing ---------------------------------------------------------------

    def replace_all(self, doc, replacement):
        """Replace every match of the current pattern. Returns the match count."""
        if not self.matches or self.pattern is None:
            return 0
        return self.substitute(doc, self.query, replacement, smart=self.smart)

    def substitute(self, doc, query, replacement, rows=None, every=True, count_only=False,
                   smart=True):
        """Replace the matches of `query` in `rows` (default: all) in one pass:
        every match in a line, or only the first (`every=False`). Returns the
        number of replacements (only counted with `count_only`).

        Lines that stay single lines go to the document as one compact undo
        record (`LineBlock`); a replacement with a line break is applied as
        ordinary edits, bottom-up. Raises PatternError for a bad pattern or
        replacement.
        """
        self.reset()
        if not query:
            return 0
        pattern = compile_pattern(query, smartcase=None if smart else False)
        template = make_template(replacement)
        lines = doc.lines
        literal = _literal_text(pattern)
        if literal is not None and "\\" not in replacement and every and not count_only:
            return self._substitute_literal(doc, literal, replacement, rows)
        search = pattern.search
        rows = [r for r in (range(len(lines)) if rows is None else rows) if search(lines[r])]
        if not rows:
            return 0
        new_lines, count = [], 0
        try:
            for r in rows:
                text, n = pattern.subn(template, lines[r], count=0 if every else 1)
                new_lines.append(text)
                count += n
        except (re.error, IndexError) as e:
            raise PatternError(f"invalid replacement: {getattr(e, 'msg', e)}") from None
        if count_only:
            return count
        self.lines_changed = sum(1 for r, t in zip(rows, new_lines) if t != lines[r])
        self.last_row = rows[-1] + sum(t.count("\n") for t in new_lines)
        if any("\n" in t for t in new_lines):
            doc.begin()
            try:
                for r, text in reversed(list(zip(rows, new_lines))):
                    doc.replace((r, 0), (r, len(lines[r])), text)
            finally:
                doc.commit()
        else:
            doc.replace_lines(rows, new_lines)
        return count

    def _substitute_literal(self, doc, query, replacement, rows):
        """The common case (`:%s/foo/bar/g` with plain text) at C speed: each
        line holding the text is rebuilt once by `str.replace`, which matches
        left to right without overlaps, exactly like the regex would."""
        lines = doc.lines
        if rows is None:
            rows = [i for i, line in enumerate(lines) if query in line]
        else:
            rows = [r for r in rows if query in lines[r]]
        if not rows:
            return 0
        old = [lines[i] for i in rows]
        count = sum(line.count(query) for line in old)
        new_lines = [line.replace(query, replacement) for line in old]
        self.lines_changed = len(rows) if query != replacement else 0
        self.last_row = rows[-1]
        doc.replace_lines(rows, new_lines)
        return count

    def start_confirm(self, doc, query, replacement, rows=None, every=True, smart=True):
        """Begin a confirmed replace (`/find/repl/gc`, `:s///c`). Returns the
        number of matches to ask about. Raises PatternError."""
        template = make_template(replacement)
        self.find_all(doc, query, rows=rows, first_only=not every, smart=smart)
        try:
            self.pattern.sub(template, "")            # catches bad escapes early
        except re.error as e:
            raise PatternError(f"invalid replacement: {e.msg}") from None
        except IndexError as e:                       # \g<name> for an unknown group
            raise PatternError(f"invalid replacement: {e}") from None
        self.replacement, self.template = replacement, template
        if self.matches:
            self.confirming = True
            self.match_index = 0
            self.confirm_rev = None
            self.replaced_count = 0
        return len(self.matches)

    # Confirm mode walks forward through the match list found at the start.
    # Replacing a match shifts the later matches; nothing is searched again,
    # so a replacement containing the pattern can never be matched.

    def _replace_at(self, doc, i):
        row, col = self.matches[i]
        line = doc[row]
        m = self.pattern.match(line, col)
        if m is None:
            return None
        try:
            new = m.expand(self.template)
        except (re.error, IndexError):
            new = m.group(0)
        doc.replace((row, col), (row, m.end()), new)
        return row, m.end(), new

    def _shift_after(self, i, row, old_end, new, col):
        """Move the matches after index `i` past a replacement on `row`."""
        breaks = new.count("\n")
        tail = len(new) - new.rfind("\n") - 1 if breaks else None
        delta = len(new) - (old_end - col)
        for j in range(i, len(self.matches)):
            r, c = self.matches[j]
            e = self.ends[j]
            if r == row:
                if breaks:
                    self.matches[j] = (row + breaks, c - old_end + tail)
                    self.ends[j] = e - old_end + tail
                else:
                    self.matches[j] = (r, c + delta)
                    self.ends[j] = e + delta
            elif breaks:
                self.matches[j] = (r + breaks, c)

    def replace_current(self, doc):
        """Replace the current match. Returns True while matches remain."""
        i = self.match_index
        col = self.matches[i][1]
        done = self._replace_at(doc, i)
        del self.matches[i]
        del self.ends[i]
        if done is not None:
            self.replaced_count += 1
            self.last_row = done[0] + done[2].count("\n")
            self._shift_after(i, done[0], done[1], done[2], col)
        return self.match_index < len(self.matches)

    def skip_current(self):
        """Move past the current match. Returns True while matches remain."""
        self.match_index += 1
        return self.match_index < len(self.matches)

    def replace_remaining(self, doc):
        """Replace the current match and every one after it (not skipped ones)."""
        n = 0
        if self.match_index < len(self.matches):
            self.last_row = self.matches[-1][0]
        for i in range(len(self.matches) - 1, self.match_index - 1, -1):
            if self._replace_at(doc, i) is not None:
                n += 1
        self.replaced_count += n
        del self.matches[self.match_index:]
        del self.ends[self.match_index:]
        return n

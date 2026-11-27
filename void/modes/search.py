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

"""Search and replace state. All replacements go through the document's edit API."""


class SearchState:
    def __init__(self):
        self.reset()

    def reset(self):
        self.query = ""
        self.matches = []
        self.match_index = -1
        self.active = False
        self.confirming = False
        self.replacement = ""
        self.replaced_count = 0
        self.confirm_rev = None    # undo step the confirm session is building

    def find_all(self, doc, query):
        self.query = query
        self.matches = []
        self.match_index = -1

        if not query:
            self.active = False
            return

        for row_idx in range(len(doc)):
            line = doc[row_idx]
            col = 0
            while col <= len(line) - len(query):
                pos = line.find(query, col)
                if pos == -1:
                    break
                self.matches.append((row_idx, pos))
                col = pos + len(query)  # matches never overlap

        self.active = True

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

    def match_info(self):
        if not self.matches:
            return "[no matches]"
        return f"[{self.match_index + 1}/{len(self.matches)}]"

    # -- replacing ---------------------------------------------------------------

    def _replace_at(self, doc, row, col, replacement):
        doc.replace((row, col), (row, col + len(self.query)), replacement)

    def replace_all(self, doc, replacement):
        """Replace every match, one pass per changed line (one undo edit per line)."""
        if not self.matches or not self.query:
            return 0
        qlen = len(self.query)

        def new_lines():
            matches = self.matches
            i, n = 0, len(matches)
            while i < n:
                row = matches[i][0]
                line = doc[row]
                parts, prev = [], 0
                while i < n and matches[i][0] == row:
                    col = matches[i][1]
                    parts.append(line[prev:col])
                    parts.append(replacement)
                    prev = col + qlen
                    i += 1
                parts.append(line[prev:])
                yield row, "".join(parts)

        count = len(self.matches)
        doc.replace_lines(new_lines())
        self.reset()
        return count

    # Confirm mode (/find/replace/gc) walks forward through the match list
    # found at the start. Replacing a match shifts the later matches on the
    # same line; nothing is searched again, so a replacement containing the
    # query can never be matched.

    def replace_current(self, doc):
        """Replace the current match. Returns True while matches remain."""
        row, col = self.matches[self.match_index]
        self._replace_at(doc, row, col, self.replacement)
        self.replaced_count += 1
        delta = len(self.replacement) - len(self.query)
        del self.matches[self.match_index]
        for i in range(self.match_index, len(self.matches)):
            r, c = self.matches[i]
            if r != row:
                break
            self.matches[i] = (r, c + delta)
        return self.match_index < len(self.matches)

    def skip_current(self):
        """Move past the current match. Returns True while matches remain."""
        self.match_index += 1
        return self.match_index < len(self.matches)

    def replace_remaining(self, doc):
        """Replace the current match and every one after it (not skipped ones)."""
        remaining = self.matches[self.match_index:]
        for row, col in reversed(remaining):
            self._replace_at(doc, row, col, self.replacement)
        self.replaced_count += len(remaining)
        del self.matches[self.match_index:]
        return len(remaining)

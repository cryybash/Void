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

import curses
from void.config.keys import TAB_WIDTH
from void.ui import messages
from void.core.textwidth import col_to_x, render_segment, x_to_col
from void.config.colors import (COLOR_KEYWORD, COLOR_STRING, COLOR_COMMENT,
                           COLOR_NUMBER, COLOR_BUILTIN, COLOR_DECORATOR,
                           COLOR_LINE_NUM, COLOR_NORMAL, COLOR_STATUS,
                           COLOR_DEFINITION, COLOR_FUNC_NAME, COLOR_INDENT_GUIDE,
                           COLOR_TAB_ACTIVE, COLOR_TAB_INACTIVE, COLOR_SEARCH_MATCH,
                           COLOR_SEARCH_CURRENT, COLOR_CURSOR_LINE, COLOR_VISUAL_SELECT,
                           COLOR_INDENT_ACTIVE, COLOR_MATCH_PAIR, COLOR_MATCH_BOOL,
                           COLOR_ERROR)


def safe_curs_set(visibility):
    """curs_set that tolerates terminals which can't hide/show the cursor."""
    try:
        curses.curs_set(visibility)
    except curses.error:
        pass


# curses safety guards
def safe_addstr(stdscr, row, col, text, attr=0):
    try:
        stdscr.addstr(row, col, text, attr)
    except curses.error:
        pass

# curses safety guards
def safe_addch(stdscr, row, col, ch, attr=0):
    try:
        stdscr.addch(row, col, ch, attr)
    except curses.error:
        pass


def term_color(n):
    """Map a colour number to one the terminal supports.

    Bright colours 8-15 fall back to their base colour on 8-colour terminals;
    256-colour indexes fall back to the default colour (-1).
    """
    if n < 0:
        return n
    colors = getattr(curses, "COLORS", 0)
    if n < colors:
        return n
    if 8 <= n < 16 and n - 8 < colors:
        return n - 8
    return -1


def init_pair_safe(pair, fg, bg):
    """init_pair that never crashes on limited terminals."""
    try:
        if not curses.has_colors() or pair >= curses.COLOR_PAIRS:
            return
        curses.init_pair(pair, term_color(fg), term_color(bg))
    except (curses.error, ValueError):
        pass


def start_colors():
    """start_color + default background, tolerant of terminals without colour."""
    try:
        if not curses.has_colors():
            return False
        curses.start_color()
    except curses.error:
        return False
    try:
        curses.use_default_colors()
    except curses.error:
        pass
    return True


# Initialize curses color pairs once at startup
def init_colors():
    if not start_colors():
        return

    # Normal 0-7: BLACK, RED, GREEN, YELLOW, BLUE, MAGENTA, CYAN, WHITE
    # Bright 8-15: same but brighter variants (mapped down on 8-colour terminals)
    BRIGHT_BLACK = 8
    BRIGHT_GREEN = 10
    BRIGHT_YELLOW = 11
    BRIGHT_MAGENTA = 13
    BRIGHT_CYAN = 14
    CURSOR_LINE_BG = 235  # dark grey on 256-colour terminals, none otherwise

    init_pair_safe(COLOR_KEYWORD, curses.COLOR_RED, -1)
    init_pair_safe(COLOR_STRING, curses.COLOR_GREEN, -1)
    init_pair_safe(COLOR_COMMENT, BRIGHT_GREEN, -1)
    init_pair_safe(COLOR_NUMBER, curses.COLOR_YELLOW, -1)
    init_pair_safe(COLOR_BUILTIN, curses.COLOR_MAGENTA, -1)
    init_pair_safe(COLOR_DECORATOR, curses.COLOR_YELLOW, -1)
    init_pair_safe(COLOR_LINE_NUM, BRIGHT_BLACK, -1)
    init_pair_safe(COLOR_NORMAL, curses.COLOR_WHITE, -1)
    init_pair_safe(COLOR_STATUS, curses.COLOR_BLACK, curses.COLOR_WHITE)
    init_pair_safe(COLOR_DEFINITION, BRIGHT_MAGENTA, -1)
    init_pair_safe(COLOR_FUNC_NAME, BRIGHT_CYAN, -1)
    init_pair_safe(COLOR_INDENT_GUIDE, BRIGHT_BLACK, -1)
    init_pair_safe(COLOR_TAB_ACTIVE, curses.COLOR_BLACK, BRIGHT_CYAN)
    init_pair_safe(COLOR_TAB_INACTIVE, curses.COLOR_WHITE, -1)
    init_pair_safe(COLOR_SEARCH_MATCH, curses.COLOR_BLACK, curses.COLOR_YELLOW)
    init_pair_safe(COLOR_SEARCH_CURRENT, curses.COLOR_YELLOW, BRIGHT_GREEN)
    init_pair_safe(COLOR_CURSOR_LINE, -1, CURSOR_LINE_BG)
    init_pair_safe(COLOR_VISUAL_SELECT, curses.COLOR_BLACK, curses.COLOR_BLUE)
    init_pair_safe(COLOR_INDENT_ACTIVE, curses.COLOR_BLUE, -1)
    init_pair_safe(COLOR_MATCH_PAIR, BRIGHT_YELLOW, -1)
    init_pair_safe(COLOR_MATCH_BOOL, curses.COLOR_YELLOW, -1)
    init_pair_safe(COLOR_ERROR, curses.COLOR_WHITE, curses.COLOR_RED)


def draw_text_span(stdscr, screen_row, line, col_start, col_end, view_x, ln_width, max_cols, attr):
    """Draw line[col_start:col_end] where it sits on screen, clipped to the view."""
    if col_end <= col_start:
        return
    start_x = col_to_x(line, col_start, TAB_WIDTH)
    offset, text, _ = render_segment(line[col_start:col_end], start_x, view_x,
                                     max_cols - ln_width, TAB_WIDTH)
    if text:
        safe_addstr(stdscr, screen_row, ln_width + offset, text, attr)


def draw_tab_bar(stdscr, tab_manager, n_cols):
    col = 0
    for i, tab in enumerate(tab_manager.tabs):
        name = f" {tab.display_name} "
        if i == tab_manager.active_index:
            color = stdscr.color(COLOR_TAB_ACTIVE)
        else:
            color = stdscr.color(COLOR_TAB_INACTIVE) | curses.A_DIM
        if col + len(name) < n_cols:
            safe_addstr(stdscr, 0, col, name, color)
            col += len(name)


def draw_indent_guides(stdscr, buffer, window, editor_rows, ln_width, max_cols, cursor_row=None, cursor_col=None, row_offset=0):
    tab_width = TAB_WIDTH

    # Figure out which indent level the cursor belongs to
    active_level = -1
    if cursor_row is not None:
        cursor_line = buffer[cursor_row] if cursor_row < len(buffer) else ""
        if cursor_line.strip():
            cursor_indent = len(cursor_line) - len(cursor_line.lstrip())
        else:
            # On a blank line, look at surrounding context
            cursor_indent = 0
            for look in range(cursor_row + 1, min(cursor_row + 50, len(buffer))):
                if buffer[look].strip():
                    cursor_indent = len(buffer[look]) - len(buffer[look].lstrip())
                    break
            for look in range(cursor_row - 1, max(cursor_row - 50, -1), -1):
                if buffer[look].strip():
                    above = len(buffer[look]) - len(buffer[look].lstrip())
                    cursor_indent = min(cursor_indent, above) if cursor_indent > 0 else above
                    break

        if cursor_indent > 0:
            active_level = (cursor_indent - 1) // tab_width

        # Also highlight if cursor is physically sitting on a guide
        if cursor_col is not None and cursor_col % tab_width == 0:
            guide_level = cursor_col // tab_width
            cursor_line_indent = len(cursor_line) - len(cursor_line.lstrip()) if cursor_line.strip() else cursor_indent
            if guide_level < cursor_line_indent // tab_width:
                active_level = guide_level

    # Find the range of the active block (how far up/down the active guide extends)
    active_top = -1
    active_bot = -1
    if active_level >= 0 and cursor_row is not None:
        required_indent = (active_level + 1) * tab_width

        # Scan upward to find block start
        active_top = cursor_row
        for row in range(cursor_row - 1, -1, -1):
            line = buffer[row]
            if line.strip():
                line_indent = len(line) - len(line.lstrip())
                if line_indent < required_indent:
                    break
                active_top = row
            else:
                active_top = row  # blank lines inside blocks are included

        # Scan downward to find block end
        active_bot = cursor_row
        for row in range(cursor_row + 1, len(buffer)):
            line = buffer[row]
            if line.strip():
                line_indent = len(line) - len(line.lstrip())
                if line_indent < required_indent:
                    break
                active_bot = row
            else:
                active_bot = row

    # Draw the guides (positions are display columns, so tabs line up)
    visible_lines = buffer[window.row:window.row + editor_rows]

    for screen_row, line in enumerate(visible_lines):
        buf_row = window.row + screen_row

        if line.strip():
            indent = len(line) - len(line.lstrip())
        else:
            indent = 0
            for look in range(buf_row + 1, min(buf_row + 50, len(buffer))):
                if buffer[look].strip():
                    indent = len(buffer[look]) - len(buffer[look].lstrip())
                    break
            for look in range(buf_row - 1, max(buf_row - 50, -1), -1):
                if buffer[look].strip():
                    above_indent = len(buffer[look]) - len(buffer[look].lstrip())
                    indent = min(indent, above_indent) if indent > 0 else above_indent
                    break

        indent_x = col_to_x(line, indent, tab_width) if line.strip() else indent
        num_guides = indent_x // tab_width
        for level in range(num_guides):
            x = level * tab_width
            col = ln_width + x - window.col
            if col < ln_width or col >= max_cols:
                continue
            char_index = x_to_col(line, x, tab_width)
            if char_index < len(line) and line[char_index] not in " \t":
                continue

            # Determine if this guide segment should be highlighted
            is_active = (level == active_level and active_top <= buf_row <= active_bot)

            if is_active:
                attr = stdscr.color(COLOR_INDENT_ACTIVE) | curses.A_BOLD
            else:
                attr = stdscr.color(COLOR_INDENT_GUIDE) | curses.A_DIM

            safe_addch(stdscr, screen_row + row_offset, col, curses.ACS_VLINE, attr)



# Calculate width needed for line numbers
def line_num_width(buffer):
    return len(str(len(buffer))) + 1  # +1 for padding space

def draw_line_number(stdscr, row, line_number, width):
    num_str = str(line_number).rjust(width - 1) + " "
    safe_addstr(stdscr, row, 0, num_str, stdscr.color(COLOR_LINE_NUM))

def draw_line(stdscr, row, col_offset, tokens, max_cols, bg_attr=None, view_x=0):
    """Draw a line's syntax tokens, scrolled horizontally by view_x display
    columns. Tabs and wide characters are laid out by display width."""
    view_width = max_cols - col_offset
    x = 0
    for text, color in tokens:
        if x >= view_x + view_width:
            break
        offset, visible, x = render_segment(text, x, view_x, view_width, TAB_WIDTH)
        if not visible:
            continue
        attr = stdscr.color(color)
        if bg_attr is not None:
            attr |= bg_attr
        safe_addstr(stdscr, row, col_offset + offset, visible, attr)


def draw_editor_lines(stdscr, buffer, window, cursor, editor_rows, ln_width, highlighter,
                      row_offset=1):
    last = min(window.row + editor_rows, len(buffer))
    for buf_row in range(window.row, last):
        bg = curses.A_BOLD if buf_row == cursor.row else None
        draw_line(stdscr, buf_row - window.row + row_offset, ln_width,
                  highlighter.tokens(buf_row), window.n_cols, bg, view_x=window.col)


def draw_status_bar(stdscr, row, window, cursor, filename, modified, mode, search_info="",
                    display_col=None, width=None):
    width = width or window.n_cols + 1
    msg = messages.current()
    if msg is not None:
        level, text = msg
        attr = stdscr.color(COLOR_ERROR if level == "error" else COLOR_STATUS)
        safe_addstr(stdscr, row, 0, (" " + text)[:width - 1].ljust(width - 1), attr)
        return

    mode_display = f" -- {mode.upper()} -- "
    mod_indicator = " [+]" if modified else ""
    search_display = f" {search_info}" if search_info else ""
    left_side = f"{mode_display} {filename}{mod_indicator}{search_display}"
    col_display = cursor.col + 1 if display_col is None else display_col + 1
    right_side = f"Ln {cursor.row + 1}, Col {col_display} "

    # MIDDLE PADDING TO FILL FULL WIDTH
    padding = width - len(left_side) - len(right_side)
    status = left_side + " " * max(padding, 1) + right_side

    safe_addstr(stdscr, row, 0, status, stdscr.color(COLOR_STATUS))

def draw_search_highlights(stdscr, buffer, window, editor_rows, ln_width, max_cols, search_state, row_offset=0):
    """Highlight matches on the visible lines only (always current, even right
    after an edit; costs one regex scan per visible line). While a pattern is
    being typed, its matches are shown instead (incremental search)."""
    pattern = search_state.preview
    if pattern is None:
        if not search_state.active or search_state.pattern is None:
            return
        pattern = search_state.pattern
    current = search_state.current if search_state.preview is None else None
    match_color = stdscr.color(COLOR_SEARCH_MATCH)
    current_color = stdscr.color(COLOR_SEARCH_CURRENT)
    last = min(window.row + editor_rows, len(buffer))
    for row in range(window.row, last):
        line = buffer[row]
        for start, end in search_state.line_spans(line, pattern):
            color = current_color if current == (row, start) else match_color
            draw_text_span(stdscr, row - window.row + row_offset, line, start,
                           max(end, start + 1), window.col, ln_width, max_cols, color)

# Highlight the matching bracket/quote pair for the character under the cursor
def draw_matching_pair(stdscr, buffer, window, cursor, ln_width, max_cols, editor_rows, row_offset=0):
    PAIRS = {
        "(": (")", 1),
        ")": ("(", -1),
        "[": ("]", 1),
        "]": ("[", -1),
        "{": ("}", 1),
        "}": ("{", -1),
    }
    QUOTES = {'"', "'"}

    row, col = cursor.row, cursor.col
    line = buffer[row] if row < len(buffer) else ""

    if col >= len(line):
        return

    ch = line[col]

    match_row, match_col = -1, -1

    if ch in PAIRS:
        # Bracket matching
        target, direction = PAIRS[ch]
        depth = 0
        r, c = row, col

        while 0 <= r < len(buffer):
            scan_line = buffer[r]
            while 0 <= c < len(scan_line):
                scan_ch = scan_line[c]
                if scan_ch == ch:
                    depth += 1
                elif scan_ch == target:
                    depth -= 1
                    if depth == 0:
                        match_row, match_col = r, c
                        break
                c += direction

            if match_row != -1:
                break

            r += direction
            if 0 <= r < len(buffer):
                c = 0 if direction == 1 else len(buffer[r]) - 1

    elif ch in QUOTES:
        # Quote matching
        # Count quotes before cursor
        count_before = line[:col].count(ch)

        if count_before % 2 == 0:
            # This is an opening quote, search forward
            for c in range(col + 1, len(line)):
                if line[c] == ch:
                    match_row, match_col = row, c
                    break
        else:
            # This is a closing quote, search backward
            for c in range(col - 1, -1, -1):
                if line[c] == ch:
                    match_row, match_col = row, c
                    break
    else:
        return

    if match_row == -1:
        return

    # Draw highlight on the matching character and on the one under the cursor
    attr = stdscr.color(COLOR_MATCH_PAIR) | curses.A_BOLD | curses.A_UNDERLINE
    for r, c in ((match_row, match_col), (row, col)):
        screen_row = r - window.row
        if 0 <= screen_row < editor_rows:
            draw_text_span(stdscr, screen_row + row_offset, buffer[r], c, c + 1,
                           window.col, ln_width, max_cols, attr)

def draw_visual_selection(stdscr, buffer, window, editor_rows, ln_width, max_cols, visual_state, cursor, row_offset=0):
    if not visual_state.active:
        return

    color = stdscr.color(COLOR_VISUAL_SELECT)
    ar, ac = visual_state.anchor_row, visual_state.anchor_col
    cr, cc = cursor.row, cursor.col

    for screen_row in range(editor_rows):
        buf_row = window.row + screen_row
        if buf_row >= len(buffer):
            break

        line = buffer[buf_row]

        # Determine which columns are selected on this row
        if visual_state.mode == "char":
            if (ar, ac) <= (cr, cc):
                s_row, s_col, e_row, e_col = ar, ac, cr, cc
            else:
                s_row, s_col, e_row, e_col = cr, cc, ar, ac

            if buf_row < s_row or buf_row > e_row:
                continue
            if buf_row == s_row and buf_row == e_row:
                col_start, col_end = s_col, min(e_col, len(line) - 1)
            elif buf_row == s_row:
                col_start, col_end = s_col, len(line) - 1
            elif buf_row == e_row:
                col_start, col_end = 0, min(e_col, len(line) - 1)
            else:
                col_start, col_end = 0, len(line) - 1

        elif visual_state.mode == "line":
            top = min(ar, cr)
            bot = max(ar, cr)
            if buf_row < top or buf_row > bot:
                continue
            col_start = 0
            col_end = len(line) - 1
            
            # Also highlight empty space past end of line
            start_sc = ln_width + col_to_x(line, len(line), TAB_WIDTH) - window.col
            for sc in range(max(start_sc, ln_width), max_cols):
                safe_addstr(stdscr, screen_row + row_offset, sc, " ", color)

        elif visual_state.mode == "block":
            top = min(ar, cr)
            bot = max(ar, cr)
            left = min(ac, cc)
            right_col = max(ac, cc)
            if buf_row < top or buf_row > bot:
                continue
            col_start = left
            col_end = min(right_col, len(line) - 1)
        else:
            continue

        # Draw the selected characters
        draw_text_span(stdscr, screen_row + row_offset, line, col_start,
                       min(col_end + 1, len(line)), window.col, ln_width, max_cols, color)

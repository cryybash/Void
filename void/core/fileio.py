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

"""Loading and saving files without changing anything the user didn't edit.

load_file() remembers the file's line ending, final newline, BOM and encoding;
save_file() writes them back the same way, atomically (temp file + rename), so
a failed save never truncates or empties the original.
"""

import os
import stat
import tempfile
from dataclasses import dataclass

BINARY_SNIFF_BYTES = 8192


class FileOpenError(Exception):
    """The file can't be opened as text. The message is user-facing."""


class FileSaveError(Exception):
    """The file couldn't be written. The message is user-facing."""


@dataclass
class FileFormat:
    encoding: str = "utf-8"      # "utf-8", "utf-8-sig" (BOM) or "latin-1"
    newline: str = "\n"          # "\n" or "\r\n"
    final_newline: bool = True   # whether the file ends with a newline
    mixed_newlines: bool = False # CRLF and LF both present; \r kept in line text

    def describe(self):
        parts = []
        if self.encoding != "utf-8":
            parts.append(self.encoding)
        if self.newline == "\r\n":
            parts.append("CRLF")
        if self.mixed_newlines:
            parts.append("mixed line endings")
        if not self.final_newline:
            parts.append("no final newline")
        return ", ".join(parts)


def new_file_format(trailing_newline=True):
    return FileFormat(final_newline=trailing_newline)


def _decode(data):
    try:
        if data.startswith(b"\xef\xbb\xbf"):
            return data[3:].decode("utf-8"), "utf-8-sig"
        return data.decode("utf-8"), "utf-8"
    except UnicodeDecodeError:
        # Every byte sequence is valid latin-1, and it round-trips exactly
        # (a BOM in front of invalid UTF-8 becomes three characters of text).
        return data.decode("latin-1"), "latin-1"


def split_text(text, trailing_newline_default=True):
    """Split decoded text into (lines, FileFormat-without-encoding).

    Only "\\n" separates lines. Other characters str.splitlines() treats as line
    breaks (form feed, \\x1c-\\x1e, U+2028...) stay in the line text.
    """
    crlf = text.count("\r\n")
    lf = text.count("\n")
    fmt = FileFormat()

    if lf == 0:
        lines = [text]
        fmt.final_newline = trailing_newline_default if text == "" else False
        return lines, fmt

    if crlf == lf:
        fmt.newline = "\r\n"
        lines = text.split("\r\n")
    else:
        # LF-only, or mixed. With mixed endings, keep "\r" in the line text so
        # every line ending is written back exactly as it was.
        fmt.mixed_newlines = crlf > 0
        lines = text.split("\n")

    # A final newline shows up as an empty last element; drop it rather than
    # slicing the whole text (which would copy it).
    if lines[-1] == "":
        lines.pop()
        fmt.final_newline = True
    else:
        fmt.final_newline = False
    if not lines:
        lines = [""]
    return lines, fmt


def join_lines(lines, fmt):
    text = fmt.newline.join(lines)
    if fmt.final_newline:
        text += fmt.newline
    return text


def file_signature(path):
    """What the file on disk looks like right now, cheaply: (mtime_ns, size,
    inode, device), or None if it doesn't exist or can't be read. Two equal
    signatures mean "very probably unchanged"; a different one means "look"."""
    try:
        st = os.stat(path)
    except OSError:
        return None
    return (st.st_mtime_ns, st.st_size, st.st_ino, st.st_dev)


def load_file(path, trailing_newline_default=True):
    """Return (lines, FileFormat). A missing file gives an empty buffer.

    Raises FileOpenError for directories, unreadable files and binary files.
    """
    if os.path.isdir(path):
        raise FileOpenError(f"is a directory: {path}")
    try:
        with open(path, "rb") as f:
            data = f.read()
    except FileNotFoundError:
        return [""], new_file_format(trailing_newline_default)
    except PermissionError:
        raise FileOpenError(f"permission denied: {path}") from None
    except OSError as e:
        raise FileOpenError(f"can't read ({e.strerror or e}): {path}") from None

    if b"\x00" in data[:BINARY_SNIFF_BYTES]:
        raise FileOpenError(f"binary file, not opened: {path}")

    text, encoding = _decode(data)
    del data  # don't hold the raw bytes while splitting (peak memory)
    lines, fmt = split_text(text, trailing_newline_default)
    del text
    fmt.encoding = encoding
    return lines, fmt


def _fsync_dir(directory):
    try:
        fd = os.open(directory, os.O_RDONLY)
    except OSError:
        return
    try:
        os.fsync(fd)
    except OSError:
        pass
    finally:
        os.close(fd)


def save_file(path, lines, fmt):
    """Write lines to path atomically. Raises FileSaveError with a readable message."""
    try:
        data = join_lines(lines, fmt).encode(fmt.encoding)
    except UnicodeEncodeError as e:
        bad = e.object[e.start:e.end]
        raise FileSaveError(
            f"can't save as {fmt.encoding}: the text contains {bad!r}") from None

    target = os.path.realpath(path)  # write through symlinks, keep the link
    directory = os.path.dirname(target) or "."
    if not os.path.isdir(directory):
        raise FileSaveError(f"directory does not exist: {directory}")
    if os.path.isdir(target):
        raise FileSaveError(f"is a directory: {path}")

    try:
        existing = os.stat(target)
    except FileNotFoundError:
        existing = None
    except OSError as e:
        raise FileSaveError(f"can't save {path}: {e.strerror or e}") from None

    # A file with several hard links would be split from its other names by a
    # rename, so write it in place instead (the data is fully encoded first).
    if existing is not None and existing.st_nlink > 1:
        try:
            with open(target, "r+b") as f:
                f.write(data)
                f.truncate()
                f.flush()
                os.fsync(f.fileno())
        except OSError as e:
            raise FileSaveError(f"can't save {path}: {e.strerror or e}") from None
        return

    try:
        fd, tmp = tempfile.mkstemp(dir=directory, prefix=f".{os.path.basename(target)}.",
                                   suffix=".void-tmp")
    except PermissionError:
        raise FileSaveError(f"permission denied: can't write in {directory}") from None
    except OSError as e:
        raise FileSaveError(f"can't save {path}: {e.strerror or e}") from None

    try:
        with os.fdopen(fd, "wb") as f:
            f.write(data)
            f.flush()
            os.fsync(f.fileno())
        if existing is not None:
            os.chmod(tmp, stat.S_IMODE(existing.st_mode))
            try:
                os.chown(tmp, existing.st_uid, existing.st_gid)
            except (PermissionError, AttributeError):
                pass
        else:
            umask = os.umask(0)
            os.umask(umask)
            os.chmod(tmp, 0o666 & ~umask)
        os.replace(tmp, target)
    except OSError as e:
        try:
            os.unlink(tmp)
        except OSError:
            pass
        raise FileSaveError(f"can't save {path}: {e.strerror or e}") from None

    _fsync_dir(directory)

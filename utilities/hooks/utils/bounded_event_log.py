"""Append-only, size-capped JSONL event logs for hooks.

Hooks run on every Stop/tool call, so they must never load a whole log into
memory: each call appends one line, and a log that would pass the size cap is
rotated to a single `.1` generation. Size check, rotation and append run under
a cross-process lock so concurrent hooks cannot lose history.
"""

import contextlib
import json
import os
import shutil
from pathlib import Path

try:
    import fcntl
except ImportError:  # Windows
    fcntl = None
    import msvcrt

DEFAULT_MAX_BYTES = 5 * 1024 * 1024
DEFAULT_MAX_RECORD_BYTES = 256 * 1024


@contextlib.contextmanager
def _exclusive_lock(path):
    """Hold an exclusive cross-process lock on `<path>.lock`; yield False when it cannot be taken."""
    lock_path = path.with_name(path.name + ".lock")
    flags = os.O_RDWR | os.O_CREAT | getattr(os, "O_NOFOLLOW", 0)
    try:
        fd = os.open(lock_path, flags, 0o600)
    except OSError:
        yield False
        return
    try:
        try:
            if fcntl is not None:
                fcntl.flock(fd, fcntl.LOCK_EX)
            else:
                msvcrt.locking(fd, msvcrt.LK_LOCK, 1)
        except OSError:
            yield False
            return
        yield True
    finally:
        os.close(fd)


class _TooLarge(Exception):
    """A record that cannot fit the record cap, found without encoding all of it."""


def _check_fits(value, limit, budget):
    """Walk `value` and raise _TooLarge as soon as a string passes `limit` or more than `budget[0]` values are seen.

    Every value costs at least one byte of output, so a record with more values than the cap cannot fit; a string longer
    than the cap cannot fit either, and is never encoded (JSON encoding makes one copy of a whole string).
    """
    budget[0] -= 1
    if budget[0] < 0:
        raise _TooLarge
    if isinstance(value, (str, bytes, bytearray)):
        if len(value) > limit:
            raise _TooLarge
    elif isinstance(value, dict):
        for k, v in value.items():
            _check_fits(k, limit, budget)
            _check_fits(v, limit, budget)
    elif isinstance(value, (list, tuple, set, frozenset)):
        for v in value:
            _check_fits(v, limit, budget)


def _marker(max_record_bytes):
    """The one truncation marker: a fixed-size line, whatever the record that did not fit.

    When even the marker does not fit the cap it is empty, and nothing is written.
    """
    line = json.dumps({"truncated": True, "max_record_bytes": max_record_bytes}) + "\n"
    return line if len(line) <= max_record_bytes else ""


def _encode_record(record, max_record_bytes):
    """Serialize one record as a JSON line (newline included) of at most max_record_bytes, else the fixed marker
    (or an empty string, when the marker does not fit the cap either).

    Large values are refused before they are encoded, and encoding stops early once the line passes the cap.
    """
    try:
        _check_fits(record, max_record_bytes, [max_record_bytes])
    except (_TooLarge, RecursionError):    # a record nested too deep, or one that holds itself, cannot be encoded either
        return _marker(max_record_bytes)
    parts = []
    size = 1    # the newline
    for chunk in json.JSONEncoder(default=str).iterencode(record):
        size += len(chunk)
        if size > max_record_bytes:
            return _marker(max_record_bytes)
        parts.append(chunk)
    return "".join(parts) + "\n"


def append_event(log_path, record, max_bytes=DEFAULT_MAX_BYTES, max_record_bytes=DEFAULT_MAX_RECORD_BYTES):
    """Append one record as a JSON line, rotating `<log>` to `<log>.1` when the append would pass max_bytes.

    Without the lock the line is appended but the log is never rotated.
    A record whose line (newline included) exceeds max_record_bytes, or that holds a value too large to encode, is
    replaced by a fixed-size truncation marker, so one event can never push the log past its cap. When the marker
    does not fit the cap either, nothing is written.
    """
    path = Path(log_path)
    path.parent.mkdir(parents=True, exist_ok=True)
    line = _encode_record(record, min(max_record_bytes, max_bytes)).encode("utf-8")
    if not line:
        return
    with _exclusive_lock(path) as locked:
        try:
            size = path.stat().st_size
        except FileNotFoundError:
            size = 0
        if locked and size and size + len(line) > max_bytes:
            os.replace(path, path.with_name(path.name + ".1"))
        with open(path, "ab") as f:
            f.write(line)

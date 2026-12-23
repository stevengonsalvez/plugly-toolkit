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


def _encode_record(record, max_record_bytes):
    """Serialize one record as a JSON line, stopping early once it passes max_record_bytes."""
    parts = []
    size = 0
    for chunk in json.JSONEncoder(default=str).iterencode(record):
        size += len(chunk)
        if size > max_record_bytes:
            marker = {"truncated": True, "max_record_bytes": max_record_bytes}
            if isinstance(record, dict):
                with_keys = dict(marker, keys=sorted(map(str, record)))
                encoded = json.dumps(with_keys)
                if len(encoded) <= max_record_bytes:
                    marker = with_keys
            return json.dumps(marker) + "\n"
        parts.append(chunk)
    return "".join(parts) + "\n"


def append_event(log_path, record, max_bytes=DEFAULT_MAX_BYTES, max_record_bytes=DEFAULT_MAX_RECORD_BYTES):
    """Append one record as a JSON line, rotating `<log>` to `<log>.1` when the append would pass max_bytes.

    Without the lock the line is appended but the log is never rotated.
    A record whose encoding exceeds max_record_bytes is replaced by a small
    truncation marker, so one event can never push the log past its cap.
    """
    path = Path(log_path)
    path.parent.mkdir(parents=True, exist_ok=True)
    line = _encode_record(record, min(max_record_bytes, max_bytes)).encode("utf-8")
    with _exclusive_lock(path) as locked:
        try:
            size = path.stat().st_size
        except FileNotFoundError:
            size = 0
        if locked and size and size + len(line) > max_bytes:
            os.replace(path, path.with_name(path.name + ".1"))
        with open(path, "ab") as f:
            f.write(line)

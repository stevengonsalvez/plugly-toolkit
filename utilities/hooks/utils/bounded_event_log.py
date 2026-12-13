"""Append-only, size-capped JSONL event logs and streaming transcript conversion for hooks.

Hooks run on every Stop/tool call, so they must never load a whole log or
transcript into memory: each call appends one line, and a log that would pass
the size cap is rotated to a single `.1` generation. Size check, rotation and
append run under a cross-process lock so concurrent hooks cannot lose history.
"""

import contextlib
import json
import os
import shutil
import tempfile
from pathlib import Path

try:
    import fcntl
except ImportError:  # Windows
    fcntl = None
    import msvcrt

DEFAULT_MAX_BYTES = 5 * 1024 * 1024
DEFAULT_MAX_RECORD_BYTES = 256 * 1024
_ARRAY_INDENT = "  "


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


def stream_jsonl_to_array(src, dst):
    """Convert a JSONL transcript into a pretty-printed JSON array at dst, one record in memory at a time.

    Output is identical to json.dump(records, indent=2). Blank and invalid lines
    (including a partial last line) are skipped. dst is published atomically from
    a unique, exclusively created temp file in its directory; only that temp is
    removed on failure.
    """
    dst = Path(dst)
    dst.parent.mkdir(parents=True, exist_ok=True)
    fd, tmp_name = tempfile.mkstemp(dir=dst.parent, prefix=dst.name)
    tmp = Path(tmp_name)
    published = False
    try:
        with os.fdopen(fd, "wb") as fout, open(src, "rb") as fin:
            wrote_any = False
            for raw in fin:
                raw = raw.strip()
                if not raw:
                    continue
                try:
                    obj = json.loads(raw)
                except ValueError:
                    continue
                body = json.dumps(obj, indent=2).replace("\n", "\n" + _ARRAY_INDENT)
                fout.write(b",\n" if wrote_any else b"[\n")
                fout.write((_ARRAY_INDENT + body).encode("utf-8"))
                wrote_any = True
            fout.write(b"\n]" if wrote_any else b"[]")
        os.replace(tmp, dst)
        published = True
    finally:
        if not published:
            tmp.unlink(missing_ok=True)

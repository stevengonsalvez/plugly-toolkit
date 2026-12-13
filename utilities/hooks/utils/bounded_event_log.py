"""Append-only, size-capped JSONL event logs and streaming file copies for hooks.

Hooks run on every Stop/tool call, so they must never load a whole log or
transcript into memory: each call appends one line, and a log that passes
the size cap is rotated to a single `.1` generation.
"""

import json
import os
import shutil
from pathlib import Path

DEFAULT_MAX_BYTES = 5 * 1024 * 1024
_COPY_CHUNK_BYTES = 1024 * 1024


def append_event(log_path, record, max_bytes=DEFAULT_MAX_BYTES):
    """Append one record as a JSON line, rotating `<log>` to `<log>.1` past max_bytes."""
    path = Path(log_path)
    path.parent.mkdir(parents=True, exist_ok=True)
    line = json.dumps(record, default=str) + "\n"
    try:
        if path.stat().st_size >= max_bytes:
            os.replace(path, path.with_name(path.name + ".1"))
    except FileNotFoundError:
        pass
    with open(path, "a", encoding="utf-8") as f:
        f.write(line)


def stream_copy(src, dst):
    """Copy src to dst in fixed-size chunks (atomic replace), never reading it whole."""
    dst = Path(dst)
    dst.parent.mkdir(parents=True, exist_ok=True)
    tmp = dst.with_name(dst.name + ".tmp")
    try:
        with open(src, "rb") as fin, open(tmp, "wb") as fout:
            shutil.copyfileobj(fin, fout, _COPY_CHUNK_BYTES)
        os.replace(tmp, dst)
    finally:
        if tmp.exists():
            tmp.unlink()

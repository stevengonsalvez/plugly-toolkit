"""Append-only, size-capped JSONL event logs and streaming transcript conversion for hooks.

Hooks run on every Stop/tool call, so they must never load a whole log or
transcript into memory: each call appends one line, and a log that passes
the size cap is rotated to a single `.1` generation.
"""

import json
import os
import tempfile
from pathlib import Path

DEFAULT_MAX_BYTES = 5 * 1024 * 1024
_ARRAY_INDENT = "  "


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
    finally:
        tmp.unlink(missing_ok=True)

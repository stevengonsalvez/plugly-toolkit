"""The built-in checks of the plugly-models script run in CI: footer formats, unread screens, states, host scoping."""

from __future__ import annotations

import subprocess
import sys
from pathlib import Path

SCRIPT = Path(__file__).resolve().parents[2] / "skills" / "plugly-models" / "scripts" / "plugly-models.py"


def test_plugly_models_self_test_passes() -> None:
    r = subprocess.run([sys.executable, "-I", str(SCRIPT), "--self-test"], capture_output=True, text=True, timeout=120)
    assert r.returncode == 0, r.stdout + r.stderr
    assert "self-test ok" in r.stdout

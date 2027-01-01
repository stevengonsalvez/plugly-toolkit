"""plugly-models reads the model from the output of the status line this repo ships (baselines/claude-code-4.5/statusline.sh).

The rows under the input box are produced by running that script, one pane per layout: the bare status line, the status line with the
Reflect timeline helper (a stand-in for the plugin-shipped helper: a leading blank row and four timeline rows, as the helper prints them),
and the status line followed by Claude's own permission row. The input box and the permission row are Claude's, not the script's.
"""

from __future__ import annotations

import importlib.util
import json
import os
import re
import shutil
import subprocess
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parents[2]
STATUSLINE = ROOT / "baselines" / "claude-code-4.5" / "statusline.sh"
SCRIPT = ROOT / "skills" / "plugly-models" / "scripts" / "plugly-models.py"
RULE = "─" * 60
ANSI = re.compile(r"\x1b\[[0-9;]*[A-Za-z]")
PERMISSION_ROW = "  ⏵⏵ bypass permissions on (shift+tab to cycle)"
TIMELINE_ROWS = [
    "  TOK: ·██·█████████·█·█·█·████   MEM: ························   REC: ▁·▁▁▁·▂▁▁··▁▂··▁··▂▃",
    "  UNC: ·▄▂·▁▇▂█▁▅▁▄▅·█·▂·▂·█▂▅▁   DRN: ························   ING: ························",
    "  CHR: ·██·█████████·█·█·█·████   AGT: ························   COM: ························",
]

pytestmark = pytest.mark.skipif(not shutil.which("jq") or not shutil.which("bash"), reason="the status line needs bash and jq")


def _module():
    spec = importlib.util.spec_from_file_location("plugly_models", SCRIPT)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def _statusline(tmp_path: Path, display: str, model_id: str, reflect: bool) -> list[str]:
    home = tmp_path / "home"
    home.mkdir()
    env = dict(os.environ, HOME=str(home), USER="plugly-models-test")
    if reflect:
        helper = tmp_path / "plugin" / "plugin" / "scripts" / "reflect_timeline.sh"
        helper.parent.mkdir(parents=True)
        helper.write_text("#!/usr/bin/env bash\nprintf '\\n'\ncat <<'ROWS'\n" + "\n".join(TIMELINE_ROWS) + "\nROWS\n")
        helper.chmod(0o755)
        env["CLAUDE_PLUGIN_ROOT"] = str(tmp_path / "plugin")
    else:
        env["REFLECT_TIMELINE_DISABLE"] = "1"
    stdin = json.dumps({
        "model": {"display_name": display, "id": model_id}, "effort": {"level": "high"},
        "workspace": {"current_dir": str(tmp_path), "project_dir": str(tmp_path)}, "session_id": "s1",
        "context_window": {"used_percentage": 67}, "cost": {"total_cost_usd": 12.5},
    })
    r = subprocess.run(["bash", str(STATUSLINE)], input=stdin, capture_output=True, text=True, env=env, cwd=tmp_path, timeout=60)
    assert r.returncode == 0, r.stderr
    rows = [ANSI.sub("", x) for x in r.stdout.split("\n")]
    return [x for x in rows if x.strip()]


def _probe(mod, monkeypatch, tail: list[str], status: str = "running") -> dict:
    body = {"handle": "h", "status": status, "source": "screen", "tail": tail}
    monkeypatch.setattr(mod, "plugly", lambda args, timeout: {"ok": True, "result": {"terminal": body}})
    return mod.probe("local", {"handle": "h", "worktreePath": "/w/lane"})


def _pane(status_rows: list[str]) -> list[str]:
    return ["  some transcript row", "  another row", RULE, "❯", RULE, *status_rows]


@pytest.mark.parametrize("layout", ["bare", "reflect", "permission"])
def test_the_shipped_status_line_gives_the_model_in_every_layout(tmp_path, monkeypatch, layout) -> None:
    rows = _statusline(tmp_path, "Claude Sonnet 5.5", "claude-sonnet-5-5", reflect=(layout == "reflect"))
    assert len(rows) >= 2, rows   # the folder row and the model row at least
    if layout == "permission":
        rows = rows + [PERMISSION_ROW]
    got = _probe(_module(), monkeypatch, _pane(rows))
    assert (got["model"], got["effort"], got["family"]) == ("sonnet-5.5", "high", "sonnet"), (layout, rows)


def test_the_one_million_variant_of_the_shipped_status_line(tmp_path, monkeypatch) -> None:
    rows = _statusline(tmp_path, "Claude Opus 4.7 (1M context)", "claude-opus-4-7[1m]", reflect=False)
    assert _probe(_module(), monkeypatch, _pane(rows))["model"] == "opus-4.7·1m"


def test_an_ended_session_leaves_no_model(tmp_path, monkeypatch) -> None:
    rows = _statusline(tmp_path, "Claude Sonnet 5.5", "claude-sonnet-5-5", reflect=False)
    ended = _pane(rows) + ["Resume this session with: claude --resume abc", "$ "]
    assert _probe(_module(), monkeypatch, ended)["family"] == "none"
    two_rows = [RULE, rows[-1], "$ ls"]
    assert _probe(_module(), monkeypatch, two_rows)["family"] == "none"


def test_a_model_row_above_the_last_input_box_is_scrollback(tmp_path, monkeypatch) -> None:
    rows = _statusline(tmp_path, "Claude Sonnet 5.5", "claude-sonnet-5-5", reflect=False)
    assert _probe(_module(), monkeypatch, _pane(rows) + [RULE, "❯", RULE, "  (status line not drawn yet)"])["family"] == "none"


def test_a_selected_option_beside_another_is_a_dialog_and_a_typed_one_is_not(tmp_path, monkeypatch) -> None:
    rows = _statusline(tmp_path, "Claude Sonnet 5.5", "claude-sonnet-5-5", reflect=False)
    mod = _module()
    menu = ["  ❯ 1. Yes", "    2. No, and tell Claude what to do differently"] + _pane(rows)
    assert _probe(mod, monkeypatch, menu)["state"] == "dialog"
    typed = _pane(rows)
    typed[3] = "❯ 1. fix it"
    assert _probe(mod, monkeypatch, typed)["state"] == "idle"


@pytest.mark.parametrize("hint", ["  ? for shortcuts", "  Press Ctrl-C again to exit", "                      2% until auto-compact"])
def test_a_hint_row_of_claude_below_the_model_keeps_the_session(tmp_path, monkeypatch, hint) -> None:
    rows = _statusline(tmp_path, "Claude Sonnet 5.5", "claude-sonnet-5-5", reflect=False)
    mod = _module()
    assert _probe(mod, monkeypatch, _pane(rows) + [hint])["model"] == "sonnet-5.5"
    assert _probe(mod, monkeypatch, _pane(rows) + [hint, "$ "])["family"] == "none"


def test_options_between_rules_are_a_dialog_whatever_the_question_says(tmp_path, monkeypatch) -> None:
    rows = _statusline(tmp_path, "Claude Sonnet 5.5", "claude-sonnet-5-5", reflect=False)
    mod = _module()
    for question in (["Do you want to proceed with changes to", "config.json?"], ["Allow this action?"], []):
        pane = [*question, RULE, "❯ 1. Yes", "  2. No", RULE, *rows]
        assert _probe(mod, monkeypatch, pane)["state"] == "dialog", question

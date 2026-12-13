"""expose registry migration: serialized, no overwrite, failures propagate."""

from __future__ import annotations

import os
import subprocess
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[2]
SKILL_TEXT = (REPO_ROOT / "skills" / "expose" / "SKILL.md").read_text(encoding="utf-8")
START = SKILL_TEXT.index("services_file() {")
FUNCTION = SKILL_TEXT[START : SKILL_TEXT.index("expose_service() {")]


def run_services_file(home: Path, extra_env: dict[str, str] | None = None) -> subprocess.CompletedProcess[str]:
    env = {k: v for k, v in os.environ.items() if k not in {"AGENT_HOME", "XDG_CONFIG_HOME"}}
    env["HOME"] = str(home)
    env.update(extra_env or {})
    return subprocess.run(
        ["bash", "-c", FUNCTION + '\nservices_file\n'],
        env=env,
        capture_output=True,
        text=True,
    )


def test_two_harness_registries_never_overwrite_each_other(tmp_path: Path) -> None:
    (tmp_path / ".claude").mkdir()
    (tmp_path / ".codex").mkdir()
    (tmp_path / ".claude" / "tailscale-services.json").write_text('{"from": "claude"}')
    (tmp_path / ".codex" / "tailscale-services.json").write_text('{"from": "codex"}')

    result = run_services_file(tmp_path)

    registry = tmp_path / ".config" / "expose" / "tailscale-services.json"
    assert result.returncode == 0
    assert result.stdout == str(registry)
    assert registry.read_text() == '{"from": "claude"}'
    assert (tmp_path / ".codex" / "tailscale-services.json").read_text() == '{"from": "codex"}'
    assert "left" in result.stderr


def test_concurrent_migrations_keep_exactly_one_registry(tmp_path: Path) -> None:
    for harness in (".claude", ".codex", ".gemini"):
        (tmp_path / harness).mkdir()
        (tmp_path / harness / "tailscale-services.json").write_text(f'{{"from": "{harness}"}}')

    script = FUNCTION + "\nfor i in 1 2 3 4 5 6; do services_file >/dev/null 2>&1 & done; wait\n"
    env = {k: v for k, v in os.environ.items() if k not in {"AGENT_HOME", "XDG_CONFIG_HOME"}}
    env["HOME"] = str(tmp_path)
    subprocess.run(["bash", "-c", script], env=env, check=True)

    registry = tmp_path / ".config" / "expose" / "tailscale-services.json"
    remaining = [h for h in (".claude", ".codex", ".gemini") if (tmp_path / h / "tailscale-services.json").exists()]
    assert registry.read_text() == '{"from": ".claude"}'
    assert remaining == [".codex", ".gemini"]


def test_failed_move_fails_the_call_and_keeps_the_legacy_file(tmp_path: Path) -> None:
    (tmp_path / ".claude").mkdir()
    legacy = tmp_path / ".claude" / "tailscale-services.json"
    legacy.write_text('{"from": "claude"}')
    fake_bin = tmp_path / "bin"
    fake_bin.mkdir()
    (fake_bin / "mv").write_text("#!/bin/sh\nexit 1\n")
    (fake_bin / "mv").chmod(0o755)

    result = run_services_file(tmp_path, {"PATH": f"{fake_bin}:{os.environ['PATH']}"})

    assert result.returncode == 1
    assert result.stdout == ""
    assert "could not move" in result.stderr
    assert legacy.read_text() == '{"from": "claude"}'
    assert not (tmp_path / ".config" / "expose" / "tailscale-services.json.lock").exists()


def test_held_lock_fails_instead_of_hanging(tmp_path: Path) -> None:
    lock = tmp_path / ".config" / "expose" / "tailscale-services.json.lock"
    lock.mkdir(parents=True)

    result = run_services_file(tmp_path)

    assert result.returncode == 1
    assert "is held" in result.stderr

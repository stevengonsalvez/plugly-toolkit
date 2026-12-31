"""expose registry migration: serialized, no overwrite, failures propagate."""

from __future__ import annotations

import os
import subprocess
import time

import pytest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[2]
SKILL_TEXT = (REPO_ROOT / "skills" / "expose" / "SKILL.md").read_text(encoding="utf-8")
START = SKILL_TEXT.index("services_file() {")
FUNCTION = SKILL_TEXT[START : SKILL_TEXT.index("expose_service() {")]


def run_services_file(home: Path, extra_env: dict[str, str] | None = None) -> subprocess.CompletedProcess[str]:
    env = {k: v for k, v in os.environ.items() if k not in {"AGENT_HOME", "XDG_CONFIG_HOME", "CLAUDE_CONFIG_DIR", "CODEX_HOME"}}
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
    env = {k: v for k, v in os.environ.items() if k not in {"AGENT_HOME", "XDG_CONFIG_HOME", "CLAUDE_CONFIG_DIR", "CODEX_HOME"}}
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
    (fake_bin / "ln").write_text("#!/bin/sh\nexit 1\n")
    (fake_bin / "ln").chmod(0o755)

    result = run_services_file(tmp_path, {"PATH": f"{fake_bin}:{os.environ['PATH']}"})

    assert result.returncode == 1
    assert result.stdout == ""
    assert "could not move" in result.stderr
    assert legacy.read_text() == '{"from": "claude"}'
    assert [p.name for p in (tmp_path / ".config" / "expose").iterdir()] == []


def test_registries_in_claude_config_dir_and_codex_home_are_migrated(tmp_path: Path) -> None:
    """A harness home moved by CLAUDE_CONFIG_DIR or CODEX_HOME is a legacy root too."""
    claude, codex = tmp_path / "elsewhere" / "claude", tmp_path / "elsewhere" / "codex"
    claude.mkdir(parents=True)
    codex.mkdir(parents=True)
    (claude / "tailscale-services.json").write_text('{"from": "claude-dir"}')
    (codex / "tailscale-services.json").write_text('{"from": "codex-home"}')

    result = run_services_file(tmp_path, {"CLAUDE_CONFIG_DIR": str(claude), "CODEX_HOME": str(codex)})

    registry = tmp_path / ".config" / "expose" / "tailscale-services.json"
    assert result.returncode == 0, result.stderr
    assert registry.read_text() == '{"from": "claude-dir"}'
    assert (codex / "tailscale-services.json").read_text() == '{"from": "codex-home"}'
    assert not (claude / "tailscale-services.json").exists()


def test_a_leftover_lock_folder_from_an_older_version_does_not_block(tmp_path: Path) -> None:
    (tmp_path / ".claude").mkdir()
    (tmp_path / ".claude" / "tailscale-services.json").write_text('{"from": "claude"}')
    lock = tmp_path / ".config" / "expose" / "tailscale-services.json.lock"
    lock.mkdir(parents=True)

    result = run_services_file(tmp_path)

    assert result.returncode == 0, result.stderr
    assert (tmp_path / ".config" / "expose" / "tailscale-services.json").read_text() == '{"from": "claude"}'


def test_several_runs_at_once_end_with_one_registry_and_lose_nothing(tmp_path: Path) -> None:
    (tmp_path / ".claude").mkdir()
    (tmp_path / ".claude" / "tailscale-services.json").write_text('{"from": "claude"}')
    script = FUNCTION + "\nfor i in 1 2 3 4 5 6 7 8; do ( services_file >/dev/null 2>$HOME/err.$i; echo $? >$HOME/rc.$i ) & done; wait\n"
    env = {k: v for k, v in os.environ.items() if k not in {"AGENT_HOME", "XDG_CONFIG_HOME", "CLAUDE_CONFIG_DIR", "CODEX_HOME"}}
    env["HOME"] = str(tmp_path)
    subprocess.run(["bash", "-c", script], env=env, check=True)

    expose = tmp_path / ".config" / "expose"
    assert [(tmp_path / f"rc.{i}").read_text().strip() for i in range(1, 9)] == ["0"] * 8
    assert (expose / "tailscale-services.json").read_text() == '{"from": "claude"}'
    assert [p.name for p in expose.iterdir()] == ["tailscale-services.json"], "a temporary file was left behind"
    assert not (tmp_path / ".claude" / "tailscale-services.json").exists()


@pytest.mark.skipif(not hasattr(os, "geteuid") or os.geteuid() == 0, reason="needs POSIX modes and a non-root user")
def test_a_target_folder_that_is_not_writable_fails_quickly_and_keeps_the_old_registry(tmp_path: Path) -> None:
    (tmp_path / ".claude").mkdir()
    legacy = tmp_path / ".claude" / "tailscale-services.json"
    legacy.write_text('{"from": "claude"}')
    expose = tmp_path / ".config" / "expose"
    expose.mkdir(parents=True)
    expose.chmod(0o555)
    try:
        start = time.monotonic()
        result = run_services_file(tmp_path)
        elapsed = time.monotonic() - start
    finally:
        expose.chmod(0o755)

    assert result.returncode == 1
    assert elapsed < 5
    assert "could not move" in result.stderr
    assert legacy.read_text() == '{"from": "claude"}'


def test_a_relative_config_dir_is_not_read_against_the_current_folder(tmp_path: Path) -> None:
    (tmp_path / "rel").mkdir()
    (tmp_path / "rel" / "tailscale-services.json").write_text('{"from": "relative"}')
    result = subprocess.run(
        ["bash", "-c", FUNCTION + '\nservices_file\n'],
        env={**{k: v for k, v in os.environ.items() if k not in {"AGENT_HOME", "XDG_CONFIG_HOME", "CLAUDE_CONFIG_DIR", "CODEX_HOME"}},
             "HOME": str(tmp_path / "home"), "CLAUDE_CONFIG_DIR": "rel", "CODEX_HOME": "rel"},
        cwd=tmp_path, capture_output=True, text=True,
    )

    assert result.returncode == 0, result.stderr
    assert (tmp_path / "rel" / "tailscale-services.json").exists()
    assert not (tmp_path / "home" / ".config" / "expose" / "tailscale-services.json").exists()


@pytest.mark.skipif(not hasattr(os, "geteuid") or os.geteuid() == 0, reason="needs POSIX modes and a non-root user")
def test_after_a_failed_copy_no_later_registry_is_published(tmp_path: Path) -> None:
    """The first old registry cannot be read: the call fails, and the second one must not take its place."""
    for harness, who in ((".claude", "claude"), (".codex", "codex")):
        (tmp_path / harness).mkdir()
        (tmp_path / harness / "tailscale-services.json").write_text(f'{{"from": "{who}"}}')
    (tmp_path / ".claude" / "tailscale-services.json").chmod(0)

    result = run_services_file(tmp_path)

    assert result.returncode == 1
    assert "could not move" in result.stderr
    assert not (tmp_path / ".config" / "expose" / "tailscale-services.json").exists()
    assert (tmp_path / ".codex" / "tailscale-services.json").read_text() == '{"from": "codex"}'
    assert [p.name for p in (tmp_path / ".config" / "expose").iterdir()] == []

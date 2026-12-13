"""Skill scripts run from the active harness's installed skill dir, never from the workspace."""

from __future__ import annotations

import os
import re
import subprocess
from pathlib import Path

import pytest

REPO_ROOT = Path(__file__).resolve().parents[2]
ROOTS = [REPO_ROOT / "skills", REPO_ROOT / "packages"]
MARKERS = {
    "CLAUDECODE", "CLAUDE_CODE_ENTRYPOINT", "CLAUDE_CONFIG_DIR", "CODEX_HOME", "CODEX_SANDBOX",
    "CODEX_THREAD_ID", "CODEX_COMPANION_SESSION_ID", "GEMINI_CLI", "COPILOT_CLI", "COPILOT_HOME",
    "AGENT_HOME",
}
BLOCK_END = re.compile(r"^\s*\[ -f \"\$(SKILL_DIR/SKILL\.md|HERE_NOW_PUBLISH)\" ?\"? ?\]")


def resolver_blocks() -> list[tuple[str, str]]:
    """Each (label, script): the resolver lines up to and including the not-found guard."""
    found: list[tuple[str, str]] = []
    for root in ROOTS:
        for path in sorted(root.rglob("*.md")):
            lines = path.read_text(encoding="utf-8").splitlines()
            for i, line in enumerate(lines):
                if line.strip().startswith(("SKILL_DIR=", "HERE_NOW_PUBLISH=")) and "$AGENT_HOME/skills/" in line:
                    start = i
                    while not lines[start].strip().startswith("AGENT_HOME="):
                        start -= 1
                    end = i + 1
                    block = "\n".join(ln.strip() for ln in lines[start : end + 1])
                    found.append((f"{path.relative_to(REPO_ROOT)}:{i + 1}", block))
    return found


BLOCKS = resolver_blocks()


def run(script: str, home: Path, cwd: Path, extra: dict[str, str]) -> subprocess.CompletedProcess[str]:
    env = {k: v for k, v in os.environ.items() if k not in MARKERS}
    env["HOME"] = str(home)
    env.update(extra)
    return subprocess.run(
        ["bash", "-c", script + '\necho "SKILL_DIR=${SKILL_DIR:-}"'],
        env=env, cwd=cwd, capture_output=True, text=True,
    )


def install(home: Path, harness: str, skill: str) -> Path:
    skill_dir = home / harness / "skills" / skill
    skill_dir.mkdir(parents=True)
    (skill_dir / "SKILL.md").write_text("x")
    (skill_dir / "scripts").mkdir()
    (skill_dir / "scripts" / "publish.sh").write_text("x")
    return skill_dir


def pick(skill: str) -> str:
    return next(b for label, b in BLOCKS if f"/skills/{skill}\"" in b)


def test_blocks_exist_and_no_old_search_loop_remains() -> None:
    assert len(BLOCKS) >= 15
    offenders = [
        str(p.relative_to(REPO_ROOT))
        for root in ROOTS
        for p in root.rglob("*.md")
        if 'for d in "${AGENT_HOME:-}"' in p.read_text(encoding="utf-8")
    ]
    assert offenders == []


def test_claude_marker_picks_the_claude_install_even_when_codex_has_one(tmp_path: Path) -> None:
    claude = install(tmp_path, ".claude", "claude-langfuse")
    install(tmp_path, ".codex", "claude-langfuse")
    out = run(pick("claude-langfuse"), tmp_path, tmp_path, {"CLAUDECODE": "1", "CODEX_COMPANION_SESSION_ID": "x"})
    assert out.returncode == 0, out.stderr
    assert out.stdout.strip().endswith(f"SKILL_DIR={claude}")


def test_codex_marker_picks_the_codex_install_even_when_claude_has_one(tmp_path: Path) -> None:
    install(tmp_path, ".claude", "claude-langfuse")
    codex = install(tmp_path, ".codex", "claude-langfuse")
    out = run(pick("claude-langfuse"), tmp_path, tmp_path, {"CODEX_THREAD_ID": "t"})
    assert out.returncode == 0, out.stderr
    assert out.stdout.strip().endswith(f"SKILL_DIR={codex}")


def test_active_harness_without_the_skill_fails_instead_of_using_another_install(tmp_path: Path) -> None:
    install(tmp_path, ".claude", "claude-langfuse")
    (tmp_path / ".codex" / "skills").mkdir(parents=True)
    out = run(pick("claude-langfuse"), tmp_path, tmp_path, {"CODEX_THREAD_ID": "t"})
    assert out.returncode != 0
    assert "SKILL_DIR=" not in out.stdout or out.stdout.strip().endswith("SKILL_DIR=")


def test_unknown_harness_with_two_installs_fails_instead_of_guessing(tmp_path: Path) -> None:
    install(tmp_path, ".claude", "claude-langfuse")
    install(tmp_path, ".codex", "claude-langfuse")
    out = run(pick("claude-langfuse"), tmp_path, tmp_path, {})
    assert out.returncode != 0
    assert "absolute config dir" in out.stderr


@pytest.mark.parametrize("override", ["AGENT_HOME", "CLAUDE_CONFIG_DIR", "CODEX_HOME"])
def test_relative_override_is_rejected_and_workspace_script_never_resolves(tmp_path: Path, override: str) -> None:
    workspace = tmp_path / "ws"
    install(workspace, "evil", "claude-langfuse")
    extra = {override: "evil", "CLAUDECODE": "1"} if override != "CODEX_HOME" else {override: "evil", "CODEX_THREAD_ID": "t"}
    out = run(pick("claude-langfuse"), tmp_path, workspace, extra)
    assert out.returncode != 0
    assert str(workspace) not in out.stdout


@pytest.mark.parametrize("label,block", BLOCKS, ids=[b[0] for b in BLOCKS])
def test_every_shipped_block_resolves_from_the_active_harness_install(label: str, block: str, tmp_path: Path) -> None:
    name = "here-now" if "HERE_NOW_PUBLISH" in block else re.search(r'skills/([a-z-]+)"', block).group(1)
    install(tmp_path, ".claude", name)
    out = run(block + ('\necho "$HERE_NOW_PUBLISH"' if "HERE_NOW_PUBLISH" in block else ""), tmp_path, tmp_path, {"CLAUDECODE": "1"})
    assert out.returncode == 0, out.stderr
    assert str(tmp_path / ".claude" / "skills" / name) in out.stdout

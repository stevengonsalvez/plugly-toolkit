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
    "AGENT_HOME", "AGY_HOME", "AGY_SESSION", "OPENCODE", "XDG_CONFIG_HOME",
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


def resolver_pairs() -> list[tuple[str, str]]:
    """Each (label, script): the AGENT_HOME resolver line and its absolute-path guard, wherever shipped."""
    found: list[tuple[str, str]] = []
    for root in ROOTS:
        for path in sorted(p for p in root.rglob("*") if p.suffix in {".md", ".sh"}):
            lines = path.read_text(encoding="utf-8").splitlines()
            for i, line in enumerate(lines[:-1]):
                if line.strip().startswith("AGENT_HOME=") and "h=; if" in line:
                    found.append((f"{path.relative_to(REPO_ROOT)}:{i + 1}", "\n".join(ln.strip() for ln in lines[i : i + 2])))
    return found


def swarm_blocks() -> list[tuple[str, str]]:
    """Each (label, script): the resolver through the guard that follows the SWARM_LIB or SPAWN_SCRIPTS lookup."""
    guard = re.compile(r'^\s*\[ -[fd] "\$(SWARM_LIB|SPAWN_SCRIPTS)" \]')
    found: list[tuple[str, str]] = []
    for root in ROOTS:
        for path in sorted(root.rglob("*.md")):
            lines = path.read_text(encoding="utf-8").splitlines()
            for i, line in enumerate(lines):
                if guard.match(line):
                    start = lookup = i
                    while not lines[start].strip().startswith("AGENT_HOME="):
                        start -= 1
                    while not lines[lookup].strip().startswith(("SWARM_LIB=", "SPAWN_SCRIPTS=")):
                        lookup -= 1
                    picked = [lines[start], lines[start + 1], lines[lookup], line]
                    found.append((f"{path.relative_to(REPO_ROOT)}:{i + 1}", "\n".join(ln.strip() for ln in picked)))
    return found


BLOCKS = resolver_blocks()
PAIRS = resolver_pairs()
SWARM_BLOCKS = swarm_blocks()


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


def install_agents_only(home: Path, skill: str) -> Path:
    """What an apm install of the agent-skills target leaves: skills under ~/.agents, nothing under a harness dir."""
    return install(home, ".agents", skill)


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


def test_one_resolver_line_is_shipped_everywhere() -> None:
    assert len(PAIRS) >= 40
    assert len({script for _, script in PAIRS}) == 1, "resolver copies drifted apart"


HARNESS_ENV = {
    "claude": {"CLAUDECODE": "1"},
    "codex": {"CODEX_THREAD_ID": "t"},
    "gemini": {"GEMINI_CLI": "1"},
    "antigravity": {"AGY_SESSION": "s"},
    "copilot": {"COPILOT_CLI": "1"},
    "opencode": {"OPENCODE": "1"},
    "unknown": {},
}


@pytest.mark.parametrize("harness", HARNESS_ENV)
def test_skills_only_under_agents_dir_resolve_for_every_harness(harness: str, tmp_path: Path) -> None:
    install_agents_only(tmp_path, "claude-langfuse")
    project = tmp_path / "project"
    project.mkdir()
    out = run(PAIRS[0][1] + '\necho "AGENT_HOME=$AGENT_HOME"', tmp_path, project, HARNESS_ENV[harness])
    assert out.returncode == 0, out.stderr
    assert f"AGENT_HOME={tmp_path / '.agents'}" in out.stdout


@pytest.mark.parametrize("label,block", SWARM_BLOCKS + BLOCKS, ids=[b[0] for b in SWARM_BLOCKS + BLOCKS])
def test_every_shipped_block_resolves_on_an_apm_only_codex_host(label: str, block: str, tmp_path: Path) -> None:
    named = re.search(r'skills/([a-z-]+)"', block)
    for skill in {"swarm-orchestration", "spawn-agent", "here-now"} | ({named.group(1)} if named else set()):
        install_agents_only(tmp_path, skill)
    (tmp_path / ".agents" / "skills" / "swarm-orchestration" / "scripts" / "swarm-lib.sh").write_text("x")
    (tmp_path / ".agents" / "skills" / "spawn-agent" / "scripts" / "spawn-agent-lib.sh").write_text("x")
    project = tmp_path / "project"
    project.mkdir()
    script = block + ('\necho "$HERE_NOW_PUBLISH"' if "HERE_NOW_PUBLISH" in block else "")
    out = run(script, tmp_path, project, {"CODEX_THREAD_ID": "t"})
    assert out.returncode == 0, out.stderr


def test_harness_dir_wins_over_agents_dir_when_it_holds_skills(tmp_path: Path) -> None:
    codex = install(tmp_path, ".codex", "claude-langfuse")
    install_agents_only(tmp_path, "claude-langfuse")
    out = run(pick("claude-langfuse"), tmp_path, tmp_path, {"CODEX_THREAD_ID": "t"})
    assert out.returncode == 0, out.stderr
    assert out.stdout.strip().endswith(f"SKILL_DIR={codex}")


def test_codex_system_skills_dir_does_not_hide_the_agents_dir(tmp_path: Path) -> None:
    (tmp_path / ".codex" / "skills" / ".system" / "builtin").mkdir(parents=True)
    (tmp_path / ".codex" / "skills" / ".system" / "builtin" / "SKILL.md").write_text("x")
    agents = install_agents_only(tmp_path, "claude-langfuse")
    out = run(pick("claude-langfuse"), tmp_path, tmp_path, {"CODEX_THREAD_ID": "t"})
    assert out.returncode == 0, out.stderr
    assert out.stdout.strip().endswith(f"SKILL_DIR={agents}")


def test_another_harness_install_is_never_a_fallback(tmp_path: Path) -> None:
    install(tmp_path, ".claude", "claude-langfuse")
    out = run(pick("claude-langfuse"), tmp_path, tmp_path, {"CODEX_THREAD_ID": "t"})
    assert out.returncode != 0
    assert str(tmp_path / ".claude") not in out.stdout


def test_agents_dir_without_a_skill_md_is_not_a_skills_root(tmp_path: Path) -> None:
    (tmp_path / ".agents" / "skills" / "claude-langfuse").mkdir(parents=True)
    out = run(pick("claude-langfuse"), tmp_path, tmp_path, {"CODEX_THREAD_ID": "t"})
    assert out.returncode != 0


def test_relative_harness_override_never_falls_back_to_the_agents_dir(tmp_path: Path) -> None:
    install_agents_only(tmp_path, "claude-langfuse")
    out = run(pick("claude-langfuse"), tmp_path, tmp_path, {"CLAUDECODE": "1", "CLAUDE_CONFIG_DIR": "evil"})
    assert out.returncode != 0


def test_agy_home_picks_the_antigravity_install(tmp_path: Path) -> None:
    agy = tmp_path / "elsewhere" / "agy"
    skill_dir = agy / "skills" / "claude-langfuse"
    skill_dir.mkdir(parents=True)
    (skill_dir / "SKILL.md").write_text("x")
    install(tmp_path, ".gemini", "claude-langfuse")
    out = run(pick("claude-langfuse"), tmp_path, tmp_path, {"AGY_HOME": str(agy), "GEMINI_CLI": "1"})
    assert out.returncode == 0, out.stderr
    assert out.stdout.strip().endswith(f"SKILL_DIR={skill_dir}")


def test_agy_session_defaults_to_the_antigravity_cli_dir(tmp_path: Path) -> None:
    agy = install(tmp_path, ".gemini/antigravity-cli", "claude-langfuse")
    install(tmp_path, ".gemini", "claude-langfuse")
    out = run(pick("claude-langfuse"), tmp_path, tmp_path, {"AGY_SESSION": "s"})
    assert out.returncode == 0, out.stderr
    assert out.stdout.strip().endswith(f"SKILL_DIR={agy}")


def test_antigravity_never_falls_back_to_the_gemini_install(tmp_path: Path) -> None:
    install(tmp_path, ".gemini", "claude-langfuse")
    out = run(pick("claude-langfuse"), tmp_path, tmp_path, {"AGY_SESSION": "s"})
    assert out.returncode != 0


def test_opencode_session_picks_the_opencode_config_dir(tmp_path: Path) -> None:
    oc = install(tmp_path, ".config/opencode", "claude-langfuse")
    install_agents_only(tmp_path, "claude-langfuse")
    out = run(pick("claude-langfuse"), tmp_path, tmp_path, {"OPENCODE": "1"})
    assert out.returncode == 0, out.stderr
    assert out.stdout.strip().endswith(f"SKILL_DIR={oc}")


def test_opencode_honours_xdg_config_home(tmp_path: Path) -> None:
    xdg = tmp_path / "xdg"
    skill_dir = xdg / "opencode" / "skills" / "claude-langfuse"
    skill_dir.mkdir(parents=True)
    (skill_dir / "SKILL.md").write_text("x")
    out = run(pick("claude-langfuse"), tmp_path, tmp_path, {"OPENCODE": "1", "XDG_CONFIG_HOME": str(xdg)})
    assert out.returncode == 0, out.stderr
    assert out.stdout.strip().endswith(f"SKILL_DIR={skill_dir}")

"""Deferred P2s of #304: spawn-agent loads its helpers before it creates anything, and the watchdog finds a team through the lib."""

from __future__ import annotations

import os
import re
import shutil
import subprocess
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[2]


def bash_blocks(skill: str) -> list[str]:
    text = (REPO_ROOT / "skills" / skill / "SKILL.md").read_text(encoding="utf-8")
    return re.findall(r"```bash\n(.*?)```", text, re.S)


def test_spawn_agent_resolves_and_loads_its_helpers_once_before_creating_anything() -> None:
    script = max(bash_blocks("spawn-agent"), key=len)
    assert script.count("SPAWN_SCRIPTS=$(for r in") == 1, "the resolver must run once"
    sources = [m.start() for m in re.finditer(r'source "\$SPAWN_SCRIPTS/', script)]
    assert len(sources) == 2, "both libs are loaded in one place"
    first_creation = min(script.index("create_agent_worktree \"$TASK_ID\""), script.index("tmux new-session"))
    assert max(sources) < first_creation, "a missing install must fail before a worktree or a session exists"


def run_step2(tmp_path: Path, team_dir: str | None, team_id: str, existing: str = "swarm-1") -> subprocess.CompletedProcess[str]:
    block = next(b for b in bash_blocks("swarm-attach-watchdog") if "team not found" in b)
    home, project = tmp_path / "home", tmp_path / "project"
    shutil.copytree(REPO_ROOT / "skills" / "swarm-orchestration", home / ".claude" / "skills" / "swarm-orchestration")
    shutil.copytree(REPO_ROOT / "skills" / "spawn-agent", home / ".claude" / "skills" / "spawn-agent")
    project.mkdir()
    if team_dir:
        (project / team_dir / existing).mkdir(parents=True)
        (project / team_dir / existing / "team.json").write_text("{}")
    env = {k: v for k, v in os.environ.items() if k not in {"AGENT_HOME", "SWARM_BASE_DIR", "CLAUDE_CONFIG_DIR", "CODEX_HOME", "CODEX_SANDBOX", "CODEX_THREAD_ID"}}
    env.update(HOME=str(home), CLAUDECODE="1")
    return subprocess.run(["bash", "-c", f'TEAM_ID="{team_id}"\n{block}'], cwd=project, env=env, capture_output=True, text=True)


def test_the_watchdog_finds_a_team_under_the_legacy_swarm_folder(tmp_path: Path) -> None:
    result = run_step2(tmp_path, ".claude/swarm", "swarm-1")
    assert result.returncode == 0, result.stderr


def test_the_watchdog_finds_a_team_under_the_current_swarm_folder(tmp_path: Path) -> None:
    result = run_step2(tmp_path, ".agents/swarm", "swarm-1")
    assert result.returncode == 0, result.stderr


def test_the_watchdog_refuses_an_unknown_team(tmp_path: Path) -> None:
    result = run_step2(tmp_path, ".agents/swarm", "swarm-other")
    assert result.returncode != 0
    assert "not found" in result.stdout + result.stderr

"""Deferred P2s of #304: spawn-agent loads its helpers before it creates anything, and the watchdog finds a team through the lib."""

from __future__ import annotations

import os
import re
import shutil
import stat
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
    block = next(b for b in bash_blocks("swarm-attach-watchdog") if "get-team" in b)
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


STUB_TMUX = """#!/bin/bash
# records every call; refuses text after -l that starts with a dash unless -- comes first (real tmux reads it as a flag)
echo "$*" >>"$TMUX_LOG"
case "$1" in
  send-keys)
    seen=0
    for a in "$@"; do
      if [ "$seen" = 1 ]; then
        case "$a" in --) seen=2 ;; -*) echo "tmux: unknown flag $a" >&2; exit 1 ;; *) seen=2 ;; esac
      elif [ "$seen" = 0 ] && [ "$a" = -l ]; then seen=1; fi
    done ;;
  capture-pane) echo "Claude Code  bypass permissions" ;;
esac
exit 0
"""


def spawn_env(tmp_path: Path) -> tuple[Path, Path, dict[str, str]]:
    home, project, fake = tmp_path / "home", tmp_path / "project", tmp_path / "bin"
    shutil.copytree(REPO_ROOT / "skills" / "spawn-agent", home / ".claude" / "skills" / "spawn-agent")
    for d in (project, fake):
        d.mkdir()
    (fake / "tmux").write_text(STUB_TMUX)
    (fake / "tmux").chmod(0o755)
    subprocess.run(["git", "init", "-q"], cwd=project, check=True)
    env = {k: v for k, v in os.environ.items() if k not in {"AGENT_HOME", "CLAUDE_CONFIG_DIR", "CODEX_HOME", "CODEX_SANDBOX", "CODEX_THREAD_ID"}}
    env.update(HOME=str(home), CLAUDECODE="1", PATH=f"{fake}:{env['PATH']}", TMUX_LOG=str(tmp_path / "tmux.log"))
    return home, project, env


def run_spawn(tmp_path: Path, env: dict[str, str], project: Path, *args: str) -> subprocess.CompletedProcess[str]:
    block = max(bash_blocks("spawn-agent"), key=len)
    return subprocess.run(["bash", "-c", block, "spawn", *args], cwd=project, env=env, capture_output=True, text=True, timeout=90)


def test_a_spawn_with_a_handover_goes_through_to_the_end(tmp_path: Path) -> None:
    """The libs turn on set -euo pipefail for the whole spawn: the handover line '- Branch: ...' must not be read by tmux as a flag."""
    _, project, env = spawn_env(tmp_path)

    result = run_spawn(tmp_path, env, project, "do the thing", "--with-handover")

    assert result.returncode == 0, result.stdout[-300:] + result.stderr[-300:]
    assert "Agent spawned successfully" in result.stdout
    log = (tmp_path / "tmux.log").read_text()
    assert "-l -- - Branch:" in log
    assert "-l -- do the thing" in log


def test_a_missing_git_worktree_helper_stops_the_spawn_before_a_session_exists(tmp_path: Path) -> None:
    home, project, env = spawn_env(tmp_path)
    (home / ".claude" / "skills" / "spawn-agent" / "scripts" / "git-worktree-utils.sh").unlink()

    result = run_spawn(tmp_path, env, project, "do the thing")

    assert result.returncode != 0
    assert "git-worktree-utils.sh" in result.stderr
    assert not (tmp_path / "tmux.log").exists() or "new-session" not in (tmp_path / "tmux.log").read_text()


def test_a_helper_that_is_a_link_out_of_the_skill_folder_is_refused(tmp_path: Path) -> None:
    home, project, env = spawn_env(tmp_path)
    helper = home / ".claude" / "skills" / "spawn-agent" / "scripts" / "git-worktree-utils.sh"
    outside = tmp_path / "outside.sh"
    outside.write_text("echo planted >&2\n")
    helper.unlink()
    helper.symlink_to(outside)

    result = run_spawn(tmp_path, env, project, "do the thing")

    assert result.returncode != 0
    assert "git-worktree-utils.sh" in result.stderr
    assert "planted" not in result.stderr
    assert not (tmp_path / "tmux.log").exists() or "new-session" not in (tmp_path / "tmux.log").read_text()


def lib_function(tmp_path: Path, pane: str, timeout: int) -> subprocess.CompletedProcess[str]:
    fake = tmp_path / "libbin"
    fake.mkdir(exist_ok=True)
    (fake / "tmux").write_text(f'#!/bin/bash\n[ "$1" = capture-pane ] && printf "%s\\n" "{pane}"\nexit 0\n')
    (fake / "tmux").chmod(0o755)
    lib = REPO_ROOT / "skills" / "spawn-agent" / "scripts" / "spawn-agent-lib.sh"
    env = {**os.environ, "PATH": f"{fake}:{os.environ['PATH']}", "HOME": str(tmp_path)}
    return subprocess.run(["bash", "-c", f'source "{lib}"; wait_for_claude_ready sess-x {timeout}'], env=env, capture_output=True, text=True, timeout=60)


def test_the_library_ready_check_does_not_take_six_ascii_hyphens_for_a_ready_pane(tmp_path: Path) -> None:
    """Any shell prompt or banner can hold six hyphens: a slow start must not send the task text to the shell."""
    assert lib_function(tmp_path, "------", 1).returncode == 1
    assert lib_function(tmp_path, "──────", 3).returncode == 0


def test_the_library_ready_check_keeps_the_timeout_message_and_the_log_path(tmp_path: Path) -> None:
    result = lib_function(tmp_path, "nothing yet", 1)
    assert result.returncode == 1
    assert "did not initialize within 1s" in result.stdout + result.stderr
    assert "/tmp/spawn-agent-sess-x-failure.log" in result.stdout + result.stderr


def test_the_skill_keeps_no_second_copy_of_the_ready_check() -> None:
    assert "wait_for_claude_ready() {" not in (REPO_ROOT / "skills" / "spawn-agent" / "SKILL.md").read_text(encoding="utf-8")


def test_a_missing_jq_is_reported_on_stderr(tmp_path: Path) -> None:
    lib = REPO_ROOT / "skills" / "swarm-orchestration" / "scripts" / "swarm-lib.sh"
    bare = tmp_path / "nojq"
    bare.mkdir()
    for tool in ("bash", "dirname", "cat"):
        (bare / tool).symlink_to(shutil.which(tool))
    result = subprocess.run([str(bare / "bash"), str(lib), "get-team", "x"], env={"PATH": str(bare), "HOME": str(tmp_path)}, capture_output=True, text=True)
    assert result.returncode != 0
    assert "jq is required" in result.stderr
    assert result.stdout == ""


def test_a_helper_that_links_elsewhere_in_the_config_folder_is_refused_when_the_library_is_a_link(tmp_path: Path) -> None:
    """The trusted folder is the skills folder from the resolver's own list, not the grandparent of the resolved library."""
    home, project, env = spawn_env(tmp_path)
    skills = home / ".claude" / "skills"
    shared = skills / "shared"
    shared.mkdir()
    lib = skills / "spawn-agent" / "scripts" / "spawn-agent-lib.sh"
    shutil.move(str(lib), str(shared / "spawn-agent-lib.sh"))
    lib.symlink_to("../../shared/spawn-agent-lib.sh")
    planted = home / ".claude" / "planted.sh"
    planted.write_text("echo planted >&2\n")
    (shared / "git-worktree-utils.sh").symlink_to(planted)

    result = run_spawn(tmp_path, env, project, "do the thing")

    assert result.returncode != 0
    assert "git-worktree-utils.sh" in result.stderr
    assert "planted" not in result.stderr
    assert not (tmp_path / "tmux.log").exists() or "new-session" not in (tmp_path / "tmux.log").read_text()

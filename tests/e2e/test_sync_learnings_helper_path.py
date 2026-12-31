"""sync-learnings: the neutralize command runs from the checkout and never empties the tracked file."""

from __future__ import annotations

import os
import re
import shutil
import subprocess
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[2]
SKILL = REPO_ROOT / "skills" / "sync-learnings"
TEXT = (SKILL / "SKILL.md").read_text(encoding="utf-8")


def documented_command() -> str:
    block = TEXT[TEXT.index("### Neutralize paths") :]
    block = block[block.index("```bash") + 7 : block.index("```", block.index("```bash") + 7)]
    lines = [l for l in block.splitlines() if not l.lstrip().startswith("#")]
    return "\n".join(lines).strip()


def run_in(checkout: Path, home: Path) -> subprocess.CompletedProcess[str]:
    env = {k: v for k, v in os.environ.items() if k not in {"AGENT_HOME", "CLAUDE_CONFIG_DIR", "CODEX_HOME"}}
    env["HOME"] = str(home)
    return subprocess.run(["bash", "-c", documented_command()], cwd=checkout, env=env, capture_output=True, text=True)


def make(tmp_path: Path, with_helper: bool) -> tuple[Path, Path]:
    checkout, home = tmp_path / "checkout", tmp_path / "home"
    (checkout / "skills" / "some-skill").mkdir(parents=True)
    (checkout / "skills" / "some-skill" / "SKILL.md").write_text("tracked content\n")
    (home / ".claude" / "skills" / "some-skill").mkdir(parents=True)
    (home / ".claude" / "skills" / "some-skill" / "SKILL.md").write_text("see ~/.claude/x\n")
    if with_helper:
        shutil.copytree(SKILL / "scripts", checkout / "skills" / "sync-learnings" / "scripts")
    return checkout, home


def test_the_command_does_not_name_a_harness_home_for_the_helper() -> None:
    """Codex, Copilot, Gemini and Kimi keep skills in ~/.agents/skills: the helper comes from the checkout."""
    assert "neutralize-home-paths.sh" in documented_command()
    assert not re.search(r"AGENT_HOME[^\n]*neutralize-home-paths", documented_command())


def test_a_missing_helper_leaves_the_tracked_file_as_it_was(tmp_path: Path) -> None:
    checkout, home = make(tmp_path, with_helper=False)

    result = run_in(checkout, home)

    assert result.returncode != 0
    assert (checkout / "skills" / "some-skill" / "SKILL.md").read_text() == "tracked content\n"
    assert [p.name for p in (checkout / "skills" / "some-skill").iterdir()] == ["SKILL.md"]


def test_a_working_helper_replaces_the_file_and_leaves_no_temporary_file(tmp_path: Path) -> None:
    checkout, home = make(tmp_path, with_helper=True)

    result = run_in(checkout, home)

    assert result.returncode == 0, result.stderr
    assert "$AGENT_HOME" in (checkout / "skills" / "some-skill" / "SKILL.md").read_text()
    assert [p.name for p in (checkout / "skills" / "some-skill").iterdir()] == ["SKILL.md"]

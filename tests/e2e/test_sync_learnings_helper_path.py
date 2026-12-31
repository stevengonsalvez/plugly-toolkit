"""sync-learnings: the neutralize command must not depend on the directory it runs from."""

from __future__ import annotations

import re
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[2]
TEXT = (REPO_ROOT / "skills" / "sync-learnings" / "SKILL.md").read_text(encoding="utf-8")


def test_neutralize_command_names_the_installed_helper_by_absolute_path() -> None:
    """Run from the skill directory, `> skills/x/SKILL.md` lands inside the skill: the redirect target is relative to the checkout."""
    commands = [l for l in TEXT.splitlines() if "neutralize-home-paths.sh" in l and re.match(r"\s*bash\b", l)]
    assert commands, "no neutralize-home-paths.sh command found in SKILL.md"
    for line in commands:
        assert re.search(r'bash\s+"?\$\{?AGENT_HOME', line), f"relative helper path: {line.strip()[:90]}"
    assert "Run from this skill's directory" not in TEXT
    assert (REPO_ROOT / "skills" / "sync-learnings" / "scripts" / "neutralize-home-paths.sh").is_file()

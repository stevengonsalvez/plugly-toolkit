"""Shipped content must not depend on bootstrap.js placeholder substitution.

APM installs skills, agents, utilities and the CLAUDE.md template verbatim, so a
literal TOOL_DIR token reaches the user as broken text. Content uses paths
relative to its own directory, or an `$AGENT_HOME` variable resolved at runtime,
instead.
"""

from __future__ import annotations

import re
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[2]

SKILL_ROOTS = [
    REPO_ROOT / "skills",
    REPO_ROOT / "agents",
    REPO_ROOT / "utilities",
    REPO_ROOT / "claude-code-4.5",
    *sorted((REPO_ROOT / "packages").glob("*/.apm/skills")),
    *sorted((REPO_ROOT / "plugins").glob("*/skills")),
]

# Matches the token plain and with backslash-escaped braces.
PLACEHOLDER = re.compile(r"\\?\{\\?\{(?:HOME_)?TOOL_DIR\\?\}\\?\}")


def find_placeholders(roots: list[Path]) -> list[str]:
    """Return ``path:line`` for every placeholder under the given roots."""
    hits: list[str] = []
    for root in roots:
        for path in sorted(root.rglob("*")):
            if not path.is_file():
                continue
            try:
                text = path.read_text(encoding="utf-8")
            except (UnicodeDecodeError, OSError):
                continue
            for lineno, line in enumerate(text.splitlines(), 1):
                if PLACEHOLDER.search(line):
                    hits.append(f"{path}:{lineno}")
    return hits


def test_scanned_roots_exist() -> None:
    missing = [str(r) for r in SKILL_ROOTS[:4] if not r.is_dir()]
    assert missing == []


def test_no_shipped_content_uses_bootstrap_placeholders() -> None:
    assert find_placeholders(SKILL_ROOTS) == []


def test_detector_catches_plain_and_escaped_tokens(tmp_path: Path) -> None:
    skill = tmp_path / "demo"
    skill.mkdir()
    (skill / "SKILL.md").write_text(
        "a {{TOOL_DIR}}/x\nb {{HOME_TOOL_DIR}}/y\nc \\{\\{TOOL_DIR\\}\\}/z\nclean $AGENT_HOME/w\n"
    )
    hits = find_placeholders([tmp_path])
    assert len(hits) == 3

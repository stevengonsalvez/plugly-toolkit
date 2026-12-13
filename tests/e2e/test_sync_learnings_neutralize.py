"""sync-learnings path neutralization must keep fallback expressions working."""

from __future__ import annotations

import os
import subprocess
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[2]
SKILL = REPO_ROOT / "skills" / "sync-learnings"
SCRIPT = SKILL / "scripts" / "neutralize-home-paths.sh"

RESOLVER = (
    'AGENT_HOME="${AGENT_HOME:-$(for d in "${CLAUDE_CONFIG_DIR:-$HOME/.claude}" '
    '"${CODEX_HOME:-$HOME/.codex}" "$HOME/.copilot" "$HOME/.gemini"; '
    'do [ -d "$d/skills" ] && { echo "$d"; break; }; done)}"'
)
FALLBACK = 'dest="${AGENT_HOME:-$HOME/.claude}/tailscale-services.json"'


def neutralize(text: str) -> str:
    result = subprocess.run(
        ["bash", str(SCRIPT)], input=text, capture_output=True, text=True, check=True
    )
    return result.stdout


def test_fallback_expression_survives_unchanged() -> None:
    assert neutralize(FALLBACK + "\n") == FALLBACK + "\n"


def test_resolver_line_survives_unchanged() -> None:
    assert neutralize(RESOLVER + "\n") == RESOLVER + "\n"


def test_list_line_with_an_agent_home_fallback_survives_unchanged() -> None:
    line = 'for root in "${AGENT_HOME:-}" "$HOME/.claude" "$HOME/.codex"; do :; done'
    assert neutralize(line + "\n") == line + "\n"


def test_resolved_home_paths_become_agent_home() -> None:
    text = "cat ~/.claude/skills/a\nls $HOME/.codex/agents\nkeep .claude/session/\n"
    assert neutralize(text) == "cat $AGENT_HOME/skills/a\nls $AGENT_HOME/agents\nkeep .claude/session/\n"


def test_transformed_fallback_resolves_under_home_with_agent_home_unset(tmp_path: Path) -> None:
    transformed = neutralize(FALLBACK + '\necho "$dest"\n')
    env = {k: v for k, v in os.environ.items() if k != "AGENT_HOME"}
    env["HOME"] = str(tmp_path)
    out = subprocess.run(
        ["bash", "-c", transformed], env=env, capture_output=True, text=True, check=True
    )
    assert out.stdout.strip() == f"{tmp_path}/.claude/tailscale-services.json"


def test_transformed_resolver_picks_a_harness_dir_with_agent_home_unset(tmp_path: Path) -> None:
    (tmp_path / ".codex" / "skills").mkdir(parents=True)
    transformed = neutralize(RESOLVER + '\necho "$AGENT_HOME"\n')
    env = {
        k: v
        for k, v in os.environ.items()
        if k not in {"AGENT_HOME", "CLAUDE_CONFIG_DIR", "CODEX_HOME"}
    }
    env["HOME"] = str(tmp_path)
    out = subprocess.run(
        ["bash", "-c", transformed], env=env, capture_output=True, text=True, check=True
    )
    assert out.stdout.strip() == str(tmp_path / ".codex")


def test_skill_points_at_the_script_not_an_inline_perl_rewrite() -> None:
    text = (SKILL / "SKILL.md").read_text(encoding="utf-8")
    assert "scripts/neutralize-home-paths.sh" in text
    assert "|\\$AGENT_HOME|g" not in text

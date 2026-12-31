"""The Claude agent sources carry no em-dash: both generators copy their text, so the generated files would carry it too."""

from __future__ import annotations

from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[2]
SOURCES = REPO_ROOT / "packages" / "toolkit-agents" / ".apm" / "agents"
# the QE agent pack holds a vendored copy of test-engineer.md (scripts/sync-qe-agent-pack)
COPIES = REPO_ROOT / "packages" / "qe-agent-pack" / ".apm" / "agents"
GENERATED = [
    REPO_ROOT / "packages" / "toolkit-agents-codex" / "agents",
    REPO_ROOT / "packages" / "toolkit-agents-opencode",
]
EM_DASH = "—"


def _holders(root: Path, pattern: str) -> list[str]:
    return sorted(str(p.relative_to(REPO_ROOT)) for p in root.rglob(pattern) if EM_DASH in p.read_text(encoding="utf-8"))


def test_no_claude_agent_source_has_an_em_dash() -> None:
    assert SOURCES.is_dir()
    assert _holders(SOURCES, "*.md") == []


def test_no_vendored_agent_copy_has_an_em_dash() -> None:
    assert COPIES.is_dir()
    assert _holders(COPIES, "*.md") == []


def test_no_generated_agent_has_an_em_dash() -> None:
    for root in GENERATED:
        assert root.is_dir(), root
        assert _holders(root, "*.toml") + _holders(root, "*.md") == []

"""The OpenCode agents are generated from the Claude ones: in sync, equally permissive, and loadable by OpenCode."""

from __future__ import annotations

import importlib.machinery
import importlib.util
import re
import subprocess
import sys
from pathlib import Path
from types import ModuleType

import pytest
import yaml

REPO_ROOT = Path(__file__).resolve().parents[2]
GENERATOR = REPO_ROOT / "scripts" / "generate-opencode-agents"
CLAUDE_AGENTS = REPO_ROOT / "packages" / "toolkit-agents" / ".apm" / "agents"
OPENCODE_AGENTS = REPO_ROOT / "packages" / "toolkit-agents-opencode" / ".apm" / "agents"
# Frontmatter keys of the published OpenCode AgentConfig (https://opencode.ai/config.json) this generator may write.
OPENCODE_KEYS = {"description", "mode", "color", "tools"}
EDIT_TOOLS = {"Write", "Edit", "MultiEdit"}


def load_generator() -> ModuleType:
    loader = importlib.machinery.SourceFileLoader("generate_opencode_agents", str(GENERATOR))
    spec = importlib.util.spec_from_loader(loader.name, loader)
    assert spec
    module = importlib.util.module_from_spec(spec)
    loader.exec_module(module)
    return module


def split(path: Path) -> tuple[str, str]:
    head, _, body = path.read_text(encoding="utf-8").removeprefix("---\n").partition("\n---\n")
    return head, body


def claude_tools(path: Path) -> list[str] | None:
    gen = load_generator()
    fields = gen.parse_frontmatter(split(path)[0], path)
    return gen.tool_names(fields["tools"], path) if "tools" in fields else None


CLAUDE_FILES = sorted(CLAUDE_AGENTS.rglob("*.md"))


def test_generated_tree_is_in_sync_with_the_claude_agents() -> None:
    out = subprocess.run([sys.executable, str(GENERATOR), "--check"], capture_output=True, text=True)
    assert out.returncode == 0, out.stderr


def test_every_claude_agent_has_one_opencode_agent_named_after_it() -> None:
    gen = load_generator()
    names = {gen.render(p)[0] for p in CLAUDE_FILES}
    assert len(names) == len(CLAUDE_FILES) == 16
    assert {p.stem for p in OPENCODE_AGENTS.glob("*.md")} == names
    assert "swarm-leader" in names


@pytest.mark.parametrize("path", CLAUDE_FILES, ids=lambda p: p.name)
def test_claude_agents_keep_a_tool_list_claude_code_enforces(path: Path) -> None:
    """A mapping in a Claude file makes Claude Code grant all tools, so these files must never carry one."""
    tools = claude_tools(path)
    assert tools, f"{path.name} lists no tools"
    head = split(path)[0]
    assert not re.search(r"^tools:\s*\n\s+\S+:\s*(true|false)", head, re.M)
    assert not re.search(r"^mode:", head, re.M)


@pytest.mark.parametrize("path", CLAUDE_FILES, ids=lambda p: p.name)
def test_opencode_agent_is_as_permissive_as_its_claude_source(path: Path) -> None:
    gen = load_generator()
    name, _ = gen.render(path)
    fm = yaml.safe_load(split(OPENCODE_AGENTS / f"{name}.md")[0])
    assert set(fm) <= OPENCODE_KEYS
    assert fm["mode"] == "subagent"
    assert isinstance(fm["description"], str) and fm["description"]
    tools = fm["tools"]
    assert list(tools)[0] == "*" and tools["*"] is False
    assert all(isinstance(v, bool) for v in tools.values())
    listed = set(claude_tools(path) or [])
    mutates = bool(listed & EDIT_TOOLS)
    assert (tools["write"], tools["edit"], tools["patch"]) == (mutates,) * 3
    assert tools["bash"] is ("Bash" in listed)
    assert tools["webfetch"] is ("WebFetch" in listed)
    assert tools["task"] is ("Task" in listed)
    if "color" in fm:
        assert re.fullmatch(r"#[0-9a-fA-F]{6}", fm["color"])


def test_read_only_agents_exist_and_stay_read_only() -> None:
    read_only = [p for p in CLAUDE_FILES if not set(claude_tools(p) or []) & EDIT_TOOLS]
    assert {p.stem for p in read_only} >= {"code-reviewer", "code-archaeologist", "deep-reasoner", "web-search-researcher"}
    for path in read_only:
        fm = yaml.safe_load(split(OPENCODE_AGENTS / f"{load_generator().render(path)[0]}.md")[0])
        assert not any(fm["tools"][t] for t in ("write", "edit", "patch")), path.name


@pytest.fixture
def sandbox(tmp_path: Path) -> ModuleType:
    gen = load_generator()
    gen.ROOT = tmp_path
    gen.SRC = tmp_path / "src"
    gen.DST = tmp_path / "out"
    gen.SRC.mkdir()
    return gen


def agent(gen: ModuleType, name: str, text: str) -> None:
    (gen.SRC / f"{name}.md").write_text(text, encoding="utf-8")


def test_a_description_that_is_not_valid_yaml_is_requoted(sandbox: ModuleType) -> None:
    agent(sandbox, "a", "---\nname: a\ndescription: Read-only: returns a report\ntools: Read\n---\nbody\n")
    fm = yaml.safe_load(sandbox.generate()["a.md"].split("---\n")[1])
    assert fm["description"] == "Read-only: returns a report"


def test_folded_and_quoted_descriptions_are_read(sandbox: ModuleType) -> None:
    agent(sandbox, "a", "---\nname: a\ndescription: >-\n  one\n  two\ntools: Read\n---\nb\n")
    agent(sandbox, "b", '---\nname: b\ndescription: "say \\"hi\\""\ntools: Read\n---\nb\n')
    files = sandbox.generate()
    assert yaml.safe_load(files["a.md"].split("---\n")[1])["description"] == "one two"
    assert yaml.safe_load(files["b.md"].split("---\n")[1])["description"] == 'say "hi"'


def test_block_list_tools_and_named_color(sandbox: ModuleType) -> None:
    agent(sandbox, "a", "---\nname: a\ndescription: d\ncolor: yellow\ntools:\n  - Read\n  - Grep\n---\nb\n")
    fm = yaml.safe_load(sandbox.generate()["a.md"].split("---\n")[1])
    assert fm["color"] == "#EAB308" and fm["tools"]["read"] and fm["tools"]["grep"] and not fm["tools"]["bash"]


def test_an_agent_without_tools_stays_unrestricted(sandbox: ModuleType) -> None:
    agent(sandbox, "a", "---\nname: a\ndescription: d\n---\nb\n")
    assert "tools" not in yaml.safe_load(sandbox.generate()["a.md"].split("---\n")[1])


@pytest.mark.parametrize(
    "front",
    ["tools: Read, Teleport", "tools: Read\nhooks: x", "tools: Read\ncolor: chartreuse"],
    ids=["unknown-tool", "unknown-field", "unknown-color"],
)
def test_anything_without_a_mapping_fails_loudly(sandbox: ModuleType, front: str) -> None:
    agent(sandbox, "a", f"---\nname: a\ndescription: d\n{front}\n---\nb\n")
    with pytest.raises(sandbox.GenerateError):
        sandbox.generate()


def test_check_flags_a_missing_edited_and_stray_file(sandbox: ModuleType, monkeypatch: pytest.MonkeyPatch, capsys: pytest.CaptureFixture[str]) -> None:
    agent(sandbox, "a", "---\nname: a\ndescription: d\ntools: Read\n---\nb\n")
    monkeypatch.setattr(sys, "argv", ["generate-opencode-agents"])
    sandbox.main()
    monkeypatch.setattr(sys, "argv", ["generate-opencode-agents", "--check"])
    sandbox.main()
    (sandbox.DST / "a.md").write_text("edited\n")
    (sandbox.DST / "stray.md").write_text("x\n")
    with pytest.raises(SystemExit):
        sandbox.main()
    err = capsys.readouterr().err
    assert "a.md differs" in err and "stray.md is not generated" in err

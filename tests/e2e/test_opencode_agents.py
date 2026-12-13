"""The OpenCode agents are generated from the Claude ones: in sync, equally permissive, and loadable by OpenCode."""

from __future__ import annotations

import importlib.machinery
import importlib.util
import json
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
OPENCODE_KEYS = {"description", "mode", "color", "permission"}
EDIT_TOOLS = {"Write", "Edit", "MultiEdit"}
POLICY = json.loads((REPO_ROOT / "scripts" / "opencode-agent-policy.json").read_text(encoding="utf-8"))
# The invariant, written down independently of the generator: these agents never edit, and only some run commands.
READ_ONLY_BASH = {"code-reviewer": True, "code-archaeologist": True, "deep-reasoner": True, "web-search-researcher": False}


def load_script(path: Path) -> ModuleType:
    loader = importlib.machinery.SourceFileLoader(path.name.replace("-", "_"), str(path))
    spec = importlib.util.spec_from_loader(loader.name, loader)
    assert spec
    module = importlib.util.module_from_spec(spec)
    loader.exec_module(module)
    return module


def load_generator() -> ModuleType:
    return load_script(GENERATOR)


ASSERT = REPO_ROOT / "scripts" / "assert-opencode-agents"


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


def denied(path: Path) -> set[str]:
    fm = yaml.safe_load(split(path)[0])
    assert set(fm["permission"].values()) == {"deny"}
    return set(fm["permission"])


@pytest.mark.parametrize("path", CLAUDE_FILES, ids=lambda p: p.name)
def test_opencode_agent_denies_what_its_claude_source_leaves_out(path: Path) -> None:
    gen = load_generator()
    name, _ = gen.render(path)
    fm = yaml.safe_load(split(OPENCODE_AGENTS / f"{name}.md")[0])
    assert set(fm) <= OPENCODE_KEYS and "tools" not in fm
    assert fm["mode"] == "subagent"
    assert isinstance(fm["description"], str) and fm["description"]
    enabled = {p for p in gen.PERMISSIONS if p not in denied(OPENCODE_AGENTS / f"{name}.md")}
    fields = gen.parse_frontmatter(split(path)[0], path)
    assert enabled == gen.enabled_permissions(gen.tool_names(fields["tools"], path), path)
    assert enabled == set(POLICY[name]), f"{name}: the generated tools differ from scripts/opencode-agent-policy.json"
    if "color" in fm:
        assert re.fullmatch(r"#[0-9a-fA-F]{6}", fm["color"])


def test_policy_names_exactly_the_agents_there_are() -> None:
    assert set(POLICY) == {load_generator().render(p)[0] for p in CLAUDE_FILES}


@pytest.mark.parametrize("name,bash", READ_ONLY_BASH.items())
def test_read_only_agents_deny_edit_and_keep_bash_no_wider_than_claude(name: str, bash: bool) -> None:
    """Hardcoded on purpose: adding Edit or Bash to one of these must fail here, not pass by regenerating."""
    path = next(p for p in CLAUDE_FILES if load_generator().render(p)[0] == name)
    listed = set(claude_tools(path) or [])
    assert not listed & EDIT_TOOLS, f"{name} gained a write tool in its Claude source"
    assert ("Bash" in listed) is bash
    generated = denied(OPENCODE_AGENTS / f"{name}.md")
    assert "edit" in generated
    assert ("bash" in generated) is (not bash)
    assert "edit" not in POLICY[name] and ("bash" in POLICY[name]) is bash


def test_a_read_only_agent_that_gains_edit_or_bash_is_caught(sandbox: ModuleType) -> None:
    src = next(p for p in CLAUDE_FILES if p.name == "code-reviewer.md")
    for extra in ("Edit", "Write", "MultiEdit"):
        agent(sandbox, "a", split_text(src).replace("tools: LS, Read, Grep, Glob, Bash", f"tools: LS, Read, Grep, Glob, Bash, {extra}"))
        fm = yaml.safe_load(next(iter(sandbox.generate().values())).split("---\n")[1])
        assert "edit" not in fm.get("permission", {}), "the generator did not follow the source"
        assert {p for p in sandbox.PERMISSIONS if p not in fm.get("permission", {})} != set(POLICY["code-reviewer"])
    agent(sandbox, "a", split_text(src).replace("tools: LS, Read, Grep, Glob, Bash", "tools: LS, Read, Grep, Glob"))
    fm = yaml.safe_load(next(iter(sandbox.generate().values())).split("---\n")[1])
    assert {p for p in sandbox.PERMISSIONS if p not in fm["permission"]} != set(POLICY["code-reviewer"])


def split_text(path: Path) -> str:
    return path.read_text(encoding="utf-8")


def test_the_cli_check_flags_a_loosened_or_missing_deny() -> None:
    check = load_script(ASSERT)
    ask = [{"permission": "*", "action": "allow", "pattern": "*"}] + [{"permission": p, "action": "ask", "pattern": "*"} for p in check.PERMISSIONS]
    enabled = set(POLICY["code-reviewer"])
    denies = [{"permission": p, "action": "deny", "pattern": "*"} for p in check.PERMISSIONS if p not in enabled]
    assert check.violations("code-reviewer", enabled, ask + denies) == []
    assert check.violations("code-reviewer", enabled, ask) != []
    assert any("edit" in v for v in check.violations("code-reviewer", enabled, ask + denies[:0] + [{"permission": "edit", "action": "allow", "pattern": "*"}]))
    assert any("bash" in v for v in check.violations("code-reviewer", enabled - {"bash"}, ask + denies))
    loosened = ask + denies + [{"permission": "bash", "action": "allow", "pattern": "*"}]
    assert any("bash resolves to allow" in v for v in check.violations("code-reviewer", enabled, loosened))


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
    fm = yaml.safe_load(next(iter(sandbox.generate().values())).split("---\n")[1])
    assert fm["description"] == "Read-only: returns a report"


def test_folded_and_quoted_descriptions_are_read(sandbox: ModuleType) -> None:
    agent(sandbox, "a", "---\nname: a\ndescription: >-\n  one\n  two\ntools: Read\n---\nb\n")
    agent(sandbox, "b", '---\nname: b\ndescription: "say \\"hi\\""\ntools: Read\n---\nb\n')
    files = sandbox.generate()
    assert yaml.safe_load(files["a.md"].split("---\n")[1])["description"] == "one two"
    assert yaml.safe_load(files["b.md"].split("---\n")[1])["description"] == 'say "hi"'


def test_block_list_tools_and_named_color(sandbox: ModuleType) -> None:
    agent(sandbox, "a", "---\nname: a\ndescription: d\ncolor: yellow\ntools:\n  - Read\n  - Grep\n---\nb\n")
    fm = yaml.safe_load(next(iter(sandbox.generate().values())).split("---\n")[1])
    assert fm["color"] == "#EAB308"
    assert "read" not in fm["permission"] and "grep" not in fm["permission"] and fm["permission"]["bash"] == "deny"


def test_an_agent_without_tools_stays_unrestricted(sandbox: ModuleType) -> None:
    agent(sandbox, "a", "---\nname: a\ndescription: d\n---\nb\n")
    fm = yaml.safe_load(next(iter(sandbox.generate().values())).split("---\n")[1])
    assert "tools" not in fm and "permission" not in fm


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


def test_check_flags_a_nested_or_non_markdown_file(sandbox: ModuleType, monkeypatch: pytest.MonkeyPatch, capsys: pytest.CaptureFixture[str]) -> None:
    agent(sandbox, "a", "---\nname: a\ndescription: d\ntools: Read\n---\nb\n")
    monkeypatch.setattr(sys, "argv", ["generate-opencode-agents"])
    sandbox.main()
    (sandbox.DST / "sub").mkdir()
    (sandbox.DST / "sub" / "x.txt").write_text("x\n")
    monkeypatch.setattr(sys, "argv", ["generate-opencode-agents", "--check"])
    with pytest.raises(SystemExit):
        sandbox.main()
    assert "sub/x.txt is not generated" in capsys.readouterr().err

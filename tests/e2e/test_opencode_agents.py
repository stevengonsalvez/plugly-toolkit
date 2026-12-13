"""The OpenCode agents are generated from the Claude ones: in sync, equally permissive, and loadable by OpenCode."""

from __future__ import annotations

import importlib.machinery
import importlib.util
import json
import os
import re
import subprocess
import sys
from pathlib import Path
from types import ModuleType

import pytest
import yaml

REPO_ROOT = Path(__file__).resolve().parents[2]
GENERATOR = REPO_ROOT / "scripts" / "generate-opencode-agents"
ASSERT = REPO_ROOT / "scripts" / "assert-opencode-agents"
MUTATIONS = REPO_ROOT / "scripts" / "check-opencode-policy-mutations"
CLAUDE_AGENTS = REPO_ROOT / "packages" / "toolkit-agents" / ".apm" / "agents"
OPENCODE_AGENTS = REPO_ROOT / "packages" / "toolkit-agents-opencode" / ".apm" / "agents"
# Frontmatter keys of the published OpenCode AgentConfig (https://opencode.ai/config.json) this generator may write.
OPENCODE_KEYS = {"description", "mode", "color", "permission"}
EDIT_TOOLS = {"Write", "Edit", "MultiEdit"}
POLICY = json.loads((REPO_ROOT / "scripts" / "opencode-agent-policy.json").read_text(encoding="utf-8"))
# The invariant, written down independently of the generator and the policy file: these agents never edit, and only some
# run commands. Adding Edit or Bash to one of them must fail here, not pass by regenerating.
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


def split(path: Path) -> tuple[str, str]:
    head, _, body = path.read_text(encoding="utf-8").removeprefix("---\n").partition("\n---\n")
    return head, body


def split_text(path: Path) -> str:
    return path.read_text(encoding="utf-8")


def claude_tools(path: Path) -> list[str] | None:
    gen = load_generator()
    fields = gen.parse_frontmatter(split(path)[0], path)
    return gen.tool_names(fields["tools"], path) if "tools" in fields else None


def expected_mapping(entry: dict) -> dict:
    """The permission block a policy entry stands for, built here and not by the generator."""
    perms = load_generator().PERMISSIONS
    if entry["mode"] == "writer":
        return {p: "deny" for p in perms if p not in entry["inherit"]}
    out: dict = {"*": "deny"}
    for permission, pattern, action in entry["rules"]:
        if permission == "read":
            out.setdefault("read", {})[pattern] = action
        else:
            assert pattern == "*"
            out[permission] = action
    return out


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
def test_opencode_agent_carries_exactly_the_permissions_its_policy_entry_stands_for(path: Path) -> None:
    gen = load_generator()
    name, _ = gen.render(path)
    fm = yaml.safe_load(split(OPENCODE_AGENTS / f"{name}.md")[0])
    assert set(fm) <= OPENCODE_KEYS and "tools" not in fm
    assert fm["mode"] == "subagent"
    assert isinstance(fm["description"], str) and fm["description"]
    assert fm["permission"] == expected_mapping(POLICY[name])
    if POLICY[name]["mode"] == "read-only":
        assert list(fm["permission"])[0] == "*"
    fields = gen.parse_frontmatter(split(path)[0], path)
    enabled = gen.enabled_permissions(gen.tool_names(fields["tools"], path), path)
    entry = POLICY[name]
    granted = set(entry["inherit"]) if entry["mode"] == "writer" else {r[0] for r in entry["rules"]}
    assert enabled == granted, f"{name}: the Claude tools differ from scripts/opencode-agent-policy.json"
    assert (entry["mode"] == "writer") is ("edit" in enabled)
    if "color" in fm:
        assert re.fullmatch(r"#[0-9a-fA-F]{6}", fm["color"])


def test_policy_names_exactly_the_agents_there_are() -> None:
    assert set(POLICY) == {load_generator().render(p)[0] for p in CLAUDE_FILES}


@pytest.mark.parametrize("name,bash", READ_ONLY_BASH.items())
def test_read_only_agents_deny_everything_but_an_allow_list_and_keep_bash_no_wider_than_claude(name: str, bash: bool) -> None:
    path = next(p for p in CLAUDE_FILES if load_generator().render(p)[0] == name)
    listed = set(claude_tools(path) or [])
    assert not listed & EDIT_TOOLS, f"{name} gained a write tool in its Claude source"
    assert ("Bash" in listed) is bash
    entry = POLICY[name]
    assert entry["mode"] == "read-only"
    permission = yaml.safe_load(split(OPENCODE_AGENTS / f"{name}.md")[0])["permission"]
    assert list(permission)[0] == "*" and permission["*"] == "deny"
    assert ("bash" in permission) is bash
    if bash:
        assert permission["bash"] == "ask"
    assert "edit" not in permission and "task" not in permission
    assert permission["read"]["*.env"] == "ask"
    assert all(a != "allow" or p in {"read", "grep", "glob", "list"} for p, _, a in entry["rules"])


def generated_permission(sandbox_module: ModuleType, text: str, name: str = "a") -> dict:
    (sandbox_module.SRC / f"{name}.md").write_text(text, encoding="utf-8")
    return yaml.safe_load(next(iter(sandbox_module.generate().values())).split("---\n")[1])["permission"]


def test_a_read_only_agent_that_gains_edit_or_bash_no_longer_matches_its_policy(sandbox: ModuleType) -> None:
    src = split_text(next(p for p in CLAUDE_FILES if p.name == "code-reviewer.md"))
    base = "tools: LS, Read, Grep, Glob, Bash"
    want = expected_mapping(POLICY["code-reviewer"])
    assert generated_permission(sandbox, src) == want
    for extra in ("Edit", "Write", "MultiEdit"):
        assert generated_permission(sandbox, src.replace(base, f"{base}, {extra}")) != want
    assert generated_permission(sandbox, src.replace(base, "tools: LS, Read, Grep, Glob")) != want
    web = split_text(next(p for p in CLAUDE_FILES if p.name == "web-search-researcher.md"))
    wbase = "tools: WebSearch, WebFetch, TodoWrite, Read, Grep, Glob, LS"
    assert generated_permission(sandbox, web) == expected_mapping(POLICY["web-search-researcher"])
    assert generated_permission(sandbox, web.replace(wbase, f"{wbase}, Bash")) != expected_mapping(POLICY["web-search-researcher"])


def bare_baseline(check: ModuleType) -> list[dict]:
    return [{"permission": "*", "pattern": "*", "action": "allow"}] + [
        {"permission": p, "pattern": "*", "action": "ask"} for p in check.PERMISSIONS
    ]


def resolved(entry: dict, check: ModuleType) -> list[dict]:
    """What OpenCode resolves for an agent whose frontmatter is the policy entry's permission block."""
    rules = bare_baseline(check)
    if entry["mode"] == "writer":
        return rules + [{"permission": p, "pattern": "*", "action": "deny"} for p in check.PERMISSIONS if p not in entry["inherit"]]
    return rules + [{"permission": "*", "pattern": "*", "action": "deny"}] + [
        {"permission": p, "pattern": pat, "action": a} for p, pat, a in entry["rules"]
    ]


def test_the_cli_check_accepts_what_the_policy_describes() -> None:
    check = load_script(ASSERT)
    for name, entry in POLICY.items():
        assert check.violations(name, entry, resolved(entry, check), bare_baseline(check)) == [], name


@pytest.mark.parametrize(
    "extra",
    [
        {"permission": "bash", "pattern": "git *", "action": "allow"},
        {"permission": "read", "pattern": "*.env", "action": "allow"},
        {"permission": "edit", "pattern": "docs/*", "action": "allow"},
        {"permission": "mcp__tracker__create_issue", "pattern": "*", "action": "allow"},
        {"permission": "webfetch", "pattern": "*", "action": "allow"},
    ],
    ids=["scoped-bash", "env-read", "scoped-edit", "mcp-tool", "tool-level"],
)
def test_the_cli_check_flags_any_allow_the_policy_does_not_list(extra: dict) -> None:
    check = load_script(ASSERT)
    for name in ("code-reviewer", "web-search-researcher"):
        rules = resolved(POLICY[name], check) + [extra]
        assert check.violations(name, POLICY[name], rules, bare_baseline(check)) != [], (name, extra)


def test_the_cli_check_flags_a_missing_deny_all_and_a_writer_that_gains_a_tool() -> None:
    check = load_script(ASSERT)
    entry = POLICY["code-reviewer"]
    rules = [r for r in resolved(entry, check) if not (r["permission"] == "*" and r["action"] == "deny")]
    assert check.violations("code-reviewer", entry, rules, bare_baseline(check)) != []
    writer = POLICY["fast-worker"]
    rules = resolved(writer, check) + [{"permission": "webfetch", "pattern": "*", "action": "allow"}]
    assert check.violations("fast-worker", writer, rules, bare_baseline(check)) != []
    unmet = resolved(writer, check)[:-1]
    assert check.violations("fast-worker", writer, unmet, bare_baseline(check)) != []


@pytest.mark.skipif(not os.environ.get("OPENCODE_BIN"), reason="needs the OpenCode CLI: set OPENCODE_BIN")
def test_every_policy_mutation_is_rejected_by_the_real_cli() -> None:
    out = subprocess.run([str(MUTATIONS), os.environ["OPENCODE_BIN"]], capture_output=True, text=True)
    assert out.returncode == 0, out.stdout + out.stderr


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
    assert fm["permission"]["*"] == "deny" and fm["permission"]["grep"] == "allow" and "bash" not in fm["permission"]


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

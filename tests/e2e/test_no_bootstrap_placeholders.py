"""Shipped content must not depend on bootstrap.js placeholder substitution.

APM installs skills, agents, utilities and the CLAUDE.md template verbatim, so a
literal TOOL_DIR token reaches the user as broken text. Content uses paths
relative to its own directory, or an `$AGENT_HOME` variable resolved at runtime,
instead.

The scanned roots come from the manifests (apm/apm.yml, apm/plugins.apm.yml,
packages/*/apm.yml, plugins/*/plugin.json), so a renamed or emptied root fails
loudly instead of matching nothing.
"""

from __future__ import annotations

import json
import os
import re
from pathlib import Path

import pytest
import yaml

REPO_ROOT = Path(__file__).resolve().parents[2]
TOOLKIT_PREFIX = "stevengonsalvez/plugly-toolkit/"

# Matches the token plain and with backslash-escaped braces.
PLACEHOLDER = re.compile(rb"\\?\{\\?\{(?:HOME_)?TOOL_DIR\\?\}\\?\}")

Hit = tuple[str, int, str]


class ScanError(AssertionError):
    """A root could not be read in full, so a clean result would prove nothing."""


def scan_root(root: Path) -> tuple[list[Hit], int]:
    """Return (hits, files_scanned). Unreadable or empty roots raise ScanError."""
    if not root.is_dir():
        raise ScanError(f"scan root is not a directory: {root}")
    hits: list[Hit] = []
    scanned = 0
    for path in sorted(root.rglob("*")):
        if path.is_symlink() and not path.exists():
            raise ScanError(f"broken symlink: {path}")
        if not path.is_file():
            continue
        try:
            data = path.read_bytes()
        except OSError as exc:
            raise ScanError(f"cannot read {path}: {exc}") from exc
        scanned += 1
        for lineno, line in enumerate(data.splitlines(), 1):
            if PLACEHOLDER.search(line):
                hits.append((str(path.relative_to(root)), lineno, line.decode("utf-8", "replace")))
    if scanned == 0:
        raise ScanError(f"scan root holds no files: {root}")
    return hits, scanned


def local_skill_names(manifest: Path) -> list[str]:
    doc = yaml.safe_load(manifest.read_text(encoding="utf-8"))
    entries = doc["dependencies"]["apm"]
    return sorted(
        e.removeprefix(TOOLKIT_PREFIX + "skills/")
        for e in entries
        if isinstance(e, str) and e.startswith(TOOLKIT_PREFIX + "skills/")
    )


def shipped_roots() -> dict[str, Path]:
    roots: dict[str, Path] = {
        "skills": REPO_ROOT / "skills",
        "agents": REPO_ROOT / "agents",
        "utilities": REPO_ROOT / "utilities",
        "claude-code-4.5": REPO_ROOT / "claude-code-4.5",
    }
    for manifest in sorted((REPO_ROOT / "packages").glob("*/apm.yml")):
        roots[f"package:{manifest.parent.name}"] = manifest.parent / ".apm"
    for manifest in sorted((REPO_ROOT / "plugins").glob("*/plugin.json")):
        skills = json.loads(manifest.read_text(encoding="utf-8")).get("skills")
        if skills:
            roots[f"plugin:{manifest.parent.name}"] = (manifest.parent / skills).resolve()
    return roots


def test_skills_root_matches_the_apm_manifest() -> None:
    on_disk = sorted(p.name for p in (REPO_ROOT / "skills").iterdir() if p.is_dir())
    assert on_disk == local_skill_names(REPO_ROOT / "apm" / "apm.yml")


def test_package_roots_cover_every_package_manifest() -> None:
    manifests = sorted((REPO_ROOT / "packages").glob("*/apm.yml"))
    assert manifests, "no packages/*/apm.yml found: the package glob matched nothing"
    roots = shipped_roots()
    for manifest in manifests:
        assert roots[f"package:{manifest.parent.name}"].is_dir()


def test_plugin_roots_cover_every_plugin_the_plugins_manifest_installs() -> None:
    doc = yaml.safe_load((REPO_ROOT / "apm" / "plugins.apm.yml").read_text(encoding="utf-8"))
    installed = sorted(
        e.removeprefix(TOOLKIT_PREFIX + "plugins/")
        for e in doc["dependencies"]["apm"]
        if isinstance(e, str) and e.startswith(TOOLKIT_PREFIX + "plugins/")
    )
    assert installed, "apm/plugins.apm.yml lists no toolkit plugins"
    roots = shipped_roots()
    assert [name for name in installed if f"plugin:{name}" not in roots] == []


def test_no_shipped_content_uses_bootstrap_placeholders() -> None:
    roots = shipped_roots()
    hits = {name: scan_root(root)[0] for name, root in roots.items()}
    assert {name: found for name, found in hits.items() if found} == {}


def test_every_shipped_root_holds_files() -> None:
    assert {name: scan_root(root)[1] > 0 for name, root in shipped_roots().items()} == {
        name: True for name in shipped_roots()
    }


def test_detector_reports_exact_lines_for_plain_and_escaped_tokens(tmp_path: Path) -> None:
    skill = tmp_path / "demo"
    skill.mkdir()
    (skill / "SKILL.md").write_text(
        "a {{TOOL_DIR}}/x\nb {{HOME_TOOL_DIR}}/y\nc \\{\\{TOOL_DIR\\}\\}/z\nclean $AGENT_HOME/w\n"
    )
    hits, scanned = scan_root(tmp_path)
    assert scanned == 1
    assert hits == [
        ("demo/SKILL.md", 1, "a {{TOOL_DIR}}/x"),
        ("demo/SKILL.md", 2, "b {{HOME_TOOL_DIR}}/y"),
        ("demo/SKILL.md", 3, "c \\{\\{TOOL_DIR\\}\\}/z"),
    ]


def test_detector_scans_binary_files_instead_of_skipping_them(tmp_path: Path) -> None:
    (tmp_path / "blob.bin").write_bytes(b"\xff\xfe\x00 {{TOOL_DIR}}/x \xff\n")
    hits, _ = scan_root(tmp_path)
    assert [(name, line) for name, line, _ in hits] == [("blob.bin", 1)]


def test_empty_root_fails(tmp_path: Path) -> None:
    (tmp_path / "only-a-dir").mkdir()
    with pytest.raises(ScanError, match="holds no files"):
        scan_root(tmp_path)


def test_missing_root_fails(tmp_path: Path) -> None:
    with pytest.raises(ScanError, match="not a directory"):
        scan_root(tmp_path / "absent")


def test_broken_symlink_fails(tmp_path: Path) -> None:
    (tmp_path / "ok.md").write_text("fine\n")
    (tmp_path / "dangling.md").symlink_to(tmp_path / "gone.md")
    with pytest.raises(ScanError, match="broken symlink"):
        scan_root(tmp_path)


@pytest.mark.skipif(os.geteuid() == 0, reason="root reads files regardless of mode")
def test_unreadable_file_fails(tmp_path: Path) -> None:
    locked = tmp_path / "locked.md"
    locked.write_text("{{TOOL_DIR}}\n")
    locked.chmod(0)
    try:
        with pytest.raises(ScanError, match="cannot read"):
            scan_root(tmp_path)
    finally:
        locked.chmod(0o644)

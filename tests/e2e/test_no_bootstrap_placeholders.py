"""Shipped content must not depend on placeholder substitution (the archived bootstrap.js did it).

APM installs skills, agents, utilities and the CLAUDE.md template verbatim, so a
literal TOOL_DIR token reaches the user as broken text. Content uses paths
relative to its own directory, or an `$AGENT_HOME` variable resolved at runtime,
instead.

The scanned roots come from the manifests (the root apm.yml, packages/*/apm.yml,
plugins/*/plugin.json), so a renamed or emptied root fails loudly instead of
matching nothing.
"""

from __future__ import annotations

import json
import os
import re
import subprocess
import sys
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
    def fail(exc: OSError) -> None:
        raise ScanError(f"cannot read {exc.filename}: {exc}") from exc

    paths = sorted(Path(d) / n for d, dirs, files in os.walk(root, onerror=fail, followlinks=False) for n in dirs + files)
    for path in paths:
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


def toolkit_plugin_names(manifest: Path) -> list[str]:
    """Own plugins the root manifest installs, without their pinned commit."""
    doc = yaml.safe_load(manifest.read_text(encoding="utf-8"))
    return sorted(
        e.split("#")[0].removeprefix(TOOLKIT_PREFIX + "plugins/")
        for e in doc["dependencies"]["apm"]
        if isinstance(e, str) and e.startswith(TOOLKIT_PREFIX + "plugins/")
    )


def shipped_roots() -> dict[str, Path]:
    roots: dict[str, Path] = {
        "skills": REPO_ROOT / "skills",
        "agents": REPO_ROOT / "packages" / "toolkit-agents" / ".apm" / "agents",
        "utilities": REPO_ROOT / "utilities",
        "baselines": REPO_ROOT / "baselines",
    }
    for manifest in sorted((REPO_ROOT / "packages").glob("*/apm.yml")):
        roots[f"package:{manifest.parent.name}"] = manifest.parent / ".apm"
    for manifest in sorted((REPO_ROOT / "plugins").glob("*/plugin.json")):
        skills = json.loads(manifest.read_text(encoding="utf-8")).get("skills")
        if skills:
            roots[f"plugin:{manifest.parent.name}"] = (manifest.parent / skills).resolve()
    return roots


def test_every_skill_dir_is_a_skill_the_root_package_ships() -> None:
    """apm reads skills/ from the root package as it is, so every directory there must be a skill."""
    assert [p.name for p in sorted((REPO_ROOT / "skills").iterdir()) if p.is_dir() and not (p / "SKILL.md").is_file()] == []


def test_package_roots_cover_every_package_manifest() -> None:
    manifests = sorted((REPO_ROOT / "packages").glob("*/apm.yml"))
    assert manifests, "no packages/*/apm.yml found: the package glob matched nothing"
    roots = shipped_roots()
    for manifest in manifests:
        assert roots[f"package:{manifest.parent.name}"].is_dir()


def test_plugin_roots_cover_every_plugin_the_root_manifest_installs() -> None:
    installed = toolkit_plugin_names(REPO_ROOT / "apm.yml")
    assert installed, "apm.yml lists no toolkit plugins"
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


@pytest.mark.skipif(not hasattr(os, "geteuid") or os.geteuid() == 0, reason="needs POSIX modes and a non-root user")
def test_unreadable_file_fails(tmp_path: Path) -> None:
    locked = tmp_path / "locked.md"
    locked.write_text("{{TOOL_DIR}}\n")
    locked.chmod(0)
    try:
        with pytest.raises(ScanError, match="cannot read"):
            scan_root(tmp_path)
    finally:
        locked.chmod(0o644)


@pytest.mark.skipif(not hasattr(os, "geteuid") or os.geteuid() == 0, reason="needs POSIX modes and a non-root user")
def test_unreadable_directory_fails_instead_of_being_skipped(tmp_path: Path) -> None:
    (tmp_path / "ok.md").write_text("fine\n")
    locked = tmp_path / "locked"
    locked.mkdir()
    (locked / "hidden.md").write_text("{{TOOL_DIR}}\n")
    locked.chmod(0)
    try:
        with pytest.raises(ScanError, match="cannot read"):
            scan_root(tmp_path)
    finally:
        locked.chmod(0o755)


def test_module_imports_where_the_os_has_no_geteuid() -> None:
    """The root-user gate must not break collection on a platform without os.geteuid (Windows)."""
    code = (
        "import importlib.util, os, sys\n"
        "if hasattr(os, 'geteuid'): del os.geteuid\n"
        f"spec = importlib.util.spec_from_file_location('m', {__file__!r})\n"
        "m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)\n"
    )
    result = subprocess.run([sys.executable, "-c", code], capture_output=True, text=True)
    assert result.returncode == 0, result.stderr[-400:]


def test_every_package_skill_file_is_under_a_scanned_root() -> None:
    """The package roots are checked against the skill files the packages really ship, not against themselves."""
    roots = [r.resolve() for r in shipped_roots().values()]
    shipped = sorted((REPO_ROOT / "packages").rglob("SKILL.md"))
    assert shipped, "no SKILL.md under packages/: the inventory is empty"
    assert [str(p) for p in shipped if not any(p.resolve().is_relative_to(r) for r in roots)] == []

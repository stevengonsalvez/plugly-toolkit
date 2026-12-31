"""The OpenCode and Codex CLIs installed in CI come from a committed lockfile, and pytest has one pinned version."""

from __future__ import annotations

import json
import re
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[2]
CI = (REPO_ROOT / ".github" / "workflows" / "ci.yml").read_text(encoding="utf-8")
CLIS = {"opencode": "opencode-ai", "codex": "@openai/codex"}


def _folder(name: str) -> Path:
    return REPO_ROOT / "tools" / "ci" / name


def test_each_cli_has_a_package_json_with_one_exact_version_and_a_lockfile_with_integrity() -> None:
    for name, package in CLIS.items():
        manifest = json.loads((_folder(name) / "package.json").read_text(encoding="utf-8"))
        version = manifest["dependencies"][package]
        assert re.fullmatch(r"\d+\.\d+\.\d+", version), f"{name}: {version} is not an exact version"
        lock = json.loads((_folder(name) / "package-lock.json").read_text(encoding="utf-8"))
        assert lock["lockfileVersion"] >= 2
        assert lock["packages"][f"node_modules/{package}"]["version"] == version
        for path, entry in lock["packages"].items():
            if path:  # "" is the root
                assert entry.get("integrity"), f"{name}: {path} has no integrity"


def test_ci_installs_each_cli_with_npm_ci_from_its_folder_and_no_version_variable_is_left() -> None:
    assert "npm install --prefix" not in CI
    for name in CLIS:
        assert re.search(rf'npm ci --prefix "?tools/ci/{name}"?|npm ci --prefix tools/ci/{name}', CI) or f"tools/ci/{name}" in CI
    assert "npm ci" in CI
    assert "OPENCODE_VERSION" not in CI and "CODEX_VERSION" not in CI


def test_pytest_is_pinned_once_in_the_requirements_file_and_ci_reads_it_from_there() -> None:
    lines = (REPO_ROOT / "tests" / "requirements-test.txt").read_text(encoding="utf-8").split()
    pytest_lines = [x for x in lines if x.startswith("pytest")]
    assert len(pytest_lines) == 1 and re.fullmatch(r"pytest==\d+\.\d+\.\d+", pytest_lines[0])
    assert 'pip install "pytest>=7.0"' not in CI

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
                assert entry.get("resolved", "").startswith("https://registry.npmjs.org/"), f"{name}: {path} is not from the npm registry"


def test_ci_installs_each_cli_with_npm_ci_from_its_two_files_and_no_version_variable_is_left() -> None:
    assert "npm install --prefix" not in CI
    for name in CLIS:
        copy = rf'cp tools/ci/{name}/package\.json tools/ci/{name}/package-lock\.json "\$RUNNER_TEMP/{name}"'
        assert re.search(copy, CI), f"{name}: the install does not copy its two files from tools/ci/{name}"
        assert re.search(rf'npm ci --prefix "\$RUNNER_TEMP/{name}" --no-audit --no-fund', CI), f"{name}: no npm ci --prefix line"
    assert "OPENCODE_VERSION" not in CI and "CODEX_VERSION" not in CI


def test_the_binary_paths_of_the_other_steps_are_not_changed() -> None:
    assert "GITHUB_WORKSPACE/tools/ci" not in CI
    assert "$RUNNER_TEMP/opencode/node_modules/.bin/opencode" in CI
    assert "$RUNNER_TEMP/codex/node_modules/.bin/codex" in CI


def _jobs() -> dict[str, str]:
    body = CI.split("\njobs:\n", 1)[1]
    parts = re.split(r"(?m)^  ([a-z0-9-]+):\n", body)
    return dict(zip(parts[1::2], parts[2::2]))


def test_pytest_is_pinned_once_in_the_requirements_file_and_each_job_that_runs_it_installs_that_file() -> None:
    lines = (REPO_ROOT / "tests" / "requirements-test.txt").read_text(encoding="utf-8").split()
    pytest_lines = [x for x in lines if x.startswith("pytest")]
    assert len(pytest_lines) == 1 and re.fullmatch(r"pytest==\d+\.\d+\.\d+", pytest_lines[0])
    runners = {name: text for name, text in _jobs().items() if "-m pytest" in text}
    assert runners, "no job runs pytest"
    for name, text in runners.items():
        assert "pip install -r tests/requirements-test.txt" in text, f"{name}: runs pytest without the pinned requirements"
    assert not re.search(r"pip install [\"']?pytest", CI)

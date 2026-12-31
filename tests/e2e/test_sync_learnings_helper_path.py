"""sync-learnings: the neutralize command runs from the checkout and never empties the tracked file."""

from __future__ import annotations

import os
import re
import shlex
import shutil
import subprocess
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[2]
SKILL = REPO_ROOT / "skills" / "sync-learnings"
TEXT = (SKILL / "SKILL.md").read_text(encoding="utf-8")


def documented_command() -> str:
    block = TEXT[TEXT.index("### Neutralize paths") :]
    block = block[block.index("```bash") + 7 : block.index("```", block.index("```bash") + 7)]
    lines = [l for l in block.splitlines() if not l.lstrip().startswith("#")]
    return "\n".join(lines).strip()


def run_in(checkout: Path, home: Path, path_prefix: Path | None = None, preset_tmp: Path | None = None, in_condition: bool = False) -> subprocess.CompletedProcess[str]:
    env = {k: v for k, v in os.environ.items() if k not in {"AGENT_HOME", "CLAUDE_CONFIG_DIR", "CODEX_HOME"}}
    env["HOME"] = str(home)
    if path_prefix:
        env["PATH"] = f"{path_prefix}:{env['PATH']}"
    preamble = f"tmp={shlex.quote(str(preset_tmp))}\n" if preset_tmp else ""  # the calling shell already has a variable tmp
    command = documented_command()
    if in_condition:  # the shell ignores set -e inside anything whose result is tested
        command = f"if {{\n{command}\n}}; then echo okay; else echo bad; fi"
    return subprocess.run(["bash", "-c", preamble + command], cwd=checkout, env=env, capture_output=True, text=True)


def make(tmp_path: Path, with_helper: bool) -> tuple[Path, Path]:
    checkout, home = tmp_path / "checkout", tmp_path / "home"
    (checkout / "skills" / "some-skill").mkdir(parents=True)
    (checkout / "skills" / "some-skill" / "SKILL.md").write_text("tracked content\n")
    (home / ".claude" / "skills" / "some-skill").mkdir(parents=True)
    (home / ".claude" / "skills" / "some-skill" / "SKILL.md").write_text("see ~/.claude/x\n")
    if with_helper:
        shutil.copytree(SKILL / "scripts", checkout / "skills" / "sync-learnings" / "scripts")
    return checkout, home


def test_the_command_does_not_name_a_harness_home_for_the_helper() -> None:
    """Codex, Copilot, Gemini and Kimi keep skills in ~/.agents/skills: the helper comes from the checkout."""
    assert "neutralize-home-paths.sh" in documented_command()
    assert not re.search(r"AGENT_HOME[^\n]*neutralize-home-paths", documented_command())


def test_a_missing_helper_leaves_the_tracked_file_as_it_was(tmp_path: Path) -> None:
    checkout, home = make(tmp_path, with_helper=False)

    result = run_in(checkout, home)

    assert result.returncode != 0
    assert (checkout / "skills" / "some-skill" / "SKILL.md").read_text() == "tracked content\n"
    assert [p.name for p in (checkout / "skills" / "some-skill").iterdir()] == ["SKILL.md"]


def test_a_working_helper_replaces_the_file_and_leaves_no_temporary_file(tmp_path: Path) -> None:
    checkout, home = make(tmp_path, with_helper=True)

    result = run_in(checkout, home)

    assert result.returncode == 0, result.stderr
    assert "$AGENT_HOME" in (checkout / "skills" / "some-skill" / "SKILL.md").read_text()
    assert [p.name for p in (checkout / "skills" / "some-skill").iterdir()] == ["SKILL.md"]


def test_a_missing_source_file_leaves_the_tracked_file_as_it_was(tmp_path: Path) -> None:
    """perl only warns about a missing input and exits 0, so the command must check the source itself."""
    checkout, home = make(tmp_path, with_helper=True)
    (home / ".claude" / "skills" / "some-skill" / "SKILL.md").unlink()

    result = run_in(checkout, home)

    assert result.returncode != 0
    assert (checkout / "skills" / "some-skill" / "SKILL.md").read_text() == "tracked content\n"
    assert [p.name for p in (checkout / "skills" / "some-skill").iterdir()] == ["SKILL.md"]


def test_an_empty_result_is_refused(tmp_path: Path) -> None:
    checkout, home = make(tmp_path, with_helper=True)
    (home / ".claude" / "skills" / "some-skill" / "SKILL.md").write_text("")

    result = run_in(checkout, home)

    assert result.returncode != 0
    assert (checkout / "skills" / "some-skill" / "SKILL.md").read_text() == "tracked content\n"
    assert [p.name for p in (checkout / "skills" / "some-skill").iterdir()] == ["SKILL.md"]


def test_a_stale_file_named_like_the_old_shared_temporary_is_left_alone(tmp_path: Path) -> None:
    """Runs no longer share one fixed temporary name, and only the run's own temporary file is removed."""
    checkout, home = make(tmp_path, with_helper=False)
    other = checkout / "skills" / "some-skill" / "SKILL.md.tmp"
    other.write_text("another run's file\n")

    result = run_in(checkout, home)

    assert result.returncode != 0
    assert other.read_text() == "another run's file\n"


def test_a_replaced_file_keeps_its_mode(tmp_path: Path) -> None:
    """A tracked script keeps its executable bit: the temporary file takes the mode of the tracked one before it is renamed over it."""
    checkout, home = make(tmp_path, with_helper=True)
    tracked = checkout / "skills" / "some-skill" / "SKILL.md"
    tracked.chmod(0o755)

    result = run_in(checkout, home)

    assert result.returncode == 0, result.stderr
    assert "$AGENT_HOME" in tracked.read_text()
    assert tracked.stat().st_mode & 0o777 == 0o755
    assert [p.name for p in tracked.parent.iterdir()] == ["SKILL.md"]


def test_a_failing_last_step_leaves_the_tracked_file_with_its_old_content(tmp_path: Path) -> None:
    """The result is renamed over the tracked file in one step: a failure there must not have emptied or half written it."""
    checkout, home = make(tmp_path, with_helper=True)
    tracked = checkout / "skills" / "some-skill" / "SKILL.md"
    tracked.chmod(0o755)
    fake = tmp_path / "bin"
    fake.mkdir()
    (fake / "mv").write_text("#!/bin/sh\nexit 1\n")
    (fake / "mv").chmod(0o755)

    result = run_in(checkout, home, fake)

    assert result.returncode != 0
    assert tracked.read_text() == "tracked content\n"
    assert tracked.stat().st_mode & 0o777 == 0o755
    assert [p.name for p in tracked.parent.iterdir()] == ["SKILL.md"]


def test_a_tracked_symlink_stays_a_link_and_its_target_gets_the_new_content(tmp_path: Path) -> None:
    """Some baselines (GEMINI.md, two AGENTS.md) are links to one shared file: renaming over the link would split them."""
    checkout, home = make(tmp_path, with_helper=True)
    tracked = checkout / "skills" / "some-skill" / "SKILL.md"
    shared = checkout / "shared" / "SKILL.md"
    shared.parent.mkdir()
    shared.write_text("shared content\n")
    shared.chmod(0o755)
    tracked.unlink()
    tracked.symlink_to(os.path.relpath(shared, tracked.parent))

    result = run_in(checkout, home)

    assert result.returncode == 0, result.stderr
    assert tracked.is_symlink()
    assert os.readlink(tracked) == os.path.relpath(shared, tracked.parent)
    assert "$AGENT_HOME" in shared.read_text()
    assert shared.stat().st_mode & 0o777 == 0o755
    assert [p.name for p in shared.parent.iterdir()] == ["SKILL.md"]
    assert [p.name for p in tracked.parent.iterdir()] == ["SKILL.md"]


def test_a_target_that_does_not_exist_yet_is_created(tmp_path: Path) -> None:
    checkout, home = make(tmp_path, with_helper=True)
    tracked = checkout / "skills" / "some-skill" / "SKILL.md"
    tracked.unlink()

    result = run_in(checkout, home)

    assert result.returncode == 0, result.stderr
    assert "$AGENT_HOME" in tracked.read_text()
    assert [p.name for p in tracked.parent.iterdir()] == ["SKILL.md"]


def test_a_failing_helper_leaves_the_tracked_file_and_its_folder_as_they_were(tmp_path: Path) -> None:
    checkout, home = make(tmp_path, with_helper=True)
    tracked = checkout / "skills" / "some-skill" / "SKILL.md"
    tracked.chmod(0o755)
    helper = checkout / "skills" / "sync-learnings" / "scripts" / "neutralize-home-paths.sh"
    helper.write_text("#!/bin/bash\necho half of a result\nexit 1\n")

    result = run_in(checkout, home)

    assert result.returncode != 0
    assert tracked.read_text() == "tracked content\n"
    assert tracked.stat().st_mode & 0o777 == 0o755
    assert [p.name for p in tracked.parent.iterdir()] == ["SKILL.md"]


def test_a_link_that_leaves_the_checkout_is_refused_and_nothing_is_written(tmp_path: Path) -> None:
    """The resolved target must lie inside the checkout: a link out of it must not get its outside file overwritten."""
    checkout, home = make(tmp_path, with_helper=True)
    tracked = checkout / "skills" / "some-skill" / "SKILL.md"
    outside = tmp_path / "outside" / "SKILL.md"
    outside.parent.mkdir()
    outside.write_text("outside content\n")
    tracked.unlink()
    tracked.symlink_to(outside)

    result = run_in(checkout, home)

    assert result.returncode != 0
    assert "not inside this checkout" in result.stderr
    assert outside.read_text() == "outside content\n"
    assert [p.name for p in outside.parent.iterdir()] == ["SKILL.md"]
    assert [p.name for p in tracked.parent.iterdir()] == ["SKILL.md"]
    assert tracked.is_symlink()


def survivor(tmp_path: Path) -> Path:
    keep = tmp_path / "unrelated-file"
    keep.write_text("must survive\n")
    return keep


def test_a_refusal_does_not_delete_a_file_the_calling_shell_names_tmp(tmp_path: Path) -> None:
    """When the guard stops, mktemp never ran: a variable tmp that the caller already had must not be used for cleanup."""
    checkout, home = make(tmp_path, with_helper=True)
    tracked = checkout / "skills" / "some-skill" / "SKILL.md"
    outside = tmp_path / "outside" / "SKILL.md"
    outside.parent.mkdir()
    outside.write_text("outside content\n")
    tracked.unlink()
    tracked.symlink_to(outside)
    keep = survivor(tmp_path)

    result = run_in(checkout, home, preset_tmp=keep)

    assert result.returncode != 0
    assert keep.read_text() == "must survive\n"
    assert outside.read_text() == "outside content\n"


def test_an_empty_source_with_tmp_already_set_keeps_both_files(tmp_path: Path) -> None:
    checkout, home = make(tmp_path, with_helper=True)
    (home / ".claude" / "skills" / "some-skill" / "SKILL.md").write_text("")
    keep = survivor(tmp_path)

    result = run_in(checkout, home, preset_tmp=keep)

    assert result.returncode != 0
    assert keep.read_text() == "must survive\n"
    assert (checkout / "skills" / "some-skill" / "SKILL.md").read_text() == "tracked content\n"
    assert [p.name for p in (checkout / "skills" / "some-skill").iterdir()] == ["SKILL.md"]


def test_a_missing_source_with_tmp_already_set_keeps_both_files(tmp_path: Path) -> None:
    checkout, home = make(tmp_path, with_helper=True)
    (home / ".claude" / "skills" / "some-skill" / "SKILL.md").unlink()
    keep = survivor(tmp_path)

    result = run_in(checkout, home, preset_tmp=keep)

    assert result.returncode != 0
    assert keep.read_text() == "must survive\n"
    assert (checkout / "skills" / "some-skill" / "SKILL.md").read_text() == "tracked content\n"
    assert [p.name for p in (checkout / "skills" / "some-skill").iterdir()] == ["SKILL.md"]


def test_an_empty_source_and_a_failing_helper_are_refused_when_the_command_runs_in_a_condition(tmp_path: Path) -> None:
    """Called as `if <command>; then ...`, set -e is ignored: every step needs its own guard."""
    for name in ("empty source", "failing helper"):
        case = tmp_path / name.replace(" ", "-")
        case.mkdir()
        checkout, home = make(case, with_helper=True)
        tracked = checkout / "skills" / "some-skill" / "SKILL.md"
        if name == "empty source":
            (home / ".claude" / "skills" / "some-skill" / "SKILL.md").write_text("")
        else:
            (checkout / "skills" / "sync-learnings" / "scripts" / "neutralize-home-paths.sh").write_text("#!/bin/bash\necho half of a result\nexit 1\n")
        keep = survivor(case)

        result = run_in(checkout, home, preset_tmp=keep, in_condition=True)

        assert result.stdout.strip() == "bad", name
        assert tracked.read_text() == "tracked content\n", name
        assert keep.read_text() == "must survive\n", name
        assert [p.name for p in tracked.parent.iterdir()] == ["SKILL.md"], name

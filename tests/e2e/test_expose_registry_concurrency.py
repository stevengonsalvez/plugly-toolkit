"""expose registry: runs at the same time never lose an entry, work without the flock tool, and never block for ever."""

from __future__ import annotations

import json
import os
import shutil
import subprocess
import time
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[2]
SKILL_TEXT = (REPO_ROOT / "skills" / "expose" / "SKILL.md").read_text(encoding="utf-8")
FUNCTIONS = SKILL_TEXT[SKILL_TEXT.index("services_file() {") : SKILL_TEXT.index("```", SKILL_TEXT.index("unexpose_service() {"))]
REAL_JQ = shutil.which("jq")

TAILSCALE = """#!/bin/bash
case "$*" in
  "ip -4") echo 100.64.0.1 ;;
  "status --self --peers=false") echo "100.64.0.1 host1" ;;
  "serve status --json") echo '{"Web":{}}' ;;
esac
exit 0
"""
# jq reads first and answers late, so two runs that read the same old file overlap, the way a busy machine does
SLOW_JQ = f'#!/bin/bash\nout=$({REAL_JQ} "$@") || exit $?\nsleep 0.15\nprintf "%s\\n" "$out"\n'
NO_FLOCK = "#!/bin/bash\necho 'flock: command not found (macOS)' >&2\nexit 99\n"


def make_env(tmp_path: Path) -> tuple[Path, dict[str, str]]:
    home, fake = tmp_path / "home", tmp_path / "bin"
    home.mkdir()
    fake.mkdir()
    for name, body in (("tailscale", TAILSCALE), ("jq", SLOW_JQ), ("flock", NO_FLOCK)):
        (fake / name).write_text(body)
        (fake / name).chmod(0o755)
    env = {k: v for k, v in os.environ.items() if k not in {"AGENT_HOME", "XDG_CONFIG_HOME", "CLAUDE_CONFIG_DIR", "CODEX_HOME"}}
    env.update(HOME=str(home), PATH=f"{fake}:{env['PATH']}")
    return home, env


def registry(home: Path) -> Path:
    return home / ".config" / "expose" / "tailscale-services.json"


def start(env: dict[str, str], call: str) -> subprocess.Popen[str]:
    return subprocess.Popen(["bash", "-c", FUNCTIONS + "\n" + call], env=env, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)


def finish(procs: list[subprocess.Popen[str]]) -> list[subprocess.Popen[str]]:
    for p in procs:
        p.out, p.err = p.communicate(timeout=120)
    return procs


def paths(home: Path) -> list[str]:
    return sorted(s["path"] for s in json.loads(registry(home).read_text())["services"])


def seed(env: dict[str, str], count: int) -> None:
    for i in range(count):
        done = finish([start(env, f"expose_service {7000 + i} seed-{i}")])[0]
        assert done.returncode == 0, done.err


def test_registers_at_the_same_time_all_survive(tmp_path: Path) -> None:
    home, env = make_env(tmp_path)

    procs = finish([start(env, f"expose_service {9000 + i} svc-{i}") for i in range(10)])

    assert [p.returncode for p in procs] == [0] * 10, [p.err for p in procs if p.returncode]
    assert paths(home) == sorted(f"/svc-{i}" for i in range(10))
    assert {p.name for p in registry(home).parent.iterdir()} <= {"tailscale-services.json", "tailscale-services.json.lock"}


def test_an_update_and_removes_during_registers_lose_nothing(tmp_path: Path) -> None:
    home, env = make_env(tmp_path)
    seed(env, 6)
    calls = [f"expose_service {9000 + i} svc-{i}" for i in range(8)]
    calls += [f"unexpose_service /seed-{i}" for i in (1, 3, 5)]
    calls += ['registry_update "$(services_file)" ".root_service = {\\"name\\": \\"lipi\\", \\"port\\": 6802}"'] * 2

    procs = finish([start(env, c) for c in calls])

    assert [p.returncode for p in procs] == [0] * len(calls), [p.err for p in procs if p.returncode]
    assert paths(home) == sorted(["/seed-0", "/seed-2", "/seed-4"] + [f"/svc-{i}" for i in range(8)])
    assert json.loads(registry(home).read_text())["root_service"]["name"] == "lipi"


def hold_lock(home: Path) -> subprocess.Popen[str]:
    lock = registry(home).parent / "tailscale-services.json.lock"
    lock.parent.mkdir(parents=True, exist_ok=True)
    holder = subprocess.Popen(
        ["perl", "-MFcntl=:flock", "-e", 'open(L, ">>", $ARGV[0]) or die; flock(L, LOCK_EX) or die; $| = 1; print "held\\n"; sleep 600', str(lock)],
        stdout=subprocess.PIPE, text=True,
    )
    assert holder.stdout.readline().strip() == "held"
    return holder


def test_a_lock_left_by_a_dead_run_does_not_block(tmp_path: Path) -> None:
    home, env = make_env(tmp_path)
    holder = hold_lock(home)
    holder.kill()
    holder.wait()

    started = time.monotonic()
    done = finish([start(env, "expose_service 9001 svc-after-crash")])[0]

    assert done.returncode == 0, done.err
    assert time.monotonic() - started < 15
    assert paths(home) == ["/svc-after-crash"]


def test_a_lock_held_by_a_live_run_ends_in_a_clear_failure_and_changes_nothing(tmp_path: Path) -> None:
    home, env = make_env(tmp_path)
    seed(env, 1)
    holder = hold_lock(home)
    try:
        started = time.monotonic()
        done = finish([start({**env, "EXPOSE_LOCK_WAIT": "2"}, "expose_service 9001 svc-blocked")])[0]
    finally:
        holder.kill()
        holder.wait()

    assert done.returncode != 0
    assert "registry is busy" in done.err
    assert time.monotonic() - started < 20
    assert paths(home) == ["/seed-0"]

"""expose registry: runs at the same time never lose an entry, work without the flock tool, and never block for ever."""

from __future__ import annotations

import json
import os
import shutil
import stat
import subprocess
import time
from pathlib import Path

import pytest

REPO_ROOT = Path(__file__).resolve().parents[2]
SKILL_TEXT = (REPO_ROOT / "skills" / "expose" / "SKILL.md").read_text(encoding="utf-8")
FUNCTIONS = SKILL_TEXT[SKILL_TEXT.index("services_file() {") : SKILL_TEXT.index("```", SKILL_TEXT.index("unexpose_service() {"))]
REAL_JQ = shutil.which("jq")
SHELLS = ["bash", pytest.param("zsh", marks=pytest.mark.skipif(shutil.which("zsh") is None, reason="zsh is not installed"))]

TAILSCALE = f"""#!/bin/bash
# A stand-in for the real tool: it keeps its routes in $TS_ROUTES, and like the real one it refuses `serve clear` with a path.
echo "$*" >>"${{TS_LOG:-/dev/null}}"
# each change of the routes file is one locked step, so runs at the same time cannot lose a route unseen
locked() {{ perl -MFcntl=:flock -e '$^F = 255; open(L, ">>", shift) or die; flock(L, LOCK_EX) or die; exec @ARGV' "$TS_ROUTES.lock" "$@"; }}
case "$*" in
  "ip -4") echo 100.64.0.1 ;;
  "status --self --peers=false") echo "100.64.0.1 host1" ;;
  "serve status --json")
    {REAL_JQ} -nR '[inputs] | {{Web: {{"host1.example.ts.net:443": {{Handlers: (map({{(.): {{Proxy: "http://localhost:1"}}}}) | add // {{}})}}}}}}' "$TS_ROUTES" ;;
  "serve --set-path "*" --bg "*) locked sh -c 'grep -qxF "$1" "$TS_ROUTES" || echo "$1" >>"$TS_ROUTES"' sh "$3" || exit 1 ;;
  "serve --https=443 --set-path "*" off")
    [ -z "${{TS_OFF_FAIL:-}}" ] || exit 1
    locked sh -c 'grep -qxF "$1" "$TS_ROUTES" || {{ echo "no handler for $1" >&2; exit 1; }}; grep -vxF "$1" "$TS_ROUTES" >"$TS_ROUTES.new"; mv "$TS_ROUTES.new" "$TS_ROUTES"' sh "$4" || exit 1 ;;
  "serve clear "*) echo "error: $3 is not a valid service name" >&2; exit 1 ;;
esac
exit 0
"""
# jq reads first and answers late, so two runs that read the same old file overlap, the way a busy machine does.
# JQ_FAIL_WRITE makes the registry writes fail; JQ_PIDFILE makes the first registry write record its parent and hang.
SLOW_JQ = f"""#!/bin/bash
case "$*" in
  *"--argjson svc"*|*"--arg p "*|*"root_service ="*) [ -z "${{JQ_FAIL_WRITE:-}}" ] || exit 1; write=1 ;;
esac
out=$({REAL_JQ} "$@") || exit $?
if [ -n "${{write:-}}" ] && [ -n "${{JQ_PIDFILE:-}}" ] && [ ! -e "$JQ_PIDFILE" ]; then
  echo "$PPID $(ps -o ppid= -p $PPID | tr -d ' ')" >"$JQ_PIDFILE"; sleep 4
fi
sleep 0.15
printf "%s\\n" "$out"
"""
NO_FLOCK = "#!/bin/bash\necho 'flock: command not found (macOS)' >&2\nexit 99\n"
LOCK_NAME = "tailscale-services.json.flock"


def make_env(tmp_path: Path) -> tuple[Path, dict[str, str]]:
    home, fake = tmp_path / "home", tmp_path / "bin"
    home.mkdir()
    fake.mkdir()
    for name, body in (("tailscale", TAILSCALE), ("jq", SLOW_JQ), ("flock", NO_FLOCK)):
        (fake / name).write_text(body)
        (fake / name).chmod(0o755)
    env = {k: v for k, v in os.environ.items() if k not in {"AGENT_HOME", "XDG_CONFIG_HOME", "CLAUDE_CONFIG_DIR", "CODEX_HOME", "JQ_FAIL_WRITE", "JQ_PIDFILE", "TS_OFF_FAIL"}}
    (tmp_path / "routes").write_text("")
    env.update(HOME=str(home), PATH=f"{fake}:{env['PATH']}", TS_LOG=str(tmp_path / "tailscale.log"), TS_ROUTES=str(tmp_path / "routes"))
    return home, env


def registry(home: Path) -> Path:
    return home / ".config" / "expose" / "tailscale-services.json"


def start(env: dict[str, str], call: str, shell: str = "bash") -> subprocess.Popen[str]:
    return subprocess.Popen([shell, "-c", FUNCTIONS + "\n" + call], env=env, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)


def finish(procs: list[subprocess.Popen[str]], timeout: int = 120) -> list[subprocess.Popen[str]]:
    for p in procs:
        p.out, p.err = p.communicate(timeout=timeout)
    return procs


def paths(home: Path) -> list[str]:
    return sorted(s["path"] for s in json.loads(registry(home).read_text())["services"])


def seed(env: dict[str, str], count: int, shell: str = "bash") -> None:
    for i in range(count):
        done = finish([start(env, f"expose_service {7000 + i} seed-{i}", shell)])[0]
        assert done.returncode == 0, done.err


def routes(tmp_path: Path) -> list[str]:
    return sorted((tmp_path / "routes").read_text().split())


def hold_lock(home: Path) -> subprocess.Popen[str]:
    lock = registry(home).parent / LOCK_NAME
    lock.parent.mkdir(parents=True, exist_ok=True)
    holder = subprocess.Popen(
        ["perl", "-MFcntl=:flock", "-e", 'open(L, ">>", $ARGV[0]) or die; flock(L, LOCK_EX) or die; $| = 1; print "held\\n"; sleep 600', str(lock)],
        stdout=subprocess.PIPE, text=True,
    )
    assert holder.stdout.readline().strip() == "held"
    return holder


@pytest.mark.parametrize("shell", SHELLS)
def test_registers_at_the_same_time_all_survive(tmp_path: Path, shell: str) -> None:
    home, env = make_env(tmp_path)

    procs = finish([start(env, f"expose_service {9000 + i} svc-{i}", shell) for i in range(8)])

    assert [p.returncode for p in procs] == [0] * 8, [p.err for p in procs if p.returncode]
    assert paths(home) == sorted(f"/svc-{i}" for i in range(8))
    assert routes(tmp_path) == paths(home)
    assert {p.name for p in registry(home).parent.iterdir()} <= {"tailscale-services.json", LOCK_NAME}


def test_an_update_and_removes_during_registers_lose_nothing(tmp_path: Path) -> None:
    home, env = make_env(tmp_path)
    seed(env, 6)
    calls = [f"expose_service {9000 + i} svc-{i}" for i in range(8)]
    calls += [f"unexpose_service /seed-{i}" for i in (1, 3, 5)]
    calls += ['registry_update "$(services_file)" ".root_service = {\\"name\\": \\"lipi\\", \\"port\\": 6802}"'] * 2

    procs = finish([start(env, c) for c in calls])

    assert [p.returncode for p in procs] == [0] * len(calls), [p.err for p in procs if p.returncode]
    assert paths(home) == sorted(["/seed-0", "/seed-2", "/seed-4"] + [f"/svc-{i}" for i in range(8)])
    assert routes(tmp_path) == paths(home)
    assert json.loads(registry(home).read_text())["root_service"]["name"] == "lipi"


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


@pytest.mark.parametrize("shell", SHELLS)
def test_a_busy_registry_fails_clearly_takes_the_route_back_and_changes_nothing(tmp_path: Path, shell: str) -> None:
    home, env = make_env(tmp_path)
    seed(env, 1, shell)
    holder = hold_lock(home)
    try:
        started = time.monotonic()
        done = finish([start({**env, "EXPOSE_LOCK_WAIT": "2"}, "expose_service 9001 svc-blocked", shell)])[0]
    finally:
        holder.kill()
        holder.wait()

    assert done.returncode != 0
    assert "registry is busy" in done.err
    assert "/svc-blocked was removed from Tailscale again" in done.err
    assert routes(tmp_path) == ["/seed-0"]
    assert time.monotonic() - started < 20
    assert paths(home) == ["/seed-0"]


def test_when_the_route_cannot_be_taken_back_the_message_says_it_is_still_live(tmp_path: Path) -> None:
    home, env = make_env(tmp_path)
    seed(env, 1)
    holder = hold_lock(home)
    try:
        done = finish([start({**env, "EXPOSE_LOCK_WAIT": "2", "TS_OFF_FAIL": "1"}, "expose_service 9001 svc-blocked")])[0]
    finally:
        holder.kill()
        holder.wait()

    assert done.returncode != 0
    assert "/svc-blocked is still live in Tailscale but not tracked" in done.err
    assert routes(tmp_path) == ["/seed-0", "/svc-blocked"]


def test_the_stand_in_refuses_serve_clear_with_a_path_like_the_real_tool(tmp_path: Path) -> None:
    home, env = make_env(tmp_path)

    done = subprocess.run(["tailscale", "serve", "clear", "/svc-x"], env=env, capture_output=True, text=True)

    assert done.returncode != 0
    assert "is not a valid service name" in done.stderr


def test_a_remove_that_cannot_save_says_to_run_the_same_command_again(tmp_path: Path) -> None:
    home, env = make_env(tmp_path)
    seed(env, 1)
    holder = hold_lock(home)
    try:
        done = finish([start({**env, "EXPOSE_LOCK_WAIT": "2"}, "unexpose_service /seed-0")])[0]
    finally:
        holder.kill()
        holder.wait()

    assert done.returncode != 0
    assert "/seed-0 was removed from Tailscale but is still in the registry; run the same command again" in done.err
    assert paths(home) == ["/seed-0"]
    assert routes(tmp_path) == []


def test_a_remove_takes_the_route_off_and_the_entry_out(tmp_path: Path) -> None:
    home, env = make_env(tmp_path)
    seed(env, 2)

    done = finish([start(env, "unexpose_service /seed-0")])[0]

    assert done.returncode == 0, done.err
    assert routes(tmp_path) == ["/seed-1"]
    assert paths(home) == ["/seed-1"]


def test_a_remove_whose_route_cannot_be_taken_off_keeps_the_entry_and_says_so(tmp_path: Path) -> None:
    home, env = make_env(tmp_path)
    seed(env, 1)

    done = finish([start({**env, "TS_OFF_FAIL": "1"}, "unexpose_service /seed-0")])[0]

    assert done.returncode != 0
    assert "Could not remove /seed-0 from Tailscale; it is still live and still in the registry" in done.err
    assert paths(home) == ["/seed-0"]
    assert routes(tmp_path) == ["/seed-0"]


def test_a_remove_run_again_after_a_failed_save_deletes_the_entry(tmp_path: Path) -> None:
    """The first run took the route off but could not save; the second finds the route gone and still deletes the entry."""
    home, env = make_env(tmp_path)
    seed(env, 1)
    holder = hold_lock(home)
    try:
        first = finish([start({**env, "EXPOSE_LOCK_WAIT": "2"}, "unexpose_service /seed-0")])[0]
    finally:
        holder.kill()
        holder.wait()
    assert first.returncode != 0 and routes(tmp_path) == [] and paths(home) == ["/seed-0"]

    second = finish([start(env, "unexpose_service /seed-0")])[0]

    assert second.returncode == 0, second.err
    assert paths(home) == []


@pytest.mark.parametrize("shell", SHELLS)
def test_a_failed_first_save_leaves_no_registry_file_and_takes_the_route_back(tmp_path: Path, shell: str) -> None:
    home, env = make_env(tmp_path)

    done = finish([start({**env, "JQ_FAIL_WRITE": "1"}, "expose_service 9001 svc-x", shell)])[0]

    assert done.returncode != 0
    assert not registry(home).exists()
    assert routes(tmp_path) == []


def test_an_old_lock_folder_left_by_an_earlier_version_is_ignored(tmp_path: Path) -> None:
    home, env = make_env(tmp_path)
    (registry(home).parent / "tailscale-services.json.lock").mkdir(parents=True)

    done = finish([start(env, "expose_service 9001 svc-a")])[0]

    assert done.returncode == 0, done.err
    assert paths(home) == ["/svc-a"]


@pytest.mark.parametrize("shell", SHELLS)
def test_a_zero_byte_registry_takes_the_entry(tmp_path: Path, shell: str) -> None:
    home, env = make_env(tmp_path)
    registry(home).parent.mkdir(parents=True)
    registry(home).write_text("")

    done = finish([start(env, "expose_service 9001 svc-a", shell)])[0]

    assert done.returncode == 0, done.err
    assert paths(home) == ["/svc-a"]
    assert json.loads(registry(home).read_text())["root_service"] is None


@pytest.mark.parametrize("shell", SHELLS)
def test_a_failure_inside_a_condition_keeps_the_registry_and_its_mode(tmp_path: Path, shell: str) -> None:
    home, env = make_env(tmp_path)
    seed(env, 1, shell)
    registry(home).chmod(0o640)
    before = registry(home).read_text()
    call = (
        'if registry_update "$(services_file)" "this is not a filter("; then echo okay; else echo bad; fi\n'
        'registry_update "$(services_file)" ".root_service = {\\"name\\": \\"x\\"}"\n'
    )

    done = finish([start(env, call, shell)])[0]

    assert done.out.strip() == "bad", done.err
    assert json.loads(registry(home).read_text())["services"] == json.loads(before)["services"]
    assert json.loads(registry(home).read_text())["root_service"] == {"name": "x"}
    assert stat.S_IMODE(registry(home).stat().st_mode) == 0o640


def test_services_file_runs_in_zsh_where_status_is_read_only(tmp_path: Path) -> None:
    if shutil.which("zsh") is None:
        pytest.skip("zsh is not installed")
    home, env = make_env(tmp_path)

    done = finish([start(env, "services_file", "zsh")])[0]

    assert done.returncode == 0, done.err
    assert done.out.strip() == str(registry(home))


def run_with_a_victim(tmp_path: Path, victim: int) -> tuple[Path, float, list[subprocess.Popen[str]]]:
    """Run A until its writer's jq hangs, kill the writer (victim 0) or the process above it (victim 1), then run B."""
    home, env = make_env(tmp_path)
    pidfile = tmp_path / "jq.pid"
    first = start({**env, "JQ_PIDFILE": str(pidfile)}, "expose_service 9001 svc-a")
    for _ in range(100):
        if pidfile.exists() and pidfile.read_text().strip():
            break
        time.sleep(0.1)
    os.kill(int(pidfile.read_text().split()[victim]), 9)
    killed_at = time.monotonic()
    second = start(env, "expose_service 9002 svc-b")
    finish([second])
    elapsed = time.monotonic() - killed_at  # only the second run is waited for: the first run's pipes would hold the clock back
    finish([first])
    return home, elapsed, [first, second]


def test_a_killed_writer_keeps_the_lock_while_its_child_works_and_the_next_entry_stays(tmp_path: Path) -> None:
    home, elapsed, (first, second) = run_with_a_victim(tmp_path, victim=0)

    assert second.returncode == 0, second.err
    assert first.returncode != 0
    assert elapsed >= 2, "the lock was dropped while the writer's child was still working"
    assert paths(home) == ["/svc-b"]


def test_a_run_killed_above_its_writer_does_not_let_the_next_run_in_before_the_save(tmp_path: Path) -> None:
    """The process above the writer is the lock holder in the old form: killing it freed the lock while the writer went on and overwrote the next run."""
    home, _, (first, second) = run_with_a_victim(tmp_path, victim=1)

    assert second.returncode == 0, second.err
    assert paths(home) == ["/svc-a", "/svc-b"]


def test_a_wait_that_is_not_a_whole_number_of_one_or_more_becomes_thirty(tmp_path: Path) -> None:
    home, env = make_env(tmp_path)
    holder = hold_lock(home)
    try:
        values = ["0", "0.5", "word", "2"]
        procs = [start({**env, "EXPOSE_LOCK_WAIT": v}, f"expose_service {9100 + i} svc-{i}") for i, v in enumerate(values)]
        finish(procs, timeout=90)
    finally:
        holder.kill()
        holder.wait()

    for value, proc in zip(values, procs):
        assert proc.returncode != 0, value
        assert f"held for more than {2 if value == '2' else 30}s" in proc.err, (value, proc.err)


ROOT_FORMS = ["/", "//", "/.", "/..", "/a/..", "/../", "./", "/a/../", "/./.", "/a/b/../.."]
OTHER_FORMS = ["/svc-1", "svc", "/a/b", "/v1.2", "/a..b", "/..a", "/...", "/a/../svc", "/..x", "/.hidden"]
ROOT_MESSAGE = "The root path belongs to the main application; it is not removed here"


def each_form(forms: list[str]) -> str:
    return "".join(f'unexpose_service "{f}"; echo "rc=$? form={f}"\n' for f in forms)


@pytest.mark.parametrize("shell", SHELLS)
def test_the_root_path_is_never_taken_off_in_any_spelling(tmp_path: Path, shell: str) -> None:
    home, env = make_env(tmp_path)
    seed(env, 1, shell)
    (tmp_path / "routes").write_text("/\n/seed-0\n")
    before = registry(home).read_text()

    done = finish([start(env, each_form(ROOT_FORMS), shell)])[0]

    assert [l.split()[0] for l in done.out.splitlines() if l.startswith("rc=")] == ["rc=1"] * len(ROOT_FORMS), done.out
    assert done.err.count(ROOT_MESSAGE) == len(ROOT_FORMS), done.err
    assert routes(tmp_path) == ["/", "/seed-0"]
    assert registry(home).read_text() == before


@pytest.mark.parametrize("shell", SHELLS)
def test_other_paths_go_past_the_root_guard(tmp_path: Path, shell: str) -> None:
    home, env = make_env(tmp_path)
    seed(env, 1, shell)

    done = finish([start(env, each_form(OTHER_FORMS), shell)])[0]

    assert [l.split()[0] for l in done.out.splitlines() if l.startswith("rc=")] == ["rc=0"] * len(OTHER_FORMS), (done.out, done.err)
    assert ROOT_MESSAGE not in done.err

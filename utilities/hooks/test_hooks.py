#!/usr/bin/env -S uv run --script
# /// script
# requires-python = ">=3.11"
# dependencies = [
#     "pytest>=7.0.0",
#     "python-dotenv",
# ]
# ///

# ABOUTME: Test suite for Claude Code hooks to ensure they trigger expected behaviors
# Tests the pre_compact handover trigger and session_start git status functionality

import io
import json
import subprocess
import os
import sys
import pytest
import importlib.util
from pathlib import Path


def load_module(module_name: str, path: Path):
    """Load a hook script as a module for direct unit testing."""
    spec = importlib.util.spec_from_file_location(module_name, path)
    module = importlib.util.module_from_spec(spec)
    assert spec.loader is not None
    spec.loader.exec_module(module)
    return module


HOOKS_DIR = Path(__file__).parent
UTILS_DIR = HOOKS_DIR / "utils"
sys.path.insert(0, str(HOOKS_DIR))

from pre_compact import HANDOVER_INSTRUCTIONS  # noqa: E402


class TestPreCompactHook:
    """Test pre_compact.py hook prints plain-text handover instructions."""
    
    def test_pre_compact_handover_prints_plain_text_instructions(self):
        """Test that pre_compact hook prints summary instructions when --handover flag is used."""
        # Arrange
        hook_path = Path(__file__).parent / "pre_compact.py"
        test_input = {
            "session_id": "test-session-123",
            "transcript_path": "/path/to/transcript.jsonl", 
            "trigger": "manual",
            "custom_instructions": "Test handover"
        }
        
        # Act
        result = subprocess.run([
            "uv", "run", str(hook_path), "--handover"
        ], 
        input=json.dumps(test_input),
        text=True,
        capture_output=True
        )
        
        # Assert - PreCompact stdout is plain-text summary instructions, no JSON envelope
        assert result.returncode == 0
        assert "hookSpecificOutput" not in result.stdout
        assert not result.stdout.lstrip().startswith("{")
        assert "next step" in result.stdout.lower()
    
    def test_pre_compact_without_handover_flag_works_normally(self):
        """Test that pre_compact hook works normally without --handover flag."""
        # Arrange
        hook_path = Path(__file__).parent / "pre_compact.py"
        test_input = {
            "session_id": "test-session-456",
            "transcript_path": "/path/to/transcript.jsonl",
            "trigger": "auto"
        }
        
        # Act
        result = subprocess.run([
            "uv", "run", str(hook_path), "--verbose"
        ],
        input=json.dumps(test_input),
        text=True, 
        capture_output=True
        )
        
        # Assert - Should work normally without handover
        assert result.returncode == 0
        assert result.stdout == ""


class TestSessionStartHook:
    """Test session_start.py hook runs git status."""
    
    def test_session_start_runs_git_status(self):
        """Test that session_start hook runs git status when --git-status flag is used."""
        # Arrange
        hook_path = Path(__file__).parent / "session_start.py"
        test_input = {
            "session_id": "session-789",
            "source": "startup"
        }
        
        # Act
        result = subprocess.run([
            "uv", "run", str(hook_path), "--git-status"
        ],
        input=json.dumps(test_input),
        text=True,
        capture_output=True
        )
        
        # Assert - Should run git status via JSON output
        assert result.returncode == 0
        # Should contain git status information in JSON format
        assert "hookSpecificOutput" in result.stdout
        output_lower = result.stdout.lower()
        assert any(word in output_lower for word in ["git", "status", "branch", "changes"])
    
    def test_session_start_without_git_flag_works_normally(self):
        """Test that session_start hook works normally without --git-status flag."""
        # Arrange  
        hook_path = Path(__file__).parent / "session_start.py"
        test_input = {
            "session_id": "session-101112", 
            "source": "resume"
        }
        
        # Act
        result = subprocess.run([
            "uv", "run", str(hook_path)
        ],
        input=json.dumps(test_input),
        text=True,
        capture_output=True
        )
        
        # Assert - Should work normally
        assert result.returncode == 0


class TestHooksIntegration:
    """Test hooks work together without conflicts."""
    
    def test_both_hooks_can_run_independently(self):
        """Test that both hooks can run without interfering with each other."""
        # Test pre_compact hook
        pre_compact_path = Path(__file__).parent / "pre_compact.py"
        pre_compact_input = {
            "session_id": "integration-test-1",
            "transcript_path": "/tmp/test.jsonl",
            "trigger": "manual"
        }
        
        pre_compact_result = subprocess.run([
            "uv", "run", str(pre_compact_path)
        ],
        input=json.dumps(pre_compact_input),
        text=True,
        capture_output=True
        )
        
        # Test session_start hook
        session_start_path = Path(__file__).parent / "session_start.py" 
        session_start_input = {
            "session_id": "integration-test-2",
            "source": "startup"
        }
        
        session_start_result = subprocess.run([
            "uv", "run", str(session_start_path)
        ],
        input=json.dumps(session_start_input),
        text=True,
        capture_output=True
        )
        
        # Assert both work independently
        assert pre_compact_result.returncode == 0
        assert session_start_result.returncode == 0


class TestHookContextHelpers:
    """Test shared hook context helpers."""

    def test_extract_latest_todo_snapshot_uses_latest_snapshot(self, tmp_path):
        helper = load_module("hook_context", UTILS_DIR / "hook_context.py")
        transcript = tmp_path / "transcript.jsonl"
        transcript.write_text(
            "\n".join(
                [
                    json.dumps({
                        "type": "assistant",
                        "message": {
                            "content": [{
                                "type": "tool_use",
                                "name": "TodoWrite",
                                "input": {
                                    "todos": [
                                        {"content": "Task one", "status": "pending"},
                                        {"content": "Task two", "status": "active"},
                                    ]
                                },
                            }]
                        },
                    }),
                    json.dumps({
                        "type": "assistant",
                        "message": {
                            "content": [{
                                "type": "tool_use",
                                "name": "TodoWrite",
                                "input": {
                                    "todos": [
                                        {"content": "Task one", "status": "completed"},
                                        {"content": "Task three", "status": "in_progress"},
                                        {"content": "Task four", "status": "pending"},
                                    ]
                                },
                            }]
                        },
                    }),
                ]
            )
        )

        snapshot = helper.extract_latest_todo_snapshot(str(transcript))

        assert snapshot is not None
        assert snapshot["done"] == 1
        assert snapshot["in_progress"] == 1
        assert snapshot["pending"] == 1
        assert helper.summarize_todos(snapshot) == "1 pending, 1 in progress"

    def test_extract_latest_todo_snapshot_scans_past_large_trailing_output(self, tmp_path):
        helper = load_module("hook_context_large_tail", UTILS_DIR / "hook_context.py")
        transcript = tmp_path / "large-tail.jsonl"
        large_output = "x" * 120000
        transcript.write_text(
            "\n".join(
                [
                    json.dumps({
                        "type": "assistant",
                        "message": {
                            "content": [{
                                "type": "tool_use",
                                "name": "TodoWrite",
                                "input": {
                                    "todos": [
                                        {"content": "Review logs", "status": "pending"},
                                        {"content": "Patch fix", "status": "active"},
                                    ]
                                },
                            }]
                        },
                    }),
                    json.dumps({
                        "type": "assistant",
                        "message": {
                            "content": [{
                                "type": "text",
                                "text": large_output,
                            }]
                        },
                    }),
                ]
            )
        )

        snapshot = helper.extract_latest_todo_snapshot(str(transcript))

        assert snapshot is not None
        assert snapshot["pending"] == 1
        assert snapshot["in_progress"] == 1

    def test_build_session_label_falls_back_without_git(self, tmp_path):
        helper = load_module("hook_context_label", UTILS_DIR / "hook_context.py")
        workspace = tmp_path / "my_test-worktree"
        workspace.mkdir()

        assert helper.build_session_label(str(workspace)) == "my test worktree"


class TestContextAwareMessages:
    """Test deterministic message builders for TTS hooks."""

    def test_notification_message_uses_idle_prompt_and_todo_summary(self, tmp_path, monkeypatch):
        helper = load_module("hook_context_notification", UTILS_DIR / "hook_context.py")
        monkeypatch.setenv("ENGINEER_NAME", "Stevie")

        transcript = tmp_path / "notification.jsonl"
        transcript.write_text(
            json.dumps({
                "type": "assistant",
                "message": {
                    "content": [{
                        "type": "tool_use",
                        "name": "TodoWrite",
                        "input": {
                            "todos": [
                                {"content": "Review code", "status": "pending"},
                                {"content": "Implement fix", "status": "in_progress"},
                            ]
                        },
                    }]
                },
            })
        )

        notification = load_module("notification_hook", HOOKS_DIR / "notification.py")
        monkeypatch.setattr(notification, "build_session_label", helper.build_session_label)
        monkeypatch.setattr(notification, "extract_latest_todo_snapshot", helper.extract_latest_todo_snapshot)
        monkeypatch.setattr(notification, "summarize_todos", helper.summarize_todos)

        message = notification.build_notification_message({
            "cwd": str(tmp_path / "fix_post-hook"),
            "notification_type": "idle_prompt",
            "message": "Claude is waiting for your input",
            "transcript_path": str(transcript),
        })

        assert "Stevie" in message
        assert "waiting for input" in message
        assert "1 pending, 1 in progress" in message

    def test_stop_message_uses_label_and_summary(self, tmp_path, monkeypatch):
        transcript = tmp_path / "stop.jsonl"
        transcript.write_text(
            json.dumps({
                "type": "assistant",
                "message": {
                    "content": [{
                        "type": "tool_use",
                        "name": "TodoWrite",
                        "input": {
                            "todos": [
                                {"content": "Ship it", "status": "pending"},
                            ]
                        },
                    }]
                },
            })
        )

        stop_module = load_module("stop_hook", HOOKS_DIR / "stop.py")
        message = stop_module.build_completion_message({
            "cwd": str(tmp_path / "feature-demo"),
            "transcript_path": str(transcript),
        })

        assert "complete" in message
        assert "feature demo" in message
        assert "1 pending" in message

    def test_subagent_message_prefers_agent_transcript_and_agent_type(self, tmp_path):
        main_transcript = tmp_path / "main.jsonl"
        main_transcript.write_text("")
        agent_transcript = tmp_path / "agent.jsonl"
        agent_transcript.write_text(
            json.dumps({
                "type": "assistant",
                "message": {
                    "content": [{
                        "type": "tool_use",
                        "name": "TodoWrite",
                        "input": {
                            "todos": [
                                {"content": "Investigate", "status": "active"},
                            ]
                        },
                    }]
                },
            })
        )

        subagent_module = load_module("subagent_stop_hook", HOOKS_DIR / "subagent_stop.py")
        message = subagent_module.build_subagent_completion_message({
            "cwd": str(tmp_path / "agent-worktree"),
            "agent_type": "explorer",
            "transcript_path": str(main_transcript),
            "agent_transcript_path": str(agent_transcript),
        })

        assert message.startswith("explorer complete in")
        assert "1 in progress" in message

RSS_PROBE = """
import subprocess, sys
try:
    import resource
except ImportError:  # Windows has no resource module
    resource = None
hook, cwd, payload = sys.argv[1], sys.argv[2], sys.argv[3]
p = subprocess.run([sys.executable, hook, *sys.argv[4:]], input=payload, text=True, cwd=cwd, capture_output=True)
peak_kb = -1
if resource is not None:
    peak_kb = resource.getrusage(resource.RUSAGE_CHILDREN).ru_maxrss
    if sys.platform == "darwin":  # macOS reports bytes, Linux reports KiB
        peak_kb //= 1024
print(p.returncode, peak_kb)
"""

RSS_CEILING_KB = 100 * 1024


def run_hook_peak_rss_kb(hook_name, cwd, payload, *args):
    """Run a hook in a fresh process tree; return (exit code, peak RSS in KiB or None where unmeasurable)."""
    out = subprocess.run(
        [sys.executable, "-c", RSS_PROBE, str(HOOKS_DIR / hook_name), str(cwd), json.dumps(payload), *args],
        capture_output=True, text=True, check=True,
    ).stdout.split()
    peak_kb = int(out[1])
    return int(out[0]), (peak_kb if peak_kb >= 0 else None)


def assert_rss_bounded(peak_kb):
    """RSS is only measurable off Windows; the behavioural assertions beside it run everywhere."""
    if peak_kb is not None:
        assert peak_kb < RSS_CEILING_KB


def write_transcript(path, size_mb):
    """Write a JSONL transcript of many small objects (costly to json.loads, cheap to copy)."""
    line = json.dumps({
        "type": "user",
        "message": {"content": [{"id": i, "k": "v%d" % i, "ok": True, "n": None} for i in range(40)]},
    }) + "\n"
    with open(path, "w") as f:
        for _ in range(size_mb * 1024 * 1024 // len(line)):
            f.write(line)


APPENDER = """
import sys, time
from pathlib import Path
sys.path.insert(0, sys.argv[1])
from utils.bounded_event_log import append_event
log, proc, max_bytes, start = Path(sys.argv[2]), int(sys.argv[3]), int(sys.argv[4]), Path(sys.argv[5])
while not start.exists():
    time.sleep(0.001)
for i in range(20):
    append_event(log, {"p": proc, "i": i, "pad": "x" * 60}, max_bytes=max_bytes)
"""


def run_concurrent_appenders(log, max_bytes):
    """Two processes append 20 records each, released together by a start file."""
    start = log.parent / "start"
    procs = [
        subprocess.Popen(
            [sys.executable, "-c", APPENDER, str(HOOKS_DIR), str(log), str(p), str(max_bytes), str(start)],
            stderr=subprocess.PIPE, text=True,
        )
        for p in (0, 1)
    ]
    start.write_text("go")
    for proc in procs:
        _, err = proc.communicate(timeout=120)
        assert proc.returncode == 0, err


class TestBoundedEventLog:
    """Hook logs are append-only, size-capped JSONL; transcripts are never loaded whole."""

    def test_append_event_writes_one_json_line_per_call(self, tmp_path):
        from utils.bounded_event_log import append_event

        log = tmp_path / "logs" / "stop.jsonl"
        append_event(log, {"n": 1})
        append_event(log, {"n": 2})

        assert [json.loads(l) for l in log.read_text().splitlines()] == [{"n": 1}, {"n": 2}]

    def test_append_event_rotates_past_cap_and_keeps_one_generation(self, tmp_path):
        from utils.bounded_event_log import append_event

        log = tmp_path / "stop.jsonl"
        for i in range(200):
            append_event(log, {"i": i, "pad": "x" * 100}, max_bytes=4096)

        rotated = tmp_path / "stop.jsonl.1"
        assert rotated.exists()
        assert not (tmp_path / "stop.jsonl.2").exists()
        assert log.stat().st_size <= 4096
        assert rotated.stat().st_size <= 4096
        assert json.loads(log.read_text().splitlines()[-1])["i"] == 199

    def test_rotation_uses_projected_size_so_the_cap_always_holds(self, tmp_path):
        from utils.bounded_event_log import append_event

        log = tmp_path / "e.jsonl"
        line_len = len(json.dumps({"n": 0, "pad": "x" * 20})) + 1
        for n in range(3):
            append_event(log, {"n": n, "pad": "x" * 20}, max_bytes=line_len * 2 + 5)

        assert [json.loads(l)["n"] for l in (tmp_path / "e.jsonl.1").read_text().splitlines()] == [0, 1]
        assert [json.loads(l)["n"] for l in log.read_text().splitlines()] == [2]

    def test_oversized_record_is_replaced_by_a_marker_and_never_exceeds_the_cap(self, tmp_path):
        from utils.bounded_event_log import append_event

        log = tmp_path / "e.jsonl"
        append_event(log, {"session_id": "s", "blob": "x" * 5000}, max_bytes=1000, max_record_bytes=1000)

        assert read_jsonl(log) == [{"truncated": True, "max_record_bytes": 1000}]
        assert log.stat().st_size <= 1000
        assert not (tmp_path / "e.jsonl.1").exists()

    def test_the_newline_counts_toward_the_record_cap(self, tmp_path):
        from utils.bounded_event_log import append_event

        log = tmp_path / "e.jsonl"
        fits = {"p": "x" * (1000 - len(json.dumps({"p": ""})) - 1)}     # its JSON plus the newline is exactly the cap
        exact = {"p": "x" * (1000 - len(json.dumps({"p": ""})))}        # its JSON alone is the cap: the newline passes it
        assert len(json.dumps(fits)) + 1 == 1000 and len(json.dumps(exact)) == 1000

        append_event(log, fits, max_bytes=1000, max_record_bytes=1000)
        assert read_jsonl(log) == [fits]
        log.unlink()
        append_event(log, exact, max_bytes=1000, max_record_bytes=1000)

        assert read_jsonl(log) == [{"truncated": True, "max_record_bytes": 1000}]
        assert log.stat().st_size <= 1000

    def test_the_truncation_marker_has_a_fixed_size_whatever_the_record(self, tmp_path):
        from utils.bounded_event_log import append_event

        one, many = tmp_path / "one.jsonl", tmp_path / "many.jsonl"
        append_event(one, {"blob": "x" * 5000}, max_bytes=1000, max_record_bytes=1000)
        append_event(many, {"k%d" % i: i for i in range(5000)}, max_bytes=1000, max_record_bytes=1000)

        assert one.read_text() == many.read_text()
        assert read_jsonl(one) == [{"truncated": True, "max_record_bytes": 1000}]

    def test_a_large_value_is_refused_before_it_is_encoded(self, tmp_path):
        import tracemalloc
        from utils.bounded_event_log import append_event

        log = tmp_path / "e.jsonl"
        big = "x" * (32 * 1024 * 1024)
        was_tracing = tracemalloc.is_tracing()     # PYTHONTRACEMALLOC may already be tracing: keep that state, measure from here
        if was_tracing:
            tracemalloc.reset_peak()
        else:
            tracemalloc.start()
        try:
            baseline, _ = tracemalloc.get_traced_memory()
            append_event(log, {"session_id": "s", "blob": big}, max_bytes=100_000, max_record_bytes=100_000)
            _, peak = tracemalloc.get_traced_memory()
        finally:
            if not was_tracing:
                tracemalloc.stop()

        assert read_jsonl(log) == [{"truncated": True, "max_record_bytes": 100_000}]
        assert peak - baseline < 4 * 1024 * 1024    # the 32 MiB value is never copied into an encoded string

    def test_a_marker_that_does_not_fit_the_cap_is_not_written(self, tmp_path):
        from utils.bounded_event_log import append_event

        log = tmp_path / "e.jsonl"
        append_event(log, {"a": "x" * 100}, max_bytes=30)
        assert not log.exists() or log.stat().st_size == 0

        append_event(log, {"a": 1}, max_bytes=30)       # a record that fits is still written
        assert read_jsonl(log) == [{"a": 1}]

    def test_a_record_that_holds_itself_is_marked_not_crashed(self, tmp_path):
        from utils.bounded_event_log import append_event

        log = tmp_path / "e.jsonl"
        loop = {"session_id": "s"}
        loop["me"] = loop
        append_event(log, loop, max_bytes=1000, max_record_bytes=1000)

        assert read_jsonl(log) == [{"truncated": True, "max_record_bytes": 1000}]

    def test_a_huge_container_is_refused_without_walking_all_of_it(self, tmp_path):
        from utils.bounded_event_log import append_event

        class Endless(list):
            """A list whose iterator fails once it has been walked past 5000 values: a full walk fails the test."""
            def __iter__(self):
                for n in range(5000):
                    yield n
                raise AssertionError("the whole container was walked")

        log = tmp_path / "e.jsonl"
        append_event(log, {"items": Endless([0])}, max_bytes=1000, max_record_bytes=1000)

        assert read_jsonl(log) == [{"truncated": True, "max_record_bytes": 1000}]

    def test_concurrent_appenders_lose_nothing_without_rotation(self, tmp_path):
        log = tmp_path / "e.jsonl"
        run_concurrent_appenders(log, max_bytes=10 * 1024 * 1024)

        records = read_jsonl(log)
        assert len(records) == 40
        for proc in (0, 1):
            assert [r["i"] for r in records if r["p"] == proc] == list(range(20))

    def test_unavailable_lock_appends_without_rotating(self, tmp_path, monkeypatch):
        from utils import bounded_event_log

        log = tmp_path / "e.jsonl"
        log.write_text("old\n" * 50)
        real_open = os.open

        def no_lock_file(path, *args, **kwargs):
            if str(path).endswith(".lock"):
                raise PermissionError(13, "denied")
            return real_open(path, *args, **kwargs)

        monkeypatch.setattr(bounded_event_log.os, "open", no_lock_file)
        bounded_event_log.append_event(log, {"n": 1}, max_bytes=100)

        assert not (tmp_path / "e.jsonl.1").exists()
        assert log.read_text().endswith(json.dumps({"n": 1}) + "\n")

    def test_rotation_race_cannot_rotate_the_fresh_log_over_retained_history(self, tmp_path, monkeypatch):
        import threading
        import time
        from utils import bounded_event_log

        log = tmp_path / "e.jsonl"
        original = "".join(json.dumps({"old": n}) + "\n" for n in range(10))
        log.write_text(original)
        cap = len(original) + 5
        real_replace = os.replace

        def slow_replace(*args):
            time.sleep(0.05)  # widen the window between the size check and the rotation
            return real_replace(*args)

        monkeypatch.setattr(bounded_event_log.os, "replace", slow_replace)
        barrier = threading.Barrier(2)

        def writer(n):
            barrier.wait()
            bounded_event_log.append_event(log, {"new": n}, max_bytes=cap)

        threads = [threading.Thread(target=writer, args=(n,)) for n in (0, 1)]
        for t in threads:
            t.start()
        for t in threads:
            t.join(timeout=30)

        assert (tmp_path / "e.jsonl.1").read_text() == original
        assert sorted(r["new"] for r in read_jsonl(log)) == [0, 1]

    def test_concurrent_rotation_keeps_valid_capped_history(self, tmp_path):
        log = tmp_path / "e.jsonl"
        cap = 2048
        run_concurrent_appenders(log, max_bytes=cap)

        rotated = tmp_path / "e.jsonl.1"
        assert not (tmp_path / "e.jsonl.2").exists()
        assert log.stat().st_size <= cap and rotated.stat().st_size <= cap
        # Unlocked, a second writer rotates the fresh log over .1 and erases retained history.
        assert rotated.stat().st_size >= cap - 200
        identities = []
        for path in (log, rotated):
            for record in read_jsonl(path):
                assert set(record) == {"p", "i", "pad"}
                identities.append((record["p"], record["i"]))
        assert sorted(identities) == [(p, i) for p in (0, 1) for i in range(20)]

    @pytest.mark.parametrize("hook,log_name", [
        ("stop.py", "stop.jsonl"),
        ("subagent_stop.py", "subagent_stop.jsonl"),
        ("notification.py", "notification.jsonl"),
        ("user_prompt_submit.py", "user_prompt_submit.jsonl"),
    ])
    def test_hook_log_appends_without_reading_existing_log(self, tmp_path, hook, log_name):
        logs = tmp_path / "logs"
        logs.mkdir()
        # A pre-existing log past the cap must be rotated, not loaded (json.load would reject it as invalid anyway).
        (logs / log_name).write_text("not json\n" * (6 * 1024 * 1024 // 9))
        payload = {"session_id": "s", "prompt": "hi", "cwd": str(tmp_path)}

        for _ in range(2):
            code, peak_kb = run_hook_peak_rss_kb(hook, tmp_path, payload)
            assert code == 0
            assert_rss_bounded(peak_kb)

        assert (logs / (log_name + ".1")).exists()
        lines = (logs / log_name).read_text().splitlines()
        assert [json.loads(l)["session_id"] for l in lines] == ["s", "s"]


def hook_env(home):
    """The environment of a hook subprocess: no Langfuse or TTS settings, and every home variable (HOME, and USERPROFILE on Windows) in the sandbox."""
    env = {k: v for k, v in os.environ.items() if not k.startswith(("LANGFUSE", "TTS"))}
    env["HOME"] = env["USERPROFILE"] = str(home)
    return env


def run_hook(hook_name, tmp_path, payload, *args):
    """Run a hook as a subprocess with HOME and cwd isolated in tmp_path."""
    home = tmp_path / "home"
    work = tmp_path / "work"
    home.mkdir(exist_ok=True)
    work.mkdir(exist_ok=True)
    env = hook_env(home)
    return subprocess.run(
        [sys.executable, str(HOOKS_DIR / hook_name), *args],
        input=json.dumps(payload), text=True, capture_output=True, cwd=work, env=env, timeout=60,
    )


def read_jsonl(path):
    return [json.loads(line) for line in path.read_text().splitlines()]


def reported_backup_paths(stderr, cwd):
    """The files a --verbose pre_compact run says it backed up to (one `Transcript backed up to: <path>` line each; a relative path is the hook's cwd)."""
    prefix = "Transcript backed up to: "
    return [cwd / line[len(prefix):] for line in stderr.splitlines() if line.startswith(prefix)]


class TestHookLoggingBehaviour:
    """End to end: each hook logs append-only to the right place and keeps its contract."""

    def test_the_subprocess_home_is_the_sandbox_on_every_platform(self, tmp_path, monkeypatch):
        monkeypatch.setenv("USERPROFILE", "C:/Users/real")
        monkeypatch.setenv("LANGFUSE_SECRET_KEY", "k")

        env = hook_env(tmp_path / "home")

        assert env["HOME"] == env["USERPROFILE"] == str(tmp_path / "home")
        assert not any(k.startswith(("LANGFUSE", "TTS")) for k in env)

    def test_pre_compact_logs_event_and_backs_up_transcript(self, tmp_path):
        transcript = tmp_path / "sess.jsonl"
        transcript.write_text('{"a":1}\n{"a":2}\n')
        payload = {"session_id": "s1", "transcript_path": str(transcript), "trigger": "auto"}

        result = run_hook("pre_compact.py", tmp_path, payload, "--backup", "--verbose")

        assert result.returncode == 0
        assert read_jsonl(tmp_path / "work" / "logs" / "pre_compact.jsonl") == [payload]
        backups = list((tmp_path / "work" / "logs" / "transcript_backups").iterdir())
        assert [b.read_text() for b in backups] == [transcript.read_text()]
        # --verbose status goes to stderr; stdout would be fed to the summary as instructions
        assert reported_backup_paths(result.stderr, tmp_path / "work") == backups
        assert result.stdout == ""

    def test_pre_compact_handover_and_backup_work_together(self, tmp_path):
        transcript = tmp_path / "sess.jsonl"
        transcript.write_text('{"a":1}\n')
        payload = {"session_id": "s1", "transcript_path": str(transcript), "trigger": "auto"}

        result = run_hook("pre_compact.py", tmp_path, payload, "--handover", "--backup", "--verbose")

        assert result.returncode == 0
        backups = list((tmp_path / "work" / "logs" / "transcript_backups").iterdir())
        assert [b.read_text() for b in backups] == [transcript.read_text()]
        assert result.stdout == HANDOVER_INSTRUCTIONS + "\n"
        assert reported_backup_paths(result.stderr, tmp_path / "work") == backups

    @pytest.mark.parametrize("flag", ["--back", "--h", "--handover=1", "--bogus"])
    def test_pre_compact_inexact_flag_exits_zero_and_does_nothing(self, tmp_path, flag):
        transcript = tmp_path / "sess.jsonl"
        transcript.write_text('{"a":1}\n')
        payload = {"session_id": "s1", "transcript_path": str(transcript), "trigger": "auto"}

        result = run_hook("pre_compact.py", tmp_path, payload, flag)

        assert result.returncode == 0  # a non-zero exit would block compaction
        assert result.stdout == ""
        assert not (tmp_path / "work" / "logs" / "transcript_backups").exists()

    def test_pre_compact_unknown_flag_next_to_exact_flag_still_works(self, tmp_path):
        payload = {"session_id": "s1", "transcript_path": "", "trigger": "auto"}

        result = run_hook("pre_compact.py", tmp_path, payload, "--handover", "--bogus")

        assert result.returncode == 0
        assert result.stdout.strip() == HANDOVER_INSTRUCTIONS

    def test_pre_compact_logging_failure_still_prints_instructions(self, tmp_path):
        work = tmp_path / "work"
        work.mkdir()
        (work / "logs").write_text("a file where the log directory should be")
        payload = {"session_id": "s1", "transcript_path": "", "trigger": "auto"}

        result = run_hook("pre_compact.py", tmp_path, payload, "--handover")

        assert result.returncode == 0
        assert result.stdout.strip() == HANDOVER_INSTRUCTIONS

    def test_pre_compact_appends_across_runs_and_handover_prints_plain_instructions(self, tmp_path):
        payload = {"session_id": "s1", "transcript_path": "", "trigger": "manual"}

        first = run_hook("pre_compact.py", tmp_path, payload, "--handover")
        second = run_hook("pre_compact.py", tmp_path, payload)

        assert first.returncode == second.returncode == 0
        assert first.stdout.strip() == HANDOVER_INSTRUCTIONS
        assert second.stdout == ""
        assert len(read_jsonl(tmp_path / "work" / "logs" / "pre_compact.jsonl")) == 2

    def test_session_start_logs_event_and_reports_git_status(self, tmp_path):
        work = tmp_path / "work"
        work.mkdir()
        subprocess.run(["git", "init", "-q"], cwd=work, check=True)
        (work / "dirty.txt").write_text("x")
        payload = {"session_id": "s2", "source": "startup"}

        result = run_hook("session_start.py", tmp_path, payload, "--git-status")

        assert result.returncode == 0
        assert read_jsonl(work / "logs" / "session_start.jsonl") == [payload]
        context = json.loads(result.stdout)["hookSpecificOutput"]["additionalContext"]
        assert "dirty.txt" in context

    def test_session_start_never_touches_real_home(self, tmp_path):
        result = run_hook("session_start.py", tmp_path, {"session_id": "s3", "source": "resume"})

        assert result.returncode == 0
        assert not (tmp_path / "home" / ".claude" / "logs").exists()

    def test_pre_tool_use_appends_to_home_log_not_cwd(self, tmp_path):
        for i in range(3):
            result = run_hook("pre_tool_use.py", tmp_path, {"tool_name": "Bash", "tool_input": {"n": i}})
            assert result.returncode == 0

        events = read_jsonl(tmp_path / "home" / ".claude" / "logs" / "pre_tool_use.jsonl")
        assert [e["tool_input"]["n"] for e in events] == [0, 1, 2]
        assert not (tmp_path / "work" / "logs").exists()

    def test_pre_tool_use_rotates_oversize_log_instead_of_loading_it(self, tmp_path):
        logs = tmp_path / "home" / ".claude" / "logs"
        logs.mkdir(parents=True)
        (logs / "pre_tool_use.jsonl").write_text("not json\n" * (6 * 1024 * 1024 // 9))

        result = run_hook("pre_tool_use.py", tmp_path, {"tool_name": "Read", "tool_input": {}})

        assert result.returncode == 0
        assert (logs / "pre_tool_use.jsonl.1").exists()
        assert [e["tool_name"] for e in read_jsonl(logs / "pre_tool_use.jsonl")] == ["Read"]

    def test_post_tool_use_logs_with_timestamp_to_home(self, tmp_path):
        payload = {"tool_name": "Read", "tool_input": {"file_path": "x"}, "tool_response": {}}

        result = run_hook("post_tool_use.py", tmp_path, payload)

        assert result.returncode == 0
        (event,) = read_jsonl(tmp_path / "home" / ".claude" / "logs" / "post_tool_use.jsonl")
        assert event["tool_name"] == "Read"
        assert "logged_at" in event
        assert not (tmp_path / "work" / "logs").exists()

    def test_post_tool_use_todowrite_reflects_once_per_distinct_list(self, tmp_path):
        todos = {"tool_name": "TodoWrite", "tool_input": {"todos": [{"content": "a"}, {"content": "b"}]}}

        first = run_hook("post_tool_use.py", tmp_path, todos)
        repeat = run_hook("post_tool_use.py", tmp_path, todos)

        assert "Parallelize" in json.loads(first.stdout)["hookSpecificOutput"]["additionalContext"]
        assert repeat.returncode == 0 and repeat.stdout == ""
        assert len(read_jsonl(tmp_path / "home" / ".claude" / "logs" / "post_tool_use.jsonl")) == 2

    def test_user_prompt_validation_blocks_even_when_logging_fails(self, tmp_path, monkeypatch):
        hook = load_module("user_prompt_submit_under_test", HOOKS_DIR / "user_prompt_submit.py")

        def disk_full(*_):
            raise OSError(28, "No space left on device")

        monkeypatch.setattr(hook, "log_user_prompt", disk_full)
        monkeypatch.setattr(hook, "validate_prompt", lambda prompt: (False, "nope"))
        monkeypatch.setattr(sys, "argv", ["user_prompt_submit.py", "--validate"])
        monkeypatch.setattr(sys, "stdin", io.StringIO(json.dumps({"session_id": "s", "prompt": "bad"})))

        with pytest.raises(SystemExit) as exit_info:
            hook.main()

        assert exit_info.value.code == 2


class TestChatFlagIsInert:
    """--chat is still accepted (installed settings pass it) but no hook copies the transcript."""

    @pytest.mark.parametrize("hook", ["stop.py", "subagent_stop.py"])
    def test_chat_flag_is_accepted_and_copies_nothing(self, tmp_path, hook):
        """--chat stays accepted (installed settings pass it) but the transcript is not copied: it is already on disk as jsonl."""
        work = tmp_path / "work"
        work.mkdir()
        transcript = tmp_path / "t.jsonl"
        write_transcript(transcript, 40)
        payload = {"session_id": "s", "transcript_path": str(transcript), "cwd": str(work)}

        code, peak_kb = run_hook_peak_rss_kb(hook, work, payload, "--chat")

        log = work / "logs" / hook.replace(".py", ".jsonl")
        assert code == 0
        assert not (work / "logs" / "chat.json").exists()
        assert [json.loads(line)["session_id"] for line in log.read_text().splitlines()] == ["s"]
        assert_rss_bounded(peak_kb)

    @pytest.mark.parametrize("hook", ["stop.py", "subagent_stop.py"])
    def test_chat_flag_never_opens_the_transcript_for_a_copy(self, tmp_path, monkeypatch, hook):
        import builtins

        work = tmp_path / "work"
        work.mkdir()
        transcript = tmp_path / "t.jsonl"
        write_transcript(transcript, 1)
        mod = load_module("chat_inert_" + hook[:-3], HOOKS_DIR / hook)
        # the todo summary reads the transcript for the turn-end message: take it out so any other open of it is a copy
        monkeypatch.setattr(mod, "extract_latest_todo_snapshot", lambda path: None)
        for name in ("announce_completion", "announce_subagent_completion"):
            if hasattr(mod, name):
                monkeypatch.setattr(mod, name, lambda message: None)
        opened = []
        real_open = builtins.open

        def spy_open(file, *args, **kwargs):
            opened.append(str(file))
            return real_open(file, *args, **kwargs)

        monkeypatch.setattr(builtins, "open", spy_open)
        monkeypatch.chdir(work)
        monkeypatch.setattr(sys, "argv", [hook, "--chat"])
        monkeypatch.setattr(sys, "stdin", io.StringIO(json.dumps({"session_id": "s", "transcript_path": str(transcript)})))

        with pytest.raises(SystemExit) as exit_info:
            mod.main()

        assert exit_info.value.code == 0
        assert str(transcript) not in opened
        assert not (work / "logs" / "chat.json").exists()

    @pytest.mark.parametrize("hook", ["stop.py", "subagent_stop.py"])
    def test_speech_off_never_opens_the_transcript(self, tmp_path, monkeypatch, hook):
        """The spoken message reads the transcript backwards to the last TodoWrite (all of it when there is none): with speech off it is not built."""
        import builtins

        home, work = tmp_path / "home", tmp_path / "work"
        (home / ".claude").mkdir(parents=True)
        work.mkdir()
        transcript = tmp_path / "t.jsonl"
        write_transcript(transcript, 1)
        mod = load_module("speech_off_" + hook[:-3], HOOKS_DIR / hook)
        opened = []
        real_open = builtins.open

        def spy_open(file, *args, **kwargs):
            opened.append(str(file))
            return real_open(file, *args, **kwargs)

        monkeypatch.setattr(builtins, "open", spy_open)
        monkeypatch.setattr(Path, "home", classmethod(lambda cls: home))
        monkeypatch.chdir(work)
        monkeypatch.setattr(sys, "argv", [hook])
        monkeypatch.setattr(sys, "stdin", io.StringIO(json.dumps({"session_id": "s", "transcript_path": str(transcript)})))

        with pytest.raises(SystemExit) as exit_info:
            mod.main()

        assert exit_info.value.code == 0
        assert str(transcript) not in opened

    @pytest.mark.skipif(sys.platform == "win32", reason="a fifo blocks any open of it; Windows has none")
    @pytest.mark.parametrize("hook", ["stop.py", "subagent_stop.py"])
    def test_speech_off_hook_ends_without_touching_a_transcript_that_blocks_on_open(self, tmp_path, hook):
        home, work = tmp_path / "home", tmp_path / "work"
        home.mkdir()
        work.mkdir()
        fifo = tmp_path / "t.fifo"
        os.mkfifo(fifo)
        env = {k: v for k, v in os.environ.items() if not k.startswith(("LANGFUSE", "TTS"))}
        env["HOME"] = str(home)

        try:
            done = subprocess.run(
                [sys.executable, str(HOOKS_DIR / hook)],
                input=json.dumps({"session_id": "s", "transcript_path": str(fifo)}), text=True,
                capture_output=True, cwd=work, env=env, timeout=15,
            )
        except subprocess.TimeoutExpired:
            pytest.fail("the hook opened the transcript with speech off")

        assert done.returncode == 0

    @pytest.mark.parametrize("hook, expected", [
        ("stop.py", "work complete. 1 pending, 1 in progress"),
        ("subagent_stop.py", "reviewer complete in work. 1 pending, 1 in progress"),
    ])
    def test_speech_on_message_is_unchanged(self, tmp_path, monkeypatch, hook, expected):
        home, work = tmp_path / "home", tmp_path / "work"
        (home / ".claude").mkdir(parents=True)
        (home / ".claude" / ".tts-on").write_text("")
        work.mkdir()
        transcript = tmp_path / "t.jsonl"
        transcript.write_text(json.dumps({
            "type": "assistant",
            "message": {"content": [{"type": "tool_use", "name": "TodoWrite", "input": {"todos": [
                {"content": "a", "status": "completed"},
                {"content": "b", "status": "in_progress"},
                {"content": "c", "status": "pending"},
            ]}}]},
        }) + "\n")
        mod = load_module("speech_on_" + hook[:-3], HOOKS_DIR / hook)
        said = []
        monkeypatch.setattr(mod, "announce_completion" if hook == "stop.py" else "announce_subagent_completion", said.append)
        monkeypatch.setattr(Path, "home", classmethod(lambda cls: home))
        monkeypatch.chdir(work)
        monkeypatch.setattr(sys, "argv", [hook])
        payload = {"session_id": "s", "transcript_path": str(transcript), "cwd": str(work), "agent_type": "reviewer"}
        monkeypatch.setattr(sys, "stdin", io.StringIO(json.dumps(payload)))

        with pytest.raises(SystemExit) as exit_info:
            mod.main()

        assert exit_info.value.code == 0
        assert said == [expected]

    @pytest.mark.parametrize("hook", ["stop.py", "subagent_stop.py"])
    def test_without_chat_flag_no_transcript_copy_is_written(self, tmp_path, hook):
        work = tmp_path / "work"
        work.mkdir()
        transcript = tmp_path / "t.jsonl"
        transcript.write_text('{"a": 1}\n')

        code, _ = run_hook_peak_rss_kb(hook, work, {"session_id": "s", "transcript_path": str(transcript)})

        assert code == 0
        assert not (work / "logs" / "chat.json").exists()


if __name__ == "__main__":
    # Run tests if executed directly
    import sys
    pytest.main([__file__] + sys.argv[1:])

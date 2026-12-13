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


class TestPreCompactHook:
    """Test pre_compact.py hook triggers /handover command."""
    
    def test_pre_compact_triggers_handover_command(self):
        """Test that pre_compact hook triggers /handover command when --handover flag is used."""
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
        
        # Assert - Should trigger handover command via JSON output
        assert result.returncode == 0
        assert "hookSpecificOutput" in result.stdout
        assert "handover" in result.stdout.lower()
    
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
        assert "/handover" not in result.stdout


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
import json, resource, subprocess, sys
hook, cwd, payload = sys.argv[1], sys.argv[2], sys.argv[3]
p = subprocess.run([sys.executable, hook, *sys.argv[4:]], input=payload, text=True, cwd=cwd, capture_output=True)
print(p.returncode, resource.getrusage(resource.RUSAGE_CHILDREN).ru_maxrss)
"""


def run_hook_peak_rss_kb(hook_name, cwd, payload, *args):
    """Run a hook in a fresh process tree and return (exit code, peak RSS in KB)."""
    out = subprocess.run(
        [sys.executable, "-c", RSS_PROBE, str(HOOKS_DIR / hook_name), str(cwd), json.dumps(payload), *args],
        capture_output=True, text=True, check=True,
    ).stdout.split()
    return int(out[0]), int(out[1])


def write_transcript(path, size_mb):
    """Write a JSONL transcript of many small objects (costly to json.loads, cheap to copy)."""
    line = json.dumps({
        "type": "user",
        "message": {"content": [{"id": i, "k": "v%d" % i, "ok": True, "n": None} for i in range(40)]},
    }) + "\n"
    with open(path, "w") as f:
        for _ in range(size_mb * 1024 * 1024 // len(line)):
            f.write(line)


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
        assert log.stat().st_size < 4096 + 200
        assert rotated.stat().st_size < 4096 + 200
        assert json.loads(log.read_text().splitlines()[-1])["i"] == 199

    def test_stream_copy_is_byte_identical_and_leaves_no_tmp(self, tmp_path):
        from utils.bounded_event_log import stream_copy

        src = tmp_path / "t.jsonl"
        src.write_bytes(b'{"a":1}\n' * 300_000)
        stream_copy(src, tmp_path / "out" / "chat.jsonl")

        assert (tmp_path / "out" / "chat.jsonl").read_bytes() == src.read_bytes()
        assert [p.name for p in (tmp_path / "out").iterdir()] == ["chat.jsonl"]

    @pytest.mark.parametrize("hook", ["stop.py", "subagent_stop.py"])
    def test_chat_copy_streams_with_bounded_memory(self, tmp_path, hook):
        transcript = tmp_path / "t.jsonl"
        write_transcript(transcript, 40)
        payload = {"session_id": "s", "transcript_path": str(transcript), "cwd": str(tmp_path)}

        code, peak_kb = run_hook_peak_rss_kb(hook, tmp_path, payload, "--chat")

        assert code == 0
        assert (tmp_path / "logs" / "chat.jsonl").read_bytes() == transcript.read_bytes()
        # json.loads of this 40 MB transcript peaks above 200 MB; streaming stays near interpreter baseline.
        assert peak_kb < 100 * 1024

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
            assert peak_kb < 100 * 1024

        assert (logs / (log_name + ".1")).exists()
        lines = (logs / log_name).read_text().splitlines()
        assert [json.loads(l)["session_id"] for l in lines] == ["s", "s"]


def run_hook(hook_name, tmp_path, payload, *args):
    """Run a hook as a subprocess with HOME and cwd isolated in tmp_path."""
    home = tmp_path / "home"
    work = tmp_path / "work"
    home.mkdir(exist_ok=True)
    work.mkdir(exist_ok=True)
    env = {k: v for k, v in os.environ.items() if not k.startswith(("LANGFUSE", "TTS"))}
    env["HOME"] = str(home)
    return subprocess.run(
        [sys.executable, str(HOOKS_DIR / hook_name), *args],
        input=json.dumps(payload), text=True, capture_output=True, cwd=work, env=env, timeout=60,
    )


def read_jsonl(path):
    return [json.loads(line) for line in path.read_text().splitlines()]


class TestHookLoggingBehaviour:
    """End to end: each hook logs append-only to the right place and keeps its contract."""

    def test_pre_compact_logs_event_and_backs_up_transcript(self, tmp_path):
        transcript = tmp_path / "sess.jsonl"
        transcript.write_text('{"a":1}\n{"a":2}\n')
        payload = {"session_id": "s1", "transcript_path": str(transcript), "trigger": "auto"}

        result = run_hook("pre_compact.py", tmp_path, payload, "--backup", "--verbose")

        assert result.returncode == 0
        assert read_jsonl(tmp_path / "work" / "logs" / "pre_compact.jsonl") == [payload]
        backups = list((tmp_path / "work" / "logs" / "transcript_backups").iterdir())
        assert [b.read_text() for b in backups] == [transcript.read_text()]
        assert "backed up" in result.stdout

    def test_pre_compact_appends_across_runs_and_handover_still_emits_context(self, tmp_path):
        payload = {"session_id": "s1", "transcript_path": "", "trigger": "manual"}

        first = run_hook("pre_compact.py", tmp_path, payload, "--handover")
        second = run_hook("pre_compact.py", tmp_path, payload)

        assert first.returncode == second.returncode == 0
        assert json.loads(first.stdout)["hookSpecificOutput"]["hookEventName"] == "PreCompact"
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

    def test_stream_copy_uses_unique_temp_and_spares_foreign_files(self, tmp_path):
        from utils.bounded_event_log import stream_copy

        src = tmp_path / "t.jsonl"
        src.write_text("data\n")
        out = tmp_path / "out"
        out.mkdir()
        foreign = out / "chat.jsonl.tmp"
        foreign.write_text("another process's in-flight copy")

        stream_copy(src, out / "chat.jsonl")
        with pytest.raises(FileNotFoundError):
            stream_copy(tmp_path / "missing.jsonl", out / "chat.jsonl")

        assert foreign.read_text() == "another process's in-flight copy"
        assert (out / "chat.jsonl").read_text() == "data\n"
        assert sorted(p.name for p in out.iterdir()) == ["chat.jsonl", "chat.jsonl.tmp"]


if __name__ == "__main__":
    # Run tests if executed directly
    import sys
    pytest.main([__file__] + sys.argv[1:])

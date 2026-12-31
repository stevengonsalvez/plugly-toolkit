"""codex-config-shareable.sh: the file it prints goes to a public repo, so only checked values may pass.

Every fixture is made up. "blue-widget", "jdoe-example" and "example.test" stand for private text that must never reach
the output (or stderr); a real config is never used here.
"""

from __future__ import annotations

import os
import re
import stat
import subprocess
from pathlib import Path

import pytest

REPO_ROOT = Path(__file__).resolve().parents[2]
SCRIPT = REPO_ROOT / "skills" / "sync-learnings" / "scripts" / "codex-config-shareable.sh"

PRIVATE = ["blue-widget", "jdoe-example", "example.test"]


def cfg(*lines: str) -> str:
    return "\n".join(lines) + "\n"


def run(tmp_path: Path, config: str | bytes, *args: str, path_prefix: Path | None = None) -> subprocess.CompletedProcess:
    src = tmp_path / "config.toml"
    src.write_bytes(config if isinstance(config, bytes) else config.encode("utf-8"))
    home = tmp_path / "home"
    home.mkdir(exist_ok=True)
    env = {**os.environ, "HOME": str(home)}
    env.pop("CODEX_HOME", None)
    env.pop("CLAUDE_CONFIG_DIR", None)
    if path_prefix is not None:
        env["PATH"] = f"{path_prefix}{os.pathsep}{env['PATH']}"
    return subprocess.run(
        ["bash", str(SCRIPT), *args, str(src)], capture_output=True, text=True, env=env, timeout=60, cwd=tmp_path
    )


def listed(result: subprocess.CompletedProcess, label: str) -> set[str]:
    """The names on the stderr line `  dropped <label>: a, b`."""
    for line in result.stderr.splitlines():
        if line.startswith(f"  dropped {label}:"):
            return {n.strip() for n in line.split(":", 1)[1].split(",") if n.strip()}
    return set()


def dropped_keys(result: subprocess.CompletedProcess) -> dict[str, int]:
    """Section -> number of dropped keys, from the stderr lines `  dropped keys in [section]: N` (never a name)."""
    found = {}
    for line in result.stderr.splitlines():
        m = re.fullmatch(r"  dropped keys in \[([a-z]+)\]: (\d+)", line)
        if m:
            found[m.group(1)] = int(m.group(2))
    return found


def assert_never_seen(result: subprocess.CompletedProcess, *needles: str) -> None:
    for needle in needles:
        assert needle not in result.stdout, f"{needle!r} reached stdout"
        assert needle not in result.stderr, f"{needle!r} reached stderr"


# A config that holds only checked values comes out as it went in.
CLEAN = cfg(
    'project_doc_fallback_filenames = ["CLAUDE.md", ".agents.md"]',
    "project_doc_max_bytes = 65536",
    'model = "gpt-5.6-terra"',
    'model_reasoning_effort = "high"',
    "hide_agent_reasoning = true",
    "check_for_update_on_startup = false",
    "",
    "[tui]",
    "animations = false",
    'status_line = ["model-with-reasoning", "project-name"]',
    "terminal_title = []",
    "",
    "[notice]",
    "hide_full_access_warning = true",
    "",
    "[features]",
    "memories = true",
    "",
    "[desktop]",
    'followUpQueueMode = "queue"',
    'dock-icon-preference = "codex-system"',
    'conversationDetailMode = "STEPS_COMMANDS"',
)


def test_a_config_with_only_checked_values_comes_out_unchanged(tmp_path):
    r = run(tmp_path, CLEAN)
    assert r.returncode == 0, r.stderr
    assert r.stdout == CLEAN
    assert listed(r, "values") == set()


def test_a_trailing_comment_is_not_exported(tmp_path):
    r = run(tmp_path, 'model = "gpt-5.6-terra" # note about the blue-widget client\n')
    assert r.returncode == 0, r.stderr
    assert r.stdout == 'model = "gpt-5.6-terra"\n'
    assert_never_seen(r, "blue-widget")


def test_no_comment_from_the_source_reaches_the_output(tmp_path):
    r = run(
        tmp_path,
        cfg(
            "# note: blue-widget laptop only",
            'model = "gpt-5.6-terra"',
            "",
            "# about the next section, blue-widget",
            "[tui]",
            "# why animations are off, blue-widget",
            "animations = false # blue-widget",
        ),
    )
    assert r.returncode == 0, r.stderr
    assert r.stdout == 'model = "gpt-5.6-terra"\n\n[tui]\nanimations = false\n'
    assert_never_seen(r, "blue-widget", "#")


@pytest.mark.parametrize(
    "config",
    [
        pytest.param(cfg('model = "gpt-5.6-terra"', 'model = "gpt-5.5"'), id="same-key-twice"),
        pytest.param(cfg('model = "gpt-5.6-terra"', r'"mod\u0065l" = "gpt-5.5"'), id="second-spelled-with-an-escape"),
        pytest.param(cfg('model = "gpt-5.6-terra"', "'model' = \"gpt-5.5\""), id="second-quoted"),
        pytest.param(cfg("[tui]", "animations = false", "animations = true"), id="twice-in-a-section"),
        pytest.param(cfg("[tui]", "animations = false", "[tui]", "show_tooltips = false"), id="section-twice"),
        pytest.param(cfg('notify = "a"', 'notify = "b"', 'model = "gpt-5.6-terra"'), id="twice-in-a-dropped-key"),
    ],
)
def test_a_double_key_is_refused_and_the_out_file_stays(tmp_path, config):
    out = tmp_path / "baseline.toml"
    out.write_text("PREVIOUS\n")
    r = run(tmp_path, config, "--out", str(out))
    assert r.returncode != 0
    assert "REFUSING" in r.stderr
    assert r.stdout == ""
    assert out.read_text() == "PREVIOUS\n"
    assert_never_seen(r, "gpt-5.6-terra", "gpt-5.5")


@pytest.mark.parametrize(
    "config",
    [
        pytest.param(cfg("model = ", 'model_verbosity = "low"'), id="no-value"),
        pytest.param(cfg("this is not toml", 'model = "gpt-5.6-terra"'), id="not-toml"),
        pytest.param(cfg('model = "gpt-5.6-terra', 'personality = "x"'), id="open-string"),
        pytest.param(b'model = "gpt-\xff"\n', id="bytes-that-are-not-utf8"),
        pytest.param(
            cfg(
                '[projects."/Users/jdoe-example/work/blue-widget"]',
                'trust_level = "trusted"',
                '[projects."/Users/jdoe-example/work/blue-widget"]',
            ),
            id="table-twice-with-a-private-name",
        ),
    ],
)
def test_a_file_that_does_not_parse_is_refused_without_echoing_it(tmp_path, config):
    out = tmp_path / "baseline.toml"
    out.write_text("PREVIOUS\n")
    r = run(tmp_path, config, "--out", str(out))
    assert r.returncode != 0
    assert "REFUSING" in r.stderr
    assert r.stdout == ""
    assert out.read_text() == "PREVIOUS\n"
    assert_never_seen(r, "jdoe-example", "blue-widget", "gpt-5.6-terra")


def test_the_refusal_names_the_line_of_the_fault(tmp_path):
    r = run(tmp_path, cfg('model = "gpt-5.6-terra"', "model_verbosity = "))
    assert r.returncode != 0
    assert "line 2" in r.stderr


def test_a_host_without_tomllib_refuses_and_leaves_the_out_file(tmp_path):
    stubs = tmp_path / "stubs"
    stubs.mkdir()
    for name in ("python3", "python3.14", "python3.13", "python3.12", "python3.11"):
        stub = stubs / name
        stub.write_text("#!/bin/sh\nexit 1\n")
        stub.chmod(stub.stat().st_mode | stat.S_IXUSR)
    out = tmp_path / "baseline.toml"
    out.write_text("PREVIOUS\n")
    r = run(tmp_path, CLEAN, "--out", str(out), path_prefix=stubs)
    assert r.returncode != 0
    assert "tomllib" in r.stderr
    assert r.stdout == ""
    assert out.read_text() == "PREVIOUS\n"


# A multiline string whose text looks like a section header must not turn anything on, and the key after
# the closing delimiter must still be read (a skip that runs to the end of the file loses it).
AFTER = 'model = "gpt-5.6-terra"'
LEAK_BODY = ["[tui]", 'leaked = "blue-widget-marker"']


@pytest.mark.parametrize(
    "config,expected",
    [
        pytest.param(cfg('notify = """', *LEAK_BODY, '"""', AFTER), 'model = "gpt-5.6-terra"\n', id="basic-in-a-dropped-key"),
        pytest.param(cfg("notify = '''", *LEAK_BODY, "'''", AFTER), 'model = "gpt-5.6-terra"\n', id="literal-in-a-dropped-key"),
        pytest.param(
            cfg('check_for_update_on_startup = """', *LEAK_BODY, '"""', AFTER), 'model = "gpt-5.6-terra"\n', id="basic-in-the-update-key"
        ),
        pytest.param(
            cfg("check_for_update_on_startup = '''", *LEAK_BODY, "''' # blue-widget", AFTER),
            'model = "gpt-5.6-terra"\n',
            id="literal-in-the-update-key",
        ),
        pytest.param(
            cfg(r'"check\u005ffor_update_on_startup" = """', *LEAK_BODY, '"""', AFTER),
            'model = "gpt-5.6-terra"\n',
            id="basic-in-an-escaped-update-key",
        ),
        pytest.param(
            cfg('notify = """one line [tui] blue-widget-marker"""', AFTER), 'model = "gpt-5.6-terra"\n', id="closed-on-its-own-line"
        ),
        pytest.param(
            cfg('notify = """', r"private \"""", *LEAK_BODY, '"""', AFTER), 'model = "gpt-5.6-terra"\n', id="escaped-delimiter"
        ),
        pytest.param(
            cfg('notify = """x \\"""', *LEAK_BODY, '"""', AFTER), 'model = "gpt-5.6-terra"\n', id="escaped-delimiter-on-the-opener"
        ),
        pytest.param(
            cfg('notify = """', 'a ""\\"" b', *LEAK_BODY, '"""', AFTER), 'model = "gpt-5.6-terra"\n', id="escaped-quote-between-quotes"
        ),
        pytest.param(
            cfg("[tui]", "animations = false", 'note = """', "[features]", 'leaked = "blue-widget-marker"', '"""', "show_tooltips = false"),
            "[tui]\nanimations = false\nshow_tooltips = false\n",
            id="in-an-allowed-section",
        ),
    ],
)
def test_a_multiline_string_never_turns_a_section_on(tmp_path, config, expected):
    r = run(tmp_path, config)
    assert r.returncode == 0, r.stderr
    assert r.stdout == expected
    assert_never_seen(r, "blue-widget", "leaked")


@pytest.mark.parametrize(
    "config,expected",
    [
        pytest.param(
            cfg(r'"check\u005ffor_update_on_startup" = false # note blue-widget'),
            "check_for_update_on_startup = false\n",
            id="update-key-spelled-with-an-escape",
        ),
        pytest.param(cfg(r'"mod\u0065l" = "gpt-5.6-terra"'), 'model = "gpt-5.6-terra"\n', id="allowed-key-spelled-with-an-escape"),
        pytest.param(cfg("'model' = \"gpt-5.6-terra\""), 'model = "gpt-5.6-terra"\n', id="allowed-key-in-single-quotes"),
        pytest.param(cfg('"model" = "gpt-5.6-terra"'), 'model = "gpt-5.6-terra"\n', id="allowed-key-in-double-quotes"),
        pytest.param(
            cfg(r'"check\u005ffor_update_on_startup" = "private text blue-widget"'),
            "",
            id="update-key-with-a-string-value",
        ),
        pytest.param(
            cfg(r'"no\u0074ify" = ["/Users/jdoe-example/bin/hook"]', 'model = "gpt-5.6-terra"'),
            'model = "gpt-5.6-terra"\n',
            id="dropped-key-with-an-escape",
        ),
        pytest.param(cfg(r'["t\u0075i"]', "animations = false"), "[tui]\nanimations = false\n", id="table-name-with-an-escape"),
    ],
)
def test_keys_are_read_after_their_escapes_are_decoded(tmp_path, config, expected):
    r = run(tmp_path, config)
    assert r.returncode == 0, r.stderr
    assert r.stdout.strip("\n") == expected.strip("\n")
    assert_never_seen(r, "blue-widget", "jdoe-example")


def test_a_path_url_or_address_in_an_allowed_section_is_dropped_and_named_by_key(tmp_path):
    r = run(
        tmp_path,
        cfg(
            "[tui]",
            "animations = false",
            'status_line = ["/Users/jdoe-example/work/blue-widget/status.sh"]',
            'terminal_title = ["project", "/home/jdoe-example/tmp"]',
            "[notice]",
            r'hide_example = "C:\\Users\\jdoe-example"',
            "[features]",
            'endpoint = "https://llm.internal.example.test/v1"',
            'contact = "jdoe-example@example.test"',
            'host = "llm.internal.example.test"',
            'address = "10.20.30.40"',
            "memories = true",
        ),
    )
    assert r.returncode == 0, r.stderr
    assert r.stdout == "[tui]\nanimations = false\n\n[features]\nmemories = true\n"
    assert dropped_keys(r) == {"notice": 1, "features": 4}
    assert listed(r, "values") == {"tui.status_line", "tui.terminal_title"}
    assert_never_seen(r, *PRIVATE, "10.20.30.40")


def test_a_path_in_a_top_level_key_is_dropped_and_home_is_not_rewritten(tmp_path):
    home = tmp_path / "home"
    r = run(
        tmp_path,
        cfg(
            f'project_doc_fallback_filenames = ["AGENTS.md", "{home}/notes.md"]',
            f'model = "{home}/models/x"',
            'personality = "~/pragmatic"',
            'model_verbosity = "low"',
        ),
    )
    assert r.returncode == 0, r.stderr
    assert r.stdout == 'model_verbosity = "low"\n'
    assert listed(r, "values") == {"project_doc_fallback_filenames", "model", "personality"}
    assert "$HOME" not in r.stdout
    assert_never_seen(r, str(home), "notes.md")


@pytest.mark.parametrize(
    "config",
    [
        pytest.param(cfg('model = "sk-livesecretvalue0123456789"'), id="sk-key-in-model"),
        pytest.param(cfg('model = "ghp_abcdefghijklmnopqrstuvwx0123"'), id="github-token-in-model"),
        pytest.param(cfg('model = "abcdefghijklmnopqrstuvwxyz0123456789"'), id="long-unbroken-run"),
        pytest.param(cfg('personality = "the secret is blue-widget"'), id="the-word-secret"),
        pytest.param(cfg('personality = "password blue-widget"'), id="the-word-password"),
        pytest.param(cfg('model_verbosity = "Bearer blue-widget"'), id="the-word-bearer"),
        pytest.param(cfg("[tui]", 'note = "api key blue-widget"'), id="api-key-words-in-a-section"),
        pytest.param(cfg("[tui]", 'api_key = "short"'), id="credential-key-name"),
        pytest.param(cfg("[features]", "my_token = true"), id="token-key-name"),
        pytest.param(cfg("[desktop]", 'client_secret = "x"'), id="secret-key-name"),
    ],
)
def test_secret_looking_text_is_dropped_not_printed(tmp_path, config):
    r = run(tmp_path, config)
    assert r.returncode == 0, r.stderr
    assert r.stdout.strip() == ""
    assert listed(r, "values") or dropped_keys(r)
    assert_never_seen(r, "livesecretvalue", "abcdefghijklmnopqrstuvwx", "blue-widget", "short", "sk-", "Bearer")


@pytest.mark.parametrize(
    "config,expect",
    [
        pytest.param(cfg("model = 5"), "model", id="number-for-a-string"),
        pytest.param(cfg('hide_agent_reasoning = "yes"'), "hide_agent_reasoning", id="string-for-a-bool"),
        pytest.param(cfg('project_doc_max_bytes = "big"'), "project_doc_max_bytes", id="string-for-an-int"),
        pytest.param(cfg('project_doc_fallback_filenames = "AGENTS.md"'), "project_doc_fallback_filenames", id="string-for-a-list"),
        pytest.param(cfg('model = ["gpt-5.6-terra"]'), "model", id="list-for-a-string"),
        pytest.param(cfg('check_for_update_on_startup = "false"'), "check_for_update_on_startup", id="update-key-as-a-string"),
        pytest.param(cfg("check_for_update_on_startup = 1"), "check_for_update_on_startup", id="update-key-as-a-number"),
        pytest.param(cfg("model = 1979-05-27T07:32:00Z"), "model", id="date-for-a-string"),
        pytest.param(cfg("[tui]", 'animations = { path = "/Users/jdoe-example/x" }'), "tui.animations", id="inline-table-in-a-section"),
        pytest.param(cfg("[tui]", 'status_line = [["a"], ["b"]]'), "tui.status_line", id="nested-list-in-a-section"),
        pytest.param(cfg("[tui]", 'status_line = [1, "a", true, [2]]'), "tui.status_line", id="list-with-a-nested-list"),
        pytest.param(cfg("[tui]", "status_line = [1]"), "tui.status_line", id="list-of-numbers"),
        pytest.param(cfg("project_doc_max_bytes = true"), "project_doc_max_bytes", id="bool-for-an-int"),
        pytest.param(cfg("hide_agent_reasoning = 1"), "hide_agent_reasoning", id="number-for-a-bool"),
        pytest.param(cfg("[tui]", 'animations = "no"'), "tui.animations", id="string-for-a-bool-in-a-section"),
        pytest.param(cfg("[desktop]", "followUpQueueMode = true"), "desktop.followUpQueueMode", id="bool-for-a-string-in-a-section"),
        pytest.param(cfg("[notice]", "hide_full_access_warning = 1"), "notice.hide_full_access_warning", id="number-for-a-bool-in-a-section"),
    ],
)
def test_a_value_of_the_wrong_type_is_dropped_and_named(tmp_path, config, expect):
    r = run(tmp_path, config)
    assert r.returncode == 0, r.stderr
    assert r.stdout.strip() == ""
    assert listed(r, "values") == {expect}
    assert dropped_keys(r) == {}
    assert_never_seen(r, "jdoe-example", "1979")


@pytest.mark.parametrize(
    "line",
    [
        pytest.param('model = "' + "a-" * 33 + '"', id="over-64-characters"),
        pytest.param('model = "gpt-t\\u00e9st"', id="not-ascii"),
        pytest.param('model = "a\\nb"', id="newline-escape"),
        pytest.param('model = "a\\"b"', id="quote-inside"),
        pytest.param('model = "a\\\\b"', id="backslash-inside"),
        pytest.param('model = ""', id="empty"),
        pytest.param('model = "..."', id="only-dots"),
        pytest.param('model = "   "', id="only-spaces"),
        pytest.param('model = "1.2.3.4"', id="address-shaped"),
        pytest.param('model = "123e4567-e89b-12d3-a456-426614174000"', id="uuid"),
    ],
)
def test_a_string_must_be_short_one_line_and_plain(tmp_path, line):
    r = run(tmp_path, cfg(line, 'model_verbosity = "low"'))
    assert r.returncode == 0, r.stderr
    assert r.stdout == 'model_verbosity = "low"\n'
    assert listed(r, "values") == {"model"}


def test_a_multiline_value_of_an_allowed_key_is_dropped(tmp_path):
    r = run(tmp_path, cfg('personality = """', "friendly", 'blue-widget"""', 'model = "gpt-5.6-terra"'))
    assert r.returncode == 0, r.stderr
    assert r.stdout == 'model = "gpt-5.6-terra"\n'
    assert listed(r, "values") == {"personality"}
    assert_never_seen(r, "blue-widget", "friendly")


def test_numbers_are_kept_only_when_small(tmp_path):
    r = run(tmp_path, cfg("project_doc_max_bytes = 123456789012345678901234567890"))
    assert r.returncode == 0, r.stderr
    assert r.stdout.strip() == ""
    assert listed(r, "values") == {"project_doc_max_bytes"}


def test_a_list_with_one_bad_item_is_dropped_whole(tmp_path):
    r = run(tmp_path, cfg("[tui]", 'status_line = ["model-with-reasoning", "/Users/jdoe-example/x"]', "animations = false"))
    assert r.stdout == "[tui]\nanimations = false\n"
    assert listed(r, "values") == {"tui.status_line"}
    assert_never_seen(r, "jdoe-example")


def test_a_dotted_key_and_an_inline_table_are_read_as_the_section_they_spell(tmp_path):
    r = run(tmp_path, cfg("tui.animations = false", "notice = { hide_full_access_warning = true }"))
    assert r.returncode == 0, r.stderr
    assert r.stdout == "[tui]\nanimations = false\n\n[notice]\nhide_full_access_warning = true\n"


def test_a_private_value_in_an_inline_section_is_dropped(tmp_path):
    r = run(tmp_path, cfg('tui = { animations = false, status_line = ["/Users/jdoe-example/x"] }'))
    assert r.returncode == 0, r.stderr
    assert r.stdout == "[tui]\nanimations = false\n"
    assert listed(r, "values") == {"tui.status_line"}
    assert_never_seen(r, "jdoe-example")


def test_a_table_inside_an_allowed_section_is_dropped_and_named(tmp_path):
    r = run(
        tmp_path,
        cfg("[tui]", "animations = false", "[tui.model_availability_nux]", '"gpt-5.6-terra" = 2', "[notice.model_migrations]", '"a" = "b"'),
    )
    assert r.returncode == 0, r.stderr
    assert r.stdout == "[tui]\nanimations = false\n"
    assert dropped_keys(r) == {"tui": 1, "notice": 1}
    assert listed(r, "sections") == set()


def test_sections_that_are_not_allowed_are_named_by_their_bare_name_only(tmp_path):
    r = run(
        tmp_path,
        cfg(
            'model = "gpt-5.6-terra"',
            'notify = ["/Applications/Example.app/bin", "turn-ended"]',
            '[projects."/Users/jdoe-example/work/blue-widget"]',
            'trust_level = "trusted"',
            "[mcp_servers.example]",
            'command = "/Applications/Example.app/bin/serve"',
            "[model_providers.example]",
            'base_url = "https://llm.internal.example.test/v1"',
            'env_key = "EXAMPLE_LLM_KEY"',
            "[tui]",
            "animations = false",
        ),
    )
    assert r.returncode == 0, r.stderr
    assert r.stdout == 'model = "gpt-5.6-terra"\n\n[tui]\nanimations = false\n'
    assert listed(r, "sections") == {"mcp_servers", "model_providers", "projects"}
    assert "  dropped top-level keys: 1" in r.stderr.splitlines()
    assert_never_seen(r, *PRIVATE, "EXAMPLE_LLM_KEY", "Example.app", "notify")


def test_an_array_of_tables_is_named_by_its_bare_name(tmp_path):
    r = run(tmp_path, cfg("[[hooks]]", 'command = "/Users/jdoe-example/bin/hook"', 'model = "gpt-5.6-terra"'))
    assert r.returncode == 0, r.stderr
    assert listed(r, "sections") == {"hooks"}
    assert_never_seen(r, "jdoe-example")


# The names of the keys that may stand in each allowed section, with the type each may have. In [features] any
# key matching ^[a-z][a-z0-9_]*$ passes when its value is a boolean. Every other key is dropped and only counted.
ALL_NAMED_KEYS = cfg(
    "[tui]",
    "raw_output_mode = false",
    "animations = false",
    "show_tooltips = false",
    'status_line = ["model-with-reasoning", "project-name"]',
    "terminal_title = []",
    "notifications = false",
    "status_line_use_colors = true",
    "",
    "[notice]",
    "hide_full_access_warning = true",
    "hide_rate_limit_model_nudge = true",
    "hide_gpt5_1_migration_prompt = true",
    "",
    "[features]",
    "memories = true",
    "js_repl = false",
    "brand_new_flag_2 = true",
    "",
    "[desktop]",
    "preventSleepWhileRunning = false",
    "keepRemoteControlAwakeWhilePluggedIn = true",
    'followUpQueueMode = "queue"',
    'dock-icon-preference = "codex-system"',
    'conversationDetailMode = "STEPS_COMMANDS"',
    "realtimeVoiceScreenContextEnabled = true",
)


def test_every_named_key_passes_with_its_type_and_a_features_flag_needs_no_name(tmp_path):
    r = run(tmp_path, ALL_NAMED_KEYS)
    assert r.returncode == 0, r.stderr
    assert r.stdout == ALL_NAMED_KEYS
    assert dropped_keys(r) == {}


def test_an_unknown_string_key_in_an_allowed_section_is_dropped_and_only_counted(tmp_path):
    r = run(
        tmp_path,
        cfg("[tui]", "animations = false", 'blue_widget_note = "plain text"', 'another_note = "more plain text"', "[notice]", 'nickname = "plain"'),
    )
    assert r.returncode == 0, r.stderr
    assert r.stdout == "[tui]\nanimations = false\n"
    assert dropped_keys(r) == {"tui": 2, "notice": 1}
    assert_never_seen(r, "blue_widget_note", "another_note", "nickname", "plain text")


def test_an_unknown_key_of_any_type_is_dropped(tmp_path):
    r = run(tmp_path, cfg("[tui]", "unknown_bool = true", "unknown_number = 3", 'unknown_list = ["a"]', "animations = false"))
    assert r.stdout == "[tui]\nanimations = false\n"
    assert dropped_keys(r) == {"tui": 3}
    assert_never_seen(r, "unknown_bool", "unknown_number", "unknown_list")


@pytest.mark.parametrize(
    "key",
    [
        pytest.param('"/Users/jdoe-example/work/blue-widget"', id="absolute-path"),
        pytest.param('"~/blue-widget"', id="home-path"),
        pytest.param('"C:\\\\Users\\\\jdoe-example"', id="windows-path"),
        pytest.param('"llm.internal.example.test"', id="host"),
        pytest.param('"10.20.30.40"', id="address"),
        pytest.param('"jdoe-example@example.test"', id="mail-address"),
        pytest.param('"https://llm.internal.example.test"', id="url"),
        pytest.param("jdoe-example", id="bare-private-name"),
    ],
)
@pytest.mark.parametrize("section", ["tui", "notice", "features", "desktop"])
def test_a_key_named_like_a_path_host_or_address_is_dropped_and_never_named(tmp_path, section, key):
    r = run(tmp_path, cfg(f"[{section}]", f"{key} = true"))
    assert r.returncode == 0, r.stderr
    assert r.stdout.strip() == ""
    assert dropped_keys(r) == {section: 1}
    assert_never_seen(r, *PRIVATE, "10.20.30.40", "Users", "~/")


@pytest.mark.parametrize(
    "line",
    [
        pytest.param('memories = "yes"', id="string"),
        pytest.param("memories = 1", id="number"),
        pytest.param('memories = ["a"]', id="list"),
        pytest.param('some_flag = "blue-widget"', id="new-key-with-a-string"),
        pytest.param("Some_Flag = true", id="upper-case-name"),
        pytest.param("some-flag = true", id="hyphen-in-name"),
        pytest.param("9lives = true", id="digit-first"),
        pytest.param('"some flag" = true', id="space-in-name"),
        pytest.param("_flag = true", id="underscore-first"),
        pytest.param("a" * 65 + " = true", id="name-over-64"),
    ],
)
def test_a_features_key_passes_only_as_a_plain_lowercase_name_with_a_boolean(tmp_path, line):
    r = run(tmp_path, cfg("[features]", line, "js_repl = false"))
    assert r.returncode == 0, r.stderr
    assert r.stdout == "[features]\njs_repl = false\n"
    assert dropped_keys(r) == {"features": 1}
    assert_never_seen(r, "blue-widget", "some_flag", "Some_Flag", "memories")


@pytest.mark.parametrize(
    "section,line",
    [
        pytest.param("notice", "animations = false", id="tui-key-in-notice"),
        pytest.param("desktop", "animations = false", id="tui-key-in-desktop"),
        pytest.param("tui", 'followUpQueueMode = "queue"', id="desktop-key-in-tui"),
        pytest.param("features", 'followUpQueueMode = "queue"', id="desktop-key-in-features"),
    ],
)
def test_a_key_that_is_named_for_another_section_is_dropped(tmp_path, section, line):
    r = run(tmp_path, cfg(f"[{section}]", line))
    assert r.stdout.strip() == ""
    assert dropped_keys(r) == {section: 1}


def test_the_dropped_keys_line_gives_the_section_and_a_number_only(tmp_path):
    r = run(tmp_path, cfg("[tui]", 'a_note = "x"', 'b_note = "y"', "[desktop]", 'c_note = "z"', "followUpQueueMode = true"))
    lines = [ln for ln in r.stderr.splitlines() if ln.startswith("  dropped keys")]
    # a key that is not on its section's list is only counted; a listed key with a bad value is named
    assert sorted(lines) == ["  dropped keys in [desktop]: 1", "  dropped keys in [tui]: 2"]
    assert listed(r, "values") == {"desktop.followUpQueueMode"}
    assert_never_seen(r, "a_note", "b_note", "c_note")


# Free text cannot be made safe by a pattern, so the VALUES of every string key are allow-listed, as the key names are.
# Each case puts one bad value (a host, an account name, an @ or : alone, a short token text, an sk- key) into a key.
STRING_KEYS = [
    pytest.param(None, "model", id="model"),
    pytest.param(None, "personality", id="personality"),
    pytest.param(None, "model_reasoning_effort", id="effort"),
    pytest.param(None, "model_verbosity", id="verbosity"),
    pytest.param(None, "model_reasoning_summary", id="summary"),
    pytest.param(None, "approvals_reviewer", id="reviewer"),
    pytest.param(None, "plan_mode_reasoning_effort", id="plan-effort"),
    pytest.param("desktop", "followUpQueueMode", id="queue-mode"),
    pytest.param("desktop", "dock-icon-preference", id="dock-icon"),
    pytest.param("desktop", "conversationDetailMode", id="detail-mode"),
]
LIST_KEYS = [
    pytest.param(None, "project_doc_fallback_filenames", "CLAUDE.md", id="filenames"),
    pytest.param("tui", "status_line", "model-with-reasoning", id="status-line"),
    pytest.param("tui", "terminal_title", "project-name", id="terminal-title"),
    pytest.param("tui", "notifications", "agent-turn-complete", id="notifications"),
]
BAD_VALUES = [
    pytest.param("gateway.internal", id="host-with-one-dot"),
    pytest.param("llm.internal.example.test", id="host"),
    pytest.param("ip-10-20-30-40", id="ip-name"),
    pytest.param("jdoe-example", id="account-name"),
    pytest.param("a@b", id="at-sign"),
    pytest.param("a:b", id="colon"),
    pytest.param("token Zx81kQpL02mNv7", id="short-token-text"),
    pytest.param("sk-abcdefghijkl", id="sk-key-of-12-characters"),
]
SENTINEL = "check_for_update_on_startup = false"


def one_key(section, key, value_toml):
    # the sentinel stands first, so a dropped value leaves a known output
    if section is None:
        return cfg(SENTINEL, f"{key} = {value_toml}")
    return cfg(SENTINEL, f"[{section}]", f"{key} = {value_toml}")


def full_name(section, key):
    return key if section is None else f"{section}.{key}"


@pytest.mark.parametrize("bad", BAD_VALUES)
@pytest.mark.parametrize("section,key", STRING_KEYS)
def test_a_string_outside_its_set_is_dropped_and_its_key_named(tmp_path, section, key, bad):
    r = run(tmp_path, one_key(section, key, f'"{bad}"'))
    assert r.returncode == 0, r.stderr
    assert r.stdout == SENTINEL + "\n"
    assert listed(r, "values") == {full_name(section, key)}
    assert_never_seen(r, bad)


@pytest.mark.parametrize("bad", BAD_VALUES)
@pytest.mark.parametrize("section,key,good", LIST_KEYS)
def test_a_list_item_outside_its_set_drops_the_list_and_names_its_key(tmp_path, section, key, good, bad):
    r = run(tmp_path, one_key(section, key, f'["{good}", "{bad}"]'))
    assert r.returncode == 0, r.stderr
    assert r.stdout == SENTINEL + "\n"
    assert listed(r, "values") == {full_name(section, key)}
    assert_never_seen(r, bad)


def test_a_model_name_must_be_a_known_name_exactly(tmp_path):
    for bad in ["gpt-5.6-terra-jdoe-example", "gpt-5.6-terrax", "xgpt-5.6-terra", "GPT-5.6-TERRA", "gpt-5.6-terra ", "gpt-test-1"]:
        r = run(tmp_path, one_key(None, "model", f'"{bad}"'))
        assert r.stdout == SENTINEL + "\n", bad
        assert listed(r, "values") == {"model"}, bad
        assert_never_seen(r, bad.strip())


# every key of the top level with a value from its set, so that a set that loses a baseline value turns a test red
TOP_VALUES = cfg(
    'project_doc_fallback_filenames = ["CLAUDE.md", "AGENTS.md", "AGENTS.override.md", "CLAUDE.local.md", "GEMINI.md", "TEAM_GUIDE.md", ".agents.md"]',
    "project_doc_max_bytes = 2147483648",
    'model = "gpt-5.6-terra"',
    'model_reasoning_effort = "xhigh"',
    'model_verbosity = "medium"',
    'model_reasoning_summary = "concise"',
    "hide_agent_reasoning = false",
    'personality = "friendly"',
    'approvals_reviewer = "auto_review"',
    'plan_mode_reasoning_effort = "high"',
    "check_for_update_on_startup = true",
)


def test_every_top_level_key_passes_with_a_value_from_its_set(tmp_path):
    r = run(tmp_path, TOP_VALUES)
    assert r.returncode == 0, r.stderr
    assert r.stdout == TOP_VALUES
    assert listed(r, "values") == set()


def test_a_list_may_hold_32_items_and_not_33(tmp_path):
    ok = run(tmp_path, one_key("tui", "status_line", "[" + ", ".join(['"model-with-reasoning"'] * 32) + "]"))
    assert listed(ok, "values") == set()
    too_long = run(tmp_path, one_key("tui", "status_line", "[" + ", ".join(['"model-with-reasoning"'] * 33) + "]"))
    assert listed(too_long, "values") == {"tui.status_line"}


def test_a_table_whose_keys_are_items_of_the_set_is_not_a_list(tmp_path):
    # iterating a table gives its keys, which could be items of the set
    for section, key, item in [("tui", "status_line", "model-with-reasoning"), (None, "project_doc_fallback_filenames", "CLAUDE.md")]:
        r = run(tmp_path, one_key(section, key, f'{{ "{item}" = 1 }}'))
        assert r.stdout == SENTINEL + "\n", key
        assert listed(r, "values") == {full_name(section, key)}, key


def test_a_number_may_be_2_to_the_31_and_not_more(tmp_path):
    assert listed(run(tmp_path, cfg("project_doc_max_bytes = 2147483648")), "values") == set()
    assert listed(run(tmp_path, cfg("project_doc_max_bytes = 2147483649")), "values") == {"project_doc_max_bytes"}
    assert listed(run(tmp_path, cfg("project_doc_max_bytes = -2147483649")), "values") == {"project_doc_max_bytes"}


# A feature name is free text as well: besides the plain-name pattern it must not name a credential or look like a token.
CREDENTIAL_FLAGS = [
    "api_key", "apikey", "my_api_key_flag", "secret", "secret_mode", "password", "passwd", "bearer", "bearer_mode",
    "authorization", "authorization_mode", "credential", "credentials", "private_key", "privatekey", "env_key", "token",
    "token_mode", "used_tokens",
]  # fmt: skip
TOKEN_FLAGS = [
    "gho_" + "a1b2c3d4e5f6" * 3,
    "ghp_" + "a1b2c3d4e5f6" * 3,
    "ghu_" + "a1b2c3d4e5f6" * 3,
    "ghs_" + "a1b2c3d4e5f6" * 3,
    "ghr_" + "a1b2c3d4e5f6" * 3,
    "github_pat_" + "a1b2c3d4e5f6" * 3,
    "glpat_" + "a1b2c3d4e5f6" * 3,
    "a1" * 12,
    "a" * 24,
    "a" * 64,
]
# A tail under 24 characters is caught by the prefix rule alone (the 24-character rule cannot see it), so deleting a prefix turns one of these red.
SHORT_TOKEN_FLAGS = [prefix + "_a1b2c3d4e5f6" for prefix in ("ghp", "gho", "ghu", "ghs", "ghr", "github_pat", "glpat")]


@pytest.mark.parametrize("name", CREDENTIAL_FLAGS + TOKEN_FLAGS + SHORT_TOKEN_FLAGS, ids=lambda n: n if len(n) < 20 else n[:14] + "..")
def test_a_feature_name_that_names_a_credential_or_looks_like_a_token_is_dropped(tmp_path, name):
    r = run(tmp_path, cfg("[features]", f"{name} = true", "js_repl = false"))
    assert r.returncode == 0, r.stderr
    assert r.stdout == "[features]\njs_repl = false\n"
    assert dropped_keys(r) == {"features": 1}
    assert_never_seen(r, name)


@pytest.mark.parametrize("name", ["monkey_mode", "pass_through", "author_info", "ghost_mode", "high_throughput_mode", "a" * 23, "a1" * 11 + "b"])
def test_a_feature_name_close_to_those_rules_still_passes(tmp_path, name):
    r = run(tmp_path, cfg("[features]", f"{name} = true"))
    assert r.stdout == f"[features]\n{name} = true\n"
    assert dropped_keys(r) == {}


def test_unknown_top_level_keys_are_counted_and_never_named(tmp_path):
    r = run(
        tmp_path,
        cfg('model = "gpt-5.6-terra"', 'notify = ["/Applications/Example.app/bin"]', 'blue_widget_setting = "x"', "jdoe_example_flag = true", 'sandbox_mode = "x"'),
    )
    assert r.returncode == 0, r.stderr
    assert r.stdout == 'model = "gpt-5.6-terra"\n'
    assert "  dropped top-level keys: 4" in r.stderr.splitlines()
    assert_never_seen(r, "notify", "blue_widget_setting", "jdoe_example_flag", "sandbox_mode", "Example.app")


def test_an_unknown_section_is_counted_and_a_known_one_is_named(tmp_path):
    r = run(
        tmp_path,
        cfg(
            "[blue_widget_client]", "a = 1",
            '["/Users/jdoe-example/work"]', "b = 2",
            "[jdoe-example]", "c = 3",
            "[projects.x]", "d = 4",
            "[mcp_servers.example]", "e = 5",
        ),
    )  # fmt: skip
    assert r.returncode == 0, r.stderr
    assert listed(r, "sections") == {"mcp_servers", "projects"}
    assert "  dropped sections not named: 3" in r.stderr.splitlines()
    assert_never_seen(r, "blue_widget_client", "jdoe-example", "Users")


def test_no_line_is_printed_for_a_count_that_is_zero(tmp_path):
    r = run(tmp_path, cfg('model = "gpt-5.6-terra"'))
    assert "not named" not in r.stderr and "top-level keys" not in r.stderr


def test_a_section_with_nothing_left_is_not_written(tmp_path):
    r = run(tmp_path, cfg("[tui]", 'status_line = ["/Users/jdoe-example/x"]', "[features]", "memories = true"))
    assert r.stdout == "[features]\nmemories = true\n"


def test_out_writes_the_file_and_replaces_what_was_there(tmp_path):
    out = tmp_path / "baseline.toml"
    out.write_text("PREVIOUS\n")
    r = run(tmp_path, CLEAN, "--out", str(out))
    assert r.returncode == 0, r.stderr
    assert r.stdout == ""
    assert out.read_text() == CLEAN
    assert "wrote" in r.stderr


def test_an_empty_config_gives_an_empty_output(tmp_path):
    r = run(tmp_path, "")
    assert r.returncode == 0, r.stderr
    assert r.stdout.strip() == ""


def test_the_self_check_passes():
    r = subprocess.run(["bash", str(SCRIPT), "--self-check"], capture_output=True, text=True, timeout=120)
    assert r.returncode == 0, r.stdout + r.stderr
    assert "self-check OK" in r.stdout

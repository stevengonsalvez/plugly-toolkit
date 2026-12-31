#!/usr/bin/env bash
# Print the SHAREABLE slice of a codex config.toml (default ~/.codex/config.toml):
# the hand-authored preferences only, written fresh from checked values.
#
# Why this exists: ~/.codex/config.toml is 99% runtime accretion. Codex appends a
# [projects."<abs path>"] block every time you trust a directory (including temp
# worktrees), plus hook state, plugin/marketplace install state, and MCP servers
# injected by the ChatGPT desktop app with absolute /Applications paths. None of
# that is portable, and the repo is PUBLIC — so sync repo-ward through this
# filter, never by copying the whole file.
#
# How it works: the file is read by a real TOML parser (python3 tomllib), never
# sliced as text. A trailing comment, a double key, a multiline string, a quoted
# or escaped key all mean what the TOML spec says they mean, so none of them can
# step around the filter. Only the allowed top-level keys and sections are taken;
# each value is checked (see render() below) and the result is written fresh,
# with no comment from the source. A key inside an allowed section must also be
# on the named list for that section. Anything that fails is dropped: a top-level
# key is named on stderr by its KEY, a key inside a section is only counted, and
# a value is never printed.
#
# Fail closed: no python3 with tomllib on the host (Python 3.11 or newer), a file
# that does not parse, or a double key => REFUSING, exit 2, and the --out file is
# left as it was. The refusal names a line number only, never the text.
#
# No allowed key holds a path (the filenames in project_doc_fallback_filenames
# have no directory part), so a path is never exported and $HOME is no longer
# rewritten: a value with a path in it is dropped like any other failing value.
#
# ALLOW-LIST, not deny-list: a section nobody has vetted (say [model_providers]
# with an internal base_url, or [sandbox_workspace_write] with client paths) must
# never reach a public repo just because it postdates this script. Unknown
# sections are dropped and NAMED on stderr so a genuinely shareable new
# preference gets noticed and added here deliberately.
#
# Usage:
#   codex-config-shareable.sh --out baselines/codex/config.toml [path/to/config.toml]
#   codex-config-shareable.sh --self-check
#
# Use --out, never `> file`: the shell truncates a redirect target before this
# script runs, so a fail-closed refusal would leave the baseline empty. --out
# writes a temp file and moves it into place only on success.
set -euo pipefail

# The first python on PATH that has tomllib (3.11 or newer); the system python3 on an older host does not.
find_python() {
    local p
    for p in python3 python3.14 python3.13 python3.12 python3.11; do
        if command -v "$p" >/dev/null 2>&1 && "$p" -I -c 'import tomllib' >/dev/null 2>&1; then
            printf '%s\n' "$p"
            return 0
        fi
    done
    return 1
}

# Print the shareable slice of the config at $1 on stdout; the dropped names go to stderr.
shareable() {
    local py
    py="$(find_python)" || {
        echo "REFUSING: no python3 with tomllib (Python 3.11 or newer) on this host, so the config was not filtered" >&2
        return 2
    }
    "$py" -I - "$1" <<'PYEOF'
import math
import re
import sys
import tomllib

# Sections safe to publish, each with the NAMES of the keys that may stand in it and the type(s) each may have.
# A key name can itself hold a path, a host or an address, so a key passes only when its name is on the list for
# its section and its value has the expected type. Add deliberately, after checking the key holds no endpoint,
# path, credential or machine identifier.
ALLOW_SECTIONS = {
    "tui": {
        "raw_output_mode": ("bool",),
        "animations": ("bool",),
        "show_tooltips": ("bool",),
        "status_line": ("strings",),
        "terminal_title": ("strings",),
        "notifications": ("bool", "strings"),
        "status_line_use_colors": ("bool",),
    },
    "notice": {
        "hide_full_access_warning": ("bool",),
        "hide_rate_limit_model_nudge": ("bool",),
        "hide_gpt5_1_migration_prompt": ("bool",),
    },
    # Feature flags are many and new ones appear often: any plain lowercase name passes, but only as a boolean.
    "features": None,
    "desktop": {
        "preventSleepWhileRunning": ("bool",),
        "keepRemoteControlAwakeWhilePluggedIn": ("bool",),
        "followUpQueueMode": ("str",),
        "dock-icon-preference": ("str",),
        "conversationDetailMode": ("str",),
        "realtimeVoiceScreenContextEnabled": ("bool",),
    },
}
FEATURE_FLAG = re.compile(r"[a-z][a-z0-9_]{0,63}")
# Top-level keys safe to publish, with the one type each may have.
ALLOW_TOP = {
    "project_doc_fallback_filenames": "strings",
    "project_doc_max_bytes": "int",
    "model": "str",
    "model_reasoning_effort": "str",
    "model_verbosity": "str",
    "model_reasoning_summary": "str",
    "hide_agent_reasoning": "bool",
    "personality": "str",
    "approvals_reviewer": "str",
    "plan_mode_reasoning_effort": "str",
    "check_for_update_on_startup": "bool",
}

# A string passes only when it is short, one line, plain ASCII, and has no path (/ \ ~), URL, @ or secret-looking text.
PLAIN = re.compile(r"[A-Za-z0-9 ._-]{1,64}")
CREDENTIAL_WORDS = r"api[ _-]?key|secret|passw|bearer|authoriz|credential|private[ _-]?key"
SECRET_SHAPES = (
    r"(?<![A-Za-z0-9])(?:sk|pk|rk)-[A-Za-z0-9_-]{8,}"
    r"|(?<![A-Za-z0-9])(?:gh[pousr]|github_pat|glpat|xox[abprs])[_-][A-Za-z0-9_-]{8,}"
    r"|AKIA[0-9A-Z]{12,}|AIza[0-9A-Za-z_-]{20,}|eyJ[A-Za-z0-9_-]{10,}"
    r"|[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}"
)
SECRET_TEXT = re.compile(CREDENTIAL_WORDS + r"|[A-Za-z0-9]{24,}|" + SECRET_SHAPES, re.I)
HOST_OR_ADDRESS = re.compile(r"(?:[A-Za-z0-9-]+\.){2,}[A-Za-z]{2,}|\d{1,3}(?:\.\d{1,3}){3}")
# A feature flag name must not be a credential name either, so the output guard below can never fire.
CREDENTIAL_KEY = re.compile(CREDENTIAL_WORDS + r"|env_key|token", re.I)
# A table name as it may be named on stderr: a plain name, never a path or a secret-shaped string.
BARE_KEY = re.compile(r"[A-Za-z0-9_-]{1,64}")
KEY_SHAPES = re.compile(SECRET_SHAPES, re.I)


def plain_string(s):
    return (
        PLAIN.fullmatch(s) is not None
        and re.search(r"[A-Za-z0-9]", s) is not None
        and SECRET_TEXT.search(s) is None
        and HOST_OR_ADDRESS.search(s) is None
    )


def render(v, kind=None):
    """TOML text for a value that passes its check, or None. kind: the one type a top-level key may have."""
    if isinstance(v, bool):
        return ("true" if v else "false") if kind in (None, "bool") else None
    if isinstance(v, int):
        return str(v) if kind in (None, "int") and abs(v) <= 2**31 else None
    if isinstance(v, float):
        return repr(v) if kind is None and math.isfinite(v) else None
    if isinstance(v, str):
        # plain_string() leaves no quote, backslash or control character, so no escaping is needed
        return '"%s"' % v if kind in (None, "str") and plain_string(v) else None
    if isinstance(v, list) and kind in (None, "strings") and len(v) <= 32 and not any(isinstance(x, list) for x in v):
        items = [render(x, "str" if kind == "strings" else None) for x in v]
        if all(i is not None for i in items):
            return "[" + ", ".join(items) + "]"
    return None


def is_table(v):
    return isinstance(v, dict) or (isinstance(v, list) and len(v) > 0 and all(isinstance(x, dict) for x in v))


def label(key):
    """A top-level table name as it may be named on stderr."""
    return key if BARE_KEY.fullmatch(key) and KEY_SHAPES.search(key) is None else "(unnamed)"


def refuse(why):
    sys.stderr.write("REFUSING: %s; nothing was exported\n" % why)
    sys.exit(2)


try:
    with open(sys.argv[1], "rb") as handle:
        data = tomllib.load(handle)
except tomllib.TOMLDecodeError as err:
    # tomllib's message can quote a table name, so only the position is passed on
    at = re.search(r"\(at line (\d+)", str(err))
    refuse("the config does not parse as TOML" + (" (line %s)" % at.group(1) if at else ""))
except UnicodeDecodeError:
    refuse("the config is not valid UTF-8")
except (OSError, ValueError, RecursionError):
    refuse("the config could not be read")

top = []
sections = []
dropped_values = []
dropped_keys = {}
dropped_sections = set()
for key, value in data.items():
    if key in ALLOW_TOP:
        text = render(value, ALLOW_TOP[key])
        if text is None:
            dropped_values.append(key)
        else:
            top.append("%s = %s" % (key, text))
    elif key in ALLOW_SECTIONS:
        if not isinstance(value, dict):
            dropped_values.append(key)
            continue
        lines = []
        for name, item in value.items():
            text = None
            if ALLOW_SECTIONS[key] is None:
                if FEATURE_FLAG.fullmatch(name) and CREDENTIAL_KEY.search(name) is None:
                    text = render(item, "bool")
            else:
                for kind in ALLOW_SECTIONS[key].get(name, ()):
                    text = render(item, kind)
                    if text is not None:
                        break
            if text is None:
                # only the number is reported: the name of a key outside the list can hold a path, a host or an address
                dropped_keys[key] = dropped_keys.get(key, 0) + 1
            else:
                lines.append("%s = %s" % (name, text))
        if lines:
            sections.append("[%s]\n%s" % (key, "\n".join(lines)))
    elif is_table(value):
        dropped_sections.add(label(key))

blocks = ["\n".join(top)] if top else []
blocks.extend(sections)
sys.stdout.write("\n\n".join(blocks) + ("\n" if blocks else ""))
# Name what was dropped so a silent over-filter, or a new shareable preference sitting in an un-vetted section, is visible.
sys.stderr.write("  dropped sections: %s\n" % ", ".join(sorted(dropped_sections)))
if dropped_values:
    sys.stderr.write("  dropped values: %s\n" % ", ".join(dropped_values))
for section, count in dropped_keys.items():
    sys.stderr.write("  dropped keys in [%s]: %d\n" % (section, count))
PYEOF
}

if [ "${1:-}" = "--self-check" ]; then
    fixture="$(mktemp)"; out="$(mktemp)"; trap 'rm -f "$fixture" "$out"' EXIT
    cat > "$fixture" <<'EOF'
model = "gpt-5.6-terra" # a trailing note
model_verbosity = "low"
model_reasoning_summary = "none"
hide_agent_reasoning = true
check_for_update_on_startup = false
notify = ["/Applications/Some.app/bin", "turn-ended"]

# explains the next section
[tui]
animations = false
show_tooltips = false
status_line = []
terminal_title = []
notifications = false

# work laptop only: acme client sandbox
[projects."/Users/x/work/acme"]
trust_level = "trusted"
model_verbosity = "high"

[model_providers.acme]
base_url = "https://llm.internal.acme.example/v1"
env_key = "ACME_LLM_KEY"
EOF
    want=$'model = "gpt-5.6-terra"\nmodel_verbosity = "low"\nmodel_reasoning_summary = "none"\nhide_agent_reasoning = true\ncheck_for_update_on_startup = false\n\n[tui]\nanimations = false\nshow_tooltips = false\nstatus_line = []\nterminal_title = []\nnotifications = false'
    got="$(shareable "$fixture" 2>/dev/null)" || { echo "self-check FAILED: the filter refused its own fixture"; exit 1; }
    [ "$got" = "$want" ] || { echo "self-check FAILED: the slice is not the expected one"; exit 1; }
    # Dropped sections, their keys, every comment, and any un-vetted section.
    for forbidden in 'projects' 'trust_level' 'model_verbosity = "high"' 'notify' 'acme' 'model_providers' 'base_url' 'env_key' '#' 'trailing'; do
        grep -qF -- "$forbidden" <<<"$got" && { echo "self-check FAILED: leaked $forbidden"; exit 1; }
    done
    # The update-check key leaves only as the canonical boolean line, whatever its spelling, and never a value, comment or multiline string.
    update_key_case() {
        printf '%s\n' "$1" > "$fixture"
        gotkey="$(shareable "$fixture" 2>/dev/null)" || { echo "self-check FAILED: the filter refused: $3"; exit 1; }
        [ "$gotkey" = "$2" ] || { echo "self-check FAILED: update-check key case not exported as expected: $3"; exit 1; }
    }
    canon_false='check_for_update_on_startup = false'; canon_true='check_for_update_on_startup = true'
    update_key_case 'check_for_update_on_startup = "private text acme"' '' string-value
    update_key_case 'check_for_update_on_startup = false # private note acme' "$canon_false" comment
    update_key_case 'check_for_update_on_startup = true # private note acme' "$canon_true" comment-true
    update_key_case 'check_for_update_on_startup = false #= true' "$canon_false" comment-with-true
    update_key_case '  check_for_update_on_startup = true' "$canon_true" indented
    update_key_case $'\tcheck_for_update_on_startup=false' "$canon_false" tab-indented
    update_key_case '"check_for_update_on_startup" = true' "$canon_true" double-quoted-key
    update_key_case "'check_for_update_on_startup' = false # x" "$canon_false" single-quoted-key
    update_key_case '"check\u005ffor_update_on_startup" = true' "$canon_true" escaped-key
    update_key_case $'check_for_update_on_startup = """\nprivate text acme\nmodel = "leaked"\n"""' '' multiline-basic
    update_key_case $'check_for_update_on_startup = \'\'\'\nprivate text acme\n[tui]\n\'\'\' # acme' '' multiline-literal
    update_key_case $'check_for_update_on_startup = """one line private acme"""\nmodel = "gpt-5.6-terra"' 'model = "gpt-5.6-terra"' multiline-closed-same-line
    update_key_case $'check_for_update_on_startup = """\nprivate \\"""\nmodel = "leak"\n"""' '' multiline-escaped-delimiter
    update_key_case $'check_for_update_on_startup = """x \\"""\nmodel = "leak"\n"""' '' multiline-escaped-delimiter-on-opener
    update_key_case $'check_for_update_on_startup = """\na ""\\"" b\nmodel = "leak"\n"""' '' multiline-escaped-quote-between-quotes
    update_key_case $'check_for_update_on_startup = """a ""\\"" b\nmodel = "leak"\n"""' '' multiline-escaped-quote-between-quotes-on-opener
    # A section-looking line inside a dropped multiline string turns nothing on, and the key after the closing delimiter is still read.
    update_key_case $'notify = """\n[tui]\nleaked = "x"\n"""\nmodel = "gpt-5.6-terra"' 'model = "gpt-5.6-terra"' section-inside-a-dropped-string

    # A double key is a refusal that must NOT truncate an existing --out target, and must not echo a value.
    printf 'model = "first-private-value"\nmodel = "second-private-value"\n' > "$fixture"
    printf 'PRE-EXISTING\n' > "$out"
    if err="$("$0" --out "$out" "$fixture" 2>&1)"; then
        echo "self-check FAILED: a double key did not refuse"; exit 1
    fi
    grep -qF 'PRE-EXISTING' "$out" || { echo "self-check FAILED: --out target was clobbered on refusal"; exit 1; }
    grep -qF 'private-value' <<<"$err" && { echo "self-check FAILED: refusal echoed a value"; exit 1; }

    # A secret-looking value inside an allowed section is dropped, and neither the file nor stderr carries it.
    printf '[tui]\napi_key = "sk-livesecretvalue0123456789"\nanimations = false\n' > "$fixture"
    "$0" --out "$out" "$fixture" 2>"$fixture.err" || { echo "self-check FAILED: a dropped value made the run fail"; rm -f "$fixture.err"; exit 1; }
    [ "$(cat "$out")" = $'[tui]\nanimations = false' ] || { echo "self-check FAILED: the secret case was not exported as expected"; rm -f "$fixture.err"; exit 1; }
    grep -qF 'livesecretvalue' "$out" "$fixture.err" && { echo "self-check FAILED: a secret was printed"; rm -f "$fixture.err"; exit 1; }
    rm -f "$fixture.err"
    echo "self-check OK"
    exit 0
fi

OUT_FILE=""
if [ "${1:-}" = "--out" ]; then
    [ $# -ge 2 ] || { echo "--out needs a path" >&2; exit 1; }
    OUT_FILE="$2"; shift 2
fi

SRC="${1:-$HOME/.codex/config.toml}"
[ -f "$SRC" ] || { echo "no config.toml at $SRC" >&2; exit 1; }

# A refusal here has already said why on stderr; the --out file is not touched.
OUT="$(shareable "$SRC")" || exit $?

# Belt and braces on top of the checks. Report LOCATIONS ONLY: printing the
# matched line would put the secret in the session transcript and CI logs, which
# is the same exposure this guard exists to prevent.
if hits="$(grep -niE '(api[_-]?key|secret|password|bearer|authorization|env_key|[[:alnum:]_-]*token[[:alnum:]_-]*)[[:space:]]*=|sk-[A-Za-z0-9]{16,}|ghp_[A-Za-z0-9]{16,}' <<<"$OUT" | cut -d: -f1 | tr '\n' ',' | sed 's/,$//; s/,/, /g')" && [ -n "$hits" ]; then
    echo "REFUSING: credential-shaped value survived the checks at output line(s): $hits" >&2
    echo "          (value not printed on purpose); scrub it, or narrow the allow-list" >&2
    exit 2
fi

if [ -n "$OUT_FILE" ]; then
    tmp="$(mktemp)"
    printf '%s\n' "$OUT" > "$tmp"
    mv "$tmp" "$OUT_FILE"
    echo "  wrote $OUT_FILE" >&2
else
    printf '%s\n' "$OUT"
fi

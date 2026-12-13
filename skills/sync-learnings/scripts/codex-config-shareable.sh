#!/usr/bin/env bash
# Print the SHAREABLE slice of a codex config.toml (default ~/.codex/config.toml)
# — the hand-authored preferences only, with $HOME reverse-interpolated.
#
# Why this exists: ~/.codex/config.toml is 99% runtime accretion. Codex appends a
# [projects."<abs path>"] block every time you trust a directory (including temp
# worktrees), plus hook state, plugin/marketplace install state, and MCP servers
# injected by the ChatGPT desktop app with absolute /Applications paths. None of
# that is portable, and the repo is PUBLIC — so sync repo-ward through this
# filter, never by copying the whole file.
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

# Sections safe to publish. Add deliberately, after checking the section holds no
# endpoint, path, credential or machine identifier.
ALLOW_SECTIONS='^[[](tui|notice|features|desktop)[]]$'
# Top-level (pre-first-section) keys safe to publish.
ALLOW_TOPLEVEL='^(project_doc_fallback_filenames|project_doc_max_bytes|model|model_reasoning_effort|model_verbosity|model_reasoning_summary|hide_agent_reasoning|personality|approvals_reviewer|plan_mode_reasoning_effort)[[:space:]]*='

# The update-check key may be written bare, indented, or with a quoted key (all valid TOML).
UPDATE_KEY_RE="^[[:space:]]*(check_for_update_on_startup|\"check_for_update_on_startup\"|'check_for_update_on_startup')[[:space:]]*="

shareable() {
    # Comments/blank lines are buffered and emitted only when what FOLLOWS them
    # is kept — a comment annotating a dropped [projects."/work/acme"] block is
    # itself machine-private and must not survive its section.
    awk -v allow="$ALLOW_SECTIONS" -v allowtop="$ALLOW_TOPLEVEL" -v keyre="$UPDATE_KEY_RE" -v dq3='"""' -v sq3="'''" '
        function flush(  i) { for (i = 1; i <= nbuf; i++) print buf[i]; nbuf = 0 }
        # In a basic multiline string a backslash-escaped quote or backslash must not count as a delimiter.
        function unesc(s) { gsub(/\\\\/, "x", s); gsub(/\\"/, "x", s); return s }
        # Inside a dropped multiline string value: drop every line up to and including the closing delimiter.
        skip != "" { if (index((skip == dq3) ? unesc($0) : $0, skip) > 0) skip = ""; next }
        /^[[:space:]]*(#|$)/ { buf[++nbuf] = $0; next }
        /^\[/ {
            insection = 1
            keep = ($0 ~ allow)
            if (keep) { flush(); print } else { nbuf = 0 }
            next
        }
        {
            # A key line: kept only in the top-level block, and only if allowed.
            # check_for_update_on_startup is re-emitted as a bare boolean so a string value or trailing comment cannot carry private text.
            if (insection == 0 && $0 ~ keyre) {
                rest = $0; sub(keyre, "", rest)
                if (rest ~ /^[[:space:]]*(true|false)[[:space:]]*(#.*)?$/) {
                    flush(); print "check_for_update_on_startup = " ((rest ~ /^[[:space:]]*true/) ? "true" : "false")
                } else {
                    nbuf = 0
                    d = (rest ~ ("^[[:space:]]*" dq3)) ? dq3 : ((rest ~ ("^[[:space:]]*" sq3)) ? sq3 : "")
                    if (d != "") { sub("^[[:space:]]*" d, "", rest); if (index((d == dq3) ? unesc(rest) : rest, d) == 0) skip = d }
                }
            }
            else if (keep == 0 && insection == 0 && $0 ~ allowtop) { flush(); print }
            else if (keep == 1) { flush(); print }
            else nbuf = 0
        }
        /^\[/ { insection = 1 }
    ' "$1" | sed "s|$HOME|\$HOME|g" | cat -s
}

# Section/top-level names that were dropped, deduped, with any path or quoted
# argument stripped — a bare name is safe to print, `[projects."/work/acme"]` is not.
dropped_names() {
    awk -v allow="$ALLOW_SECTIONS" '
        /^\[/ && $0 !~ allow {
            name = $0
            sub(/^\[/, "", name); sub(/[].].*$/, "", name); gsub(/"/, "", name)
            if (!(name in seen)) { seen[name] = 1; print name }
        }
    ' "$1" | sort | tr '\n' ',' | sed 's/,$//; s/,/, /g'
}

if [ "${1:-}" = "--self-check" ]; then
    fixture="$(mktemp)"; out="$(mktemp)"; trap 'rm -f "$fixture" "$out"' EXIT
    cat > "$fixture" <<'EOF'
model = "gpt-5.6-terra"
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
    got="$(shareable "$fixture")"
    for expected in 'model = "gpt-5.6-terra"' 'model_verbosity = "low"' 'model_reasoning_summary = "none"' 'hide_agent_reasoning = true' 'check_for_update_on_startup = false' '[tui]' 'notifications = false' '# explains the next section'; do
        grep -qxF -- "$expected" <<<"$got" || { echo "self-check FAILED: missing $expected"; exit 1; }
    done
    # The update-check key leaves only as the canonical boolean line, whatever its spelling, and never a value, comment or multiline string.
    update_key_case() {
        printf '%s\n' "$1" > "$fixture"
        gotkey="$(shareable "$fixture")"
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
    update_key_case $'check_for_update_on_startup = """\nprivate text acme\nmodel = "leaked"\n"""' '' multiline-basic
    update_key_case $'check_for_update_on_startup = \'\'\'\nprivate text acme\n[tui]\n\'\'\' # acme' '' multiline-literal
    update_key_case $'check_for_update_on_startup = """one line private acme"""\nmodel = "gpt-5.6-terra"' 'model = "gpt-5.6-terra"' multiline-closed-same-line
    update_key_case $'check_for_update_on_startup = """\nprivate \\"""\nmodel = "leak"\n"""' '' multiline-escaped-delimiter
    update_key_case $'check_for_update_on_startup = """x \\"""\nmodel = "leak"\n"""' '' multiline-escaped-delimiter-on-opener
    update_key_case $'check_for_update_on_startup = """\na ""\\"" b\nmodel = "leak"\n"""' '' multiline-escaped-quote-between-quotes
    update_key_case $'check_for_update_on_startup = """a ""\\"" b\nmodel = "leak"\n"""' '' multiline-escaped-quote-between-quotes-on-opener
    # Dropped sections, their keys, their comments, and any un-vetted section.
    for forbidden in 'projects' 'trust_level' 'model_verbosity = "high"' 'notify =' 'acme' 'model_providers' 'base_url' 'env_key'; do
        grep -qF -- "$forbidden" <<<"$got" && { echo "self-check FAILED: leaked $forbidden"; exit 1; }
    done

    # A refusal must NOT truncate an existing --out target, and must not echo the
    # value. The secret goes INSIDE an allowed section — a top-level one is
    # already dropped by the allow-list and would never reach the guard.
    printf '[tui]\napi_key = "sk-livesecretvalue0123456789"\n' > "$fixture"
    printf 'PRE-EXISTING\n' > "$out"
    if err="$("$0" --out "$out" "$fixture" 2>&1)"; then
        echo "self-check FAILED: credential fixture did not refuse"; exit 1
    fi
    grep -qF 'PRE-EXISTING' "$out" || { echo "self-check FAILED: --out target was clobbered on refusal"; exit 1; }
    grep -qF 'sk-livesecretvalue0123456789' <<<"$err" && { echo "self-check FAILED: refusal echoed the secret"; exit 1; }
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

OUT="$(shareable "$SRC")"

# Belt and braces on top of the allow-list. Report LOCATIONS ONLY: printing the
# matched line would put the secret in the session transcript and CI logs, which
# is the same exposure this guard exists to prevent.
if hits="$(grep -niE '(api[_-]?key|secret|password|bearer|authorization|env_key|[[:alnum:]_-]*token[[:alnum:]_-]*)[[:space:]]*=|sk-[A-Za-z0-9]{16,}|ghp_[A-Za-z0-9]{16,}' <<<"$OUT" | cut -d: -f1 | tr '\n' ',' | sed 's/,$//; s/,/, /g')" && [ -n "$hits" ]; then
    echo "REFUSING: credential-shaped value survived the allow-list at output line(s): $hits" >&2
    echo "          (value not printed on purpose) — scrub it, or narrow ALLOW_SECTIONS" >&2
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

# Name what was dropped so a silent over-filter — or a new shareable preference
# sitting in an un-vetted section — is visible instead of assumed.
echo "  dropped sections: $(dropped_names "$SRC")" >&2

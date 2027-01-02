#!/usr/bin/env bash
# cm-test: rm-cleanup (its EXIT trap rm -rf-s its own mktemp dir; CM_TEST_KEEP_TMP=1 keeps it)
# spawn-verify.sh test: fixture panes and a STUBBED plugly/ssh/HOME. Asserts that `check` exits 0
# only for a Claude pane showing the configured model (spawn.expected_model) at the configured effort (banner line or status line) and
# fails a plain shell prompt (even one that echoes the claude command line), "command not
# found", a different model or effort, and an empty pane; that --wait rides out a banner that
# arrives late; and that `resolve` returns an absolute path, skips a ~500 byte stub, and says
# what to do when there is no claude. Touches nothing outside a mktemp dir. No network.
#
#   scripts/test/spawn-verify.sh         # exit 0 when every case passes
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
SV="$HERE/../spawn-verify.sh"
SCRIPTS_DIR="$(dirname "$SV")"
ROOT="$(mktemp -d "${TMPDIR:-/tmp}/cm-spawn-verify.XXXXXX")" || { echo "cannot create a temp dir" >&2; exit 1; }
[ -n "$ROOT" ] && [ -d "$ROOT" ] || { echo "temp dir missing" >&2; exit 1; }
trap '[ "${CM_TEST_KEEP_TMP:-}" = 1 ] && echo "cm-test: CM_TEST_KEEP_TMP set, kept $ROOT" >&2 || rm -rf -- "${ROOT:?}"' EXIT
export CM_HOME="$ROOT/home"; mkdir -p "$CM_HOME"
# the expected model and effort come from config (spawn.*), not from the script
printf 'schema: concertmaster.config/v1\nspawn:\n  expected_model: sonnet-5.5\n  expected_effort: high\n' > "$ROOT/config.yaml"
export CM_CONFIG="$ROOT/config.yaml"

PASS=0; FAIL=0
check() { # check <label> <command...>: passes when the command succeeds
  local label="$1"; shift
  if "$@" >/dev/null 2>&1; then PASS=$((PASS + 1)); printf 'PASS %s\n' "$label"; else FAIL=$((FAIL + 1)); printf 'FAIL %s\n' "$label"; fi
}
rc() { "$@" >/dev/null 2>&1; echo $?; }

P="$ROOT/panes"; mkdir -p "$P"
cat > "$P/banner.txt" <<'E'
╭───────────────────────────────────────────────────╮
│ ✻ Welcome to Claude Code v2.1.310                 │
│   Sonnet 5.5 with high effort · Claude Max        │
╰───────────────────────────────────────────────────╯
 ? for shortcuts
E
cat > "$P/status.txt" <<'E'
❯
  sonnet-5.5 · eff high · 🟢 0/50 · ctx [█░░░░░] 31% · 5h [░░░░░░] 0% ↻ 20:00
E
cat > "$P/shell-echo.txt" <<'E'
claude@host-a ~/plugly/workspaces/acme-app/job-1 % claude --dangerously-skip-permissions --model claude-sonnet-5-5 --effort high
claude@host-a ~/plugly/workspaces/acme-app/job-1 %
E
cat > "$P/notfound.txt" <<'E'
claude@host-a ~/plugly/workspaces/acme-app/job-1 % claude --dangerously-skip-permissions --model claude-sonnet-5-5 --effort high
zsh: command not found: claude
claude@host-a ~/plugly/workspaces/acme-app/job-1 %
E
cat > "$P/brief-in-shell.txt" <<'E'
claude@host-a ~/x % claude --model claude-sonnet-5-5 --effort high
zsh: command not found: claude
claude@host-a ~/x % Read ~/state/briefs/w-1.md and start
zsh: command not found: Read
E
cat > "$P/opus.txt" <<'E'
│ ✻ Welcome to Claude Code v2.1.310                 │
│   Opus 4.7 with high effort · Claude Max          │
 ? for shortcuts
E
cat > "$P/sonnet-medium.txt" <<'E'
❯
  sonnet-5.5 · eff medium · 🟢 0/50 · ctx [█░░░░░] 31%
E
cat > "$P/sonnet-old.txt" <<'E'
│   Sonnet 4.6 with high effort · Claude Max
 ? for shortcuts
E
cat > "$P/loading.txt" <<'E'
 ✻ Welcome to Claude Code v2.1.310
 ? for shortcuts
E
: > "$P/empty.txt"

cat > "$P/crashed-banner.txt" <<'E'
│ ✻ Welcome to Claude Code v2.1.310                 │
│   Sonnet 5.5 with high effort · Claude Max        │
Error: Raw mode is not supported on the current process.stdin
❯
E
cat > "$P/exited-status.txt" <<'E'
  sonnet-5.5 · eff high · 🟢 0/50 · ctx [█░░░░░] 31%
TypeError: fetch failed
claude@host-a:~/x$
E
cat > "$P/terminated.txt" <<'E'
  sonnet-5.5 · eff high · 🟢 0/50 · ctx [█░░░░░] 31%
zsh: terminated  /home/user/.local/bin/claude
host-a%
E
cat > "$P/footer-busy.txt" <<'E'
  ⎿  Running tests
✻ Working… (12s · esc to interrupt)
  sonnet-5.5 · eff high · 🟢 0/50 · ctx [█░░░░░] 31% · $0.12
  ⏵⏵ bypass permissions on (shift+tab to cycle)
  ◯ general-purpose  Check why authentication expired, killed jobs exited
E
cat > "$P/footer-perm.txt" <<'E'
╭──────────────────────────────╮
│ >                            │
╰──────────────────────────────╯
  sonnet-5.5 · eff high · 🟢 0/50 · ctx [█░░░░░] 31%
  ⏵⏵ bypass permissions on (shift+tab to cycle)
E
cat > "$P/echo-dot.txt" <<'E'
claude@host-a ~/x % claude --model sonnet-5.5 --effort high
zsh: command not found: claude
claude@host-a ~/x %
E
cat > "$P/scrollback.txt" <<'E'
 ? for shortcuts
  sonnet-5.5 · eff high · 🟢 0/50 · ctx [█░░░░░] 31%
a
b
c
d
e
f
g
h
i
j
k
claude@host-a ~/x %
E
cat > "$P/opus-quoting-sonnet.txt" <<'E'
  the transcript quoted:   sonnet-5.5 · eff high · 🟢 0/50 · ctx [█░░░░░] 31%
  opus-5.5 · eff high · 🟢 0/50 · ctx [█░░░░░] 31%
  ⏵⏵ bypass permissions on (shift+tab to cycle)
E
cat > "$P/plan-mode.txt" <<'E'
  sonnet-5.5 · eff high · 🟢 0/50 · ctx [█░░░░░] 31%
  ⏸ plan mode on (shift+tab to cycle)
E
cat > "$P/dialog.txt" <<'E'
│   Sonnet 5.5 with high effort · Claude Max
Do you want to proceed?
  Enter to select · ↑/↓ to navigate · Esc to cancel
E
check "banner line 'Sonnet 5.5 with high effort': ok" test "$(rc "$SV" check --file "$P/banner.txt")" = 0
check "status line 'sonnet-5.5 · eff high': ok" test "$(rc "$SV" check --file "$P/status.txt")" = 0
check "plain shell echoing the claude command: not ok (exit 1)" test "$(rc "$SV" check --file "$P/shell-echo.txt")" = 1
check "shell echo: reason is shell-prompt" test "$("$SV" check --file "$P/shell-echo.txt" 2>&1)" = "verify: FAIL shell-prompt"
check "command not found: not ok, reason named" test "$("$SV" check --file "$P/notfound.txt" 2>&1)" = "verify: FAIL command-not-found"
check "brief typed into the shell: not ok" test "$(rc "$SV" check --file "$P/brief-in-shell.txt")" = 1
check "Opus banner: not ok, reason wrong-model" test "$("$SV" check --file "$P/opus.txt" 2>&1 | cut -c1-22)" = "verify: FAIL wrong-mod"
check "sonnet-5.5 at medium effort: not ok" test "$(rc "$SV" check --file "$P/sonnet-medium.txt")" = 1
check "Sonnet 4.6: not ok" test "$(rc "$SV" check --file "$P/sonnet-old.txt")" = 1
check "Claude still loading, model not shown: not ok, reason no-banner" test "$("$SV" check --file "$P/loading.txt" 2>&1)" = "verify: FAIL no-banner"
# check and read share one parser: a line naming two models is judged by its first, as read names it; no separator is read alike
cat > "$P/two-models.txt" <<'E'
│   Opus 4.8 with high effort; Sonnet 5.5 with high effort │
 ? for shortcuts
E
check "two models on the live line: check --model sonnet-5.5 fails (read names opus)" test "$(rc "$SV" check --file "$P/two-models.txt" --model sonnet-5.5 --effort high)" = 1
check "two models on the live line: check --model opus-4.8 passes, as read names it" test "$(rc "$SV" check --file "$P/two-models.txt" --model opus-4.8 --effort high)" = 0
check "two models on the live line: read names opus-4.8 high" test "$("$SV" read --file "$P/two-models.txt" 2>/dev/null)" = "live: opus-4.8 high"
# a status line whose effort does not end at a space (`max;`), then a banner phrase of another model: it is no model line at all, never the second model
cat > "$P/two-models-status.txt" <<'E'
  Opus 4.8 · eff max; Sonnet 5.5 with high effort
 ? for shortcuts
E
check "status line then a second model: check --model sonnet-5.5 --effort high fails" test "$(rc "$SV" check --file "$P/two-models-status.txt" --model sonnet-5.5 --effort high)" = 1
check "status line then a second model: read says no-model-line (the effort max; does not end at a space)" test "$("$SV" read --file "$P/two-models-status.txt" 2>&1)" = "read: FAIL no-model-line"
check "status line then a second model: check says no-model-line" grep -q '^verify: FAIL no-model-line' <<<"$("$SV" check --file "$P/two-models-status.txt" --model sonnet-5.5 --effort high 2>&1)"
cat > "$P/two-models-sep.txt" <<'E'
  Opus 4.8 · eff max · Sonnet 5.5 · eff high
 ? for shortcuts
E
check "two status models, a separator between: read names the first (opus-4.8 max)" test "$("$SV" read --file "$P/two-models-sep.txt" 2>&1)" = "live: opus-4.8 max"
check "two status models, a separator between: check --model sonnet-5.5 fails" test "$(rc "$SV" check --file "$P/two-models-sep.txt" --model sonnet-5.5 --effort high)" = 1
# the effort ends at a space or the line end: a run-on suffix is not that effort
cat > "$P/eff-suffix.txt" <<'E'
  sonnet-5.5 · eff high_extra
 ? for shortcuts
E
check "eff high_extra: check --model sonnet-5.5 --effort high fails" test "$(rc "$SV" check --file "$P/eff-suffix.txt" --model sonnet-5.5 --effort high)" = 1
check "eff high_extra: read does not name sonnet-5.5 high" test "$("$SV" read --file "$P/eff-suffix.txt" 2>&1)" != "live: sonnet-5.5 high"
cat > "$P/eff-end.txt" <<'E'
  sonnet-5.5 · eff high
 ? for shortcuts
E
# a CRLF line end is not part of the effort: `eff high<CR>` still reads as high, `eff high_extra<CR>` still does not
printf '  sonnet-5.5 · eff high\r\n ? for shortcuts\r\n' > "$P/crlf.txt"
printf '  sonnet-5.5 · eff high_extra\r\n ? for shortcuts\r\n' > "$P/crlf-suffix.txt"
check "a CRLF status line: check passes" test "$(rc "$SV" check --file "$P/crlf.txt" --model sonnet-5.5 --effort high)" = 0
check "a CRLF status line: read names sonnet-5.5 high" test "$("$SV" read --file "$P/crlf.txt" 2>&1)" = "live: sonnet-5.5 high"
check "a CRLF status line with eff high_extra: check fails" test "$(rc "$SV" check --file "$P/crlf-suffix.txt" --model sonnet-5.5 --effort high)" = 1
check "eff high at the line end: check passes" test "$(rc "$SV" check --file "$P/eff-end.txt" --model sonnet-5.5 --effort high)" = 0
cat > "$P/no-sep.txt" <<'E'
│   Sonnet5.5 with high effort · Claude Max │
 ? for shortcuts
E
check "no separator between family and version: check passes as read does" test "$(rc "$SV" check --file "$P/no-sep.txt" --model sonnet-5.5 --effort high)" = 0
check "no separator: read names sonnet-5.5 high" test "$("$SV" read --file "$P/no-sep.txt" 2>/dev/null)" = "live: sonnet-5.5 high"
# the status line needs its own separator before eff, and the effort ends as a word: an echoed spawn command (alone, or
# wrapped above a banner of another model), a comma form and a run-on effort are not the live line, for check and read alike
cat > "$P/echo-only.txt" <<'E'
sonnet-5.5 --effort high
 ? for shortcuts
E
cat > "$P/echo-wrapped.txt" <<'E'
$ claude --dangerously-skip-permissions --model
sonnet-5.5 --effort high
╭──────────────────────────────╮
│   Opus 4.8 · Claude Max      │
╰──────────────────────────────╯
 ? for shortcuts
E
cat > "$P/comma.txt" <<'E'
  sonnet-5.5, effort high
 ? for shortcuts
E
cat > "$P/runon-eff.txt" <<'E'
  sonnet-5.5 · eff high2 · 🟢 0/50
 ? for shortcuts
E
for f in echo-only echo-wrapped comma runon-eff; do
  check "$f: check --model sonnet-5.5 --effort high fails" test "$(rc "$SV" check --file "$P/$f.txt" --model sonnet-5.5 --effort high)" = 1
  check "$f: read does not name sonnet-5.5 high" test "$("$SV" read --file "$P/$f.txt" 2>&1)" != "live: sonnet-5.5 high"
done
check "an echoed spawn command reads as no model line" test "$("$SV" read --file "$P/echo-only.txt" 2>&1)" = "read: FAIL no-model-line"
check "a comma form reads as no model line" test "$("$SV" read --file "$P/comma.txt" 2>&1)" = "read: FAIL no-model-line"
# a status line with text in front of the model is refused by check, and the reason says the model must start the line
cat > "$P/prefixed.txt" <<'E'
~/x │ sonnet-5.5 · eff high · 🟢 0/50
 ? for shortcuts
E
check "a prefixed status line: check fails" test "$(rc "$SV" check --file "$P/prefixed.txt" --model sonnet-5.5 --effort high)" = 1
check "a prefixed status line: the reason is no-model-line" grep -q '^verify: FAIL no-model-line: the model must start the line' <<<"$("$SV" check --file "$P/prefixed.txt" --model sonnet-5.5 --effort high 2>&1)"
# every documented model form, any case, and an effort with a trailing newline
for m in sonnet-5.5 sonnet-5-5 claude-sonnet-5-5 claude-sonnet-5.5 SONNET-5.5 Claude-Sonnet-5-5; do
  check "model form '$m' is accepted and matches the banner" test "$(rc "$SV" check --file "$P/banner.txt" --model "$m" --effort high)" = 0
done
check "an effort with a trailing newline is read as high" test "$(rc "$SV" check --file "$P/banner.txt" --model sonnet-5.5 --effort $'high\n')" = 0
check "a dated model id is refused (exit 2)" test "$(rc "$SV" check --file "$P/banner.txt" --model claude-haiku-4-5-20251001 --effort high)" = 2
check "empty pane: not ok" test "$(rc "$SV" check --file "$P/empty.txt")" = 1
# The status line shortens medium to "med", and a config may name the model by its API id: both are the same pin.
cat > "$P/status-med.txt" <<'E'
❯
  sonnet-5.5 · eff med · 🟢 0/50 · ctx [█░░░░░] 31%
E
check "status line 'eff med' with --effort medium: ok" test "$(rc "$SV" check --file "$P/status-med.txt" --effort medium)" = 0
check "status line 'eff med' with --effort med: ok" test "$(rc "$SV" check --file "$P/status-med.txt" --effort med)" = 0
check "status line 'eff med' against the configured high: not ok" test "$(rc "$SV" check --file "$P/status-med.txt")" = 1
check "--model claude-sonnet-5-5 (API id) matches 'sonnet-5.5': ok" test "$(rc "$SV" check --file "$P/status.txt" --model claude-sonnet-5-5)" = 0
check "--model sonnet-5-5 matches the banner 'Sonnet 5.5': ok" test "$(rc "$SV" check --file "$P/banner.txt" --model sonnet-5-5)" = 0
check "--model claude-opus-5-5 against a sonnet pane: not ok" test "$(rc "$SV" check --file "$P/status.txt" --model claude-opus-5-5)" = 1
# a model that normalises to nothing, or holds regex characters, would match any model line: refused (exit 2) before any match
check "--model claude- (empty after the prefix): refused, exit 2" test "$(rc "$SV" check --file "$P/banner.txt" --model claude-)" = 2
check "--model 'sonnet.*' (a regex): refused, exit 2" test "$(rc "$SV" check --file "$P/banner.txt" --model 'sonnet.*')" = 2
check "--effort 'h.*': refused, exit 2" test "$(rc "$SV" check --file "$P/banner.txt" --effort 'h.*')" = 2
check "--model 5.5 (no family): refused, exit 2" test "$(rc "$SV" check --file "$P/banner.txt" --model 5.5)" = 2
check "--model net-5.5 (not a model family): refused, exit 2" test "$(rc "$SV" check --file "$P/banner.txt" --model net-5.5)" = 2
# the same forms `read` knows: a version with a minor, and one of the five effort levels (`med` stays medium)
check "--model sonnet-5 (no minor version): refused, exit 2" test "$(rc "$SV" check --file "$P/banner.txt" --model sonnet-5)" = 2
check "--model claude-sonnet-5 (no minor version): refused, exit 2" test "$(rc "$SV" check --file "$P/banner.txt" --model claude-sonnet-5)" = 2
check "--effort ultra (not a level): refused, exit 2, not a plain mismatch" test "$(rc "$SV" check --file "$P/banner.txt" --effort ultra)" = 2
check "--effort fast (not a level): refused, exit 2" test "$(rc "$SV" check --file "$P/banner.txt" --effort fast)" = 2
for e in low medium high xhigh max med; do
  check "--effort $e is a known level: accepted (exit 0 or 1, never 2)" test "$(rc "$SV" check --file "$P/banner.txt" --effort "$e")" != 2
done
check "--effort HIGH reads as high: ok" test "$(rc "$SV" check --file "$P/banner.txt" --effort HIGH)" = 0
check "--model Sonnet-5.5 reads as sonnet-5.5: ok" test "$(rc "$SV" check --file "$P/banner.txt" --model Sonnet-5.5)" = 0
check "--model/--effort override: opus pane at high verifies as opus-4.7" test "$(rc "$SV" check --file "$P/opus.txt" --model opus-4.7)" = 0
check "banner, then an error, then a shell prompt (Claude died): not ok" test "$(rc "$SV" check --file "$P/crashed-banner.txt")" = 1
check "status line, then a bash error, then a bash prompt (no space before \$): not ok" test "$(rc "$SV" check --file "$P/exited-status.txt")" = 1
check "status line, then 'zsh: terminated', then host%: not ok" test "$(rc "$SV" check --file "$P/terminated.txt")" = 1
check "crashed banner ending in a starship prompt: reason is claude-not-running, not wrong-model" test "$("$SV" check --file "$P/crashed-banner.txt" 2>&1 | cut -c1-31)" = "verify: FAIL claude-not-running"
check "real footer: status line, permissions line, subagent row with 'authentication', 'killed': ok" test "$(rc "$SV" check --file "$P/footer-busy.txt")" = 0
check "real footer: status line then the permissions line: ok" test "$(rc "$SV" check --file "$P/footer-perm.txt")" = 0
check "C locale: the status line still matches (multibyte separator)" test "$(LC_ALL=C rc "$SV" check --file "$P/status.txt")" = 0
check "C locale: the busy footer pane is ok" test "$(LC_ALL=C rc "$SV" check --file "$P/footer-busy.txt")" = 0
check "C locale: a shell echo still fails" test "$(LC_ALL=C rc "$SV" check --file "$P/shell-echo.txt")" = 1
check "echoed dot-form command (--model sonnet-5.5 --effort high): not ok" test "$(rc "$SV" check --file "$P/echo-dot.txt")" = 1
check "model line only in old scrollback, outside the last 12 lines: not ok" test "$(rc "$SV" check --file "$P/scrollback.txt")" = 1
check "flag with no value (--wait last): exit 2, no hang" test "$(timeout 5 "$SV" check --terminal x --wait >/dev/null 2>&1; echo $?)" = 2
check "--effort last: exit 2, no hang" test "$(timeout 5 "$SV" check --file "$P/banner.txt" --effort >/dev/null 2>&1; echo $?)" = 2
check "opus status line under a quoted sonnet line: not ok (bottom-most model line wins)" test "$(rc "$SV" check --file "$P/opus-quoting-sonnet.txt")" = 1
check "opus under a quoted sonnet line: reason is wrong-model" test "$("$SV" check --file "$P/opus-quoting-sonnet.txt" 2>&1 | cut -c1-24)" = "verify: FAIL wrong-model"
check "plan mode footer: ok" test "$(rc "$SV" check --file "$P/plan-mode.txt")" = 0
check "open question menu: not ok, reason claude-dialog (Claude is live, do not respawn)" test "$("$SV" check --file "$P/dialog.txt" 2>&1 | cut -c1-26)" = "verify: FAIL claude-dialog"
# no flags and no spawn.* config: nothing to verify against, exit 2 with a hint
printf 'schema: concertmaster.config/v1\n' > "$ROOT/empty.yaml"
check "no expected model in config and no flag: exit 2" test "$(CM_CONFIG="$ROOT/empty.yaml" rc "$SV" check --file "$P/banner.txt")" = 2
check "no config, flags given: --model/--effort win" test "$(CM_CONFIG="$ROOT/empty.yaml" rc "$SV" check --file "$P/banner.txt" --model sonnet-5.5 --effort high)" = 0
check "config says opus-4.7: the sonnet banner is wrong-model" test "$(printf 'spawn:\n  expected_model: opus-4.7\n  expected_effort: high\n' > "$ROOT/opus.yaml"; CM_CONFIG="$ROOT/opus.yaml" "$SV" check --file "$P/banner.txt" 2>&1 | cut -c1-24)" = "verify: FAIL wrong-model"
check "unknown command: exit 2" test "$(rc "$SV" frobnicate)" = 2
check "missing --file: exit 2" test "$(rc "$SV" check --file "$P/nope.txt")" = 2

# Terminal mode against a stub plugly (the live `terminal read --screen` shape: .result.terminal.tail).
cat > "$ROOT/plugly-stub" <<'S'
#!/usr/bin/env bash
# terminal read: first $STUB_SHELL_READS answers show the shell pane, then the Claude pane.
n=0; [ -f "$STUB_DIR/n" ] && n="$(cat "$STUB_DIR/n")"; n=$((n + 1)); echo "$n" > "$STUB_DIR/n"
if [ -e "$STUB_DIR/read-fail" ]; then echo '{"ok":false}'; exit 1; fi
if [ "$n" -le "${STUB_SHELL_READS:-0}" ]; then f="$STUB_PANES/shell-echo.txt"; else f="$STUB_PANES/${STUB_FINAL:-banner}.txt"; fi
jq -Rs '{ok: true, result: {terminal: {handle: "term_x", tail: (split("\n") | map(select(. != "")))}}}' < "$f"
S
chmod +x "$ROOT/plugly-stub"
export PLUGLY_CLI_COMMAND="$ROOT/plugly-stub" STUB_DIR="$ROOT/stub" STUB_PANES="$P"; mkdir -p "$STUB_DIR"
reset() { rm -f "$STUB_DIR/n" "$STUB_DIR/read-fail"; }
reset; STUB_SHELL_READS=99; export STUB_SHELL_READS
check "terminal mode, shell pane: not ok" test "$(rc "$SV" check --terminal term_x)" = 1
reset; STUB_SHELL_READS=0
check "terminal mode, Claude pane: ok" test "$(rc "$SV" check --terminal term_x --environment host-a)" = 0
reset; STUB_SHELL_READS=2
check "--wait rides out a banner that arrives on the 3rd read" test "$(rc "$SV" check --terminal term_x --wait 10)" = 0
reset; STUB_SHELL_READS=99
check "--wait gives up on a shell pane (exit 1)" test "$(rc "$SV" check --terminal term_x --wait 3)" = 1
reset; : > "$STUB_DIR/read-fail"
check "unreadable pane: exit 2, never ok" test "$(rc "$SV" check --terminal term_x)" = 2
reset

# ---- read: what the LIVE pane says it runs (the cutover derives model and effort from here) ----
cat > "$P/live-status.txt" <<'E'
❯
  sonnet-5.5 · eff high · 🟢 16/50 · ctx [█░░░░░] 23% · $0.00
  ⏵⏵ bypass permissions on (shift+tab to cycle) · PR #7
E
cat > "$P/live-opus-max.txt" <<'E'
│   Opus 5.5 with max effort · Claude Max
 ? for shortcuts
E
cat > "$P/live-fable.txt" <<'E'
  fable-5.1 · eff xhigh · 🟢 0/50 · ctx [█░░░░░] 31%
  ⏵⏵ bypass permissions on (shift+tab to cycle)
E
cat > "$P/live-nominor.txt" <<'E'
│   Opus 4 with high effort · Claude Max
 ? for shortcuts
E
cat > "$P/live-badeffort.txt" <<'E'
  sonnet-5.5 · eff turbo · 🟢 0/50 · ctx [█░░░░░] 31%
  ⏵⏵ bypass permissions on (shift+tab to cycle)
E
cat > "$P/live-quoted.txt" <<'E'
  the transcript quoted:   opus-5.5 · eff max · 🟢 0/50 · ctx [█░░░░░] 31%
  sonnet-5.5 · eff medium · 🟢 0/50 · ctx [█░░░░░] 31%
  ⏵⏵ bypass permissions on (shift+tab to cycle)
E
cat > "$P/live-quote-bottom.txt" <<'E'
  sonnet-5.5 · eff medium · 🟢 0/50 · ctx [█░░░░░] 31%
  the doc says: Opus 5.5 with max effort is the default
  ⏵⏵ bypass permissions on (shift+tab to cycle)
E
printf '\n\n' > "$P/live-blank.txt"
cat > "$P/live-bullet.txt" <<'E'
  Sonnet 5.5 with high effort · Claude Max
  - Opus 4.1 with low effort
  ⏵⏵ bypass permissions on (shift+tab to cycle)
E
cat > "$P/live-logo.txt" <<'E'
 ▐▛███▜▌   Claude Code v2.1.310
▝▜█████▛▘  Sonnet 5.5 with high effort · Claude Max
  ⏵⏵ bypass permissions on (shift+tab to cycle)
E
cat > "$P/live-twospace.txt" <<'E'
  sonnet-5.5 · eff  high · 🟢 0/50 · ctx [█░░░░░] 31%
  ⏵⏵ bypass permissions on (shift+tab to cycle)
E
cat > "$P/live-marker.txt" <<'E'
● Sonnet 4.1 with low effort is what the doc says
  ⏵⏵ accept edits on (shift+tab to cycle)
E
cat > "$P/live-quoted-str.txt" <<'E'
"Opus 4.1 with low effort"
  ⏵⏵ accept edits on (shift+tab to cycle)
E
cat > "$P/live-shapeless.txt" <<'E'
  Sonnet 5.5 with high effort · Claude Max
  ~/repo main  Opus 4.7 · eff high
  ⏵⏵ bypass permissions on (shift+tab to cycle)
E
readf() { "$SV" read --file "$P/$1"; }
check "read: 'eff med' is read as medium" test "$(readf status-med.txt 2>&1)" = "live: sonnet-5.5 medium"
check "read: a status line gives 'live: sonnet-5.5 high' (the real status line, extra fields after the effort)" test "$(readf live-status.txt 2>&1)" = "live: sonnet-5.5 high"
check "read: a banner gives the family, version and effort (Opus 5.5 / max)" test "$(readf live-opus-max.txt 2>&1)" = "live: opus-5.5 max"
check "read: the plain banner fixture reads sonnet-5.5 high" test "$(readf banner.txt 2>&1)" = "live: sonnet-5.5 high"
check "read: fable and xhigh are known forms" test "$(readf live-fable.txt 2>&1)" = "live: fable-5.1 xhigh"
check "read: the BOTTOM-most model line wins over a quoted older one" test "$(readf live-quoted.txt 2>&1)" = "live: sonnet-5.5 medium"
check "read: a model with no minor version is not a known form (exit 1, unknown-model)" test "$(readf live-nominor.txt 2>&1; echo $?)" = "$(printf 'read: FAIL unknown-model\n1')"
check "read: an effort outside low..max is not a known form (exit 1, unknown-effort)" test "$(readf live-badeffort.txt 2>&1; echo $?)" = "$(printf 'read: FAIL unknown-effort\n1')"
check "read: a banner left above a shell prompt is claude-not-running (exit 1)" test "$(readf crashed-banner.txt 2>&1; echo $?)" = "$(printf 'read: FAIL claude-not-running\n1')"
check "read: a line that only QUOTES a model and effort, below the real status line, is never read (fail safe: no-model-line, exit 1)" test "$(readf live-quote-bottom.txt 2>&1; echo $?)" = "$(printf 'read: FAIL no-model-line\n1')"
check "read: an assistant marker or a quote mark in front of a model is text, not the banner (exit 1, no-model-line)" test "$(readf live-marker.txt 2>&1; echo $?; readf live-quoted-str.txt 2>&1; echo $?)" = "$(printf 'read: FAIL no-model-line\n1\nread: FAIL no-model-line\n1')"
check "read: the real banner (logo blocks before the model) is read" test "$(readf live-logo.txt 2>&1)" = "live: sonnet-5.5 high"
check "read: two spaces before the effort word are read (check accepts them too)" test "$(readf live-twospace.txt 2>&1)" = "live: sonnet-5.5 high" -a "$("$SV" check --file "$P/live-twospace.txt" >/dev/null 2>&1; echo $?)" = 0
check "read: a bullet that quotes a model is never the live line (it is the bottom-most model line, not anchored: no-model-line, exit 1)" test "$(readf live-bullet.txt 2>&1; echo $?)" = "$(printf 'read: FAIL no-model-line\n1')"
check "read: never answers from an OLDER line when the bottom-most model line is another shape (fail safe, not the stale banner)" test "$(readf live-shapeless.txt 2>&1; echo $?)" = "$(printf 'read: FAIL no-model-line\n1')"
check "read: a screen with no text at all (a failed or empty read) is pane unreadable, exit 2, not no-model-line" test "$(readf live-blank.txt 2>&1; echo $?)" = "$(printf 'read: FAIL pane unreadable\n2')"
check "read: a pane with no model line (loading) is no-model-line (exit 1)" test "$(readf loading.txt 2>&1; echo $?)" = "$(printf 'read: FAIL no-model-line\n1')"
check "read: a plain shell prompt is no-model-line (exit 1)" test "$(rc "$SV" read --file "$P/shell-echo.txt")" = 1
check "read: an empty pane is unreadable (exit 2)" test "$(rc "$SV" read --file "$P/empty.txt")" = 2
check "read: no --terminal or --file is usage (exit 2)" test "$(rc "$SV" read)" = 2
check "read: agrees with check on the same pane (read says sonnet-5.5 high, check passes for it)" \
  bash -c '[ "$("$1" read --file "$2")" = "live: sonnet-5.5 high" ] && "$1" check --file "$2" --model sonnet-5.5 --effort high' _ "$SV" "$P/live-status.txt"
# a stub plugly: --terminal gets the screen from a fixture, a sibling reads the live shape (.result.terminal.tail)
mkdir -p "$ROOT/readbin"
cat > "$ROOT/readbin/plugly-stub" <<'E'
#!/usr/bin/env bash
jq -Rs '{ok:true,result:{terminal:{tail:(split("\n"))}}}' < "$READ_PANE"
E
chmod +x "$ROOT/readbin/plugly-stub"
check "read --file and check --file need no CLI (a box with no plugly can judge a saved screen)" test "$(CM_CLI_KIND=bogus readf live-status.txt 2>&1)" = "live: sonnet-5.5 high" -a "$(CM_CLI_KIND=bogus "$SV" check --file "$P/live-status.txt" >/dev/null 2>&1; echo $?)" = 0
check "read --terminal reads the live shape through the CLI" test "$(READ_PANE="$P/live-status.txt" PLUGLY_CLI_COMMAND="$ROOT/readbin/plugly-stub" "$SV" read --terminal term_x 2>&1)" = "live: sonnet-5.5 high"

# ---- #480: a status line with no effort field is a model line too: an older banner never answers for it ----
noeff() { # noeff <file> <bottom model line> [banner line]: a banner at high effort, then the prompt and a status line with no effort
  printf '%s\n' "│   ${3:-Sonnet 5.6 with high effort · Claude Max}" '❯' "  $2 · 🟢 0/50 · ctx [x] 3%" > "$P/$1"
}
noeff noeff-display.txt 'sonnet-5.5'
noeff noeff-api.txt 'claude-sonnet-5-5'
noeff noeff-dated.txt 'claude-sonnet-5-5-20260101[1m]'
noeff noeff-same.txt 'Sonnet 5.6'
for f in noeff-display noeff-api noeff-dated noeff-same; do
  check "#480 $f: check fails, the older banner does not answer" test "$(rc "$SV" check --file "$P/$f.txt" --model sonnet-5.6 --effort high)" = 1
  check "#480 $f: read fails with no-model-line" test "$("$SV" read --file "$P/$f.txt" 2>&1)" = "read: FAIL no-model-line"
done
check "#480 the reason quotes the status line, not the banner" grep -q '^verify: FAIL no-model-line:.*sonnet-5.5' <<<"$("$SV" check --file "$P/noeff-display.txt" --model sonnet-5.6 --effort high 2>&1)"
printf '%s\n' '│   Sonnet 5.6 with high effort · Claude Max' '  Sonnet 5.6 is the model the notes speak of' ' ? for shortcuts' > "$P/prose.txt"
check "#480 words that only start with a model, with no status separator, are not a status line: the banner still answers" test "$(rc "$SV" check --file "$P/prose.txt" --model sonnet-5.6 --effort high)" = 0
printf '%s\n' '  sonnet-5.5 · 🟢 0/50 · ctx [x] 3%' '❯' '  sonnet-5.6 · eff high · ctx [x] 3%' > "$P/noeff-above.txt"
check "#480 a line without effort ABOVE the live status line changes nothing" test "$(rc "$SV" check --file "$P/noeff-above.txt" --model sonnet-5.6 --effort high)" = 0

# a session switched with the API id shows it as it is on the status line (claude-sonnet-5-6 · eff high), issue #471
printf '❯\n  claude-sonnet-5-6 · eff high · 🟢 0/50 · ctx [█░░░░░] 31%%\n' > "$P/api-status.txt"
printf '❯\n  sonnet-5.6 · eff high · 🟢 0/50 · ctx [█░░░░░] 31%%\n' > "$P/disp-status.txt"
printf '❯\n  claude-sonnet-5-5 · eff high · 🟢 0/50 · ctx [█░░░░░] 31%%\n' > "$P/api-other.txt"
printf '│   Sonnet 5.6 with high effort · Claude Max\n❯\n  claude-sonnet-5-5 · eff high · 🟢 0/50 · ctx [█░░░░░] 31%%\n' > "$P/api-switched.txt"
printf '│   claude-sonnet-5-6 with high effort · Claude Max\n ? for shortcuts\n' > "$P/api-banner.txt"
for f in api-status disp-status api-banner; do
  check "read: $f gives 'live: sonnet-5.6 high'" test "$(readf $f.txt 2>&1)" = "live: sonnet-5.6 high"
  check "check: $f passes for --model claude-sonnet-5-6 and for sonnet-5.6" test "$(rc "$SV" check --file "$P/$f.txt" --model claude-sonnet-5-6 --effort high)/$(rc "$SV" check --file "$P/$f.txt" --model sonnet-5.6 --effort high)" = 0/0
done
check "check: an API id that is not the expected model fails as wrong-model" test "$("$SV" check --file "$P/api-other.txt" --model claude-sonnet-5-6 --effort high 2>/dev/null | cut -c1-25)" = "verify: FAIL wrong-model:"
check "check: a session switched away (API id on the status line, old banner above) does not pass on the banner" test "$(rc "$SV" check --file "$P/api-switched.txt" --model claude-sonnet-5-6 --effort high)" = 1
check "read: a switched session reads the status line, not the banner above" test "$(readf api-switched.txt 2>&1)" = "live: sonnet-5.5 high"

# a model with a suffix on the newer status line must never leave the older API-id banner to answer for it (issue #472)
suffix_pane() { printf '│   claude-sonnet-5-6 with high effort · Claude Max\n❯\n  %s · eff high · 🟢 0/50 · ctx [█░░░░░] 31%%\n' "$1" > "$P/$2.txt"; }
sfx56() { rc "$SV" check --file "$P/$1.txt" --model sonnet-5.6 --effort high; }
suffix_pane 'opus-5.5[1m]' sfx-opus; suffix_pane 'claude-sonnet-5-5[1m]' sfx-api; suffix_pane 'claude-haiku-4-5-20251001' sfx-dated
suffix_pane 'claude-opus-5-5-fast' sfx-fast; suffix_pane 'claude-opus-5' sfx-nominor; suffix_pane 'claude-sonnet-5-6[1m]' sfx-same
suffix_pane 'sonnet-5.6·1m' sfx-ctxsame; suffix_pane 'opus-5.5·1m' sfx-ctx   # the form baselines/claude-code-4.5/statusline.sh prints for a 1M session
for pair in sfx-ctx=opus-5.5 sfx-opus=opus-5.5 sfx-api=sonnet-5.5 sfx-dated=haiku-4.5; do
  f="${pair%=*}"; m="${pair#*=}"
  check "read: $f reads the status line as $m, not the banner above" test "$(readf $f.txt 2>&1)" = "live: $m high"
  check "check: $f does not pass for sonnet-5.6" test "$(sfx56 $f)" = 1
done
for f in sfx-fast sfx-nominor; do
  check "read: $f (a model in no known form) fails, it does not answer from the banner" test "$(readf $f.txt 2>&1; echo $?)" = "$(printf 'read: FAIL no-model-line\n1')"
  check "check: $f does not pass for sonnet-5.6" test "$(sfx56 $f)" = 1
done
for f in sfx-same sfx-ctxsame; do
  check "read: $f (the expected model with a 1M suffix) reads as sonnet-5.6" test "$(readf $f.txt 2>&1)" = "live: sonnet-5.6 high"
  check "check: $f passes for sonnet-5.6" test "$(sfx56 $f)" = 0
done

# any case, any suffix, spaces: a status line that starts with a model and is not in the exact known form is never skipped (round 2 of PR 478)
case_pane() { printf '│   claude-sonnet-5-6[1m] with high effort · Claude Max\n❯\n  %s · 🟢 0/50 · ctx [█░░░░░] 31%%\n' "$1" > "$P/$2.txt"; }
case_pane 'Opus-5.5[1m] · eff high' cs-cap; case_pane 'Opus-5.5 · Eff High' cs-caps
case_pane 'claude-sonnet-5-6[fast] · eff high' cs-fast; case_pane 'Opus 5.5[1m] · eff high' cs-space; case_pane 'Opus 5.5 [1m] · eff high' cs-space2
case_pane 'Opus 5.5 (1M context) · eff high' cs-context
case_pane 'Opus 5.5 (1M context) with high effort' cs-ctxbanner
for f in cs-cap cs-caps cs-space cs-space2 cs-context cs-ctxbanner; do
  check "read: $f (capitals, or a 1M suffix) reads the status line as opus-5.5, not the banner above" test "$(readf $f.txt 2>&1)" = "live: opus-5.5 high"
  check "check: $f does not pass for sonnet-5.6" test "$(sfx56 $f)" = 1
done
check "read: cs-fast (no known form) fails, it does not answer from the banner" test "$(readf cs-fast.txt 2>&1; echo $?)" = "$(printf 'read: FAIL no-model-line\n1')"
check "check: cs-fast does not pass for sonnet-5.6" test "$(sfx56 cs-fast)" = 1

# every effort the toolkit's own status line prints (baselines/claude-code-4.5/statusline.sh: lo, med, high, xhi, other words as they are), with and without its fast-mode sign
for pair in lo=low med=medium high=high xhi=xhigh max=max; do
  for fast in '' '⚡'; do
    case_pane "sonnet-5.6·1m · eff ${pair%=*}$fast" ef; w="${pair#*=}"; o=max; [ "$w" != max ] || o=low
    check "the status line's 'eff ${pair%=*}$fast' reads as $w, and check passes for it only" test "$(readf ef.txt 2>&1)/$(rc "$SV" check --file "$P/ef.txt" --model sonnet-5.6 --effort "$w")/$(rc "$SV" check --file "$P/ef.txt" --model sonnet-5.6 --effort "$o")" = "live: sonnet-5.6 $w/0/1"
  done
done

for m in unknown us.anthropic.claude-opus-4-6 'us.anthropic.claude-opus-4-6·1m' 'claude mythos 5.2' some-model; do   # a model of no known family, as the script prints its id or name
  case_pane "$m · eff max" ef-unk
  check "the status line's '$m' fails, it does not answer from the banner" test "$(readf ef-unk.txt 2>&1; echo $?)/$(sfx56 ef-unk)" = "$(printf 'read: FAIL no-model-line\n1/1')"
done
case_pane 'claude fable 5.2·1m · eff high' ef-fable   # its display name when the script does not know the family
for m in 'claude-sonnet-5-6[1m]·1m' 'sonnet-5.6[1m]·1m' 'claude-sonnet-5-6 (1m context)·1m'; do   # the display name holds the suffix already and the script adds its own
  case_pane "$m · eff high" ef-two
  check "the status line's '$m' reads as sonnet-5.6 and passes" test "$(readf ef-two.txt 2>&1)/$(sfx56 ef-two)" = "live: sonnet-5.6 high/0"
done
check "the status line's 'claude fable 5.2·1m' reads as fable-5.2, not as the banner above" test "$(readf ef-fable.txt 2>&1)/$(sfx56 ef-fable)" = "live: fable-5.2 high/1"

# a model with no number, and a real banner with a second model later on its line (round 3 of PR 478)
case_pane 'opus-latest · eff high' nn-latest; case_pane 'opus · eff high' nn-bare
for f in nn-latest nn-bare; do
  check "read: $f (a model with no number) fails, it does not answer from the banner" test "$(readf $f.txt 2>&1; echo $?)" = "$(printf 'read: FAIL no-model-line\n1')"
  check "check: $f does not pass for sonnet-5.6" test "$(sfx56 $f)" = 1
done
printf '  Opus 4.8 with max effort · Sonnet 5.5 · eff high\n ? for shortcuts\n' > "$P/nn-two.txt"
check "read: a banner with a second model later on its line reads as the first, opus-4.8 max" test "$(readf nn-two.txt 2>&1)" = "live: opus-4.8 max"
# generated: every form of another model on the status line, under a banner of the expected model, answers as that model or fails.
# `read` is enough: `check` judges the same line. Run in batches so the case stays short on a loaded host
GEN="$P/gen"; mkdir -p "$GEN"; i=0
for fam in opus Haiku; do for pre in '' claude-; do for ver in -5.5 -5-5 ' 5.5' -5 -latest ''; do for sfx in '' '[1m]' ' (1M context)' '[fast]'; do
  i=$((i + 1))
  printf '│   claude-sonnet-5-6[1m] with high effort · Claude Max\n❯\n  %s%s%s%s · eff max · 🟢 0/50\n' "$pre" "$fam" "$ver" "$sfx" > "$GEN/$i.txt"
  echo "$fam" > "$GEN/$i.fam"
  "$SV" read --file "$GEN/$i.txt" > "$GEN/$i.out" 2>&1 &
  [ $((i % 16)) -ne 0 ] || wait
done; done; done; done
wait
gen_bad=""; gen_n=0
for n in $(seq 1 "$i"); do
  out="$(cat "$GEN/$n.out")"; fam="$(tr '[:upper:]' '[:lower:]' < "$GEN/$n.fam")"; gen_n=$((gen_n + 1))
  case "$out" in "read: FAIL "*|"live: $fam-5.5 max") ;; *) gen_bad="$gen_bad [$(sed -n '3s/ · .*//p' "$GEN/$n.txt") => $out]" ;; esac
done
check "generated: $gen_n forms of another model, none answered from the banner or as another model${gen_bad:+; wrong:$gen_bad}" test "$gen_n/$gen_bad" = "96/"

# wide spaces, a banner form and a second model on the line: the line answers for itself or fails, never the banner above (ruling read of PR 478, #480)
case_pane 'opus-5.5    ·    eff max' cs-wide; case_pane 'Opus-5.5  with  max  effort' cs-widebanner
case_pane 'Opus 5.5  with max effort · Sonnet 5.6 with high effort' cs-two
case_pane 'Claude Sonnet-5.6 with high effort is what the doc says' cs-prose; case_pane 'Opus 4.8[1m] with max effort' cs-banner; case_pane 'Opus latest · eff max · sonnet-5.6 · eff high' cs-second
for f in cs-wide cs-widebanner cs-two; do
  check "read: $f reads the line as opus-5.5, not the banner above" test "$(readf $f.txt 2>&1)" = "live: opus-5.5 max"
  check "check: $f does not pass for sonnet-5.6" test "$(sfx56 $f)" = 1
done
case_pane 'Claude Code runs with high effort by default.' cs-words; case_pane 'Opus runs with max effort' cs-words2
check "read: cs-banner (a banner with a 1M suffix) reads as opus-4.8 max" test "$(readf cs-banner.txt 2>&1)/$(sfx56 cs-banner)" = "live: opus-4.8 max/1"
for f in cs-prose cs-second cs-words cs-words2; do   # cs-words carries the status fields here, so it is a status line (#490)
  check "read: $f (no known form) fails, it does not answer from the banner" test "$(readf $f.txt 2>&1; echo $?)" = "$(printf 'read: FAIL no-model-line\n1')"
  check "check: $f does not pass for sonnet-5.6" test "$(sfx56 $f)" = 1
done

# A banner of a model of no known family, below an older banner: it must fail, as the status line does.
i=0
for m in 'us.anthropic.claude-opus-4-6 with max effort' 'us.anthropic.claude-opus-4-6[1m] with max effort · API Usage Billing' 'Claude Mythos 5.2 with max effort' 'Nova 6 (1M context) with low effort · Claude Max' 'some-model with max effort · Claude Max' 'some-model with max effort' 'Claude Mythos with max effort' $'us.anthropic.claude-opus-4-6 with max effort\r' 'some-model with max effort   │' 'us.anthropic.claude-opus-4-6 with max effort│' 'sonnet-5.6 · eff hi⚡gh' $'opus-4.8 · eff \n  max' $'opus-4.8 · eff\n  max' $'us.anthropic.claude-opus-4-6 · eff ma\n  x · 🟢 0/50 · ctx [█]' 'sonnet-5.6 (1m context) with high effort·1m · eff max' 'sonnet-5.6 with high effort · eff max · 🟢 0/50' 'claude-sonnet-5.6 with high effort (preview) · eff max' 'claude-sonnet-5.6 · eff high · eff max · 🟢 0/50'; do
  i=$((i + 1)); printf '│   Sonnet 5.6 with high effort · Claude Max\n❯\n│   %s\n❯\n  ? for shortcuts\n' "$m" > "$P/cs-unb$i.txt"
  check "read: the banner '$m' fails, it does not answer from the one above" test "$(readf "cs-unb$i.txt" 2>&1; echo $?)" = "$(printf 'read: FAIL no-model-line\n1')"
  check "check: the banner '$m' does not pass for sonnet-5.6" test "$(sfx56 "cs-unb$i")" = 1
done
i=0
for m in 'Claude Code runs with high effort by default.' 'Plan 3 runs with high effort by default.' 'The review agent always runs with high effort' '● Every task runs with low effort'; do   # a sentence leaves the banner above to answer
  i=$((i + 1)); printf '│   Sonnet 5.6 with high effort · Claude Max\n❯\n  %s\n  ? for shortcuts\n' "$m" > "$P/cs-uns$i.txt"
  check "read: the sentence '$m' is no banner" test "$(readf "cs-uns$i.txt" 2>&1)" = "live: sonnet-5.6 high"
done

# ---- #490: the two limits left after #480 ----
# 1. a status line with no effort field is known by its fields (separator, ctx), whatever name stands first
under() { printf '%s\n' '│   Sonnet 5.6 with high effort · Claude Max' '❯' "  $2" '  ? for shortcuts' > "$P/$1.txt"; }   # under <file> <line>: below a banner, above the footer
under l490-1 'Sonnet 5.5 (1M context) · 🟢 0/50 · ctx [x] 3%'
under l490-2 'Sonnet 5.5 [1m] · 🟢 0/50 · ctx [x] 3%'
under l490-3 'Sonnet 5.5·1m · 🟢 0/50 · ctx [x] 3%'
under l490-4 'Sonnet 5.5 [1m]·1m · 🟢 0/50 · ctx [x] 3%'
under l490-5 'Nova 5.5 · 🟢 0/50 · ctx [x] 3%'
under l490-6 'Claude Mythos 5.2 · 🟢 0/50 · ctx [x] 3%'
under l490-7 'Nova 6 (1M context) · 🟢 0/50 · ctx [x] 3%'
under l490-8 'claude-mythos-5-2 · 🟢 0/50 · ctx [x] 3%'
under l490-9 'us.anthropic.claude-opus-4-6 · 🟢 0/50 · ctx [x] 3%'
under l490-10 'mythos-5-2 · 🟢 0/50 · ctx [x] 3%'
under l490-11 'unknown · 🟢 0/50 · ctx [x] 3%'
under l490-12 'Mythos preview | 🟢 0/50 | ctx [x] 3%'
for i in 1 2 3 4 5 6 7 8 9 10 11 12; do
  check "#490 l490-$i ($(tail -n 2 "$P/l490-$i.txt" | head -n 1 | tr -s ' ' | cut -c1-34)): check fails, the banner above does not answer" test "$(rc "$SV" check --file "$P/l490-$i.txt" --model sonnet-5.6 --effort high)" = 1
  check "#490 l490-$i: read fails with no-model-line" test "$("$SV" read --file "$P/l490-$i.txt" 2>&1)" = "read: FAIL no-model-line"
done
under w490-1 'Step 2 · done'; under w490-2 'Python 3.12 is installed'; under w490-3 'Sonnet 5.6 (1M context) is what the notes name'; under w490-4 'Wrote 2.5 MB · 3 files'; under w490-5 'Python 3.12'; under w490-6 'Nova 5.5'; under w490-7 'Nova 5.5 · done'; under w490-8 '| field | ctx | value |'
for i in 1 2 3 4 5 6 7 8; do
  check "#490 w490-$i: other words below the banner are no status line, the banner still answers" test "$(rc "$SV" check --file "$P/w490-$i.txt" --model sonnet-5.6 --effort high)" = 0
done
# 2. a prompt of several lines that ends in an effort is no banner: five or more words before `with` stay a sentence
for m in 'Review PRs 490, 491, 492 with high effort' 'Meta Llama 3.1 70B Instruct with max effort'; do
  under s490 "$m"
  check "#490 words of a prompt ('$m'): the banner above still answers" test "$(rc "$SV" check --file "$P/s490.txt" --model sonnet-5.6 --effort high)" = 0
done
# 3. a line picked by its `ctx` field is read as a banner only with the gap a banner has before `with`
for m in 'Sonnet 5.6 ------- with high effort' 'Sonnet 5.6 · · · · with high effort'; do
  printf '%s\n' '│   Opus 4.8 with max effort · Claude Max' '❯ Compare these settings:' "  $m · ctx [██░░░░] 31%" '  ? for shortcuts' > "$P/g490.txt"
  check "#490 a long gap before 'with' ('$m') is no banner: read fails" test "$("$SV" read --file "$P/g490.txt" 2>&1)" = "read: FAIL no-model-line"
  check "#490 ...and check fails for the model it names" test "$(rc "$SV" check --file "$P/g490.txt" --model sonnet-5.6 --effort high)" = 1
done

# ---- #492 point 1: after `effort` only the end of the line or a separator makes a banner, for every form of the name ----
over() { printf '%s\n' '│   Opus 5.5 with high effort · Claude Max' '❯' "  $2" '  ? for shortcuts' > "$P/$1.txt"; }   # over <file> <line>: below an Opus banner
i=0
for m in 'Sonnet 5.6' 'sonnet-5.6' 'sonnet-5-6' 'claude-sonnet-5-6' 'Claude Sonnet 5.6' 'Sonnet 5.6 (1M context)' 'Sonnet 5.6 [1m]' 'Sonnet 5.6·1m' 'claude-sonnet-5-6[1m]' 'claude-sonnet-5-6-20260101' 'Nova 5.6'; do
  i=$((i + 1))
  for tail in 'is what the doc says' ', the doc says' '.'; do
    case "$tail" in [,.]*) line="$m with high effort$tail" ;; *) line="$m with high effort $tail" ;; esac
    over s492 "$line"
    check "#492 '$line': no banner, read fails" test "$("$SV" read --file "$P/s492.txt" 2>&1)" = "read: FAIL no-model-line"
    check "#492 ...and check does not pass it" test "$(rc "$SV" check --file "$P/s492.txt" --model sonnet-5.6 --effort high)" = 1
  done
done
over s492 'us.anthropic.claude-sonnet-5-6 with high effort is what the doc says'
check "#492 a provider-prefixed id in a sentence: the banner above answers, as for any sentence" test "$("$SV" read --file "$P/s492.txt" 2>&1)" = "live: opus-5.5 high"
for line in 'Sonnet 5.6 with high effort' 'Sonnet 5.6 with high effort · Claude Max' 'claude-sonnet-5-6 with high effort | API' '│ Sonnet 5.6 with high effort     │'; do
  over b492 "$line"
  check "#492 '$line' is a banner still" test "$("$SV" read --file "$P/b492.txt" 2>&1)" = "live: sonnet-5.6 high"
done

# ---- #513: four screens left after #491 ----
old='│   Sonnet 5.6 with high effort · Claude Max'
pane() { local f="$P/$1.txt"; shift; printf '%s\n' "$old" "$@" > "$f"; }   # the banner of the expected model above the lines under test
refused() { test "$(readf "$1.txt" 2>&1; echo $?)/$(sfx56 "$1")" = "$(printf 'read: FAIL no-model-line\n1/1')"; }
answers() { test "$(readf "$1.txt" 2>&1)/$(sfx56 "$1")" = "$2"; }

# 1. a narrow pane breaks the status line before ` · ctx [`: the two halves are one line
pane n-good '❯' '  sonnet-5.6 · eff high · 🟢 0/50' ' · ctx [█░░░░░] 31%'
check "#513 narrow pane: a status line broken before ctx is read whole, the good pane passes" answers n-good "live: sonnet-5.6 high/0"
pane n-wrong '❯' '  opus-5.5 · eff max · 🟢 0/50' ' · ctx [█░░░░░] 31%'
check "#513 narrow pane: the broken status line of another model answers, not the banner above" answers n-wrong "live: opus-5.5 max/1"
pane n-unk '❯' '  unknown · eff max · 🟢 0/50' ' · ctx [█░░░░░] 31%'
check "#513 narrow pane: a broken status line of an unknown model is refused" refused n-unk
pane n-bare '❯' '  unknown' ' · 🟢 0/50 · ctx [█░░░░░] 31%'
check "#513 narrow pane: fields broken off an unknown model with no effort are still refused" refused n-bare

# 2. a separator right after `with <x> effort` is a banner, whatever the name looks like
pane l-sep '│   Mistral Large Instruct v2 Preview with max effort · API Usage Billing' '  ? for shortcuts'
check "#513 a long custom label with a separator behind the effort is a banner: refused, the older banner does not answer" refused l-sep

# 3. a line that starts with the prompt sign is text the user typed, never the status line
pane q-ctx '❯ Explain 🟢 0/50 · ctx [bar] 31%' '  ? for shortcuts'
check "#513 status fields quoted at the prompt are no status line: the banner answers" answers q-ctx "live: sonnet-5.6 high/0"
pane q-model '❯ opus-5.5 · eff max is what the other lane runs' '  ? for shortcuts'
check "#513 a model and effort typed at the prompt are no status line" answers q-model "live: sonnet-5.6 high/0"
pane q-real '❯ Explain 🟢 0/50 · ctx [bar] 31%' '  unknown · eff max · 🟢 0/50 · ctx [█░░░░░] 31%'
check "#513 an unknown model in the real status line below a quoting prompt is still refused" refused q-real

# 4. the same custom label with nothing behind the effort: the logo blocks or the box sides of a banner tell it from a sentence
pane l-logo '▝▜█████▛▘  Mistral Large Instruct v2 Preview with max effort' '  ? for shortcuts'
check "#513 a long custom label behind the logo blocks is a banner: refused" refused l-logo
pane l-box '│   Mistral Large Instruct v2 Preview with max effort   │' '  ? for shortcuts'
check "#513 a long custom label between the box sides is a banner: refused" refused l-box
pane l-words '  Claude Code runs with high effort by default.' '  The review agent always runs the whole set with high effort' '● Every task runs with low effort · then reports' '  ? for shortcuts'
check "#513 guard: sentences, and a bullet with a separator, stay sentences: the banner answers" answers l-words "live: sonnet-5.6 high/0"

# ---- #513, review of PR 517: a line that starts with the prompt sign is no footer either, so a stale banner with only such a line below
# it is not a live session
pane f-model '❯ opus-5.5 · eff max'
pane f-ctx '❯ Explain · ctx [bar] 31%'
for f in f-model f-ctx; do
  check "#513 $f: the prompt line is no footer: read and check refuse the stale banner" test "$(readf $f.txt 2>&1; echo $?)/$(sfx56 $f)" = "$(printf 'read: FAIL claude-not-running\n1/1')"
done
# the other scripts that read the footer, with their own pane_state and the shared pattern
footer_state() { # <script> <screen>
  ( set +u; . "$SCRIPTS_DIR/lib.sh" >/dev/null 2>&1; codemode_dialog() { return 1; }; cm_menu_on_screen() { return 1; }
    cm_pane_last() { printf '%s\n' "$1" | grep -v '^[[:space:]]*$' | tail -n 1; }; LIMIT_RE='no-such-limit'; ERROR_RE='no-such-error'
    eval "$(sed -n '/^pane_state()/,/^}/p' "$SCRIPTS_DIR/$1")"; pane_state "$2" | cut -f1 )
}
quoted="$(printf '%s\n' "$old" '❯ Explain · ctx [bar] 31%')"; live="$(printf '%s\n' "$old" '  sonnet-5.6 · eff high · ctx [x] 3%')"
check "#513 codemode-recover: a quoting prompt line is no footer (nofooter), a status line is" test "$(footer_state codemode-recover.sh "$quoted")/$(footer_state codemode-recover.sh "$live")" = "nofooter/ready"
check "#513 lane-health: a quoting prompt line is no footer (not idle), a status line is" test "$(footer_state lane-health.sh "$quoted")/$(footer_state lane-health.sh "$live")" = "other/idle"

# ---- review of PR 517, last round: a sign of Claude quoted at the prompt is no sign of Claude either (CM_CLAUDE_RE readers) ----
typed="$(printf '%s\n' '❯ Explain bypass permissions')"
check "#513 lane-health: an indicator quoted at the prompt is not idle, the real bypass footer is" test "$(footer_state lane-health.sh "$typed")/$(footer_state lane-health.sh "$(printf '%s\n' "$old" '  ⏵⏵ bypass permissions on')")" = "other/idle"
printf '%s\n' "$typed" > "$P/f-typed.txt"
check "#513 check: a shell prompt that only quotes an indicator is a shell prompt, not a Claude pane still loading" test "$("$SV" check --file "$P/f-typed.txt" --model sonnet-5.6 --effort high 2>&1)" = "verify: FAIL shell-prompt"

# a prompt line that quotes an effort field takes no lone ctx half: the half stays a model line of its own and is refused (review of PR 517)
pane f-join '❯ Explain opus-5.5 · eff max' ' · ctx [█░] 31%' '  ? for shortcuts'
check "#513 a lone ctx half under a quoting prompt is not joined to it: refused, the older banner does not answer" refused f-join
pane f-join0 '❯ Explain opus-5.5 · eff max' '· ctx [█░] 31%' '  ? for shortcuts'
check "#513 the same half at the very start of the line is refused too" refused f-join0

# resolve: fake HOME, no claude on the login PATH.
H="$ROOT/h"; mkdir -p "$H/.local/bin" "$H/.npm-global/bin"
run_resolve() { HOME="$H" PATH="/usr/bin:/bin" CM_CLAUDE_SYSTEM_PATHS="" "$SV" resolve; }  # hide the host's own /usr/local/bin/claude
OUTS="$(run_resolve 2>&1)"; RC=$?
check "no claude anywhere: exit 1" test "$RC" = 1
check "no claude: says what to do (npm install -g @anthropic-ai/claude-code@)" grep -q 'npm install -g @anthropic-ai/claude-code@' <<<"$OUTS"
head -c 500 /dev/zero | tr '\0' '#' > "$H/.npm-global/bin/claude"; chmod +x "$H/.npm-global/bin/claude"
OUTS="$(run_resolve 2>&1)"; RC=$?
check "a 500 byte stub is refused (exit 1)" test "$RC" = 1
check "stub refusal names the path and 'stub'" grep -q "claude: a stub\|$H/.npm-global/bin/claude is 500 bytes: a stub" <<<"$OUTS"
head -c 200000 /dev/zero | tr '\0' 'x' > "$H/.local/bin/claude"; chmod +x "$H/.local/bin/claude"
OUTS="$(run_resolve 2>/dev/null)"; RC=$?
check "real binary: absolute path printed, exit 0" test "$RC/$OUTS" = "0/$H/.local/bin/claude"
rm -f "$H/.local/bin/claude"; head -c 200000 /dev/zero | tr '\0' 'x' > "$H/.npm-global/bin/claude"
check "falls back to ~/.npm-global/bin/claude when it is real" test "$(run_resolve 2>/dev/null)" = "$H/.npm-global/bin/claude"
# CM_CLAUDE_SYSTEM_PATHS is a colon list read without globbing: a space in a path stays one path, a * is never expanded
mkdir -p "$ROOT/sys dir"; head -c 200000 /dev/zero | tr '\0' 'x' > "$ROOT/sys dir/claude"; chmod +x "$ROOT/sys dir/claude"
mv "$H/.npm-global/bin/claude" "$H/.npm-global/bin/claude.off"
check "a system path with a space is one candidate" test "$(HOME="$H" PATH=/usr/bin:/bin CM_CLAUDE_SYSTEM_PATHS="/nonexistent/claude:$ROOT/sys dir/claude" "$SV" resolve 2>/dev/null)" = "$ROOT/sys dir/claude"
check "a * in a system path is not expanded" test "$(cd "$ROOT" && HOME="$H" PATH=/usr/bin:/bin CM_CLAUDE_SYSTEM_PATHS="$ROOT/sys*/claude" "$SV" resolve >/dev/null 2>&1; echo $?)" = 1
mv "$H/.npm-global/bin/claude.off" "$H/.npm-global/bin/claude"
# --ssh: a stub ssh that runs the piped lookup locally proves the function is shipped to the target.
mkdir -p "$ROOT/bin"; printf '#!/usr/bin/env bash\nexec bash -s\n' > "$ROOT/bin/ssh"; chmod +x "$ROOT/bin/ssh"
check "--ssh runs the same lookup on the target" test "$(HOME="$H" PATH="$ROOT/bin:/usr/bin:/bin" "$SV" resolve --ssh host-a 2>/dev/null)" = "$H/.npm-global/bin/claude"
check "--ssh without a target: exit 2" test "$(rc "$SV" resolve --ssh)" = 2

echo "passed=$PASS failed=$FAIL"
[ "$FAIL" = 0 ]

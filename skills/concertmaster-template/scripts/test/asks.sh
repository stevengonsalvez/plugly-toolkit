#!/usr/bin/env bash
# cm-test: rm-cleanup (its EXIT trap rm -rf-s its own mktemp dir; CM_TEST_KEEP_TMP=1 keeps it)
# shellcheck disable=SC2015  # pass() always succeeds, so A && pass || fail is if-then-else here
# asks.sh (test): every cm:ask, cm:blocked and cm:waiting-owner in every lane's Plugly comment is found on
# every host, wherever it sits in the comment: line 1, line 2 or later, after " | ", after a literal \n.
# Root cause pinned: the old scan read only lines starting cm:ask, so a cm:blocked on line 2 or after a
# " | " sat unseen for hours. Also: a comment with no tag, a tag quoted mid-sentence, a malformed comment
# (number, object, null), an unreachable host and a host that answers garbage are listed or ignored, never
# a crash and never "no blockers". Ages: new, then "older than 1 tick" on the second consecutive run.
# Stub Plugly, synthetic names (lane-a, host-a), a mktemp dir; touches nothing else.
#
#   scripts/test/asks.sh     # exit 0 when every case passes
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
S="$HERE/.."
ROOT="$(mktemp -d "${TMPDIR:-/tmp}/cm-asks.XXXXXX")" || { echo "cannot create a temp dir" >&2; exit 1; }
if [ -z "$ROOT" ] || [ ! -d "$ROOT" ]; then echo "temp dir missing" >&2; exit 1; fi
trap '[ "${CM_TEST_KEEP_TMP:-}" = 1 ] && echo "cm-test: CM_TEST_KEEP_TMP set, kept $ROOT" >&2 || rm -rf -- "${ROOT:?}"' EXIT
PASS=0; FAIL=0
pass() { PASS=$((PASS + 1)); printf 'PASS %s\n' "$1"; }
fail() { FAIL=$((FAIL + 1)); printf 'FAIL %s: %s\n' "$1" "$2"; }

BIN="$ROOT/bin"; mkdir -p "$BIN"
cat > "$BIN/plugly" <<'STUB'
#!/usr/bin/env bash
env=""
for ((i = 1; i <= $#; i++)); do [ "${!i}" = "--environment" ] && { j=$((i + 1)); env="${!j}"; }; done
case "$1 $2" in
  "host list") printf '{"ok":true,"result":{"hosts":[{"kind":"local","name":"this machine"},{"kind":"environment","name":"host-a"},{"kind":"environment","name":"host-b"},{"kind":"environment","name":"host-c"}]}}' ;;
  "worktree list")
    case "$env" in
      "") printf '%s' '{"ok":true,"result":{"worktrees":[
          {"path":"/w/acme/lane-a","displayName":"lane-a","comment":"cm:running 3 workers\ncm:blocked line two needs a decision: A or B"},
          {"path":"/w/acme/lane-d","displayName":"lane-d","comment":"cm:running\ncm:child w-1\ncm:ask third line question"},
          {"path":"/w/acme/lane-e","displayName":"lane-e","comment":"cm:running fine, we are not cm:blocked here"},
          {"path":"/w/acme/lane-f","displayName":"lane-f","comment":"plain note with no tag"},
          {"path":"/w/acme/lane-g","displayName":"lane-g","comment":12345},
          {"path":"/w/acme/lane-h","displayName":"lane-h","comment":{"a":"cm:blocked inside an object"}},
          {"path":"/w/acme/lane-i","displayName":"lane-i","comment":null},
          {"path":"/w/acme/lane-j","displayName":"lane-j","comment":"cm:blocked"},
          {"path":"/w/acme/lane-k","displayName":"lane-k","comment":"cm:running\\ncm:waiting-owner literal backslash n text"},
          {"path":"/w/acme/lane-l","displayName":"lane-l","comment":"cm:blockedfoo not a tag | xcm:blocked nor this | cm:asking nor this"},
          {"path":"/w/acme/NEVERid","displayName":"NEVERid","comment":"cm:blocked never touched"},
          {"path":"/w/acme/lane-m","displayName":"lane-m","comment":"  cm:blocked:   colon form, padded   "}
        ]}}' ;;
      host-a) printf '%s' '{"ok":true,"result":{"worktrees":[
          {"path":"/w/acme/lane-b","displayName":"lane-b","comment":"cm:running 2 workers | cm:blocked pipe-joined blocker | cm:followup x owner=owner-b t"},
          {"path":"/w/acme/lane-c","displayName":"lane-c","comment":"cm:merge-ready #5 abcdef123456 | cm:waiting-owner approve plan"}
        ]}}' ;;
      host-b) echo "host unreachable" >&2; exit 1 ;;
      host-c) printf 'this is not json at all' ;;
    esac ;;
esac
STUB
chmod +x "$BIN/plugly"
cat > "$ROOT/config.yaml" <<'CFG'
schema: concertmaster.config/v1
github: { org: Acme, main_repo: app }
worktrees: { path_match: "/acme/", plugly_repo: app, never_touch: [NEVERid] }
CFG
export CM_CONFIG="$ROOT/config.yaml" CM_HOME="$ROOT/home" PLUGLY_CLI_COMMAND="$BIN/plugly" PATH="$BIN:$PATH"
unset CM_ORG CM_REPO CM_PATH_MATCH CM_PLUGLY_REPO CM_NEVER_TOUCH CM_ASKS_SEEN
mkdir -p "$CM_HOME"

J1="$("$S/asks.sh" --json 2>"$ROOT/err1")"
has() { jq -e "$1" <<<"$J1" >/dev/null 2>&1; }
# row <worktree> <tag> <text-substring>
row() { jq -e --arg w "$1" --arg t "$2" --arg x "$3" '[.asks[] | select(.worktree == $w and .tag == $t and (.text | contains($x)))] | length == 1' <<<"$J1" >/dev/null 2>&1; }

row lane-a cm:blocked "line two needs a decision" && pass "cm:blocked on line 2 is found" || fail "line 2" "$(jq -c '.asks' <<<"$J1")"
row lane-d cm:ask "third line question" && pass "cm:ask on line 3 is found" || fail "line 3" "$(jq -c '.asks' <<<"$J1")"
row lane-b cm:blocked "pipe-joined blocker" && pass "cm:blocked after ' | ' on line 1 is found" || fail "pipe" "$(jq -c '.asks' <<<"$J1")"
row lane-c cm:waiting-owner "approve plan" && pass "cm:waiting-owner after ' | ' on a remote host is found" || fail "waiting-owner" "$(jq -c '.asks' <<<"$J1")"
row lane-k cm:waiting-owner "literal backslash n text" && pass "a literal \\n counts as a newline" || fail "literal n" "$(jq -c '.asks' <<<"$J1")"
row lane-j cm:blocked "(no text)" && pass "a bare cm:blocked is reported with a placeholder text" || fail "bare tag" "$(jq -c '.asks' <<<"$J1")"
row lane-m cm:blocked "colon form, padded" && pass "cm:blocked: with a colon and padding is found" || fail "colon" "$(jq -c '.asks' <<<"$J1")"
for w in lane-e lane-f lane-l; do
  has "[.asks[] | select(.worktree == \"$w\")] | length == 0" && pass "$w: no tag at a segment start, nothing reported" || fail "$w" "$(jq -c '.asks' <<<"$J1")"
done
for w in lane-g lane-h lane-i; do
  has "[.asks[] | select(.worktree == \"$w\")] | length == 0" && pass "$w: malformed comment ignored, no crash" || fail "$w" "$(jq -c '.asks' <<<"$J1")"
done
has '[.asks[] | select(.worktree == "NEVERid")] | length == 0' && pass "a never_touch worktree is not read" || fail "never_touch" "$(jq -c '.asks' <<<"$J1")"
has '.count == 7' && pass "exactly the seven real blockers" || fail "count" "$(jq -c '[.asks[] | .worktree]' <<<"$J1")"
has '.hostsRead | sort == ["host-a","local"]' && pass "reads the local host and the reachable remote" || fail "hostsRead" "$(jq -c '.hostsRead' <<<"$J1")"
has '[.unreachable[] | .host] | sort == ["host-b","host-c"]' && pass "unreachable host and garbage host are listed, not read as clean" || fail "unreachable" "$(jq -c '.unreachable' <<<"$J1")"
has '.olderThanOneTick == 0 and ([.asks[] | .runs] | all(. == 1))' && pass "first run: everything is new" || fail "age run 1" "$(jq -c '.asks[0]' <<<"$J1")"
[ -s "$CM_HOME/asks-seen.json" ] && pass "first-seen file written" || fail "seen file" "missing"

JP="$("$S/asks.sh" --peek --json 2>/dev/null)"
jq -e '.olderThanOneTick == 0 and ([.asks[] | .runs] | all(. == 1))' <<<"$JP" >/dev/null 2>&1 \
  && pass "--peek after one run: not older, run count not advanced" || fail "peek age" "$(jq -c '[.asks[] | {worktree, runs}]' <<<"$JP")"
J2="$("$S/asks.sh" --json 2>/dev/null)"
jq -e '.olderThanOneTick == 7 and ([.asks[] | .runs] | all(. == 2))' <<<"$J2" >/dev/null 2>&1 \
  && pass "second consecutive run: every blocker is older than 1 tick" || fail "age run 2" "$(jq -c '[.asks[] | {worktree, runs}]' <<<"$J2")"
T="$("$S/asks.sh" --peek 2>/dev/null)"
grep -q 'older-than-1-tick' <<<"$T" && grep -q $'^HOST\tWORKTREE\tTAG\tTEXT\tAGE' <<<"$T" && pass "table form: header and older-than-1-tick shown" || fail "table" "$T"
grep -q '^unreachable: host-b' <<<"$T" && grep -q '^asks: 7 open, 7 older than 1 tick' <<<"$T" && pass "table form: unreachable hosts and the count are listed" || fail "table footer" "$T"
R3="$(jq -c '[.. | .runs? // empty] | max' "$CM_HOME/asks-seen.json")"
[ "$R3" = 2 ] && pass "--peek does not change the first-seen file" || fail "--peek" "max runs $R3"

# a blocker that disappears is forgotten; an unreachable host's items are kept
jq '. + {"host-b\u0001lane-z\u0001cm:blocked\u0001kept while host-b is down": {host:"host-b", worktree:"lane-z", tag:"cm:blocked", firstSeen:"2026-10-31T00:00:00Z", lastSeen:"2026-10-31T00:00:00Z", runs:5}}
    + {"local\u0001lane-gone\u0001cm:blocked\u0001answered long ago": {host:"local", worktree:"lane-gone", tag:"cm:blocked", firstSeen:"2026-10-31T00:00:00Z", lastSeen:"2026-10-31T00:00:00Z", runs:5}}' \
  "$CM_HOME/asks-seen.json" > "$ROOT/seen.tmp" && mv "$ROOT/seen.tmp" "$CM_HOME/asks-seen.json"
"$S/asks.sh" >/dev/null 2>&1
jq -e 'keys | any(contains("lane-z"))' "$CM_HOME/asks-seen.json" >/dev/null 2>&1 \
  && pass "items of an unreachable host are kept" || fail "kept" "$(jq -c 'keys' "$CM_HOME/asks-seen.json")"
jq -e 'keys | any(contains("lane-gone")) | not' "$CM_HOME/asks-seen.json" >/dev/null 2>&1 \
  && pass "an item gone from a reachable host is forgotten" || fail "forgotten" "$(jq -c 'keys' "$CM_HOME/asks-seen.json")"

# a damaged first-seen file is replaced, not fatal
printf 'not json{' > "$CM_HOME/asks-seen.json"
J4="$("$S/asks.sh" --json 2>/dev/null)"
jq -e '.count == 7 and .olderThanOneTick == 0' <<<"$J4" >/dev/null 2>&1 && pass "a damaged first-seen file starts over, no crash" || fail "damaged seen" "$(jq -c '.count' <<<"$J4")"
"$S/asks.sh" --bogus >/dev/null 2>&1; [ $? -eq 2 ] && pass "unknown arg: exit 2" || fail "usage" "rc"

# plugly host list failing: the local host is still read and the failure is listed
cat > "$BIN/plugly-down" <<'STUB'
#!/usr/bin/env bash
case "$1 $2" in
  "host list") echo "plugly down" >&2; exit 1 ;;
  "worktree list") printf '%s' '{"ok":true,"result":{"worktrees":[{"path":"/w/acme/lane-a","displayName":"lane-a","comment":"cm:blocked still found"}]}}' ;;
esac
STUB
chmod +x "$BIN/plugly-down"
J5="$(PLUGLY_CLI_COMMAND="$BIN/plugly-down" CM_ASKS_SEEN="$ROOT/seen5.json" "$S/asks.sh" --json 2>/dev/null)"
jq -e '.count == 1 and (.unreachable | length == 1) and (.unreachable[0].error | contains("host list failed"))' <<<"$J5" >/dev/null 2>&1 \
  && pass "host list down: local host still read, failure listed" || fail "host list down" "$J5"

# host list down must not erase the ages of items on hosts that were not read this run
jq -n '{("host-b\u0001lane-r\u0001cm:blocked\u0001old question"): {host:"host-b", worktree:"lane-r", tag:"cm:blocked", firstSeen:"2026-10-30T00:00:00Z", lastSeen:"2026-10-31T00:00:00Z", runs:4}}' > "$ROOT/seen6.json"
PLUGLY_CLI_COMMAND="$BIN/plugly-down" CM_ASKS_SEEN="$ROOT/seen6.json" "$S/asks.sh" >/dev/null 2>&1
jq -e 'to_entries | any(.value.host == "host-b" and .value.runs == 4)' "$ROOT/seen6.json" >/dev/null 2>&1 \
  && pass "host list down: a remote item's age is kept, not reset" || fail "host list down erased a remote age" "$(cat "$ROOT/seen6.json")"
jq -e 'to_entries | any(.value.host == "local")' "$ROOT/seen6.json" >/dev/null 2>&1 \
  && pass "host list down: the local host's fresh item is recorded" || fail "local item missing" "$(cat "$ROOT/seen6.json")"

# a worktree list cut off at the limit is a partial read: reported, rows used, unseen blockers keep their age
cat > "$BIN/plugly-trunc" <<'STUB'
#!/usr/bin/env bash
case "$1 $2" in
  "host list") printf '{"ok":true,"result":{"hosts":[{"kind":"local","name":"this machine"}]}}' ;;
  "worktree list") printf '%s' '{"ok":true,"result":{"truncated":true,"totalCount":900,"worktrees":[{"path":"/w/acme/lane-a","displayName":"lane-a","comment":"cm:blocked returned row"}]}}' ;;
esac
STUB
chmod +x "$BIN/plugly-trunc"
jq -n '{("local\u0001lane-a\u0001/w/acme/lane-a\u0001cm:blocked\u0001returned row"): {host:"local", worktree:"lane-a", tag:"cm:blocked", firstSeen:"2026-10-30T00:00:00Z", lastSeen:"2026-10-31T00:00:00Z", runs:3},
        ("local\u0001lane-q\u0001cm:blocked\u0001beyond the limit"): {host:"local", worktree:"lane-q", tag:"cm:blocked", firstSeen:"2026-10-30T00:00:00Z", lastSeen:"2026-10-31T00:00:00Z", runs:4}}' > "$ROOT/seen7.json"
J7="$(PLUGLY_CLI_COMMAND="$BIN/plugly-trunc" CM_ASKS_SEEN="$ROOT/seen7.json" "$S/asks.sh" --json 2>/dev/null)"
jq -e '.count == 1 and (.unreachable | length == 1) and (.unreachable[0].error | contains("truncated"))' <<<"$J7" >/dev/null 2>&1 \
  && pass "truncated list: rows used and the host reported incomplete" || fail "truncated report" "$J7"
jq -e 'to_entries | any(.value.worktree == "lane-q" and .value.runs == 4)' "$ROOT/seen7.json" >/dev/null 2>&1 \
  && pass "truncated list: a blocker beyond the limit keeps its age" || fail "truncated erased an age" "$(cat "$ROOT/seen7.json")"
jq -e 'to_entries | any(.value.worktree == "lane-a" and .value.runs == 4)' "$ROOT/seen7.json" >/dev/null 2>&1 \
  && pass "truncated list: a returned blocker still ages" || fail "truncated aging stuck" "$(cat "$ROOT/seen7.json")"

# plugly prints a valid list and then fails: not a successful read, the saved ages stay
cat > "$BIN/plugly-late" <<'STUB'
#!/usr/bin/env bash
case "$1 $2" in
  "host list") printf '{"ok":true,"result":{"hosts":[{"kind":"local","name":"this machine"}]}}' ;;
  "worktree list") printf '%s' '{"ok":true,"result":{"worktrees":[{"path":"/w/acme/lane-a","displayName":"lane-a","comment":"cm:blocked partial"}]}}'; exit 3 ;;
esac
STUB
chmod +x "$BIN/plugly-late"
jq -n '{("local\u0001lane-q\u0001cm:blocked\u0001saved question"): {host:"local", worktree:"lane-q", tag:"cm:blocked", firstSeen:"2026-10-30T00:00:00Z", lastSeen:"2026-10-31T00:00:00Z", runs:6}}' > "$ROOT/seen8.json"
J8="$(PLUGLY_CLI_COMMAND="$BIN/plugly-late" CM_ASKS_SEEN="$ROOT/seen8.json" "$S/asks.sh" --json 2>/dev/null)"
jq -e '.count == 0 and (.unreachable | length == 1) and (.unreachable[0].error | contains("failed"))' <<<"$J8" >/dev/null 2>&1 \
  && pass "plugly fails after printing a list: host unreachable, nothing read" || fail "late failure accepted" "$J8"
jq -e 'to_entries | any(.value.worktree == "lane-q" and .value.runs == 6)' "$ROOT/seen8.json" >/dev/null 2>&1 \
  && pass "plugly fails after printing a list: saved ages are kept" || fail "late failure erased ages" "$(cat "$ROOT/seen8.json")"

# two worktrees on one host with the same display name and the same blocker text are two blockers
cat > "$BIN/plugly-dup" <<'STUB'
#!/usr/bin/env bash
case "$1 $2" in
  "host list") printf '{"ok":true,"result":{"hosts":[{"kind":"local","name":"this machine"}]}}' ;;
  "worktree list") printf '%s' '{"ok":true,"result":{"worktrees":[{"path":"/w/acme/one/lane-z","displayName":"lane-z","comment":"cm:blocked same words"},{"path":"/w/acme/two/lane-z","displayName":"lane-z","comment":"cm:blocked same words"}]}}' ;;
esac
STUB
chmod +x "$BIN/plugly-dup"
J9="$(PLUGLY_CLI_COMMAND="$BIN/plugly-dup" CM_ASKS_SEEN="$ROOT/seen9.json" "$S/asks.sh" --json 2>/dev/null)"
jq -e '.count == 2 and ([.asks[].path] | unique | length == 2)' <<<"$J9" >/dev/null 2>&1 \
  && pass "same display name and text on two paths: both blockers kept" || fail "duplicate blockers collapsed" "$J9"

# --- per-run guard (#384): a replayed tick ages an ask once -------------------------------------------------------
# Under the tick runner CM_TICK_OUT is the run directory (it has an rc file that does not end in DONE). asks.sh writes the new
# ages there and the runner moves them into asks-seen.json when the run is published (asks.sh --commit <run dir>), so a run
# that never publishes ages nothing.
SEEN55="$ROOT/seen55.json"; export CM_ASKS_SEEN="$SEEN55"
maxruns() { jq -r '[.[] | .runs] | max // "none"' "$1" 2>/dev/null; }
"$S/asks.sh" --json >/dev/null 2>&1                    # tick 0, by hand (no run directory): the old behaviour
[ "$(maxruns "$SEEN55")" = 1 ] && pass "guard: a run outside the runner still writes asks-seen.json at once (runs 1)" || fail "guard tick 0" "$(maxruns "$SEEN55")"
mkdir -p "$ROOT/runA" "$ROOT/runB" "$ROOT/runC"; : > "$ROOT/runA/rc"; : > "$ROOT/runB/rc"; printf 'x rc=0 1s\nDONE\n' > "$ROOT/runC/rc"
JA="$(CM_TICK_OUT="$ROOT/runA" "$S/asks.sh" --json 2>/dev/null)"           # tick 1, run A: interrupted before it publishes
[ "$(jq -r '[.asks[].runs] | max' <<<"$JA")" = 2 ] && pass "guard: run A sees the ask as older than 1 tick" || fail "guard run A" "$(jq -c '[.asks[].runs]' <<<"$JA")"
[ "$(maxruns "$SEEN55")" = 1 ] && pass "guard: an unpublished run leaves asks-seen.json as it was" || fail "guard A wrote the published state" "$(maxruns "$SEEN55")"
JB="$(CM_TICK_OUT="$ROOT/runB" "$S/asks.sh" --json 2>/dev/null)"           # the restart: run B replays the same tick
[ "$(jq -r '[.asks[].runs] | max' <<<"$JB")" = 2 ] && pass "guard: the replay ages the ask once (runs 2, not 3)" || fail "guard replay aged twice" "$(jq -c '[.asks[].runs]' <<<"$JB")"
JB2="$(CM_TICK_OUT="$ROOT/runB" "$S/asks.sh" --json 2>/dev/null)"          # a second asks.sh in the same run
[ "$(jq -r '[.asks[].runs] | max' <<<"$JB2")" = 2 ] && pass "guard: a second asks.sh inside one run ages nothing more" || fail "guard second asks.sh aged again" "$(jq -c '[.asks[].runs]' <<<"$JB2")"
"$S/asks.sh" --commit "$ROOT/runB" >/dev/null 2>&1
[ "$(maxruns "$SEEN55")" = 2 ] && pass "guard: --commit moves the published run's ages into asks-seen.json (runs 2)" || fail "guard commit" "$(maxruns "$SEEN55")"
[ ! -e "$ROOT/runB/asks-seen.json" ] && [ -e "$ROOT/runB/asks-seen.json.done" ] && pass "guard: --commit marks the staged file done (renamed, not re-applied)" || fail "guard done mark" "$(ls "$ROOT/runB")"
"$S/asks.sh" --commit "$ROOT/runB" >/dev/null 2>&1; [ "$(maxruns "$SEEN55")" = 2 ] && pass "guard: a second --commit changes nothing" || fail "guard second commit" "$(maxruns "$SEEN55")"
"$S/asks.sh" --commit "$ROOT/no-such-run" >/dev/null 2>&1; [ "$(maxruns "$SEEN55")" = 2 ] && pass "guard: --commit of a run with no ages changes nothing" || fail "guard empty commit" "$(maxruns "$SEEN55")"
# a damaged ages file: moved aside (.bad) with a warning, exit 0, asks-seen.json unchanged; it must not stop later ticks
mkdir -p "$ROOT/runD"; printf 'not json' > "$ROOT/runD/asks-seen.json"
"$S/asks.sh" --commit "$ROOT/runD" >/dev/null 2>"$ROOT/errD"; rcD=$?
[ "$rcD" = 0 ] && [ "$(maxruns "$SEEN55")" = 2 ] && [ ! -e "$ROOT/runD/asks-seen.json" ] && [ -e "$ROOT/runD/asks-seen.json.bad" ] && grep -q 'asks-seen.json.bad' "$ROOT/errD" \
  && pass "guard: a damaged ages file is moved to .bad with a warning (exit 0), asks-seen.json unchanged" || fail "guard damaged file" "rc=$rcD runs=$(maxruns "$SEEN55") $(ls "$ROOT/runD") $(head -c 100 "$ROOT/errD")"
# a staged file that cannot be read is not damaged text: exit 1, the file stays, nothing is moved to .bad (a directory in its place
# fails the read for every user, root included)
mkdir -p "$ROOT/runG/asks-seen.json/x"
"$S/asks.sh" --commit "$ROOT/runG" >/dev/null 2>&1; rcG=$?
[ "$rcG" = 1 ] && [ -d "$ROOT/runG/asks-seen.json" ] && [ ! -e "$ROOT/runG/asks-seen.json.bad" ] && [ "$(maxruns "$SEEN55")" = 2 ] && pass "guard: a staged file that cannot be read exits 1 and stays (not moved to .bad)" || fail "guard unreadable staged file" "rc=$rcG $(ls "$ROOT/runG")"
# the ages were written but the rename to .done fails (a non-empty directory in the way, for every user): exit 1 with a warning
mkdir -p "$ROOT/runH/asks-seen.json.done/asks-seen.json/x"; jq -c '.' "$SEEN55" > "$ROOT/runH/asks-seen.json"
"$S/asks.sh" --commit "$ROOT/runH" >/dev/null 2>"$ROOT/errH"; rcH=$?
[ "$rcH" = 1 ] && [ -s "$ROOT/runH/asks-seen.json" ] && grep -q 'could not mark' "$ROOT/errH" && pass "guard: a commit whose rename to .done fails exits 1 with a warning" || fail "guard done rename" "rc=$rcH $(head -c 120 "$ROOT/errH")"
# a NUL byte inside the JSON: bash drops it from a variable, so only a check of the file itself sees it. It must go to .bad and
# asks-seen.json must stay as it was
mkdir -p "$ROOT/runN"; printf '{"a":{"ru\000ns":1}}' > "$ROOT/runN/asks-seen.json"
beforeN="$(jq -S -c . "$SEEN55")"
"$S/asks.sh" --commit "$ROOT/runN" >/dev/null 2>&1; rcN=$?
[ "$rcN" = 0 ] && [ -e "$ROOT/runN/asks-seen.json.bad" ] && [ ! -e "$ROOT/runN/asks-seen.json" ] && [ "$(jq -S -c . "$SEEN55")" = "$beforeN" ] && pass "guard: a staged file with a NUL byte inside is moved to .bad, asks-seen.json unchanged" || fail "guard NUL byte" "rc=$rcN $(ls "$ROOT/runN")"
ls "$ROOT"/seen55.json.tmp.* >/dev/null 2>&1 && fail "guard tmp left after a damaged file" "$(ls "$ROOT" | grep 'tmp')" || pass "guard: a damaged staged file leaves no tmp copy behind"
# a temporary copy that cannot be read back (umask 0477 makes it write-only) is a failed copy, not damage: exit 1, the staged file
# stays, no .bad, no tmp left. The umask is set in a subshell only. Skipped for root, which reads any file.
if [ "$(id -u)" != 0 ]; then
  mkdir -p "$ROOT/runU"; jq -c . "$SEEN55" > "$ROOT/runU/asks-seen.json"
  ( umask 0477; "$S/asks.sh" --commit "$ROOT/runU" >/dev/null 2>&1 ); rcU=$?
  [ "$rcU" = 1 ] && [ -s "$ROOT/runU/asks-seen.json" ] && [ ! -e "$ROOT/runU/asks-seen.json.bad" ] && ! ls "$ROOT"/seen55.json.tmp.* >/dev/null 2>&1 \
    && pass "guard: an unreadable temporary copy is a failed copy (exit 1, staged file kept, not .bad)" || fail "guard unreadable tmp copy" "rc=$rcU $(ls "$ROOT/runU")"
else
  echo "SKIP guard unreadable tmp copy: running as root"
fi
# a run directory whose name starts with a dash (the path is given relative): committed like any other
( cd "$ROOT" && mkdir -p -- -dashrun && jq -c . "$SEEN55" > -dashrun/asks-seen.json && "$S/asks.sh" --commit -dashrun >/dev/null 2>&1 ); rcD2=$?
[ "$rcD2" = 0 ] && [ -e "$ROOT/-dashrun/asks-seen.json.done" ] && [ ! -e "$ROOT/-dashrun/asks-seen.json" ] && pass "guard: a run directory named with a leading dash is committed" || fail "guard dash dir" "rc=$rcD2 $(ls "$ROOT/-dashrun")"
# a commit that cannot write (asks-seen.json under a path that is a file): exit 1, the staged file stays for the next tick
mkdir -p "$ROOT/runE"; jq -n '{}' > "$ROOT/runE/asks-seen.json"; : > "$ROOT/notadir"
CM_ASKS_SEEN="$ROOT/notadir/seen.json" "$S/asks.sh" --commit "$ROOT/runE" >/dev/null 2>&1; rcE=$?
[ "$rcE" = 1 ] && [ -e "$ROOT/runE/asks-seen.json" ] && pass "guard: a commit that cannot write exits 1 and keeps the staged file" || fail "guard failed commit" "rc=$rcE $(ls "$ROOT/runE")"
# a finished run directory (rc ends in DONE) is not a live run: the ages are written at once, as by hand
CM_TICK_OUT="$ROOT/runC" "$S/asks.sh" --json >/dev/null 2>&1
[ ! -e "$ROOT/runC/asks-seen.json" ] && [ "$(maxruns "$SEEN55")" = 3 ] && pass "guard: a finished run directory is not live (written at once, nothing staged)" || fail "guard finished run dir" "runs=$(maxruns "$SEEN55") $(ls "$ROOT/runC")"
# a directory with no rc file is not a live run either
mkdir -p "$ROOT/runF"; CM_TICK_OUT="$ROOT/runF" "$S/asks.sh" --json >/dev/null 2>&1
[ ! -e "$ROOT/runF/asks-seen.json" ] && [ "$(maxruns "$SEEN55")" = 4 ] && pass "guard: a directory with no rc file is not a live run" || fail "guard no rc" "runs=$(maxruns "$SEEN55") $(ls "$ROOT/runF")"
# a hand run while a tick holds the lock is refused at once; --peek is allowed; the file is untouched. The holder waits for the
# lock itself and says when it has it (a ready file): nothing here probes the lock from this shell.
if command -v flock >/dev/null 2>&1; then
  : > "$CM_HOME/tick.lock"
  ( exec 9>"$CM_HOME/tick.lock"; flock -w 10 9 || exit 9; : > "$ROOT/lock.ready"; sleep 30 ) & LPID=$!
  n=0; while [ $n -lt 100 ] && [ ! -e "$ROOT/lock.ready" ]; do sleep 0.1; n=$((n + 1)); done
  if [ -e "$ROOT/lock.ready" ]; then
    before="$(maxruns "$SEEN55")"
    outL="$("$S/asks.sh" --json 2>&1)"; rcL=$?
    [ "$rcL" = 4 ] && grep -q 'ASKS SKIPPED' <<<"$outL" && [ "$(maxruns "$SEEN55")" = "$before" ] && pass "guard: a hand run while a tick holds the lock is refused at once (exit 4), file untouched" || fail "guard lock refusal" "rc=$rcL $(head -c 120 <<<"$outL")"
    "$S/asks.sh" --peek --json >/dev/null 2>&1; rcP=$?
    [ "$rcP" = 0 ] && [ "$(maxruns "$SEEN55")" = "$before" ] && pass "guard: --peek is allowed while a tick holds the lock" || fail "guard peek under lock" "rc=$rcP"
  else
    fail "guard lock holder never got the lock" "waited 10s"
  fi
  kill "$LPID" 2>/dev/null; wait "$LPID" 2>/dev/null
  # a hand run creates the lock file when it is missing and holds it while it runs
  mv -f -- "$CM_HOME/tick.lock" "$ROOT/tick.lock.old"
  "$S/asks.sh" --json >/dev/null 2>&1
  [ -e "$CM_HOME/tick.lock" ] && pass "guard: a hand run creates the tick lock file when it is missing" || fail "guard lock file not created" ""
fi
# --- review round 1 (#384) -----------------------------------------------------------------------------------------------
# 1. the destination is saved with the staged ages: --commit writes where the staging run read, whatever its own environment says
mkdir -p "$ROOT/runDest"; : > "$ROOT/runDest/rc"
DA="$ROOT/dest-a.json"; DB="$ROOT/dest-b.json"
CM_ASKS_SEEN="$DA" CM_TICK_OUT="$ROOT/runDest" "$S/asks.sh" --json >/dev/null 2>&1
CM_ASKS_SEEN="$DB" "$S/asks.sh" --commit "$ROOT/runDest" >/dev/null 2>&1; rcDest=$?
[ "$rcDest" = 0 ] && [ -s "$DA" ] && [ ! -e "$DB" ] && pass "r1.1: --commit writes the destination the run read, not the committer's CM_ASKS_SEEN" || fail "r1.1 destination" "rc=$rcDest a=$([ -e "$DA" ] && echo yes || echo no) b=$([ -e "$DB" ] && echo yes || echo no)"
# 2. a directory (or a symlink to one) as destination: refused before the move, exit 1, the staged file stays
mkdir -p "$ROOT/runDir" "$ROOT/destdir"; jq -n '{}' > "$ROOT/runDir/asks-seen.json"
CM_ASKS_SEEN="$ROOT/destdir" "$S/asks.sh" --commit "$ROOT/runDir" >/dev/null 2>"$ROOT/errDir"; rcDir=$?
[ "$rcDir" = 1 ] && [ -s "$ROOT/runDir/asks-seen.json" ] && [ -z "$(ls -A "$ROOT/destdir")" ] && [ ! -e "$ROOT/runDir/asks-seen.json.done" ] && grep -q 'is a directory' "$ROOT/errDir" \
  && pass "r1.2: a directory as destination exits 1, keeps the staged file, moves nothing into it" || fail "r1.2 directory destination" "rc=$rcDir in=$(ls -A "$ROOT/destdir") $(head -c 100 "$ROOT/errDir")"
ln -s "$ROOT/destdir" "$ROOT/destlink"; mkdir -p "$ROOT/runLink"; jq -n '{}' > "$ROOT/runLink/asks-seen.json"
CM_ASKS_SEEN="$ROOT/destlink" "$S/asks.sh" --commit "$ROOT/runLink" >/dev/null 2>&1; rcLink=$?
[ "$rcLink" = 1 ] && [ -s "$ROOT/runLink/asks-seen.json" ] && [ -z "$(ls -A "$ROOT/destdir")" ] && pass "r1.2: a symlink to a directory is refused the same way" || fail "r1.2 symlink destination" "rc=$rcLink in=$(ls -A "$ROOT/destdir")"
# 3. a staged file holding more than one JSON value is damage: .bad, exit 0, the destination untouched
for variant in '[] {}' '{} {}' '{} []'; do
  tag="$(printf '%s' "$variant" | tr -c 'a-z' '_')"; mkdir -p "$ROOT/runMV$tag"; printf '%s\n' "$variant" > "$ROOT/runMV$tag/asks-seen.json"
  CM_ASKS_SEEN="$ROOT/mv-seen.json" "$S/asks.sh" --commit "$ROOT/runMV$tag" >/dev/null 2>&1; rcMV=$?
  [ "$rcMV" = 0 ] && [ -e "$ROOT/runMV$tag/asks-seen.json.bad" ] && [ ! -e "$ROOT/mv-seen.json" ] && pass "r1.3: a staged file with several JSON values ($variant) goes to .bad" || fail "r1.3 several values ($variant)" "rc=$rcMV $(ls "$ROOT/runMV$tag") seen=$([ -e "$ROOT/mv-seen.json" ] && echo written || echo none)"
done
# 5. --peek inside a live run reads the ages this run staged (one tick newer than the published file)
mkdir -p "$ROOT/runPk"; : > "$ROOT/runPk/rc"; PKSEEN="$ROOT/seen-pk.json"
CM_ASKS_SEEN="$PKSEEN" "$S/asks.sh" --json >/dev/null 2>&1                                   # published: runs 1
CM_ASKS_SEEN="$PKSEEN" CM_TICK_OUT="$ROOT/runPk" "$S/asks.sh" --json >/dev/null 2>&1         # the run's asks step: stages runs 2
JPK="$(CM_ASKS_SEEN="$PKSEEN" CM_TICK_OUT="$ROOT/runPk" "$S/asks.sh" --peek --json 2>/dev/null)"
[ "$(jq -r '[.asks[].runs] | max' <<<"$JPK")" = 2 ] && [ "$(maxruns "$PKSEEN")" = 1 ] && [ "$(maxruns "$ROOT/runPk/asks-seen.json")" = 2 ] && pass "r1.5: --peek inside a live run shows this run's staged ages and changes nothing" || fail "r1.5 peek in a live run" "peek=$(jq -c '[.asks[].runs]' <<<"$JPK") published=$(maxruns "$PKSEEN")"
JPK2="$(CM_ASKS_SEEN="$PKSEEN" "$S/asks.sh" --peek --json 2>/dev/null)"
[ "$(jq -r '[.asks[].runs] | max' <<<"$JPK2")" = 1 ] && pass "r1.5: --peek outside a run still reads the published file" || fail "r1.5 peek outside" "$(jq -c '[.asks[].runs]' <<<"$JPK2")"
# review round 2: the destination cannot be saved (a directory at asks-seen.dest): nothing is staged, a warning, exit 1, result printed
mkdir -p "$ROOT/runDD/asks-seen.dest"; : > "$ROOT/runDD/rc"
JDD="$(CM_ASKS_SEEN="$ROOT/seen-dd.json" CM_TICK_OUT="$ROOT/runDD" "$S/asks.sh" --json 2>"$ROOT/errDD")"; rcDD=$?
[ "$rcDD" != 0 ] && [ ! -e "$ROOT/runDD/asks-seen.json" ] && [ ! -e "$ROOT/seen-dd.json" ] && grep -q 'could not save the destination' "$ROOT/errDD" && [ "$(jq -r '.count' <<<"$JDD" 2>/dev/null)" -ge 1 ] \
  && pass "r2.1: a destination that cannot be saved stages nothing, warns and exits non-zero (result still printed)" || fail "r2.1 destination not saved" "rc=$rcDD staged=$([ -e "$ROOT/runDD/asks-seen.json" ] && echo yes || echo no) $(head -c 150 "$ROOT/errDD")"
# 4. a hand run: fd 8 (the tick lock) is not inherited by the CLI, and a CLI that ignores TERM is killed. The stub ignores TERM.
if command -v flock >/dev/null 2>&1; then
  BIN2="$ROOT/bin2"; mkdir -p "$BIN2"
  cat > "$BIN2/plugly" <<'STUB2'
#!/usr/bin/env bash
case "$1 $2" in
  "host list") printf '%s' '{"ok":true,"result":{"hosts":[{"kind":"local","name":"this machine"}]}}' ;;
  *) echo $$ >> "$STUBPIDS"; trap '' TERM; sleep 25 ;;
esac
STUB2
  chmod +x "$BIN2/plugly"; mkdir -p "$ROOT/home4"; : > "$ROOT/stub.pids"
  # the kill time needs the timeout cm_timeout would take (timeout when present, else gtimeout) to accept -k (the Perl alarm fallback
  # cannot stop a child that holds the pipe). It passes only when the stub really started (it wrote its pid file); no start is a failure.
  TMOCMD=""; if command -v timeout >/dev/null 2>&1; then TMOCMD=timeout; elif command -v gtimeout >/dev/null 2>&1; then TMOCMD=gtimeout; fi
  if [ -n "$TMOCMD" ] && "$TMOCMD" -k 1 1 true 2>/dev/null; then
    t0=$SECONDS
    ( unset CM_TIMEOUT_KILL_S; export CM_HOME="$ROOT/home4" CM_HOST_TIMEOUT=1 CM_ASKS_KILL_S=1 PLUGLY_CLI_COMMAND="$BIN2/plugly" STUBPIDS="$ROOT/stub.pids" CM_ASKS_SEEN="$ROOT/seen4.json"; "$S/asks.sh" --json >/dev/null 2>&1 )
    el4=$((SECONDS - t0))
    if [ ! -s "$ROOT/stub.pids" ]; then fail "r1.4 kill time" "the stub never started (no pid file), so the ${el4}s proves nothing"
    elif [ "$el4" -le 15 ]; then pass "r1.4: a CLI that ignores TERM is killed after the kill time (hand run took ${el4}s, not 25s+)"
    else fail "r1.4 kill time" "took ${el4}s"; fi
  else
    echo "SKIP r1.4 kill time: the timeout that cm_timeout uses (${TMOCMD:-none}) does not accept -k here (the lock check below still runs)"
  fi
  # the stub holds the read; the hand run is killed (SIGKILL, no trap): the lock must be free although the stub still runs
  : > "$ROOT/stub.pids"
  ( export CM_HOME="$ROOT/home4" CM_HOST_TIMEOUT=60 PLUGLY_CLI_COMMAND="$BIN2/plugly" STUBPIDS="$ROOT/stub.pids" CM_ASKS_SEEN="$ROOT/seen4b.json"; exec "$S/asks.sh" --json >/dev/null 2>&1 ) &
  APID=$!
  n=0; while [ $n -lt 100 ] && [ ! -s "$ROOT/stub.pids" ]; do sleep 0.1; n=$((n + 1)); done
  kill -KILL "$APID" 2>/dev/null; wait "$APID" 2>/dev/null
  if flock -n "$ROOT/home4/tick.lock" true 2>/dev/null; then pass "r1.4: no CLI child keeps the tick lock after a hand run dies"; else fail "r1.4 lock inherited" "the tick lock is still held after asks.sh was killed, by: $(for hp in /proc/[0-9]*; do ls -l "$hp/fd" 2>/dev/null | grep -q "home4/tick.lock" && printf '%s:%s ' "${hp#/proc/}" "$(cat "$hp/comm" 2>/dev/null)"; done)"; fi
  # stop the stub pids this test started (exact pids only: the stub, its sleep, the timeout above it)
  for sp in $(cat "$ROOT/stub.pids"); do
    for k in $(pgrep -P "$sp" 2>/dev/null); do kill -KILL "$k" 2>/dev/null; done
    tp="$(ps -o ppid= -p "$sp" 2>/dev/null | tr -d ' ')"; kill -KILL "$sp" 2>/dev/null; [ -n "$tp" ] && [ "$tp" -gt 1 ] && kill -KILL "$tp" 2>/dev/null
  done
fi
# the real runner (skipped where the runner cannot run, for example macOS without setsid and a ps sid column)
tickcfg() { printf 'schema: concertmaster.config/v1\ngithub: { org: Acme, main_repo: app }\nworktrees: { path_match: "/acme/", plugly_repo: app, never_touch: [NEVERid] }\ntick:\n  every_min: 20\n  steps:\n%s\n' "$1" > "$ROOT/tick.yaml"; }
TICKASKS='    - { name: asks, cmd: "scripts/asks.sh --json" }'
export CM_CONFIG="$ROOT/tick.yaml"; tickcfg "$TICKASKS"; mkdir -p "$ROOT/home55"
if CM_HOME="$ROOT/home55" "$S/tick-runner.sh" --preflight >"$ROOT/pre.out" 2>&1; then
  mkdir -p "$ROOT/rodir"; SEEN55R="$ROOT/rodir/seen55r.json"; export CM_ASKS_SEEN="$SEEN55R"
  runner() { CM_HOME="$ROOT/home55" "$S/tick-runner.sh" >"$1" 2>&1; }
  runner "$ROOT/t0.out"
  [ "$(maxruns "$SEEN55R")" = 1 ] && pass "guard runner: a published tick writes the ages (runs 1)" || fail "guard runner tick 0" "$(head -3 "$ROOT/t0.out")"
  # tick 1 is killed after asks.sh staged its ages in the NEW run, before it publishes
  tickcfg "$TICKASKS
    - { name: hold, cmd: \"sleep 60\" }"
  ls -1d "$ROOT"/home55/tick.d/r-* > "$ROOT/runs.before" 2>/dev/null
  ( CM_HOME="$ROOT/home55" "$S/tick-runner.sh" >"$ROOT/t1.out" 2>&1 ) &
  RPID=$!
  NEWRUN=""; n=0
  while [ $n -lt 150 ] && [ -z "$NEWRUN" ]; do
    for d in "$ROOT"/home55/tick.d/r-*; do
      [ -d "$d" ] || continue; grep -qxF -- "$d" "$ROOT/runs.before" && continue
      [ -s "$d/asks-seen.json" ] && NEWRUN="$d"
    done
    [ -n "$NEWRUN" ] || { sleep 0.2; n=$((n + 1)); }
  done
  if [ -n "$NEWRUN" ]; then pass "guard runner: the new run staged its own ages before the kill"; else fail "guard runner new run never staged ages" "waited 30s, $(head -3 "$ROOT/t1.out")"; fi
  kill -TERM "$RPID" 2>/dev/null; wait "$RPID" 2>/dev/null
  [ -n "$NEWRUN" ] && [ "$(maxruns "$SEEN55R")" = 1 ] && pass "guard runner: a tick killed before it publishes ages nothing" || fail "guard runner killed tick wrote ages" "$(maxruns "$SEEN55R")"
  tickcfg "$TICKASKS"; runner "$ROOT/t2.out"
  [ "$(maxruns "$SEEN55R")" = 2 ] && pass "guard runner: the restarted tick ages the ask once (runs 2)" || fail "guard runner replay" "runs=$(maxruns "$SEEN55R") $(head -3 "$ROOT/t2.out")"
  # a commit that cannot write (the state directory is a plain file, a failure that holds for every user): the run still
  # publishes, warns, and leaves the ages staged in it
  SD="$ROOT/rodir"; mv -- "$SD" "$ROOT/rodir.real"; : > "$SD"
  runner "$ROOT/t3.out"; rc3=$?
  PUB="$(readlink -f "$ROOT/home55/tick")"
  [ -s "$PUB/asks-seen.json" ] && grep -q 'could not write' "$ROOT/t3.out" && pass "guard runner: a failed commit warns, publishes, and leaves the ages staged" || fail "guard runner failed commit" "$(head -3 "$ROOT/t3.out") $(ls "$PUB")"
  # the next tick cannot apply them either: it stops before any step, publishes nothing, exit 3
  tickcfg '    - { name: noop, cmd: "echo noop" }'; ls -1d "$ROOT"/home55/tick.d/r-* > "$ROOT/runs.t4" 2>/dev/null
  CM_HOME="$ROOT/home55" "$S/tick-runner.sh" >"$ROOT/t4.out" 2>&1; rc4=$?
  [ "$rc4" = 3 ] && grep -q 'TICK FAILED: cannot save the ask ages' "$ROOT/t4.out" && [ "$(readlink -f "$ROOT/home55/tick")" = "$PUB" ] && [ ! -e "$PUB/asks-seen.json.done" ] \
    && pass "guard runner: a left-over file that cannot be applied stops the next tick before any step (exit 3), nothing published" || fail "guard runner stop" "rc=$rc4 $(head -3 "$ROOT/t4.out")"
  # state directory back: the tick after that applies them first (a tick with no asks step at all), the staged file is renamed done
  mv -f -- "$SD" "$ROOT/rodir.file"; mv -- "$ROOT/rodir.real" "$SD"
  STAGED="$(jq -S -c . "$PUB/asks-seen.json")"
  runner "$ROOT/t5.out"
  [ "$(jq -S -c . "$SEEN55R")" = "$STAGED" ] && [ -e "$PUB/asks-seen.json.done" ] && [ ! -e "$PUB/asks-seen.json" ] && pass "guard runner: the next tick commits the ages a published run still held, before its own steps" || fail "guard runner recovery" "$(ls "$PUB") $(head -2 "$ROOT/t5.out")"
  # a damaged left-over file must not stop every later tick: moved to .bad, warning, the tick runs
  tickcfg "$TICKASKS"; runner "$ROOT/t6.out"; PUB="$(readlink -f "$ROOT/home55/tick")"
  printf 'not json' > "$PUB/asks-seen.json"
  tickcfg '    - { name: noop, cmd: "echo noop" }'; runner "$ROOT/t7.out"; rc7=$?
  [ "$rc7" = 0 ] && [ -e "$PUB/asks-seen.json.bad" ] && [ "$(readlink -f "$ROOT/home55/tick")" != "$PUB" ] && pass "guard runner: a damaged left-over file is moved aside and the tick still runs and publishes" || fail "guard runner damaged left-over" "rc=$rc7 $(ls "$PUB") $(head -3 "$ROOT/t7.out")"
  # a hand run commits what a killed runner left staged, under the lock, before it reads
  tickcfg "$TICKASKS"; runner "$ROOT/t8.out"; PUB="$(readlink -f "$ROOT/home55/tick")"
  jq 'map_values(.runs += 10)' "$SEEN55R" > "$PUB/asks-seen.json.new"; mv -f -- "$PUB/asks-seen.json.new" "$PUB/asks-seen.json"
  top="$(jq '[.[] | .runs] | max' "$PUB/asks-seen.json")"
  JH="$(CM_HOME="$ROOT/home55" "$S/asks.sh" --json 2>/dev/null)"
  [ "$(jq -r '[.asks[].runs] | max' <<<"$JH")" = "$((top + 1))" ] && [ -e "$PUB/asks-seen.json.done" ] && pass "guard: a hand run first commits the ages a killed runner left staged, then ages once on top" || fail "guard hand run recovery" "want $((top + 1)) got $(jq -c '[.asks[].runs]' <<<"$JH")"
  # 7. the lock message names a hand asks.sh run too (the lock is held here by a plain flock holder)
  if command -v flock >/dev/null 2>&1; then
    ( exec 9>"$ROOT/home55/tick.lock"; flock -w 10 9 || exit 9; : > "$ROOT/lock7.ready"; exec sleep 20 ) & HPID=$!
    n=0; while [ $n -lt 100 ] && [ ! -e "$ROOT/lock7.ready" ]; do sleep 0.1; n=$((n + 1)); done
    runner "$ROOT/t9.out"; rc9=$?
    kill "$HPID" 2>/dev/null; wait "$HPID" 2>/dev/null
    [ "$rc9" = 4 ] && grep -q 'TICK SKIPPED: another tick or a hand asks.sh run holds' "$ROOT/t9.out" && pass "r1.7: the lock-held message also names a hand asks.sh run" || fail "r1.7 lock message" "rc=$rc9 $(head -c 200 "$ROOT/t9.out")"
  fi
  # 7. only the last rename of the commit fails (a step puts a non-empty directory where .done goes): the ages ARE saved, so the
  # warning must not say asks-seen.json is unchanged
  tickcfg "$TICKASKS
    - { name: block, cmd: 'mkdir -p \"\$CM_TICK_OUT/asks-seen.json.done/asks-seen.json/x\"' }"
  runner "$ROOT/t10.out"; PUB="$(readlink -f "$ROOT/home55/tick")"
  [ -s "$PUB/asks-seen.json" ] && [ "$(jq -S -c . "$SEEN55R")" = "$(jq -S -c . "$PUB/asks-seen.json")" ] && grep -q 'TICK WARNING' "$ROOT/t10.out" && ! grep -q 'asks-seen.json is unchanged' "$ROOT/t10.out" && grep -q 'may or may not be saved (see the asks.sh warning above)' "$ROOT/t10.out" \
    && pass "r1.7: a failed last rename warns that the ages may or may not be saved (not 'unchanged')" || fail "r1.7 commit warning" "$(grep -a 'TICK WARNING' "$ROOT/t10.out" | head -c 200)"
  # #457: the destination is a directory, so commit_run fails BEFORE any age is saved: the warning must not say they may be saved
  # already; it sends the reader to the asks.sh warning and says the staged file stays for the next tick
  rm -rf -- "$PUB/asks-seen.json.done"   # the previous case left a directory where the staged file is marked done: start clean
  tickcfg "$TICKASKS
    - { name: dirdest, cmd: 'mv -f \"$SEEN55R\" \"$SEEN55R.bak\" && mkdir \"$SEEN55R\"' }"
  runner "$ROOT/t11.out"; PUB="$(readlink -f "$ROOT/home55/tick")"
  [ -d "$SEEN55R" ] && [ -s "$PUB/asks-seen.json" ] && [ ! -e "$PUB/asks-seen.json.done" ] && grep -q 'is a directory: ages not saved' "$ROOT/t11.out" \
    && grep -q 'TICK WARNING: asks.sh --commit failed' "$ROOT/t11.out" && grep -q 'the ask ages may or may not be saved (see the asks.sh warning above); the staged file stays and the next tick applies it again' "$ROOT/t11.out" && ! grep -q 'may be saved already' "$ROOT/t11.out" \
    && pass "a destination that is a directory: the warning says the ages may or may not be saved, names the asks.sh warning, and the staged file stays" || fail "dir destination warning" "$(grep -a 'TICK WARNING\|directory' "$ROOT/t11.out" | head -c 300)"
  rmdir "$SEEN55R" 2>/dev/null; mv -f "$SEEN55R.bak" "$SEEN55R" 2>/dev/null
else
  echo "SKIP guard runner cases: tick-runner.sh --preflight fails here ($(head -c 100 "$ROOT/pre.out"))"
fi
# issue 393: one run, two different CM_ASKS_SEEN values: the second step is refused (warning, exit 1), the staged ages and the saved
# destination stay the first step's, so the ages and their destination cannot cross
mkdir -p "$ROOT/runX"; : > "$ROOT/runX/rc"
XA="$ROOT/x-a.json"; XB="$ROOT/x-b.json"
CM_ASKS_SEEN="$XA" CM_TICK_OUT="$ROOT/runX" "$S/asks.sh" --json >/dev/null 2>&1
X1="$(cat "$ROOT/runX/asks-seen.json")"; XD1="$(cat "$ROOT/runX/asks-seen.dest")"
CM_ASKS_SEEN="$XB" CM_TICK_OUT="$ROOT/runX" "$S/asks.sh" --json >/dev/null 2>"$ROOT/errX"; rcX=$?
[ "$rcX" != 0 ] && grep -q 'another destination' "$ROOT/errX" && [ "$(cat "$ROOT/runX/asks-seen.dest")" = "$XD1" ] && [ "$(cat "$ROOT/runX/asks-seen.json")" = "$X1" ] \
  && pass "393.1: a second step with another CM_ASKS_SEEN in one run is refused, the staged ages and destination stay the first step's" || fail "393.1 crossed destination" "rc=$rcX dest=$(cat "$ROOT/runX/asks-seen.dest") want=$XD1 err=$(head -c 160 "$ROOT/errX")"
CM_ASKS_SEEN="$XB" "$S/asks.sh" --commit "$ROOT/runX" >/dev/null 2>&1
[ -s "$XA" ] && [ ! -e "$XB" ] && pass "393.2: --commit after the refusal writes the first destination, never the second" || fail "393.2 commit destination" "a=$([ -e "$XA" ] && echo yes || echo no) b=$([ -e "$XB" ] && echo yes || echo no)"
# the same value twice in one run still works
mkdir -p "$ROOT/runY"; : > "$ROOT/runY/rc"
CM_ASKS_SEEN="$XA.y" CM_TICK_OUT="$ROOT/runY" "$S/asks.sh" --json >/dev/null 2>&1; rcY1=$?
CM_ASKS_SEEN="$XA.y" CM_TICK_OUT="$ROOT/runY" "$S/asks.sh" --json >/dev/null 2>&1; rcY2=$?
[ "$rcY1" = 0 ] && [ "$rcY2" = 0 ] && [ "$(cat "$ROOT/runY/asks-seen.dest")" = "$XA.y" ] && [ -s "$ROOT/runY/asks-seen.json" ] \
  && pass "393.3: the same CM_ASKS_SEEN twice in one run still stages (exit 0 both times)" || fail "393.3 same value twice" "rc1=$rcY1 rc2=$rcY2"
unset CM_ASKS_SEEN

echo "passed=$PASS failed=$FAIL"
[ "$FAIL" = 0 ]

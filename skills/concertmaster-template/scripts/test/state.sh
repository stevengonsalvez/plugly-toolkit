#!/usr/bin/env bash
# cm-test: rm-cleanup (its EXIT trap rm -rf-s its own mktemp dir; CM_TEST_KEEP_TMP=1 keeps it)
# shellcheck disable=SC2016  # check bodies are single-quoted on purpose (eval-ed later) and read variables set outside them
# state.sh (test): init makes a valid state file and never overwrites; set and get work on dotted paths under pins,
# budgets and threads and keep the shape; JSON and string values; a bad path, a credential-shaped value and a path outside
# the three sections are refused; the log names who and when and ROTATES to an archive at the configured size; check
# refuses a state path that does not exist (and a file that is not state); JSON false and null keep their type; a failed
# rename is an error; the lock keeps two writers from losing an update, a dead owner's lock is cleared, and init never
# overwrites an update made after its own check. Touches nothing outside a mktemp dir.
#
#   scripts/test/state.sh       # exit 0 when every case passes
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
SCRIPTS="$(cd "$HERE/.." && pwd)"
unset CM_ORG CM_REPO CM_PROJECT CM_OWNER_NAME CM_OWNER_ID CM_TZ CM_TZ_LABEL CM_EXCLUDE_REPOS CM_ONLY_REPOS CM_PATH_MATCH CM_SELF_WORKTREE CM_LEDGER CM_STATE_FILE CM_STATE_LOG CM_WHO
ROOT="$(mktemp -d "${TMPDIR:-/tmp}/cm-state.XXXXXX")" || { echo "cannot create a temp dir" >&2; exit 1; }
[ -n "$ROOT" ] && [ -d "$ROOT" ] || { echo "temp dir missing" >&2; exit 1; }
trap '[ "${CM_TEST_KEEP_TMP:-}" = 1 ] && echo "cm-test: CM_TEST_KEEP_TMP set, kept $ROOT" >&2 || rm -rf -- "${ROOT:?}"' EXIT
command -v jq >/dev/null 2>&1 || { echo "missing dependency: jq" >&2; exit 1; }
command -v yq >/dev/null 2>&1 || { echo "missing dependency: yq" >&2; exit 1; }
export HOME="$ROOT/home" CM_HOME="$ROOT/cm"
mkdir -p "$HOME" "$CM_HOME"
{ cat "$HERE/fixtures/config.test.yaml"; printf 'state:\n  log_max_bytes: 200\n'; } > "$ROOT/c.yaml"; export CM_CONFIG="$ROOT/c.yaml"
PASS=0; FAIL=0
ok() { PASS=$((PASS + 1)); printf 'PASS %s\n' "$1"; }
bad() { FAIL=$((FAIL + 1)); printf 'FAIL %s\n' "$1"; }
check() { if (eval "$2"); then ok "$1"; else bad "$1"; fi; }
# waitfor <file>: wait up to 10s for a file to appear (the test-only gates of state.sh touch <prefix>.ready)
waitfor() { local n=0; while [ ! -e "$1" ] && [ "$n" -lt 100 ]; do sleep 0.1; n=$((n + 1)); done; [ -e "$1" ]; }
S="$SCRIPTS/state.sh"
F="$CM_HOME/state.json"; L="$CM_HOME/state.log"; A="$CM_HOME/state-archive"

echo "--- the tick refuses a path that does not exist"
OUT="$("$S" check)"; RC=$?
check "check: no state file: exit 1 and the path is named" '[ "$RC" = 1 ] && grep -q "the state path does not exist: $F" <<<"$OUT"'
check "get and set refuse too, and create nothing" '"$S" get pins.x >/dev/null 2>&1; A1=$?; "$S" set pins.x 1 >/dev/null 2>&1; A2=$?; [ "$A1" = 1 ] && [ "$A2" = 1 ] && [ ! -e "$F" ]'
CM_STATE_FILE="$ROOT/nodir/deeper/state.json" "$S" check >/dev/null; check "a state path in a directory that does not exist is refused" '[ "$?" = 1 ]'
printf '{"hello":"world"}\n' > "$ROOT/other.json"
CM_STATE_FILE="$ROOT/other.json" "$S" check >/dev/null; check "a file that is not a state file is refused" '[ "$?" = 1 ]'

{ cat "$HERE/fixtures/config.test.yaml"; printf 'state:\n  path: "~/tilde-state.json"\n'; } > "$ROOT/tilde.yaml"
check "a ~/ path in the config is expanded under HOME" 'CM_CONFIG="$ROOT/tilde.yaml" "$S" init >/dev/null && [ -f "$HOME/tilde-state.json" ]'

echo "--- init, set, get"
"$S" init >/dev/null
check "init writes the empty shape and check passes" '"$S" check >/dev/null && [ "$(jq -c . "$F")" = "{\"version\":1,\"pins\":{},\"budgets\":{},\"threads\":{}}" ]'
"$S" set pins.release v1.2.3 >/dev/null; "$S" set budgets.lane-a.hours 12 >/dev/null; "$S" set threads.t1 '{"title":"open ask","owner":"lane-a"}' >/dev/null
check "a string, a number and an object are stored with their types" '[ "$("$S" get pins.release)" = "\"v1.2.3\"" ] && [ "$("$S" get budgets.lane-a.hours)" = 12 ] && [ "$("$S" get threads.t1.owner)" = "\"lane-a\"" ]'
check "get with no path prints the whole file" '[ "$("$S" get | jq -r ".pins.release")" = v1.2.3 ]'
check "init does not overwrite an existing state" '"$S" init >/dev/null && [ "$("$S" get pins.release)" = "\"v1.2.3\"" ]'
check "a missing value is exit 1" '"$S" get pins.nothing >/dev/null 2>&1; [ "$?" = 1 ]'
TOK="ghp_$(printf 'a%.0s' $(seq 1 36))"   # built at run time: no token-shaped literal in the file
"$S" set ../x 1 >/dev/null 2>&1; A1=$?; "$S" set version 2 >/dev/null 2>&1; A2=$?; "$S" set pins 1 >/dev/null 2>&1; A3=$?; "$S" set pins.tok "$TOK" >/dev/null 2>&1; A4=$?; "$S" set 'pins.a b' 1 >/dev/null 2>&1; A5=$?
check "a path outside the sections, a bare section, a bad path and a credential-shaped value are refused" '[ "$A1" = 2 ] && [ "$A2" = 2 ] && [ "$A3" = 2 ] && [ "$A4" = 1 ] && [ "$A5" = 2 ]'
check "the shape survived all of them" '"$S" check >/dev/null && ! grep -q "$TOK" "$F"'

echo "--- JSON false and null keep their type"
"$S" set pins.f false >/dev/null; "$S" set pins.n null >/dev/null; "$S" set pins.t true >/dev/null; "$S" set pins.e "" >/dev/null; "$S" set pins.v v1.2.3 >/dev/null
check "false and null are stored as JSON, not as strings" '[ "$(jq -c ".pins.f" "$F")" = false ] && [ "$(jq -c ".pins.n" "$F")" = null ] && [ "$(jq -c ".pins | has(\"n\")" "$F")" = true ] && [ "$(jq -c ".pins.t" "$F")" = true ]'
check "an empty value and a non-JSON value stay strings" '[ "$(jq -c ".pins.e" "$F")" = "\"\"" ] && [ "$(jq -c ".pins.v" "$F")" = "\"v1.2.3\"" ]'
check "get of a stored false prints false and exits 0" 'OUT="$("$S" get pins.f)"; [ "$?" = 0 ] && [ "$OUT" = false ]'
check "get of a stored null prints null and exits 0" 'OUT="$("$S" get pins.n)"; [ "$?" = 0 ] && [ "$OUT" = null ]'
check "get of a path that does not exist still exits 1 and says so" 'ERR="$("$S" get pins.nope 2>&1 >/dev/null)"; [ "$?" = 1 ] && grep -q "no value at pins.nope" <<<"$ERR" && "$S" get pins.f.x >/dev/null 2>&1; [ "$?" = 1 ]'

echo "--- the lock: no lost update, a dead owner is cleared, a live owner is waited for"
G="$ROOT/g-set"
CM_TEST=1 CM_STATE_GATE_HELD="$G" "$S" set pins.held 1 >/dev/null 2>&1 & PA=$!
waitfor "$G.ready"; R1=$?
"$S" set pins.other 2 >/dev/null 2>&1 & PB=$!
sleep 0.5; : > "$G.go"
wait "$PA"; RA=$?; wait "$PB"; RB=$?
check "two concurrent sets on different keys: both keys survive (fails with the lock removed)" '[ "$R1" = 0 ] && [ "$RA" = 0 ] && [ "$RB" = 0 ] && [ "$("$S" get pins.held)" = 1 ] && [ "$("$S" get pins.other)" = 2 ]'
check "the lock and its temp files are gone afterwards" '[ ! -e "$F.lock" ] && [ -z "$(ls "$CM_HOME" | grep "^state.json\." )" ]'

DEAD="$(sh -c 'echo $$')"
mkdir "$F.lock" && printf '%s\n' "$DEAD" > "$F.lock/pid"
check "a lock left by a dead owner is cleared and the write goes through" '"$S" set pins.after-dead 1 >/dev/null 2>&1 && [ "$("$S" get pins.after-dead)" = 1 ] && [ ! -e "$F.lock" ]'
mkdir "$F.lock" && printf '%s\n' "$DEAD" > "$F.lock/pid"
"$S" set pins.d1 1 >/dev/null 2>&1 & PA=$!; "$S" set pins.d2 2 >/dev/null 2>&1 & PB=$!
wait "$PA"; RA=$?; wait "$PB"; RB=$?
check "two writers finding the same dead lock both succeed and both keys are stored" '[ "$RA" = 0 ] && [ "$RB" = 0 ] && [ "$("$S" get pins.d1)" = 1 ] && [ "$("$S" get pins.d2)" = 2 ] && [ ! -e "$F.lock" ]'
mkdir "$F.lock" && printf '%s\n' "$$" > "$F.lock/pid"
ERR="$(CM_STATE_LOCK_TRIES=2 "$S" set pins.live 1 2>&1)"; RC=$?
check "a lock held by a live owner is refused after the wait, naming the lock, and left in place" '[ "$RC" = 1 ] && grep -q "$F.lock" <<<"$ERR" && [ -e "$F.lock/pid" ] && ! "$S" get pins.live >/dev/null 2>&1'
rm -f "$F.lock/pid"; rmdir "$F.lock"

echo "--- a failed rename is an error, init goes through a rename under the lock"
mkdir "$ROOT/fakebin"; REALMV="$(command -v mv)"; export REALMV
printf '#!/bin/sh\nfor a; do d="$a"; done\ncase "$d" in */state.json) exit 1 ;; esac\nexec "$REALMV" "$@"\n' > "$ROOT/fakebin/mv"; chmod +x "$ROOT/fakebin/mv"
BEFORE="$(cat "$F")"
OUT="$(PATH="$ROOT/fakebin:$PATH" "$S" set pins.lost 1 2>&1)"; RC=$?
check "set: a failed rename exits non-zero, does not say 'set', keeps the file and leaves no temp file or lock" '[ "$RC" != 0 ] && ! grep -q "^state: set" <<<"$OUT" && [ "$(cat "$F")" = "$BEFORE" ] && [ ! -e "$F.lock" ] && [ -z "$(ls "$CM_HOME" | grep "^state.json\." )" ]'
FI="$ROOT/fresh/state.json"
OUT="$(PATH="$ROOT/fakebin:$PATH" CM_STATE_FILE="$FI" "$S" init 2>&1)"; RC=$?
check "init: a failed write exits non-zero and leaves no empty or partial state file, temp file or lock" '[ "$RC" != 0 ] && ! grep -q "created" <<<"$OUT" && [ ! -e "$FI" ] && [ -z "$(ls "$ROOT/fresh" | grep "^state.json\.")" ]'
CM_STATE_FILE="$FI" "$S" init >/dev/null; check "init without the failure still creates a valid state" 'CM_STATE_FILE="$FI" "$S" check >/dev/null'
FJ="$ROOT/race/state.json"; G="$ROOT/g-init"
CM_TEST=1 CM_STATE_GATE_PRELOCK="$G" CM_STATE_FILE="$FJ" "$S" init >/dev/null 2>&1 & PA=$!
waitfor "$G.ready"; R1=$?
CM_STATE_FILE="$FJ" "$S" init >/dev/null 2>&1; CM_STATE_FILE="$FJ" "$S" set pins.x 1 >/dev/null 2>&1
: > "$G.go"; wait "$PA"; RA=$?
check "an init that checked before another init and a set does not overwrite the update (fails without the re-check under the lock)" '[ "$R1" = 0 ] && [ "$RA" = 0 ] && [ "$(CM_STATE_FILE="$FJ" "$S" get pins.x)" = 1 ]'

echo "--- the log and its rotation"
CM_WHO=lane-a "$S" log "pinned the release"; sleep 1
check "a log line: time, who, text" '[ "$(wc -l < "$L" | tr -d " ")" = 1 ] && grep -Eq "^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]+Z lane-a pinned the release$" "$L"'
NL=$'\n'
check "the default writer is concertmaster; control characters become spaces" '"$S" log "line${NL}two" && tail -n 1 "$L" | grep -q " concertmaster line two$"'
check "a credential-shaped log text is refused and not written" 'N="$(wc -l < "$L" | tr -d " ")"; "$S" log "token $TOK" >/dev/null 2>&1; [ "$?" = 1 ] && [ "$(wc -l < "$L" | tr -d " ")" = "$N" ]'
for i in 1 2 3 4 5 6; do CM_WHO=lane-a "$S" log "filler entry number $i to grow the log past the limit of 200 bytes"; done
check "past log_max_bytes the log rotated: an archive exists and the live log is smaller than the limit plus one line" '[ "$(ls "$A" | wc -l | tr -d " ")" -ge 1 ] && [ "$(wc -c < "$L" | tr -d " ")" -lt 400 ]'
check "no line was lost across the rotation" '[ "$(cat "$A"/*.log "$L" | wc -l | tr -d " ")" = 8 ]'
check "the archive holds the oldest line" 'head -qn 1 "$A"/*.log | sort | head -n 1 | grep -q "lane-a pinned the release"'
"$S" log "" >/dev/null 2>&1; A1=$?; "$S" log "$(printf 'x%.0s' $(seq 1 501))" >/dev/null 2>&1; A2=$?
check "an empty and an over-long log text are refused" '[ "$A1" = 2 ] && [ "$A2" = 1 ]'
"$S" frobnicate >/dev/null 2>&1; check "an unknown subcommand exits 2" '[ "$?" = 2 ]'

echo "--- a BSD mv (stock macOS) that refuses -T: the lock falls back to a plain rename (#300)"
mkdir -p "$ROOT/bsdbin"; BSDMV="$(command -v mv)"; export BSDMV
printf '#!/bin/sh\nfor a; do case "$a" in --) break ;; -*T*) echo "mv: illegal option -- T" >&2; echo "usage: mv [-f | -i | -n] [-hv] source target" >&2; exit 64 ;; esac; done\nexec "$BSDMV" "$@"\n' > "$ROOT/bsdbin/mv"; chmod +x "$ROOT/bsdbin/mv"
check "with a BSD mv the write goes through and the lock is gone (probe captured, not piped under pipefail)" 'PATH="$ROOT/bsdbin:$PATH" "$S" set pins.bsd 1 >/dev/null 2>&1 && [ "$("$S" get pins.bsd)" = 1 ] && [ -z "$(ls -d "$CM_HOME"/*.lock* 2>/dev/null)" ]'

echo "--- lock follow-ups (#325)"
mkdir "$F.lock"
check "with a BSD mv an empty lock folder (left when two plain renames race) is cleared and the write goes through" 'PATH="$ROOT/bsdbin:$PATH" CM_STATE_LOCK_TRIES=3 "$S" set pins.bsdempty 1 >/dev/null 2>&1 && [ "$("$S" get pins.bsdempty)" = 1 ] && [ -z "$(ls -d "$CM_HOME"/*.lock* 2>/dev/null)" ]'
rmdir "$F.lock" 2>/dev/null
# a grep that fails on the probe's match (missing, or no temp file for a herestring): the probe must still read BSD
mkdir -p "$ROOT/badgrep"; REALGREP="$(command -v grep)"; export REALGREP
printf '#!/bin/sh\ncase "$*" in *"illegal option"*) exit 2 ;; esac\nexec "$REALGREP" "$@"\n' > "$ROOT/badgrep/grep"; chmod +x "$ROOT/badgrep/grep"
check "with a BSD mv and a failing grep the probe still reads BSD and the write goes through" 'PATH="$ROOT/badgrep:$ROOT/bsdbin:$PATH" CM_STATE_LOCK_TRIES=3 "$S" set pins.bsdgrep 1 >/dev/null 2>&1 && [ "$("$S" get pins.bsdgrep)" = 1 ]'
# W1 reads a dead owner and stops; another writer breaks that lock and holds it (a live pid); W1 renames aside and stops again;
# a third writer comes now. It must be refused: the live owner still holds the lock.
DEAD2="$(sh -c 'echo $$')"; mkdir "$F.lock"; printf '%s\n' "$DEAD2" > "$F.lock/pid"
sleep 30 & LIVE2=$!
GS="$ROOT/g-stale"; GB="$ROOT/g-broken"
CM_TEST=1 CM_STATE_GATE_STALE="$GS" CM_STATE_GATE_BROKEN="$GB" CM_STATE_LOCK_TRIES=3 "$S" set pins.w1 1 >/dev/null 2>&1 & W1=$!
waitfor "$GS.ready"; RS=$?
rm -f "$F.lock/pid"; rmdir "$F.lock"; mkdir "$F.lock"; printf '%s\n' "$LIVE2" > "$F.lock/pid"
: > "$GS.go"; waitfor "$GB.ready"; RB=$?
ERR3="$(CM_STATE_LOCK_TRIES=3 "$S" set pins.w3 1 2>&1 >/dev/null)"; R3=$?
: > "$GB.go"; wait "$W1"; RW1=$?
check "a stale-lock break lets no third writer in while a live owner's pid is aside, and leaves that lock as it was (fails when the lock folder is renamed aside)" '[ "$RS" = 0 ] && [ "$RB" = 0 ] && [ "$R3" = 1 ] && grep -q "an unknown writer" <<<"$ERR3" && ! "$S" get pins.w3 >/dev/null 2>&1 && [ "$(head -n 1 "$F.lock/pid" 2>/dev/null)" = "$LIVE2" ] && [ "$RW1" = 1 ]'
kill "$LIVE2" 2>/dev/null; wait "$LIVE2" 2>/dev/null; rm -rf "${F:?}.lock"
# a breaker that died with the pid aside left only pid.stale.<its pid>.<n>: once it is gone the pid goes back, so a dead owner is
# broken and a live one is waited for, never an unknown writer forever
DB="$(sh -c 'echo $$')"; DO="$(sh -c 'echo $$')"; mkdir "$F.lock"; printf '%s\n' "$DO" > "$F.lock/pid.stale.$DB.1"
check "a lock left with only a dead breaker's aside pid of a dead owner is healed and the write goes through" 'CM_STATE_LOCK_TRIES=3 "$S" set pins.healed 1 >/dev/null 2>&1 && [ "$("$S" get pins.healed)" = 1 ] && [ -z "$(ls -d "$CM_HOME"/*.lock* 2>/dev/null)" ]'
sleep 30 & LIVE4=$!; mkdir "$F.lock"; printf '%s\n' "$LIVE4" > "$F.lock/pid.stale.$DB.1"
ERR4="$(CM_STATE_LOCK_TRIES=3 "$S" set pins.healed2 1 2>&1 >/dev/null)"; R4=$?
check "...and one whose aside pid is a live owner is put back and waited for (refused naming that pid)" '[ "$R4" = 1 ] && grep -q "pid $LIVE4, which is running" <<<"$ERR4" && [ "$(head -n 1 "$F.lock/pid")" = "$LIVE4" ] && [ -z "$(ls "$F.lock" | grep stale)" ]'
kill "$LIVE4" 2>/dev/null; wait "$LIVE4" 2>/dev/null; rm -rf "${F:?}.lock"
# the probe reads any letter case, as grep -i did
mkdir -p "$ROOT/capsbin"; printf '#!/bin/sh\nfor a; do case "$a" in --) break ;; -*T*) echo "MV: ILLEGAL OPTION -- T" >&2; exit 64 ;; esac; done\nexec "$BSDMV" "$@"\n' > "$ROOT/capsbin/mv"; chmod +x "$ROOT/capsbin/mv"
check "a BSD mv whose message is in capitals is still read as BSD and the write goes through" 'PATH="$ROOT/capsbin:$PATH" CM_STATE_LOCK_TRIES=3 "$S" set pins.caps 1 >/dev/null 2>&1 && [ "$("$S" get pins.caps)" = 1 ]'
# two BSD writers at once, 10 writes each: every key is stored and no lock folder is left
for w in a b; do ( for i in 1 2 3 4 5 6 7 8 9 10; do PATH="$ROOT/bsdbin:$PATH" "$S" set "pins.c$w$i" 1 >/dev/null 2>&1 || echo "failed $w$i"; done ) > "$ROOT/cont.$w" & done; wait
check "two BSD writers at once: all 20 keys stored, no write failed, no lock left" '[ ! -s "$ROOT/cont.a" ] && [ ! -s "$ROOT/cont.b" ] && [ "$(for w in a b; do for i in 1 2 3 4 5 6 7 8 9 10; do "$S" get "pins.c$w$i"; done; done | grep -c "^1$")" = 20 ] && [ -z "$(ls -d "$CM_HOME"/*.lock* 2>/dev/null)" ]'
# a dead breaker's aside pid in a lock folder that cannot be written: the heal fails and the write is refused after the tries,
# never spun on
DB="$(sh -c 'echo $$')"; DO="$(sh -c 'echo $$')"; mkdir "$F.lock"; printf '%s\n' "$DO" > "$F.lock/pid.stale.$DB.1"; chmod 500 "$F.lock"
if [ -w "$F.lock" ]; then echo "SKIP the unwritable lock folder case: this user can write a mode 500 folder"; else
  timeout 60 env CM_STATE_LOCK_TRIES=3 "$S" set pins.ro 1 >/dev/null 2>&1; A=$?
  check "a lock folder that cannot be written, holding only a dead breaker's aside pid, is refused after the tries (exit 1, not spun on)" '[ "$A" = 1 ] && ! "$S" get pins.ro >/dev/null 2>&1'
fi
chmod 700 "$F.lock"; rm -rf "${F:?}.lock"
# an EMPTY pid beside a dead breaker's aside pid: nothing is healed, so the try is counted and the write is refused, never spun on
DB="$(sh -c 'echo $$')"; mkdir "$F.lock"; : > "$F.lock/pid"; printf '%s\n' "$DB" > "$F.lock/pid.stale.$DB.1"
timeout 12 env CM_STATE_LOCK_TRIES=3 "$S" set pins.emptypid 1 >/dev/null 2>&1; A=$?
check "a lock whose pid is empty, beside a dead breaker's aside pid, is refused after the tries (exit 1, not spun on)" '[ "$A" = 1 ] && ! "$S" get pins.emptypid >/dev/null 2>&1'
rm -rf "${F:?}.lock"
# a dead owner's lock in a folder that cannot be written: the stale break moves nothing, so the pass counts and the write is
# refused after the tries, saying the pid is not running, never spun on
DO3="$(sh -c 'echo $$')"; mkdir "$F.lock"; printf '%s\n' "$DO3" > "$F.lock/pid"; chmod 500 "$F.lock"
if [ -w "$F.lock" ]; then echo "SKIP the unwritable stale lock case: this user can write a mode 500 folder"; else
  ERR7="$(timeout 60 env CM_STATE_LOCK_TRIES=3 "$S" set pins.stuck3 1 2>&1 >/dev/null)"; A=$?
  check "a dead owner's lock in a folder that cannot be written is refused after the tries, saying the pid is not running (exit 1, not spun on)" '[ "$A" = 1 ] && grep -q "pid $DO3, which is not running" <<<"$ERR7" && ! "$S" get pins.stuck3 >/dev/null 2>&1'
fi
chmod 700 "$F.lock"; rm -rf "${F:?}.lock"

# under umask 0400 the lock's own pid file must still be readable by its owner: the write succeeds and no lock is left behind (#350)
( umask 0400; timeout 60 env CM_STATE_LOCK_TRIES=3 "$S" set pins.um 1 >/dev/null 2>&1 ); A=$?
check "umask 0400: the write succeeds and the lock is released (none left behind)" '[ "$A" = 0 ] && [ ! -e "$F.lock" ]'
chmod -R u+rwx "$F.lock" 2>/dev/null; rm -rf "${F:?}.lock"
# the same umask for the other writers of the state: init, check, the credential check and the log rotation (own state and log files)
UM="$ROOT/um"; mkdir -p "$UM"; ARCHD="$UM/state-archive"
um() { ( umask 0400; CM_STATE_FILE="$UM/state.json" CM_STATE_LOG="$UM/state.log" timeout 60 "$S" "$@" ); }
um init >/dev/null 2>&1; AU=$?
check "umask 0400: init writes a state file that check can read back" '[ "$AU" = 0 ] && um check >/dev/null 2>&1'
check "umask 0400: a credential-shaped value is refused and not stored (the check can read its input)" 'um set pins.sec "$TOK" >/dev/null 2>&1; [ "$?" = 1 ] && ! grep -qF "$TOK" "$UM/state.json"'
NA0="$(ls "$ARCHD" 2>/dev/null | wc -l | tr -d ' ')"
for i in 1 2 3 4 5 6; do um log "filler entry number $i to grow the log past the limit of 200 bytes" >/dev/null 2>&1; done
check "umask 0400: the log is readable by its writer, so it rotates past its limit" '[ "$(ls "$ARCHD" 2>/dev/null | wc -l | tr -d " ")" -gt "$NA0" ]'
chmod -R u+rwx "$UM" 2>/dev/null

# a pid file that says 0 names no process (kill -0 0 signals our own process group): the lock is a leftover and is cleared
mkdir "$F.lock"; printf '0\n' > "$F.lock/pid"
timeout 60 env CM_STATE_LOCK_TRIES=3 "$S" set pins.zero 1 >/dev/null 2>&1; A=$?
check "a lock whose pid file says 0 is cleared and the write goes through" '[ "$A" = 0 ] && [ ! -e "$F.lock" ]'
rm -rf "${F:?}.lock"
# kill_de: kill as under a translated LC_MESSAGES: its EPERM message has no "not permitted" (with `kill_de c`, unless LC_ALL=C;
# without, not even then). ps_fail: a ps that sees nothing (/proc mounted hidepid, a ps without -p such as BusyBox).
# Both exported, so the script under test uses them
kill_de() { export KILL_DE_C="${1:-}"; kill() { builtin kill "$@" 2>/dev/null && return 0; [ -n "${KILL_DE_C:-}" ] && [ "${LC_ALL:-}" = C ] && { builtin kill "$@"; return; }; echo "bash: kill: ($2) - Vorgang nicht zulaessig" >&2; return 1; }; export -f kill; }
ps_fail() { ps() { return 1; }; export -f ps; }
# kill_late: a kill -0 that fails in the user's locale and succeeds when asked again in the C locale (the pid became one
# this user may signal between the two asks). Exported like the two above
kill_late() { unset LC_ALL; kill() { [ "${LC_ALL:-}" = C ]; }; export -f kill; }
# a pid written with leading zeros is the pid kill reads (01 is pid 1, always running): held, never cleared
mkdir "$F.lock"; printf '01\n' > "$F.lock/pid"
ERR8="$(timeout 60 env CM_STATE_LOCK_TRIES=3 "$S" set pins.lead0 1 2>&1 >/dev/null)"; A=$?
check "a lock whose pid file says 01 is pid 1's: kept, and the write is refused as running (exit 1)" '[ "$A" = 1 ] && grep -q "pid 01, which is running" <<<"$ERR8" && [ "$(cat "$F.lock/pid" 2>/dev/null)" = 01 ]'
rm -rf "${F:?}.lock"
# a dead pid for which the C-locale retry of kill -0 succeeds (ps seeing nothing) is running: the lock is kept
DO8="$(sh -c 'echo $$')"; mkdir "$F.lock"; printf '%s\n' "$DO8" > "$F.lock/pid"
ERR8="$(kill_late; ps_fail; timeout 60 env CM_STATE_LOCK_TRIES=3 "$S" set pins.late 1 2>&1 >/dev/null)"; A=$?
check "a holder whose kill -0 succeeds on the C-locale retry is running: kept, and the write is refused (exit 1)" '[ "$A" = 1 ] && grep -q "pid $DO8, which is running" <<<"$ERR8" && [ "$(cat "$F.lock/pid" 2>/dev/null)" = "$DO8" ]'
rm -rf "${F:?}.lock"
# state.sh beside an older lib.sh without cm_pid_alive refuses to run, and a live holder's lock stays
OLD="$ROOT/oldlib"; mkdir -p "$OLD"; cp -R "$SCRIPTS/." "$OLD/"; awk '/^cm_pid_alive\(\) \{/ {s = 1} !s {print} s && /^\}/ {s = 0}' "$SCRIPTS/lib.sh" > "$OLD/lib.sh"
sleep 60 & LV=$!; mkdir "$F.lock"; printf '%s\n' "$LV" > "$F.lock/pid"
ERR8="$(timeout 60 env CM_STATE_LOCK_TRIES=3 "$OLD/state.sh" set pins.oldlib 1 2>&1 >/dev/null)"; A=$?
check "beside a lib.sh without cm_pid_alive state.sh refuses (exit 1) and leaves a live holder's lock" '! grep -q "^cm_pid_alive()" "$OLD/lib.sh" && [ "$A" = 1 ] && grep -q "lib.sh has no cm_pid_alive" <<<"$ERR8" && [ "$(cat "$F.lock/pid" 2>/dev/null)" = "$LV" ] && [ "$(jq -r ".pins.oldlib // \"none\"" "$F")" = none ]'
kill "$LV" 2>/dev/null; wait "$LV" 2>/dev/null; rm -rf "${F:?}.lock"
# a live pid this user may not signal (kill -0 fails with EPERM; pid 1 here) is running, wherever lock() meets it: as the holder,
# as the breaker that left an aside file, and as the pid a breaker finds aside after a fresh lock took a stale one's place
if kill -0 1 2>/dev/null || ! ps -p 1 >/dev/null 2>&1; then echo "SKIP the other-user pid cases: kill -0 1 does not fail with EPERM here"; else
  mkdir "$F.lock"; printf '1\n' > "$F.lock/pid"
  ERR8="$(timeout 60 env CM_STATE_LOCK_TRIES=3 "$S" set pins.other1 1 2>&1 >/dev/null)"; A=$?
  check "a live holder owned by another user keeps its lock, and the write is refused after the tries as running (exit 1)" '[ "$A" = 1 ] && grep -q "pid 1, which is running" <<<"$ERR8" && [ "$(cat "$F.lock/pid" 2>/dev/null)" = 1 ] && [ -z "$(ls -A "$F.lock" | grep -vx pid)" ]'
  rm -rf "${F:?}.lock"
  DO8="$(sh -c 'echo $$')"; mkdir "$F.lock"; printf '%s\n' "$DO8" > "$F.lock/pid.stale.1.7"
  ERR8="$(timeout 60 env CM_STATE_LOCK_TRIES=3 "$S" set pins.other2 1 2>&1 >/dev/null)"; A=$?
  check "...an aside file whose breaker is another user's live pid is left alone, and the write is refused (exit 1)" '[ "$A" = 1 ] && [ -f "$F.lock/pid.stale.1.7" ] && [ ! -e "$F.lock/pid" ]'
  rm -rf "${F:?}.lock"
  DO8="$(sh -c 'echo $$')"; mkdir "$F.lock"; printf '%s\n' "$DO8" > "$F.lock/pid"; G8="$ROOT/g-eperm"
  CM_TEST=1 CM_STATE_GATE_STALE="$G8" CM_STATE_LOCK_TRIES=3 timeout 60 "$S" set pins.other3 1 >/dev/null 2>&1 & W8=$!
  waitfor "$G8.ready"; RG=$?
  rm -f "$F.lock/pid"; printf '1\n' > "$F.lock/pid"; : > "$G8.go"; wait "$W8"; A=$?
  check "...and a breaker that finds another user's live pid aside puts it back, and its write is refused (exit 1)" '[ "$RG" = 0 ] && [ "$A" = 1 ] && [ "$(cat "$F.lock/pid" 2>/dev/null)" = 1 ] && [ -z "$(ls -A "$F.lock" | grep -vx pid)" ]'
  rm -rf "${F:?}.lock"
  mkdir "$F.lock"; printf '1\n' > "$F.lock/pid"
  ERR8="$(kill_de; timeout 60 env CM_STATE_LOCK_TRIES=3 "$S" set pins.other4 1 2>&1 >/dev/null)"; A=$?
  check "...and so it is when kill speaks another language (ps -p sees the pid, so kill's message is never read)" '[ "$A" = 1 ] && grep -q "pid 1, which is running" <<<"$ERR8" && [ "$(cat "$F.lock/pid" 2>/dev/null)" = 1 ] && [ -z "$(ls -A "$F.lock" | grep -vx pid)" ]'
  rm -rf "${F:?}.lock"
  mkdir "$F.lock"; printf '1\n' > "$F.lock/pid"
  ERR8="$(kill_de c; ps_fail; timeout 60 env CM_STATE_LOCK_TRIES=3 "$S" set pins.other5 1 2>&1 >/dev/null)"; A=$?
  check "...and so it is when ps cannot see it either (kill's EPERM read in the C locale)" '[ "$A" = 1 ] && grep -q "pid 1, which is running" <<<"$ERR8" && [ "$(cat "$F.lock/pid" 2>/dev/null)" = 1 ] && [ -z "$(ls -A "$F.lock" | grep -vx pid)" ]'
  rm -rf "${F:?}.lock"
  DO8="$(sh -c 'echo $$')"; mkdir "$F.lock"; printf '%s\n' "$DO8" > "$F.lock/pid"
  ERR8="$(kill_de c; ps_fail; timeout 60 env CM_STATE_LOCK_TRIES=3 "$S" set pins.other6 1 2>&1 >/dev/null)"; A=$?
  check "...while a dead pid with ps seeing nothing is still dead: its lock is cleared and the write goes through" '[ "$A" = 0 ] && [ ! -e "$F.lock" ]'
  rm -rf "${F:?}.lock"
fi

printf '\n%s passed, %s failed\n' "$PASS" "$FAIL"
[ "$FAIL" = 0 ]

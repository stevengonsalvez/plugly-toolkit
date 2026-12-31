#!/usr/bin/env bash
# cm-test: rm-cleanup (its EXIT trap rm -rf-s its own mktemp dir; CM_TEST_KEEP_TMP=1 keeps it)
# shellcheck disable=SC2016  # check bodies are single-quoted on purpose
# umask-locks.sh (test): the lock folders and files of lane-health.sh (take_mkdir_lock), codemode-recover.sh (take_lock) and of state.sh and review-round.sh (the
# prep folder of take) under a hostile umask. Under umask 0400 a plain mkdir and redirect leave a folder and a pid file its owner
# cannot read, so a lock reads as foreign or stale; and a write that fails on a full disk must not leave the prep folder behind.
# The other writers (cm_ledger_lock, followups.sh, stall.sh) are covered in ledger-write.sh, followups-escalate.sh and stall.sh. Touches nothing outside a mktemp dir.
#
#   scripts/test/umask-locks.sh       # exit 0 when every case passes
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
SCRIPTS="$(cd "$HERE/.." && pwd)"
command -v timeout >/dev/null 2>&1 || { echo "missing dependency: timeout" >&2; exit 1; }
unset CM_ORG CM_REPO CM_PROJECT CM_OWNER_NAME CM_OWNER_ID CM_TZ CM_TZ_LABEL CM_EXCLUDE_REPOS CM_ONLY_REPOS CM_PATH_MATCH
ROOT="$(mktemp -d "${TMPDIR:-/tmp}/cm-umask.XXXXXX")" || { echo "cannot create a temp dir" >&2; exit 1; }
[ -n "$ROOT" ] && [ -d "$ROOT" ] || { echo "temp dir missing" >&2; exit 1; }
trap '[ "${CM_TEST_KEEP_TMP:-}" = 1 ] && echo "cm-test: CM_TEST_KEEP_TMP set, kept $ROOT" >&2 || rm -rf -- "${ROOT:?}"' EXIT
command -v jq >/dev/null 2>&1 || { echo "missing dependency: jq" >&2; exit 1; }
export HOME="$ROOT/home" CM_HOME="$ROOT/cm"
mkdir -p "$HOME" "$CM_HOME"
PASS=0; FAIL=0
ok() { PASS=$((PASS + 1)); printf 'PASS %s\n' "$1"; }
bad() { FAIL=$((FAIL + 1)); printf 'FAIL %s\n' "$1"; }
check() { if (eval "$2"); then ok "$1"; else bad "$1"; fi; }

# lane-health.sh take_mkdir_lock, taken out of the script (codemode-recover.sh take_lock and drop_lock below)
# shellcheck disable=SC1091
. "$SCRIPTS/lib.sh"
eval "$(sed -n '/^take_mkdir_lock() {/,/^}/p' "$SCRIPTS/lane-health.sh")"
LD="$ROOT/lh.lock"
( umask 0400; take_mkdir_lock "$LD" 'bash' ); RC=$?
check "lane-health lock under umask 0400: taken (its own pid is readable)" '[ "$RC" = 0 ]'
check "...the folder is 0700" '[ "$(ls -ld -- "$LD" | cut -c1-10)" = "drwx------" ]'
check "...and the pid file is readable and names the holder" '[ "$(cat "$LD/pid" 2>/dev/null)" = "$$" ]'

# codemode-recover.sh take_lock and drop_lock: the owner must read its own pid, or drop_lock leaves the lock behind
# shellcheck disable=SC2034  # read by the eval-ed take_lock
LOCKS_HELD=()
eval "$(sed -n '/^drop_lock() {/p' "$SCRIPTS/codemode-recover.sh")"
eval "$(sed -n '/^take_lock() {/,/^}/p' "$SCRIPTS/codemode-recover.sh")"
CD="$ROOT/cm-recover.lock"
# shellcheck disable=SC2034,SC2030,SC2031  # CDOUT and RC are read inside the single-quoted check bodies
CDOUT="$( umask 0400; take_lock "$CD" 1 && { ls -ld -- "$CD" | cut -c1-10; cat -- "$CD/pid"; } && drop_lock "$CD" )"
# shellcheck disable=SC2034
RC=$?
check "codemode-recover lock under umask 0400: taken and dropped by its owner" '[ "$RC" = 0 ] && [ ! -e "$CD" ]'
check "...the folder was 0700 and the pid readable" '[ "$(printf "%s\n" "$CDOUT" | head -n 1)" = "drwx------" ] && [ "$(printf "%s\n" "$CDOUT" | sed -n 2p)" -gt 0 ]'

# the prep folder of take() on a full disk: the pid write fails after the file is created, so the folder must still go
# (SIGXFSZ ignored and a file size limit of 0 make every write fail with EFBIG, as ENOSPC would)
export CM_STATE_FILE="$ROOT/state.json" CM_STATE_LOG="$ROOT/state.log"
{ cat "$HERE/fixtures/config.test.yaml"; } > "$ROOT/c.yaml"; export CM_CONFIG="$ROOT/c.yaml"
"$SCRIPTS/state.sh" init >/dev/null 2>&1
# each run must reach take() and fail on the lock: a control run without the limit succeeds, and the failed one exits non-zero with the lock message
SOUT="$( trap '' XFSZ; ulimit -f 0; CM_STATE_LOCK_TRIES=2 timeout 60 "$SCRIPTS/state.sh" set pins.full 1 2>&1 )"; SRC=$?
check "state.sh: a pid write that fails exits non-zero with the lock message (take() was reached)" '[ "$SRC" != 0 ] && case "$SOUT" in *"the state is locked"*) true ;; *) false ;; esac'
check "state.sh: ...and leaves no prep folder" '[ -z "$(find "$ROOT" -maxdepth 1 -name "state.json.lock*" 2>/dev/null)" ]'
check "state.sh: the same call without the limit succeeds (control)" 'CM_STATE_LOCK_TRIES=2 timeout 60 "$SCRIPTS/state.sh" set pins.full 1 >/dev/null 2>&1'
H1="$(printf '1%.0s' $(seq 1 40))"
ROUT="$( trap '' XFSZ; ulimit -f 0; CM_REVIEW_LOCK_TRIES=2 timeout 60 "$SCRIPTS/review-round.sh" acme-app 940 "$H1" --round 1 2>&1 )"; RRC=$?
check "review-round.sh: a pid write that fails exits non-zero with the lock message (take() was reached)" '[ "$RRC" != 0 ] && case "$ROUT" in *"review state is locked"*) true ;; *) false ;; esac'
check "review-round.sh: ...and leaves no prep folder" '[ -z "$(find "$CM_HOME" -maxdepth 1 -name "review-rounds.jsonl.lock*" 2>/dev/null)" ]'
check "review-round.sh: the same call without the limit succeeds (control)" 'timeout 60 "$SCRIPTS/review-round.sh" acme-app 940 "$H1" --round 1 >/dev/null 2>&1'

echo "umask-locks: $PASS passed, $FAIL failed"
[ "$FAIL" = 0 ]

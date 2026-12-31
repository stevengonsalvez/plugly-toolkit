#!/usr/bin/env bash
# cm-test: rm-cleanup (its EXIT trap rm -rf-s its own mktemp dir; CM_TEST_KEEP_TMP=1 keeps it)
# shellcheck disable=SC2015  # check bodies are single-quoted on purpose (eval-ed later) and read variables set outside them
# cm_pid_alive and the checks that must read a live process of another user as alive (issue 357). kill -0 fails with EPERM for a
# process this user may not signal, the same way it fails for a dead one, so a check that asks kill -0 alone calls that process
# dead. Here `kill` is a function that always fails (the EPERM case), and the pid is a real live process that ps lists. Each check
# is taken from its script and run as written: a stale-lock check (stall.sh), the lane-health lock (lane-health.sh), the resume
# lock (resume.sh and lib.sh), the codemode lock owner (codemode-recover.sh). A dead pid must
# still read as dead, so the change only ever reads more things as alive.
#
#   scripts/test/pid-alive.sh       # exit 0 when every case passes
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
SCRIPTS="$(cd "$HERE/.." && pwd)"
unset CM_ORG CM_REPO CM_PROJECT CM_OWNER_NAME CM_OWNER_ID CM_TZ CM_TZ_LABEL CM_EXCLUDE_REPOS CM_ONLY_REPOS CM_PATH_MATCH CM_SELF_WORKTREE CM_LEDGER CM_ASKS_SEEN
ROOT="$(mktemp -d "${TMPDIR:-/tmp}/cm-pid-alive.XXXXXX")" || { echo "cannot create a temp dir" >&2; exit 1; }
[ -n "$ROOT" ] && [ -d "$ROOT" ] || { echo "temp dir missing" >&2; exit 1; }
LIVE=""; LIVE2=""
trap '[ -n "$LIVE" ] && kill -9 "$LIVE" 2>/dev/null; [ -n "$LIVE2" ] && kill -9 "$LIVE2" 2>/dev/null; [ "${CM_TEST_KEEP_TMP:-}" = 1 ] && echo "cm-test: CM_TEST_KEEP_TMP set, kept $ROOT" >&2 || rm -rf -- "${ROOT:?}"' EXIT
command -v jq >/dev/null 2>&1 || { echo "missing dependency: jq" >&2; exit 1; }
command -v yq >/dev/null 2>&1 || { echo "missing dependency: yq" >&2; exit 1; }
export HOME="$ROOT/home" CM_HOME="$ROOT/cm"
mkdir -p "$HOME" "$CM_HOME"
export CM_CONFIG="$HERE/fixtures/config.test.yaml"
PASS=0; FAIL=0
ok() { PASS=$((PASS + 1)); printf 'PASS %s\n' "$1"; }
bad() { FAIL=$((FAIL + 1)); printf 'FAIL %s\n' "$1"; }
check() { if (eval "$2"); then ok "$1"; else bad "$1"; fi; }
command -v ps >/dev/null 2>&1 || { echo "FAIL fixture: this test needs ps"; exit 1; }
# shellcheck source=SCRIPTDIR/../lib.sh
. "$SCRIPTS/lib.sh"

# fn_src <script> <name>: the text of the function <name> as written in <script> (one line or several), found by brace count
fn_src() { awk -v n="$2" '$0 ~ "^" n "\\(\\) \\{" { p = 1 } p { print; o = gsub(/\{/, "{"); c = gsub(/\}/, "}"); d += o - c; if (d <= 0) exit }' "$1"; }

# a live process (its command line holds "lane-health resume-x" so the lock checks that match the command line accept it) and a dead pid
bash -c 'exec -a "lane-health resume-x" sleep 300' & LIVE=$!
bash -c 'exec -a second-live sleep 300' & LIVE2=$!
( : ) & DEAD=$!; wait "$DEAD" 2>/dev/null
sleep 0.3
if ! ps -p "$LIVE" >/dev/null 2>&1; then echo "FAIL fixture: the helper process did not start, or ps -p does not list a live pid here"; exit 1; fi
if kill -0 "$DEAD" 2>/dev/null; then echo "FAIL fixture: the dead pid $DEAD is alive again"; exit 1; fi
# eperm: kill that always fails, as for a process of another user. Exported so child bash processes see it too.
eperm() { kill() { return 1; }; export -f kill; }

echo "--- cm_pid_alive"
check "helper: a live pid reads alive although kill -0 fails (EPERM)" 'eperm; cm_pid_alive "$LIVE"'
check "helper: a dead pid still reads dead when kill -0 fails" 'eperm; ! cm_pid_alive "$DEAD"'
check "helper: empty, 0, text and a negative number are not running pids" 'eperm; ! cm_pid_alive "" && ! cm_pid_alive 0 && ! cm_pid_alive abc && ! cm_pid_alive -1'
check "helper: a live pid reads alive with kill working" 'cm_pid_alive "$LIVE"'

echo "--- lock owner: stall.sh act_lock_stale"
eval "$(fn_src "$SCRIPTS/stall.sh" act_pid)"; eval "$(fn_src "$SCRIPTS/stall.sh" act_lock_stale)"
mkdir -p "$ROOT/lk-live" "$ROOT/lk-dead"; printf '%s' "$LIVE" > "$ROOT/lk-live/pid"; printf '%s' "$DEAD" > "$ROOT/lk-dead/pid"
touch -t 202001010000 "$ROOT/lk-live" "$ROOT/lk-dead"
check "stall.sh act_lock_stale: an old lock whose owner is live (kill -0 fails) is not stale" 'eperm; ! act_lock_stale "$ROOT/lk-live"'
check "stall.sh act_lock_stale: an old lock whose owner is dead is stale" 'eperm; act_lock_stale "$ROOT/lk-dead"'

echo "--- health check: lane-health.sh take_mkdir_lock"
eval "$(fn_src "$SCRIPTS/lane-health.sh" take_mkdir_lock)"
mkdir -p "$ROOT/hl-live" "$ROOT/hl-dead"; printf '%s\n' "$LIVE" > "$ROOT/hl-live/pid"; printf '%s\n' "$DEAD" > "$ROOT/hl-dead/pid"
check "lane-health.sh take_mkdir_lock: a lock held by a live run (kill -0 fails) is held, not taken" 'eperm; ! take_mkdir_lock "$ROOT/hl-live" "lane-health"; [ "$(cat "$ROOT/hl-live/pid")" = "$LIVE" ]'
check "lane-health.sh take_mkdir_lock: a lock whose owner is dead is taken" 'eperm; take_mkdir_lock "$ROOT/hl-dead" "lane-health"'

echo "--- resume: resume.sh lock_held and lib.sh cm_resume_lock_held"
eval "$(fn_src "$SCRIPTS/resume.sh" lock_pid)"; eval "$(fn_src "$SCRIPTS/resume.sh" lock_held)"
mkdir -p "$ROOT/rs-live" "$ROOT/rs-dead"; printf '%s\n' "$LIVE" > "$ROOT/rs-live/pid"; printf '%s\n' "$DEAD" > "$ROOT/rs-dead/pid"
check "resume.sh lock_held: a live resume holder (kill -0 fails) holds the lock" 'eperm; LOCK="$ROOT/rs-live"; lock_held'
check "resume.sh lock_held: a dead holder does not" 'eperm; LOCK="$ROOT/rs-dead"; ! lock_held'
mkdir -p "$CM_HOME/resume.lock"; printf '%s\n' "$LIVE" > "$CM_HOME/resume.lock/pid"
check "lib.sh cm_resume_lock_held: a live resume holder (kill -0 fails) holds the lock" 'eperm; cm_resume_lock_held'
printf '%s\n' "$DEAD" > "$CM_HOME/resume.lock/pid"
check "lib.sh cm_resume_lock_held: a dead holder does not" 'eperm; ! cm_resume_lock_held'

echo "--- codemode-recover.sh dead_owner"
eval "$(fn_src "$SCRIPTS/codemode-recover.sh" dead_owner)"
mkdir -p "$ROOT/cm-live" "$ROOT/cm-dead"; printf '%s' "$LIVE" > "$ROOT/cm-live/pid"; printf '%s' "$DEAD" > "$ROOT/cm-dead/pid"
check "codemode-recover.sh dead_owner: a live owner (kill -0 fails) is not dead" 'eperm; ! dead_owner "$ROOT/cm-live"'
check "codemode-recover.sh dead_owner: a dead owner is dead" 'eperm; dead_owner "$ROOT/cm-dead"'

echo "--- codemode-recover.sh clear_stale_reclaim"
for fn in old_dir dir_id sweep_dead retire_stale drop_lock clear_stale_reclaim; do eval "$(fn_src "$SCRIPTS/codemode-recover.sh" $fn)"; done
LOCKS_HELD=()
mkdir -p "$ROOT/cr-live.reclaim" "$ROOT/cr-dead.reclaim"; printf '%s\n' "$LIVE" > "$ROOT/cr-live.reclaim/pid"; printf '%s\n' "$DEAD" > "$ROOT/cr-dead.reclaim/pid"
touch -t 202001010000 "$ROOT/cr-live.reclaim" "$ROOT/cr-dead.reclaim"
check "codemode-recover.sh clear_stale_reclaim: an old reclaim lock whose owner is live (kill -0 fails) is left" 'eperm; clear_stale_reclaim "$ROOT/cr-live.reclaim"; [ -d "$ROOT/cr-live.reclaim" ]'
check "codemode-recover.sh clear_stale_reclaim: an old reclaim lock whose owner is dead is cleared" 'eperm; clear_stale_reclaim "$ROOT/cr-dead.reclaim"; [ ! -d "$ROOT/cr-dead.reclaim" ]'

echo "--- the refusal names the holder and what to do (issue 357)"
mkdir -p "$ROOT/cmh/cache"
# a plugly stub whose screen is the Code Mode dialog, and a lane handle file that confirms the terminal, so the run reaches the lock
printf '#!/bin/sh\nprintf '"'"'%%s\\n'"'"' '"'"'{"ok":true,"result":{"terminal":{"tail":["Code Mode","  1. Yes","enter to confirm · esc to start without it"]}}}'"'"'\n' > "$ROOT/plugly"; chmod +x "$ROOT/plugly"
( export CM_HOME="$ROOT/cmh" PLUGLY_CLI_COMMAND="$ROOT/plugly"; mkdir -p "$CM_HOME/lanes/w-x"
  printf 't_x\tlocal\tclaude\t-\t%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" > "$CM_HOME/lanes/w-x/handle"
  L="$CM_HOME/cache/codemode-term.local_t_x.lock"; mkdir -p "$L"; printf '%s\n' "$LIVE" > "$L/pid"
  "$SCRIPTS/codemode-recover.sh" --terminal t_x --lane w-x --text hi > "$ROOT/cm-held.out" 2> "$ROOT/cm-held.err" ) 
check "codemode-recover.sh: a lock held by a live pid is refused with that pid and the dir to remove" 'grep -q "^held" "$ROOT/cm-held.out" && grep -qF "pid $LIVE" "$ROOT/cm-held.out" && grep -qF "if this is not a codemode run, remove $ROOT/cmh/cache/codemode-term.local_t_x.lock" "$ROOT/cm-held.out"'

echo "passed=$PASS failed=$FAIL"
[ "$FAIL" = 0 ]

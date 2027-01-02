#!/usr/bin/env bash
# cm-test: rm-cleanup (its EXIT trap rm -rf-s its own mktemp dir; CM_TEST_KEEP_TMP=1 keeps it)
# shellcheck disable=SC2016  # check bodies are single-quoted on purpose (eval-ed later) and read variables set outside them
# review-round.sh (test): rounds are counted per org/repo#number, one per FULL 40 character head. Round 3 passes and round 4 is
# refused with "cap reached: rule the residual risk or stop"; a short head is refused and the same head twice is one round;
# another PR, repo or org has its own count; a cap above 3 is refused; two parallel starts are serialised by a lock (the same
# head records one round, two new heads under the cap record one); --round N refuses a state that does not hold N-1 rounds
# (a missing state file included) unless --reset. Touches nothing outside a mktemp dir.
#
#   scripts/test/review-round.sh       # exit 0 when every case passes
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
SCRIPTS="$(cd "$HERE/.." && pwd)"
unset CM_ORG CM_REPO CM_PROJECT CM_OWNER_NAME CM_OWNER_ID CM_TZ CM_TZ_LABEL CM_EXCLUDE_REPOS CM_ONLY_REPOS CM_PATH_MATCH CM_SELF_WORKTREE CM_LEDGER CM_REVIEW_MAX_ROUNDS
ROOT="$(mktemp -d "${TMPDIR:-/tmp}/cm-review-round.XXXXXX")" || { echo "cannot create a temp dir" >&2; exit 1; }
[ -n "$ROOT" ] && [ -d "$ROOT" ] || { echo "temp dir missing" >&2; exit 1; }
trap '[ "${CM_TEST_KEEP_TMP:-}" = 1 ] && echo "cm-test: CM_TEST_KEEP_TMP set, kept $ROOT" >&2 || rm -rf -- "${ROOT:?}"' EXIT
command -v jq >/dev/null 2>&1 || { echo "missing dependency: jq" >&2; exit 1; }
# stock macOS ships no `timeout` (12 cases bound a run with it): this runs the command in a process group of its own and, at the
# limit, kills the whole group and exits 124 like timeout(1). A bare perl alarm ends only the exec'd shell: a child it left behind
# keeps the pipe of a $(...) open and the case still hangs.
command -v timeout >/dev/null 2>&1 || timeout() { perl -e 'my $s = shift; my $p = fork; exit 125 unless defined $p;
  if (!$p) { setpgrp(0, 0); exec @ARGV or exit 127 }
  setpgrp($p, $p);   # set on both sides: the group is there before any kill, whoever runs first
  my %rc = (ALRM => 124, HUP => 129, INT => 130, TERM => 143);   # the group no longer gets the signals sent to this one: end it with us
  for my $n (keys %rc) { $SIG{$n} = sub { kill "KILL", -$p; waitpid $p, 0; exit $rc{$n} } } alarm $s; waitpid $p, 0;
  exit($? & 127 ? 128 + ($? & 127) : $? >> 8)' -- "$@"; }
command -v yq >/dev/null 2>&1 || { echo "missing dependency: yq" >&2; exit 1; }
export HOME="$ROOT/home" CM_HOME="$ROOT/cm"
mkdir -p "$HOME" "$CM_HOME"
export CM_CONFIG="$HERE/fixtures/config.test.yaml"
PASS=0; FAIL=0
ok() { PASS=$((PASS + 1)); printf 'PASS %s\n' "$1"; }
bad() { FAIL=$((FAIL + 1)); printf 'FAIL %s\n' "$1"; }
check() { if (eval "$2"); then ok "$1"; else bad "$1"; fi; }
R="$SCRIPTS/review-round.sh"
F="$CM_HOME/review-rounds.jsonl"
h() { printf '%040d' "$1"; }   # a full 40 character hex head: h 1, h 2, ...
lines() { if [ -f "$F" ]; then wc -l < "$F" | tr -d ' '; else echo 0; fi; }
# waitfor <file>: wait up to 10s for a file to appear (the test-only gates of review-round.sh touch <prefix>.ready)
waitfor() { local n=0; while [ ! -e "$1" ] && [ "$n" -lt 100 ]; do sleep 0.1; n=$((n + 1)); done; [ -e "$1" ]; }

echo "--- three rounds pass, the fourth is refused (default cap 3)"
OUT1="$("$R" acme-app 7 "$(h 1)" --round 1)"; RC1=$?
OUT2="$("$R" acme-app 7 "$(h 2)" --round 2)"; RC2=$?
OUT3="$("$R" acme-app 7 "$(h 3)" --round 3)"; RC3=$?
OUT4="$("$R" acme-app 7 "$(h 4)" --round 4)"; RC4=$?
check "round 1 passes and says threat model and full acceptance list" '[ "$RC1" = 0 ] && grep -q "round 1 of 3 for acmeorg/acme-app#7" <<<"$OUT1" && grep -q "threat model and the full acceptance list" <<<"$OUT1"'
check "round 2 passes and says delta only" '[ "$RC2" = 0 ] && grep -q "round 2 of 3" <<<"$OUT2" && grep -q "delta" <<<"$OUT2"'
check "round 3 passes and says it is the last round" '[ "$RC3" = 0 ] && grep -q "round 3 of 3" <<<"$OUT3" && grep -q "last round" <<<"$OUT3"'
check "round 4 is refused with the cap line, exit 1" '[ "$RC4" = 1 ] && grep -q "cap reached: rule the residual risk or stop" <<<"$OUT4"'
check "the refused round is not recorded; the state is keyed on org/repo#number" '[ "$(lines)" = 3 ] && [ "$(jq -r .key "$F" | sort -u)" = "acmeorg/acme-app#7" ]'

echo "--- the head is the full 40 characters, and one head is one round"
H1="$(h 1)"
"$R" acme-app 7 "${H1:0:7}" --round 1 >/dev/null 2>&1; A=$?; "$R" acme-app 7 "${H1:0:12}" --round 1 >/dev/null 2>&1; B=$?; "$R" acme-app 7 "$(printf 'A%.0s' $(seq 1 40))" --round 1 >/dev/null 2>&1; C=$?
check "a 7 or 12 character head and an upper case head are refused (exit 2), recording nothing" '[ "$A" = 2 ] && [ "$B" = 2 ] && [ "$C" = 2 ] && [ "$(lines)" = 3 ]'
check "the full head again is the same round: exit 0 at the cap, no new line" '"$R" acme-app 7 "$H1" --round 1 >/dev/null; [ "$?" = 0 ] && [ "$(lines)" = 3 ]'
check "the bare count says rounds 3 of 3 and cap reached" 'O="$("$R" acme-app 7)"; grep -q "rounds 3 of 3" <<<"$O" && grep -q "cap reached: rule the residual risk or stop" <<<"$O"'

echo "--- scope: pr, repo, org"
check "another PR has its own count" 'O="$("$R" acme-app 8 "$(h 1)" --round 1)"; grep -q "round 1 of 3" <<<"$O"'
check "another repo has its own count" 'O="$("$R" acme-web 7 "$(h 1)" --round 1)"; grep -q "round 1 of 3" <<<"$O"'
check "another org has its own count for the same repo and number" 'O="$(CM_ORG=OtherOrg "$R" acme-app 7 "$(h 1)" --round 1)"; grep -q "round 1 of 3 for otherorg/acme-app#7" <<<"$O"'
check "below the cap the bare count prints no cap line" '! "$R" acme-app 8 | grep -q "cap reached"'
check "no github.org: refused (exit 2), nothing keyed on an empty org" 'N="$(lines)"; CM_ORG= CM_CONFIG=none "$R" acme-app 9 "$(h 1)" --round 1 >/dev/null 2>&1; [ "$?" = 2 ] && [ "$(lines)" = "$N" ]'

# A project that holds its own config.yaml next to scripts/ (with github.org set) must not change this case: the copy below has one.
check "no github.org, CM_CONFIG=none, a config.yaml next to the scripts that sets github.org: still refused (exit 2) (issue 363)" 'ISO="$ROOT/iso"; mkdir -p "$ISO/scripts"; cp "$SCRIPTS/lib.sh" "$SCRIPTS/review-round.sh" "$ISO/scripts/"; printf "github:\n  org: ProjectOrg\n" > "$ISO/config.yaml"; N="$(lines)"; CM_ORG= CM_CONFIG=none "$ISO/scripts/review-round.sh" acme-app 9 "$(h 1)" --round 1 >/dev/null 2>&1; [ "$?" = 2 ] && [ "$(lines)" = "$N" ]'

echo "--- the cap is at most 3"
check "CM_REVIEW_MAX_ROUNDS=4 is refused (exit 2)" 'CM_REVIEW_MAX_ROUNDS=4 "$R" acme-app 20 "$(h 1)" --round 1 >/dev/null 2>&1; [ "$?" = 2 ]'
{ cat "$HERE/fixtures/config.test.yaml"; printf 'review:\n  max_rounds: 5\n'; } > "$ROOT/cap5.yaml"
check "review.max_rounds: 5 in the config is refused (exit 2)" 'CM_CONFIG="$ROOT/cap5.yaml" "$R" acme-app 20 "$(h 1)" --round 1 >/dev/null 2>&1; [ "$?" = 2 ]'
check "CM_REVIEW_MAX_ROUNDS=1 refuses a second round" 'CM_REVIEW_MAX_ROUNDS=1 "$R" acme-app 21 "$(h 1)" --round 1 >/dev/null; CM_REVIEW_MAX_ROUNDS=1 "$R" acme-app 21 "$(h 2)" --round 2 >/dev/null; [ "$?" = 1 ]'
{ cat "$HERE/fixtures/config.test.yaml"; printf 'review:\n  max_rounds: 2\n'; } > "$ROOT/cap2.yaml"
check "review.max_rounds: 2 in the config sets the cap" 'export CM_CONFIG="$ROOT/cap2.yaml"; "$R" acme-app 22 "$(h 1)" --round 1 >/dev/null; "$R" acme-app 22 "$(h 2)" --round 2 >/dev/null; "$R" acme-app 22 "$(h 3)" --round 3 >/dev/null; [ "$?" = 1 ]'

echo "--- two parallel starts"
N0="$(lines)"
( "$R" acme-app 30 "$(h 5)" --round 1 >/dev/null 2>&1 & "$R" acme-app 30 "$(h 5)" --round 1 >/dev/null 2>&1 & wait )
check "the same head started twice at once records ONE round" '[ "$(( $(lines) - N0 ))" = 1 ]'
"$R" acme-app 31 "$(h 1)" --round 1 >/dev/null; "$R" acme-app 31 "$(h 2)" --round 2 >/dev/null; N1="$(lines)"
( "$R" acme-app 31 "$(h 6)" --round 3 >/dev/null 2>&1 & "$R" acme-app 31 "$(h 7)" --round 3 >/dev/null 2>&1 & wait )
check "two NEW heads started at once with one round left record exactly one (the cap holds)" '[ "$(( $(lines) - N1 ))" = 1 ]'
check "the lock directory is gone afterwards" '[ ! -e "$F.lock" ]'

echo "--- three starts at once, a dead lock in the way, one round left (#249): the cap holds"
"$R" acme-app 33 "$(h 1)" --round 1 >/dev/null; "$R" acme-app 33 "$(h 2)" --round 2 >/dev/null; N3="$(lines)"
DEAD3="$(sh -c 'echo $$')"; rm -rf "${F:?}.lock"; mkdir "$F.lock"; printf '%s\n' "$DEAD3" > "$F.lock/pid"
( "$R" acme-app 33 "$(h 8)" --round 3 >/dev/null 2>&1 & "$R" acme-app 33 "$(h 9)" --round 3 >/dev/null 2>&1 & "$R" acme-app 33 "$(h 10)" --round 3 >/dev/null 2>&1 & wait )
check "three NEW heads started at once over a dead lock with one round left record exactly one (a guard: it passes on the code before #249 too, since a break renames only the pid file)" '[ "$(( $(lines) - N3 ))" = 1 ]'
check "the lock directory is gone afterwards (three starts)" '[ ! -e "$F.lock" ]'

echo "--- --round N: a lost state does not restart the cap"
rm -f "$F"
N2="$(lines)"
"$R" acme-app 40 "$(h 2)" --round 2 >/dev/null 2>&1; A=$?
check "round 2 claimed with no state file is refused (exit 1), nothing recorded" '[ "$A" = 1 ] && [ "$(lines)" = "$N2" ]'
"$R" acme-app 40 "$(h 2)" --round 2 --reset >/dev/null 2>&1; A=$?
check "the same with --reset is accepted and recorded" '[ "$A" = 0 ] && [ "$(lines)" = 1 ]'
"$R" acme-app 41 "$(h 1)" --round 1 >/dev/null 2>&1; A=$?; "$R" acme-app 41 "$(h 2)" --round 2 >/dev/null 2>&1; B=$?; "$R" acme-app 41 "$(h 4)" --round 4 >/dev/null 2>&1; C=$?
check "round 1, then round 2 with one round on record pass; round 4 claimed with two on record is refused" '[ "$A" = 0 ] && [ "$B" = 0 ] && [ "$C" = 1 ]'

echo "--- round 2 fix 4: --round is mandatory, the key is lower case, the lock carries a pid"
N4="$(lines)"
"$R" acme-app 60 "$(h 1)" >/dev/null 2>&1; A=$?
check "a start with no --round is refused (exit 2) and records nothing: the safeguard cannot be skipped by leaving it out" '[ "$A" = 2 ] && [ "$(lines)" = "$N4" ]'
"$R" acme-app 61 "$(h 1)" --round 1 >/dev/null; N5="$(lines)"
CM_ORG=ACMEORG "$R" Acme-App 61 "$(h 1)" --round 1 | grep -q "already recorded"; A=$?
check "AcmeOrg/acme-app and ACMEORG/Acme-App are one thread: the same head is already recorded, no new line" '[ "$A" = 0 ] && [ "$(lines)" = "$N5" ] && [ "$(jq -r .key "$F" | grep -c "#61")" = 1 ] && _l="$(jq -r .key "$F" | grep "#61")" && grep -qx "acmeorg/acme-app#61" <<<"$_l"'
check "the count under another spelling of the name is the same count" 'CM_ORG=ACMEORG "$R" ACME-APP 61 | grep -q "rounds 1 of 3 for acmeorg/acme-app#61"'
rm -rf "${F:?}.lock"; mkdir "$F.lock"; sh -c 'echo $$' > "$F.lock/pid"
N6="$(lines)"
"$R" acme-app 62 "$(h 1)" --round 1 >/dev/null 2>&1; A=$?
check "a lock whose pid is no longer running is broken and the start goes through at once" '[ "$A" = 0 ] && [ "$(lines)" = $((N6 + 1)) ] && [ ! -e "$F.lock" ]'
sleep 60 & LIVE=$!
mkdir "$F.lock"; printf '%s\n' "$LIVE" > "$F.lock/pid"
N7="$(lines)"
OUT="$(CM_REVIEW_LOCK_TRIES=3 "$R" acme-app 63 "$(h 1)" --round 1 2>&1)"; A=$?
kill "$LIVE" 2>/dev/null; wait "$LIVE" 2>/dev/null
check "a lock held by a running pid is waited for, then refused (exit 1) with the lock path and the pid named, nothing recorded" '[ "$A" = 1 ] && [ "$(lines)" = "$N7" ] && grep -q "$F.lock" <<<"$OUT" && grep -q "pid $LIVE" <<<"$OUT" && [ -e "$F.lock" ]'
rm -f "$F.lock/pid"; rmdir "$F.lock"
check "a normal start writes its pid while it runs and leaves no lock behind" '"$R" acme-app 64 "$(h 1)" --round 1 >/dev/null && [ ! -e "$F.lock" ]'

echo "--- round 3: the lock holds the pid while a start runs; two starts that both find a dead lock cannot both pass the cap"
export CM_TEST=1
# the script under test, or a mutant of it: its copy keeps the test hooks (CM_REVIEW_HOLD_S, CM_REVIEW_STALE_PAUSE_S)
mutant() { # $1 = name, $2 = sed expression: a copy of review-round.sh with one fix reverted, next to lib.sh
  mkdir -p "$ROOT/mut-$1/scripts"; cp "$SCRIPTS/lib.sh" "$ROOT/mut-$1/scripts/"
  sed -e "$2" "$SCRIPTS/review-round.sh" > "$ROOT/mut-$1/scripts/review-round.sh"; chmod +x "$ROOT/mut-$1/scripts/review-round.sh"
  cmp -s "$SCRIPTS/review-round.sh" "$ROOT/mut-$1/scripts/review-round.sh" && echo "mutant $1 changed nothing" >&2
  printf '%s' "$ROOT/mut-$1/scripts/review-round.sh"
}
# pid_read <script> <pr>: start a round that HOLDS the lock for 3 s; read the pid out of the lock directory meanwhile.
# Prints "<pid in the lock> <pid of the start>"
pid_read() {
  local bg seen="" i
  rm -rf "${F:?}.lock"
  CM_REVIEW_HOLD_S=3 "$1" acme-app "$2" "$(h 1)" --round 1 >/dev/null 2>&1 &
  bg=$!
  for i in $(seq 1 40); do seen="$(head -n 1 "$F.lock/pid" 2>/dev/null)"; [ -n "$seen" ] && break; sleep 0.1; done
  wait "$bg" 2>/dev/null
  printf '%s %s' "${seen:-none}" "$bg"
}
OUT="$(pid_read "$R" 80)"
check "while a start runs, the lock's pid file holds that start's own pid" '[ "${OUT% *}" = "${OUT#* }" ] && [ "${OUT% *}" != none ]'
check "...and the lock is gone once the start has finished" '[ ! -e "$F.lock" ]'
MUT_NOPID="$(mutant nopid '/printf .%s\\n. "\$\$" > "\$prep\/pid"/d')"
OUT="$(pid_read "$MUT_NOPID" 81)"
check "that test FAILS on a copy where the pid is never written (so it guards the pid write)" '[ "${OUT% *}" != "${OUT#* }" ]'
rm -rf "${F:?}.lock"

# race <script> <pr>: two rounds already recorded, a lock left by a dead start; P1 sees it dead and stops before breaking it (test
# gates, no sleeps), P2 breaks it and holds the lock past its cap check, P1 then tries to break P2's live lock. Prints how many rounds
# were recorded for the two new heads (the cap allows one).
race() {
  local dead before g="$ROOT/race-$2" p1 p2 s1 s2 gates=gates-ok
  rm -rf "${F:?}.lock"; rm -f "$g".*
  "$1" acme-app "$2" "$(h 1)" --round 1 >/dev/null 2>&1; "$1" acme-app "$2" "$(h 2)" --round 2 >/dev/null 2>&1
  dead="$(sh -c 'echo $$')"; mkdir "$F.lock"; printf '%s\n' "$dead" > "$F.lock/pid"
  before="$(lines)"
  CM_REVIEW_GATE_STALE="$g.s" CM_REVIEW_GATE_BROKEN="$g.b" CM_REVIEW_LOCK_TRIES=80 "$1" acme-app "$2" "$(h 3)" --round 3 >/dev/null 2>&1 & p1=$!
  waitfor "$g.s.ready" || gates=gate-timeout   # P1 has read the dead owner
  CM_REVIEW_GATE_HELD="$g.h" CM_REVIEW_LOCK_TRIES=80 "$1" acme-app "$2" "$(h 4)" --round 3 >/dev/null 2>&1 & p2=$!
  waitfor "$g.h.ready" || gates=gate-timeout   # P2 broke the dead lock, holds it and has passed its cap check
  : > "$g.s.go"; waitfor "$g.b.ready" || gates=gate-timeout   # P1 set P2's pid aside (a copy that deletes the lock never gets here: 10 s, then on)
  : > "$g.b.go"; : > "$g.h.go"
  wait "$p1" 2>/dev/null; s1=$?; wait "$p2" 2>/dev/null; s2=$?
  echo "$s1 $s2 $gates" > "$g.status"   # the exit statuses of the two starts and whether every gate was reached
  echo $(( $(lines) - before ))
}
check "two starts that both find a dead lock, with ONE round left under the cap: exactly one round is recorded" '[ "$(race "$R" 82)" = 1 ]'
check "...and no lock or renamed-aside lock is left behind" '[ ! -e "$F.lock" ] && [ -z "$(ls -d "$F".lock.* 2>/dev/null)" ]'
check "...and both starts ended as they should (P1 refused at the cap, P2 recorded) with every gate reached" '[ "$(cat "$ROOT/race-82.status")" = "1 0 gates-ok" ]'
printf '#!/bin/sh\n"%s" "$@"; rc=$?; [ "$rc" = 0 ] && exit 9; exit "$rc"\n' "$R" > "$ROOT/rr-exit9.sh"; chmod +x "$ROOT/rr-exit9.sh"
RACE84="$(race "$ROOT/rr-exit9.sh" 84)"
check "a start that records its round and then exits with a status of its own: one round recorded, statuses exactly 1 9 gates-ok (the count alone would pass)" '[ "$RACE84" = 1 ] && [ "$(cat "$ROOT/race-84.status")" = "1 9 gates-ok" ]'
MUT_STALE="$(mutant stale 's|^  mv -- "\$LOCKDIR/pid" "\$aside" 2>/dev/null \|\| return 1 .*$|  rm -f "$LOCKDIR/pid"; rmdir "$LOCKDIR" 2>/dev/null; return 0|')"
check "that test FAILS on a copy that breaks a stale lock by deleting it (the old behaviour): both starts run and the cap is passed" '[ "$(race "$MUT_STALE" 83)" = 2 ]'
rm -rf "${F:?}.lock"; unset CM_TEST

echo "--- bad input"
N3="$(lines)"
"$R" "bad repo" 1 "$(h 1)" --round 1 >/dev/null 2>&1; A=$?
"$R" acme-app x "$(h 1)" --round 1 >/dev/null 2>&1; B=$?
"$R" acme-app 1 NOTHEX --round 1 >/dev/null 2>&1; C=$?
"$R" acme-app >/dev/null 2>&1; D=$?
CM_REVIEW_MAX_ROUNDS=0 "$R" acme-app 1 >/dev/null 2>&1; E=$?
"$R" acme-app 1 --round 2 >/dev/null 2>&1; G=$?
check "a bad repo, pr, head, a missing argument, a zero cap and --round without a head all exit 2" '[ "$A" = 2 ] && [ "$B" = 2 ] && [ "$C" = 2 ] && [ "$D" = 2 ] && [ "$E" = 2 ] && [ "$G" = 2 ]'
check "none of them wrote a line" '[ "$(lines)" = "$N3" ]'

echo "--- a BSD mv (stock macOS) that refuses -T: the lock falls back to a plain rename (#300)"
mkdir -p "$ROOT/bsdbin"; BSDMV="$(command -v mv)"; export BSDMV
printf '#!/bin/sh\nfor a; do case "$a" in --) break ;; -*T*) echo "mv: illegal option -- T" >&2; echo "usage: mv [-f | -i | -n] [-hv] source target" >&2; exit 64 ;; esac; done\nexec "$BSDMV" "$@"\n' > "$ROOT/bsdbin/mv"; chmod +x "$ROOT/bsdbin/mv"
check "with a BSD mv a round is recorded and the lock is gone (probe captured, not piped under pipefail)" 'N="$(lines)"; PATH="$ROOT/bsdbin:$PATH" "$R" acme-app 30 "$(h 1)" --round 1 >/dev/null 2>&1 && [ "$(lines)" = "$((N + 1))" ] && [ -z "$(ls -d "$CM_HOME"/*.lock* 2>/dev/null)" ]'

echo "--- lock and record follow-ups (#325)"
mkdir -p "$CM_HOME"; mkdir "$F.lock"
check "with a BSD mv an empty lock folder (left when two plain renames race) is cleared and a round is recorded" 'N="$(lines)"; PATH="$ROOT/bsdbin:$PATH" CM_REVIEW_LOCK_TRIES=3 "$R" acme-app 31 "$(h 1)" --round 1 >/dev/null 2>&1 && [ "$(lines)" = "$((N + 1))" ] && [ -z "$(ls -d "$CM_HOME"/*.lock* 2>/dev/null)" ]'
rmdir "$F.lock" 2>/dev/null
# P1 reads a dead owner and stops (test gate); another start breaks that lock and holds it (a live pid); P1 renames the pid aside
# and stops again; a third start comes now, finds the lock with no pid (an unknown start) and is refused: the live owner still holds it.
export CM_TEST=1
DEAD3="$(sh -c 'echo $$')"; mkdir "$F.lock"; printf '%s\n' "$DEAD3" > "$F.lock/pid"
sleep 30 & LIVE3=$!
GS="$ROOT/rg-stale"; GB="$ROOT/rg-broken"
CM_REVIEW_GATE_STALE="$GS" CM_REVIEW_GATE_BROKEN="$GB" CM_REVIEW_LOCK_TRIES=3 "$R" acme-app 32 "$(h 1)" --round 1 >/dev/null 2>&1 & P1=$!
waitfor "$GS.ready"; RS=$?
rm -f "$F.lock/pid"; rmdir "$F.lock"; mkdir "$F.lock"; printf '%s\n' "$LIVE3" > "$F.lock/pid"
: > "$GS.go"; waitfor "$GB.ready"; RB=$?
N="$(lines)"; ERR3="$(CM_REVIEW_LOCK_TRIES=3 "$R" acme-app 33 "$(h 1)" --round 1 2>&1)"; P3=$?
: > "$GB.go"; wait "$P1"
check "a stale-lock break lets no third start in while a live owner's pid is aside, and leaves that lock as it was (fails when the lock folder is renamed aside)" '[ "$RS" = 0 ] && [ "$RB" = 0 ] && [ "$P3" = 1 ] && grep -q "an unknown start" <<<"$ERR3" && [ "$(lines)" = "$N" ] && [ "$(head -n 1 "$F.lock/pid" 2>/dev/null)" = "$LIVE3" ]'
kill "$LIVE3" 2>/dev/null; wait "$LIVE3" 2>/dev/null; rm -rf "${F:?}.lock"
# a breaker that died with the pid aside: healed once it is gone
DB="$(sh -c 'echo $$')"; DO="$(sh -c 'echo $$')"; mkdir "$F.lock"; printf '%s\n' "$DO" > "$F.lock/pid.stale.$DB.1"
check "a lock left with only a dead breaker's aside pid of a dead owner is healed and a round is recorded" 'N="$(lines)"; CM_REVIEW_LOCK_TRIES=3 "$R" acme-app 35 "$(h 1)" --round 1 >/dev/null 2>&1 && [ "$(lines)" = "$((N + 1))" ] && [ -z "$(ls -d "$CM_HOME"/*.lock* 2>/dev/null)" ]'
sleep 30 & LIVE5=$!; mkdir "$F.lock"; printf '%s\n' "$LIVE5" > "$F.lock/pid.stale.$DB.1"
ERR5="$(CM_REVIEW_LOCK_TRIES=3 "$R" acme-app 36 "$(h 1)" --round 1 2>&1)"; R5=$?
check "...and one whose aside pid is a live owner is put back and waited for (refused naming that pid)" '[ "$R5" = 1 ] && grep -q "pid $LIVE5, which is running" <<<"$ERR5" && [ "$(head -n 1 "$F.lock/pid")" = "$LIVE5" ]'
kill "$LIVE5" 2>/dev/null; wait "$LIVE5" 2>/dev/null; rm -rf "${F:?}.lock"; unset CM_TEST
# a record write that fails part way (a full disk): jq writes half a line, then fails
mkdir -p "$ROOT/tornjq"; REALJQ="$(command -v jq)"; export REALJQ
cat > "$ROOT/tornjq/jq" <<'SHIM'
#!/bin/sh
case "$1" in -nc) printf '{"key":"torn'; exit 1 ;; esac
exec "$REALJQ" "$@"
SHIM
chmod +x "$ROOT/tornjq/jq"
N="$(lines)"; BEFORE="$(cat "$F")"
PATH="$ROOT/tornjq:$PATH" "$R" acme-app 34 "$(h 1)" --round 1 >/dev/null 2>&1; A=$?
check "a record write that fails part way exits 1, leaves the file as it was and no temp file, and the next start records" '[ "$A" = 1 ] && [ "$(cat "$F")" = "$BEFORE" ] && [ -z "$(ls -d "$F".?* 2>/dev/null)" ] && "$R" acme-app 34 "$(h 1)" --round 1 >/dev/null 2>&1 && [ "$(lines)" = "$((N + 1))" ]'
# a read of the old record that fails: nothing is written (the && chain), never a file of the new line alone
mkdir -p "$ROOT/badcat"; REALCAT="$(command -v cat)"; export REALCAT
cat > "$ROOT/badcat/cat" <<'SHIM'
#!/bin/sh
for a; do case "$a" in */review-rounds.jsonl) exit 1 ;; esac; done
exec "$REALCAT" "$@"
SHIM
chmod +x "$ROOT/badcat/cat"
N="$(lines)"; BEFORE="$(cat "$F")"
PATH="$ROOT/badcat:$PATH" "$R" acme-app 37 "$(h 1)" --round 1 >/dev/null 2>&1; A=$?
check "a read of the old record that fails exits 1, leaves the file byte for byte and no temp file" '[ "$A" = 1 ] && [ "$(cat "$F")" = "$BEFORE" ] && [ "$(lines)" = "$N" ] && [ -z "$(ls -d "$F".?* 2>/dev/null)" ]'
check "the record is 0600 after a write" '"$R" acme-app 38 "$(h 1)" --round 1 >/dev/null 2>&1 && [ "$(ls -l -- "$F" | cut -c1-10)" = "-rw-------" ]'
# whatever the umask: under 0400 the temp file comes out write-only and is set to 0600 before the rename. The lock's own pid file is
# written readable too (#350), so the lock is released and no lock is left behind.
( umask 0400; "$R" acme-app 940 "$(h 1)" --round 1 >/dev/null 2>&1 ); A=$?
check "...also under umask 0400" '[ "$A" = 0 ] && [ "$(ls -l -- "$F" | cut -c1-10)" = "-rw-------" ]'
check "...and the lock is released, none is left behind (the pid file is readable under that umask)" '[ ! -e "$F.lock" ]'
chmod -R u+rwx "$F.lock" 2>/dev/null; rm -rf "${F:?}.lock"
# an old last line with no newline gets one before the new line, so no two records share a line
printf '%s' "$(cat "$F")" > "$F.nonl" && mv -f "$F.nonl" "$F"; N="$(jq -Rn '[inputs | fromjson] | length' "$F")"
check "a record whose last line has no newline: the new line starts on its own line and every line parses" '"$R" acme-app 941 "$(h 1)" --round 1 >/dev/null 2>&1 && [ "$(jq -Rn "[inputs | fromjson] | length" "$F")" = "$((N + 1))" ]'
cp "$F" "$ROOT/real-record"; rm -f "$F"; ln -s "$ROOT/real-record" "$F"; BEFORE="$(cat "$ROOT/real-record")"
OUT="$("$R" acme-app 39 "$(h 1)" --round 1 2>&1)"; A=$?
check "a symlinked record is refused, naming it, and the link and its target are left as they were" '[ "$A" = 1 ] && grep -q "is a symlink" <<<"$OUT" && [ -L "$F" ] && [ "$(cat "$ROOT/real-record")" = "$BEFORE" ]'
rm -f "$F"; cp "$ROOT/real-record" "$F"
# two BSD starts at once, 5 rounds each on their own PRs: every round recorded, no lock folder left
N="$(lines)"
for w in 1 2; do ( for i in 1 2 3 4 5; do PATH="$ROOT/bsdbin:$PATH" "$R" acme-app "4$w$i" "$(h 1)" --round 1 >/dev/null 2>&1 || echo "failed $w$i"; done ) > "$ROOT/rcont.$w" & done; wait
check "two BSD starts at once: all 10 rounds recorded, none failed, no lock left" '[ ! -s "$ROOT/rcont.1" ] && [ ! -s "$ROOT/rcont.2" ] && [ "$(lines)" = "$((N + 10))" ] && [ -z "$(ls -d "$CM_HOME"/*.lock* 2>/dev/null)" ]'
# a dead breaker's aside pid in a lock folder that cannot be written: the heal fails and the start is refused after the tries,
# never spun on
DB="$(sh -c 'echo $$')"; DO="$(sh -c 'echo $$')"; mkdir "$F.lock"; printf '%s\n' "$DO" > "$F.lock/pid.stale.$DB.1"; chmod 500 "$F.lock"
if [ -w "$F.lock" ]; then echo "SKIP the unwritable lock folder case: this user can write a mode 500 folder"; else
  timeout 60 env CM_REVIEW_LOCK_TRIES=3 "$R" acme-app 942 "$(h 1)" --round 1 >/dev/null 2>&1; A=$?
  check "a lock folder that cannot be written, holding only a dead breaker's aside pid, is refused after the tries (exit 1, not spun on)" '[ "$A" = 1 ]'
fi
chmod 700 "$F.lock"; rm -rf "${F:?}.lock"
# an EMPTY pid beside a dead breaker's aside pid: nothing is healed, so the try is counted and the start is refused, never spun on
DB="$(sh -c 'echo $$')"; N="$(lines)"; mkdir "$F.lock"; : > "$F.lock/pid"; printf '%s\n' "$DB" > "$F.lock/pid.stale.$DB.1"
timeout 12 env CM_REVIEW_LOCK_TRIES=3 "$R" acme-app 943 "$(h 1)" --round 1 >/dev/null 2>&1; A=$?
check "a lock whose pid is empty, beside a dead breaker's aside pid, is refused after the tries (exit 1, not spun on), nothing recorded" '[ "$A" = 1 ] && [ "$(lines)" = "$N" ]'
rm -rf "${F:?}.lock"
# a tail that fails after cat read the record: not read as "the last line ends in a newline", so nothing is written
mkdir -p "$ROOT/badtail"; REALTAIL="$(command -v tail)"; export REALTAIL
cat > "$ROOT/badtail/tail" <<'SHIM'
#!/bin/sh
for a; do case "$a" in */review-rounds.jsonl) exit 1 ;; esac; done
exec "$REALTAIL" "$@"
SHIM
chmod +x "$ROOT/badtail/tail"
printf '%s' "$(cat "$F")" > "$F.nonl" && mv -f "$F.nonl" "$F"; cp "$F" "$ROOT/before-tail"; N="$(lines)"
PATH="$ROOT/badtail:$PATH" "$R" acme-app 944 "$(h 1)" --round 1 >/dev/null 2>&1; A=$?
check "a failing tail on a record with no final newline exits 1 and leaves the file byte for byte and no temp file" '[ "$A" = 1 ] && cmp -s "$F" "$ROOT/before-tail" && [ "$(lines)" = "$N" ] && [ -z "$(ls -d "$F".?* 2>/dev/null)" ]'
# a dead owner's lock in a folder that cannot be written: the stale break moves nothing, so the pass counts and the start is
# refused after the tries, saying the pid is not running, never spun on
DO3="$(sh -c 'echo $$')"; mkdir "$F.lock"; printf '%s\n' "$DO3" > "$F.lock/pid"; chmod 500 "$F.lock"
if [ -w "$F.lock" ]; then echo "SKIP the unwritable stale lock case: this user can write a mode 500 folder"; else
  ERR7="$(timeout 60 env CM_REVIEW_LOCK_TRIES=3 "$R" acme-app 951 "$(h 1)" --round 1 2>&1 >/dev/null)"; A=$?
  check "a dead owner's lock in a folder that cannot be written is refused after the tries, saying the pid is not running (exit 1, not spun on)" '[ "$A" = 1 ] && grep -q "pid $DO3, which is not running" <<<"$ERR7"'
fi
chmod 700 "$F.lock"; rm -rf "${F:?}.lock"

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
ERR8="$(timeout 60 env CM_REVIEW_LOCK_TRIES=3 "$R" acme-app 959 "$(h 1)" --round 1 2>&1 >/dev/null)"; A=$?
check "a lock whose pid file says 01 is pid 1's: kept, and the start is refused as running (exit 1)" '[ "$A" = 1 ] && grep -q "pid 01, which is running" <<<"$ERR8" && [ "$(cat "$F.lock/pid" 2>/dev/null)" = 01 ]'
rm -rf "${F:?}.lock"
# a dead pid for which the C-locale retry of kill -0 succeeds (ps seeing nothing) is running: the lock is kept
DO8="$(sh -c 'echo $$')"; mkdir "$F.lock"; printf '%s\n' "$DO8" > "$F.lock/pid"
ERR8="$(kill_late; ps_fail; timeout 60 env CM_REVIEW_LOCK_TRIES=3 "$R" acme-app 960 "$(h 1)" --round 1 2>&1 >/dev/null)"; A=$?
check "a holder whose kill -0 succeeds on the C-locale retry is running: kept, and the start is refused (exit 1)" '[ "$A" = 1 ] && grep -q "pid $DO8, which is running" <<<"$ERR8" && [ "$(cat "$F.lock/pid" 2>/dev/null)" = "$DO8" ]'
rm -rf "${F:?}.lock"
# review-round.sh beside an older lib.sh without cm_pid_alive refuses to run, and a live holder's lock stays
OLD="$ROOT/oldlib"; mkdir -p "$OLD"; cp -R "$SCRIPTS/." "$OLD/"; awk '/^cm_pid_alive\(\) \{/ {s = 1} !s {print} s && /^\}/ {s = 0}' "$SCRIPTS/lib.sh" > "$OLD/lib.sh"
sleep 60 & LV=$!; mkdir "$F.lock"; printf '%s\n' "$LV" > "$F.lock/pid"
ERR8="$(timeout 60 env CM_REVIEW_LOCK_TRIES=3 "$OLD/review-round.sh" acme-app 961 "$(h 1)" --round 1 2>&1 >/dev/null)"; A=$?
check "beside a lib.sh without cm_pid_alive review-round.sh refuses (exit 1) and leaves a live holder's lock" '! grep -q "^cm_pid_alive()" "$OLD/lib.sh" && [ "$A" = 1 ] && grep -q "lib.sh has no cm_pid_alive" <<<"$ERR8" && [ "$(cat "$F.lock/pid" 2>/dev/null)" = "$LV" ] && ! grep -qF "#961\"" "$F"'
kill "$LV" 2>/dev/null; wait "$LV" 2>/dev/null; rm -rf "${F:?}.lock"
# a live pid this user may not signal (kill -0 fails with EPERM; pid 1 here) is running, wherever lock() meets it: as the holder,
# as the breaker that left an aside file, and as the pid a breaker finds aside after a fresh lock took a stale one's place
if kill -0 1 2>/dev/null || ! ps -p 1 >/dev/null 2>&1; then echo "SKIP the other-user pid cases: kill -0 1 does not fail with EPERM here"; else
  mkdir "$F.lock"; printf '1\n' > "$F.lock/pid"
  ERR8="$(timeout 60 env CM_REVIEW_LOCK_TRIES=3 "$R" acme-app 953 "$(h 1)" --round 1 2>&1 >/dev/null)"; A=$?
  check "a live holder owned by another user keeps its lock, and the start is refused after the tries as running (exit 1)" '[ "$A" = 1 ] && grep -q "pid 1, which is running" <<<"$ERR8" && [ "$(cat "$F.lock/pid" 2>/dev/null)" = 1 ] && [ -z "$(ls -A "$F.lock" | grep -vx pid)" ]'
  rm -rf "${F:?}.lock"
  DO8="$(sh -c 'echo $$')"; mkdir "$F.lock"; printf '%s\n' "$DO8" > "$F.lock/pid.stale.1.7"
  ERR8="$(timeout 60 env CM_REVIEW_LOCK_TRIES=3 "$R" acme-app 954 "$(h 1)" --round 1 2>&1 >/dev/null)"; A=$?
  check "...an aside file whose breaker is another user's live pid is left alone, and the start is refused (exit 1)" '[ "$A" = 1 ] && [ -f "$F.lock/pid.stale.1.7" ] && [ ! -e "$F.lock/pid" ]'
  rm -rf "${F:?}.lock"
  DO8="$(sh -c 'echo $$')"; mkdir "$F.lock"; printf '%s\n' "$DO8" > "$F.lock/pid"; G8="$ROOT/g-eperm"
  CM_TEST=1 CM_REVIEW_GATE_STALE="$G8" CM_REVIEW_LOCK_TRIES=3 timeout 60 "$R" acme-app 955 "$(h 1)" --round 1 >/dev/null 2>&1 & W8=$!
  waitfor "$G8.ready"; RG=$?
  rm -f "$F.lock/pid"; printf '1\n' > "$F.lock/pid"; : > "$G8.go"; wait "$W8"; A=$?
  check "...and a breaker that finds another user's live pid aside puts it back, and its start is refused (exit 1)" '[ "$RG" = 0 ] && [ "$A" = 1 ] && [ "$(cat "$F.lock/pid" 2>/dev/null)" = 1 ] && [ -z "$(ls -A "$F.lock" | grep -vx pid)" ]'
  rm -rf "${F:?}.lock"
  mkdir "$F.lock"; printf '1\n' > "$F.lock/pid"
  ERR8="$(kill_de; timeout 60 env CM_REVIEW_LOCK_TRIES=3 "$R" acme-app 956 "$(h 1)" --round 1 2>&1 >/dev/null)"; A=$?
  check "...and so it is when kill speaks another language (ps -p sees the pid, so kill's message is never read)" '[ "$A" = 1 ] && grep -q "pid 1, which is running" <<<"$ERR8" && [ "$(cat "$F.lock/pid" 2>/dev/null)" = 1 ] && [ -z "$(ls -A "$F.lock" | grep -vx pid)" ]'
  rm -rf "${F:?}.lock"
  mkdir "$F.lock"; printf '1\n' > "$F.lock/pid"
  ERR8="$(kill_de c; ps_fail; timeout 60 env CM_REVIEW_LOCK_TRIES=3 "$R" acme-app 957 "$(h 1)" --round 1 2>&1 >/dev/null)"; A=$?
  check "...and so it is when ps cannot see it either (kill's EPERM read in the C locale)" '[ "$A" = 1 ] && grep -q "pid 1, which is running" <<<"$ERR8" && [ "$(cat "$F.lock/pid" 2>/dev/null)" = 1 ] && [ -z "$(ls -A "$F.lock" | grep -vx pid)" ]'
  rm -rf "${F:?}.lock"
  DO8="$(sh -c 'echo $$')"; mkdir "$F.lock"; printf '%s\n' "$DO8" > "$F.lock/pid"
  ERR8="$(kill_de c; ps_fail; timeout 60 env CM_REVIEW_LOCK_TRIES=3 "$R" acme-app 958 "$(h 1)" --round 1 2>&1 >/dev/null)"; A=$?
  check "...while a dead pid with ps seeing nothing is still dead: its lock is cleared and the start goes through" '[ "$A" = 0 ] && [ ! -e "$F.lock" ]'
  rm -rf "${F:?}.lock"
fi

printf '\n%s passed, %s failed\n' "$PASS" "$FAIL"
[ "$FAIL" = 0 ]

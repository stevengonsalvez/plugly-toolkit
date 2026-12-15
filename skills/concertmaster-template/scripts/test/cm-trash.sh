#!/usr/bin/env bash
# cm-test: trash-cleanup (its EXIT trap moves its own mktemp dir to a trash folder; CM_TEST_KEEP_TMP=1 keeps it)
# lib.sh cm_trash (test): two paths with one base name moved back to back (one process, one second) both land under distinct names;
# a destination that is taken is never overwritten (a seeded run with the first 4 names taken uses the 5th, with all 5 taken the path
# stays and the exit is 1); a trash dir that cannot be made or written leaves the path in place with exit 1; a missing path is skipped.
#
#   scripts/test/cm-trash.sh       # exit 0 when every case passes
# shellcheck disable=SC2015,SC2016,SC2034  # check bodies are single-quoted on purpose; the exit codes are read inside them
set -uo pipefail
cm_trash_t() { local p d t i ok; d="${CM_TEST_TRASH:-${TMPDIR:-/tmp}/cm-test-trash}"; mkdir -p -- "$d" 2>/dev/null || return 1; for p in "$@"; do [ -e "$p" ] || [ -L "$p" ] || continue; ok=0; for i in 1 2 3 4 5; do t="$d/$(basename -- "$p")-$$-$RANDOM$RANDOM-$i"; [ ! -e "$t" ] && [ ! -L "$t" ] || continue; mv -n -- "$p" "$t" 2>/dev/null; if [ ! -e "$p" ] && [ ! -L "$p" ]; then ok=1; break; fi; done; [ "$ok" = 1 ] || return 1; done; }
HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(mktemp -d "${TMPDIR:-/tmp}/cm-trash-t.XXXXXX")" || { echo "cannot create a temp dir" >&2; exit 1; }
[ -n "$ROOT" ] && [ -d "$ROOT" ] || { echo "temp dir missing" >&2; exit 1; }
trap '[ "${CM_TEST_KEEP_TMP:-}" = 1 ] && echo "cm-test: CM_TEST_KEEP_TMP set, kept $ROOT" >&2 || cm_trash_t "${ROOT:?}"' EXIT
export HOME="$ROOT/home" CM_HOME="$ROOT/cm" CM_CONFIG=/nonexistent; mkdir -p "$HOME" "$CM_HOME"
# shellcheck source=SCRIPTDIR/../lib.sh
. "$HERE/../lib.sh" >/dev/null 2>&1
type cm_trash >/dev/null 2>&1 || { echo "lib.sh did not load" >&2; exit 1; }
PASS=0; FAIL=0
ok() { PASS=$((PASS + 1)); printf 'PASS %s\n' "$1"; }
bad() { FAIL=$((FAIL + 1)); printf 'FAIL %s\n' "$1"; }
check() { if (eval "$2"); then ok "$1"; else bad "$1"; fi; }
TD="$ROOT/trash"; export CM_TRASH_DIR="$TD"
cnt() { find "$1" -mindepth 1 -maxdepth 1 | wc -l | tr -d ' '; }

echo "--- one base name, one second, one process"
mkdir -p "$ROOT/a" "$ROOT/b"; echo one > "$ROOT/a/x"; echo two > "$ROOT/b/x"
cm_trash "$ROOT/a/x"; RA=$?; cm_trash "$ROOT/b/x"; RB=$?
check "two files named x moved one after the other both land: exit 0, two entries, neither overwrote the other" '[ "$RA" = 0 ] && [ "$RB" = 0 ] && [ "$(cnt "$TD")" = 2 ] && [ ! -e "$ROOT/a/x" ] && [ ! -e "$ROOT/b/x" ] && [ "$(cat "$TD"/x-* | sort | tr "\n" " ")" = "one two " ]'
for i in $(seq 1 40); do echo "n$i" > "$ROOT/a/y"; cm_trash "$ROOT/a/y" || break; done
check "forty moves of the same name in a row: forty entries" '[ "$(find "$TD" -name "y-*" | wc -l | tr -d " ")" = 40 ]'
mkdir -p "$ROOT/d1" "$ROOT/d2"; echo p > "$ROOT/d1/f"; echo q > "$ROOT/d2/f"
cm_trash "$ROOT/d1" "$ROOT/d2" "$ROOT/missing"; R=$?
check "two directories and a missing path in one call: exit 0, both moved, the missing one skipped" '[ "$R" = 0 ] && [ "$(find "$TD" -name "d?-*" | wc -l | tr -d " ")" = 2 ]'

echo "--- a taken name is never overwritten"
date() { echo 20000101T000000Z; }
seed_names() { # $1 = how many of the 5 names to take; the seeded RANDOM run is the one cm_trash will repeat
  local k a; RANDOM=7; CM_TRASH_SEQ=0
  for k in $(seq 1 "$1"); do a="$RANDOM$RANDOM"; echo "taken$k" > "$TD/z-20000101T000000Z-$$-1-$a"; done
  for k in $(seq "$(( $1 + 1 ))" 5); do :; done
}
cm_trash_t "$TD"; mkdir -p "$TD"
echo keep > "$ROOT/a/z"; seed_names 4; RANDOM=7; CM_TRASH_SEQ=0
cm_trash "$ROOT/a/z"; R=$?
check "with the first 4 candidate names taken the 5th is used: exit 0, the 4 taken files are untouched" '[ "$R" = 0 ] && [ ! -e "$ROOT/a/z" ] && [ "$(grep -l "^taken" "$TD"/z-* | wc -l | tr -d " ")" = 4 ] && [ "$(grep -l "^keep" "$TD"/z-* | wc -l | tr -d " ")" = 1 ]'
cm_trash_t "$TD"; mkdir -p "$TD"
echo keep > "$ROOT/a/z"; seed_names 5; RANDOM=7; CM_TRASH_SEQ=0
cm_trash "$ROOT/a/z" 2>"$ROOT/err"; R=$?; ERR="$(cat "$ROOT/err")"   # not in a command substitution: bash reseeds RANDOM in a subshell
check "with all 5 candidate names taken the path stays, exit 1, the message names it and says no free name, no taken file changed" '[ "$R" = 1 ] && [ -e "$ROOT/a/z" ] && printf "%s" "$ERR" | grep -q "no free name" && [ "$(grep -l "^taken" "$TD"/z-* | wc -l | tr -d " ")" = 5 ] && ! grep -q "^keep" "$TD"/z-*'
unset -f date

echo "--- a failing move is reported once, a successful move is final"
echo f > "$ROOT/a/m"; : > "$ROOT/mvcalls"
mv() { echo call >> "$ROOT/mvcalls"; echo "mv: simulated disk error" >&2; return 1; }
cm_trash "$ROOT/a/m" 2>"$ROOT/err"; R=$?
unset -f mv
check "a mv that fails while the name is still free: tried ONCE (no repeat, no partial copies), exit 1, mv's own text reported, the path stays" '[ "$R" = 1 ] && [ "$(wc -l < "$ROOT/mvcalls" | tr -d " ")" = 1 ] && grep -q "simulated disk error" "$ROOT/err" && grep -q "cannot move" "$ROOT/err" && [ -e "$ROOT/a/m" ]'
echo g > "$ROOT/a/r"; G0="$(find "$TD" -name "r-*" | wc -l | tr -d " ")"
mv() { command mv "$@" && echo recreated > "$ROOT/a/r"; }
cm_trash "$ROOT/a/r" 2>/dev/null; R=$?
unset -f mv
check "a source that is recreated right after a successful move is not a collision: exit 0, one entry, no retry" '[ "$R" = 0 ] && [ "$(find "$TD" -name "r-*" | wc -l | tr -d " ")" = $((G0 + 1)) ]'

echo g > "$ROOT/a/k"; : > "$ROOT/skipcalls"; G1="$(find "$TD" -name "k-*" | wc -l | tr -d " ")"
mv() { echo call >> "$ROOT/skipcalls"; return 0; }
cm_trash "$ROOT/a/k" 2>"$ROOT/err"; R=$?
unset -f mv
check "a mv that exits 0 without moving (old GNU mv -n skipping a target): not success, 5 tries, exit 1, the path stays" '[ "$R" = 1 ] && [ -e "$ROOT/a/k" ] && [ "$(wc -l < "$ROOT/skipcalls" | tr -d " ")" = 5 ] && grep -q "no free name" "$ROOT/err" && [ "$(find "$TD" -name "k-*" | wc -l | tr -d " ")" = "$G1" ]'
echo g > "$ROOT/a/k2"; : > "$ROOT/skipcalls"
mv() { echo call >> "$ROOT/skipcalls"; if [ "$(wc -l < "$ROOT/skipcalls" | tr -d " ")" -ge 3 ]; then command mv "$@"; else return 0; fi; }
cm_trash "$ROOT/a/k2" 2>/dev/null; R=$?
unset -f mv
check "a skipped move that then succeeds on the third name: exit 0, moved, three mv calls" '[ "$R" = 0 ] && [ ! -e "$ROOT/a/k2" ] && [ "$(wc -l < "$ROOT/skipcalls" | tr -d " ")" = 3 ]'

echo "--- a trash dir that cannot be used"
echo w > "$ROOT/a/w"; : > "$ROOT/notadir"
CM_TRASH_DIR="$ROOT/notadir/sub" cm_trash "$ROOT/a/w" 2>/dev/null; R=$?
check "a trash dir that cannot be made: exit 1, the path stays" '[ "$R" = 1 ] && [ -e "$ROOT/a/w" ]'
if [ "$(id -u)" = 0 ]; then ok "a trash dir that cannot be written: skipped (root ignores the mode bits)"; else
mkdir -p "$ROOT/ro"; chmod 500 "$ROOT/ro"
CM_TRASH_DIR="$ROOT/ro" cm_trash "$ROOT/a/w" 2>/dev/null; R=$?
chmod 700 "$ROOT/ro"
check "a trash dir that cannot be written: exit 1, the path stays" '[ "$R" = 1 ] && [ -e "$ROOT/a/w" ]'
fi

echo "--- cm_sha256"
check "cm_sha256 of 'abc' is the known digest" '[ "$(printf abc | cm_sha256)" = ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad ]'
check "cm_sha256 of nothing is the digest of the empty string" '[ "$(printf "" | cm_sha256)" = e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855 ]'
mkdir -p "$ROOT/nohash"
check "with no hashing tool on the PATH cm_sha256 exits 1 and prints nothing" 'O="$(PATH="$ROOT/nohash" cm_sha256 </dev/null 2>/dev/null)"; [ "$?" = 1 ] && [ -z "$O" ]'

printf '\n%s passed, %s failed\n' "$PASS" "$FAIL"
[ "$FAIL" = 0 ]

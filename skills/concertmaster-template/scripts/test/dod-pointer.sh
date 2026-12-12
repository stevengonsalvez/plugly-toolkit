#!/usr/bin/env bash
# dod-pointer.sh (test): cm_with_dod_pointer (scripts/lib.sh), the one place a scripted nudge gets the pointer back to
# the brief's DONE and NOT DONE lines (SKILL.md hard rule 31). Behaviour only: exact outputs, no network, no CLI.
#
#   scripts/test/dod-pointer.sh     # exit 0 when every case passes
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
export CM_CONFIG="$HERE/fixtures/config.test.yaml"
# shellcheck source=/dev/null
. "$HERE/../lib.sh"
PASS=0; FAIL=0
ptr() { # ptr <label> <input> <want>
  local got; got="$(cm_with_dod_pointer "$2"; printf x)"; got="${got%x}"
  if [ "$got" = "$3" ]; then PASS=$((PASS + 1)); printf 'PASS %s\n' "$1"; else FAIL=$((FAIL + 1)); printf 'FAIL %s\n  want [%s]\n  got  [%s]\n' "$1" "$3" "$got"; fi
}
P='DONE and NOT DONE: as in your brief.'
ptr "plain text gets the pointer once, after a space" "Resumed after a restart." "Resumed after a restart. $P"
ptr "text that already ends with it is unchanged" "Resumed. $P" "Resumed. $P"
ptr "reuse is exact: the helper applied twice equals once" "$(cm_with_dod_pointer 'Resumed.')" "Resumed. $P"
ptr "trailing space after the pointer does not add a second one" "Resumed. $P " "Resumed. $P "
ptr "trailing newline and tabs after the pointer do not add a second one" "$(printf 'Resumed. %s\t \n' "$P")" "$(printf 'Resumed. %s\t \n' "$P")"
ptr "a pointer quoted mid-text does not suppress the real one" "Your status said: $P then stopped." "Your status said: $P then stopped. $P"
ptr "a slash command is left untouched" "/loop /concertmaster tick" "/loop /concertmaster tick"
ptr "a slash command that mentions the pointer words is untouched" "/loop re-arm" "/loop re-arm"
ptr "empty text gets just the pointer" "" " $P"
printf '%s passed, %s failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]

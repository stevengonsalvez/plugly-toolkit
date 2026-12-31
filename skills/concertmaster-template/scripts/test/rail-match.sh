#!/usr/bin/env bash
# rail-match.sh (test): cm_rail_match of lib.sh, the one matcher of the deploy.rails globs. A path is railed without regard to case
# (wearableOAuth.ts by **/*auth*), a glob that matched in the exact form still matches (bracket classes), and the caller's
# nocasematch setting is not part of the answer and is back as it was. `**` matches like `*`.
#
#   scripts/test/rail-match.sh        # exit 0 when every case passes
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
CM_CONFIG="$HERE/fixtures/config.allowlist.yaml" . "$HERE/../lib.sh" 2>/dev/null
type cm_rail_match >/dev/null 2>&1 || { echo "FAIL: cm_rail_match is not defined by lib.sh"; echo "rail-match: 0 passed, 1 failed"; exit 1; }
PASS=0; FAIL=0
t() { # t <path> <glob> <match|none> <label>
  local got=none; cm_rail_match "$1" "$2" && got=match
  if [ "$got" = "$3" ]; then PASS=$((PASS + 1)); printf 'PASS %s\n' "$4"; else FAIL=$((FAIL + 1)); printf 'FAIL %s: %s on %s is %s, wanted %s\n' "$4" "$2" "$1" "$got" "$3"; fi
}
G='**/*auth*'
t functions/src/wearableOAuth.ts "$G" match "a capital letter in the word is railed (OAuth)"
t src/AuthScreen.tsx "$G" match "AuthScreen.tsx is railed"
t app/RevenueCat.ts '**/*revenuecat*' match "RevenueCat.ts is railed"
t src/author.ts "$G" match "src/author.ts stays railed"
t src/main/Readme.ts "$G" none "a capital letter without a rail word stays unrailed"
t src/Auth.ts 'src/[[:upper:]]*' match "a bracket class that matched exactly still matches"
t src/ax 'src/[!A-Z]x' match "a negated bracket range that matched exactly still matches"
t src/ab 'src/[!A-Z]x' none "a bracket glob that did not match stays a miss"
t auth.ts "$G" match "a **/ glob also matches a file at the top of the repo"
t AuthScreen.tsx "$G" match "a top-level file, a capital letter in the word"
t Readme.ts "$G" none "a top-level file with no rail word stays unrailed"
t src/author.ts '**/*auth*' match "a path under a folder is still railed"
t ios/App.swift 'ios/**' match "a glob that does not start with **/ is unchanged"
t App.swift 'ios/**' none "a glob with a folder part does not match a top-level file"
t '' '**/' none "a glob that is only **/ has no second form: it does not match an empty path"
shopt -s nocasematch
t src/ax 'src/[!A-Z]x' match "with nocasematch already on, the first comparison is still exact"
shopt -q nocasematch && { PASS=$((PASS + 1)); echo "PASS nocasematch is still on after the call"; } || { FAIL=$((FAIL + 1)); echo "FAIL nocasematch was on before the call and is off after it"; }
shopt -u nocasematch
t src/AX 'src/ax' match "a plain glob matches without regard to case"
shopt -q nocasematch && { FAIL=$((FAIL + 1)); echo "FAIL nocasematch was off before the call and is on after it"; } || { PASS=$((PASS + 1)); echo "PASS nocasematch is still off after the call"; }
printf 'rail-match: %d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" = 0 ]

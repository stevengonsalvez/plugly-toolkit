#!/usr/bin/env bash
# cm-test: rm-cleanup (its EXIT trap rm -rf-s its own mktemp dir; CM_TEST_KEEP_TMP=1 keeps it)
# shellcheck disable=SC2015  # pass() always succeeds, so A && pass || fail is if-then-else here
# health.document_cmd (test, #508): cm-status.sh renders a project's own status document in place of lane-health.sh's.
# No setting changes nothing; a failing script, no document or a path outside the skill folder fails the view.
#
#   scripts/test/status-document.sh     # exit 0 when every case passes
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
command -v yq >/dev/null 2>&1 || { echo "SKIP status-document (no yq)"; exit 0; }
ROOT="$(mktemp -d "${TMPDIR:-/tmp}/cm-status-doc-t.XXXXXX")" || { echo "cannot create a temp dir" >&2; exit 1; }
if [ -z "$ROOT" ] || [ ! -d "$ROOT" ]; then echo "temp dir missing" >&2; exit 1; fi
trap '[ "${CM_TEST_KEEP_TMP:-}" = 1 ] && echo "cm-test: CM_TEST_KEEP_TMP set, kept $ROOT" >&2 || rm -rf -- "${ROOT:?}"' EXIT
PASS=0; FAIL=0
pass() { PASS=$((PASS + 1)); printf 'PASS %s\n' "$1"; }
fail() { FAIL=$((FAIL + 1)); printf 'FAIL %s: %s\n' "$1" "$2"; }

# a skill folder of its own, so a script can sit inside it; lane-health.sh is a stub that says it ran
SKILL="$ROOT/skill"; mkdir -p "$SKILL/own"
cp -R "$HERE/.." "$SKILL/scripts"
doc() { # doc <lead name>
  printf '{"generatedAt":"2027-01-10T12:00:00Z","hosts":[{"host":"cloud-1","ok":true},{"host":"cloud-2","ok":false}],"sessions":[{"key":"a","name":"%s","host":"cloud-1","word":"running","mark":"●","isLead":true},{"key":"b","name":"helper","host":"cloud-1","parent":"a","isLead":false},{"key":"c","name":"other-lead","host":"cloud-2","word":"running","isLead":true}]}\n' "$1"
}
doc from-lane-health > "$ROOT/health.json"
doc from-own-script > "$ROOT/own.json"
printf '#!/usr/bin/env bash\ncat %q\n' "$ROOT/health.json" > "$SKILL/scripts/lane-health.sh"
printf '#!/usr/bin/env bash\ncat %q\n' "$ROOT/own.json" > "$SKILL/own/good.sh"
printf '#!/usr/bin/env bash\ncat %q\nexit 1\n' "$ROOT/own.json" > "$SKILL/own/fails.sh"
printf '#!/usr/bin/env bash\necho "{}"\n' > "$SKILL/own/empty.sh"
cp "$SKILL/own/good.sh" "$ROOT/outside.sh"
chmod +x "$SKILL/scripts/lane-health.sh" "$SKILL"/own/*.sh "$ROOT/outside.sh"
ln -s "$ROOT/outside.sh" "$SKILL/own/link.sh"

view() { # view <document_cmd, or empty for none> [args]: sets OUT and RC
  local cmd="$1"; shift
  if [ -n "$cmd" ]; then printf 'health:\n  document_cmd: %s\n' "$cmd"; else printf 'health: {}\n'; fi > "$ROOT/config.yaml"
  OUT="$(CM_CONFIG="$ROOT/config.yaml" CM_HOME="$ROOT/home" "$SKILL/scripts/cm-status.sh" "$@" 2>&1)"; RC=$?
}

view ""
grep -q from-lane-health <<<"$OUT" && pass "no setting: lane-health.sh as before" || fail "no setting" "rc $RC: $OUT"
view own/good.sh
grep -q from-own-script <<<"$OUT" && ! grep -q from-lane-health <<<"$OUT" && pass "a working script is shown" || fail "working script" "rc $RC: $OUT"
grep -q 'helper.*?' <<<"$OUT" && pass "a field that cannot be read shows as ?" || fail "missing field" "$OUT"
view own/good.sh --lead a
grep -q helper <<<"$OUT" && ! grep -qE 'other-lead|cloud-2' <<<"$OUT" && pass "--lead keeps the lead and its own" || fail "--lead" "rc $RC: $OUT"
for bad in own/fails.sh own/empty.sh own/missing.sh ../outside.sh own/link.sh "$ROOT/outside.sh"; do
  view "$bad"
  [ "$RC" = 1 ] && ! grep -qE 'NEEDS A LOOK|from-' <<<"$OUT" && pass "no view: ${bad##*/}" || fail "no view: $bad" "rc $RC: $OUT"
done

printf '%s passed, %s failed\n' "$PASS" "$FAIL"
[ "$FAIL" = 0 ]

#!/usr/bin/env bash
# cm-test: rm-cleanup (its EXIT trap rm -rf-s its own mktemp dir; CM_TEST_KEEP_TMP=1 keeps it)
# temp-register.sh (test, #256 E-T28): a register of temporary things (credentials, certificates, tunnels, demo debris) with
# names, owner and expiry only. Covers: add, list, done; check names what is expired or due inside the window and prints names
# only (never the owner, never a value); a token given as a name, an owner or an extra argument is refused without being
# repeated and never reaches the file; a register that cannot be read fails loudly, never as "nothing due".
#
#   scripts/test/temp-register.sh     # exit 0 when every case passes
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
T="$HERE/../temp-register.sh"
ROOT="$(mktemp -d "${TMPDIR:-/tmp}/cm-tempreg-t.XXXXXX")" || { echo "cannot create a temp dir" >&2; exit 1; }
if [ -z "$ROOT" ] || [ ! -d "$ROOT" ]; then echo "temp dir missing" >&2; exit 1; fi
trap '[ "${CM_TEST_KEEP_TMP:-}" = 1 ] && echo "cm-test: CM_TEST_KEEP_TMP set, kept $ROOT" >&2 || rm -rf -- "${ROOT:?}"' EXIT
PASS=0; FAIL=0
pass() { PASS=$((PASS + 1)); printf 'PASS %s\n' "$1"; }
fail() { FAIL=$((FAIL + 1)); printf 'FAIL %s: %s\n' "$1" "${2:-}"; }
export CM_HOME="$ROOT/home" CM_NOW=2026-11-24T12:00:00Z; unset CM_TEMP_WARN_H
printf 'schema: concertmaster.config/v1\nproject: { id: acme }\ngithub: { org: AcmeOrg, main_repo: acme-app }\n' > "$ROOT/config.yaml"
export CM_CONFIG="$ROOT/config.yaml"
F="$CM_HOME/temp-register.json"
tr_() { OUT="$(bash "$T" "$@" 2>"$ROOT/err")"; RC=$?; ERR="$(cat "$ROOT/err")"; }

tr_ check
[ "$RC" = 0 ] && [ -z "$OUT" ] && [ ! -e "$F" ] && pass "no register yet: check is quiet, exit 0, and makes no file" || fail "empty" "rc=$RC $OUT $ERR"
tr_ add preview-tunnel --owner lane-web --expires 2026-11-30
A=$RC; tr_ add demo-db --owner lane-api --expires 2026-11-24T11:00:00Z; B=$RC; tr_ add staging-cert --owner lane-ops --expires 2026-11-25T08:00:00Z; C=$RC
[ "$A$B$C" = 000 ] && [ "$(jq -c '[.entries[] | keys] | unique' "$F")" = '[["expires","name","owner"]]' ] \
  && pass "add keeps name, owner and expiry, and nothing else" || fail "add" "$A$B$C $ERR $(cat "$F" 2>/dev/null)"
[ "$(jq -r '.entries[] | select(.name == "preview-tunnel") | .expires' "$F")" = 2026-11-30T23:59:59Z ] && pass "a date alone means the end of that day" || fail "date" "$(cat "$F")"
[ "$(stat -c %a "$F" 2>/dev/null || stat -f %Lp "$F")" = 600 ] && pass "the register is owner-only" || fail "mode" "$(ls -l "$F")"
tr_ list
[ "$RC" = 0 ] && [ "$(printf '%s\n' "$OUT" | head -n 1)" = "demo-db	lane-api	2026-11-24T11:00:00Z" ] && [ "$(printf '%s\n' "$OUT" | wc -l)" = 3 ] \
  && pass "list: name, owner, expiry, soonest first" || fail "list" "rc=$RC $OUT"
tr_ check
[ "$RC" = 1 ] && [ "$OUT" = "temp-register: EXPIRED demo-db
temp-register: DUE staging-cert" ] && pass "check: exit 1, the expired and the due-within-24h by name only; the one a week out is not named" || fail "check" "rc=$RC $OUT"
CM_TEMP_WARN_H=1 tr_ check
[ "$RC" = 1 ] && [ "$OUT" = "temp-register: EXPIRED demo-db" ] && pass "CM_TEMP_WARN_H narrows the window" || fail "window" "rc=$RC $OUT"
tr_ add staging-cert --owner lane-ops --expires 2026-12-24
[ "$RC" = 0 ] && [ "$(jq '.entries | length' "$F")" = 3 ] && [ "$(jq -r '.entries[] | select(.name == "staging-cert") | .expires' "$F")" = 2026-12-24T23:59:59Z ] \
  && pass "add of a known name replaces it (a renewal)" || fail "renew" "$(cat "$F")"
tr_ "done" demo-db; A=$RC; tr_ check; B=$RC
[ "$A$B" = 00 ] && [ -z "$OUT" ] && [ "$(jq '.entries | length' "$F")" = 2 ] && pass "done takes the entry out" || fail "done" "$A$B $OUT $ERR"
tr_ "done" never-there
[ "$RC" = 2 ] && pass "done of an unknown name: exit 2" || fail "done unknown" "rc=$RC $OUT"

# two `done` calls at once: the entry is looked up under the writer lock, so exactly one of them takes it out (#492)
tr_ add twice --owner o --expires 2026-12-24
mkdir "$F.lock"
bash "$T" "done" twice >/dev/null 2>&1 & P1=$!
bash "$T" "done" twice >/dev/null 2>&1 & P2=$!
sleep 2; rmdir "$F.lock"
wait "$P1"; A=$?; wait "$P2"; B=$?
{ [ "$A$B" = 02 ] || [ "$A$B" = 20 ]; } && [ "$(jq '[.entries[] | select(.name == "twice")] | length' "$F")" = 0 ] \
  && pass "two done calls at once: one takes the entry out, the other exits 2" || fail "concurrent done" "$A$B $(cat "$F")"

# a value never gets in, and is never repeated back
TOK="gh""p_$(printf 'a%.0s' $(seq 1 36))"; before="$(cat "$F")"; BAD=""
for try in "add|$TOK|--owner|o|--expires|2026-12-01" "add|n|--owner|$TOK|--expires|2026-12-01" "add|n|--owner|o|--expires|2026-12-01|$TOK" "add|n|--owner|o|--expires|$TOK" "add|n|--value|$TOK" "done|$TOK" "$TOK"; do
  IFS='|' read -r -a args <<<"$try"; tr_ "${args[@]}"
  [ "$RC" = 2 ] && ! grep -qF "$TOK" <<<"$OUT$ERR" || BAD="$BAD [${args[0]} ${#args[@]} rc=$RC]"
done
[ -z "$BAD" ] && [ "$(cat "$F")" = "$before" ] && pass "a token as a name, an owner, a date or an extra argument: exit 2, not repeated, the file unchanged" || fail "token" "$BAD"
BAD=""; for d in 2026-13-01 2026-02-30 tomorrow 2026-12-01T10:00:00+01:00; do tr_ add x --owner o --expires "$d"; [ "$RC" = 2 ] || BAD="$BAD [$d rc=$RC]"; done
[ -z "$BAD" ] && pass "a date that does not exist or is not UTC is refused" || fail "dates" "$BAD"
tr_ add x --owner o; [ "$RC" = 2 ] && pass "no expiry: refused (a temporary thing has one)" || fail "no expiry" "rc=$RC"
# a hand-edited entry that looks like a credential is not printed
jq --arg t "$TOK" '.entries += [{name: $t, owner: "o", expires: "2026-11-01T00:00:00Z"}]' "$F" > "$F.x" && mv "$F.x" "$F"
tr_ check; A="$RC"; O1="$OUT$ERR"; tr_ list; O2="$OUT$ERR"; N="$(jq '.entries | length' "$F")"
[ "$A" = 2 ] && grep -q "entry $N of" <<<"$O1" && ! grep -qF "$TOK" <<<"$O1$O2" && pass "a credential-shaped entry written by hand: exit 2, never printed by check or list" || fail "hand token" "rc=$A"
# unreadable is never "nothing due"
BAD=""; for body in 'not json' '{"entries":{}}' '{"entries":[{"name":"a"}]}' '{"entries":[{"name":"a","owner":"o","expires":"soon"}]}' ''; do
  printf '%s' "$body" > "$F"; tr_ check; [ "$RC" = 2 ] && [ -n "$ERR" ] || BAD="$BAD [$body rc=$RC]"; done
[ -z "$BAD" ] && pass "a register that cannot be read: exit 2 and says so, never a clean check" || fail "unreadable" "$BAD"

# ---- round 1 of the review: unreachable is not empty; a stored entry is held to the rules of add, on reading and before writing ----
mv "$F" "$F.aside" 2>/dev/null; ln -s "$ROOT/nowhere/register.json" "$F"
tr_ check; A="$RC"; tr_ list; B="$RC"; tr_ add t1 --owner o --expires 2026-12-01; C="$RC"
[ "$A$B$C" = 222 ] && [ -n "$ERR" ] && [ -L "$F" ] && pass "a dangling symlink is not an empty register: check, list and add exit 2, the link stays" || fail "dangling" "$A$B$C $OUT $ERR"
mv "$F" "$ROOT/dangling.aside"
if [ "$(id -u)" = 0 ]; then echo "SKIP a folder with no permission: running as root, permissions do not bind"
else
  printf '{"entries":[{"name":"old","owner":"o","expires":"2026-01-01T00:00:00Z"}]}' > "$F"; chmod 000 "$CM_HOME"
  tr_ check; A="$RC"; E="$ERR"; chmod 700 "$CM_HOME"
  [ "$A" = 2 ] && [ -n "$E" ] && pass "a folder that cannot be entered: check exits 2, never a clean check" || fail "no permission" "rc=$A $OUT $E"
  mv "$F" "$ROOT/perm.aside"
fi
CM_HOME="$ROOT/a-file"; printf x > "$CM_HOME"; tr_ check; A="$RC"; export CM_HOME="$ROOT/home"
[ "$A" = 2 ] && pass "a CM_HOME that is a file: check exits 2" || fail "home is a file" "rc=$A $OUT"
GOOD='{"name":"ok","owner":"o","expires":"2026-12-30T00:00:00Z"}'
n=0
while IFS='|' read -r what entry; do
  n=$((n + 1)); printf '{"entries":[%s,%s]}' "$GOOD" "$entry" > "$F"; before="$(cat "$F")"
  tr_ check; A="$RC"; E="$ERR$OUT"; tr_ list; B="$RC"; tr_ add t2 --owner o --expires 2026-12-01; C="$RC"
  [ "$A$B$C" = 222 ] && grep -q 'entry 2' <<<"$E" && [ "$(cat "$F")" = "$before" ] \
    && pass "stored entry with $what: check, list and add exit 2, it names entry 2, nothing written" || fail "entry $what" "$A$B$C $E"
done <<'BAD'
an empty owner|{"name":"x","owner":"","expires":"2026-12-30T00:00:00Z"}
a name that starts with a dash|{"name":"-x","owner":"o","expires":"2026-12-30T00:00:00Z"}
an extra field|{"name":"x","owner":"o","expires":"2026-12-30T00:00:00Z","value":"v"}
a newline in the owner|{"name":"x","owner":"o\n","expires":"2026-12-30T00:00:00Z"}
a newline in the name|{"name":"x\ny","owner":"o","expires":"2026-12-30T00:00:00Z"}
a newline in the expiry|{"name":"x","owner":"o","expires":"2026-12-30T00:00:00Z\n"}
a name over 80 characters|{"name":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","owner":"o","expires":"2026-12-30T00:00:00Z"}
an empty expiry|{"name":"x","owner":"o","expires":""}
no expiry|{"name":"x","owner":"o"}
BAD
printf '{"entries":[%s],"entries":[]}' "$GOOD" > "$F"; before="$(cat "$F")"; tr_ check; A="$RC"; tr_ add t3 --owner o --expires 2026-12-01
[ "$A$RC" = 22 ] && [ "$(cat "$F")" = "$before" ] && pass "entries given twice: check and add exit 2, nothing hidden or dropped" || fail "doubled key" "$A$RC $OUT"
printf '#!/usr/bin/env bash\nexit 2\n' > "$ROOT/grep-fails"; mkdir -p "$ROOT/stub2"; mv "$ROOT/grep-fails" "$ROOT/stub2/grep"; chmod +x "$ROOT/stub2/grep"
printf '{"entries":[%s]}' "$GOOD" > "$F"; before="$(cat "$F")"; PATH="$ROOT/stub2:$PATH" tr_ add "$TOK" --owner o --expires 2026-12-01; A="$RC$OUT"; PATH="$ROOT/stub2:$PATH" tr_ list
[ "$A$RC$OUT" = 22 ] && [ "$(cat "$F")" = "$before" ] && ! grep -qF "$TOK" <<<"$ERR" && pass "the credential check itself fails: add and list exit 2, nothing stored or printed" || fail "broken check" "$A $RC $OUT"
# only one kind of grep fails: the made-up token is still known, the shape that grep looks for is not
REAL_GREP="$(command -v grep)"; mkdir -p "$ROOT/stub3"; printf '#!/usr/bin/env bash\n[ "$1" != -Eqi ] || exit 2\nexec "%s" "$@"\n' "$REAL_GREP" > "$ROOT/stub3/grep"; chmod +x "$ROOT/stub3/grep"
GL="gl""pat-abcdefghijkl"; before="$(cat "$F")"; PATH="$ROOT/stub3:$PATH" tr_ add "$GL" --owner o --expires 2026-12-01; A="$RC$OUT"; PATH="$ROOT/stub3:$PATH" tr_ check; B="$RC$OUT"
[ "$A$B" = 22 ] && [ "$(cat "$F")" = "$before" ] && ! grep -qF "$GL" <<<"$ERR" && pass "one scanner of the credential check fails: add and check exit 2, nothing stored or printed" || fail "partly broken check" "$A $B"
LONG="$ROOT/$(printf 'd%.0s' $(seq 1 256))"; CM_HOME="$LONG"; tr_ check; A="$RC$OUT"; tr_ list; B="$RC$OUT"; export CM_HOME="$ROOT/home"
[ "$A$B" = 22 ] && pass "a CM_HOME with a name too long for the disk: check and list exit 2, never a clean check" || fail "long name" "$A $B"
# a CM_HOME that goes up from a link: the file is looked for where it is read, not where the text of the path points
mkdir -p "$ROOT/deep/sub"; ln -s "$ROOT/deep/sub" "$ROOT/link"; printf '{"entries":[{"name":"old","owner":"o","expires":"2026-01-01T00:00:00Z"}]}' > "$ROOT/deep/temp-register.json"
CM_HOME="$ROOT/link/.."; tr_ check; A="$RC"; B="$OUT"; export CM_HOME="$ROOT/home"
[ "$A" = 1 ] && grep -q 'EXPIRED old' <<<"$B" && pass "a CM_HOME that goes up from a link: the register there is read, never taken as absent" || fail "link and .." "$A $B"
# a key of a kind no list knows, and a bot token whose text is broken up by signs
before="$(cat "$F")"; BAD=""
for t in "1234567""89:AA""Hk-x_9Qe-7bR_t2Lm-Zp4_wYc8-Nf3_s" "q7Zk2""mPx9Rt4Lw8Bn6Vc3"; do tr_ add "$t" --owner o --expires 2026-12-01; { [ "$RC" = 2 ] && [ -z "$OUT" ] && ! grep -qF "$t" <<<"$ERR"; } || BAD="$BAD [$RC]"; done
tr_ add staging-certificate-of-the-demo-host-2026 --owner ops-lane --expires 2026-12-01; [ "$RC" = 0 ] || BAD="$BAD [name $RC]"
printf '%s' "$before" > "$F"; [ -z "$BAD" ] && pass "a bot token and an unknown key are refused, a long name with signs is taken" || fail "key shapes" "$BAD"
# the reader that lists the names for the credential check fails: nothing is taken as checked
mkdir -p "$ROOT/stub"; REAL_JQ="$(command -v jq)"
printf '#!/usr/bin/env bash\ncase "$*" in *".name, .owner"*) exit 5 ;; esac\nexec "%s" "$@"\n' "$REAL_JQ" > "$ROOT/stub/jq"; chmod +x "$ROOT/stub/jq"
printf '{"entries":[%s]}' "$GOOD" > "$F"; PATH="$ROOT/stub:$PATH" tr_ list
[ "$RC" = 2 ] && [ -z "$OUT" ] && pass "the names cannot be listed for the credential check: exit 2, nothing printed" || fail "producer" "rc=$RC $OUT"
printf '{"entries":[%s],"value":"v"}' "$GOOD" > "$F"; tr_ check
[ "$RC" = 2 ] && pass "a field beside entries in the file: exit 2" || fail "top level" "rc=$RC $OUT"

printf '%s passed, %s failed\n' "$PASS" "$FAIL"
[ "$FAIL" = 0 ]

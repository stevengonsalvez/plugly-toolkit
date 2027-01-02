#!/usr/bin/env bash
# cm-test: rm-cleanup (its EXIT trap rm -rf-s its own mktemp dir; CM_TEST_KEEP_TMP=1 keeps it)
# shellcheck disable=SC2015  # "A && ok || bad": ok never fails
# lane-record.sh (test): a stub gh (fixtures/gh-issue-comments) and a temp ledger, run from a copy of the scripts with
# no config.yaml beside them. post makes one comment per change and none for a repeat, records recordedState, reports
# a gh failure without recording, refuses a bad line or a lane with no issue; read takes the newest trusted one-line
# comment of that lane only.
#
#   scripts/test/lane-record.sh       # exit 0 when every case passes
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(mktemp -d "${TMPDIR:-/tmp}/cm-lane-record.XXXXXX")" || { echo "cannot create a temp dir" >&2; exit 1; }
[ -n "$ROOT" ] && [ -d "$ROOT" ] || { echo "temp dir missing" >&2; exit 1; }
trap '[ "${CM_TEST_KEEP_TMP:-}" = 1 ] && echo "cm-test: CM_TEST_KEEP_TMP set, kept $ROOT" >&2 || rm -rf -- "${ROOT:?}"' EXIT
command -v jq >/dev/null 2>&1 && command -v yq >/dev/null 2>&1 || { echo "missing dependency: jq or yq" >&2; exit 1; }
PASS=0; FAIL=0
ok() { PASS=$((PASS + 1)); printf 'PASS %s\n' "$1"; }
bad() { FAIL=$((FAIL + 1)); printf 'FAIL %s: %s\n' "$1" "${2:-}"; }

mkdir -p "$ROOT/skill/scripts" "$ROOT/bin" "$ROOT/stub" "$ROOT/cm"
cp "$HERE/../lib.sh" "$HERE/../jdupkeys" "$HERE/../lane-record.sh" "$ROOT/skill/scripts/"
cp "$HERE/fixtures/gh-issue-comments" "$ROOT/bin/gh"; chmod +x "$ROOT/bin/gh"
unset CM_ORG CM_REPO CM_LEDGER CM_LEDGER_BAK CM_PROJECT_ID
export PATH="$ROOT/bin:$PATH" STUB="$ROOT/stub" CM_HOME="$ROOT/cm" TMPDIR="$ROOT"
cat > "$ROOT/config.yaml" <<'EOF'
schema: concertmaster.config/v1
project: { id: acme }
github: { org: AcmeOrg, main_repo: acme-app }
lanes:
  - { name: lane-a, standing: true, issue: 11 }
  - { name: lane-ab, standing: true, issue: 11 }
  - { name: lane-c, standing: true }
  - { name: lane-h, standing: true, issue: 13 }
  - { name: lane-hh, standing: true, issue: 13 }
  - { name: lane-hs, standing: true, issue: 14 }
  - { name: lane-hx, standing: true, issue: 15 }
  - { name: lane-hu, standing: true, issue: 16 }
  - { name: lane-hv, standing: true, issue: 17 }
  - { name: lane-ha, standing: true, issue: 18 }
  - { name: lane-hc, standing: true, issue: 19 }
  - { name: lane-hw, standing: true, issue: 20 }
  - { name: lane-hn, standing: true, issue: 21 }
  - { name: lane-he, standing: true, issue: 22 }
  - { name: lane-hj, standing: true, issue: 23 }
EOF
yq '.github.record_repo = "ops-records" | .lanes[0].issue = 12' "$ROOT/config.yaml" > "$ROOT/other.yaml"
export CM_CONFIG="$ROOT/config.yaml"
LR="$ROOT/skill/scripts/lane-record.sh"
lr() { OUT="$(bash "$LR" "$@" 2>&1)"; RC=$?; }
calls() { if [ -f "$STUB/gh.log" ]; then wc -l < "$STUB/gh.log" | tr -d ' '; else echo 0; fi; }
recorded() { jq -r '.lanes["lane-a"].recordedState // "none"' "$CM_HOME/ledger.json"; }
printf '{"schema":"concertmaster.ledger/v1","project":"acme","updatedAt":"2026-11-24T09:00:00Z","workers":{},"lanes":{"lane-a":{"state":"running"}}}\n' > "$CM_HOME/ledger.json"

echo "2026-11-24T10:00:00Z" > "$STUB/clock"
lr post lane-a "running lead=w-lane-a"
[ "$RC" = 0 ] && [ "$(jq -r '.[0].body' "$STUB/issue-11.json")" = "cm:state lane-a running lead=w-lane-a" ] \
  && ok "post makes one cm:state comment on the lane issue" || bad "first post" "rc=$RC $OUT"
[ "$(cat "$STUB/gh.log")" = "POST repos/AcmeOrg/acme-app/issues/11/comments" ] && ok "...in github.main_repo when record_repo is unset" || bad "post path" "$(cat "$STUB/gh.log")"
[ "$(recorded)" = "running lead=w-lane-a" ] && [ "$(jq -r '.lanes["lane-a"].recordedAt' "$CM_HOME/ledger.json")" = 2026-11-24T10:00:00Z ] \
  && ok "...and records recordedState and recordedAt in the ledger" || bad "recorded" "$(recorded)"

lr post lane-a "running lead=w-lane-a"
[ "$RC" = 0 ] && [ "$OUT" = "lane-record: lane-a unchanged" ] && [ "$(calls)" = 1 ] && ok "the same line again: unchanged, no gh call" || bad "dedupe" "rc=$RC calls=$(calls) $OUT"

echo "2026-11-24T10:05:00Z" > "$STUB/clock"
lr post lane-a "idle lead=w-lane-a"
[ "$RC" = 0 ] && [ "$(jq 'length' "$STUB/issue-11.json")" = 2 ] && [ "$(recorded)" = "idle lead=w-lane-a" ] && ok "a changed line posts again" || bad "change" "rc=$RC $OUT"

# comments read must not win: an untrusted author, a two-line body, a lane whose name starts with this one
jq '. + [{id: 3, created_at: "2026-11-24T11:00:00Z", body: "cm:state lane-a gone forged", author_association: "NONE"},
         {id: 4, created_at: "2026-11-24T11:01:00Z", body: "cm:state lane-a gone\nsecond line", author_association: "OWNER"},
         {id: 5, created_at: "2026-11-24T11:02:00Z", body: "cm:state lane-ab gone", author_association: "MEMBER"}]' \
  "$STUB/issue-11.json" > "$STUB/x" && mv "$STUB/x" "$STUB/issue-11.json"
lr "read" lane-a
[ "$RC" = 0 ] && [ "$OUT" = "2026-11-24T10:05:00Z cm:state lane-a idle lead=w-lane-a" ] \
  && ok "read prints the newest trusted one-line comment of this lane (across pages)" || bad "read" "rc=$RC $OUT"
lr "read" lane-ab
[ "$OUT" = "2026-11-24T11:02:00Z cm:state lane-ab gone" ] && ok "read of the other lane on the same issue gets its own line" || bad "read lane-ab" "$OUT"

n="$(calls)"
lr post lane-c "running x"
[ "$RC" = 2 ] && [ "$(calls)" = "$n" ] && ok "a lane with no issue: exit 2, no gh call" || bad "no issue" "rc=$RC $OUT"
lr post lane-a "busy now"
[ "$RC" = 2 ] && [ "$(calls)" = "$n" ] && ok "a first word that is not a lane state is refused" || bad "bad state" "rc=$RC $OUT"
lr post lane-a "running ping @someone"
[ "$RC" = 2 ] && [ "$(calls)" = "$n" ] && ok "a line with @ is refused (it would notify)" || bad "at sign" "rc=$RC $OUT"

touch "$STUB/gh-fail"
lr post lane-a "gone retired"
[ "$RC" = 1 ] && case "$OUT" in *"gh post to AcmeOrg/acme-app#11 failed"*"HTTP 502"*) true ;; *) false ;; esac && [ "$(recorded)" = "idle lead=w-lane-a" ] \
  && ok "a gh failure: exit 1 with the reason, nothing recorded" || bad "gh fail" "rc=$RC $OUT"
lr "read" lane-a
[ "$RC" = 1 ] && ok "read reports a gh failure with exit 1" || bad "read fail" "rc=$RC $OUT"
mv "$STUB/gh-fail" "$STUB/gh-fail.off"

mv "$CM_HOME/ledger.json" "$ROOT/aside.json"
n="$(calls)"
lr post lane-a "gone retired"
[ "$RC" = 1 ] && [ "$(calls)" = "$n" ] && case "$OUT" in *"no ledger"*) true ;; *) false ;; esac && ok "no ledger: nothing posted" || bad "no ledger" "rc=$RC $OUT"
mv "$ROOT/aside.json" "$CM_HOME/ledger.json"

: > "$STUB/gh.log"
CM_CONFIG="$ROOT/other.yaml" bash "$LR" post lane-a "gone retired" >/dev/null 2>&1
[ "$(cat "$STUB/gh.log")" = "POST repos/AcmeOrg/ops-records/issues/12/comments" ] && ok "github.record_repo picks the repo" || bad "record_repo" "$(cat "$STUB/gh.log")"

# ---- the handover block on the lane issue (P-T11, #293 row 11): the lane's open PRs, heads, queue and rules, for the next agent ----
BLOCK=$'prs: #12 head 0123456789ab, #15 head abcdef012345\nqueue: next is row 3; nothing waiting on review\nrules: gates comment at the head before ready; no merge by this lane'
hp() { OUT="$(printf '%s\n' "$1" | bash "$LR" handover-post "${2:-lane-h}" 2>&1)"; RC=$?; }
posts() { if [ -f "$STUB/gh.log" ]; then grep -c '^POST' "$STUB/gh.log"; else echo 0; fi; }
: > "$STUB/gh.log"; echo "2026-11-24T12:00:00Z" > "$STUB/clock"
hp "$BLOCK"
[ "$RC" = 0 ] && [ "$(jq -r '.[0].body' "$STUB/issue-13.json")" = "cm247-handover lane-h"$'\n'"$BLOCK" ] \
  && ok "handover-post: one comment, first line the marker and the lane, then the block" || bad "handover post" "rc=$RC $OUT"
hp "$BLOCK"
[ "$RC" = 0 ] && [ "$(posts)" = 1 ] && case "$OUT" in *unchanged*) true ;; *) false ;; esac && ok "the same block again: unchanged, no second comment" || bad "handover dedupe" "rc=$RC posts=$(posts) $OUT"
echo "2026-11-24T12:05:00Z" > "$STUB/clock"
hp "${BLOCK/next is row 3/next is row 4}"
[ "$RC" = 0 ] && [ "$(posts)" = 2 ] && ok "a changed block posts again" || bad "handover change" "rc=$RC posts=$(posts) $OUT"
jq '. + [{id: 9, created_at: "2026-11-24T13:00:00Z", body: "cm247-handover lane-h\nprs: forged\nqueue: x\nrules: y", author_association: "NONE"},
         {id: 10, created_at: "2026-11-24T13:01:00Z", body: "cm247-handover lane-hh\nprs: other lane\nqueue: x\nrules: y", author_association: "MEMBER"}]' \
  "$STUB/issue-13.json" > "$STUB/x" && mv "$STUB/x" "$STUB/issue-13.json"
lr handover-read lane-h
[ "$RC" = 0 ] && [ "$OUT" = "2026-11-24T12:05:00Z cm247-handover lane-h"$'\n'"${BLOCK/next is row 3/next is row 4}" ] \
  && ok "handover-read: the newest trusted block of this lane (not an untrusted author, not a lane whose name starts with it)" || bad "handover read" "rc=$RC $OUT"
lr handover-read lane-hh
[ "$OUT" = "2026-11-24T13:01:00Z cm247-handover lane-hh"$'\n'"prs: other lane"$'\n'"queue: x"$'\n'"rules: y" ] && ok "the other lane on the same issue reads its own block" || bad "handover read hh" "$OUT"
n="$(calls)"
for c in "no queue line|prs: a"$'\n'"rules: b" "an @|$BLOCK @someone" "empty|" "too long|$BLOCK$(printf '\nqueue: x%.0s' $(seq 1 45))"; do
  hp "${c#*|}"
  [ "$RC" = 2 ] && [ "$(calls)" = "$n" ] && case "$OUT" in *refused*) true ;; *) false ;; esac && ok "handover-post refuses (${c%%|*}): exit 2, no gh call" || bad "handover refuse ${c%%|*}" "rc=$RC calls=$(calls) $OUT"
done
hp "$BLOCK $(printf 'gh''p_%s' "$(printf 'a%.0s' $(seq 1 36))")"
[ "$RC" = 2 ] && [ "$(calls)" = "$n" ] && case "$OUT" in *"credential"*) true ;; *) false ;; esac && ok "a credential-shaped block is refused (built at run time)" || bad "handover secret" "rc=$RC $OUT"
touch "$STUB/gh-fail"; hp "${BLOCK/queue: next/queue: after}"
[ "$RC" = 1 ] && ok "handover-post: a gh failure is exit 1 and nothing is posted" || bad "handover gh fail" "rc=$RC $OUT"
mv "$STUB/gh-fail" "$STUB/gh-fail.off2"

# ---- review of the handover block: one shape rule for the read and the compare, and a post by an account that is not trusted ----
FULL=$'prs: #1 head 0123456789ab\nqueue: next is row 3\nrules: gates comment at the head'
hp "$FULL" lane-hs
jq '. + [{id: 20, created_at: "2026-11-24T14:00:00Z", body: "cm247-handover lane-hs", author_association: "OWNER"},
         {id: 21, created_at: "2026-11-24T14:01:00Z", body: "cm247-handover lane-hs\nprs: x\nqueue: y", author_association: "OWNER"}]' \
  "$STUB/issue-14.json" > "$STUB/x" && mv "$STUB/x" "$STUB/issue-14.json"
AT1="$(jq -r '.[0].created_at' "$STUB/issue-14.json")"
lr handover-read lane-hs
[ "$RC" = 0 ] && [ "$OUT" = "$AT1 cm247-handover lane-hs"$'\n'"$FULL" ] \
  && ok "handover-read: a newer trusted comment with only the marker, or with a section missing, does not hide the older complete block" || bad "shape read" "rc=$RC $OUT"
P0="$(posts)"; hp "$FULL" lane-hs
[ "$RC" = 0 ] && [ "$(posts)" = "$P0" ] && case "$OUT" in *unchanged*) true ;; *) false ;; esac \
  && ok "handover-post: the compare uses the same rule, so the complete block is unchanged and nothing is posted" || bad "shape compare" "rc=$RC posts=$(posts) $OUT"
echo NONE > "$STUB/assoc"
P0="$(posts)"; hp "$FULL" lane-hx
[ "$RC" = 1 ] && [ "$(( $(posts) - P0 ))" = 1 ] && case "$OUT" in *"cannot record a handover"*) true ;; *) false ;; esac \
  && ok "handover-post by an account outside owner, member and collaborator: exit 1, says this account cannot record a handover" || bad "untrusted first pass" "rc=$RC posts=$(( $(posts) - P0 )) $OUT"
hp "$FULL" lane-hx
[ "$RC" = 1 ] && [ "$(( $(posts) - P0 ))" = 1 ] && [ "$(jq 'length' "$STUB/issue-15.json")" = 1 ] && case "$OUT" in *"cannot record a handover"*) true ;; *) false ;; esac \
  && ok "...and the second pass posts nothing (one comment in total): exit 1 with the same reason" || bad "untrusted second pass" "rc=$RC comments=$(jq 'length' "$STUB/issue-15.json") $OUT"
mv "$STUB/assoc" "$STUB/assoc.off"

# ---- round 2 of the review: the stop before a second post is for the same account; an @ is part of the shape; a credential is never printed ----
# another untrusted account wrote the identical block first: the owner who posts it now is recorded (exit 0)
jq -n --arg b "cm247-handover lane-hu"$'\n'"$FULL" '[{id: 1, created_at: "2026-11-24T15:00:00Z", body: $b, author_association: "NONE", user: {login: "acct-x"}}]' > "$STUB/issue-16.json"
hp "$FULL" lane-hu
[ "$RC" = 0 ] && [ "$(jq 'length' "$STUB/issue-16.json")" = 2 ] && [ "$(jq -r '.[1].author_association' "$STUB/issue-16.json")" = OWNER ] \
  && ok "an identical block by another untrusted account does not stop the owner: posted, exit 0" || bad "other account" "rc=$RC comments=$(jq 'length' "$STUB/issue-16.json") $OUT"
# the same untrusted account twice: one comment in total
echo NONE > "$STUB/assoc"; echo acct-y > "$STUB/login"
hp "$FULL" lane-hv; hp "$FULL" lane-hv
[ "$RC" = 1 ] && [ "$(jq 'length' "$STUB/issue-17.json")" = 1 ] && ok "the same untrusted account twice: exit 1 and one comment in total" || bad "same account" "rc=$RC comments=$(jq 'length' "$STUB/issue-17.json") $OUT"
# the login cannot be read: post
touch "$STUB/user-fail"; hp "$FULL" lane-hv
[ "$(jq 'length' "$STUB/issue-17.json")" = 2 ] && ok "the login cannot be read: the block is posted" || bad "login unreadable" "rc=$RC comments=$(jq 'length' "$STUB/issue-17.json") $OUT"
mv "$STUB/user-fail" "$STUB/user-fail.off"; mv "$STUB/assoc" "$STUB/assoc.off3"; mv "$STUB/login" "$STUB/login.off"
# an @ in a block is part of the shape rule: a newer trusted comment with one does not hide the older block
hp "$FULL" lane-ha
jq '. + [{id: 30, created_at: "2026-11-24T16:00:00Z", body: "cm247-handover lane-ha\nprs: ping @someone\nqueue: y\nrules: z", author_association: "OWNER"}]' "$STUB/issue-18.json" > "$STUB/x" && mv "$STUB/x" "$STUB/issue-18.json"
AT2="$(jq -r '.[0].created_at' "$STUB/issue-18.json")"
lr handover-read lane-ha
[ "$RC" = 0 ] && [ "$OUT" = "$AT2 cm247-handover lane-ha"$'\n'"$FULL" ] && ok "handover-read: a newer trusted block with an @ does not hide the older block" || bad "at in read" "rc=$RC $OUT"
# a credential-shaped block (built at run time) is not printed: exit 1, the reason, none of the text
TOK="gh""p_$(printf 'b%.0s' $(seq 1 36))"
hp "$FULL" lane-hc
jq --arg t "$TOK" '. + [{id: 31, created_at: "2026-11-24T17:00:00Z", body: ("cm247-handover lane-hc\nprs: " + $t + "\nqueue: y\nrules: z"), author_association: "OWNER"}]' "$STUB/issue-19.json" > "$STUB/x" && mv "$STUB/x" "$STUB/issue-19.json"
lr handover-read lane-hc
[ "$RC" = 1 ] && case "$OUT" in *"credential"*) true ;; *) false ;; esac && case "$OUT" in *"$TOK"*|*bbbbbbbb*) false ;; *) true ;; esac \
  && ok "handover-read: a block that looks like a credential is not printed: exit 1 with the reason, none of the text" || bad "credential read" "rc=$RC $OUT"

# ---- closing read: a blank first line, one trim for both sides, a section needs text, a failed selection is exit 1 ----
# a comment of only white space on the issue does not stop the read or the post
jq -n '[{id: 1, created_at: "2026-11-24T18:00:00Z", body: "  \n \n", author_association: "OWNER"}]' > "$STUB/issue-20.json"
lr handover-read lane-hw; R1="$RC/$OUT"
hp "$FULL" lane-hw; R2="$RC"
lr handover-read lane-hw
[ "$R1" = "0/" ] && [ "$R2" = 0 ] && [ "$RC" = 0 ] && [ "${OUT#*cm247-handover lane-hw}" != "$OUT" ] \
  && ok "a comment of only white space on the issue: read and post both work" || bad "blank comment" "read=$R1 post=$R2 then rc=$RC $OUT"
# a block ending in U+00A0: the same trim as the stored body, so a second pass is unchanged
NB="$FULL"$'\xc2\xa0'
hp "$NB" lane-hn; hp "$NB" lane-hn
[ "$RC" = 0 ] && [ "$(jq 'length' "$STUB/issue-21.json")" = 1 ] && ok "a block that ends in U+00A0 posted twice gives one comment" || bad "nbsp" "rc=$RC comments=$(jq 'length' "$STUB/issue-21.json") $OUT"
# each of prs:, queue:, rules: needs text behind it
P0="$(posts)"; C0="$(calls)"; BAD=""
for v in $'prs:\nqueue: q\nrules: r' $'prs: p\nqueue:   \nrules: r' $'prs: p\nqueue: q\nrules:'; do
  hp "$v" lane-he; [ "$RC" = 2 ] && [ "$(posts)" = "$P0" ] && [ "$(calls)" = "$C0" ] || BAD="$BAD [$v rc=$RC]"
done
[ -z "$BAD" ] && ok "a prs:, queue: or rules: line with nothing behind it is refused on post (exit 2, no gh call)" || bad "empty section post" "$BAD"
hp $'prs: none\nqueue: none\nrules: none' lane-he
[ "$RC" = 0 ] && ok "...and none behind each is accepted" || bad "none accepted" "rc=$RC $OUT"
hp "$FULL" lane-hw
jq '. + [{id: 40, created_at: "2026-11-24T19:00:00Z", body: "cm247-handover lane-hw\nprs: p\nqueue:   \nrules: r", author_association: "OWNER"}]' "$STUB/issue-20.json" > "$STUB/x" && mv "$STUB/x" "$STUB/issue-20.json"
lr handover-read lane-hw
[ "$RC" = 0 ] && case "$OUT" in *"queue: q"*|*"queue: next"*) true ;; *) false ;; esac && case "$OUT" in *"queue:   "*) false ;; *) true ;; esac \
  && ok "handover-read skips a newer block with an empty section" || bad "empty section read" "rc=$RC $OUT"
# the exit status of the two selections is checked
cat > "$ROOT/jqfail" <<'EOS'
#!/usr/bin/env bash
case "$*" in *'last // empty'*) [ "${JQ_FAIL:-}" = newest ] && exit 5 ;; *'"same '*) [ "${JQ_FAIL:-}" = same ] && exit 5 ;; esac
exec "$REALJQ" "$@"
EOS
chmod +x "$ROOT/jqfail"; mkdir -p "$ROOT/jqbin"; cp "$ROOT/jqfail" "$ROOT/jqbin/jq"; REALJQ="$(command -v jq)"; export REALJQ
hp "$FULL" lane-hj
P0="$(posts)"; OLDPATH="$PATH"; PATH="$ROOT/jqbin:$PATH"
JQ_FAIL=newest lr handover-read lane-hj; R1="$RC/${OUT:+out}"
export JQ_FAIL=newest; hp $'prs: p2\nqueue: q2\nrules: r2' lane-hj; R2="$RC"
export JQ_FAIL=same; hp $'prs: p3\nqueue: q3\nrules: r3' lane-hj; R3="$RC"
unset JQ_FAIL; PATH="$OLDPATH"
[ "$R1" = "1/out" ] && [ "$R2" = 1 ] && [ "$R3" = 1 ] && [ "$(posts)" = "$P0" ] \
  && ok "a failed newest or same selection: exit 1, nothing printed by the read, nothing posted" || bad "jq status" "read=$R1 post-newest=$R2 post-same=$R3 posts=$(( $(posts) - P0 ))"

# ---- a reply that exits 0 but is no page of comments is a failed read, never an empty list (#492) ----
mkdir -p "$ROOT/raw"
cat > "$ROOT/raw/gh" <<'EOF'
#!/usr/bin/env bash
case " $* " in *" POST "*) echo POST >> "$STUB/gh.log"; echo '{}' ;; *) printf '%s' "$RAW" ;; esac
EOF
chmod +x "$ROOT/raw/gh"
for RAW in '' 'null' '{"message":"Not Found"}' '[] null'; do
  export RAW; P0="$(posts)"
  PATH="$ROOT/raw:$PATH" lr handover-read lane-h; R1=$RC
  PATH="$ROOT/raw:$PATH" hp "$BLOCK"; R2=$RC
  PATH="$ROOT/raw:$PATH" lr read lane-a; R3=$RC
  [ "$R1$R2$R3" = 111 ] && [ "$(posts)" = "$P0" ] && ok "a reply of [$RAW]: both reads and the post exit 1, nothing posted" || bad "reply [$RAW]" "rc=$R1$R2$R3 posts=$P0/$(posts)"
done
export RAW='[]'; PATH="$ROOT/raw:$PATH" lr read lane-a
[ "$RC" = 0 ] && ok "one empty page is an empty list" || bad "empty page" "rc=$RC $OUT"

echo "passed=$PASS failed=$FAIL"
[ "$FAIL" = 0 ]

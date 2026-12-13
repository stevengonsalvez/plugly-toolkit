#!/usr/bin/env bash
# shellcheck disable=SC2015,SC2016  # pass() always succeeds, so A && pass || fail is if-then-else here; SC2016: backticks are fence text in the fixtures
# review-plan.sh (test): the Opus count comes from the PR's own record (issue comments AND reviews), read through a stub gh that
# serves pages. The stub is as strict as the real gh: without --paginate it serves page 1 only, without --jq it prints unshaped
# JSON, so a script that drops either fails here. Covered: no Opus review (round 1), one (a later reviewer), --opus (a plain flag,
# prints the count), an author in any case, a login outside merge.in_session_review_authors, a verdict without the marker line,
# the marker on a non-verdict, a verdict with no severity word, the marker inside a code fence, another reviewer's marker, the
# legacy forms (Opus on the verdict line, a line that starts Opus, a reviewer line that overrides them, word boundary and case),
# a reposted verdict (counted once, across comments and reviews), a review (not a comment), page two, a pointer verdict, a gh failure
# (exit 1, never a guess), an empty in_session_review_authors (exit 1), usage and scope errors (exit 2), and audit (only 2 or more,
# closed PRs not listed, open PRs paginated, the default repo list, an unreadable PR or list is exit 1 and "incomplete", the
# updated_at cache). Read only: no gh call the stub saw writes anything.
#
#   scripts/test/review-plan.sh        # exit 0 when every case passes
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
S="$(cd "$HERE/.." && pwd)"
ROOT="$(mktemp -d "${TMPDIR:-/tmp}/cm-reviewplan.XXXXXX")" || { echo "cannot create a temp dir" >&2; exit 1; }
[ -n "$ROOT" ] && [ -d "$ROOT" ] || { echo "temp dir missing" >&2; exit 1; }
# this test deletes nothing: its temp dir is left for the OS tmp reaper (CM_TEST_KEEP_TMP=1 only says where it is)
[ "${CM_TEST_KEEP_TMP:-}" != 1 ] || echo "cm-test: CM_TEST_KEEP_TMP set, kept $ROOT" >&2
command -v jq >/dev/null 2>&1 || { echo "missing dependency: jq" >&2; exit 1; }
command -v yq >/dev/null 2>&1 || { echo "missing dependency: yq" >&2; exit 1; }
unset CM_ORG CM_REPO CM_PROJECT CM_EXCLUDE_REPOS CM_ONLY_REPOS CM_PATH_MATCH CM_GH_TIMEOUT CM_AUDIT_FULL
BIN="$ROOT/bin"; mkdir -p "$BIN" "$ROOT/home"
CALLS="$ROOT/calls.log"; : > "$CALLS"
# stub gh. Every list call must carry --paginate (else only page 1 is served, as the real gh would) and --jq (else unshaped JSON):
#   api repos/Acme/<repo>/issues/<n>/comments   c-<repo>-<n>.jsonl (+ c-<repo>-<n>.p2.jsonl), one {user, body} per line
#   api repos/Acme/<repo>/pulls/<n>/reviews     r-<repo>-<n>.jsonl (+ .p2.jsonl); r-<repo>-<n>.fail makes it fail; none = no reviews
#   api repos/Acme/<repo>/pulls?state=open...   open-<repo>.txt (+ open-<repo>.p2.txt), "<number>TAB<updated_at>" per line
# A missing comments or open file is a failure, as a network error would be.
cat > "$BIN/gh" <<STUB
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "$CALLS"
pag=0; jqf=0
for a in "\$@"; do [ "\$a" = --paginate ] && pag=1; [ "\$a" = --jq ] && jqf=1; done
serve() { # serve <base> <ext>
  [ -r "\$1.\$2" ] || return 1
  if [ "\$jqf" = 0 ]; then echo '[{"unshaped":true}]'; return 0; fi
  cat "\$1.\$2"; [ "\$pag" = 1 ] && [ -r "\$1.p2.\$2" ] && cat "\$1.p2.\$2"; return 0
}
[ "\$1" = api ] || { echo "unexpected gh call: \$*" >&2; exit 1; }
p="\${2#repos/Acme/}"; r="\${p%%/*}"
case "\$p" in
  */issues/*/comments) n="\${p#*/issues/}"; n="\${n%%/*}"
    serve "$ROOT/c-\$r-\$n" jsonl || { echo "gh: HTTP 502" >&2; exit 1; } ;;
  */pulls/*/reviews) n="\${p#*/pulls/}"; n="\${n%%/*}"
    [ -e "$ROOT/r-\$r-\$n.fail" ] && { echo "gh: HTTP 502" >&2; exit 1; }
    serve "$ROOT/r-\$r-\$n" jsonl || true ;;
  */pulls\?state=open*)
    serve "$ROOT/open-\$r" txt || { echo "gh: network" >&2; exit 1; } ;;
  *) echo "unexpected gh call: \$*" >&2; exit 1 ;;
esac
STUB
chmod +x "$BIN/gh"
cat > "$ROOT/config.yaml" <<'CFG'
schema: concertmaster.config/v1
github: { org: Acme, main_repo: app, only_repos: [app, lib] }
worktrees: { path_match: "/acme/", plugly_repo: app }
merge: { in_session_review_authors: [acme-fleet-bot] }
CFG
cat > "$ROOT/config-noauth.yaml" <<'CFG'
schema: concertmaster.config/v1
github: { org: Acme, main_repo: app, only_repos: [app, lib] }
worktrees: { path_match: "/acme/", plugly_repo: app }
CFG
cat > "$ROOT/config-mixed.yaml" <<'CFG'
schema: concertmaster.config/v1
github: { org: Acme, main_repo: app, only_repos: [app, lib] }
worktrees: { path_match: "/acme/", plugly_repo: app }
merge: { in_session_review_authors: [Acme-Fleet-Bot] }
CFG
export CM_CONFIG="$ROOT/config.yaml" CM_HOME="$ROOT/home" PATH="$BIN:$PATH"
PASS=0; FAIL=0
pass() { PASS=$((PASS + 1)); printf 'PASS %s\n' "$1"; }
fail() { FAIL=$((FAIL + 1)); printf 'FAIL %s: %s\n' "$1" "$2"; }
cmt() { jq -cn --arg u "$1" --arg b "$2" '{user: $u, body: $b}'; } # one comment or review as the stub prints it
put() { local f="$ROOT/c-$1-$2.jsonl"; shift 2; : > "$f"; local c; for c in "$@"; do printf '%s\n' "$c" >> "$f"; done; }
putp2() { local f="$ROOT/c-$1-$2.p2.jsonl"; shift 2; : > "$f"; local c; for c in "$@"; do printf '%s\n' "$c" >> "$f"; done; }
putr() { local f="$ROOT/r-$1-$2.jsonl"; shift 2; : > "$f"; local c; for c in "$@"; do printf '%s\n' "$c" >> "$f"; done; }
BOT=acme-fleet-bot
V='Review verdict @0123456789ab: MINOR'
OPUS=$(printf '%s\n\nreviewer: opus\nfindings follow' "$V")
V2=$(printf 'Review verdict @abcdef0123456: CLEAN\nreviewer: opus')
plan() { OUT="$("$S/review-plan.sh" plan "$@" 2>/dev/null)"; RC=$?; }
first() { printf '%s' "${OUT%%[ (]*}"; }
isone() { grep -q '1 time' <<<"$OUT"; }
iszero() { [ "$RC/$(first)" = "0/opus+codex" ]; }

put app 1                                                   # no comment at all
plan app 1;  [ "$RC/$(first)" = "0/opus+codex" ] && pass "no Opus review yet: opus+codex, round 1" || fail "none" "$RC/$OUT"
put app 2 "$(cmt $BOT "$OPUS")"
plan app 2;  [ "$RC/$(first)" = "0/codex|agy|sonnet" ] && isone && pass "one Opus review: a later reviewer, count 1" || fail "one" "$RC/$OUT"
plan app 2 --opus; [ "$RC/$(first)" = "0/opus" ] && grep -q 'Opus reviews so far: 1' <<<"$OUT" && pass "--opus: a plain flag, says how many ran" || fail "forced" "$RC/$OUT"
plan --opus app 2; [ "$RC/$(first)" = "0/opus" ] && pass "--opus before the repo works too" || fail "forced first" "$RC/$OUT"
put app 3 "$(cmt $BOT "$OPUS")" "$(cmt $BOT "$V2")"
plan app 3;  grep -q '2 time' <<<"$OUT" && pass "two Opus verdicts at two heads: count 2" || fail "two" "$RC/$OUT"
put app 4 "$(cmt someone-else "$OPUS")"
plan app 4;  iszero && pass "a verdict from a login outside in_session_review_authors does not count" || fail "outsider" "$RC/$OUT"
put app 5 "$(cmt $BOT "$V")"
plan app 5;  iszero && pass "a verdict with no reviewer line does not count" || fail "no marker" "$RC/$OUT"
put app 6 "$(cmt $BOT "$(printf 'I think this is fine.\nreviewer: opus')")"
plan app 6;  iszero && pass "the marker on a comment that is not a verdict does not count" || fail "not a verdict" "$RC/$OUT"
put app 7 "$(cmt $BOT "$(printf '%s\nreviewer: sonnet' "$V")")" "$(cmt $BOT "$(printf 'Review verdict @aaaaaaaaaaaa: MINOR\nreviewer: codex')")"
plan app 7;  iszero && pass "a verdict naming sonnet or codex does not count as Opus" || fail "other reviewer" "$RC/$OUT"
put app 8 "$(cmt $BOT "$(printf '%s\nReviewer: OPUS' "$V")")"
plan app 8;  isone && pass "the marker in any case counts" || fail "case" "$RC/$OUT"
put app 9 "$(cmt $BOT "$(printf '%s\nreviewer: opus and codex' "$V")")"
plan app 9;  iszero && pass "the marker must be the whole line" || fail "whole line" "$RC/$OUT"
put app 10 "$(cmt $BOT "$(printf 'Review verdict @0123456789ab: MINOR\r\nreviewer: opus\r\n')")"
plan app 10; isone && pass "CRLF line ends are read" || fail "crlf" "$RC/$OUT"
put app 11 "$(cmt $BOT "$V")" "$(cmt $BOT 'chatter')" "$(cmt $BOT "$OPUS")"
plan app 11; isone && pass "several comments: the Opus one is found" || fail "comments" "$RC/$OUT"

# the author in any case (the gate lower-cases both sides)
put app 12 "$(cmt ACME-Fleet-Bot "$OPUS")"
plan app 12; isone && pass "an author login in another case counts (comment in mixed case)" || fail "author case" "$RC/$OUT"
put app 13 "$(cmt acme-fleet-bot "$OPUS")"
CM_CONFIG="$ROOT/config-mixed.yaml" plan app 13; isone && pass "a configured login in another case counts" || fail "config case" "$RC/$OUT"

# a verdict needs a severity word; the marker must be outside a code fence
put app 14 "$(cmt $BOT "$(printf 'Review verdict @0123456789ab:\nreviewer: opus')")"
plan app 14; iszero && pass "a verdict line with no severity word is not a verdict" || fail "no severity" "$RC/$OUT"
put app 15 "$(cmt $BOT "$(printf 'Review verdict @0123456789ab: LGTM\nreviewer: opus')")"
plan app 15; iszero && pass "a verdict line whose word is not a severity is not a verdict" || fail "bad severity" "$RC/$OUT"
put app 16 "$(cmt $BOT "$(printf '%s\n```text\nreviewer: opus\n```\nthe quoted brief above' "$V")")"
plan app 16; iszero && pass "the marker inside a code fence does not count" || fail "fence" "$RC/$OUT"
put app 17 "$(cmt $BOT "$(printf '%s\n~~~\nreviewer: opus\n~~~' "$V")")"
plan app 17; iszero && pass "the marker inside a tilde fence does not count" || fail "tilde fence" "$RC/$OUT"
put app 18 "$(cmt $BOT "$(printf '%s\n```\nquoted\n```\nreviewer: opus' "$V")")"
plan app 18; isone && pass "the marker after a closed fence counts" || fail "closed fence" "$RC/$OUT"

# the legacy forms: verdicts posted before the marker existed
put app 20 "$(cmt $BOT 'Review verdict @0123456789ab: MINOR (Opus security and Codex)')"
plan app 20; isone && pass "legacy: Opus on the verdict line mid-line counts" || fail "legacy mid" "$RC/$OUT"
put app 21 "$(cmt $BOT "$(printf 'Review verdict @0123456789ab: MINOR\nOpus: two minors\nCodex: none')")"
plan app 21; isone && pass "legacy: a line that starts Opus and a colon counts" || fail "legacy colon" "$RC/$OUT"
put app 22 "$(cmt $BOT "$(printf 'Review verdict @0123456789ab: MINOR\nOpus (security): none')")"
plan app 22; isone && pass "legacy: a line that starts Opus and a paren counts" || fail "legacy paren" "$RC/$OUT"
put app 23 "$(cmt $BOT "$(printf 'Review verdict @0123456789ab: MINOR\nOpus, Codex: none')")"
plan app 23; isone && pass "legacy: a line that starts Opus and a comma counts" || fail "legacy comma" "$RC/$OUT"
put app 24 "$(cmt $BOT "$(printf 'Review verdict @0123456789ab: MINOR (Opus and Codex)\nreviewer: sonnet')")"
plan app 24; iszero && pass "legacy: a reviewer line naming another reviewer overrides it" || fail "legacy override" "$RC/$OUT"
put app 25 "$(cmt $BOT 'Review verdict @0123456789ab: MINOR (Octopus and Opuses)')"
plan app 25; iszero && pass "legacy: a word that only contains Opus does not count" || fail "legacy word" "$RC/$OUT"
put app 26 "$(cmt $BOT "$(printf 'Review verdict @0123456789ab: MINOR\nthe next review is by Opus\nan opus review is next')")"
plan app 26; iszero && pass "legacy: Opus in the middle of a body line does not count" || fail "legacy body" "$RC/$OUT"
put app 27 "$(cmt $BOT "$(printf 'Review verdict @0123456789ab: MINOR\n```\nOpus: quoted\n```')")"
plan app 27; iszero && pass "legacy: an Opus line inside a code fence does not count" || fail "legacy fence" "$RC/$OUT"

# the fence scanner (shared with the gate): the closing run must be the same character and as long as the opening one
put app 19 "$(cmt $BOT "$(printf '%s\n````\n```\nreviewer: opus\n````' "$V")")"
plan app 19; iszero && pass "a 4-backtick fence is not closed by a 3-backtick line" || fail "fence len" "$RC/$OUT"
put app 28 "$(cmt $BOT "$(printf '%s\n~~~\n```\nreviewer: opus\n~~~' "$V")")"
plan app 28; iszero && pass "a tilde fence is not closed by backticks" || fail "fence char" "$RC/$OUT"
put app 29 "$(cmt $BOT "$(printf '%s\n```\n``` not a close\nreviewer: opus\n```' "$V")")"
plan app 29; iszero && pass "a closing fence with text after it does not close" || fail "fence text" "$RC/$OUT"
put app 35 "$(cmt $BOT "$(printf '%s\n````\nquoted\n````\nreviewer: opus' "$V")")"
plan app 35; isone && pass "the marker after a properly closed long fence counts" || fail "fence closed" "$RC/$OUT"

# reviews are read too; a reposted verdict counts once
putr app 30 "$(cmt $BOT "$OPUS")"; put app 30
plan app 30; isone && pass "an Opus verdict posted as a PR review counts" || fail "review" "$RC/$OUT"
put app 31 "$(cmt $BOT "$OPUS")" "$(cmt $BOT "$OPUS")"; putr app 31 "$(cmt $BOT "$OPUS")"
plan app 31; isone && pass "the same verdict reposted, as comments and as a review, counts once" || fail "repost" "$RC/$OUT"
put app 32 "$(cmt $BOT "$OPUS")"; putr app 32 "$(cmt $BOT "$V2")"
plan app 32; grep -q '2 time' <<<"$OUT" && pass "an Opus verdict in a comment and another head's in a review: 2" || fail "comment and review" "$RC/$OUT"
put app 33 "$(cmt $BOT "$(printf 'Review verdict @0123456789AB: MINOR\nreviewer: opus')")" "$(cmt $BOT "$OPUS")"
plan app 33; isone && pass "a repost with the sha in another case counts once" || fail "repost case" "$RC/$OUT"
: > "$ROOT/r-app-34.fail"; put app 34 "$(cmt $BOT "$OPUS")"
plan app 34; [ "$RC" = 1 ] && [ -z "$OUT" ] && pass "a failed reviews read is exit 1 (never a count from half the record)" || fail "reviews fail" "$RC/$OUT"

# the same head, as written with a different number of hex digits, is one verdict; two heads that share a prefix are two
put app 36 "$(cmt $BOT "$OPUS")" "$(cmt $BOT "$(printf 'Review verdict @0123456789abcdef0123456789abcdef01234567: MINOR\nreviewer: opus')")"
plan app 36; isone && pass "a 12-hex and a 40-hex verdict of the same head count once" || fail "dedupe len" "$RC/$OUT"
put app 37 "$(cmt $BOT "$(printf 'Review verdict @0123456aaaaaaa: MINOR\nreviewer: opus')")" "$(cmt $BOT "$(printf 'Review verdict @0123456bbbbbbb: MINOR\nreviewer: opus')")"
plan app 37; grep -q '2 time' <<<"$OUT" && pass "two heads that share their first 7 hex count twice" || fail "dedupe prefix" "$RC/$OUT"

# pages: the Opus receipt on page two (the stub serves page 2 only with --paginate)
put app 40 "$(cmt $BOT 'chatter')"; putp2 app 40 "$(cmt $BOT "$OPUS")"
plan app 40; isone && pass "an Opus verdict on page two of the comments is counted" || fail "page two" "$RC/$OUT"
put app 41; putr app 41 "$(cmt $BOT 'chatter')"; : > "$ROOT/r-app-41.p2.jsonl"; cmt $BOT "$OPUS" > "$ROOT/r-app-41.p2.jsonl"
plan app 41; isone && pass "an Opus verdict on page two of the reviews is counted" || fail "page two reviews" "$RC/$OUT"
before="$(wc -l < "$CALLS")"; plan app 40
tail -n +"$((before + 1))" "$CALLS" | grep -q -- '--paginate' && tail -n +"$((before + 1))" "$CALLS" | grep -q -- '--jq' && pass "every read passes --paginate and --jq" || fail "flags" "$(tail -n 2 "$CALLS")"

# a pointer verdict: the combined list lives on another PR, each covered PR carries its own reviewer line
put app 50 "$(cmt $BOT "$(printf 'Review verdict @0123456789ab: MINOR\nsee Acme/app#51 for the combined list')")"
plan app 50; iszero && pass "a pointer verdict with no reviewer line counts for nothing" || fail "pointer none" "$RC/$OUT"
put app 52 "$(cmt $BOT "$(printf 'Review verdict @0123456789ab: MINOR\nsee Acme/app#51 for the combined list\nreviewer: opus')")"
plan app 52; isone && pass "a pointer verdict carrying the reviewer line counts" || fail "pointer line" "$RC/$OUT"

plan app 99; [ "$RC" = 1 ] && [ -z "$OUT" ] && pass "gh fails: exit 1 and nothing printed (never a guess)" || fail "gh failure" "$RC/$OUT"
plan app 0;  [ "$RC" = 2 ] && pass "pr 0 is refused (exit 2)" || fail "pr 0" "$RC/$OUT"
plan app x1; [ "$RC" = 2 ] && pass "a PR that is not a number is refused (exit 2)" || fail "pr nan" "$RC/$OUT"
plan 'a/b' 1; [ "$RC" = 2 ] && pass "a repo with a slash is refused (exit 2)" || fail "repo slash" "$RC/$OUT"
plan other 1; [ "$RC" = 2 ] && pass "a repo outside github.only_repos is refused (exit 2)" || fail "scope" "$RC/$OUT"
plan app;     [ "$RC" = 2 ] && pass "missing PR is usage (exit 2)" || fail "usage" "$RC/$OUT"
"$S/review-plan.sh" nonsense >/dev/null 2>&1; [ "$?" = 2 ] && pass "unknown mode is usage (exit 2)" || fail "mode" "-"
CM_CONFIG="$ROOT/config-noauth.yaml" "$S/review-plan.sh" plan app 2 >/dev/null 2>&1; [ "$?" = 1 ] && pass "no in_session_review_authors: exit 1, nothing is guessed" || fail "no authors" "-"

# audit: lines are "<number>TAB<updated_at>"
openl() { local f="$ROOT/open-$1.txt"; shift; : > "$f"; local l; for l in "$@"; do printf '%s\n' "$l" >> "$f"; done; }
audit() { OUT="$("$S/review-plan.sh" audit "$@" 2>"$ROOT/audit.err")"; RC=$?; }
calls_of() { grep -c -- "$1" "$CALLS"; }
openl app "21$(printf '\t')t1" "22$(printf '\t')t1" "23$(printf '\t')t1"
put app 21 "$(cmt $BOT "$OPUS")"
put app 22 "$(cmt $BOT "$OPUS")" "$(cmt $BOT "$V2")"
put app 23 "$(cmt $BOT "$OPUS")" "$(cmt $BOT "$V2")" "$(cmt $BOT 'Review verdict @bbbbbbbbbbbb: MINOR (Opus)')"
put app 24 "$(cmt $BOT "$OPUS")" "$(cmt $BOT "$V2")"   # closed: not in the open list
openl lib "31$(printf '\t')t1"; put lib 31 "$(cmt $BOT "$OPUS")"
audit app
[ "$RC" = 0 ] && [ "$OUT" = "$(printf 'OPUS x2 Acme/app#22\nOPUS x3 Acme/app#23')" ] && pass "audit lists only open PRs with 2 or more Opus reviews" || fail "audit" "$RC/$OUT"
put lib 31 "$(cmt $BOT "$OPUS")" "$(cmt $BOT "$V2")"
CM_AUDIT_FULL=1 audit
[ "$RC" = 0 ] && [ "$(wc -l <<<"$OUT" | tr -d ' ')" = 3 ] && grep -q 'x2 Acme/lib#31' <<<"$OUT" && pass "audit with no repo reads github.only_repos (app and lib)" || fail "audit default" "$RC/$OUT"
# the open list is paginated: PR 61 is on page two and has two Opus reviews
openl app "21$(printf '\t')t1"; printf '61\tt1\n' > "$ROOT/open-app.p2.txt"
put app 61 "$(cmt $BOT "$OPUS")" "$(cmt $BOT "$V2")"
CM_AUDIT_FULL=1 audit app
[ "$RC" = 0 ] && grep -q 'x2 Acme/app#61' <<<"$OUT" && pass "audit reads every page of the open PR list (no cap)" || fail "audit pages" "$RC/$OUT"
: > "$ROOT/open-app.p2.txt"; rm_p2="$ROOT/open-app.p2.txt"; mv "$rm_p2" "$ROOT/open-app.p2.gone"
openl lib "51$(printf '\t')t1" "52$(printf '\t')t1"; put lib 52 "$(cmt $BOT "$OPUS")" "$(cmt $BOT "$V2")"   # lib 51 has no comment file: unreadable
openl app "22$(printf '\t')t1"
CM_AUDIT_FULL=1 audit lib app
[ "$RC" = 1 ] && grep -q 'x2 Acme/lib#52' <<<"$OUT" && grep -q 'x2 Acme/app#22' <<<"$OUT" && grep -q 'incomplete' "$ROOT/audit.err" && pass "an unreadable PR sets exit 1, says incomplete and does not hide the others" || fail "audit partial" "$RC/$OUT/$(cat "$ROOT/audit.err")"
mv "$ROOT/open-lib.txt" "$ROOT/open-lib.gone"
audit lib; [ "$RC" = 1 ] && grep -q 'incomplete' "$ROOT/audit.err" && pass "an unreadable PR list is exit 1 and incomplete" || fail "audit list" "$RC/$(cat "$ROOT/audit.err")"
"$S/review-plan.sh" audit other >/dev/null 2>&1; [ "$?" = 2 ] && pass "audit of a repo out of scope is exit 2" || fail "audit scope" "-"
# the updated_at cache: an unchanged PR is not read again, a changed one or CM_AUDIT_FULL=1 is
openl app "22$(printf '\t')t1" "23$(printf '\t')t1"
CM_AUDIT_FULL=1 audit app; first_out="$OUT"; [ "$RC" = 0 ] || fail "cache setup" "$RC"
b="$(calls_of 'issues/22/comments')"; audit app
[ "$RC" = 0 ] && [ "$OUT" = "$first_out" ] && [ "$(calls_of 'issues/22/comments')" = "$b" ] && pass "audit: a PR unchanged since the last run is not read again and still listed" || fail "cache hit" "$RC/$OUT/$b/$(calls_of 'issues/22/comments')"
openl app "22$(printf '\t')t2" "23$(printf '\t')t1"
audit app; [ "$RC" = 0 ] && [ "$(calls_of 'issues/22/comments')" = "$((b + 1))" ] && [ "$OUT" = "$first_out" ] && pass "audit: a PR with a newer updated_at is read again" || fail "cache miss" "$RC/$OUT"
b="$(calls_of 'issues/23/comments')"; CM_AUDIT_FULL=1 audit app
[ "$RC" = 0 ] && [ "$(calls_of 'issues/23/comments')" = "$((b + 1))" ] && pass "audit: CM_AUDIT_FULL=1 reads every PR" || fail "full" "$RC"
# the cache answers only within a day of the last full read; the file is written through mktemp and mv (no temp file left)
head -1 "$ROOT/home/review-plan-audit.tsv" | grep -q '^#full	[0-9]' && [ "$(ls "$ROOT/home" | grep -c 'review-plan-audit')" = 1 ] && pass "audit: the cache file carries the full-read time and leaves no temp file" || fail "cache header" "$(ls "$ROOT/home")"
{ printf '#full\t1000\n'; tail -n +2 "$ROOT/home/review-plan-audit.tsv"; } > "$ROOT/cache.old" && mv "$ROOT/cache.old" "$ROOT/home/review-plan-audit.tsv"
b="$(calls_of 'issues/22/comments')"; audit app
[ "$RC" = 0 ] && [ "$(calls_of 'issues/22/comments')" = "$((b + 1))" ] && [ "$(head -1 "$ROOT/home/review-plan-audit.tsv" | cut -f2)" -gt 1000 ] && pass "audit: a cache older than a day is not used, and the full-read time moves" || fail "cache day" "$RC"
b="$(calls_of 'issues/22/comments')"; audit app
[ "$RC" = 0 ] && [ "$(calls_of 'issues/22/comments')" = "$b" ] && pass "audit: a fresh cache is used again" || fail "cache fresh" "$RC"
# a failed run keeps the old cache: PR 99 is listed with no record, so the run is exit 1; PR 22 moved to t3 and is read, but the cache keeps t2
openl app "22$(printf '\t')t3" "23$(printf '\t')t1" "99$(printf '\t')t1"; cp "$ROOT/home/review-plan-audit.tsv" "$ROOT/cache.before"
audit app; [ "$RC" = 1 ] && cmp -s "$ROOT/home/review-plan-audit.tsv" "$ROOT/cache.before" && pass "audit: a failed run leaves the cache as it was" || fail "cache kept" "$RC"
# read only
if grep -qE -- '(-X|--method)[ =]*(POST|PUT|PATCH|DELETE)|--input|(^| )-[fF] | pr (comment|review|merge|edit|close)' "$CALLS"; then fail "read only" "$(grep -E -- 'POST|PUT|PATCH|DELETE|--input| pr (comment|review|merge|edit|close)' "$CALLS" | head -2)"; else pass "read only: every gh call was a GET or a list"; fi
# one verdict pattern: lib.sh holds it, review-verdict.sh and review-plan.sh read it from there, neither keeps its own copy
[ "$(bash -c ". '$S/lib.sh'; printf %s \"\$CM_VERDICT_LINE_RE\"")" = '^Review verdict @(?<s>[0-9a-fA-F]{7,40}):' ] && ! grep -q 'Review verdict @(' "$S/review-verdict.sh" "$S/review-plan.sh" && grep -q '\$vre' "$S/review-verdict.sh" && grep -q 'CM_VERDICT_LINE_RE' "$S/review-plan.sh" && pass "one verdict pattern (CM_VERDICT_LINE_RE in lib.sh) read by the gate and by this script" || fail "verdict pattern" "-"
printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" = 0 ]

#!/usr/bin/env bash
# shellcheck disable=SC2015  # pass() always succeeds, so A && pass || fail is if-then-else here
# review-plan.sh (test): the Opus count comes from the PR's own comments, read through a stub gh that serves comment pages and an
# open-PR list. Covered: no Opus review (round 1), one (a later reviewer), --opus forced, a verdict from a login outside
# merge.in_session_review_authors, a verdict without the marker line, a marker on a comment that is not a verdict, the marker in
# any case, a comment whose marker names another reviewer, several comments, a gh failure (exit 1, never a guess), an empty
# in_session_review_authors (exit 1), usage and scope errors (exit 2), and audit (only 2 or more, closed PRs not listed, the
# default repo list, an unreadable PR does not hide the others). Read only: no gh call the stub saw writes anything.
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
unset CM_ORG CM_REPO CM_PROJECT CM_EXCLUDE_REPOS CM_ONLY_REPOS CM_PATH_MATCH CM_GH_TIMEOUT
BIN="$ROOT/bin"; mkdir -p "$BIN" "$ROOT/home"
CALLS="$ROOT/calls.log"; : > "$CALLS"
# stub gh: "api repos/Acme/<repo>/issues/<n>/comments ..." prints the lines of $ROOT/c-<repo>-<n>.jsonl (already shaped as the
# --jq filter prints them, one {user, body} object per line); "pr list -R Acme/<repo> ..." prints $ROOT/open-<repo>.txt.
# A missing file is a failure, as a network error would be.
cat > "$BIN/gh" <<STUB
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "$CALLS"
case "\$1 \$2" in
  "api repos/Acme/"*)
    p="\${2#repos/Acme/}"; r="\${p%%/*}"; n="\${p#*/issues/}"; n="\${n%%/*}"
    [ -r "$ROOT/c-\$r-\$n.jsonl" ] || { echo "gh: HTTP 502" >&2; exit 1; }
    cat "$ROOT/c-\$r-\$n.jsonl" ;;
  "pr list")
    r="\${4#Acme/}"; [ -r "$ROOT/open-\$r.txt" ] || { echo "gh: network" >&2; exit 1; }
    cat "$ROOT/open-\$r.txt" ;;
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
export CM_CONFIG="$ROOT/config.yaml" CM_HOME="$ROOT/home" PATH="$BIN:$PATH"
PASS=0; FAIL=0
pass() { PASS=$((PASS + 1)); printf 'PASS %s\n' "$1"; }
fail() { FAIL=$((FAIL + 1)); printf 'FAIL %s: %s\n' "$1" "$2"; }
cmt() { jq -cn --arg u "$1" --arg b "$2" '{user: $u, body: $b}'; } # one comment as the stub prints it
put() { local f="$ROOT/c-$1-$2.jsonl"; shift 2; : > "$f"; local c; for c in "$@"; do printf '%s\n' "$c" >> "$f"; done; }
V='Review verdict @0123456789ab: MINOR'
OPUS=$(printf '%s\n\nreviewer: opus\nfindings follow' "$V")
V2=$(printf 'Review verdict @abcdef0123456: CLEAN\nreviewer: opus')
plan() { OUT="$("$S/review-plan.sh" plan "$@" 2>/dev/null)"; RC=$?; }
first() { printf '%s' "${OUT%%[ (]*}"; }

put app 1                                                   # no comment at all
plan app 1;  [ "$RC/$(first)" = "0/opus+codex" ] && pass "no Opus review yet: opus+codex, round 1" || fail "none" "$RC/$OUT"
put app 2 "$(cmt acme-fleet-bot "$OPUS")"
plan app 2;  [ "$RC/$(first)" = "0/codex|agy|sonnet" ] && grep -q '1 time' <<<"$OUT" && pass "one Opus review: a later reviewer, count 1" || fail "one" "$RC/$OUT"
plan app 2 --opus; [ "$RC/$(first)" = "0/opus" ] && grep -q 'Opus reviews so far: 1' <<<"$OUT" && pass "--opus: forced, says how many ran" || fail "forced" "$RC/$OUT"
plan --opus app 2; [ "$RC/$(first)" = "0/opus" ] && pass "--opus before the repo works too" || fail "forced first" "$RC/$OUT"
put app 3 "$(cmt acme-fleet-bot "$OPUS")" "$(cmt acme-fleet-bot "$V2")"
plan app 3;  grep -q '2 time' <<<"$OUT" && pass "two Opus verdicts: count 2" || fail "two" "$RC/$OUT"
put app 4 "$(cmt someone-else "$OPUS")"
plan app 4;  [ "$RC/$(first)" = "0/opus+codex" ] && pass "a verdict from a login outside in_session_review_authors does not count" || fail "outsider" "$RC/$OUT"
put app 5 "$(cmt acme-fleet-bot "$V")"
plan app 5;  [ "$RC/$(first)" = "0/opus+codex" ] && pass "a verdict with no reviewer line does not count" || fail "no marker" "$RC/$OUT"
put app 6 "$(cmt acme-fleet-bot "$(printf 'I think this is fine.\nreviewer: opus')")"
plan app 6;  [ "$RC/$(first)" = "0/opus+codex" ] && pass "the marker on a comment that is not a verdict does not count" || fail "not a verdict" "$RC/$OUT"
put app 7 "$(cmt acme-fleet-bot "$(printf '%s\nreviewer: sonnet' "$V")")" "$(cmt acme-fleet-bot "$(printf '%s\nreviewer: codex' "$V")")"
plan app 7;  [ "$RC/$(first)" = "0/opus+codex" ] && pass "a verdict naming sonnet or codex does not count as Opus" || fail "other reviewer" "$RC/$OUT"
put app 8 "$(cmt acme-fleet-bot "$(printf '%s\nReviewer: OPUS' "$V")")"
plan app 8;  grep -q '1 time' <<<"$OUT" && pass "the marker in any case counts" || fail "case" "$RC/$OUT"
put app 9 "$(cmt acme-fleet-bot "$(printf '%s\nreviewer: opus and codex' "$V")")"
plan app 9;  [ "$RC/$(first)" = "0/opus+codex" ] && pass "the marker must be the whole line" || fail "whole line" "$RC/$OUT"
put app 10 "$(cmt acme-fleet-bot "$(printf 'Review verdict @0123456789ab: MINOR\r\nreviewer: opus\r\n')")"
plan app 10; grep -q '1 time' <<<"$OUT" && pass "CRLF line ends are read" || fail "crlf" "$RC/$OUT"
put app 11 "$(cmt acme-fleet-bot "$V")" "$(cmt acme-fleet-bot 'chatter')" "$(cmt acme-fleet-bot "$OPUS")"
plan app 11; grep -q '1 time' <<<"$OUT" && pass "several comments: the Opus one is found" || fail "comments" "$RC/$OUT"

plan app 99; [ "$RC" = 1 ] && [ -z "$OUT" ] && pass "gh fails: exit 1 and nothing printed (never a guess)" || fail "gh failure" "$RC/$OUT"
plan app 0;  [ "$RC" = 2 ] && pass "pr 0 is refused (exit 2)" || fail "pr 0" "$RC/$OUT"
plan app x1; [ "$RC" = 2 ] && pass "a PR that is not a number is refused (exit 2)" || fail "pr nan" "$RC/$OUT"
plan 'a/b' 1; [ "$RC" = 2 ] && pass "a repo with a slash is refused (exit 2)" || fail "repo slash" "$RC/$OUT"
plan other 1; [ "$RC" = 2 ] && pass "a repo outside github.only_repos is refused (exit 2)" || fail "scope" "$RC/$OUT"
plan app;     [ "$RC" = 2 ] && pass "missing PR is usage (exit 2)" || fail "usage" "$RC/$OUT"
"$S/review-plan.sh" nonsense >/dev/null 2>&1; [ "$?" = 2 ] && pass "unknown mode is usage (exit 2)" || fail "mode" "-"
CM_CONFIG="$ROOT/config-noauth.yaml" "$S/review-plan.sh" plan app 2 >/dev/null 2>&1; [ "$?" = 1 ] && pass "no in_session_review_authors: exit 1, nothing is guessed" || fail "no authors" "-"

# audit
printf '%s\n' 21 22 23 > "$ROOT/open-app.txt"
put app 21 "$(cmt acme-fleet-bot "$OPUS")"
put app 22 "$(cmt acme-fleet-bot "$OPUS")" "$(cmt acme-fleet-bot "$V2")"
put app 23 "$(cmt acme-fleet-bot "$OPUS")" "$(cmt acme-fleet-bot "$OPUS")" "$(cmt acme-fleet-bot "$V2")"
put app 24 "$(cmt acme-fleet-bot "$OPUS")" "$(cmt acme-fleet-bot "$OPUS")"   # closed: not in the open list
printf '%s\n' 31 > "$ROOT/open-lib.txt"; put lib 31 "$(cmt acme-fleet-bot "$OPUS")"
OUT="$("$S/review-plan.sh" audit app 2>/dev/null)"; RC=$?
[ "$RC" = 0 ] && [ "$OUT" = "$(printf 'OPUS x2 Acme/app#22\nOPUS x3 Acme/app#23')" ] && pass "audit lists only open PRs with 2 or more Opus reviews" || fail "audit" "$RC/$OUT"
put lib 31 "$(cmt acme-fleet-bot "$OPUS")" "$(cmt acme-fleet-bot "$V2")"
OUT="$("$S/review-plan.sh" audit 2>/dev/null)"; RC=$?
[ "$RC" = 0 ] && [ "$(wc -l <<<"$OUT" | tr -d ' ')" = 3 ] && grep -q 'x2 Acme/lib#31' <<<"$OUT" && pass "audit with no repo reads github.only_repos (app and lib)" || fail "audit default" "$RC/$OUT"
printf '%s\n' 51 52 > "$ROOT/open-lib.txt"; put lib 52 "$(cmt acme-fleet-bot "$OPUS")" "$(cmt acme-fleet-bot "$V2")"   # lib 51 has no comment file: unreadable
OUT="$("$S/review-plan.sh" audit lib app 2>/dev/null)"; RC=$?
[ "$RC" = 1 ] && grep -q 'x2 Acme/lib#52' <<<"$OUT" && grep -q 'x2 Acme/app#22' <<<"$OUT" && pass "an unreadable PR sets exit 1 and does not hide the others" || fail "audit partial" "$RC/$OUT"
mv "$ROOT/open-lib.txt" "$ROOT/open-lib.gone"
"$S/review-plan.sh" audit lib >/dev/null 2>&1; [ "$?" = 1 ] && pass "an unreadable PR list is exit 1" || fail "audit list" "-"
"$S/review-plan.sh" audit other >/dev/null 2>&1; [ "$?" = 2 ] && pass "audit of a repo out of scope is exit 2" || fail "audit scope" "-"
# read only
if grep -qE -- '(-X|--method)[ =]*(POST|PUT|PATCH|DELETE)|--input|(^| )-[fF] | pr (comment|review|merge|edit|close)' "$CALLS"; then fail "read only" "$(grep -E -- 'POST|PUT|PATCH|DELETE|--input| pr (comment|review|merge|edit|close)' "$CALLS" | head -2)"; else pass "read only: every gh call was a GET or a list"; fi
# the shape is the one review-verdict.sh reads, kept in lib.sh
grep -q 'Review verdict @' "$S/review-verdict.sh" && [ "$(bash -c ". '$S/lib.sh'; printf %s \"\$CM_VERDICT_LINE_RE\"")" = '^Review verdict @[0-9a-fA-F]{7,40}:' ] && pass "the verdict prefix comes from lib.sh (CM_VERDICT_LINE_RE)" || fail "verdict prefix" "-"
printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" = 0 ]

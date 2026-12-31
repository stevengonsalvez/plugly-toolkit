#!/usr/bin/env bash
# review-verdict.sh <pr> <head sha>: the two-review gate for the PR's current head. This file is the
# single source of the verdict grammar; docs point here.
# 1. In-session review (round 1: the Opus review; a later round: a Sonnet, agy or Codex reviewer; the gate does not tell them
#    apart): the newest comment from a login in cfg.merge.in_session_review_authors whose first line is
#    "Review verdict @<sha>: <severity>" for this head (posted after /code-review; findings may
#    follow). Any 7+ hex prefix of the head and any case count, so a newer blocker is never missed;
#    only CLEAN or MINOR with at least 12 hex passes. The word ends at a space, "(", ":" or the line end (LF, CRLF or
#    the end of the body): a word run on into other characters (`CLEAN-ish`, `MINOR-but-BLOCK`, `CLEAN.`, `**CLEAN**`), or
#    any bare CR on the line (one that is not the CR of the line's CRLF: `CLEAN<CR>BLOCKER`, `CLEAN <CR>BLOCKER`, a CR before the
#    word, a CR as the last character of the body), is MALFORMED, never a pass, and as the newest line it blocks; a
#    "hint: " line on stderr says how to repost it.
# 2. Codex review: the ONE comment the journal entry's line= names (rule 3), whose whole body is
#    "in-session review: <tool> <APPROVED|CHANGES_REQUESTED> at <sha>" for this head (APPROVED needs
#    the full 40-character sha). A /codex:review line decides; a /review APPROVED line counts only beside the
#    note the entry's unavailable= names, a comment starting "Codex review unavailable @<sha12>:" (codex out
#    of quota: the single Opus review stands in; the word is DEGRADED). A note whose reason is "round 2 is one review"
#    (a planned later round by a Sonnet or agy reviewer, not an outage), alone or as ": detail" on the same line, gives PLANNED
#    instead: the same pass and the same block as DEGRADED, only the name of the reason differs. EVERY fleet note for the head must
#    give that reason (journaled or not, in any order), so an outage note beside a planned one stays DEGRADED. A machine line the entry does not name never counts, a
#    CHANGES_REQUESTED included: the merging lane journals the line it decided on.
# A COMPARE READ (a delta of tests or docs only, after a review: read by the merging lane, never a review): the findings comment
#    Review verdict @<head>: CLEAN
#    reviewer: compare-read
#    compared: <reviewed head, 40 hex>..<head>
# and the journaled machine line `in-session review: compare-read APPROVED at <the 40 hex head>`, both journaled like any review.
# It passes only when: the word is CLEAN; there is exactly one `reviewer:` line (compare-read) and exactly one `compared:` line,
# both outside code fences (scripts/fence-lines.jq, the scanner review-plan.sh uses too); the right side is this head; and the left
# side is another head whose NEWEST exact journal entry passes the normal rules: its findings comment is a real review of it (a
# verdict line with at least 12 hex of it and the whole word CLEAN or MINOR, not itself a compare read) and its machine line is an
# APPROVED /codex:review receipt at that full head, or an APPROVED /review receipt beside the unavailable note the entry names. A
# base with a MAJOR verdict or a CHANGES_REQUESTED receipt never carries a follow-up to CLEAN, and a journal row for this PR that
# names the reviewed head but is not an exact entry (it may hide a newer MAJOR), or an exact entry of another head that shares its first 7 hex, makes the read invalid. Anything else
# is the word COMPARE-INVALID (a failure, with a "hint: " line). A valid compare read gives codex=DEGRADED (the contract callers
# pin; a compare read is neither an outage nor a planned round). A `compare-read` machine line never counts beside a findings comment that is not one.
# Prints "<severity> codex=<APPROVED|DEGRADED|PLANNED|CHANGES_REQUESTED|UNNOTED|NONE> head=<sha>".
# That first line is the verdict and the contract: callers parse it and the exit code (a moved head adds a
# "head-moved: ..." line after it; journal rows that mention this PR and head but are not an exact entry add one
# "WARNING: ..." line after it, which never changes the verdict; scripts/pr-evidence.sh copies that line into a review
# reason that already fails, for people to read). Canonical Opus words: CLEAN or MINOR,
# no synonyms. When the newest Opus line for the head uses a near miss (APPROVE, APPROVED, LGTM, OK, PASS,
# PASSED, GOOD, SHIP, any case) it stays a failure and a "hint: ..." line on STDERR says to repost it
# with CLEAN or MINOR. The hint is printed only then (never for CLEAN or MINOR, or when the expected
# head moved; a MALFORMED word gets its own), never changes stdout or the exit code, is always exactly one line starting "hint: ", and
# is worded so it can not be read as a verdict line. pr-evidence.sh runs this script for the pinned head
# itself and is NOT_READY (review=<first line>) unless it exits 0 with a passing first line.
# <head sha> is required (40 hex): the sha pr-evidence.sh --json reported, which the merge then pins
# with --match-head-commit. A different current head fails (head-moved). Order: pr-evidence.sh --json,
# then this script with its head, then the merge command with that same head.
# The codex job or thread id, when known, goes in the findings comment, never in the verdict line.
# 3. Only journaled comments count (#247): the author lanes post from the same login, so a comment counts only when
#    the merging lane's journal (review.journal_lane, default pr-sweeper; the last 500 entries, the journal's own
#    keep_lines default) names it. Only an EXACT row is an entry, byte for byte after the journal timestamp:
#      review #<pr> <head sha12> findings=<id> line=<id>[ unavailable=<id>]
#    in that order, single spaces, each id a plain decimal number with no leading zero. The newest exact row for this
#    PR at this head decides; a row in any other form (a tab, an NBSP, a typo, upper case, a short sha, fields out of
#    order, a status line) is not an entry and is ignored. So a typo means "no entry" (nothing counts, fail closed),
#    and an older exact row for the same head still decides after a mistyped newer one: the lane journals one entry
#    per head, in the exact text (references/lanes.md § Review of record step 5). A row that still names this PR
#    (#<pr>, any leading zeros) and the head's first 7 hex (contiguous, any case) but is not exact adds one
#    "WARNING: ..." line after the verdict (and after the head-moved line, or the gh-failed verdict, on those
#    paths); it never voids and never decides. Both are matched anywhere in the row, so a row for another PR that
#    also mentions #<pr> warns too. Any other ignored row (one that lacks either this PR or those 7 hex, a typo or
#    a NUL inside them) is ignored silently. A NUL byte in a
#    row makes it not exact (it is read as a control byte, never dropped). Each id counts only for its own role: findings= only as the "Review verdict" line, line= only
#    as the machine line, unavailable= only
#    as the "Codex review unavailable" note. The id is the number after "#issuecomment-" in the comment's url (the id
#    cm-post.sh prints). A comment edited after it was posted never counts (the author lanes share the login and could
#    edit it), and a journaled comment that is gone counts as missing. No valid entry: nothing counts, the verdict is
#    "NONE codex=NONE" and a "hint: " line on stderr says why.
#    Trust limit: any process running as the same OS user can append to the journal; the rule holds against lanes that
#    follow the briefs, not against a hostile process on the host (references/lanes.md § Review of record step 5).
# Exit 0 only for CLEAN or MINOR with codex APPROVED, DEGRADED or PLANNED; the repo must be in scope.
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=SCRIPTDIR/lib.sh
. "$HERE/lib.sh"
PR="${1:-}"; WANT="${2:-}"
[[ "$PR" =~ ^[0-9]{1,10}$ && "$WANT" =~ ^[0-9a-f]{40}$ ]] || { echo "usage: review-verdict.sh <pr> <40-hex head sha>" >&2; exit 2; }
[ "$CM_CFG_BROKEN" -eq 0 ] || { echo "NONE codex=NONE config-unreadable"; exit 1; }
if cm_repo_excluded "$CM_REPO"; then echo "NONE codex=NONE repo-out-of-scope=$CM_REPO"; exit 1; fi
SLUG="$CM_ORG/$CM_REPO"
AUTHORS="$(cm_cfg_json '.merge.in_session_review_authors | arrays' '[]')"
JLANE="$(cm_cfg .review.journal_lane pr-sweeper)"
PRN=$((10#$PR)); H12="${WANT:0:12}"
# the journal is data: the newest exact entry for this PR at this head; nothing else in it counts
JHINT=""; F='[]'; LI='[]'; U='[]'; BASES='[]'; BADROWS='[]'
# a NUL byte becomes \001 before the capture (bash would drop it and join the row into an exact one), so such a row is
# never exact and is warned like any damaged row
if ! JRAW="$("$HERE/lane-journal.sh" tail "$JLANE" 500 2>/dev/null | LC_ALL=C tr '\000' '\001')"; then
  JHINT="the $JLANE journal could not be read"
else
  # only an EXACT row is an entry: "<ts> review #<pr> <sha12> findings=<id> line=<id>[ unavailable=<id>]", byte for byte.
  # The newest such row decides; a row in any other form is not an entry and is ignored (no row: nothing counts).
  TS='[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z'
  canon="^$TS review #$PRN $H12 findings=([1-9][0-9]*) line=([1-9][0-9]*)( unavailable=([1-9][0-9]*))?\$"
  ENTRY="$(LC_ALL=C grep -E -- "$canon" <<<"$JRAW" | tail -n 1 || true)"
  # every exact entry of this PR (any head), oldest first: [{s: sha12, f: findings id, l: line id, u: unavailable id or ""}], the reviewed heads a compare read may name
  BASES="$({ LC_ALL=C grep -E -- "^$TS review #$PRN [0-9a-f]{12} findings=[1-9][0-9]* line=[1-9][0-9]*( unavailable=[1-9][0-9]*)?\$" <<<"$JRAW" || true; } \
    | sed -E 's/^[^ ]+ review #[0-9]+ ([0-9a-f]{12}) findings=([1-9][0-9]*) line=([1-9][0-9]*)( unavailable=([1-9][0-9]*))?$/\1 \2 \3 \5/' | jq -Rn '[inputs | split(" ") | {s: .[0], f: .[1], l: .[2], u: (.[3] // "")}]' 2>/dev/null)" || BASES='[]'
  [ -n "$BASES" ] || BASES='[]'
  # rows that mention this PR (#<n>, any leading zeros) and the head's first 7 hex but are not exact: never an entry, never
  # a decision, but reported, so a damaged real entry is seen by the merging lane
  NONC="$(LC_ALL=C grep -iE -- "#0*$PRN([^0-9]|\$)" <<<"$JRAW" | LC_ALL=C grep -iF -- "${WANT:0:7}" | LC_ALL=C grep -vE -- "$canon" || true)"
  # every DAMAGED REVIEW ENTRY of this PR (a row that names it and starts with review after its timestamp, or carries an entry
  # field (findings, line, unavailable), or has the entry shape (the PR number followed by a 7 to 40 character sha), and is not an exact
  # entry of ANY head): found by its content, so a typo in the first word, a stray prefix or a damaged timestamp does not hide it. A note
  # that only says review, or names the PR and a word, is no entry. A damaged entry for a reviewed head a compare read names may hide a MAJOR review of it, so such a compare read is
  # refused (the head under test is warned about by NONC above). An ordinary note that merely names the PR does not count.
  NBSP="$(printf '\302\240')"
  BADROWS="$({ LC_ALL=C grep -iE -- "#0*$PRN([^0-9]|\$)" <<<"$JRAW" | LC_ALL=C grep -iE -- "^[^ ]+ +review|(^|[^[:alnum:]])(findings|line|unavailable)[=:]|#0*$PRN((@|:)([[:space:]]|$NBSP)*|([[:space:]]|$NBSP)+)[0-9a-f]{7,40}([^0-9a-f]|\$)" | LC_ALL=C grep -vE -- "^$TS review #$PRN [0-9a-f]{12} findings=[1-9][0-9]* line=[1-9][0-9]*( unavailable=[1-9][0-9]*)?\$" || true; } | jq -Rn '[inputs | ascii_downcase]' 2>/dev/null)" || BADROWS='[]'
  [ -n "$BADROWS" ] || BADROWS='[]'
  # the pattern is plain ASCII, so an NBSP or any other byte where a space belongs never matches
  if [[ -n "$ENTRY" && "$ENTRY" =~ $canon ]]; then
    # ids compared as strings: no precision is lost on a build whose numbers are doubles
    F="[\"${BASH_REMATCH[1]}\"]"; LI="[\"${BASH_REMATCH[2]}\"]"; U="[${BASH_REMATCH[4]:+\"${BASH_REMATCH[4]}\"}]"
  else
    JHINT="no exact review entry for #$PRN at $H12 in the $JLANE journal (only \"review #$PRN $H12 findings=<id> line=<id> [unavailable=<id>]\", in that order, single spaces, counts; a row in any other form is ignored)"
  fi
fi
# warn_nonc: the one WARNING line, printable bytes only, the newest row cut at 120 bytes; on every path after the journal
# read (the usage, config and scope exits come before it)
warn_nonc() {
  [ -n "${NONC:-}" ] || return 0
  printf '%s\n' "WARNING: $(grep -c '' <<<"$NONC") journal row(s) mention #$PRN at ${WANT:0:7} but are not an exact review entry, so they are ignored (newest: $(tail -n 1 <<<"$NONC" | LC_ALL=C tr -c '[:print:]\n' '?' | cut -c1-120))"
}
VIEW="$(gh pr view "$PR" -R "$SLUG" --json headRefOid,comments)" || { echo "NONE codex=NONE gh-failed"; warn_nonc; exit 1; }
RAW="$(jq -L "$HERE" -r --argjson authors "$AUTHORS" --argjson fids "$F" --argjson lids "$LI" --argjson uids "$U" --argjson bases "$BASES" --argjson badrows "$BADROWS" --arg vre "$CM_VERDICT_LINE_RE" '
  include "fence-lines";
  def ulines: split("\n") | map(sub("\r$"; "")) | unfenced;
  def first1(f): [f] | .[0];
  # the ONE validation of a verdict line, used for the review of this head and for the reviewed head of a compare read: the first
  # "Review verdict @<sha>:" line of a body as {s, v, rest, nl, bad}, or null when it has no word. bad is true when the word is
  # not letters only (it runs on into other characters) or the line holds a bare CR, one that is not the CR of its own CRLF
  # (before the word, inside the line, or as the last character of the body)
  def vparse:
    first1(capture($vre + " *(?<v>[^ (:\r\n]*)(?<rest>[^\n]*)(?<nl>\n?)")?)
    | if . == null then null
      else . as $c
        | ($c.rest | (if $c.nl == "\n" then sub("\r$"; "") else . end) | contains("\r")) as $cr
        | if $c.v == "" and ($cr | not) then null
          else $c + {bad: (($c.v | test("^[A-Za-z]+$") | not) or $cr)} end
      end;
  .headRefOid as $head | ($head[0:12]) as $h
  | ($authors | map(ascii_downcase)) as $who
  # a fleet comment with its journal id; an edited one never counts
  | [.comments[] | select(((.author.login // "") | ascii_downcase) as $l | $who | index($l))
      # never edited: the key must be there and false (a missing key, null or a string fails closed)
      | select(.includesCreatedEdit == false)
      # the whole url is an issue comment of a PR on any GitHub host; a query, a fragment or a newline after the id fails
      | . + {cid: ((.url // "") | capture("\\Ahttps://[^/?#\\s]+/[^?#\\s]+#issuecomment-(?<n>[1-9][0-9]*)\\z")? | .n)}
      | select(.cid != null)] as $all
  | [$all[] | select(.cid as $n | $fids | index($n))] as $fv
  | [$all[] | select(.cid as $n | $lids | index($n))] as $lv
  | [$all[] | select(.cid as $n | $uids | index($n))] as $uv
  | ([$fv[] | . as $cm | (.body | vparse) | select(. != null) | . + {b: $cm.body}
      | select(.s as $s | $head | startswith($s | ascii_downcase))] | last) as $ov
  | [$lv[] | .body | capture("\\Ain-session review: (?<tool>/codex:review|/review|compare-read) (?<v>APPROVED|CHANGES_REQUESTED) at (?<s>[0-9a-f]{7,40})\\s*\\z")?
      | select(.s as $s | if .v == "APPROVED" then $s == $head else ($head | startswith($s)) end)] as $ins
  | ([$ins[] | select(.tool == "/codex:review")] | last) as $cx
  | ([$ins[] | select(.tool == "/review")] | last) as $rv
  | ([$ins[] | select(.tool == "compare-read")] | last) as $cr
  # a compare read (a delta that holds only tests or docs, read by the merging lane, no review). The findings comment: the verdict
  # word CLEAN, exactly one reviewer line (reviewer: compare-read) and exactly one compared line (compared: <reviewed head, 40
  # hex>..<this head, 12 to 40 hex>), all outside code fences, and the journaled machine line is exactly "in-session review:
  # compare-read APPROVED at <this head, 40 hex>". The reviewed head must have an exact journal entry of its own: its findings
  # comment is a real review of that head (a verdict line at least 12 hex of it, not a compare read) and its machine line a
  # /codex:review or /review receipt of that head. So a compare read is never a CLEAN with no read behind it.
  # null: not a compare read; false: a damaged one (COMPARE-INVALID)
  | (if $ov == null then [] else ($ov.b | ulines) end) as $ul
  | (any($ul[]; test("^reviewer: compare-read[ \t]*$"; "i"))) as $cmark
  | ([$ul[] | select(test("^reviewer:"; "i"))] | length) as $nrev
  | ([$ul[] | select(test("^compared:"; "i"))] | length) as $nany
  | ([$ul[] | capture("^compared: (?<a>[0-9a-fA-F]{40})\\.\\.(?<b>[0-9a-fA-F]{12,40})[ \t]*$")?]) as $cl
  | (if ($cmark | not) then null
     elif $nrev != 1 or $nany != 1 or ($cl | length) != 1 then false
     elif (($ov.v | ascii_upcase) != "CLEAN") or $cr == null or $cr.v != "APPROVED" then false
     else ($cl[0].a | ascii_downcase) as $ca | ($cl[0].b | ascii_downcase) as $cb
       | ($head | startswith($cb)) and (($head | startswith($ca)) | not)
         and (($badrows | any(.[]; contains($ca[0:7]))) | not)
         # an exact row of another head that shares the first 7 hex of the reviewed head: which head it reviewed is not known, so the read fails
         and (($bases | any(.[]; (.s[0:7] == $ca[0:7]) and (.s != $ca[0:12]))) | not)
         and (([$bases[] | select(.s == $ca[0:12])] | last) as $e
              | $e != null
              # the NEWEST entry for the reviewed head must pass the normal rules: its verdict word CLEAN or MINOR (a whole word,
              # at least 12 hex of that head), its receipt APPROVED at the full head, and a /review receipt only beside the
              # unavailable note that entry names
              and any($all[]; .cid == $e.f
                  and ((.body | vparse) as $bv
                       | $bv != null and ($bv.s | length) >= 12 and ($ca | startswith($bv.s | ascii_downcase))
                         and ($bv.bad | not) and (($bv.v | ascii_upcase) | IN("CLEAN", "MINOR")))
                  and ((.body | ulines | any(test("^reviewer: compare-read[ \t]*$"; "i"))) | not))
              and any($all[]; .cid == $e.l
                  and (first1(.body | capture("\\Ain-session review: (?<t>/codex:review|/review) (?<v>APPROVED|CHANGES_REQUESTED) at (?<s>[0-9a-f]{7,40})\\s*\\z")?) as $bl
                       | $bl != null and $bl.v == "APPROVED" and $bl.s == $ca
                         and ($bl.t == "/codex:review"
                              or any($all[]; .cid == $e.u and (.body | test("^Codex review unavailable @" + $ca[0:12] + ":")))))))
     end) as $cmpok
  | (if $ov == null then "NONE"
     elif $ov.bad then "MALFORMED"
     else ($ov.v | ascii_upcase) as $v
       | if $cmpok == false then "COMPARE-INVALID"
         elif ($v | IN("CLEAN", "MINOR")) and ($ov.s | length) < 12 then "SHORT-SHA" else $v end end) as $opus
  | ([$uv[] | .body | select(test("^Codex review unavailable @" + $h + ":"))] | length > 0) as $noted
  # a planned later round: EVERY fleet note for this head (journaled or not, in any order) gives exactly "round 2 is one review" as its
  # reason, alone or as ": detail" on the same line. $noted above, not this, decides what passes: the word only names the reason, so an
  # outage note the journal did not name can never be hidden behind a planned one
  | ([$all[] | .body | select(test("^Codex review unavailable @" + $h + ":"))]) as $allnotes
  | ($noted and ($allnotes | all(test("\\ACodex review unavailable @" + $h + ": *round 2 is one review(: [^\n]+)?(\r?\n)?\\z")))) as $planned
  | (if $cx != null then (if $cx.v == "APPROVED" then "APPROVED" else "CHANGES_REQUESTED" end)
     elif $cmpok == true then "DEGRADED"
     elif $rv == null then "NONE"
     elif $rv.v != "APPROVED" then "CHANGES_REQUESTED"
     elif $noted then (if $planned then "PLANNED" else "DEGRADED" end)
     else "UNNOTED" end) as $codex
  | (if $ov != null and $opus != "MALFORMED" and (($ov.v | ascii_upcase) | IN("APPROVE", "APPROVED", "LGTM", "OK", "PASS", "PASSED", "GOOD", "SHIP"))
     then "\nhint: the Opus line for this head used a non-canonical word (\($ov.v | ascii_upcase)); repost it with the word CLEAN (no findings) or MINOR (nits only)."
     elif $opus == "COMPARE-INVALID"
     then "\nhint: a compare read needs the word CLEAN, one line reviewer: compare-read, one line compared: <reviewed head, 40 hex>..<this head>, the machine line in-session review: compare-read APPROVED at <this head>, and a reviewed head with a journal entry, a real review and its receipt (not a compare read); repost it, or take a review."
     elif $opus == "MALFORMED"
     then "\nhint: the Opus line for this head has no whole word: the word must end at a space, (, : or the line end, and the line must hold no bare carriage return; repost it with the word CLEAN (no findings) or MINOR (nits only)."
     else "" end) as $hint
  | "\($opus) codex=\($codex) head=\($head)\($hint)"' <<<"$VIEW" 2>/dev/null || true)"
# The verdict is the first line on stdout (callers parse it). A hint, when there is one, goes to stderr:
# exactly one line, and only if it starts "hint: " (a second JSON document from gh adds lines of its own,
# which are never passed on).
OUT="${RAW%%$'\n'*}"; HINT=""
case "$RAW" in *$'\n'*) HINT="${RAW#*$'\n'}"; HINT="${HINT%%$'\n'*}" ;; esac
case "$HINT" in "hint: "*) ;; *) HINT="" ;; esac
echo "${OUT:-NONE codex=NONE parse-failed}"
case "$OUT" in *" head=$WANT") ;; *) echo "head-moved: expected $WANT"; warn_nonc; exit 1 ;; esac
warn_nonc
[ -z "$HINT" ] || echo "$HINT" >&2
[ -z "$JHINT" ] || echo "hint: $JHINT, so no comment counts (scripts/lane-journal.sh append $JLANE \"review #$PRN $H12 findings=<id> line=<id> [unavailable=<id>]\")" >&2
case "${OUT%% head=*}" in
  "CLEAN codex=APPROVED"|"MINOR codex=APPROVED"|"CLEAN codex=DEGRADED"|"MINOR codex=DEGRADED"|"CLEAN codex=PLANNED"|"MINOR codex=PLANNED") exit 0 ;;
  *) exit 1 ;;
esac

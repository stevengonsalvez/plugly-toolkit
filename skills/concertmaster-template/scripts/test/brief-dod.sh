#!/usr/bin/env bash
# cm-test: rm-cleanup (its EXIT trap rm -rf-s its own mktemp dir; CM_TEST_KEEP_TMP=1 keeps it)
# shellcheck disable=SC2015  # pass() always succeeds, so A && pass || fail is if-then-else here
# brief-dod.sh (test): the definition-of-done rule (SKILL.md hard rule 31). Structure only (every marked brief template
# in references/lanes.md ends with the DONE: and NOT DONE: placeholder lines) plus behaviour cases for
# `scripts/handoff.sh dod`. One phrase of the docs is asserted: the marker-template limit, in SKILL.md and lanes.md
# alike, so the docs cannot drift from the lint. No network, no git.
#
#   scripts/test/brief-dod.sh     # exit 0 when every case passes
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
SK="$HERE/../.."
HF="$HERE/../handoff.sh"
export CM_CONFIG="$HERE/fixtures/config.test.yaml"
PASS=0; FAIL=0
pass() { PASS=$((PASS + 1)); printf 'PASS %s\n' "$1"; }
fail() { FAIL=$((FAIL + 1)); printf 'FAIL %s: %s\n' "$1" "$2"; }
LANES="$SK/references/lanes.md"; SKILLMD="$SK/SKILL.md"
for f in "$LANES" "$SKILLMD" "$HF"; do [ -r "$f" ] || { echo "cannot read $f" >&2; exit 1; }; done

# the one doc phrase asserted: the limit beside a marker template, the same words in both docs
LIMIT='no other `cm:` and no `<`, `>`, `{` or `}` on that line'
for f in "$SKILLMD" "$LANES"; do
  grep -qF -- "$LIMIT" "$f" && pass "$(basename "$f") states the marker-template limit" || fail "$(basename "$f")" "does not state: $LIMIT"
done

# structure: every brief template of lanes.md is marked `<!-- brief-template -->` right above its ```text fence and ends
# with the DONE and NOT DONE placeholder lines, so a new brief cannot ship without them (no wording is asserted)
BRIEFS="$(awk '
  /^<!-- brief-template -->$/ {mark=1; next}
  mark && /^```text$/ {on=1; blk++; print "@@BRIEF " blk; mark=0; next}
  on && /^```$/ {on=0; next}
  on
  {mark=0}' "$LANES")"
NB="$(grep -c '^@@BRIEF' <<<"$BRIEFS")"
[ "$NB" -ge 8 ] && pass "lanes.md has $NB marked brief templates (at least 8)" || fail "brief discovery" "found $NB, want at least 8"
NM="$(grep -cE '^DONE: \{\{done' "$LANES")"
[ "$NM" -eq "$NB" ] && pass "every DONE placeholder line sits in a marked brief ($NM of $NB)" || fail "brief markers" "$NM DONE placeholder lines, $NB marked briefs"
brief() { awk -v n="$1" '/^@@BRIEF /{on = ($2 == n); next} on' <<<"$BRIEFS"; }
i=1
while [ "$i" -le "$NB" ]; do
  t="$(brief "$i")"; first="$(head -n1 <<<"$t" | cut -c1-48)"
  tail -n2 <<<"$t" | head -n1 | grep -qE '^DONE: \{\{done' && tail -n1 <<<"$t" | grep -qE '^NOT DONE: \{\{not_done' \
    && pass "brief $i ($first) ends with the DONE and NOT DONE placeholders" || fail "brief $i ($first)" "does not end with DONE:/NOT DONE: placeholder lines"
  i=$((i + 1))
done

# handoff.sh dod behaviour
T="$(mktemp -d "${TMPDIR:-/tmp}/cm-dod-test.XXXXXX")" || exit 1
trap '[ "${CM_TEST_KEEP_TMP:-}" = 1 ] || rm -rf -- "${T:?}"' EXIT   # cm-test: rm-cleanup
expect() { # expect <label> <exit> <file-or-> [stdin text]
  local out rc
  if [ "$3" = "-" ]; then out="$(printf '%s\n' "$4" | "$HF" dod - 2>&1)"; rc=$?; else out="$("$HF" dod "$3" 2>&1)"; rc=$?; fi
  [ "$rc" -eq "$2" ] && pass "$1" || fail "$1" "exit $rc, want $2: $out"
  LAST="$out"
}
printf 'Do the task.\nDONE: PR merged to main at a named sha, issue closed\nNOT DONE: PR open, review findings open, idle with no task\n' > "$T/good.md"
expect "filled brief passes" 0 "$T/good.md"
printf 'Do the task.\n- DONE: merged\n> NOT DONE: draft\n' > "$T/bullets.md"
expect "bullet and quote prefixes pass" 0 "$T/bullets.md"
printf 'Do the task.\nNOT DONE: PR open\n' > "$T/nodone.md"
expect "missing DONE line refused" 1 "$T/nodone.md"; grep -qF '"DONE:"' <<<"$LAST" && pass "names the missing DONE line" || fail "message" "$LAST"
printf 'Do the task.\nDONE: merged\n' > "$T/nonot.md"
expect "missing NOT DONE line refused" 1 "$T/nonot.md"; grep -qF '"NOT DONE:"' <<<"$LAST" && pass "names the missing NOT DONE line" || fail "message" "$LAST"
printf 'NOT DONE: PR open\n' > "$T/notonly.md"
expect "NOT DONE alone does not satisfy DONE" 1 "$T/notonly.md"
printf 'DONE:\nNOT DONE:   \n' > "$T/empty.md"
expect "empty values refused" 1 "$T/empty.md"
printf 'DONE: {{done}}\nNOT DONE: {{not_done: e.g. "x"}}\n' > "$T/ph.md"
expect "unfilled placeholders refused" 1 "$T/ph.md"
printf 'DONE: <what done looks like>\nNOT DONE: TBD\n' > "$T/ph2.md"
expect "angle placeholder and TBD refused" 1 "$T/ph2.md"
printf 'We are DONE: sort of.\nNOT DONE: x\n' > "$T/mid.md"
expect "DONE mid-line does not count" 1 "$T/mid.md"
expect "stdin passes" 0 - $'DONE: merged at sha\nNOT DONE: PR open'
expect "stdin missing line refused" 1 - 'just do it'
expect "fenced example only is refused (not an instruction)" 1 - $'```\nDONE: x\nNOT DONE: y\n```'
expect "real pair after a fenced example passes" 0 - $'```\nDONE: example\nNOT DONE: example\n```\nDONE: merged at sha\nNOT DONE: PR open'
expect "valid pair then unfilled duplicate refused" 1 - $'DONE: merged\nNOT DONE: PR open\nDONE: {{done}}'
expect "placeholder with trailing spaces refused" 1 - $'DONE: <placeholder>   \nNOT DONE: y'
expect "sentinel words are case-insensitive" 1 - $'DONE: Tbd\nNOT DONE: y'
expect "n/a refused" 1 - $'DONE: n/a\nNOT DONE: y'
expect "TBD. with a full stop refused" 1 - $'DONE: TBD.\nNOT DONE: y'
expect "punctuation only refused" 1 - $'DONE: .\nNOT DONE: -'
expect "e.g. example text refused" 1 - $'DONE: e.g. "every PR merged"\nNOT DONE: y'
expect "quoted e.g. example refused" 1 - $'DONE: "e.g. every PR merged"\nNOT DONE: y'
expect "both lines example-only refused" 1 - $'DONE: "e.g. every PR merged"\nNOT DONE: (e.g. a PR open)'
expect "trailing empty NOT DONE line is refused" 1 - $'DONE: merged\nNOT DONE: draft\nNOT DONE:'
expect "placeholder inside the text refused" 1 - $'DONE: PR merged at <sha>\nNOT DONE: y'
expect "trailing empty DONE line is refused" 1 - $'DONE: merged\nNOT DONE: draft\nDONE:'
expect "a longer fence is not closed by a shorter one" 1 - $'````\n```\nDONE: x\nNOT DONE: y\n```\n````'
expect "a ~~~ line inside a backtick fence does not close it" 1 - $'```\n~~~\nDONE: x\nNOT DONE: y\n~~~\n```'
expect "a quoted fenced pair is an example" 1 - $'> ```\n> DONE: x\n> NOT DONE: y\n> ```'
expect "a quoted pair outside a fence passes" 0 - $'> DONE: merged at sha\n> NOT DONE: PR open'
big="$T/big.txt"; head -c 300000 /dev/zero | tr '\0' a > "$big"; "$HF" dod - < "$big" >/dev/null 2>&1; [ "$?" -eq 1 ] && pass "a large body without the lines is refused, not passed" || fail "large body" "want exit 1"
expect "a comparison in real text passes" 0 - $'DONE: p95 < 200ms and errors > 0 on the named run\nNOT DONE: PR open'
expect "curly-quoted e.g. example refused" 1 - $'DONE: \xe2\x80\x9ce.g. every PR merged\xe2\x80\x9d\nNOT DONE: y'
expect "Todo list renders is real text" 0 - $'DONE: Todo list renders\nNOT DONE: Todoist import fails'
expect "<target sha> shape refused" 1 - $'DONE: merged\nNOT DONE: <target sha>'
expect "< target sha > padded placeholder refused" 1 - $'DONE: merged\nNOT DONE: < target sha >'
expect "a spaced comparison is prose, not a placeholder" 0 - $'DONE: latency < budget and cost > floor on the named run\nNOT DONE: PR open'
expect "numbered lookalikes inside one outer fence do not close it" 1 - $'```\n1. ```\nDONE: x\nNOT DONE: y\n1. ```\n```'
expect "a pair inside a nested 1. - list fence is an example" 1 - $'1. - ```\n     DONE: x\n     NOT DONE: y\n     ```'
expect "a pair inside a quoted list fence is an example" 1 - $'- > ```\n  > DONE: x\n  > NOT DONE: y\n  > ```'
expect "bold labels with the colon after the bold are read, both labels" 0 - $'**DONE**: merged at sha\n- **NOT DONE**: PR open'
expect "a bold placeholder with the colon after the bold is refused as unfilled, not as a missing label" 1 - $'**DONE**: {{done}}\n**NOT DONE**: y'; grep -qF '"DONE:" is not filled in' <<<"$LAST" && ! grep -qF 'no line' <<<"$LAST" && pass "the diagnostic names the unfilled placeholder" || fail "diagnostic" "$LAST"
expect "emphasis on one side only is not a label" 1 - $'DONE**: merged\nNOT DONE**: PR open'
expect "__DONE__: and *NOT DONE*: paired emphasis are read" 0 - $'__DONE__: merged at sha\n*NOT DONE*: PR open'
expect "bold labels are read" 0 - $'**DONE:** merged at sha\n- **NOT DONE:** PR open'
expect "a bold placeholder is still refused" 1 - $'**DONE:** {{done}}\n**NOT DONE:** y'
expect "angle brackets inside inline code are code, not a whole-value placeholder" 0 - $'DONE: merged\nNOT DONE: <`a>b`>'
expect "<sha256> inside the text is a placeholder" 1 - $'DONE: merged at <sha256>\nNOT DONE: y'
expect "a whole-value placeholder is refused even with inline code in it" 1 - $'DONE: merged\nNOT DONE: <the `sha` of the merge>'
expect "a numbered DONE label is read" 0 - $'1. DONE: merged at sha\n2. NOT DONE: PR open'
expect "a pair inside a numbered-list fence is an example" 1 - $'1. ```\n   DONE: x\n   NOT DONE: y\n   ```'
expect "a pair inside a 1) list fence is an example" 1 - $'1) ~~~\n   DONE: x\n   NOT DONE: y\n   ~~~'
expect "p95<200ms and throughput>10/s is real text" 0 - $'DONE: p95<200ms and throughput>10/s\nNOT DONE: PR open'
expect "Promise<User> and a backticked <sha> are real text" 0 - $'DONE: Promise<User> resolves\nNOT DONE: `<sha>` still printed'
# a marker template the lane fills in when it reports is instruction, not a placeholder (#302); angle prose elsewhere still is
expect "a cm: marker template with <PR url> <full head sha> is accepted" 0 - $'DONE: post cm:review-ready <PR url> <full head sha> on the PR\nNOT DONE: PR open'
expect "a cm: marker template in NOT DONE is accepted too" 0 - $'DONE: merged\nNOT DONE: cm:blocked <reason>'
expect "angle prose before a cm: marker is still refused" 1 - $'DONE: <what done looks like>, then post cm:done <PR url>\nNOT DONE: PR open'
expect "a <sha> with no cm: marker is still refused" 1 - $'DONE: merged at <sha>, reported on the PR\nNOT DONE: y'
expect "the whole value as one bracket pair is still refused, cm: inside or not" 1 - $'DONE: <post cm:done here>\nNOT DONE: y'
expect "a {{field}} after a cm: marker is still refused in DONE" 1 - $'DONE: post cm:review-ready {{pr_url}}\nNOT DONE: PR open'
expect "a {{field}} after a cm: marker is still refused in NOT DONE" 1 - $'DONE: merged\nNOT DONE: cm:blocked {{boundary}}'
expect "angle prose of four words after a cm: marker is still refused" 1 - $'DONE: cm:x <what done looks like>\nNOT DONE: y'
expect "angle prose after a marker template is still refused" 1 - $'DONE: cm:review-ready <PR url> then verify <what done looks like>\nNOT DONE: y'
expect "a marker glued to a word (scm:) gets no exemption" 1 - $'DONE: post scm:x <PR url>\nNOT DONE: y'
expect "an upper-case CM: marker gets no exemption" 1 - $'DONE: post CM:review-ready <PR url>\nNOT DONE: y'
expect "scm: before two glued tokens is still refused" 1 - $'DONE: scm:x <first><unfinished>\nNOT DONE: y'
expect "a glued second token after a marker template is still refused" 1 - $'DONE: cm:x <first><unfinished>\nNOT DONE: y'
expect "a marker template in brackets is refused (only a space or tab bounds it)" 1 - $'DONE: (cm:merge-ready <PR url>) posted\nNOT DONE: y'
expect "a brace glued to a marker template is refused" 1 - $'DONE: see {cm:merge-ready <PR url>{ note\nNOT DONE: y'
expect "prose glued to the closing > of a template is refused" 1 - $'DONE: cm:x <PR url>and then whatever the lead decides later\nNOT DONE: y'
expect "a word glued to a template after a word before the marker is refused" 1 - $'DONE: post cm:review-ready <PR url>suffix\nNOT DONE: y'
expect "a full stop glued to a template is refused" 1 - $'DONE: post cm:x <PR url>.\nNOT DONE: y'
expect "a marker nested in a template is refused" 1 - $'DONE: cm:outer <cm:inner <PR url>>\nNOT DONE: y'
expect "a doubled marker is refused" 1 - $'DONE: cm:cm:x <PR url>\nNOT DONE: y'
expect "a bare second marker after a template is refused" 1 - $'DONE: cm:x <PR url> cm:y\nNOT DONE: y'
expect "two marker templates on one line are refused" 1 - $'DONE: cm:a <PR url> and cm:b <full head sha>\nNOT DONE: y'
expect "a non-ASCII letter glued before the marker is refused" 1 - $'DONE: \xc3\xa9cm:x <PR url>\nNOT DONE: y'
expect "four-word angle prose after a template, a word before the marker, is refused" 1 - $'DONE: post cm:x <PR url> <what done looks like>\nNOT DONE: y'
expect "a template followed by a tab and text is accepted" 0 - $'DONE: post cm:review-ready <PR url>\tthen wait\nNOT DONE: y'
expect "a glued token after a template, with a word before the marker, is still refused" 1 - $'DONE: post cm:x <PR url><what>\nNOT DONE: y'
# the template is matched on the raw line: inline code can neither join a marker nor end a token, and nothing beside a
# template, inline code included, holds another cm: or any < > { }
expect "inline code glued to the closing > of a template is refused" 1 - $'DONE: post cm:x <PR url>`suffix`\nNOT DONE: y'
expect "inline code splitting the marker is refused" 1 - $'DONE: post c`note`m:x <PR url>\nNOT DONE: y'
expect "a second marker in inline code beside a template is refused" 1 - $'DONE: cm:x <PR url> `cm:y`\nNOT DONE: y'
expect "a colon token beside a template is refused" 1 - $'DONE: cm:x <PR url> <x:y>\nNOT DONE: y'
expect "a dotted token glued to text beside a template is refused" 1 - $'DONE: cm:x <PR url> <a.b>suffix\nNOT DONE: y'
expect "angle text in inline code beside a template is refused" 1 - $'DONE: cm:x <PR url> `<sha>` kept\nNOT DONE: y'
expect "a single brace beside a template is refused" 1 - $'DONE: cm:x <PR url> {x}\nNOT DONE: y'
expect "plain inline code beside a template is accepted" 0 - $'DONE: cm:review-ready <PR url> after `make test` passes\nNOT DONE: y'
expect "the same value twice after a marker is accepted (documented)" 0 - $'DONE: cm:x <PR url> <PR url>\nNOT DONE: y'
expect "the text around a template is not joined when it is taken out" 0 - $'DONE: c cm:x <PR url> m:y\nNOT DONE: y'
expect "a pair inside a list-item fence is an example" 1 - $'- ```\n  DONE: x\n  NOT DONE: y\n  ```'
expect "CRLF brief: fence closer matches, real pair after it passes" 0 - $'```\r\nDONE: example\r\nNOT DONE: example\r\n```\r\nDONE: real\r\nNOT DONE: also real\r\n'
# a validator that fails is exit 2, never a pass: a broken awk first on PATH
mkdir -p "$T/badbin"; printf '#!/bin/sh\nexit 3\n' > "$T/badbin/awk"; chmod +x "$T/badbin/awk"
printf 'DONE: merged\nNOT DONE: draft\n' | PATH="$T/badbin:$PATH" "$HF" dod - >/dev/null 2>&1; [ "$?" -eq 2 ] && pass "a failing validator is exit 2" || fail "validator failure" "want exit 2"
expect "tilde-fenced example is not a pair" 1 - $'~~~\nDONE: x\nNOT DONE: y\n~~~'
expect "empty stdin is refused" 1 - ""
"$HF" dod - < "$T" >/dev/null 2>&1; [ "$?" -eq 2 ] && pass "stdin that cannot be read is exit 2" || fail "stdin read error" "want exit 2"
expect "unreadable file is exit 2" 2 "$T/absent.md"
"$HF" dod >/dev/null 2>&1; [ "$?" -eq 2 ] && pass "no argument is exit 2" || fail "usage" "want exit 2"

# every brief template: the raw text (placeholders left) is refused, the same text with the two lines filled passes
i=1
while [ "$i" -le "$NB" ]; do
  raw="$(brief "$i")"
  expect "brief $i raw template refused" 1 - "$raw"
  filled="$(sed -E 's/^DONE: .*/DONE: PR merged at a named sha/; s/^NOT DONE: .*/NOT DONE: PR open or unmerged/' <<<"$raw")"
  expect "brief $i with the two lines filled passes" 0 - "$filled"
  i=$((i + 1))
done

printf '%s passed, %s failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]

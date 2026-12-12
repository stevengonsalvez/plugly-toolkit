#!/usr/bin/env bash
# shellcheck disable=SC2015  # pass() always succeeds, so A && pass || fail is if-then-else here
# brief-dod.sh (test): the definition-of-done rule (SKILL.md hard rule 31). A text lint of the skill's own
# files (every brief template in references/lanes.md has a DONE: and a NOT DONE: line, the footers and the
# Spawn recipe carry the rule) plus behaviour cases for `scripts/handoff.sh dod`. No network, no git.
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
range() { awk -v a="$2" -v b="$3" 'index($0, "## " a) == 1 {on=1; next} index($0, "## " b) == 1 {on=0} on' "$1"; }
sect() { awk -v h="$2" 'index($0, "## " h) == 1 {on=1; next} /^## / {on=0} on' "$1"; }

# every brief template: each ```text block of lanes.md whose first line starts "You are " is a brief; it must END with the
# pair (the last two lines before the closing fence), so a new brief template cannot ship without the lines
BRIEFS="$(awk '/^```text$/ {getline n; if (n ~ /^You are /) {on=1; blk++; print "@@BRIEF " blk; print n; next}} on && /^```$/ {on=0; next} on' "$LANES")"
NB="$(grep -c '^@@BRIEF' <<<"$BRIEFS")"
[ "$NB" -ge 8 ] && pass "lanes.md has $NB brief templates (at least 8)" || fail "brief discovery" "found $NB, want at least 8"
brief() { awk -v n="$1" '/^@@BRIEF /{on = ($2 == n); next} on' <<<"$BRIEFS"; }
i=1
while [ "$i" -le "$NB" ]; do
  t="$(brief "$i")"; first="$(head -n1 <<<"$t" | cut -c1-48)"
  tail -n2 <<<"$t" | head -n1 | grep -qE '^DONE: \{\{done' && tail -n1 <<<"$t" | grep -qE '^NOT DONE: \{\{not_done' \
    && pass "brief $i ($first) ends with the DONE and NOT DONE placeholders" || fail "brief $i ($first)" "does not end with DONE:/NOT DONE: placeholder lines"
  i=$((i + 1))
done
# the rule itself, and the places that point at it
[ -n "$(sect "$LANES" 'Definition of done')" ] && pass "lanes.md has § Definition of done" || fail "lanes.md" "§ Definition of done missing"
for needle in 'idle with no task' 'PR open or unmerged' 'draft never reviewed' 'pushed but not reviewed' 'waiting with no named event' 'follow-ups are unfiled'; do
  grep -qF -- "$needle" <<<"$(sect "$LANES" 'Definition of done' | tr '\n' ' ' | sed 's/  */ /g')" && pass "standard NOT DONE set names: $needle" || fail "NOT DONE set" "missing: $needle"
done
grep -qF 'Definition of done:' <<<"$(range "$LANES" 'Common footer' 'Lead charter')" && pass "common footer carries the rule" || fail "common footer" "missing"
grep -qF 'Definition of done:' <<<"$(range "$LANES" 'Standing lead footer' 'pr-sweeper')" && pass "standing lead footer carries the rule" || fail "standing lead footer" "missing"
grep -qE '^31\. \*\*Every instruction to a lane carries' "$SKILLMD" && pass "SKILL.md hard rule 31" || fail "SKILL.md" "hard rule 31 missing"
grep -qF 'scripts/handoff.sh dod $CM_HOME/briefs/$ID.md || exit 1' <<<"$(sect "$SKILLMD" 'Spawn recipe')" && pass "Spawn recipe runs handoff.sh dod" || fail "Spawn recipe" "dod step missing"
grep -qF 'never the bare word' <<<"$(sect "$SKILLMD" 'Reporting')" && pass "Reporting format bans bare idle/waiting" || fail "Reporting" "bare idle/waiting rule missing"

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
expect "placeholder inside the text refused" 1 - $'DONE: PR merged at <sha>\nNOT DONE: y'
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

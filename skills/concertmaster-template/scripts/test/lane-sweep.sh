#!/usr/bin/env bash
# cm-test: rm-cleanup (its EXIT trap rm -rf-s its own mktemp dir; CM_TEST_KEEP_TMP=1 keeps it)
# shellcheck disable=SC2016  # check bodies and sed programs are single-quoted on purpose
# lane-sweep.sh (test): the tick's lane sweep (owner rule, 15 Dec 2026), hermetic. Fixture classify, discover, ledger and wake-check
# files in a mktemp dir; a fleet CLI stub on PATH logs every call and the log must stay empty (the script reads files, and with
# --wake it never runs lane-wake-check.sh). Cases: every idle class gets exactly one outcome and none is ever "ignored" (nudge for
# queued work, an open PR or a lane-wake-check flag; reap for a done single-task lane with a ledger row; adopt for one with none; keep for
# a standing lane with nothing queued, cm:keep, cm:waiting-owner, a parked or blocked-on-owner row, the concertmaster itself; ask for an
# open cm:ask, cm:blocked or cm:needs, a standing-dead lane, a git-only checkout); precedence (keep over ask over reap over nudge); SPAWN
# rows for queued and granted items in P0, urgent, then oldest order and one per lane queue; NEEDS rows for non-idle lanes with a marker;
# a comment text is never printed; control characters never reach the output; unread input (classify, discover, ledger, wake file, an
# UNREAD host line) is CHECK INCOMPLETE with exit 3, never "no idle lanes"; usage exit 2; the real lane-wake-check.sh run (no --wake)
# through the fleet stub; the ledger is never written. Mutants on a scratch copy (each outcome rule, the precedence, the incomplete
# exit) each fail a case.
#
#   scripts/test/lane-sweep.sh     # exit 0 when every case passes
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
SKILL="$(cd "$HERE/../.." && pwd)"
ROOT="$(mktemp -d "${TMPDIR:-/tmp}/cm-lane-sweep-test.XXXXXX")" || { echo "cannot create a temp dir" >&2; exit 1; }
[ -n "$ROOT" ] && [ -d "$ROOT" ] || { echo "temp dir missing" >&2; exit 1; }
trap '[ "${CM_TEST_KEEP_TMP:-}" = 1 ] && echo "cm-test: CM_TEST_KEEP_TMP set, kept $ROOT" >&2 || rm -rf -- "${ROOT:?}"' EXIT
command -v jq >/dev/null 2>&1 || { echo "missing dependency: jq" >&2; exit 1; }
PASS=0; FAIL=0
ok()   { PASS=$((PASS + 1)); printf 'PASS %s\n' "$1"; }
bad()  { FAIL=$((FAIL + 1)); printf 'FAIL %s\n' "$1"; [ -n "${2:-}" ] && printf '     %s\n' "$2"; }
check() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "got \"$2\" want \"$3\""; fi; }
has()   { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1" "\"$3\" not in: $2" ;; esac; }
lacks() { case "$2" in *"$3"*) bad "$1" "\"$3\" found in: $2" ;; *) ok "$1" ;; esac; }

export CM_HOME="$ROOT/home"; mkdir -p "$CM_HOME" "$ROOT/bin"
unset CM_LEDGER CM_ORG CM_REPO CM_PATH_MATCH CM_SELF_WORKTREE
cp "$HERE/fixtures/config.test.yaml" "$ROOT/config.yaml"
export CM_CONFIG="$ROOT/config.yaml" CM_TEST=1 CM_CLI_KIND=plugly STUB_LOG="$ROOT/stub.log"
# a fleet CLI stub that logs every call and fails loudly
for b in plugly orca; do printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$*" >> "$STUB_LOG"\necho "stub: no call expected" >&2; exit 9\n' > "$ROOT/bin/$b"; chmod +x "$ROOT/bin/$b"; done
export PATH="$ROOT/bin:$PATH" PLUGLY_CLI_COMMAND="$ROOT/bin/plugly" ORCA_CLI_COMMAND="$ROOT/bin/orca"
: > "$STUB_LOG"
S="$SKILL/scripts/lane-sweep.sh"
C="$ROOT/c.json"; D="$ROOT/d.json"; L="$ROOT/l.json"; W="$ROOT/w.txt"
run() { bash "${SW:-$S}" --classify "$C" --discover "$D" --ledger "$L" --wake "$W" "$@" 2>"$ROOT/err"; }
item() { jq -cn --arg n "$1" --arg c "$2" --arg pr "${3:-}" --arg os "${4:-}" \
  '{host: "local", name: $n, path: ("/w/" + $n), class: $c} + (if $pr != "" then {pr: {number: 1, state: $pr}} else {} end) + (if $os != "" then {ownerSource: $os} else {} end)'; }
classify() { jq -cn '{generatedAt: "2026-12-16T00:00:00Z", items: ($ARGS.positional | map(fromjson))}' --args "$@" > "$C"; }
comments() { jq -cn '{worktrees: ($ARGS.positional | map(fromjson))}' --args "$@" > "$D"; }
cmt() { jq -cn --arg n "$1" --arg t "$2" '{host: "local", path: ("/w/" + $n), comment: $t}'; }
ledger() { printf '%s\n' "$1" > "$L"; }
row() { printf '%s\n' "$OUT" | grep -E "^IDLE $1 " | head -1; }
out1() { OUT="$(run "$@")"; RC=$?; }
EMPTY='{"workers":{},"queue":{"items":[]}}'
: > "$W"; comments; ledger "$EMPTY"

# 1. an empty fleet is complete and says so ----------------------------------------------------------------------------
classify; out1
check "no lanes, complete: exit 0" "$RC" "0"
check "no lanes: only the count line" "$OUT" "lane-sweep: 0 idle (nudge 0, reap 0, adopt 0, keep 0, ask 0), 0 spawn, 0 needs"

# 2. each outcome ----------------------------------------------------------------------------------------------------------
ledger '{"workers":{"w-done":{"path":"/w/w-done","state":"running"},"lead-q":{"standing":true,"path":"/w/lead-q","state":"running"},"lead-p":{"standing":true,"path":"/w/lead-p","state":"parked"}},"queue":{"items":[{"id":"q1","issue":5,"lane":"lead-q","state":"queued"}]}}'
classify "$(item w-done done-merged MERGED)" "$(item w-gone done-selfreported MERGED)" "$(item lead-q standing-idle)" "$(item lead-nq standing-idle)" "$(item lead-p standing-idle)" "$(item w-pr idle OPEN)" "$(item w-bare idle)" "$(item lead-dead standing-dead)" "$(item gitonly orphan-git-only)" "$(item me standing-idle "" self)"
out1
has "done-merged with a ledger row: reap" "$(row w-done)" " reap "
has "done-selfreported with no ledger row: adopt first" "$(row w-gone)" " adopt "
has "standing lane with queued work: nudge" "$(row lead-q)" " nudge "
has "standing lane, nothing queued: keep" "$(row lead-nq)" " keep "
has "a parked ledger row: keep" "$(row lead-p)" " keep "
has "an idle lane with an open PR: nudge" "$(row w-pr)" " nudge "
has "an idle single-task lane, no PR, nothing queued: ask (nothing to nudge, never ignored)" "$(row w-bare)" " ask "
has "standing-dead: ask the owner" "$(row lead-dead)" " ask "
has "orphan-git-only: ask" "$(row gitonly)" " ask "
has "the concertmaster itself: keep" "$(row me)" " keep "
check "every idle lane has exactly one outcome row" "$(printf '%s\n' "$OUT" | grep -c '^IDLE ')" "10"
check "and every outcome is one of the five (none is ignored)" "$(printf '%s\n' "$OUT" | grep '^IDLE ' | awk '{print $5}' | grep -vcE '^(nudge|reap|adopt|keep|ask)$')" "0"
has "the count line adds up" "$OUT" "lane-sweep: 10 idle (nudge 2, reap 1, adopt 1, keep 3, ask 3), 1 spawn, 0 needs"
check "exit 0 when complete" "$RC" "0"

# 3. comment markers and precedence -------------------------------------------------------------------------------------------
ledger "$EMPTY"
classify "$(item a idle OPEN)" "$(item b idle)" "$(item c done-merged MERGED)" "$(item d idle)" "$(item e idle)" "$(item f idle)"
comments "$(cmt a 'cm:keep until Monday')" "$(cmt b 'cm:ask which one?')" "$(cmt c 'cm:blocked need a decision')" "$(cmt d 'cm:waiting-owner held')" "$(cmt e 'cm:needs a token')" "$(cmt f 'cm:keep why | cm:ask also')"
out1
has "cm:keep beats an open PR: keep" "$(row a)" " keep "
has "cm:ask: ask" "$(row b)" " ask "
has "cm:blocked beats done-merged (ask before reap)" "$(row c)" " ask "
has "cm:waiting-owner: keep" "$(row d)" " keep "
has "cm:needs: ask" "$(row e)" " ask "
has "cm:keep beats cm:ask in one comment" "$(row f)" " keep "
lacks "no comment text is printed" "$OUT" "Monday"
lacks "nor a question" "$OUT" "which one"
comments

# 4. the wake check flags a lane classify calls running ---------------------------------------------------------------------------
ledger '{"workers":{"lead-w":{"standing":true,"path":"/w/lead-w","state":"running"}},"queue":{"items":[]}}'
classify "$(item lead-w running)" "$(item lead-n standing-idle)"
printf 'IDLE-WITH-WORK lead-w local agent=claude quiet=90m limit=60m queued=2\nNO-AGENT lead-n local queued=1\n' > "$W"
out1
has "a running lane flagged IDLE-WITH-WORK is swept: nudge" "$(row lead-w)" " IDLE-WITH-WORK nudge "
has "a standing-idle lane flagged NO-AGENT: nudge" "$(row lead-n)" " nudge "
: > "$W"

# 5. SPAWN rows ----------------------------------------------------------------------------------------------------------------
ledger '{"workers":{},"queue":{"items":[{"id":"q-old","issue":1,"lane":"x","state":"queued","addedAt":"2026-12-10T00:00:00Z"},{"id":"q-new","issue":2,"lane":"x","state":"queued","addedAt":"2026-12-12T00:00:00Z"},{"id":"q-p0","issue":3,"lane":"y","state":"granted","priority":"P0"},{"id":"q-u","issue":4,"lane":"x","state":"queued","priority":"urgent"},{"id":"q-done","issue":5,"lane":"x","state":"done"}]},"lanes":{"lead-z":{"queue":["a","b","c"]}}}'
classify; out1
check "SPAWN rows: P0, urgent, then oldest first; done items skipped; one row per lane queue" "$(printf '%s\n' "$OUT" | grep '^SPAWN' | awk '{print $2}' | tr '\n' ' ')" "q-p0 q-u q-old q-new lanes.lead-z.queue "
has "a granted item says hand it over now" "$OUT" "SPAWN q-p0 y granted P0 issue=3 hand it to its lane now"
has "a queued item says wait for a slot" "$OUT" "SPAWN q-old x queued normal issue=1 wait for a slot"
has "a lane queue is one row with its size" "$OUT" "SPAWN lanes.lead-z.queue lead-z entries=3"
has "the count line counts them" "$OUT" "5 spawn"
ledger "$EMPTY"

# 6. NEEDS rows: a lane that is not idle, with a marker ----------------------------------------------------------------------------
classify "$(item w1 running)" "$(item w2 stuck)" "$(item w3 running)" "$(item w4 idle)"
comments "$(cmt w1 'cm:ask pick A or B')" "$(cmt w2 'cm:blocked waiting on CI')" "$(cmt w3 'cm:state ok')" "$(cmt w4 'cm:ask idle one')"
out1
has "a running lane with cm:ask: a NEEDS row" "$OUT" "NEEDS w1 local cm:ask"
has "a stuck lane with cm:blocked: a NEEDS row" "$OUT" "NEEDS w2 local cm:blocked"
lacks "a lane with no marker: no NEEDS row" "$OUT" "NEEDS w3"
lacks "an idle lane is in IDLE, not NEEDS" "$OUT" "NEEDS w4"
has "the idle lane with the ask is an ask outcome" "$(row w4)" " ask "
lacks "no NEEDS row prints the comment text" "$OUT" "pick A or B"
has "the count line counts needs" "$OUT" "2 needs"
comments

# 6b. host and ledger-row matching (Opus review of #7164) --------------------------------------------------------------------------------
ME="$(hostname -s 2>/dev/null || hostname)"; ME="${ME%%.*}"
ledger "$(jq -cn --arg me "$ME" '{workers: {"wd": {host: "box-self", path: "/w/wd", state: "running"}, "wr": {path: "/w/wr", state: "gone"}, "wl": {path: "/w/wl", state: "running"}}, hosts: {"box-self": {hostname: $me}}, queue: {items: []}}')"
classify "$(item wd done-merged MERGED)" "$(item wr done-merged MERGED)" "$(jq -cn '{host: "box-a", name: "wl", path: "/w/wl", class: "done-merged", pr: {number: 1, state: "MERGED"}}')" "$(item up untracked-lane)" "$(item dso done-selfreported OPEN)" "$(jq -cn '{host: "local", path: "/w/noname", class: "idle"}')"
comments; : > "$W"; out1
has "a ledger host that names this machine matches classify's local: reap, not adopt" "$(row wd)" " reap "
has "a dead (gone) ledger row is no ledger row: adopt" "$(row wr)" " adopt "
has "a local ledger row never matches a worktree of another host at the same path: adopt" "$(row wl)" " adopt "
has "an untracked-lane checkout is swept: ask" "$(row up)" " ask "
has "a done-selfreported lane whose PR is still open: nudge, not reap" "$(row dso)" " nudge "
has "a classify item with no name is named by its path" "$(row noname)" " ask "
printf 'IDLE-WITH-WORK w-foo box-self agent=claude quiet=90m limit=60m queued=1\nNO-AGENT lead-z local queued=1\n' > "$W"
classify "$(item w-foo running)"; ledger "$(jq -cn --arg me "$ME" '{workers: {"w-foo": {host: "box-self", path: "/w/w-foo", state: "running", standing: true}}, hosts: {"box-self": {hostname: $me}}, queue: {items: []}}')"; out1
has "a wake flag on a host that names this machine matches the local classify item: nudge" "$(row w-foo)" " IDLE-WITH-WORK nudge "
has "a wake flag no classify row claims is still an IDLE row (never dropped)" "$(row lead-z)" " NO-AGENT nudge "
has "and says there is no classify row for it" "$(row lead-z)" "no classify row for it"
: > "$W"; ledger '{}'; classify; out1
check "a valid empty ledger {} is complete, not CHECK INCOMPLETE" "$RC" "0"
: > "$W"; ledger "$EMPTY"; comments

# 7. unread input is CHECK INCOMPLETE, never clean ----------------------------------------------------------------------------
classify "$(item w1 idle)"
SAVE="$C"; C="$ROOT/missing.json"; out1; C="$SAVE"
check "a missing classify file: exit 3" "$RC" "3"
has "and it says CHECK INCOMPLETE with the reason" "$OUT" "CHECK INCOMPLETE: classify unreadable"
echo '{"items": 5}' > "$ROOT/bad-c.json"; SAVE="$C"; C="$ROOT/bad-c.json"; out1; C="$SAVE"
check "a classify whose items is not a list: exit 3" "$RC" "3"
SAVE="$D"; D="$ROOT/missing.json"; out1; D="$SAVE"
check "a missing discover file: exit 3" "$RC" "3"
has "and names discover" "$OUT" "discover unreadable"
echo '[1]' > "$ROOT/bad-l.json"; SAVE="$L"; L="$ROOT/bad-l.json"; out1; L="$SAVE"
check "a ledger that is not an object: exit 3" "$RC" "3"
has "and names the ledger" "$OUT" "ledger unreadable"
SAVE="$W"; W="$ROOT/none.txt"; out1; W="$SAVE"
check "a wake file that cannot be read: exit 3" "$RC" "3"
printf 'UNREAD box-x: ok is not true\n' > "$W"; out1
check "an UNREAD host line from the wake check: exit 3, its lanes are not judged clean" "$RC" "3"
has "and the reason is quoted" "$OUT" "wake check: UNREAD box-x: ok is not true"
# #457: a wake line cut inside a UTF-8 character (lane-wake-check.sh cuts an error text with head -c) must not swallow the line after it.
# bash read in a UTF-8 locale takes the line break for part of the character: the next line is joined to the cut one. Cut after 1 and 2 bytes.
UTF8=""; for l in C.UTF-8 C.utf8 en_US.UTF-8 en_US.utf8; do if LC_ALL=$l locale charmap 2>/dev/null | grep -qx 'UTF-8'; then UTF8="$l"; break; fi; done
if [ -z "$UTF8" ]; then bad "a wake line cut inside a character does not swallow the next line" "no UTF-8 locale on this machine: the case could not run"
else
  for cut in 1 2; do
    ledger '{"workers":{"lead-w":{"standing":true,"path":"/w/lead-w"}},"queue":{"items":[]}}'; classify "$(item lead-w running)"; comments
    { printf 'UNREAD box-b: terminal list not read '; printf '\xe2\x82\xac' | head -c "$cut"; printf '\nUNREAD box-c: second host\nIDLE-WITH-WORK lead-w local agent=claude quiet=90m limit=60m queued=2\n'; } > "$W"
    OUT="$(LC_ALL="$UTF8" run)"; RC=$?
    has "a wake line cut after $cut byte(s) ($UTF8): the flag line after it is still printed" "$(printf '%s\n' "$OUT" | grep -E '^IDLE lead-w ' | head -1)" " nudge "
    has "a wake line cut after $cut byte(s) ($UTF8): the next UNREAD line is still carried" "$OUT" "wake check: UNREAD box-c: second host"
    check "a wake line cut after $cut byte(s) ($UTF8): exit 3" "$RC" "3"
  done
fi
# a last wake line with no line break (a wake file cut by a full disk): read fails on it, the host must still count as not read
ledger "$EMPTY"; classify; comments
printf 'UNREAD box-x: ok is not true' > "$W"; out1
check "a last UNREAD line without a line break: exit 3" "$RC" "3"
has "a last UNREAD line without a line break: it is carried" "$OUT" "wake check: UNREAD box-x: ok is not true"
: > "$W"
: > "$W"; out1
check "the control: complete input exits 0" "$RC" "0"

# 8. text safety ------------------------------------------------------------------------------------------------------------------
classify "$(jq -cn --arg n "$(printf 'bad\033[31mname')" '{host: "local", name: $n, path: "/w/bad", class: "idle"}')"
out1
check "an escape character in a lane name never reaches the output" "$(printf '%s' "$OUT" | LC_ALL=C grep -c "$(printf '\033')")" "0"
ledger "$EMPTY"

# 9. usage and read-only ----------------------------------------------------------------------------------------------------------
bash "$S" --nope >/dev/null 2>&1; check "usage: an unknown flag exits 2" "$?" "2"
bash "$S" --ledger >/dev/null 2>&1; check "usage: --ledger without a path exits 2" "$?" "2"
check "no fleet CLI call was made" "$(wc -l < "$STUB_LOG" | tr -d ' ')" "0"
ledger '{"workers":{"w":{"path":"/w/w"}},"queue":{"items":[]}}'; classify "$(item w idle OPEN)"; SUM="$(cksum < "$L")"; run >/dev/null
check "the ledger is never written" "$(cksum < "$L")" "$SUM"

# 10. the real lane-wake-check.sh through the fleet stub (no --wake) -----------------------------------------------------------
cat > "$ROOT/bin/plugly" <<'E'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$STUB_LOG"
case "$*" in
  "terminal list"*) printf '{"ok": true, "result": {"truncated": false, "terminals": [{"handle": "t1", "worktreePath": "/w/lead-r", "agentIdentity": "claude", "lastOutputAt": 1000}]}}\n' ;;
  *) echo "stub: unexpected: $*" >&2; exit 9 ;;
esac
E
chmod +x "$ROOT/bin/plugly"; cp "$ROOT/bin/plugly" "$ROOT/bin/orca"
ledger '{"workers":{"lead-r":{"standing":true,"path":"/w/lead-r","state":"running","host":"local"}},"queue":{"items":[{"id":"q1","issue":9,"lane":"lead-r","state":"queued"}]}}'
classify "$(item lead-r running)"
OUT="$(bash "$S" --classify "$C" --discover "$D" --ledger "$L" 2>"$ROOT/err")"; RC=$?
has "without --wake the sweep runs lane-wake-check: an old terminal with work queued is nudged" "$(row lead-r)" " nudge " 
check "and the run is complete (exit 0)" "$RC" "0"
printf '#!/usr/bin/env bash\necho "{\\"ok\\": false}"\n' > "$ROOT/bin/plugly"; cp "$ROOT/bin/plugly" "$ROOT/bin/orca"
OUT="$(bash "$S" --classify "$C" --discover "$D" --ledger "$L" 2>"$ROOT/err")"; RC=$?
check "a host whose terminal list is not ok: CHECK INCOMPLETE, exit 3" "$RC" "3"
has "and the UNREAD line is carried" "$OUT" "wake check: UNREAD"
: > "$STUB_LOG"
for b in plugly orca; do printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$*" >> "$STUB_LOG"\necho "stub: no call expected" >&2; exit 9\n' > "$ROOT/bin/$b"; chmod +x "$ROOT/bin/$b"; done

# 11. mutants on a scratch copy: each broken rule must fail a case ----------------------------------------------------------------
mkdir -p "$ROOT/mut/scripts"; cp "$SKILL"/scripts/*.sh "$SKILL"/scripts/*.jq "$ROOT/mut/scripts/" 2>/dev/null
M="$ROOT/mut/scripts/lane-sweep.sh"
mutant() { # <label> <perl substitution> <setup fn> <shell test that the GOOD script passes>
  cp "$S" "$M"; perl -0pi -e "$2" "$M"
  if cmp -s "$S" "$M"; then bad "mutant $1" "the edit changed nothing"; return; fi
  "$3"; SW="$M" out1
  if eval "$4"; then bad "mutant $1" "the mutated script still gave the right answer"; else ok "mutant $1 is caught"; fi
}
m_reap() { ledger '{"workers":{"w-done":{"path":"/w/w-done"}},"queue":{"items":[]}}'; classify "$(item w-done done-merged MERGED)"; comments; : > "$W"; }
mutant "reap becomes nudge" 's/o: "reap", r: "single-task, PR done/o: "nudge", r: "single-task, PR done/' m_reap '[[ "$(row w-done)" == *" reap "* ]]'
m_adopt() { ledger "$EMPTY"; classify "$(item w-gone done-merged MERGED)"; comments; : > "$W"; }
mutant "a lane with no ledger row is reaped without adopting" 's/if \$wr == null then \{o: "adopt"/if false then {o: "adopt"/' m_adopt '[[ "$(row w-gone)" == *" adopt "* ]]'
m_keep() { ledger "$EMPTY"; classify "$(item a idle OPEN)"; comments "$(cmt a 'cm:keep until Monday')"; : > "$W"; }
mutant "cm:keep no longer wins" 's/elif \(\$sg \| seg\("\^cm:keep\(\\\\s\|:\|\$\)"\)\) then "cm:keep"/elif false then "cm:keep"/' m_keep '[[ "$(row a)" == *" keep "* ]]'
m_ask() { ledger "$EMPTY"; classify "$(item c done-merged MERGED)"; comments "$(cmt c 'cm:blocked need a decision')"; : > "$W"; }
mutant "an open ask no longer stops a reap" 's/elif \(\$sg \| seg\("\^cm:\(ask\|blocked\|needs\)\(\\\\s\|:\|\$\)"\)\) then \{o: "ask"/elif false then {o: "ask"/' m_ask '[[ "$(row c)" == *" ask "* ]]'
m_flag() { ledger '{"workers":{"lead-w":{"standing":true,"path":"/w/lead-w"}},"queue":{"items":[]}}'; classify "$(item lead-w running)"; comments; printf 'IDLE-WITH-WORK lead-w local agent=claude quiet=90m limit=60m queued=2\n' > "$W"; }
mutant "the wake check flag is ignored" 's/\(\$idleclass or \(\$flag != null\)\)/($idleclass)/' m_flag '[[ "$(row lead-w)" == *" nudge "* ]]'
m_exit() { ledger "$EMPTY"; classify; comments; : > "$W"; C="$ROOT/missing.json"; }
mutant "incomplete input exits 0" 's/\[ "\$\{#INC\[@\]\}" -eq 0 \] \|\| exit 3/true/' m_exit '[ "$RC" = 3 ]'
C="$ROOT/c.json"
m_host() { ledger "$(jq -cn --arg me "$ME" '{workers: {"wd": {host: "box-self", path: "/w/wd", state: "running"}}, hosts: {"box-self": {hostname: $me}}, queue: {items: []}}')"; classify "$(item wd done-merged MERGED)"; comments; : > "$W"; }
mutant "host matching without the this-machine rule" 's/select\(\(\.value\.host \| canon\) == \(\$i\.host \| canon\)\)/select(.value.host == $i.host)/' m_host '[[ "$(row wd)" == *" reap "* ]]'
m_dead() { ledger '{"workers":{"wr":{"path":"/w/wr","state":"gone"}},"queue":{"items":[]}}'; classify "$(item wr done-merged MERGED)"; comments; : > "$W"; }
mutant "a dead ledger row counts as a row" 's/\| select\(\(\.value\.state \| cm_state_dead\) \| not\)//' m_dead '[[ "$(row wr)" == *" adopt "* ]]'
m_orph() { ledger "$EMPTY"; classify; comments; printf 'NO-AGENT lead-z local queued=1\n' > "$W"; }
mutant "a wake flag with no classify row is dropped" 's/\| \(\$idle0 \+ \$orph\) as \$idle/| $idle0 as $idle/' m_orph '[[ "$(row lead-z)" == *" nudge "* ]]'
m_untr() { ledger "$EMPTY"; classify "$(item up untracked-lane)"; comments; : > "$W"; }
mutant "untracked-lane is not swept" 's/"orphan-git-only", "untracked-lane"\)\) as \$idleclass/"orphan-git-only")) as $idleclass/' m_untr '[[ "$(row up)" == *" ask "* ]]'
m_needs() { ledger "$EMPTY"; classify "$(item w1 running)"; comments "$(cmt w1 'cm:ask pick A or B')"; : > "$W"; }
mutant "NEEDS rows are dropped" 's/\(\$needs \| sort_by\(\.host, \.n\)\[\] \| "NEEDS/(empty | "NEEDS/' m_needs '[[ "$OUT" == *"NEEDS w1"* ]]'
m_spawn() { ledger '{"workers":{},"queue":{"items":[{"id":"q-o","issue":1,"lane":"x","state":"queued","addedAt":"2026-12-01T00:00:00Z"},{"id":"q-p0","issue":3,"lane":"y","state":"granted","priority":"P0","addedAt":"2026-12-15T00:00:00Z"}]}}'; classify; comments; : > "$W"; }
mutant "SPAWN order ignores priority" 's/\(if \(\.priority \| S\) == "P0" then 0 elif \(\.priority \| S\) == "urgent" then 1 else 2 end\)/0/' m_spawn '[[ "$(printf "%s\n" "$OUT" | grep "^SPAWN" | head -1)" == *"q-p0"* ]]'
rm -f -- "${M:?}"

echo "passed=$PASS failed=$FAIL"
[ "$FAIL" = 0 ]

#!/usr/bin/env bash
# cm-test: rm-cleanup (its EXIT trap rm -rf-s its own mktemp dir; CM_TEST_KEEP_TMP=1 keeps it)
# shellcheck disable=SC2016,SC2015,SC2034  # check bodies and jq programs are single-quoted on purpose; ok/bad pairs are if-then-else
# auto-reap.sh (test): the tick removes finished lanes, hermetic. Fakes only, never a live host: a teardown stand-in that
# logs every call and answers from scenario files, a fleet CLI stub, an ssh stub. The lanes
# are real linked git worktrees. (test/auto-reap-real.sh runs the same script against the REAL teardown.sh.) One block per finding:
#   merged lanes: dry run by default, teardown dry run then --apply, no override flag; every never-removed refusal is ONE named row
#   P1-7 only a verified MERGED PR is removed here
#   P1-3/P1-B adopt only with every fact known, unowned, real path     P1-4 close a session only when it is the only refusal, one exact terminal
#   P1-5/P1-C an idle check that fails closed (shells, agents, questions, Plugly status, the very handle)   P1-D the removal re-checks
#   P1-6 stale or partial inputs, the comment re-read before each close and removal    P1-9 the lock (flock only)
#   P2: one deadline, one worker per machine (two names, one remote), repeats, blocker in the ledger, --ledger; lead-done, duplicates as
#   blocked rows only, /cm-status verdicts, main checkouts, Plugly down is a blocker, mutants
#
#   scripts/test/auto-reap.sh     # exit 0 when every case passes
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
SKILL="$(cd "$HERE/../.." && pwd)"
ROOT="$(mktemp -d "${TMPDIR:-/tmp}/cm-auto-reap-test.XXXXXX")" || { echo "cannot create a temp dir" >&2; exit 1; }
[ -n "$ROOT" ] && [ -d "$ROOT" ] || { echo "temp dir missing" >&2; exit 1; }
trap '[ "${CM_TEST_KEEP_TMP:-}" = 1 ] && echo "cm-test: CM_TEST_KEEP_TMP set, kept $ROOT" >&2 || rm -rf -- "${ROOT:?}"' EXIT
for c in jq git; do command -v "$c" >/dev/null 2>&1 || { echo "missing dependency: $c" >&2; exit 1; }; done
PASS=0; FAIL=0
ok()   { PASS=$((PASS + 1)); printf 'PASS %s\n' "$1"; }
bad()  { FAIL=$((FAIL + 1)); printf 'FAIL %s\n' "$1"; [ -n "${2:-}" ] && printf '     %s\n' "$2"; [ -z "${OUT:-}" ] || printf '     out: %s\n' "$(printf '%s' "$OUT" | head -3 | tr '\n' '|')"; [ ! -s "$ROOT/err" ] || printf '     err: %s\n' "$(head -2 "$ROOT/err" | tr '\n' '|')"; }
check() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "got \"$2\" want \"$3\""; fi; }
has()   { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1" "\"$3\" not in: $2" ;; esac; }
lacks() { case "$2" in *"$3"*) bad "$1" "\"$3\" found in: $2" ;; *) ok "$1" ;; esac; }

export CM_HOME="$ROOT/home" HOME="$ROOT/hm" FAKE="$ROOT/fake"; mkdir -p "$CM_HOME" "$HOME" "$FAKE"/{td,term,screen,h2n,comment,status} "$ROOT/bin" "$ROOT/w"
unset CM_LEDGER CM_ORG CM_REPO CM_PATH_MATCH CM_SELF_WORKTREE CM_PROJECT_ID
cfg() { { cat "$HERE/fixtures/config.test.yaml"; printf 'reap:\n  apply: %s\n%s\n' "${APPLY_CFG:-true}" "${1:-  budget_s: 480}"; } > "$ROOT/config.yaml"; }
cfg
export CM_CONFIG="$ROOT/config.yaml" CM_TEST=1 CM_CLI_KIND=plugly PLUGLY_CLI_COMMAND="$ROOT/bin/plugly"
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
export NOW=1797940000 CM_NOW=1797940000

# ---- fakes ----------------------------------------------------------------------------------------------------------
cat > "$ROOT/bin/teardown" <<'E'
#!/usr/bin/env bash
n="${2##*/}"; printf '%s %s\n' "$n" "$*" >> "$FAKE/td.log"
mode=dry; case " $* " in *" --apply "*) mode=apply ;; esac; case " $* " in *" --retire-check "*) mode=retire ;; esac
printf 'start %s\n' "$n" >> "$FAKE/td.order"
printf '%s %s\n' "$mode" "${CM_TIMEOUT_KILL_S:-none}" >> "$FAKE/killgrace.log"
[ ! -r "$FAKE/td/$n.hook" ] || [ "$mode" != dry ] || bash "$FAKE/td/$n.hook"
[ ! -r "$FAKE/td/$n.applyhook" ] || [ "$mode" != apply ] || bash "$FAKE/td/$n.applyhook"
[ ! -r "$FAKE/td/$n.sleep" ] || sleep "$(cat "$FAKE/td/$n.sleep")"
f="$FAKE/td/$n.$mode"
c=$(( $(cat "$FAKE/td/$n.$mode.cnt" 2>/dev/null || echo 0) + 1 )); echo $c > "$FAKE/td/$n.$mode.cnt"
if [ "$c" -ge 2 ] && [ "$mode" = dry ]; then
  [ ! -e "$FAKE/td/$n.commit" ] || git -C "$2" commit -q --allow-empty -m "late" --no-gpg-sign
  [ ! -e "$f.second" ] || f="$f.second"
fi
[ ! -e "$FAKE/closed-$n" ] || [ ! -e "$f.closed" ] || f="$f.closed"
if [ -e "$f.salvage" ]; then case " $* " in *" --salvage "*) f="$f.salvage" ;; esac; fi
printf 'end %s\n' "$n" >> "$FAKE/td.order"
if [ -r "$f" ]; then rc="$(head -1 "$f")"; tail -n +2 "$f"; exit "$rc"; fi
printf '  path           %s\n  repo           AcmeOrg/acme-app\n  pr             #7 MERGED (head abc123def456)\nok\n' "$2"; exit 0
E
cat > "$ROOT/bin/plugly" <<'E'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$FAKE/cli.log"
if [ -e "$FAKE/nolist" ]; then case "$*" in "terminal list"*) echo "no" >&2; exit 1 ;; esac; fi
if [ -e "$FAKE/plugly-down" ]; then case "$*" in "terminal list"*|"terminal close"*|"terminal read"*|"worktree list"*) echo "plugly does not answer" >&2; exit 1 ;; esac; fi
case "$*" in
  "terminal close --worktree path:"*" --dead"*) echo '{"ok":true,"result":{"closedTabIds":["t"]}}' ;;
  "terminal close --worktree path:"*" --all"*) echo '{"ok":true}' ;;
  "terminal list --worktree path:"*) a="$*"; p="${a#*path:}"; p="${p%% *}"; n="${p##*/}"
    if [ -e "$FAKE/closed-$n" ] || [ ! -r "$FAKE/term/$n.json" ]; then echo '{"ok":true,"result":{"terminals":[]}}'; else cat "$FAKE/term/$n.json"; fi ;;
  "terminal list"*) echo '{"ok":true,"result":{"terminals":[]}}' ;;
  "worktree list"*) echo '{"ok":true,"result":{"worktrees":[]}}' ;;
  "worktree ps"*) if [ -e "$FAKE/nops" ]; then echo "no" >&2; exit 1; fi
    if [ -e "$FAKE/psbad" ]; then echo '{"ok":true,"result":{"truncated":false,"worktrees":[{"path":"'"$(cd "$FAKE/../w/w-open" && pwd -P)"'","status":"idle","agents":["x"]}]}}'; exit 0; fi
    for d in "$FAKE"/../w/*; do n="${d##*/}"; st=idle; [ ! -r "$FAKE/status/$n" ] || st="$(cat "$FAKE/status/$n")"; jq -cn --arg p "$(cd "$d" && pwd -P)" --arg s "$st" '{path: $p, status: $s, agents: []}'; done \
      | jq -s --argjson tr "$([ -e "$FAKE/pstrunc" ] && echo true || echo false)" '{ok: true, result: {truncated: $tr, worktrees: .}}' ;;
  "worktree show --worktree path:"*) a="$*"; p="${a#*path:}"; p="${p%% *}"; n="${p##*/}"
    if [ -e "$FAKE/noshow" ]; then echo "no" >&2; exit 1; fi
    if [ -e "$FAKE/badshow" ]; then echo "{not json"; exit 0; fi
    st="idle"; [ ! -r "$FAKE/status/$n" ] || st="$(cat "$FAKE/status/$n")"
    jq -Rs --arg st "$st" '{ok: true, result: {worktree: {comment: ., status: $st, agents: []}}}' < <(cat "$FAKE/comment/$n" 2>/dev/null) ;;
  "terminal read --terminal "*) if [ -e "$FAKE/noread" ]; then echo "no" >&2; exit 1; fi; [ ! -e "$FAKE/readnoterm" ] || trap '' TERM; [ ! -r "$FAKE/readsleep" ] || exec sleep "$(cat "$FAKE/readsleep")"; jq -Rs '{ok: true, result: {terminal: {handle: "x", source: "screen", tail: (split("\n") | map(select(length > 0)))}}}' < "$FAKE/screen/$4" ;;
  "terminal close --terminal "*) printf 'close %s\n' "${CM_TIMEOUT_KILL_S:-none}" >> "$FAKE/killgrace.log"; touch "$FAKE/closed-$(cat "$FAKE/h2n/$4")"; echo '{"ok":true}' ;;
  *) echo "stub: unexpected: $*" >&2; exit 9 ;;
esac
E
# ssh stub: runs the remote command on this machine (the host names are fictional)
printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$*" >> "$FAKE/ssh.log"\nshift 5\nbash -c "$*"\n' > "$ROOT/bin/ssh"
# git stub (in its own folder, put on PATH for the one run that needs it): while RACE_ROW is set, the first "rev-parse --show-toplevel" (the lane's own check, made after the sweep) adds one row to the
# ledger RACE_L, as a second writer would; every call is then passed on to the real git
REALGIT="$(command -v git)"; mkdir -p "$ROOT/racebin"
printf '#!/usr/bin/env bash\nif [ -n "${RACE_ROW:-}" ] && [ "$1" = rev-parse ] && [ "${2:-}" = --show-toplevel ] && [ ! -e "$RACE_MARK" ]; then\n  : > "$RACE_MARK"; jq -c --argjson r "$RACE_ROW" ".workers[\\$r.id] = \\$r.v" "$RACE_L" > "$RACE_MARK.l" && mv "$RACE_MARK.l" "$RACE_L"\nfi\nexec %s "$@"\n' "$REALGIT" > "$ROOT/racebin/git"
chmod +x "$ROOT/racebin/git" "$ROOT/bin/"*
export PATH="$ROOT/bin:$PATH" CM_TEARDOWN="$ROOT/bin/teardown" 
REPO="$ROOT/repo"; git init -q -b main "$REPO"; git -C "$REPO" commit -q --allow-empty -m base

# ---- fixtures ---------------------------------------------------------------------------------------------------------
C="$ROOT/c.json"; D="$ROOT/d.json"; L="$ROOT/l.json"; H="$ROOT/h.json"
AR="$SKILL/scripts/auto-reap.sh"
ME="$(hostname -s 2>/dev/null || hostname)"; ME="${ME%%.*}"
iso() { jq -nr --argjson t "$1" '$t | todate'; }
mkwt() { [ -e "$ROOT/w/$1/.git" ] || git -C "$REPO" worktree add -q --detach "$ROOT/w/$1" >/dev/null 2>&1; }
item() { # name class pr [host] [idleMin] [ownerSource]
  mkwt "$1"
  jq -cn --arg n "$1" --arg c "$2" --arg pr "${3:-}" --arg h "${4:-local}" --argjson idle "${5:-180}" --arg os "${6:-}" --arg p "$ROOT/w/$1" \
    '{host: $h, name: $n, path: $p, class: $c, idleMinutes: $idle} + (if $pr != "" then {pr: {number: 7, state: $pr}} else {} end) + {ownerSource: (if $os != "" then $os else "none" end)}'; }
classify() { jq -cn --arg g "$(iso "${GEN:-$((CM_NOW - 30))}")" '{generatedAt: $g, items: ($ARGS.positional | map(fromjson))}' --args "$@" > "$C"; }
comments() { jq -cn --argjson ms "$(( ${GEN:-$((CM_NOW - 30))} * 1000 ))" --arg me "$ME" '{generatedAtMs: $ms, hosts: [{name: "local", reachable: true, truncated: false}, {name: "box-b", reachable: true, truncated: false}, {name: "box-b-alias", reachable: true, truncated: false}, {name: $me, reachable: true, truncated: false}], worktrees: ($ARGS.positional | map(fromjson))}' --args "$@" > "$D"; }
cmt() { jq -cn --arg n "$1" --arg t "$2" --arg h "${3:-local}" --arg p "$ROOT/w/$1" --argjson par "${4:-null}" '{host: $h, path: $p, comment: $t, parentWorktreeId: $par}'; }
worker() { # id name [json extras]
  jq -cn --arg id "$1" --arg p "$ROOT/w/$2" --argjson x "${3:-{\}}" '{key: $id, value: ({path: $p, host: "local", state: "running", standing: false} + $x)}'; }
ledger() { jq -cn '{workers: ($ARGS.positional | map(fromjson) | from_entries), queue: {items: []}}' --args "$@" > "$L"; }
td_set() { printf '%s\n%s\n' "$3" "$4" > "$FAKE/td/$1.$2"; }
reset() { rm -f -- "$FAKE"/td/* "$FAKE"/term/* "$FAKE"/screen/* "$FAKE"/h2n/* "$FAKE"/status/* "$FAKE"/comment/* "$FAKE"/closed-* "$FAKE"/*.log "$FAKE/td.order" "$FAKE/plugly-down" "$FAKE/noshow" "$FAKE/badshow" "$FAKE/nops" "$FAKE/pstrunc" "$FAKE/psbad" "$FAKE/noread" "$FAKE/nolist" "$CM_HOME/auto-reap-seen.json" "$CM_HOME/auto-reap-last.json"; rm -rf -- "${CM_HOME:?}/auto-reap.lock"; : > "$FAKE/td.log"; : > "$FAKE/cli.log"; : > "$FAKE/td.order"; export CM_NOW=$NOW; unset GEN; classify; comments; ledger; }
run() { # --apply needs a fresh health document: write an empty one as the default unless the case names its own or sets NOHEALTH
  case " $* " in *" --apply "*) case " $* " in *" --health "*) ;; *) [ -n "${NOHEALTH:-}" ] || jq -cn --arg g "$(iso "$((CM_NOW - 30))")" '{generatedAt: $g, sessions: [], hosts: []}' > "$CM_HOME/last-health.json" ;; esac ;; esac
  OUT="$(bash "${AR_RUN:-$AR}" --classify "$C" --discover "$D" --ledger "$L" "$@" 2>"$ROOT/err")"; RC=$?; }
rowof() { printf '%s\n' "$OUT" | grep -E "^$1 $2 " | head -1; }
tdcalls() { grep -c "^$1 " "$FAKE/td.log" | tr -d ' '; }
state_of() { jq -r --arg id "$1" '.workers[$id].state' "$L"; }
sess() { # name handle screen-text [lastOutputAt-ms|null]
  jq -cn --arg h "$2" --argjson t "${4:-$(( (NOW - 3000) * 1000 ))}" '{ok: true, result: {terminals: [{handle: $h, agentIdentity: "claude"} + (if $t == null then {} else {lastOutputAt: $t} end)]}}' > "$FAKE/term/$1.json"
  printf '%s\n' "$3" > "$FAKE/screen/$2"; printf '%s' "$1" > "$FAKE/h2n/$2"
  td_set "$1" dry 3 "REFUSED:
  - terminal $2 runs agent 'claude': pass --close-handle $2 to close it"
  printf '0\n'"  path           x\n  repo           AcmeOrg/acme-app\n"'  pr             #7 MERGED (head abc)\nok\n' > "$FAKE/td/$1.dry.closed"; }
EMPTY_PROMPT=$'│ >  │'
mkhealth() { jq -cn --arg g "$(iso "${HGEN:-$((CM_NOW - 30))}")" '{generatedAt: $g, sessions: ($ARGS.positional | map(fromjson)), hosts: []}' --args "$@" > "$H"; }

# =====================================================================================================================
# merged lanes: dry run by default, then teardown dry run + --apply, no override flag
reset; classify "$(item w-ship done-merged MERGED)"; ledger "$(worker w-ship w-ship)"
run
has "dry run by default: WOULD-REAP" "$(rowof WOULD-REAP w-ship)" "WOULD-REAP w-ship local merged"
check "dry run: teardown ran once, no --apply" "$(grep -c -- '--apply' "$FAKE/td.log" | tr -d ' ')" "0"
check "dry run exits 0" "$RC" "0"
: > "$FAKE/td.log"; run --apply
has "--apply: REAPED" "$(rowof REAPED w-ship)" "removed through teardown.sh"
check "--apply: a teardown dry run, the re-check, then --apply" "$(awk '{ print ($0 ~ /--apply/) ? "apply" : "dry" }' "$FAKE/td.log" | tr '\n' ' ')" "dry dry apply "
check "no override flag is ever passed to teardown" "$(grep -cE -- '--(force-standing|accept-unmerged-beads|beads-unreadable-ok|owner|allow-no-pr)' "$FAKE/td.log" | tr -d ' ')" "0"
for pair in "dirty|dirty tree (3 paths): save with git diff before anything|dirty" "unpushed|unpushed commits (2)|unpushed" \
            "later|2 commit(s) made after the PR head abc123def456 would be lost|unpushed" \
            "beads|beadsEpic x-1 not found in any beads source (ledger): cannot prove done|beads" "beads2|2 open bead(s) under epic x-1: work not done|beads" \
            "followups|open follow-up(s) (a b): finish them|followups" "children|has child worktrees: tear those down first|children" \
            "kids|the worktree is the parent of live child(ren) (c1): tear those down first|children" "openpr|open PR 7: hand it to pr-sweeper instead|open-pr"; do
  IFS='|' read -r nm msg cat <<< "$pair"
  reset; classify "$(item w-$nm done-merged MERGED)"; ledger "$(worker w-$nm w-$nm)"; td_set "w-$nm" dry 3 "REFUSED:
  - $msg"
  run --apply
  has "never removed ($nm): one BLOCKED row named $cat" "$(rowof BLOCKED "w-$nm")" "$cat:"
  check "never removed ($nm): teardown --apply was not called" "$(grep -c -- '--apply' "$FAKE/td.log" | tr -d ' ')" "0"
  check "never removed ($nm): exactly one row for the lane" "$(printf '%s\n' "$OUT" | grep -c " w-$nm ")" "1"
  check "never removed ($nm): the blocker is on the ledger row" "$(jq -r --arg id "w-$nm" '.workers[$id].reapBlocker.category' "$L")" "$cat"
done
reset; classify "$(item w-park done-merged MERGED)" "$(item w-blk done-merged MERGED)"; ledger "$(worker w-park w-park '{"state":"parked"}')" "$(worker w-blk w-blk '{"state":"blocked-on-owner"}')"
run --apply
check "a lane the ledger holds (parked, blocked-on-owner): the sweep keeps it, no row" "$(printf '%s\n' "$OUT" | grep -cE ' w-(park|blk) ')" "0"
check "neither went to teardown" "$(tdcalls w-park)$(tdcalls w-blk)" "00"
reset; classify "$(item w-odd done-merged MERGED)" "$(item w-lead idle MERGED)"; ledger "$(worker w-odd w-odd '{"standing":"yes"}')" "$(worker w-lead w-lead '{"standing":true}')"
run --apply
has "a standing flag that is not false: BLOCKED standing" "$(rowof BLOCKED w-odd)" "standing"
check "a standing lane is held by the sweep and never sent to teardown" "$(tdcalls w-lead)$(tdcalls w-odd)" "00"
# the saved wake check says UNREAD (one ledger row it cannot judge, or a host it could not read): that lane is its own BLOCKED standing row and
# the other lane is still reaped, whether the lines come from the saved file or from --wake
for src in saved flag; do
  reset; classify "$(item w-odd done-merged MERGED)" "$(item w-ok done-merged MERGED)"; ledger "$(worker w-odd w-odd '{"standing":"yes"}')" "$(worker w-ok w-ok)"
  printf 'UNREAD w-odd: standing not boolean\nUNREAD other-host: terminals not read\n' > "$ROOT/wake-unread.txt"
  if [ "$src" = saved ]; then cp "$ROOT/wake-unread.txt" "$CM_HOME/last-wake.txt"; run --apply; : > "$CM_HOME/last-wake.txt"; else run --apply --wake "$ROOT/wake-unread.txt"; fi
  has "wake check UNREAD ($src): the odd row is BLOCKED standing" "$(rowof BLOCKED w-odd)" "standing"
  has "wake check UNREAD ($src): the other lane is still REAPED" "$(rowof REAPED w-ok)" "removed"
  check "wake check UNREAD ($src): only the other lane went to teardown, exit 0" "$(tdcalls w-odd)$(tdcalls w-ok)$RC" "030"
done
# a live ledger row with no path, worktree or worktreePath is a standing lane the sweep cannot match to a folder: nothing is adopted while one
# exists, whatever the wake check says (with the UNREAD line, with none, or with "standing not boolean" printed first for the same row)
for wk in 'UNREAD foo: no path' '' 'UNREAD foo: standing not boolean'; do
  reset; classify "$(item foo done-merged MERGED)"; comments "$(cmt foo 'cm:done x')"
  ledger "$(jq -cn '{key: "foo", value: {host: "local", standing: true, state: "running"}}')"
  printf '%s\n' "$wk" > "$CM_HOME/last-wake.txt"; run --apply; : > "$CM_HOME/last-wake.txt"
  has "row with no path (wake: ${wk:-none}): BLOCKED, never adopted" "$(rowof BLOCKED foo)" "no-ledger-row"
  check "row with no path (wake: ${wk:-none}): nothing adopted, nothing torn down" "$(jq -r '.workers | keys | join(",")' "$L")$(tdcalls foo)" "foo0"
done
# an UNREAD line that names a host holds that host's lanes (one BLOCKED row each, no close, no removal); lanes of hosts that were read go on
for src in saved flag; do
  reset; classify "$(item w-near done-merged MERGED)" "$(item w-far done-merged MERGED box-b)"; comments "$(cmt w-near 'cm:done x')" "$(cmt w-far 'cm:done x' box-b)"
  ledger "$(worker w-near w-near)" "$(worker w-far w-far '{"host":"box-b"}')"
  printf 'UNREAD box-b: terminal list not read\n' > "$ROOT/wake-host.txt"
  if [ "$src" = saved ]; then cp "$ROOT/wake-host.txt" "$CM_HOME/last-wake.txt"; run --apply; : > "$CM_HOME/last-wake.txt"; else run --apply --wake "$ROOT/wake-host.txt"; fi
  has "unread host ($src): its lane is BLOCKED" "$(rowof BLOCKED w-far)" "wake check"
  has "unread host ($src): the lane of a read host is still REAPED" "$(rowof REAPED w-near)" "removed"
  check "unread host ($src): only the read host's lane went to teardown, exit 0" "$(tdcalls w-far)$(tdcalls w-near)$RC" "030"
done
# #457: an UNREAD line that lane-wake-check.sh cut in the middle of a UTF-8 character (head -c 120) must still hold its host. In a UTF-8
# locale GNU grep takes the file for binary and answers "binary file matches" with no line: the host was no longer held and its lanes
# could be removed. The check runs in a UTF-8 locale and the grep it needs is the system's GNU one.
UTF8=""; for l in C.UTF-8 C.utf8 en_US.UTF-8 en_US.utf8; do if LC_ALL=$l locale charmap 2>/dev/null | grep -qx 'UTF-8'; then UTF8="$l"; break; fi; done
if [ -z "$UTF8" ]; then bad "an UNREAD host line cut inside a character still holds its host" "no UTF-8 locale on this machine: the case could not run"
else
  reset; classify "$(item w-near done-merged MERGED)" "$(item w-far done-merged MERGED box-b)"; comments "$(cmt w-near 'cm:done x')" "$(cmt w-far 'cm:done x' box-b)"
  ledger "$(worker w-near w-near)" "$(worker w-far w-far '{"host":"box-b"}')"
  printf 'UNREAD box-b: terminal list not read \xe2\x80 ok is not true\n' > "$CM_HOME/last-wake.txt"
  LC_ALL="$UTF8" run --apply; : > "$CM_HOME/last-wake.txt"
  has "UNREAD line cut inside a UTF-8 character ($UTF8): the host's lane is BLOCKED" "$(rowof BLOCKED w-far)" "wake check"
  has "UNREAD line cut inside a UTF-8 character ($UTF8): the lane of a read host is still REAPED" "$(rowof REAPED w-near)" "removed"
  check "UNREAD line cut inside a UTF-8 character ($UTF8): only the read host's lane went to teardown, exit 0" "$(tdcalls w-far)$(tdcalls w-near)$RC" "030"
    # #457, second finding: bash read in a UTF-8 locale takes the line break after a cut character for part of it and joins the next UNREAD
  # line to the cut one: two UNREAD hosts in a row, the first cut after 1 or 2 bytes, must both be held and nothing of them torn down
  for cut in 1 2; do
    reset; classify "$(item w-near done-merged MERGED)" "$(item w-b1 done-merged MERGED box-b)" "$(item w-b2 done-merged MERGED box-c)"; comments "$(cmt w-near 'cm:done x')" "$(cmt w-b1 'cm:done x' box-b)" "$(cmt w-b2 'cm:done x' box-c)"
    ledger "$(worker w-near w-near)" "$(worker w-b1 w-b1 '{"host":"box-b"}')" "$(worker w-b2 w-b2 '{"host":"box-c"}')"
    { printf 'UNREAD box-b: terminal list not read '; printf '\xe2\x82\xac' | head -c "$cut"; printf '\nUNREAD box-c: terminal list not read\n'; } > "$CM_HOME/last-wake.txt"
    LC_ALL="$UTF8" run --apply; : > "$CM_HOME/last-wake.txt"
    has "two UNREAD hosts, the first cut after $cut byte(s) ($UTF8): the first host's lane is BLOCKED" "$(rowof BLOCKED w-b1)" "wake check"
    has "two UNREAD hosts, the first cut after $cut byte(s) ($UTF8): the second host's lane is BLOCKED" "$(rowof BLOCKED w-b2)" "wake check"
    check "two UNREAD hosts, the first cut after $cut byte(s) ($UTF8): nothing of the two hosts went to teardown, the read host's lane did, exit 0" "$(tdcalls w-b1)$(tdcalls w-b2)$(tdcalls w-near)$RC" "0030"
  done
# the two parts of the saved wake check must add up to its lines: a filter that drops a line and still says success is CHECK INCOMPLETE
  mkdir -p "$ROOT/dropbin"; printf '#!/usr/bin/env bash\ncase " $* " in *" -v "*) ;; *"^UNREAD"*) exit 0 ;; esac\nexec /usr/bin/grep "$@"\n' > "$ROOT/dropbin/grep"; chmod +x "$ROOT/dropbin/grep"
  reset; classify "$(item w-near done-merged MERGED)" "$(item w-far done-merged MERGED box-b)"; comments "$(cmt w-near 'cm:done x')" "$(cmt w-far 'cm:done x' box-b)"
  ledger "$(worker w-near w-near)" "$(worker w-far w-far '{"host":"box-b"}')"
  printf 'UNREAD box-b: terminal list not read\n' > "$CM_HOME/last-wake.txt"
  PATH="$ROOT/dropbin:$PATH" run --apply; : > "$CM_HOME/last-wake.txt"
  has "a wake line lost by the filter: CHECK INCOMPLETE, exit 3" "$OUT$(cat "$ROOT/err")" "CHECK INCOMPLETE"
  check "a wake line lost by the filter: nothing went to teardown, exit 3" "$(tdcalls w-far)$(tdcalls w-near)$RC" "003"
fi
# the dropped lines go to stderr, not stdout (stdout is TSV under --verdicts), and the exit text no longer says nothing was read
reset; classify "$(item w-ok done-merged MERGED)"; ledger "$(worker w-ok w-ok)"; printf 'UNREAD w-odd: standing not boolean\n' > "$CM_HOME/last-wake.txt"
run --apply; : > "$CM_HOME/last-wake.txt"
has "dropped wake lines are named on stderr" "$(cat "$ROOT/err")" "UNREAD w-odd: standing not boolean"
check "dropped wake lines are not on stdout" "$(printf '%s\n' "$OUT" | grep -c 'UNREAD w-odd')" "0"
# gap 1: the no-path check is made again inside the locked write: a row that appears after the first check still stops the adoption
reset; classify "$(item foo done-merged MERGED)"; comments "$(cmt foo 'cm:done x')"; ledger
PATH="$ROOT/racebin:$PATH" RACE_ROW='{"id":"late","v":{"host":"local","standing":true,"state":"running"}}' RACE_L="$L" RACE_MARK="$ROOT/raced-1" run --apply
has "row without a path added after the first check: BLOCKED, not adopted" "$(rowof BLOCKED foo)" "no-ledger-row"
check "row without a path added after the first check: only that row is in the ledger, no teardown" "$(jq -r '.workers | keys | join(",")' "$L")$(tdcalls foo)" "late0"
# gap 2: a path of only slashes is no path, as in lane-wake-check.sh
for pp in / ///; do
  reset; classify "$(item foo done-merged MERGED)"; comments "$(cmt foo 'cm:done x')"
  ledger "$(jq -cn --arg p "$pp" '{key: "slash", value: {host: "local", standing: true, state: "running", path: $p}}')"
  run --apply
  has "row with path $pp: BLOCKED, never adopted" "$(rowof BLOCKED foo)" "no-ledger-row"
  check "row with path $pp: nothing adopted, nothing torn down" "$(jq -r '.workers | keys | join(",")' "$L")$(tdcalls foo)" "slash0"
done
# gap 3: a lead on an unread host is held too: no retire check, no LEAD-DONE, one BLOCKED row
for src in saved flag; do
  reset; classify; ledger "$(worker w-lead-r lead-r '{"standing":true,"beadsEpic":"x-9","host":"box-b"}')"
  td_set lead-r retire 3 "RETIRE REFUSED:
  - standing lane (state running): idle is not done, never torn down."
  printf 'UNREAD box-b: terminal list not read\n' > "$ROOT/wake-host.txt"
  if [ "$src" = saved ]; then cp "$ROOT/wake-host.txt" "$CM_HOME/last-wake.txt"; run --apply; : > "$CM_HOME/last-wake.txt"; else run --apply --wake "$ROOT/wake-host.txt"; fi
  check "lead on an unread host ($src): no LEAD-DONE row" "$(printf '%s\n' "$OUT" | grep -c 'LEAD-DONE')" "0"
  has "lead on an unread host ($src): BLOCKED row" "$(rowof BLOCKED w-lead-r)" "wake check"
  check "lead on an unread host ($src): no retire check was run" "$(tdcalls lead-r)" "0"
done
# gap 4: only the reasons lane-wake-check.sh prints for a ledger row mean a row; a worker whose id is a host name does not hold the host,
# and a reason this script does not know is a host line and holds
reset; classify "$(item w-ok done-merged MERGED)"; ledger "$(worker w-ok w-ok)"
printf 'UNREAD local: standing not boolean\n' > "$CM_HOME/last-wake.txt"; run --apply; : > "$CM_HOME/last-wake.txt"
has "a row whose id is a host name (known row reason): the host's lane is still REAPED" "$(rowof REAPED w-ok)" "removed"
reset; classify "$(item w-ok done-merged MERGED)"; ledger "$(worker w-ok w-ok)"
printf 'UNREAD local: a reason nobody knows\n' > "$CM_HOME/last-wake.txt"; run --apply; : > "$CM_HOME/last-wake.txt"
has "an unknown reason is a host line: the host's lane is BLOCKED" "$(rowof BLOCKED w-ok)" "wake check"
check "an unknown reason: nothing torn down" "$(tdcalls w-ok)" "0"
# the status view (--verdicts) does not call a lane of an unread host "reap now"
reset; classify "$(item w-far done-merged MERGED box-b)"; ledger "$(worker w-far w-far '{"host":"box-b"}')"
printf 'UNREAD box-b: terminal list not read\n' > "$ROOT/wake-host.txt"
V="$(bash "$AR" --verdicts --classify "$C" --discover "$D" --ledger "$L" --wake "$ROOT/wake-host.txt" 2>/dev/null)"
has "--verdicts: a lane of an unread host is keep, not reap now" "$V" "keep: the wake check could not read this host"
# a grep failure (not "no line left") is CHECK INCOMPLETE, exit 3: a directory as the wake file is readable-by-test but cannot be grepped
reset; classify "$(item w-ok done-merged MERGED)"; ledger "$(worker w-ok w-ok)"; mkdir -p "$ROOT/wakedir"
run --apply --wake "$ROOT/wakedir"
check "a wake file that cannot be filtered: exit 3, nothing torn down" "$RC$(tdcalls w-ok)" "30"
reset; classify "$(item w-keep done-merged MERGED)"; ledger "$(worker w-keep w-keep)"; comments "$(cmt w-keep 'cm:keep until Friday')"
run --apply
check "cm:keep: the sweep says keep, teardown is never called" "$(tdcalls w-keep)" "0"
# P1-7: only a verified MERGED PR is removed
reset; classify "$(item w-closed done-selfreported CLOSED)" "$(item w-nopr done-selfreported)" "$(item w-unk done-selfreported UNKNOWN)"; ledger "$(worker w-closed w-closed)" "$(worker w-nopr w-nopr)" "$(worker w-unk w-unk)"
comments "$(cmt w-nopr 'cm:done reports written')"
run --apply
for n in w-closed w-nopr w-unk; do has "no merged PR ($n): a BLOCKED row, not removed" "$(rowof BLOCKED $n)" "no merged PR"; done
check "closed, no and unknown PR: teardown never called" "$(tdcalls w-closed)$(tdcalls w-nopr)$(tdcalls w-unk)" "000"
reset; classify "$(item w-liar done-merged MERGED)"; ledger "$(worker w-liar w-liar)"; td_set w-liar dry 0 "  pr             #7 CLOSED (unmerged: branch kept)
ok"
run --apply
has "classify says MERGED but the teardown dry run does not: BLOCKED, not removed" "$(rowof BLOCKED w-liar)" "does not report a merged PR"
check "and --apply never ran" "$(grep -c -- '--apply' "$FAKE/td.log" | tr -d ' ')" "0"

# main checkouts and plain folders are never removable
reset; mkdir -p "$ROOT/plain"
classify "$(jq -cn --arg p "$REPO" '{host: "local", name: "repo-main", path: $p, class: "done-merged", idleMinutes: 100, pr: {number: 1, state: "MERGED"}}')" \
  "$(jq -cn --arg p "$ROOT/plain" '{host: "local", name: "plain-dir", path: $p, class: "done-merged", idleMinutes: 100, pr: {number: 1, state: "MERGED"}}')"
ledger "$(jq -cn --arg p "$REPO" '{key: "w-main", value: {path: $p, standing: false, state: "done"}}')"
run --apply
has "a main checkout, even with a ledger row and a merged PR: BLOCKED main-checkout" "$(rowof BLOCKED repo-main)" "main-checkout"
has "a folder that is not a git worktree: BLOCKED main-checkout" "$(rowof BLOCKED plain-dir)" "main-checkout"
check "neither is sent to teardown" "$(wc -l < "$FAKE/td.log" | tr -d ' ')" "0"
check "neither is adopted: no new ledger row" "$(jq -r '.workers | length' "$L")" "1"

# =====================================================================================================================
# P1-3: adoption only with every fact known
reset; classify "$(item w-new done-merged MERGED)" "$(item lead-sweeper done-merged MERGED)" "$(item w-idle idle MERGED)"
comments "$(cmt w-new 'cm:done x')"
run
has "dry run: no ledger row, every fact known: WOULD-ADOPT" "$(rowof WOULD-ADOPT w-new)" "standing false"
check "dry run: the ledger is not written" "$(jq -r '.workers | length' "$L")" "0"
run --apply
has "--apply: ADOPTED" "$(rowof ADOPTED w-new)" "as w-w-new, standing false"
check "the adopted row is standing false and adopted true" "$(jq -r '.workers["w-w-new"] | "\(.standing) \(.adopted)"' "$L")" "false true"
has "after adoption the same run reaps it" "$(rowof REAPED w-new)" "removed"
has "a lane-shaped name with no ledger row: BLOCKED, never adopted" "$(rowof BLOCKED lead-sweeper)" "marks a lead"
reset; classify "$(item w-dead done-merged MERGED)" "$(item w-two done-merged MERGED)" "$(item w-kid done-merged MERGED)" "$(item w-epic done-merged MERGED)" "$(item w-alias done-merged MERGED "$ME")"
ledger "$(worker w-dead-old w-dead '{"state":"gone"}')" "$(worker w-alias-old w-alias "{\"host\":\"local\"}")"
comments "$(cmt w-dead 'cm:done x')" "$(cmt w-two 'cm:done x')" "$(cmt w-two 'cm:done x')" "$(cmt w-kid 'cm:done x' local '"par-1"')" "$(cmt w-epic 'cm:done x epic=x-9')" "$(cmt w-alias 'cm:done x' "$ME")"
run --apply
has "a dead ledger row for the path: BLOCKED, not adopted over" "$(rowof BLOCKED w-dead)" "holds a row for this path"
has "two discovery rows: BLOCKED" "$(rowof BLOCKED w-two)" "exactly one fresh discovery row"
has "a known parent: BLOCKED (its lead adopts it)" "$(rowof BLOCKED w-kid)" "parent"
has "a comment naming an epic: BLOCKED" "$(rowof BLOCKED w-epic)" "names an epic"
check "the same path under the machine's other name is the same row: nothing adopted" "$(printf '%s\n' "$OUT" | grep -c '^ADOPTED')" "0"
check "none of the unadoptable lanes went to teardown" "$(tdcalls w-dead)$(tdcalls w-two)$(tdcalls w-kid)$(tdcalls w-epic)" "0000"
reset; classify "$(item lead-x done-merged MERGED)"; ledger "$(jq -cn '{key: "w-lead-x", value: {path: "/elsewhere/lead-x", standing: true, state: "running"}}')"
comments "$(cmt lead-x 'cm:done x')"; BEFORE="$(jq -cS . "$L")"; run --apply
has "a lane-shaped name whose id is taken: BLOCKED, never overwritten" "$OUT" "BLOCKED lead-x"
check "the existing standing row is untouched" "$(jq -cS 'del(.workers[].reapBlocker)' "$L")" "$BEFORE"
reset; classify "$(item w-taken done-merged MERGED)"; ledger "$(jq -cn '{key: "w-w-taken", value: {path: "/elsewhere/other", standing: true, state: "running"}}')"
comments "$(cmt w-taken 'cm:done x')"; BEFORE="$(jq -cS . "$L")"; run --apply
has "an id already in the ledger for another path: BLOCKED, never overwritten" "$(rowof BLOCKED w-taken)" "never overwritten"
check "the other row is untouched" "$(jq -cS . "$L")" "$BEFORE"

# =====================================================================================================================
# P1-4 and P1-5: a session is closed only when it is the only refusal, one exact terminal, and only with positive proof of idle
reset; classify "$(item w-open done-merged MERGED)"; ledger "$(worker w-open w-open)"
sess w-open term_1 $'working on it\n╭────╮\n│ >  │\n╰────╯'
run
has "dry run: WOULD-CLOSE-SESSION with the exact handle and its saved tab" "$(rowof WOULD-CLOSE-SESSION w-open)" "term_1 with its saved tab"
check "dry run: no terminal close was sent" "$(grep -c 'terminal close' "$FAKE/cli.log" | tr -d ' ')" "0"
run --apply
check "the session is closed by exact handle with --tab" "$(grep 'terminal close' "$FAKE/cli.log")" "terminal close --terminal term_1 --tab --json"
check "never terminal close --all for a lane" "$(grep -c -- '--all' "$FAKE/cli.log" | tr -d ' ')" "0"
has "CLOSED-SESSION row" "$(rowof CLOSED-SESSION w-open)" "term_1"
has "then the lane is REAPED" "$(rowof REAPED w-open)" "removed"
check "a lane closed on purpose is recorded asleep" "$(state_of w-open)" "asleep"
reset; classify "$(item w-open done-merged MERGED)"; ledger "$(worker w-open w-open)"; sess w-open term_1 "$EMPTY_PROMPT"
td_set w-open dry 3 "REFUSED:
  - terminal term_1 runs agent 'claude': pass --close-handle term_1 to close it
  - dirty tree (3 paths): save with git diff before anything"
run --apply
has "session AND dirty tree: BLOCKED dirty, the session is left alone" "$(rowof BLOCKED w-open)" "dirty:"
check "session AND dirty tree: no terminal close" "$(grep -c 'terminal close' "$FAKE/cli.log" | tr -d ' ')" "0"
reset; classify "$(item w-open done-merged MERGED)"; ledger "$(worker w-open w-open)"; sess w-open term_1 "$EMPTY_PROMPT"
jq -c '.result.terminals += [{handle: "term_2", agentIdentity: "codex", lastOutputAt: 1}]' "$FAKE/term/w-open.json" > "$FAKE/x" && mv "$FAKE/x" "$FAKE/term/w-open.json"
run --apply
has "two agent terminals: BLOCKED, only one is ever closed" "$(rowof BLOCKED w-open)" "2 agent terminals"
check "two agent terminals: nothing closed" "$(grep -c 'terminal close' "$FAKE/cli.log" | tr -d ' ')" "0"
idle_case() { # name screen lastOutputAt-mode(ok|none) [noread]
  reset; classify "$(item w-open done-merged MERGED)"; ledger "$(worker w-open w-open)"
  if [ "$3" = none ]; then sess w-open term_1 "$2" null; else sess w-open term_1 "$2"; fi
  [ "${4:-}" != noread ] || touch "$FAKE/noread"
  run --apply
  has "idle check ($1): BLOCKED session-busy" "$(rowof BLOCKED w-open)" "session-busy"
  check "idle check ($1): no terminal close" "$(grep -c 'terminal close' "$FAKE/cli.log" | tr -d ' ')" "0"
}
idle_case "working" $'✻ Thinking… (12s · esc to interrupt)\n│ >  │' ok
idle_case "text in the prompt" "│ > half a message │" ok
idle_case "no lastOutputAt" "$EMPTY_PROMPT" none
idle_case "pane unreadable" "$EMPTY_PROMPT" ok noread
idle_case "background task" $'1 background task running\n│ >  │' ok
idle_case "owner question" $'Which option do you want?\n Enter to select · Esc to cancel\n│ >  │' ok
idle_case "1 shell still running" $'1 shell still running\n│ >  │' ok
idle_case "1 local agent" $'1 local agent\n│ >  │' ok
idle_case "Waiting for 1 background agent" $'Waiting for 1 background agent\n│ >  │' ok
idle_case "task row" $'◯ build is running\n│ >  │' ok
idle_case "a plain question to the owner" $'Should I open a PR for this change?\n│ >  │' ok
reset; classify "$(item w-open done-merged MERGED)"; ledger "$(worker w-open w-open)"; sess w-open term_1 "$EMPTY_PROMPT"; printf 'working' > "$FAKE/status/w-open"
run --apply
has "Plugly says the lane is working: BLOCKED session-busy, not closed" "$(rowof BLOCKED w-open)" "working, waiting, permission or blocked"
check "Plugly says working: no terminal close" "$(grep -c 'terminal close' "$FAKE/cli.log" | tr -d ' ')" "0"
idle_case "a question inside the answer, not on its last line" $'Should I delete the branch? Reply yes or no.\nI will wait here.\n│ >  │' ok
# G5: the dry run must name a repo and a path
reset; classify "$(item w-norepo done-merged MERGED)"; ledger "$(worker w-norepo w-norepo)"
printf '0\n  path           \n  repo           \n  pr             #7 MERGED (head abc123def456)\nok\n' > "$FAKE/td/w-norepo.dry"
run --apply
has "an empty repo and path in the dry run: BLOCKED before --apply" "$(rowof BLOCKED w-norepo)" "names no repo or no path"
check "an empty repo and path: --apply never ran" "$(grep -c -- '--apply' "$FAKE/td.log" | tr -d ' ')" "0"
# G6: a lead is never closed or removed here, whatever its state
reset; classify "$(item docs-sweeper done-merged MERGED)"; ledger "$(worker w-docs-sw docs-sweeper)"
run --apply
has "G6 a lead by name (lane-shaped): BLOCKED standing, not removed" "$(rowof BLOCKED docs-sweeper)" "marks a lead"
check "G6 a lead by name: teardown never called" "$(tdcalls docs-sweeper)" "0"
reset; classify "$(item w-ko done-merged MERGED)"; ledger "$(worker w-ko w-ko)"; comments "$(cmt w-ko 'cm:done x | KEEP OPEN: the owner reads this')"
run --apply
has "G6 KEEP OPEN in the lane comment: BLOCKED standing, not removed" "$(rowof BLOCKED w-ko)" "KEEP OPEN"
check "G6 KEEP OPEN in the comment: teardown never called" "$(tdcalls w-ko)" "0"
reset; classify "$(item w-kn done-merged MERGED)"; ledger "$(worker w-kn w-kn '{"note":"keep open until Friday"}')"
run --apply
has "G6 KEEP OPEN in the ledger note: BLOCKED standing, not removed" "$(rowof BLOCKED w-kn)" "KEEP OPEN"
check "G6 KEEP OPEN in the ledger note: teardown never called" "$(tdcalls w-kn)" "0"
reset; classify "$(item w-kl done-merged MERGED)"; ledger "$(worker w-kl w-kl)"; printf 'cm:done x | KEEP OPEN\n' > "$FAKE/comment/w-kl"
run --apply
has "G6 KEEP OPEN appears only in the live comment: not removed" "$(rowof WAIT w-kl)" "KEEP OPEN"
check "G6 KEEP OPEN in the live comment: --apply never ran" "$(grep -c -- '--apply' "$FAKE/td.log" | tr -d ' ')" "0"
reset; classify "$(item w-st done-merged MERGED)"; ledger "$(worker w-st w-st '{"standing":true}')"
run --apply
check "G6 a ledger row with standing true: never sent to teardown" "$(tdcalls w-st)" "0"
for flag in nops pstrunc psbad; do
  reset; classify "$(item w-open done-merged MERGED)"; ledger "$(worker w-open w-open)"; sess w-open term_1 "$EMPTY_PROMPT"; touch "$FAKE/$flag"; run --apply
  has "Plugly status unreadable or truncated ($flag): BLOCKED, never read as quiet" "$(rowof BLOCKED w-open)" "could not be read"
  check "Plugly status $flag: no terminal close" "$(grep -c 'terminal close' "$FAKE/cli.log" | tr -d ' ')" "0"
done
reset; classify "$(item w-open done-merged MERGED)"; ledger "$(worker w-open w-open)"; sess w-open term_1 "$EMPTY_PROMPT"
td_set w-open dry 3 "REFUSED:
  - live agent in worktree: read its pane first"
run --apply
has "teardown says live agent with no terminal named: BLOCKED, not closed" "$(rowof BLOCKED w-open)" "live agent is working"
check "a bare live-agent refusal: no terminal close" "$(grep -c 'terminal close' "$FAKE/cli.log" | tr -d ' ')" "0"
reset; classify "$(item w-open done-merged MERGED)"; ledger "$(worker w-open w-open)"; sess w-open term_1 "$EMPTY_PROMPT"
td_set w-open dry 3 "REFUSED:
  - terminal term_OTHER runs agent 'claude': pass --close-handle term_OTHER to close it"
run --apply
has "the open terminal is not the one teardown refused on: BLOCKED, not closed" "$(rowof BLOCKED w-open)" "not the one teardown refused on"
check "wrong handle: no terminal close" "$(grep -c 'terminal close' "$FAKE/cli.log" | tr -d ' ')" "0"
reset; classify "$(item w-open done-merged MERGED)"; ledger "$(worker w-open w-open)"; sess w-open term_1 "$EMPTY_PROMPT" "$(( (NOW - 5) * 1000 ))"
run --apply
has "output a few seconds ago: BLOCKED session-busy, not closed" "$(rowof BLOCKED w-open)" "session-busy"
reset; classify "$(item w-ign done-merged MERGED)"; ledger "$(worker w-ign w-ign)"
td_set w-ign dry 3 "REFUSED:
  - ignored files would be deleted (2: .env.local .keys/): re-run with --salvage"
printf '0\n'"  path           x\n  repo           AcmeOrg/acme-app\n"'  pr             #7 MERGED (head abc)\nok\n' > "$FAKE/td/w-ign.dry.salvage"
run --apply
check "ignored files: the dry runs are repeated with --salvage" "$(grep -c -- '--salvage' "$FAKE/td.log" | tr -d ' ')" "3"
has "ignored files: REAPED" "$(rowof REAPED w-ign)" "removed"
reset; classify "$(item w-slow done-merged MERGED)"; ledger "$(worker w-slow w-slow)"; sess w-slow term_9 "$EMPTY_PROMPT"; echo 2 > "$FAKE/td/w-slow.sleep"
run --apply --slow-s 1
has "slow host: the session is closed" "$(rowof CLOSED-SESSION w-slow)" "term_9"
has "slow host: the folder is kept (WAIT slow host)" "$(rowof WAIT w-slow)" "slow host"
check "slow host: the lane is recorded asleep" "$(state_of w-slow)" "asleep"
check "slow host: teardown --apply was never called" "$(grep -c -- '--apply' "$FAKE/td.log" | tr -d ' ')" "0"
rm -f -- "$FAKE/td/w-slow.sleep"; run --apply --slow-s 60
has "a later run on a fast host removes the folder" "$(rowof REAPED w-slow)" "removed"

# review: a display name that marks a lead holds the lane, with or without a ledger row; an unproven census blocks adoption
reset; classify "$(item w-dn1 done-merged MERGED)" "$(item w-dn2 done-merged MERGED)"; ledger "$(worker w-dn1 w-dn1)"
comments "$(jq -cn --arg p "$ROOT/w/w-dn1" '{host: "local", path: $p, comment: "cm:done x", displayName: "docs-sweeper", parentWorktreeId: null}')" "$(jq -cn --arg p "$ROOT/w/w-dn2" '{host: "local", path: $p, comment: "cm:done x", displayName: "docs-sweeper", parentWorktreeId: null}')"
run --apply
has "a lead-shaped display name, with a ledger row: BLOCKED standing, not removed" "$(rowof BLOCKED w-dn1)" "marks a lead"
has "a lead-shaped display name, no ledger row: BLOCKED standing, not adopted" "$(rowof BLOCKED w-dn2)" "marks a lead"
check "neither went to teardown nor was adopted" "$(tdcalls w-dn1)$(tdcalls w-dn2)$(jq -r '.workers | length' "$L")" "001"
reset; classify "$(item w-cen done-merged MERGED)" "$(item w-far done-merged MERGED box-b)"; comments "$(cmt w-cen 'cm:done x')" "$(cmt w-far 'cm:done x' box-b)"; ledger
jq '.hosts |= map(if .name == "box-b" then .reachable = false else . end)' "$D" > "$FAKE/x" && mv "$FAKE/x" "$D"; run --apply
has "one host's discovery incomplete: an unowned lane on another host is BLOCKED, not adopted" "$(rowof BLOCKED w-cen)" "ownership cannot be proven"
check "nothing adopted while the census is incomplete" "$(jq -r '.workers | length' "$L")" "0"
reset; classify "$(item w-emp done-merged MERGED local 180 "x")"; sed -i 's/"ownerSource":"x"/"ownerSource":""/' "$C"; comments "$(cmt w-emp 'cm:done x')"; ledger; run --apply
has "an empty ownerSource (ownership not computed): BLOCKED, not adopted" "$(rowof BLOCKED w-emp)" "is claimed"
# =====================================================================================================================
# P1-B: adopt only an UNOWNED lane, and the real path counts (a symlink must not hide a standing row)
reset; classify "$(item w-claim done-merged MERGED local 180 "comment:lead-x")" "$(item w-pre done-merged MERGED local 180 "prefix")"; comments "$(cmt w-claim 'cm:done x')" "$(cmt w-pre 'cm:done x')"; ledger
run --apply
has "a lane claimed by a lead (comment:lead-x): BLOCKED, not adopted" "$(rowof BLOCKED w-claim)" "is claimed"
has "a lane claimed by a prefix: BLOCKED, not adopted" "$(rowof BLOCKED w-pre)" "is claimed"
check "neither was adopted or sent to teardown" "$(jq -r '.workers | length' "$L")$(tdcalls w-claim)$(tdcalls w-pre)" "000"
reset; mkwt w-real; ln -s "$ROOT/w/w-real" "$ROOT/w/w-link"
classify "$(jq -cn --arg p "$ROOT/w/w-link" '{host: "local", name: "w-link", path: $p, class: "done-merged", idleMinutes: 180, ownerSource: "none", pr: {number: 7, state: "MERGED"}}')"
comments "$(jq -cn --arg p "$ROOT/w/w-link" '{host: "local", path: $p, comment: "cm:done x", parentWorktreeId: null}')"
ledger "$(jq -cn --arg p "$ROOT/w/w-real" '{key: "w-lead-real", value: {path: $p, standing: true, state: "running"}}')"
BEFORE="$(jq -cS . "$L")"; run --apply
has "a symlink to a folder that has a standing ledger row: BLOCKED, not adopted" "$(rowof BLOCKED w-link)" "real folder"
check "the standing row is untouched and nothing went to teardown" "$(jq -cS 'del(.workers[].reapBlocker)' "$L")$(wc -l < "$FAKE/td.log" | tr -d ' ')" "${BEFORE}0"
# the ownership check is made again inside the locked write
reset; classify "$(item w-race done-merged MERGED)"; comments "$(cmt w-race 'cm:done x')"; ledger
check "adoption is one locked write that refuses a taken folder (the filter names the path check)" "$(grep -c 'worker id or folder taken' "$AR" | tr -d ' ')" "1"

# =====================================================================================================================
# P1-D: the removal re-checks the repo, PR, path and HEAD of the dry run
reset; classify "$(item w-chg done-merged MERGED)"; ledger "$(worker w-chg w-chg)"
printf '0\n'"  path           x\n  repo           AcmeOrg/acme-app\n"'  pr             #8 MERGED (head 999999999999)\nok\n' > "$FAKE/td/w-chg.dry.second"; printf '0\n'"  path           x\n  repo           AcmeOrg/acme-app\n"'  pr             #7 MERGED (head abc123def456)\nok\n' > "$FAKE/td/w-chg.dry"
run --apply
has "the PR changed between the dry run and the removal: BLOCKED, not removed" "$(rowof BLOCKED w-chg)" "changed between the dry run and the removal"
check "so --apply never ran" "$(grep -c -- '--apply' "$FAKE/td.log" | tr -d ' ')" "0"
reset; classify "$(item w-hd done-merged MERGED)"; ledger "$(worker w-hd w-hd)"; touch "$FAKE/td/w-hd.commit"
run --apply
has "HEAD moved between the dry run and the removal: BLOCKED, not removed" "$(rowof BLOCKED w-hd)" "changed between the dry run and the removal"
check "HEAD moved: --apply never ran" "$(grep -c -- '--apply' "$FAKE/td.log" | tr -d ' ')" "0"
reset; classify "$(item w-ok done-merged MERGED)"; ledger "$(worker w-ok w-ok)"; run --apply
check "an unchanged lane: dry run, re-check, then --apply" "$(awk '{ print ($0 ~ /--apply/) ? "apply" : "dry" }' "$FAKE/td.log" | tr '\n' ' ')" "dry dry apply "

# =====================================================================================================================
# P2-1: a host missing from the discovery, a future time, a stale health document, an unreadable comment: all refuse
reset; classify "$(item w-ghost done-merged MERGED ghost-host)"; ledger "$(worker w-ghost w-ghost '{"host":"ghost-host"}')"; run --apply
has "a host that is not in the discovery hosts: WAIT, not acted on" "$(rowof WAIT w-ghost)" "not in the discovery"
check "and teardown is not called" "$(tdcalls w-ghost)" "0"
reset; ledger "$(worker w-ship w-ship)"; GEN=$((NOW + 3600)); classify "$(item w-ship done-merged MERGED)"; run --apply; unset GEN
check "a classification dated in the future: exit 3, nothing acted" "$RC$(tdcalls w-ship)" "30"
reset; classify; ledger; HGEN=$((NOW - 7200)); mkhealth "$(jq -cn '{name: "a", host: "local", dup: true, live: {sessionId: "s", pid: 1}}')" "$(jq -cn '{name: "b", host: "box-b", dup: true, live: {sessionId: "s", pid: 2}}')"; unset HGEN
run --apply --health "$H"
has "a stale health document is not used, and says so" "$OUT" "health document is not used"
check "so no duplicate row comes from it" "$(printf '%s\n' "$OUT" | grep -c 'dup-tie')" "0"
reset; classify "$(item w-ship done-merged MERGED)"; ledger "$(worker w-ship w-ship)"; touch "$FAKE/badshow"; run --apply
has "a comment answer that does not parse: BLOCKED, not removed (never read as clean)" "$(rowof BLOCKED w-ship)" "re-read"
check "and --apply never ran" "$(grep -c -- '--apply' "$FAKE/td.log" | tr -d ' ')" "0"

# =====================================================================================================================
# P1-6: stale or partial input, and the comment is re-read right before each close and removal
reset; ledger "$(worker w-ship w-ship)"
GEN=$((NOW - 3600)); classify "$(item w-ship done-merged MERGED)"; run --apply; unset GEN
check "classify older than one tick: exit 3, nothing acted" "$RC$(tdcalls w-ship)" "30"
has "and it says why" "$OUT" "CHECK INCOMPLETE: classify or discover is"
classify "$(item w-ship done-merged MERGED)"; GEN=$((NOW - 3600)); comments; run --apply; unset GEN; check "discover older than one tick: exit 3" "$RC" "3"
comments; jq 'del(.generatedAtMs)' "$D" > "$FAKE/x" && mv "$FAKE/x" "$D"; run --apply; check "discover with no generation time: exit 3" "$RC" "3"
comments; jq '.hosts |= map(if .name == "local" then .reachable = false else . end)' "$D" > "$FAKE/x" && mv "$FAKE/x" "$D"; run --apply
has "a host whose discovery was incomplete: its lanes are WAIT, not judged" "$(rowof WAIT w-ship)" "incomplete"
check "and teardown is not called for it" "$(tdcalls w-ship)" "0"
reset; classify "$(item w-ship done-merged MERGED)"; ledger "$(worker w-ship w-ship)"; printf 'cm:waiting-owner asked about the PR\n' > "$FAKE/comment/w-ship"
run --apply
has "the live comment now says waiting-owner: not removed" "$(rowof WAIT w-ship)" "cm:waiting-owner"
check "so --apply never ran" "$(grep -c -- '--apply' "$FAKE/td.log" | tr -d ' ')" "0"
reset; classify "$(item w-ship done-merged MERGED)"; ledger "$(worker w-ship w-ship)"; touch "$FAKE/noshow"; run --apply
has "the live comment cannot be re-read: BLOCKED, not removed" "$(rowof BLOCKED w-ship)" "re-read"
reset; classify "$(item w-open done-merged MERGED)"; ledger "$(worker w-open w-open)"; sess w-open term_1 "$EMPTY_PROMPT"; printf 'cm:ask which one?\n' > "$FAKE/comment/w-open"
run --apply
has "the live comment says ask before a close: WAIT, the session is not closed" "$(rowof WAIT w-open)" "cm:ask"
check "no terminal close" "$(grep -c 'terminal close' "$FAKE/cli.log" | tr -d ' ')" "0"

# =====================================================================================================================
# =====================================================================================================================
# Plugly does not answer: nothing is stopped or closed here, the lane is a named blocker and the folder stays
reset; classify "$(item w-down done-merged MERGED local 90)"; ledger "$(worker w-down w-down)"; touch "$FAKE/plugly-down"
td_set w-down dry 3 "REFUSED:
  - could not list terminals: state unknown"
run --apply
has "Plugly down: BLOCKED session-busy, the folder is kept" "$(rowof BLOCKED w-down)" "Plugly does not answer"
check "Plugly down: nothing signalled, nothing closed, no --apply" "$(test -e "$FAKE/kill.log" && echo sent || echo none)$(grep -c 'terminal close' "$FAKE/cli.log" | tr -d ' ')$(grep -c -- '--apply' "$FAKE/td.log" | tr -d ' ')" "none00"
reset; classify "$(item w-up done-merged MERGED)"; ledger "$(worker w-up w-up)"; sess w-up term_1 "$EMPTY_PROMPT"; touch "$FAKE/nolist"; run --apply
has "the terminal list cannot be read: BLOCKED, nothing closed" "$(rowof BLOCKED w-up)" "could not be read"
check "and no terminal close" "$(grep -c 'terminal close' "$FAKE/cli.log" | tr -d ' ')" "0"

# a lead: ONE LEAD-DONE row when its whole epic is closed, never a retire
reset; classify; ledger "$(worker w-lead-a lead-a '{"standing":true,"beadsEpic":"x-1"}')" "$(worker w-lead-b lead-b '{"standing":true,"beadsEpic":"x-2"}')" "$(worker w-lead-c lead-c '{"standing":true,"beadsEpic":null}')"
td_set lead-a retire 3 "RETIRE REFUSED:
  - standing lane (state running): idle is not done, never torn down."
td_set lead-b retire 3 "RETIRE REFUSED:
  - standing lane (state running): idle is not done, never torn down.
  - 1 open bead(s) under epic x-2: work not done, nudge the lane to continue"
td_set lead-c retire 3 "RETIRE REFUSED:
  - standing lane (state running): idle is not done"
run --apply
check "a lead with every epic item closed: exactly one LEAD-DONE row" "$(printf '%s\n' "$OUT" | grep -c 'LEAD-DONE w-lead-a')" "1"
check "a lead with one open epic item: no LEAD-DONE row" "$(printf '%s\n' "$OUT" | grep -c 'LEAD-DONE w-lead-b')" "0"
check "a lead with no recorded epic: no LEAD-DONE row" "$(printf '%s\n' "$OUT" | grep -c 'LEAD-DONE w-lead-c')" "0"
has "the row says the script never retires a lead" "$OUT" "this script never retires a lead"
check "a lead only ever gets --retire-check, never --apply" "$(grep -c -- '--apply' "$FAKE/td.log" | tr -d ' ')" "0"

# duplicates are a blocked row only: nothing is stopped by this change
reset; classify; ledger
sessrow() { jq -cn --arg n "$1" --arg h "$2" --arg sid "$3" --argjson pid "$4" --arg at "$5" --arg hd "$6" \
  '{name: $n, host: $h, path: ("/w/" + $n), key: $n, dup: true, word: "waiting on you", live: {sessionId: $sid, pid: $pid, handle: $hd, lastTranscriptAt: $at}}'; }
mkhealth "$(sessrow lane-a local sid-1 4000001 2026-12-22T10:00:00Z term_a)" "$(sessrow lane-a-copy box-b sid-1 4000002 2026-12-22T11:00:00Z term_b)"
run --apply --health "$H"
has "two copies of one session: a BLOCKED dup-tie row for the owner" "$OUT" "dup-tie: copies of one session"
check "nothing is signalled and no tab is closed" "$(test -e "$FAKE/kill.log" && echo sent || echo none)$(grep -c 'terminal close' "$FAKE/cli.log" | tr -d ' ')" "none0"
mkhealth "$(sessrow lane-g local sid-1 4000001 2026-12-22T10:00:00Z term_a)" "$(sessrow lane-g-alias "$ME" sid-1 4000001 2026-12-22T11:00:00Z term_a)"
run --apply --health "$H"
check "one process read as local AND under this machine's own name is one session: no row" "$(printf '%s\n' "$OUT" | grep -cE '^BLOCKED')" "0"
# the live ledger lists hosts with no hostname and no ssh target: they must not be grouped into one machine (local read as another host)
jq --arg me "$ME" '.hosts = {"local": {"kind": "local"}, "box-a": {}, "box-b": {}, ($me): {}}' "$L" > "$FAKE/x" && mv "$FAKE/x" "$L"
mkhealth "$(sessrow lane-h local sid-1 4000001 2026-12-22T10:00:00Z term_a)" "$(sessrow lane-h-alias "$ME" sid-1 4000001 2026-12-22T11:00:00Z term_a)"
run --apply --health "$H"
check "ledger hosts with no hostname are not one machine: local and this machine's name stay ONE session, no row" "$(printf '%s\n' "$OUT" | grep -cE '^BLOCKED')" "0"
mkhealth "$(sessrow lane-i box-a sid-2 4000001 2026-12-22T10:00:00Z term_a)" "$(sessrow lane-i-copy box-b sid-2 4000001 2026-12-22T11:00:00Z term_b)"
run --apply --health "$H"
has "same pid number on two different named machines is still two copies (a pid is only unique per machine)" "$OUT" "dup-tie: copies of one session"

# review: the duplicate check comes FIRST. A lane with a second copy of its session is left out whole; missing or old health blocks --apply
reset; classify "$(item w-ship done-merged MERGED)"; ledger "$(worker w-ship w-ship)"
mkhealth "$(sessrow w-ship local sid-9 4000001 2026-12-22T10:00:00Z term_a)" "$(sessrow w-ship-copy box-b sid-9 4000002 2026-12-22T11:00:00Z term_b)"
run --apply --health "$H"
has "a lane with a copy of its session: BLOCKED dup-tie, left out" "$(rowof BLOCKED w-ship)" "dup-tie: copies of one session"
check "and teardown never ran for it (not even a dry run)" "$(tdcalls w-ship)" "0"
check "and nothing was closed or removed (no terminal close, folder kept)" "$(grep -c 'terminal close' "$FAKE/cli.log" 2>/dev/null | tr -d ' ')$([ -d "$ROOT/w/w-ship" ] && echo kept)" "0kept"
check "and the copies are reported once, not twice" "$(printf '%s\n' "$OUT" | grep -c 'dup-tie')" "1"
# #366 item 4: lane-health reports two processes in ONE worktree as a single row with dup: true; that lane is left out too
reset; classify "$(item w-ship done-merged MERGED)"; ledger "$(worker w-ship w-ship)"
mkhealth "$(sessrow w-ship local sid-9 4000001 2026-12-22T10:00:00Z term_a)"
run --apply --health "$H"
has "a lane whose ONE health row has dup: true: BLOCKED dup-tie, left out" "$(rowof BLOCKED w-ship)" "dup-tie"
check "and teardown never ran for it (not even a dry run)" "$(tdcalls w-ship)" "0"
check "and the folder was kept" "$([ -d "$ROOT/w/w-ship" ] && echo kept)" "kept"
mkhealth "$(sessrow w-ship local sid-9 4000001 2026-12-22T10:00:00Z term_a | jq -c '.dup = false')"
run --apply --health "$H"
check "control: the same single row with dup: false is not left out (teardown ran)" "$([ "$(tdcalls w-ship)" -gt 0 ] && echo ran)" "ran"
# a lane whose row is NOT flagged but shares its session id with a flagged row is left out too
reset; classify "$(item w-ship done-merged MERGED)"; ledger "$(worker w-ship w-ship)"
mkhealth "$(sessrow w-ship local sid-9 4000001 2026-12-22T10:00:00Z term_a | jq -c '.dup = false')" "$(sessrow w-other local sid-9 4000002 2026-12-22T11:00:00Z term_b)"
run --apply --health "$H"
has "an unflagged lane row sharing its session id with a dup row: BLOCKED dup-tie, left out" "$(rowof BLOCKED w-ship)" "dup-tie"
check "and teardown never ran for it" "$(tdcalls w-ship)" "0"
reset; classify "$(item w-ship done-merged MERGED)"; ledger "$(worker w-ship w-ship)"
rm -f -- "$CM_HOME/last-health.json"; NOHEALTH=1 run --apply
check "no health document: --apply exits 3 and nothing runs" "$RC$(tdcalls w-ship)" "30"
has "and it says duplicates cannot be ruled out" "$OUT" "duplicate sessions cannot be ruled out"
HGEN=$((NOW - 7200)); mkhealth; unset HGEN; run --apply --health "$H"
check "an old health document: --apply exits 3 and nothing runs" "$RC$(tdcalls w-ship)" "30"
printf '{not json' > "$H"; run --apply --health "$H"
check "an invalid health document: --apply exits 3" "$RC" "3"
check "an invalid health document: nothing ran, nothing closed" "$(tdcalls w-ship)$(grep -c 'terminal close' "$FAKE/cli.log" 2>/dev/null | tr -d ' ')" "00"
printf '{"generatedAt": "%s", "sessions": [1, "x"], "hosts": []}' "$(iso "$((CM_NOW - 30))")" > "$H"; run --apply --health "$H"
check "a session list the duplicate read cannot parse: --apply exits 3, teardown never ran" "$RC$(tdcalls w-ship)" "30"
has "and it says the duplicate read failed" "$OUT" "duplicate read failed"
NOHEALTH=1 run
check "a dry run without a health document still answers (exit 0)" "$RC" "0"

# review (template): a new fleet turns removal on itself
APPLY_CFG=false; cfg; unset APPLY_CFG
reset; classify "$(item w-ship done-merged MERGED)"; ledger "$(worker w-ship w-ship)"
run --apply
has "reap.apply false: --apply from the tick is a dry run" "$OUT" "reap.apply is not true in config"
check "and nothing is removed (no --apply reaches teardown)" "$(grep -c -- '--apply' "$FAKE/td.log" | tr -d ' ')" "0"
has "and the lane is only listed" "$(rowof WOULD-REAP w-ship)" "WOULD-REAP w-ship"
cfg

# review: the pane's LAST prompt line must be empty with only the status bar under it
idle_case "text typed under an empty-looking prompt line" $'│ >  │
please also delete the branch' ok
idle_case "a typed pipe inside the prompt" "│ > a | b │" ok
idle_case "a lone typed pipe after the prompt" "> |" ok
idle_case "a typed pipe line under the prompt" $'│ >  │\n|' ok
idle_case "words in the prompt, status bar under it" $'│ > half a message │
  ? for shortcuts' ok
reset; classify "$(item w-open done-merged MERGED)"; ledger "$(worker w-open w-open)"; sess w-open term_1 $'│ >  │
  ? for shortcuts'
run --apply
has "an empty prompt with only the status bar under it is idle: the session is closed" "$(rowof CLOSED-SESSION w-open)" "CLOSED-SESSION w-open"

# review: the ledger row is read again right before the close and the removal
reset; classify "$(item w-ship done-merged MERGED)"; ledger "$(worker w-ship w-ship)"
printf '%s\n' "jq '.workers[\"w-ship\"].standing = true' \"$L\" > \"$FAKE/x\" && mv \"$FAKE/x\" \"$L\"" > "$FAKE/td/w-ship.hook"
run --apply
has "the ledger row turned standing during the run: BLOCKED, not removed" "$(rowof BLOCKED w-ship)" "read right before the removal"
check "so --apply never ran" "$(grep -c -- '--apply' "$FAKE/td.log" | tr -d ' ')" "0"
reset; classify "$(item w-ship done-merged MERGED)"; ledger "$(worker w-ship w-ship)"
printf '%s\n' "jq '.workers[\"w-ship\"].note = \"KEEP OPEN, the owner reads it\"' \"$L\" > \"$FAKE/x\" && mv \"$FAKE/x\" \"$L\"" > "$FAKE/td/w-ship.hook"
run --apply
has "KEEP OPEN written on the ledger row during the run: not removed" "$(rowof BLOCKED w-ship)" "KEEP OPEN is written on the ledger row"
check "and --apply never ran, the folder is still there" "$(grep -c -- '--apply' "$FAKE/td.log" | tr -d ' ')$([ -d "$ROOT/w/w-ship" ] && echo kept)" "0kept"
reset; classify "$(item w-open done-merged MERGED)"; ledger "$(worker w-open w-open)"; sess w-open term_1 "$EMPTY_PROMPT"
printf '%s\n' "jq '.workers[\"w-open\"].standing = true' \"$L\" > \"$FAKE/x\" && mv \"$FAKE/x\" \"$L\"" > "$FAKE/td/w-open.hook"
run --apply
has "the ledger row turned standing before the session close: BLOCKED" "$(rowof BLOCKED w-open)" "read right before the close"
check "and no terminal is closed" "$(grep -c 'terminal close' "$FAKE/cli.log" | tr -d ' ')" "0"

# =====================================================================================================================
# repeated rows: host + lane, both SPAWN forms, and an unsaved state fails the run
reset; classify "$(item w-pr idle OPEN)"; ledger "$(worker w-pr w-pr)"
printf '{"ranAt": %s, "keys": ["nudge|local|w-pr"]}\n' "$((NOW - 1200))" > "$CM_HOME/auto-reap-seen.json"
run --apply
check "a nudge row repeated with no action: exit 5" "$RC" "5"
has "and a BLOCKED repeat row names it" "$(rowof BLOCKED w-pr)" "repeat:"
ledger "$(worker w-pr w-pr "{\"statusAt\":\"$(iso $((NOW - 60)))\"}")"
printf '{"ranAt": %s, "keys": ["nudge|local|w-pr"]}\n' "$((NOW - 1200))" > "$CM_HOME/auto-reap-seen.json"
run --apply
check "the same row after the tick touched the lane (statusAt newer): exit 0" "$RC" "0"
ledger "$(worker w-pr w-pr "{\"host\":\"box-b\",\"statusAt\":\"$(iso $((NOW - 60)))\"}")"
printf '{"ranAt": %s, "keys": ["nudge|local|w-pr"]}\n' "$((NOW - 1200))" > "$CM_HOME/auto-reap-seen.json"
run --apply
check "a lane of the same name on ANOTHER host does not count as the action: exit 5" "$RC" "5"
reset; classify "$(item w-pr idle OPEN)"; ledger "$(worker w-pr w-pr)"; run --apply
check "the first run that sees a row never fails" "$RC" "0"
check "an applied run records the keys" "$(jq -r '.keys | join(",")' "$CM_HOME/auto-reap-seen.json")" "nudge|local|w-pr"
run --apply; check "the second applied run with no action: exit 5" "$RC" "5"
rm -f -- "$CM_HOME/auto-reap-seen.json"; run; run
check "dry runs never write the state and never fail" "$(test -e "$CM_HOME/auto-reap-seen.json" && echo wrote || echo none)$RC" "none0"
reset; classify; ledger; jq '.queue.items = [{"id":"q-1","lane":"x","state":"granted","issue":3}]' "$L" > "$ROOT/x" && mv "$ROOT/x" "$L"
run --apply; run --apply
check "a SPAWN row (queue item) repeated with no action: exit 5" "$RC" "5"
jq '.queue.items[0].statusAt = "'"$(iso $((NOW + 5)))"'"' "$L" > "$ROOT/x" && mv "$ROOT/x" "$L"; CM_NOW=$((NOW + 10)) run --apply
check "a SPAWN row whose queue item was touched since: exit 0" "$RC" "0"
reset; classify; ledger; jq '.lanes = {"lead-z": {"queue": ["a","b"]}}' "$L" > "$ROOT/x" && mv "$ROOT/x" "$L"
run --apply; run --apply
check "a SPAWN row of the lanes.<lane>.queue form repeated with no action: exit 5" "$RC" "5"
# #366 item 6: a statusAt on lanes.<lane> counts as progress only when it is newer than the previous run, like the queue-item branch
jq '.lanes["lead-z"].statusAt = "'"$(iso $((NOW - 600)))"'"' "$L" > "$ROOT/x" && mv "$ROOT/x" "$L"; CM_NOW=$((NOW + 10)) run --apply
check "a SPAWN row of the lanes.<lane>.queue form whose lane statusAt is OLDER than the previous run: exit 5 (no progress)" "$RC" "5"
jq '.lanes["lead-z"].statusAt = "'"$(iso $((NOW + 15)))"'"' "$L" > "$ROOT/x" && mv "$ROOT/x" "$L"; CM_NOW=$((NOW + 20)) run --apply
check "a SPAWN row of the lanes.<lane>.queue form whose lane statusAt is newer than the previous run: exit 0" "$RC" "0"
jq '.lanes["lead-z"].statusAt = "'"$(iso $((NOW + 100000)))"'"' "$L" > "$ROOT/x" && mv "$ROOT/x" "$L"; CM_NOW=$((NOW + 30)) run --apply
check "...but a statusAt far in the future (over a minute past now) is no progress: exit 5" "$RC" "5"
reset; classify "$(item w-pr idle OPEN)"; ledger "$(worker w-pr w-pr "{\"statusAt\":\"$(iso $((NOW + 100000)))\"}")"
printf '{"ranAt": %s, "keys": ["nudge|local|w-pr"]}\n' "$((NOW - 1200))" > "$CM_HOME/auto-reap-seen.json"
run --apply
check "a nudge row whose lane statusAt is far in the future is no progress: exit 5" "$RC" "5"
rm -f -- "$CM_HOME/auto-reap-seen.json"; mkdir "$CM_HOME/auto-reap-seen.json.new"
run --apply
check "the repeat state cannot be saved: the run fails" "$([ "$RC" != 0 ] && echo failed)" "failed"
has "and says so" "$OUT" "repeat state could not be saved"
rmdir "$CM_HOME/auto-reap-seen.json.new"

# =====================================================================================================================
# /cm-status shows idle time and a reap verdict
reset; classify "$(item w-ship done-merged MERGED local 195)" "$(item lead-a standing-idle "" local 20)" "$(item w-hold done-merged MERGED local 30)" "$(item w-nopr done-selfreported "" local 600)"
ledger "$(worker w-ship w-ship)" "$(worker w-hold w-hold)" "$(worker w-lead-a lead-a '{"standing":true}')" "$(worker w-nopr w-nopr)"
cat > "$FAKE/h.json" <<E
{"sessions": [
 {"key":"w-ship","name":"w-ship","host":"local","mark":"○","word":"idle","isLead":false,"parent":null,"meaning":null,"task":"done","live":{"lastTranscriptAt":"2026-12-22T00:00:00Z"}},
 {"key":"w-hold","name":"w-hold","host":"local","mark":"○","word":"idle","isLead":false,"parent":null,"meaning":null,"task":"done","live":{}},
 {"key":"lead-a","name":"lead-a","host":"local","mark":"○","word":"idle","isLead":true,"parent":null,"meaning":null,"task":"waiting","live":{}}],
 "hosts": [{"host":"local","ok":true}], "hostEvents": []}
E
td_set w-hold dry 3 "REFUSED:
  - 2 open bead(s) under epic x-9: work not done"
comments "$(cmt w-nopr 'cm:done x')"
run --apply >/dev/null
V="$(bash "$AR" --verdicts --classify "$C" --discover "$D" --ledger "$L")"
has "verdicts: a merged idle lane is reap now with its idle time" "$V" "w-ship	idle 3h15m · reap now"
has "verdicts: a standing lane is keep with the reason" "$V" "lead-a	idle 20m · keep: standing lane"
has "verdicts: a lane the last run blocked is keep with the named blocker" "$V" "w-hold	idle 30m · keep: blocked: beads:"
has "verdicts: a lane with no merged PR is keep" "$V" "w-nopr	idle 10h0m · keep:"
cp "$C" "$CM_HOME/last-classify.json"; cp "$D" "$CM_HOME/last-discover.json"; cp "$L" "$CM_HOME/ledger.json"
S="$(bash "$SKILL/scripts/cm-status.sh" --from "$FAKE/h.json" 2>&1)"
rm -f -- "$CM_HOME/last-classify.json" "$CM_HOME/last-discover.json" "$CM_HOME/ledger.json"
has "cm-status shows the idle time and reap now" "$S" "idle 3h15m · reap now"
has "cm-status shows keep: standing lane" "$S" "keep: standing lane"
has "cm-status shows the blocker for a held lane" "$S" "keep: blocked: beads:"

# =====================================================================================================================
# one worker per PHYSICAL machine, machines in parallel, one deadline, an --apply never started without time to finish
reset; classify "$(item a1 done-merged MERGED local)" "$(item a2 done-merged MERGED "$ME")" "$(item b1 done-merged MERGED box-b)" "$(item b2 done-merged MERGED box-b)"
ledger "$(worker w-a1 a1)" "$(worker w-a2 a2 "{\"host\":\"$ME\"}")" "$(worker w-b1 b1 '{"host":"box-b"}')" "$(worker w-b2 b2 '{"host":"box-b"}')"
for n in a1 a2 b1 b2; do echo 1 > "$FAKE/td/$n.sleep"; done
T0=$SECONDS; run --apply --slow-s 60; EL=$((SECONDS - T0))
check "all four lanes reaped" "$(printf '%s\n' "$OUT" | grep -c '^REAPED ')" "4"
check "one machine read under two names (local and its own name) is ONE worker: a1 then a2, never overlapping" "$(grep -E ' (a1|a2)$' "$FAKE/td.order" | tr '\n' ' ' | sed 's/ $//')" "start a1 end a1 start a1 end a1 start a1 end a1 start a2 end a2 start a2 end a2 start a2 end a2"
check "machines run in parallel: both machines started before the first dry run ended" "$(awk '/^start (a1|b1)$/ { s++ } /^end / && s < 2 { e++ } END { print (s >= 2 && e == 0 ? "parallel" : "serial") }' "$FAKE/td.order")" "parallel"
check "four lanes with 1s each on two machines: well under the 12s a serial run needs" "$([ "$EL" -le 9 ] && echo fast || echo "slow:$EL")" "fast"
reset; classify "$(item r1 done-merged MERGED box-b)" "$(item r2 done-merged MERGED box-b-alias)"
ledger "$(worker w-r1 r1 '{"host":"box-b"}')" "$(worker w-r2 r2 '{"host":"box-b-alias"}')"; jq '.hosts = {"box-b": {"hostname": "remote-1"}, "box-b-alias": {"hostname": "remote-1"}}' "$L" > "$FAKE/x" && mv "$FAKE/x" "$L"
for n in r1 r2; do echo 1 > "$FAKE/td/$n.sleep"; done
run --apply --slow-s 60
check "one remote machine under two names (same ledger hostname) is ONE worker: r1 then r2, never overlapping" "$(grep -E ' (r1|r2)$' "$FAKE/td.order" | tr '\n' ' ' | sed 's/ $//')" "start r1 end r1 start r1 end r1 start r1 end r1 start r2 end r2 start r2 end r2 start r2 end r2"
reset; classify "$(item a1 done-merged MERGED)" "$(item a2 done-merged MERGED)"; ledger "$(worker w-a1 a1)" "$(worker w-a2 a2)"
run --apply --budget 0
check "a spent deadline defers every lane" "$(printf '%s\n' "$OUT" | grep -c '^DEFERRED ')" "2"
check "a spent deadline calls teardown for nothing" "$(wc -l < "$FAKE/td.log" | tr -d ' ')" "0"
reset; classify "$(item a1 done-merged MERGED)"; ledger "$(worker w-a1 a1)"
run --apply --budget 20
has "an --apply that cannot finish in the time left is DEFERRED, not started" "$(rowof DEFERRED a1)" "not enough to finish a removal"
check "its dry run ran, its --apply did not" "$(grep -c -- '--apply' "$FAKE/td.log" | tr -d ' ')" "0"
# round 2: a removal (teardown --apply) that fails or is cut off keeps its blocker, even when the deadline passed while it ran.
# The clock is a file here (CM_NOW_FILE, test only), so the fake teardown can move it during the apply.
NF="$ROOT/now"
reset; classify "$(item w-ship done-merged MERGED)"; ledger "$(worker w-ship w-ship)"
printf '%s' "$NOW" > "$NF"; printf 'printf "%%s" %s > "%s"\n' "$((NOW + 10000))" "$NF" > "$FAKE/td/w-ship.applyhook"
td_set w-ship apply 3 "REFUSED:
  - dirty tree (3 paths): save with git diff before anything"
CM_NOW_FILE="$NF" run --apply
has "a removal refused after the deadline passed: BLOCKED dirty, not DEFERRED" "$(rowof BLOCKED w-ship)" "dirty:"
check "...and the blocker is written on the ledger row" "$(jq -r '.workers["w-ship"].reapBlocker.category // "none"' "$L")" "dirty"
reset; classify "$(item w-ship done-merged MERGED)"; ledger "$(worker w-ship w-ship)"
printf '%s' "$NOW" > "$NF"; printf 'printf "%%s" %s > "%s"\n' "$((NOW + 10000))" "$NF" > "$FAKE/td/w-ship.applyhook"
td_set w-ship apply 1 "boom"
CM_NOW_FILE="$NF" run --apply
has "a removal that failed (exit 1) after the deadline passed: BLOCKED teardown" "$(rowof BLOCKED w-ship)" "the removal step failed (exit 1)"
check "...with its blocker on the ledger row" "$(jq -r '.workers["w-ship"].reapBlocker.category // "none"' "$L")" "teardown"
# round 2: the repeat check takes the time AFTER the host workers ran: progress written late in a long run is not future-dated
reset; classify "$(item w-ship done-merged MERGED)" "$(item w-pr idle OPEN)"; ledger "$(worker w-ship w-ship)" "$(worker w-pr w-pr)"
printf '%s' "$NOW" > "$NF"
cat > "$FAKE/td/w-ship.hook" <<HK
printf '%s' $((NOW + 300)) > "$NF"
jq --arg a "$(iso $((NOW + 250)))" '.workers["w-pr"].statusAt = \$a' "$L" > "$L.x" && mv "$L.x" "$L"
HK
printf '{"ranAt": %s, "keys": ["nudge|local|w-pr"]}\n' "$((NOW - 1200))" > "$CM_HOME/auto-reap-seen.json"
CM_NOW_FILE="$NF" run --apply
check "a nudge row whose lane statusAt was written 250 s into the run (clock 300 s later): progress, exit 0" "$RC" "0"
# round 3: a DEFERRED row is not a repeat (the lane was not judged, so "no action and no blocker" does not apply)
reset; classify "$(item a1 done-merged MERGED)"; ledger "$(worker w-a1 a1)"
run --apply --budget 0; run --apply --budget 0
check "a reap row DEFERRED in two applied runs: exit 0, no BLOCKED repeat" "$RC$(printf '%s\n' "$OUT" | grep -c 'repeat:')" "00"
# round 3: all rows by session id, flagged or not: two unflagged rows of one session id (two processes) leave their lane out
reset; classify "$(item w-ship done-merged MERGED)"; ledger "$(worker w-ship w-ship)"
mkhealth "$(sessrow w-ship local sid-7 4000001 2026-12-22T10:00:00Z term_a | jq -c '.dup = false')" "$(sessrow w-ship-copy box-b sid-7 4000002 2026-12-22T11:00:00Z term_b | jq -c '.dup = false')"
run --apply --health "$H"
has "two UNFLAGGED rows of one session id (two processes): BLOCKED dup-tie, left out" "$(rowof BLOCKED w-ship)" "dup-tie"
check "and teardown never ran for it" "$(tdcalls w-ship)" "0"
mkhealth "$(sessrow w-ship local sid-7 4000001 2026-12-22T10:00:00Z term_a | jq -c '.dup = false')" "$(sessrow w-ship-copy box-b sid-8 4000002 2026-12-22T11:00:00Z term_b | jq -c '.dup = false')"
run --apply --health "$H"
check "control: two unflagged rows with different session ids are not left out (teardown ran)" "$([ "$(tdcalls w-ship)" -gt 0 ] && echo ran)" "ran"
# final round: group by session id FIRST, then count the distinct host and pid pairs inside each group: a host and pid that carries two
# session ids must not hide the second copy of one of them
reset; classify "$(item w-ship done-merged MERGED)"; ledger "$(worker w-ship w-ship)"
mkhealth "$(sessrow w-other local sid-2 4000001 2026-12-22T10:00:00Z term_x | jq -c '.dup = false')" "$(sessrow w-ship local sid-1 4000001 2026-12-22T10:00:00Z term_a | jq -c '.dup = false')" "$(sessrow w-ship-copy box-b sid-1 4000002 2026-12-22T11:00:00Z term_b | jq -c '.dup = false')"
run --apply --health "$H"
has "one host and pid under two session ids does not hide a copy of one of them: BLOCKED dup-tie" "$(rowof BLOCKED w-ship)" "dup-tie"
check "and teardown never ran for it" "$(tdcalls w-ship)" "0"
# final round: cm_timeout on the perl path (no timeout, no gtimeout) answers 124 like the others
NP="$ROOT/nopath"; mkdir -p "$NP"; for t in bash sh env sed grep head tr cat dirname basename uname awk date hostname jq yq perl sleep cut sort tail mktemp wc readlink stat git; do p="$(command -v "$t" 2>/dev/null)" && [ -n "$p" ] && ln -sf "$p" "$NP/$t"; done
tmo() { PATH="$NP" bash -c '. "$1"; shift; cm_timeout "$@"' _ "$SKILL/scripts/lib.sh" "$@" >/dev/null 2>&1; echo $?; }
check "the test PATH has neither timeout nor gtimeout" "$(PATH="$NP" command -v timeout gtimeout | wc -l | tr -d ' ')" "0"
check "cm_timeout without timeout or gtimeout: a command that outlasts the limit gives 124" "$(tmo 1 sleep 5)" "124"
check "...an exit status passes through" "$(tmo 3 bash -c 'exit 7')" "7"
check "...success is 0" "$(tmo 3 bash -c 'exit 0')" "0"
check "...a command that does not exist is 127" "$(tmo 3 no-such-command-x)" "127"
T0=$SECONDS; TMO_RC="$(tmo 1 bash -c 'trap "" TERM; exec sleep 8')"; TMO_EL=$((SECONDS - T0))
check "...a command that ignores TERM ends with 124" "$TMO_RC" "124"
check "...and at the limit, not when the command ends on its own (limit 1 s, command 8 s, ended within 4 s)" "$([ "$TMO_EL" -le 4 ] && echo at-limit || echo "took ${TMO_EL}s")" "at-limit"
# #373 item 1: the duplicate report and lead() read the one normalized set. A duplicate outside the reap and adopt candidates prints a
# BLOCKED row, and a lead with two copies is left out of lead(), no LEAD-DONE
reset; classify; ledger
mkhealth "$(sessrow w-solo local sid-5 4000011 2026-12-22T10:00:00Z term_s)" "$(sessrow w-un-a local sid-6 4000021 2026-12-22T10:00:00Z term_a | jq -c '.dup = false')" "$(sessrow w-un-b box-b sid-6 4000022 2026-12-22T11:00:00Z term_b | jq -c '.dup = false')"
run --apply --health "$H"
has "a single dup row outside the candidates: a BLOCKED dup-tie row" "$(rowof BLOCKED w-solo)" "dup-tie"
has "unflagged rows of one session id under two processes: a BLOCKED dup-tie row" "$(printf '%s\n' "$OUT" | grep '^BLOCKED w-un-' | head -1)" "dup-tie"
reset; classify; ledger "$(worker w-lead-a lead-a '{"standing":true,"beadsEpic":"x-1"}')"
td_set lead-a retire 3 "RETIRE REFUSED:
  - standing lane (state running): idle is not done, never torn down."
mkhealth "$(sessrow lead-a local sid-L 4000031 2026-12-22T10:00:00Z term_l)"
run --apply --health "$H"
check "a lead with two copies of its session: no LEAD-DONE row" "$(printf '%s\n' "$OUT" | grep -c 'LEAD-DONE')" "0"
has "...and a BLOCKED dup-tie row names it" "$(printf '%s\n' "$OUT" | grep '^BLOCKED lead-a ' | head -1)" "dup-tie"
mkhealth
run --apply --health "$H"
check "control: the same lead with no duplicate gets its LEAD-DONE row" "$(printf '%s\n' "$OUT" | grep -c 'LEAD-DONE w-lead-a')" "1"
# a lead with two copies on an unread host: the duplicate check comes first, so exactly one BLOCKED row, no LEAD-DONE, no retire check
reset; classify; ledger "$(worker w-lead-r lead-r '{"standing":true,"beadsEpic":"x-9","host":"box-b"}')"
td_set lead-r retire 3 "RETIRE REFUSED:
  - standing lane (state running): idle is not done, never torn down."
mkhealth "$(sessrow lead-r box-b sid-LR 4000051 2026-12-22T10:00:00Z term_r1)" "$(sessrow lead-r local sid-LR 4000052 2026-12-22T11:00:00Z term_r2)"
printf 'UNREAD box-b: terminal list not read\n' > "$ROOT/wake-host.txt"
run --apply --health "$H" --wake "$ROOT/wake-host.txt"
check "lead with two copies on an unread host: exactly one BLOCKED row for it" "$(printf '%s\n' "$OUT" | grep -cE '^BLOCKED (w-)?lead-r box-b ')" "1"
check "lead with two copies on an unread host: no LEAD-DONE and no retire check" "$(printf '%s\n' "$OUT" | grep -c 'LEAD-DONE')$(tdcalls lead-r)" "00"
# #373 item 3: the read-only calls get a short kill grace (counted in the time left); the removal and the close get none
reset; classify "$(item w-open done-merged MERGED)"; ledger "$(worker w-open w-open)"
sess w-open term_1 "$EMPTY_PROMPT"
run --apply
check "every read-only teardown dry run runs with a kill grace of 2 s" "$(grep '^dry ' "$FAKE/killgrace.log" | sort -u | tr '\n' ' ')" "dry 2 "
check "the terminal close runs with no kill grace" "$(grep '^close ' "$FAKE/killgrace.log" | sort -u | tr '\n' ' ')" "close none "
check "the removal (teardown --apply) runs with no kill grace" "$(grep '^apply ' "$FAKE/killgrace.log" | sort -u | tr '\n' ' ')" "apply none "
# #374: a row with two distinct pids is a real duplicate even when its host and pid also appear under a second host name
reset; classify "$(item w-ship done-merged MERGED)"; ledger "$(worker w-ship w-ship)"
mkhealth "$(sessrow w-ship local sid-1 11 2026-12-22T10:00:00Z term_a | jq -c '.pids = [11, 12]')" "$(sessrow w-ship-alias "$ME" sid-1 11 2026-12-22T10:00:00Z term_a | jq -c '.pids = [11]')"
run --apply --health "$H"
has "a row with pids [11, 12] whose host and pid also sit under a second host name stays a duplicate" "$(rowof BLOCKED w-ship)" "dup-tie"
check "...and teardown never ran for it" "$(tdcalls w-ship)" "0"
reset; classify "$(item w-ship done-merged MERGED)"; ledger "$(worker w-ship w-ship)"
mkhealth "$(sessrow w-ship local sid-1 11 2026-12-22T10:00:00Z term_a | jq -c '.pids = [11]')" "$(sessrow w-ship-alias "$ME" sid-1 11 2026-12-22T10:00:00Z term_a | jq -c '.pids = [11]')"
run --apply --health "$H"
check "control: the same two rows with pids [11] are one session (teardown ran)" "$([ "$(tdcalls w-ship)" -gt 0 ] && echo ran)" "ran"
# #375 item 1: two alias rows of one process plus a headless copy of the same session are a duplicate; lane-health names the headless
# process in .meaning (host:headless), the session rows hold only interactive processes
reset; classify "$(item w-ship done-merged MERGED)"; ledger "$(worker w-ship w-ship)"
HLM='two copies of session sid-1 are running (local:11, local:headless): pick the one that keeps going; nothing was touched'
mkhealth "$(sessrow w-ship local sid-1 11 2026-12-22T10:00:00Z term_a | jq -c --arg m "$HLM" '.meaning = $m')" "$(sessrow w-ship-alias "$ME" sid-1 11 2026-12-22T10:00:00Z term_a | jq -c --arg m "$HLM" '.meaning = $m')"
run --apply --health "$H"
has "two alias rows of one process plus a headless copy of the session: BLOCKED dup-tie" "$(rowof BLOCKED w-ship)" "dup-tie"
check "...and teardown never ran for it" "$(tdcalls w-ship)" "0"
reset; classify "$(item w-ship done-merged MERGED)"; ledger "$(worker w-ship w-ship)"
# #377 item 1: the same, but the row carries the structured headless field and its meaning holds no such text (an unknown or adopted session)
reset; classify "$(item w-ship done-merged MERGED)"; ledger "$(worker w-ship w-ship)"
NHM='not in the ledger and a lead'
mkhealth "$(sessrow w-ship local sid-1 11 2026-12-22T10:00:00Z term_a | jq -c --arg m "$NHM" '.meaning = $m | .headless = true')" "$(sessrow w-ship-alias "$ME" sid-1 11 2026-12-22T10:00:00Z term_a | jq -c --arg m "$NHM" '.meaning = $m | .headless = true')"
run --apply --health "$H"
has "#377 item 1: two alias rows plus a headless copy, said by the headless field alone: BLOCKED dup-tie" "$(rowof BLOCKED w-ship)" "dup-tie"
check "...and teardown never ran for it" "$(tdcalls w-ship)" "0"
# #377 item 3: a duplicate whose second copy runs on another host is not called two processes in one worktree
reset; classify "$(item w-ship done-merged MERGED)"; ledger "$(worker w-ship w-ship)"
mkhealth "$(sessrow w-ship local sid-1 11 2026-12-22T10:00:00Z term_a | jq -c '.pids = [11] | .headless = true')"
run --apply --health "$H"
has "#377 item 3: a single row duplicated by a copy elsewhere: BLOCKED dup-tie" "$(rowof BLOCKED w-ship)" "dup-tie"
check "...and it does not say two processes in one worktree" "$(rowof BLOCKED w-ship | grep -c 'two processes in one worktree')" "0"
has "...it says the session runs more than once, perhaps on another host" "$(rowof BLOCKED w-ship)" "runs more than once"
reset; classify "$(item w-ship done-merged MERGED)"; ledger "$(worker w-ship w-ship)"
mkhealth "$(sessrow w-ship local sid-1 11 2026-12-22T10:00:00Z term_a | jq -c '.pids = [11, 12]')"
run --apply --health "$H"
has "control: a row listing two pids still says two processes in one worktree" "$(rowof BLOCKED w-ship)" "two processes in one worktree"
reset; classify "$(item w-ship done-merged MERGED)"; ledger "$(worker w-ship w-ship)"
PLM='session sid-1 already runs somewhere else'
mkhealth "$(sessrow w-ship local sid-1 11 2026-12-22T10:00:00Z term_a | jq -c --arg m "$PLM" '.meaning = $m')" "$(sessrow w-ship-alias "$ME" sid-1 11 2026-12-22T10:00:00Z term_a | jq -c --arg m "$PLM" '.meaning = $m')"
run --apply --health "$H"
check "control: two plain alias rows (no headless in the meaning) are still one session (teardown ran)" "$([ "$(tdcalls w-ship)" -gt 0 ] && echo ran)" "ran"
# #366 item 5: the deadline also covers the close of a terminal. These cases use the real clock (the deadline passes DURING the run).
printf '#!/usr/bin/env bash\nunset CM_NOW\nexec bash "$AR_REAL" "$@"\n' > "$ROOT/bin/ar-realclock"; export AR_REAL="$AR"
RN="$(date +%s)"; HGEN=$((RN - 30)); SESS_T=$(( (RN - 3000) * 1000 ))
reset; GEN=$((RN - 30)); classify "$(item w-open done-merged MERGED)"; comments; ledger "$(worker w-open w-open)"; mkhealth
sess w-open term_1 "$EMPTY_PROMPT" "$SESS_T"; echo 10 > "$FAKE/td/w-open.sleep"
AR_RUN="$ROOT/bin/ar-realclock" run --apply --budget 8 --health "$H"
has "a lane whose dry run used up the deadline: DEFERRED (the run says the deadline ran out)" "$(rowof DEFERRED w-open)" "deadline ran out during the teardown dry run"
check "and no terminal was closed after the deadline" "$(grep -c 'terminal close' "$FAKE/cli.log" | tr -d ' ')" "0"
# a close needs a FULL close timeout (60s) left, else it is deferred: a close that lands late must not be recorded as refused
reset; GEN=$((RN - 30)); classify "$(item w-open done-merged MERGED)"; comments; ledger "$(worker w-open w-open)"; mkhealth
sess w-open term_1 "$EMPTY_PROMPT" "$SESS_T"
AR_RUN="$ROOT/bin/ar-realclock" run --apply --budget 20 --health "$H"
has "less than a full close timeout left: the close is DEFERRED" "$(rowof DEFERRED w-open)" "before the close"
check "and no terminal was closed" "$(grep -c 'terminal close' "$FAKE/cli.log" | tr -d ' ')" "0"
# a teardown dry run is capped at the time left, and the run says the deadline ran out (not slow host, not a blocker)
reset; GEN=$((RN - 30)); classify "$(item w-a1 done-merged MERGED)"; comments; ledger "$(worker w-a1 w-a1)"; mkhealth
echo 10 > "$FAKE/td/w-a1.sleep"
AR_RUN="$ROOT/bin/ar-realclock" run --apply --budget 8 --health "$H"
has "a dry run that outlasts the deadline: DEFERRED, naming the dry run" "$(rowof DEFERRED w-a1)" "teardown dry run"
check "and no WAIT or BLOCKED row for it" "$(printf '%s\n' "$OUT" | grep -c '^WAIT w-a1 \|^BLOCKED w-a1 ')" "0"
# a pane read cut at the deadline is DEFERRED, never a session-busy blocker (and nothing is written to the ledger row)
reset; GEN=$((RN - 30)); classify "$(item w-open done-merged MERGED)"; comments; ledger "$(worker w-open w-open)"; mkhealth
sess w-open term_1 "$EMPTY_PROMPT" "$SESS_T"; echo 20 > "$FAKE/readsleep"
T0=$SECONDS; AR_RUN="$ROOT/bin/ar-realclock" run --apply --budget 8 --health "$H"; EL=$((SECONDS - T0)); rm -f -- "$FAKE/readsleep"
check "the slow pane read was reached" "$(grep -c '^terminal read' "$FAKE/cli.log" | tr -d ' ')" "1"
check "a pane read is cut at the time left in the deadline (a read that takes 20s ends the run in 15s or less)" "$([ "$EL" -le 15 ] && echo cut || echo "took ${EL}s")" "cut"
has "a pane read cut off at the deadline: DEFERRED" "$(rowof DEFERRED w-open)" "deadline"
check "...not a BLOCKED row" "$(printf '%s\n' "$OUT" | grep -c '^BLOCKED ')" "0"
check "...and no reapBlocker on the ledger row" "$(jq -r '.workers["w-open"].reapBlocker // "none"' "$L")" "none"
check "and the lane's terminal was not closed" "$(grep -c 'terminal close' "$FAKE/cli.log" | tr -d ' ')" "0"
# a read on the lane's own host (no ssh) is cut at the time left too
REAL_GIT="$(type -P git)"; printf '#!/usr/bin/env bash\nif [ "$1" = rev-parse ] && [ "$2" = --show-toplevel ] && [ -r "$FAKE/gitsleep" ]; then exec sleep "$(cat "$FAKE/gitsleep")"; fi\nexec "%s" "$@"\n' "$REAL_GIT" > "$ROOT/bin/git"; chmod +x "$ROOT/bin/git"
reset; GEN=$((RN - 30)); classify "$(item w-a1 done-merged MERGED)"; comments; ledger "$(worker w-a1 w-a1)"; mkhealth
echo 20 > "$FAKE/gitsleep"
T0=$SECONDS; AR_RUN="$ROOT/bin/ar-realclock" run --apply --budget 8 --health "$H"; EL=$((SECONDS - T0)); rm -f -- "$FAKE/gitsleep"
check "a local read that takes 20s ends the run in 15s or less" "$([ "$EL" -le 15 ] && echo cut || echo "took ${EL}s")" "cut"
has "and the lane is DEFERRED, not blocked" "$(rowof DEFERRED w-a1)" "deadline"
printf '#!/usr/bin/env bash\nexec "%s" "$@"\n' "$REAL_GIT" > "$ROOT/bin/git"
# round 2: a standing lead whose --retire-check is cut off by the deadline is DEFERRED, not silent
reset; GEN=$((RN - 30)); classify; comments; ledger "$(worker w-lead-a lead-a '{"standing":true,"beadsEpic":"x-1"}')"; mkhealth
td_set lead-a retire 3 "RETIRE REFUSED:
  - standing lane (state running): idle is not done, never torn down."
echo 10 > "$FAKE/td/lead-a.sleep"
AR_RUN="$ROOT/bin/ar-realclock" run --apply --budget 8 --health "$H"
has "a lead whose retire check outlasts the deadline: a DEFERRED row" "$(rowof DEFERRED w-lead-a)" "retire"
# #373 item 3: a read that ignores TERM is killed after the grace, so it cannot hold the run past its deadline
reset; GEN=$((RN - 30)); classify "$(item w-open done-merged MERGED)"; comments; ledger "$(worker w-open w-open)"; mkhealth
sess w-open term_1 "$EMPTY_PROMPT" "$SESS_T"; echo 20 > "$FAKE/readsleep"; touch "$FAKE/readnoterm"
T0=$SECONDS; AR_RUN="$ROOT/bin/ar-realclock" run --apply --budget 8 --health "$H"; EL=$((SECONDS - T0)); rm -f -- "$FAKE/readsleep" "$FAKE/readnoterm"
check "the slow read that ignores TERM was reached" "$(grep -c '^terminal read' "$FAKE/cli.log" | tr -d ' ')" "1"
check "a read that ignores TERM for 20s ends the run within the deadline plus the grace (12s)" "$([ "$EL" -le 12 ] && echo killed || echo "took ${EL}s")" "killed"
unset GEN HGEN SESS_T RN AR_REAL
reset; classify "$(item a1 done-merged MERGED)"; ledger "$(worker w-a1 a1)"
run --apply --host box-z
check "--host box-z (a machine with no lane): exit 0, nothing reaped or deferred, teardown never called" "$RC$(printf '%s\n' "$OUT" | grep -c '^REAPED \|^DEFERRED ')$(wc -l < "$FAKE/td.log" | tr -d ' ')" "000"
run --apply
check "control: the same fixtures without --host reap the lane" "$(printf '%s\n' "$OUT" | grep -c '^REAPED a1 ')" "1"
echo '{"items": 5}' > "$ROOT/bad.json"; OUT="$(bash "$AR" --classify "$ROOT/bad.json" --discover "$D" --ledger "$L" --apply 2>/dev/null)"; RC=$?
check "an unreadable classify file: exit 3, CHECK INCOMPLETE, nothing acted" "$RC" "3"
bash "$AR" --nope >/dev/null 2>&1; check "usage: an unknown flag exits 2" "$?" "2"
bash "$AR" --budget x >/dev/null 2>&1; check "usage: --budget needs a number" "$?" "2"
reset; classify "$(item w-ship done-merged MERGED)"; ledger "$(worker w-ship w-ship)"; : > "$FAKE/td.log"
CM_LEDGER="$ROOT/elsewhere.json" run --apply
check "--ledger wins over a CM_LEDGER in the environment, and is what teardown.sh is given (exported)" "$(printf '%s' "$OUT" | grep -c '^REAPED w-ship')" "1"

# P1-9 and P2-4: the lock is a flock; without flock --apply is refused and no fallback lock exists
reset; classify; ledger
( flock -x 9; sleep 4 ) 9>>"$CM_HOME/auto-reap.flock" & HOLDER=$!; sleep 1
run --apply
check "a second --apply while another holds the flock: exit 4" "$RC" "4"
check "and the lock file is still there (a live holder is never robbed)" "$(test -e "$CM_HOME/auto-reap.flock" && echo there)" "there"
wait "$HOLDER" 2>/dev/null; run --apply; check "after the holder ends the lock is free" "$RC" "0"
CM_REAP_NOFLOCK=1 run --apply
check "no flock: --apply is refused (exit 2), nothing done" "$RC$(wc -l < "$FAKE/td.log" | tr -d ' ')" "20"
check "no flock: no fallback lock directory is made" "$(test -e "$CM_HOME/auto-reap.lock" && echo made || echo none)" "none"
CM_REAP_NOFLOCK=1 run
check "no flock: a dry run needs no lock and works" "$RC" "0"

# =====================================================================================================================
# the config choices and their safe defaults: lead retirement is the owner's
cfg ""
reset; classify; ledger "$(worker w-lead-a lead-a '{"standing":true,"beadsEpic":"x-1"}')"
td_set lead-a retire 3 "RETIRE REFUSED:
  - standing lane (state running): idle is not done, never torn down."
run --apply
has "default reap.lead_retirement is owner: the row asks the owner" "$OUT" "ask the owner whether to put the lead to sleep"
cfg "  lead_retirement: concertmaster"; run --apply
has "lead_retirement concertmaster: the row says the concertmaster decides" "$OUT" "the concertmaster puts the lead to sleep"
check "either way the lead gets only --retire-check" "$(grep -c -- '--apply' "$FAKE/td.log" | tr -d ' ')" "0"
cfg "  lead_retirement: whoever"; run --apply; check "an unknown reap.lead_retirement value: exit 2" "$RC" "2"
cfg "  budget_s: soon"; run --apply; check "a reap number that is not a number: exit 2" "$RC" "2"
cfg

# =====================================================================================================================
# mutants on a scratch copy: each broken rule must fail a case
mkdir -p "$ROOT/mut/scripts"; find "$SKILL/scripts" -maxdepth 1 -type f -exec cp {} "$ROOT/mut/scripts/" \; 2>/dev/null
M="$ROOT/mut/scripts/auto-reap.sh"
mutant() { # <label> <perl substitution> <setup fn> <shell test the GOOD script passes>
  cp "$AR" "$M"; perl -0pi -e "$2" "$M"
  if cmp -s "$AR" "$M"; then bad "mutant $1" "the edit changed nothing"; return; fi
  MUT_ARGS=(); reset; "$3"; AR_RUN="$M" run --apply ${MUT_ARGS[@]+"${MUT_ARGS[@]}"}
  if eval "$4"; then bad "mutant $1" "the mutated script still gave the right answer"; else ok "mutant $1 is caught"; fi
  unset AR_RUN
}
m_main() { classify "$(jq -cn --arg p "$REPO" '{host: "local", name: "repo-main", path: $p, class: "done-merged", idleMinutes: 100, pr: {number: 1, state: "MERGED"}}')"; ledger "$(jq -cn --arg p "$REPO" '{key: "w-main", value: {path: $p, standing: false, state: "done"}}')"; }
mutant "a main checkout is sent to teardown" 's/case "\$\{kind%% \*\}" in/case linked in/' m_main '[ "$(tdcalls repo)" = 0 ]'
m_stand() { classify "$(item w-odd done-merged MERGED)"; ledger "$(worker w-odd w-odd '{"standing":"yes"}')"; }
mutant "a standing ledger row is sent to teardown" 's/\[ "\$standing" != false \] && \{ blk/[ "\$standing" = never ] \&\& { blk/' m_stand '[ "$(tdcalls w-odd)" = 0 ]'
m_closed() { classify "$(item w-closed done-selfreported CLOSED)"; ledger "$(worker w-closed w-closed)"; }
m_wake() { printf 'UNREAD w-odd: standing not boolean\n' > "$CM_HOME/last-wake.txt"; classify "$(item w-odd done-merged MERGED)" "$(item w-ok done-merged MERGED)"; ledger "$(worker w-odd w-odd '{"standing":"yes"}')" "$(worker w-ok w-ok)"; }
mutant "an UNREAD wake line stops every lane" 's/ --ledger "\$LEDGER" --wake "\$WAKE_IN"\)/ --ledger "\$LEDGER" --wake "\$WAKE")/' m_wake '[ "$(tdcalls w-ok)" = 3 ]'
: > "$CM_HOME/last-wake.txt"
mutant "a closed PR is removed" 's/\[ "\$pr" = MERGED \] \|\| \{ blk/[ "\$pr" = never ] \&\& { blk/' m_closed '[ "$(tdcalls w-closed)" = 0 ]'
m_order() { classify "$(item w-open done-merged MERGED)"; ledger "$(worker w-open w-open)"; sess w-open term_1 "$EMPTY_PROMPT"; td_set w-open dry 3 "REFUSED:
  - terminal term_1 runs agent 'claude': pass --close-handle term_1 to close it
  - dirty tree (3 paths): save with git diff before anything"; }
mutant "a session is closed before the other refusals are read" 's/if \[ -n "\$others" \]; then reason=/if false; then reason=/' m_order '[ "$(grep -c "terminal close" "$FAKE/cli.log")" = 0 ]'
m_idle() { classify "$(item w-open done-merged MERGED)"; ledger "$(worker w-open w-open)"; sess w-open term_1 "$EMPTY_PROMPT" null; }
mutant "a missing lastOutputAt counts as idle" "s/case \"\\\$last\" in ''\\|\\*\\[!0-9\\]\\*\\|0\\) printf '%s\\\\tbusy\\\\n' \"\\\$hnd\"; continue ;; esac/last=1/" m_idle '[ "$(grep -c "terminal close" "$FAKE/cli.log")" = 0 ]'
m_bg() { classify "$(item w-open done-merged MERGED)"; ledger "$(worker w-open w-open)"; sess w-open term_1 $'1 background task running\n│ >  │'; }
mutant "a background task does not make a session busy" 's/&& ! printf .%s\\n. "\$scr" \| tail -n 6 \| grep -qiE "\$BG_RE"//' m_bg '[ "$(grep -c "terminal close" "$FAKE/cli.log")" = 0 ]'
m_stale() { GEN=$((NOW - 3600)); classify "$(item w-ship done-merged MERGED)"; ledger "$(worker w-ship w-ship)"; comments; unset GEN; }
mutant "a stale classification is acted on" 's/\[ "\$a" -le "\$MAX_AGE" \] \|\| \{/[ "\$a" -le 99999999 ] || {/' m_stale '[ "$(tdcalls w-ship)" = 0 ]'
m_cm() { classify "$(item w-ship done-merged MERGED)"; ledger "$(worker w-ship w-ship)"; printf 'cm:waiting-owner x\n' > "$FAKE/comment/w-ship"; }
mutant "the comment is not re-read before the removal" 's/\*\) row "WAIT \$name \$host the lane comment now says \$lc; not removed"; return ;; esac/*) : ;; esac/' m_cm '[ "$(grep -c -- "--apply" "$FAKE/td.log")" = 0 ]'
m_h() { classify "$(item w-open done-merged MERGED)"; ledger "$(worker w-open w-open)"; sess w-open term_1 "$EMPTY_PROMPT"; td_set w-open dry 3 "REFUSED:
  - terminal term_OTHER runs agent 'claude': pass --close-handle term_OTHER to close it"; }
mutant "the open terminal need not be the one teardown refused on" 's/= "\$told" \]/= "\$told" -o 1 = 1 ]/g' m_h '[ "$(grep -c "terminal close" "$FAKE/cli.log")" = 0 ]'
m_d() { classify "$(item w-hd done-merged MERGED)"; ledger "$(worker w-hd w-hd)"; touch "$FAKE/td/w-hd.commit"; }
mutant "the removal does not compare HEAD with the dry run" 's/\[ "\$seen1" = "\$want" \] && \[ "\$head1" = "\$head0" \]/[ "\$seen1" = "\$want" ]/' m_d '[ "$(grep -c -- "--apply" "$FAKE/td.log")" = 0 ]'
m_o() { classify "$(item w-claim done-merged MERGED local 180 "comment:lead-x")"; ledger; comments "$(cmt w-claim 'cm:done x')"; }
mutant "a claimed lane is adopted" 's/case "\$own" in none\) ;; \*\) blk/case "\$own" in *) ;; x) blk/' m_o '[ "$(jq -r ".workers | length" "$L")" = 0 ]'
m_f() { ledger "$(worker w-ship w-ship)"; GEN=$((NOW + 3600)); classify "$(item w-ship done-merged MERGED)"; comments; unset GEN; }
mutant "a future-dated classification counts as fresh" 's/\[ "\$a" -ge -60 \] \|\| \{/true || {/' m_f '[ "$(tdcalls w-ship)" = 0 ]'
m_lk() { ( flock -x 9; sleep 3 ) 9>>"$CM_HOME/auto-reap.flock" & sleep 1; }
mutant "the flock is never taken" 's/flock -n 9 \|\| \{/true || {/' m_lk '[ "$RC" = 4 ]'
wait 2>/dev/null
rm -f -- "${M:?}"

echo "passed=$PASS failed=$FAIL"
[ "$FAIL" = 0 ]

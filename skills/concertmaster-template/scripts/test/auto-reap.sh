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
#   P2: one deadline, one worker per machine (two names, one remote), repeats, blocker in the ledger, --ledger; lead-done, /cm-status
#   verdicts, main checkouts, mutants
#   Part B: no-PR lanes (clock, salvage to a local bare remote with the real scanner), copies of one session and an outage as blocked
#   rows (the script signals no process, so no case here starts or ends one), the restart check.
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
cfg() { { cat "$HERE/fixtures/config.test.yaml"; printf 'reap:\n  apply: %s\n%s\n' "${APPLY_CFG:-true}" "${1:-  salvage_repo: AcmeOrg/acme-reports}"; } > "$ROOT/config.yaml"; }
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
[ ! -r "$FAKE/td/$n.hook" ] || [ "$mode" != dry ] || bash "$FAKE/td/$n.hook"
[ ! -r "$FAKE/td/$n.applyhook" ] || [ "$mode" != apply ] || bash "$FAKE/td/$n.applyhook"
[ ! -r "$FAKE/td/$n.sleep" ] || sleep "$(cat "$FAKE/td/$n.sleep")"
f="$FAKE/td/$n.$mode"
c=$(( $(cat "$FAKE/td/$n.$mode.cnt" 2>/dev/null || echo 0) + 1 )); echo $c > "$FAKE/td/$n.$mode.cnt"
if [ "$c" -ge 2 ] && [ "$mode" = dry ]; then
  [ ! -s "$FAKE/td/$n.hook" ] || . "$FAKE/td/$n.hook"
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
if [ -e "$FAKE/plugly-down" ]; then case "$*" in "terminal list"*|"terminal close"*|"terminal read"*|"worktree list"*) echo "plugly does not answer" >&2; jq -cn --arg c "$(cat "$FAKE/plugly-down")" '{id: "x", ok: false, error: {code: (if $c == "" then "remote_runtime_unavailable" else $c end)}}'; exit 1 ;; esac; fi
case "$*" in
  "terminal close --worktree path:"*" --dead"*) if [ -e "$FAKE/dead.json" ]; then cat "$FAKE/dead.json"; else echo '{"ok":true,"result":{"closed":1,"closedTabIds":["t"],"kept":0,"skippedAsleep":false}}'; fi ;;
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
  "terminal read --terminal "*) if [ -e "$FAKE/noread" ]; then echo "no" >&2; exit 1; fi; [ ! -r "$FAKE/readsleep" ] || exec sleep "$(cat "$FAKE/readsleep")"; [ ! -r "$FAKE/slowread" ] || { : > "$FAKE/reached"; cp "$FAKE/slowread" "$FAKE/clock"; exec sleep 40; }; [ ! -r "$FAKE/lateclock" ] || cp "$FAKE/lateclock" "$FAKE/clock"; jq -Rs '{ok: true, result: {terminal: {handle: "x", source: "screen", tail: (split("\n") | map(select(length > 0)))}}}' < "$FAKE/screen/$4" ;;
  "terminal close --terminal "*) touch "$FAKE/closed-$(cat "$FAKE/h2n/$4")"; [ ! -e "$FAKE/closelost" ] || exit 124; echo '{"ok":true}' ;;
  *) echo "stub: unexpected: $*" >&2; exit 9 ;;
esac
E
# ssh stub: runs the remote command on this machine (the host names are fictional) and, like ssh, eats the rest of its stdin
cat > "$ROOT/bin/ssh" <<'E'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$FAKE/ssh.log"
while [ "$1" = -o ]; do shift 2; done; [ "$1" != -- ] || shift
shift
bash -c "$*"; rc=$?
[ -t 0 ] || cat >/dev/null
exit $rc
E
printf '#!/usr/bin/env bash\ncat "$FAKE/visibility" 2>/dev/null || echo PRIVATE\n' > "$ROOT/bin/gh"
chmod +x "$ROOT/bin/"*
export PATH="$ROOT/bin:$PATH" CM_TEARDOWN="$ROOT/bin/teardown" 
BARE="$ROOT/salvage.git"; git init -q --bare -b main "$BARE"; git init -q -b main "$ROOT/seed"; git -C "$ROOT/seed" commit -q --allow-empty -m seed --no-gpg-sign; git -C "$ROOT/seed" push -q "$BARE" main
export CM_REAP_SALVAGE_URL="$BARE"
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
cmt() { jq -cn --arg n "$1" --arg t "$2" --arg h "${3:-local}" --arg p "$ROOT/w/$1" --argjson par "${4:-null}" '{host: $h, path: $p, comment: $t, worktreeId: ("r::" + $n), parentWorktreeId: $par}'; }
worker() { # id name [json extras]
  jq -cn --arg id "$1" --arg p "$ROOT/w/$2" --argjson x "${3:-{\}}" '{key: $id, value: ({path: $p, host: "local", state: "running", standing: false} + $x)}'; }
ledger() { jq -cn '{workers: ($ARGS.positional | map(fromjson) | from_entries), queue: {items: []}}' --args "$@" > "$L"; }
td_set() { printf '%s\n%s\n' "$3" "$4" > "$FAKE/td/$1.$2"; }
reset() { rm -f -- "$FAKE"/td/* "$FAKE"/term/* "$FAKE"/screen/* "$FAKE"/h2n/* "$FAKE"/status/* "$FAKE"/comment/* "$FAKE"/closed-* "$FAKE"/*.log "$FAKE/td.order" "$FAKE/plugly-down" "$FAKE/noshow" "$FAKE/badshow" "$FAKE/nops" "$FAKE/pstrunc" "$FAKE/psbad" "$FAKE/noread" "$FAKE/nolist" "$FAKE/visibility" "$FAKE/dead.json" "$BARE/hooks/pre-receive" "$BARE/hooks/post-receive" "$CM_HOME/auto-reap-seen.json" "$CM_HOME/auto-reap-last.json"; rm -rf -- "${CM_HOME:?}/auto-reap.lock"; : > "$FAKE/td.log"; : > "$FAKE/cli.log"; : > "$FAKE/td.order"; export CM_NOW=$NOW; unset GEN; classify; comments; ledger; }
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

touch_ago() { mkdir -p "$(dirname "$1")"; : >> "$1"; touch -d "@$(( $(date +%s) - $2 ))" "$1"; }
slug() { printf '%s' "$ROOT/w/$1" | sed 's#[^A-Za-z0-9]#-#g'; }
transcript() { touch_ago "$HOME/.claude/projects/$(slug "$1")/${3:-s}.jsonl" "$2"; }   # name, age in seconds, session
applied() { grep -c -- '--apply' "$FAKE/td.log" | tr -d ' '; }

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
reset; classify "$(item w-keep done-merged MERGED)"; ledger "$(worker w-keep w-keep)"; comments "$(cmt w-keep 'cm:keep until Friday')"
run --apply
check "cm:keep: the sweep says keep, teardown is never called" "$(tdcalls w-keep)" "0"
# P1-7: only a verified MERGED PR is removed
reset; classify "$(item w-closed done-selfreported CLOSED)" "$(item w-nopr done-selfreported)" "$(item w-unk done-selfreported UNKNOWN)"; ledger "$(worker w-closed w-closed)" "$(worker w-nopr w-nopr)" "$(worker w-unk w-unk)"
comments "$(cmt w-closed 'cm:done x')" "$(cmt w-nopr 'cm:pushed reports written')" "$(cmt w-unk 'cm:done x')"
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
# part B: a lane whose folder a STANDING row reaches through a symlinked path; the same through any other row; the lane's own row is there too
for st in true null false; do
  reset; classify "$(item w-real done-merged MERGED)"; ledger "$(worker w-real w-real)" "$(jq -cn --arg p "$ROOT/w/w-link" --argjson s $st '{key: "w-lead-link", value: {path: $p, standing: $s, state: "running"}}')"
  run --apply
  has "a row (standing $st) reaches the lane through a symlink: BLOCKED" "$(rowof BLOCKED w-real)" "$([ $st = false ] && echo "no-ledger-row: ledger row w-lead-link" || echo "standing: ledger row w-lead-link")"
  check "a row (standing $st) through a symlink: teardown never called" "$(tdcalls w-real)" "0"
done
reset; classify "$(item w-real done-merged MERGED)"; comments "$(cmt w-real 'cm:done x')"; ledger "$(jq -cn --arg p "$ROOT/w/w-link" '{key: "w-old", value: {path: $p, standing: false, state: "gone"}}')"; run --apply
has "a dead row through a symlink: BLOCKED, nothing is adopted over it" "$(rowof BLOCKED w-real)" "real folder"
rm -f -- "$ROOT/w/w-link"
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
has "a host that is not in the discovery hosts: BLOCKED, not acted on" "$(rowof BLOCKED w-ghost)" "outage: this host is not in the discovery"
check "and teardown is not called" "$(tdcalls w-ghost)" "0"
reset; classify "$(item w-ghost done-merged MERGED box-b)"; ledger "$(worker w-ghost w-ghost '{"host":"box-b"}')"; comments; jq '.hosts |= map(if .name == "box-b" then .reachable = false | .error = "runtime_unavailable: timed out" else . end)' "$D" > "$FAKE/x" && mv "$FAKE/x" "$D"; run --apply
has "a host that did not answer: BLOCKED with its reason" "$(rowof BLOCKED w-ghost)" "outage: this host did not answer (runtime_unavailable: timed out)"; check "and teardown is not called, the ledger row names it" "$(tdcalls w-ghost)$(jq -r '.workers["w-ghost"].reapBlocker.category' "$L")" "0outage"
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
has "a host that did not answer the discovery: its lanes are BLOCKED outage, not judged" "$(rowof BLOCKED w-ship)" "outage: this host did not answer"
comments; jq '.hosts |= map(if .name == "local" then .truncated = true else . end)' "$D" > "$FAKE/x" && mv "$FAKE/x" "$D"; run --apply; has "a host whose discovery was cut off: BLOCKED outage, incomplete" "$(rowof BLOCKED w-ship)" "outage: the discovery of this host was incomplete"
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
# Plugly does not answer: nothing is stopped, closed or removed, the lane is a named blocker and the folder stays, whatever runs in it
DOWNREF="REFUSED:
  - Plugly host local unreachable: host-offline, no teardown
  - Plugly census incomplete and this worktree's row is missing: its own children unknown"
for more in "" "
  - non-shell processes run in the worktree: 4000001:claude@term_p (stop them first)"; do
  reset; classify "$(item w-down done-merged MERGED local 90)"; ledger "$(worker w-down w-down)"; touch "$FAKE/plugly-down" "$FAKE/noshow"; td_set w-down dry 3 "$DOWNREF$more"
  run --apply
  has "Plugly down${more:+, a session runs}: BLOCKED session-busy with the outage as the reason" "$(rowof BLOCKED w-down)" "session-busy: Plugly does not answer on local"
  check "Plugly down${more:+, a session runs}: nothing closed, no --apply, the ledger state is as it was" "$(grep -c 'terminal close' "$FAKE/cli.log" | tr -d ' ')$(applied) $(state_of w-down)" "00 running"
done
td_set w-down dry 3 "$DOWNREF
  - dirty tree (1 paths): save with git diff before anything"; run --apply
has "Plugly down and a dirty tree: the dirty tree is the reason" "$(rowof BLOCKED w-down)" "dirty:"
check "the script holds no command that signals a process" "$(grep -vE '^[[:space:]]*#' "$AR" | grep -cE '(^|[^a-zA-Z_-])(kill|pkill|killall)[[:space:]]+[-"$]')" "0"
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

# copies of one session: one BLOCKED row each, with the earlier writer named; nothing is stopped
reset; classify; ledger
sessrow() { jq -cn --arg n "$1" --arg h "$2" --arg sid "$3" --argjson pid "$4" --arg at "$5" --arg hd "$6" \
  '{name: $n, host: $h, path: ("/w/" + $n), key: $n, dup: true, word: "waiting on you", live: {sessionId: $sid, pid: $pid, handle: $hd, lastTranscriptAt: $at}}'; }
mkhealth "$(sessrow lane-a local sid-1 4000001 2026-12-22T10:00:00Z term_a)" "$(sessrow lane-a-copy box-b sid-1 4000002 2026-12-22T11:00:00Z term_b)"
run --apply --health "$H"
check "two copies: one BLOCKED row that names both and the earlier writer" "$(printf '%s\n' "$OUT" | grep '^BLOCKED')" "BLOCKED lane-a-copy box-b dup-tie: copies of one session (lane-a-copy@box-b:4000002, lane-a@local:4000001), the earlier write is lane-a@local:4000001; nothing is stopped, the owner picks"
check "no tab is closed" "$(grep -c 'terminal close' "$FAKE/cli.log" | tr -d ' ')" "0"
mkhealth "$(sessrow lane-a local sid-1 4000001 "" term_a)" "$(sessrow lane-a-copy box-b sid-1 4000002 2026-12-22T11:00:00Z term_b)"; run --apply --health "$H"
check "a copy with no write time: no earlier writer is claimed" "$(printf '%s\n' "$OUT" | grep -c '^BLOCKED .*copies of one session')$(printf '%s\n' "$OUT" | grep -c earlier)" "10"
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

# =====================================================================================================================
# restart check: after a start of a host's Plugly the saved tabs of every lane recorded asleep there are closed again
rhealth() { mkhealth; jq --arg t "$(iso "$1")" --argjson ok "${2:-true}" '.hosts = [{host: "local", ok: $ok, daemonAt: $t}]' "$H" > "$FAKE/x" && mv "$FAKE/x" "$H"; }
rset() { reset; mkwt s-1; mkwt s-2; mkwt s-3; mkwt s-4; classify; comments; rhealth "$((NOW - 600))"; printf '{"ranAt": %s, "keys": []}\n' "$((NOW - 1200))" > "$CM_HOME/auto-reap-seen.json"
  ledger "$(worker s-1 s-1 '{"state":"asleep"}')" "$(worker s-2 s-2 '{"state":"asleep"}')" "$(worker s-3 s-3)" "$(worker s-4 s-4 '{"state":"asleep","host":"box-b"}')"; }
closes() { grep -c 'terminal close' "$FAKE/cli.log" | tr -d ' '; }
rset; run --health "$H"; has "restart, dry run: says how many it would close" "$(rowof RESTART-CHECK local)" "would close the saved tabs of 2 of 2"; check "restart, dry run: nothing sent" "$(closes)" "0"
run --apply --health "$H"; has "restart: RESTART-CHECK 2 of 2" "$(rowof RESTART-CHECK local)" "closed the saved tabs of 2 of 2 asleep lane(s)"
check "restart: --dead for the two asleep lanes of that host only" "$(grep 'terminal close' "$FAKE/cli.log" | sed 's/.*\/\(s-[0-9]\) --dead.*/\1/' | sort | tr '\n' ' ')$(grep -c -- '--all' "$FAKE/cli.log" | tr -d ' ')" "s-1 s-2 0"
: > "$FAKE/cli.log"; run --apply --health "$H"; check "the same start is handled once" "$(rowof RESTART-CHECK local)$(closes)" "0"
rset; sess s-1 term_1 "$EMPTY_PROMPT"; printf 'cm:keep' > "$FAKE/comment/s-2"; run --apply --health "$H"
has "restart: a lane with a live agent is left alone" "$(rowof WAIT s-1)" "a live agent runs there"; has "restart: a held lane is left alone" "$(rowof WAIT s-2)" "cm:keep"; has "restart: 0 of 2" "$(rowof RESTART-CHECK local)" "0 of 2"; check "restart: nothing closed" "$(closes)" "0"
rset; touch "$FAKE/nolist"; run --apply --health "$H"; check "restart: terminals unreadable, nothing closed, the close stays pending" "$(closes) $(jq -r '.workers["s-1"].pendingTabClose' "$L")" "0 true"
rm -f -- "$FAKE/nolist"; run --apply --health "$H"; has "and the next run closes them" "$(rowof CLOSED-TABS s-1)" "asleep"
check "with --dead, never --all, and the mark is cleared" "$(grep -c -- '--dead' "$FAKE/cli.log")$(grep -c -- '--all' "$FAKE/cli.log" | tr -d ' ') $(jq -r '.workers["s-1"].pendingTabClose // "none"' "$L")" "20 none"
pset() { rset; ledger "$(worker s-1 s-1 '{"state":"asleep","pendingTabClose":true}')"; }
pset; run; has "a pending close, dry run: WOULD-CLOSE-TABS" "$(rowof WOULD-CLOSE-TABS s-1)" "asleep"; check "a pending close, dry run: nothing sent" "$(closes)" "0"
printf 'cm:ask x' > "$FAKE/comment/s-1"; run --apply; has "a pending close, but the comment now asks: tabs left alone" "$(rowof WAIT s-1)" "cm:ask"
pset; echo '{"ok":true,"result":{"closed":0,"kept":1}}' > "$FAKE/dead.json"; run --apply; check "a tab was kept: still pending" "$(jq -r '.workers["s-1"].pendingTabClose' "$L")" "true"
# local is read, box-b is not (its health is missing): box-b restarted in between, and the next run that reads it still sees that
rset; run --apply --health "$H"
jq --arg a "$(iso "$((NOW - 600))")" '.hosts = [{host: "local", ok: true, daemonAt: $a}, {host: "box-b", ok: true, daemonAt: $a}]' "$H" > "$FAKE/x" && mv "$FAKE/x" "$H"
: > "$FAKE/cli.log"; run --apply --health "$H"; has "a restart of a host the last run did not read is still checked" "$(rowof RESTART-CHECK box-b)" "closed the saved tabs of 1 of 1"
check "and the host that was read is not checked twice" "$(rowof RESTART-CHECK local)" ""
# the pending mark could not be saved: the restart mark stays, so the next run checks the same start again
rset; touch "$FAKE/nolist"; CM_LEDGER_BAK=/dev/null/none run --apply --health "$H"
has "the pending close could not be recorded: the row says so" "$(rowof WAIT s-1)" "could not record that"
check "and neither the ledger nor the restart mark moved" "$(jq -r '.workers["s-1"].pendingTabClose // "none"' "$L") $(jq -r '.refs.local' "$CM_HOME/auto-reap-seen.json")" "none $((NOW - 1200))"
mv "$FAKE/nolist" "$FAKE/x"; run --apply --health "$H"; has "so the next run handles that start" "$(rowof RESTART-CHECK local)" "2 of 2"
check "and only then the mark moves on" "$(jq -r '.refs.local' "$CM_HOME/auto-reap-seen.json")" "$((NOW - 30))"
rset; jq '.hosts |= map(if .name == "local" then .truncated = true else . end)' "$D" > "$FAKE/x" && mv "$FAKE/x" "$D"; run --apply --health "$H"
has "restart, but the discovery was not whole: nothing closed" "$(rowof RESTART-CHECK local)" "nothing closed"; check "nothing sent" "$(closes)" "0"
comments; run --apply --health "$H"; has "the missed start is not lost: the next whole run handles it" "$(rowof RESTART-CHECK local)" "2 of 2"
rset; rhealth "$((NOW - 3000))"; run --apply --health "$H"; check "Plugly started before the last run: no restart check" "$(rowof RESTART-CHECK local)$(closes)" "0"
rset; HGEN=$((NOW - 7200)); rhealth "$((NOW - 600))"; unset HGEN; run --apply --health "$H"; check "a stale health document: no restart check" "$(rowof RESTART-CHECK local)$(closes)" "0"
rset; jq '.hosts[0] |= (.bootAt = .daemonAt | .daemonAt = null)' "$H" > "$FAKE/x" && mv "$FAKE/x" "$H"; run --apply --health "$H"; has "a reboot is a start too (lane-health then gives bootAt only)" "$(rowof RESTART-CHECK local)" "2 of 2"
rset; rm -f -- "$CM_HOME/auto-reap-seen.json"; run --apply --health "$H"; check "the first run ever has nothing to compare with" "$(rowof RESTART-CHECK local)$(closes)" "0"
# review: the duplicate check comes FIRST. A lane with a second copy of its session is left out whole; missing or old health blocks --apply
reset; classify "$(item w-ship done-merged MERGED)"; ledger "$(worker w-ship w-ship)"
mkhealth "$(sessrow w-ship local sid-9 4000001 2026-12-22T10:00:00Z term_a)" "$(sessrow w-ship-copy box-b sid-9 4000002 2026-12-22T11:00:00Z term_b)"
run --apply --health "$H"
has "a lane with a copy of its session: BLOCKED dup-tie, left out" "$(rowof BLOCKED w-ship)" "dup-tie: copies of one session"
check "and teardown never ran for it (not even a dry run)" "$(tdcalls w-ship)" "0"
check "and nothing was closed or removed (no terminal close, folder kept)" "$(grep -c 'terminal close' "$FAKE/cli.log" 2>/dev/null | tr -d ' ')$([ -d "$ROOT/w/w-ship" ] && echo kept)" "0kept"
check "and the copies are reported once, not twice" "$(printf '%s\n' "$OUT" | grep -c 'dup-tie')" "1"
# the lane's own row is not flagged, another row of its session is there: held as well
reset; classify "$(item w-ship done-merged MERGED)"; ledger "$(worker w-ship w-ship)"
mkhealth "$(sessrow w-ship local sid-9 4000001 2026-12-22T10:00:00Z term_a | jq -c '.dup = false')" "$(sessrow w-ship-copy box-b sid-9 4000002 2026-12-22T11:00:00Z term_b)"; run --apply --health "$H"
has "one session on two rows, this lane's not flagged: BLOCKED dup-tie" "$(rowof BLOCKED w-ship)" "dup-tie: copies of one session"; check "and teardown never ran for it" "$(tdcalls w-ship)" "0"
# two processes in ONE worktree are one row, flagged on its own
mkhealth "$(sessrow w-ship local sid-9 4000001 2026-12-22T10:00:00Z term_a | jq -c '.pids = [4000001, 4000003]')"; run --apply --health "$H"
has "ONE row flagged dup: BLOCKED dup-tie, its processes named" "$(rowof BLOCKED w-ship)" "more than one process there: 4000001 4000003"; check "and teardown never ran for it either" "$(tdcalls w-ship)" "0"
mkhealth "$(sessrow w-ship local sid-9 4000001 2026-12-22T10:00:00Z term_a | jq -c '.live = null')"; run --apply --health "$H"
has "a flagged row with no live part: BLOCKED dup-tie" "$(rowof BLOCKED w-ship)" "dup-tie"
mkhealth "$(sessrow w-ship local sid-9 4000001 2026-12-22T10:00:00Z term_a | jq -c '.dup = false')"; run --apply --health "$H"
has "control: the same single row, not flagged, is REAPED" "$(rowof REAPED w-ship)" "removed"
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

# ==============================================================================================================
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
for f in 3600:5 45:0; do   # <seconds ahead>:<exit>
  ledger "$(worker w-pr w-pr "{\"statusAt\":\"$(iso $((NOW + ${f%:*})))\"}")"; printf '{"ranAt": %s, "keys": ["nudge|local|w-pr"]}\n' "$((NOW - 1200))" > "$CM_HOME/auto-reap-seen.json"; run --apply
  check "a statusAt ${f%:*} s in the future: exit ${f#*:}" "$RC" "${f#*:}"
done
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
for f in -600:5 15:0 9000:5; do   # the lane's own statusAt: older than the previous run, newer, far in the future
  printf '{"ranAt": %s, "keys": ["spawn|lanes.lead-z.queue"]}\n' "$NOW" > "$CM_HOME/auto-reap-seen.json"
  jq --arg t "$(iso $((NOW + ${f%:*})))" '.lanes["lead-z"].statusAt = $t' "$L" > "$ROOT/x" && mv "$ROOT/x" "$L"; CM_NOW=$((NOW + 20)) run --apply
  check "a lanes.<lane>.queue SPAWN row, statusAt ${f%:*} s from the previous run: exit ${f#*:}" "$RC" "${f#*:}"
done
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
# a done lane with no PR. The 48 h clock, what resets it, the saved reports, and every way the copy can fail
DAY="$(iso "$NOW" | cut -c1-10)"; mkwt n1; DDIR() { printf "salvage/%s/%s/%s-%s" "${2:-$ME0}" "$1" "$DAY" "$(git -C "$ROOT/w/$1" rev-parse HEAD | cut -c1-12)"; }; ME0="$(hostname -s 2>/dev/null || hostname)"
# nolane <name> <hours since done> [ledger extras] [class]: a lane with no PR, cm:done, one report file, quiet since before it was done
nolane() {
  reset; classify "$(item "$1" "${4:-done-selfreported}" "" "${5:-local}" $(( ($2 + 2) * 60 )))"; comments "$(cmt "$1" 'cm:done report written' "${5:-local}")"; printf 'cm:done report written' > "$FAKE/comment/$1"
  mkdir -p "$ROOT/w/$1/.agents/research/sub"; printf 'findings: the cache is warm\n' > "$ROOT/w/$1/.agents/research/sub/notes.md"; printf 'plan\r\n' > "$ROOT/w/$1/.agents/research/a plan.md"
  ledger "$(worker "$1" "$1" "$(jq -cn --arg h "${5:-local}" --arg t "$(iso $((NOW - $2 * 3600)))" --arg g "$(git -C "$ROOT/w/$1" rev-parse HEAD)" --argjson x "${3:-{\}}" '{host: $h, doneAt: $t, doneHead: $g} + $x')")"
  printf '0\n  path           x\n  repo           AcmeOrg/acme-app\n  pr             none (--allow-no-pr: approved kill-list item)\nok\n' > "$FAKE/td/$1.dry"
}
onremote() { git -C "$BARE" ls-tree -r --name-only main | grep -c "^salvage/[^/]*/$1" | tr -d ' '; }
reset; classify "$(item n1 done-selfreported)"; comments "$(cmt n1 'cm:done x')"; ledger "$(worker n1 n1)"
run; has "no PR, first sight, dry run: WAIT, the clock is not written" "$(rowof WAIT n1)" "starts at the next --apply"
check "dry run: no doneAt" "$(jq -r '.workers.n1.doneAt // "none"' "$L")" "none"
run --apply; has "no PR, first sight: WAIT with the time it is due" "$(rowof WAIT n1)" "reap at $(iso $((NOW + 48 * 3600)))"
check "the clock and the commit are on the ledger row" "$(jq -r '.workers.n1 | "\(.doneAt) \(.doneHead)"' "$L")" "$(iso "$NOW") $(git -C "$ROOT/w/n1" rev-parse HEAD)"
nolane n1 47; run --apply; has "47 h: WAIT" "$(rowof WAIT n1)" "no PR: reap at"; check "47 h: teardown never called" "$(tdcalls n1)" "0"
# no salvage repo is configured: listed, never removed
for cfg in unset none; do
  { cat "$HERE/fixtures/config.test.yaml"; printf 'reap:\n  apply: true\n'; [ $cfg = unset ] || printf '  salvage_repo: none\n'; } > "$ROOT/config-$cfg.yaml"
  nolane n0 49; CM_CONFIG="$ROOT/config-$cfg.yaml" run --apply
  has "salvage_repo $cfg: the lane is listed" "$(rowof BLOCKED n0)" "salvage: done with no PR, and no salvage repo is configured"
  check "salvage_repo $cfg: nothing pushed, teardown never called" "$(onremote n0)$(tdcalls n0)" "00"
done
check "no salvage repo is named in the script or the example config" "$(grep -hE 'salvage_repo' "$AR" "$SKILL/config.example.yaml" | grep -cE '[A-Za-z0-9-]+/[a-z0-9-]*(research|reports)')" "0"
nolane n1 49; run
has "49 h, dry run: WOULD-SALVAGE" "$(rowof WOULD-SALVAGE n1)" "2 report file(s) to AcmeOrg/acme-reports $(DDIR n1)"
check "49 h, dry run: nothing pushed, nothing removed" "$(onremote n1)$(applied)" "00"
run --apply
has "49 h: SALVAGED, read back" "$(rowof SALVAGED n1)" "read back from the remote"
has "49 h: then REAPED" "$(rowof REAPED n1)" "removed"
check "the remote holds the exact bytes (a CRLF file too)" "$(git -C "$BARE" show "main:$(DDIR n1)/.agents/research/a plan.md" | od -c | head -1)" "$(printf 'plan\r\n' | od -c | head -1)"
check "only the report files were pushed" "$(onremote n1/)" "2"
check "teardown gets --allow-no-pr --salvage, the pushed HEAD and --to-trash and no other flag, on every call" "$(grep -c -- "--allow-no-pr --salvage --expect-head $(git -C "$ROOT/w/n1" rev-parse HEAD) --to-trash" "$FAKE/td.log")$(grep -cE -- '--(force-standing|accept|beads-unreadable|owner)' "$FAKE/td.log" | tr -d ' ')" "40"
nolane n1 49; run --apply; has "the same files again: nothing new to push, still verified and removed" "$(rowof REAPED n1)" "removed"
nolane n2 49 '{}' idle; run --apply; has "the agent has exited (the sweep says ask): the lane is still reaped" "$(rowof REAPED n2)" "removed"
nolane n3 49 '{}' done-selfreported box-b; run --apply; check "a remote lane's folder carries its host" "$(git -C "$BARE" ls-tree -r --name-only main | grep -c "^$(DDIR n3 box-b)/")" "2"
nolane n4 49; mv "$ROOT/w/n4/.agents" "$ROOT/n4-agents"; run --apply
has "no report files: BLOCKED salvage, the rule is no PR AND a saved report" "$(rowof BLOCKED n4)" "salvage: no report files"; check "no report files: teardown never called" "$(tdcalls n4)" "0"
nolane n1 49; printf 'other findings\n' > "$ROOT/w/n1/.agents/research/sub/notes.md"; BEFORE="$(git -C "$BARE" rev-parse main)"; run --apply
has "the same folder with other files is there already: BLOCKED, never mixed or overwritten" "$(rowof BLOCKED n1)" "with other files"; check "and the remote did not move, nothing was removed" "$([ "$(git -C "$BARE" rev-parse main)" = "$BEFORE" ] && echo same)$(applied)" "same0"
nolane n1 49; mv "$ROOT/w/n1/.agents/research/sub" "$ROOT/n1-sub"; run --apply
has "a subset of what is there is another set too" "$(rowof BLOCKED n1)" "with other files"
# the clock starts again when the lane went back to work
again() { run --apply; has "clock reset ($1): WAIT, a new 48 h" "$(rowof WAIT n5)" "$2"; check "clock reset ($1): doneAt is now, teardown never called" "$(jq -r .workers.n5.doneAt "$L")$(tdcalls n5)" "$(iso "$NOW")0"; }
nolane n5 49; git -C "$ROOT/w/n5" commit -q --allow-empty -m more --no-gpg-sign; again "a new commit" "a new commit"
nolane n5 49; transcript n5 3600; again "the transcript was written an hour ago" "activity after"
transcript n5 999999; touch_ago "$HOME/.claude/projects/$(slug n5)/s/subagents/agent-1.jsonl" 3600; nolane n5 49; again "a subagent wrote an hour ago" "activity after"; mv "$HOME/.claude/projects/$(slug n5)" "$ROOT/n5-tr"
nolane n5 49; classify "$(item n5 done-selfreported "" local 60)"; again "output an hour ago" "activity after"
nolane n5 49 '{"doneAt":"soon"}'; again "a doneAt that is not a time" "not a time"
nolane n5 49; comments "$(cmt n5 'cm:working on it again | cm:done earlier')"; run --apply
check "clock reset (the state is no longer cm:done): doneAt is dropped" "$(jq -r '.workers.n5.doneAt // "none"' "$L")$(tdcalls n5)" "none0"
nolane n5 49; classify "$(item n5 running)"; comments "$(cmt n5 'cm:working')"; run --apply
check "clock reset for a lane the sweep no longer lists" "$(jq -r '.workers.n5.doneAt // "none"' "$L")" "none"
nolane n5 49 "{\"asleepBy\":\"auto-reap\",\"asleepAt\":\"$(iso $((NOW - 3600)))\"}"; classify "$(item n5 idle "" local 60)"; run --apply
has "this script closing the session itself does not start the clock again" "$(rowof REAPED n5)" "removed"
nolane n5 49; classify "$(item n5 done-selfreported "" local 60 | jq -c '.idleMinutes = null')"; run --apply
has "no activity source at all: BLOCKED, never read as quiet" "$(rowof BLOCKED n5)" "activity cannot be read"
# what keeps the reports, and the lane, where they are
kept() { # <label> <category> <words>: BLOCKED, nothing on the remote, nothing removed
  run --apply; has "$1: BLOCKED $2" "$(rowof BLOCKED n6)" "$2: "; has "$1: the row says why" "$(rowof BLOCKED n6)" "$3"
  check "$1: nothing pushed, nothing removed" "$(onremote n6)$(applied)" "00"; }
SEC="ghp_$(printf 'Ab3%.0s' 1 2 3 4 5 6 7 8 9 10 11 12)"
nolane n6 49; printf 'token %s\n' "$SEC" > "$ROOT/w/n6/.agents/research/s.md"; kept "a secret in a report" secret "token_prefix"
lacks "the secret itself is never printed" "$OUT" "$SEC"; rm -f -- "$ROOT/w/n6/.agents/research/s.md"
# a report may name a home folder, a dot-env file or a brief path: that is not a credential, so it is saved (the publish gate for free text still refuses it elsewhere)
nolane n8 49; printf 'see /home/dev/x/y, ~/notes and .env, briefs/b1.md\n' > "$ROOT/w/n8/.agents/research/paths.md"; run --apply
has "a report that names a home path, .env and a briefs/ path is SALVAGED, not blocked" "$(rowof SALVAGED n8)" "read back"; rm -f -- "$ROOT/w/n8/.agents/research/paths.md"
nolane n6 49; printf 'ENCRYPTION_KEY=zk3Rt9vLq2Xw\n' > "$ROOT/w/n6/.agents/research/.env"; kept "a .env file by name (its content is not judged)" secret "publish_gate"; rm -f -- "$ROOT/w/n6/.agents/research/.env"
for nm in prod.env .envrc secrets/x.md server.pem id.key mc.env; do
  nolane n6 49; mkdir -p "$ROOT/w/n6/.agents/research/$(dirname "$nm")"; printf 'x\n' > "$ROOT/w/n6/.agents/research/$nm"; kept "a secrets-named file ($nm)" secret "publish_gate"; rm -rf -- "${ROOT:?}/w/n6/.agents/research/${nm%%/*}"
done
nolane n6 49; mkdir -p "$ROOT/w/n6/.agents/research/cfg"; printf 'x\n' > "$ROOT/w/n6/.agents/research/cfg/.env.production"; kept "a .env.production file in a sub folder" secret "publish_gate"; rm -f -- "$ROOT/w/n6/.agents/research/cfg/.env.production"
SHY="$(printf 'ghp_Ab3Ab3Ab3Ab3\302\255Ab3Ab3Ab3Ab3Ab3Ab3Ab3Ab3Ab3')"   # a token split by a soft hyphen (U+00AD): only the publish gate sees it
nolane n6 49; printf 'token %s\n' "$SHY" > "$ROOT/w/n6/.agents/research/s.md"; kept "a token split by a soft hyphen (the publish gate)" secret "publish_gate"; rm -f -- "$ROOT/w/n6/.agents/research/s.md"
nolane n6 49; printf 'the password is hunter2hunter2\n' > "$ROOT/w/n6/.agents/research/s.md"; kept "a plain password sentence (the publish gate)" secret "publish_gate"; rm -f -- "$ROOT/w/n6/.agents/research/s.md"
nolane n6 49; : > "$ROOT/w/n6/.agents/research/$SEC"; kept "a secret in a file NAME" secret "token_prefix"; lacks "the name is never printed" "$OUT" "$SEC"; rm -f -- "$ROOT/w/n6/.agents/research/$SEC"
nolane n6 49; printf 'token %s\n' "$SEC" | gzip > "$ROOT/w/n6/.agents/research/log.gz"; kept "a token inside a gzip" salvage "not plain UTF-8 text"; rm -f -- "$ROOT/w/n6/.agents/research/log.gz"
nolane n6 49; printf 'token %s\n' "$SEC" | iconv -t UTF-16LE > "$ROOT/w/n6/.agents/research/u16.md"; kept "a token in UTF-16" salvage "not plain UTF-8 text"; rm -f -- "$ROOT/w/n6/.agents/research/u16.md"
nolane n6 49; printf 'caf\351\n' > "$ROOT/w/n6/.agents/research/l1.md"; kept "a file that is not UTF-8" salvage "not plain UTF-8 text"; rm -f -- "$ROOT/w/n6/.agents/research/l1.md"
nolane n6 49; ln -s /etc "$ROOT/w/n6/.agents/plans"; kept "a report folder that is a symlink" salvage "symlink"; rm -f -- "$ROOT/w/n6/.agents/plans"
nolane n6 49; ln -s /etc/hostname "$ROOT/w/n6/.agents/research/l"; kept "a symlink inside the reports" salvage "symlink"; rm -f -- "$ROOT/w/n6/.agents/research/l"
nolane n6 49; : > "$ROOT/w/n6/.agents/research/a"$'\n'"b"; kept "a newline in a name" salvage "newline"; rm -f -- "$ROOT/w/n6/.agents/research/a"$'\n'"b"
nolane n6 49; chmod 000 "$ROOT/w/n6/.agents/research/sub"; kept "an unreadable report folder" salvage "could not be copied whole"; chmod 755 "$ROOT/w/n6/.agents/research/sub"
for how in 'exit 1' '"$REALTAR" "$@" | head -c 700'; do
  nolane n6 49; printf '#!/usr/bin/env bash\ncase "$*" in *-cf*) %s ;; *) exec "$REALTAR" "$@" ;; esac\n' "$how" > "$ROOT/bin/tar"; chmod +x "$ROOT/bin/tar"
  REALTAR="$(PATH="${PATH#*:}" command -v tar)" kept "a failed or short archive ($how)" salvage "could not be copied whole"; rm -f -- "$ROOT/bin/tar"
done
nolane n6 49; echo PUBLIC > "$FAKE/visibility"; kept "a salvage repo that is not private" salvage "not proven to be a private repo"
# the user's git config rewrites the salvage address to another repo, for the clone and the push, or for the push only
OTH="$ROOT/other.git"; git init -q --bare -b main "$OTH"; git -C "$ROOT/seed" push -q "$OTH" main; i=0
for key in insteadOf pushInsteadOf; do
  i=$((i + 1)); printf '[url "%s"]\n\t%s = %s\n[user]\n\tname = Rewriter\n' "$OTH" "$key" "$BARE" > "$ROOT/rewrite-$i"
  nolane "rw$i" 49; GIT_CONFIG_GLOBAL="$ROOT/rewrite-$i" run --apply
  has "a $key rule of the user's config: ignored, SALVAGED" "$(rowof SALVAGED "rw$i")" "read back"
  check "a $key rule: the reports are in the configured repo, none in the other" "$(onremote "rw$i")$(git -C "$OTH" ls-tree -r --name-only main | grep -c salvage | tr -d ' ')" "20"
done
# with the settings of its own taken away, the address git resolves is another one: refused, nothing pushed anywhere
mkdir -p "$ROOT/mut4/scripts"; find "$SKILL/scripts" -maxdepth 1 -type f -exec cp {} "$ROOT/mut4/scripts/" \;; perl -0pi -e 's/export GIT_CONFIG_GLOBAL="\$f" GIT_CONFIG_NOSYSTEM=1/:/' "$ROOT/mut4/scripts/auto-reap.sh"
nolane n6 49; AR_RUN="$ROOT/mut4/scripts/auto-reap.sh" GIT_CONFIG_GLOBAL="$ROOT/rewrite-2" kept "a rewrite that still applies" salvage "another address"; check "a rewrite that still applies: nothing in the other repo" "$(git -C "$OTH" ls-tree -r --name-only main | grep -c salvage | tr -d ' ')" "0"
nolane n6 49; printf '#!/bin/sh\nexit 1\n' > "$BARE/hooks/pre-receive"; chmod +x "$BARE/hooks/pre-receive"; kept "a refused push" salvage "refused"
# the remote accepts the push and then goes back to the old commit
undo_push() { printf '#!/bin/sh\nread -r old new ref\ngit update-ref "$ref" "$old"\n' > "$BARE/hooks/post-receive"; chmod +x "$BARE/hooks/post-receive"; }
nolane n6 49; undo_push; kept "a push the remote does not hold afterwards" salvage "does not hold exactly these files"
nolane n6 49; CM_REAP_SALVAGE_URL="$ROOT/no-such.git" kept "no clone" salvage "clone"
nolane n6 49; printf 'cm:working again' > "$FAKE/comment/n6"; run --apply
has "the live comment left cm:done since the discovery: WAIT" "$(rowof WAIT n6)" "not cm:done"; check "and nothing is pushed or removed" "$(onremote n6)$(applied)" "00"
nolane n6 49; printf '3\nREFUSED:\n  - dirty tree (1 paths): save with git diff before anything\n' > "$FAKE/td/n6.dry"; kept "teardown refuses (its gates stay)" dirty "dirty tree"
nolane n6 49; rm -f -- "$FAKE/td/n6.dry"; kept "teardown finds a merged PR after all" teardown "no PR"
nolane n6 49 '{"standing":true}'; run --apply; check "a standing lane with cm:done and no PR is never touched" "$(tdcalls n6)$(onremote n6)" "00"
nolane p-np 49; touch "$FAKE/plugly-down"; td_set p-np dry 3 "$DOWNREF"; run --apply; has "down, a lane with no PR: BLOCKED" "$(rowof BLOCKED p-np)" "Plugly does not answer"
# the last look before teardown --apply: <cmd> runs when the remote is read for the second time, after the push and every other check
REALGIT="$(command -v git)"; export REALGIT
last_look() { # <label> <category> <words> <cmd>
  nolane "$LL" 49; printf '%s\n' "$4" > "$FAKE/onread"; : > "$FAKE/reads"; cp "$ROOT/git.wrap" "$ROOT/bin/git"; run --apply; mv "$ROOT/bin/git" "$ROOT/git.off"
  has "last look ($1): the reports were pushed first" "$(rowof SALVAGED "$LL")" "read back"; has "last look ($1): BLOCKED $2" "$(rowof BLOCKED "$LL")" "$2: $3"
  check "last look ($1): --apply never ran" "$(applied)" "0"; }
printf '#!/usr/bin/env bash\ncase "$*" in *" fetch -q --depth 1 "*) echo x >> "$FAKE/reads"; [ "$(grep -c x "$FAKE/reads")" != 2 ] || PATH="${PATH#*:}" bash "$FAKE/onread" ;; esac\nexec "$REALGIT" "$@"\n' > "$ROOT/git.wrap"; chmod +x "$ROOT/git.wrap"
# a lead's row that reaches the folder through a symlink is written after the lane was planned (the hook runs on the first teardown dry run)
nolane l0 49; ln -sfn "$ROOT/w/l0" "$ROOT/l0-link"; printf 'jq --arg p "%s" %s "%s" > "%s" && mv "%s" "%s"\n' "$ROOT/l0-link" "'.workers[\"w-lead-late\"] = {path: \$p, host: \"local\", standing: true, state: \"running\"}'" "$L" "$FAKE/lx" "$FAKE/lx" "$L" > "$FAKE/td/l0.hook"; run --apply
has "a standing row through a symlink, written during the run: BLOCKED standing, named" "$(rowof BLOCKED l0)" "standing: the ledger rows for this folder changed (w-lead-late)"; check "and --apply never ran" "$(applied)" "0"
LL=l1 last_look "a report edited after the push" salvage "the report files changed after they were pushed" "echo more >> '$ROOT/w/l1/.agents/research/a plan.md'"
LL=l2 last_look "a commit made after the push" other "HEAD changed after the reports were pushed" "git -C '$ROOT/w/l2' commit -q --allow-empty -m late --no-gpg-sign"
LL=l3 last_look "the remote lost the push" salvage "the pushed copy could not be read again" "git -C '$BARE' update-ref refs/heads/main main~1"
# the last look itself used up the time: the clock moves on while the remote is read again
nolane l4 49; echo "echo $((NOW + 460)) > '$FAKE/clock'" > "$FAKE/onread"; : > "$FAKE/reads"; cp "$ROOT/git.wrap" "$ROOT/bin/git"
mkdir -p "$ROOT/mut7/scripts"; cp "$(dirname "${AR_RUN:-$AR}")"/* "$ROOT/mut7/scripts/" 2>/dev/null; perl -0pi -e 's/then printf .%s\\n. "\$CM_NOW"; else/then cat "\$FAKE\/clock" 2>\/dev\/null || printf "%s\\n" "\$CM_NOW"; else/' "$ROOT/mut7/scripts/auto-reap.sh"
AR_RUN="$ROOT/mut7/scripts/auto-reap.sh" run --apply; mv "$ROOT/bin/git" "$ROOT/git.off"; rm -f -- "$FAKE/clock"
has "no time left after the last look: DEFERRED" "$(rowof DEFERRED l4)" "after the last look"; check "and --apply never ran" "$(applied)" "0"
nolane n6 49; cp "$FAKE/td/n6.dry" "$FAKE/td/n6.dry.second"; printf 'printf late > "%s"\n' "$ROOT/w/n6/.agents/research/late.md" > "$FAKE/td/n6.hook"; run --apply
has "a report written after the copy: BLOCKED, not removed" "$(rowof BLOCKED n6)" "changed after they were pushed"; check "so --apply never ran" "$(applied)" "0"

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
comments "$(cmt w-nopr 'cm:pushed x')"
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
# host names: one lane listed under both names is one lane; two addresses that share a first number are two machines
reset; classify "$(item r1 done-merged MERGED box-b)" "$(item r1 done-merged MERGED box-b-alias)"; ledger "$(worker w-r1 r1 '{"host":"box-b-alias"}')"
jq '.hosts = {"box-b": {"hostname": "remote-1"}, "box-b-alias": {"sshTarget": "me@10.0.0.7", "hostname": "remote-1"}}' "$L" > "$FAKE/x" && mv "$FAKE/x" "$L"; run --apply
check "one lane listed under two names of one remote: one REAPED row, no other" "$(printf '%s\n' "$OUT" | grep -c ' r1 ')$(printf '%s\n' "$OUT" | grep -c '^REAPED r1 ')" "11"
reset; classify "$(item r1 done-merged MERGED box-b)" "$(item r2 done-merged MERGED box-b-alias)"
ledger "$(worker w-r1 r1 '{"host":"box-b"}')" "$(worker w-r2 r2 '{"host":"box-b-alias"}')"; jq '.hosts = {"box-b": {"sshTarget": "me@100.64.0.1"}, "box-b-alias": {"sshTarget": "me@100.64.0.2"}}' "$L" > "$FAKE/x" && mv "$FAKE/x" "$L"
for n in r1 r2; do echo 1 > "$FAKE/td/$n.sleep"; done; run --apply --slow-s 60
HM() { (unset CM_CONFIG; CM_CONFIG="$1"; export CM_CONFIG; . "$SKILL/scripts/lib.sh"; cm_host_map "$L" | jq -r '"\(.["a.example.com"]) \(.["a.other.net"])"'); }
echo '{"workers":{"x":{"host":"a.example.com"},"y":{"host":"a.other.net"}}}' > "$ROOT/two.json"; L0="$L"; L="$ROOT/two.json"
check "one first label, two domains: two machines" "$(HM "$ROOT/config.yaml")" "a.example.com a.other.net"
printf '\nhealth: { host_aliases: { a.example.com: [a.other.net] } }\n' | cat "$HERE/fixtures/config.test.yaml" - > "$ROOT/config-alias.yaml"
check "health.host_aliases says they are one: one machine" "$(HM "$ROOT/config-alias.yaml")" "a.example.com a.example.com"
printf '\nhosts: { per_host: { a.example.com: { hostname: a.other.net } } }\n' | cat "$HERE/fixtures/config.test.yaml" - > "$ROOT/config-hn.yaml"
check "hosts.per_host.<h>.hostname says so: one machine" "$(HM "$ROOT/config-hn.yaml")" "a.example.com a.example.com"
echo '{"workers":{"x":{"host":"a.example.com"},"y":{"host":"a.other.net"}},"hosts":{"a.example.com":{"sshTarget":"me@10.0.0.7"},"a.other.net":{"sshTarget":"you@10.0.0.7"}}}' > "$L"
check "one ssh target: one machine" "$(HM "$ROOT/config.yaml")" "a.example.com a.example.com"; L="$L0"
check "two addresses with the same first number are two machines, in parallel" "$(awk '/^start / { s++ } /^end / && s < 2 { e++ } END { print (e == 0 ? "parallel" : "serial") }' "$FAKE/td.order")" "parallel"
reset; classify "$(item a1 done-merged MERGED)" "$(item a2 done-merged MERGED)"; ledger "$(worker w-a1 a1)" "$(worker w-a2 a2)"
run --apply --budget 501
check "a deadline over 500 s is refused (the caller's timeout is 600 s), nothing done" "$RC$(wc -l < "$FAKE/td.log" | tr -d ' ')" "20"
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
# the clock can be moved while the script runs: $FAKE/clock, once it is there, is the time
clk() { CM_NOW_FILE="$FAKE/clock" run "$@"; }
dl() { rm -f -- "$FAKE/clock" "$FAKE/slowread" "$FAKE/lateclock" "$FAKE/closelost" "$FAKE/reached"; reset; classify "$(item w-open done-merged MERGED)"; ledger "$(worker w-open w-open)"; sess w-open term_1 "$EMPTY_PROMPT"; }
blockers() { jq -r '.workers["w-open"].reapBlocker // "none"' "$L"; }
# the slow pane read: 3 s are left, the read takes 40, the deadline passes meanwhile
dl; echo "$((NOW + 4))" > "$FAKE/slowread"; T0=$SECONDS; clk --apply --budget 3; EL=$((SECONDS - T0))
check "the slow pane read was reached" "$([ -e "$FAKE/reached" ] && echo reached)" "reached"; check "and cut off (a full read takes 40 s)" "$([ "$EL" -lt 38 ] && echo cut || echo "took $EL")" "cut"
has "a pane read cut off at the deadline: DEFERRED" "$(rowof DEFERRED w-open)" "ran out while this lane was read"; check "no session-busy row, no reapBlocker, no close" "$(rowof BLOCKED w-open)$(blockers)$(grep -c 'terminal close' "$FAKE/cli.log" | tr -d ' ')" "none0"
# the reads work, but at the end less than one full close timeout is left
dl; echo "$((NOW + 440))" > "$FAKE/lateclock"; clk --apply --budget 480
has "40 s left, a close needs 60: DEFERRED" "$(rowof DEFERRED w-open)" "a close needs 60s"; check "and no terminal is closed, no blocker written" "$(grep -c 'terminal close' "$FAKE/cli.log" | tr -d ' ')$(blockers)" "0none"
dl; echo "$((NOW + 415))" > "$FAKE/lateclock"; clk --apply --budget 480; has "65 s left: the close runs" "$(rowof CLOSED-SESSION w-open)" "term_1"
dl; touch "$FAKE/closelost"; run --apply
has "a close that landed but whose answer was lost: CLOSED-SESSION" "$(rowof CLOSED-SESSION w-open)" "term_1"; check "the ledger is not left running, no blocker" "$(state_of w-open)$(blockers)" "asleepnone"
pset; run --apply --budget 45; has "saved tabs, 45 s left: not closed" "$(rowof WAIT s-1)" "the deadline is used up"; check "and nothing was sent" "$(closes)" "0"
# the teardown dry run gets the time left, not a floor of 30 s; timeout is a shim that writes down the limit it was given
printf '#!/usr/bin/env bash\ncase "$2" in */teardown) echo "$1" >> "$FAKE/limits" ;; esac\nexec "%s" "$@"\n' "$(command -v timeout)" > "$ROOT/bin/timeout"; chmod +x "$ROOT/bin/timeout"
dl; td_set w-open dry 124 ""; ledger "$(worker w-open w-open)" "$(worker w-lead9 w-lead9 '{"standing":true,"beadsEpic":"x-1"}')"; td_set w-lead9 retire 124 ""; mkwt w-lead9; : > "$FAKE/limits"; run --apply --budget 10
check "10 s left: every teardown dry run is capped at 10 s" "$(sort -u "$FAKE/limits" | tr '\n' ' ')" "10 "
has "a dry run cut off: DEFERRED" "$(rowof DEFERRED w-open)" "cut off at the 10s deadline"; has "a lead's retire check cut off: DEFERRED" "$(rowof DEFERRED w-lead9)" "retire check was cut off"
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
# #366 item 5: the deadline also covers the close of a terminal. These cases use the real clock (the deadline passes DURING the run).
printf '#!/usr/bin/env bash\nunset CM_NOW\nexec bash "$AR_REAL" "$@"\n' > "$ROOT/bin/ar-realclock"; export AR_REAL="$AR"
RN="$(date +%s)"; HGEN=$((RN - 30)); SESS_T=$(( (RN - 3000) * 1000 ))
reset; GEN=$((RN - 30)); classify "$(item w-open done-merged MERGED)"; comments; ledger "$(worker w-open w-open)"; mkhealth
sess w-open term_1 "$EMPTY_PROMPT" "$SESS_T"; echo 10 > "$FAKE/td/w-open.sleep"
AR_RUN="$ROOT/bin/ar-realclock" run --apply --budget 8 --health "$H"
has "a lane whose dry run used up the deadline: DEFERRED (the run says so)" "$(rowof DEFERRED w-open)" "teardown dry run was cut off at the 8s deadline"
check "and no terminal was closed after the deadline" "$(grep -c 'terminal close' "$FAKE/cli.log" | tr -d ' ')" "0"
# a close needs a FULL close timeout (60s) left, else it is deferred: a close that lands late must not be recorded as refused
reset; GEN=$((RN - 30)); classify "$(item w-open done-merged MERGED)"; comments; ledger "$(worker w-open w-open)"; mkhealth
sess w-open term_1 "$EMPTY_PROMPT" "$SESS_T"
AR_RUN="$ROOT/bin/ar-realclock" run --apply --budget 20 --health "$H"
has "less than a full close timeout left: the close is DEFERRED" "$(rowof DEFERRED w-open)" "a close needs 60s"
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
unset GEN HGEN SESS_T RN AR_REAL
reset; classify "$(item a1 done-merged MERGED)"; ledger "$(worker w-a1 a1)"
run --apply --host box-z
check "--host box-z (a machine with no lane): exit 0, nothing reaped or deferred, teardown never called" "$RC$(printf '%s\n' "$OUT" | grep -c '^REAPED \|^DEFERRED ')$(wc -l < "$FAKE/td.log" | tr -d ' ')" "000"
run --apply
check "control: the same fixtures without --host reap the lane" "$(printf '%s\n' "$OUT" | grep -c '^REAPED a1 ')" "1"
check "no yes/no grep reads a pipe (under pipefail a match can be lost, and a busy pane would read as idle)" "$(grep -v '^ *#' "$AR" | grep -cE '\| *grep -[A-Za-z]*q')" "0"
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
  if ! bash -n "$M" 2>/dev/null; then bad "mutant $1" "the edit broke the syntax, so it proves nothing"; return; fi
  cp "$AR" "$M.good"; MUT_ARGS=(); reset; "$3"; AR_RUN="$M.good" run --apply ${MUT_ARGS[@]+"${MUT_ARGS[@]}"}; unset AR_RUN
  if ! eval "$4"; then bad "mutant $1" "the unbroken script fails this case"; return; fi
  MUT_ARGS=(); reset; "$3"; AR_RUN="$M" run --apply ${MUT_ARGS[@]+"${MUT_ARGS[@]}"}
  if eval "$4"; then bad "mutant $1" "the mutated script still gave the right answer"; else ok "mutant $1 is caught"; fi
  unset AR_RUN
}
m_main() { classify "$(jq -cn --arg p "$REPO" '{host: "local", name: "repo-main", path: $p, class: "done-merged", idleMinutes: 100, pr: {number: 1, state: "MERGED"}}')"; ledger "$(jq -cn --arg p "$REPO" '{key: "w-main", value: {path: $p, standing: false, state: "done"}}')"; }
mutant "a main checkout is sent to teardown" 's/case "\$\{kind%% \*\}" in/case linked in/' m_main '[ "$(tdcalls repo)" = 0 ]'
m_stand() { classify "$(item w-odd done-merged MERGED)"; ledger "$(worker w-odd w-odd '{"standing":"yes"}')"; }
mutant "a standing ledger row is sent to teardown" 's/\[ "\$standing" != false \] && \{ blk/[ "\$standing" = never ] \&\& { blk/' m_stand '[ "$(tdcalls w-odd)" = 0 ]'
m_closed() { classify "$(item w-closed done-selfreported CLOSED)"; ledger "$(worker w-closed w-closed)"; comments "$(cmt w-closed 'cm:done x')"; }
mutant "a closed PR is taken for no PR" 's/\{ \[ -z "\$pr" \] &&/{/' m_closed '[ -n "$(rowof BLOCKED w-closed)" ]'
m_order() { classify "$(item w-open done-merged MERGED)"; ledger "$(worker w-open w-open)"; sess w-open term_1 "$EMPTY_PROMPT"; td_set w-open dry 3 "REFUSED:
  - terminal term_1 runs agent 'claude': pass --close-handle term_1 to close it
  - dirty tree (3 paths): save with git diff before anything"; }
mutant "a session is closed before the other refusals are read" 's/if \[ -n "\$others" \]; then reason=/if false; then reason=/' m_order '[ "$(grep -c "terminal close" "$FAKE/cli.log")" = 0 ]'
m_idle() { classify "$(item w-open done-merged MERGED)"; ledger "$(worker w-open w-open)"; sess w-open term_1 "$EMPTY_PROMPT" null; }
mutant "a missing lastOutputAt counts as idle" "s/case \"\\\$last\" in ''\\|\\*\\[!0-9\\]\\*\\|0\\) printf '%s\\\\tbusy\\\\n' \"\\\$hnd\"; continue ;; esac/last=1/" m_idle '[ "$(grep -c "terminal close" "$FAKE/cli.log")" = 0 ]'
m_bg() { classify "$(item w-open done-merged MERGED)"; ledger "$(worker w-open w-open)"; sess w-open term_1 $'1 background task running\n│ >  │'; }
mutant "a background task does not make a session busy" 's/&& ! grep -qiE "\$BG_RE" <<<"\$\(tail -n 6 <<<"\$scr"\)"//' m_bg '[ "$(grep -c "terminal close" "$FAKE/cli.log")" = 0 ]'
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
m_sym() { classify "$(item w-real done-merged MERGED)"; ln -sfn "$ROOT/w/w-real" "$ROOT/w-link"; ledger "$(worker w-real w-real)" "$(jq -cn --arg p "$ROOT/w-link" '{key: "w-lead-link", value: {path: $p, standing: true, state: "running"}}')"; }
mutant "a standing row through a symlink is not seen" 's/select\(\.real == \$rp and/select(.path == \$rp and/' m_sym '[ "$(tdcalls w-real)" = 0 ]'
m_in() { classify "$(item b1 done-merged MERGED box-b)" "$(item b2 done-merged MERGED box-b)"; ledger "$(worker w-b1 b1 '{"host":"box-b"}')" "$(worker w-b2 b2 '{"host":"box-b"}')"; }
mutant "an ssh eats the rest of the lane list" 's/read -r c <&3; do (.*?) done 3< "\$TMP\/cands.ndjson"/read -r c; do $1 done < "\$TMP\/cands.ndjson"/' m_in '[ "$(printf "%s\n" "$OUT" | grep -c "^REAPED")" = 2 ]'
m_n() { nolane n7 49; }
m_sec() { nolane n7 49; printf 'token %s\n' "$SEC" > "$ROOT/w/n7/.agents/research/s.md"; }
mutant "a secret does not stop the push" 's/1\) blk secret .*?return ;;/1) ;;/' m_sec '[ "$(onremote n7)$(applied)" = 00 ]'
rm -f -- "$ROOT/w/n7/.agents/research/s.md"
m_shy() { nolane n7d 49; printf 'token %s\n' "$SHY" > "$ROOT/w/n7d/.agents/research/s.md"; }
mutant "the publish gate is not asked" 's/! cm_text_has_credential < "\$f" \|\|/true ||/' m_shy '[ "$(onremote n7d)$(applied)" = 00 ]'
printf '#!/bin/sh\nexit 0\n' > "$ROOT/mut/scripts/scan-secrets.sh"   # a scan whose output was lost
mutant "a lost scan reads as clean" 's/elif \[ "\$rc" != 0 \] \|\| .*? then return 2; fi/fi/' m_n 'printf "%s" "$(rowof BLOCKED n7)" | grep -q "did not read every"'
cp "$SKILL/scripts/scan-secrets.sh" "$ROOT/mut/scripts/"
m_gz() { nolane n7b 49; printf 'token %s\n' "$SEC" | gzip > "$ROOT/w/n7b/.agents/research/log.gz"; }
mutant "a file the scan cannot see into passes" 's/(iconv -f UTF-8 [^\n]*) \|\| return 3/$1 || true/' m_gz '[ "$(applied)" = 0 ]'
m_47() { nolane n8a 47; }
mutant "the 48 h wait is skipped" 's/\$\(\(d \+ WAIT_H \* 3600\)\) \] \|\|/0 ] ||/' m_47 '[ "$(onremote n8a)$(applied)" = 00 ]'
m_act() { nolane n8b 49; classify "$(item n8b done-selfreported "" local 60)"; }
mutant "activity does not reset the clock" 's/\[ "\$act" -gt "\$base" \]/false/' m_act '[ "$(onremote n8b)$(applied)" = 00 ]'
m_cm() { nolane n8c 49; git -C "$ROOT/w/n8c" commit -q --allow-empty -m more --no-gpg-sign; }
mutant "a new commit does not reset the clock" 's/elif \[ "\$head" != "\$\(jq -r \.doneHead <<<"\$j"\)" \]/elif false/' m_cm '[ "$(onremote n8c)$(applied)" = 00 ]'
m_ver() { nolane n8d 49; undo_push; }
mutant "the remote is not compared" 's/\[ -n "\$got" \] && \[ "\$got" = [^\n]*/true/' m_ver '[ "$(rowof REAPED n8d)" = "" ]'
m_lnk() { nolane n9 49; ln -sfn /etc/hostname "$ROOT/w/n9/.agents/research/l"; }
mutant "a symlink in the reports is dropped silently" 's/\[ -z "\$o" \] \|\| exit 4/true/' m_lnk '[ "$(onremote n9)$(applied)" = 00 ]'
m_r1() { rset; sess s-1 term_1 "$EMPTY_PROMPT"; MUT_ARGS=(--health "$H"); }
mutant "a lane with a live agent gets its tabs closed" 's/\[ -z "\$at" \] \|\| \{ echo "a live agent/true || { echo "a live agent/' m_r1 '[ "$(closes)" = 1 ]'
m_r2() { rset; rhealth "$((NOW - 3000))"; MUT_ARGS=(--health "$H"); }
mutant "every run is a restart" 's/ and \$t > \$ref then/ then/' m_r2 '[ "$(closes)" = 0 ]'
m_r4() { rset; touch "$FAKE/nolist"; MUT_ARGS=(--health "$H"); export CM_LEDGER_BAK=/dev/null/none; }
mutant "a lost pending mark moves the restart mark on" 's/\|\| \{ lost=1;/|| {/' m_r4 '[ "$(jq -r .refs.local "$CM_HOME/auto-reap-seen.json")" = "$((NOW - 1200))" ]'
unset CM_LEDGER_BAK
m_r3() { rset; MUT_ARGS=(--health "$H"); }
mutant "a restart closes with --all" 's/--worktree "path:\$2" --dead/--worktree "path:\$2" --all/' m_r3 '[ "$(grep -c -- "--all" "$FAKE/cli.log")" = 0 ]'
m_lk() { ( flock -x 9; sleep 3 ) 9>>"$CM_HOME/auto-reap.flock" & sleep 1; }
mutant "the flock is never taken" 's/flock -n 9 \|\| \{/true || {/' m_lk '[ "$RC" = 4 ]'
wait 2>/dev/null
rm -f -- "${M:?}" "${M:?}.good"

echo "passed=$PASS failed=$FAIL"
[ "$FAIL" = 0 ]

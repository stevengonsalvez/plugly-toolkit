#!/usr/bin/env bash
# cm-test: rm-cleanup (its EXIT trap rm -rf-s its own mktemp dir; CM_TEST_KEEP_TMP=1 keeps it)
# auto-reap-real.sh (test): auto-reap.sh driving the REAL teardown.sh (no teardown stand-in) against throwaway git repos with a local bare
# origin and stubs for the Plugly CLI, gh, bd, and real processes this test starts itself (a stand-in named claude on its own pty). The cases the round 1 review asked for: a merged lane is removed; a lane with commits made after
# the PR head is not; a dirty lane is not; a parent of a live child is not; a main checkout is not; a lane with no ledger row is adopted and
# then removed. Nothing outside a mktemp dir is touched.
#
#   scripts/test/auto-reap-real.sh        # exit 0 when every case passes
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
export CM_TEST=1
unset CM_ORG CM_REPO CM_PROJECT CM_OWNER_NAME CM_OWNER_ID CM_TZ CM_TZ_LABEL CM_EXCLUDE_REPOS CM_ONLY_REPOS CM_PATH_MATCH CM_SELF_WORKTREE CM_SSH_TARGET CM_LEDGER CM_NOW CM_TEARDOWN
AR="$(cd "$HERE/.." && pwd)/auto-reap.sh"
ROOT="$(mktemp -d "${TMPDIR:-/tmp}/cm-reap-real.XXXXXX")" || { echo "cannot create a temp dir" >&2; exit 1; }
[ -n "$ROOT" ] && [ -d "$ROOT" ] || { echo "temp dir missing" >&2; exit 1; }
# PROCS: "<pid> <start time>" of each stand-in THIS run started, never read from a file. end_proc forgets the entry first and signals only
# while that pid still has that start time, so a pid that was ended and given to another process is never signalled.
PROCS=()
started() { LC_ALL=C ps -o lstart= -p "$1" 2>/dev/null; }
end_proc() { # <pid>
  local i e
  for i in ${PROCS[@]+"${!PROCS[@]}"}; do
    e="${PROCS[$i]}"; [ "${e%% *}" = "$1" ] || continue
    unset 'PROCS[i]'; [ "$(started "$1")" != "${e#* }" ] || kill -KILL "$1" 2>/dev/null
  done
}
trap 'for e in ${PROCS[@]+"${PROCS[@]}"}; do end_proc "${e%% *}"; done; [ "${CM_TEST_KEEP_TMP:-}" = 1 ] && echo "cm-test: CM_TEST_KEEP_TMP set, kept $ROOT" >&2 || rm -rf -- "${ROOT:?}"' EXIT
export HOME="$ROOT/home" CM_HOME="$ROOT/cmhome" CM_CONFIG="$ROOT/config.yaml"
mkdir -p "$HOME" "$CM_HOME" "$ROOT/bin"
{ cat "$HERE/fixtures/config.test.yaml"; printf 'reap:\n  apply: true\n  salvage_repo: AcmeOrg/acme-reports\n'; } > "$ROOT/config.yaml"
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
export CM_BD_CMD=cm-no-such-bd MC_TOKEN_FILE="$ROOT/no-mc-token" MC_QUIET=1

BARE="$ROOT/github.com/AcmeOrg/acme-app.git"; git init -q --bare -b main "$BARE"
M="$ROOT/main"; git init -q -b main "$M"; git -C "$M" remote add origin "$BARE"
git -C "$M" commit -q --allow-empty -m init --no-gpg-sign; git -C "$M" push -q origin main
git -C "$M" remote set-head origin main >/dev/null 2>&1 || true
M="$(cd "$M" && pwd -P)"
commit() { git -C "$1" commit -q --allow-empty -m "$2" --no-gpg-sign; }
tip() { git -C "$1" rev-parse HEAD; }
mkwt() { git -C "$M" worktree add -q -b "b-$1" "$ROOT/wt/$1" main >/dev/null 2>&1; commit "$ROOT/wt/$1" "work $1"; git -C "$ROOT/wt/$1" push -q origin "b-$1" >/dev/null 2>&1; (cd "$ROOT/wt/$1" && pwd -P); }

cat > "$ROOT/bin/gh" <<'G'
#!/usr/bin/env bash
[ "$1" != repo ] || { echo PRIVATE; exit 0; }
[ -z "${STUB_NOPR:-}" ] || { echo '[]'; exit 0; }
printf '[{"number":7,"state":"MERGED","headRefOid":"%s"}]\n' "$STUB_PR_HEAD"
G
# STUB_TERM: the lane has one open agent terminal of that handle until it is closed (closing ends the pty's process, as the real one does)
cat > "$ROOT/bin/orca-stub" <<'O'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$STUB_LOG"
[ -z "${STUB_DOWN:-}" ] || { echo '{"ok":false,"error":{"code":"runtime_unavailable"}}'; exit 1; }
term=""; [ -z "${STUB_TERM:-}" ] || [ -e "$STUB_LOG.closed" ] || term="$STUB_TERM"
case "$1 $2" in
  "terminal list") jq -cn --arg h "$term" '{ok:true,result:{terminals:(if $h == "" then [] else [{handle:$h,agentIdentity:"claude",lastOutputAt:1700000000000}] end)}}'; exit 0 ;;
  "terminal read") echo '{"ok":true,"result":{"terminal":{"source":"screen","tail":["done","> "]}}}'; exit 0 ;;
  "terminal close") [ -z "$STUB_START" ] || [ "$(LC_ALL=C ps -o lstart= -p "$STUB_PID" 2>/dev/null)" != "$STUB_START" ] || kill -TERM "$STUB_PID" 2>/dev/null; for _ in 1 2 3 4 5; do kill -0 "$STUB_PID" 2>/dev/null || break; sleep 1; done; : > "$STUB_LOG.closed"; echo '{"ok":true}'; exit 0 ;;
esac
case "$1 $2" in
  "worktree ps") jq -cn --arg p "$STUB_PATH" --arg c "${STUB_COMMENT:-}" '{result:{worktrees:[{path:$p,worktreeId:"r::x",displayName:"x",comment:$c,status:"idle",agents:[],childWorktreeIds:[],liveTerminalCount:0}]}}' ;;
  "worktree show") jq -cn --arg c "${STUB_COMMENT:-}" '{ok:true,result:{worktree:{comment:$c}}}' ;;
  "worktree rm") [ -z "${STUB_LATE:-}" ] || { d="$STUB_PATH"; [ -d "$d" ] || d="$(find "$HOME/.trash" -type d -name "${STUB_PATH##*/}-*" -prune)"; echo late > "$d/.agents/research/$STUB_LATE"; }   # a writer whose folder is the worktree, wherever it is now
    exec git -C "$STUB_MAIN" worktree remove "$STUB_PATH" ;;
esac
O
chmod +x "$ROOT/bin/gh" "$ROOT/bin/orca-stub"
export PATH="$ROOT/bin:$PATH" ORCA_CLI_COMMAND="$ROOT/bin/orca-stub" PLUGLY_CLI_COMMAND="$ROOT/bin/orca-stub" STUB_MAIN="$M" STUB_LOG="$ROOT/cli.log"

# agent <folder> <handle> <session id>: a stand-in claude on its own pty, running in that folder; sets APID
mkdir -p "$ROOT/ag"; mkfifo "$ROOT/quiet"; printf '#!/bin/bash\nexec 3<>"%s"\nwhile :; do read -r -u 3 _; done\n' "$ROOT/quiet" > "$ROOT/ag/claude"; chmod +x "$ROOT/ag/claude"
agent() {
  local _
  (cd / && PLUGLY_TERMINAL_HANDLE="$2" exec setsid script -qfc "cd '$1' && exec '$ROOT/ag/claude' --resume $3" /dev/null) </dev/null >/dev/null 2>&1 &
  APID=""; for _ in 1 2 3 4 5 6 7 8 9 10; do APID="$(bash "$HERE/../live-agent.sh" "$1" 2>/dev/null | cut -f1 | head -1)"; [ -z "$APID" ] || break; sleep 0.5; done
  [ -n "$APID" ] || { echo "cannot start the stand-in agent (util-linux script needed)" >&2; exit 1; }
  ASTART="$(started "$APID")"; PROCS+=("$APID $ASTART")
}

PASS=0; FAIL=0
ok() { PASS=$((PASS + 1)); printf 'PASS %s\n' "$1"; }
bad() { FAIL=$((FAIL + 1)); printf 'FAIL %s\n' "$1"; [ -n "${2:-}" ] && printf '     %s\n' "$2"; }
has() { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1" "\"$3\" not in: $(printf '%s' "$2" | head -4 | tr '\n' '|')" ;; esac; }
there() { if [ -d "$2" ] && git -C "$2" rev-parse HEAD >/dev/null 2>&1; then ok "$1"; else bad "$1" "missing: $2"; fi; }
gone() { if [ -e "$2" ]; then bad "$1" "still there: $2"; else ok "$1"; fi; }

# lane <name> <path> <ledger: yes|no> [class]: one lane through auto-reap.sh (--apply), the real teardown.sh underneath
lane() {
  local n="$1" p="$2" led="$3" cls="${4:-done-merged}" now
  now="$(date +%s)"
  jq -cn --argjson g "$((now - 20))" --arg n "$n" --arg p "$p" --arg c "$cls" \
    '{generatedAt: ($g | todate), items: [{host: "local", name: $n, path: $p, class: $c, idleMinutes: 4000, ownerSource: "none", pr: (if $ENV.STUB_NOPR then null else {number: 7, state: "MERGED"} end)}]}' > "$ROOT/c.json"
  jq -cn --argjson ms "$(( (now - 20) * 1000 ))" --arg p "$p" --arg c "${STUB_COMMENT:-cm:done}" \
    '{generatedAtMs: $ms, hosts: [{name: "local", reachable: true, truncated: false}], worktrees: [{host: "local", path: $p, worktreeId: "r::x", comment: $c, parentWorktreeId: null}]}' > "$ROOT/d.json"
  if [ "$led" = yes ]; then jq -cn --arg p "$p" --arg n "w-$n" --argjson x "${LANE_X:-null}" '{workers: {($n): ({path: $p, host: "local", standing: false, state: "done"} + $x)}, queue: {items: []}}' > "$CM_HOME/ledger.json"
  else echo '{"workers":{},"queue":{"items":[]}}' > "$CM_HOME/ledger.json"; fi
  jq -cn --argjson g "$((now - 20))" '{generatedAt: ($g | todate), sessions: [], hosts: []}' > "$CM_HOME/last-health.json"
  OUT="$(STUB_PATH="$p" bash "$AR" --apply --classify "$ROOT/c.json" --discover "$ROOT/d.json" --ledger "$CM_HOME/ledger.json" 2>&1)"
}

W1="$(mkwt ok)"; export STUB_PR_HEAD; STUB_PR_HEAD="$(tip "$W1")"
lane ok "$W1" yes
has "merged, clean, HEAD is the PR head: REAPED through the real teardown" "$OUT" "REAPED ok local"
gone "the worktree is gone" "$W1"

W2="$(mkwt late)"; STUB_PR_HEAD="$(tip "$W2")"; commit "$W2" "after the merge"; git -C "$W2" push -q origin HEAD
lane late "$W2" yes
has "a commit made after the PR head: BLOCKED unpushed, not removed" "$OUT" "BLOCKED late local unpushed:"
has "and the row names the lost commit" "$OUT" "made after the PR head"
there "the worktree is still there" "$W2"

W3="$(mkwt dirty)"; STUB_PR_HEAD="$(tip "$W3")"; echo scratch > "$W3/notes.txt"; git -C "$W3" add notes.txt
lane dirty "$W3" yes
has "a dirty tree: BLOCKED dirty, not removed" "$OUT" "BLOCKED dirty local dirty:"
there "the dirty worktree is still there" "$W3"

W4="$(mkwt parent)"; STUB_PR_HEAD="$(tip "$W4")"
STUB_COMMENT=$'cm:done\ncm:child kid-1 epic=t-1' lane parent "$W4" yes
has "a parent of a live child: BLOCKED children, not removed" "$OUT" "BLOCKED parent local children:"
there "the parent worktree is still there" "$W4"
unset STUB_COMMENT

STUB_PR_HEAD="$(tip "$M")"
lane main "$M" yes
has "a main checkout: BLOCKED main-checkout, never sent to teardown" "$OUT" "BLOCKED main local main-checkout:"
there "the main checkout is still there" "$M"

W6="$(mkwt adopt)"; STUB_PR_HEAD="$(tip "$W6")"
lane adopt "$W6" no
has "no ledger row, clearly a single-task lane: ADOPTED" "$OUT" "ADOPTED adopt local as w-adopt, standing false"
has "and then REAPED through the real teardown" "$OUT" "REAPED adopt local"
gone "the adopted worktree is gone" "$W6"

# the lane's own idle session, with a real process in the folder: teardown refuses on the terminal AND on the process, both are that session
W7="$(mkwt sess)"; STUB_PR_HEAD="$(tip "$W7")"; agent "$W7" term_s sid-s; export STUB_TERM=term_s STUB_PID="$APID" STUB_START="$ASTART"
lane sess "$W7" yes
has "an idle session whose process holds the folder: CLOSED-SESSION" "$OUT" "CLOSED-SESSION sess local term_s"
has "and the lane is REAPED" "$OUT" "REAPED sess local"
gone "its worktree is gone" "$W7"
rm -f -- "$STUB_LOG.closed"; W8="$(mkwt other)"; STUB_PR_HEAD="$(tip "$W8")"; agent "$W8" term_o sid-o; export STUB_TERM=term_x STUB_PID="$APID" STUB_START="$ASTART"
lane other "$W8" yes
has "a process of ANOTHER terminal holds the folder: BLOCKED session-busy" "$OUT" "BLOCKED other local session-busy: non-shell processes"
there "the worktree is still there" "$W8"
if kill -0 "$APID" 2>/dev/null; then ok "and that process still runs"; else bad "that process was ended"; fi
unset STUB_TERM STUB_PID STUB_START

# on the real teardown: a done lane with no PR, 49 h later. Its reports are git-ignored, so teardown wants --salvage too
SALV="$ROOT/salvage.git"; git init -q --bare -b main "$SALV"; git -C "$M" push -q "$SALV" main; export CM_REAP_SALVAGE_URL="$SALV" STUB_NOPR=1 STUB_COMMENT='cm:done report written'
printf '.agents/\n' >> "$M/.git/info/exclude"
nopr() { # <name> [work]: a lane on a commit of main (with "work": one pushed commit of its own) with one ignored report; its transcript is three days old
  if [ -n "${2:-}" ]; then WN="$(mkwt "$1")"; else git -C "$M" worktree add -q -b "b-$1" "$ROOT/wt/$1" main >/dev/null 2>&1; WN="$(cd "$ROOT/wt/$1" && pwd -P)"; fi; mkdir -p "$WN/.agents/research" "$HOME/.claude/projects/$(printf '%s' "$WN" | sed 's#[^A-Za-z0-9]#-#g')"; echo findings > "$WN/.agents/research/r.md"
  touch -d '3 days ago' "$HOME/.claude/projects/$(printf '%s' "$WN" | sed 's#[^A-Za-z0-9]#-#g')/s.jsonl"
  LANE_X="$(jq -cn --arg t "$(date -u -d '49 hours ago' +%Y-%m-%dT%H:%M:%SZ)" --arg g "$(tip "$WN")" '{doneAt: $t, doneHead: $g}')"; }
nopr rep; lane rep "$WN" yes done-selfreported
has "no PR, done 49 h: SALVAGED" "$OUT" "SALVAGED rep local 1 report file(s)"
has "then REAPED through the real teardown" "$OUT" "REAPED rep local"
gone "its worktree is gone" "$WN"
has "the report is on the salvage remote" "$(git -C "$SALV" ls-tree -r --name-only main | tr '\n' ' ')" "/.agents/research/r.md"
rm -f -- "$STUB_LOG.closed"; nopr busy; agent "$WN" term_b sid-b; export STUB_TERM=term_b STUB_PID="$APID" STUB_START="$ASTART"
(cd "$WN" && PLUGLY_TERMINAL_HANDLE=term_b exec sleep 900) </dev/null >/dev/null 2>&1 & SPID=$!; sleep 0.5; SSTART="$(started "$SPID")"; PROCS+=("$SPID $SSTART")
lane busy "$WN" yes done-selfreported
has "no PR, a sleep still runs beside the finished agent: BLOCKED, named" "$OUT" "BLOCKED busy local session-busy: still running in terminal term_b beside the finished agent: $SPID:sleep"
case "$OUT" in *CLOSED-SESSION*) bad "its session was closed" "$OUT" ;; *) ok "its session is not closed" ;; esac
end_proc "$SPID"; rm -f -- "$STUB_LOG.closed"; lane busy "$WN" yes done-selfreported
has "the agent alone: CLOSED-SESSION" "$OUT" "CLOSED-SESSION busy local term_b"; has "and the lane is REAPED" "$OUT" "REAPED busy local"
unset STUB_TERM STUB_PID STUB_START
nopr race; STUB_LATE=late.md lane race "$WN" yes done-selfreported
has "a report written while the lane is removed: REAPED, the row names the new place" "$OUT" "its folder is now $HOME/.trash/reaped-"
gone "the folder left its path" "$WN"
has "and the late report is in the moved folder, not lost" "$(find "$HOME/.trash" -name late.md -exec cat {} \;)" "late"
nopr racec; printf '#!/usr/bin/env bash\nif [ ! -e "%s/raced" ]; then : > "%s/raced"; git -C "%s" commit -q --allow-empty -m last-moment --no-gpg-sign; fi\nexec "%s" "$@"\n' "$ROOT" "$ROOT" "$WN" "$(command -v mv)" > "$ROOT/bin/mv.on"
printf '#!/usr/bin/env bash\ncase " $* " in *" --apply "*) cp "%s/bin/mv.on" "%s/bin/mv"; chmod +x "%s/bin/mv" ;; esac\nexec bash "%s/../teardown.sh" "$@"\n' "$ROOT" "$ROOT" "$ROOT" "$HERE" > "$ROOT/td"; chmod +x "$ROOT/td"   # the real teardown; the commit comes when its --apply starts to move
CM_TEARDOWN="$ROOT/td" lane racec "$WN" yes done-selfreported; [ ! -e "$ROOT/bin/mv" ] || mv "$ROOT/bin/mv" "$ROOT/mv.off"
has "a commit while the lane is removed: BLOCKED" "$OUT" "BLOCKED racec local other: HEAD changed right before the removal"
there "the worktree is whole at its path" "$WN"
has "and the late commit is its HEAD" "$(git -C "$WN" log -1 --format=%s)" "last-moment"
nopr dirtyrep; echo x > "$WN/loose.txt"; lane dirtyrep "$WN" yes done-selfreported
has "no PR but a dirty tree: teardown's own gate still holds it" "$OUT" "BLOCKED dirtyrep local dirty:"
there "its worktree is still there" "$WN"
nopr gonebr work; git -C "$BARE" update-ref -d refs/heads/b-gonebr; lane gonebr "$WN" yes done-selfreported
has "no PR, its branch was deleted on origin (the tracking ref is still here): held" "$OUT" "BLOCKED gonebr local unpushed: unpushed: HEAD is on no branch"
there "the worktree with the only copy is still there" "$WN"
nopr ahead work; lane ahead "$WN" yes done-selfreported
has "no PR, a pushed commit that was never merged: held for the owner" "$OUT" "BLOCKED ahead local unpushed: 1 commit(s) pushed but never merged"
nopr unp; commit "$WN" local-only; LANE_X="$(jq -c --arg g "$(tip "$WN")" '.doneHead = $g' <<<"$LANE_X")"; lane unp "$WN" yes done-selfreported
has "no PR but an unpushed commit: held" "$OUT" "BLOCKED unp local unpushed:"
there "its worktree is still there too" "$WN"
unset STUB_NOPR STUB_COMMENT LANE_X

# Plugly does not answer at all, a session runs in the lane: the real teardown refuses, the outage is the reason, nothing is signalled
W9="$(mkwt down)"; STUB_PR_HEAD="$(tip "$W9")"; agent "$W9" term_d sid-d
STUB_DOWN=1 lane down "$W9" yes
has "Plugly down: BLOCKED session-busy" "$OUT" "BLOCKED down local session-busy: Plugly does not answer"
if [ "$(started "$APID")" = "$ASTART" ]; then ok "and the process still runs"; else bad "the process was ended"; fi
there "the folder is kept" "$W9"
# the clean-up helper itself: an entry whose pid now belongs to another process is dropped, not signalled
PROCS+=("$APID Thu Jan  1 00:00:00 1970"); KEEP=("${PROCS[@]:0:${#PROCS[@]}-1}"); PROCS=("$APID Thu Jan  1 00:00:00 1970"); end_proc "$APID"
if [ "$(started "$APID")" = "$ASTART" ]; then ok "clean-up: a pid with another start time is not signalled"; else bad "clean-up signalled a reused pid"; fi
PROCS=(${KEEP[@]+"${KEEP[@]}"}); end_proc "$APID"; for _ in 1 2 3 4 5 6 7 8 9 10; do [ -n "$(started "$APID")" ] || break; sleep 0.2; done
if [ -z "$(started "$APID")" ]; then ok "clean-up: its own stand-in is ended"; else bad "the stand-in still runs"; fi
if printf '%s\n' ${PROCS[@]+"${PROCS[@]}"} | grep -q "^$APID "; then bad "clean-up kept the pid"; else ok "clean-up: and forgotten, so it is signalled once"; fi

echo "passed=$PASS failed=$FAIL"
[ "$FAIL" = 0 ]

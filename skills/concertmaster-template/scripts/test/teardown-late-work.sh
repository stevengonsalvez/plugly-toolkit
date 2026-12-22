#!/usr/bin/env bash
# cm-test: rm-cleanup (its EXIT trap rm -rf-s its own mktemp dir; CM_TEST_KEEP_TMP=1 keeps it)
# teardown-late-work.sh: behaviour tests for two teardown.sh refusals: commits made after the merged PR's head, and a
# worktree that is the parent of live children (its Plugly comment, or a live ledger worker's `parent`). Drives the real
# teardown.sh (dry run and --apply) against a throwaway repo with a local bare origin and stubs for the Plugly CLI, gh, bd
# and ssh. Then breaks each new check in a copy of scripts/ and requires the matching case to notice.
# Nothing outside a mktemp dir is touched.
#
#   scripts/test/teardown-late-work.sh        # exit 0 when every case passes
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
export CM_CONFIG="$HERE/fixtures/config.test.yaml"
export CM_TEST=1
unset CM_ORG CM_REPO CM_PROJECT CM_OWNER_NAME CM_OWNER_ID CM_TZ CM_TZ_LABEL CM_EXCLUDE_REPOS CM_ONLY_REPOS CM_PATH_MATCH CM_SELF_WORKTREE CM_SSH_TARGET
SCRIPTS="$(cd "$HERE/.." && pwd)"
ROOT="$(mktemp -d "${TMPDIR:-/tmp}/cm-latework.XXXXXX")" || { echo "cannot create a temp dir" >&2; exit 1; }
[ -n "$ROOT" ] && [ -d "$ROOT" ] || { echo "temp dir missing" >&2; exit 1; }
trap '[ "${CM_TEST_KEEP_TMP:-}" = 1 ] && echo "cm-test: CM_TEST_KEEP_TMP set, kept $ROOT" >&2 || rm -rf -- "${ROOT:?}"' EXIT
export HOME="$ROOT/home" CM_HOME="$ROOT/cmhome"
mkdir -p "$HOME" "$CM_HOME" "$ROOT/bin"
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 \
  GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
export CM_BD_CMD=cm-no-such-bd MC_TOKEN_FILE="$ROOT/no-mc-token" MC_QUIET=1

BARE="$ROOT/github.com/AcmeOrg/acme-app.git"
git init -q --bare -b main "$BARE"
M="$ROOT/main"
git init -q -b main "$M"
git -C "$M" remote add origin "$BARE"
git -C "$M" commit -q --allow-empty -m init --no-gpg-sign
git -C "$M" push -q origin main
git -C "$M" remote set-head origin main >/dev/null 2>&1 || true
M="$(cd "$M" && pwd -P)"

commit() { git -C "$1" commit -q --allow-empty -m "$2" --no-gpg-sign; }
tip() { git -C "$1" rev-parse HEAD; }
# mkwt <name>: a linked worktree on its own branch with one pushed commit, the PR's work.
mkwt() {
  git -C "$M" worktree add -q -b "b-$1" "$ROOT/wt/$1" main >/dev/null 2>&1
  commit "$ROOT/wt/$1" "work $1"
  git -C "$ROOT/wt/$1" push -q origin "b-$1" >/dev/null 2>&1
  (cd "$ROOT/wt/$1" && pwd -P)
}
# far_child <parent sha>: a commit on top of <parent sha> that exists only in origin, never in the local object store.
far_child() { git -C "$BARE" commit-tree -p "$1" -m far "$1^{tree}"; }

cat > "$ROOT/bin/gh" <<'G'
#!/usr/bin/env bash
printf '[{"number":7,"state":"%s","headRefOid":"%s"}]\n' "${STUB_PR_STATE:-MERGED}" "$STUB_PR_HEAD"
G
cat > "$ROOT/bin/plugly-stub" <<'O'
#!/usr/bin/env bash
case "$1 $2" in
  "worktree ps")
    jq -cn --arg p "$STUB_PATH" --arg c "${STUB_COMMENT:-}" --argjson cut "${STUB_PS_CUT:-0}" \
      'if $cut == 1 then {result:{worktrees:[],truncated:true,totalCount:900}}
       else {result:{worktrees:[{path:$p,worktreeId:"r::x",displayName:($ENV.STUB_DISPLAY // "x"),comment:$c,status:"idle",agents:[],childWorktreeIds:[],liveTerminalCount:0}]}} end' ;;
  "terminal list") echo '{"result":{"terminals":[]}}' ;;
  "worktree rm") exec git -C "$STUB_MAIN" worktree remove "$STUB_PATH" ;;
esac
O
# ssh: run the remote command line here, as the remote login shell would.
cat > "$ROOT/bin/ssh" <<'H'
#!/usr/bin/env bash
printf 'x\n' >> "$STUB_SSH_LOG"
for last in "$@"; do :; done
exec bash -c "$last"
H
chmod +x "$ROOT/bin/gh" "$ROOT/bin/plugly-stub" "$ROOT/bin/ssh"
export PATH="$ROOT/bin:$PATH" PLUGLY_CLI_COMMAND="$ROOT/bin/plugly-stub" STUB_MAIN="$M" STUB_SSH_LOG="$ROOT/ssh.log"
: > "$STUB_SSH_LOG"

ledger() { printf '%s' "$1" > "$CM_HOME/ledger.json"; }
# w <path> [extra json fields]: a single-task ledger worker on any host.
w() { printf '{"path":"%s","standing":false%s}' "$1" "${2:+,$2}"; }
one() { ledger "{\"workers\":{\"w-a\":$(w "$1")}}"; }

PASS=0; FAIL=0
ok() { PASS=$((PASS + 1)); printf 'PASS %s\n' "$1"; }
bad() { FAIL=$((FAIL + 1)); printf 'FAIL %s\n%s\n' "$1" "${2:-}"; }
TD="$SCRIPTS/teardown.sh"; ON=local
# try <expect-exit> <pattern> <path> [args...]: OUT and RC of one teardown; succeeds when both match.
try() {
  local want="$1" pat="$2" p="$3"; shift 3
  OUT="$(STUB_PATH="$p" bash "$TD" "$ON" "$p" "$@" 2>&1)"; RC=$?
  [ "$RC" = "$want" ] && grep -q -- "$pat" <<<"$OUT"
}
run() { local label="$1"; shift; if try "$@"; then ok "$label"; else bad "$label" "rc=$RC want=$1 pattern=$2
$OUT"; fi; }
lacks() { if grep -q -- "$2" <<<"$OUT"; then bad "$1" "$OUT"; else ok "$1"; fi; }
there() { if [ -d "$2" ] && git -C "$2" rev-parse HEAD >/dev/null 2>&1; then ok "$1"; else bad "$1" "missing: $2"; fi; }
gone() { if [ -e "$2" ]; then bad "$1" "still there: $2"; else ok "$1"; fi; }

echo "== merged PR: HEAD against the PR head"
W1="$(mkwt eq)"; one "$W1"; export STUB_PR_HEAD; STUB_PR_HEAD="$(tip "$W1")"
run "1 HEAD == headRefOid: dry run passes" 0 'pr-head .*HEAD is the merged PR head' "$W1"
run "1 HEAD == headRefOid: --apply removes it" 0 'done: .* torn down' "$W1" --apply
gone "1 worktree gone" "$W1"

W2="$(mkwt anc)"; one "$W2"; commit "$W2" later; STUB_PR_HEAD="$(tip "$W2")"
git -C "$W2" push -q origin HEAD; git -C "$W2" reset -q --hard HEAD~1
run "2 HEAD is an ancestor of headRefOid: dry run passes" 0 'pr-head .*HEAD is contained in the merged PR head' "$W2"
run "2 HEAD is an ancestor of headRefOid: --apply removes it" 0 'done: .* torn down' "$W2" --apply
gone "2 worktree gone" "$W2"

W3="$(mkwt late)"; one "$W3"; LATE_PR="$(tip "$W3")"; STUB_PR_HEAD="$LATE_PR"
commit "$W3" "after the merge"; git -C "$W3" push -q origin HEAD
LATE_MSG="1 commit(s) made after the PR head ${LATE_PR:0:12} would be lost"
run "3 one pushed commit after the PR head: refused" 3 "$LATE_MSG" "$W3"
run "3 the same with --apply: refused" 3 "$LATE_MSG" "$W3" --apply
run "3 the same with --allow-no-pr: refused" 3 "$LATE_MSG" "$W3" --allow-no-pr
there "3 nothing removed" "$W3"
STUB_PR_STATE=CLOSED run "3 a CLOSED PR keeps its own rule" 0 'pr .*#7 CLOSED' "$W3"

W4="$(mkwt far)"; one "$W4"; FAR="$(far_child "$(tip "$W4")")"; STUB_PR_HEAD="$FAR"
CANNOT='cannot prove HEAD is contained in the merged PR head'
run "4 PR head not local, fetch fails: refused" 3 "$CANNOT" "$W4"
run "4 the same with --apply: refused" 3 "$CANNOT" "$W4" --apply
there "4 nothing removed" "$W4"
STUB_PR_HEAD="" run "4 GitHub gives no head oid: refused" 3 "$CANNOT" "$W4"
# origin now serves the PR head: one fetch makes it provable. Over ssh first, the same object store serves both.
git -C "$BARE" update-ref refs/pull/7/head "$FAR"
ON=remote-1; ledger "{\"workers\":{\"w-a\":$(w "$W4" '"host":"remote-1"')}}"
export CM_SSH_EXPECT_HOSTNAME; CM_SSH_EXPECT_HOSTNAME="$(hostname -s 2>/dev/null || hostname)"
run "4 PR head fetched from refs/pull over ssh: passes" 0 'pr-head .*HEAD is contained' "$W4"
STUB_PR_HEAD="$LATE_PR" run "3 later commit on a remote host: refused" 3 "$LATE_MSG" "$W3"
[ -s "$STUB_SSH_LOG" ] && ok "4 the remote cases ran over ssh" || bad "4 ssh not used"
ON=local

echo "== parent of live children"
W5="$(mkwt lead)"; one "$W5"; STUB_PR_HEAD="$(tip "$W5")"
run "5 no declared child: passes" 0 'descendants .*no live children' "$W5"
DECL="comment declares its own children (kid-1)"
STUB_COMMENT=$'cm:done\ncm:child kid-1 epic=t-1' run "5 comment has a cm:child line: refused" 3 "$DECL" "$W5"
STUB_COMMENT=$'cm:done\ncm:child kid-1' run "5 the same with --apply: refused" 3 "$DECL" "$W5" --apply
STUB_COMMENT='cm:done | WORKERS I OWN: kid-1 (PR 4), kid-2@remote-1' run "5 comment has a WORKERS I OWN list: refused" 3 'its own children (kid-1, kid-2)' "$W5"
STUB_COMMENT='WORKERS I OWN: none' run "5 WORKERS I OWN: none passes" 0 'no live children' "$W5"
there "5 nothing removed" "$W5"
STUB_PS_CUT=1 run "5 census cut off, comment unread: refused" 3 'its own children unknown' "$W5"

kid() { ledger "{\"workers\":{\"w-a\":$(w "$W5"),\"w-kid\":$(w /elsewhere "\"host\":\"remote-1\",\"parent\":\"$1\"$2")}}"; }
PARENT='the worktree is the parent of live child(ren) (w-kid): tear those down first'
kid w-a ',"state":"running"'
run "6 live ledger worker names it as parent: refused" 3 "$PARENT" "$W5"
run "6 the same with --apply: refused" 3 "$PARENT" "$W5" --apply
kid w-a ''
run "6 a child with no state counts as live: refused" 3 "$PARENT" "$W5"
there "6 nothing removed" "$W5"
ledger "{\"workers\":{\"w-a\":$(w "$W5"),\"w-other\":$(w /other),\"w-kid\":$(w /elsewhere '"parent":"w-other","state":"running"')}}"
run "6 a child of another worker does not count" 0 'no live children' "$W5"
for st in gone repurposed torn-down; do
  kid w-a ",\"state\":\"$st\""
  run "7 child worker state $st: passes" 0 'no live children' "$W5"
  lacks "7 no parent refusal for $st" 'parent of live child'
done
ledger '{not json'
run "7 unreadable ledger: refused" 3 'ledger unreadable or malformed' "$W5"

echo "== every name of the parent"
W7="$(mkwt lead2)"; STUB_PR_HEAD="$(tip "$W7")"
# kid2 <parent> [state]: candidate row w-lead2 at .../lead2 and one child row naming <parent>.
kid2() { ledger "{\"workers\":{\"w-lead2\":$(w "$W7"),\"w-kid\":$(w /elsewhere "\"host\":\"remote-1\",\"parent\":\"$1\",\"state\":\"${2:-running}\"")}}"; }
LOST='a live worker names a parent that cannot be resolved'
kid2 lead2
run "10a parent is the bare name of w-lead2: refused" 3 "$PARENT" "$W7"
run "10a the same with --apply: refused" 3 "$PARENT" "$W7" --apply
lacks "10a a matched parent is not also unresolved" "$LOST"
kid2 w-lead2
run "10b parent is the worker id: refused" 3 "$PARENT" "$W7"
kid2 "Lead Two"
STUB_DISPLAY="Lead Two" run "10c parent is the Plugly display name: refused" 3 "$PARENT" "$W7"
# the row id shares nothing with the folder name, so only the path can match
ledger "{\"workers\":{\"row-9\":$(w "$W7"),\"w-kid\":$(w /elsewhere '"parent":"lead2","state":"running"')}}"
run "10d parent is the path basename only: refused" 3 "$PARENT" "$W7"
kid2 r::x
run "10d parent is the worktreeId: refused" 3 "$PARENT" "$W7"
kid2 nobody
run "10e parent resolves to nothing: refused" 3 "$LOST: nobody" "$W7"
run "10e the same with --apply: refused" 3 "$LOST: nobody" "$W7" --apply
there "10 nothing removed" "$W7"
kid2 nobody gone
run "10f the same child when gone: passes" 0 'no live children' "$W7"
lacks "10f no unresolved refusal" "$LOST"
for p in lead LEAD2; do
  kid2 "$p"
  run "10g parent $p is not lead2: refused as unresolved" 3 "$LOST: $p" "$W7"
  lacks "10g parent $p does not match" 'parent of live child'
done
kid2 concertmaster
run "10h the concertmaster as parent resolves: passes" 0 'no live children' "$W7"
CM_SELF_WORKTREE=acme-concertmaster-3 run "10h2 parent \"concertmaster\" resolves even when this concertmaster's own name is another one: passes" 0 'no live children' "$W7"

echo "== still refused"
one "$M"
run "8 main checkout: refused" 3 'main checkout: never torn down' "$M" --apply
there "8 main checkout kept" "$M"
one "$W5"; echo x > "$W5/new.txt"
run "9 dirty tree: refused" 3 'dirty tree (1 paths)' "$W5" --apply
there "9 nothing removed" "$W5"
mv "$W5/new.txt" "$ROOT/"

echo "== mutants: each broken check is noticed"
# mutant <label> <perl edit> <expect-exit> <pattern> <path>: the case must stop matching on the edited copy.
MUT="$ROOT/mut"; mkdir -p "$MUT"
cp -R "$SCRIPTS/." "$MUT/"
mutant() {
  local label="$1" edit="$2"; shift 2
  perl -0pe "$edit" "$SCRIPTS/teardown.sh" > "$MUT/teardown.sh"
  if cmp -s "$SCRIPTS/teardown.sh" "$MUT/teardown.sh" || ! bash -n "$MUT/teardown.sh"; then bad "mutant $label" "the edit did not apply"; return; fi
  if ! TD="$SCRIPTS/teardown.sh" try "$@"; then bad "mutant $label" "the unbroken script fails this case
$OUT"; return; fi
  if TD="$MUT/teardown.sh" try "$@"; then bad "mutant $label survived" "$OUT"
  elif [ "$RC" != 0 ] && [ "$RC" != 3 ]; then bad "mutant $label" "crashed instead of misjudging: rc=$RC
$OUT"
  else ok "mutant $label"; fi
}
one "$W3"; STUB_PR_HEAD="$LATE_PR"
mutant "later commits not counted" 's/after="\$\(g rev-list[^\n]*/after=0/' 3 "$LATE_MSG" "$W3"
W6="$(mkwt far2)"; one "$W6"; STUB_PR_HEAD="$(far_child "$(git -C "$BARE" commit-tree -p "$(tip "$W6")" -m mid "$(tip "$W6")^{tree}")")"
mutant "unprovable read as contained" 's/\|\| after=""/|| after=0/' 3 "$CANNOT" "$W6"
one "$W5"; STUB_PR_HEAD="$(tip "$W5")"
export STUB_COMMENT='cm:child kid-1'
mutant "comment children ignored" 's/refuse "the worktree.s comment declares/: "/' 3 "$DECL" "$W5"
unset STUB_COMMENT
kid w-a ',"state":"running"'
mutant "ledger children ignored" 's/refuse "the worktree is the parent of/: "/' 3 "$PARENT" "$W5"
STUB_PR_HEAD="$(tip "$W7")"; kid2 lead2
mutant "parent matched by worker id only" 's/any\(\$me\[\]; \. == \$p\)/any(\$ids[]; . == \$p)/' 3 "$PARENT" "$W7"
kid2 lead
mutant "parent matched as a substring" 's/any\(\$me\[\]; \. == \$p\)/any(\$me[]; contains(\$p))/; s/(lostParents: .*?); \. == \$p/$1; contains(\$p)/' 3 "$LOST: lead" "$W7"
kid2 nobody
mutant "unresolved parent ignored" 's/refuse "a live worker names a parent/: "/' 3 "$LOST: nobody" "$W7"
STUB_PR_HEAD="$(tip "$W5")"
kid w-a ',"state":"gone"'
mutant "dead children counted" 's/(\| \[ \$r\.workers \| to_entries.*?)\| select\(\(\.value\.state \| cm_state_dead\) \| not\)/$1/s' 0 'no live children' "$W5"

printf '\npassed=%s failed=%s\n' "$PASS" "$FAIL"
[ "$FAIL" = 0 ]

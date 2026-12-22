#!/usr/bin/env bash
# cm-test: rm-cleanup (its EXIT trap rm -rf-s its own mktemp dir; CM_TEST_KEEP_TMP=1 keeps it)
# auto-reap-real.sh (test): auto-reap.sh driving the REAL teardown.sh (no teardown stand-in) against throwaway git repos with a local bare
# origin and stubs for the Orca CLI, gh, bd. The cases the round 1 review asked for: a merged lane is removed; a lane with commits made after
# the PR head is not; a dirty lane is not; a parent of a live child is not; a main checkout is not; a lane with no ledger row is adopted and
# then removed. Nothing outside a mktemp dir is touched.
#
#   scripts/test/auto-reap-real.sh        # exit 0 when every case passes
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
export CM_CONFIG="$HERE/fixtures/config.test.yaml"
export CM_TEST=1
unset CM_ORG CM_REPO CM_PROJECT CM_OWNER_NAME CM_OWNER_ID CM_TZ CM_TZ_LABEL CM_EXCLUDE_REPOS CM_ONLY_REPOS CM_PATH_MATCH CM_SELF_WORKTREE CM_SSH_TARGET CM_LEDGER CM_NOW CM_TEARDOWN
AR="$(cd "$HERE/.." && pwd)/auto-reap.sh"
ROOT="$(mktemp -d "${TMPDIR:-/tmp}/cm-reap-real.XXXXXX")" || { echo "cannot create a temp dir" >&2; exit 1; }
[ -n "$ROOT" ] && [ -d "$ROOT" ] || { echo "temp dir missing" >&2; exit 1; }
trap '[ "${CM_TEST_KEEP_TMP:-}" = 1 ] && echo "cm-test: CM_TEST_KEEP_TMP set, kept $ROOT" >&2 || rm -rf -- "${ROOT:?}"' EXIT
export HOME="$ROOT/home" CM_HOME="$ROOT/cmhome"
mkdir -p "$HOME" "$CM_HOME" "$ROOT/bin"
{ cat "$HERE/fixtures/config.test.yaml"; printf 'reap:\n  apply: true\n'; } > "$ROOT/config.yaml"; export CM_CONFIG="$ROOT/config.yaml"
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
printf '[{"number":7,"state":"MERGED","headRefOid":"%s"}]\n' "$STUB_PR_HEAD"
G
cat > "$ROOT/bin/orca-stub" <<'O'
#!/usr/bin/env bash
case "$1 $2" in
  "worktree ps") jq -cn --arg p "$STUB_PATH" --arg c "${STUB_COMMENT:-}" '{result:{worktrees:[{path:$p,worktreeId:"r::x",displayName:"x",comment:$c,status:"idle",agents:[],childWorktreeIds:[],liveTerminalCount:0}]}}' ;;
  "worktree show") jq -cn --arg c "${STUB_COMMENT:-}" '{ok:true,result:{worktree:{comment:$c}}}' ;;
  "terminal list") echo '{"ok":true,"result":{"terminals":[]}}' ;;
  "worktree rm") exec git -C "$STUB_MAIN" worktree remove "$STUB_PATH" ;;
esac
O
chmod +x "$ROOT/bin/gh" "$ROOT/bin/orca-stub"
export PATH="$ROOT/bin:$PATH" ORCA_CLI_COMMAND="$ROOT/bin/orca-stub" PLUGLY_CLI_COMMAND="$ROOT/bin/orca-stub" STUB_MAIN="$M"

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
  jq -cn --arg g "$(date -u -d "@$((now - 20))" +%Y-%m-%dT%H:%M:%SZ)" --arg n "$n" --arg p "$p" --arg c "$cls" \
    '{generatedAt: $g, items: [{host: "local", name: $n, path: $p, class: $c, idleMinutes: 200, ownerSource: "none", pr: {number: 7, state: "MERGED"}}]}' > "$ROOT/c.json"
  jq -cn --argjson ms "$(( (now - 20) * 1000 ))" --arg p "$p" --arg c "${STUB_COMMENT:-cm:done}" \
    '{generatedAtMs: $ms, hosts: [{name: "local", reachable: true, truncated: false}], worktrees: [{host: "local", path: $p, comment: $c, parentWorktreeId: null}]}' > "$ROOT/d.json"
  if [ "$led" = yes ]; then jq -cn --arg p "$p" --arg n "w-$n" '{workers: {($n): {path: $p, host: "local", standing: false, state: "done"}}, queue: {items: []}}' > "$CM_HOME/ledger.json"
  else echo '{"workers":{},"queue":{"items":[]}}' > "$CM_HOME/ledger.json"; fi
  jq -cn --arg g "$(date -u -d "@$((now - 20))" +%Y-%m-%dT%H:%M:%SZ)" '{generatedAt: $g, sessions: [], hosts: []}' > "$CM_HOME/last-health.json"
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

echo "passed=$PASS failed=$FAIL"
[ "$FAIL" = 0 ]

#!/usr/bin/env bash
# cm-test: rm-cleanup (its EXIT trap rm -rf-s its own mktemp dir; CM_TEST_KEEP_TMP=1 keeps it)
# stack-check.sh (test, #256 D-T29): hermetic repos in a temp dir. A stack (bottom, then child on it), the bottom squashed onto
# main, main moved on, and the child re-parented by a merge commit. Covers: a clean re-parent (exit 0); a merge that drops a
# change of main, also where git's own merge would keep the child's side without a word (main took a line of the bottom back
# out); a file main deleted and the merge kept (exit 1); a conflict resolved by hand with main's lines kept (exit 3, read it) and
# with them dropped (exit 1); bad input (exit 2); and that the check changes no ref, no file and no index.
#
#   scripts/test/stack-check.sh     # exit 0 when every case passes
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
SC="$HERE/../stack-check.sh"
ROOT="$(mktemp -d "${TMPDIR:-/tmp}/cm-stack-t.XXXXXX")" || { echo "cannot create a temp dir" >&2; exit 1; }
if [ -z "$ROOT" ] || [ ! -d "$ROOT" ]; then echo "temp dir missing" >&2; exit 1; fi
trap '[ "${CM_TEST_KEEP_TMP:-}" = 1 ] && echo "cm-test: CM_TEST_KEEP_TMP set, kept $ROOT" >&2 || rm -rf -- "${ROOT:?}"' EXIT
PASS=0; FAIL=0
pass() { PASS=$((PASS + 1)); printf 'PASS %s\n' "$1"; }
fail() { FAIL=$((FAIL + 1)); printf 'FAIL %s: %s\n' "$1" "${2:-}"; }
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid

n=0
g() { git -C "$R" "$@"; }
put() { printf '%s\n' "${@:2}" > "$R/$1"; }
save() { g add -A && g commit -qm "$1"; }
stack() { # a fresh repo: main, bottom (adds "from-bottom" to a.txt), child on bottom (its own file), bottom squashed onto main
  n=$((n + 1)); R="$ROOT/r$n"; git init -q -b main "$R"
  put a.txt one two three four five six seven; put b.txt alpha beta; put gone.txt old; save base
  g checkout -qb bottom; put a.txt one two three from-bottom four five six seven; save bottom; BOTTOM="$(g rev-parse HEAD)"
  g checkout -qb child; put c.txt childs-work; save child
  g checkout -q main; g merge -q --squash bottom >/dev/null; save "bottom (squashed)"
}
reparent() { g checkout -q child; g merge -q --no-ff -m reparent main >/dev/null 2>&1; }   # non-zero on a conflict
amend_merge() { g add -A; g commit -q --no-edit; }
run() { OUT="$("$SC" "$(g rev-parse child)" --bottom "$BOTTOM" --default main --repo "$R" 2>&1)"; RC=$?; }
state() { g for-each-ref --format='%(refname) %(objectname)'; g status --porcelain; g ls-files -s; }
is() { if [ "$RC" = "$2" ] && grep -q -- "$3" <<<"$OUT"; then pass "$1"; else fail "$1" "rc=$RC $OUT"; fi; }

stack; g checkout -q main; put b.txt alpha beta main-added; save later; reparent; before="$(state)"; run
is "a clean re-parent: exit 0" 0 '^stack-check: OK'
[ "$(state)" = "$before" ] && pass "...and no ref, file or index entry changed" || fail "read only" "$(state)"

stack; g checkout -q main; put b.txt alpha beta main-added; save later; g checkout -q child
g merge -q --no-ff --no-commit main >/dev/null 2>&1; g checkout -q HEAD -- b.txt; amend_merge; run
is "the merge drops a change of main: exit 1, names the file" 1 '^stack-check: LOST b.txt'

# main takes the bottom's line out again: git merges clean and keeps the child's copy of it
stack; g checkout -q main; put a.txt one two three four five six seven; save "take from-bottom out"; reparent; run
grep -q from-bottom "$R/a.txt" && pass "(git itself keeps the removed line, with no conflict)" || fail "setup revert" "$(cat "$R/a.txt")"
is "a line of the bottom that main took back out is still in the merge: exit 1" 1 '^stack-check: LOST a.txt'
g reset -q --hard HEAD~1; g merge -q --no-ff --no-commit main >/dev/null 2>&1; g checkout -q main -- a.txt; amend_merge; run
is "...and with main's version taken it passes" 0 '^stack-check: OK'

stack; g checkout -q main; g rm -q gone.txt; save "delete gone.txt"; g checkout -q child
g merge -q --no-ff --no-commit main >/dev/null 2>&1; g checkout -q HEAD -- gone.txt; amend_merge; run
is "a file main deleted and the merge kept: exit 1" 1 '^stack-check: LOST gone.txt'

stack; g checkout -q child; put b.txt alpha child-beta; save "child edits b"; g checkout -q main; put b.txt alpha main-beta; save "main edits b"
reparent; put b.txt alpha child-beta main-beta; amend_merge; run
is "a conflict resolved by hand with main's line kept: exit 3, to be read" 3 '^stack-check: READ b.txt'
g reset -q --hard HEAD~1; reparent; put b.txt alpha child-beta; amend_merge; run
is "a conflict resolved to the child's side: exit 1" 1 '^stack-check: LOST b.txt'
g reset -q --hard HEAD~1; reparent; put b.txt alpha something-else; amend_merge; run
is "a conflict resolved with main's line gone: exit 1, says which" 1 'main-beta'

stack; g checkout -q child; put gone.txt child-edit; save "child edits gone.txt"; g checkout -q main; g rm -q gone.txt; save "delete gone.txt"
reparent; put gone.txt child-edit-more; amend_merge; run
is "a file main deleted, changed by the child and kept by the resolution: exit 1" 1 '^stack-check: LOST gone.txt'

stack; g checkout -q main; put b.txt alpha beta main-added; save later; reparent
M="$(g rev-parse child)"
bad() { OUT="$("$SC" "$@" 2>&1)"; RC=$?; }
bad "$(g rev-parse child^1)" --bottom "$BOTTOM" --default main --repo "$R"; is "a commit that is not a merge: exit 2" 2 'not a merge'
bad "$M" --bottom "$(g rev-parse main)" --default main --repo "$R"; is "a --bottom the child was not stacked on: exit 2" 2 'bottom'
bad "$M" --bottom "$BOTTOM" --default bottom --repo "$R"; is "a second parent that is not on the default branch: exit 2" 2 'default'
bad "$M" --bottom 0000000000000000000000000000000000000000 --default main --repo "$R"; is "an unknown commit: exit 2" 2 'cannot read'
bad "$M" --default main --repo "$R"; is "no --bottom: exit 2" 2 'usage'

printf '%s passed, %s failed\n' "$PASS" "$FAIL"
[ "$FAIL" = 0 ]

#!/usr/bin/env bash
# cm-test: rm-cleanup (its EXIT trap rm -rf-s its own mktemp dir; CM_TEST_KEEP_TMP=1 keeps it)
# stack-check.sh (test, #256 D-T29): hermetic repos in a temp dir. A stack (bottom, then child on it), the bottom squashed onto
# main, main moved on, and the child re-parented by a merge commit. Covers: a clean re-parent (exit 0); a merge that drops a
# change of main, also where git's own merge would keep the child's side without a word (main took a line of the bottom back
# out); a file main deleted and the merge kept (exit 1); a conflict resolved by hand (exit 3, read it; a line of main that is not there
# as written, the child's side taken whole and a file that does not follow are named); merge drivers; bad input (exit 2); and that the check changes no ref, file or index.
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
is "a conflict resolved to the child's side: exit 3, says so and names main's line" 3 "^stack-check: READ b.txt (conflict resolved to the child's side.*first: main-beta"
g reset -q --hard HEAD~1; reparent; put b.txt alpha something-else; amend_merge; run
is "a conflict resolved with main's line gone: exit 3, says which" 3 '^stack-check: READ b.txt.*first: main-beta'
g reset -q --hard HEAD~1; reparent; put b.txt alpha main-child-beta; amend_merge; run
is "both edits of one line joined is a right resolution: to be read (exit 3), not LOST" 3 '^stack-check: READ b.txt.*first: main-beta'

# a merge driver that keeps the child's side hides the loss from git: never an OK
for d in "b.txt merge=keep" "b.txt merge=union"; do
  stack; g config merge.keep.driver true; g checkout -q child; put b.txt alpha child-beta; save "child edits b"
  g checkout -q main; put b.txt alpha main-beta; save "main edits b"; printf '%s\n' "$d" > "$R/.git/info/attributes"; reparent; run
  case "$d" in
    *keep) is "a driver of the config kept the child's side: to be read (exit 3), not OK" 3 "^stack-check: READ b.txt (conflict resolved to the child's side" ;;
    *) is "the built-in union driver merged the path: to be read (exit 3), not OK" 3 '^stack-check: READ b.txt' ;;
  esac
done

# a text file marked -diff: the lines main added are still read
stack; g checkout -q child; put b.txt alpha child-beta; save "child edits b"; g checkout -q main; put b.txt alpha main-beta; save "main edits b"
reparent; put b.txt alpha something-else; amend_merge; echo 'b.txt -diff' > "$R/.git/info/attributes"; run
is "a -diff file with main's line gone: exit 3, says which" 3 'first: main-beta'

stack; g checkout -q child; put gone.txt child-edit; save "child edits gone.txt"; g checkout -q main; g rm -q gone.txt; save "delete gone.txt"
reparent; put gone.txt child-edit-more; amend_merge; run
is "a file main deleted, changed by the child and kept by the resolution: exit 3, says so" 3 '^stack-check: READ gone.txt.*deleted it'

# the child holds main's whole addition already, beside a line of its own: its side is the right resolution
stack; g checkout -q child; put b.txt alpha beta main-added child-added; save "child has both"; g checkout -q main; put b.txt alpha beta main-added; save "main adds its line"
reparent; g checkout -q --ours -- b.txt 2>/dev/null; g diff --quiet --diff-filter=U || amend_merge; run
is "the child's side holds main's addition: exit 3 with no line named, not LOST" 3 "^stack-check: READ b.txt (conflict resolved to the child's side)$"

# the child renames a directory, main adds a file in the old one: it may stay there or move along; only gone is LOST
renamed() { # a stack whose bottom already holds old/, the child renames it, main adds old/b
  n=$((n + 1)); R="$ROOT/r$n"; git init -q -b main "$R"; mkdir "$R/old"; put old/x 1 2 3 4 5; put old/y 6 7 8 9; put a.txt one; save base
  g checkout -qb bottom; put a.txt one two; save bottom; BOTTOM="$(g rev-parse HEAD)"
  g checkout -qb child; g mv old new; save "rename old to new"
  g checkout -q main; g merge -q --squash bottom >/dev/null; save "bottom (squashed)"; put old/b main-file; save "main adds old/b"
  g checkout -q child; g merge -q --no-ff --no-commit main >/dev/null 2>&1; mkdir -p "$R/old"
}
place() { g rm -qrf --cached --ignore-unmatch old/b new/b; mv -f "$R/old/b" "$R/new/b" 2>/dev/null; [ "$1" = new ] || mv -f "$R/new/b" "$R/$1"; amend_merge; }
renamed; place new; run; is "a renamed directory, main's new file moved along: to be read (exit 3)" 3 '^stack-check: READ '
renamed; place old/b; run; is "...and left in the old directory: to be read (exit 3), not LOST" 3 '^stack-check: READ '
if grep -q LOST <<<"$OUT"; then fail "old place" "$OUT"; else pass "...with no LOST line"; fi

# the child has a file where main makes a directory: git puts the file beside it under a name of its own (x~HEAD)
stack; g checkout -q child; put x childs-file; save "child adds x"; g checkout -q main; mkdir "$R/x"; put x/f main-file; save "main adds x/f"
reparent; amend_merge; run
is "a file beside a directory of the same name, as git left it: to be read (exit 3)" 3 '^stack-check: READ '
if grep -q LOST <<<"$OUT"; then fail "file and directory" "$OUT"; else pass "...with no LOST line"; fi

# from a subdirectory of the repository the paths are still read from its root
stack; g checkout -q child; put b.txt alpha child-beta; save "child edits b"; g checkout -q main; put b.txt alpha main-beta; save "main edits b"
reparent; put b.txt alpha child-beta main-beta; amend_merge; mkdir -p "$R/sub"
runsub() { OUT="$("$SC" "$(g rev-parse child)" --bottom "$BOTTOM" --default main --repo "$R/sub" 2>&1)"; RC=$?; }
runsub; is "run from a subdirectory: a resolution that keeps main's line is to be read (exit 3), not lost" 3 '^stack-check: READ b.txt'
g reset -q --hard HEAD~1; reparent; put b.txt alpha something-else; amend_merge; runsub
is "...and a dropped line of main is named (exit 3)" 3 'first: main-beta'
if grep -q '\.\./' <<<"$OUT"; then fail "paths from the root" "$OUT"; else pass "...with every path given from the repository root"; fi

# copies are counted: main adds a second "alpha", the hand resolution keeps only one
stack; g checkout -q child; put b.txt alpha child-beta; save "child edits b"; g checkout -q main; put b.txt alpha main-beta alpha; save "main adds a second alpha"
reparent; put b.txt alpha child-beta main-beta; amend_merge; run
is "main added a second copy of a line and the resolution dropped it: exit 3, names it" 3 '^stack-check: READ b.txt.*first: alpha'
g reset -q --hard HEAD~1; reparent; put b.txt alpha child-beta main-beta alpha; amend_merge; run
is "...and with both copies kept nothing is named: exit 3" 3 '^stack-check: READ b.txt (conflict resolved by hand)$'

# macOS ships bash 3.2, which has neither of these
if grep -nE '^[^#]*(mapfile|readarray|declare +-A|local +-A)' "$SC" >/dev/null; then fail "bash 3.2" "$(grep -nE '^[^#]*(mapfile|readarray|declare +-A|local +-A)' "$SC")"; else pass "the script uses nothing bash 3.2 lacks (no mapfile, no associative array)"; fi

# a submodule that main moved on, in a repository that hides submodule changes
SUB1=1111111111111111111111111111111111111111; SUB2=2222222222222222222222222222222222222222
link() { cp "$ROOT/gitmodules" "$R/.gitmodules"; g add .gitmodules; g update-index --add --cacheinfo "160000,$1,lib"; }
stack; g config submodule.lib.ignore all; printf '[submodule "lib"]\n\tpath = lib\n\turl = ./lib\n' > "$ROOT/gitmodules"
g checkout -q bottom; link "$SUB1"; g commit -qm "bottom adds lib"; BOTTOM="$(g rev-parse HEAD)"; g checkout -q -B child; put c.txt childs-work; g add c.txt; g commit -qm child
g checkout -q -f main; link "$SUB1"; g commit -qm "bottom (squashed, lib)"; link "$SUB2"; g commit -qm "main moves lib on"
T="$(g merge-tree --write-tree --merge-base="$BOTTOM" child main)"; g update-ref refs/heads/child "$(g commit-tree "$T" -p child -p main -m reparent)"; GOOD="$(g rev-parse child)"; run
is "a submodule main moved on is in the merge: exit 0" 0 '^stack-check: OK'
g read-tree "$T"; link "$SUB1"; g update-ref refs/heads/child "$(g commit-tree "$(g write-tree)" -p "$GOOD^1" -p "$GOOD^2" -m reparent)"; run
is "...and its old commit kept, with submodule changes hidden by the config: exit 1" 1 '^stack-check: LOST lib'

# the child merged the default branch once already, after the bottom: a line that came in then looks like the child's own when
# the default branch takes it back out, so the check cannot judge the shape
stack; g checkout -q main; put b.txt alpha beta main-added; save later; reparent
g checkout -q main; put b.txt alpha beta; save "take main-added back out"; g checkout -q child
g merge -q --no-ff --no-commit main >/dev/null 2>&1; g checkout -q HEAD -- b.txt; amend_merge
grep -q main-added "$R/b.txt" && pass "(the second merge keeps the line main took out)" || fail "setup second merge" "$(cat "$R/b.txt")"
run; is "the child took the default branch in after the bottom: exit 2, not OK" 2 'after --bottom'

# ---- #484 ----
# a conflict on a submodule path is to be read, not "cannot read"
SUB3=3333333333333333333333333333333333333333
stack; printf '[submodule "lib"]\n\tpath = lib\n\turl = ./lib\n' > "$ROOT/gitmodules"
g checkout -q bottom; link "$SUB1"; g commit -qm "bottom adds lib"; BOTTOM="$(g rev-parse HEAD)"; g checkout -q -B child; link "$SUB3"; g commit -qm "child moves lib"
g checkout -q -f main; link "$SUB1"; g commit -qm "bottom (squashed, lib)"; link "$SUB2"; g commit -qm "main moves lib on"
g read-tree main; link "$SUB2"; g update-ref refs/heads/child "$(g commit-tree "$(g write-tree)" -p child -p main -m reparent)"; run
is "a conflict on a submodule: to be read (exit 3), not cannot read" 3 '^stack-check: READ lib (.*submodule'

# only the bottom holds the submodule: both sides put a file of their own where it was, so no side has a commit id there
stack; printf '[submodule "lib"]\n\tpath = lib\n\turl = ./lib\n' > "$ROOT/gitmodules"
g checkout -q bottom; link "$SUB1"; g commit -qm "bottom adds lib"; BOTTOM="$(g rev-parse HEAD)"; g checkout -q -B child
file() { g update-index --add --cacheinfo "100644,$(printf '%s\n' "$1" | g hash-object -w --stdin),lib"; }   # file <content>: lib as a file
g update-index --force-remove lib; file childs-file; g commit -qm "child replaces lib with a file"
g checkout -q -f main; link "$SUB1"; g commit -qm "bottom (squashed, lib)"; g update-index --force-remove lib; file mains-file; g commit -qm "main replaces lib with a file"
g read-tree main; file both-files; g update-ref refs/heads/child "$(g commit-tree "$(g write-tree)" -p child -p main -m reparent)"; run
is "a submodule only the bottom holds, replaced by two files: to be read (exit 3), not cannot read" 3 '^stack-check: READ lib (.*submodule'

# the bottom holds a directory where both sides put a file, and a file whose own name holds the text of a submodule entry
stack; g checkout -q bottom; mkdir "$R/d"; echo in > "$R/d/f"; g add d; g commit -qm "bottom adds d/"; BOTTOM="$(g rev-parse HEAD)"; g checkout -q -B child
dfile() { g update-index --add --cacheinfo "100644,$(printf '%s\n' "$1" | g hash-object -w --stdin),d"; }   # dfile <content>: d as a file
g update-index --force-remove d/f; dfile childs-file; g commit -qm "child replaces d with a file"
g checkout -q -f main; mkdir -p "$R/d"; echo in > "$R/d/f"; g add d; g commit -qm "bottom (squashed, d/)"; g update-index --force-remove d/f; dfile mains-file; g commit -qm "main replaces d with a file"
g read-tree main; dfile both-files; g update-ref refs/heads/child "$(g commit-tree "$(g write-tree)" -p child -p main -m reparent)"; run
is "a directory in the bottom, a file on both sides: to be read (exit 3), not cannot read" 3 '^stack-check: READ d (.*directory'
stack; N='160000 commit log'; g checkout -q bottom; printf 'a\nb\n' > "$R/$N"; g add -- "$N"; g commit -qm "bottom adds a file"; BOTTOM="$(g rev-parse HEAD)"; g checkout -q -B child; printf 'a\nchild\n' > "$R/$N"; g commit -qam "child edits it"
g checkout -q main; printf 'a\nb\n' > "$R/$N"; g add -- "$N"; g commit -qm "bottom (squashed, file)"; printf 'a\nmain\n' > "$R/$N"; g commit -qam "main edits it"; reparent; printf 'a\nchild\n' > "$R/$N"; amend_merge; run
is "a file named like a submodule entry keeps its line count" 3 'READ 160000 commit log (.*1 line(s) the default branch added.*first: main'

# a line main deleted that the resolution brings back is named
stack; g checkout -q bottom; put b.txt alpha beta gamma; save "bottom adds gamma"; BOTTOM="$(g rev-parse HEAD)"
g checkout -q -B child; put b.txt alpha child-beta gamma; save "child edits b"; g checkout -q main; put b.txt alpha beta gamma; save "bottom (squashed, b)"
put b.txt alpha main-beta; save "main drops gamma"; reparent
put b.txt alpha main-beta child-beta gamma; amend_merge; run
is "a line main deleted that is back in the resolution is named" 3 'line(s) the default branch deleted are back.*first: gamma'
g reset -q --hard HEAD~1; reparent; put b.txt alpha main-beta child-beta; amend_merge; run
if [ "$RC" = 3 ] && ! grep -q 'deleted are back' <<<"$OUT"; then pass "...and not named when it stays out"; else fail "deleted stays out" "rc=$RC $OUT"; fi

# the count is of copies, not of listed lines: two equal lines deleted and one back is one; two added and one missing is one
stack; g checkout -q bottom; put b.txt alpha beta gamma gamma; save "bottom adds two gamma"; BOTTOM="$(g rev-parse HEAD)"
g checkout -q -B child; put b.txt alpha child-beta gamma gamma; save "child edits b"; g checkout -q main; put b.txt alpha beta gamma gamma; save "bottom (squashed, b)"
put b.txt alpha main-beta; save "main drops both gamma"; reparent; put b.txt alpha main-beta child-beta gamma; amend_merge; run
is "two equal lines deleted, one back: 1 line" 3 ' 1 line(s) the default branch deleted are back.*first: gamma'
stack; g checkout -q child; put b.txt alpha child-beta; save "child edits b"; g checkout -q main; put b.txt alpha main-beta dup dup; save "main adds two dup"
reparent; put b.txt alpha main-beta child-beta dup; amend_merge; run
is "two equal lines added, one missing: 1 line" 3 ' 1 line(s) the default branch added are not in it.*first: dup'

# the lines of each file are counted once: no search per added line
stack; g checkout -q child; put b.txt alpha child-beta; save "child edits b"; g checkout -q main; { echo alpha; seq -f 'main-line-%g' 1 60; } > "$R/b.txt"; save "main adds 60 lines"
reparent; { echo alpha; seq -f 'main-line-%g' 1 59; echo child-beta; } > "$R/b.txt"; amend_merge
mkdir -p "$ROOT/count"; REAL_GREP="$(command -v grep)"; printf '#!/usr/bin/env bash\necho x >> "%s"\nexec "%s" "$@"\n' "$ROOT/count/calls" "$REAL_GREP" > "$ROOT/count/grep"; chmod +x "$ROOT/count/grep"; : > "$ROOT/count/calls"
OUT="$(PATH="$ROOT/count:$PATH" "$SC" "$(g rev-parse child)" --bottom "$BOTTOM" --default main --repo "$R" 2>&1)"; RC=$?; N="$(wc -l < "$ROOT/count/calls")"
if [ "$RC" = 3 ] && grep -q '1 line(s) the default branch added are not in it.*first: main-line-60' <<<"$OUT" && [ "$N" -lt 10 ]; then pass "60 added lines: the missing one is named, with no search per line ($N grep runs)"; else fail "per line search" "rc=$RC grep=$N $OUT"; fi

stack; g checkout -q main; put b.txt alpha beta main-added; save later; reparent
M="$(g rev-parse child)"
bad() { OUT="$("$SC" "$@" 2>&1)"; RC=$?; }
bad "$(g rev-parse child^1)" --bottom "$BOTTOM" --default main --repo "$R"; is "a commit that is not a merge: exit 2" 2 'not a merge'
bad "$M" --bottom "$(g rev-parse main)" --default main --repo "$R"; is "a --bottom the child was not stacked on: exit 2" 2 'bottom'
bad "$M" --bottom "$BOTTOM" --default bottom --repo "$R"; is "a second parent that is not on the default branch: exit 2" 2 'default'
bad "$M" --bottom 0000000000000000000000000000000000000000 --default main --repo "$R"; is "an unknown commit: exit 2" 2 'cannot read'
bad "$M" --default main --repo "$R"; is "no --bottom: exit 2" 2 'usage'
g rev-parse main > "$R/.git/shallow"; bad "$M" --bottom "$BOTTOM" --default main --repo "$R"; is "a shallow clone: exit 2, never OK" 2 'shallow'

printf '%s passed, %s failed\n' "$PASS" "$FAIL"
[ "$FAIL" = 0 ]

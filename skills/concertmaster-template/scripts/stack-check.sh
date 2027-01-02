#!/usr/bin/env bash
# stack-check.sh <merge-commit> --bottom <sha> --default <ref> [--repo <dir>]: did re-parenting a stacked branch lose a change
# of the default branch (#256 D-T29)? The case: the bottom PR was squash-merged, and the child took the default branch in by a
# MERGE commit (never a rebase, so nothing is force-pushed). It only checks: no ref, index, file or remote is touched (git
# merge-tree writes loose objects into the object store and nothing else).
#
#   <merge-commit>  that merge: first parent the child as it was, second parent a commit of the default branch
#   --bottom <sha>  the head of the bottom PR that was squashed (the child was stacked on it)
#   --default <ref> the default branch, as fetched (for example origin/main)
#
# git's own merge starts from the fork before the bottom, so it does not see the default branch taking a line of the bottom
# back out: the child's old copy stays, with no conflict. Here the merge is made again with --bottom as the base, which is the
# child's own changes on top of the default branch, and the merge commit is compared with it. Keep edits of your own out of
# the merge commit (commit them after): a path that differs is reported.
# Limit: a line the child itself moved or wrote again is the child's own. When the default branch deletes the old copy, git merges
# that cleanly from any base and the child's copy stays: that is OK here. A child that moved lines the default branch works on needs a look by hand.
#
# Output, one line per path, then the exit:
#   0  stack-check: OK      the merge holds exactly the child's changes on the default branch
#   1  stack-check: LOST    a path that differs although the merge made again has no conflict there
#   2  stack-check: ...     usage, a shallow clone, or a commit that cannot be read or is not that shape: nothing was checked. That includes a child
#                           that took the default branch in after --bottom (a merge base of the two parents is not in --bottom)
#   3  stack-check: READ    only conflicts resolved by hand: a script can show neither that something was lost nor that nothing
#                           was, so read these paths. The line says what to look at first: the child's side taken whole, a
#                           file one side deleted, a line (or a copy of one) the default branch added that is not there as
#                           written (dropped, or joined with the child's edit of the same line)
# A file added in a directory the other side renamed can belong in either place: READ too.
# A merge driver (one of the config, or the built-in union) can drop a change without a conflict: each is made to fail here, so a
# path it would have merged is a conflict to read, never an OK.
set -uo pipefail
export GIT_NO_REPLACE_OBJECTS=1

say() { printf 'stack-check: %s\n' "$(printf '%s' "$1" | LC_ALL=C tr -c '[:print:]' '?')"; }
die() { say "$1" >&2; exit 2; }
usage() { die "usage: stack-check.sh <merge-commit> --bottom <sha> --default <ref> [--repo <dir>]"; }

M="" BOTTOM="" DEFAULT="" REPO="."
while [ $# -gt 0 ]; do
  case "$1" in
    --bottom|--default|--repo)
      [ $# -ge 2 ] && [ -n "$2" ] || usage
      case "$1" in --bottom) BOTTOM="$2" ;; --default) DEFAULT="$2" ;; --repo) REPO="$2" ;; esac
      shift 2 ;;
    -*) usage ;;
    *) [ -z "$M" ] || usage; M="$1"; shift ;;
  esac
done
[ -n "$M" ] && [ -n "$BOTTOM" ] && [ -n "$DEFAULT" ] || usage

g() { git -C "$REPO" "$@"; }
# every path is read from the repository root: from a subdirectory git merge-tree would give them relative to it
top="$(g rev-parse --show-toplevel 2>/dev/null)" && [ -n "$top" ] && REPO="$top"   # a bare repository has none: as given
[ "$(g rev-parse --is-shallow-repository 2>/dev/null)" = false ] || die "$REPO is a shallow clone (or no repository): an earlier merge of the default branch can be cut off, fetch the whole history first"
commit() { g rev-parse --verify --quiet --end-of-options "$1^{commit}" || die "cannot read the commit $1 in $REPO"; }
M="$(commit "$M")" || exit 2
BOTTOM="$(commit "$BOTTOM")" || exit 2
DEFAULT="$(commit "$DEFAULT")" || exit 2
read -r -a parents <<<"$(g rev-list --parents -n 1 "$M")"
[ "${#parents[@]}" = 3 ] || die "$M is not a merge of two parents: nothing to check"
P1="${parents[1]}" P2="${parents[2]}"
g merge-base --is-ancestor "$BOTTOM" "$P1" || die "--bottom is not in the first parent: the child was not stacked on it"
g merge-base --is-ancestor "$P2" "$DEFAULT" || die "the second parent is not on the default branch"
# a default-branch commit taken in after the bottom is a second source of lines that --bottom does not hold: taken back out on the
# default branch later, such a line would look like the child's own. Every merge base of the parents must be inside --bottom
bases="$(g merge-base --all "$P1" "$P2")" || die "cannot find the merge base of the two parents"
for b in $bases; do
  g merge-base --is-ancestor "$b" "$BOTTOM" || die "the child took the default branch in after --bottom (merge base ${b:0:12}): this check cannot judge that, read the merge by hand"
done

TMP="$(mktemp -d "${TMPDIR:-/tmp}/cm-stack.XXXXXX")" || die "cannot create a temp dir"
trap 'rm -rf -- "${TMP:?}"' EXIT
drivers=(-c merge.union.driver=false)
while IFS= read -r -d '' k; do drivers+=(-c "$k=false"); done < <(g config -z --name-only --get-regexp '^merge\..*\.driver$')
# The merge is made twice: with files that one side added moved along with a directory the other side renamed, and without. Either
# place can be right, so only a path that fits neither is LOST. NUL-delimited reads and plain lists: macOS ships bash 3.2
lost=0 toread=0 trees=() conflicted=()
for moved in true false; do
  g "${drivers[@]}" -c merge.directoryRenames="$moved" merge-tree --write-tree -z --name-only --no-messages --merge-base="$BOTTOM" "$P1" "$P2" >"$TMP/merge" 2>/dev/null
  rc=$?; [ "$rc" -le 1 ] || die "git merge-tree failed (git 2.40 or later is needed)"
  tree="" n=0
  { IFS= read -r -d '' tree; while IFS= read -r -d '' p; do [ -z "$p" ] || { conflicted+=("$p"); n=$((n + 1)); }; done; } <"$TMP/merge"
  [[ "$tree" =~ ^[0-9a-f]{40,64}$ ]] || die "git merge-tree gave no tree"
  trees+=("$tree")
  [ "$rc$n" != 10 ] || { say "READ (git reports a conflict and names no path, as for a renamed directory: read the whole merge)"; toread=1; }
done
is_conflicted() { local c; for c in ${conflicted[@]+"${conflicted[@]}"}; do [ "$c" != "$1" ] || return 0; done; return 1; }
entry() { g --literal-pathspecs ls-tree "$1" -- "$2"; } # entry <tree> <path>: mode and blob, empty when it is not there
: >"$TMP/differs"
# a submodule set to ignore=all would drop out of the comparison
for tree in "${trees[@]}"; do g diff-tree --ignore-submodules=none -r -z --name-only --no-renames "$tree" "$M^{tree}" >>"$TMP/differs" || die "cannot compare the trees"; done

seen=()
while IFS= read -r -d '' p; do
  ! is_conflicted "$p" || continue
  for s in ${seen[@]+"${seen[@]}"}; do [ "$s" != "$p" ] || continue 2; done; seen+=("$p")
  got="$(entry "$M" "$p")"
  if [ -z "$(entry "${trees[0]}" "$p")$(entry "${trees[1]}" "$p")$(entry "$BOTTOM" "$p")" ]; then   # in the merge commit only: nothing of the default branch
    say "READ $p (only in the merge commit: neither side has it under this name)"; toread=1
  elif [ "$got" != "$(entry "${trees[0]}" "$p")" ] && [ "$got" != "$(entry "${trees[1]}" "$p")" ]; then
    say "LOST $p (the merge does not hold the default branch's state plus the child's own change)"; lost=1
  else say "READ $p (in a renamed directory: the file can belong in the old or the new place)"; toread=1; fi
done <"$TMP/differs"

blob() { g rev-parse --verify --quiet "$1:$2" || echo none; }
fill() { : >"$1"; [ "$2" = none ] || g cat-file blob "$2" >"$1" || die "cannot read a file of the merge"; } # fill <file> <blob>
copies() { grep -cxF -e "$1" "$2" || true; }                                                           # copies <line> <file>
seen=()
for p in ${conflicted[@]+"${conflicted[@]}"}; do
  for s in ${seen[@]+"${seen[@]}"}; do [ "$s" != "$p" ] || continue 2; done; seen+=("$p")   # both merges list it
  base="$(blob "$BOTTOM" "$p")" theirs="$(blob "$P2" "$p")" ours="$(blob "$P1" "$p")" got="$(blob "$M" "$p")"
  toread=1 side=""
  if [ "$got" = "$ours" ] && [ "$ours" != "$theirs" ]; then side="to the child's side"; else side="by hand"; fi
  if { [ "$theirs" = none ] && [ "$got" != none ]; } || { [ "$theirs" != none ] && [ "$got" = none ]; }; then
    say "READ $p (conflict resolved $side; the default branch $([ "$theirs" = none ] && echo deleted || echo keeps) it, the merge does not follow)"; continue
  fi
  # every line the default branch added since the bottom should be in the result, in as many copies as the default branch has,
  # less the copies the child itself took out. One that is not is named, not judged: a right resolution can join both edits of a line
  g diff --no-color --text --no-ext-diff --no-textconv --no-renames --ignore-submodules=none -U0 "$BOTTOM" "$P2" -- ":(top,literal)$p" \
    | awk '/^@@/ { h = 1; next } h && /^\+/ { print substr($0, 2) }' >"$TMP/added" || die "cannot read the default branch's change of $p"
  fill "$TMP/base" "$base"; fill "$TMP/ours" "$ours"; fill "$TMP/theirs" "$theirs"; fill "$TMP/got" "$got"
  missing="" n=0
  while IFS= read -r line; do
    [[ "$line" =~ [^[:space:]] ]] || continue
    removed=$(( $(copies "$line" "$TMP/base") - $(copies "$line" "$TMP/ours") )); [ "$removed" -gt 0 ] || removed=0
    [ "$(copies "$line" "$TMP/got")" -ge $(( $(copies "$line" "$TMP/theirs") - removed )) ] || { n=$((n + 1)); [ -n "$missing" ] || missing="$line"; }
  done <"$TMP/added"
  if [ "$n" -gt 0 ]; then say "READ $p (conflict resolved $side; $n line(s) the default branch added are not in it as written, or not in as many copies, first: ${missing:0:80})"
  else say "READ $p (conflict resolved $side)"; fi
done

[ "$lost" = 0 ] || exit 1
[ "$toread" = 0 ] || exit 3
say "OK the merge holds the child's changes on ${P2:0:12} and nothing else"

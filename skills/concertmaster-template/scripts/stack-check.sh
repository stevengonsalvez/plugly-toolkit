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
#
# Output, one line per path, then the exit:
#   0  stack-check: OK      the merge holds exactly the child's changes on the default branch
#   1  stack-check: LOST    a path whose merge result differs, or a conflict resolved to the child's side or without a line
#                           the default branch added
#   2  stack-check: ...     usage, or a commit that cannot be read or is not that shape: nothing was checked
#   3  stack-check: READ    only conflicts resolved by hand, with every added line of the default branch present: a script
#                           cannot show that nothing was lost, so read these paths
# shortcut: a merge driver set by .gitattributes is honoured by git merge-tree; a driver that keeps one side would hide a loss.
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
commit() { g rev-parse --verify --quiet --end-of-options "$1^{commit}" || die "cannot read the commit $1 in $REPO"; }
M="$(commit "$M")" || exit 2
BOTTOM="$(commit "$BOTTOM")" || exit 2
DEFAULT="$(commit "$DEFAULT")" || exit 2
read -r -a parents <<<"$(g rev-list --parents -n 1 "$M")"
[ "${#parents[@]}" = 3 ] || die "$M is not a merge of two parents: nothing to check"
P1="${parents[1]}" P2="${parents[2]}"
g merge-base --is-ancestor "$BOTTOM" "$P1" || die "--bottom is not in the first parent: the child was not stacked on it"
g merge-base --is-ancestor "$P2" "$DEFAULT" || die "the second parent is not on the default branch"

TMP="$(mktemp -d "${TMPDIR:-/tmp}/cm-stack.XXXXXX")" || die "cannot create a temp dir"
trap 'rm -rf -- "${TMP:?}"' EXIT
g merge-tree --write-tree -z --name-only --no-messages --merge-base="$BOTTOM" "$P1" "$P2" >"$TMP/merge" 2>/dev/null
[ $? -le 1 ] || die "git merge-tree failed (git 2.40 or later is needed)"
mapfile -d '' -t out <"$TMP/merge"
tree="${out[0]:-}"
[[ "$tree" =~ ^[0-9a-f]{40,64}$ ]] || die "git merge-tree gave no tree"
declare -A conflicted=()
for p in "${out[@]:1}"; do [ -z "$p" ] || conflicted["$p"]=1; done
g diff-tree -r -z --name-only --no-renames "$tree" "$M^{tree}" >"$TMP/differs" || die "cannot compare the trees"
mapfile -d '' -t differs <"$TMP/differs"

lost=0 toread=0
for p in "${differs[@]}"; do
  [ -n "${conflicted[$p]:-}" ] && continue
  say "LOST $p (the merge does not hold the default branch's state plus the child's own change)"; lost=1
done

blob() { g rev-parse --verify --quiet "$1:$2" || echo none; }
for p in "${!conflicted[@]}"; do
  theirs="$(blob "$P2" "$p")" ours="$(blob "$P1" "$p")" got="$(blob "$M" "$p")"
  if [ "$got" = "$ours" ] && [ "$ours" != "$theirs" ]; then say "LOST $p (conflict resolved to the child's side)"; lost=1; continue; fi
  if { [ "$theirs" = none ] && [ "$got" != none ]; } || { [ "$theirs" != none ] && [ "$got" = none ]; }; then
    say "LOST $p (the default branch $([ "$theirs" = none ] && echo deleted || echo keeps) it, the merge does not follow)"; lost=1; continue
  fi
  # every line the default branch added since the bottom must be in the result
  g diff --no-color --no-ext-diff --no-textconv --no-renames -U0 "$BOTTOM" "$P2" -- ":(literal)$p" \
    | awk '/^@@/ { h = 1; next } h && /^\+/ { print substr($0, 2) }' >"$TMP/added" || die "cannot read the default branch's change of $p"
  : >"$TMP/got"; [ "$got" = none ] || g cat-file blob "$got" >"$TMP/got" || die "cannot read $p in the merge"
  missing="" n=0
  while IFS= read -r line; do
    [[ "$line" =~ [^[:space:]] ]] || continue
    grep -qxF -e "$line" "$TMP/got" || { n=$((n + 1)); [ -n "$missing" ] || missing="$line"; }
  done <"$TMP/added"
  if [ "$n" -gt 0 ]; then say "LOST $p ($n line(s) the default branch added are not in it, first: ${missing:0:80})"; lost=1
  else say "READ $p (conflict resolved by hand)"; toread=1; fi
done

[ "$lost" = 0 ] || exit 1
[ "$toread" = 0 ] || exit 3
say "OK the merge holds the child's changes on ${P2:0:12} and nothing else"

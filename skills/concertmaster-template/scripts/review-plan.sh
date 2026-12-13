#!/usr/bin/env bash
# review-plan.sh: who reviews a pull request next, under the owner rule "ONE Opus review per PR, ever": round 1 is one Opus
# review and one Codex review of the full diff; every later review (round 2, an extra look) is a Sonnet code-reviewer,
# /agy:reviewer or Codex, the concertmaster's pick by risk. The count comes from the PR's own comments, never from memory.
#
#   scripts/review-plan.sh plan <repo> <pr> [--opus]   # prints who reviews next
#   scripts/review-plan.sh audit [<repo>...]           # one line per open PR with 2 or more Opus reviews
#
# <repo> is a repo name under github.org (config), in scope under github.only_repos. An Opus review is a comment whose FIRST line
# is `Review verdict @<7 to 40 hex>: ...` (the grammar of scripts/review-verdict.sh, shape in lib.sh CM_VERDICT_LINE_RE), that
# has a line `reviewer: opus` (any case, nothing else on the line), and whose author is a login in merge.in_session_review_authors
# (the fleet's own account; a collaborator quoting the marker does not count). The findings comment of a round that included an
# Opus review carries that line; the comment of any other round carries `reviewer: sonnet|agy|codex`.
#
# plan prints ONE line: a first word and a short reason.
#   opus+codex   no Opus review yet: round 1, both on the full diff (post the findings comment with the line `reviewer: opus`)
#   codex|agy|sonnet   an Opus review already ran: pick by risk (Codex for security paths and tricky logic, agy or Sonnet for docs
#                and simple fixes); a security P1 left after the last round goes to the owner (SKILL.md § Merge gate step 4)
#   opus         --opus: the owner asked for another Opus review; says how many ran so far
# audit prints `OPUS x<N> <org>/<repo>#<pr>` for each open PR with N of 2 or more (no argument: every repo of github.only_repos),
# at most 200 open PRs per repo; the tick shows each line in the state table. Nothing here blocks anything.
#
# Exit: 0 printed; 1 the comments could not be read (gh failed, jq or gh missing, no in_session_review_authors); 2 usage, a PR
# that is not a number, a repo out of scope. Read only: it never posts. Env CM_GH_TIMEOUT (seconds, default 30) bounds each call.
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=SCRIPTDIR/lib.sh
. "$HERE/lib.sh"

usage() { sed -n '2,24p' "$0" >&2; exit 2; }
case "${1:-}" in -h|--help) sed -n '2,24p' "$0"; exit 0 ;; esac
command -v jq >/dev/null 2>&1 || { cm_warn "review-plan.sh: jq missing"; exit 1; }
command -v gh >/dev/null 2>&1 || { cm_warn "review-plan.sh: gh missing"; exit 1; }
[ "$CM_CFG_BROKEN" -eq 0 ] || { cm_warn "review-plan.sh: config unreadable"; exit 1; }
[ -n "$CM_ORG" ] || { cm_warn "review-plan.sh: github.org is not set"; exit 2; }
AUTHORS="$(cm_cfg_json '.merge.in_session_review_authors | arrays' '[]')"
[ "$AUTHORS" != '[]' ] || { cm_warn "review-plan.sh: merge.in_session_review_authors is empty, so no comment can be told from the fleet's own"; exit 1; }
TMO="${CM_GH_TIMEOUT:-30}"

# opus_count <repo> <pr>: the number of Opus reviews on the PR; non-zero when the comments could not be read
opus_count() {
  local raw
  raw="$(cm_timeout "$TMO" gh api "repos/$CM_ORG/$1/issues/$2/comments" --paginate --jq '.[] | {user: .user.login, body: (.body // "")}' 2>/dev/null)" || return 1
  printf '%s\n' "$raw" | jq -s --argjson authors "$AUTHORS" --arg re "$CM_VERDICT_LINE_RE" '
    [ .[] | select(.user as $u | $authors | index($u))
          | select((.body | split("\n")[0] | gsub("\r$"; "")) | test($re))
          | select(.body | split("\n") | any(gsub("\r$"; "") | test("^reviewer: opus[ \t]*$"; "i")))
    ] | length' 2>/dev/null
}
repo_ok() {
  [[ $1 =~ ^[A-Za-z0-9._-]+$ ]] || { cm_warn "review-plan.sh: bad repo name '$1'"; return 2; }
  if cm_repo_excluded "$1"; then cm_warn "review-plan.sh: $1 is out of scope (github.only_repos, exclude_repo_patterns)"; return 2; fi
}

case "${1:-}" in
  plan)
    shift; force=0; pos=()
    for a in "$@"; do case "$a" in --opus) force=1 ;; -*) usage ;; *) pos+=("$a") ;; esac; done
    [ "${#pos[@]}" -eq 2 ] || usage
    repo="${pos[0]}"; pr="${pos[1]}"
    [[ $pr =~ ^[1-9][0-9]*$ ]] || { cm_warn "review-plan.sh: the pr is a number"; exit 2; }
    repo_ok "$repo" || exit 2
    if ! n="$(opus_count "$repo" "$pr")" || ! [[ $n =~ ^[0-9]+$ ]]; then cm_warn "review-plan.sh: could not read the comments of $CM_ORG/$repo#$pr"; exit 1; fi
    if [ "$force" = 1 ]; then
      echo "opus (forced by the owner; Opus reviews so far: $n)"
    elif [ "$n" -eq 0 ]; then
      echo "opus+codex (round 1, full diff; post the findings comment with the line 'reviewer: opus')"
    else
      echo "codex|agy|sonnet (Opus already reviewed this PR $n time(s); pick by risk: codex for security paths or tricky logic, agy or sonnet for docs and simple fixes; post the findings comment with the line 'reviewer: <the one you used>')"
    fi ;;
  audit)
    shift
    if [ $# -gt 0 ]; then repos=("$@"); else read -r -a repos <<<"$CM_ONLY_REPOS"; fi
    [ "${#repos[@]}" -gt 0 ] || { cm_warn "review-plan.sh: no repo given and github.only_repos is empty"; exit 2; }
    rc=0
    for repo in "${repos[@]}"; do
      repo_ok "$repo" || exit 2
      if ! prs="$(cm_timeout "$TMO" gh pr list -R "$CM_ORG/$repo" --state open --limit 200 --json number --jq '.[].number' 2>/dev/null)"; then
        cm_warn "review-plan.sh: could not list the open PRs of $CM_ORG/$repo"; rc=1; continue
      fi
      for pr in $prs; do
        [[ $pr =~ ^[1-9][0-9]*$ ]] || continue
        if n="$(opus_count "$repo" "$pr")" && [[ $n =~ ^[0-9]+$ ]]; then
          [ "$n" -lt 2 ] || echo "OPUS x$n $CM_ORG/$repo#$pr"
        else
          cm_warn "review-plan.sh: could not read the comments of $CM_ORG/$repo#$pr"; rc=1
        fi
      done
    done
    exit "$rc" ;;
  *) usage ;;
esac

#!/usr/bin/env bash
# review-plan.sh: who reviews a pull request next, under the owner rule "ONE Opus review per PR, ever": round 1 is one Opus
# review and one Codex review of the full diff; every later review (round 2, an extra look) is a Sonnet code-reviewer,
# /agy:reviewer or Codex, the concertmaster's pick by risk. The count comes from the PR's own record, never from memory.
# This is the soft guard (no hook enforces it): run it before every review, and the tick audits.
#
#   scripts/review-plan.sh plan <repo> <pr> [--opus]   # prints who reviews next
#   scripts/review-plan.sh audit [<repo>...]           # one line per open PR with 2 or more Opus reviews
#
# <repo> is a repo name under github.org (config), in scope under github.only_repos. The record read is the PR's issue comments AND
# its reviews (both paginated). An Opus review is ONE verdict of the fleet's own account (a login in merge.in_session_review_authors,
# any case; a collaborator quoting the marker does not count):
#   - its FIRST line is the verdict line of scripts/review-verdict.sh (pattern CM_VERDICT_LINE_RE in lib.sh, then a severity word
#     CLEAN, MINOR, MAJOR, CRITICAL or BLOCKER: a line with no severity is not a verdict), and
#   - it is marked Opus: a line outside any code fence that is exactly `reviewer: opus` (any case), or, for the verdicts posted
#     before the marker existed, the word Opus on the verdict line (\bOpus\b) or a line outside a fence that starts "Opus" and a
#     space, comma, colon or "(". A line `reviewer: sonnet|agy|codex|compare-read` (the round's real reviewer) overrides the
#     legacy forms.
# A verdict reposted for the same head (the sha as written, any case, one a prefix of the other, in a comment or a review) counts once. A verdict that POINTS at
# another PR's combined list (one list for a pair of PRs) carries the same `reviewer:` line on each covered PR, or it counts
# there for nothing: the count of a PR is what its own record says.
#
# plan prints ONE line: a first word and a short reason.
#   opus+codex   no Opus review yet: round 1, both on the full diff (post the findings comment with the line 'reviewer: opus')
#   codex|agy|sonnet   an Opus review already ran: pick by risk (Codex for security paths and tricky logic, agy or Sonnet for docs
#                and simple fixes); a security P1 left after the last round goes to the owner (SKILL.md § Merge gate step 4)
#   opus         --opus: the owner asked for another Opus review. A plain flag, no grant: it says how many ran so far
# audit prints `OPUS x<N> <org>/<repo>#<pr>` for each open PR with N of 2 or more (no argument: every repo of github.only_repos).
# It lists ALL open PRs (paginated; a list or a PR it could not finish is exit 1 and a warning "incomplete"). Rate: a PR whose
# updated_at is the one the last audit saw is not read again (its count comes from $CM_HOME/review-plan-audit.tsv), but every PR is
# read again once a day (an edit or a deleted comment moves nothing); CM_AUDIT_FULL=1 reads every PR now. Nothing here blocks anything.
#
# Exit: 0 printed; 1 the record could not be read (gh failed, jq or gh missing, no in_session_review_authors; audit: a list or a PR
# it could not finish); 2 usage, a PR that is not a number, a repo out of scope. Read only: it never posts (the audit cache file is
# its only write). Env CM_GH_TIMEOUT (seconds, default 30) bounds each call.
set -uo pipefail
umask 077   # owner-only files, folders and temp files: they must stay readable by this script under any umask (#403); it starts no long-lived child
HERE="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=SCRIPTDIR/lib.sh
. "$HERE/lib.sh"

usage() { sed -n '2,35p' "$0" >&2; exit 2; }
case "${1:-}" in -h|--help) sed -n '2,35p' "$0"; exit 0 ;; esac
command -v jq >/dev/null 2>&1 || { cm_warn "review-plan.sh: jq missing"; exit 1; }
command -v gh >/dev/null 2>&1 || { cm_warn "review-plan.sh: gh missing"; exit 1; }
[ "$CM_CFG_BROKEN" -eq 0 ] || { cm_warn "review-plan.sh: config unreadable"; exit 1; }
[ -n "$CM_ORG" ] || { cm_warn "review-plan.sh: github.org is not set"; exit 2; }
AUTHORS="$(cm_cfg_json '.merge.in_session_review_authors | arrays' '[]')"
[ "$AUTHORS" != '[]' ] || { cm_warn "review-plan.sh: merge.in_session_review_authors is empty, so no comment can be told from the fleet's own"; exit 1; }
TMO="${CM_GH_TIMEOUT:-30}"
CACHE="${CM_HOME:-}/review-plan-audit.tsv"

# opus_count <repo> <pr>: the number of Opus reviews on the PR; non-zero when the record could not be read
opus_count() {
  local c r
  c="$(cm_timeout "$TMO" gh api "repos/$CM_ORG/$1/issues/$2/comments" --paginate --jq '.[] | {user: (.user.login // ""), body: (.body // "")}' 2>/dev/null)" || return 1
  r="$(cm_timeout "$TMO" gh api "repos/$CM_ORG/$1/pulls/$2/reviews" --paginate --jq '.[] | {user: (.user.login // ""), body: (.body // "")}' 2>/dev/null)" || return 1
  printf '%s\n%s\n' "$c" "$r" | jq -L "$HERE" -s --argjson authors "$AUTHORS" --arg re "$CM_VERDICT_LINE_RE" '
    include "fence-lines";
    ($authors | map(ascii_downcase)) as $who
    | [ .[] | select(type == "object")
        | select((.user | ascii_downcase) as $u | $who | index($u))
        | (.body | split("\n") | map(sub("\r$"; ""))) as $all
        | ($all[0] // "") as $first
        | ($first | capture($re + " *(?<v>[A-Za-z]+)(?:[ (:]|$)")?) as $m
        | select($m != null and ($m.v | ascii_upcase | IN("CLEAN", "MINOR", "MAJOR", "CRITICAL", "BLOCKER")))
        | ($all | unfenced) as $ul
        | select(
            ($ul | any(test("^reviewer: opus[ \t]*$"; "i")))
            or (($ul | any(test("^reviewer: (sonnet|agy|codex|compare-read)[ \t]*$"; "i")) | not)
                and (($first | test("\\bOpus\\b")) or ($ul | any(test("^Opus[ ,:(]"))))))
        | ($m.s | ascii_downcase)
      ] | unique as $u | [$u[] | select(. as $s | any($u[]; . != $s and startswith($s)) | not)] | length' 2>/dev/null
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
    if ! n="$(opus_count "$repo" "$pr")" || ! [[ $n =~ ^[0-9]+$ ]]; then cm_warn "review-plan.sh: could not read the record of $CM_ORG/$repo#$pr"; exit 1; fi
    if [ "$force" = 1 ]; then
      echo "opus (asked for by the owner; Opus reviews so far: $n)"
    elif [ "$n" -eq 0 ]; then
      echo "opus+codex (round 1, full diff; post the findings comment with the line 'reviewer: opus')"
    else
      echo "codex|agy|sonnet (Opus already reviewed this PR $n time(s); pick by risk: codex for security paths or tricky logic, agy or sonnet for docs and simple fixes; post the findings comment with the line 'reviewer: <the one you used>')"
    fi ;;
  audit)
    shift
    if [ $# -gt 0 ]; then repos=("$@"); else read -r -a repos <<<"$CM_ONLY_REPOS"; fi
    [ "${#repos[@]}" -gt 0 ] || { cm_warn "review-plan.sh: no repo given and github.only_repos is empty"; exit 2; }
    for repo in "${repos[@]}"; do repo_ok "$repo" || exit 2; done
    rc=0; NEWCACHE=""; now="$(date +%s)"; usecache=0; fullts=""
    # the cache answers for a PR only within a day of the last FULL read (an edited or deleted comment does not move updated_at)
    if [ "${CM_AUDIT_FULL:-0}" != 1 ] && [ -r "$CACHE" ]; then
      fullts="$(awk -F'\t' '$1 == "#full" && $2 ~ /^[0-9]+$/ { print $2; exit }' "$CACHE")"
      if [ -n "$fullts" ] && [ "$fullts" -le "$now" ] && [ $((now - fullts)) -lt 86400 ]; then usecache=1; fi
    fi
    [ "$usecache" = 1 ] || fullts="$now"
    for repo in "${repos[@]}"; do
      # every open PR, paginated: "<number><TAB><updated_at>"
      if ! prs="$(cm_timeout "$TMO" gh api "repos/$CM_ORG/$repo/pulls?state=open&per_page=100" --paginate --jq '.[] | "\(.number)\t\(.updated_at)"' 2>/dev/null)"; then
        cm_warn "review-plan.sh: incomplete: could not list the open PRs of $CM_ORG/$repo"; rc=1; continue
      fi
      while IFS=$'\t' read -r pr upd; do
        [[ $pr =~ ^[1-9][0-9]*$ ]] || continue
        key="$CM_ORG/$repo#$pr"; n=""
        # unchanged since the last audit: reuse its count (a comment or a review moves updated_at)
        if [ "$usecache" = 1 ] && [ -n "$upd" ]; then
          n="$(awk -F'\t' -v k="$key" -v u="$upd" '$1 == k && $2 == u && $3 ~ /^[0-9]+$/ { print $3; exit }' "$CACHE")"
        fi
        if [ -z "$n" ]; then
          if ! n="$(opus_count "$repo" "$pr")" || ! [[ $n =~ ^[0-9]+$ ]]; then
            cm_warn "review-plan.sh: incomplete: could not read the record of $key"; rc=1; n=""
          fi
        fi
        [ -n "$n" ] || continue
        NEWCACHE+="$key"$'\t'"$upd"$'\t'"$n"$'\n'
        [ "$n" -lt 2 ] || echo "OPUS x$n $key"
      done <<<"$prs"
    done
    # the cache keeps only the PRs read or reused this run, written whole through a mktemp file and mv (a failed run keeps the old one)
    if [ "$rc" = 0 ] && [ -n "${CM_HOME:-}" ] && [ -d "$CM_HOME" ] && tmpc="$(mktemp "$CM_HOME/review-plan-audit.XXXXXX" 2>/dev/null)"; then
      { printf '#full\t%s\n' "$fullts"; printf '%s' "$NEWCACHE"; } > "$tmpc" 2>/dev/null && mv -f "$tmpc" "$CACHE" 2>/dev/null
    fi
    exit "$rc" ;;
  *) usage ;;
esac

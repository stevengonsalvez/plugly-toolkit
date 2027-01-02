#!/usr/bin/env bash
# lane-record.sh: the lane's state on its GitHub issue, the record that outlives any host (SKILL.md § The tick,
# references/ledger.md § Rebuild).
#
#   scripts/lane-record.sh post <lane> <state-line>   # one `cm:state <lane> <state-line>` comment, only on a change
#   scripts/lane-record.sh read <lane>                # the newest one: `<created_at> cm:state <lane> <state-line>`
#   scripts/lane-record.sh handover-post <lane>       # the handover block from stdin, one comment, only when it changed (#293)
#   scripts/lane-record.sh handover-read <lane>       # the newest: `<created_at> cm247-handover <lane>`, then the block
#
# The issue is config lanes[].issue (a number) in github.org/github.record_repo (default github.main_repo).
# <state-line> is one line, at most 200 characters, no `@` (it would notify), nothing credential-shaped; its first
# word is the lane state of the ledger (absent, spawning, running, idle, draining, gone). post compares it with the
# ledger lanes.<lane>.recordedState and makes no gh call when it is the same, so a tick may call it for every lane.
# After a post it records recordedState and recordedAt (the comment's created_at) through cm_ledger_write. No
# ledger: nothing is posted (run scripts/ledger-rebuild.sh first), so a tick without a ledger cannot spam the issue.
# read takes only comments by an OWNER, MEMBER or COLLABORATOR (anyone can comment on an issue) whose whole body
# is that one line; it prints nothing when there is none.
# The handover block (P-T11) is what the next agent on a lane, of any vendor, needs: its open PRs with their heads, its
# queue and its rules. It is a comment on the same issue whose first line is `cm247-handover <lane>`, then the block:
# at most 40 lines and 3000 characters, with a line starting `prs:`, one `queue:` and one `rules:`, each with text behind it
# that is not white space (`none` for an empty one), no `@`, nothing
# credential-shaped (refused with exit 2, no gh call). That shape rule is one definition: handover-read and the compare of
# handover-post both pick the newest trusted block that meets it, so a newer empty or partial comment hides nothing.
# handover-post posts only when the new block differs, so a lane may call it every pass; it writes no ledger field. An
# account outside OWNER, MEMBER and COLLABORATOR cannot record a handover (every read skips its comments): exit 1 with that
# reason after the post reply says so, and a later pass by that same account posts nothing while the newest block is its own
# identical one (another account's comment does not stop a poster; an unreadable login posts). The shape rule includes "no @".
# handover-read refuses to print a block that looks like it holds a credential (exit 1, the reason, none of the text).
# Exit: 0 posted, unchanged, or read; 1 gh failed or the ledger write failed (the reason on stderr: report it,
# never stop the tick on it); 2 usage, a lane with no issue, or a refused line; 3 the ledger belongs to another
# project. Env: CM_GH_TIMEOUT (default 60 s per gh call).
# shellcheck disable=SC2016  # the single-quoted filters are jq programs, not shell
set -uo pipefail
umask 077   # owner-only files, folders and temp files: they must stay readable by this script under any umask (#403); it starts no long-lived child
HERE="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=SCRIPTDIR/lib.sh
. "$HERE/lib.sh"

die() { printf 'lane-record: %s\n' "$1" >&2; exit "${2:-1}"; }
GH_TIMEOUT="${CM_GH_TIMEOUT:-60}"
LANE_STATES="absent spawning running idle draining gone"

cmd="${1:-}"; lane="${2:-}"
case "$cmd" in
  post) [ $# -eq 3 ] || die "usage: lane-record.sh post <lane> <state-line>" 2 ;;
  read) [ $# -eq 2 ] || die "usage: lane-record.sh read <lane>" 2 ;;
  handover-post|handover-read) [ $# -eq 2 ] || die "usage: lane-record.sh $cmd <lane>" 2 ;;
  -h|--help) sed -n '2,26p' "$0"; exit 0 ;;
  *) die "usage: lane-record.sh post <lane> <state-line> | read <lane> | handover-post <lane> | handover-read <lane>" 2 ;;
esac
command -v gh >/dev/null 2>&1 || die "gh not found" 1

issue="$(cm_cfg_json '.lanes' '[]' | jq -r --arg l "$lane" '[.[]? | select(.name == $l) | .issue] | first // empty | select(type == "number" and . >= 1 and . == floor)' 2>/dev/null)"
[ -n "$issue" ] || die "lane '$lane' has no lanes[].issue in the config: nothing recorded" 2
rrepo="$(cm_cfg .github.record_repo "$CM_REPO")"
if [ -z "$CM_ORG" ] || [ -z "$rrepo" ]; then die "github.org and github.record_repo (or main_repo) must be set" 2; fi
api="repos/$CM_ORG/$rrepo/issues/$issue/comments"

# gh api --paginate prints one document per page. A reply that exits 0 with no page, or a page that is not an array (`null`, an error
# object), is a failed read, never an empty comment list (#492).
PAGES='def pages: if length > 0 and all(.[]; type == "array") then add // [] else error("not a comment list") end; '

if [ "$cmd" = handover-post ] || [ "$cmd" = handover-read ]; then
  # one shape rule, for the block to post and for every block read back: a prs:, a queue: and a rules: line, each with text behind it
  # that is not white space (`none` for an empty one), at most 40 lines and 3000 characters, no @
  # one trim for both sides: TRIM cuts trailing white space (Unicode, U+00A0 too) from the block to post and from the stored body
  TRIM='def trim: sub("\\s+$"; "");'
  SHAPE='def shape($b): ($b | split("\n")) as $l | def has($k): any($l[]; startswith($k) and (.[($k | length):] | test("\\S")));
    ($l | length) <= 40 and ($b | length) <= 3000 and ($b | contains("@") | not) and has("prs:") and has("queue:") and has("rules:");'
  if [ "$cmd" = handover-post ]; then
    block="$(cat | jq -Rsr "$TRIM"' trim')" || die "cannot read the block" 1
    [ "$(jq -n --arg b "$block" "$SHAPE"' shape($b)')" = true ] || die "refused: the block needs a prs:, a queue: and a rules: line with text behind each (none for an empty one), at most 40 lines and 3000 characters, and no @ (it would notify)" 2
    if printf '%s' "$block" | cm_text_looks_secret; then die "refused: the block looks like it holds a credential" 2; fi
  fi
  err="$(mktemp "${TMPDIR:-/tmp}/cm-lane-record.XXXXXX")" || die "cannot create a temp file" 1
  trap 'rm -f -- "${err:?}"' EXIT
  raw="$(cm_timeout "$GH_TIMEOUT" gh api --paginate "$api?per_page=100" 2>"$err")" \
    || die "gh read of $CM_ORG/$rrepo#$issue failed: $(head -c 200 "$err" | tr '\n' ' ')" 1
  # every comment of this lane's marker, oldest first, with its author's association and the block under the marker line
  cands="$(printf '%s' "$raw" | jq -sc --arg m "cm247-handover $lane" "$TRIM$PAGES"'
    [ pages[] | (.body // "" | trim) as $b | select((($b | split("\n")[0] // "") | sub("\\r$"; "")) == $m)
      | {at: (.created_at // ""), id: (.id // 0), assoc: (.author_association // ""), login: (.user.login // ""), body: $b, block: ($b | sub("^[^\n]*\n?"; ""))} ]
    | sort_by(.at, .id)' 2>/dev/null)" || die "the comments of $CM_ORG/$rrepo#$issue were not a comment list" 1
  newest="$(jq -r "$SHAPE"' [.[] | select((.assoc | IN("OWNER", "MEMBER", "COLLABORATOR")) and shape(.block))] | last // empty | "\(.at) \(.body)"' <<<"$cands")" \
    || die "the handover comments of $CM_ORG/$rrepo#$issue could not be sorted: nothing printed, nothing posted" 1
  if [ "$cmd" = handover-read ]; then
    if printf '%s' "$newest" | cm_text_looks_secret; then die "the newest handover block of lane $lane looks like it holds a credential: not printed" 1; fi
    [ -z "$newest" ] || printf '%s\n' "$newest"; exit 0
  fi
  if [ "$(printf '%s\n' "$newest" | tail -n +2)" = "$block" ]; then printf 'lane-record: %s handover unchanged\n' "$lane"; exit 0; fi
  # the newest block by anyone is this one, written by an account every read skips, and that account is the one posting now:
  # posting it again would only fill the issue. Another account's comment does not stop an owner; `gh api user` is asked only here,
  # and when the login cannot be read the block is posted.
  same="$(jq -r '(last // null) as $x | if $x != null and $x.block == $b and ($x.assoc | IN("OWNER", "MEMBER", "COLLABORATOR") | not) then "same \($x.login)" else "no" end' --arg b "$block" <<<"$cands")" \
    || die "the handover comments of $CM_ORG/$rrepo#$issue could not be compared: nothing printed, nothing posted" 1
  if [ "${same%% *}" = same ] && [ -n "${same#same }" ]; then
    me="$(cm_timeout "$GH_TIMEOUT" gh api user --jq .login 2>/dev/null)" || me=""
    if [ -n "$me" ] && [ "$me" = "${same#same }" ]; then
      die "this account cannot record a handover: the newest block on $CM_ORG/$rrepo#$issue is this one, written by this account, which is not an OWNER, MEMBER or COLLABORATOR: nothing posted" 1
    fi
  fi
  resp="$(cm_timeout "$GH_TIMEOUT" gh api -X POST "$api" -f body="cm247-handover $lane"$'\n'"$block" 2>"$err")" \
    || die "gh post to $CM_ORG/$rrepo#$issue failed (nothing recorded, the next pass tries again): $(head -c 200 "$err" | tr '\n' ' ')" 1
  case "$(printf '%s' "$resp" | jq -r '.author_association // ""' 2>/dev/null)" in
    OWNER|MEMBER|COLLABORATOR) ;;
    *) die "this account cannot record a handover: its comment on $CM_ORG/$rrepo#$issue is posted but is not from an OWNER, MEMBER or COLLABORATOR, so every read skips it" 1 ;;
  esac
  printf 'lane-record: %s handover posted %s\n' "$lane" "$(printf '%s' "$resp" | jq -r '.html_url // "(no url)"' 2>/dev/null)"
  exit 0
fi

if [ "$cmd" = read ]; then
  err="$(mktemp "${TMPDIR:-/tmp}/cm-lane-record.XXXXXX")" || die "cannot create a temp file" 1
  trap 'rm -f -- "${err:?}"' EXIT
  # ponytail: reads every page of the issue; a GraphQL `last:` query if a lane issue grows past a few thousand comments
  raw="$(cm_timeout "$GH_TIMEOUT" gh api --paginate "$api?per_page=100" 2>"$err")" \
    || die "gh read of $CM_ORG/$rrepo#$issue failed: $(head -c 200 "$err" | tr '\n' ' ')" 1
  printf '%s' "$raw" | jq -sr --arg p "cm:state $lane " "$PAGES"'
    [ pages[] | select((.author_association // "") | IN("OWNER", "MEMBER", "COLLABORATOR"))
      | (.body // "" | sub("\\s+$"; "")) as $b
      | select(($b | startswith($p)) and ($b | test("[\\r\\n]") | not))
      | {at: (.created_at // ""), id: (.id // 0), body: $b} ]
    | sort_by(.at, .id) | last // empty | "\(.at) \(.body)"' 2>/dev/null \
    || die "the comments of $CM_ORG/$rrepo#$issue were not a comment list" 1
  exit 0
fi

line="$3"
case "$line" in *$'\n'*|*$'\r'*|*@*) die "refused: the state line must be one line with no @ in it" 2 ;; esac
[ "${#line}" -le 200 ] || die "refused: the state line is longer than 200 characters" 2
state="${line%% *}"
case " $LANE_STATES " in *" $state "*) ;; *) die "refused: the first word '$state' is not a lane state ($LANE_STATES)" 2 ;; esac
if printf '%s' "$line" | cm_text_looks_secret; then die "refused: the state line looks like it holds a credential" 2; fi

L="$(cm_ledger_path)"
cm_ledger_guard "$L" || exit 3
[ -s "$L" ] || die "no ledger at $L: nothing posted (run scripts/ledger-rebuild.sh first)" 1
last="$(jq -r --arg l "$lane" '.lanes[$l].recordedState // empty' "$L" 2>/dev/null)" || die "ledger $L unreadable: nothing posted" 1
if [ "$last" = "$line" ]; then printf 'lane-record: %s unchanged\n' "$lane"; exit 0; fi

err="$(mktemp "${TMPDIR:-/tmp}/cm-lane-record.XXXXXX")" || die "cannot create a temp file" 1
trap 'rm -f -- "${err:?}"' EXIT
resp="$(cm_timeout "$GH_TIMEOUT" gh api -X POST "$api" -f body="cm:state $lane $line" 2>"$err")" \
  || die "gh post to $CM_ORG/$rrepo#$issue failed (nothing recorded, the next tick tries again): $(head -c 200 "$err" | tr '\n' ' ')" 1
at="$(printf '%s' "$resp" | jq -r '.created_at // empty' 2>/dev/null)"
[ -n "$at" ] || at="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
now="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
# recordedAt is GitHub's created_at: ledger-rebuild.sh compares it with the issue, never a host clock
cm_ledger_write '.lanes[$l].recordedState = $s | .lanes[$l].recordedAt = $at | .updatedAt = $now' \
  --arg l "$lane" --arg s "$line" --arg at "$at" --arg now "$now" \
  || die "posted to $CM_ORG/$rrepo#$issue but the ledger was not written: the next tick may post it again" 1
printf 'lane-record: %s posted %s\n' "$lane" "$(printf '%s' "$resp" | jq -r '.html_url // "(no url)"' 2>/dev/null)"

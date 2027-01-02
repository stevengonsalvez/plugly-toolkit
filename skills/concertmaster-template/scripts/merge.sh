#!/usr/bin/env bash
# merge.sh <pr> <40-hex head sha> [--dry-run]: the evidence command, the ci gate, the merge and its verify, then one journal line,
# in ONE call pinned to one head (#247 P-T12). It is NOT the whole merge gate: the list at the end names what the caller still does.
# The same steps were typed by hand every merge (3 merge variants in one session, a gate living in a temp folder that a reboot
# lost). Before step 1 it checks its input and the merge line and takes a lock ($CM_HOME/merge-<org>-<repo>-<pr>.lock, a symlink
# to the holder's pid, so two runs for one PR never overlap). Then, in order, stopping at the first that fails:
#   1. evidence   cfg.merge.gates.evidence with {pr} {org} {repo} {head} filled (default: scripts/pr-evidence.sh {pr} {head}
#                 --json, which also runs scripts/review-verdict.sh): exit 0 AND its STDOUT is cfg.merge.gates.ready_value
#                 (default MERGE_READY, never empty): JSON with exactly one "result" key, equal to it, and no reasons; else
#                 exactly one non-empty line that is the value alone or pr-evidence.sh's billing line, a trailing CR
#                 dropped. Never a substring (NOT_MERGE_READY is not ready); stderr is shown on a FAIL, never matched.
#   1b. review    scripts/review-verdict.sh {pr} {head}, always (also behind a custom evidence command): exit 0, the review of
#                 record at this head counted only on the ids the merging lane journaled.
#   2. ci gate    cfg.merge.gates.ci_gate, filled: exit 0. It must be set: the literal "none" skips it and says so; empty or
#                 absent is refused.
#   2b. base      only with cfg.merge.gates.require_current_base true (default false, and only an absent key or false is off: any other value, an empty one or null
#                 included, is refused): the PR's base branch (gh pr view) and a compare of it with <head> (gh api): behind_by must be 0. A read that fails or answers
#                 something else refuses, and each read runs under the step timeout like every other step. The base can still advance between this read and the merge; the pin covers the head only.
#   3. merge      cfg.merge.env_prefix + cfg.merge.command, filled, then ` --match-head-commit <head>` appended by this script
#                 as the last two words, so a push after step 1 fails the merge at gh. Both fields are checked before step 1
#                 by the allowlist in scripts/lib.sh cm_merge_line_check (config-check.sh runs the same one): read its
#                 header for what the line may hold. Every step runs under CM_MERGE_STEP_TIMEOUT seconds (default 600).
#   4. verify     after EVERY merge command it reads the PR (gh pr view, with env_prefix): only MERGED with this head goes
#                 on (a 0 exit can mean gh skipped a PR merged by someone else at another head, or, on a base with a
#                 merge queue, enqueued the PR or armed auto-merge, so an open PR is read again, 3 times a few seconds
#                 apart; a failed command can have merged on the server); another state or head, or a read that fails,
#                 is exit 3 and nothing is journaled, after a disarm attempt for a PR that is not MERGED or CLOSED, or unread (below). Then
#                 cfg.merge.gates.verify_merged, filled (default: scripts/verify-merged.sh {pr}): exit 0.
#   5. journal    one line `merged #<pr> at <sha> as <merge commit>` in the pr-sweeper lane journal (scripts/lane-journal.sh
#                 append pr-sweeper ...), the head the read proved. It is the pr-sweeper's own record; no script reads it.
# The placeholders are filled only with checked values (a whole number without leading zeros, 40 hex, the configured org and repo
# with no .. in them); each command is run by `bash -c` from config the owner wrote, never from PR text. --dry-run runs steps 1
# to 2b and prints `merge: would run: <env_prefix> <the filled merge.command>` (the marker, never the prefix).
# What stays the CALLER's before it calls merge.sh (references/lanes.md, pr-sweeper merge gate; SKILL.md, Merge gate):
#   - an automated review bot's verdict (cfg.merge.gates.review_verdict), in the merge-gate hook (SKILL.md, Merge gate)
#   - screenshots for a visible UI change (2a) and the migration check (3a)
#   - the rails and approved-only classes (cfg.merge.approved_only_classes)
#   - the freeze: scripts/fleet-state.sh check
# Output: one line per step `<step>: ok|FAIL|skipped <detail>` (a command's own output is cleaned: printable characters only, a
# token or credential masked, 200 characters at most), then `merged #<pr> at <head12>` and `journal: ok|FAIL` as the LAST line, or `REFUSED #<pr>: <why>`.
# Exit (this script's own codes, 0 to 4, or 130 and 143 when interrupted by INT or TERM; a step's 124, 137 or 142 is that
# child's status, shown in its FAIL line): 0 merged (or --dry-run passed evidence, review, the ci gate and the base check); 1 refused (input,
# config, lock, evidence, review, ci gate or base; nothing merged); 3 the PR is not merged at this head after the merge command (or
# the outcome is unknown: look now; first a disarm is attempted for a PR that is not MERGED or CLOSED, or unread: auto-merge turned off and the PR
# taken out of a merge queue, one `disarm:` line each, or the PR's new state named, or the failed attempt said); 4 merged but not verified on the default branch: look
# now; 2 usage.
set -uo pipefail
umask 077   # owner-only files, folders and temp files: they must stay readable by this script under any umask (#403); it starts no long-lived child
HERE="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=SCRIPTDIR/lib.sh
. "$HERE/lib.sh"
PR="${1:-}"; HEAD="${2:-}"; DRY=0
[ "${3:-}" = --dry-run ] && DRY=1
[[ "$PR" =~ ^[1-9][0-9]{0,9}$ && "$HEAD" =~ ^[0-9a-f]{40}$ ]] && { [ $# -eq 2 ] || { [ $# -eq 3 ] && [ "$DRY" = 1 ]; }; } \
  || { cm_warn "usage: merge.sh <pr> <40-hex head sha> [--dry-run]"; exit 2; }
declare -F cm_pid_alive >/dev/null || { echo "REFUSED #$PR: lib.sh has no cm_pid_alive: it is older than merge.sh, and a held lock could be named gone; install the lib.sh that came with it"; exit 1; }
[ "${CM_CFG_BROKEN:-0}" -eq 0 ] || { echo "REFUSED #$PR: config unreadable"; exit 1; }
[[ "$CM_ORG" =~ ^[A-Za-z0-9._-]+$ && "$CM_REPO" =~ ^[A-Za-z0-9._-]+$ && "$CM_ORG" != *..* && "$CM_REPO" != *..* && "$CM_ORG" != . && "$CM_REPO" != . ]] || { echo "REFUSED #$PR: org or repo is not a plain name"; exit 1; }
fill() { local c="$1"; c="${c//\{pr\}/$PR}"; c="${c//\{head\}/$HEAD}"; c="${c//\{org\}/$CM_ORG}"; c="${c//\{repo\}/$CM_REPO}"; printf '%s' "$c"; }
# every step is bounded: CM_MERGE_STEP_TIMEOUT seconds (default 600), so a hung gh never holds the per-PR lock for ever; a
# step that times out says "timed out after <n>s" first in its FAIL line and is a failure, never ready. A timeout is exit
# 124 (timeout, gtimeout), 137 (a step that ignored TERM, killed CM_TIMEOUT_KILL_S seconds later; a SIGKILL from outside
# also exits 137, and is read the same way) or 142 (cm_timeout's perl fallback dies of SIGALRM); the FAIL line names the
# number.
# shortcut: on a host with neither timeout nor gtimeout, cm_timeout's perl fallback signals only the direct child, so a
# grandchild that keeps the pipe open can outlive the bound; coreutils timeout is on every supported host.
STEP_T="${CM_MERGE_STEP_TIMEOUT:-600}"; [[ "$STEP_T" =~ ^[1-9][0-9]{0,4}$ ]] || STEP_T=600
CM_TIMEOUT_KILL_S=10; export -n CM_TIMEOUT_KILL_S   # read by cm_timeout in this shell only, never in a step's environment, even when the caller exported it: SIGKILL this long after TERM
timed_out() { case "$1" in 124|137|142) return 0 ;; esac; return 1; }
run() { # run <command>: runs it by bash -c, returns its exit code; stdout and stderr together are kept in $OUT, never printed raw
  OUT="$(cm_timeout "$STEP_T" bash -c "$1" 2>&1)"; local rc=$?
  timed_out "$rc" && OUT="timed out after ${STEP_T}s (exit $rc)${OUT:+: $OUT}"
  return "$rc"
}
run_out() { # run_out <command>: as run, but $OUT is stdout only and $ERR stderr (shown on a FAIL, never matched)
  local e; e="$(mktemp "${TMPDIR:-/tmp}/cm-merge-err.XXXXXX")" || { OUT=""; ERR="cannot create a temp file"; return 1; }
  OUT="$(cm_timeout "$STEP_T" bash -c "$1" 2>"$e")"; local rc=$?; ERR="$(cat "$e")"; rm -f -- "$e"
  # on a timeout the note leads OUT, so a step that printed 200 characters first still shows it (OUT is matched only on 0)
  timed_out "$rc" && OUT="timed out after ${STEP_T}s (exit $rc)${OUT:+: $OUT}"
  return "$rc"
}
# Whatever a command printed reaches a lead's context only through clean: newlines and tabs become a space, escape
# sequences and every other non-printable byte are dropped (so one inside a token cannot split it), and a credential is
# masked up to the next space, a quoted value up to its closing quote or the end (perl, case-insensitive): a GitHub token, an Authorization header value, the password in a
# https://user:pass@ url (to its last @), an x-access-token, the value after a key naming a token, password, passwd,
# secret, api key, access key, private key, cookie or session (given with = or :, JSON included), a --token, --password
# or --secret argument, an AWS key id (AKIA, ASIA), an sk-ant- or sk-proj- key and a JWT (eyJ...).
# Escape sequences are dropped BEFORE the mask (the ESC byte is passed in, not written as \x1b, so BSD sed reads it too), so
# one inside a token cannot split it past the mask. show cuts the result to 200 characters AFTER the mask, so a token cut in
# half is never shown.
ESC=$'\033'; BEL=$'\007'; CR=$'\r'
clean() {
  printf '%s' "$1" | LC_ALL=C sed -E "s/${ESC}\\[[0-9;?]*[ -\\/]*[@-~]//g; s/${ESC}[]P^_][^${BEL}${ESC}]*(${BEL}|${ESC}\\\\)?//g; s/${ESC}.//g" \
    | tr '\n\r\t' '   ' | LC_ALL=C tr -cd '[:print:]' \
    | LC_ALL=C perl -pe '# hide: the rules of one run. What they leave of a quoted value behind its first word is then deleted; nothing is put in or
        # moved before they run, so nothing they hide can show.
        sub hide { local $_ = shift;
        s/(gh[pousr]|github_pat)_[A-Za-z0-9_]{10,}/gh?_***/g;
        s/(authorization"?\s*[:=]?\s*"?((bearer|token|basic)\s+)?"?)[^\s]+/$1***/gi;
        s#(://[^/:@\s]*):\S*@#$1:***@#g; s/x-access-token:[^@\s]+/x-access-token:***/gi;
        s/([A-Za-z_-]*(token|password|passwd|secret|api[_-]?key|access[_-]?key|private[_-]?key|cookie|session)"?\s*[:=]\s*"?)(?!\*\*\*)[^\s]+/$1***/gi;
        s/(--(token|password|secret))(\s+|=)[^\s]+/$1$3***/gi;
        s/\b(AKIA|ASIA)[0-9A-Z]{16}/$1***/g; s/\bsk-(ant|proj)-[A-Za-z0-9_-]+/sk-$1-***/g; s/\beyJ[A-Za-z0-9_-]{8,}(\.[A-Za-z0-9_-]*)*/eyJ***/g;
        $_ }
        my @rest;
        while (/(?:(?:token|password|passwd|secret|api[_-]?key|access[_-]?key|private[_-]?key|cookie|session|authorization)["\x27]?\s*[:=]\s*(?:(?:bearer|token|basic)\s+)?|authorization["\x27]?\s*(?:bearer|token|basic)\s+|--(?:token|password|secret)(?:\s+|=))(["\x27])((?:\\.|(?!\1).)*)(\1?)/gi) {
          my ($quote, $value, $closed) = ($1, $2, $3);
          $value =~ s/^(?:bearer|token|basic)\s+//i;
          push @rest, [$1, $quote, $closed] if $value =~ /^\S*(\s.*)$/s;
        }
        $_ = hide($_);
        for my $r (@rest) {
          my ($tail, $quote, $closed) = @$r;
          my $end = $closed ? "(?=\Q$quote\E)" : "\\z";
          for my $form ($tail, hide($tail)) { last if s/\Q$form\E$end// }   # as written, or as the rules left it
        }'
}
show() { clean "$1" | cut -c1-200; }

# The merge line is checked before any gate runs, by the allowlist both this script and config-check.sh use
# (scripts/lib.sh cm_merge_line_check): `gh pr merge {pr}`, a few plain flags and the repo once as -R {org}/{repo}; the
# env prefix only GH_TOKEN or GH_ENTERPRISE_TOKEN words with plain values. Both are run by
# `bash -c` with the pin appended as the last two words, so nothing in them may start a second command, expand, glob,
# quote or take the pin as a value. --admin is always refused: a merge that needs to pass branch protection
# stops and asks the owner.
# Read as config-check reads them (lib.sh cm_merge_str): a list or a number is refused, never joined into a line.
MCMD="$(cm_merge_str "$CM_CFG_JSON" .merge.command)" || { echo "merge: FAIL merge.command is not a string"; echo "REFUSED #$PR: merge"; exit 1; }
PREFIX="$(cm_merge_str "$CM_CFG_JSON" .merge.env_prefix)" || { echo "merge: FAIL merge.env_prefix is not a string"; echo "REFUSED #$PR: merge"; exit 1; }
[ -n "${MCMD//[[:space:]]/}" ] || { echo "merge: FAIL merge.command is empty"; echo "REFUSED #$PR: merge"; exit 1; }
if ! why="$(cm_merge_line_check "$MCMD" "$PREFIX")"; then echo "merge: FAIL $(show "$why")"; echo "REFUSED #$PR: merge"; exit 1; fi
# an absent key or false is off; anything else that is not true, an empty value and null included, is refused, never read as off
# (cm_cfg_json drops a null, so the key is asked for here)
BASEREQ="$(printf '%s' "$CM_CFG_JSON" | jq -r '.merge.gates | if type == "object" and has("require_current_base") then .require_current_base | tojson else "false" end' 2>/dev/null)"
case "$BASEREQ" in true|false) ;; *) echo "base: FAIL merge.gates.require_current_base is not true or false"; echo "REFUSED #$PR: base"; exit 1 ;; esac
# One merge.sh per PR at a time: $CM_HOME/merge-<org>-<repo>-<pr>.lock, a symlink to the holder's pid (creating a symlink is
# atomic and fails when the name exists), removed on every exit. A run that does not get it touches nothing and leaves the
# other run's lock alone, and names the pid and whether it still runs. A kill -9 leaves the link: remove it by hand.
LOCK="$CM_HOME/merge-$CM_ORG-$CM_REPO-$PR.lock"
mkdir -p "$CM_HOME" 2>/dev/null
if ln -s -- "$$" "$LOCK" 2>/dev/null; then trap '[ "$(readlink -- "$LOCK" 2>/dev/null)" != "$$" ] || rm -f -- "$LOCK"' EXIT; trap 'exit 130' INT; trap 'exit 143' TERM HUP
else
  holder="$(readlink -- "$LOCK" 2>/dev/null)"
  if [[ "$holder" =~ ^[1-9][0-9]*$ ]] && ! cm_pid_alive "$holder"; then
    echo "REFUSED #$PR: $LOCK is held by pid $holder, which is gone: if no merge.sh runs, remove it by hand"
  else echo "REFUSED #$PR: another merge.sh for this PR holds $LOCK (pid ${holder:-unknown})"; fi
  exit 1
fi
EVID="$(cm_cfg .merge.gates.evidence "")"; [ -n "$EVID" ] || EVID="'$HERE/pr-evidence.sh' {pr} {head} --json"
# cm_cfg answers its default for an empty string too, so read the value as JSON: absent is MERGE_READY, "" or blanks is refused
READY="$(cm_cfg_json .merge.gates.ready_value '"MERGE_READY"' | jq -r 'if type == "string" then . else tojson end')"
[ -n "${READY//[[:space:]]/}" ] || { echo "evidence: FAIL merge.gates.ready_value is empty"; echo "REFUSED #$PR: evidence"; exit 1; }
# ready_exact: stdout is ONE JSON object with exactly one top-level "result" key, equal to the value (a duplicate key is
# refused: jq keeps the last one), and no reasons (absent or [], given once); or (not JSON) exactly one non-empty line, a trailing CR
# dropped, that is the value alone or pr-evidence.sh's billing line "<value> (billing mode, waived <n>, never-start <n>)".
# Never a substring: NOT_MERGE_READY, a reason, a second line or a PR title holding the value is not ready.
ready_exact() {
  if jq empty <<<"$OUT" >/dev/null 2>&1; then
    # a raw \u escape could spell a key twice ("re\u0061sons"): refused, as are reasons given as anything but [] or absent
    ! grep -qF '\u' <<<"$OUT" \
      && jq -e -s --arg r "$READY" 'length == 1 and (.[0] | type == "object" and .result == $r and ((has("reasons") | not) or .reasons == []))' <<<"$OUT" >/dev/null 2>&1 \
      && [ "$(jq -c --stream 'select(length == 2 and (.[0] | length) == 1 and .[0][0] == "result")' <<<"$OUT" 2>/dev/null | wc -l)" -eq 1 ] \
      && [ "$(grep -o '"reasons"[[:space:]]*:' <<<"$OUT" | wc -l)" -le 1 ]   # a second reasons key could hide a list (a stray match only refuses)
  else
    local lines; lines="$(printf '%s\n' "$OUT" | sed "s/${CR}\$//" | grep -v '^[[:space:]]*$')"
    [ -n "$lines" ] && [ "$(printf '%s\n' "$lines" | wc -l)" -eq 1 ] || return 1
    [ "$lines" = "$READY" ] || { [ "${lines#"$READY "}" != "$lines" ] && [[ "${lines#"$READY "}" =~ ^\(billing\ mode,\ waived\ [0-9]+,\ never-start\ [0-9]+\)$ ]]; }
  fi
}
if run_out "$(fill "$EVID")" && ready_exact; then echo "evidence: ok $(show "$READY")"
else echo "evidence: FAIL $(show "$OUT${ERR:+ stderr: $ERR}")"; echo "REFUSED #$PR: evidence"; exit 1; fi
# 1b: the review of record, always, so a custom evidence command cannot skip it
if run "'$HERE/review-verdict.sh' $PR $HEAD"; then echo "review: ok $(show "$(printf '%s' "$OUT" | head -n 1)" | cut -c1-120)"
else echo "review: FAIL $(show "$OUT")"; echo "REFUSED #$PR: review"; exit 1; fi

# cm_cfg answers its default for an empty string too, so read it as JSON: "none" skips, empty or absent is refused
CI="$(cm_cfg_json .merge.gates.ci_gate '""' | jq -r 'if type == "string" then . else "" end')"
if [ -z "${CI//[[:space:]]/}" ]; then echo "ci gate: FAIL merge.gates.ci_gate is not set (a command, or none)"; echo "REFUSED #$PR: ci gate"; exit 1
elif [ "$CI" = none ]; then echo "ci gate: skipped (merge.gates.ci_gate is none)"
elif run "$(fill "$CI")"; then echo "ci gate: ok"
else echo "ci gate: FAIL $(show "$OUT")"; echo "REFUSED #$PR: ci gate"; exit 1; fi

# 2b: with require_current_base the head must contain the branch it merges into (#256 D-T26). Read here, last before the merge, so a
# custom evidence command cannot skip it. Any read that fails or answers something else refuses.
base_no() { echo "base: FAIL $1"; echo "REFUSED #$PR: base"; exit 1; }
if [ "$BASEREQ" = true ]; then
  run_out "gh pr view $PR -R $CM_ORG/$CM_REPO --json baseRefName" || base_no "the base branch of the PR could not be read: $(show "$OUT${ERR:+ stderr: $ERR}")"
  base="$(jq -r '.baseRefName | strings' <<<"$OUT" 2>/dev/null)" || base_no "the base branch of the PR could not be read"
  [[ "$base" =~ ^[A-Za-z0-9._/-]+$ && "$base" != *..* ]] || base_no "the base branch of the PR could not be read as a plain ref name"
  # the base name is checked above, so it can go into the command line
  run_out "gh api repos/$CM_ORG/$CM_REPO/compare/$base...$HEAD --jq .behind_by" || base_no "the compare of the head with $base failed: $(show "$OUT${ERR:+ stderr: $ERR}")"
  behind="$OUT"
  [[ "$behind" =~ ^(0|[1-9][0-9]*)$ ]] || base_no "the compare of the head with $base gave no commit count"
  [ "$behind" = 0 ] || base_no "the head is $behind commits behind $base: merge $base into the branch and gate the new head"
  echo "base: ok $base is in the head"
fi

M="${PREFIX:+$PREFIX }$(fill "$MCMD") --match-head-commit $HEAD"
if [ "$DRY" = 1 ]; then echo "merge: would run: <env_prefix> $(clean "$(fill "$MCMD") --match-head-commit $HEAD")"; exit 0; fi
MERGE_FAILED=0
if run "$M"; then echo "merge: ok"
else echo "merge: FAIL $(show "$OUT")"; MERGE_FAILED=1; fi

# After EVERY merge command the PR is read (with env_prefix, so the same token, on gh's one host): a 0 exit does not prove our
# head merged (gh skips a PR someone else already merged at another head; on a base with a merge queue gh enqueues the PR, or
# arms auto-merge while checks are pending), and a failed one
# may have merged on the server. Only MERGED with this head goes on to verify and the journal; anything else, or a read
# that fails, is exit 3 with no journal line.
# disarm: a PR that is not MERGED or CLOSED after the merge command (OPEN, or a state the read did not give), or one the read
# could not see, may be armed for auto-merge or sit in a merge queue, which would land it later with no verify and no journal line. One query reads the state, the head, the auto-merge
# and the queue entry (one JSON document, as read_pr requires); a PR whose state is not OPEN, or not readable, is only
# reported (look now), else each is undone, one `disarm:` line per step naming the PR's head as GitHub has it, or unknown
# when it is not 40 hex (an arm, even one our own merge command made, can outlive a push, so it may be for another head than
# ours). A line that says the query failed, or that its answer was refused, names no head from the query (the unread-path
# line names our pinned head instead); the line for an arm field the answer lacked names the head the query gave, and a
# field that is missing is said after the other one is undone. A refused answer is never printed, only its length. The exit stays 3. The
# state, head and id checks run in the C locale, so [A-Z] never matches an accented letter.
disarm() {
  local LC_ALL=C
  local q='query($o:String!,$r:String!,$n:Int!){repository(owner:$o,name:$r){pullRequest(number:$n){id state headRefOid autoMergeRequest{enabledAt} mergeQueueEntry{id}}}}'
  local d='mutation($id:ID!){dequeuePullRequest(input:{id:$id}){clientMutationId}}' pr id auto queued state ph
  if ! run_out "${PREFIX:+$PREFIX }gh api graphql -f query='$q' -f o=$CM_ORG -f r=$CM_REPO -F n=$PR"; then
    echo "disarm: FAIL auto-merge and the merge queue could not be read: $(show "$OUT${ERR:+ stderr: $ERR}"): look now"; return 0
  fi
  # an answer that exits 0 but is refused is never printed: GitHub does not echo the token, but a string the mask does not know must not come out
  if ! pr="$(jq -ces 'select(length == 1) | .[0].data.repository.pullRequest | objects' <<<"$OUT" 2>/dev/null)"; then
    echo "disarm: FAIL auto-merge and the merge queue could not be read: the answer was refused (${#OUT} characters, not shown): look now"; return 0
  fi
  id="$(jq -r '.id // ""' <<<"$pr")"; auto="$(jq -r '.autoMergeRequest != null' <<<"$pr")"; queued="$(jq -r '.mergeQueueEntry != null' <<<"$pr")"
  state="$(jq -r '.state // ""' <<<"$pr")"; [[ "$state" =~ ^[A-Z_]{1,20}$ ]] || state=unknown
  ph="$(jq -r '.headRefOid // ""' <<<"$pr")"; [[ "$ph" =~ ^[0-9a-f]{40}$ ]] && ph="${ph:0:12}" || ph=unknown
  [ "$state" = OPEN ] || { echo "disarm: the PR is now $state at $ph, nothing disarmed: look now"; return 0; }
  # a field the answer does not hold was never read: say which, and still undo what the other one shows
  local note="" ha hq
  ha="$(jq -r 'has("autoMergeRequest")' <<<"$pr")"; hq="$(jq -r 'has("mergeQueueEntry")' <<<"$pr")"
  if [ "$ha" != true ] && [ "$hq" != true ]; then note="disarm: the auto-merge and merge queue fields were not read (PR head $ph): look now"; echo "$note"; return 0
  elif [ "$ha" != true ]; then note="disarm: the auto-merge field was not read (PR head $ph): look now"
  elif [ "$hq" != true ]; then note="disarm: the merge queue field was not read (PR head $ph): look now"; fi
  [ "$auto" = true ] || [ "$queued" = true ] || { echo "${note:-disarm: nothing armed or queued (PR head $ph)}"; return 0; }
  if [ "$auto" = true ]; then
    if run "${PREFIX:+$PREFIX }gh pr merge $PR -R $CM_ORG/$CM_REPO --disable-auto"; then echo "disarm: auto-merge turned off (PR head $ph)"
    else echo "disarm: FAIL auto-merge is still armed (PR head $ph): $(show "$OUT"): look now"; fi
  fi
  if [ "$queued" = true ]; then
    if ! [[ "$id" =~ ^[A-Za-z0-9_=-]+$ ]]; then echo "disarm: FAIL the PR is in a merge queue (PR head $ph) and its id is unreadable: look now"
    elif run "${PREFIX:+$PREFIX }gh api graphql -f query='$d' -f id=$id"; then echo "disarm: removed from the merge queue (PR head $ph)"
    else echo "disarm: FAIL the PR is still in the merge queue (PR head $ph): $(show "$OUT"): look now"; fi
  fi
  [ -z "$note" ] || echo "$note"
}
# read_pr: stdout only (a gh notice on stderr never breaks it), exactly one JSON object
read_pr() { run_out "${PREFIX:+$PREFIX }gh pr view $PR -R $CM_ORG/$CM_REPO --json state,headRefOid,mergeCommit" && jq -e -s 'length == 1 and (.[0] | type == "object")' >/dev/null 2>&1 <<<"$OUT"; }
for try in 1 2 3; do
  read_pr || { echo "verify: FAIL the PR could not be read after the merge command (pinned head ${HEAD:0:12}): $(show "$OUT${ERR:+ stderr: $ERR}")"; disarm; echo "REFUSED #$PR: merge (outcome unknown: look now)"; exit 3; }
  V="$OUT"
  # an open PR after a 0 exit may be a queue merge still landing: read again, a bounded number of times
  [ "$MERGE_FAILED" = 0 ] && [ "$try" -lt 3 ] && jq -e '.state == "OPEN"' >/dev/null 2>&1 <<<"$V" || break
  sleep "${CM_MERGE_REREAD_S:-3}"
done
if ! jq -e --arg h "$HEAD" '.state == "MERGED" and .headRefOid == $h' >/dev/null 2>&1 <<<"$V"; then
  st="$(show "$(jq -r '"\(.state) at \(.headRefOid)"' <<<"$V" 2>/dev/null)")"
  case "$st" in
    "MERGED at "*) echo "verify: FAIL merged by someone else: the PR is $st, not ${HEAD:0:12}"; echo "REFUSED #$PR: merge (merged by someone else at another head)" ;;
    *) echo "verify: FAIL the PR is $st, not MERGED at ${HEAD:0:12} (read $try time(s): a queued merge is not recorded here)"
       jq -e '.state == "MERGED" or .state == "CLOSED"' >/dev/null 2>&1 <<<"$V" || disarm
       echo "REFUSED #$PR: merge (not merged at this head)" ;;
  esac
  exit 3
fi
VER="$(cm_cfg .merge.gates.verify_merged "")"; [ -n "$VER" ] || VER="'$HERE/verify-merged.sh' {pr}"
if run "$(fill "$VER")"; then echo "verify: ok $(show "$(printf '%s' "$OUT" | tail -n 1)" | cut -c1-120)"
else echo "verify: FAIL $(show "$OUT")"; echo "merged #$PR at ${HEAD:0:12} but NOT VERIFIED on the default branch: look now"; exit 4; fi
[ "$MERGE_FAILED" = 0 ] || echo "merge: the command failed but the PR is merged"

# The journal result is the LAST line, so a failure is the last thing the lead reads.
echo "merged #$PR at ${HEAD:0:12}"
MC="$(jq -r '.mergeCommit.oid // "" | select(test("^[0-9a-f]{40}$"))' <<<"$V" 2>/dev/null)"
"$HERE/lane-journal.sh" append pr-sweeper "merged #$PR at $HEAD as ${MC:-unknown} (scripts/merge.sh)" >/dev/null 2>&1 \
  && echo "journal: ok" || echo "journal: FAIL (the merge stands; add the line by hand)"
exit 0

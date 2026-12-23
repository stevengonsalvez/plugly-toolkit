#!/usr/bin/env bash
# auto-reap.sh: the tick removes finished lanes, it does not only list them.
# DRY RUN by default. --apply acts. Removal goes ONLY through scripts/teardown.sh (a dry run first, then --apply), and none of
# its gates is loosened: no --force-standing, --accept-unmerged-beads or --beads-unreadable-ok is ever passed; --allow-no-pr only by rule 7.
# The tick calls it with timeout 600000 ms. Its own deadline is 480 s (reap.budget_s, refused above 500), so the caller never cuts an act.
#
#   scripts/auto-reap.sh [--apply] [--host H]... [--budget SECS] [--slow-s SECS]
#                        [--classify F] [--discover F] [--ledger F] [--wake F] [--health F]   # --wake default $CM_HOME/last-wake.txt
#   scripts/auto-reap.sh --verdicts [same inputs]     # TSV host, name, "idle <time> · <verdict>" for every lane (cm-status reads it)
#
# It runs scripts/lane-sweep.sh, takes the `reap` and `adopt` rows, and acts on each one, one lane at a time per PHYSICAL machine (a
# host read under two names is one machine), machines in parallel, inside ONE deadline counted from launch (reap.budget_s, default
# 480; a lane it did not reach is DEFERRED, an --apply is never started without time to finish it, then it is left to finish; every read and
# dry run is cut at the time left and then says DEFERRED, never a blocker; a terminal close starts only with its full 60 s left):
#   1. Only a lane whose PR is MERGED (classify, and the teardown dry run must say so) is removed. The teardown dry run decides; its
#      gates include HEAD being the merged PR head or an ancestor of it, no live child, a clean and fully pushed tree, no open or
#      unknown beads, no open follow-up. A closed or an unknown PR is a BLOCKED row; a lane with NO PR follows rule 7.
#   2. Never removable: a path that is not the root of a LINKED git worktree (a main checkout, a plain folder): BLOCKED main-checkout.
#   3. No ledger row: adopted with standing false ONLY when ALL hold: a done-merged or done-selfreported lane, UNOWNED (classify gives it
#      no owner), not lane-shaped, not the concertmaster, exactly one fresh discovery row, no ledger row at all for the path under any host name of this machine (dead or
#      alive), a known parent (none) and no epic tag. Anything else is a BLOCKED row. A row that reaches the lane's
#      real folder through a symlinked path counts as a row of the lane: standing or not, the lane is a BLOCKED row.
#   4. teardown refuses only because the lane's own finished session is still open (and, with it, ignored files): the pane is read, and
#      (a process teardown lists counts as that session only when it runs in that very terminal) only an empty prompt with no output for reap.quiet_s (120) closes it: that ONE terminal (the very handle teardown refused on, read
#      again right before the close), by exact handle, with its saved tab. A failed read, a missing lastOutputAt, a menu, a question, a
#      background shell, task or agent (BG_RE below) or Plugly saying working, waiting, permission or blocked means
#      busy. The lane comment is re-read right before the close and before the removal; keep, ask, blocked, needs or waiting-owner stops it.
#      Ignored files re-run teardown with --salvage. An agent could still start again between the last look (the pane, read directly before the close) and the close: Plugly has no
#      combined check-and-close. A SLOW host (the dry run took over reap.slow_s, 120): the session is
#      closed and the folder is kept for a later run.
#   5. A lane closed on purpose is recorded asleep in the ledger (so status says asleep and no pass reopens it). When a host's Plugly does
#      not answer nothing is stopped, closed or removed there: a BLOCKED row, the folder stays. This script never signals a process.
#   6. Every other refusal (dirty or unpushed work, open or unknown beads, open follow-ups, child worktrees, a standing lane) is ONE
#      named BLOCKED row, also written to the ledger row as reapBlocker.
#   7. A lane with NO PR of any state whose own state line is cm:done: removed reap.no_pr_wait_hours (48) after the first
#      applied run that saw it done (ledger doneAt, doneHead). The clock starts again on another state, a new commit or any activity after it;
#      no readable activity is a BLOCKED row. Its report files (reap.salvage_paths) are listed with their blob ids on its host, copied to a
#      private temp dir and compared with that list, every file and file name scanned (scan-secrets.sh --strict), pushed from a fresh clone
#      to the PRIVATE repo reap.salvage_repo under salvage/<host>/<lane>/<date>-<HEAD12>/ (never mixed with other files there), one push at a time, and read back from the remote blob by
#      blob. The last step before teardown --apply reads the remote again and compares it, HEAD and the files on the host once more; any difference is a BLOCKED row. teardown runs with --allow-no-pr --salvage --expect-head <HEAD> --to-trash, all its other gates in force:
#      the folder is MOVED to ~/.trash/reaped-<date>/ on its host, never deleted, so what is written there late is kept.
#      There is no default repo: with reap.salvage_repo unset or none such a lane is a BLOCKED salvage row, listed and never removed.
#      No report file, a file that is not plain UTF-8 text (the scan cannot see into it), commits that are on no branch origin lists or
#      were never merged, a PR that holds HEAD under another branch name (teardown.sh), a secret, a symlink, a short copy or an unproven push: BLOCKED, everything stays. So does a process in the session's terminal that is neither a shell nor the agent.
# Leads: a standing lane whose epic is closed (teardown --retire-check refuses it only with the standing gate) gets ONE LEAD-DONE
#   row. The script NEVER retires a lead (hard rule 27). Who decides is config reap.lead_retirement: owner (default: the row asks the
#   owner) or concertmaster (the tick puts the lead to sleep with lane-health.sh sleep).
# Copies of one session (--health) are read FIRST: every lane of that session, flagged dup or not, and a lane whose own row is
#   flagged dup (two processes in one worktree), is left out whole, and each session with copies gets one
#   BLOCKED dup-tie row that names them and the earlier writer. Nothing is stopped: the owner picks.
# Restart check: Plugly on a host started (health hosts[].daemonAt, or bootAt: a boot starts it too) after the health document the last run used: the saved tabs of
#   every lane the ledger records asleep there (a sleeping lead's too: they are dead tabs, not its session) are closed again with --dead,
#   unless a live agent runs there or its comment holds it. One that could not be closed keeps pendingTabClose for the next run;
#   when even that cannot be written, the restart mark (refs) stays where it was and the next run checks the same start again.
# Hosts: a machine under two names is one machine (cm_host_map, lib.sh).
# Repeats: a reap, adopt, nudge or SPAWN row (both forms) that shows in two applied runs with neither an action nor a named blocker (a
#   row of this script for that host and lane, a DEFERRED one included, or a ledger statusAt newer than the previous run and not over 60 s in the future) is a BLOCKED row and the run exits 5.
# Stale input: classify, discover (and health) older than reap.max_input_age_s (1800) or missing a host the lane is on: nothing acted on.
#
# Rows (stdout, one per line, printable ASCII): REAPED, ADOPTED, SALVAGED, CLOSED-SESSION, CLOSED-TABS, RESTART-CHECK <host>, LEAD-DONE, WAIT, DEFERRED, BLOCKED <lane> <host> <category>: <reason>, and in a dry run
#   WOULD-REAP, WOULD-ADOPT, WOULD-SALVAGE, WOULD-CLOSE-SESSION, WOULD-CLOSE-TABS, then a count line `auto-reap: ...`. Categories: standing session-busy dirty unpushed beads followups children open-pr no-ledger-row
#   not-single-task main-checkout teardown secret salvage outage other repeat dup-tie.
# State: $CM_HOME/auto-reap-seen.json (repeats, last run time, refs: the health document last used per machine), $CM_HOME/auto-reap-last.json (the verdicts), both written by --apply only.
# Exit: 0 done (BLOCKED rows are outcomes, not failures); 2 usage; 3 CHECK INCOMPLETE (an input could not be read or is stale: nothing
#   acted); 4 another --apply run holds the lock (flock; never taken from a live holder); 5 a repeated row, or the repeat state could not
#   be saved. Test hooks (CM_TEST=1 only): CM_TEARDOWN, CM_REAP_NOFLOCK, CM_REAP_SALVAGE_URL, CM_NOW, CM_NOW_FILE (a file holding the clock).
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=SCRIPTDIR/lib.sh
. "$HERE/lib.sh"

APPLY=0; VERDICTS=0; HOSTS_ONLY=""
CLS="$CM_HOME/last-classify.json"; DISC="$CM_HOME/last-discover.json"; LEDGER="${CM_LEDGER:-$CM_HOME/ledger.json}"; WAKE=""; HEALTH=""; HEALTH_GIVEN=0
BUDGET="$(cm_cfg .reap.budget_s 480)"; SLOW_S="$(cm_cfg .reap.slow_s 120)"; QUIET_S="$(cm_cfg .reap.quiet_s 120)"
MAX_AGE="$(cm_cfg .reap.max_input_age_s 1800)"; APPLY_MIN_S="$(cm_cfg .reap.apply_min_s 60)"; LEAD_BY="$(cm_cfg .reap.lead_retirement owner)"; APPLY_OK="$(cm_cfg .reap.apply false)"
WAIT_H="$(cm_cfg .reap.no_pr_wait_hours 48)"; SALVAGE_REPO="$(cm_cfg .reap.salvage_repo)"; [ "$SALVAGE_REPO" != none ] || SALVAGE_REPO=""
SALVAGE_PATHS="$(cm_cfg .reap.salvage_paths ".agents/research .agents/plans .agents/handover .agents/reports")"
usage() { awk 'NR > 1 { if (!/^#/) exit; sub(/^# ?/, ""); print }' "$0"; exit 2; }
num() { case "$2" in ''|*[!0-9]*) cm_warn "auto-reap.sh: $1 needs a whole number"; exit 2 ;; esac; }
while [ $# -gt 0 ]; do
  case "$1" in
    --apply) APPLY=1 ;;
    --verdicts) VERDICTS=1 ;;
    --host|--budget|--slow-s|--classify|--discover|--ledger|--wake|--health)
      [ $# -ge 2 ] && [ -n "$2" ] || { cm_warn "auto-reap.sh: $1 needs a value"; exit 2; }
      case "$1" in
        --host) HOSTS_ONLY="$HOSTS_ONLY $2 " ;;
        --budget) num "$1" "$2"; BUDGET="$2" ;; --slow-s) num "$1" "$2"; SLOW_S="$2" ;;
        --classify) CLS="$2" ;; --discover) DISC="$2" ;; --ledger) LEDGER="$2" ;; --wake) WAKE="$2" ;; --health) HEALTH="$2"; HEALTH_GIVEN=1 ;;
      esac
      shift ;;
    -h|--help) usage ;;
    *) cm_warn "auto-reap.sh: unknown arg: $1"; usage ;;
  esac
  shift
done
for v in BUDGET SLOW_S QUIET_S MAX_AGE APPLY_MIN_S WAIT_H; do num "reap config $v" "${!v}"; done
[ -z "$SALVAGE_REPO" ] || [[ "$SALVAGE_REPO" =~ ^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$ ]] || { cm_warn "auto-reap.sh: reap.salvage_repo must be owner/name, or none"; exit 2; }
for v in $SALVAGE_PATHS; do case "/$v/" in //*|/-*|*/../*|*/./*|*[!A-Za-z0-9._/-]*) cm_warn "auto-reap.sh: reap.salvage_paths holds '$v': plain folder paths inside the worktree only"; exit 2 ;; esac; done
# the tick calls this script with a 600 s timeout: a deadline near it would let the caller kill a removal half way
[ "$BUDGET" -le 500 ] || { cm_warn "auto-reap.sh: reap.budget_s (or --budget) is $BUDGET: never above 500, the caller's timeout is 600 s"; exit 2; }
# a new fleet turns removal on itself: until config reap.apply is true, an --apply from the tick is a dry run
if [ "$APPLY" = 1 ] && [ "$APPLY_OK" != true ]; then APPLY=0; echo "auto-reap: reap.apply is not true in config, so this run is a dry run (set reap.apply: true to let the tick remove lanes)"; fi
case "$LEAD_BY" in owner|concertmaster) ;; *) cm_warn "auto-reap.sh: reap.lead_retirement is owner or concertmaster, not '$LEAD_BY'"; exit 2 ;; esac
command -v jq >/dev/null 2>&1 || { cm_warn "auto-reap.sh: jq is needed"; exit 2; }
[ -n "$HEALTH" ] || HEALTH="$CM_HOME/last-health.json"
# teardown.sh reads the ledger through CM_LEDGER; ours must be the very file it reads, and every write below goes to it
export CM_LEDGER="$LEDGER"
[ "$(cm_ledger_path)" = "$LEDGER" ] || { cm_warn "auto-reap.sh: --ledger and the ledger teardown.sh reads differ"; exit 2; }

TD="$HERE/teardown.sh"; NOFLOCK=0
if [ "${CM_TEST:-}" = 1 ]; then TD="${CM_TEARDOWN:-$TD}"; NOFLOCK="${CM_REAP_NOFLOCK:-0}"; fi
# the real teardown.sh reads $CM_HOME/ledger.json and nothing else
if [ "$TD" = "$HERE/teardown.sh" ] && cm_ledger_conflict; then cm_warn "auto-reap.sh: the ledger ($LEDGER) is not the file teardown.sh reads ($CM_HOME/ledger.json)"; exit 2; fi
now() {
  if [ "${CM_TEST:-}" = 1 ] && [ -n "${CM_NOW_FILE:-}" ] && [ -r "$CM_NOW_FILE" ]; then cat "$CM_NOW_FILE"   # a clock a test moves during the run
  elif [ "${CM_TEST:-}" = 1 ] && [ -n "${CM_NOW:-}" ]; then printf '%s\n' "$CM_NOW"; else date +%s; fi
}
iso() { date -u -d "@$1" +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || date -u -r "$1" +%Y-%m-%dT%H:%M:%SZ; }
clean() { printf '%s' "$*" | LC_ALL=C tr -c ' -~' '?' | cut -c1-220; }
DEADLINE=$(( $(now) + BUDGET ))

TMP="$(mktemp -d "${TMPDIR:-/tmp}/cm-auto-reap.XXXXXX")" || { cm_warn "auto-reap.sh: cannot create a temp dir"; exit 2; }
cleanup() { rm -rf -- "${TMP:?}"; }
trap cleanup EXIT
if [ "$APPLY" = 1 ]; then
  mkdir -p "$CM_HOME"
  # only a kernel lock: it is dropped when this process ends however it ends, and a live holder is never robbed. No flock, no --apply.
  if [ "$NOFLOCK" = 1 ] || ! command -v flock >/dev/null 2>&1; then echo "auto-reap: --apply needs flock(1) to take its lock; not available here, nothing done"; exit 2; fi
  exec 9>>"$CM_HOME/auto-reap.flock"
  flock -n 9 || { echo "auto-reap: another --apply run holds the lock"; exit 4; }
fi

# ---- inputs: read, fresh, and the machine's own names -----------------------------------------------------------------
# the wake flags come from a saved lane-wake-check output (the tick writes $CM_HOME/last-wake.txt); none saved is none flagged.
# This script reads files only: it never runs the fleet CLI through the sweep.
if [ -z "$WAKE" ]; then WAKE="$CM_HOME/last-wake.txt"; [ -r "$WAKE" ] || { WAKE="$TMP/no-wake.txt"; : > "$WAKE"; }; fi
SW_ARGS=(--classify "$CLS" --discover "$DISC" --ledger "$LEDGER" --wake "$WAKE")
"$HERE/lane-sweep.sh" "${SW_ARGS[@]}" > "$TMP/sweep.txt" 2>"$TMP/sweep.err"; SRC=$?
if [ "$SRC" -ne 0 ]; then
  grep -E '^(UNREAD|lane-sweep:)' "$TMP/sweep.txt" | head -5
  echo "auto-reap: CHECK INCOMPLETE: the sweep could not read every input (exit $SRC); nothing acted on"; exit 3
fi
# every name a host goes by in any input, mapped to one name per physical machine (cm_host_map, lib.sh): local, or one remote read under two names
IN_NAMES=(); while IFS= read -r nm; do [ -z "$nm" ] || IN_NAMES+=("$nm"); done < <({ jq -r '.items[]?.host | strings' "$CLS"; jq -r '(.worktrees[]?.host, .hosts[]?.name) | strings' "$DISC"
  [ ! -r "$HEALTH" ] || jq -r '(.hosts[]?.host, .sessions[]?.host) | strings' "$HEALTH"; } 2>/dev/null | sort -u)
HMAP="$(cm_host_map "$LEDGER" ${IN_NAMES[@]+"${IN_NAMES[@]}"} 2>/dev/null)" && [ -n "$HMAP" ] \
  || { echo "auto-reap: CHECK INCOMPLETE: the host names could not be told apart; nothing acted on"; exit 3; }
# shellcheck disable=SC2016  # jq program
CANON='def S: if type == "string" then . else "" end; def npath: S | sub("/+$"; "");
  def canon: (if . == null then "local" else S end) | ($hmap[ascii_downcase] // .);'
canon_host() { printf '%s' "$1" | jq -R -r --argjson hmap "$HMAP" "$CANON"' canon'; }
_hosts=" "; for nm in $HOSTS_ONLY; do _hosts="$_hosts$(canon_host "$nm") "; done; [ -z "$HOSTS_ONLY" ] || HOSTS_ONLY="$_hosts"

# fresh: the classification and the discovery are younger than one tick (reap.max_input_age_s), else nothing is acted on
NOW_S="$(now)"
AGES="$(jq -r --argjson now "$NOW_S" '(.generatedAt // "" | if test("^[0-9]{4}-") then (try (sub("\\.[0-9]+Z$"; "Z") | fromdateiso8601) catch null) else null end) as $t | if $t == null then "unknown" else ($now - $t | tostring) end' "$CLS" 2>/dev/null)
$(jq -r --argjson now "$NOW_S" '(.generatedAtMs // null) as $t | if $t == null then "unknown" else ($now - ($t / 1000 | floor) | tostring) end' "$DISC" 2>/dev/null)"
for a in $AGES; do
  case "$a" in unknown|*[!0-9-]*|'') echo "auto-reap: CHECK INCOMPLETE: classify or discover carries no generation time, so it cannot be called fresh; nothing acted on"; exit 3 ;; esac
  [ "$a" -ge -60 ] || { echo "auto-reap: CHECK INCOMPLETE: classify or discover is dated ${a#-}s in the future; nothing acted on"; exit 3; }
  [ "$a" -le "$MAX_AGE" ] || { echo "auto-reap: CHECK INCOMPLETE: classify or discover is ${a}s old (over reap.max_input_age_s $MAX_AGE); nothing acted on"; exit 3; }
done
CLS_GEN=$(( NOW_S - $(printf '%s\n' "$AGES" | head -1) ))
jq -e '.hosts | type == "array"' "$DISC" >/dev/null 2>&1 || { echo "auto-reap: CHECK INCOMPLETE: discover lists no hosts; nothing acted on"; exit 3; }
# the health document, when one is read, must be fresh too
if [ -r "$HEALTH" ] && jq -e '.sessions | type == "array"' "$HEALTH" >/dev/null 2>&1; then
  HA="$(jq -r --argjson now "$NOW_S" '(.generatedAt // .checkedAt // .at // null) as $g | (if ($g | type) == "string" and ($g | test("^[0-9]{4}-")) then (try ($g | sub("\\.[0-9]+Z$"; "Z") | fromdateiso8601) catch null) elif ($g | type) == "number" then (if $g > 100000000000 then ($g / 1000 | floor) else $g end) else null end) as $t | if $t == null then "unknown" else ($now - $t | tostring) end' "$HEALTH" 2>/dev/null)"
  case "$HA" in unknown|''|*[!0-9-]*) HEALTH_BAD="it carries no generation time" ;; *) if [ "$HA" -lt -60 ] || [ "$HA" -gt "$MAX_AGE" ]; then HEALTH_BAD="it is ${HA}s old"; else HEALTH_BAD=""; fi ;; esac
else HEALTH_BAD=""; HEALTH_UNREADABLE=1; fi
# duplicate sessions are read BEFORE any lane is touched: a lane with a copy is left out, and without a fresh readable health document
# nothing is applied (a dry run only says so)
if [ "$APPLY" = 1 ] && [ "$VERDICTS" = 0 ]; then
  [ -z "${HEALTH_UNREADABLE:-}" ] || { echo "auto-reap: CHECK INCOMPLETE: the health document $HEALTH is missing or not a session list, so duplicate sessions cannot be ruled out; nothing acted on"; exit 3; }
  [ -z "$HEALTH_BAD" ] || { echo "auto-reap: CHECK INCOMPLETE: the health document is not used ($HEALTH_BAD), so duplicate sessions cannot be ruled out; nothing acted on"; exit 3; }
fi
: > "$TMP/duplanes.tsv"
if [ -z "${HEALTH_UNREADABLE:-}" ] && [ -z "$HEALTH_BAD" ]; then
  # shellcheck disable=SC2016  # jq program
  jq -r --argjson hmap "$HMAP" "$CANON"'
    # EVERY row of a session is held when two processes run it, flagged dup or not. A row flagged on its own (lane-health reports two processes
    # in one worktree as ONE row) is held too, but not when its session shows twice as one process: that is one machine read under two names
    [ .sessions[] | (.live | objects // {}) as $l | {name: (.name | S), host: (.host | canon), path: (.path | npath), dup: (.dup == true), pids: ([ .pids | arrays | .[] ] | unique),
        sid: ($l.sessionId | if type == "string" then . else "" end), pid: $l.pid, at: ($l.lastTranscriptAt | S)} ] as $all
    | ([ $all[] | select(.sid != "") ] | group_by(.sid)[]), ($all[] | select(.sid == "") | [.])
    | sort_by([.host, .pid]) as $rows | ([ $rows[] | select(.pid != null) ] | unique_by([.host, .pid])) as $g
    | (if ($g | length) > 1 then $rows else [ $rows[] | select(.dup and (($rows | length) == 1 or (.pids | length) > 1)) ] end) as $held | select($held | length > 0)
    | (if ($g | length) > 1 then ($g | map("\(.name)@\(.host):\(.pid)") | join(", ")) else ($held[0] | "\(.name)@\(.host), more than one process there\(if (.pids | length) > 1 then ": \(.pids | map(tostring) | join(" "))" else "" end)") end) as $list
    | ([ $g[].at ] | max) as $last | ([ $g[] | select(.at != $last) | "\(.name)@\(.host):\(.pid)" ] | join(", ")) as $old   # who wrote first, when every copy has a time
    | (if $old == "" or any($g[]; .at == "") then "" else ", the earlier write is \($old)" end) as $old
    | $held[] | "\(.host)\t\(.path)\t\(.name)\t\($list)\t\($old)"' "$HEALTH" > "$TMP/duplanes.tsv" 2>/dev/null \
    || { : > "$TMP/duplanes.tsv"; HEALTH_BAD="its session list could not be read"
         [ "$APPLY" != 1 ] || { echo "auto-reap: CHECK INCOMPLETE: the duplicate read failed on the health document ($HEALTH_BAD), so duplicate sessions cannot be ruled out; nothing acted on"; exit 3; }; }
fi
# hosts whose discovery was not whole: their lanes are not judged
jq -r --argjson hmap "$HMAP" "$CANON"' .hosts[] | select(.reachable != true or .truncated == true) | .name | canon' "$DISC" | sort -u > "$TMP/badhosts.txt"
jq -r --argjson hmap "$HMAP" "$CANON"' .hosts[] | select(.reachable == true and .truncated != true) | .name | canon' "$DISC" | sort -u > "$TMP/goodhosts.txt"

jq -R -s -c '[ split("\n")[] | capture("^IDLE (?<n>[^ ]+) (?<h>[^ ]+) (?<why>[^ ]+) (?<o>nudge|reap|adopt|keep|ask) (?<r>.*)$")? ]' "$TMP/sweep.txt" > "$TMP/idle.json"
# done_state: the lane's own state line (the first line, a cm:asleep mark put before it aside) is cm:done; any other state is not done
EP_JQ='def ep: if type == "string" then (try (sub("\\.[0-9]+Z$"; "Z") | fromdateiso8601) catch null) else null end;'
DONE_JQ="$EP_JQ"' def done_state: comment_segs | map(select(test("^cm:asleep(\\s|:|$)") | not)) | (first // "") | test("^cm:done(\\s|:|$)");'
# a lane that left cm:done since a clock was started went back to work: its clock is dropped, whatever the sweep calls it now
if [ "$APPLY" = 1 ]; then
  # shellcheck disable=SC2016  # jq program
  BACK="$(jq -r -L "$HERE" --argjson hmap "$HMAP" --slurpfile d "$DISC" 'include "comment-segs";'"$CANON $DONE_JQ"' ($d[0].worktrees // []) as $wts
    | (.workers // {}) | to_entries[] | select((.value | type) == "object" and .value.doneAt != null) | . as $w
    | select(any($wts[]; type == "object" and (.host | canon) == ($w.value.host | canon) and (.path | npath) == ($w.value.path | npath) and (.comment | done_state | not))) | .key' "$LEDGER" 2>/dev/null)" \
    && { [ -z "$BACK" ] || cm_ledger_write 'reduce ($ids | split("\n")[]) as $i (.; del(.workers[$i].doneAt, .workers[$i].doneHead))' --arg ids "$BACK" >/dev/null 2>&1; } \
    || { echo "auto-reap: CHECK INCOMPLETE: the 48 h clocks of lanes that went back to work could not be reset; nothing acted on"; exit 3; }
fi
# candidates: a reap or adopt row joined to its classify item, ledger rows and discovery row; also an idle lane with no PR whose state is
# cm:done (its agent has exited, so the sweep can only say "ask")
# shellcheck disable=SC2016  # jq program
jq -n -c -L "$HERE" --argjson hmap "$HMAP" --slurpfile c "$CLS" --slurpfile d "$DISC" --slurpfile l "$LEDGER" --slurpfile idle "$TMP/idle.json" 'include "comment-segs";'"$CANON $CM_JQ_STATE_DEFS $DONE_JQ"'
  ($c[0].items // []) as $items | ($d[0].worktrees // []) as $wts | ($l[0].workers // {}) as $W
  | $idle[0][] | select(.o == "reap" or .o == "adopt" or (.o == "ask" and .why == "idle")) | . as $r
  | ([ $items[] | select(type == "object" and ((.name // (.path | npath | split("/") | last)) | S | gsub("[^ -~]"; "?") | .[0:60]) == $r.n) | select((.host | canon) == ($r.h | canon)) ]
      | unique_by([(.path | npath), .class, (.pr.state // "")])) as $m   # one lane read under two names of its machine is one lane
  | if ($m | length) != 1 then {name: $r.n, host: $r.h, chost: ($r.h | canon), amb: ($m | length)} else
    $m[0] as $i
    | ([ $W | to_entries[] | select((.value | type) == "object")
         | select((.value.host | canon) == ($i.host | canon) and ((.value.path // .value.worktree // .value.worktreePath // "") | npath) == ($i.path | npath)) ]) as $any
    | ([ $any[] | select((.value.state | cm_state_dead) | not) ]) as $ws
    | ([ $wts[] | select(type == "object" and (.host | canon) == ($i.host | canon) and (.path | npath) == ($i.path | npath)) ]) as $dr
    | ($dr[0] // {}) as $d0
    | ([ $dr[] | .comment | S ] | join("\n")) as $cm
    | {name: $r.n, host: ($i.host // "local"), chost: ($i.host | canon), path: $i.path, cls: $i.class, pr: ($i.pr.state // "" | S), own: ($i.ownerSource // ""),
       outcome: $r.o, idleMin: ($i.idleMinutes // null), wn: ($ws | length), anyrow: ($any | length), wid: ($ws[0].key // ""), standing: $ws[0].value.standing,
       wstate: ($ws[0].value.state // ""), nd: ([ $dr | group_by(.host)[] | length ] | max // 0),
       parent: (if ($dr | length) > 0 and all($dr[]; has("parentWorktreeId")) and ([ $dr[].parentWorktreeId ] | unique | length) == 1 then (($d0.parentWorktreeId // "") | tostring) else "?" end),
       done: (($dr | length) > 0 and all($dr[]; .comment | done_state)), held: ([ $cm | comment_segs[] | select(test("^cm:(keep|ask|blocked|needs|waiting-owner)(\\s|:|$)")) ] | length > 0),
       doneRaw: ($ws[0].value.doneAt // ""), doneAt: ($ws[0].value.doneAt | ep), doneHead: ($ws[0].value.doneHead // ""),
       closedAt: (if $ws[0].value.asleepBy == "auto-reap" then ($ws[0].value.asleepAt | ep) else null end),
       epictag: ($cm | test("epic=")), kind: ($ws[0].value.lane // ""),
       dname: ([ $dr[] | .displayName // .name // "" | S ] | unique | map(select(. != ""))),
       keepopen: (([ $cm, ($ws[0].value | if type == "object" then [.note, .lastComment, .task, .comment, .status] | map(select(type == "string")) | join(" ") else "" end) ] | join(" ")) | test("KEEP OPEN"; "i"))} end
  | select($r.o != "ask" or (.done == true and (.held | not) and .pr == ""))' > "$TMP/cands.raw" \
  && jq -s -c 'reduce .[] as $c ([]; if any(.[]; .chost == $c.chost and .name == $c.name and .path == $c.path) then . else . + [$c] end) | .[]' "$TMP/cands.raw" > "$TMP/cands.ndjson" \
  || { echo "auto-reap: CHECK INCOMPLETE: the candidate list could not be computed"; exit 3; }

# ---- helpers ------------------------------------------------------------------------------------------------------
ORCA="$(cm_cli)" || exit 2
hrun() { # <host> <script> [args]: run a bash script on a host (local, or over ssh to cm_ssh_target, under a timeout); stdin goes to it
  local h="$1" s="$2" t; shift 2
  if [ "$h" = local ]; then cm_timeout "$(cap 60)" bash -c "$s" _ "$@"; return; fi
  t="$(cm_ssh_target "$h")"
  case "$t" in -*|*[[:space:]]*|'') return 255 ;; esac
  cm_timeout "$(cap 60)" ssh -o BatchMode=yes -o ConnectTimeout=10 "$t" "bash -c $(printf '%q' "$s") _ $(printf '%q ' "$@")"
}
CLOSE_S=60   # a terminal close gets all of this, never less: one that lands but answers after its timeout would leave the ledger wrong
cli() { local h="$1" hs=(); shift; cm_cli_host_into hs "$h" || return 2; cm_timeout "${CLI_S:-$(cap 60)}" "$ORCA" "$@" ${hs[@]+"${hs[@]}"} --json </dev/null 2>/dev/null; }
left() { echo $(( DEADLINE - $(now) )); }
td() { [ "$1" -gt 0 ] || return 124; cm_timeout "$1" "$TD" "${@:2}" </dev/null 2>&1; }   # timeout 0 would mean none at all
row() { printf '%s\n' "$(clean "$*")"; }
# a named blocker: the row, and the same words on the lane's ledger row (apply only). Once the deadline has passed a read that failed was
# cut by it, so it proves nothing: DEFERRED, and no blocker is written. What a step that ACTS reports (acted=1) is always a blocker
blk() { # <category> <reason>   (uses name, host, wid, acted of the lane being judged)
  if [ -z "${acted:-}" ] && [ "$(left)" -le 0 ]; then row "DEFERRED $name $host the ${BUDGET}s deadline ran out while this lane was read; next run"; return 0; fi
  row "BLOCKED $name $host $1: $2"
  [ "$APPLY" = 1 ] && [ -n "${wid:-}" ] && cm_ledger_write 'if .workers[$id] then .workers[$id].reapBlocker = {category: $c, reason: $r, at: $t} else . end' \
    --arg id "$wid" --arg c "$1" --arg r "$(clean "$2" | cut -c1-160)" --arg t "$(iso "$(now)")" >/dev/null 2>&1
  return 0
}

# What a pane shows while work runs that closing the terminal would kill (shells, Monitors, background subagents and tasks).
BG_RE='[0-9]+ (local |background |remote )?(shell|task|agent|monitor|subagent|bash)(e?s)?\b|in the background|ctrl\+t to (show|manage) (tasks|shells|agents)|to manage (tasks|shells)|background (task|shell|agent|monitor)'
# the lane's agent terminals: handle, idle|busy. Idle needs POSITIVE evidence: a readable pane that ends on an empty prompt, no menu, no
# interrupt hint, no background shell, task or agent (a "N shell", "N local agent", "Waiting for N background agent", a task row), no question
# to the owner, and a numeric lastOutputAt older than QUIET_S. Anything else is busy.
# the LAST prompt line of the pane is empty and nothing sits under it but the status bar (a footer line, a border): text typed under an
# empty-looking prompt line, or a prompt with words in it, is a session someone is using
prompt_empty() { # <screen text>
  local n rest
  n="$(printf '%s\n' "$1" | grep -nE '^[[:space:]│|]*[>❯]' | tail -1 | cut -d: -f1)"; [ -n "$n" ] || return 1
  grep -Eq '^[[:space:]]*(│[[:space:]]*)?[>❯][[:space:]]*(│[[:space:]]*)?$' <<<"$(sed -n "${n}p" <<<"$1")" || return 1
  rest="$(printf '%s\n' "$1" | sed -n "$((n + 1)),\$p" | grep -vE '^[[:space:]╭╰─╮╯┌└┐┘│]*$')"
  [ -z "$rest" ] && return 0
  [ "$(printf '%s\n' "$rest" | grep -c .)" -le 3 ] && ! grep -qvE "$CM_FOOTER_RE" <<<"$rest"
}
# every yes/no grep in this script reads a here-string: `printf | grep -q` under pipefail can lose a match (grep exits first, printf gets
# SIGPIPE), and a lost menu or background task would read as an idle pane
agent_terms() { # <host> <path> -> lines "handle<TAB>idle|busy"; non-zero when the list could not be read
  local h="$1" p="$2" tl hnd scr last age out body
  [ -n "$BG_RE" ] || return 1
  tl="$(cli "$h" terminal list --worktree "path:$p")" || return 1
  printf '%s' "$tl" | jq -e '.result.terminals | type == "array"' >/dev/null 2>&1 || return 1
  while IFS=$'\t' read -r hnd last; do
    [ -n "$hnd" ] || continue
    out="$(cli "$h" terminal read --terminal "$hnd" --screen)" || { printf '%s\tbusy\n' "$hnd"; continue; }
    scr="$(printf '%s' "$out" | jq -r '.result.terminal.tail | if type == "array" then map(tostring) | join("\n") elif type == "string" then . else empty end' 2>/dev/null | grep -v '^[[:space:]]*$' | tail -12)"
    case "$last" in ''|*[!0-9]*|0) printf '%s\tbusy\n' "$hnd"; continue ;; esac
    age=$(( $(now) - last / 1000 ))
    body="$(printf '%s\n' "$scr" | grep -vE '^[[:space:]│|╭╰─╮╯>❯]*$')"
    if [ -n "$scr" ] && [ "$age" -ge "$QUIET_S" ] && prompt_empty "$scr" \
       && ! grep -qiE "$CM_MENU_RE" <<<"$scr" \
       && ! grep -qiE "$BG_RE" <<<"$(tail -n 6 <<<"$scr")" && ! grep -qE '^[[:space:]]*◯' <<<"$scr" \
       && ! grep -Eqi 'esc to interrupt|ctrl\+c to interrupt|press esc to cancel|[0-9]s · .*tokens|waiting for|\(y/n\)|\[y/n\]' <<<"$scr" \
       && ! grep -q '?' <<<"$(grep -vE '\? for shortcuts' <<<"$body")"; then
      printf '%s\tidle\n' "$hnd"; else printf '%s\tbusy\n' "$hnd"; fi
  done < <(printf '%s' "$tl" | jq -r '.result.terminals[] | select((.agentIdentity // "") != "") | "\(.handle)\t\(.lastOutputAt // "")"')
}
# what Plugly itself says of the lane, from `worktree ps` (the same record teardown.sh reads): 0 not working, 1 unreadable or not exactly
# one row with a string status and an agents list, 2 working, waiting, permission or blocked (never closed then)
lane_status_ok() { # <host> <path>
  local out v
  out="$(cli "$1" worktree ps --limit 500)" || return 1
  printf '%s' "$out" | jq -e --arg p "$2" '(.result.truncated != true) and ([.result.worktrees[]? | select(((.path // "") | tostring | sub("/+$"; "")) == ($p | sub("/+$"; "")))] | length == 1)
    and ([.result.worktrees[]? | select(((.path // "") | tostring | sub("/+$"; "")) == ($p | sub("/+$"; ""))) | select((.status | type) == "string" and (.agents | type) == "array" and all(.agents[]; type == "object"))] | length == 1)' >/dev/null 2>&1 || return 1
  # an explicit token: only "quiet" is quiet, "busy" is busy, and anything else (a jq error included) is unreadable
  v="$(printf '%s' "$out" | jq -r --arg p "$2" '[.result.worktrees[] | select(((.path // "") | tostring | sub("/+$"; "")) == ($p | sub("/+$"; "")))][0] | .status as $s
    | if ((["working","waiting","permission","blocked"] | index($s)) != null) or ([.agents[] | (.state // "") | select(. as $x | ["working","waiting","permission","blocked","running"] | index($x))] | length > 0) then "busy" else "quiet" end' 2>/dev/null)"
  case "$v" in quiet) return 0 ;; busy) return 2 ;; *) return 1 ;; esac
}
# the lane's comment, read live: 0 fine, 1 unreadable, 2 it now says keep, ask, blocked, needs or waiting-owner (the marker is on stdout)
live_comment_ok() { # <host> <path> [done: its state must also still be cm:done]
  local out m
  out="$(cli "$1" worktree show --worktree "path:$2")" || return 1
  printf '%s' "$out" | jq -e '.result.worktree | type == "object"' >/dev/null 2>&1 || return 1
  m="$(printf '%s' "$out" | jq -e -r -L "$HERE" --arg need "${3:-}" 'include "comment-segs"; '"$DONE_JQ"' (.result.worktree.comment | done_state) as $done | [ (.result.worktree.comment | comment_segs)[] | capture("^(?<m>cm:(keep|ask|blocked|needs|waiting-owner))(\\s|:|$)").m ] as $mm | (if ((.result.worktree.comment // "") | tostring | test("KEEP OPEN"; "i")) then ["KEEP OPEN"] + $mm else $mm end) | first // (if $need == "done" and ($done | not) then "a state that is not cm:done" else "" end)')" || return 1
  [ -z "$m" ] || { printf '%s' "$m"; return 2; }
  return 0
}

any_lane_shaped() { # <names>... (an argument may hold several, one per line): 0 when one of them marks a lead
  local n
  while IFS= read -r n; do [ -n "$n" ] && cm_lane_shaped "$n" && return 0; done <<< "$(printf '%s\n' "$@")"
  return 1
}
# every ledger row (any state) of a machine with the REAL path of its folder, read once per machine: a row whose path is a symlink to the
# lane's folder is a row for that lane. NDJSON {id, dead, standing, state, real, note}; non-zero when the paths could not be read
real_rows() { # <canonical host> <host to run on> [fresh]: read once per host and kept, unless fresh
  local f raw
  f="$TMP/real.$(printf '%s' "$1" | tr -c 'A-Za-z0-9._-' '_')"
  if [ ! -e "$f" ] || [ "${3:-}" = fresh ]; then
    jq -c --argjson hmap "$HMAP" --arg h "$1" "$CANON $CM_JQ_STATE_DEFS"' (.workers // {}) | to_entries[] | select((.value | type) == "object" and (.value.host | canon) == $h)
      | (.value.path // .value.worktree // .value.worktreePath // "" | S) as $p | select(($p | startswith("/")) and ($p | test("[\\n\\t]") | not))
      | {id: .key, dead: (.value.state | cm_state_dead), standing: .value.standing, state: (.value.state // ""), path: $p, note: ([ .value | .note, .lastComment, .task, .comment, .status | strings ] | join(" "))}' "$LEDGER" > "$f.rows" 2>/dev/null || return 1
    # shellcheck disable=SC2016  # runs on the lane's host
    raw="$(jq -r .path "$f.rows" | hrun "$2" 'while IFS= read -r p; do (cd -- "$p" 2>/dev/null && pwd -P) || echo; done; echo END' 2>/dev/null)" || return 1
    jq -s -c --arg raw "$raw" '($raw | split("\n")) as $r | if ($r | length) == (length + 1) and $r[-1] == "END" then to_entries[] | .value + {real: $r[.key]} else error("short read") end' "$f.rows" > "$f.new" 2>/dev/null && mv -- "$f.new" "$f" || return 1
  fi
  cat -- "$f"
}

# the smaller of N seconds and the time left (never under 1: timeout 0 is no limit): a read, local or over ssh, must not outlive the deadline
cap() { local l; l="$(left)"; [ "$l" -lt "$1" ] || l="$1"; [ "$l" -ge 1 ] || l=1; echo "$l"; }
# seconds since the newest Claude transcript of a folder, its subagents' included, was written, read ON the lane's host, by its own clock;
# "unknown" when there is none or it cannot be read, never a number
transcript_age() { # <host> <real path>
  local o
  # shellcheck disable=SC2016  # runs on the lane's host
  o="$(hrun "$1" 'd="${CM_CLAUDE_PROJECTS:-$HOME/.claude/projects}/$(printf "%s" "$1" | sed "s#[^A-Za-z0-9]#-#g")"
    t="$(find "$d" -type f -name "*.jsonl" -exec stat -c %Y {} + 2>/dev/null)" || t="$(find "$d" -type f -name "*.jsonl" -exec stat -f %m {} + 2>/dev/null)" || { echo unknown; exit 0; }
    new="$(printf "%s\n" "$t" | sort -n | tail -n 1)"
    case "$new" in ""|*[!0-9]*) echo unknown ;; *) echo $(( $(date +%s) - new )) ;; esac' "$2" 2>/dev/null)"
  case "$o" in ''|*[!0-9]*) echo unknown ;; *) echo "$o" ;; esac
}

# ---- a done lane with no PR: the 48 h clock and the saved reports ---------------------------------------
# 0 when the lane has been done, untouched, for reap.no_pr_wait_hours. Else its row is printed and 1 returned. The clock (ledger doneAt,
# doneHead) starts at the first applied run that sees cm:done and starts again on a new commit or any activity after it.
nopr_due() { # <lane json>   (uses name host path rpath wid; sets NOPR_HEAD)
  local j="$1" d head act="" idle age why="" base n
  n="$(now)"; d="$(jq -r '.doneAt // empty' <<<"$j")"; d="${d%.*}"; idle="$(jq -r '.idleMin // empty' <<<"$j")"; idle="${idle%.*}"
  # shellcheck disable=SC2016  # runs on the lane's host
  head="$(hrun "$host" 'cd -- "$1" 2>/dev/null && git rev-parse --verify HEAD' "$path" 2>/dev/null)"
  [[ "$head" =~ ^[0-9a-f]{40,64}$ ]] || { blk other "HEAD of the lane could not be read, so the ${WAIT_H}h clock cannot be judged"; return 1; }
  case "$idle" in ''|*[!0-9]*) ;; *) act=$((CLS_GEN - idle * 60)) ;; esac
  age="$(transcript_age "$host" "$rpath")"
  if [ "$age" != unknown ] && { [ -z "$act" ] || [ $((n - age)) -gt "$act" ]; }; then act=$((n - age)); fi
  # closing the session (this script, on an earlier run) is not work
  base="${d:-0}"; idle="$(jq -r '.closedAt // empty' <<<"$j")"; idle="${idle%.*}"; [ -z "$idle" ] || [ $((idle + 60)) -le "$base" ] || base=$((idle + 60))
  if [ -z "$d" ]; then why="first seen done"; [ -z "$(jq -r .doneRaw <<<"$j")" ] || why="its recorded doneAt is not a time"
  elif [ "$d" -gt $((n + 60)) ]; then why="its recorded doneAt is in the future"
  elif [ "$head" != "$(jq -r .doneHead <<<"$j")" ]; then why="a new commit since it was done"
  elif [ -n "$act" ] && [ "$act" -gt "$base" ]; then why="activity after it was done"; fi
  if [ -n "$why" ]; then
    if [ "$APPLY" != 1 ]; then row "WAIT $name $host no PR: the ${WAIT_H}h clock starts at the next --apply ($why)"; return 1; fi
    # shellcheck disable=SC2016  # jq program
    cm_ledger_write '.workers[$id].doneAt = $t | .workers[$id].doneHead = $h' --arg id "$wid" --arg t "$(iso "$n")" --arg h "$head" >/dev/null 2>&1 \
      || { blk other "the time this lane was done could not be recorded"; return 1; }
    row "WAIT $name $host no PR: the ${WAIT_H}h clock starts now ($why), reap at $(iso $((n + WAIT_H * 3600)))"; return 1
  fi
  NOPR_HEAD="$head"
  [ "$n" -ge $((d + WAIT_H * 3600)) ] || { row "WAIT $name $host no PR: reap at $(iso $((d + WAIT_H * 3600)))"; return 1; }
  [ -n "$act" ] || { blk other "no PR, and the lane's last activity cannot be read, so its ${WAIT_H}h of rest are not proven"; return 1; }
  return 0
}
# the full list of the lane's report files, "<blob id><TAB><path>", read on its host. 0 listed, 10 none, 4 a symlink or special file on the
# way or inside, 5 a name with a tab or newline, else it could not be read (a short answer has no END line)
# shellcheck disable=SC2016  # runs on the lane's host
LIST_SH='cd -- "$1" || exit 3; shift
nl="$(printf "\nx")"; nl="${nl%x}"; tab="$(printf "\t")"
L="$(mktemp)" && H="$(mktemp)" || exit 3; trap "rm -f -- \"$L\" \"$H\"" EXIT
for d in "$@"; do
  p="$d"; while :; do [ ! -L "$p" ] || exit 4; [ ! -d "$p" ] || [ -x "$p" ] || exit 3; case "$p" in */*) p="${p%/*}" ;; *) break ;; esac; done
  [ -e "$d" ] || continue
  o="$(find "$d" ! -type f ! -type d -print)" || exit 3; [ -z "$o" ] || exit 4
  o="$(find "$d" "(" -name "*$nl*" -o -name "*$tab*" ")" -print)" || exit 3; [ -z "$o" ] || exit 5
  find "$d" -type f -print >> "$L" || exit 3
done
LC_ALL=C sort -u -o "$L" "$L" || exit 3
git hash-object --no-filters --stdin-paths < "$L" > "$H" || exit 3
n="$(grep -c "" "$L")"; [ "$(grep -c "" "$H")" = "$n" ] || exit 3
paste "$H" "$L" || exit 3; echo "END $n"'
report_list() { # <host> <path>
  local o rc n
  # shellcheck disable=SC2086  # plain words, checked at the top
  o="$(hrun "$1" "$LIST_SH" "$2" $SALVAGE_PATHS 2>/dev/null)"; rc=$?
  [ "$rc" = 0 ] || return "$rc"
  n="$(printf '%s\n' "$o" | sed -n '$s/^END \([0-9]*\)$/\1/p')"
  [ -n "$n" ] && [ "$(printf '%s\n' "$o" | grep -c '')" = $((n + 1)) ] || return 3
  [ "$n" -gt 0 ] || return 10
  printf '%s\n' "$o" | sed '$d' | LC_ALL=C sort
}
# copy the report files of a lane into <dir>/files on this machine, <dir>/list beside them. The answer codes of report_list; 3 also when the
# archive, its transfer or its extraction failed, or when what arrived is not that full list, byte for byte
salvage_stage() { # <host> <path> <dir>
  local rc
  report_list "$1" "$2" > "$3/list"; rc=$?; [ "$rc" = 0 ] || return "$rc"
  mkdir "$3/files" && cut -f2- "$3/list" | tr '\n' '\0' > "$3/names" || return 3
  # shellcheck disable=SC2016  # runs on the lane's host
  hrun "$1" 'cd -- "$1" && COPYFILE_DISABLE=1 tar --null -T - -cf -' "$2" < "$3/names" > "$3/reports.tar" 2>/dev/null || return 3
  tar -xf "$3/reports.tar" -C "$3/files" 2>/dev/null || return 3
  ( cd "$3/files" && [ -z "$(find . ! -type f ! -type d)" ] && find . -type f | sed 's#^\./##' > "$3/got.names" \
    && git hash-object --no-filters --stdin-paths < "$3/got.names" | paste - "$3/got.names" | LC_ALL=C sort > "$3/got" ) || return 3
  cmp -s "$3/list" "$3/got" || return 3
}
# 0 every file scanned and clean; 1 a secret-shaped string (class names on stdout, never the text); 2 the scan did not look at every file;
# 3 a file is not plain text (NUL-free, valid UTF-8): a token inside an archive, an image or a UTF-16 file is invisible to the scan.
# The file names are scanned too: they are pushed with the files.
salvage_scan() { # <dir>
  local f o rc=0 n=0 all batch=() bad=""
  all=$(( $(grep -c '' "$1/list") + 1 ))
  cut -f2- "$1/list" > "$1/names.txt"
  # a secrets file by NAME (.env*, *.env, secrets, .secrets, *.pem, *.key, in any folder; the set backup-offhost.sh excludes) is never saved: its contents are not judged, the name is enough
  grep -Eqi -e "$CM_SECRET_FILE_NAME_RE" "$1/names.txt"; case $? in 0) bad="publish_gate " ;; 1) ;; *) return 2 ;; esac
  while IFS= read -r f || [ -n "$f" ]; do
    LC_ALL=C tr -d '\000' < "$f" | cmp -s - "$f" && iconv -f UTF-8 -t UTF-8 "$f" >/dev/null 2>&1 || return 3
    # the repo's own publish gate too (it also reads the text with every non-ASCII byte removed, so a key split by a soft hyphen is still seen)
    case " $bad " in *" publish_gate "*) ;; *) ! cm_text_has_credential < "$f" || bad="${bad}publish_gate " ;; esac
    batch+=("$f"); n=$((n + 1))
    [ "${#batch[@]}" -lt 100 ] && [ "$n" -lt "$all" ] && continue
    o="$("$HERE/scan-secrets.sh" --strict -- "${batch[@]}" 2>/dev/null)"; rc=$?
    if [ "$rc" = 1 ]; then bad="$bad$(printf '%s\n' "$o" | awk -F '\t' '$1 != "FILE" && NF == 4 && $2 + 0 > 0 { print $1 }') "
    elif [ "$rc" != 0 ] || [ "$(printf '%s\n' "$o" | grep '^SUMMARY ')" != "SUMMARY files=${#batch[@]} hits=0 advisory=0 errors=0" ]; then return 2; fi
    batch=()
  done < <(sed "s#^#$(printf '%s' "$1/files/" | sed 's/[&#\\]/\\&/g')#" "$1/names.txt"; printf '%s\n' "$1/names.txt")
  [ "${#batch[@]}" = 0 ] && [ "$n" = "$all" ] || return 2
  [ -z "$bad" ] || { printf '%s' "$bad" | tr -s ' \n' ' ' | sed 's/ $//'; return 1; }
}
# every git call of the salvage runs with a config of its own: the url.*.insteadOf rules, hooks and helpers of this user's config cannot send
# the reports elsewhere. Only the name and the signing settings are copied; the login is gh's, the account that proves the repo private.
# Called inside the subshells below, so the rest of the script keeps its environment
salvage_env() { # <dir>
  local k v f="$1/gitconfig"
  export GIT_TERMINAL_PROMPT=0
  [ "${GIT_CONFIG_GLOBAL:-}" != "$f" ] || return 0
  : > "$f" || return 1
  for k in user.name user.email user.signingkey commit.gpgsign gpg.format gpg.program gpg.openpgp.program gpg.ssh.program gpg.ssh.defaultKeyCommand; do
    v="$(cd / && git config --get "$k" 2>/dev/null)" && { git config --file "$f" "$k" "$v" || return 1; }
  done
  git config --file "$f" credential.https://github.com.helper '!gh auth git-credential' || return 1
  unset GIT_CONFIG GIT_CONFIG_COUNT GIT_CONFIG_PARAMETERS GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES
  export GIT_CONFIG_GLOBAL="$f" GIT_CONFIG_NOSYSTEM=1
}
# 0 when the salvage repo, read NOW into an empty store, holds under <dest> exactly the listed files, blob for blob
salvage_on_remote() ( # <dir> <dest>
  url="$(salvage_url)"; salvage_env "$1" || exit 1
  v="$(mktemp -d "$1/read.XXXXXX")" && git init -q --bare "$v" >/dev/null 2>&1 && cm_timeout "$(cap 180)" git -C "$v" fetch -q --depth 1 -- "$url" HEAD >/dev/null 2>&1 || exit 1
  got="$(git -C "$v" ls-tree -r -z FETCH_HEAD -- "$2" 2>/dev/null | tr '\0' '\n' | sed -n 's/^[0-9]* [a-z]* //p' | LC_ALL=C sort)"
  [ -n "$got" ] && [ "$got" = "$(awk -F '\t' -v d="$2/" '{ print $1 "\t" d $2 }' "$1/list" | LC_ALL=C sort)" ]
)
salvage_url() { if [ "${CM_TEST:-}" = 1 ] && [ -n "${CM_REAP_SALVAGE_URL:-}" ]; then echo "$CM_REAP_SALVAGE_URL"; else echo "https://github.com/$SALVAGE_REPO.git"; fi; }
# push exactly the listed files to <SALVAGE_REPO> under <dest>, from a fresh clone, one push at a time, then read the branch back from the
# remote into an empty store and compare every blob id. Only plumbing: no filter, ignore rule or hook of a clone can change a file. The
# reason of a failure is on stdout.
salvage_push() ( # <dir> <dest> <label>
  local dir="$1" dest="$2" url to slug c b o parent tree commit blob rel sign=()
  url="$(salvage_url)"; salvage_env "$dir" || { echo "the git settings for the push could not be written"; exit 1; }
  exec 8>>"$CM_HOME/auto-reap-salvage.flock"; flock -w "$(cap 120)" 8 || { echo "another push to the salvage repo holds the lock"; exit 1; }
  c="$(mktemp -d "$dir/push.XXXXXX")" || { echo "no temp dir for the clone"; exit 1; }
  cm_timeout "$(cap 180)" git clone -q --depth 1 --no-checkout -- "$url" "$c/r" >/dev/null 2>&1 || { echo "the clone of the salvage repo failed"; exit 1; }
  g() { git -C "$c/r" "$@" 2>/dev/null; }
  # where git would push, every rewrite applied: it must be the configured repo, and that very repo must be private
  to="$(g remote get-url --push origin)"; [ "$to" = "$url" ] || { echo "git would push to another address than $SALVAGE_REPO (a url rewrite)"; exit 1; }
  slug="$SALVAGE_REPO"; case "$to" in https://github.com/*) slug="${to#https://github.com/}"; slug="${slug%.git}" ;; esac
  [ "$(cm_timeout "$(cap 30)" gh repo view "github.com/$slug" --json visibility -q .visibility 2>/dev/null)" = PRIVATE ] || { echo "$slug is not proven to be a private repo"; exit 1; }
  b="$(g symbolic-ref --short HEAD)" && parent="$(g rev-parse --verify HEAD)" && g read-tree "$parent" || { echo "the salvage repo has no readable default branch"; exit 1; }
  while IFS=$'\t' read -r blob rel; do
    [ "$(g hash-object -w --no-filters -- "$dir/files/$rel")" = "$blob" ] || exit 1
    printf '100644 %s\t%s/%s\0' "$blob" "$dest" "$rel"; printf '%s\t%s/%s\n' "$blob" "$dest" "$rel" >> "$c/want"
  done < "$dir/list" > "$c/index" && g update-index --add -z --index-info < "$c/index" && tree="$(g write-tree)" || { echo "the commit could not be built"; exit 1; }
  # the folder names one host, lane, day and commit: when it is there already it must be this very set, never a mix with other reports
  o="$(g ls-tree -r -z "$parent" -- "$dest" | tr '\0' '\n' | sed -n 's/^[0-9]* [a-z]* //p' | LC_ALL=C sort)"
  [ -z "$o" ] || [ "$o" = "$(LC_ALL=C sort "$c/want")" ] || { echo "$dest is already in the salvage repo with other files"; exit 1; }
  if [ "$tree" = "$(g rev-parse "$parent^{tree}")" ]; then commit="$parent"   # an earlier run pushed these very files
  else
    [ "$(g config --bool commit.gpgsign)" != true ] || sign=(-S)
    commit="$(cm_timeout "$(cap 60)" git -C "$c/r" commit-tree ${sign[@]+"${sign[@]}"} -p "$parent" -m "chore(salvage): reports of $3" "$tree" 2>/dev/null)" && [ -n "$commit" ] || { echo "the commit could not be made"; exit 1; }
    [ -z "$(g -c core.quotePath=false diff-tree -r --no-renames --name-only "$parent" "$commit" | LC_ALL=C sort | LC_ALL=C comm -23 - <(cut -f2- "$c/want" | LC_ALL=C sort))" ] || { echo "the commit holds a path that was not scanned"; exit 1; }
    cm_timeout "$(cap 180)" git -C "$c/r" push -q origin "$commit:refs/heads/$b" >/dev/null 2>&1 || { echo "the push to the salvage repo was refused"; exit 1; }
  fi
  salvage_on_remote "$dir" "$dest" || { echo "the remote commit does not hold exactly these files"; exit 1; }
)

# the ledger row of the lane, read again from the file: 0 as planned, 1 unreadable, 2 it now holds the lane (the reason is on stdout):
# standing, parked or blocked on the owner, KEEP OPEN written on it, or the set of rows for this folder is no longer what was planned. A row
# is for this folder when its path is the lane's, or when its REAL folder on the host, read now, is
ledger_hold() { # <host> <path> <worker id or empty> <real path>
  local r ids
  ids="$(real_rows "$(canon_host "$1")" "$1" fresh)" && ids="$(jq -s -c --arg rp "$4" '[ .[] | select(.real == $rp) | .id ]' <<<"$ids")" && [ -n "$ids" ] || return 1
  # shellcheck disable=SC2016  # jq program
  r="$(jq -r --argjson hmap "$HMAP" --argjson ids "$ids" --arg h "$(canon_host "$1")" --arg p "$2" --arg wid "$3" "$CANON $CM_JQ_STATE_DEFS"'
    [ (.workers // {}) | to_entries[] | select(.value | type == "object")
      | select((.value.host | canon) == $h and (((.value.path // .value.worktree // .value.worktreePath // "") | npath) == ($p | npath) or (.key | IN($ids[])))) ] as $any
    | [ $any[] | select((.value.state | cm_state_dead) | not) ] as $live
    | if $wid == "" then (if ($any | length) > 0 then "a ledger row for this path appeared" else "ok" end)
      elif ($live | length) != 1 or $live[0].key != $wid then "the ledger rows for this folder changed (\([ $live[].key | select(. != $wid) ] | join(", ")))"
      elif $live[0].value.standing != false then "ledger standing is no longer false"
      elif ((($live[0].value.state // "") | tostring) | IN("parked", "blocked-on-owner")) then "the ledger state is now \($live[0].value.state)"
      elif ($live[0].value | [.note, .lastComment, .task, .comment, .status] | map(select(type == "string")) | join(" ") | test("KEEP OPEN"; "i")) then "KEEP OPEN is written on the ledger row"
      else "ok" end' "$LEDGER" 2>/dev/null)" || return 1
  case "$r" in ok) return 0 ;; '') return 1 ;; *) printf '%s' "$r"; return 2 ;; esac
}

# "linked <real path>" | "main <real path>" | none | unknown: only a linked worktree ROOT is ever removable (a main checkout or a plain folder never is)
worktree_kind() { # <host> <path>
  local k
  # shellcheck disable=SC2016  # runs on the lane's host
  k="$(hrun "$1" 'cd -- "$1" 2>/dev/null || { echo none; exit 0; }
    t="$(git rev-parse --show-toplevel 2>/dev/null)" && [ "$t" = "$(pwd -P)" ] || { echo none; exit 0; }
    g="$(git rev-parse --git-dir 2>/dev/null)" && c="$(git rev-parse --git-common-dir 2>/dev/null)" || { echo none; exit 0; }
    g="$(cd "$g" && pwd -P)"; c="$(cd "$c" && pwd -P)"; if [ "$g" = "$c" ]; then echo "main $(pwd -P)"; else echo "linked $(pwd -P)"; fi' "$2" 2>/dev/null)"
  case "$k" in "linked /"*|"main /"*) echo "$k" ;; none) echo none ;; *) echo unknown ;; esac
}
# the lane was closed on purpose: say so in the ledger, or status reads "stopped, will retry" and the next acting pass reopens it
mark_asleep() { # <worker-id>; non-zero when the row could not be written: the caller says so in a BLOCKED row
  [ "$APPLY" = 1 ] && [ -n "$1" ] || return 0
  cm_ledger_write 'if .workers[$id] then .workers[$id].state = "asleep" | .workers[$id].asleepAt = $t | .workers[$id].asleepBy = "auto-reap" else error("no such row") end' \
    --arg id "$1" --arg t "$(iso "$(now)")" >/dev/null 2>&1
}
# teardown lists every process whose folder is the worktree, the lane's own agent (and its helpers) included. 0 when ALL of them run in that ONE
# terminal, so ending the terminal ends them (the rule teardown itself uses for --close-handle); anything else is somebody else's process
only_procs_of() { # <refusal line> <handle>
  local l="${1#*run in the worktree:}"; l="${l% (stop them first)}"
  [ -n "$2" ] && printf '%s' "$l" | awk -F '@' -v h="$2" 'NR > 1 || NF < 2 { b = 1 } { for (i = 2; i <= NF; i++) { t = $i; sub(/ .*/, "", t); if (t != h) b = 1 } } END { exit (b || NR == 0) }'
}
# a lane with no PR: the finished agent must be alone in its terminal. Prints every listed process live-agent.sh does not name as an agent of
# this folder, "<pid>:<name>"; non-zero when that could not be read
not_agents() { # <refusal line> <host> <path>
  local a rc; a="$(cm_timeout "$(cap 60)" bash "$HERE/live-agent.sh" "$3" --host "$2" </dev/null 2>/dev/null)"; rc=$?
  [ "$rc" -le 1 ] || return 1
  printf '%s\n' "$1" | grep -oE ' [0-9]+:[^@]*@' | sed 's/^ //; s/@$//' | awk -F ':' -v a="$(printf '%s\n' "$a" | cut -f1 | tr '\n' ' ')" 'index(" " a, " " $1 " ") == 0' | tr '\n' ' ' | sed 's/ $//'
}
# close the saved tabs of a lane that is recorded asleep: only tabs with no live terminal (--dead, never --all). 0 closed (a dry run: would
# close); 1 not now, a later run tries again; 2 leave them alone. The reason is on stdout
close_saved_tabs() { # <host> <path>
  local at rc out
  at="$(agent_terms "$1" "$2")" || { echo "its terminals could not be read"; return 1; }
  [ -z "$at" ] || { echo "a live agent runs there"; return 2; }
  out="$(live_comment_ok "$1" "$2")"; rc=$?
  case "$rc" in 0) ;; 1) echo "its comment could not be read"; return 1 ;; *) echo "its comment now says $out"; return 2 ;; esac
  [ "$APPLY" = 1 ] || return 0
  [ "$(left)" -ge "$CLOSE_S" ] || { echo "the deadline is used up"; return 1; }
  out="$(CLI_S="$CLOSE_S" cli "$1" terminal close --worktree "path:$2" --dead)" && printf '%s' "$out" | jq -e '.ok == true and (.result | type) == "object"' >/dev/null 2>&1 || { echo "the close was not accepted"; return 1; }
  [ "$(printf '%s' "$out" | jq -r '.result.skippedAsleep // false')" != true ] || { echo "Plugly left them: the workspace is asleep there"; return 1; }
  [ "$(printf '%s' "$out" | jq -r '.result.kept // 0')" = 0 ] || { echo "Plugly kept a tab that is live or not proven dead"; return 1; }
}
# the lanes the ledger records asleep on a machine: all of them after a restart of its Plugly, else only those with a close still pending.
# Non-zero when a close that is still owed could not be recorded (or the lanes could not be listed): the restart mark must then not move on
asleep_tabs() { # <canonical host> [started-epoch]
  local st="${2:-}" n=0 total=0 lost=0 list id h p pend why rc
  list="$(jq -r --argjson hmap "$HMAP" --arg h "$1" --arg all "$st" "$CANON"' (.workers // {}) | to_entries[] | select((.value | type) == "object" and .value.state == "asleep" and (.value.host | canon) == $h
      and ($all != "" or .value.pendingTabClose == true) and (.value.path | type) == "string" and (.value.path | startswith("/"))) | "\(.key)\t\(.value.host // "local")\t\(.value.path)\t\(.value.pendingTabClose == true)"' "$LEDGER" 2>/dev/null)" || { [ -z "$st" ] || row "RESTART-CHECK $1 the lanes recorded asleep could not be listed; the next run checks again"; return 1; }
  while IFS=$'\t' read -r id h p pend <&3; do
    [ -n "$id" ] || continue
    total=$((total + 1))
    if [ "$(left)" -lt "$CLOSE_S" ]; then why="the deadline is used up"; rc=1; else why="$(close_saved_tabs "$h" "$p")"; rc=$?; fi
    [ "$rc" = 0 ] && n=$((n + 1))
    if [ "$APPLY" = 1 ] && [ "$rc" = 0 ] && [ "$pend" = true ]; then cm_ledger_write 'if .workers[$id] then del(.workers[$id].pendingTabClose) else . end' --arg id "$id" >/dev/null 2>&1; fi
    if [ "$APPLY" = 1 ] && [ "$rc" = 1 ] && [ "$pend" != true ]; then cm_ledger_write 'if .workers[$id] then .workers[$id].pendingTabClose = true else error("no such row") end' --arg id "$id" >/dev/null 2>&1 || { lost=1; why="$why, and the ledger could not record that (the next run checks this restart again)"; }; fi
    if [ "$rc" != 0 ]; then row "WAIT $id $h saved tabs left alone: $why"
    elif [ -z "$st" ]; then row "$([ "$APPLY" = 1 ] && echo CLOSED-TABS || echo WOULD-CLOSE-TABS) $id $h the saved tabs of a lane that is asleep"; fi
  done 3<<< "$list"
  [ -z "$st" ] || row "RESTART-CHECK $1 Plugly started at $(iso "$st"): $([ "$APPLY" = 1 ] && echo closed || echo would close) the saved tabs of $n of $total asleep lane(s)"
  return "$lost"
}

# why the discovery of a host cannot be used, in its own words when it has any
outage() { # <canonical host>
  jq -r --argjson hmap "$HMAP" --arg h "$1" "$CANON"' [ .hosts[] | select((.name | canon) == $h) ] as $r
    | ([ $r[] | select(.reachable != true) ] | first) as $d
    | if ($r | length) == 0 then "this host is not in the discovery" elif $d then "this host did not answer (\($d.error // "" | tostring | gsub("[^ -~]"; " ") | if . == "" then "no reason given" else .[0:120] end))"
      else "the discovery of this host was incomplete" end' "$DISC" 2>/dev/null || echo "the discovery of this host could not be read"
}
# refusal category from a teardown refusal line
category() {
  case "$1" in
    *"standing lane"*|*"standing state unknown"*) echo standing ;;
    *"live agent"*|*"runs agent"*|*"terminal(s) still open"*|*"non-shell processes"*) echo session-busy ;;
    *"dirty tree"*|*"git status failed"*) echo dirty ;;
    *"unpushed"*|*"made after the PR head"*|*"contained in the merged PR"*|*"never merged"*) echo unpushed ;;
    *"open bead"*|*"beads"*|*"epic"*) echo beads ;;
    *"follow-up"*) echo followups ;;
    *"child"*) echo children ;;
    *"open PR"*|*"in a PR under another"*) echo open-pr ;;
    *"ledger"*) echo no-ledger-row ;;
    *) echo other ;;
  esac
}

# ---- one lane -------------------------------------------------------------------------------------------------------
lane() { # <json>
  local j="$1" lh dups newid down host name path cls pr wid standing own amb t0 el out rc flags=() reason others sess handles h busy slow=0 closed=0 n1 lc need kind rpath rows procs told head0 head1 seen1 out2 want need_done="" acted="" sv="" nfiles=0 dest label prre='^[[:space:]]+pr[[:space:]]+#[0-9]+ MERGED'
  host="$(jq -r .host <<<"$j")"; name="$(jq -r .name <<<"$j")"
  amb="$(jq -r '.amb // empty' <<<"$j")"
  [ -z "$amb" ] || { row "BLOCKED $name $host other: $amb classify rows answer to this name, so the lane cannot be told apart"; return; }
  path="$(jq -r .path <<<"$j")"; cls="$(jq -r .cls <<<"$j")"; pr="$(jq -r .pr <<<"$j")"; wid="$(jq -r .wid <<<"$j")"; own="$(jq -r .own <<<"$j")"
  # a lane with a second copy of its session is left out whole: nothing is closed or removed for it, the owner picks which copy lives
  dups="$(awk -F '\t' -v h="$(jq -r .chost <<<"$j")" -v p="$(jq -r '.path | sub("/+$"; "")' <<<"$j")" -v n="$name" '$1 == h && ($2 == p || $3 == n) { print "(" $4 ")" $5; exit }' "$TMP/duplanes.tsv")"
  [ -z "$dups" ] || { blk dup-tie "copies of one session $dups; the lane is left out, nothing is stopped, the owner picks"; return; }
  standing="$(jq -r '.standing' <<<"$j")"
  if grep -qx "$(jq -r .chost <<<"$j")" "$TMP/badhosts.txt" 2>/dev/null || ! grep -qx "$(jq -r .chost <<<"$j")" "$TMP/goodhosts.txt" 2>/dev/null; then blk outage "$(outage "$(jq -r .chost <<<"$j")"); nothing done"; return; fi
  if [ "$(now)" -ge "$DEADLINE" ]; then row "DEFERRED $name $host the ${BUDGET}s deadline is used up; next run"; return; fi
  if [ "$(jq -r '.wn' <<<"$j")" -gt 1 ]; then blk no-ledger-row "more than one live ledger row answers to this path"; return; fi
  case "$(jq -r '.wstate | if type == "string" then . else "?" end' <<<"$j")" in parked|blocked-on-owner|"?") blk standing "the ledger state holds this lane (parked, blocked on the owner or not a state); it is not reaped"; return ;; esac
  # an owner rule: a lead is never closed or removed by this script, whatever its state. Standing, a lead by name (configured lane, ownership
  # lead, lane-shaped name) and a KEEP OPEN note all hold it
  if [ "$(jq -r .keepopen <<<"$j")" = true ]; then blk standing "KEEP OPEN is written on this lane (its comment or ledger note); never closed or removed here"; return; fi
  if any_lane_shaped "$name" "$wid" "$(jq -r '.dname[]' <<<"$j")"; then blk standing "the name marks a lead (configured lane, ownership lead or lane-shaped); never closed or removed here (hard rule 27)"; return; fi
  [ -n "$wid" ] && [ "$standing" != false ] && { blk standing "ledger standing is $standing, never reaped (hard rule 27)"; return; }
  kind="$(worktree_kind "$host" "$path")"; rpath="${kind#* }"
  case "${kind%% *}" in
    linked) ;;
    main) blk main-checkout "this is a repository's main checkout, never removable"; return ;;
    none) blk main-checkout "this path is not the root of a linked git worktree, never removable"; return ;;
    *) blk other "could not tell whether this path is a linked worktree ($host did not answer); nothing done"; return ;;
  esac
  # a ledger row can reach this folder through a symlinked path: such a row counts like the lane's own
  rows="$(real_rows "$(jq -r .chost <<<"$j")" "$host")" || { blk other "the real folders of the ledger rows on $host could not be read; nothing done"; return; }
  rows="$(jq -c --arg rp "$rpath" --arg id "$wid" 'select(.real == $rp and .id != $id)' <<<"$rows")"
  out="$(jq -r 'select((.dead | not) and (.standing != false or (.state | IN("parked", "blocked-on-owner")))) | .id' <<<"$rows" | head -1)"
  [ -z "$out" ] || { blk standing "ledger row $out names this lane's real folder through another path (a symlink) and is standing or held; never closed or removed here (hard rule 27)"; return; }
  out="$(jq -r 'select(.dead | not) | .id' <<<"$rows" | head -1)"
  [ -z "$out" ] || { blk no-ledger-row "ledger row $out names this lane's real folder through another path (a symlink): two rows for one lane, reconcile them"; return; }
  if [ "$pr" != MERGED ]; then   # no PR at all and cm:done; a closed or unknown PR stays with the owner
    { [ -z "$pr" ] && [ "$(jq -r .done <<<"$j")" = true ]; } || { blk teardown "no merged PR (state: ${pr:-none}); only a merged lane, or one with no PR whose state is cm:done, is removed here, the rest is for the owner"; return; }
    [ -n "$SALVAGE_REPO" ] || { blk salvage "done with no PR, and no salvage repo is configured (reap.salvage_repo): listed only, nothing is saved or removed"; return; }
    need_done='done'; prre='^[[:space:]]+pr[[:space:]]+none \(--allow-no-pr'
  fi

  if [ -z "$wid" ]; then   # adopt: only a lane that is clearly a single-task worker, with every fact known
    if [ "$own" = self ] || cm_lane_shaped "$name" || ! { [ "$cls" = done-merged ] || [ "$cls" = done-selfreported ]; }; then
      blk not-single-task "no ledger row and the lane is not clearly a single-task worker; adopt it by hand"; return
    fi
    # "none" is proof of no owner only when every host's discovery was whole (a lead's comment on an unread host could claim this lane);
    # an empty value means ownership was not computed at all
    [ ! -s "$TMP/badhosts.txt" ] || { blk no-ledger-row "ownership cannot be proven: a host's discovery was incomplete or a host did not answer; nothing is adopted"; return; }
    case "$own" in none) ;; *) blk not-single-task "the lane is claimed ($own); only an unowned lane of a known kind is adopted, its owner adopts the rest"; return ;; esac
    [ "$(jq -r .anyrow <<<"$j")" = 0 ] || { blk no-ledger-row "the ledger holds a row for this path (any state, any name of this machine); reconcile it, nothing is adopted over it"; return; }
    [ "$(jq -r .nd <<<"$j")" = 1 ] || { blk no-ledger-row "adoption needs exactly one fresh discovery row for the lane, found $(jq -r .nd <<<"$j")"; return; }
    [ "$(jq -r .parent <<<"$j")" = "" ] || { blk no-ledger-row "the lane's parent is not known to be none ($(jq -r .parent <<<"$j")): its lead adopts it from its cm:child line"; return; }
    [ "$(jq -r .epictag <<<"$j")" = false ] || { blk no-ledger-row "the lane's comment names an epic: adopt it by hand with the epic id"; return; }
    newid="w-$name"   # wid stays empty until the row is really this lane's: a blocker is never written onto another lane's row
    # the real path on the lane's host: a symlink must not hide a ledger row (any state) of the same folder
    if [ -n "$rows" ] || jq -e --arg p "$path" --arg rp "$rpath" '[ (.workers // {})[] | select(type == "object") | (.path // .worktree // .worktreePath // "") | sub("/+$"; "") ] | any(. == ($p | sub("/+$"; "")) or . == ($rp | sub("/+$"; "")))' "$LEDGER" >/dev/null 2>&1; then
      blk no-ledger-row "the ledger holds a row for this lane's real folder ($rpath); nothing is adopted over it"; return
    fi
    if jq -e --arg id "$newid" '.workers | has($id)' "$LEDGER" >/dev/null 2>&1; then
      blk no-ledger-row "the ledger already has a row named $newid (another path); it is never overwritten, adopt this lane by hand"; return
    fi
    if [ "$APPLY" = 1 ]; then
      # the check is made again inside the locked write: no row with this id, and none for the folder under either path
      cm_ledger_write 'if (.workers | has($id)) or ([ .workers[] | select(type == "object") | (.path // .worktree // .worktreePath // "") | sub("/+$"; "") ] | any(. == ($p | sub("/+$"; "")) or . == ($rp | sub("/+$"; "")))) then error("worker id or folder taken") else .workers[$id] = {host: $h, path: $p, standing: false, adopted: true, state: "done", agent: null, beadsEpic: null, lane: null, adoptedAt: $t, updatedAt: $t} end' \
        --arg id "$newid" --arg h "$host" --arg p "$path" --arg rp "$rpath" --arg t "$(iso "$(now)")" >/dev/null 2>&1 \
        || { blk no-ledger-row "the ledger write that adopts this lane failed (nothing was overwritten)"; return; }
      wid="$newid"; row "ADOPTED $name $host as $wid, standing false"
    else row "WOULD-ADOPT $name $host as $newid, standing false; the teardown dry run follows once it has a ledger row"; return; fi
  fi

  if [ -n "$need_done" ]; then
    nopr_due "$j" || return
    # the reports are staged and scanned before anything is touched: a secret, a symlink or a short copy leaves the lane exactly as it is
    sv="$(mktemp -d "$TMP/salvage.XXXXXX")" || { blk salvage "no private temp dir for the reports"; return; }
    salvage_stage "$host" "$path" "$sv"; rc=$?
    case "$rc" in
      0) nfiles="$(grep -c '' "$sv/list")"
         reason="$(salvage_scan "$sv")"; case $? in 0) ;; 3) blk salvage "a report file is not plain UTF-8 text (an archive, an image, UTF-16), so it cannot be scanned; nothing pushed, nothing removed"; return ;; 1) blk secret "secret-shaped strings in the reports (${reason}): they stay on the host, nothing pushed, nothing removed"; return ;; *) blk secret "the secret scan did not read every report file; nothing pushed, nothing removed"; return ;; esac ;;
      10) blk salvage "no report files in ${SALVAGE_PATHS}: a lane with no PR is removed only once its report is saved, so it stays"; return ;;
      4) blk salvage "a symlink or special file in the report folders: they stay on the host, nothing pushed, nothing removed"; return ;;
      5) blk salvage "a report file has a tab or newline in its name; nothing pushed, nothing removed"; return ;;
      *) blk salvage "the report files could not be copied whole from $host (exit $rc); nothing pushed, nothing removed"; return ;;
    esac
    flags=(--allow-no-pr --salvage --expect-head "$NOPR_HEAD" --to-trash)   # the folder is moved to the host's ~/.trash, never deleted
    label="$(jq -r .chost <<<"$j")"; [ "$label" != local ] || label="$(hostname -s 2>/dev/null || hostname)"
    label="$(printf '%s/%s' "$(printf '%s' "${label:-local}" | tr -c 'A-Za-z0-9._-' '_')" "$(printf '%s' "$name" | tr -c 'A-Za-z0-9._-' '_')")"
    dest="salvage/$label/$(iso "$(now)" | cut -c1-10)-${NOPR_HEAD:0:12}"
  fi

  # the teardown dry run decides; every refusal is read, none is overridden
  for _ in 1 2 3 4; do
    t0=$SECONDS; out="$(td "$(left)" "$host" "$path" ${flags[@]+"${flags[@]}"})"; rc=$?; el=$((SECONDS - t0))
    [ "$el" -le "$SLOW_S" ] || slow=1
    if [ "$rc" = 0 ]; then break; fi
    if [ "$rc" = 124 ]; then row "DEFERRED $name $host the teardown dry run was cut off at the ${BUDGET}s deadline; folder kept, next run"; return; fi
    if [ "$rc" != 3 ]; then blk other "teardown dry run failed (exit $rc)"; return; fi
    reason="$(printf '%s\n' "$out" | sed -n 's/^  - //p')"
    sess="$(printf '%s\n' "$reason" | grep -E 'runs agent|live agent in worktree|terminal\(s\) still open' || true)"
    down="$(printf '%s\n' "$reason" | grep -E 'unreachable|could not list terminals' || true)"
    others="$(printf '%s\n' "$reason" | grep -vE 'runs agent|live agent in worktree|terminal\(s\) still open|ignored files would be deleted|unreachable|could not list terminals|^non-shell processes run in the worktree:' | grep . || true)"
    procs="$(printf '%s\n' "$reason" | grep '^non-shell processes run in the worktree:' || true)"
    # Plugly down hides the lane's row, so teardown also refuses on what only that row holds: the outage is the reason to name
    [ -z "$down" ] || others="$(printf '%s\n' "$others" | grep -vE "^Plugly census incomplete and this worktree's row is missing: its own children unknown|^Plugly row missing for .*: live comment unknown" | grep . || true)"
    # a session is closed only when the lane's own terminal (and ignored files) are the only refusals left
    if [ -n "$others" ]; then reason="$(printf '%s\n' "$others" | head -1)"; blk "$(category "$reason")" "$reason"; return; fi
    # Plugly not answering: nothing is stopped, closed or removed
    if [ -n "$down" ]; then blk session-busy "Plugly does not answer on $host, so the lane's session cannot be read or closed; the folder is kept"; return; fi
    if [ -z "$sess" ]; then
      [ -z "$procs" ] || { blk session-busy "$procs"; return; }
      if grep -q 'ignored files would be deleted' <<<"$reason" && ! grep -q -- ' --salvage ' <<<" ${flags[*]-} "; then flags+=(--salvage); continue; fi
      blk teardown "the teardown dry run refused with no reason it could name"; return
    fi
    [ "$closed" = 0 ] || { blk session-busy "a session is still open after it was closed"; return; }
    [ "$(left)" -gt 0 ] || { row "DEFERRED $name $host the ${BUDGET}s deadline is used up before the session close; next run"; return; }
    # the handle teardown refused on is the only one that may be closed: no handle named (a bare "live agent" refusal) means Plugly says working
    told="$(printf '%s\n' "$sess" | sed -n "s/.*terminal \([^ ]*\) runs agent.*/\1/p" | sort -u)"
    if grep -q 'live agent in worktree' <<<"$sess"; then blk session-busy "Plugly says a live agent is working in this lane (working, waiting, permission or blocked); not closed"; return; fi
    [ "$(printf '%s\n' "$told" | grep -c .)" = 1 ] || { blk session-busy "teardown did not name exactly one terminal to close; read the lane by hand"; return; }
    [ -z "$procs" ] || only_procs_of "$procs" "$told" || { blk session-busy "$procs"; return; }
    if [ -n "$need_done" ] && [ -n "$procs" ]; then
      others="$(not_agents "$procs" "$host" "$path")" || { blk session-busy "the processes of terminal $told could not be read; not closed"; return; }
      [ -z "$others" ] || { blk session-busy "still running in terminal $told beside the finished agent: $others; not closed"; return; }
    fi
    handles="$(agent_terms "$host" "$path")" || { blk session-busy "the lane's terminals could not be read, so nothing is closed"; return; }
    [ -n "$handles" ] || { blk session-busy "teardown sees a live agent but no agent terminal is listed; read its pane"; return; }
    [ "$(printf '%s\n' "$handles" | grep -c .)" = 1 ] || { blk session-busy "$(printf '%s\n' "$handles" | grep -c .) agent terminals in this lane; only one is ever closed, read them by hand"; return; }
    busy="$(printf '%s\n' "$handles" | awk -F '\t' '$2 != "idle"' | head -1)"
    [ -z "$busy" ] || { blk session-busy "the session is not idle at an empty prompt with no background task or question (quiet ${QUIET_S}s); not closed"; return; }
    [ "$(printf '%s\n' "$handles" | cut -f1)" = "$told" ] || { blk session-busy "the open terminal ($(printf '%s\n' "$handles" | cut -f1)) is not the one teardown refused on ($told); not closed"; return; }
    lane_status_ok "$host" "$path"; case $? in 0) ;; 1) blk session-busy "what Plugly says of the lane could not be read; not closed"; return ;; *) blk session-busy "Plugly says the lane is working, waiting, permission or blocked; not closed"; return ;; esac
    if [ "$APPLY" != 1 ]; then row "WOULD-CLOSE-SESSION $name $host $(printf '%s\n' "$handles" | cut -f1) with its saved tab, then re-check"; return; fi
    lc="$(live_comment_ok "$host" "$path" $need_done)"; need=$?
    case "$need" in 0) ;; 1) blk other "the lane comment could not be re-read right before the close; not closed"; return ;; *) row "WAIT $name $host the lane comment now says $lc; not closed"; return ;; esac
    lh="$(ledger_hold "$host" "$path" "$wid" "$rpath")"; need=$?
    case "$need" in 0) ;; 1) blk other "the ledger row could not be re-read right before the close; not closed"; return ;; *) blk standing "$lh (read right before the close); not closed"; return ;; esac
    # one more look right before the close: Plugly still says not working, then, LAST, the pane: the same single terminal, still idle. An agent
    # could still start again between that read and the close: Plugly has no close that checks and closes in one step
    lane_status_ok "$host" "$path" || { blk session-busy "Plugly no longer says the lane is quiet; not closed"; return; }
    handles="$(agent_terms "$host" "$path")" || { blk session-busy "the lane's terminals could not be read right before the close; not closed"; return; }
    [ "$(printf '%s\n' "$handles" | cut -f1)" = "$told" ] && [ "$(printf '%s\n' "$handles" | cut -f2)" = idle ] || { blk session-busy "the terminal changed or is no longer idle right before the close; not closed"; return; }
    h="$told"
    [ "$(left)" -ge "$CLOSE_S" ] || { row "DEFERRED $name $host only $(left)s of the ${BUDGET}s deadline left, a close needs ${CLOSE_S}s; not closed, next run"; return; }
    acted=1
    # no answer, or a refusal: the terminal list says whether the close landed all the same
    CLI_S="$CLOSE_S" cli "$host" terminal close --terminal "$h" --tab >/dev/null || { handles="$(CLI_S=20 agent_terms "$host" "$path")" && [ -z "$handles" ]; } || { blk session-busy "terminal close $h --tab was not accepted"; return; }
    row "CLOSED-SESSION $name $host $h with its saved tab"; closed=1
    mark_asleep "$wid" || { blk session-busy "the session was closed, but the ledger could not record $wid as asleep: set it by hand; not removed in this run"; return; }
    acted=""
    if [ "$slow" = 1 ]; then row "WAIT $name $host slow host (${el}s): session closed, folder kept for a later run"; return; fi
    continue
  done
  [ "$rc" = 0 ] || { blk other "the teardown dry run kept refusing"; return; }
  # only a verified MERGED PR (or, for a done lane with none, no PR of any state) is removable: the dry run says so itself
  grep -Eq "$prre" <<<"$out" || { blk teardown "the teardown dry run does not report $([ -n "$need_done" ] && echo "that the lane has no PR" || echo "a merged PR"); not removed"; return; }
  if [ "$slow" = 1 ]; then row "WAIT $name $host slow host (${el}s): checks pass, folder kept for a later run"; return; fi
  want="$(printf '%s\n' "$out" | grep -E '^[[:space:]]+(repo|path|pr)[[:space:]]' | sed 's/[[:space:]]\+/ /g' | sort)"
  # the dry run must name a repo, a path and a merged PR: an empty one is a refusal before anything is applied
  grep -Eq '^ repo [^ ]' <<<"$want" && grep -Eq '^ path [^ ]' <<<"$want" || { blk teardown "the teardown dry run names no repo or no path; not removed"; return; }
  head0="$(hrun "$host" 'cd -- "$1" 2>/dev/null && git rev-parse HEAD' "$path" 2>/dev/null)"
  [ -n "$head0" ] || { blk other "HEAD of the lane could not be read; not removed"; return; }
  [ -z "$need_done" ] || [ "$head0" = "$NOPR_HEAD" ] || { blk other "HEAD moved while the lane was judged; not removed"; return; }
  if [ "$APPLY" != 1 ] && [ -n "$need_done" ]; then row "WOULD-SALVAGE $name $host $nfiles report file(s) to $SALVAGE_REPO $dest, scan clean; then removed (no PR, done ${WAIT_H}h ago)"; return; fi
  if [ "$APPLY" != 1 ]; then row "WOULD-REAP $name $host merged, teardown dry run clean${flags[*]:+ ($(printf '%s ' "${flags[@]}"))}"; return; fi
  n1=$(( el * 3 > 30 ? el * 3 : 30 )); [ "$n1" -ge "$APPLY_MIN_S" ] || n1="$APPLY_MIN_S"
  [ "$(left)" -ge "$n1" ] || { row "DEFERRED $name $host only $(left)s of the ${BUDGET}s deadline left, not enough to finish a removal (needs ${n1}s)"; return; }
  lc="$(live_comment_ok "$host" "$path" $need_done)"; need=$?
  case "$need" in 0) ;; 1) blk other "the lane comment could not be re-read right before the removal; not removed"; return ;; *) row "WAIT $name $host the lane comment now says $lc; not removed"; return ;; esac
  if [ -n "$need_done" ]; then
    reason="$(salvage_push "$sv" "$dest" "$label")" || { blk salvage "${reason:-the push did not finish}; nothing removed"; return; }
    row "SALVAGED $name $host $nfiles report file(s) to $SALVAGE_REPO $dest, read back from the remote"
    [ "$(left)" -ge "$n1" ] || { row "DEFERRED $name $host reports saved; only $(left)s of the ${BUDGET}s deadline left, not enough to finish a removal (needs ${n1}s)"; return; }
    lc="$(live_comment_ok "$host" "$path" $need_done)"; need=$?   # the push took time
    case "$need" in 0) ;; 1) blk other "the lane comment could not be re-read after the push; not removed"; return ;; *) row "WAIT $name $host the lane comment now says $lc; not removed"; return ;; esac
  fi
  lh="$(ledger_hold "$host" "$path" "$wid" "$rpath")"; need=$?
  case "$need" in 0) ;; 1) blk other "the ledger row could not be re-read right before the removal; not removed"; return ;; *) blk standing "$lh (read right before the removal); not removed"; return ;; esac
  # the same repo, PR, path and HEAD as the dry run that decided: read them again right before the removal
  out2="$(td "$(left)" "$host" "$path" ${flags[@]+"${flags[@]}"})"; rc=$?
  [ "$rc" = 0 ] || { blk other "the teardown re-check right before the removal did not pass (exit $rc); not removed"; return; }
  seen1="$(printf '%s\n' "$out2" | grep -E '^[[:space:]]+(repo|path|pr)[[:space:]]' | sed 's/[[:space:]]\+/ /g' | sort)"
  head1="$(hrun "$host" 'cd -- "$1" 2>/dev/null && git rev-parse HEAD' "$path" 2>/dev/null)"
  { [ "$seen1" = "$want" ] && [ "$head1" = "$head0" ] && grep -Eq "$prre" <<<"$out2"; } || { blk other "the repo, PR, path or HEAD changed between the dry run and the removal; not removed"; return; }
  [ "$(left)" -ge "$n1" ] || { row "DEFERRED $name $host only $(left)s of the ${BUDGET}s deadline left after the re-check, not enough to finish a removal (needs ${n1}s)"; return; }
  if [ -n "$need_done" ]; then   # the LAST look: the pushed copy as the remote holds it now, then HEAD and the reports on the host against it
    salvage_on_remote "$sv" "$dest" || { blk salvage "the pushed copy could not be read again, or it no longer holds exactly these reports; not removed"; return; }
    head1="$(hrun "$host" 'cd -- "$1" 2>/dev/null && git rev-parse HEAD' "$path" 2>/dev/null)"
    [ "$head1" = "$NOPR_HEAD" ] || { blk other "HEAD changed after the reports were pushed; not removed"; return; }
    report_list "$host" "$path" > "$sv/now" && cmp -s "$sv/list" "$sv/now" || { blk salvage "the report files changed after they were pushed; not removed"; return; }
    [ "$(left)" -ge "$n1" ] || { row "DEFERRED $name $host reports saved; only $(left)s of the ${BUDGET}s deadline left after the last look, not enough to finish a removal (needs ${n1}s)"; return; }
  fi
  acted=1
  out="$(td "$(left)" "$host" "$path" ${flags[@]+"${flags[@]}"} --apply)"; rc=$?   # never longer than the time left in the deadline
  case "$rc" in
    0) row "REAPED $name $host removed through teardown.sh$(printf '%s\n' "$out" | sed -n 's/^moved to \(.*\) on .* (nothing deleted)$/, its folder is now \1/p' | head -1)" ;;
    3) reason="$(printf '%s\n' "$out" | sed -n 's/^  - //p' | head -1)"; blk "$(category "$reason")" "$reason" ;;
    *) blk teardown "the removal step failed (exit $rc): $(printf '%s' "$out" | tail -1)" ;;
  esac
}

# a lead whose epic is closed: ONE row. The retire check refuses a lead only with the standing gate when every other gate is clean.
leads_of() { # <host> -> NDJSON of live standing workers with an epic on that host
  jq -c --argjson hmap "$HMAP" --arg h "$1" "$CANON $CM_JQ_STATE_DEFS"' (.workers // {}) | to_entries[] | select(.value | type == "object") | select((.value.state | cm_state_dead) | not)
    | select(.value.standing == true and (.value.state // "") != "asleep" and (.value.beadsEpic | type == "string") and .value.beadsEpic != "" and (.value.path | type == "string") and (.value.path | length > 0))
    | select((.value.host | canon) == $h) | {id: .key, host: (.value.host // "local"), path: .value.path, epic: .value.beadsEpic}' "$LEDGER"
}
lead() { # <json>
  local j="$1" host id path epic out rc lines
  host="$(jq -r .host <<<"$j")"; id="$(jq -r .id <<<"$j")"; path="$(jq -r .path <<<"$j")"; epic="$(jq -r .epic <<<"$j")"
  [ "$(left)" -gt 0 ] || { row "DEFERRED $id $host the ${BUDGET}s deadline is used up; next run"; return; }
  out="$(td "$(left)" "$host" "$path" --retire-check)"; rc=$?
  [ "$rc" != 124 ] || { row "DEFERRED $id $host the retire check was cut off at the ${BUDGET}s deadline; next run"; return; }
  [ "$rc" = 3 ] || return 0
  lines="$(printf '%s\n' "$out" | sed -n 's/^  - //p')"
  [ -n "$lines" ] && [ "$(printf '%s\n' "$lines" | grep -vc '^standing lane (')" = 0 ] \
    && row "LEAD-DONE $id $host epic $epic is closed and nothing is open: $([ "$LEAD_BY" = owner ] && echo "ask the owner whether to put the lead to sleep" || echo "the concertmaster puts the lead to sleep") (lane-health.sh sleep $id --apply); this script never retires a lead"
  return 0
}

# ---- copies of one session: named, never stopped; the owner picks -------------------------------------------
dups() {
  local name host wid="" acted=1 lst old   # read before the lanes, so the deadline does not touch it
  if [ -n "${HEALTH_BAD:-}" ]; then echo "auto-reap: the health document is not used ($HEALTH_BAD); duplicate sessions not checked"; return; fi
  if [ -n "${HEALTH_UNREADABLE:-}" ]; then [ "$HEALTH_GIVEN" = 0 ] || echo "auto-reap: CHECK INCOMPLETE: the health document $HEALTH could not be read; duplicate sessions not checked"; return; fi
  # the lane pass already named the copies of a lane it left out: one row per session, not two
  while IFS=$'\t' read -r host name lst old; do
    grep -qF "copies of one session ($lst)" "$TMP/rows.txt" || blk dup-tie "copies of one session ($lst)$old; nothing is stopped, the owner picks"
  done < <(awk -F '\t' -v OFS='\t' '!seen[$4]++ { print $1, $3, $4, $5 }' "$TMP/duplanes.tsv")
}

# ---- machines in parallel (one worker per PHYSICAL machine), one lane at a time on each ------------------------------------
SEEN="$CM_HOME/auto-reap-seen.json"; PREV='{"ranAt":0,"keys":[]}'
[ ! -r "$SEEN" ] || PREV="$(jq -c 'if (.keys | type) == "array" and (.ranAt | type) == "number" then . else {"ranAt":0,"keys":[]} end' "$SEEN" 2>/dev/null || echo "$PREV")"
PREV_RAN="$(jq -r .ranAt <<<"$PREV")"
# a machine whose Plugly started since the last run that looked at it. refs: per machine, the time of the health document last used (a start
# between that document and the end of its run is then still seen next time); an older state file has only ranAt
: > "$TMP/restarts.tsv"; : > "$TMP/refs.tsv"
if [ -n "${HA:-}" ] && [ -z "${HEALTH_BAD:-}" ] && [ -r "$HEALTH" ] && jq -e '.hosts | type == "array"' "$HEALTH" >/dev/null 2>&1; then
  jq -r --argjson hmap "$HMAP" --argjson prev "$PREV" --arg at "$((NOW_S - HA))" "$CANON $EP_JQ"'
    [ .hosts[] | select(type == "object" and .ok == true and .incomplete != true) | {h: (.host | canon), t: ([ (.daemonAt, .bootAt) | ep | numbers ] | max)} ]   # lane-health gives no daemonAt for a start that came with the boot
    | group_by(.h)[]
    | .[0].h as $h | ([ .[].t | numbers ] | max) as $t | (($prev.refs // {} | objects | .[$h] | numbers) // $prev.ranAt) as $ref
    | "\($h)\t\(if $ref > 0 and $t != null and $t > $ref then $t | floor else "" end)\t\($at)"' "$HEALTH" > "$TMP/restarts.tsv" 2>/dev/null
fi
host_list() { { awk -F '\t' '$2 != "" { print $1 }' "$TMP/restarts.tsv"; jq -r --argjson hmap "$HMAP" "$CANON"' (.workers // {})[] | select(type == "object" and .state == "asleep" and .pendingTabClose == true) | .host | canon' "$LEDGER" 2>/dev/null;  jq -r '.chost' "$TMP/cands.ndjson" 2>/dev/null; jq -r --argjson hmap "$HMAP" "$CANON"' (.workers // {}) | to_entries[] | select(.value | type == "object") | select(.value.standing == true) | (.value.host | canon)' "$LEDGER" 2>/dev/null; } | sort -u; }
if [ "$VERDICTS" = 0 ]; then
  i=0; pids=()
  while IFS= read -r h; do
    [ -n "$h" ] || continue
    [ -z "$HOSTS_ONLY" ] || case "$HOSTS_ONLY" in *" $h "*) ;; *) continue ;; esac
    i=$((i + 1))
    rs="$(awk -F '\t' -v h="$h" '$1 == h { print $2 }' "$TMP/restarts.tsv")"
    # the lists come on fd 3 and stdin is empty: an ssh inside a lane would otherwise eat the rest of the list
    ( if grep -qx "$h" "$TMP/goodhosts.txt" && ! grep -qx "$h" "$TMP/badhosts.txt"; then if asleep_tabs "$h" "$rs" && [ -n "$rs" ]; then printf '%s\n' "$h" >> "$TMP/refs.tsv"; fi
      elif [ -n "$rs" ]; then row "RESTART-CHECK $h Plugly started at $(iso "$rs"), but the discovery of this host was not whole: nothing closed, the next run checks again"; fi
      while IFS= read -r c <&3; do [ -n "$c" ] || continue; [ "$(jq -r .chost <<<"$c")" = "$h" ] && lane "$c"; done 3< "$TMP/cands.ndjson"
      while IFS= read -r c <&3; do [ -n "$c" ] || continue; lead "$c"; done 3< <(leads_of "$h")
    ) < /dev/null > "$TMP/host-$i.out" 2>&1 &
    pids+=($!)
  done < <(host_list)
  for p in ${pids[@]+"${pids[@]}"}; do wait "$p"; done
  : > "$TMP/rows.txt"; for f in "$TMP"/host-*.out; do [ -e "$f" ] && cat "$f" >> "$TMP/rows.txt"; done

  dups >> "$TMP/rows.txt"

  # ---- repeated rows ---------------------------------------------------------------------------------------------------
  # a statusAt counts as progress when it is newer than the previous run and not in the future (60 s of clock drift): a far one would count on every run
  # shellcheck disable=SC2016  # jq program
  FRESH=' def fresh: type == "string" and ((sub("\\.[0-9]+Z$"; "Z") | try fromdateiso8601 catch 0) as $t | $t > $since and $t <= $now + 60); '
  RC_REPEAT=0; : > "$TMP/keys.tsv"
  # the time AFTER the host workers ran: progress a lane wrote late in a long run is not "in the future" (NOW_S is the start of the run)
  REPEAT_NOW="$(now)"
  while IFS=$'\t' read -r k kind n h; do
    [ -n "$k" ] || continue
    ev=0
    case "$kind" in
      reap|adopt) grep -Eq "^(REAPED|ADOPTED|SALVAGED|CLOSED-SESSION|WAIT|DEFERRED|BLOCKED|WOULD-[A-Z-]+) $n $h " "$TMP/rows.txt" && ev=1 ;;
      nudge) jq -e --arg n "$n" --arg h "$h" --argjson hmap "$HMAP" --argjson since "$PREV_RAN" --argjson now "$(now)" "$CANON$FRESH"'(.workers // {}) | to_entries | any(.[]; (.value | type) == "object" and (.value.host | canon) == ($h | canon) and (.key == $n or ((.value.path // "") | split("/") | last) == $n) and (.value.statusAt | fresh))' "$LEDGER" >/dev/null 2>&1 && ev=1 ;;
      spawn) jq -e --arg n "$n" --argjson since "$PREV_RAN" --argjson now "$(now)" "$FRESH"'((.queue.items // []) | any(.[]; .id == $n and (.statusAt | fresh)))
        or (($n | startswith("lanes.") and endswith(".queue")) and (.lanes[$n | ltrimstr("lanes.") | rtrimstr(".queue")].statusAt | fresh))' "$LEDGER" >/dev/null 2>&1 && ev=1 ;;
    esac
    printf '%s\t%s\t%s\n' "$k" "$ev" "$n" >> "$TMP/keys.tsv"
    if [ "$ev" = 0 ] && jq -e --arg k "$k" '.keys | index($k)' <<<"$PREV" >/dev/null 2>&1; then
      [ "$APPLY" = 1 ] || continue
      row "BLOCKED $n $h repeat: a $kind row in two runs with no action and no named blocker; act on it or write why it waits" >> "$TMP/rows.txt"; RC_REPEAT=5
    fi
  done < <(sed -n 's/^IDLE \([^ ]*\) \([^ ]*\) [^ ]* \(nudge\|reap\|adopt\) .*/\3|\2|\1\t\3\t\1\t\2/p; s/^SPAWN \(lanes\.[^ ]*\.queue\) .*/spawn|\1\tspawn\t\1\t-/p; s/^SPAWN \([^ ]*\) [^ ]* \(queued\|granted\) .*/spawn|\1\tspawn\t\1\t-/p' "$TMP/sweep.txt")
  if [ "$APPLY" = 1 ]; then
    # the state of this run: failing to save it would hide the next repeat, so that fails the run too
    # every machine this run knows of, read or not: one with no mark of its own gets the time of the previous run, before ranAt moves on
    { jq -r --argjson hmap "$HMAP" "$CANON"' .hosts[] | .name | canon' "$DISC"; jq -r --argjson hmap "$HMAP" "$CANON"' (.workers // {})[] | select(type == "object") | .host | canon' "$LEDGER"
      [ -z "${HA:-}" ] || jq -r --argjson hmap "$HMAP" "$CANON"' .hosts[] | select(type == "object") | .host | canon' "$HEALTH"; } 2>/dev/null | sort -u > "$TMP/known.txt"
    if jq -n -c --argjson t "$(now)" --argjson prev "$PREV" --rawfile known "$TMP/known.txt" --rawfile rs "$TMP/restarts.tsv" --rawfile did "$TMP/refs.tsv" --rawfile k "$TMP/keys.tsv" '
        ($did | split("\n")) as $did | {ranAt: $t, refs: (([ $known | split("\n")[] | select(length > 0) | {(.): $prev.ranAt} ] | add // {}) + ($prev.refs // {} | if type == "object" then . else {} end)
          + ([ $rs | split("\n")[] | select(length > 0) | split("\t") | .[0] as $h
               # a start this run did not handle, and a machine it did not read, keep their old mark
               | if .[1] == "" or ($did | index($h)) != null then {($h): (.[2] | tonumber)} else empty end ] | add // {})), keys: [ $k | split("\n")[] | select(length > 0) | split("\t")[0] ]}' > "$SEEN.new" 2>/dev/null && mv -f -- "$SEEN.new" "$SEEN"; then :
    else row "BLOCKED auto-reap local repeat: the repeat state could not be saved to $SEEN; the next run cannot see repeats" >> "$TMP/rows.txt"; RC_REPEAT=5; fi
    # the verdict cache: the last blocker per lane, for /cm-status
    jq -R -s -c --argjson hmap "$HMAP" "$CANON"'{at: 0, lanes: ([ split("\n")[] | capture("^(?<k>WAIT|BLOCKED|DEFERRED) (?<n>[^ ]+) (?<h>[^ ]+) (?<t>.*)$")? | {key: "\(.h | canon)|\(.n)", value: "\(.k | ascii_downcase): \(.t)"} ] | from_entries)}' "$TMP/rows.txt" > "$CM_HOME/auto-reap-last.json.new" 2>/dev/null && mv -f -- "$CM_HOME/auto-reap-last.json.new" "$CM_HOME/auto-reap-last.json"
  fi
  cat "$TMP/rows.txt"
  printf 'auto-reap: %s, %s reaped, %s blocked, %s waiting, %s lead-done\n' "$([ "$APPLY" = 1 ] && echo applied || echo "dry run")" \
    "$(grep -Ec '^(REAPED|WOULD-REAP) ' "$TMP/rows.txt")" "$(grep -c '^BLOCKED ' "$TMP/rows.txt")" "$(grep -c '^WAIT ' "$TMP/rows.txt")" "$(grep -c '^LEAD-DONE ' "$TMP/rows.txt")"
  exit "$RC_REPEAT"
fi

# ---- --verdicts: one line per lane for /cm-status --------------------------------------------------------------------
LAST='{}'; [ ! -r "$CM_HOME/auto-reap-last.json" ] || LAST="$(jq -c '.lanes // {}' "$CM_HOME/auto-reap-last.json" 2>/dev/null || echo '{}')"
# shellcheck disable=SC2016  # jq program
jq -r --argjson hmap "$HMAP" --argjson last "$LAST" --slurpfile idle "$TMP/idle.json" --rawfile sw "$TMP/sweep.txt" "$CANON"'
  def dur: if . == null then "?" else (. | floor) as $m | if $m >= 1440 then "\($m / 1440 | floor)d\(($m % 1440) / 60 | floor)h" elif $m >= 60 then "\($m / 60 | floor)h\($m % 60)m" else "\($m)m" end end;
  ([ $sw | split("\n")[] | capture("^IDLE (?<n>[^ ]+) (?<h>[^ ]+) (?<why>[^ ]+) (?<o>[a-z]+) (?<r>.*)$")? ]) as $rows
  | .items[]? | select(.class | IN("main-checkout", "other-project", "host-offline") | not)
  | . as $i | ((.name // (.path | npath | split("/") | last)) | S | gsub("[^ -~]"; "?") | .[0:60]) as $n | (.host | canon) as $h
  | ([ $rows[] | select(.n == $n and .h == $h) ] | first) as $r
  | ($last["\($h)|\($n)"] // null) as $lb
  | (if $r == null then (if ($i.class | startswith("standing")) then "keep: standing lane" else "keep: \($i.class)" end)
     elif $r.o == "keep" then "keep: \($r.r)"
     elif $r.o == "ask" and ($lb == null or $r.why != "idle") then "keep: needs the owner"
     elif $r.o == "nudge" then "keep: nudge it first"
     elif $lb != null then "keep: \($lb)"
     elif ($i.pr.state // "") != "MERGED" then "keep: no merged PR"
     else "reap now" end) as $v
  | "\($h)\t\($n)\tidle \($i.idleMinutes | dur) · \($v)"' "$CLS" </dev/null || { echo "auto-reap: CHECK INCOMPLETE: the verdicts could not be computed"; exit 3; }
exit 0

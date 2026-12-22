#!/usr/bin/env bash
# auto-reap.sh: the tick removes finished lanes, it does not only list them.
# DRY RUN by default. --apply acts. Removal goes ONLY through scripts/teardown.sh (a dry run first, then --apply), and none of
# its gates is loosened: no --force-standing, --accept-unmerged-beads, --allow-no-pr or --beads-unreadable-ok is ever passed.
#
#   scripts/auto-reap.sh [--apply] [--host H]... [--budget SECS] [--slow-s SECS]
#                        [--classify F] [--discover F] [--ledger F] [--wake F] [--health F]   # --wake default $CM_HOME/last-wake.txt
#   scripts/auto-reap.sh --verdicts [same inputs]     # TSV host, name, "idle <time> · <verdict>" for every lane (cm-status reads it)
#
# It runs scripts/lane-sweep.sh, takes the `reap` and `adopt` rows, and acts on each one, one lane at a time per PHYSICAL machine (a
# host read under two names is one machine), machines in parallel, inside ONE deadline counted from launch (reap.budget_s, default
# 480; a lane it did not reach is DEFERRED, an --apply is never started without time to finish it, then it is left to finish):
#   1. Only a lane whose PR is MERGED (classify, and the teardown dry run must say so) is removed. The teardown dry run decides; its
#      gates include HEAD being the merged PR head or an ancestor of it, no live child, a clean and fully pushed tree, no open or
#      unknown beads, no open follow-up. No PR, a closed one or an unknown one is a BLOCKED row (reports of a lane with no PR are not
#      removed by this script).
#   2. Never removable: a path that is not the root of a LINKED git worktree (a main checkout, a plain folder): BLOCKED main-checkout.
#   3. No ledger row: adopted with standing false ONLY when ALL hold: a done-merged or done-selfreported lane, not lane-shaped, not the
#      concertmaster, exactly one fresh discovery row, no ledger row at all for the path under any host name of this machine (dead or
#      alive), a known parent (none) and no epic tag. Anything else is a BLOCKED row.
#   4. teardown refuses only because the lane's own finished session is still open (and, with it, ignored files): the pane is read, and
#      only an empty prompt with no output for reap.quiet_s (120) closes it: that ONE terminal, by exact handle, with its saved tab. A failed
#      read, a missing lastOutputAt, a background task or an owner question means busy. The lane comment is re-read right before the
#      close and before the removal; keep, ask, blocked, needs or waiting-owner stops it. Ignored files re-run teardown with --salvage.
#      A SLOW host (the dry run took over reap.slow_s, 120, or timed out): the session is closed and the folder is kept for a later run.
#   5. A lane closed on purpose is recorded asleep in the ledger (so status says asleep and no pass reopens it). When the host's Plugly
#      does not answer: the lane's agent processes are stopped by exact pid over ssh (live-agent.sh checks each pid's folder; the process
#      start time and session id are checked again right before each signal) and the ledger remembers pendingTabClose; the saved
#      tabs are closed on the next run that finds Plugly answering. When a host's Plugly started since the last run (--health), every
#      lane the ledger records as asleep gets `terminal close --worktree --all` again, and the count is reported (RESTART-CHECK).
#   6. Every other refusal (dirty or unpushed work, open or unknown beads, open follow-ups, child worktrees, a standing lane) is ONE
#      named BLOCKED row, also written to the ledger row as reapBlocker.
# Leads: a standing lane whose epic is closed (teardown --retire-check refuses it only with the standing gate) gets ONE LEAD-DONE
#   row. The script NEVER retires a lead (hard rule 27). Who decides is config reap.lead_retirement: owner (default: the row asks the
#   owner) or concertmaster (the tick puts the lead to sleep with lane-health.sh sleep). Duplicates (--health): two sessions with one
#   session id are a BLOCKED row only; nothing is stopped.
# Repeats: a reap, adopt, nudge or SPAWN row (both forms) that shows in two applied runs with neither an action nor a named blocker (a
#   row of this script for that host and lane, or a ledger statusAt newer than the previous run) is a BLOCKED row and the run exits 5.
# Stale input: classify, discover (and health) older than reap.max_input_age_s (1800) or missing a host the lane is on: nothing acted on.
#
# Rows (stdout, one per line, printable ASCII): REAPED, ADOPTED, CLOSED-SESSION, STOPPED-PIDS, CLOSED-TABS, RESTART-CHECK, LEAD-DONE, WAIT,
#   DEFERRED, BLOCKED <lane> <host> <category>: <reason>, and in a dry run WOULD-REAP, WOULD-ADOPT, WOULD-CLOSE-SESSION, WOULD-STOP-PIDS,
#   then a count line `auto-reap: ...`. Categories: standing session-busy dirty unpushed beads followups children open-pr no-ledger-row
#   not-single-task main-checkout teardown other repeat dup-tie.
# State: $CM_HOME/auto-reap-seen.json (repeats, last run time), $CM_HOME/auto-reap-last.json (the verdicts), both written by --apply only.
# Exit: 0 done (BLOCKED rows are outcomes, not failures); 2 usage; 3 CHECK INCOMPLETE (an input could not be read or is stale: nothing
#   acted); 4 another --apply run holds the lock (flock; never taken from a live holder); 5 a repeated row, or the repeat state could not
#   be saved. Test hooks (CM_TEST=1 only): CM_TEARDOWN, CM_REAP_KILL, CM_REAP_PS, CM_REAP_QUIET, CM_REAP_NOFLOCK, CM_NOW, CM_LIVE_AGENT.
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=SCRIPTDIR/lib.sh
. "$HERE/lib.sh"

APPLY=0; VERDICTS=0; HOSTS_ONLY=""
CLS="$CM_HOME/last-classify.json"; DISC="$CM_HOME/last-discover.json"; LEDGER="${CM_LEDGER:-$CM_HOME/ledger.json}"; WAKE=""; HEALTH=""; HEALTH_GIVEN=0
BUDGET="$(cm_cfg .reap.budget_s 480)"; SLOW_S="$(cm_cfg .reap.slow_s 120)"; QUIET_S="$(cm_cfg .reap.quiet_s 120)"
PID_IDLE_MIN="$(cm_cfg .reap.pid_idle_min 10)"; LEAD_BY="$(cm_cfg .reap.lead_retirement owner)"; MAX_AGE="$(cm_cfg .reap.max_input_age_s 1800)"; APPLY_MIN_S="$(cm_cfg .reap.apply_min_s 60)"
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
for v in BUDGET SLOW_S QUIET_S PID_IDLE_MIN MAX_AGE APPLY_MIN_S; do num "reap config $v" "${!v}"; done
case "$LEAD_BY" in owner|concertmaster) ;; *) cm_warn "auto-reap.sh: reap.lead_retirement is owner or concertmaster, not '$LEAD_BY'"; exit 2 ;; esac
command -v jq >/dev/null 2>&1 || { cm_warn "auto-reap.sh: jq is needed"; exit 2; }
[ -n "$HEALTH" ] || HEALTH="$CM_HOME/last-health.json"
# teardown.sh reads the ledger through CM_LEDGER; ours must be the very file it reads, and every write below goes to it
export CM_LEDGER="$LEDGER"
[ "$(cm_ledger_path)" = "$LEDGER" ] || { cm_warn "auto-reap.sh: --ledger and the ledger teardown.sh reads differ"; exit 2; }

TD="$HERE/teardown.sh"; LIVE="$HERE/live-agent.sh"; KILL="kill"; PSCMD=""; NOFLOCK=0
if [ "${CM_TEST:-}" = 1 ]; then
  TD="${CM_TEARDOWN:-$TD}"; KILL="${CM_REAP_KILL:-kill}"; LIVE="${CM_LIVE_AGENT:-$LIVE}"; PSCMD="${CM_REAP_PS:-}"; NOFLOCK="${CM_REAP_NOFLOCK:-0}"
fi
now() { if [ "${CM_TEST:-}" = 1 ] && [ -n "${CM_NOW:-}" ]; then printf '%s\n' "$CM_NOW"; else date +%s; fi; }
iso() { date -u -d "@$1" +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || date -u -r "$1" +%Y-%m-%dT%H:%M:%SZ; }
clean() { printf '%s' "$*" | LC_ALL=C tr -c ' -~' '?' | cut -c1-220; }
DEADLINE=$(( $(now) + BUDGET ))

TMP="$(mktemp -d "${TMPDIR:-/tmp}/cm-auto-reap.XXXXXX")" || { cm_warn "auto-reap.sh: cannot create a temp dir"; exit 2; }
LOCK="$CM_HOME/auto-reap.lock"; HAVE_LOCK=0
cleanup() { [ "$HAVE_LOCK" = 1 ] && rm -rf -- "${LOCK:?}"; rm -rf -- "${TMP:?}"; }
trap cleanup EXIT
if [ "$APPLY" = 1 ]; then
  mkdir -p "$CM_HOME"
  if command -v flock >/dev/null 2>&1 && [ "$NOFLOCK" != 1 ]; then
    # the kernel drops the lock when this process ends, however it ends: the file is never deleted and a live holder is never robbed
    exec 9>>"$CM_HOME/auto-reap.flock"
    flock -n 9 || { echo "auto-reap: another --apply run holds the lock"; exit 4; }
  else
    # no flock (macOS): an atomic mkdir with its owner; a dead owner's lock is moved aside by a rename only one process can win
    if ! mkdir "$LOCK" 2>/dev/null; then
      if [ -r "$LOCK/pid" ] && kill -0 "$(cat "$LOCK/pid" 2>/dev/null)" 2>/dev/null; then echo "auto-reap: another --apply run holds the lock"; exit 4; fi
      [ -r "$LOCK/pid" ] || { echo "auto-reap: another --apply run holds the lock (no owner recorded yet)"; exit 4; }
      mv -- "$LOCK" "$LOCK.stale.$$" 2>/dev/null || { echo "auto-reap: another --apply run holds the lock"; exit 4; }
      rm -rf -- "${LOCK:?}.stale.$$"
      mkdir "$LOCK" 2>/dev/null || { echo "auto-reap: another --apply run holds the lock"; exit 4; }
    fi
    HAVE_LOCK=1; echo $$ > "$LOCK/pid"
  fi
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
# every name a host goes by in any input, resolved with cm_resolve_self_host (config aliases and hostnames) plus the ledger's own hostnames
ME="$(hostname -s 2>/dev/null || hostname 2>/dev/null || true)"; ME="$(printf '%s' "${ME%%.*}" | tr 'A-Z' 'a-z')"
NAMES="$({ jq -r '[.items[]?.host] | .[]' "$CLS"; jq -r '[.worktrees[]?.host, (.hosts[]?.name)] | .[]' "$DISC"; jq -r '[(.workers // {})[]?.host, ((.hosts // {}) | keys[])] | .[]' "$LEDGER";
  [ ! -r "$HEALTH" ] || jq -r '[.hosts[]?.host] | .[]' "$HEALTH"; } 2>/dev/null | sort -u)"
SELF_NAMES="$ME"
while IFS= read -r nm; do [ -n "$nm" ] && [ "$nm" != null ] && [ "$(cm_resolve_self_host "$nm")" = local ] && SELF_NAMES="$SELF_NAMES
$nm"; done <<< "$NAMES"
SELFS="$(printf '%s\n' "$SELF_NAMES" | jq -R -s -c --argjson l "$(jq -c '[ (.hosts // {} | to_entries[] | select((.value | type) == "object") | {k: .key, h: ((.value.hostname // "") | tostring | ascii_downcase | split(".")[0])}) ]' "$LEDGER" 2>/dev/null || echo '[]')" --arg me "$ME" \
  '[ split("\n")[] | select(length > 0) | ascii_downcase ] as $s | ($s + [ $l[] | select(.h == $me and $me != "") | .k | ascii_downcase ]) | map(select(. != "local")) | unique')"
# shellcheck disable=SC2016  # jq program
CANON='def S: if type == "string" then . else "" end; def npath: S | sub("/+$"; "");
  def canon: (if . == null then "local" else S end) | if (ascii_downcase | IN($selfs[])) then "local" else . end;'
canon_host() { printf '%s' "$1" | jq -R -r --argjson selfs "$SELFS" "$CANON"' canon'; }

# fresh: the classification and the discovery are younger than one tick (reap.max_input_age_s), else nothing is acted on
NOW_S="$(now)"
AGES="$(jq -r --argjson now "$NOW_S" '(.generatedAt // "" | if test("^[0-9]{4}-") then (try (sub("\\.[0-9]+Z$"; "Z") | fromdateiso8601) catch null) else null end) as $t | if $t == null then "unknown" else ($now - $t | tostring) end' "$CLS" 2>/dev/null)
$(jq -r --argjson now "$NOW_S" '(.generatedAtMs // null) as $t | if $t == null then "unknown" else ($now - ($t / 1000 | floor) | tostring) end' "$DISC" 2>/dev/null)"
for a in $AGES; do
  case "$a" in unknown|-*[!0-9]*|*[!0-9-]*) echo "auto-reap: CHECK INCOMPLETE: classify or discover carries no generation time, so it cannot be called fresh; nothing acted on"; exit 3 ;; esac
  [ "$a" -le "$MAX_AGE" ] || { echo "auto-reap: CHECK INCOMPLETE: classify or discover is ${a}s old (over reap.max_input_age_s $MAX_AGE); nothing acted on"; exit 3; }
done
jq -e '.hosts | type == "array"' "$DISC" >/dev/null 2>&1 || { echo "auto-reap: CHECK INCOMPLETE: discover lists no hosts; nothing acted on"; exit 3; }
# hosts whose discovery was not whole: their lanes are not judged
jq -r --argjson selfs "$SELFS" "$CANON"' .hosts[] | select(.reachable != true or .truncated == true) | .name | canon' "$DISC" | sort -u > "$TMP/badhosts.txt"

jq -R -s -c '[ split("\n")[] | capture("^IDLE (?<n>[^ ]+) (?<h>[^ ]+) (?<why>[^ ]+) (?<o>nudge|reap|adopt|keep|ask) (?<r>.*)$")? ]' "$TMP/sweep.txt" > "$TMP/idle.json"
# candidates: a reap or adopt row joined to its classify item, ledger rows and discovery row
# shellcheck disable=SC2016  # jq program
jq -n -c -L "$HERE" --argjson selfs "$SELFS" --slurpfile c "$CLS" --slurpfile d "$DISC" --slurpfile l "$LEDGER" --slurpfile idle "$TMP/idle.json" 'include "comment-segs";'"$CANON $CM_JQ_STATE_DEFS"'
  ($c[0].items // []) as $items | ($d[0].worktrees // []) as $wts | ($l[0].workers // {}) as $W
  | $idle[0][] | select(.o == "reap" or .o == "adopt") | . as $r
  | [ $items[] | select(type == "object" and ((.name // (.path | npath | split("/") | last)) | S | gsub("[^ -~]"; "?") | .[0:60]) == $r.n) | select((.host | canon) == $r.h) ] as $m
  | if ($m | length) != 1 then {name: $r.n, host: $r.h, chost: $r.h, amb: ($m | length)} else
    $m[0] as $i
    | ([ $W | to_entries[] | select((.value | type) == "object")
         | select((.value.host | canon) == ($i.host | canon) and ((.value.path // .value.worktree // .value.worktreePath // "") | npath) == ($i.path | npath)) ]) as $any
    | ([ $any[] | select((.value.state | cm_state_dead) | not) ]) as $ws
    | ([ $wts[] | select(type == "object" and (.host | canon) == ($i.host | canon) and (.path | npath) == ($i.path | npath)) ]) as $dr
    | ($dr[0] // {}) as $d0
    | ($d0.comment // "") as $cm
    | {name: $r.n, host: ($i.host // "local"), chost: ($i.host | canon), path: $i.path, cls: $i.class, pr: ($i.pr.state // "" | S), own: ($i.ownerSource // ""),
       outcome: $r.o, idleMin: ($i.idleMinutes // null), wn: ($ws | length), anyrow: ($any | length), wid: ($ws[0].key // ""), standing: $ws[0].value.standing,
       sid: ($ws[0].value.sessionId // $ws[0].value.live.sessionId // ""), nd: ($dr | length),
       parent: (if ($d0 | has("parentWorktreeId")) then (($d0.parentWorktreeId // "") | tostring) else "?" end),
       epictag: ($cm | test("epic=")), kind: ($ws[0].value.lane // "")} end' > "$TMP/cands.ndjson" \
  || { echo "auto-reap: CHECK INCOMPLETE: the candidate list could not be computed"; exit 3; }

# ---- helpers ------------------------------------------------------------------------------------------------------
ORCA="$(cm_cli)" || exit 2
hrun() { # <host> <script> [args]: run a bash script on a host (local, or over ssh to cm_ssh_target, under a timeout)
  local h="$1" s="$2" t; shift 2
  if [ "$h" = local ]; then bash -c "$s" _ "$@"; return; fi
  t="$(cm_ssh_target "$h")"
  case "$t" in -*|*[[:space:]]*|'') return 255 ;; esac
  cm_timeout 60 ssh -o BatchMode=yes -o ConnectTimeout=10 "$t" "bash -c $(printf '%q' "$s") _ $(printf '%q ' "$@")"
}
cli() { local h="$1" hs=(); shift; cm_cli_host_into hs "$h" || return 2; cm_timeout 60 "$ORCA" "$@" ${hs[@]+"${hs[@]}"} --json </dev/null 2>/dev/null; }
left() { echo $(( DEADLINE - $(now) )); }
td() { cm_timeout "$1" "$TD" "${@:2}" </dev/null 2>&1; }
row() { printf '%s\n' "$(clean "$*")"; }
# a named blocker: the row, and the same words on the lane's ledger row (apply only)
blk() { # <category> <reason>   (uses name, host, wid of the lane being judged)
  row "BLOCKED $name $host $1: $2"
  [ "$APPLY" = 1 ] && [ -n "${wid:-}" ] && cm_ledger_write 'if .workers[$id] then .workers[$id].reapBlocker = {category: $c, reason: $r, at: $t} else . end' \
    --arg id "$wid" --arg c "$1" --arg r "$(clean "$2" | cut -c1-160)" --arg t "$(iso "$(now)")" >/dev/null 2>&1
  return 0
}

# the lane's agent terminals: handle, idle|busy. Idle needs POSITIVE evidence: a readable pane that ends on an empty prompt, no busy
# marker (an interrupt hint, a background task, a question or a menu), and a numeric lastOutputAt older than QUIET_S. Anything else is busy.
agent_terms() { # <host> <path> -> lines "handle<TAB>idle|busy"; non-zero when the list could not be read
  local h="$1" p="$2" tl hnd scr last age out
  tl="$(cli "$h" terminal list --worktree "path:$p")" || return 1
  printf '%s' "$tl" | jq -e '.result.terminals | type == "array"' >/dev/null 2>&1 || return 1
  while IFS=$'\t' read -r hnd last; do
    [ -n "$hnd" ] || continue
    out="$(cli "$h" terminal read --terminal "$hnd" --screen)" || { printf '%s\tbusy\n' "$hnd"; continue; }
    scr="$(printf '%s' "$out" | jq -r '[.. | strings] | join("\n")' 2>/dev/null | grep -v '^[[:space:]]*$' | tail -12)"
    case "$last" in ''|*[!0-9]*|0) printf '%s\tbusy\n' "$hnd"; continue ;; esac
    age=$(( $(now) - last / 1000 ))
    if [ -n "$scr" ] && [ "$age" -ge "$QUIET_S" ] && printf '%s\n' "$scr" | tail -3 | grep -Eq '^[[:space:]│|]*[>❯][[:space:]│|]*$' \
       && ! printf '%s\n' "$scr" | grep -Eqi 'esc to interrupt|ctrl\+c to interrupt|press esc to cancel|[0-9]s · .*tokens|background (task|shell|command)|[0-9]+ (bash|shell)es? running|running in (the )?background|enter to select|esc to cancel|use arrow keys|do you want to|which (option|one)|\(y/n\)|\[y/n\]'; then
      printf '%s\tidle\n' "$hnd"; else printf '%s\tbusy\n' "$hnd"; fi
  done < <(printf '%s' "$tl" | jq -r '.result.terminals[] | select((.agentIdentity // "") != "") | "\(.handle)\t\(.lastOutputAt // "")"')
}
# the lane's comment, read live: 0 fine, 1 unreadable, 2 it now says keep, ask, blocked, needs or waiting-owner (the marker is on stdout)
live_comment_ok() { # <host> <path>
  local out m
  out="$(cli "$1" worktree show --worktree "path:$2")" || return 1
  printf '%s' "$out" | jq -e '.result.worktree | type == "object"' >/dev/null 2>&1 || return 1
  m="$(printf '%s' "$out" | jq -r -L "$HERE" 'include "comment-segs"; [ (.result.worktree.comment | comment_segs)[] | capture("^(?<m>cm:(keep|ask|blocked|needs|waiting-owner))(\\s|:|$)").m ] | first // empty')"
  [ -z "$m" ] || { printf '%s' "$m"; return 2; }
  return 0
}

# linked | main | none | unknown: only a linked worktree ROOT is ever removable (a main checkout or a plain folder never is)
worktree_kind() { # <host> <path>
  local k
  # shellcheck disable=SC2016  # runs on the lane's host
  k="$(hrun "$1" 'cd -- "$1" 2>/dev/null || { echo none; exit 0; }
    t="$(git rev-parse --show-toplevel 2>/dev/null)" && [ "$t" = "$(pwd -P)" ] || { echo none; exit 0; }
    g="$(git rev-parse --git-dir 2>/dev/null)" && c="$(git rev-parse --git-common-dir 2>/dev/null)" || { echo none; exit 0; }
    g="$(cd "$g" && pwd -P)"; c="$(cd "$c" && pwd -P)"; if [ "$g" = "$c" ]; then echo main; else echo linked; fi' "$2" 2>/dev/null)"
  case "$k" in linked|main|none) echo "$k" ;; *) echo unknown ;; esac
}
# the lane was closed on purpose: say so in the ledger, or status reads "stopped, will retry" and the next acting pass reopens it
mark_asleep() { # <worker-id> [extra jq assignments]
  [ "$APPLY" = 1 ] && [ -n "$1" ] || return 0
  cm_ledger_write 'if .workers[$id] then .workers[$id].state = "asleep" | .workers[$id].asleepAt = $t | .workers[$id].asleepBy = "auto-reap" '"${2:-}"' else . end' \
    --arg id "$1" --arg t "$(iso "$(now)")" >/dev/null 2>&1 || cm_warn "auto-reap.sh: could not record $1 as asleep"
}
# start time and command line of a process: "<lstart><TAB><args>"; empty when it cannot be read
psinfo() { # <host> <pid>
  if [ -n "$PSCMD" ]; then "$PSCMD" "$2" 2>/dev/null; return; fi
  # shellcheck disable=SC2016  # runs on the lane's host
  hrun "$1" 'printf "%s\t%s\t%s\n" "$(ps -o lstart= -p "$1" 2>/dev/null)" "$(ps -o args= -p "$1" 2>/dev/null)" "$(readlink "/proc/$1/cwd" 2>/dev/null || lsof -a -p "$1" -d cwd -Fn 2>/dev/null | sed -n "s/^n//p" | head -1)"' "$2" 2>/dev/null
}
# seconds since the lane's newest agent transcript was written, read ON the lane's host; "unknown" when it cannot be (never read as idle)
live_quiet_s() { # <host> <path>
  local o
  # shellcheck disable=SC2016  # runs on the lane's host
  o="$(hrun "$1" 'd="${CM_CLAUDE_PROJECTS:-$HOME/.claude/projects}/$(printf "%s" "$1" | sed "s#[^A-Za-z0-9]#-#g")"; newest=0
    for f in "$d"/*.jsonl; do [ -e "$f" ] || continue; m="$(stat -c %Y "$f" 2>/dev/null || stat -f %m "$f" 2>/dev/null || echo 0)"; [ "$m" -gt "$newest" ] && newest="$m"; done
    if [ "$newest" -gt 0 ]; then echo $(( $(date +%s) - newest )); else echo unknown; fi' "$2" 2>/dev/null)"
  if [ "${CM_TEST:-}" = 1 ] && [ -n "${CM_REAP_QUIET:-}" ]; then o="$("$CM_REAP_QUIET" "$2")"; fi
  case "$o" in ''|*[!0-9]*) echo unknown ;; *) echo "$o" ;; esac
}
# Plugly "does not answer" only when two different reads both fail (a single failed list is never enough)
plugly_down() { # <host>
  cli "$1" terminal list >/dev/null 2>&1 && return 1
  cli "$1" worktree list --limit 1 >/dev/null 2>&1 && return 1
  return 0
}
# stop ONE agent process by exact pid: still a live agent in that folder (live-agent.sh), the same start time and session id as when it
# was listed, right before each signal; TERM, a wait, KILL, then confirmed dead. 0 stopped; 1 not (the reason is on stdout).
stop_pid() { # <host> <path> <pid> <start-signature> <session-id>
  local h="$1" p="$2" pid="$3" sig0="$4" sid="$5" i cur seen
  case "$pid" in ''|*[!0-9]*|0|1) echo "no exact pid"; return 1 ;; esac
  state() { hrun "$h" 'if kill -0 "$1" 2>/dev/null; then echo alive; else echo dead; fi' "$pid" 2>/dev/null; }
  recheck() {
    local cwd top lane
    "$LIVE" "$p" --host "$h" 2>/dev/null | awk -F '\t' -v q="$pid" '$1 == q { f = 1 } END { exit !f }' || { echo "pid $pid is no longer a live agent in that folder"; return 1; }
    cur="$(psinfo "$h" "$pid")"
    [ -n "$cur" ] && [ -n "$sig0" ] && [ "${cur%%$'\t'*}" = "$sig0" ] || { echo "pid $pid does not have the start time it had when it was listed (a reused pid?)"; return 1; }
    # the process's own folder must BE the lane's worktree root: a deeper folder or a nested worktree is somebody else's agent
    cwd="$(printf '%s' "$cur" | cut -f3)"
    top="$(hrun "$h" 'cd -- "$1" 2>/dev/null && git rev-parse --show-toplevel 2>/dev/null' "$cwd" 2>/dev/null)"
    lane="$(hrun "$h" 'cd -- "$1" 2>/dev/null && pwd -P' "$p" 2>/dev/null)"
    [ -n "$cwd" ] && [ -n "$top" ] && [ "$top" = "$lane" ] || { echo "pid $pid runs in $cwd, whose worktree root is not this lane's folder"; return 1; }
    # the process must carry the lane's own session id: an unknown id on either side is a refusal, never a pass
    [ -n "$sid" ] || { echo "the ledger has no session id for this lane, so pid $pid cannot be matched to it"; return 1; }
    seen="$(printf '%s' "$(printf '%s' "$cur" | cut -f2)" | sed -n 's/.*--\(resume\|session-id\)[= ]\([^ ]*\).*/\2/p' | head -1)"
    [ -n "$seen" ] || { echo "pid $pid carries no session id on its command line, so it cannot be matched to the lane's $sid"; return 1; }
    [ "$seen" = "$sid" ] || { echo "pid $pid runs session $seen, not the lane's $sid"; return 1; }
    return 0
  }
  recheck || return 1
  hrun "$h" '"$1" -TERM "$2"' "$KILL" "$pid" >/dev/null 2>&1
  for i in 1 2 3 4 5 6 7 8 9 10; do [ "$(state)" = alive ] || break; sleep 1; done
  if [ "$(state)" = alive ] && recheck >/dev/null; then hrun "$h" '"$1" -KILL "$2"' "$KILL" "$pid" >/dev/null 2>&1; sleep 1; fi
  [ "$(state)" = dead ] || { echo "pid $pid is still running (or $h did not answer) after TERM and KILL"; return 1; }
  return 0
}
# the agent processes of a finished lane while Plugly does not answer: stop each by exact pid, remember the saved tabs
stop_lane_pids() { # <session-id>  (uses name, host, path, wid)
  local sid="$1" procs pids n why f=0 lrc sigs="" q
  plugly_down "$host" || { blk session-busy "one read of Plugly failed but it answers another: not treated as down; no process is stopped"; return; }
  q="$(live_quiet_s "$host" "$path")"
  case "$q" in unknown) blk session-busy "Plugly does not answer and the lane's activity cannot be read on $host, so no process is stopped"; return ;; esac
  [ "$q" -ge $((PID_IDLE_MIN * 60)) ] || { blk session-busy "Plugly does not answer and the lane wrote ${q}s ago (under ${PID_IDLE_MIN}m); no process is stopped"; return; }
  procs="$("$LIVE" "$path" --host "$host" 2>/dev/null)"; lrc=$?
  [ "$lrc" -le 1 ] || { blk other "Plugly does not answer and the agent processes in the folder could not be read (exit $lrc)"; return; }
  pids="$(printf '%s\n' "$procs" | awk -F '\t' '$1 ~ /^[0-9]+$/ { print $1 }')"
  # the activity check reads Claude transcripts: an agent of another kind has no readable source, so none is stopped
  n="$(printf '%s\n' "$procs" | awk -F '\t' '$1 ~ /^[0-9]+$/ && $3 != "claude" { print $3 }' | sort -u | tr '\n' ' ')"
  [ -z "$n" ] || { blk session-busy "Plugly does not answer and the lane runs an agent ($n) whose activity cannot be read; no process is stopped"; return; }
  [ -n "$pids" ] || { row "WAIT $name $host Plugly does not answer and no agent process runs in the folder; folder kept until it answers"; return; }
  for n in $pids; do sigs="$sigs$n	$(psinfo "$host" "$n" | cut -f1)
"; done
  if [ "$APPLY" != 1 ]; then row "WOULD-STOP-PIDS $name $host $(printf '%s ' $pids)by exact pid over ssh; Plugly does not answer; folder kept"; return; fi
  for n in $pids; do
    why="$(live_comment_ok "$host" "$path")"; case $? in 0) ;; 2) f=1; row "WAIT $name $host the lane comment now says $why; no process stopped"; break ;; *) f=1; blk other "the lane comment could not be read right before the signal, so it cannot be verified; no process is stopped"; break ;; esac
    why="$(stop_pid "$host" "$path" "$n" "$(printf '%s' "$sigs" | awk -F '\t' -v q="$n" '$1 == q { print $2 }')" "$sid")" || { blk session-busy "$why"; f=1; }
  done
  [ "$f" = 0 ] || return
  mark_asleep "$wid" '| .workers[$id].pendingTabClose = true'
  row "STOPPED-PIDS $name $host $(printf '%s ' $pids)by exact pid; saved tabs are closed when Plugly answers again; folder kept"
}
# saved tabs of lanes stopped while Plugly was down: closed once it answers (a dead saved tab only, never a live one)
pending_tabs() { # <host>
  local h="$1" id p out
  [ "$CM_CLI_KIND" = plugly ] || return 0
  while IFS=$'\t' read -r id p; do
    [ -n "$id" ] || continue
    out="$(cli "$h" terminal close --worktree "path:$p" --dead)" || continue
    printf '%s' "$out" | jq -e '.ok == true' >/dev/null 2>&1 || continue
    if [ "$APPLY" = 1 ]; then cm_ledger_write 'if .workers[$id] then del(.workers[$id].pendingTabClose) else . end' --arg id "$id" >/dev/null 2>&1 || continue; fi
    row "CLOSED-TABS $id $h the saved tabs of a lane stopped while Plugly was down"
  done < <(jq -r --argjson selfs "$SELFS" --arg h "$h" "$CANON"' (.workers // {}) | to_entries[] | select((.value | type) == "object" and .value.pendingTabClose == true and (.value.host | canon) == $h) | "\(.key)\t\(.value.path // "")"' "$LEDGER" 2>/dev/null)
}
# a host's Plugly started since the last run: close again every tab of every lane the ledger records as asleep, and count them
restart_check() { # <host> <started-epoch>
  local h="$1" st="$2" n=0 total=0 id p at
  grep -qx "$h" "$TMP/badhosts.txt" 2>/dev/null && { row "RESTART-CHECK $h Plugly started at $(iso "$st"): the discovery of this host was incomplete; nothing closed"; return; }
  while IFS=$'\t' read -r id p; do
    [ -n "$id" ] || continue; total=$((total + 1))
    # a lane recorded asleep that now has a live agent, or a comment that holds it, was woken: its tabs are left alone
    if ! at="$(agent_terms "$h" "$p" 2>/dev/null)"; then row "WAIT $id $h the terminals could not be read: tabs left alone"; continue; fi
    if [ -n "$at" ] || ! live_comment_ok "$h" "$p" >/dev/null 2>&1; then row "WAIT $id $h recorded asleep but a live agent runs or its comment holds it: tabs left alone"; continue; fi
    if [ "$APPLY" = 1 ]; then cli "$h" terminal close --worktree "path:$p" --all >/dev/null && n=$((n + 1)); else n=$((n + 1)); fi
  done < <(jq -r --argjson selfs "$SELFS" --arg h "$h" "$CANON"' (.workers // {}) | to_entries[] | select((.value | type) == "object" and .value.state == "asleep" and (.value.path // "") != "" and (.value.host | canon) == $h) | "\(.key)\t\(.value.path)"' "$LEDGER" 2>/dev/null)
  row "RESTART-CHECK $h Plugly started at $(iso "$st"): $([ "$APPLY" = 1 ] && echo re-closed || echo would re-close) $n of $total asleep lane(s)"
}

# refusal category from a teardown refusal line
category() {
  case "$1" in
    *"standing lane"*|*"standing state unknown"*) echo standing ;;
    *"live agent"*|*"runs agent"*|*"terminal(s) still open"*|*"non-shell processes"*) echo session-busy ;;
    *"dirty tree"*|*"git status failed"*) echo dirty ;;
    *"unpushed"*|*"made after the PR head"*|*"contained in the merged PR"*) echo unpushed ;;
    *"open bead"*|*"beads"*|*"epic"*) echo beads ;;
    *"follow-up"*) echo followups ;;
    *"child"*) echo children ;;
    *"open PR"*) echo open-pr ;;
    *"ledger"*) echo no-ledger-row ;;
    *) echo other ;;
  esac
}

# ---- one lane -------------------------------------------------------------------------------------------------------
lane() { # <json>
  local j="$1" newid down host name path cls pr wid standing sid own amb t0 el out rc flags=() reason others sess handles h busy slow=0 closed=0 n1 lc need
  host="$(jq -r .host <<<"$j")"; name="$(jq -r .name <<<"$j")"
  amb="$(jq -r '.amb // empty' <<<"$j")"
  [ -z "$amb" ] || { row "BLOCKED $name $host other: $amb classify rows answer to this name, so the lane cannot be told apart"; return; }
  path="$(jq -r .path <<<"$j")"; cls="$(jq -r .cls <<<"$j")"; pr="$(jq -r .pr <<<"$j")"; wid="$(jq -r .wid <<<"$j")"; own="$(jq -r .own <<<"$j")"
  standing="$(jq -r '.standing' <<<"$j")"; sid="$(jq -r .sid <<<"$j")"
  if grep -qx "$(jq -r .chost <<<"$j")" "$TMP/badhosts.txt" 2>/dev/null; then row "WAIT $name $host the discovery of this host was incomplete or the host did not answer; nothing done"; return; fi
  if [ "$(now)" -ge "$DEADLINE" ]; then row "DEFERRED $name $host the ${BUDGET}s deadline is used up; next run"; return; fi
  if [ "$(jq -r '.wn' <<<"$j")" -gt 1 ]; then blk no-ledger-row "more than one live ledger row answers to this path"; return; fi
  [ -n "$wid" ] && [ "$standing" != false ] && { blk standing "ledger standing is $standing, never reaped (hard rule 27)"; return; }
  case "$(worktree_kind "$host" "$path")" in
    linked) ;;
    main) blk main-checkout "this is a repository's main checkout, never removable"; return ;;
    none) blk main-checkout "this path is not the root of a linked git worktree, never removable"; return ;;
    *) blk other "could not tell whether this path is a linked worktree ($host did not answer); nothing done"; return ;;
  esac
  [ "$pr" = MERGED ] || { blk teardown "no merged PR (state: ${pr:-none}); only a merged lane is removed here, the rest is for the owner"; return; }

  if [ -z "$wid" ]; then   # adopt: only a lane that is clearly a single-task worker, with every fact known
    if [ "$own" = self ] || cm_lane_shaped "$name" || ! { [ "$cls" = done-merged ] || [ "$cls" = done-selfreported ]; }; then
      blk not-single-task "no ledger row and the lane is not clearly a single-task worker; adopt it by hand"; return
    fi
    [ "$(jq -r .anyrow <<<"$j")" = 0 ] || { blk no-ledger-row "the ledger holds a row for this path (any state, any name of this machine); reconcile it, nothing is adopted over it"; return; }
    [ "$(jq -r .nd <<<"$j")" = 1 ] || { blk no-ledger-row "adoption needs exactly one fresh discovery row for the lane, found $(jq -r .nd <<<"$j")"; return; }
    [ "$(jq -r .parent <<<"$j")" = "" ] || { blk no-ledger-row "the lane's parent is not known to be none ($(jq -r .parent <<<"$j")): its lead adopts it from its cm:child line"; return; }
    [ "$(jq -r .epictag <<<"$j")" = false ] || { blk no-ledger-row "the lane's comment names an epic: adopt it by hand with the epic id"; return; }
    newid="w-$name"   # wid stays empty until the row is really this lane's: a blocker is never written onto another lane's row
    if jq -e --arg id "$newid" '.workers | has($id)' "$LEDGER" >/dev/null 2>&1; then
      blk no-ledger-row "the ledger already has a row named $newid (another path); it is never overwritten, adopt this lane by hand"; return
    fi
    if [ "$APPLY" = 1 ]; then
      cm_ledger_write 'if (.workers | has($id)) then error("worker id taken") else .workers[$id] = {host: $h, path: $p, standing: false, adopted: true, state: "done", agent: null, beadsEpic: null, lane: null, adoptedAt: $t, updatedAt: $t} end' \
        --arg id "$newid" --arg h "$host" --arg p "$path" --arg t "$(iso "$(now)")" >/dev/null 2>&1 \
        || { blk no-ledger-row "the ledger write that adopts this lane failed (nothing was overwritten)"; return; }
      wid="$newid"; row "ADOPTED $name $host as $wid, standing false"
    else row "WOULD-ADOPT $name $host as $newid, standing false; the teardown dry run follows once it has a ledger row"; return; fi
  fi

  # the teardown dry run decides; every refusal is read, none is overridden
  for _ in 1 2 3 4; do
    t0=$SECONDS; out="$(td "$(( $(left) > 30 ? $(left) : 30 ))" "$host" "$path" ${flags[@]+"${flags[@]}"})"; rc=$?; el=$((SECONDS - t0))
    if [ "$rc" = 124 ] || [ "$el" -gt "$SLOW_S" ]; then slow=1; fi
    if [ "$rc" = 0 ]; then break; fi
    if [ "$rc" = 124 ]; then row "WAIT $name $host slow host: the teardown dry run timed out; folder kept"; return; fi
    if [ "$rc" != 3 ]; then blk other "teardown dry run failed (exit $rc)"; return; fi
    reason="$(printf '%s\n' "$out" | sed -n 's/^  - //p')"
    sess="$(printf '%s\n' "$reason" | grep -E 'runs agent|live agent in worktree|terminal\(s\) still open' || true)"
    down="$(printf '%s\n' "$reason" | grep -E 'unreachable|could not list terminals' || true)"
    others="$(printf '%s\n' "$reason" | grep -vE 'runs agent|live agent in worktree|terminal\(s\) still open|ignored files would be deleted|unreachable|could not list terminals' | grep . || true)"
    # a session is closed only when the lane's own terminal (and ignored files) are the only refusals left
    if [ -n "$others" ]; then reason="$(printf '%s\n' "$others" | head -1)"; blk "$(category "$reason")" "$reason"; return; fi
    # Plugly not answering is the ONLY refusal left (with ignored files): stop the lane's agent by pid, nothing else is being bypassed
    if [ -n "$down" ]; then stop_lane_pids "$sid"; return; fi
    if [ -z "$sess" ]; then
      if printf '%s\n' "$reason" | grep -q 'ignored files would be deleted' && ! printf ' %s ' "${flags[*]-}" | grep -q -- ' --salvage '; then flags+=(--salvage); continue; fi
      blk teardown "the teardown dry run refused with no reason it could name"; return
    fi
    [ "$closed" = 0 ] || { blk session-busy "a session is still open after it was closed"; return; }
    handles="$(agent_terms "$host" "$path")" || { stop_lane_pids "$sid"; return; }
    [ -n "$handles" ] || { blk session-busy "teardown sees a live agent but no agent terminal is listed; read its pane"; return; }
    [ "$(printf '%s\n' "$handles" | grep -c .)" = 1 ] || { blk session-busy "$(printf '%s\n' "$handles" | grep -c .) agent terminals in this lane; only one is ever closed, read them by hand"; return; }
    busy="$(printf '%s\n' "$handles" | awk -F '\t' '$2 != "idle"' | head -1)"
    [ -z "$busy" ] || { blk session-busy "the session is not idle at an empty prompt with no background task or question (quiet ${QUIET_S}s); not closed"; return; }
    if [ "$APPLY" != 1 ]; then row "WOULD-CLOSE-SESSION $name $host $(printf '%s\n' "$handles" | cut -f1) with its saved tab, then re-check"; return; fi
    lc="$(live_comment_ok "$host" "$path")"; need=$?
    case "$need" in 0) ;; 1) blk other "the lane comment could not be re-read right before the close; not closed"; return ;; *) row "WAIT $name $host the lane comment now says $lc; not closed"; return ;; esac
    h="$(printf '%s\n' "$handles" | cut -f1)"
    cli "$host" terminal close --terminal "$h" --tab >/dev/null || { blk session-busy "terminal close $h --tab was not accepted"; return; }
    row "CLOSED-SESSION $name $host $h with its saved tab"; closed=1; mark_asleep "$wid"
    if [ "$slow" = 1 ]; then row "WAIT $name $host slow host (${el}s): session closed, folder kept for a later run"; return; fi
    continue
  done
  [ "$rc" = 0 ] || { blk other "the teardown dry run kept refusing"; return; }
  # only a verified MERGED PR is removable: the dry run says so itself
  printf '%s\n' "$out" | grep -Eq '^[[:space:]]+pr[[:space:]]+#[0-9]+ MERGED' || { blk teardown "the teardown dry run does not report a merged PR; not removed"; return; }
  if [ "$slow" = 1 ]; then row "WAIT $name $host slow host (${el}s): checks pass, folder kept for a later run"; return; fi
  if [ "$APPLY" != 1 ]; then row "WOULD-REAP $name $host merged, teardown dry run clean${flags[*]:+ ($(printf '%s ' "${flags[@]}"))}"; return; fi
  n1=$(( el * 2 > 30 ? el * 2 : 30 )); [ "$n1" -ge "$APPLY_MIN_S" ] || n1="$APPLY_MIN_S"
  [ "$(left)" -ge "$n1" ] || { row "DEFERRED $name $host only $(left)s of the ${BUDGET}s deadline left, not enough to finish a removal (needs ${n1}s)"; return; }
  lc="$(live_comment_ok "$host" "$path")"; need=$?
  case "$need" in 0) ;; 1) blk other "the lane comment could not be re-read right before the removal; not removed"; return ;; *) row "WAIT $name $host the lane comment now says $lc; not removed"; return ;; esac
  out="$(td 900 "$host" "$path" ${flags[@]+"${flags[@]}"} --apply)"; rc=$?   # started with time to finish: let it finish
  case "$rc" in
    0) row "REAPED $name $host removed through teardown.sh" ;;
    3) reason="$(printf '%s\n' "$out" | sed -n 's/^  - //p' | head -1)"; blk "$(category "$reason")" "$reason" ;;
    *) blk teardown "the removal step failed (exit $rc): $(printf '%s' "$out" | tail -1)" ;;
  esac
}

# a lead whose epic is closed: ONE row. The retire check refuses a lead only with the standing gate when every other gate is clean.
leads_of() { # <host> -> NDJSON of live standing workers with an epic on that host
  jq -c --argjson selfs "$SELFS" --arg h "$1" "$CANON $CM_JQ_STATE_DEFS"' (.workers // {}) | to_entries[] | select(.value | type == "object") | select((.value.state | cm_state_dead) | not)
    | select(.value.standing == true and (.value.state // "") != "asleep" and (.value.beadsEpic | type == "string") and .value.beadsEpic != "" and (.value.path | type == "string") and (.value.path | length > 0))
    | select((.value.host | canon) == $h) | {id: .key, path: .value.path, epic: .value.beadsEpic}' "$LEDGER"
}
lead() { # <host> <json>
  local host="$1" j="$2" id path epic out rc lines
  id="$(jq -r .id <<<"$j")"; path="$(jq -r .path <<<"$j")"; epic="$(jq -r .epic <<<"$j")"
  [ "$(left)" -gt 0 ] || { row "DEFERRED $id $host the ${BUDGET}s deadline is used up; next run"; return; }
  out="$(td "$(( $(left) > 30 ? $(left) : 30 ))" "$host" "$path" --retire-check)"; rc=$?
  [ "$rc" = 3 ] || return 0
  lines="$(printf '%s\n' "$out" | sed -n 's/^  - //p')"
  [ -n "$lines" ] && [ "$(printf '%s\n' "$lines" | grep -vc '^standing lane (')" = 0 ] \
    && row "LEAD-DONE $id $host epic $epic is closed and nothing is open: $([ "$LEAD_BY" = owner ] && echo "ask the owner whether to put the lead to sleep" || echo "the concertmaster puts the lead to sleep") (lane-health.sh sleep $id --apply); this script never retires a lead"
  return 0
}

# ---- machines in parallel (one worker per PHYSICAL machine), one lane at a time on each ------------------------------------
SEEN="$CM_HOME/auto-reap-seen.json"; PREV='{"ranAt":0,"keys":[]}'
[ ! -r "$SEEN" ] || PREV="$(jq -c 'if (.keys | type) == "array" and (.ranAt | type) == "number" then . else {"ranAt":0,"keys":[]} end' "$SEEN" 2>/dev/null || echo "$PREV")"
PREV_RAN="$(jq -r .ranAt <<<"$PREV")"
# a host whose Plugly started since the last run (the health document must be fresh and have a start time)
: > "$TMP/restarts.tsv"
if [ -r "$HEALTH" ] && [ "$PREV_RAN" -gt 0 ] && jq -e '.hosts | type == "array"' "$HEALTH" >/dev/null 2>&1; then
  jq -r --argjson selfs "$SELFS" --argjson prev "$PREV_RAN" "$CANON"'
    def ep: if type == "string" then (try (sub("\\.[0-9]+Z$"; "Z") | fromdateiso8601) catch null) elif type == "number" then . else null end;
    .hosts[] | select(.ok != false) | (.daemonAt | ep) as $t | select($t != null and $t > $prev) | "\(.host | canon)\t\($t)"' "$HEALTH" > "$TMP/restarts.tsv" 2>/dev/null
fi
host_list() { { jq -r '.chost' "$TMP/cands.ndjson" 2>/dev/null; jq -r --argjson selfs "$SELFS" "$CANON"' (.workers // {}) | to_entries[] | select(.value | type == "object") | select(.value.standing == true) | (.value.host | canon)' "$LEDGER" 2>/dev/null; cut -f1 "$TMP/restarts.tsv"; } | sort -u; }
if [ "$VERDICTS" = 0 ]; then
  i=0; pids=()
  while IFS= read -r h; do
    [ -n "$h" ] || continue
    [ -z "$HOSTS_ONLY" ] || case "$HOSTS_ONLY" in *" $h "*) ;; *) continue ;; esac
    i=$((i + 1))
    ( rs="$(awk -F '\t' -v h="$h" '$1 == h { print $2 }' "$TMP/restarts.tsv" | head -1)"; [ -z "$rs" ] || restart_check "$h" "$rs"
      pending_tabs "$h"
      while IFS= read -r c; do [ -n "$c" ] || continue; [ "$(jq -r .chost <<<"$c")" = "$h" ] && lane "$c"; done < "$TMP/cands.ndjson"
      while IFS= read -r c; do [ -n "$c" ] || continue; lead "$h" "$c"; done < <(leads_of "$h")
    ) > "$TMP/host-$i.out" 2>&1 &
    pids+=($!)
  done < <(host_list)
  for p in ${pids[@]+"${pids[@]}"}; do wait "$p"; done
  : > "$TMP/rows.txt"; for f in "$TMP"/host-*.out; do [ -e "$f" ] && cat "$f" >> "$TMP/rows.txt"; done

  # ---- duplicate sessions: a blocked row, nothing is stopped here ---------------------------------------------------------
  if [ -r "$HEALTH" ] && jq -e '.sessions | type == "array"' "$HEALTH" >/dev/null 2>&1; then
    # one process read through two host names is ONE session; two processes on one terminal are not copies of anything
    # shellcheck disable=SC2016  # jq program
    jq -r --argjson selfs "$SELFS" "$CANON"'
      [ .sessions[] | select(.dup == true and (.live.sessionId | type) == "string" and .live.pid != null)
        | {name, host: (.host | canon), sid: .live.sessionId, pid: .live.pid, handle: (.live.handle // "")} ]
      | unique_by([.host, .pid]) | group_by(.sid)[] | select(length > 1) | "\(.[0].name)\t\(.[0].host)\t\(map("\(.name)@\(.host):\(.pid)") | join(", "))"' "$HEALTH" 2>/dev/null \
    | while IFS=$'\t' read -r dn dh dl; do row "BLOCKED $dn $dh dup-tie: copies of one session ($dl); stopping a copy is not done here, the owner picks"; done >> "$TMP/rows.txt"
  elif [ "$HEALTH_GIVEN" = 1 ]; then
    echo "auto-reap: CHECK INCOMPLETE: the health document $HEALTH could not be read; duplicate sessions not checked" >> "$TMP/rows.txt"
  fi

  # ---- repeated rows ---------------------------------------------------------------------------------------------------
  RC_REPEAT=0; : > "$TMP/keys.tsv"
  while IFS=$'\t' read -r k kind n h; do
    [ -n "$k" ] || continue
    ev=0
    case "$kind" in
      reap|adopt) grep -Eq "^(REAPED|ADOPTED|CLOSED-SESSION|STOPPED-PIDS|WAIT|BLOCKED|WOULD-[A-Z-]+) $n $h " "$TMP/rows.txt" && ev=1 ;;
      nudge) jq -e --arg n "$n" --arg h "$h" --argjson selfs "$SELFS" --argjson since "$PREV_RAN" "$CANON"'(.workers // {}) | to_entries | any(.[]; (.value | type) == "object" and (.value.host | canon) == ($h | canon) and (.key == $n or ((.value.path // "") | split("/") | last) == $n) and ((.value.statusAt // "") | type == "string") and ((.value.statusAt | sub("\\.[0-9]+Z$"; "Z") | try fromdateiso8601 catch 0) > $since))' "$LEDGER" >/dev/null 2>&1 && ev=1 ;;
      spawn) jq -e --arg n "$n" --argjson since "$PREV_RAN" '((.queue.items // []) | any(.[]; .id == $n and ((.statusAt // "") | type == "string") and ((.statusAt | sub("\\.[0-9]+Z$"; "Z") | try fromdateiso8601 catch 0) > $since)))
        or ($n | startswith("lanes.") and endswith(".queue") and ((. | ltrimstr("lanes.") | rtrimstr(".queue")) as $ln | (.lanes[$ln].statusAt // "") | type == "string"))' "$LEDGER" >/dev/null 2>&1 && ev=1 ;;
    esac
    printf '%s\t%s\t%s\n' "$k" "$ev" "$n" >> "$TMP/keys.tsv"
    if [ "$ev" = 0 ] && jq -e --arg k "$k" '.keys | index($k)' <<<"$PREV" >/dev/null 2>&1; then
      [ "$APPLY" = 1 ] || continue
      row "BLOCKED $n $h repeat: a $kind row in two runs with no action and no named blocker; act on it or write why it waits" >> "$TMP/rows.txt"; RC_REPEAT=5
    fi
  done < <(sed -n 's/^IDLE \([^ ]*\) \([^ ]*\) [^ ]* \(nudge\|reap\|adopt\) .*/\3|\2|\1\t\3\t\1\t\2/p; s/^SPAWN \(lanes\.[^ ]*\.queue\) .*/spawn|\1\tspawn\t\1\t-/p; s/^SPAWN \([^ ]*\) [^ ]* \(queued\|granted\) .*/spawn|\1\tspawn\t\1\t-/p' "$TMP/sweep.txt")
  if [ "$APPLY" = 1 ]; then
    # the state of this run: failing to save it would hide the next repeat, so that fails the run too
    if jq -n -c --argjson t "$(now)" --rawfile k "$TMP/keys.tsv" '{ranAt: $t, keys: [ $k | split("\n")[] | select(length > 0) | split("\t")[0] ]}' > "$SEEN.new" 2>/dev/null && mv -f -- "$SEEN.new" "$SEEN"; then :
    else row "BLOCKED auto-reap local repeat: the repeat state could not be saved to $SEEN; the next run cannot see repeats" >> "$TMP/rows.txt"; RC_REPEAT=5; fi
    # the verdict cache: the last blocker per lane, for /cm-status
    jq -R -s -c '{at: 0, lanes: ([ split("\n")[] | capture("^(?<k>WAIT|BLOCKED|DEFERRED) (?<n>[^ ]+) (?<h>[^ ]+) (?<t>.*)$")? | {key: "\(.h)|\(.n)", value: "\(.k | ascii_downcase): \(.t)"} ] | from_entries)}' "$TMP/rows.txt" > "$CM_HOME/auto-reap-last.json.new" 2>/dev/null && mv -f -- "$CM_HOME/auto-reap-last.json.new" "$CM_HOME/auto-reap-last.json"
  fi
  cat "$TMP/rows.txt"
  printf 'auto-reap: %s, %s reaped, %s blocked, %s waiting, %s lead-done\n' "$([ "$APPLY" = 1 ] && echo applied || echo "dry run")" \
    "$(grep -Ec '^(REAPED|WOULD-REAP) ' "$TMP/rows.txt")" "$(grep -c '^BLOCKED ' "$TMP/rows.txt")" "$(grep -c '^WAIT ' "$TMP/rows.txt")" "$(grep -c '^LEAD-DONE ' "$TMP/rows.txt")"
  exit "$RC_REPEAT"
fi

# ---- --verdicts: one line per lane for /cm-status --------------------------------------------------------------------
LAST='{}'; [ ! -r "$CM_HOME/auto-reap-last.json" ] || LAST="$(jq -c '.lanes // {}' "$CM_HOME/auto-reap-last.json" 2>/dev/null || echo '{}')"
# shellcheck disable=SC2016  # jq program
jq -r --argjson selfs "$SELFS" --argjson last "$LAST" --slurpfile idle "$TMP/idle.json" --rawfile sw "$TMP/sweep.txt" "$CANON"'
  def dur: if . == null then "?" else (. | floor) as $m | if $m >= 1440 then "\($m / 1440 | floor)d\(($m % 1440) / 60 | floor)h" elif $m >= 60 then "\($m / 60 | floor)h\($m % 60)m" else "\($m)m" end end;
  ([ $sw | split("\n")[] | capture("^IDLE (?<n>[^ ]+) (?<h>[^ ]+) (?<why>[^ ]+) (?<o>[a-z]+) (?<r>.*)$")? ]) as $rows
  | .items[]? | select(.class | IN("main-checkout", "other-project", "host-offline") | not)
  | . as $i | ((.name // (.path | npath | split("/") | last)) | S | gsub("[^ -~]"; "?") | .[0:60]) as $n | (.host | canon) as $h
  | ([ $rows[] | select(.n == $n and .h == $h) ] | first) as $r
  | ($last["\($h)|\($n)"] // null) as $lb
  | (if $r == null then (if ($i.class | startswith("standing")) then "keep: standing lane" else "keep: \($i.class)" end)
     elif $r.o == "keep" then "keep: \($r.r)"
     elif $r.o == "ask" then "keep: needs the owner"
     elif $r.o == "nudge" then "keep: nudge it first"
     elif $lb != null then "keep: \($lb)"
     elif ($i.pr.state // "") != "MERGED" then "keep: no merged PR (only a merged lane is removed)"
     else "reap now" end) as $v
  | "\($h)\t\($n)\tidle \($i.idleMinutes | dur) · \($v)"' "$CLS" </dev/null || { echo "auto-reap: CHECK INCOMPLETE: the verdicts could not be computed"; exit 3; }
exit 0

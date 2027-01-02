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
# 480; a lane it did not reach is DEFERRED, an --apply is never started without time to finish it, then it is left to finish; every
# read (a teardown run included) is cut at the time left and a lane the deadline cut off while it was being READ or checked is DEFERRED,
# never a blocker (a close or removal that has started and fails keeps its blocker); a terminal is closed only with the full 60 s a
# close may take left):
#   1. Only a lane whose PR is MERGED (classify, and the teardown dry run must say so) is removed. The teardown dry run decides; its
#      gates include HEAD being the merged PR head or an ancestor of it, no live child, a clean and fully pushed tree, no open or
#      unknown beads, no open follow-up. No PR, a closed one or an unknown one is a BLOCKED row (reports of a lane with no PR are not
#      removed by this script).
#   2. Never removable: a path that is not the root of a LINKED git worktree (a main checkout, a plain folder): BLOCKED main-checkout.
#   3. No ledger row: adopted with standing false ONLY when ALL hold: a done-merged or done-selfreported lane, UNOWNED (classify gives it
#      no owner), not lane-shaped, not the concertmaster, exactly one fresh discovery row, no ledger row at all for the path under any host name of this machine (dead or
#      alive), a known parent (none) and no epic tag. Anything else is a BLOCKED row.
#   4. teardown refuses only because the lane's own finished session is still open (and, with it, ignored files): the pane is read, and
#      only an empty prompt with no output for reap.quiet_s (120) closes it: that ONE terminal (the very handle teardown refused on, read
#      again right before the close), by exact handle, with its saved tab. A failed read, a missing lastOutputAt, a menu, a question, a
#      background shell, task or agent (the pattern cutover-host.sh uses) or Plugly saying working, waiting, permission or blocked means
#      busy. The lane comment is re-read right before the close and before the removal; keep, ask, blocked, needs or waiting-owner stops it.
#      Known gap: Plugly has no combined check-and-close, so the pane is read directly right before the close and an agent can still start
#      between that last read and the close (a Plugly close that refuses when the agent is not idle would remove it).
#      Ignored files re-run teardown with --salvage. A SLOW host (the dry run took over reap.slow_s, 120, or timed out): the session is
#      closed and the folder is kept for a later run.
#   5. A lane closed on purpose is recorded asleep in the ledger (so status says asleep and no pass reopens it). When a host's Plugly does
#      not answer nothing is stopped or closed: a BLOCKED row, the folder stays (stopping a lane by pid and the restart check are not here).
#   6. Every other refusal (dirty or unpushed work, open or unknown beads, open follow-ups, child worktrees, a standing lane) is ONE
#      named BLOCKED row, also written to the ledger row as reapBlocker.
# Leads: a standing lane whose epic is closed (teardown --retire-check refuses it only with the standing gate) gets ONE LEAD-DONE
#   row. The script NEVER retires a lead (hard rule 27). Who decides is config reap.lead_retirement: owner (default: the row asks the
#   owner) or concertmaster (the tick puts the lead to sleep with lane-health.sh sleep). Duplicates (--health): two sessions with one
#   session id, one health row with dup: true (two processes in one worktree), or rows of one session id under two processes, flagged or
#   not, leave that lane out as a BLOCKED row only; nothing is stopped.
# Repeats: a reap, adopt, nudge or SPAWN row (both forms) that shows in two applied runs with neither an action nor a named blocker (a
#   row of this script for that host and lane, a DEFERRED one included, or a ledger statusAt newer than the previous run) is a BLOCKED row
#   and the run exits 5.
# Stale input: classify, discover (and health) older than reap.max_input_age_s (1800) or missing a host the lane is on: nothing acted on.
#
# Rows (stdout, one per line, printable ASCII): REAPED, ADOPTED, CLOSED-SESSION, LEAD-DONE, WAIT,
#   DEFERRED, BLOCKED <lane> <host> <category>: <reason>, and in a dry run WOULD-REAP, WOULD-ADOPT, WOULD-CLOSE-SESSION, then a count line `auto-reap: ...`. Categories: standing session-busy dirty unpushed beads followups children open-pr no-ledger-row
#   not-single-task main-checkout teardown other repeat dup-tie.
# State: $CM_HOME/auto-reap-seen.json (repeats, last run time), $CM_HOME/auto-reap-last.json (the verdicts), both written by --apply only.
# Exit: 0 done (BLOCKED rows are outcomes, not failures); 2 usage; 3 CHECK INCOMPLETE (an input could not be read or is stale: nothing
#   acted; the one exception is an UNREAD line of the saved wake check, which is dropped, printed to stderr and held as above); 4 another --apply run holds the lock (flock; never taken from a live holder); 5 a repeated row, or the repeat state could not
#   be saved. Test hooks (CM_TEST=1 only): CM_TEARDOWN, CM_REAP_NOFLOCK, CM_NOW, CM_NOW_FILE (a file holding the clock).
set -uo pipefail
umask 077   # owner-only files, folders and temp files: they must stay readable by this script under any umask (#403); it starts no long-lived child
HERE="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=SCRIPTDIR/lib.sh
. "$HERE/lib.sh"

APPLY=0; VERDICTS=0; HOSTS_ONLY=""
CLS="$CM_HOME/last-classify.json"; DISC="$CM_HOME/last-discover.json"; LEDGER="${CM_LEDGER:-$CM_HOME/ledger.json}"; WAKE=""; HEALTH=""; HEALTH_GIVEN=0
BUDGET="$(cm_cfg .reap.budget_s 480)"; SLOW_S="$(cm_cfg .reap.slow_s 120)"; QUIET_S="$(cm_cfg .reap.quiet_s 120)"
MAX_AGE="$(cm_cfg .reap.max_input_age_s 1800)"; APPLY_MIN_S="$(cm_cfg .reap.apply_min_s 60)"; LEAD_BY="$(cm_cfg .reap.lead_retirement owner)"; APPLY_OK="$(cm_cfg .reap.apply false)"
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
for v in BUDGET SLOW_S QUIET_S MAX_AGE APPLY_MIN_S; do num "reap config $v" "${!v}"; done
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
# A wake flag only turns an idle lane into a nudge; a done lane keeps reap or adopt. So an UNREAD line in the saved output must not stop
# every other lane: it is dropped from the sweep input and printed to stderr. What it says is still honoured below: a line that names a host
# holds that host's lanes (one BLOCKED row each), and a ledger row with no path holds every adoption. An unreadable --wake file is still left
# to the sweep to report; a file that cannot be filtered is CHECK INCOMPLETE (exit 3).
WAKE_IN="$TMP/wake.in"; : > "$TMP/wake.unread"
if [ -r "$WAKE" ]; then
  # LC_ALL=C and -a: lane-wake-check.sh cuts an error text with head -c, which can end inside a UTF-8 character. In a UTF-8 locale GNU grep
  # then takes the file for binary and answers "binary file matches" with no line and exit 0: an UNREAD host line would be lost and its
  # host no longer held. The bytes are read as bytes, and the two parts must add up to the lines of the input (#457).
  LC_ALL=C grep -a -v '^UNREAD' -- "$WAKE" > "$WAKE_IN" 2>/dev/null; grc=$?
  [ "$grc" -le 1 ] || { echo "auto-reap: CHECK INCOMPLETE: the wake check $WAKE could not be read line by line; nothing acted on"; exit 3; }
  LC_ALL=C grep -a '^UNREAD' -- "$WAKE" > "$TMP/wake.unread" 2>/dev/null; grc=$?
  [ "$grc" -le 1 ] || { echo "auto-reap: CHECK INCOMPLETE: the wake check $WAKE could not be read line by line; nothing acted on"; exit 3; }
  n_all="$(LC_ALL=C grep -a -c '' -- "$WAKE" 2>/dev/null)"; n_in="$(LC_ALL=C grep -a -c '' -- "$WAKE_IN" 2>/dev/null)"; n_un="$(LC_ALL=C grep -a -c '' -- "$TMP/wake.unread" 2>/dev/null)"
  case "$n_all$n_in$n_un" in *[!0-9]*|"") n_all=x ;; esac
  if [ "$n_all" = x ] || [ "$((n_in + n_un))" != "$n_all" ]; then
    echo "auto-reap: CHECK INCOMPLETE: the lines of the wake check $WAKE were not all sorted into judged and UNREAD lines; nothing acted on"; exit 3
  fi
  [ ! -s "$TMP/wake.unread" ] || sed 's/^/auto-reap: wake check line not judged here: /' "$TMP/wake.unread" >&2
else WAKE_IN="$WAKE"; fi
SW_ARGS=(--classify "$CLS" --discover "$DISC" --ledger "$LEDGER" --wake "$WAKE_IN")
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
# one remote host that two inputs name differently (a ledger name and a discovery name) is ONE machine: the names that share a ledger
# hostname or ssh target map to the first of them in sorted order
HMAP="$(jq -c '[ (.hosts // {} | to_entries[] | select((.value | type) == "object")
      | {k: (.key | ascii_downcase), g: (((.value.sshTarget // .value.hostname // "") | tostring | ascii_downcase | split(".")[0]))}) | select((.g // "") != "") ]
    | group_by(.g) | map(sort_by(.k) | . as $m | .[] | {key: .k, value: $m[0].k}) | from_entries' "$LEDGER" 2>/dev/null)" || HMAP='{}'
[ -n "$HMAP" ] || HMAP='{}'
# shellcheck disable=SC2016  # jq program
CANON='def S: if type == "string" then . else "" end; def npath: S | sub("/+$"; "");
  def canon: (if . == null then "local" else S end) | if (. == "local" or (ascii_downcase | IN($selfs[]))) then "local" else ($hmap[ascii_downcase] // .) end;'
canon_host() { printf '%s' "$1" | jq -R -r --argjson selfs "$SELFS" --argjson hmap "$HMAP" "$CANON"' canon'; }

# fresh: the classification and the discovery are younger than one tick (reap.max_input_age_s), else nothing is acted on
NOW_S="$(now)"
AGES="$(jq -r --argjson now "$NOW_S" '(.generatedAt // "" | if test("^[0-9]{4}-") then (try (sub("\\.[0-9]+Z$"; "Z") | fromdateiso8601) catch null) else null end) as $t | if $t == null then "unknown" else ($now - $t | tostring) end' "$CLS" 2>/dev/null)
$(jq -r --argjson now "$NOW_S" '(.generatedAtMs // null) as $t | if $t == null then "unknown" else ($now - ($t / 1000 | floor) | tostring) end' "$DISC" 2>/dev/null)"
for a in $AGES; do
  case "$a" in unknown|*[!0-9-]*|'') echo "auto-reap: CHECK INCOMPLETE: classify or discover carries no generation time, so it cannot be called fresh; nothing acted on"; exit 3 ;; esac
  [ "$a" -ge -60 ] || { echo "auto-reap: CHECK INCOMPLETE: classify or discover is dated ${a#-}s in the future; nothing acted on"; exit 3; }
  [ "$a" -le "$MAX_AGE" ] || { echo "auto-reap: CHECK INCOMPLETE: classify or discover is ${a}s old (over reap.max_input_age_s $MAX_AGE); nothing acted on"; exit 3; }
done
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
  jq -r --argjson selfs "$SELFS" --argjson hmap "$HMAP" "$CANON"'
    [ .sessions[] | {name: (.name | S), host: (.host | canon), path: (.path | npath), dup: (.dup == true), sid: (.live.sessionId | if type == "string" then . else "" end), pid: .live.pid, np: ((.pids // []) | unique | length), hl: (.headless == true or ((.meaning // "") | tostring | contains(":headless")))} ] as $a
    # a lane is left out when its own row says dup: true (lane-health reports two processes in one worktree as ONE such row) or when
    # it shares a session id with a dup row, flagged or not
    # one process read under two host names (same host and pid on two rows) is ONE session, not evidence of a copy: such rows are no
    # duplicate by themselves. A row that itself lists two or more distinct pids (pids: [11, 12]) is a real duplicate whatever else shares
    # its host and pid. A row whose headless field is true (lane-health writes it when a headless copy of the session or of the worktree
    # runs; the session rows hold only interactive processes), or whose meaning names a headless copy (host:headless, as a health document written
    # before that field has it), is never an alias.
    | ($a | map(select(.pid != null)) | group_by([.host, .pid]) | map(select(length > 1) | .[0] | [.host, .pid])) as $same
    | ($a | map(. + {alias: ([.host, .pid] as $k | .pid != null and .np < 2 and (.hl | not) and ($same | index([$k]) != null))})) as $a
    | ([ $a[] | select(.dup and (.alias | not) and .sid != "") | .sid ] | unique) as $ds
    # every row grouped by session id, flagged or not, THEN the distinct host and pid pairs counted inside each group: two processes under
    # one id are two copies of the session (a host and pid that carries two ids must not hide a copy of either)
    | ([ $a[] | select(.sid != "" and .pid != null) ] | group_by(.sid) | map(select((unique_by([.host, .pid]) | length) > 1) | .[0].sid)) as $multi
    | $a[] | select(. as $x | ($x.dup and ($x.alias | not)) or ($x.sid != "" and (($ds | index($x.sid)) != null or ($multi | index($x.sid)) != null))) | . as $r
    | ([ $a[] | select($r.sid != "" and .sid == $r.sid and .pid != null) ] | unique_by([.host, .pid])) as $g
    | (if ($g | length) > 1 then ($g | map("\(.name)@\(.host):\(.pid)") | join(", ")) elif ($r.np >= 2 or $r.sid == "") then "\($r.name)@\($r.host): two processes in one worktree" else "\($r.name)@\($r.host): session \($r.sid | .[0:8]) runs more than once (the other copy may be on another host)" end) as $list
    | "\($r.host)\t\($r.path)\t\($r.name)\t\($list)"' "$HEALTH" > "$TMP/duplanes.tsv" 2>/dev/null \
    || { : > "$TMP/duplanes.tsv"; HEALTH_BAD="its session list could not be read"
         [ "$APPLY" != 1 ] || { echo "auto-reap: CHECK INCOMPLETE: the duplicate read failed on the health document ($HEALTH_BAD), so duplicate sessions cannot be ruled out; nothing acted on"; exit 3; }; }
fi
# hosts whose discovery was not whole: their lanes are not judged
jq -r --argjson selfs "$SELFS" --argjson hmap "$HMAP" "$CANON"' .hosts[] | select(.reachable != true or .truncated == true) | .name | canon' "$DISC" | sort -u > "$TMP/badhosts.txt"
jq -r --argjson selfs "$SELFS" --argjson hmap "$HMAP" "$CANON"' .hosts[] | select(.reachable == true and .truncated != true) | .name | canon' "$DISC" | sort -u > "$TMP/goodhosts.txt"
# hosts an UNREAD wake line names: a first word that is a host of any input (not a ledger id) holds every lane of that host this run
cat "$TMP/badhosts.txt" "$TMP/goodhosts.txt" > "$TMP/knownhosts.txt"
printf '%s\n' "$NAMES" | while IFS= read -r nm; do [ -n "$nm" ] && canon_host "$nm"; done >> "$TMP/knownhosts.txt"
: > "$TMP/unreadhosts.txt"
while LC_ALL=C IFS= read -r ln || [ -n "$ln" ]; do
  tok="${ln#UNREAD }"; tok="${tok%%:*}"; [ -n "$tok" ] || continue
  # the reasons lane-wake-check.sh prints for a LEDGER ROW are the closed list below; any other reason is a host line and holds, so a
  # reason this script does not know is never taken as a row. A worker whose id is a host name is therefore not that host.
  why="${ln#UNREAD "$tok":}"; why="${why# }"
  case "$why" in
    "standing not boolean"|"host not a string"|"empty host"|"host not a plain name"|"lane not a string"|"empty lane"|"terminal not a string"|"empty terminal"|"no path"|"terminal "*" claimed by two rows") continue ;;
  esac
  c="$(canon_host "$tok")"; if grep -qxF -- "$c" "$TMP/knownhosts.txt"; then printf '%s\n' "$c" >> "$TMP/unreadhosts.txt"; fi
done < "$TMP/wake.unread"
# a live ledger row with no usable path, worktree or worktreePath: no folder can be matched against it, so nothing is adopted this run.
# Trailing slashes are stripped before the empty test, as lane-wake-check.sh and the path join do ("/" and "///" are no path). The same
# definition is used again inside the locked adoption write.
# shellcheck disable=SC2016  # jq program
NOPATH_DEF='def nopath_rows: [ (.workers // {})[] | select((type == "object" | not) or ((.state | cm_state_dead) | not))
    | select((if type == "object" then (.path // .worktree // .worktreePath // "") else "" end | if type == "string" then . else "" end | sub("/+$"; "") | length) == 0) ] | length;'
NOPATH_ROWS="$(jq -n -r -L "$HERE" --slurpfile l "$LEDGER" "$CM_JQ_STATE_DEFS $NOPATH_DEF"' $l[0] | nopath_rows' 2>/dev/null)" \
  || { echo "auto-reap: CHECK INCOMPLETE: the ledger rows could not be checked for a path; nothing acted on"; exit 3; }

jq -R -s -c '[ split("\n")[] | capture("^IDLE (?<n>[^ ]+) (?<h>[^ ]+) (?<why>[^ ]+) (?<o>nudge|reap|adopt|keep|ask) (?<r>.*)$")? ]' "$TMP/sweep.txt" > "$TMP/idle.json"
# candidates: a reap or adopt row joined to its classify item, ledger rows and discovery row
# shellcheck disable=SC2016  # jq program
jq -n -c -L "$HERE" --argjson selfs "$SELFS" --argjson hmap "$HMAP" --slurpfile c "$CLS" --slurpfile d "$DISC" --slurpfile l "$LEDGER" --slurpfile idle "$TMP/idle.json" 'include "comment-segs";'"$CANON $CM_JQ_STATE_DEFS"'
  ($c[0].items // []) as $items | ($d[0].worktrees // []) as $wts | ($l[0].workers // {}) as $W
  | $idle[0][] | select(.o == "reap" or .o == "adopt") | . as $r
  | [ $items[] | select(type == "object" and ((.name // (.path | npath | split("/") | last)) | S | gsub("[^ -~]"; "?") | .[0:60]) == $r.n) | select((.host | canon) == ($r.h | canon)) ] as $m
  | if ($m | length) != 1 then {name: $r.n, host: $r.h, chost: ($r.h | canon), amb: ($m | length)} else
    $m[0] as $i
    | ([ $W | to_entries[] | select((.value | type) == "object")
         | select((.value.host | canon) == ($i.host | canon) and ((.value.path // .value.worktree // .value.worktreePath // "") | npath) == ($i.path | npath)) ]) as $any
    | ([ $any[] | select((.value.state | cm_state_dead) | not) ]) as $ws
    | ([ $wts[] | select(type == "object" and (.host | canon) == ($i.host | canon) and (.path | npath) == ($i.path | npath)) ]) as $dr
    | ($dr[0] // {}) as $d0
    | ($d0.comment // "") as $cm
    | {name: $r.n, host: ($i.host // "local"), chost: ($i.host | canon), path: $i.path, cls: $i.class, pr: ($i.pr.state // "" | S), own: ($i.ownerSource // ""),
       outcome: $r.o, idleMin: ($i.idleMinutes // null), wn: ($ws | length), anyrow: ($any | length), wid: ($ws[0].key // ""), standing: $ws[0].value.standing,
       wstate: ($ws[0].value.state // ""), sid: ($ws[0].value.sessionId // $ws[0].value.live.sessionId // ""), nd: ($dr | length),
       parent: (if ($d0 | has("parentWorktreeId")) then (($d0.parentWorktreeId // "") | tostring) else "?" end),
       epictag: ($cm | test("epic=")), kind: ($ws[0].value.lane // ""),
       dname: ($d0.displayName // $d0.name // ""),
       keepopen: (([ $cm, ($ws[0].value | if type == "object" then [.note, .lastComment, .task, .comment, .status] | map(select(type == "string")) | join(" ") else "" end) ] | join(" ")) | test("KEEP OPEN"; "i"))} end' > "$TMP/cands.ndjson" \
  || { echo "auto-reap: CHECK INCOMPLETE: the candidate list could not be computed"; exit 3; }

# ---- helpers ------------------------------------------------------------------------------------------------------
ORCA="$(cm_cli)" || exit 2
left() { echo $(( DEADLINE - $(now) )); }
# read_cap: the timeout of one read, 60 s at most and never past the run's deadline; non-zero when no time is left
read_cap() { local l; l=$(( $(left) - KILL_S )); [ "$l" -gt 0 ] || return 1; [ "$l" -le 60 ] && echo "$l" || echo 60; }
# the kill grace of a READ-ONLY call (a read that ignores TERM is killed this many seconds later, counted in the time left); a removal and
# a close get none: killing them partway would leave the work half done
KILL_S=2
# dl_out: the deadline is out for a read: none is left once the kill grace is taken from it (a read cut at left - KILL_S ends here)
dl_out() { [ "$(left)" -le "$KILL_S" ]; }
# ro_timeout <secs> <cmd...>: cm_timeout for a read, with the kill grace; a KILL (137) is a timeout like any other, 124
ro_timeout() { local rc=0; CM_TIMEOUT_KILL_S="$KILL_S" cm_timeout "$@" || rc=$?; [ "$rc" -ne 137 ] || rc=124; return "$rc"; }
hrun() { # <host> <script> [args]: run a bash script on a host (local, or over ssh to cm_ssh_target), cut at the time left
  local h="$1" s="$2" t cap; shift 2
  if [ "$h" = local ]; then cap=$(read_cap) || return 124; ro_timeout "$cap" bash -c "$s" _ "$@"; return; fi
  t="$(cm_ssh_target "$h")"
  case "$t" in -*|*[[:space:]]*|'') return 255 ;; esac
  cap=$(read_cap) || return 124
  ro_timeout "$cap" ssh -o BatchMode=yes -o ConnectTimeout=10 "$t" "bash -c $(printf '%q' "$s") _ $(printf '%q ' "$@")"
}
cli() { local h="$1" hs=() cap; shift; cm_cli_host_into hs "$h" || return 2; cap="${CLI_T:-}"; if [ -n "$cap" ]; then CM_TIMEOUT_KILL_S="" cm_timeout "$cap" "$ORCA" "$@" ${hs[@]+"${hs[@]}"} --json </dev/null 2>/dev/null; else cap=$(read_cap) || return 124; ro_timeout "$cap" "$ORCA" "$@" ${hs[@]+"${hs[@]}"} --json </dev/null 2>/dev/null; fi; }
# td <secs> ...: a teardown run under a timeout; none is started with no time left (rc 124, as for a timeout)
# A dry run and a retire check are reads: kill grace, counted in the time left. --apply removes: no grace, the whole time left.
td() {
  [ "$1" -gt 0 ] || return 124
  case " ${*:2} " in
    *" --apply "*) CM_TIMEOUT_KILL_S="" cm_timeout "$1" "$TD" "${@:2}" </dev/null 2>&1 ;;
    *) [ $(( $1 - KILL_S )) -gt 0 ] || return 124; ro_timeout $(( $1 - KILL_S )) "$TD" "${@:2}" </dev/null 2>&1 ;;
  esac
}
CLOSE_T=60   # the timeout of one terminal close: a close is started only with all of it left, so it is never cut short
row() { printf '%s\n' "$(clean "$*")"; }
# a named blocker: the row, and the same words on the lane's ledger row (apply only)
blk() { # <category> <reason>   (uses name, host, wid of the lane being judged)
  # a READ or pre-apply check cut off by the deadline is no blocker: say the deadline ran out, write nothing on the ledger row, judge the
  # lane next run. Once an action has started (a terminal close, the removal) its failure keeps its blocker: ACTING is set then
  if [ "${ACTING:-0}" = 0 ] && dl_out; then row "DEFERRED $name $host the ${BUDGET}s deadline ran out while this lane was judged ($1: $2); next run"; return 0; fi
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
  printf '%s\n' "$1" | sed -n "${n}p" | grep -Eq '^[[:space:]]*(│[[:space:]]*)?[>❯][[:space:]]*(│[[:space:]]*)?$' || return 1
  rest="$(printf '%s\n' "$1" | sed -n "$((n + 1)),\$p" | grep -vE '^[[:space:]╭╰─╮╯┌└┐┘│]*$')"
  [ -z "$rest" ] && return 0
  [ "$(printf '%s\n' "$rest" | grep -c .)" -le 3 ] && ! printf '%s\n' "$rest" | grep -qvE "$CM_FOOTER_RE"
}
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
       && ! printf '%s\n' "$scr" | grep -qiE "$CM_MENU_RE" \
       && ! printf '%s\n' "$scr" | tail -n 6 | grep -qiE "$BG_RE" && ! printf '%s\n' "$scr" | grep -qE '^[[:space:]]*◯' \
       && ! printf '%s\n' "$scr" | grep -Eqi 'esc to interrupt|ctrl\+c to interrupt|press esc to cancel|[0-9]s · .*tokens|waiting for|\(y/n\)|\[y/n\]' \
       && ! printf '%s\n' "$body" | grep -vE '\? for shortcuts' | grep -q '?'; then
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
live_comment_ok() { # <host> <path>
  local out m
  out="$(cli "$1" worktree show --worktree "path:$2")" || return 1
  printf '%s' "$out" | jq -e '.result.worktree | type == "object"' >/dev/null 2>&1 || return 1
  m="$(printf '%s' "$out" | jq -e -r -L "$HERE" 'include "comment-segs"; [ (.result.worktree.comment | comment_segs)[] | capture("^(?<m>cm:(keep|ask|blocked|needs|waiting-owner))(\\s|:|$)").m ] as $mm | (if ((.result.worktree.comment // "") | tostring | test("KEEP OPEN"; "i")) then ["KEEP OPEN"] + $mm else $mm end) | first // ""')" || return 1
  [ -z "$m" ] || { printf '%s' "$m"; return 2; }
  return 0
}

# the ledger row of the lane, read again from the file: 0 as planned, 1 unreadable, 2 it now holds the lane (the reason is on stdout):
# standing, parked or blocked on the owner, KEEP OPEN written on it, or the set of rows for this path is no longer what was planned
ledger_hold() { # <host> <path> <worker id or empty>
  local r
  # shellcheck disable=SC2016  # jq program
  r="$(jq -r --argjson selfs "$SELFS" --argjson hmap "$HMAP" --arg h "$(canon_host "$1")" --arg p "$2" --arg wid "$3" "$CANON $CM_JQ_STATE_DEFS"'
    [ (.workers // {}) | to_entries[] | select(.value | type == "object")
      | select((.value.host | canon) == $h and ((.value.path // .value.worktree // .value.worktreePath // "") | npath) == ($p | npath)) ] as $any
    | [ $any[] | select((.value.state | cm_state_dead) | not) ] as $live
    | if $wid == "" then (if ($any | length) > 0 then "a ledger row for this path appeared" else "ok" end)
      elif ($live | length) != 1 or $live[0].key != $wid then "the ledger rows for this path changed"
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
mark_asleep() { # <worker-id>
  [ "$APPLY" = 1 ] && [ -n "$1" ] || return 0
  cm_ledger_write 'if .workers[$id] then .workers[$id].state = "asleep" | .workers[$id].asleepAt = $t | .workers[$id].asleepBy = "auto-reap" else . end' \
    --arg id "$1" --arg t "$(iso "$(now)")" >/dev/null 2>&1 || cm_warn "auto-reap.sh: could not record $1 as asleep"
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
  ACTING=0
  local j="$1" lh dups dname newid down host name path cls pr wid standing own amb t0 el out rc flags=() reason others sess handles h busy slow=0 closed=0 n1 lc need kind rpath told head0 head1 seen1 out2 want
  host="$(jq -r .host <<<"$j")"; name="$(jq -r .name <<<"$j")"
  amb="$(jq -r '.amb // empty' <<<"$j")"
  [ -z "$amb" ] || { row "BLOCKED $name $host other: $amb classify rows answer to this name, so the lane cannot be told apart"; return; }
  path="$(jq -r .path <<<"$j")"; cls="$(jq -r .cls <<<"$j")"; pr="$(jq -r .pr <<<"$j")"; wid="$(jq -r .wid <<<"$j")"; own="$(jq -r .own <<<"$j")"
  # a lane with a second copy of its session is left out whole: nothing is closed or removed for it, the owner picks which copy lives
  dups="$(awk -F '\t' -v h="$(jq -r .chost <<<"$j")" -v p="$(jq -r '.path | sub("/+$"; "")' <<<"$j")" -v n="$name" '$1 == h && ($2 == p || $3 == n) { print $4; exit }' "$TMP/duplanes.tsv")"
  [ -z "$dups" ] || { blk dup-tie "copies of one session ($dups); the lane is left out, stopping a copy is not done here, the owner picks"; return; }
  standing="$(jq -r '.standing' <<<"$j")"
  if grep -qxF -- "$(jq -r .chost <<<"$j")" "$TMP/unreadhosts.txt" 2>/dev/null; then blk other "the wake check could not read this host (UNREAD line); nothing is closed or removed there this run"; return; fi
  if grep -qx "$(jq -r .chost <<<"$j")" "$TMP/badhosts.txt" 2>/dev/null || ! grep -qx "$(jq -r .chost <<<"$j")" "$TMP/goodhosts.txt" 2>/dev/null; then row "WAIT $name $host this host is not in the discovery, or its discovery was incomplete or it did not answer; nothing done"; return; fi
  if [ "$(now)" -ge "$DEADLINE" ]; then row "DEFERRED $name $host the ${BUDGET}s deadline is used up; next run"; return; fi
  if [ "$(jq -r '.wn' <<<"$j")" -gt 1 ]; then blk no-ledger-row "more than one live ledger row answers to this path"; return; fi
  case "$(jq -r '.wstate | if type == "string" then . else "?" end' <<<"$j")" in parked|blocked-on-owner|"?") blk standing "the ledger state holds this lane (parked, blocked on the owner or not a state); it is not reaped"; return ;; esac
  # an owner rule: a lead is never closed or removed by this script, whatever its state. Standing, a lead by name (configured lane, ownership
  # lead, lane-shaped name) and a KEEP OPEN note all hold it
  if [ "$(jq -r .keepopen <<<"$j")" = true ]; then blk standing "KEEP OPEN is written on this lane (its comment or ledger note); never closed or removed here"; return; fi
  dname="$(jq -r '.dname | if type == "string" then . else "" end' <<<"$j")"
  if cm_lane_shaped "$name" || { [ -n "$wid" ] && cm_lane_shaped "$wid"; } || { [ -n "$dname" ] && cm_lane_shaped "$dname"; }; then blk standing "the name marks a lead (configured lane, ownership lead or lane-shaped); never closed or removed here (hard rule 27)"; return; fi
  [ -n "$wid" ] && [ "$standing" != false ] && { blk standing "ledger standing is $standing, never reaped (hard rule 27)"; return; }
  kind="$(worktree_kind "$host" "$path")"; rpath="${kind#* }"
  case "${kind%% *}" in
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
    # "none" is proof of no owner only when every host's discovery was whole (a lead's comment on an unread host could claim this lane);
    # an empty value means ownership was not computed at all
    [ "${NOPATH_ROWS:-0}" = 0 ] || { blk no-ledger-row "a live ledger row has no path, worktree or worktreePath, so it cannot be told apart from this lane; nothing is adopted"; return; }
    [ ! -s "$TMP/badhosts.txt" ] || { blk no-ledger-row "ownership cannot be proven: a host's discovery was incomplete or a host did not answer; nothing is adopted"; return; }
    case "$own" in none) ;; *) blk not-single-task "the lane is claimed ($own); only an unowned lane of a known kind is adopted, its owner adopts the rest"; return ;; esac
    [ "$(jq -r .anyrow <<<"$j")" = 0 ] || { blk no-ledger-row "the ledger holds a row for this path (any state, any name of this machine); reconcile it, nothing is adopted over it"; return; }
    [ "$(jq -r .nd <<<"$j")" = 1 ] || { blk no-ledger-row "adoption needs exactly one fresh discovery row for the lane, found $(jq -r .nd <<<"$j")"; return; }
    [ "$(jq -r .parent <<<"$j")" = "" ] || { blk no-ledger-row "the lane's parent is not known to be none ($(jq -r .parent <<<"$j")): its lead adopts it from its cm:child line"; return; }
    [ "$(jq -r .epictag <<<"$j")" = false ] || { blk no-ledger-row "the lane's comment names an epic: adopt it by hand with the epic id"; return; }
    newid="w-$name"   # wid stays empty until the row is really this lane's: a blocker is never written onto another lane's row
    # the real path on the lane's host: a symlink must not hide a ledger row (any state) of the same folder
    if jq -e --arg p "$path" --arg rp "$rpath" '[ (.workers // {})[] | select(type == "object") | (.path // .worktree // .worktreePath // "") | sub("/+$"; "") ] | any(. == ($p | sub("/+$"; "")) or . == ($rp | sub("/+$"; "")))' "$LEDGER" >/dev/null 2>&1; then
      blk no-ledger-row "the ledger holds a row for this lane's real folder ($rpath); nothing is adopted over it"; return
    fi
    if jq -e --arg id "$newid" '.workers | has($id)' "$LEDGER" >/dev/null 2>&1; then
      blk no-ledger-row "the ledger already has a row named $newid (another path); it is never overwritten, adopt this lane by hand"; return
    fi
    if [ "$APPLY" = 1 ]; then
      # the checks are made again inside the locked write: no live row without a path, no row with this id, none for the folder under either path
      cm_ledger_write "$CM_JQ_STATE_DEFS $NOPATH_DEF"'if nopath_rows > 0 then error("a live row has no path") elif (.workers | has($id)) or ([ .workers[] | select(type == "object") | (.path // .worktree // .worktreePath // "") | sub("/+$"; "") ] | any(. == ($p | sub("/+$"; "")) or . == ($rp | sub("/+$"; "")))) then error("worker id or folder taken") else .workers[$id] = {host: $h, path: $p, standing: false, adopted: true, state: "done", agent: null, beadsEpic: null, lane: null, adoptedAt: $t, updatedAt: $t} end' \
        --arg id "$newid" --arg h "$host" --arg p "$path" --arg rp "$rpath" --arg t "$(iso "$(now)")" >/dev/null 2>&1 \
        || { blk no-ledger-row "the ledger write that adopts this lane failed (nothing was overwritten)"; return; }
      wid="$newid"; row "ADOPTED $name $host as $wid, standing false"
    else row "WOULD-ADOPT $name $host as $newid, standing false; the teardown dry run follows once it has a ledger row"; return; fi
  fi

  # the teardown dry run decides; every refusal is read, none is overridden
  for _ in 1 2 3 4; do
    t0=$SECONDS; out="$(td "$(left)" "$host" "$path" ${flags[@]+"${flags[@]}"})"; rc=$?; el=$((SECONDS - t0))
    if [ "$rc" = 124 ] && dl_out; then row "DEFERRED $name $host the ${BUDGET}s deadline ran out during the teardown dry run; next run"; return; fi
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
    # Plugly not answering: nothing is stopped or closed here (stopping a lane by pid is a separate change); the folder stays
    if [ -n "$down" ]; then blk session-busy "Plugly does not answer on $host, so the lane's session cannot be read or closed; the folder is kept"; return; fi
    if [ -z "$sess" ]; then
      if printf '%s\n' "$reason" | grep -q 'ignored files would be deleted' && ! printf ' %s ' "${flags[*]-}" | grep -q -- ' --salvage '; then flags+=(--salvage); continue; fi
      blk teardown "the teardown dry run refused with no reason it could name"; return
    fi
    [ "$closed" = 0 ] || { blk session-busy "a session is still open after it was closed"; return; }
    [ "$(left)" -gt 0 ] || { row "DEFERRED $name $host the ${BUDGET}s deadline is used up before the session close; next run"; return; }
    # the handle teardown refused on is the only one that may be closed: no handle named (a bare "live agent" refusal) means Plugly says working
    told="$(printf '%s\n' "$sess" | sed -n "s/.*terminal \([^ ]*\) runs agent.*/\1/p" | sort -u)"
    if printf '%s\n' "$sess" | grep -q 'live agent in worktree'; then blk session-busy "Plugly says a live agent is working in this lane (working, waiting, permission or blocked); not closed"; return; fi
    [ "$(printf '%s\n' "$told" | grep -c .)" = 1 ] || { blk session-busy "teardown did not name exactly one terminal to close; read the lane by hand"; return; }
    handles="$(agent_terms "$host" "$path")" || { blk session-busy "the lane's terminals could not be read, so nothing is closed"; return; }
    [ -n "$handles" ] || { blk session-busy "teardown sees a live agent but no agent terminal is listed; read its pane"; return; }
    [ "$(printf '%s\n' "$handles" | grep -c .)" = 1 ] || { blk session-busy "$(printf '%s\n' "$handles" | grep -c .) agent terminals in this lane; only one is ever closed, read them by hand"; return; }
    busy="$(printf '%s\n' "$handles" | awk -F '\t' '$2 != "idle"' | head -1)"
    [ -z "$busy" ] || { blk session-busy "the session is not idle at an empty prompt with no background task or question (quiet ${QUIET_S}s); not closed"; return; }
    [ "$(printf '%s\n' "$handles" | cut -f1)" = "$told" ] || { blk session-busy "the open terminal ($(printf '%s\n' "$handles" | cut -f1)) is not the one teardown refused on ($told); not closed"; return; }
    lane_status_ok "$host" "$path"; case $? in 0) ;; 1) blk session-busy "what Plugly says of the lane could not be read; not closed"; return ;; *) blk session-busy "Plugly says the lane is working, waiting, permission or blocked; not closed"; return ;; esac
    if [ "$APPLY" != 1 ]; then row "WOULD-CLOSE-SESSION $name $host $(printf '%s\n' "$handles" | cut -f1) with its saved tab, then re-check"; return; fi
    lc="$(live_comment_ok "$host" "$path")"; need=$?
    case "$need" in 0) ;; 1) blk other "the lane comment could not be re-read right before the close; not closed"; return ;; *) row "WAIT $name $host the lane comment now says $lc; not closed"; return ;; esac
    lh="$(ledger_hold "$host" "$path" "$wid")"; need=$?
    case "$need" in 0) ;; 1) blk other "the ledger row could not be re-read right before the close; not closed"; return ;; *) blk standing "$lh (read right before the close); not closed"; return ;; esac
    # one more look right before the close: the same single terminal, still idle, and Plugly still says not working
    handles="$(agent_terms "$host" "$path")" || { blk session-busy "the lane's terminals could not be read right before the close; not closed"; return; }
    [ "$(printf '%s\n' "$handles" | cut -f1)" = "$told" ] && [ "$(printf '%s\n' "$handles" | cut -f2)" = idle ] || { blk session-busy "the terminal changed or is no longer idle right before the close; not closed"; return; }
    lane_status_ok "$host" "$path" || { blk session-busy "Plugly no longer says the lane is quiet; not closed"; return; }
    h="$told"
    [ "$(left)" -ge "$CLOSE_T" ] || { row "DEFERRED $name $host only $(left)s of the ${BUDGET}s deadline left before the close, less than the ${CLOSE_T}s a close may take; no terminal is closed, next run"; return; }
    ACTING=1
    CLI_T="$CLOSE_T" cli "$host" terminal close --terminal "$h" --tab >/dev/null || { blk session-busy "terminal close $h --tab was not accepted"; return; }
    row "CLOSED-SESSION $name $host $h with its saved tab"; closed=1; ACTING=0; mark_asleep "$wid"
    if [ "$slow" = 1 ]; then row "WAIT $name $host slow host (${el}s): session closed, folder kept for a later run"; return; fi
    continue
  done
  [ "$rc" = 0 ] || { blk other "the teardown dry run kept refusing"; return; }
  # only a verified MERGED PR is removable: the dry run says so itself
  printf '%s\n' "$out" | grep -Eq '^[[:space:]]+pr[[:space:]]+#[0-9]+ MERGED' || { blk teardown "the teardown dry run does not report a merged PR; not removed"; return; }
  if [ "$slow" = 1 ]; then row "WAIT $name $host slow host (${el}s): checks pass, folder kept for a later run"; return; fi
  want="$(printf '%s\n' "$out" | grep -E '^[[:space:]]+(repo|path|pr)[[:space:]]' | sed 's/[[:space:]]\+/ /g' | sort)"
  # the dry run must name a repo, a path and a merged PR: an empty one is a refusal before anything is applied
  printf '%s\n' "$want" | grep -Eq '^ repo [^ ]' && printf '%s\n' "$want" | grep -Eq '^ path [^ ]' || { blk teardown "the teardown dry run names no repo or no path; not removed"; return; }
  head0="$(hrun "$host" 'cd -- "$1" 2>/dev/null && git rev-parse HEAD' "$path" 2>/dev/null)"
  [ -n "$head0" ] || { blk other "HEAD of the lane could not be read; not removed"; return; }
  if [ "$APPLY" != 1 ]; then row "WOULD-REAP $name $host merged, teardown dry run clean${flags[*]:+ ($(printf '%s ' "${flags[@]}"))}"; return; fi
  n1=$(( el * 3 > 30 ? el * 3 : 30 )); [ "$n1" -ge "$APPLY_MIN_S" ] || n1="$APPLY_MIN_S"
  [ "$(left)" -ge "$n1" ] || { row "DEFERRED $name $host only $(left)s of the ${BUDGET}s deadline left, not enough to finish a removal (needs ${n1}s)"; return; }
  lc="$(live_comment_ok "$host" "$path")"; need=$?
  case "$need" in 0) ;; 1) blk other "the lane comment could not be re-read right before the removal; not removed"; return ;; *) row "WAIT $name $host the lane comment now says $lc; not removed"; return ;; esac
  lh="$(ledger_hold "$host" "$path" "$wid")"; need=$?
  case "$need" in 0) ;; 1) blk other "the ledger row could not be re-read right before the removal; not removed"; return ;; *) blk standing "$lh (read right before the removal); not removed"; return ;; esac
  # the same repo, PR, path and HEAD as the dry run that decided: read them again right before the removal
  out2="$(td "$(left)" "$host" "$path" ${flags[@]+"${flags[@]}"})"; rc=$?
  [ "$rc" = 0 ] || { blk other "the teardown re-check right before the removal did not pass (exit $rc); not removed"; return; }
  seen1="$(printf '%s\n' "$out2" | grep -E '^[[:space:]]+(repo|path|pr)[[:space:]]' | sed 's/[[:space:]]\+/ /g' | sort)"
  head1="$(hrun "$host" 'cd -- "$1" 2>/dev/null && git rev-parse HEAD' "$path" 2>/dev/null)"
  { [ "$seen1" = "$want" ] && [ "$head1" = "$head0" ] && printf '%s\n' "$out2" | grep -Eq '^[[:space:]]+pr[[:space:]]+#[0-9]+ MERGED'; } || { blk other "the repo, PR, path or HEAD changed between the dry run and the removal; not removed"; return; }
  [ "$(left)" -ge "$n1" ] || { row "DEFERRED $name $host only $(left)s of the ${BUDGET}s deadline left after the re-check, not enough to finish a removal (needs ${n1}s)"; return; }
  ACTING=1
  out="$(td "$(left)" "$host" "$path" ${flags[@]+"${flags[@]}"} --apply)"; rc=$?   # never longer than the time left in the deadline
  case "$rc" in
    0) row "REAPED $name $host removed through teardown.sh" ;;
    3) reason="$(printf '%s\n' "$out" | sed -n 's/^  - //p' | head -1)"; blk "$(category "$reason")" "$reason" ;;
    *) blk teardown "the removal step failed (exit $rc): $(printf '%s' "$out" | tail -1)" ;;
  esac
}

# a lead whose epic is closed: ONE row. The retire check refuses a lead only with the standing gate when every other gate is clean.
leads_of() { # <host> -> NDJSON of live standing workers with an epic on that host
  jq -c --argjson selfs "$SELFS" --argjson hmap "$HMAP" --arg h "$1" "$CANON $CM_JQ_STATE_DEFS"' (.workers // {}) | to_entries[] | select(.value | type == "object") | select((.value.state | cm_state_dead) | not)
    | select(.value.standing == true and (.value.state // "") != "asleep" and (.value.beadsEpic | type == "string") and .value.beadsEpic != "" and (.value.path | type == "string") and (.value.path | length > 0))
    | select((.value.host | canon) == $h) | {id: .key, path: .value.path, epic: .value.beadsEpic}' "$LEDGER"
}
lead() { # <host> <json>
  local host="$1" j="$2" id path epic out rc lines
  id="$(jq -r .id <<<"$j")"; path="$(jq -r .path <<<"$j")"; epic="$(jq -r .epic <<<"$j")"
  [ "$(left)" -gt 0 ] || { row "DEFERRED $id $host the ${BUDGET}s deadline is used up; next run"; return; }
  # a lead with a second copy of its session is left out (the duplicate report names it): never LEAD-DONE for it
  awk -F '\t' -v h="$host" -v p="${path%/}" -v n="${path##*/}" -v i="$id" '$1 == h && ($2 == p || $3 == n || $3 == i) { found = 1 } END { exit found ? 0 : 1 }' "$TMP/duplanes.tsv" && return 0
  # the same hold as a lane: an unread host is unknown, so no retire check runs there and no LEAD-DONE is said
  if grep -qxF -- "$host" "$TMP/unreadhosts.txt" 2>/dev/null; then row "BLOCKED $id $host other: the wake check could not read this host (UNREAD line); nothing is closed or removed there this run"; return 0; fi
  out="$(td "$(left)" "$host" "$path" --retire-check)"; rc=$?
  [ "$rc" != 124 ] || { row "DEFERRED $id $host the ${BUDGET}s deadline ran out during the retire check; next run"; return; }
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
host_list() { { jq -r '.chost' "$TMP/cands.ndjson" 2>/dev/null; jq -r --argjson selfs "$SELFS" --argjson hmap "$HMAP" "$CANON"' (.workers // {}) | to_entries[] | select(.value | type == "object") | select(.value.standing == true) | (.value.host | canon)' "$LEDGER" 2>/dev/null; } | sort -u; }
if [ "$VERDICTS" = 0 ]; then
  i=0; pids=()
  while IFS= read -r h; do
    [ -n "$h" ] || continue
    [ -z "$HOSTS_ONLY" ] || case "$HOSTS_ONLY" in *" $h "*) ;; *) continue ;; esac
    i=$((i + 1))
    ( while IFS= read -r c; do [ -n "$c" ] || continue; [ "$(jq -r .chost <<<"$c")" = "$h" ] && lane "$c"; done < "$TMP/cands.ndjson"
      while IFS= read -r c; do [ -n "$c" ] || continue; lead "$h" "$c"; done < <(leads_of "$h")
    ) > "$TMP/host-$i.out" 2>&1 &
    pids+=($!)
  done < <(host_list)
  for p in ${pids[@]+"${pids[@]}"}; do wait "$p"; done
  : > "$TMP/rows.txt"; for f in "$TMP"/host-*.out; do [ -e "$f" ] && cat "$f" >> "$TMP/rows.txt"; done

  # ---- duplicate sessions: a blocked row, nothing is stopped here ---------------------------------------------------------
  if [ -n "${HEALTH_BAD:-}" ]; then
    echo "auto-reap: the health document is not used ($HEALTH_BAD); duplicate sessions not checked" >> "$TMP/rows.txt"
  elif [ -r "$HEALTH" ] && jq -e '.sessions | type == "array"' "$HEALTH" >/dev/null 2>&1; then
    # the ONE normalized set the lanes were judged by (duplanes.tsv: host, path, name, list): a single dup row, rows of one session id
    # under two processes, flagged or not. One row per list, unless a lane row already says it
    while IFS=$'\t' read -r dh _ dn dl; do
      [ -n "$dn" ] || continue
      grep -qF "dup-tie: copies of one session ($dl);" "$TMP/rows.txt" 2>/dev/null || row "BLOCKED $dn $dh dup-tie: copies of one session ($dl); stopping a copy is not done here, the owner picks"
    done < "$TMP/duplanes.tsv" >> "$TMP/rows.txt"
  elif [ "$HEALTH_GIVEN" = 1 ]; then
    echo "auto-reap: CHECK INCOMPLETE: the health document $HEALTH could not be read; duplicate sessions not checked" >> "$TMP/rows.txt"
  fi

  # ---- repeated rows ---------------------------------------------------------------------------------------------------
  RC_REPEAT=0; : > "$TMP/keys.tsv"
  # the time AFTER the host workers ran: progress a lane wrote late in a long run is not "in the future" (NOW_S is the start of the run)
  REPEAT_NOW="$(now)"
  while IFS=$'\t' read -r k kind n h; do
    [ -n "$k" ] || continue
    ev=0
    case "$kind" in
      reap|adopt) grep -Eq "^(REAPED|ADOPTED|CLOSED-SESSION|STOPPED-PIDS|WAIT|DEFERRED|BLOCKED|WOULD-[A-Z-]+) $n $h " "$TMP/rows.txt" && ev=1 ;;
      nudge) jq -e --arg n "$n" --arg h "$h" --argjson selfs "$SELFS" --argjson hmap "$HMAP" --argjson since "$PREV_RAN" --argjson now "$REPEAT_NOW" "$CANON"'def fresh: type == "string" and ((sub("\\.[0-9]+Z$"; "Z") | try fromdateiso8601 catch 0) as $t | $t > $since and $t <= $now + 60);
        (.workers // {}) | to_entries | any(.[]; (.value | type) == "object" and (.value.host | canon) == ($h | canon) and (.key == $n or ((.value.path // "") | split("/") | last) == $n) and ((.value.statusAt // "") | fresh))' "$LEDGER" >/dev/null 2>&1 && ev=1 ;;
      spawn) jq -e --arg n "$n" --argjson since "$PREV_RAN" --argjson now "$REPEAT_NOW" 'def fresh: type == "string" and ((sub("\\.[0-9]+Z$"; "Z") | try fromdateiso8601 catch 0) as $t | $t > $since and $t <= $now + 60);
        ((.queue.items // []) | any(.[]; .id == $n and ((.statusAt // "") | fresh)))
        or (. as $r | ($n | startswith("lanes.") and endswith(".queue")) and (($n | ltrimstr("lanes.") | rtrimstr(".queue")) as $ln | ($r.lanes[$ln].statusAt // "") | fresh))' "$LEDGER" >/dev/null 2>&1 && ev=1 ;;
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
jq -r --argjson selfs "$SELFS" --argjson hmap "$HMAP" --argjson last "$LAST" --slurpfile idle "$TMP/idle.json" --rawfile sw "$TMP/sweep.txt" --rawfile uh "$TMP/unreadhosts.txt" "$CANON"'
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
     elif (($uh | split("\n")) | index($h)) != null then "keep: the wake check could not read this host"
     elif $lb != null then "keep: \($lb)"
     elif ($i.pr.state // "") != "MERGED" then "keep: no merged PR (only a merged lane is removed)"
     else "reap now" end) as $v
  | "\($h)\t\($n)\tidle \($i.idleMinutes | dur) · \($v)"' "$CLS" </dev/null || { echo "auto-reap: CHECK INCOMPLETE: the verdicts could not be computed"; exit 3; }
exit 0

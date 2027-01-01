#!/usr/bin/env bash
# lane-sweep.sh: the lane sweep every tick (owner rule, 15 Dec 2026, tick step 9a, SKILL.md): "do not ignore idle lanes on each tick".
# READ-ONLY. It reads files, plus the output of scripts/lane-wake-check.sh (which reads the fleet CLI, no ssh); it never sends, spawns,
# resumes or tears down anything, and it never writes the ledger. It says what the tick must do; the tick does it.
#
#   scripts/lane-sweep.sh [--classify F] [--discover F] [--ledger F] [--wake F]
#     --classify  classify.sh JSON, default $CM_HOME/last-classify.json (items[]: host, name, path, class, ownerSource, pr)
#     --discover  discover.sh JSON, default $CM_HOME/last-discover.json (worktrees[]: host, path, comment)
#     --ledger    the ledger, default $CM_LEDGER or $CM_HOME/ledger.json (workers, queue.items, lanes.<lane>.queue)
#     --wake      a saved lane-wake-check.sh output; without it the script runs lane-wake-check.sh --ledger <ledger> itself
#
# Output, one line each, in this order:
#   IDLE <lane> <host> <why> <outcome> <reason>   every idle lane, exactly ONE outcome (never "ignored"). Precedence: keep, ask, then
#       a done lane (reap or adopt, or nudge while its PR is still open), then nudge, then the class default:
#       nudge  it holds queued work, an open PR, or lane-wake-check says it is quiet with work waiting (IDLE-WITH-WORK, NO-AGENT,
#              QUIET-UNKNOWN): send the nudge or resume it
#       reap   single-task, its PR merged or closed (done-merged, done-selfreported), it has a live ledger row: teardown.sh dry run, then
#              --apply only on a clean plan
#       adopt  as reap, but it has NO live ledger row: adopt it into the ledger first, then the teardown dry run
#       keep   a standing lane with nothing queued, cm:keep, a parked or blocked-on-owner ledger row, or cm:waiting-owner, or the concertmaster itself
#       ask    only the owner can clear it: an open cm:ask, cm:blocked or cm:needs, a standing-dead lane, a git-only or untracked
#              checkout, or a lane that is idle with no PR and nothing queued (there is nothing to nudge)
#     <why> is the classify class, or the lane-wake-check flag for a lane classify calls running. The idle classes are idle,
#     standing-idle, done-merged, done-selfreported, standing-dead, orphan-git-only and untracked-lane. A lane-wake-check flag with
#     no classify row at all still prints an IDLE row (nudge): it is never dropped.
#     A ledger host that names this machine (its `hostname -s`, or a ledger hosts.<name>.hostname equal to it) is the same host as `local` on both sides of every match.
#   SPAWN <id> <lane> <state> <priority> <issue> <action>   every queue.items entry queued or granted, and one row per lane whose
#       lanes.<lane>.queue holds entries: granted = hand it to its lane now; queued = wait for a slot (scripts/queue.sh grant)
#   NEEDS <lane> <host> <marker>   a lane that is NOT idle and whose comment holds cm:ask, cm:blocked, cm:needs, or cm:waiting-owner: answer it, relay it or make it a Blocked on you row. The comment text is never printed.
#   UNREAD <what>   an input that could not be read
#   lane-sweep: <n> idle (nudge a, reap b, adopt c, keep d, ask e), <s> spawn, <m> needs[ CHECK INCOMPLETE: <why>; ...]
# A host lane-wake-check.sh could not read (or whose run ended with exit 3), a classify, discover or
# ledger file that is missing or malformed, or a wake check that failed is CHECK INCOMPLETE: that part is unknown, never clean, and
# nothing is reported as "no idle lanes". Open beads, follow-ups and an unchanged work line are not read here (the drive ladder,
# scripts/stall.sh, is tick step 7b).
# Exit: 0 complete; 3 CHECK INCOMPLETE; 2 usage. Text is printable ASCII only and holds fixed phrases plus lane names, ids and numbers.
set -uo pipefail
umask 077   # owner-only files, folders and temp files: they must stay readable by this script under any umask (#403); it starts no long-lived child
HERE="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=SCRIPTDIR/lib.sh
. "$HERE/lib.sh"
CLS="$CM_HOME/last-classify.json"; DISC="$CM_HOME/last-discover.json"; LEDGER="${CM_LEDGER:-$CM_HOME/ledger.json}"; WAKE=""
while [ $# -gt 0 ]; do
  case "$1" in
    --classify|--discover|--ledger|--wake)
      [ $# -ge 2 ] && [ -n "$2" ] || { cm_warn "lane-sweep.sh: $1 needs a path"; exit 2; }
      case "$1" in --classify) CLS="$2" ;; --discover) DISC="$2" ;; --ledger) LEDGER="$2" ;; --wake) WAKE="$2" ;; esac
      shift 2 ;;
    -h|--help) awk 'NR > 1 { if (!/^#/) exit; sub(/^# ?/, ""); print }' "$0"; exit 0 ;;
    *) cm_warn "lane-sweep.sh: unknown arg: $1"; exit 2 ;;
  esac
done
command -v jq >/dev/null 2>&1 || { cm_warn "lane-sweep.sh: jq is needed"; exit 2; }
TMP="$(mktemp -d "${TMPDIR:-/tmp}/cm-lane-sweep.XXXXXX")" || { cm_warn "lane-sweep.sh: cannot create a temp dir"; exit 2; }
trap 'rm -rf -- "${TMP:?}"' EXIT

INC=()   # what could not be read
OK_LEDGER=0
# one JSON object per input file, else {} and a CHECK INCOMPLETE reason
load() { # <label> <path> <jq type test> <out>; returns 0 when read
  if [ -r "$2" ] && jq -e -s "length == 1 and (.[0] | $3)" "$2" >/dev/null 2>&1; then cp -- "$2" "$4"; return 0
  else printf '{}\n' > "$4"; INC+=("$1 unreadable"); printf 'UNREAD %s\n' "$1"; return 1; fi
}
load classify "$CLS" 'type == "object" and (.items | type == "array")' "$TMP/c.json"
load discover "$DISC" 'type == "object" and (.worktrees | type == "array")' "$TMP/d.json"
load ledger "$LEDGER" 'type == "object"' "$TMP/l.json" && OK_LEDGER=1

# the wake check: a saved output, or run it. A failed run is unknown, never "nothing flagged".
: > "$TMP/wake.txt"
if [ -n "$WAKE" ]; then
  if [ -r "$WAKE" ]; then cp -- "$WAKE" "$TMP/wake.txt"; else INC+=("wake output unreadable"); printf 'UNREAD wake output\n'; fi
elif [ -x "$HERE/lane-wake-check.sh" ] && [ "$OK_LEDGER" = 1 ]; then
  "$HERE/lane-wake-check.sh" --ledger "$LEDGER" > "$TMP/wake.txt" 2>/dev/null; wrc=$?
  case "$wrc" in 0|1) ;; 3) INC+=("lane-wake-check.sh could not read every host (exit 3)") ;; *) INC+=("lane-wake-check.sh failed (exit $wrc)"); printf 'UNREAD lane-wake-check.sh exit %s\n' "$wrc" ;; esac
else
  INC+=("lane-wake-check.sh not run (no readable ledger)"); printf 'UNREAD lane-wake-check.sh not run\n'
fi
# a host the wake check could not read: those lanes were not judged
while LC_ALL=C IFS= read -r line || [ -n "$line" ]; do
  case "$line" in
    UNREAD*) INC+=("wake check: $(printf '%s' "$line" | LC_ALL=C tr -c ' -~' '?' | cut -c1-100)") ;;
  esac
done < "$TMP/wake.txt"

# the names under which this machine appears: its short hostname, and every ledger hosts.<name> whose hostname is that machine
ME="$(hostname -s 2>/dev/null || hostname 2>/dev/null || true)"; ME="$(printf '%s' "${ME%%.*}" | tr 'A-Z' 'a-z')"
SELFS="$(jq -c --arg me "$ME" '[ (if $me == "" then empty else $me end) ] + [ (.hosts // {} | if type == "object" then to_entries[] else empty end)
    | select($me != "" and (.value | type) == "object" and ((.value.hostname // "") | type == "string") and ((.value.hostname | ascii_downcase | split(".")[0]) == $me)) | .key | ascii_downcase ]
    | map(select(. != "" and . != "local")) | unique' "$TMP/l.json" 2>/dev/null)" || SELFS='[]'
[ -n "$SELFS" ] || SELFS='[]'
HOSTDEFS='def cm_host_val: if . == null then "local" elif type == "string" and test("\\S") and (test("[[:cntrl:]]") | not) and (. == (sub("^\\s+"; "") | sub("\\s+$"; ""))) then . else "?unknown-host" end;
def cm_host_self($selfs): . == "local" or (type == "string" and (ascii_downcase | IN($selfs[])));'
INCJ="$(printf '%s\n' "${INC[@]+"${INC[@]}"}" | jq -R -s -c 'split("\n") | map(select(length > 0))')"
# shellcheck disable=SC2016  # jq program
PROG='include "comment-segs";'"$HOSTDEFS $CM_JQ_STATE_DEFS"'
  def S: if type == "string" then . else "" end;
  def safe: (if type == "string" then . elif type == "number" then tostring else "" end) | gsub("[^ -~]"; "?") | .[0:60];
  def lc: S | ascii_downcase;
  def npath: S | sub("/+$"; "");
  def seg($re): any(.[]; test($re));
  def canon: cm_host_val | if cm_host_self($selfs) then "local" else . end;
  ($c[0] // {}) as $C | ($d[0] // {}) as $D | ($l[0] // {}) as $L
  | ($L.workers // {} | if type == "object" then . else {} end) as $W
  # the ledger queue: items queued or granted, and lanes.<lane>.queue entries (the same definition stall.sh and lane-wake-check.sh use)
  | ([ ($L.queue.items // [])[]? | select(type == "object" and ((.state // "") | IN("queued", "granted"))) ]) as $qi
  | ([ ($L.lanes // {} | if type == "object" then to_entries[] else empty end)
       | select((.value.queue // [] | if type == "array" then length else 0 end) > 0) | {lane: .key, n: (.value.queue | length)} ]) as $ql
  | ([ $qi[] | (.lane | lc) ] + [ $ql[] | .lane | lc ]) as $queued
  # worktree comments, by (canonical) host and path
  | ([ ($D.worktrees // [])[]? | select(type == "object") | {key: ((.host | canon) + "\u0000" + (.path | npath)), value: (.comment | S)} ] | from_entries) as $cm
  # the wake check lines: one flag per lane id on a host
  | ([ $w | split("\n")[] | select(test("^(IDLE-WITH-WORK|NO-AGENT|QUIET-UNKNOWN) [^ ]+ [^ ]+")) | split(" ") | {flag: .[0], lane: (.[1] | lc), host: (.[2] | canon)} ] | to_entries) as $wke
  | def worker($i): [ $W | to_entries[] | select(.value | type == "object")
                      | select((.value.state | cm_state_dead) | not)
                      | select((.value.host | canon) == ($i.host | canon))
                      | select(((.value.path // .value.worktree // .value.worktreePath // "") | npath) == ($i.path | npath) and ($i.path | npath) != "") ] | first;
  [ $C.items[]? | select(type == "object")
    | . as $i
    | (($i.name | S) | if . == "" then (($i.path | npath | split("/") | last) // "") else . end | if . == "" then "?" else . end) as $n
    | ($i.class | S) as $cl
    | ($i.host | canon) as $h
    | ($cm[($h + "\u0000" + ($i.path | npath))] // "" | comment_segs) as $sg
    | worker($i) as $wr
    | ($wr.value.state // "" | S | lc) as $st
    | ([ $wke[] | select(.value.host == $h and (.value.lane == ($n | lc) or (($wr.key // "") != "" and .value.lane == (($wr.key // "") | lc)))) | .key ] | first) as $fi
    | {i: $i, n: $n, cl: $cl, h: $h, sg: $sg, wr: $wr, st: $st, fi: $fi} ] as $items
  | ([ $items[] | .fi | select(. != null) ]) as $used
  | [ $items[]
    | . as $x | $x.i as $i | $x.n as $n | $x.cl as $cl | $x.h as $h | $x.sg as $sg | $x.wr as $wr | $x.st as $st
    | (if $x.fi == null then null else $wke[$x.fi].value.flag end) as $flag
    | (($cl | IN("standing-idle", "standing-dead")) or ($wr.value.standing == true)) as $standing
    | ($cl | IN("idle", "standing-idle", "done-merged", "done-selfreported", "standing-dead", "orphan-git-only", "untracked-lane")) as $idleclass
    | ($cl | IN("main-checkout", "other-project", "host-offline", "unknown-git", "standing-asleep", "standing-unknown-state")) as $outofscope
    | select(($idleclass or ($flag != null)) and ($outofscope | not))
    | ((($queued | index($n | lc)) != null) or (($wr.key // "") != "" and ($queued | index(($wr.key) | lc)) != null)) as $hasq
    | (($i.pr.state // "" | S) == "OPEN") as $openpr
    | ($cl | IN("done-merged", "done-selfreported")) as $doneclass
    | (if ($i.ownerSource // "") == "self" then "the concertmaster itself"
       elif ($sg | seg("^cm:keep(\\s|:|$)")) then "cm:keep"
       elif ($st | IN("parked", "blocked-on-owner")) then "ledger state \($st)"
       elif ($sg | seg("^cm:waiting-owner(\\s|:|$)")) then "owner-held (cm:waiting)"
       else null end) as $keepwhy
    | ( if $keepwhy != null then {o: "keep", r: $keepwhy}
        elif ($sg | seg("^cm:(ask|blocked|needs)(\\s|:|$)")) then {o: "ask", r: "an open cm:ask, cm:blocked or cm:needs: only the owner can clear it"}
        elif $openpr and $doneclass then {o: "nudge", r: "classed done but its PR is still open: ask it to finish or close the PR"}
        elif $doneclass or ((($i.pr.state // "" | S) | IN("MERGED", "CLOSED")) and ($standing | not)) then
          (if $wr == null then {o: "adopt", r: "single-task, PR done, no live ledger row: adopt it first, then the teardown dry run"}
           else {o: "reap", r: "single-task, PR done: teardown dry run, then --apply on a clean plan"} end)
        elif ($cl | IN("orphan-git-only", "untracked-lane")) then {o: "ask", r: "a git checkout Orca does not track: adopt it or tear it down by hand"}
        elif $flag != null then {o: "nudge", r: "lane-wake-check \($flag): quiet with work waiting, nudge or resume it"}
        elif $hasq then {o: "nudge", r: "work is queued for it"}
        elif $openpr then {o: "nudge", r: "it has an open PR"}
        elif $cl == "standing-dead" then {o: "ask", r: "a standing lane with no agent and nothing queued: resume it only for new work or ask the owner"}
        elif $standing then {o: "keep", r: "standing lane, nothing queued"}
        else {o: "ask", r: "idle, no open PR, nothing queued: nothing to nudge, ask the owner or reap it if it is done"} end ) as $v
    | {n: $n, host: $h, why: (if $idleclass then $cl else ($flag // $cl) end), o: $v.o, r: $v.r, key: ($h + "/" + $n)} ] as $idle0
  # a wake flag no classify row claimed is still a lane that needs a nudge: never dropped
  | ([ $wke[] | select(.key as $k | ($used | index($k)) == null)
       | {n: .value.lane, host: .value.host, why: .value.flag, o: "nudge", r: "lane-wake-check \(.value.flag), and no classify row for it: nudge or resume it", key: (.value.host + "/" + .value.lane)} ]) as $orph
  | ($idle0 + $orph) as $idle
  | ($idle | map(.key)) as $idlekeys
  | [ $items[] | . as $x | $x.i as $i | $x.n as $n | $x.cl as $cl
      | select(($cl | IN("idle", "standing-idle", "done-merged", "done-selfreported", "standing-dead", "orphan-git-only", "untracked-lane", "main-checkout", "other-project", "host-offline", "unknown-git", "standing-asleep", "standing-unknown-state")) | not)
      | select((($i.ownerSource // "") == "self") | not)
      | select(($idlekeys | index($x.h + "/" + $n)) == null)
      | ([ $x.sg[] | capture("^(?<m>cm:(ask|blocked|needs|waiting-owner))(\\s|:|$)").m ] | first) as $m
      | select($m != null) | {n: $n, host: $x.h, m: $m} ] as $needs
  | ( ($idle | sort_by(.host, .n)[] | "IDLE \(.n | safe) \(.host | safe) \(.why | safe) \(.o) \(.r)"),
      ($qi | sort_by([(if (.priority | S) == "P0" then 0 elif (.priority | S) == "urgent" then 1 else 2 end), (.addedAt | S)])[] | "SPAWN \((.id // "?") | safe) \((.lane // "?") | safe) \(.state) \((.priority // "normal") | safe) issue=\((.issue // "?") | safe) \(if .state == "granted" then "hand it to its lane now" else "wait for a slot (queue.sh grant)" end)"),
      ($ql[] | "SPAWN lanes.\(.lane | safe).queue \(.lane | safe) entries=\(.n) hand them to the lane"),
      ($needs | sort_by(.host, .n)[] | "NEEDS \(.n | safe) \(.host | safe) \(.m)"),
      ( "lane-sweep: \($idle | length) idle (nudge \([ $idle[] | select(.o == "nudge") ] | length), reap \([ $idle[] | select(.o == "reap") ] | length), adopt \([ $idle[] | select(.o == "adopt") ] | length), keep \([ $idle[] | select(.o == "keep") ] | length), ask \([ $idle[] | select(.o == "ask") ] | length)), \(($qi | length) + ($ql | length)) spawn, \($needs | length) needs"
        + (if ($inc | length) > 0 then " CHECK INCOMPLETE: " + ($inc | map(safe) | join("; ")) else "" end) ) )'
jq -r -L "$HERE" --argjson selfs "$SELFS" --slurpfile c "$TMP/c.json" --slurpfile d "$TMP/d.json" --slurpfile l "$TMP/l.json" \
   --rawfile w "$TMP/wake.txt" --argjson inc "$INCJ" "$PROG" <<< 'null' \
  || { printf 'lane-sweep: CHECK INCOMPLETE: the sweep could not be computed\n'; exit 3; }
[ "${#INC[@]}" -eq 0 ] || exit 3
exit 0

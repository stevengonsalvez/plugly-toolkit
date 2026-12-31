#!/usr/bin/env bash
# asks.sh: every open blocker and ask in every lane's Plugly worktree comment, on every host.
#
#   scripts/asks.sh                 # table: HOST WORKTREE TAG TEXT AGE, then unreachable hosts and a count
#   scripts/asks.sh --json          # the same as one JSON document
#   scripts/asks.sh --peek          # read only: do not update $CM_HOME/asks-seen.json
#
# Tags found: cm:ask, cm:blocked, cm:waiting-owner. Why EVERY line is read: a scan that read only
# lines STARTING with cm:ask missed cm:blocked, which lanes report
# often on line 2 of a multi-line comment or after a " | " on line 1, so blockers sat unseen
# for hours. So: EVERY comment line is read, a literal \n counts as a newline, and every line is
# also split on " | ". A tag must start its segment (a tag quoted mid-sentence is not a blocker).
#
# Hosts: `plugly host list --json`, then per host `plugly worktree list --json --repo name:<plugly_repo>
# --limit 500` (with `--environment <host>` unless the host kind is local), each call bounded by
# CM_HOST_TIMEOUT (default 30s). A host that errors, times out or answers something that is not a
# worktree list is SKIPPED and listed, never read as "no blockers". The worktrees in
# worktrees.never_touch are not read.
#
# Age: $CM_HOME/asks-seen.json remembers each item (host, worktree, tag, text) with the time it was
# first seen and how many consecutive runs saw it. runs >= 2 is "older than 1 tick" (AGE shows
# "older-than-1-tick <minutes>m"); a first sighting is "new". An item that disappears is forgotten,
# except on an unreachable or truncated host, whose unseen items are kept as they were (absence there proves nothing); when the
# host list itself fails, the items of every host not read this run are kept the same way.
# Run it once per tick: two runs in one tick would age everything early. Under the tick runner (CM_TICK_OUT is the run
# directory) the new ages are written to $CM_TICK_OUT/asks-seen.json, not to $CM_HOME/asks-seen.json, and the runner moves
# them in with `asks.sh --commit <run dir>` only after it has published the run. A run that never publishes (interrupted,
# killed) ages nothing, so the tick that is run again ages each ask once; a step retried inside one run reads the same
# published state and writes the same result. Outside the runner (no CM_TICK_OUT) the file is written at once, as before.
#   scripts/asks.sh --commit DIR    # move DIR/asks-seen.json into place by rename, then mark it done (the runner does this
#                                   # after it publishes the run, and at the start of the next tick for a run it was killed in)
# A run directory counts as live only while it has an `rc` file whose last line is not DONE. A non-peek run by hand (no live
# run) takes $CM_HOME/tick.lock for its whole run, after committing any ages a killed runner left staged; while a tick holds the
# lock it is refused at once (exit 4): the tick's commit would overwrite what it wrote. Use --peek to look.
#
# Exit: 0 when it ran (unreachable hosts are listed, not an error); 1 the result could not be built or a temp dir not made, in a live
# run the destination could not be saved (nothing staged, the result is still printed), and
# with --commit a staged file that could not be applied (the destination is a directory or cannot be written, the staged file cannot
# be read, or the rename to .done failed): the staged file stays and the next tick tries again; 2 usage or unknown CLI;
# 3 a hand run could not apply the ages a killed runner left staged (nothing is written); 4 a tick holds the tick lock (or the lock
# file cannot be opened): the hand run is refused at once, --peek is always allowed.
# Staging (a live run): the new ages go to $CM_TICK_OUT/asks-seen.json and the destination this run resolved (CM_ASKS_SEEN or
# $CM_HOME/asks-seen.json) to $CM_TICK_OUT/asks-seen.dest; --commit writes to that saved destination. One run has one destination: a second step with another CM_ASKS_SEEN stages nothing, warns and exits 1. A staged file must be exactly
# one JSON object; any other content is moved to asks-seen.json.bad (exit 0). A hand run closes fd 8 for the CLI children and kills
# a CLI that ignores TERM CM_ASKS_KILL_S (default 30) seconds after the timeout. --peek inside a live run reads this run's staged ages.
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=SCRIPTDIR/lib.sh
. "$HERE/lib.sh"
# commit_run DIR: move DIR/asks-seen.json into asks-seen.json by rename and mark it done. 0 = done or nothing staged; 1 = could not
# write (the staged file stays for the next tick). A staged file that is not a JSON object is renamed to asks-seen.json.bad with a
# warning and counts as done: one damaged file must not stop every later tick.
commit_run() {
  local d="$1" seen="${CM_ASKS_SEEN:-$CM_HOME/asks-seen.json}"
  [ -s "$d/asks-seen.json" ] || return 0
  # The destination is the one the staging run resolved (saved next to the staged ages), not whatever this process has in its
  # environment: a step that ran with its own CM_ASKS_SEEN must be committed to that file, by the runner and by a hand run alike.
  if [ -s "$d/asks-seen.dest" ]; then seen="$(cat -- "$d/asks-seen.dest")"; fi
  # a directory (or a symlink to one) as destination: mv would move the file INTO it and report success. Refuse before any copy.
  if [ -d "$seen" ]; then cm_warn "asks.sh: $seen is a directory: ages not saved, file kept"; return 1; fi
  # The staged file is read ONCE: copied to a temp file next to asks-seen.json, that copy is checked (through stdin, never a shell
  # variable: bash drops NUL bytes there), and that same copy is renamed into place, so what is checked is what is published. A
  # failed copy (unreadable staged file, state directory not writable) keeps the staged file for the next tick; a copy that is read
  # and is not a JSON object is damaged: the copy goes and the staged file is moved to .bad.
  mkdir -p -- "$(dirname "$seen")" 2>/dev/null || true
  cp -- "$d/asks-seen.json" "$seen.tmp.$$" 2>/dev/null && [ -r "$seen.tmp.$$" ] || { rm -f -- "$seen.tmp.$$"; cm_warn "asks.sh: could not write $seen from $d/asks-seen.json (unreadable, or $seen not writable): ages not saved, file kept"; return 1; }
  # exactly one JSON value, and it is an object: two values (`[]` then `{}`) are damage, not a state file
  if ! jq -e -s 'length == 1 and (.[0] | type == "object")' < "$seen.tmp.$$" >/dev/null 2>&1; then
    rm -f -- "$seen.tmp.$$"; mv -f -- "$d/asks-seen.json" "$d/asks-seen.json.bad" 2>/dev/null
    cm_warn "asks.sh: $d/asks-seen.json is not exactly one JSON object: moved to asks-seen.json.bad, ages of that run not saved"; return 0
  fi
  mv -f -- "$seen.tmp.$$" "$seen" || { rm -f -- "$seen.tmp.$$"; cm_warn "asks.sh: could not write $seen (ages not saved)"; return 1; }
  # applied once: a later start-of-tick commit finds nothing. If the rename fails the ages are already in place but the staged
  # file would be applied again over newer ages, so report failure (the runner stops the tick, a hand run stops)
  mv -f -- "$d/asks-seen.json" "$d/asks-seen.json.done" 2>/dev/null || { cm_warn "asks.sh: could not mark $d/asks-seen.json done (renamed): not continuing"; return 1; }
  return 0
}
if [ "${1:-}" = "--commit" ]; then
  [ -n "${2:-}" ] || { cm_warn "asks.sh: --commit needs a run directory"; exit 2; }
  commit_run "$2"; exit $?
fi
cm_cli >/dev/null || exit 2   # an unknown cli must stop here, not read as "0 open" and rewrite asks-seen.json
# shellcheck source=SCRIPTDIR/fleet-read.sh
. "$HERE/fleet-read.sh"

JSON=0; PEEK=0
while [ $# -gt 0 ]; do
  case "$1" in
    --json) JSON=1 ;;
    --peek) PEEK=1 ;;
    -h|--help) sed -n '2,/^set -uo/{/^#/p;}' "$0"; exit 0 ;;
    *) cm_warn "asks.sh: unknown arg: $1"; exit 2 ;;
  esac
  shift
done

# a live tick run: its directory has an rc file that does not end in DONE
LIVE=0
if [ -n "${CM_TICK_OUT:-}" ] && [ -d "$CM_TICK_OUT" ] && [ -f "$CM_TICK_OUT/rc" ] && [ "$(tail -n 1 "$CM_TICK_OUT/rc" 2>/dev/null)" != DONE ]; then LIVE=1; fi
# A hand run takes the tick lock on fd 8 (created when missing) before it reads asks-seen.json and keeps it until it exits, so a
# tick cannot start between the read and the write; it never waits: a held lock refuses at once. Under the lock it first commits
# the ages a runner left staged in the published run (killed between publish and commit), so the hand run does not read stale state.
# No flock (stock macOS): the hand run goes on without the lock, on purpose. tick-runner.sh itself refuses to run without flock,
# so a host like that has no scheduled tick to race with, and refusing the write would stop ask ages there altogether.
if [ "$PEEK" -eq 0 ] && [ "$LIVE" -eq 0 ] && command -v flock >/dev/null 2>&1; then
  mkdir -p -- "$CM_HOME" 2>/dev/null
  ( : >> "$CM_HOME/tick.lock" ) 2>/dev/null || { echo "ASKS SKIPPED: cannot open $CM_HOME/tick.lock; use asks.sh --peek to look"; exit 4; }
  exec 8>> "$CM_HOME/tick.lock"
  if ! flock -n 8; then
    echo "ASKS SKIPPED: a tick holds $CM_HOME/tick.lock and would overwrite the ages this run writes; use asks.sh --peek to look, or wait for the tick"
    exit 4
  fi
  if [ -L "$CM_HOME/tick" ] && [ -s "$CM_HOME/tick/asks-seen.json" ]; then
    commit_run "$(readlink -f -- "$CM_HOME/tick")" || { cm_warn "asks.sh: could not save the ages a tick left staged: ages not written"; exit 3; }
  fi
fi

NEVER="${CM_NEVER_TOUCH:-$(cm_cfg .worktrees.never_touch)}"
SEEN="${CM_ASKS_SEEN:-$CM_HOME/asks-seen.json}"
NOW="$(date -u +%FT%TZ)"
NOWS="$(date -u +%s)"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/cm-asks.XXXXXX")" || { cm_warn "asks.sh: cannot create a temp dir"; exit 1; }
trap 'rm -rf -- "${TMP:?}"' EXIT
: > "$TMP/items.ndjson"
: > "$TMP/unreach.ndjson"
: > "$TMP/hosts.ndjson"

# Hosts: the shared reader (scripts/fleet-read.sh) writes hosts.ndjson, unreach.ndjson and one worktree list per host
# into $TMP/fleet. A failed host list still reads the local host, and says so (HLFAIL).
mkdir -p "$TMP/fleet"
# fd 8 (the tick lock of a hand run) does not exist in the shell that does the read, so no CLI child (or fork) can hold it, and a CLI that ignores TERM is killed
# CM_ASKS_KILL_S (default 30) seconds after the timeout, as the tick runner does for a step: it can never block a scheduled tick.
: "${CM_TIMEOUT_KILL_S:=${CM_ASKS_KILL_S:-30}}"; export CM_TIMEOUT_KILL_S
( exec 8>&-; cm_fleet_worktrees "$TMP/fleet" )   # a subshell that never has fd 8: a redirect on the call would leave a saved copy in every fork
cp -- "$TMP/fleet/hosts.ndjson" "$TMP/hosts.ndjson"; cp -- "$TMP/fleet/unreach.ndjson" "$TMP/unreach.ndjson"
HLFAIL=0
if jq -e 'select(.host == "host list")' "$TMP/unreach.ndjson" >/dev/null 2>&1; then HLFAIL=1; fi

# never_touch names, one per line, lowercase.
# shellcheck disable=SC2086  # NEVER is a space-joined list on purpose
printf '%s\n' $NEVER | tr '[:upper:]' '[:lower:]' | grep . | jq -R . | jq -sc . > "$TMP/never.json" 2>/dev/null || printf '[]\n' > "$TMP/never.json"

i=0
while IFS="$(printf '\t')" read -r hname wl; do
  i=$((i + 1))
  [ -n "$wl" ] || continue
  # Every comment line, split on " | ", a tag must start its segment. A comment that is not a string
  # (null, number, object, array) is read as empty, never as a crash.
  # shellcheck disable=SC2016  # jq program
  jq -c -L "$HERE" --arg host "$hname" --slurpfile never "$TMP/never.json" '
    include "comment-segs";
    def clean: tostring | gsub("[[:cntrl:]]+"; " ");
    .result.worktrees[]
    | . as $w
    | ($w.displayName // (($w.path // "") | split("/") | last) // "") as $n
    | select((($n | tostring | ascii_downcase) as $l | any($never[0][]; . == $l)) | not)
    | ($w.comment | comment_segs[])
    | capture("^cm:(?<tag>ask|blocked|waiting-owner)(?::|\\s+|$)\\s*(?<text>.*)$")
    | {host: $host, worktree: ($n | clean), path: ($w.path // null), tag: ("cm:" + .tag),
       text: ((.text | clean | sub("^\\s+"; "") | sub("\\s+$"; "")) | if . == "" then "(no text)" else .[0:300] end)}
  ' "$wl" >> "$TMP/items.ndjson" 2>"$TMP/jq-$i.err" || {
    jq -cn --arg h "$hname" --arg e "comments unreadable: $(head -c 120 "$TMP/jq-$i.err")" '{where:$h, host:$h, error:$e}' >> "$TMP/unreach.ndjson"
  }
done < <(jq -r '[.host, .file] | @tsv' "$TMP/hosts.ndjson")

# Age. The key is host, worktree, worktree path, tag and text (two worktrees that share a name stay two blockers); the previous file may be missing or damaged.
PREV="$TMP/prev.json"
SRC="$SEEN"
# --peek inside a live run, after the asks step has staged this run's ages: show those (one tick newer than the published file)
if [ "$PEEK" -eq 1 ] && [ "$LIVE" -eq 1 ] && [ -s "$CM_TICK_OUT/asks-seen.json" ] && jq -e 'type == "object"' "$CM_TICK_OUT/asks-seen.json" >/dev/null 2>&1; then SRC="$CM_TICK_OUT/asks-seen.json"; fi
if [ -s "$SRC" ] && jq -e 'type == "object"' "$SRC" >/dev/null 2>&1; then cp -- "$SRC" "$PREV"; else printf '{}\n' > "$PREV"; fi
# unreachable hosts: their old items are kept. When the host LIST itself failed, every host that was
# not read this run is unknown, so all of their old items are kept too (absence proves nothing).
jq -r '.host // empty' "$TMP/unreach.ndjson" | sort -u | jq -R . | jq -sc . > "$TMP/unhosts.json"
jq -r '.host // empty' "$TMP/hosts.ndjson" | sort -u | jq -R . | jq -sc . > "$TMP/readhosts.json"

# shellcheck disable=SC2016  # jq program
jq -n --slurpfile items "$TMP/items.ndjson" --slurpfile prev "$PREV" --slurpfile unh "$TMP/unhosts.json" --slurpfile rh "$TMP/readhosts.json" \
  --arg now "$NOW" --argjson nows "$NOWS" --argjson hlfail "$HLFAIL" --argjson peek "$PEEK" '
  def key: [.host, .worktree, (.path // ""), .tag, .text] | join("\u0001");
  ($prev[0]) as $p
  | ($items | map(. + {key: key}) | unique_by(.key)) as $cur
  | ($cur | map(
      . as $i | ($p[$i.key] // null) as $o
      | $i + {firstSeen: ($o.firstSeen // $now),
         runs: (if $peek == 1 then ([($o.runs // 0), 1] | max) else (($o.runs // 0) + 1) end)}
      | . + {olderThanOneTick: (.runs >= 2),
             ageMinutes: ((($nows - ((.firstSeen | fromdateiso8601? ) // $nows)) / 60) | floor)})) as $rows
  | ($p | to_entries | map(select((.value.host // "") as $h
      | ((($unh[0] | index($h)) != null) or ($hlfail == 1 and (($rh[0] | index($h)) == null)))))
      | map(select(.key as $k | ($cur | map(.key) | index($k)) == null))) as $kept
  | { rows: $rows,
      seen: (([$rows[] | {key: .key, value: {host, worktree, tag, firstSeen, lastSeen: $now, runs}}] + ($kept | map({key, value}))) | from_entries) }
' > "$TMP/result.json" || { cm_warn "asks.sh: could not build the result"; exit 1; }

ASKS_RC=0
if [ "$PEEK" -eq 0 ]; then
  if [ "$LIVE" -eq 1 ]; then
    # inside a tick run: the ages wait in the run directory until the runner publishes the run
    # the resolved destination is saved first, so --commit writes where this run read, whatever its own environment says
    case "$SEEN" in /*) SEENABS="$SEEN" ;; *) SEENABS="$PWD/$SEEN" ;; esac
    # When the destination cannot be saved nothing is staged: --commit would fall back to its own path and could overwrite the
    # age history of another file. The step warns and exits 1 (after it has printed its result).
    DESTF="$CM_TICK_OUT/asks-seen.dest"
    # One run, one destination: a second step with another CM_ASKS_SEEN would move the saved destination away from the ages already
    # staged for the first one, so it stages nothing, warns and exits 1 (after it has printed its result).
    if [ -s "$DESTF" ] && [ ! -d "$DESTF" ] && [ "$(cat -- "$DESTF" 2>/dev/null)" != "$SEENABS" ]; then
      cm_warn "asks.sh: this run already stages ages for another destination ($(cat -- "$DESTF" 2>/dev/null)), not $SEENABS: ages not staged"; ASKS_RC=1
    elif [ -d "$DESTF" ] || ! { printf '%s' "$SEENABS" > "$DESTF.tmp.$$" 2>/dev/null && mv -f -- "$DESTF.tmp.$$" "$DESTF" 2>/dev/null; } || [ ! -s "$DESTF" ]; then
      rm -f -- "$DESTF.tmp.$$"; cm_warn "asks.sh: could not save the destination in $DESTF: ages not staged"; ASKS_RC=1
    elif jq '.seen' "$TMP/result.json" > "$CM_TICK_OUT/asks-seen.json.tmp.$$" 2>/dev/null; then
      mv -f -- "$CM_TICK_OUT/asks-seen.json.tmp.$$" "$CM_TICK_OUT/asks-seen.json" || cm_warn "asks.sh: could not write $CM_TICK_OUT/asks-seen.json (ages not saved)"
    else
      rm -f -- "$CM_TICK_OUT/asks-seen.json.tmp.$$"; cm_warn "asks.sh: could not write $CM_TICK_OUT/asks-seen.json (ages not saved)"
    fi
  else
    mkdir -p -- "$(dirname "$SEEN")" 2>/dev/null || true
    if jq '.seen' "$TMP/result.json" > "$SEEN.tmp.$$" 2>/dev/null; then
      mv -f -- "$SEEN.tmp.$$" "$SEEN" || cm_warn "asks.sh: could not write $SEEN (ages not saved)"
    else
      rm -f -- "$SEEN.tmp.$$"; cm_warn "asks.sh: could not write $SEEN (ages not saved)"
    fi
  fi
fi

if [ "$JSON" -eq 1 ]; then
  jq -n --slurpfile r "$TMP/result.json" --slurpfile u "$TMP/unreach.ndjson" --slurpfile h "$TMP/hosts.ndjson" --arg now "$NOW" '
    $r[0].rows as $rows
    | { generatedAt: $now,
        hostsRead: ($h | map(.host)),
        unreachable: ($u | map({host: (.host // .where), error})),
        count: ($rows | length),
        olderThanOneTick: ($rows | map(select(.olderThanOneTick)) | length),
        asks: ($rows | map({host, worktree, path, tag, text, firstSeen, runs, olderThanOneTick, ageMinutes})) }'
  exit "$ASKS_RC"
fi

printf 'HOST\tWORKTREE\tTAG\tTEXT\tAGE\n'
jq -r '.rows[] | [.host, .worktree, .tag, .text, (if .olderThanOneTick then "older-than-1-tick \(.ageMinutes)m" else "new" end)] | @tsv' "$TMP/result.json"
jq -r '"asks: \(.rows | length) open, \([.rows[] | select(.olderThanOneTick)] | length) older than 1 tick"' "$TMP/result.json"
jq -r '"unreachable: \(.host // .where) (\(.error))"' "$TMP/unreach.ndjson"
exit "$ASKS_RC"

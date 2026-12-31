#!/usr/bin/env bash
# review-round.sh: the review cap. A pull request gets at most review.max_rounds review rounds (default 3, and never more than
# 3), one round per head. At the cap the concertmaster writes the residual risk and proceeds, or stops; it never opens another round.
#
#   scripts/review-round.sh <repo> <pr>                              # how many rounds are recorded; says "cap reached" at the cap
#   scripts/review-round.sh <repo> <pr> <head> --round N [--reset]   # start round N for this head: records it, or refuses past the cap
#
# <head> is the FULL 40 character lower case hex head sha; a short one is refused (two spellings of one head must never count
# as two rounds, and a short sha can be matched by a second commit). Rounds are lines in $CM_HOME/review-rounds.jsonl:
# {key, head, at}, where key is `<github.org>/<repo>#<pr>`, so the same repo name under another org or the same number in another repo is
# another thread. A head already recorded is the same round (a re-run is a no-op, never a new round). Round 1 carries the threat
# model and the full acceptance list; rounds 2 and 3 read the delta only (references/review-briefs.md).
#
# --round N is MANDATORY with a head: the round the caller believes this is (it knows it from the PR's own record). When N is 2
# or more the state must already hold at least N-1 rounds for this PR: a missing or shortened state file (a wiped $CM_HOME, a
# restored backup) would otherwise restart the count at 1 and hand out a fresh cap. It is then refused, unless --reset says the
# loss is known and accepted. Without --round a start is refused (exit 2), so the safeguard cannot be skipped by leaving it out.
# The key is lower case (`org/repo#number`), because GitHub names are not case sensitive.
# Reads and writes of the file run under a lock: the directory `<state file>.lock`, built with its `pid` file inside and renamed into
# place in one step, so it is never empty while held. A lock whose pid is no longer running is broken by renaming its pid file aside
# inside it and reading that pid again (a live one that took its place is put back); a pid left aside by a breaker that died is put back
# once that breaker is gone; one held by a live process is waited for and then refused, naming the lock path. A live pid of
# another user counts as live, and so does a pid recycled after its owner died: a person removes such a lock.
#
# Exit: 0 a round was recorded or already was, or the count was read; 1 refused: the cap is reached and this head is a new round
# (the line "cap reached: rule the residual risk or stop" is printed), or the state does not support --round N; 2 usage, a bad head, a
# cap config above 3. Config: review.max_rounds (whole number 1 to 3; default 3). Env CM_REVIEW_MAX_ROUNDS wins. Clock: CM_NOW.
set -uo pipefail
# every file this writes (the state, its temp file, the log, the lock and its pid) is the owner's alone, and readable by it, whatever the caller's umask:
# under 0400 they would come out write-only and could not be read back (#350). Set before lib.sh is sourced: its credential check reads through temp files.
umask 077
HERE="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=SCRIPTDIR/lib.sh
. "$HERE/lib.sh"

die() { printf 'review-round: %s\n' "$1" >&2; exit "${2:-1}"; }
declare -F cm_pid_alive >/dev/null || die "lib.sh has no cm_pid_alive: it is older than this script, and a live lock could be read as dead; install the lib.sh that came with it" 1
command -v jq >/dev/null 2>&1 || die "missing dependency: jq" 1
case "${1:-}" in -h|--help) sed -n '2,30p' "$0"; exit 0 ;; esac
pos=(); roundn=""; reset=0
while [ $# -gt 0 ]; do
  case "$1" in
    --round) [ $# -ge 2 ] || die "usage: --round needs a number" 2; roundn="$2"; shift 2 ;;
    --reset) reset=1; shift ;;
    -*) die "usage: review-round.sh <repo> <pr> [<head> [--round N] [--reset]]" 2 ;;
    *) pos+=("$1"); shift ;;
  esac
done
[ "${#pos[@]}" -ge 2 ] && [ "${#pos[@]}" -le 3 ] || die "usage: review-round.sh <repo> <pr> [<head> [--round N] [--reset]]" 2
repo="${pos[0]}"; pr="${pos[1]}"; head="${pos[2]:-}"
[[ $repo =~ ^[A-Za-z0-9._-]+$ ]] || die "usage: bad repo name" 2
[[ $pr =~ ^[1-9][0-9]*$ ]] || die "usage: the pr is a number" 2
[ -n "$CM_ORG" ] || die "github.org is not set: the state is keyed on org/repo#number" 2
[[ $CM_ORG =~ ^[A-Za-z0-9._-]+$ ]] || die "github.org is not a plain name" 2
if [ -n "$head" ]; then [[ $head =~ ^[0-9a-f]{40}$ ]] || die "usage: the head is the full 40 character lower case hex sha" 2; fi
[ -z "$roundn" ] || [[ $roundn =~ ^[1-9]$ ]] || die "usage: --round is a number from 1 to 9" 2
[ -z "$roundn" ] || [ -n "$head" ] || die "usage: --round goes with a head" 2
[ -z "$head" ] || [ -n "$roundn" ] || die "usage: --round N is mandatory with a head (the round the PR's own record says this is); without it a lost state file would restart the count" 2
max="${CM_REVIEW_MAX_ROUNDS:-$(cm_cfg .review.max_rounds 3)}"
[[ $max =~ ^[1-9][0-9]*$ ]] || die "review.max_rounds must be a whole number of 1 to 3, got '$max'" 2
[ "$max" -le 3 ] || die "review.max_rounds is $max: a cap above 3 is refused (the cap is 3)" 2
FILE="$CM_HOME/review-rounds.jsonl"
NOW="${CM_NOW:-$(date +%s)}"
KEY="$(printf '%s' "$CM_ORG/$repo" | tr '[:upper:]' '[:lower:]')#$pr"
CAP="cap reached: rule the residual risk or stop"

LOCKDIR="$FILE.lock"
LOCK_TRIES="${CM_REVIEW_LOCK_TRIES:-100}"; [[ $LOCK_TRIES =~ ^[1-9][0-9]*$ ]] || LOCK_TRIES=100
# test-only pauses (CM_TEST=1): HOLD sits inside the lock between the cap check and the write, STALE_PAUSE sits between seeing a dead owner and breaking its lock
pause() { [ "${CM_TEST:-}" = 1 ] && [[ ${1:-} =~ ^[0-9]+$ ]] && sleep "$1"; return 0; }
# test-only gate (CM_TEST=1): touch <prefix>.ready, then wait (at most 10s) for <prefix>.go, so a test can hold a start at a known point
gate() {
  [ "${CM_TEST:-}" = 1 ] && [ -n "${1:-}" ] || return 0
  local n=0; : > "$1.ready"
  while [ ! -e "$1.go" ] && [ "$n" -lt 100 ]; do sleep 0.1; n=$((n + 1)); done
  return 0
}
# `mv -T` renames onto a path without descending into it: it fails when the target is a non-empty directory (a held lock is never empty)
HAVE_MVT=0; cm_takes_T mv && HAVE_MVT=1   # GNU mv only (scripts/lib.sh)
# take: build the lock folder WITH the pid inside it, then rename it into place in one step. The lock is therefore never empty while
# held (during a stale break its pid sits aside inside it), so no other start can mistake a lock that is still being taken for a dead
# one. 0 = we hold it.
take() {
  local prep="$LOCKDIR.p$$.$RANDOM"
  # -m 700 on top of the script-wide umask 077: a default ACL on the parent folder makes the kernel ignore the umask for a new folder
  mkdir -m 700 "$prep" 2>/dev/null || return 1
  printf '%s\n' "$$" > "$prep/pid" || { rm -f "$prep/pid" 2>/dev/null; rmdir "$prep" 2>/dev/null; return 1; }   # a full disk leaves an empty pid file behind: remove it, or the prep folder stays
  if [ "$HAVE_MVT" = 1 ]; then
    mv -T -- "$prep" "$LOCKDIR" 2>/dev/null && return 0
  else
    # an empty lock folder is a leftover, as a held lock is never empty (its pid, or that pid set aside during a break): two plain renames that race nest one prep folder
    # in the lock the other just took, so that holder's release cannot remove the folder and leaves it empty (#325). GNU mv -T
    # replaces an empty folder by itself.
    rmdir "$LOCKDIR" 2>/dev/null
    if [ ! -e "$LOCKDIR" ] && mv -- "$prep" "$LOCKDIR" 2>/dev/null && [ "$(head -n 1 "$LOCKDIR/pid" 2>/dev/null)" = "$$" ]; then
      return 0   # shortcut: no mv -T (stock macOS), so the rename can slip into a lock taken a moment earlier; the pid check above catches it, the window is not closed
    fi
  fi
  rm -f "$prep/pid" "$LOCKDIR/${prep##*/}/pid" 2>/dev/null; rmdir "$prep" "$LOCKDIR/${prep##*/}" 2>/dev/null
  return 1
}
# break_stale: the owner is dead. Rename the lock's pid file ASIDE, inside the lock (only one start can win that rename), then read
# the pid again in what was renamed: if it is alive after all (a fresh lock took the old one's place between our read and our
# rename) put it back. The lock folder itself never moves and is never empty meanwhile, so no other start can take it while a live
# pid is aside (#325: renaming the whole folder aside let a third start in). A live owner that releases in that moment finds no
# pid and leaves the lock, which reads as stale once that owner has exited.
break_stale() {
  local aside="$LOCKDIR/pid.stale.$$.$RANDOM" p2
  pause "${CM_REVIEW_STALE_PAUSE_S:-}"
  mv -- "$LOCKDIR/pid" "$aside" 2>/dev/null || return 1   # 1 = nothing moved (a folder that cannot be written, or another breaker won)
  gate "${CM_REVIEW_GATE_BROKEN:-}"
  p2="$(head -n 1 "$aside" 2>/dev/null)"
  if [[ $p2 =~ ^[0-9]+$ ]] && cm_pid_alive "$p2"; then mv -- "$aside" "$LOCKDIR/pid" 2>/dev/null || true; return 0; fi
  rm -f "$aside" 2>/dev/null; rmdir "$LOCKDIR" 2>/dev/null
  return 0
}
# heal_aside: a breaker that died between moving the pid file aside and putting it back or removing the lock left only
# pid.stale.<its pid>.<n> in the lock (#325). Once that breaker is gone, the file goes back as the pid, and the checks in
# lock() then wait for a live owner or break a dead one. A live breaker's file is left alone: it finishes in a moment.
# Every such file is tried. 0 = the lock holds a non-empty pid again (this put it back, or another writer did): read it again.
# 1 = it could not (no such file, a live breaker, a rename that failed, or a pid that is still empty): the caller counts the try and waits, so a lock that cannot
# be healed is refused after the usual tries, never spun on.
heal_aside() {
  local f b
  for f in "$LOCKDIR"/pid.stale.*; do
    [ -f "$f" ] || continue
    b="${f##*/pid.stale.}"; b="${b%%.*}"
    [[ $b =~ ^[0-9]+$ ]] || continue
    ! cm_pid_alive "$b" || continue
    [ -e "$LOCKDIR/pid" ] || mv -- "$f" "$LOCKDIR/pid" 2>/dev/null
    [ ! -s "$LOCKDIR/pid" ] || return 0
  done
  return 1
}
release() { [ "$(head -n 1 "$LOCKDIR/pid" 2>/dev/null)" = "$$" ] || return 0; rm -f "$LOCKDIR/pid" 2>/dev/null; rmdir "$LOCKDIR" 2>/dev/null; }
lock() {
  local n=0 holder
  mkdir -p "$CM_HOME" 2>/dev/null || die "cannot create $CM_HOME" 1
  while ! take; do
    holder="$(head -n 1 "$LOCKDIR/pid" 2>/dev/null)"
    # a lock whose recorded pid is no longer running was left by a start that died
    if [[ $holder =~ ^[0-9]+$ ]] && ! cm_pid_alive "$holder"; then gate "${CM_REVIEW_GATE_STALE:-}"; break_stale && continue; fi   # a break that moved nothing counts as a try (#325)
    if [ -z "$holder" ] && heal_aside; then continue; fi
    n=$((n + 1))
    [ "$n" -le "$LOCK_TRIES" ] || die "the review state is locked: $LOCKDIR is held by $([ -n "$holder" ] && { cm_pid_alive "$holder" && echo "pid $holder, which is running" || echo "pid $holder, which is not running and could not be cleared"; } || echo "an unknown start"); if it is a leftover remove that directory" 1
    sleep 0.1
  done
  trap release EXIT
}
heads_of() { # the recorded heads for this key, one per line, sorted and unique
  [ -s "$FILE" ] || return 0
  jq -r --arg k "$KEY" 'select(.key == $k) | .head' "$FILE" 2>/dev/null | sort -u || return 1
}

if [ -z "$head" ]; then
  heads="$(heads_of)" || die "$FILE is not a JSON lines file" 1
  n=0; [ -n "$heads" ] && n="$(printf '%s\n' "$heads" | wc -l | tr -d ' ')"
  printf 'rounds %s of %s for %s\n' "$n" "$max" "$KEY"
  [ "$n" -lt "$max" ] || echo "$CAP"
  exit 0
fi

lock
if [ -s "$FILE" ] && ! jq -e . "$FILE" >/dev/null 2>&1; then die "$FILE is not a JSON lines file" 1; fi
heads="$(heads_of)" || die "$FILE is not a JSON lines file" 1
n=0; [ -n "$heads" ] && n="$(printf '%s\n' "$heads" | wc -l | tr -d ' ')"
# the same head is the same round
if [ -n "$heads" ] && printf '%s\n' "$heads" | grep -qxF -- "$head"; then
  printf 'round already recorded for %s: %s of %s for %s\n' "$head" "$n" "$max" "$KEY"
  exit 0
fi
# a caller that says this is round N or later needs a state that holds N-1 rounds
if [ -n "$roundn" ] && [ "$roundn" -ge 2 ] && [ "$n" -lt $((roundn - 1)) ] && [ "$reset" = 0 ]; then
  [ -e "$FILE" ] && why="the state holds $n round(s) for $KEY" || why="there is no state file ($FILE)"
  die "refused: this is round $roundn but $why; a lost or shortened state would restart the cap. Check the PR's own record; pass --reset only if the loss is known and accepted" 1
fi
if [ "$n" -ge "$max" ]; then
  printf 'refused: %s has had %s of %s rounds. %s\n' "$KEY" "$n" "$max" "$CAP"
  exit 1
fi
pause "${CM_REVIEW_HOLD_S:-}"   # test only: hold the lock between the cap check and the write
gate "${CM_REVIEW_GATE_HELD:-}"   # test only: the same point, held until the test says go
# the record is written whole into a temp file and renamed over the old one: an append that fails part way (a full disk) left a torn
# last line, and every later start then refused the file as not JSON lines (#325). The old lines and the new one are chained with &&: a
# read that fails writes nothing, never a file of the new line alone, and an old last line with no newline gets one first. The record
# is private: 0600 after every write, whatever the umask, and a symlink there is refused, as the rename would replace the link.
old_lines() {
  local last
  [ -e "$FILE" ] || return 0
  cat -- "$FILE" || return 1
  [ -s "$FILE" ] || return 0
  last="$(tail -c 1 -- "$FILE")" || return 1   # a failed tail is not "ends in a newline"
  [ -z "$last" ] || echo
}
[ ! -L "$FILE" ] || die "$FILE is a symlink: the record is replaced by a rename, so it must be a plain file; nothing recorded" 1
tmp="$(mktemp "$FILE.XXXXXX")" || die "cannot write $FILE: nothing recorded" 1
if ! { old_lines && jq -nc --arg k "$KEY" --arg h "$head" --argjson at "$NOW" '{key: $k, head: $h, at: $at}'; } > "$tmp" \
  || ! chmod 600 "$tmp" || ! mv -f -- "$tmp" "$FILE"; then
  rm -f -- "$tmp"; die "cannot write $FILE: nothing recorded" 1
fi
n=$((n + 1))
printf 'round %s of %s for %s (head %s)\n' "$n" "$max" "$KEY" "$head"
if [ "$n" = 1 ]; then echo "round 1: the threat model and the full acceptance list"; else echo "round $n: read the delta since the last head only"; fi
[ "$n" -lt "$max" ] || echo "last round: at the cap the concertmaster writes the residual risk and proceeds, or stops"
exit 0

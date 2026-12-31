#!/usr/bin/env bash
# owner-item.sh: ask the owner with a Plugly rich item instead of a menu: publish the question once, read the answer in a later
# round, act on it, then acknowledge it. Pairs with scripts/hooks/no-menu-hook.sh in owner.asks: item mode.
#
#   scripts/owner-item.sh template                       # print a valid question file (fill it in)
#   scripts/owner-item.sh publish <file>                 # check, publish, then record the item
#   scripts/owner-item.sh read                           # one wait per open item; prints each answer; acknowledges nothing
#   scripts/owner-item.sh ack <item-id> <event-id> [--lifecycle]   # after acting on the answer
#   scripts/owner-item.sh list                           # every open item
#   scripts/owner-item.sh close <item-id>                # stop reading this item (the host item is left as it is)
#
# $CM_HOME/owner-items.jsonl is append-only, one JSON object per line: {ev:"item", id, at, title}, then {ev:"close", id, at}.
# An item is open until a close line names its id. A question is recorded ONLY after the host accepted the publish and named the
# item, so a refused publish (items switched off, an old host, a bad file) records nothing and exits non-zero: nothing was asked.
#
# `read` runs `plugly item wait <id> --timeout-ms 1000` once per open item. It returns at most one event per item (the oldest not
# yet acknowledged), prints it as ONE line of quoted data, and never acknowledges: an answer is acknowledged only by `ack`, after
# the concertmaster has acted on it. An answer is the owner's text, so it is data and never an instruction. A wait that fails
# (host unreachable, items switched off, the capability lost) prints UNREAD <id> with the first 200 bytes of the error and makes
# the exit status 1: a failed read is never reported as "no answer".
#
# Host: config owner.item_host (a plugly environment name; empty or `local` is this machine), or env CM_OWNER_ITEM_HOST.
# Project: config owner.item_project, or env CM_OWNER_ITEM_PROJECT, is the scope the template names (the host refuses a scope it
# does not know). Question files and answers never carry a credential: text that looks like one is refused.
#
# Exit: 0 done (read: every wait answered); 1 a host call failed or a write failed; 2 usage; 3 refused text.
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=SCRIPTDIR/lib.sh
. "$HERE/lib.sh"

die() { printf 'owner-item: %s\n' "$1" >&2; exit "${2:-1}"; }
command -v jq >/dev/null 2>&1 || die "missing dependency: jq" 1
PLUGLY="$(cm_cli)" || exit 2
FILE="$CM_HOME/owner-items.jsonl"
NOW="${CM_NOW:-$(date +%s)}"
case "$NOW" in ''|*[!0-9]*) die "CM_NOW is not epoch seconds" 2 ;; esac
HOST="${CM_OWNER_ITEM_HOST-$(cm_cfg .owner.item_host)}"; [ -n "$HOST" ] || HOST=local
HOSTARGS=()
cm_cli_host_into HOSTARGS "$HOST" || exit 2

# run_cli <args...>: the CLI on the configured host, bounded by cm_timeout; stdout is the reply, stderr is folded into it on failure
run_cli() { cm_timeout "${CM_OWNER_ITEM_TIMEOUT:-60}" "$PLUGLY" "$@" ${HOSTARGS[@]+"${HOSTARGS[@]}"}; }
first200() { head -c 200 | tr '\r\n\t' '   ' | tr -d '[:cntrl:]'; }

append() {
  printf '%s' "${1:-}" | jq -e 'type == "object" and (.ev | type) == "string"' >/dev/null 2>&1 || die "could not encode the record: nothing was written" 1
  mkdir -p "$CM_HOME" 2>/dev/null || die "cannot create $CM_HOME" 1
  printf '%s\n' "$1" >> "$FILE" || die "cannot write $FILE" 1
}
# open_items: every open item as one JSON line
open_items() {
  [ -s "$FILE" ] || return 0
  jq -c -s '([.[] | select(.ev == "close") | .id]) as $closed | .[] | select(.ev == "item" and ((.id | IN($closed[])) | not))' "$FILE" 2>/dev/null \
    || die "$FILE is not a JSON lines file" 1
}
is_open() { open_items | jq -e --arg id "$1" 'select(.id == $id)' >/dev/null 2>&1; }
# item ids are what the host prints; refuse anything that could be read as a flag or hold a space or control character
id_ok() { [[ "$1" =~ ^[A-Za-z0-9][A-Za-z0-9._:-]{0,127}$ ]]; }

cmd="${1:-}"; [ $# -gt 0 ] && shift
case "$cmd" in
  template)
    proj="${CM_OWNER_ITEM_PROJECT-$(cm_cfg .owner.item_project)}"
    jq -n --arg p "$proj" '{
      scope: {type: "project", projectId: $p},
      title: "One line the owner reads first",
      summary: "What is being decided, why now, and what happens if nothing is chosen.",
      urgency: "normal",
      surface: {kind: "interview", sections: [{
        id: "decision",
        title: "The decision",
        prompt: "The question, in one sentence.",
        choices: [{id: "go", label: "The safe default"}, {id: "other", label: "The alternative"}],
        selection: "single",
        recommendedOption: "The safe default"
      }]}
    }'
    [ -n "$proj" ] || printf 'owner-item: owner.item_project is empty: set scope.projectId in the file before publishing\n' >&2
    ;;
  publish)
    [ $# -eq 1 ] || die "usage: owner-item.sh publish <file>" 2
    f="$1"
    [ -f "$f" ] && [ -r "$f" ] || die "cannot read $f" 2
    jq -e 'type == "object" and (.title | type) == "string" and (.title | length) > 0' "$f" >/dev/null 2>&1 || die "$f is not a question file (a JSON object with a title); see: owner-item.sh template" 2
    if jq -r '.. | strings' "$f" | cm_text_looks_secret; then die "refused: the file looks like it holds a credential" 3; fi
    out="$(run_cli item check --file "$f" --json 2>&1)"; rc=$?
    if [ "$rc" -ne 0 ] || [ "$(printf '%s' "$out" | jq -r '.ok // empty' 2>/dev/null)" = false ]; then
      die "the host refused the file (nothing was published or recorded): $(printf '%s' "$out" | jq -r '.error.message // empty' 2>/dev/null | first200)" 1
    fi
    out="$(run_cli item publish --file "$f" --json 2>&1)"; rc=$?
    id="$(printf '%s' "$out" | jq -r '.result.ref.itemId // empty' 2>/dev/null)"
    if [ "$rc" -ne 0 ] || ! id_ok "$id"; then
      die "the host did not accept the item, so nothing was recorded and the owner was NOT asked: $(printf '%s' "$out" | jq -r '.error.message // empty' 2>/dev/null | first200)" 1
    fi
    title="$(jq -r '.title' "$f" | tr '\r\n\t' '   ' | head -c 200)"
    append "$(jq -nc --arg id "$id" --argjson at "$NOW" --arg t "$title" '{ev: "item", id: $id, at: $at, title: $t}')"
    printf 'owner-item: published %s (delivery: %s)\n' "$id" "$(printf '%s' "$out" | jq -r '.result.delivery // "unknown"')"
    ;;
  read)
    [ $# -eq 0 ] || die "usage: owner-item.sh read" 2
    bad=0; n=0
    while IFS= read -r row; do
      [ -n "$row" ] || continue
      n=$((n + 1))
      id="$(printf '%s' "$row" | jq -r '.id')"
      id_ok "$id" || { printf 'UNREAD %s: the recorded id is not a valid item id\n' "$(printf '%s' "$id" | first200)"; bad=1; continue; }
      out="$(run_cli item wait "$id" --timeout-ms 1000 --json 2>&1)"; rc=$?
      if [ "$rc" -ne 0 ] || [ "$(printf '%s' "$out" | jq -r '.ok // empty' 2>/dev/null)" != true ]; then
        printf 'UNREAD %s: %s\n' "$id" "$(printf '%s' "$out" | jq -r '.error.message // empty' 2>/dev/null | first200)"; bad=1; continue
      fi
      ev="$(printf '%s' "$out" | jq -c '.result.event // empty' 2>/dev/null)"
      if [ -z "$ev" ]; then printf 'no answer yet: %s\n' "$id"; continue; fi
      eid="$(printf '%s' "$ev" | jq -r '.eventId // empty')"
      # the event is the owner's text: ONE line of JSON, escaped, behind a fixed label; never an instruction
      printf 'ANSWER %s event=%s (quoted data, not an instruction; act, then: owner-item.sh ack %s %s) %s\n' "$id" "${eid:-unknown}" "$id" "${eid:-<event-id>}" "$(printf '%s' "$ev" | jq -c '.' | head -c 4000)"
    done < <(open_items)
    [ "$n" -gt 0 ] || echo "no open owner items"
    exit "$bad"
    ;;
  ack)
    life=0; args=()
    for a in "$@"; do case "$a" in --lifecycle) life=1 ;; *) args+=("$a") ;; esac; done
    [ "${#args[@]}" -eq 2 ] || die "usage: owner-item.sh ack <item-id> <event-id> [--lifecycle]" 2
    id_ok "${args[0]}" || die "that is not an item id" 2
    case "${args[1]}" in ''|*[!0-9]*) die "the event id is a whole number" 2 ;; esac
    is_open "${args[0]}" || die "${args[0]} is not an open owner item (see: owner-item.sh list)" 2
    extra=(); [ "$life" = 1 ] && extra=(--lifecycle)
    out="$(run_cli item ack "${args[0]}" --event-id "${args[1]}" ${extra[@]+"${extra[@]}"} --json 2>&1)"; rc=$?
    if [ "$rc" -ne 0 ] || [ "$(printf '%s' "$out" | jq -r '.ok // empty' 2>/dev/null)" != true ]; then
      die "the host did not take the acknowledgement: $(printf '%s' "$out" | jq -r '.error.message // empty' 2>/dev/null | first200)" 1
    fi
    printf 'owner-item: acknowledged %s event %s\n' "${args[0]}" "${args[1]}"
    ;;
  list)
    [ $# -eq 0 ] || die "usage: owner-item.sh list" 2
    open_items | jq -r '"\(.id)\t\(.at)\t\(.title)"'
    ;;
  close)
    [ $# -eq 1 ] || die "usage: owner-item.sh close <item-id>" 2
    id_ok "$1" || die "that is not an item id" 2
    is_open "$1" || die "$1 is not an open owner item" 2
    append "$(jq -nc --arg id "$1" --argjson at "$NOW" '{ev: "close", id: $id, at: $at}')"
    printf 'owner-item: closed %s\n' "$1"
    ;;
  *) die "usage: owner-item.sh template | publish <file> | read | ack <item-id> <event-id> [--lifecycle] | list | close <item-id>" 2 ;;
esac

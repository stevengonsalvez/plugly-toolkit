#!/usr/bin/env bash
# temp-register.sh: the register of temporary things that must be taken away again (#256 E-T28): credentials, certificates,
# tunnels, demo debris. One entry is a NAME, an OWNER and an EXPIRY, and nothing else: never a value. The tick runs `check`.
#
#   scripts/temp-register.sh add <name> --owner <who> --expires <date>   # a known name is replaced (a renewal)
#   scripts/temp-register.sh done <name>                                # it is gone: take the entry out
#   scripts/temp-register.sh list                                       # name TAB owner TAB expiry, soonest first
#   scripts/temp-register.sh check                                      # names only: `temp-register: EXPIRED <name>` / `DUE <name>`
#
# <name> and <who> are one plain token (letters, digits, . _ : / -, at most 80). <date> is YYYY-MM-DD (the end of that day,
# UTC) or YYYY-MM-DDTHH:MM:SSZ. A token that looks like a credential is refused; no refusal repeats what was given.
# File: $CM_HOME/temp-register.json, owner-only. `check` calls an entry DUE inside CM_TEMP_WARN_H hours (default 24).
# Exit: 0 done, or nothing due; 1 check found something expired or due; 2 usage, a refused value, or a register that cannot
# be read or written (never reported as nothing due). Clock: CM_NOW (ISO 8601 UTC) overrides now, for tests.
# shellcheck disable=SC2016  # the single-quoted filters are jq programs, not shell
set -uo pipefail
umask 077
HERE="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=SCRIPTDIR/lib.sh
. "$HERE/lib.sh"

die() { printf 'temp-register: %s\n' "$1" >&2; exit 2; }
usage() { die "usage: temp-register.sh add <name> --owner <who> --expires <date> | done <name> | list | check"; }
FILE="$CM_HOME/temp-register.json"

secret() { printf '%s' "$1" | cm_text_looks_secret; }
token() { # token <what> <value>: one plain token that does not look like a credential; the value is never repeated
  local LC_ALL=C
  [[ "$2" =~ ^[A-Za-z0-9][A-Za-z0-9._:/-]{0,79}$ ]] || die "refused: the $1 must be one plain token (letters, digits, . _ : / -, at most 80)"
  if secret "$2"; then die "refused: the $1 looks like a credential: the register holds names only"; fi
}
# iso <text>: a real UTC time in the one stored form, or fail
ISO='def iso: if test("^[0-9]{4}-[0-9]{2}-[0-9]{2}$") then . + "T23:59:59Z" else . end
  | select(test("^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$")) | . as $t | select((fromdateiso8601 | todateiso8601) == $t);'
iso() { local o; o="$(jq -rn --arg t "$1" "$ISO"' $t | iso' 2>/dev/null)" && [ -n "$o" ] && printf '%s' "$o"; }

# the entries as a JSON list, every one with the three fields in shape; a register that is not that is an error, not empty
read_register() {
  if [ ! -e "$FILE" ]; then printf '[]'; return 0; fi
  jq -ces "$ISO"' select(length == 1) | .[0].entries | select(type == "array")
    | select(all(.[]; type == "object" and (.name | type) == "string" and (.owner | type) == "string"
        and (.expires | type) == "string" and ((.expires | iso) // "") == .expires))' "$FILE" 2>/dev/null
}
# a name or owner written into the file by hand can be anything: nothing is printed when one looks like a credential
clean_register() {
  local all bad
  all="$(read_register)" || die "the register $FILE cannot be read: nothing checked"
  bad="$(jq -r '.[] | .name, .owner' <<<"$all")"
  if secret "$bad" || printf '%s' "$bad" | LC_ALL=C grep -q '[^A-Za-z0-9._:/-]'; then
    die "an entry of $FILE has a name or owner that is not a plain name or looks like a credential: remove it by hand (nothing is printed)"
  fi
  printf '%s' "$all"
}

write_register() { # write_register <jq filter over the entry list> [jq args...]: one writer at a time, atomic replace
  local filter="$1" all tmp i=0; shift
  mkdir -p "$CM_HOME" 2>/dev/null || die "cannot create $CM_HOME"
  until mkdir "$FILE.lock" 2>/dev/null; do i=$((i + 1)); [ "$i" -le 50 ] || die "$FILE.lock is held: nothing written (remove it if no temp-register.sh runs)"; sleep 0.1; done
  trap 'rmdir "$FILE.lock" 2>/dev/null' EXIT
  all="$(read_register)" || die "the register $FILE cannot be read: nothing written"
  tmp="$FILE.tmp.$$"
  jq "$@" "{entries: ($filter)}" <<<"$all" >"$tmp" && mv -- "$tmp" "$FILE" || die "cannot write $FILE"
}

cmd="${1:-}"; [ $# -gt 0 ] && shift
case "$cmd" in
  add)
    [ $# = 5 ] || usage
    name="$1"; shift; owner="" expires=""
    while [ $# -gt 0 ]; do
      case "$1" in --owner) owner="$2" ;; --expires) expires="$2" ;; *) usage ;; esac
      shift 2
    done
    token name "$name"; token owner "$owner"
    expires="$(iso "$expires")" || die "refused: --expires must be a real date, YYYY-MM-DD or YYYY-MM-DDTHH:MM:SSZ"
    write_register 'map(select(.name != $n)) + [{name: $n, owner: $o, expires: $e}]' --arg n "$name" --arg o "$owner" --arg e "$expires"
    printf 'temp-register: added %s until %s\n' "$name" "$expires" ;;
  done)
    [ $# = 1 ] || usage
    token name "$1"
    all="$(clean_register)" || exit 2
    jq -e --arg n "$1" 'any(.[]; .name == $n)' <<<"$all" >/dev/null || die "no entry of that name"
    write_register 'map(select(.name != $n))' --arg n "$1"
    printf 'temp-register: done %s\n' "$1" ;;
  list)
    [ $# = 0 ] || usage
    all="$(clean_register)" || exit 2
    jq -r 'sort_by(.expires, .name) | .[] | [.name, .owner, .expires] | @tsv' <<<"$all" ;;
  check)
    [ $# = 0 ] || usage
    warn="${CM_TEMP_WARN_H:-24}"; [[ "$warn" =~ ^[0-9]{1,5}$ ]] || die "CM_TEMP_WARN_H must be whole hours"
    now="$(iso "${CM_NOW:-$(date -u +%Y-%m-%dT%H:%M:%SZ)}")" || die "CM_NOW is not a UTC time"
    all="$(clean_register)" || exit 2
    due="$(jq -r --arg now "$now" --argjson warn "$warn" '(($now | fromdateiso8601) + $warn * 3600) as $soon
      | sort_by(.expires, .name) | .[] | select((.expires | fromdateiso8601) <= $soon)
      | "temp-register: \(if .expires <= $now then "EXPIRED" else "DUE" end) \(.name)"' <<<"$all")" || die "cannot check $FILE"
    [ -z "$due" ] || { printf '%s\n' "$due"; exit 1; } ;;
  *) usage ;;
esac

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
# UTC) or YYYY-MM-DDTHH:MM:SSZ. A token that looks like a credential (also any run of 20 letters and digits) is refused; no refusal repeats what was given.
# File: $CM_HOME/temp-register.json, owner-only. `check` calls an entry DUE inside CM_TEMP_WARN_H hours (default 24).
# A register is empty only when the file is truly absent; a stored entry is held to the rules of add on every read and write.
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

scanned() { printf '%s' "$1" | cm_text_looks_secret; }
# the shared check knows the named shapes; a run of 20 or more letters and digits with no sign between them is taken for a key of any other kind
secret() { [[ "$1" =~ [A-Za-z0-9]{20} ]] || scanned "$1"; }
# a check whose tools fail says "no credential" to everything: it must first know a made-up one, or nothing is stored or printed
scanned "gh""p_$(printf 'a%.0s' 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24)" || die "the credential check does not work on this host: nothing checked, written or printed"
# and one whose tools fail says "credential" to everything: a plain word must pass
if scanned plain; then die "the credential check does not work on this host: nothing checked, written or printed"; fi
token() { # token <what> <value>: one plain token that does not look like a credential; the value is never repeated
  local LC_ALL=C
  [[ "$2" =~ ^[A-Za-z0-9][A-Za-z0-9._:/-]{0,79}$ ]] || die "refused: the $1 must be one plain token (letters, digits, . _ : / -, at most 80)"
  if secret "$2"; then die "refused: the $1 looks like a credential: the register holds names only"; fi
}
# iso <text>: a real UTC time in the one stored form, or fail
ISO='def iso: if test("\\A[0-9]{4}-[0-9]{2}-[0-9]{2}\\z") then . + "T23:59:59Z" else . end
  | select(test("\\A[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z\\z")) | . as $t | select((fromdateiso8601 | todateiso8601) == $t);'
iso() { local o; o="$(jq -rn --arg t "$1" "$ISO"' $t | iso' 2>/dev/null)" && [ -n "$o" ] && printf '%s' "$o"; }

# the register is truly not there: its folder can be made and entered, and holds no file and no link of that name. A folder that
# cannot be entered, a name too long for the disk, a CM_HOME that is a file and a link that leads nowhere are all "cannot be read", never "empty"
absent() { mkdir -p -- "$CM_HOME" 2>/dev/null && (CDPATH='' cd -P -- "$CM_HOME" 2>/dev/null && [ ! -e "${FILE##*/}" ] && [ ! -L "${FILE##*/}" ]); }
# the entries as a JSON list, each one held to the rules of add: exactly name, owner and expires, each in the shape add writes.
# The file may have been edited by hand, so this runs on every read and before every write; nothing else passes
read_register() {
  local all bad i=0 name held
  if absent; then printf '[]'; return 0; fi
  all="$(jq -ces 'select(length == 1) | .[0] | select(type == "object" and keys == ["entries"]) | .entries | select(type == "array")' "$FILE" 2>/dev/null)" \
    || die "the register $FILE cannot be read (it must be one object with only an entries list): nothing checked or written"
  # jq keeps the last of two equal keys, so a doubled key would hide entries and the next write would drop them
  held="$(cm_input_dupkeys "$FILE" 2>/dev/null)" && [ -z "$held" ] || die "the register $FILE holds a key twice, or cannot be checked for that: correct it by hand"
  bad="$(jq -r "$ISO"' def plain: type == "string" and test("\\A[A-Za-z0-9][A-Za-z0-9._:/-]{0,79}\\z");
    first(to_entries[] | select(.value | (type == "object" and keys == ["expires", "name", "owner"] and (.name | plain) and (.owner | plain)
      and (.expires as $e | ($e | type) == "string" and ((try ($e | iso) catch null) // null) == $e)) | not)
      | "\(.key + 1)\t\(if (.value | type) == "object" and (.value.name | plain) then .value.name else "" end)") // empty' <<<"$all" 2>/dev/null)" \
    || die "the entries of $FILE cannot be checked: nothing checked or written"
  if [ -n "$bad" ]; then
    name="${bad#*$'\t'}"; if [ -n "$name" ] && secret "$name"; then name=""; fi
    die "entry ${bad%%$'\t'*}${name:+ (name $name)} of $FILE is not a name, an owner and an expiry as add writes them: correct it by hand"
  fi
  # a plain token can still be a token of the other kind: nothing is printed when a name or owner looks like a credential
  # All of them are judged as one text, a line each; only a hit is looked for entry by entry
  held="$(jq -r '.[] | .name, .owner' <<<"$all" 2>/dev/null)" || die "the entries of $FILE cannot be checked: nothing checked or written"
  if secret "$held"; then
    while IFS= read -r name; do
      i=$((i + 1))
      if secret "$name"; then die "entry $(((i + 1) / 2)) of $FILE looks like it holds a credential: remove it by hand (nothing is printed)"; fi
    done <<<"$held"
    die "$FILE looks like it holds a credential: remove it by hand (nothing is printed)"
  fi
  printf '%s' "$all"
}

write_register() { # write_register <jq filter over the entry list> [jq args...]: one writer at a time, atomic replace
  local filter="$1" all tmp i=0; shift
  mkdir -p "$CM_HOME" 2>/dev/null || die "cannot create $CM_HOME"
  until mkdir "$FILE.lock" 2>/dev/null; do i=$((i + 1)); [ "$i" -le 50 ] || die "$FILE.lock is held: nothing written (remove it if no temp-register.sh runs)"; sleep 0.1; done
  trap 'rmdir "$FILE.lock" 2>/dev/null' EXIT
  all="$(read_register)" || exit 2
  # looked up under the lock, so of two `done` calls at once only one finds the entry (#492)
  [ -z "$NEEDS" ] || jq -e --arg n "$NEEDS" 'any(.[]; .name == $n)' <<<"$all" >/dev/null || die "no entry of that name"
  tmp="$FILE.tmp.$$"
  jq "$@" "{entries: ($filter)}" <<<"$all" >"$tmp" && mv -- "$tmp" "$FILE" || die "cannot write $FILE"
}

NEEDS=""   # the name `done` takes out: it must be in the register that is rewritten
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
    NEEDS="$1"
    write_register 'map(select(.name != $n))' --arg n "$1"
    printf 'temp-register: done %s\n' "$1" ;;
  list)
    [ $# = 0 ] || usage
    all="$(read_register)" || exit 2
    jq -r 'sort_by(.expires, .name) | .[] | [.name, .owner, .expires] | @tsv' <<<"$all" ;;
  check)
    [ $# = 0 ] || usage
    warn="${CM_TEMP_WARN_H:-24}"; [[ "$warn" =~ ^[0-9]{1,5}$ ]] || die "CM_TEMP_WARN_H must be whole hours"
    now="$(iso "${CM_NOW:-$(date -u +%Y-%m-%dT%H:%M:%SZ)}")" || die "CM_NOW is not a UTC time"
    all="$(read_register)" || exit 2
    due="$(jq -r --arg now "$now" --argjson warn "$warn" '(($now | fromdateiso8601) + $warn * 3600) as $soon
      | sort_by(.expires, .name) | .[] | select((.expires | fromdateiso8601) <= $soon)
      | "temp-register: \(if .expires <= $now then "EXPIRED" else "DUE" end) \(.name)"' <<<"$all")" || die "cannot check $FILE"
    [ -z "$due" ] || { printf '%s\n' "$due"; exit 1; } ;;
  *) usage ;;
esac

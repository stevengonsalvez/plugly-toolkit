#!/usr/bin/env bash
# cm-test: rm-cleanup (its EXIT trap rm -rf-s its own mktemp dir; CM_TEST_KEEP_TMP=1 keeps it)
# no-piped-quiet-grep.sh (test): no script in scripts/ puts an early-exit grep (-q, --quiet, --silent) behind a pipe. Under
# pipefail grep exits at the first match, the writer gets SIGPIPE and the pipeline reports a miss: a lost menu, busy mark or
# refusal line reads as "no". Read a here-string or a file, or drop -q and send the output to /dev/null so grep reads it all.
# The scan also joins a pipe at the end of a line to the next line, and its own cases prove it catches each shape.
#
#   scripts/test/no-piped-quiet-grep.sh       # exit 0 when no script has one
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
SCRIPTS="$(cd "$HERE/.." && pwd)"
PASS=0; FAIL=0
ok() { PASS=$((PASS + 1)); printf 'PASS %s\n' "$1"; }
bad() { FAIL=$((FAIL + 1)); printf 'FAIL %s\n' "$1"; [ -z "${2:-}" ] || printf '%s\n' "$2" | head -n 20; }

# piped_q <file>: the lines (comments dropped, a trailing pipe joined to the next line) where a pipe feeds a quiet grep
piped_q() {
  awk '
    /^[[:space:]]*#/ { next }
    { line = (carry != "" ? carry " " $0 : $0); carry = ""
      if (line ~ /\|[[:space:]]*$/ && line !~ /\|\|[[:space:]]*$/) { carry = line; next }
      print line }
    END { if (carry != "") print carry }' "$1" |
    grep -E '(^|[^|])\|[[:space:]]*grep +(-[A-Za-z-]+ +)*(-[A-Za-z]*q[A-Za-z]*|--quiet|--silent)( |$)' || true
}

T="$(mktemp -d "${TMPDIR:-/tmp}/cm-pipegrep.XXXXXX")" || exit 1
trap '[ "${CM_TEST_KEEP_TMP:-}" = 1 ] && echo "cm-test: CM_TEST_KEEP_TMP set, kept $T" >&2 || rm -rf -- "${T:?}"' EXIT

# the scan catches every shape
n=0
for shape in \
  'printf "%s\n" "$x" | grep -q foo' \
  'printf "%s\n" "$x" | grep -Eq "foo"' \
  'ps -p 1 -o args= | grep -qE foo' \
  'a | tail -n 1 | grep -qiE -- "$RE"' \
  'a | grep -i -q foo' \
  'a | grep --quiet foo' \
  'a | grep --silent foo' \
  'a |
   grep -q foo'; do
  n=$((n + 1)); printf '%s\n' "$shape" > "$T/shape$n.sh"
  if [ -n "$(piped_q "$T/shape$n.sh")" ]; then ok "the scan catches shape $n"; else bad "the scan misses shape $n: $shape"; fi
done
# and leaves the safe ones alone
n=0
for shape in \
  'grep -q foo "$f"' \
  'grep -q foo <<<"$x"' \
  'a | grep foo >/dev/null' \
  'a || grep -q foo "$f"' \
  'a | grep -c foo' \
  '# a | grep -q foo'; do
  n=$((n + 1)); printf '%s\n' "$shape" > "$T/safe$n.sh"
  if [ -z "$(piped_q "$T/safe$n.sh")" ]; then ok "the scan leaves safe shape $n alone"; else bad "the scan flags safe shape $n: $shape"; fi
done

# every script
for f in "$SCRIPTS"/*.sh; do
  hits="$(piped_q "$f")"
  if [ -z "$hits" ]; then ok "$(basename "$f"): no early-exit grep behind a pipe"; else bad "$(basename "$f"): early-exit grep behind a pipe" "$hits"; fi
done

printf '\n%s passed, %s failed\n' "$PASS" "$FAIL"
[ "$FAIL" = 0 ]

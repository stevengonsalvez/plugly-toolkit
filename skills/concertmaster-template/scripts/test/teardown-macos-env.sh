#!/usr/bin/env bash
# cm-test: rm-cleanup (its EXIT trap rm -rf-s its own mktemp dir; CM_TEST_KEEP_TMP=1 keeps it)
# teardown-macos-env.sh (#207): the process scan of teardown.sh reads a process's PLUGLY_TERMINAL_HANDLE from ps when its
# /proc environ is unreadable. On macOS that is `ps -E` (not `ps eww`), read only when the plain command is its prefix, as
# lane-health.sh does. The scan block is cut out of teardown.sh and run with stubbed uname, ps and lsof; pid 1 stands for a
# process whose /proc/<pid>/environ this user cannot read. Stubs only: no real macOS here.
#
#   scripts/test/teardown-macos-env.sh      # exit 0 when every case passes
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
TD="$HERE/../teardown.sh"
ROOT="$(mktemp -d "${TMPDIR:-/tmp}/cm-macos-env.XXXXXX")" || { echo "cannot create a temp dir" >&2; exit 1; }
[ -n "$ROOT" ] && [ -d "$ROOT" ] || { echo "temp dir missing" >&2; exit 1; }
trap '[ "${CM_TEST_KEEP_TMP:-}" = 1 ] && echo "cm-test: CM_TEST_KEEP_TMP set, kept $ROOT" >&2 || rm -rf -- "${ROOT:?}"' EXIT
[ -r /proc/1/environ ] && { echo "SKIP: /proc/1/environ is readable (running as root?)"; exit 0; }
PASS=0; FAIL=0
check() { if [ "$2" = "$3" ]; then PASS=$((PASS + 1)); printf 'PASS %s\n' "$1"; else FAIL=$((FAIL + 1)); printf 'FAIL %s: got "%s" want "%s"\n' "$1" "$2" "$3"; fi; }
mkdir -p "$ROOT/bin" "$ROOT/wt"
# the scan text, as teardown.sh holds it: the SCAN='...' assignment is evaluated here, so its quoting is resolved as in teardown.sh
awk '/^  SCAN=.wt=\$1/{f=1} f{print} f && /^list \| while read/{exit}' "$TD" > "$ROOT/scan-assign.sh"
SCAN=""; eval "$(cat "$ROOT/scan-assign.sh")"; printf '%s\n' "$SCAN" > "$ROOT/scan.sh"
[ -s "$ROOT/scan.sh" ] || { echo "FAIL could not cut the scan out of teardown.sh"; exit 1; }
cat > "$ROOT/bin/lsof" <<S
#!/bin/sh
printf 'p1\ncinit\nn$ROOT/wt\n'
S
cat > "$ROOT/bin/uname" <<'S'
#!/bin/sh
echo "${STUB_UNAME:-Linux}"
S
# ps: `ps eww ...` is the Linux form and shows nothing useful on this stub macOS; `ps -E -ww` shows the environment after the command
cat > "$ROOT/bin/ps" <<'S'
#!/bin/sh
case "$*" in
  *eww*) [ -n "$STUB_EWW" ] && printf '%s\n' "$STUB_EWW" ;;
  *-E*)  [ -n "$STUB_E" ] && printf '%s\n' "$STUB_E" ;;
  *-ww*) printf '%s\n' "${STUB_PLAIN-/usr/bin/sleep 5}"; [ -n "${STUB_PLAIN_FAIL:-}" ] && exit 1; exit 0 ;;
esac
exit 0
S
chmod +x "$ROOT/bin/lsof" "$ROOT/bin/uname" "$ROOT/bin/ps"
scan() { env PATH="$ROOT/bin:$PATH" "$@" bash "$ROOT/scan.sh" "$ROOT/wt" 2>/dev/null; }
# on this stub macOS only ps -E shows the environment; the scan must find the handle
OUT="$(scan STUB_UNAME=Darwin STUB_E="/usr/bin/sleep 5 PLUGLY_TERMINAL_HANDLE=term_mac_1 PATH=/usr/bin" STUB_EWW="")"
check "macOS: the handle is read through ps -E" "$OUT" "$(printf '1\tinit\tterm_mac_1')"
# an environment that does not start with the plain command is not trusted: no handle, so teardown refuses (fail safe)
OUT="$(scan STUB_UNAME=Darwin STUB_E="other PLUGLY_TERMINAL_HANDLE=term_mac_1")"
check "macOS: a ps -E line that does not start with the plain command gives no handle" "$OUT" "$(printf '1\tinit\t')"
# round 1 (#207): the handle's name only in the ARGUMENTS of the process is not its environment
H="PLUGLY_TERMINAL_HANDLE=term_x"
OUT="$(scan STUB_UNAME=Darwin STUB_PLAIN="/usr/bin/sleep 5 $H" STUB_E="/usr/bin/sleep 5 $H PATH=/usr/bin")"
check "macOS: the handle's name in the plain command only (an argument) gives no handle" "$OUT" "$(printf '1\tinit\t')"
OUT="$(scan STUB_UNAME=Darwin STUB_PLAIN="" STUB_E="/usr/bin/sleep 5 $H")"
check "macOS: an empty plain command gives no handle (the empty prefix must not match)" "$OUT" "$(printf '1\tinit\t')"
OUT="$(scan STUB_UNAME=Darwin STUB_PLAIN_FAIL=1 STUB_E="/usr/bin/sleep 5 $H")"
check "macOS: a plain ps that prints a command but fails gives no handle" "$OUT" "$(printf '1\tinit\t')"
OUT="$(scan STUB_UNAME=Darwin STUB_E="$(printf '/usr/bin/sleep 5 PATH=/usr/bin\nX=1 %s' "$H")")"
check "macOS: a newline in the ps text gives no handle" "$OUT" "$(printf '1\tinit\t')"
OUT="$(scan STUB_UNAME=Darwin STUB_E="/usr/bin/sleep 5 $H PATH=/usr/bin PLUGLY_TERMINAL_HANDLE=term_y")"
check "macOS: two handle words give no handle (the teardown refuses)" "$OUT" "$(printf '1\tinit\t')"
OUT="$(scan STUB_UNAME=Linux STUB_EWW="sleep 5 $H A=b PLUGLY_TERMINAL_HANDLE=term_y")"
check "Linux ps eww: two handle words give no handle" "$OUT" "$(printf '1\tinit\t')"

# Linux keeps ps eww
OUT="$(scan STUB_UNAME=Linux STUB_EWW="sleep 5 PLUGLY_TERMINAL_HANDLE=term_lin_1")"
check "Linux: the handle is still read through ps eww" "$OUT" "$(printf '1\tinit\tterm_lin_1')"
# nothing readable: an empty handle (teardown refuses a process with no handle)
OUT="$(scan STUB_UNAME=Darwin)"
check "macOS: no environment shown gives no handle" "$OUT" "$(printf '1\tinit\t')"
printf '\n%s passed, %s failed\n' "$PASS" "$FAIL"
[ "$FAIL" = 0 ]

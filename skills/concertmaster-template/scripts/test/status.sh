#!/usr/bin/env bash
# The /cm-status page rules (scripts/status/): the colours, "a merged change is never green", Not sorted, the version
# lookup for squash merges and release branches, the folding of lists and versions, the chat and explain forms.
# Made-up data only; node's own test runner does the work and this wrapper turns its result into PASS/FAIL lines.
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
command -v node >/dev/null 2>&1 || { echo "SKIP status (no node)"; exit 0; }
out="$(node --test "$HERE/../status/status.test.mjs" 2>&1)"; rc=$?
printf '%s\n' "$out" | grep -E '^(not ok|# (tests|pass|fail))' | sed 's/^not ok/FAIL/'
if [ "$rc" -eq 0 ]; then echo "PASS status page rules"; else echo "FAIL status page rules"; printf '%s\n' "$out" | tail -40; exit 1; fi

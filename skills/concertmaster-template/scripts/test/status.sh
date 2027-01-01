#!/usr/bin/env bash
# cm-test: rm-cleanup (its EXIT trap rm -rf-s its own mktemp dir; CM_TEST_KEEP_TMP=1 keeps it)
# The /cm-status page rules (scripts/status/): the colours, "a merged change is never green", Not sorted, the version
# lookup for squash merges and release branches, the folding of lists and versions, the chat and explain forms.
# Made-up data only; node's own test runner does the work and this wrapper turns its result into PASS/FAIL lines.
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
command -v node >/dev/null 2>&1 || { echo "SKIP status (no node)"; exit 0; }
out="$(node --test "$HERE/../status/status.test.mjs" 2>&1)"; rc=$?
printf '%s\n' "$out" | grep -E '^(not ok|# (tests|pass|fail))' | sed 's/^not ok/FAIL/'
if [ "$rc" -eq 0 ]; then echo "PASS status page rules"; else echo "FAIL status page rules"; printf '%s\n' "$out" | tail -40; exit 1; fi

# A ledger of another project is refused before anything is read or written (exit 3).
home="$(mktemp -d "${TMPDIR:-/tmp}/cm-status-guard.XXXXXX")"
trap '[ "${CM_TEST_KEEP_TMP:-}" = 1 ] && echo "cm-test: CM_TEST_KEEP_TMP set, kept $home" >&2 || rm -rf -- "${home:?}"' EXIT
printf '{"project":"other-project"}\n' > "$home/ledger.json"
CM_HOME="$home" CM_PROJECT_ID="this-project" CM_FEATURES="$HERE/../../features.example.yaml" "$HERE/../status.sh" chat >/dev/null 2>"$home/err"; rc=$?
if [ "$rc" -eq 3 ] && grep -q REFUSED "$home/err" && [ ! -d "$home/status" ]; then echo "PASS a ledger of another project is refused"; else echo "FAIL a ledger of another project is refused (exit $rc)"; cat "$home/err"; exit 1; fi

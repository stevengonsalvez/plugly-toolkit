#!/usr/bin/env bash
# status.sh: the /cm-status command. Thin: it finds the config and the state directory, turns features.yaml into json,
# and hands over to scripts/status/run.mjs. Everything else (facts, colours, words) is in scripts/status/.
#
#   scripts/status.sh page [--publish] [--save] [--out <file>]   build the page; checks it with `plugly item check`;
#                                                                publishes (one living item) only with --publish
#   scripts/status.sh chat                                       the short form as text
#   scripts/status.sh explain <feature>                          a page of its own for one feature
#   scripts/status.sh words [--limit n]                          write the missing sentences once and store them
#   scripts/status.sh detail [args]                              the view by computer (scripts/cm-status.sh), for faults
#
# Config: $CM_FEATURES, or features.yaml beside this skill, or $CM_HOME/features.yaml (HOW-TO-ADOPT-STATUS.md).
# Needs: node 20+, yq, gh and git for the collector. Runtime is under a minute; no build.
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=SCRIPTDIR/lib.sh
. "$HERE/lib.sh"

mode="${1:-page}"
[ $# -gt 0 ] && shift
case "$mode" in
  detail) exec "$HERE/cm-status.sh" "$@" ;;
  page|chat|explain|words) ;;
  -h|--help) awk 'NR > 1 { if (!/^#/) exit; sub(/^# ?/, ""); print }' "$0"; exit 0 ;;
  *) cm_warn "status.sh: unknown mode: $mode"; exit 2 ;;
esac
for t in node yq; do command -v "$t" >/dev/null 2>&1 || { cm_warn "status.sh: missing dependency: $t"; exit 1; }; done

# A ledger of another project is never read (cm_ledger_guard, lib.sh): exit 3 with the reason.
cm_ledger_guard "$CM_HOME/ledger.json" || exit 3

CONF="${CM_FEATURES:-}"
for f in "$HERE/../features.yaml" "$CM_HOME/features.yaml"; do [ -n "$CONF" ] && break; [ -r "$f" ] && CONF="$f"; done
[ -r "$CONF" ] || { cm_warn "status.sh: no features.yaml (see HOW-TO-ADOPT-STATUS.md)"; exit 1; }
# The config as json stays with this run: a file under $CM_HOME would be shared with a run that starts meanwhile.
CONF_JSON="$(yq -o=json '.' "$CONF")" || { cm_warn "status.sh: $CONF is not valid yaml"; exit 1; }

# the git clone the history is read from: the one this skill sits in, unless features.yaml names another
CHECKOUT="$(jq -r '.repos[0].checkout // empty' <<<"$CONF_JSON")"
[ -n "$CHECKOUT" ] || CHECKOUT="$(git -C "$HERE" rev-parse --show-toplevel 2>/dev/null || true)"

# the CLI that carries rich items and paired computers: features.yaml `cli`, else the fleet CLI of the project; the collector calls it for paired computers and rich items
CM_STATUS_CLI="$(jq -r '.cli // empty' <<<"$CONF_JSON")"
[ -n "$CM_STATUS_CLI" ] || CM_STATUS_CLI="$(cm_cli)" || exit 2
export CM_STATUS_CLI
exec node "$HERE/status/run.mjs" "$mode" "$@" --config <(printf '%s' "$CONF_JSON") --home "$CM_HOME" ${CHECKOUT:+--checkout "$CHECKOUT"}

#!/usr/bin/env bash
# fleet-install: bring a host to the toolkit's skills, agents, hooks, plugins and MCP servers.
#   one path: apm install -g, from apm/apm.yml (a wrapper around the root package, apm.yml)
# Usage: scripts/fleet-install.sh [--dry-run]
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DRY=0
while [ $# -gt 0 ]; do
  case "$1" in
    --dry-run) DRY=1 ;;
    -h|--help) sed -n '2,5p' "$0"; exit 0 ;;
    *) echo "unknown arg: $1" >&2; exit 2 ;;
  esac
  shift
done
command -v apm >/dev/null || { echo "fleet-install: apm is required" >&2; exit 1; }

# apm reads one manifest, ~/.apm/apm.yml; keep a backup when replacing a different one.
src="$ROOT/apm/apm.yml" dst="$HOME/.apm/apm.yml"
[ "$DRY" = 1 ] && { echo "+ install $src as $dst, then apm install -g"; exit 0; }
mkdir -p "$HOME/.apm"
if [ -f "$dst" ] && ! cmp -s "$src" "$dst"; then cp -p "$dst" "$dst.bak-$(date +%Y%m%d%H%M)"; fi
# apm 0.29.0 can fail a re-run with "Content hash mismatch" on the root package (its plugin normalization
# rewrites apm.yml in apm_modules); --update re-fetches and recovers.
cp "$src" "$dst" && { apm install -g || apm install -g --update; }

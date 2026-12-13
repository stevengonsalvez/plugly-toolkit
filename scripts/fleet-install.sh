#!/usr/bin/env bash
# fleet-install: bring a host to the toolkit's skills, agents, hooks, plugins and MCP servers.
#   1. apm install -g, from apm/apm.yml (a wrapper around the root package, apm.yml)
#   2. native 'claude plugin install' for the Claude plugins apm does not install (external-dependencies.yaml)
# Usage: scripts/fleet-install.sh [--dry-run] [--migrate-native] [--plugins none] [--ref <sha>|none]
#   --ref <sha>       install the root package at this commit (default: this checkout's HEAD; none tracks main)
#   --migrate-native  uninstall native copies of plugins that apm now installs (they would double the hooks)
#   --plugins none    skip step 2. Other --plugins values are deprecated and ignored (apm always installs its share).
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DRY=0 MIGRATE=0 NATIVE=1 REF=
pinned_src=
trap 'rm -f "$pinned_src"' EXIT
die() { echo "fleet-install: $*" >&2; exit 1; }
while [ $# -gt 0 ]; do
  case "$1" in
    --dry-run) DRY=1 ;;
    --migrate-native) MIGRATE=1 ;;
    --ref) [ $# -ge 2 ] || { echo "fleet-install: --ref needs a value" >&2; exit 2; }; REF="$2"; shift ;;
    --plugins)
      [ $# -ge 2 ] || { echo "fleet-install: --plugins needs a value" >&2; exit 2; }
      echo "fleet-install: --plugins is deprecated; apm installs its plugins and the rest are installed natively. Ignoring '$2'$([ "$2" = none ] && echo ' (none still skips native plugins)')." >&2
      [ "$2" = none ] && NATIVE=0
      shift ;;
    -h|--help) sed -n '2,9p' "$0"; exit 0 ;;
    *) echo "unknown arg: $1" >&2; exit 2 ;;
  esac
  shift
done
for c in apm yq jq; do command -v "$c" >/dev/null || die "$c is required"; done
HAVE_CLAUDE=0; command -v claude >/dev/null && HAVE_CLAUDE=1

# Does the root apm.yml install this Claude plugin? name, marketplace repo (owner/repo).
apm_covers() {
  local name="$1" mkt="${2//./\\.}" m="$ROOT/apm.yml"
  grep -Eq "^[[:space:]]*-[[:space:]]+${mkt}/plugins/${name}([#[:space:]]|$)" "$m" && return 0
  grep -Eq "^[[:space:]]*-[[:space:]]+${mkt}([#[:space:]]|$)" "$m" && return 0
  grep -E "^[[:space:]]*-[[:space:]]+${mkt}/" "$m" | grep -qv '/plugins/'
}
plugin_rows() { yq -o=json '."claude-plugins"' "$ROOT/external-dependencies.yaml" | jq -r '.[]|select(.marketplace_id!=null)|[.name,.marketplace,.marketplace_id]|@tsv'; }

# 1. Native copies of plugins apm now installs would run their hooks twice (godmode SessionStart x2).
dups=()
if [ "$HAVE_CLAUDE" = 1 ]; then
  while IFS=$'\t' read -r id path; do
    name="${id%@*}"
    while IFS=$'\t' read -r pname pmkt _; do
      [ "$pname" = "$name" ] && apm_covers "$pname" "$pmkt" && [ -e "$path/hooks/hooks.json" ] && dups+=("$id")
    done < <(plugin_rows)
  done < <(claude plugin list --json 2>/dev/null | jq -r '.[]|select(.scope=="user")|[.id,.installPath]|@tsv' | sort -u)
fi
if [ "${#dups[@]}" -gt 0 ]; then
  if [ "$MIGRATE" = 1 ] && [ "$DRY" != 1 ]; then
    for id in "${dups[@]}"; do claude plugin uninstall "$id" --scope user || die "could not uninstall $id"; done
  else
    echo "fleet-install: these native plugins also come from apm and would register their hooks twice:" >&2
    printf '  claude plugin uninstall %s\n' "${dups[@]}" >&2
    if [ "$DRY" = 1 ]; then echo "fleet-install: (dry run) continuing" >&2; else die "uninstall them, or re-run with --migrate-native"; fi
  fi
fi

# 2. apm reads one manifest, ~/.apm/apm.yml. Back it up (unique, verified), swap it in atomically, roll back on failure.
[ -n "$REF" ] || REF="$(git -C "$ROOT" rev-parse HEAD 2>/dev/null || echo none)"
case "$REF" in none) ;; *) [[ "$REF" =~ ^[0-9a-f]{40}$ ]] || die "--ref must be a full 40-hex commit sha or none" ;; esac
src="$ROOT/apm/apm.yml" dst="$HOME/.apm/apm.yml" bak="" had=0
if [ "$REF" != none ]; then
  pinned_src="$(mktemp)" && src="$pinned_src" && sed "s|^\(    - stevengonsalvez/plugly-toolkit\)\$|\1#$REF|" "$ROOT/apm/apm.yml" >"$src" || die "cannot pin the wrapper"
  grep -q "plugly-toolkit#$REF" "$src" || die "could not pin apm/apm.yml to $REF"
fi
if [ "$DRY" = 1 ]; then
  echo "+ install $src as $dst, then apm install -g"
else
  { [ ! -L "$dst" ] && [ ! -L "$HOME/.apm" ]; } || die "$dst (or its directory) is a symlink; refusing to replace it"
  mkdir -p "$HOME/.apm" || die "cannot create $HOME/.apm"
  [ -e "$dst" ] && had=1
  if [ "$had" = 1 ] && ! cmp -s "$src" "$dst"; then
    bak="$(mktemp "$dst.bak-$(date +%Y%m%d%H%M%S).XXXXXX")" || die "cannot create a backup file for $dst"
    { cp -p "$dst" "$bak" && cmp -s "$dst" "$bak"; } || die "backup of $dst failed; manifest left untouched"
  fi
  new="$(mktemp "$dst.new.XXXXXX")" || die "cannot stage the new manifest"
  { cp "$src" "$new" && mv -f "$new" "$dst"; } || { rm -f "$new"; die "could not install $dst"; }
  restore() {
    if [ -n "$bak" ]; then
      cp -p "$bak" "$dst.rollback.$$" && mv -f "$dst.rollback.$$" "$dst" && echo "fleet-install: restored $dst from $bak" >&2
    elif [ "$had" = 0 ]; then rm -f "$dst"; fi
  }
  log="$(mktemp)"
  apm install -g 2>&1 | tee "$log"; rc=${PIPESTATUS[0]}
  if [ "$rc" != 0 ]; then
    # apm 0.29.0 re-fetches and fails its own integrity check on the root package (its plugin
    # normalization rewrites apm.yml in apm_modules). Retry with --update only when that is the sole mismatch.
    keys="$(tr '\n' ' ' <"$log" | sed 's/  */ /g' | grep -oE 'Content hash mismatch for [^ :]+' | sed 's/.* //' | sort -u)"
    if [ "$keys" = "stevengonsalvez/plugly-toolkit" ]; then
      echo "fleet-install: known root-package hash mismatch, retrying with --update" >&2
      apm install -g --update; rc=$?
    fi
  fi
  rm -f "$log"
  [ "$rc" = 0 ] || { restore; die "apm install -g failed (exit $rc)"; }
fi

# 3. Claude plugins apm does not install, natively (caveman, ponytail, egm, reflect, ...).
[ "$NATIVE" = 1 ] || exit 0
if [ "$HAVE_CLAUDE" = 0 ]; then echo "fleet-install: claude not installed, skipping native plugins" >&2; exit 0; fi
fail=0
while IFS=$'\t' read -r name mkt id; do
  apm_covers "$name" "$mkt" && continue
  if [ "$DRY" = 1 ]; then echo "+ claude plugin marketplace add $mkt"; echo "+ claude plugin install $name@$id"; continue; fi
  claude plugin marketplace add "$mkt" >/dev/null 2>&1 || true   # already added is fine
  claude plugin install "$name@$id" || { echo "fleet-install: $name@$id failed" >&2; fail=$((fail+1)); }
done < <(plugin_rows)
[ "$fail" = 0 ] || die "$fail native plugin install(s) failed"

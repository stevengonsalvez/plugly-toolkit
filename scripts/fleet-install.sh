#!/usr/bin/env bash
# fleet-install: bring a host to the toolkit's skills, agents, hooks, plugins and MCP servers.
#   1. apm install -g, from apm/apm.yml (a wrapper around the root package, apm.yml), pinned to --ref
#   2. native 'claude plugin install' for the Claude plugins apm does not install (external-dependencies.yaml)
# Usage: scripts/fleet-install.sh [--dry-run] [--migrate-native] [--plugins none] [--ref <sha>]
#   --ref <sha>       full 40-hex commit of this checkout to install (default: this checkout's HEAD). The manifests that
#                     decide what apm installs and what stays native are read from that commit, not from the work tree.
#   --migrate-native  uninstall user-scope native copies of plugins that apm now installs: those with hooks (they would run twice)
#                     and skill-only ones (every skill would exist twice). Without it, hooks copies abort the run and skill-only copies warn.
#   --plugins none    skip step 2. Other --plugins values are deprecated and ignored (apm always installs its share).
# One run at a time (flock on ~/.apm/.fleet-install.lock). If apm fails, or the run is interrupted, the previous
# ~/.apm/apm.yml is restored, any native plugin this run removed is installed again, and ~/.claude/plugins/installed_plugins.json
# is put back from the copy taken before the first uninstall.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DRY=0 MIGRATE=0 NATIVE=1 REF=
work="" txn=0 committed=0 swapped=0 had=0 bak="" dst="" removed=() pbak="" pdst="$HOME/.claude/plugins/installed_plugins.json"
die() { echo "fleet-install: $*" >&2; exit 1; }

rollback() {
  echo "fleet-install: rolling back" >&2
  if [ -n "$bak" ]; then
    local tmp; tmp="$(mktemp "$dst.rollback.XXXXXX")" && cp -p "$bak" "$tmp" && mv -f "$tmp" "$dst" \
      && echo "fleet-install: restored $dst from $bak" >&2 || echo "fleet-install: could not restore $dst; the previous copy is $bak" >&2
  elif [ "$had" = 0 ] && [ "$swapped" = 1 ]; then rm -f "$dst"; fi
  if [ "${#removed[@]}" -gt 0 ]; then
    local id
    for id in "${removed[@]}"; do
      claude plugin install "$id" --scope user >&2 || echo "fleet-install: could not reinstall $id; run: claude plugin install $id --scope user" >&2
    done
  fi
  if [ -n "$pbak" ]; then
    local ptmp; ptmp="$(mktemp "$pdst.rollback.XXXXXX")" && cp -p "$pbak" "$ptmp" && mv -f "$ptmp" "$pdst" \
      && echo "fleet-install: restored $pdst from $pbak" >&2 || echo "fleet-install: could not restore $pdst; the previous copy is $pbak" >&2
  fi
}
cleanup() {
  local rc=$?
  trap - EXIT INT TERM HUP
  if [ "$txn" = 1 ] && [ "$committed" = 0 ]; then rollback; fi
  [ -z "$work" ] || rm -rf -- "$work"
  exit "$rc"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP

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
    -h|--help) sed -n '2,14p' "$0"; exit 0 ;;
    *) echo "unknown arg: $1" >&2; exit 2 ;;
  esac
  shift
done
for c in apm yq jq git; do command -v "$c" >/dev/null || die "$c is required"; done
[ "$DRY" = 1 ] || command -v flock >/dev/null || die "flock is required (util-linux; brew install flock on macOS)"
HAVE_CLAUDE=0; command -v claude >/dev/null && HAVE_CLAUDE=1

# --- the selected ref: validate it, then read every manifest from that commit ---------------------------------
[ -n "$REF" ] || REF="$(git -C "$ROOT" rev-parse HEAD 2>/dev/null)" || die "not a git checkout: pass --ref <40-hex commit>"
[[ "$REF" =~ ^[0-9a-f]{40}$ ]] || die "--ref must be a full 40-hex commit sha, got '$REF'"
git -C "$ROOT" cat-file -e "$REF^{commit}" 2>/dev/null || die "commit $REF is not in $ROOT; fetch it first (git fetch origin $REF)"
work="$(mktemp -d)" || die "cannot create a temp dir"
for f in apm.yml external-dependencies.yaml apm/apm.yml; do
  mkdir -p "$work/$(dirname "$f")" && git -C "$ROOT" show "$REF:$f" >"$work/$f" 2>/dev/null || die "$f does not exist at $REF"
done
# The wrapper's own dependency is the one entry committed unpinned: it is pinned here, to the ref being installed.
sed "s|^\(    - stevengonsalvez/plugly-toolkit\)\$|\1#$REF|" "$work/apm/apm.yml" >"$work/wrapper.yml" || die "cannot pin the wrapper"
grep -q "^    - stevengonsalvez/plugly-toolkit#$REF\$" "$work/wrapper.yml" || die "could not pin apm/apm.yml to $REF"

# What the root manifest installs through apm, lower-cased, refs stripped: owner/repo[/path] per line.
yq -o=json '.dependencies.apm // []' "$work/apm.yml" >"$work/deps.json" && jq -e 'type=="array"' "$work/deps.json" >/dev/null \
  || die "cannot read dependencies.apm from apm.yml at $REF"
jq -r '.[]|strings|sub("#.*$";"")|ascii_downcase' "$work/deps.json" >"$work/covered.txt" || die "cannot parse dependencies.apm"
# Claude plugins: name, marketplace repo, marketplace id, legacy marketplace id, "skills" when apm_skills_only (apm installs
# the skill folders and the plugin is not installed), apm dependency that installs the plugin ("-" = none: native). Only an explicit apm_dependency counts; a sibling skill dependency never does.
yq -o=json '."claude-plugins"' "$work/external-dependencies.yaml" >"$work/plugins.json" && jq -e 'type=="array"' "$work/plugins.json" >/dev/null \
  || die "cannot read claude-plugins from external-dependencies.yaml at $REF"
jq -r '.[]|select(.marketplace_id!=null)|[.name,.marketplace,.marketplace_id,(.legacy_marketplace_id//"-"),(if .apm_skills_only then "skills" else "-" end),((.apm_dependency//"-")|ascii_downcase)]|@tsv' "$work/plugins.json" >"$work/plugins.tsv" \
  || die "cannot parse claude-plugins"
apm_has() { [ "$1" != "-" ] && grep -qxF -- "$1" "$work/covered.txt"; }

# --- 1. native copies of plugins apm now installs: hooks would run twice, skills would exist twice -------------------
# A duplicate is matched by FULL plugin id (name@marketplace, plus the pre-rename marketplace id), never by bare name.
# Candidates, all read from the selected ref: a plugin whose apm_dependency apm installs, an apm_skills_only plugin
# (apm ships its skill folders), and each plugins/<name> of this repo that apm.yml installs (in this repo's marketplaces).
# "hooks": a native copy shipping hooks that apm installs too. "skills": every other copy, which only doubles skills.
cand="$work/cand.tsv"; : >"$cand"
while IFS=$'\t' read -r pname pmkt pid plid pskills pdep; do
  if [ "$pskills" = skills ]; then kind=skills; elif apm_has "$pdep"; then kind=hooks; else continue; fi
  printf '%s@%s\t%s\n' "$pname" "$pid" "$kind" >>"$cand"
  [ "$plid" = "-" ] || printf '%s@%s\t%s\n' "$pname" "$plid" "$kind" >>"$cand"
done <"$work/plugins.tsv"
own_ids="$(jq -r '.[]|select(.marketplace=="stevengonsalvez/plugly-toolkit" and .marketplace_id!=null)|.marketplace_id,.legacy_marketplace_id|strings' "$work/plugins.json" | sort -u)"
while IFS= read -r dep; do
  n="${dep#stevengonsalvez/plugly-toolkit/plugins/}"; [ "$n" != "$dep" ] && [ -n "$n" ] && [[ "$n" != */* ]] || continue
  for m in $own_ids; do printf '%s@%s\thooks\n' "$n" "$m" >>"$cand"; done
done <"$work/covered.txt"
awk '!seen[$0]++' "$cand" >"$cand.u" && mv -f "$cand.u" "$cand"   # dedupe, keeping manifest order
hook_dups=() skill_dups=() other_dups=() other_skill_dups=()
if [ "$HAVE_CLAUDE" = 1 ]; then
  listing="$(claude plugin list --json 2>/dev/null)" || die "claude plugin list --json failed: cannot tell whether native plugins would double what apm installs"
  jq -e 'type=="array" and all(.[]; type=="object" and (.id|type=="string") and (.scope|type=="string"))' <<<"$listing" >/dev/null \
    || die "claude plugin list --json returned something unexpected: cannot check for duplicate plugins"
  while IFS=$'\t' read -r id kind; do
    while IFS=$'\t' read -r scope path proj; do
      has_hooks=0; [ "$kind" = hooks ] && [ -e "$path/hooks/hooks.json" ] && has_hooks=1
      if [ "$scope" = user ]; then
        if [ "$has_hooks" = 1 ]; then hook_dups+=("$id"); else skill_dups+=("$id"); fi
      else
        if [ "$has_hooks" = 1 ]; then other_dups+=("$id"$'\t'"$scope"$'\t'"$proj"); else other_skill_dups+=("$id"$'\t'"$scope"$'\t'"$proj"); fi
      fi
    done < <(jq -r --arg id "$id" '.[]|select(.id==$id)|[.scope,(.installPath//"-"),(.projectPath//"-")]|@tsv' <<<"$listing")
  done <"$cand"
fi
scoped_cmd() { # <id> <scope> <project|->
  if [ "$3" != "-" ]; then echo "  (cd $3 && claude plugin uninstall $1 --scope $2)"
  else echo "  claude plugin uninstall $1 --scope $2   # run it in the project that installed it"; fi
}
if [ "${#other_skill_dups[@]}" -gt 0 ]; then
  echo "fleet-install: warning: these plugins are also installed outside user scope, and apm now installs their skills, so each skill exists twice there:" >&2
  for d in "${other_skill_dups[@]}"; do IFS=$'\t' read -r id scope proj <<<"$d"; scoped_cmd "$id" "$scope" "$proj" >&2; done
fi
if [ "${#other_dups[@]}" -gt 0 ]; then
  echo "fleet-install: these plugins are also installed outside user scope, and apm now installs them with the same hooks:" >&2
  for d in "${other_dups[@]}"; do IFS=$'\t' read -r id scope proj <<<"$d"; scoped_cmd "$id" "$scope" "$proj" >&2; done
  if [ "$DRY" = 1 ]; then echo "fleet-install: (dry run) continuing" >&2; else die "uninstall them first: --migrate-native only removes user-scope copies"; fi
fi
if [ "${#hook_dups[@]}" -gt 0 ] || [ "${#skill_dups[@]}" -gt 0 ]; then
  if [ "$DRY" = 1 ]; then
    echo "fleet-install: (dry run) native user-scope duplicates of what apm installs:" >&2
    for id in ${hook_dups[@]+"${hook_dups[@]}"}; do echo "  claude plugin uninstall $id --scope user   # hooks" >&2; done
    for id in ${skill_dups[@]+"${skill_dups[@]}"}; do echo "  claude plugin uninstall $id --scope user   # skills only" >&2; done
    if [ "$MIGRATE" = 1 ]; then echo "fleet-install: (dry run) --migrate-native would run the commands above" >&2
    elif [ "${#hook_dups[@]}" -gt 0 ]; then echo "fleet-install: (dry run) without --migrate-native a hooks duplicate aborts the run; continuing" >&2
    else echo "fleet-install: (dry run) without --migrate-native skills-only duplicates only warn; continuing" >&2; fi
  elif [ "$MIGRATE" = 0 ]; then
    if [ "${#skill_dups[@]}" -gt 0 ]; then
      echo "fleet-install: warning: these native plugins also come from apm, so each of their skills exists twice (re-run with --migrate-native to remove them):" >&2
      printf '  claude plugin uninstall %s --scope user\n' "${skill_dups[@]}" >&2
    fi
    if [ "${#hook_dups[@]}" -gt 0 ]; then
      echo "fleet-install: these native plugins also come from apm and would register their hooks twice:" >&2
      printf '  claude plugin uninstall %s --scope user\n' "${hook_dups[@]}" >&2
      die "uninstall them, or re-run with --migrate-native"
    fi
  fi
fi

# --- 2. apm reads one manifest, ~/.apm/apm.yml: lock, back it up, remove doubled natives, swap it in, install ---------
src="$work/wrapper.yml" dst="$HOME/.apm/apm.yml"
if [ "$DRY" = 1 ]; then
  echo "+ install the wrapper pinned to $REF as $dst, then apm install -g"
else
  { [ ! -L "$HOME/.apm" ] && [ ! -L "$dst" ]; } || die "$dst (or its directory) is a symlink; refusing to replace it"
  mkdir -p "$HOME/.apm" || die "cannot create $HOME/.apm"
  lock="$HOME/.apm/.fleet-install.lock"
  [ ! -L "$lock" ] || die "$lock is a symlink; refusing to use it"
  exec 9>"$lock" || die "cannot open $lock"
  flock -n 9 || die "another fleet-install is running (lock: $lock)"
  [ -e "$dst" ] && had=1
  if [ "$had" = 1 ] && ! cmp -s "$src" "$dst"; then
    bak="$(mktemp "$dst.bak-$(date +%Y%m%d%H%M%S).XXXXXX")" || die "cannot create a backup file for $dst"
    { cp -p "$dst" "$bak" && cmp -s "$dst" "$bak"; } || die "backup of $dst failed; manifest left untouched"
  fi
  new="$(mktemp "$dst.new.XXXXXX")" || die "cannot stage the new manifest"
  cp "$src" "$new" || { rm -f "$new"; die "cannot stage the new manifest"; }
  txn=1
  if [ "$MIGRATE" = 1 ] && [ "$(( ${#hook_dups[@]} + ${#skill_dups[@]} ))" -gt 0 ]; then
    # Claude Code's own record of installed plugins: copy it first, so a failed run can put it back exactly.
    if [ -e "$pdst" ]; then
      { [ ! -L "$pdst" ] && [ ! -L "$(dirname "$pdst")" ]; } || die "$pdst (or its directory) is a symlink; refusing to back it up or restore it"
      pbak="$(mktemp "$pdst.bak-$(date +%Y%m%d%H%M%S).XXXXXX")" || die "cannot create a backup file for $pdst"
      { cp -p "$pdst" "$pbak" && cmp -s "$pdst" "$pbak"; } || { rm -f "$pbak"; pbak=""; die "backup of $pdst failed; nothing was uninstalled"; }
      echo "fleet-install: backed up $pdst to $pbak" >&2
    fi
    for id in ${hook_dups[@]+"${hook_dups[@]}"} ${skill_dups[@]+"${skill_dups[@]}"}; do
      claude plugin uninstall "$id" --scope user || die "could not uninstall $id"
      removed+=("$id")
    done
  fi
  mv -f "$new" "$dst" || { rm -f "$new"; die "could not install $dst"; }
  swapped=1
  log="$work/apm.log"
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
  [ "$rc" = 0 ] || die "apm install -g failed (exit $rc)"
  committed=1
fi

# --- 3. Claude plugins apm does not install, natively (caveman, ponytail, egm, plugly-memory, ...) --------------------------
[ "$NATIVE" = 1 ] || exit 0
if [ "$HAVE_CLAUDE" = 0 ]; then echo "fleet-install: claude not installed, skipping native plugins" >&2; exit 0; fi
fail=0
while IFS=$'\t' read -r name mkt id _ skills dep; do
  apm_has "$dep" && continue
  [ "$skills" = skills ] && continue   # apm installs its skill folders; the plugin adds no hooks or MCP we need
  if [ "$DRY" = 1 ]; then echo "+ claude plugin marketplace add $mkt"; echo "+ claude plugin install $name@$id"; continue; fi
  claude plugin marketplace add "$mkt" >/dev/null 2>&1 || true   # already added is fine
  claude plugin install "$name@$id" || { echo "fleet-install: $name@$id failed" >&2; fail=$((fail+1)); }
done <"$work/plugins.tsv"
[ "$fail" = 0 ] || die "$fail native plugin install(s) failed"

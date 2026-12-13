#!/usr/bin/env bash
# fleet-install: bring a host to the toolkit's skills, agents, hooks, plugins and MCP servers.
#   1. apm install -g, from apm/apm.yml (a wrapper around the root package, apm.yml), pinned to --ref
#   2. native 'claude plugin install' for the Claude plugins apm does not install (external-dependencies.yaml)
# Usage: scripts/fleet-install.sh [--dry-run] [--migrate-native] [--plugins none] [--ref <sha>]
#   --ref <sha>       full 40-hex commit of this checkout to install (default: this checkout's HEAD). The manifests that
#                     decide what apm installs and what stays native are read from that commit, not from the work tree.
#   --migrate-native  uninstall user-scope native copies that apm fully replaces: copies whose hooks apm installs too (they would
#                     run twice) and skill-only copies where apm installs EVERY skill the copy ships and the copy has no hooks, MCP
#                     servers or commands. Anything else is printed with the exact command and left alone. Without it, a hooks
#                     copy aborts the run and skill-only copies warn.
#   Codex gets skills only (issue #330): toolkit agents an earlier run put in ~/.codex/agents are moved, by exact name, into
#                     ~/.codex/agents.toolkit-removed-<date>.<id>/ (never deleted); other files in ~/.codex/agents stay.
#   --plugins none    skip step 2. Other --plugins values are deprecated and ignored (apm always installs its share).
# One run at a time (flock on ~/.apm/.fleet-install.lock). It must also be the only plugin operation on the host: it does
# not detect another claude process installing or removing plugins, and ~/.claude/plugins/installed_plugins.json is not locked. If apm fails, or the run is interrupted, the previous
# ~/.apm/apm.yml is restored, any native plugin this run removed is installed again, and ~/.claude/plugins/installed_plugins.json
# is put back from the copy taken before the first uninstall. The same goes for ~/.apm/apm.lock.yaml, copied (verified) before apm runs.
# On a hash mismatch that names only our own packages, the lock is moved aside into that copy and a plain apm install -g runs again;
# apm install -g --update is never used (apm 0.29.0 then deleted the deployed skills of our own plugins). After apm succeeds, the
# skill and agent names deployed before the run are compared with those after: anything gone that the selected ref still ships for
# that target is a loss, printed, and the run rolls back and exits non-zero. Gone and no longer shipped by the ref (read with
# git ls-tree, e.g. Codex agents since issue #330) was dropped on purpose and is not a loss. Each uninstall is journaled (~/.apm/.fleet-install.journal) before it
# runs; rollback reinstalls every journaled plugin that is no longer installed, and a journal left by a killed run blocks the next.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DRY=0 MIGRATE=0 NATIVE=1 REF=
work="" txn=0 committed=0 swapped=0 had=0 bak="" dst="" removed=() pbak="" pdst="$HOME/.claude/plugins/installed_plugins.json"
alock="$HOME/.apm/apm.lock.yaml" lbak="" hadlock=0 lockmoved=0
jrn="$HOME/.apm/.fleet-install.journal"
die() { echo "fleet-install: $*" >&2; exit 1; }
q() { printf '%q' "$1"; }   # shell-escape anything printed as a command to copy
# no component of the given paths may be a symlink (they are checked, never followed)
nofollow() { local p; for p in "$@"; do [ ! -L "$p" ] || return 1; done; }

rollback() {
  echo "fleet-install: rolling back" >&2
  if [ -n "$bak" ]; then
    local tmp; tmp="$(mktemp "$dst.rollback.XXXXXX")" && cp -p "$bak" "$tmp" && mv -f "$tmp" "$dst" \
      && echo "fleet-install: restored $dst from $bak" >&2 || echo "fleet-install: could not restore $dst; the previous copy is $bak" >&2
  elif [ "$had" = 0 ] && [ "$swapped" = 1 ]; then rm -f "$dst"; fi
  if [ -n "$lbak" ]; then
    local ltmp; ltmp="$(mktemp "$alock.rollback.XXXXXX")" && cp -p "$lbak" "$ltmp" && mv -f "$ltmp" "$alock" \
      && echo "fleet-install: restored $alock from $lbak" >&2 || echo "fleet-install: could not restore $alock; the previous copy is $lbak" >&2
  elif [ "$hadlock" = 0 ] && [ "$swapped" = 1 ]; then rm -f "$alock"; fi
  if [ "${#removed[@]}" -gt 0 ]; then
    # Reconcile every journaled id (an uninstall may have died half way) with what is installed now; reinstall by full id.
    local id now ok=1 cur=""
    now="$(claude plugin list --json 2>/dev/null)" && jq -e 'type=="array"' <<<"$now" >/dev/null 2>&1 || now=""
    for id in "${removed[@]}"; do
      if [ -n "$now" ] && jq -e --arg id "$id" 'any(.[]; .id==$id and .scope=="user")' <<<"$now" >/dev/null; then continue; fi
      claude plugin install "$id" --scope user >&2 || { ok=0; echo "fleet-install: could not reinstall $id; run: claude plugin install $(q "$id") --scope user" >&2; }
    done
    [ "$ok" = 1 ] && rm -f "$jrn" || echo "fleet-install: journal kept at $jrn" >&2
  fi
  if [ -n "$pbak" ]; then
    if nofollow "$HOME/.claude" "$HOME/.claude/plugins" "$pdst"; then
      local ptmp; ptmp="$(mktemp "$pdst.rollback.XXXXXX")" && cp -p "$pbak" "$ptmp" && mv -f "$ptmp" "$pdst" \
        && echo "fleet-install: restored $pdst from $pbak" >&2 || echo "fleet-install: could not restore $pdst; the previous copy is $pbak" >&2
    else echo "fleet-install: $pdst or its directory became a symlink; not restoring it. The previous copy is $pbak" >&2; fi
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
# The agent files a toolkit install once wrote to ~/.codex/agents (<name>.toml for each agent of packages/toolkit-agents at this ref).
git -C "$ROOT" ls-tree -r --name-only "$REF" -- packages/toolkit-agents/.apm/agents 2>/dev/null | grep '\.md$' | sed 's|.*/||; s|\.md$|.toml|' | sort -u >"$work/toolkit-codex-agents.txt"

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

# The skills apm installs, lower-cased, one per line, from the selected ref only:
#  - the folder name of every dependency that points inside a repo (owner/repo/<path>/<skill>), the form apm takes skill folders in;
#  - this repo's own skills/ and the skills/ of each plugins/<name> that apm.yml installs, listed from the commit;
#  - apm_skills declared in external-dependencies.yaml for a dependency that is a whole repo, which cannot be listed offline.
provided="$work/provided.txt"; : >"$provided"
awk -F/ 'NF>=3 {print $NF}' "$work/covered.txt" >>"$provided"
git -C "$ROOT" ls-tree --name-only "$REF:skills" 2>/dev/null >>"$provided"
while IFS= read -r dep; do
  n="${dep#stevengonsalvez/plugly-toolkit/plugins/}"; [ "$n" != "$dep" ] && [ -n "$n" ] && [[ "$n" != */* ]] || continue
  git -C "$ROOT" ls-tree --name-only "$REF:plugins/$n/skills" 2>/dev/null >>"$provided"
done < <(jq -r '.[]|strings|sub("#.*$";"")' "$work/deps.json")
while IFS=$'\t' read -r dep sk; do apm_has "$dep" && printf '%s\n' "$sk" >>"$provided"; done \
  < <(jq -r '.[]|select(.apm_dependency and .apm_skills)|.apm_dependency as $d|.apm_skills[]|[($d|ascii_downcase),ascii_downcase]|@tsv' "$work/plugins.json")
tr 'A-Z' 'a-z' <"$provided" | sort -u >"$provided.u" && mv -f "$provided.u" "$provided"

native_skills() { # <installPath>: the skill folders a native copy ships, lower-cased
  [ -d "$1" ] || return 0
  local f d
  find "$1" -name SKILL.md -not -path '*/node_modules/*' -not -path '*/evals/*' -print 2>/dev/null | while IFS= read -r f; do
    d="$(dirname "$f")"; [ "$d" = "${1%/}" ] || basename "$d"
  done | tr 'A-Z' 'a-z' | sort -u
}
native_extras() { # <installPath>: what besides skills a native copy ships, which apm skill folders do not replace
  local p="$1" out=()
  { [ -e "$p/hooks/hooks.json" ] || jq -e '.hooks' "$p/.claude-plugin/plugin.json" >/dev/null 2>&1; } && out+=(hooks)
  { [ -e "$p/.mcp.json" ] || jq -e '(.mcpServers//empty)|length>0' "$p/.claude-plugin/plugin.json" >/dev/null 2>&1; } && out+=("MCP servers")
  [ -n "$(ls -A "$p/commands" 2>/dev/null)" ] && out+=(commands)
  local IFS=,; echo "${out[*]-}" | sed 's/,/, /g'
}

hook_dups=() skill_dups=() keep_dups=() block_dups=() other_dups=() other_skill_dups=()
if [ "$HAVE_CLAUDE" = 1 ]; then
  listing="$(claude plugin list --json 2>/dev/null)" || die "claude plugin list --json failed: cannot tell whether native plugins would double what apm installs"
  jq -e 'type=="array" and all(.[]; type=="object" and (.id|type=="string") and (.scope|type=="string"))' <<<"$listing" >/dev/null \
    || die "claude plugin list --json returned something unexpected: cannot check for duplicate plugins"
  while IFS=$'\t' read -r id kind; do
    while IFS=$'\t' read -r scope path proj; do
      has_hooks=0; [ "$kind" = hooks ] && [ -e "$path/hooks/hooks.json" ] && has_hooks=1
      missing=""; mine="$(native_skills "$path")"
      for sk in $mine; do grep -qxF -- "$sk" "$provided" || missing="$missing $sk"; done
      if [ "$scope" != user ]; then
        if [ "$has_hooks" = 1 ]; then other_dups+=("$id"$'\t'"$scope"$'\t'"$proj"); else other_skill_dups+=("$id"$'\t'"$scope"$'\t'"$proj"); fi
      elif [ "$has_hooks" = 1 ]; then
        # apm installs these hooks; the copy may go only if apm also installs every skill it ships
        if [ -z "$missing" ]; then hook_dups+=("$id"); else block_dups+=("$id"$'\t'"ships skills apm does not install:$missing"); fi
      else
        extras="$(native_extras "$path")"; why=""
        if [ -n "$extras" ]; then why="ships $extras that apm does not replace"
        elif [ -z "$mine" ]; then why="ships no skills"
        elif [ -n "$missing" ]; then why="ships skills apm does not install:$missing"; fi
        if [ -z "$why" ]; then skill_dups+=("$id"); else keep_dups+=("$id"$'\t'"$why"); fi
      fi
    done < <(jq -r --arg id "$id" '.[]|select(.id==$id)|[.scope,(.installPath//"-"),(.projectPath//"-")]|@tsv' <<<"$listing")
  done <"$work/cand.tsv"
fi
scoped_cmd() { # <id> <scope> <project|->
  if [ "$3" != "-" ]; then echo "  (cd $(q "$3") && claude plugin uninstall $(q "$1") --scope $(q "$2"))"
  else echo "  claude plugin uninstall $(q "$1") --scope $(q "$2")   # run it in the project that installed it"; fi
}
user_cmd() { echo "  claude plugin uninstall $(q "$1") --scope user${2:+   # $2}"; }

# What stops a real run, printed first. Everything after it is remediation when a real run would stop here.
blocking=0
if [ "${#other_dups[@]}" -gt 0 ]; then
  blocking=1
  echo "fleet-install: BLOCKS: these plugins are also installed outside user scope, and apm now installs them with the same hooks:" >&2
  for d in "${other_dups[@]}"; do IFS=$'\t' read -r id scope proj <<<"$d"; scoped_cmd "$id" "$scope" "$proj" >&2; done
  echo "fleet-install: --migrate-native only removes user-scope copies; remove these first" >&2
fi
if [ "${#block_dups[@]}" -gt 0 ]; then
  blocking=1
  echo "fleet-install: BLOCKS: these user-scope plugins ship hooks apm installs too, but removing them would lose skills apm does not install:" >&2
  for d in "${block_dups[@]}"; do IFS=$'\t' read -r id why <<<"$d"; user_cmd "$id" "$why" >&2; done
fi
if [ "${#hook_dups[@]}" -gt 0 ] && [ "$MIGRATE" = 0 ]; then
  blocking=1
  echo "fleet-install: BLOCKS: these native plugins also come from apm and would register their hooks twice (re-run with --migrate-native, or remove them):" >&2
  for id in "${hook_dups[@]}"; do user_cmd "$id" hooks >&2; done
fi
if [ "${#other_skill_dups[@]}" -gt 0 ]; then
  echo "fleet-install: warning: these plugins are also installed outside user scope, and apm now installs their skills, so each skill exists twice there:" >&2
  for d in "${other_skill_dups[@]}"; do IFS=$'\t' read -r id scope proj <<<"$d"; scoped_cmd "$id" "$scope" "$proj" >&2; done
fi
if [ "$DRY" = 1 ]; then
  if [ "$MIGRATE" = 1 ] && [ "$blocking" = 0 ] && [ "$(( ${#hook_dups[@]} + ${#skill_dups[@]} ))" -gt 0 ]; then
    echo "fleet-install: (dry run) --migrate-native would run, in this order, then apm install -g:" >&2
    for id in ${hook_dups[@]+"${hook_dups[@]}"}; do user_cmd "$id" hooks >&2; done
    for id in ${skill_dups[@]+"${skill_dups[@]}"}; do user_cmd "$id" "skills only" >&2; done
  elif [ "$(( ${#hook_dups[@]} + ${#skill_dups[@]} ))" -gt 0 ]; then
    echo "fleet-install: (dry run) remediation only, a real run would not remove these ($([ "$blocking" = 1 ] && echo "it stops at the BLOCKS above" || echo "no --migrate-native")):" >&2
    for id in ${hook_dups[@]+"${hook_dups[@]}"}; do user_cmd "$id" hooks >&2; done
    for id in ${skill_dups[@]+"${skill_dups[@]}"}; do user_cmd "$id" "skills only" >&2; done
  fi
elif [ "$MIGRATE" = 0 ] && [ "${#skill_dups[@]}" -gt 0 ]; then
  echo "fleet-install: warning: these native plugins also come from apm, so each of their skills exists twice (re-run with --migrate-native to remove them):" >&2
  for id in "${skill_dups[@]}"; do user_cmd "$id" >&2; done
fi
if [ "${#keep_dups[@]}" -gt 0 ]; then
  echo "fleet-install: kept, never removed by --migrate-native (remediation, remove by hand if wanted):" >&2
  for d in "${keep_dups[@]}"; do IFS=$'\t' read -r id why <<<"$d"; user_cmd "$id" "$why" >&2; done
fi
if [ "$blocking" = 1 ]; then
  if [ "$DRY" = 1 ]; then echo "fleet-install: (dry run) a real run would stop here, before changing anything" >&2; exit 0; fi
  die "resolve the BLOCKS above first, or re-run with --migrate-native for user-scope hooks copies apm fully replaces"
fi

# --- loss check inputs: where apm deploys skills and agents (from the manifest's targets) and what the ref still ships ------
# slots.txt: "<kind> <dir under HOME> <target>". exp-skills.txt: every skill name the ref ships, lower-cased. exp-agents.<target>:
# the agent names (no extension) the ref ships for that target, from each own package's targets. Third-party packages cannot be
# listed offline, so a skill or agent the ref's own packages do not name is treated as dropped on purpose, never as a loss.
slots="$work/slots.txt"; : >"$slots"
slot() { grep -qF -- "$1 $2 " "$slots" || echo "$1 $2 $3" >>"$slots"; }
yq '.targets[]' "$work/wrapper.yml" >"$work/targets.txt" 2>/dev/null && [ -s "$work/targets.txt" ] || die "cannot read targets from apm/apm.yml at $REF"
while IFS= read -r t; do
  case "$t" in
    claude)       slot skills .claude/skills "$t"; slot agents .claude/agents "$t" ;;
    codex)        slot skills .agents/skills "$t"; slot skills .codex/skills "$t"; slot agents .codex/agents "$t" ;;
    copilot)      slot skills .agents/skills "$t"; slot skills .copilot/skills "$t"; slot agents .copilot/agents "$t" ;;
    gemini)       slot skills .agents/skills "$t"; slot skills .gemini/skills "$t" ;;
    antigravity)  slot skills .gemini/antigravity-cli/skills "$t" ;;
    opencode)     slot skills .config/opencode/skills "$t"; slot agents .config/opencode/agents "$t" ;;
    agent-skills) slot skills .agents/skills "$t" ;;
  esac
  : >"$work/exp-agents.$t"
done <"$work/targets.txt"
exp_skills="$work/exp-skills.txt"; cp "$provided" "$exp_skills"
while IFS= read -r dep; do
  pd="${dep#stevengonsalvez/plugly-toolkit/}"
  [ "$pd" != "$dep" ] && [[ "$pd" == packages/?* || "$pd" == plugins/?* ]] && [[ "${pd#*/}" != */* ]] || continue
  for sd in .apm/skills skills; do git -C "$ROOT" ls-tree --name-only "$REF:$pd/$sd" 2>/dev/null; done | tr 'A-Z' 'a-z' >>"$exp_skills"
  ptargets="$(git -C "$ROOT" show "$REF:$pd/apm.yml" 2>/dev/null | yq '.targets[]' 2>/dev/null)"
  stems="$(git -C "$ROOT" ls-tree -r --name-only "$REF" -- "$pd/.apm/agents" "$pd/agents" 2>/dev/null | grep '\.md$' | sed 's|.*/||; s|\.agent\.md$||; s|\.md$||' | tr 'A-Z' 'a-z')"
  while IFS= read -r t; do
    { [ -z "$ptargets" ] || grep -qxF -- "$t" <<<"$ptargets"; } && printf '%s\n' "$stems" >>"$work/exp-agents.$t"
  done <"$work/targets.txt"
done < <(jq -r '.[]|strings|sub("#.*$";"")' "$work/deps.json")
snapshot() { # <out>: "<kind>\t<target>\t<dir>/<name>" for every skill dir and agent file in the deploy dirs, sorted
  local kind dir t
  while read -r kind dir t; do
    [ -d "$HOME/$dir" ] || continue
    if [ "$kind" = skills ]; then ls -A "$HOME/$dir" 2>/dev/null
    else (cd "$HOME/$dir" 2>/dev/null && find . -mindepth 1 ! -type d 2>/dev/null | sed 's|^\./||'); fi \
      | awk -v k="$kind" -v t="$t" -v d="$dir" '{print k "\t" t "\t" d "/" $0}'
  done <"$slots" | LC_ALL=C sort -u >"$1"
}
run_apm() { # <log>: no wrapping, rich wraps to $COLUMNS when output is piped and a wrapped key cannot be trusted (see the parse below)
  COLUMNS=1000 TERM=dumb NO_COLOR=1 apm install -g 2>&1 | tee "$1"; rc=${PIPESTATUS[0]}
}

# --- 2. apm reads one manifest, ~/.apm/apm.yml: lock, back it up, remove doubled natives, swap it in, install ---------
src="$work/wrapper.yml" dst="$HOME/.apm/apm.yml"
if [ "$DRY" = 1 ]; then
  echo "+ install the wrapper pinned to $REF as $dst, then apm install -g, then check no deployed skill or agent the ref still ships was lost"
else
  { [ ! -L "$HOME/.apm" ] && [ ! -L "$dst" ] && [ ! -L "$alock" ]; } || die "$dst, $alock or their directory is a symlink; refusing to replace it"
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
  if [ -e "$alock" ]; then
    hadlock=1; lt="$(mktemp "$alock.bak-$(date +%Y%m%d%H%M%S).XXXXXX")" || die "cannot create a backup file for $alock"
    { cp -p "$alock" "$lt" && cmp -s "$alock" "$lt"; } || { rm -f "$lt"; die "backup of $alock failed; lock left untouched"; }
    lbak="$lt"
  fi
  new="$(mktemp "$dst.new.XXXXXX")" || die "cannot stage the new manifest"
  cp "$src" "$new" || { rm -f "$new"; die "cannot stage the new manifest"; }
  txn=1
  if [ "$MIGRATE" = 1 ] && [ "$(( ${#hook_dups[@]} + ${#skill_dups[@]} ))" -gt 0 ]; then
    [ ! -L "$jrn" ] || die "$jrn is a symlink; refusing to use it"
    [ ! -s "$jrn" ] || die "a previous run was killed while uninstalling plugins; they may still be missing: $(tr '\n' ' ' <"$jrn")
  reinstall each with: claude plugin install <id> --scope user, then delete $jrn"
    # Claude Code's own record of installed plugins: copy it first, so a failed run can put it back exactly. The copy is
    # built beside the real name, compared with the original, and only then published under a unique name.
    if [ -e "$pdst" ]; then
      nofollow "$HOME/.claude" "$HOME/.claude/plugins" "$pdst" || die "$pdst or one of its directories is a symlink; refusing to back it up or restore it"
      ptmp="$(mktemp "$pdst.bak-tmp.XXXXXX")" || die "cannot create a backup file for $pdst"
      { cp -p "$pdst" "$ptmp" && cmp -s "$pdst" "$ptmp"; } || { rm -f "$ptmp"; die "backup of $pdst failed; nothing was uninstalled"; }
      pfinal="$pdst.bak-$(date +%Y%m%d%H%M%S)-$$"
      ln "$ptmp" "$pfinal" 2>/dev/null || { rm -f "$ptmp"; die "cannot publish the backup $pfinal; nothing was uninstalled"; }
      rm -f "$ptmp"; pbak="$pfinal"
      echo "fleet-install: backed up $pdst to $pbak" >&2
    fi
    # Rollback is armed (txn=1) and knows the backup; now each uninstall is journaled BEFORE claude runs, so an uninstall
    # that fails or dies half way is reconciled by rollback too.
    for id in ${hook_dups[@]+"${hook_dups[@]}"} ${skill_dups[@]+"${skill_dups[@]}"}; do
      printf '%s\n' "$id" >>"$jrn" || die "cannot write the journal $jrn"
      removed+=("$id")
      claude plugin uninstall "$id" --scope user || die "could not uninstall $id"
    done
  fi
  mv -f "$new" "$dst" || { rm -f "$new"; die "could not install $dst"; }
  swapped=1
  log="$work/apm.log"
  snapshot "$work/before.txt"
  run_apm "$log"
  if [ "$rc" != 0 ]; then
    # apm 0.29.0 re-fetches and fails its own integrity check on our own packages: the root, or one of our subpath plugins
    # whose lockfile entry predates a toolkit change. Recover only when EVERY mismatched key is ours, and never with --update:
    # that run reported "Installed 18 APM dependencies (345 stale files cleaned)" and deleted the deployed skills of our plugins.
    # Move the lock aside (its verified copy is $lbak) and run a plain install again.
    # Parse line by line, never join lines: a joined wrap could glue 'plugly-toolkit' to '-evil/x'. Every occurrence of
    # 'mismatch' must be a complete 'Content hash mismatch for <key>:' on one line; a wrapped or truncated one refuses.
    pat='Content hash mismatch for [^ :]+(:| --)'
    seen="$(grep -oi 'mismatch' "$log" | wc -l)"
    full="$(grep -oE "$pat" "$log" | wc -l)"
    keys="$(grep -oE "$pat" "$log" | sed -E 's/^Content hash mismatch for //; s/(:| --)$//' | sort -u)"
    own=1
    [ -n "$keys" ] && [ "$seen" -eq "$full" ] || own=0
    while IFS= read -r key; do
      case "$key" in
        stevengonsalvez/plugly-toolkit | stevengonsalvez/plugly-toolkit/?*) ;;   # anchored and case-sensitive: no lookalike repo or owner
        *) own=0 ;;
      esac
    done <<<"$keys"
    if [ "$own" = 1 ]; then
      echo "fleet-install: known own-package hash mismatch (${keys//$'\n'/ }), moving $alock aside and running a plain apm install -g again" >&2
      if [ -e "$alock" ]; then
        rm -f -- "$alock" || die "could not move $alock aside (its copy is $lbak)"
        lockmoved=1
      fi
      run_apm "$work/apm-retry.log"
    fi
  fi
  [ "$rc" = 0 ] || die "apm install -g failed (exit $rc)"
  # Loss check: every skill and agent name present before must still be there, unless the selected ref no longer ships it for its target.
  snapshot "$work/after.txt"
  : >"$work/lost.txt"; dropped=0
  while IFS=$'\t' read -r kind t path; do
    nm="$(printf '%s' "${path##*/}" | tr 'A-Z' 'a-z')"
    if [ "$kind" = skills ]; then listf="$exp_skills"; else nm="${nm%.agent.md}"; nm="${nm%.md}"; nm="${nm%.toml}"; listf="$work/exp-agents.$t"; fi
    if grep -qxF -- "$nm" "$listf"; then printf '%s\n' "$path" >>"$work/lost.txt"; else dropped=$((dropped+1)); fi
  done < <(LC_ALL=C comm -23 "$work/before.txt" "$work/after.txt")
  if [ -s "$work/lost.txt" ]; then
    echo "fleet-install: LOSS: apm install removed $(wc -l <"$work/lost.txt" | tr -d ' ') skill/agent(s) the selected ref still ships (relative to $HOME):" >&2
    head -50 "$work/lost.txt" | sed 's|^|  |' >&2
    [ "$(wc -l <"$work/lost.txt")" -le 50 ] || echo "  ... and $(( $(wc -l <"$work/lost.txt") - 50 )) more" >&2
    die "apm install -g lost deployed skills or agents; rolled back. The files apm deleted are not restored"
  fi
  [ "$dropped" = 0 ] || echo "fleet-install: $dropped deployed skill/agent entr(ies) are gone because the selected ref no longer ships them for that target; not a loss" >&2
  committed=1
  rm -f "$jrn"
  # the lock copy is evidence only when the lock was moved aside; otherwise it is just the previous state
  if [ -z "$lbak" ]; then :; elif [ "$lockmoved" = 1 ]; then echo "fleet-install: the previous $alock is kept at $lbak" >&2; else rm -f "$lbak"; fi
fi

# --- 2b. Codex gets skills only (issue #330): move aside the toolkit agents an earlier run left in ~/.codex/agents ------------
# Only the exact file names of the toolkit's own agents are touched, and they are moved (never deleted) into a dated backup
# dir beside the agents dir; any other file there is a foreign agent and stays. Nothing is followed through a symlink.
codex_agents="$HOME/.codex/agents"
if [ -s "$work/toolkit-codex-agents.txt" ]; then
  if [ -L "$HOME/.codex" ] || [ -L "$codex_agents" ]; then
    echo "fleet-install: warning: $codex_agents is behind a symlink; toolkit agents there were not checked" >&2
  elif [ -d "$codex_agents" ]; then
    leftover=()
    while IFS= read -r f; do
      if [ -e "$codex_agents/$f" ] || [ -L "$codex_agents/$f" ]; then leftover+=("$f"); fi
    done <"$work/toolkit-codex-agents.txt"
    if [ "${#leftover[@]}" -gt 0 ]; then
      if [ "$DRY" = 1 ]; then
        echo "+ move ${#leftover[@]} toolkit agent(s) out of $codex_agents into a $HOME/.codex/agents.toolkit-removed-$(date +%Y%m%d).* backup dir: ${leftover[*]}"
      else
        moved="$(mktemp -d "$HOME/.codex/agents.toolkit-removed-$(date +%Y%m%d).XXXXXX")" || die "cannot create a backup dir for the Codex toolkit agents"
        for f in "${leftover[@]}"; do mv -n -- "$codex_agents/$f" "$moved/$f" || die "could not move $codex_agents/$f into $moved"; done
        echo "fleet-install: Codex gets skills only (issue #330): moved ${#leftover[@]} toolkit agent(s) from $codex_agents to $moved" >&2
      fi
    fi
  fi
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

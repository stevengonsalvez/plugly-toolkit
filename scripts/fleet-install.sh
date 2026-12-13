#!/usr/bin/env bash
# fleet-install: bring a host to the toolkit's skills, agents, hooks, plugins and MCP servers.
#   1. apm install -g, from apm/apm.yml (a wrapper around the root package, apm.yml), pinned to --ref
#   2. native 'claude plugin install' for the Claude plugins apm does not install (external-dependencies.yaml)
# Usage: scripts/fleet-install.sh [--dry-run] [--migrate-native] [--plugins none] [--ref <sha>] [--accept-drop <name>]...
#   --ref <sha>       full 40-hex commit of this checkout to install (default: this checkout's HEAD). The manifests that
#                     decide what apm installs and what stays native are read from that commit, not from the work tree.
#   --migrate-native  uninstall user-scope native copies that apm fully replaces: copies whose hooks apm installs too (they would
#                     run twice) and skill-only copies where apm installs EVERY skill the copy ships and the copy has no hooks, MCP
#                     servers or commands. Anything else is printed with the exact command and left alone. Without it, a hooks
#                     copy aborts the run and skill-only copies warn.
#   Codex gets skills only (issue #330): toolkit agents an earlier run put in ~/.codex/agents are moved, by exact name, into
#                     ~/.codex/agents.toolkit-removed-<date>.<id>/ (never deleted); other files in ~/.codex/agents stay.
#   --accept-drop <name>  a deployed skill or agent that may vanish or break during this run without it counting as a loss (repeat per name).
#   --plugins none    skip step 2. Other --plugins values are deprecated and ignored (apm always installs its share).
# One run at a time (flock on ~/.apm/.fleet-install.lock). It must also be the only plugin operation on the host: it does
# not detect another claude process installing or removing plugins, and ~/.claude/plugins/installed_plugins.json is not locked. If apm fails, or the run is interrupted, the previous
# ~/.apm/apm.yml is restored, any native plugin this run removed is installed again, and ~/.claude/plugins/installed_plugins.json
# is put back from the copy taken before the first uninstall. Before anything changes, the deployed skill and agent dirs of every
# target in the manifest, the hook and config files apm merges into (settings.json, hooks.json, config.toml, the MCP server
# lists: whole files, except ~/.claude.json, where only mcpServers is saved and put back), the hook script dirs, ~/.apm/apm.lock.yaml and the manifest are copied (cp -a) into a backup dir under
# ${XDG_STATE_HOME:-~/.local/state}/plugly-toolkit (mode 0700, never under ~/.apm or a harness config dir, where apm or an agent could
# read the backup as primitives); its path is journaled (~/.apm/.fleet-install.journal) first, and only a path under that state dir is
# trusted. If apm fails, a skill or agent is lost, or the run is interrupted, all of it is restored from that backup; a run killed outright is
# undone from the journal at the next start. After a good run the backup stays, with its "complete" marker, for audit (the last one only):
# the next good run moves the previous one into <state dir>/trash.<date>/ (identified by the last-backup pointer and a "kept" marker this
# script wrote; nothing is deleted). A hash mismatch that names only our own packages moves the lock aside and runs a plain
# apm install -g once more (never --update: apm 0.29.0 then deleted the deployed skills of our own plugins); any third-party package
# whose commit or hash changed, unless the ref pins exactly the new commit, refuses the run. After apm succeeds, every skill (folder with a SKILL.md) and agent
# file that was healthy before and is gone or broken now is a loss, unless one of our own packages dropped it at the selected ref
# (read with git ls-tree) or --accept-drop names it. Each uninstall is journaled (~/.apm/.fleet-install.journal) before it
# runs. Rollback and the journal recovery at the next start ignore TERM, INT and HUP while they work, reinstall every journaled
# plugin that is no longer installed, check each against `claude plugin list --json`, and clear the journal only when every step,
# the reinstalls included, succeeded; a plugin still missing fails the run loudly (names printed) and keeps the journal.
# apm refuses to deploy a skill over a symlink. A per-skill link ~/.<harness>/skills/<name> that resolves to exactly
# ~/.agents/skills/<name> (an earlier skills installer made them) is moved into the backup, so apm deploys its own copy, and put back on
# rollback; any other symlink in a skill deploy dir refuses the run before apm. --dry-run lists both kinds.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DRY=0 MIGRATE=0 NATIVE=1 REF=
work="" txn=0 committed=0 swapped=0 had=0 bak="" dst="" removed=() pbak="" pdst="$HOME/.claude/plugins/installed_plugins.json"
alock="$HOME/.apm/apm.lock.yaml" bkdir="" hadlock=0 lockmoved=0 accept=()
sbase="${XDG_STATE_HOME:-}"; case "$sbase" in /*) sbase="${sbase%/}" ;; *) sbase="$HOME/.local/state" ;; esac   # XDG: relative means unset
sdir="$sbase/plugly-toolkit"
jrn="$HOME/.apm/.fleet-install.journal"
die() { echo "fleet-install: $*" >&2; exit 1; }
q() { printf '%q' "$1"; }   # shell-escape anything printed as a command to copy
# no component of the given paths may be a symlink (they are checked, never followed)
nofollow() { local p; for p in "$@"; do [ ! -L "$p" ] || return 1; done; }

# Rollback and journal recovery must run to the end: a TERM, INT or HUP is ignored while they work (an ignored signal is inherited by
# the claude, cp and rm they start, so a group-wide kill does not break them half way either). SIGKILL cannot be ignored; the journal
# then survives and the next start finishes the job.
keep_going() { trap '' INT TERM HUP; }
exit_on_signals() { trap 'exit 130' INT; trap 'exit 143' TERM; trap 'exit 129' HUP; }
# reconcile_natives <id>...: every id must be installed at user scope afterwards. Whatever the listing does not show is installed again,
# by full id, then ALL ids are checked against a fresh `claude plugin list --json`: one still missing is named and fails the call.
reconcile_natives() {
  local id now miss=()
  [ "$#" -gt 0 ] || return 0
  command -v claude >/dev/null || { echo "fleet-install: claude is not installed, so these plugins cannot be installed again: $*" >&2; return 1; }
  now="$(claude plugin list --json 2>/dev/null)" && jq -e 'type=="array"' <<<"$now" >/dev/null 2>&1 || now=""
  for id in "$@"; do
    if [ -n "$now" ] && jq -e --arg id "$id" 'any(.[]; .id==$id and .scope=="user")' <<<"$now" >/dev/null; then continue; fi
    claude plugin install "$id" --scope user >&2 || echo "fleet-install: could not reinstall $id" >&2
  done
  now="$(claude plugin list --json 2>/dev/null)" && jq -e 'type=="array"' <<<"$now" >/dev/null 2>&1 \
    || { echo "fleet-install: claude plugin list --json failed after the reinstall, so these plugins cannot be verified: $*" >&2; return 1; }
  for id in "$@"; do jq -e --arg id "$id" 'any(.[]; .id==$id and .scope=="user")' <<<"$now" >/dev/null || miss+=("$id"); done
  [ "${#miss[@]}" = 0 ] && return 0
  echo "fleet-install: NOT INSTALLED after the reinstall: ${miss[*]}" >&2
  for id in "${miss[@]}"; do echo "  claude plugin install $(q "$id") --scope user" >&2; done
  return 1
}
rollback() {
  keep_going
  echo "fleet-install: rolling back" >&2
  local rok=1 ok=1
  if [ -n "$bak" ]; then
    put_file "$bak" "$dst" && echo "fleet-install: restored $dst from $bak" >&2 || { ok=0; echo "fleet-install: could not restore $dst; the previous copy is $bak" >&2; }
  elif [ "$had" = 0 ] && [ "$swapped" = 1 ]; then { [ ! -d "$dst" ] && rm -f "$dst"; } || { ok=0; echo "fleet-install: could not remove $dst" >&2; }; fi
  if [ -n "$bkdir" ]; then
    if restore_content "$bkdir" 0; then echo "fleet-install: restored the deployed skills and agents, the hook and config files, and $alock, from $bkdir" >&2
    else rok=0; echo "fleet-install: the backup is kept at $bkdir" >&2; fi
  fi
  # Every journaled id (an uninstall may have died half way) is checked against what is installed now and reinstalled by full id if missing.
  [ "${#removed[@]}" = 0 ] || reconcile_natives "${removed[@]}" || ok=0
  if [ -n "$pbak" ]; then
    if nofollow "$HOME/.claude" "$HOME/.claude/plugins" "$pdst"; then
      local ptmp; ptmp="$(mktemp "$pdst.rollback.XXXXXX")" && cp -p "$pbak" "$ptmp" && mv -f "$ptmp" "$pdst" \
        && echo "fleet-install: restored $pdst from $pbak" >&2 || echo "fleet-install: could not restore $pdst; the previous copy is $pbak" >&2
    else echo "fleet-install: $pdst or its directory became a symlink; not restoring it. The previous copy is $pbak" >&2; fi
  fi
  if [ "$ok" = 1 ] && [ "$rok" = 1 ]; then
    [ "${#removed[@]}" = 0 ] || rm -f "$jrn"   # every journaled plugin is installed again
    drop_backup; unjournal_backup
  else echo "fleet-install: ROLLBACK INCOMPLETE: the journal is kept at $jrn, and the next run finishes the job before it does anything else" >&2; return 1; fi
}
cleanup() {
  local rc=$?
  trap - EXIT
  keep_going
  if [ "$txn" = 1 ] && [ "$committed" = 0 ]; then rollback || [ "$rc" != 0 ] || rc=1; fi
  [ -z "$work" ] || rm -rf -- "$work"
  exit "$rc"
}
trap cleanup EXIT
exit_on_signals

while [ $# -gt 0 ]; do
  case "$1" in
    --dry-run) DRY=1 ;;
    --migrate-native) MIGRATE=1 ;;
    --accept-drop)
      [ $# -ge 2 ] || { echo "fleet-install: --accept-drop needs a skill or agent name" >&2; exit 2; }
      { [[ "$2" =~ ^[A-Za-z0-9._-]+$ ]] && [ "$2" != . ] && [ "$2" != .. ]; } || { echo "fleet-install: --accept-drop takes one skill or agent name (letters, digits, . _ -), got '$2'" >&2; exit 2; }
      accept+=("$(printf '%s' "$2" | tr 'A-Z' 'a-z')"); shift ;;
    --ref) [ $# -ge 2 ] || { echo "fleet-install: --ref needs a value" >&2; exit 2; }; REF="$2"; shift ;;
    --plugins)
      [ $# -ge 2 ] || { echo "fleet-install: --plugins needs a value" >&2; exit 2; }
      echo "fleet-install: --plugins is deprecated; apm installs its plugins and the rest are installed natively. Ignoring '$2'$([ "$2" = none ] && echo ' (none still skips native plugins)')." >&2
      [ "$2" = none ] && NATIVE=0
      shift ;;
    -h|--help) sed -n '2,15p' "$0"; exit 0 ;;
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

# --- loss check: what a previous install deployed must survive this one, or the run is undone ---------------------------
# Where apm deploys skills and agents comes from the manifest's targets (slots.txt: "<kind> <dir under HOME> <target>"); a target
# this script does not know aborts the run, because its dirs could not be inventoried. Two more kinds are backed up and restored but never
# inventoried: "hooks" (the dir apm copies hook scripts into) and, in cfgs.txt ("<kind> <file under HOME>"), the files apm merges hook
# entries and MCP servers into (kind file: the whole file; kind mcp: only the top-level mcpServers of a JSON file the harness also
# writes itself). Paths are those of apm 0.29.0 at user scope with the harness homes at their defaults, like the skill dirs above;
# OpenCode gets no hooks or MCP config from apm at user scope, its file is listed in case that changes.
slots="$work/slots.txt"; : >"$slots" || die "cannot write $slots"
cfgs="$work/cfgs.txt"; : >"$cfgs" || die "cannot write $cfgs"
slot() { local r; grep -qF -- "$1 $2 " "$slots"; r=$?; [ "$r" -le 1 ] || die "cannot read $slots"; [ "$r" = 0 ] || echo "$1 $2 $3" >>"$slots" || die "cannot write $slots"; }
cfg() { echo "$1 $2" >>"$cfgs" || die "cannot write $cfgs"; }
yq '.targets[]' "$work/wrapper.yml" >"$work/targets.txt" 2>/dev/null && [ -s "$work/targets.txt" ] || die "cannot read targets from apm/apm.yml at $REF"
while IFS= read -r t; do
  case "$t" in
    claude)       slot skills .claude/skills "$t"; slot agents .claude/agents "$t"; slot hooks .claude/hooks "$t"; cfg file .claude/settings.json; cfg mcp .claude.json ;;
    codex)        slot skills .agents/skills "$t"; slot skills .codex/skills "$t"; slot agents .codex/agents "$t"; slot hooks .codex/hooks "$t"; cfg file .codex/hooks.json; cfg file .codex/config.toml ;;
    copilot)      slot skills .agents/skills "$t"; slot skills .copilot/skills "$t"; slot agents .copilot/agents "$t"; slot hooks .copilot/hooks "$t"; cfg file .copilot/mcp-config.json ;;
    gemini)       slot skills .agents/skills "$t"; slot skills .gemini/skills "$t"; slot hooks .gemini/hooks "$t"; cfg file .gemini/settings.json ;;
    antigravity)  slot skills .gemini/antigravity-cli/skills "$t"; cfg file .gemini/config/mcp_config.json ;;
    opencode)     slot skills .config/opencode/skills "$t"; slot agents .config/opencode/agents "$t"; cfg file .config/opencode/opencode.json ;;
    agent-skills) slot skills .agents/skills "$t" ;;
    *) die "apm/apm.yml at $REF has the target '$t', and this script does not know where apm deploys it: cannot inventory it" ;;
  esac
done <"$work/targets.txt"
awk '!seen[$0]++' "$cfgs" >"$cfgs.u" && mv -f "$cfgs.u" "$cfgs" || die "cannot write $cfgs"

has() { local r; grep -qxF -- "$1" "$2"; r=$?; [ "$r" -le 1 ] || die "cannot read $2"; return "$r"; }
# safe_rel <dir under HOME>: no component of it is a symlink or '..'; checked, never followed.
safe_rel() { local p="$HOME" c; local IFS=/; for c in $1; do [ -n "$c" ] || continue; [ "$c" != .. ] || return 1; p="$p/$c"; [ ! -L "$p" ] || return 1; done; }
# put_file <src> <dst>: replace dst with a copy of src, never into a directory and never through a symlink.
put_file() {
  local tmp
  { [ ! -d "$2" ] && [ ! -L "$2" ]; } || return 1
  tmp="$(mktemp "$2.rollback.XXXXXX")" && cp -p "$1" "$tmp" && mv -f "$tmp" "$2" || { [ -z "${tmp:-}" ] || rm -f "$tmp"; return 1; }
}
# snapshot <out>: "<kind>\t<target>\t<dir>/<name>" for every skill (a folder with a SKILL.md, links followed) and agent (a file,
# links followed) that is deployed and healthy now, sorted. A dangling link or a skill without SKILL.md is not healthy, so it is
# absent. Any dir that cannot be read completely makes this fail: an inventory with a hole is no inventory.
snapshot() {
  local kind dir t d n tmp="$work/snap.tmp"
  : >"$tmp" || return 1
  while read -r kind dir t; do
    [ "$kind" != hooks ] || continue   # backed up, not inventoried
    [ -e "$HOME/$dir" ] || [ -L "$HOME/$dir" ] || continue
    safe_rel "$dir" || { echo "fleet-install: $HOME/$dir is, or is behind, a symlink: refusing to inventory it" >&2; return 1; }
    d="$HOME/$dir"
    { [ -d "$d" ] && [ -r "$d" ] && [ -x "$d" ]; } || { echo "fleet-install: cannot read $d: refusing to run without a complete inventory" >&2; return 1; }
    if [ "$kind" = skills ]; then
      ls -A "$d" >"$tmp.ls" 2>/dev/null || { echo "fleet-install: cannot list $d" >&2; return 1; }
      while IFS= read -r n; do [ -f "$d/$n/SKILL.md" ] && printf 'skills\t%s\t%s/%s\n' "$t" "$dir" "$n" >>"$tmp"; done <"$tmp.ls"
    else
      (cd "$d" && find . -mindepth 1 ! -type d -print) >"$tmp.ls" 2>/dev/null || { echo "fleet-install: cannot scan $d" >&2; return 1; }
      while IFS= read -r n; do n="${n#./}"; [ -f "$d/$n" ] && printf 'agents\t%s\t%s/%s\n' "$t" "$dir" "$n" >>"$tmp"; done <"$tmp.ls"
    fi
  done <"$slots"
  LC_ALL=C sort -u "$tmp" >"$1"
}
# scan_links: the symlinks directly in the skill deploy dirs (apm refuses to deploy a skill over one), as "<dir>\t<name>\t<link text>" lines:
# $work/links.move for a link that resolves to EXACTLY ~/.agents/skills/<name> (same name, a real dir there; an earlier skills installer
# made them), which a run moves into the backup so apm deploys its own copy, and $work/links.other for every other link, which refuses
# the run. Resolution is physical (cd -P), so a chain of links or a dangling one is never "exactly".
scan_links() {
  local kind dir t d l n got agents=""
  : >"$work/links.move" && : >"$work/links.other" || return 1
  [ ! -d "$HOME/.agents/skills" ] || agents="$(cd -P "$HOME/.agents/skills" 2>/dev/null && pwd -P)" || return 1
  while read -r kind dir t; do
    [ "$kind" = skills ] || continue
    [ -e "$HOME/$dir" ] || [ -L "$HOME/$dir" ] || continue
    safe_rel "$dir" || { echo "fleet-install: $HOME/$dir is, or is behind, a symlink: cannot check it for per-skill links" >&2; return 1; }
    d="$HOME/$dir"
    [ -d "$d" ] && find "$d" -mindepth 1 -maxdepth 1 -type l -print >"$work/links.ls" 2>/dev/null || { echo "fleet-install: cannot scan $d for symlinks" >&2; return 1; }
    while IFS= read -r l; do
      n="${l##*/}"; got="$(cd -P "$l" 2>/dev/null && pwd -P)"
      if [ "$dir" != .agents/skills ] && [ -n "$agents" ] && [ ! -L "$HOME/.agents/skills/$n" ] && [ "$got" = "$agents/$n" ]; then
        printf '%s\t%s\t%s\n' "$dir" "$n" "$(readlink "$l")" >>"$work/links.move"
      else printf '%s\t%s\t%s\n' "$dir" "$n" "$(readlink "$l")" >>"$work/links.other"; fi
    done <"$work/links.ls"
  done <"$slots"
  LC_ALL=C sort -o "$work/links.move" "$work/links.move" && LC_ALL=C sort -o "$work/links.other" "$work/links.other"
}
# print_links <dry|run|block>: the two lists, with counts, for a dry run, a run that moves the links, or a refusal
print_links() {
  local dir n l pm="" po="" verb="are"
  case "$1" in dry) pm="(dry run) " po="(dry run) " verb="would be" ;; block) po="BLOCKS: " verb="would be" ;; esac
  if [ -s "$work/links.move" ]; then
    echo "fleet-install: $pm$(wc -l <"$work/links.move" | tr -d ' ') per-skill link(s) to ~/.agents/skills/<name> $verb moved into the backup so apm deploys its own copy (put back on rollback, and for any skill apm does not deploy):" >&2
    while IFS=$'\t' read -r dir n l; do echo "  ~/$dir/$n -> $l" >&2; done <"$work/links.move"
  fi
  if [ -s "$work/links.other" ]; then
    echo "fleet-install: $po$(wc -l <"$work/links.other" | tr -d ' ') other symlink(s) in a skill deploy dir: apm refuses to deploy over one, so a run stops before apm until each is moved or removed:" >&2
    while IFS=$'\t' read -r dir n l; do echo "  ~/$dir/$n -> $l" >&2; done <"$work/links.other"
  fi
}
# own_sets <ref> <prefix>: what the toolkit's OWN packages ship at <ref>, lower-cased: the root skills/, and for each plugins/<n> or
# packages/<n> that the root apm.yml installs, its skills and its agents (agents per target, from that package's own targets).
# Files: <prefix>.skills, <prefix>.agents.any, <prefix>.agents.<target>. Third-party packages cannot be listed offline and are not here.
own_sets() {
  local r="$1" pre="$2" t dep pd pt stems out
  : >"$pre.skills" && : >"$pre.agents.any" || return 1
  while IFS= read -r t; do : >"$pre.agents.$t" || return 1; done <"$work/targets.txt"
  out="$(git -C "$ROOT" ls-tree --name-only "$r" -- skills/)" || return 1
  [ -z "$out" ] || printf '%s\n' "$out" | sed 's|.*/||' | tr 'A-Z' 'a-z' >>"$pre.skills" || return 1
  git -C "$ROOT" show "$r:apm.yml" | yq -o=json '.dependencies.apm // []' | jq -r '.[]|strings|sub("#.*$";"")' >"$pre.deps" || return 1
  while IFS= read -r dep; do
    pd="${dep#stevengonsalvez/plugly-toolkit/}"
    { [ "$pd" != "$dep" ] && [[ "$pd" == packages/?* || "$pd" == plugins/?* ]] && [[ "${pd#*/}" != */* ]]; } || continue
    out="$(git -C "$ROOT" ls-tree --name-only "$r" -- "$pd/.apm/skills/" "$pd/skills/")" || return 1
    [ -z "$out" ] || printf '%s\n' "$out" | sed 's|.*/||' | tr 'A-Z' 'a-z' >>"$pre.skills" || return 1
    out="$(git -C "$ROOT" ls-tree -r --name-only "$r" -- "$pd/.apm/agents/" "$pd/agents/")" || return 1
    stems="$(printf '%s\n' "$out" | awk '/\.md$/ {sub(".*/",""); sub(/\.agent\.md$/,""); sub(/\.md$/,""); print tolower($0)}')" || return 1
    pt=""
    if git -C "$ROOT" cat-file -e "$r:$pd/apm.yml" 2>/dev/null; then pt="$(git -C "$ROOT" show "$r:$pd/apm.yml" | yq '(.targets // [])[]')" || return 1; fi
    [ -z "$stems" ] || printf '%s\n' "$stems" >>"$pre.agents.any" || return 1
    while IFS= read -r t; do
      if [ -z "$pt" ] || grep -qxF -- "$t" <<<"$pt"; then { [ -z "$stems" ] || printf '%s\n' "$stems" >>"$pre.agents.$t"; } || return 1; fi
    done <"$work/targets.txt"
  done <"$pre.deps"
}
# dropped_by_ref <kind> <target> <name>: one of OUR packages shipped it before, or ships it for another target, and the selected ref
# no longer ships it for this one. Anything else that vanishes (third-party, user-made, unknown) is a loss.
dropped_by_ref() {
  if [ "$1" = skills ]; then ! has "$3" "$work/now.skills" && has "$3" "$work/prev.skills"
  else ! has "$3" "$work/now.agents.$2" && { has "$3" "$work/now.agents.any" || has "$3" "$work/prev.agents.any"; }; fi
}
# tp_changes <old lock> <new lock>: third-party packages (any repo but ours) whose resolved_commit or content_hash differs between the
# backed-up lock and the new one, unless the selected ref's apm.yml pins that dependency to exactly the new resolved commit (a legitimate
# pin bump). A hash that changed under the same commit is never legitimate. Keys are repo_url[/virtual_path], lower-cased.
tp_changes() {
  yq -o=json '.dependencies // []' "$1" >"$work/lock-old.json" && yq -o=json '.dependencies // []' "$2" >"$work/lock-new.json" || return 2
  jq 'map(strings | select(contains("#")) | {(sub("#.*$";"") | ascii_downcase): sub("^[^#]*#";"")}) | add // {}' "$work/deps.json" >"$work/pins.json" || return 2
  jq -rn --slurpfile o "$work/lock-old.json" --slurpfile n "$work/lock-new.json" --slurpfile pins "$work/pins.json" '
    def k: ("\(.repo_url)" + (if (.virtual_path // "") != "" then "/\(.virtual_path)" else "" end)) | ascii_downcase;
    def third: select((.repo_url // "" | ascii_downcase) != "stevengonsalvez/plugly-toolkit");
    ($n[0] | map(third | {(k): .}) | add // {}) as $new
    | $o[0][] | third | k as $key | select($new[$key] != null) | $new[$key] as $nw
    | select(((.resolved_commit // "") != ($nw.resolved_commit // "")) or ((.content_hash // "") != ($nw.content_hash // "")))
    | select(((.resolved_commit // "") == ($nw.resolved_commit // "")) or (($pins[0][$key] // "") != ($nw.resolved_commit // "")) or (($nw.resolved_commit // "") == ""))
    | $key' || return 2
}

# The content backup: the deployed skill and agent dirs of every target, the apm lock and the manifest, copied (cp -a) into one
# dir under the state dir ($sdir, never ~/.apm: apm scans it) before anything changes. Its path is journaled first; "complete" is
# written last, so a half-made one is never used.
# own_bk <path>: a single-component backup dir name directly under the state dir
own_bk() { local n="${1#"$sdir/fleet-install-backup."}"; [ "$n" != "$1" ] && [ -n "$n" ] && [[ "$n" != */* ]]; }
# state_ok [1: create]: the state dir is not under ~/.apm or a harness config dir, and no component from $HOME (or from the XDG base
# outside $HOME) down to it is a symlink or owned by someone else; with 1 the missing ones are made, mode 0700.
state_ok() {
  local make="${1:-0}" p rel c parts=()
  case "$sdir/" in
    "$HOME/.apm/"*|"$HOME/.claude/"*|"$HOME/.codex/"*|"$HOME/.copilot/"*|"$HOME/.gemini/"*|"$HOME/.config/opencode/"*|"$HOME/.agents/"*)
      echo "fleet-install: the state dir $sdir is inside ~/.apm or a harness config dir; set XDG_STATE_HOME elsewhere" >&2; return 1 ;;
  esac
  case "$sdir" in "$HOME"/*) p="$HOME"; rel="${sdir#"$HOME"/}" ;; *) p="${sbase%/*}"; rel="${sbase##*/}/plugly-toolkit" ;; esac
  IFS=/ read -ra parts <<<"$rel"
  for c in "${parts[@]}"; do
    p="$p/$c"
    [ ! -L "$p" ] || { echo "fleet-install: $p is a symlink; refusing to keep backups there" >&2; return 1; }
    if [ ! -e "$p" ]; then [ "$make" = 1 ] && mkdir -m 700 "$p" 2>/dev/null || return 1; fi
    { [ -d "$p" ] && [ -O "$p" ]; } || { echo "fleet-install: $p is not a directory owned by you" >&2; return 1; }
  done
  [ "$make" = 0 ] || chmod 700 "$sdir"
}
drop_backup() { if own_bk "$bkdir" && [ -d "$bkdir" ] && [ ! -L "$bkdir" ]; then rm -rf -- "$bkdir"; fi; bkdir=""; }
# keep_backup: after a good run the backup is the one kept for audit; the previous kept one (named by the last-backup pointer this
# script wrote, and carrying our "kept" and "complete" markers) is moved into trash.<date>/ under the state dir, never deleted.
keep_backup() {
  local prev="" t trash ptr="$sdir/last-backup"
  [ -n "$bkdir" ] || return 0
  [ ! -L "$ptr" ] && [ -f "$ptr" ] && prev="$(head -1 "$ptr")"
  if ! { : >"$bkdir/kept" && t="$(mktemp "$sdir/.last-backup.XXXXXX")" && printf '%s\n' "$bkdir" >"$t" && mv -f "$t" "$ptr"; }; then
    echo "fleet-install: warning: could not record $bkdir as the kept backup; it stays there" >&2; bkdir=""; return 1
  fi
  echo "fleet-install: the backup is kept at $bkdir" >&2
  if [ -n "$prev" ] && [ "$prev" != "$bkdir" ] && own_bk "$prev" && [ -d "$prev" ] && [ ! -L "$prev" ] && [ -f "$prev/kept" ] && [ -f "$prev/complete" ]; then
    trash="$sdir/trash.$(date +%Y%m%d)"
    { { [ -d "$trash" ] || mkdir -m 700 "$trash"; } && [ ! -L "$trash" ] && [ ! -e "$trash/${prev##*/}" ] && mv -- "$prev" "$trash/"; } 2>/dev/null \
      && echo "fleet-install: the previous backup is moved to $trash/" >&2 \
      || echo "fleet-install: warning: could not move the previous backup $prev aside; it stays there" >&2
  fi
  bkdir=""
}
unjournal_backup() { # remove the backup record(s); the plugin ids of a migrate run stay
  local t; [ -f "$jrn" ] || return 0
  t="$(mktemp "$jrn.XXXXXX")" || return 1
  grep -v '^backup ' "$jrn" >"$t"; [ $? -le 1 ] || { rm -f "$t"; return 1; }
  if [ -s "$t" ]; then mv -f "$t" "$jrn"; else rm -f "$t" "$jrn"; fi
}
# cfg_save <kind> <rel>: one entry of cfgs.txt into the backup, recorded in $bkdir/cfgs as "<kind> <present|absent|link> <rel>", the data in
# $bkdir/cfg/<rel>. A file that is a symlink is saved by content (the link followed), as apm writes through it, and restored the same way.
cfg_save() {
  local kind="$1" rel="$2" f="$HOME/$2" state=present dir; dir="$(dirname "$rel")"
  safe_rel "$dir" || { echo "fleet-install: $HOME/$dir is, or is behind, a symlink: cannot back up $f" >&2; return 1; }
  if [ ! -e "$f" ] && [ ! -L "$f" ]; then state=absent
  elif [ -d "$f" ] || [ ! -f "$f" ]; then echo "fleet-install: $f is not a regular file: cannot back it up" >&2; return 1
  else
    [ ! -L "$f" ] || state=link
    mkdir -p "$bkdir/cfg/$dir" || return 1
    if [ "$kind" = mcp ]; then
      # only the MCP servers: the rest of the file is the harness's own live state and must never be rolled back
      jq -e 'type=="object"' "$f" >/dev/null 2>&1 || { echo "fleet-install: warning: $f is not a JSON object; its MCP servers are not backed up" >&2; return 0; }
      jq -c '.mcpServers // null' "$f" >"$bkdir/cfg/$rel" || return 1
      if [ "$(cat "$bkdir/cfg/$rel")" = null ]; then state=absent; rm -f "$bkdir/cfg/$rel"; fi
    else cp -p "$f" "$bkdir/cfg/$rel" && cmp -s "$f" "$bkdir/cfg/$rel" || return 1; fi
  fi
  printf '%s %s %s\n' "$kind" "$state" "$rel" >>"$bkdir/cfgs"
}
# cfg_put <backup dir> <kind> <state> <rel>: put one entry back, only if it differs now; never through a symlinked dir or onto a directory.
cfg_put() {
  local b="$1" kind="$2" state="$3" rel="$4" f="$HOME/$4" dir cur want tmp; dir="$(dirname "$rel")"
  safe_rel "$dir" || { echo "fleet-install: $HOME/$dir is, or is behind, a symlink; not restoring $f" >&2; return 1; }
  if [ "$kind" = mcp ]; then
    [ -f "$f" ] || return 0   # the harness removed its own file: nothing of ours to put back into it
    { [ ! -L "$f" ] && cur="$(jq -c '.mcpServers // null' "$f")"; } || { echo "fleet-install: cannot read the MCP servers of $f; not restoring them" >&2; return 1; }
    want=null; [ "$state" = present ] && want="$(cat "$b/cfg/$rel")"
    [ "$cur" != "$want" ] || return 0
    tmp="$(mktemp "$f.rollback.XXXXXX")" && cp -p "$f" "$tmp" \
      && jq --argjson v "$want" 'if $v==null then del(.mcpServers) else .mcpServers=$v end' "$f" >"$tmp" && mv -f "$tmp" "$f" \
      || { [ -z "${tmp:-}" ] || rm -f "$tmp"; echo "fleet-install: could not restore the MCP servers of $f" >&2; return 1; }
  elif [ "$state" = absent ]; then
    { [ ! -e "$f" ] && [ ! -L "$f" ]; } || { [ ! -d "$f" ] && rm -f -- "$f"; } || { echo "fleet-install: could not remove $f" >&2; return 1; }
  elif [ -f "$f" ] && cmp -s "$b/cfg/$rel" "$f"; then return 0
  elif [ "$state" = link ] && [ -L "$f" ] && [ -f "$f" ]; then cat "$b/cfg/$rel" >"$f" || { echo "fleet-install: could not restore $f" >&2; return 1; }
  else put_file "$b/cfg/$rel" "$f" || { echo "fleet-install: could not restore $f" >&2; return 1; }; fi
}
make_backup() {
  local kind dir t state rel
  state_ok 1 || return 1
  bkdir="$(mktemp -d "$sdir/fleet-install-backup.XXXXXX")" || { bkdir=""; return 1; }
  printf 'backup lock=%s manifest=%s path=%s\n' "$hadlock" "$had" "$bkdir" >>"$jrn" || return 1
  printf 'lock=%s\nmanifest=%s\n' "$hadlock" "$had" >"$bkdir/meta" && cp "$slots" "$bkdir/slots" && mkdir "$bkdir/tree" || return 1
  while read -r kind dir t; do
    [ -e "$HOME/$dir" ] || continue
    safe_rel "$dir" || { echo "fleet-install: $HOME/$dir is, or is behind, a symlink: cannot back it up" >&2; return 1; }
    mkdir -p "$bkdir/tree/$dir" && cp -a "$HOME/$dir/." "$bkdir/tree/$dir/" || return 1
  done <"$slots"
  : >"$bkdir/cfgs" || return 1
  while read -r kind rel; do cfg_save "$kind" "$rel" || return 1; done <"$cfgs"
  if [ "$hadlock" = 1 ]; then cp -a "$alock" "$bkdir/apm.lock.yaml" && cmp -s "$alock" "$bkdir/apm.lock.yaml" || return 1; fi
  if [ "$had" = 1 ]; then cp -a "$dst" "$bkdir/apm.yml" && cmp -s "$dst" "$bkdir/apm.yml" || return 1; fi
  : >"$bkdir/complete"
}
# restore_content <backup dir> <1: also the manifest>: every entry of the backed-up deploy dirs that differs now is replaced from the
# backup (removed first, so the copy never lands inside a directory), then the lock (and manifest). Nothing is followed through a symlink.
restore_content() {
  local b="$1" bad=0 kind dir t n tgt lockflag manflag state rel
  [ -f "$b/complete" ] || { echo "fleet-install: backup $b is incomplete; nothing restored from it" >&2; return 1; }
  [ ! -L "$HOME/.apm" ] || { echo "fleet-install: $HOME/.apm is a symlink; not restoring" >&2; return 1; }
  lockflag="$(sed -n 's/^lock=//p' "$b/meta")"; manflag="$(sed -n 's/^manifest=//p' "$b/meta")"
  while read -r kind dir t; do
    [ -d "$b/tree/$dir" ] || continue
    if ! safe_rel "$dir"; then echo "fleet-install: $HOME/$dir is behind a symlink; not restoring it" >&2; bad=1; continue; fi
    mkdir -p "$HOME/$dir" && ls -A "$b/tree/$dir" >"$b/.ls" || { echo "fleet-install: cannot restore $HOME/$dir" >&2; bad=1; continue; }
    while IFS= read -r n; do
      tgt="$HOME/$dir/$n"
      # a link is compared as a link (diff would follow it, and an apm copy of the same content would pass for the link)
      if [ -L "$b/tree/$dir/$n" ] || [ -L "$tgt" ]; then
        if [ -L "$b/tree/$dir/$n" ] && [ -L "$tgt" ] && [ "$(readlink "$b/tree/$dir/$n")" = "$(readlink "$tgt")" ]; then continue; fi
      elif [ -e "$tgt" ] && diff -rq "$b/tree/$dir/$n" "$tgt" >/dev/null 2>&1; then continue; fi
      rm -rf -- "$tgt" && cp -a -- "$b/tree/$dir/$n" "$tgt" || { echo "fleet-install: could not restore $tgt" >&2; bad=1; }
    done <"$b/.ls"
  done <"$b/slots"
  # the hook and config files apm merged into (a backup made by an older script has none)
  if [ -f "$b/cfgs" ]; then
    while read -r kind state rel; do cfg_put "$b" "$kind" "$state" "$rel" || bad=1; done <"$b/cfgs"
  fi
  if [ "$lockflag" = 1 ]; then put_file "$b/apm.lock.yaml" "$alock" || { echo "fleet-install: could not restore $alock" >&2; bad=1; }
  else { [ ! -d "$alock" ] && rm -f -- "$alock"; } || { echo "fleet-install: could not remove $alock" >&2; bad=1; }; fi
  if [ "${2:-0}" = 1 ]; then
    if [ "$manflag" = 1 ]; then put_file "$b/apm.yml" "$dst" || { echo "fleet-install: could not restore $dst" >&2; bad=1; }
    else { [ ! -d "$dst" ] && rm -f -- "$dst"; } || { echo "fleet-install: could not remove $dst" >&2; bad=1; }; fi
  fi
  [ "$bad" = 0 ]
}
# A run killed after its backup was journaled is undone from that backup before anything else happens, and every plugin it had
# uninstalled (a journaled id) is checked against the listing and installed again if missing; a journal that lists plugins which are
# all installed already is cleared as it is. The journal goes only when every step succeeded.
recover_journal() {
  local line rb id ids=()
  [ -f "$jrn" ] || return 0
  keep_going
  if grep -q '^backup ' "$jrn"; then
    line="$(grep '^backup ' "$jrn" | tail -1)"; rb="${line#*path=}"
    own_bk "$rb" || die "the journal $jrn names a backup outside $sdir ($rb); remove that line by hand"
    if [ -d "$rb" ] || [ -L "$rb" ]; then state_ok 0 || die "cannot trust $sdir; the journal and the backup are kept"; fi
    if [ -d "$rb" ] && [ ! -L "$rb" ]; then
      if [ -f "$rb/complete" ]; then
        echo "fleet-install: a previous run was killed after its backup; restoring from $rb" >&2
        restore_content "$rb" 1 || die "could not restore from $rb; the journal and the backup are kept"
      else echo "fleet-install: the backup $rb of a killed run is incomplete, so that run had changed nothing; discarding it" >&2; fi
      bkdir="$rb"; drop_backup
    fi
    unjournal_backup || die "cannot update the journal $jrn"
  fi
  while IFS= read -r id; do
    case "$id" in ''|backup\ *) continue ;; esac
    [[ "$id" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*@[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || die "the journal $jrn has a line that is not a plugin id ('$id'); fix or remove it by hand"
    ids+=("$id")
  done <"$jrn"
  if [ "${#ids[@]}" -gt 0 ]; then
    echo "fleet-install: a previous run was killed while it had plugins uninstalled; making sure they are installed: ${ids[*]}" >&2
    reconcile_natives "${ids[@]}" || die "plugins a previous run uninstalled are still missing (named above); the journal $jrn is kept. Install them, then run again"
  fi
  rm -f "$jrn" || die "cannot remove the journal $jrn"
  exit_on_signals
}
paths_ok() { [ ! -L "$HOME/.apm" ] && [ ! -L "$dst" ] && [ ! -L "$alock" ] && [ ! -L "$jrn" ] && [ ! -d "$dst" ] && [ ! -d "$alock" ]; }
run_apm() { # <log>: no wrapping, rich wraps to $COLUMNS when output is piped and a wrapped key cannot be trusted (see the parse below)
  COLUMNS=1000 TERM=dumb NO_COLOR=1 apm install -g 2>&1 | tee "$1"; rc=${PIPESTATUS[0]}
}

# --- 2. apm reads one manifest, ~/.apm/apm.yml: back everything up, remove doubled natives, swap it in, install, check ----
src="$work/wrapper.yml" dst="$HOME/.apm/apm.yml"
if [ "$DRY" = 1 ]; then
  echo "+ back up the deployed skill and agent dirs, the hook script dirs, the hook and config files apm merges into, the apm lock and the manifest (into $sdir), install the wrapper pinned to $REF as $dst, then apm install -g,"
  echo "+ then check that no deployed skill or agent was lost (restoring the backup if one was)"
  if [ -s "$jrn" ]; then echo "+ first finish what the journal $jrn records: restore the backup it names, and install again every plugin it lists that is missing"; fi
  if scan_links; then
    print_links dry
    [ ! -s "$work/links.other" ] || echo "fleet-install: (dry run) a real run would stop here, before changing anything" >&2
  else echo "fleet-install: (dry run) could not check the skill deploy dirs for symlinks" >&2; fi
else
  paths_ok || die "$dst, $alock, $jrn or $HOME/.apm is a symlink or a directory; refusing to replace it"
  mkdir -p "$HOME/.apm" || die "cannot create $HOME/.apm"
  lock="$HOME/.apm/.fleet-install.lock"
  [ ! -L "$lock" ] || die "$lock is a symlink; refusing to use it"
  exec 9>"$lock" || die "cannot open $lock"
  flock -n 9 || die "another fleet-install is running (lock: $lock)"
  # the checks again, now that nothing else can be replacing these paths
  paths_ok || die "$dst, $alock, $jrn or $HOME/.apm changed into a symlink or a directory; refusing to continue"
  recover_journal
  [ -e "$dst" ] && had=1
  [ -e "$alock" ] && hadlock=1
  if [ "$had" = 1 ] && ! cmp -s "$src" "$dst"; then
    bak="$(mktemp "$dst.bak-$(date +%Y%m%d%H%M%S).XXXXXX")" || die "cannot create a backup file for $dst"
    { cp -p "$dst" "$bak" && cmp -s "$dst" "$bak"; } || die "backup of $dst failed; manifest left untouched"
  fi
  # What was deployed before (healthy names only), and what our own packages ship now and shipped at the ref the last run installed.
  snapshot "$work/before.txt" || die "cannot inventory the deployed skills and agents; nothing was changed"
  scan_links || die "cannot check the skill deploy dirs for symlinks; nothing was changed"
  if [ -s "$work/links.other" ]; then
    print_links block
    die "refusing to run apm over symlinks it cannot deploy over; nothing was changed"
  fi
  own_sets "$REF" "$work/now" || die "cannot read the skills and agents of our own packages at $REF; nothing was changed"
  : >"$work/prev.skills" && : >"$work/prev.agents.any" || die "cannot write $work"
  prevref=""
  if [ "$had" = 1 ]; then prevref="$(yq '.dependencies.apm[]' "$dst" 2>/dev/null | sed -n 's|^stevengonsalvez/plugly-toolkit#\([0-9a-f]\{40\}\)$|\1|p' | head -1)"; fi
  if [ -n "$prevref" ] && git -C "$ROOT" cat-file -e "$prevref^{commit}" 2>/dev/null; then
    own_sets "$prevref" "$work/prev" || { echo "fleet-install: cannot read our own packages at the previous ref $prevref; nothing counts as dropped by the ref" >&2; : >"$work/prev.skills"; : >"$work/prev.agents.any"; }
  fi
  make_backup || { drop_backup; unjournal_backup; die "cannot back up the deployed skills, agents, lock and manifest; nothing was changed"; }
  new="$(mktemp "$dst.new.XXXXXX")" || die "cannot stage the new manifest"
  cp "$src" "$new" || { rm -f "$new"; die "cannot stage the new manifest"; }
  txn=1
  # Per-skill links to ~/.agents/skills/<name>: the backup holds them (as links); they leave the deploy dirs so apm deploys its own copy.
  if [ -s "$work/links.move" ]; then
    print_links run
    while IFS=$'\t' read -r dir n l; do
      { [ -L "$bkdir/tree/$dir/$n" ] && [ -L "$HOME/$dir/$n" ] && rm -f -- "$HOME/$dir/$n"; } || die "could not move the link $HOME/$dir/$n into the backup $bkdir"
    done <"$work/links.move"
  fi
  if [ "$MIGRATE" = 1 ] && [ "$(( ${#hook_dups[@]} + ${#skill_dups[@]} ))" -gt 0 ]; then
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
  run_apm "$log"
  if [ "$rc" != 0 ]; then
    # apm 0.29.0 re-fetches and fails its own integrity check on our own packages: the root, or one of our subpath plugins
    # whose lockfile entry predates a toolkit change. Recover only when EVERY mismatched key is ours, and never with --update:
    # that run reported "Installed 18 APM dependencies (345 stale files cleaned)" and deleted the deployed skills of our plugins.
    # Move the lock aside (the backup holds it) and run a plain install once; any other failure is final, with no retry.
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
      echo "fleet-install: known own-package hash mismatch (${keys//$'\n'/ }), moving $alock aside and running a plain apm install -g once more" >&2
      if [ "$hadlock" = 1 ]; then rm -f -- "$alock" || die "could not move $alock aside (the backup $bkdir holds it)"; fi
      lockmoved=1
      run_apm "$work/apm-retry.log"
    fi
  fi
  [ "$rc" = 0 ] || die "apm install -g failed (exit $rc)"
  # The reinstall may have re-resolved third-party packages. Their pins are not ours to change: any third-party entry whose
  # resolved commit or hash differs from the backed-up lock refuses the run and the backup is restored, unless the selected ref's
  # apm.yml pins that dependency to exactly the new resolved commit (a legitimate pin bump).
  if [ "$lockmoved" = 1 ] && [ "$hadlock" = 1 ]; then
    [ -e "$alock" ] || die "apm install -g left no $alock to compare with the previous one"
    tp_changes "$bkdir/apm.lock.yaml" "$alock" >"$work/tp-changed.txt"; r=$?
    [ "$r" = 0 ] || die "cannot compare the third-party hashes in $alock with the previous lock"
    [ ! -s "$work/tp-changed.txt" ] || die "the reinstall changed third-party package(s) the selected ref does not pin to the new commit: $(tr '\n' ' ' <"$work/tp-changed.txt")"
  fi
  # Loss check: a healthy skill or agent before that is gone or broken now is a loss, unless one of our own packages dropped it
  # at the selected ref, or --accept-drop names it. The names are printed and the backup is put back.
  # A moved link whose skill apm did not deploy goes back as it was: nothing replaced it, so it is not a loss.
  if [ -s "$work/links.move" ]; then
    relinked=0
    while IFS=$'\t' read -r dir n l; do
      [ -e "$HOME/$dir/$n" ] || [ -L "$HOME/$dir/$n" ] && continue
      ln -s -- "$l" "$HOME/$dir/$n" || die "could not put the link $HOME/$dir/$n back"
      relinked=$((relinked+1))
    done <"$work/links.move"
    [ "$relinked" = 0 ] || echo "fleet-install: $relinked link(s) to ~/.agents/skills put back: apm deploys no skill of that name" >&2
  fi
  snapshot "$work/after.txt" || die "cannot inventory the deployed skills and agents after apm ran"
  LC_ALL=C comm -23 "$work/before.txt" "$work/after.txt" >"$work/gone.txt" || die "cannot compare the deployed skills and agents"
  : >"$work/lost.txt" || die "cannot write $work"; dropped=0 accepted=0
  while IFS=$'\t' read -r kind t path; do
    nm="$(printf '%s' "${path##*/}" | tr 'A-Z' 'a-z')"
    if [ "$kind" = agents ]; then nm="${nm%.agent.md}"; nm="${nm%.md}"; nm="${nm%.toml}"; fi
    case " ${accept[*]-} " in *" $nm "*) accepted=$((accepted+1)); continue ;; esac
    if dropped_by_ref "$kind" "$t" "$nm"; then dropped=$((dropped+1)); else printf '%s\t%s\n' "$path" "$nm" >>"$work/lost.txt"; fi
  done <"$work/gone.txt"
  if [ -s "$work/lost.txt" ]; then
    echo "fleet-install: LOSS: apm install -g removed or broke $(wc -l <"$work/lost.txt" | tr -d ' ') deployed skill/agent(s) that were healthy before (relative to $HOME):" >&2
    head -50 "$work/lost.txt" | awk -F'\t' '{print "  " $1 "   (--accept-drop " $2 ")"}' >&2
    [ "$(wc -l <"$work/lost.txt")" -le 50 ] || echo "  ... and $(( $(wc -l <"$work/lost.txt") - 50 )) more" >&2
    die "apm install -g lost deployed skills or agents; restoring the backup. If the loss is intended, re-run with --accept-drop <name> for each"
  fi
  [ "$dropped" = 0 ] || echo "fleet-install: $dropped deployed skill/agent entr(ies) are gone because our own packages no longer ship them for that target at $REF; not a loss" >&2
  [ "$accepted" = 0 ] || echo "fleet-install: $accepted gone or broken entr(ies) accepted with --accept-drop" >&2
  rm -f "$jrn"            # the transaction is over: a journal left behind would make the next run undo a good install
  committed=1
  if [ "$lockmoved" = 1 ] && [ "$hadlock" = 1 ]; then
    keep="$(mktemp "$alock.bak-$(date +%Y%m%d%H%M%S).XXXXXX")" && cp -p "$bkdir/apm.lock.yaml" "$keep" && echo "fleet-install: the previous $alock is kept at $keep" >&2 \
      || echo "fleet-install: warning: could not keep the previous $alock; it is in $bkdir" >&2
  fi
  keep_backup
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

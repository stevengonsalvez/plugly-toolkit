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
#   Codex agents (issue #330): apm cannot give Codex agents that stay read-only (and Codex ignores sandbox_mode in a role file), so
#                     no read-only agent is shipped to Codex. This script copies the generated
#                     packages/toolkit-agents-codex/agents/*.toml (read at --ref) to ~/.codex/agents. A file there is the toolkit's own
#                     only when its first line says scripts/generate-codex-agents wrote it and the sha256 it ends with still matches:
#                     only those are replaced in place. A file that is not (an earlier apm copy, a foreign agent, a generated file
#                     you edited) and a generated file the --ref no longer ships are moved, by exact name, into
#                     ~/.codex/agents.toolkit-removed-<date>.<id>/ (never overwritten, never deleted) and the output names each one and
#                     why; other files in ~/.codex/agents stay. --dry-run prints what it would write and move.
#   --accept-drop <name>  a deployed skill or agent that may vanish or break during this run without it counting as a loss (repeat per name).
#   --plugins none    skip step 2. Other --plugins values are deprecated and ignored (apm always installs its share).
# One run at a time (flock on ~/.apm/.fleet-install.lock). It must also be the only plugin operation on the host: it does
# not detect another claude process installing or removing plugins, and ~/.claude/plugins/installed_plugins.json is not locked. If apm fails, or the run is interrupted, the previous
# ~/.apm/apm.yml is restored, any native plugin this run removed is installed again, and ~/.claude/plugins/installed_plugins.json
# is put back from the copy taken before the first uninstall. Before anything changes, the deployed skill and agent dirs of every
# target in the manifest, the hook and config files apm merges into (settings.json, hooks.json, config.toml, the MCP server
# lists), the hook script dirs, ~/.apm/apm.lock.yaml and the manifest are copied (cp -a) into a backup dir under
# ${XDG_STATE_HOME:-~/.local/state}/plugly-toolkit (mode 0700, never under ~/.apm or a harness config dir, where apm or an agent could
# read the backup as primitives); its path is journaled (~/.apm/.fleet-install.journal) first, and only a path under that state dir is
# trusted. If apm fails, a skill or agent is lost, or the run is interrupted, all of it is restored from that backup: every deploy dir
# goes back to its listing (what apm added is removed, a dir that did not exist is removed), and of the config files only the keys and
# tables apm owns (hooks, mcpServers, [mcp_servers]) are put back, never the whole file, because the harness writes the same files; a run
# killed outright is undone from the journal at the next start, unless the apm of that run is still alive (its pid, process group and
# start time are in the journal). After a good run the backup stays, with its "complete" marker but without the config copies (secrets),
# for audit (the last one only): the next good run moves the previous one into <state dir>/trash.<date>/ (identified by the last-backup
# pointer and a "kept" marker this script wrote), and trash.<date> dirs older than 7 days are removed. A hash mismatch that names only our own packages moves the lock aside and runs a plain
# apm install -g once more (never --update: apm 0.29.0 then deleted the deployed skills of our own plugins); any third-party package
# whose commit or hash changed, unless the ref pins exactly the new commit, refuses the run. After apm succeeds, every skill (folder with a SKILL.md) and agent
# file that was healthy before and is gone or broken now is a loss, unless one of our own packages dropped it at the selected ref
# (read with git ls-tree) or --accept-drop names it. Each uninstall is journaled (~/.apm/.fleet-install.journal) before it
# runs. Rollback and the journal recovery at the next start defer TERM, INT and HUP while they work (the run exits 143 afterwards), log
# to <state dir>/fleet-install.log, restore Claude's plugin record, reinstall every journaled plugin that is no longer installed (each in
# its own session, killed after $FLEET_INSTALL_TIMEOUT seconds, default 300), put each back in the enabled state it had (the uninstall
# also dropped it from enabledPlugins in settings.json, which is not restored as a whole: only the journaled ids are touched; the journal
# says "enabled <id>" or "disabled <id>" before the id, written with it ahead of the uninstall; an id with no such line, from an older run,
# is settled from the backup's copy of settings.json, and else left alone and reported, never guessed), check each against
# `claude plugin list --json` (listed, in that state, and its install dir on disk), and clear the journal only when every step succeeded;
# a plugin still missing or in the wrong state fails the run loudly (names printed). If the content is back but a plugin is not, only the
# plugin ids and their state lines stay in the journal. The saved copy of Claude's plugin
# record is journaled ("record <path>") and put back by a recovery too; a backup that is incomplete or malformed is refused before
# anything is restored or deleted; every restore step runs in its own session, and the commit (journal removal) is checked.
# apm refuses to deploy a skill over a symlink. A per-skill link ~/.<harness>/skills/<name> that resolves to exactly
# ~/.agents/skills/<name>, or to exactly ~/.claude/skills/<name> (an earlier skills installer made them; a link inside ~/.claude/skills or
# ~/.agents/skills is never one of the second kind) is moved into the backup, so apm deploys its own copy, and put back on
# rollback, and after a good run for a name our own packages do not ship, in a dir apm does not use or for a name apm does not know; any other
# symlink in a skill deploy dir, a symlinked config file, an unreadable ~/.claude.json and a name with a tab or newline refuse the run
# before anything changes. --dry-run lists both kinds of links.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DRY=0 MIGRATE=0 NATIVE=1 REF=
work="" txn=0 committed=0 swapped=0 had=0 bak="" dst="" removed=() pbak="" pdst="$HOME/.claude/plugins/installed_plugins.json"
alock="$HOME/.apm/apm.lock.yaml" lockfiles="" bkdir="" hadlock=0 lockmoved=0 accept=()
sbase="${XDG_STATE_HOME:-}"; case "$sbase" in /*) sbase="${sbase%/}" ;; *) sbase="$HOME/.local/state" ;; esac   # XDG: relative means unset
sdir="$sbase/plugly-toolkit"
jrn="$HOME/.apm/.fleet-install.journal"
die() { echo "fleet-install: $*" >&2; exit 1; }
q() { printf '%q' "$1"; }   # shell-escape anything printed as a command to copy
# no component of the given paths may be a symlink (they are checked, never followed)
nofollow() { local p; for p in "$@"; do [ ! -L "$p" ] || return 1; done; }

# Rollback and journal recovery must run to the end, and must not lose a stop request. While they work (critical_begin ..
# critical_end) INT, TERM and HUP only set a flag (stopreq): the run exits 143 once they are done, never half way. A handler is reset
# to the default in every child, so what must survive a group-wide kill (the plugin reinstalls) runs in its own session (shielded),
# and PIPE is ignored so a dead stderr reader cannot kill the shell. stderr goes to a durable log in the state dir for the
# duration, and is replayed to the real stderr, best effort, at the end. SIGKILL cannot be handled: the journal then survives and
# the next start finishes the job.
stopreq=0 crit=0 logmark="" TMO="${FLEET_INSTALL_TIMEOUT:-300}"
[[ "$TMO" =~ ^[0-9]+$ ]] || TMO=300
exit_on_signals() { trap 'exit 130' INT; trap 'exit 143' TERM; trap 'exit 129' HUP; }
critical_begin() {
  [ "$crit" = 0 ] || return 0
  crit=1
  trap 'stopreq=1' INT TERM HUP; trap '' PIPE
  local log="$sdir/fleet-install.log"
  if [ -d "$sdir" ] && [ ! -L "$sdir" ] && [ -O "$sdir" ] && [ ! -L "$log" ] && : >>"$log" 2>/dev/null; then
    logmark="$(wc -c <"$log" | tr -d ' ')"; exec 8>&2 || :; exec 2>>"$log" || :
  fi
}
critical_end() { # restores the traps and stderr; the caller decides what a stop request means
  [ "$crit" = 1 ] || return 0
  crit=0
  if [ -n "$logmark" ]; then
    exec 2>&8 || :; exec 8>&- || :
    tail -c +"$((logmark + 1))" "$sdir/fleet-install.log" >&2 2>/dev/null || :
    logmark=""
  fi
  exit_on_signals
}
setsid_ok=""
# shq <cmd>...: the command in its own session, so a group kill cannot cut it in half (every step of a restore runs like this), no stdin.
# Where setsid is missing the command runs as it is.
shq() {
  [ -n "$setsid_ok" ] || { if command -v setsid >/dev/null && setsid -w true 2>/dev/null; then setsid_ok=1; else setsid_ok=0; fi; }
  if [ "$setsid_ok" = 1 ]; then setsid -w "$@" </dev/null; else "$@" </dev/null; fi
}
# shield <cmd>...: shq, and killed after $TMO seconds where timeout exists.
shield() {
  if command -v timeout >/dev/null; then shq timeout -k 10 "$TMO" "$@"; else shq "$@"; fi
}
# plugin_ok <id> <listing>: the id is installed at user scope and its install dir exists
plugin_ok() {
  local p
  while IFS= read -r p; do [ -n "$p" ] && [ -d "$p" ] && return 0; done < <(jq -r --arg id "$1" '.[]|select(.id==$id and .scope=="user")|(.installPath // "")' <<<"$2" 2>/dev/null)
  return 1
}
# won / woff: the journaled ids that were enabled / disabled before the run (journal lines "enabled <id>" and "disabled <id>", written with
# the id before its uninstall). An id in neither list has no record (a journal of an older run, or a listing that did not say): its state is
# unknown, and it is never enabled or disabled on a guess. `claude plugin uninstall` also drops the id from enabledPlugins in settings.json,
# which a rollback does not restore as a whole, so the state is put back per id.
won=() woff=()
in_won() { local x; for x in ${won[@]+"${won[@]}"}; do [ "$x" = "$1" ] && return 0; done; return 1; }
in_woff() { local x; for x in ${woff[@]+"${woff[@]}"}; do [ "$x" = "$1" ] && return 0; done; return 1; }
# plugin_state <id> <listing>: on | off | unknown | none for the user-scope entry. Only an explicit true or false counts. A listing that does
# not say (a missing or null "enabled") falls back to enabledPlugins in the live ~/.claude/settings.json, which is where Claude keeps it;
# with neither the state is unknown, and an unknown state is never taken for a good one.
plugin_state() {
  local st
  st="$(jq -r --arg id "$1" '[.[]|select(.id==$id and .scope=="user")|.enabled]|if length==0 then "none" elif all(.==true) then "on" elif all(.==false) then "off" else "unknown" end' <<<"$2" 2>/dev/null)" || st=unknown
  if [ "$st" = unknown ]; then
    st="$(jq -r --arg id "$1" '.enabledPlugins[$id] | if .==true then "on" elif .==false then "off" else "unknown" end' "$HOME/.claude/settings.json" 2>/dev/null)" || st=unknown
  fi
  echo "${st:-unknown}"
}
# reconcile_natives <id>...: every id must be installed at user scope afterwards, with its install dir on disk, and in the state it had before
# the run: enabled for an id in won, disabled for one in woff. Whatever the listing does not show is installed again, by full id (a plugin
# installs enabled); then an id in the wrong state is enabled or disabled (all under shield, like a reinstall); then ALL ids are checked
# against a fresh `claude plugin list --json`: one still missing or in the wrong state is named and fails the call. An id with no record that
# is installed but not enabled is ambiguous: it is left alone, named, and fails the call (the journal keeps it).
reconcile_natives() {
  local id now miss=() noton=() notoff=() amb=() unres=() st acted=0
  [ "$#" -gt 0 ] || return 0
  command -v claude >/dev/null || { echo "fleet-install: claude is not installed, so these plugins cannot be installed again: $*" >&2; return 1; }
  now="$(claude plugin list --json 2>/dev/null)" && jq -e 'type=="array"' <<<"$now" >/dev/null 2>&1 || now="[]"
  for id in "$@"; do
    plugin_ok "$id" "$now" && continue
    # An install enables the plugin. With no record of its state before the run, installing it could turn a disabled plugin on, and the
    # state could not be put right afterwards: it is not touched, named, and its journal line stays.
    if ! in_won "$id" && ! in_woff "$id"; then unres+=("$id"); continue; fi
    shield claude plugin install "$id" --scope user >&2 || echo "fleet-install: could not reinstall $id" >&2
    acted=1
  done
  if [ "$acted" = 1 ]; then
    now="$(claude plugin list --json 2>/dev/null)" && jq -e 'type=="array"' <<<"$now" >/dev/null 2>&1 \
      || { echo "fleet-install: claude plugin list --json failed after the reinstall, so these plugins cannot be verified: $*" >&2; return 1; }
  fi
  acted=0
  for id in "$@"; do
    plugin_ok "$id" "$now" || continue
    st="$(plugin_state "$id" "$now")"
    if in_won "$id" && [ "$st" != on ]; then
      shield claude plugin enable "$id" --scope user >&2 || echo "fleet-install: could not enable $id" >&2; acted=1
    elif in_woff "$id" && [ "$st" != off ]; then
      shield claude plugin disable "$id" --scope user >&2 || echo "fleet-install: could not disable $id" >&2; acted=1
    fi
  done
  if [ "$acted" = 1 ]; then
    now="$(claude plugin list --json 2>/dev/null)" && jq -e 'type=="array"' <<<"$now" >/dev/null 2>&1 \
      || { echo "fleet-install: claude plugin list --json failed after setting the enabled state, so these plugins cannot be verified: $*" >&2; return 1; }
  fi
  for id in "$@"; do
    if ! plugin_ok "$id" "$now"; then
      if in_won "$id" || in_woff "$id"; then miss+=("$id"); fi
      continue
    fi
    st="$(plugin_state "$id" "$now")"
    if in_won "$id"; then [ "$st" = on ] || noton+=("$id")
    elif in_woff "$id"; then [ "$st" = off ] || notoff+=("$id")
    elif [ "$st" != on ]; then amb+=("$id"); fi
  done
  [ "${#miss[@]}" = 0 ] && [ "${#noton[@]}" = 0 ] && [ "${#notoff[@]}" = 0 ] && [ "${#amb[@]}" = 0 ] && [ "${#unres[@]}" = 0 ] && return 0
  if [ "${#unres[@]}" -gt 0 ]; then
    echo "fleet-install: NOT INSTALLED, STATE UNKNOWN: ${unres[*]} are not installed, and the journal has no record whether they were enabled before the run (an older run wrote it), so they were not installed again: an install enables a plugin." >&2
    for id in "${unres[@]}"; do echo "  claude plugin install $(q "$id") --scope user   # then disable it if it should be, and put 'enabled $id' or 'disabled $id' above its id in $jrn" >&2; done
  fi
  if [ "${#miss[@]}" -gt 0 ]; then
    echo "fleet-install: NOT INSTALLED after the reinstall: ${miss[*]}" >&2
    for id in "${miss[@]}"; do echo "  claude plugin install $(q "$id") --scope user" >&2; done
  fi
  if [ "${#noton[@]}" -gt 0 ]; then
    echo "fleet-install: NOT ENABLED after the reinstall (they were enabled before this run): ${noton[*]}" >&2
    for id in "${noton[@]}"; do echo "  claude plugin enable $(q "$id") --scope user" >&2; done
  fi
  if [ "${#notoff[@]}" -gt 0 ]; then
    echo "fleet-install: NOT DISABLED after the reinstall (they were disabled before this run): ${notoff[*]}" >&2
    for id in "${notoff[@]}"; do echo "  claude plugin disable $(q "$id") --scope user" >&2; done
  fi
  if [ "${#amb[@]}" -gt 0 ]; then
    echo "fleet-install: ENABLED STATE UNKNOWN: ${amb[*]} are installed, not listed as enabled, and the journal has no record whether they were enabled before the run (an older run wrote it), so they were not touched." >&2
    echo "  Enable or disable each as it should be, then put the line 'enabled <id>' or 'disabled <id>' above its id in $jrn, and run again" >&2
  fi
  return 1
}
# restore_record <saved copy>: Claude's own record of installed plugins goes back as it was before the first uninstall
restore_record() {
  local ptmp
  if nofollow "$HOME/.claude" "$HOME/.claude/plugins" "$pdst" && [ -f "$1" ]; then
    ptmp="$(mktemp "$pdst.rollback.XXXXXX")" && cp -p "$1" "$ptmp" && mv -f "$ptmp" "$pdst" && { echo "fleet-install: restored $pdst from $1" >&2; return 0; }
    echo "fleet-install: could not restore $pdst; the previous copy is $1" >&2; return 1
  fi
  echo "fleet-install: $pdst or its directory is a symlink, or the saved copy $1 is gone; not restoring it" >&2; return 1
}
# rollback: the manifest, the deployed dirs and configs, Claude's own plugin record, then the natives. The journal and the backup go
# only when all of it is done; if the content is back but a native is not, only the plugin ids stay in the journal.
rollback() {
  critical_begin
  echo "fleet-install: rolling back" >&2
  local cdone=1 nok=1
  if [ -n "$bak" ]; then
    put_file "$bak" "$dst" && echo "fleet-install: restored $dst from $bak" >&2 || { cdone=0; echo "fleet-install: could not restore $dst; the previous copy is $bak" >&2; }
  elif [ "$had" = 0 ] && [ "$swapped" = 1 ]; then { [ ! -d "$dst" ] && rm -f "$dst"; } || { cdone=0; echo "fleet-install: could not remove $dst" >&2; }; fi
  if [ -n "$bkdir" ]; then
    if restore_content "$bkdir" 0; then echo "fleet-install: restored the deployed skills and agents, the hook and config files, and $alock, from $bkdir" >&2
    else cdone=0; echo "fleet-install: the backup is kept at $bkdir" >&2; fi
  fi
  # before the natives: it lists them as installed, and the reinstall below checks their dirs. It is content: if it cannot be put back,
  # the backup and its journal line stay, and the next run does it from the journal.
  if [ -n "$pbak" ]; then restore_record "$pbak" || cdone=0; fi
  # Every journaled id (an uninstall may have died half way) is checked against what is installed now and reinstalled by full id if missing.
  [ "${#removed[@]}" = 0 ] || reconcile_natives "${removed[@]}" || nok=0
  [ "$cdone" = 0 ] || { drop_backup; unjournal_backup; }   # the content is done: no backup record is needed any more
  if [ "$cdone" = 1 ] && [ "$nok" = 1 ]; then rm -f "$jrn"; return 0; fi
  if [ "$cdone" = 1 ]; then echo "fleet-install: ROLLBACK INCOMPLETE: the plugin(s) above are not installed; the journal $jrn keeps their ids, and the next run finishes the job before it does anything else" >&2
  else echo "fleet-install: ROLLBACK INCOMPLETE: the journal is kept at $jrn, and the next run finishes the job before it does anything else" >&2; fi
  return 1
}
cleanup() {
  local rc=$?
  trap - EXIT
  if [ "$txn" = 1 ] && [ "$committed" = 0 ]; then rollback || [ "$rc" != 0 ] || rc=1; fi
  critical_end
  [ "$stopreq" = 0 ] || rc=143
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
    -h|--help) sed -n '2,/^# One run at a time/{/^# One run at a time/!p;}' "$0"; exit 0 ;;
    *) echo "unknown arg: $1" >&2; exit 2 ;;
  esac
  shift
done
for c in apm yq jq git; do command -v "$c" >/dev/null || die "$c is required"; done
command -v flock >/dev/null || die "flock is required (util-linux; brew install flock on macOS)"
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

# The Codex agents the toolkit generates (packages/toolkit-agents-codex/agents/<name>.toml at this ref); none at an older ref.
mkdir -p "$work/codex-gen" || die "cannot create $work/codex-gen"
git -C "$ROOT" ls-tree -r --name-only "$REF" -- packages/toolkit-agents-codex/agents >"$work/codex-gen.list" 2>/dev/null || die "cannot list the generated Codex agents at $REF"
while IFS= read -r p; do
  [[ "$p" = *.toml ]] || continue
  git -C "$ROOT" show "$REF:$p" >"$work/codex-gen/$(basename "$p")" 2>/dev/null || die "cannot read $p at $REF"
done <"$work/codex-gen.list"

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
# this script does not know aborts the run, because its dirs could not be inventoried. Two more things are backed up and restored but
# never inventoried: slots of kind "hooks" (the dir apm copies hook scripts into), and, in cfgs.txt ("<kind> <file under HOME> <owned
# keys or table>"), the files apm merges hook entries and MCP servers into. Of those only what apm owns is ever put back, never the whole
# file, because the harness writes the same files itself (settings, trust, startup counters): kind json = the listed top-level keys
# of a JSON object, kind toml = the tables of that name ([mcp_servers] and [mcp_servers.*]). Paths are those of apm 0.29.0 at user
# scope with the harness homes at their defaults, like the skill dirs above; OpenCode gets no hooks or MCP config from apm at user
# scope, its file is listed in case that changes.
slots="$work/slots.txt"; : >"$slots" || die "cannot write $slots"
: >"$work/tslots" || die "cannot write $work/tslots"   # "<target> <skills dir>", for every target, shared dirs included
cfgs="$work/cfgs.txt"; : >"$cfgs" || die "cannot write $cfgs"
slot() { local r; [ "$1" != skills ] || echo "$3 $2" >>"$work/tslots" || die "cannot write $work/tslots"; grep -qF -- "$1 $2 " "$slots"; r=$?; [ "$r" -le 1 ] || die "cannot read $slots"; [ "$r" = 0 ] || echo "$1 $2 $3" >>"$slots" || die "cannot write $slots"; }
cfg() { echo "$1 $2 $3" >>"$cfgs" || die "cannot write $cfgs"; }
yq '.targets[]' "$work/wrapper.yml" >"$work/targets.txt" 2>/dev/null && [ -s "$work/targets.txt" ] || die "cannot read targets from apm/apm.yml at $REF"
while IFS= read -r t; do
  case "$t" in
    claude)       slot skills .claude/skills "$t"; slot agents .claude/agents "$t"; slot hooks .claude/hooks "$t"; cfg json .claude/settings.json hooks; cfg json .claude.json mcpServers ;;
    codex)        slot skills .agents/skills "$t"; slot skills .codex/skills "$t"; slot agents .codex/agents "$t"; slot hooks .codex/hooks "$t"; cfg json .codex/hooks.json hooks; cfg toml .codex/config.toml mcp_servers ;;
    copilot)      slot skills .agents/skills "$t"; slot skills .copilot/skills "$t"; slot agents .copilot/agents "$t"; slot hooks .copilot/hooks "$t"; cfg json .copilot/mcp-config.json mcpServers ;;
    gemini)       slot skills .agents/skills "$t"; slot skills .gemini/skills "$t"; slot hooks .gemini/hooks "$t"; cfg json .gemini/settings.json hooks,mcpServers ;;
    antigravity)  slot skills .gemini/antigravity-cli/skills "$t"; cfg json .gemini/config/mcp_config.json mcpServers ;;
    opencode)     slot skills .config/opencode/skills "$t"; slot agents .config/opencode/agents "$t"; cfg json .config/opencode/opencode.json mcp ;;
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
# link_exact <link path> <name> [root, default .agents/skills]: the link resolves, physically (cd -P), to exactly ~/<root>/<name>: a real dir
# there with the same name, so a dangling link or one into a link is never "exactly".
link_exact() {
  local root="${3:-.agents/skills}" base got
  [ -d "$HOME/$root" ] && base="$(cd -P "$HOME/$root" 2>/dev/null && pwd -P)" || return 1
  got="$(cd -P "$1" 2>/dev/null && pwd -P)" || return 1
  [ ! -L "$HOME/$root/$2" ] && [ "$got" = "$base/$2" ]
}
# movable_link <deploy dir under HOME> <link path> <name>: a per-skill link a run moves aside. To ~/.agents/skills/<name> from any dir but
# that one (as before); to ~/.claude/skills/<name> from any dir but that one and ~/.agents/skills: those two are the targets, not deploy dirs of links.
movable_link() {
  # cannot trigger today (a same-name link in the agents dir resolves to itself, a loop); stays so its own entries are never moved
  [ "$1" != .agents/skills ] && link_exact "$2" "$3" .agents/skills && return 0
  # does trigger: a link in the agents dir to a claude entry is refused, as it always was
  [ "$1" != .agents/skills ] || return 1
  # cannot trigger today either (same loop); stays for the rule that a link inside ~/.claude/skills is never a per-skill link to move
  [ "$1" != .claude/skills ] || return 1
  # ~/.claude/skills, or an ancestor of it, being a symlink means the root is not what it names: nothing resolves "exactly" to it
  safe_rel .claude/skills && link_exact "$2" "$3" .claude/skills
}
# scan_links: the symlinks directly in the skill deploy dirs (apm refuses to deploy a skill over one), as "<dir>\t<name>\t<link text>" lines:
# $work/links.move for a link that is exactly ~/.agents/skills/<name> or ~/.claude/skills/<name> (movable_link), which a run moves into
# the backup so apm deploys its own copy, and $work/links.other for every other link, which refuses the run. check_inputs has already
# refused names and link text with a tab or newline.
scan_links() {
  local kind dir t d l n txt
  : >"$work/links.move" && : >"$work/links.other" || return 1
  while read -r kind dir t; do
    [ "$kind" = skills ] || continue
    [ -e "$HOME/$dir" ] || [ -L "$HOME/$dir" ] || continue
    safe_rel "$dir" || { echo "fleet-install: $HOME/$dir is, or is behind, a symlink: cannot check it for per-skill links" >&2; return 1; }
    d="$HOME/$dir"
    [ -d "$d" ] && find "$d" -mindepth 1 -maxdepth 1 -type l -print >"$work/links.ls" 2>/dev/null || { echo "fleet-install: cannot scan $d for symlinks" >&2; return 1; }
    while IFS= read -r l; do
      n="${l##*/}"; txt="$(readlink "$l")"
      case "$txt" in *$'\t'*|*$'\n'*) echo "fleet-install: the link $l has a tab or a newline in its target; remove it first" >&2; return 1 ;; esac
      if movable_link "$dir" "$l" "$n"; then printf '%s\t%s\t%s\n' "$dir" "$n" "$txt" >>"$work/links.move"
      else printf '%s\t%s\t%s\n' "$dir" "$n" "$txt" >>"$work/links.other"; fi
    done <"$work/links.ls"
  done <"$slots"
  LC_ALL=C sort -o "$work/links.move" "$work/links.move" && LC_ALL=C sort -o "$work/links.other" "$work/links.other"
}
# lock_ready: apm's lock (~/.apm/apm.lock.yaml) read once into $work/lock.deployed (every path of every package's deployed_files and of
# local_deployed_files, relative to HOME: a leading $HOME/ or ./ is stripped) and $work/lock.names (the skill names in them, lower-cased).
# The schema is checked first: dependencies must be a list of mappings whose deployed_files, if the key is there, is a list of strings, and the
# same for local_deployed_files. Only an ABSENT key counts as empty: a scalar, null or false is valid YAML and would otherwise read as
# "nothing deployed". lockfiles=bad when any of it fails.
lock_ready() {
  [ -z "$lockfiles" ] || return 0
  lockfiles=bad
  [ -f "$alock" ] && [ ! -L "$alock" ] || return 0
  yq -o=json '.' "$alock" >"$work/lock.json" 2>/dev/null \
    && jq -e 'def okl: if . == null then false else (type=="array" and all(.[]; type=="string")) end; (.dependencies|type=="array") and all(.dependencies[]; type=="object" and ((has("deployed_files")|not) or (.deployed_files|okl))) and ((has("local_deployed_files")|not) or (.local_deployed_files|okl))' "$work/lock.json" >/dev/null 2>&1 \
    && jq -r --arg h "$HOME/" '[(.dependencies[]|(if has("deployed_files") then .deployed_files else [] end)), (if has("local_deployed_files") then .local_deployed_files else [] end)]|add|.[]|ltrimstr($h)|ltrimstr("./")' "$work/lock.json" >"$work/lock.deployed" 2>/dev/null \
    && awk -F/ '{for(i=1;i<NF;i++) if($i=="skills"){print tolower($(i+1)); break}}' "$work/lock.deployed" | LC_ALL=C sort -u >"$work/lock.names" \
    && lockfiles=ok
  return 0
}
# alt_deployed <dir under HOME>: the lock lists something under another skills dir of a target that also uses <dir> (apm 0.29.0 deploys the
# gemini, codex and copilot skills into ~/.agents/skills, so ~/.gemini/skills stays empty): positive evidence that apm deployed that target's
# skills, just not into <dir>.
alt_deployed() {
  local t d t2 e
  while read -r t d; do
    [ "$d" = "$1" ] || continue
    while read -r t2 e; do
      { [ "$t2" = "$t" ] && [ "$e" != "$1" ]; } || continue
      P="$e/" awk 'BEGIN{p=ENVIRON["P"]} index($0, p)==1 {f=1} END{exit !f}' "$work/lock.deployed" && return 0
    done <"$work/tslots"
  done <"$work/tslots"
  return 1
}
# lock_blocks <dir under HOME> <name>: a moved link must NOT be put back, because apm may have meant to deploy <dir>/<name> and failed. True when
#  - the lock cannot be read or fails its schema (what cannot be shown not to be a deployment is treated as one), or
#  - the lock lists <dir>/<name>, or something inside it, as deployed (apm put it there and it is gone), or
#  - apm deploys into <dir> (the lock lists some path directly under it) and knows the name: the manifest's skills at the ref, or any path of
#    the lock, in any dir. A package that deployed the name elsewhere and not here, into a dir it does deploy to, failed; or
#  - the lock lists nothing under <dir> and nothing under another skills dir of the same target (alt_deployed): the intended target paths are
#    not known offline, and a dir that got none of its deployments is as likely a failure as a dir apm never uses. Intent unknown: the loss stays.
# A name apm does not know at all (a skill the user installed) goes back in a dir apm deploys to.
lock_blocks() {
  local lc
  lock_ready
  [ "$lockfiles" = ok ] || return 0
  P="$1/$2" awk 'BEGIN{p=ENVIRON["P"]} $0==p || index($0, p "/")==1 {f=1} END{exit !f}' "$work/lock.deployed" && return 0
  if ! P="$1/" awk 'BEGIN{p=ENVIRON["P"]} index($0, p)==1 {f=1} END{exit !f}' "$work/lock.deployed"; then
    alt_deployed "$1" && return 1
    return 0
  fi
  lc="$(printf '%s' "$2" | tr 'A-Z' 'a-z')"
  has "$lc" "$work/provided.txt" && return 0
  has "$lc" "$work/now.skills" && return 0
  has "$lc" "$work/lock.names"
}
# print_links <dry|run|block>: the two lists, with counts, for a dry run, a run that moves the links, or a refusal
print_links() {
  local dir n l pm="" po="" verb="are"
  case "$1" in dry) pm="(dry run) " po="(dry run) " verb="would be" ;; block) po="BLOCKS: " verb="would be" ;; esac
  if [ -s "$work/links.move" ]; then
    echo "fleet-install: $pm$(wc -l <"$work/links.move" | tr -d ' ') per-skill link(s) to ~/.agents/skills/<name> or ~/.claude/skills/<name> $verb moved into the backup so apm deploys its own copy (put back on rollback, and for any skill apm does not deploy):" >&2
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
  rm -rf -- "$bkdir/cfg" "$bkdir/cfgs"   # whole copies of the config files (MCP server env, tokens): not kept for audit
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
  # trash.<date> dirs this script made, older than 7 days, go (nothing else under the state dir is touched)
  find "$sdir" -mindepth 1 -maxdepth 1 -type d -name 'trash.[0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]' -mtime +7 -exec rm -rf -- {} + 2>/dev/null || :
  bkdir=""
}
journal_strip() { # <grep -e options>: drop those lines from the journal; the file goes if nothing is left
  local t; [ -f "$jrn" ] || return 0
  t="$(mktemp "$jrn.XXXXXX")" || return 1
  grep -v "$@" "$jrn" >"$t"; [ $? -le 1 ] || { rm -f "$t"; return 1; }
  if [ -s "$t" ]; then mv -f "$t" "$jrn"; else rm -f "$t" "$jrn"; fi
}
unjournal_backup() { journal_strip -e '^backup ' -e '^apm ' -e '^record '; }   # the plugin ids of a migrate run stay
# check_inputs: what a run refuses before it touches anything: a config path that is a symlink (it is rewritten in place and the
# link could point anywhere), and a name in a deploy dir with a tab or a newline (every list in this script is line and tab delimited).
check_inputs() {
  local kind dir t d rel keys bad=0
  while read -r kind dir t; do
    { [ -e "$HOME/$dir" ] || [ -L "$HOME/$dir" ]; } && safe_rel "$dir" && [ -d "$HOME/$dir" ] || continue
    d="$HOME/$dir"
    if [ -n "$(find "$d" \( -name $'*\t*' -o -name $'*\n*' \) -print -quit 2>/dev/null)" ]; then
      echo "fleet-install: $d holds a name with a tab or a newline; rename or remove it first" >&2; bad=1
    fi
  done <"$slots"
  while read -r kind rel keys; do
    if [ -L "$HOME/$rel" ]; then echo "fleet-install: $HOME/$rel is a symlink; apm rewrites it in place, so a run refuses it. Replace the link with the real file first" >&2; bad=1; fi
  done <"$cfgs"
  [ "$bad" = 0 ]
}
# toml_part <file> <table> <drop|keep>: the file without, or with only, the tables [<table>] and [<table>.*] (also [[...]])
toml_part() {
  awk -v t="$2" -v m="$3" '
    /^[ \t]*\[/ { h=$0; sub(/^[ \t]*\[+[ \t]*/,"",h); sub(/[ \t]*\]+.*$/,"",h); gsub(/[ \t]/,"",h); in_t = (h==t || index(h, t ".")==1) }
    { if ((m=="keep") == (in_t ? 1 : 0)) print }' "$1"
}
# cfg_save <kind> <rel> <keys>: one entry of cfgs.txt into the backup (a whole copy, for the byte-for-byte case and as the source of the
# owned keys), recorded in $bkdir/cfgs as "<kind> <present|absent> <rel> <keys>". A JSON file that cannot be read, or is not an object,
# fails the backup, so the run never starts.
cfg_save() {
  local kind="$1" rel="$2" keys="$3" f="$HOME/$2" state=present dir; dir="$(dirname "$rel")"
  safe_rel "$dir" || { echo "fleet-install: $HOME/$dir is, or is behind, a symlink: cannot back up $f" >&2; return 1; }
  if [ -L "$f" ]; then echo "fleet-install: $f is a symlink: cannot back it up" >&2; return 1
  elif [ ! -e "$f" ]; then state=absent
  elif [ ! -f "$f" ]; then echo "fleet-install: $f is not a regular file: cannot back it up" >&2; return 1
  else
    mkdir -p "$bkdir/cfg/$dir" && cp -p "$f" "$bkdir/cfg/$rel" && cmp -s "$f" "$bkdir/cfg/$rel" || return 1
    if [ "$kind" = json ] && ! jq -e 'type=="object"' "$f" >/dev/null 2>&1; then
      echo "fleet-install: $f cannot be read as a JSON object, so apm's changes to it could not be undone: fix or move it aside; nothing was changed" >&2; return 1
    fi
  fi
  printf '%s %s %s %s\n' "$kind" "$state" "$rel" "$keys" >>"$bkdir/cfgs"
}
# json_obj <file>: the file is one JSON object; a file the harness is writing right now may be cut off, so it is read again a few times
json_obj() { local i; for i in 1 2 3 4 5; do jq -e 'type=="object"' "$1" >/dev/null 2>&1 && return 0; sleep 0.2; done; return 1; }
# cfg_commit <file> <new file, or - to remove it> <cksum read before>: publish <new> only if nothing else wrote the file since that
# read, as far as a shell can tell. A hard link to the inode about to be replaced is made first and compared with the checksum, the
# file must still be that inode, and after the rename the old inode is compared again: a write that slipped in between puts the
# harness's latest content back (return 1: the caller reads again and retries). Return 2: the rename or remove itself failed.
cfg_commit() {
  local f="$1" new="$2" c0="$3" hl="$1.rollback-hl.$$" r
  if ! ln -- "$f" "$hl" 2>/dev/null; then   # no hard links here: the plain check
    [ "$(cksum <"$f")" = "$c0" ] || return 1
    if [ "$new" = - ]; then rm -f -- "$f" || return 2; else mv -f "$new" "$f" || return 2; fi
    return 0
  fi
  if [ "$(cksum <"$hl")" = "$c0" ] && [ "$f" -ef "$hl" ]; then
    if [ "$new" = - ]; then rm -f -- "$f"; else mv -f "$new" "$f"; fi; r=$?
    if [ "$r" != 0 ]; then rm -f "$hl"; return 2; fi
    if [ "$(cksum <"$hl")" = "$c0" ]; then rm -f "$hl"; return 0; fi
    mv -f "$hl" "$f" 2>/dev/null; return 1
  fi
  rm -f "$hl"; return 1
}
# cfg_put <backup dir> <kind> <state> <rel> <keys> [source]: put back what apm owns in one file, never the rest of it, and only if it
# differs. [source] is the saved whole file when it is not <backup>/cfg/<rel>. Compare-and-swap (cfg_commit), retried a few times; a file
# that keeps changing, or that cannot be fixed, fails the restore. A file that is not JSON after several reads is replaced as a whole,
# except ~/.claude.json, which the harness writes constantly and which is never replaced from a snapshot.
cfg_put() {
  local b="$1" kind="$2" state="$3" rel="$4" keys="$5" f="$HOME/$4" bf="${6:-$1/cfg/$4}" dir i c0 r tmp keyjson curk bakk; dir="$(dirname "$rel")"
  safe_rel "$dir" || { echo "fleet-install: $HOME/$dir is, or is behind, a symlink; not restoring $f" >&2; return 1; }
  if [ -L "$f" ]; then echo "fleet-install: $f is a symlink; not restoring it" >&2; return 1; fi
  if [ ! -e "$f" ]; then [ "$state" = absent ] && return 0; put_file "$bf" "$f" && return 0; echo "fleet-install: could not restore $f" >&2; return 1; fi
  [ -f "$f" ] || { echo "fleet-install: $f is not a regular file; not restoring it" >&2; return 1; }
  if [ "$kind" = json ]; then
    keyjson="$(jq -cn --arg k "$keys" '$k|split(",")')" || return 1
    [ "$state" = present ] || { [ -s "$work/empty.json" ] || echo '{}' >"$work/empty.json"; bf="$work/empty.json"; }
    if ! json_obj "$f"; then
      if [ "$rel" = .claude.json ]; then echo "fleet-install: $f cannot be read as JSON (the harness may be writing it); its MCP servers are not put back" >&2; return 1; fi
      echo "fleet-install: $f is no longer JSON; it is replaced as a whole" >&2   # apm left something that is not JSON
      if [ "$state" = present ]; then put_file "$bf" "$f" || { echo "fleet-install: could not restore $f" >&2; return 1; }
      else rm -f -- "$f" || { echo "fleet-install: could not remove $f" >&2; return 1; }; fi
      return 0
    fi
  fi
  for i in 1 2 3 4 5; do
    c0="$(cksum <"$f")"
    tmp="$(mktemp "$f.rollback.XXXXXX")" || return 1
    if [ "$kind" = json ]; then
      # the secrets in these files (MCP server env) stay off argv: the saved copy is read from a file
      cp -p "$f" "$tmp" && jq --argjson keys "$keyjson" --slurpfile s "$bf" 'reduce $keys[] as $k (.; if ($s[0]|has($k)) then .[$k]=$s[0][$k] else del(.[$k]) end)' "$f" >"$tmp" || { rm -f "$tmp"; echo "fleet-install: could not restore the keys of $f (is the harness writing it?)" >&2; return 1; }
      if jq -e --slurpfile n "$tmp" '. == $n[0]' "$f" >/dev/null 2>&1; then rm -f "$tmp"; return 0; fi   # ours already as saved: a rewrite would only reformat the file
      if [ "$state" = present ] && jq -e --slurpfile o "$bf" '. == $o[0]' "$tmp" >/dev/null 2>&1; then cp -p "$bf" "$tmp"   # only our keys differed: the original, byte for byte
      elif [ "$state" = absent ] && jq -e '. == {}' "$tmp" >/dev/null 2>&1; then   # a file apm made and nothing else wrote to
        rm -f "$tmp"; cfg_commit "$f" - "$c0"; r=$?
        [ "$r" != 0 ] || return 0
        [ "$r" != 2 ] || { echo "fleet-install: could not remove $f" >&2; return 1; }
        continue
      fi
    else
      curk="$(toml_part "$f" "$keys" keep)"; bakk=""; [ "$state" != present ] || bakk="$(toml_part "$bf" "$keys" keep)"
      if [ "$curk" = "$bakk" ]; then rm -f "$tmp"; return 0; fi
      cp -p "$f" "$tmp" && { toml_part "$f" "$keys" drop; [ "$state" != present ] || toml_part "$bf" "$keys" keep; } >"$tmp" || { rm -f "$tmp"; echo "fleet-install: could not restore the $keys tables of $f" >&2; return 1; }
      if [ "$state" = absent ] && [ -z "$(tr -d ' \t\r\n' <"$tmp")" ]; then
        rm -f "$tmp"; cfg_commit "$f" - "$c0"; r=$?
        [ "$r" != 0 ] || return 0
        [ "$r" != 2 ] || { echo "fleet-install: could not remove $f" >&2; return 1; }
        continue
      fi
    fi
    cfg_commit "$f" "$tmp" "$c0"; r=$?
    [ "$r" != 0 ] || return 0
    rm -f "$tmp"
    [ "$r" != 2 ] || { echo "fleet-install: could not write $f" >&2; return 1; }
  done
  echo "fleet-install: $f kept changing while it was restored; its apm-owned keys are not put back" >&2; return 1
}
make_backup() {
  local kind dir t rel keys
  state_ok 1 || return 1
  bkdir="$(mktemp -d "$sdir/fleet-install-backup.XXXXXX")" || { bkdir=""; return 1; }
  printf 'backup lock=%s manifest=%s path=%s\n' "$hadlock" "$had" "$bkdir" >>"$jrn" || return 1
  printf 'lock=%s\nmanifest=%s\n' "$hadlock" "$had" >"$bkdir/meta" && cp "$slots" "$bkdir/slots" && mkdir "$bkdir/tree" || return 1
  # every deploy dir, as it is now or as absent: a restore removes what apm added to it (the tree below is its listing)
  : >"$bkdir/dirs" || return 1
  while read -r kind dir t; do
    if [ ! -e "$HOME/$dir" ] && [ ! -L "$HOME/$dir" ]; then echo "absent $dir" >>"$bkdir/dirs" || return 1; continue; fi
    safe_rel "$dir" || { echo "fleet-install: $HOME/$dir is, or is behind, a symlink: cannot back it up" >&2; return 1; }
    echo "present $dir" >>"$bkdir/dirs" && mkdir -p "$bkdir/tree/$dir" && cp -a "$HOME/$dir/." "$bkdir/tree/$dir/" || return 1
  done <"$slots"
  : >"$bkdir/cfgs" || return 1
  while read -r kind rel keys; do cfg_save "$kind" "$rel" "$keys" || return 1; done <"$cfgs"
  if [ "$hadlock" = 1 ]; then cp -a "$alock" "$bkdir/apm.lock.yaml" && cmp -s "$alock" "$bkdir/apm.lock.yaml" || return 1; fi
  if [ "$had" = 1 ]; then cp -a "$dst" "$bkdir/apm.yml" && cmp -s "$dst" "$bkdir/apm.yml" || return 1; fi
  : >"$bkdir/complete"
}
# backup_valid <backup dir>: a complete backup, every part its records promise present and well formed. Nothing is restored or deleted
# from one that is not. A backup without "dirs" is one an earlier version of this script made (its "cfgs" rows may be the old
# file/mcp kind): valid as it is.
backup_valid() {
  local b="$1" lock man kind dir t state rel keys why=""
  if [ ! -f "$b/complete" ] || [ ! -f "$b/meta" ] || [ ! -f "$b/slots" ]; then why="complete, meta or slots missing"
  else
    lock="$(sed -n 's/^lock=//p' "$b/meta")"; man="$(sed -n 's/^manifest=//p' "$b/meta")"
    case "$lock" in 0|1) ;; *) why="meta: lock='$lock'" ;; esac
    case "$man" in 0|1) ;; *) why="meta: manifest='$man'" ;; esac
    [ -n "$why" ] || { [ "$lock" != 1 ] || [ -f "$b/apm.lock.yaml" ]; } || why="apm.lock.yaml missing"
    [ -n "$why" ] || { [ "$man" != 1 ] || [ -f "$b/apm.yml" ]; } || why="apm.yml missing"
    if [ -z "$why" ]; then
      while read -r kind dir t; do
        case "$kind" in skills|agents|hooks) ;; *) why="slots: kind '$kind'"; break ;; esac
        case "$dir" in ''|/*|*..*) why="slots: dir '$dir'"; break ;; esac
        if [ -f "$b/dirs" ]; then
          if grep -qxF -- "present $dir" "$b/dirs"; then [ -d "$b/tree/$dir" ] || { why="the tree of $dir is missing"; break; }
          elif grep -qxF -- "absent $dir" "$b/dirs"; then :
          else why="dirs: no record of $dir"; break; fi
        fi
      done <"$b/slots"
    fi
    [ -n "$why" ] || [ ! -f "$b/dirs" ] || [ -f "$b/cfgs" ] || why="cfgs missing"
    if [ -z "$why" ] && [ -f "$b/cfgs" ]; then
      while read -r kind state rel keys; do
        case "$kind" in json|toml) [ -n "$keys" ] || { why="cfgs: no keys for $rel"; break; } ;; file|mcp) ;; *) why="cfgs: kind '$kind'"; break ;; esac
        case "$rel" in ''|/*|*..*) why="cfgs: path '$rel'"; break ;; esac
        case "$state" in present|link) [ -f "$b/cfg/$rel" ] || { why="the saved copy of $rel is missing"; break; } ;; absent) ;; *) why="cfgs: state '$state'"; break ;; esac
      done <"$b/cfgs"
    fi
  fi
  [ -z "$why" ] && return 0
  echo "fleet-install: the backup $b is incomplete or malformed ($why)" >&2; return 1
}
# restore_content <backup dir> <1: also the manifest>: every deploy dir goes back to what it was: an entry that differs now is replaced
# from the backup (removed first, so the copy never lands inside a directory), an entry the backup does not have is removed, and a dir
# that did not exist is removed; then the apm-owned keys of the hook and config files, the lock (and manifest). Nothing is followed
# through a symlink. A backup without a "dirs" record (an older script made it) only replaces what it holds.
restore_content() {
  local b="$1" bad=0 kind dir t n tgt lockflag manflag state rel keys mirror=0
  backup_valid "$b" || { echo "fleet-install: nothing is restored or deleted from it" >&2; return 1; }
  [ ! -L "$HOME/.apm" ] || { echo "fleet-install: $HOME/.apm is a symlink; not restoring" >&2; return 1; }
  lockflag="$(sed -n 's/^lock=//p' "$b/meta")"; manflag="$(sed -n 's/^manifest=//p' "$b/meta")"
  [ ! -f "$b/dirs" ] || mirror=1
  while read -r kind dir t; do
    if [ "$mirror" = 1 ] && grep -qxF -- "absent $dir" "$b/dirs"; then
      if [ -e "$HOME/$dir" ] || [ -L "$HOME/$dir" ]; then
        if ! safe_rel "$dir"; then echo "fleet-install: $HOME/$dir is behind a symlink; not removing it" >&2; bad=1; continue; fi
        shq rm -rf -- "$HOME/$dir" || { echo "fleet-install: could not remove $HOME/$dir" >&2; bad=1; }
      fi
      continue
    fi
    [ -d "$b/tree/$dir" ] || continue
    if ! safe_rel "$dir"; then echo "fleet-install: $HOME/$dir is behind a symlink; not restoring it" >&2; bad=1; continue; fi
    mkdir -p "$HOME/$dir" && ls -A "$b/tree/$dir" >"$b/.ls" || { echo "fleet-install: cannot restore $HOME/$dir" >&2; bad=1; continue; }
    while IFS= read -r n; do
      tgt="$HOME/$dir/$n"
      # a link is compared as a link (diff would follow it, and an apm copy of the same content would pass for the link)
      if [ -L "$b/tree/$dir/$n" ] || [ -L "$tgt" ]; then
        if [ -L "$b/tree/$dir/$n" ] && [ -L "$tgt" ] && [ "$(readlink "$b/tree/$dir/$n")" = "$(readlink "$tgt")" ]; then continue; fi
      elif [ -e "$tgt" ] && diff -rq "$b/tree/$dir/$n" "$tgt" >/dev/null 2>&1; then continue; fi
      shq rm -rf -- "$tgt" && shq cp -a -- "$b/tree/$dir/$n" "$tgt" || { echo "fleet-install: could not restore $tgt" >&2; bad=1; }
    done <"$b/.ls"
    if [ "$mirror" = 1 ]; then   # what apm added since; the listing is written out first, so a find that dies is a failure, not an empty list
      shq find "$HOME/$dir" -mindepth 1 -maxdepth 1 -print0 >"$b/.live" 2>/dev/null || { echo "fleet-install: cannot list $HOME/$dir" >&2; bad=1; continue; }
      while IFS= read -r -d '' tgt; do
        n="${tgt##*/}"
        grep -qxF -- "$n" "$b/.ls" || shq rm -rf -- "$tgt" || { echo "fleet-install: could not remove $tgt" >&2; bad=1; }
      done <"$b/.live"
    fi
  done <"$b/slots"
  # the apm-owned keys of the hook and config files (a backup made by an older script has none)
  if [ -f "$b/cfgs" ]; then
    while read -r kind state rel keys; do
      case "$kind" in
        file|mcp)   # a row an earlier version made: no keys in it, and kind mcp holds only the mcpServers value. Decode it with this run's table.
          keys="$(awk -v r="$rel" '$2==r {print $1, $3; exit}' "$cfgs")"
          if [ -z "$keys" ]; then echo "fleet-install: the backup has a record of $rel, which this script does not manage; not restoring it" >&2; bad=1; continue; fi
          [ "$state" != link ] || state=present
          t=""
          if [ "$kind" = mcp ] && [ "$state" = present ]; then t="$work/legacy-mcp.json"; jq -c '{mcpServers: .}' "$b/cfg/$rel" >"$t" || { bad=1; continue; }; fi
          cfg_put "$b" "${keys%% *}" "$state" "$rel" "${keys#* }" "$t" || bad=1 ;;
        *) cfg_put "$b" "$kind" "$state" "$rel" "$keys" || bad=1 ;;
      esac
    done <"$b/cfgs"
  fi
  if [ "$lockflag" = 1 ]; then put_file "$b/apm.lock.yaml" "$alock" || { echo "fleet-install: could not restore $alock" >&2; bad=1; }
  else { [ ! -d "$alock" ] && rm -f -- "$alock"; } || { echo "fleet-install: could not remove $alock" >&2; bad=1; }; fi
  if [ "${2:-0}" = 1 ]; then
    if [ "$manflag" = 1 ]; then put_file "$b/apm.yml" "$dst" || { echo "fleet-install: could not restore $dst" >&2; bad=1; }
    else { [ ! -d "$dst" ] && rm -f -- "$dst"; } || { echo "fleet-install: could not remove $dst" >&2; bad=1; }; fi
  fi
  [ "$bad" = 0 ]
}
# live_writer: the journal's apm record ("apm pid=<pid> pgid=<pgid> start=<ps lstart>", written by the shell that became apm) names a
# process that is still alive, or a process group (other than our own) that still has a member: a wrapper killed outright leaves apm
# running, and a second writer to the same dirs and configs would be undone by, or undo, a recovery.
live_writer() {
  local line pid pgid start cur mypg
  line="$(grep '^apm ' "$jrn" | tail -1)"; [ -n "$line" ] || return 1
  pid="$(sed -n 's/^apm pid=\([0-9]*\) .*/\1/p' <<<"$line")"; pgid="$(sed -n 's/^apm pid=[0-9]* pgid=\([0-9]*\) .*/\1/p' <<<"$line")"; start="${line#*start=}"
  if [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null; then
    cur="$(ps -o lstart= -p "$pid" 2>/dev/null)"
    if [ -z "$start" ] || [ -z "$cur" ] || [ "$cur" = "$start" ]; then return 0; fi   # same pid, same start time: not a recycled one
  fi
  mypg="$(ps -o pgid= -p $$ 2>/dev/null | tr -d ' ')"
  if [ -n "$pgid" ] && [ "$pgid" != "$mypg" ] && ps -A -o pid=,pgid= 2>/dev/null | awk -v g="$pgid" -v me="$$" '$2==g && $1!=me {f=1} END{exit !f}'; then return 0; fi
  return 1
}
# A run killed after its backup was journaled is undone from that backup before anything else happens, and every plugin it had
# uninstalled (a journaled id) is checked against the listing and installed again if missing; a journal that lists plugins which are
# all installed already is cleared as it is. The whole journal and the backup are validated before anything is touched, and a live apm of
# the killed run stops everything. The backup goes only after the plugins were dealt with, and the journal only when all of it worked
# (if the content is back but a plugin is not, the plugin ids stay).
recover_journal() {
  local line rb="" rec="" b id ids=() nok=0 rcok=1
  [ -f "$jrn" ] || return 0
  critical_begin
  while IFS= read -r line; do
    case "$line" in
      '') ;;
      backup\ *) b="${line#*path=}"; own_bk "$b" || die "the journal $jrn names a backup outside $sdir ($b); remove that line by hand"; rb="$b" ;;
      apm\ *) ;;
      enabled\ *|disabled\ *) [[ "${line#* }" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*@[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || die "the journal $jrn has a line that is not a plugin id ('$line'); fix or remove it by hand"
         if [ "${line%% *}" = enabled ]; then won+=("${line#* }"); else woff+=("${line#* }"); fi ;;   # what the id's state was before the run
      record\ *) rec="${line#record }"   # the saved copy of Claude's plugin record: next to the live one, under the name the migrate step gave it
         case "$rec" in "$pdst".bak-*) [[ "${rec#"$pdst".bak-}" != */* ]] || die "the journal $jrn names a plugin record copy that is not ours ($rec)" ;; *) die "the journal $jrn names a plugin record copy that is not ours ($rec)" ;; esac ;;
      *) [[ "$line" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*@[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || die "the journal $jrn has a line that is not a plugin id ('$line'); fix or remove it by hand"
         ids+=("$line") ;;
    esac
  done <"$jrn"
  if live_writer; then die "the apm of a previous run is still running ($(grep '^apm ' "$jrn" | tail -1)); nothing was changed. Wait for it or stop it, then run again"; fi
  [ "${#ids[@]}" = 0 ] || [ "$HAVE_CLAUDE" = 1 ] || die "the journal $jrn lists plugins to install again, but claude is not installed; nothing was changed"
  if [ -n "$rb" ] && { [ -d "$rb" ] || [ -L "$rb" ]; }; then
    state_ok 0 || die "cannot trust $sdir; the journal and the backup are kept"
    [ ! -L "$rb" ] || die "the backup $rb is a symlink; the journal and the backup are kept"
    if [ -f "$rb/complete" ]; then
      backup_valid "$rb" || die "nothing was changed; the journal and the backup are kept"
    fi
  fi
  [ -z "$rec" ] || { [ -f "$rec" ] && [ ! -L "$rec" ]; } || die "the plugin record copy $rec named by the journal is gone; nothing was changed, the journal and the backup are kept"
  # An id without a state line comes from a journal an older run wrote, or from a listing that did not say. The state is read from the
  # copy of ~/.claude/settings.json the backup took before the first uninstall (enabledPlugins) when there is one; an id it does not settle
  # stays unknown, and is not enabled or disabled on a guess.
  if [ -n "$rb" ] && [ -f "$rb/complete" ] && [ -f "$rb/cfg/.claude/settings.json" ] && [ ! -L "$rb/cfg/.claude/settings.json" ]; then
    for id in ${ids[@]+"${ids[@]}"}; do
      if in_won "$id" || in_woff "$id"; then continue; fi
      case "$(jq -r --arg id "$id" '.enabledPlugins[$id] | if .==true then "on" elif .==false then "off" else "?" end' "$rb/cfg/.claude/settings.json" 2>/dev/null)" in
        on)  won+=("$id");  printf 'enabled %s\n' "$id" >>"$jrn" || die "cannot write the journal $jrn" ;;
        off) woff+=("$id"); printf 'disabled %s\n' "$id" >>"$jrn" || die "cannot write the journal $jrn" ;;
      esac   # written to the journal at once: the backup that is the source goes before the plugins are checked, and a retry must not lose them
    done
  fi
  if [ -n "$rb" ] && [ -d "$rb" ]; then
    if [ -f "$rb/complete" ]; then
      echo "fleet-install: a previous run was killed after its backup; restoring from $rb" >&2
      restore_content "$rb" 1 || die "could not restore from $rb; the journal and the backup are kept"
    else echo "fleet-install: the backup $rb of a killed run is incomplete, so that run had changed nothing; discarding it" >&2; fi
  fi
  # Claude's own record first: it lists the plugins as installed, and the check below looks at their dirs
  if [ -n "$rec" ]; then restore_record "$rec" || rcok=0; fi
  if [ "${#ids[@]}" -gt 0 ]; then
    echo "fleet-install: a previous run was killed while it had plugins uninstalled; making sure they are installed: ${ids[*]}" >&2
    reconcile_natives "${ids[@]}" || nok=1
  fi
  [ "$rcok" = 1 ] || die "the plugin record $pdst could not be put back (named above); the journal and the backup are kept"
  if [ -n "$rb" ] && [ -d "$rb" ]; then bkdir="$rb"; drop_backup; fi   # the content is done
  unjournal_backup || die "cannot update the journal $jrn"
  [ "$nok" = 0 ] || die "plugins a previous run uninstalled are still missing (named above); the journal $jrn keeps their ids. Install them, then run again"
  rm -f "$jrn" || die "cannot remove the journal $jrn"
  won=() woff=()   # that journal is done: what it said about the enabled state is not about this run
  critical_end
  [ "$stopreq" = 0 ] || exit 143
}
paths_ok() { [ ! -L "$HOME/.apm" ] && [ ! -L "$dst" ] && [ ! -L "$alock" ] && [ ! -L "$jrn" ] && [ ! -d "$dst" ] && [ ! -d "$alock" ]; }
run_apm() { # <log>: no wrapping, rich wraps to $COLUMNS when output is piped and a wrapped key cannot be trusted (see the parse below)
  # the shell that becomes apm (exec keeps its pid) first writes pid, process group and start time into the journal: see live_writer
  journal_strip -e '^apm '
  COLUMNS=1000 TERM=dumb NO_COLOR=1 sh -c 'printf "apm pid=%s pgid=%s start=%s\n" "$$" "$(ps -o pgid= -p $$ 2>/dev/null | tr -d " ")" "$(ps -o lstart= -p $$ 2>/dev/null)" >>"$1"; shift; exec "$@"' sh "$jrn" apm install -g 2>&1 | tee "$1"; rc=${PIPESTATUS[0]}
  journal_strip -e '^apm '
}

# --- 2. apm reads one manifest, ~/.apm/apm.yml: back everything up, remove doubled natives, swap it in, install, check ----
src="$work/wrapper.yml" dst="$HOME/.apm/apm.yml"
if [ "$DRY" = 1 ]; then
  echo "+ back up the deployed skill and agent dirs, the hook script dirs, the hook and config files apm merges into, the apm lock and the manifest (into $sdir), install the wrapper pinned to $REF as $dst, then apm install -g,"
  echo "+ then check that no deployed skill or agent was lost (restoring the backup if one was)"
  if [ -s "$jrn" ]; then echo "+ first finish what the journal $jrn records: restore the backup it names, and install again every plugin it lists that is missing"; fi
  check_inputs || echo "fleet-install: (dry run) a real run would stop here, before changing anything" >&2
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
  check_inputs || die "refusing to run; nothing was changed"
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
  trap '' PIPE   # from here every way out goes through the rollback: a dead stderr must not kill the shell before it
  # Per-skill links to ~/.agents/skills/<name> or ~/.claude/skills/<name>: the backup holds them (as links); they leave the deploy dirs so apm deploys its own copy.
  # Each is verified once more right before any moves: still the link that was scanned, still in the backup as it is, still exactly the
  # agents or claude dir, and the deploy dir still has no symlink in its path. All are verified before the first is removed, so a link
  # that goes through another link of the list (~/.codex/skills/x -> ~/.claude/skills/x -> ~/.agents/skills/x) is not seen broken.
  if [ -s "$work/links.move" ]; then
    print_links run
    while IFS=$'\t' read -r dir n l; do
      { safe_rel "$dir" && [ -L "$HOME/$dir/$n" ] && [ "$(readlink "$HOME/$dir/$n")" = "$l" ] && [ "$(readlink "$bkdir/tree/$dir/$n" 2>/dev/null)" = "$l" ] \
          && movable_link "$dir" "$HOME/$dir/$n" "$n"; } || die "the link $HOME/$dir/$n changed since it was scanned, or is not in the backup as it is; nothing was moved"
    done <"$work/links.move"
    while IFS=$'\t' read -r dir n l; do
      { [ -L "$HOME/$dir/$n" ] && [ "$(readlink "$HOME/$dir/$n")" = "$l" ]; } || die "the link $HOME/$dir/$n changed just before it was moved; the run is undone"
      rm -f -- "$HOME/$dir/$n" || die "could not move the link $HOME/$dir/$n"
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
      printf 'record %s\n' "$pbak" >>"$jrn" || die "cannot write the journal $jrn"   # a killed run is finished from this line, not from this shell
      echo "fleet-install: backed up $pdst to $pbak" >&2
    fi
    # Rollback is armed (txn=1) and knows the backup; now each uninstall is journaled BEFORE claude runs, so an uninstall
    # that fails or dies half way is reconciled by rollback too.
    # Whether each id was enabled is journaled with it (one write, before the uninstall): `claude plugin uninstall` also removes the id
    # from enabledPlugins, and a rollback must give back both. The listing's "enabled" is read as it is, true or false; a listing that
    # does not say falls back to enabledPlugins in ~/.claude/settings.json; with neither the id is not uninstalled (its state is never guessed).
    for id in ${hook_dups[@]+"${hook_dups[@]}"} ${skill_dups[@]+"${skill_dups[@]}"}; do
      st="$(plugin_state "$id" "$listing")"
      case "$st" in
        on)  won+=("$id");  printf 'enabled %s\n%s\n' "$id" "$id" >>"$jrn" || die "cannot write the journal $jrn" ;;
        off) woff+=("$id"); printf 'disabled %s\n%s\n' "$id" "$id" >>"$jrn" || die "cannot write the journal $jrn" ;;
        *)   die "cannot tell whether $id is enabled (neither claude plugin list --json nor settings.json says), so it is not uninstalled: it could not be put back in its state" ;;
      esac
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
  # A moved link whose skill apm did not deploy goes back as it was (from the backup's copy of it): its target is still the real dir in
  # ~/.agents/skills or ~/.claude/skills, so nothing is shadowed, and nothing replaced it, so it is not a loss. A failed deployment must stay
  # a loss and never be hidden by a link, so it does not go back when lock_blocks says apm deploys, or may have meant to deploy, that name in
  # that dir (a name our own packages ship counts, but only in a dir apm deploys to). A dir apm does not use (apm 0.29.0 puts the gemini and
  # codex skills in ~/.agents/skills only) has nothing in the lock while another dir of the same target does, so every link in it goes back.
  # The slot must still be empty, and the link that comes out must read back as the backup's text, or the run is undone.
  if [ -s "$work/links.move" ]; then
    relinked=0 relinked_claude=0
    while IFS=$'\t' read -r dir n l; do
      [ -e "$HOME/$dir/$n" ] || [ -L "$HOME/$dir/$n" ] && continue
      if lock_blocks "$dir" "$n"; then
        if has "$(printf '%s' "$n" | tr 'A-Z' 'a-z')" "$work/now.skills"; then echo "fleet-install: ~/$dir/$n is a skill apm should have deployed; its link is not put back" >&2
        else echo "fleet-install: apm deploys or may have meant to deploy ~/$dir/$n (its lock or the manifest says so, or the lock cannot be read), and it is not there; the link is not put back" >&2; fi
        continue
      fi
      bl="$(readlink "$bkdir/tree/$dir/$n")" && safe_rel "$dir" && [ ! -e "$HOME/$dir/$n" ] && [ ! -L "$HOME/$dir/$n" ] \
        && ln -s -- "$bl" "$HOME/$dir/$n" && [ "$(readlink "$HOME/$dir/$n")" = "$bl" ] \
        || die "could not put the link $HOME/$dir/$n back: the slot is taken, or the link did not come out as the backup's"
      if link_exact "$HOME/$dir/$n" "$n" .claude/skills; then relinked_claude=$((relinked_claude+1)); else relinked=$((relinked+1)); fi
    done <"$work/links.move"
    [ "$relinked" = 0 ] || echo "fleet-install: $relinked link(s) to ~/.agents/skills put back: apm deploys no skill of that name there" >&2
    [ "$relinked_claude" = 0 ] || echo "fleet-install: $relinked_claude link(s) to ~/.claude/skills put back: apm deploys no skill of that name there" >&2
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
  # apm can exit 0 without deploying a skill it was asked for, or leave the old bundled copy in its place. When the selected ref's apm.yml
  # installs security-audit (the external skill that replaced the bundled one), a healthy pinned copy must be deployed now: SKILL.md and
  # validate-findings.cjs regular files (a link to one passes), SKILL.md naming both validators of the pinned upstream skill (as step 3 of
  # the README migration note). With claude as a target the copy that counts is the one in ~/.claude/skills, where the old bundled skill
  # lived; without it, one healthy copy of any target is enough. The other directories are not required to be healthy: apm puts several
  # targets in ~/.agents/skills and does not clean the rest. If the check fails, the run is undone.
  if has 'cloudflare/security-audit-skill/skills/security-audit' "$work/covered.txt"; then
    sa_need=""; has claude "$work/targets.txt" && sa_need=.claude/skills/security-audit
    sa_ok=0
    while IFS=$'\t' read -r kind _ path; do
      [ "$kind" = skills ] || continue
      [ "${path##*/}" = security-audit ] || continue
      [ -z "$sa_need" ] || [ "$path" = "$sa_need" ] || continue
      d="$HOME/$path"
      if [ -f "$d/SKILL.md" ] && [ -f "$d/validate-findings.cjs" ] && grep -qF 'validate-findings.cjs' "$d/SKILL.md" && grep -qF 'validate-coverage-ledger.cjs' "$d/SKILL.md"; then sa_ok=1; break; fi
    done <"$work/after.txt"
    [ "$sa_ok" = 1 ] || die "apm install -g exited 0, but no healthy security-audit skill of the pinned upstream version is deployed${sa_need:+ at ~/$sa_need} (missing, incomplete, or still the old bundled one); restoring the backup"
  fi
  # The commit: the transaction is over, and a journal left behind would make the next run undo a good install. The removal and the flag
  # are one step no signal can split, and a journal that cannot be removed means the run is not committed: it is undone, backup intact.
  trap 'stopreq=1' INT TERM HUP
  if rm -f -- "$jrn" && [ ! -e "$jrn" ]; then committed=1; fi
  exit_on_signals
  [ "$committed" = 1 ] || die "cannot remove the journal $jrn; the run is undone"
  if [ "$lockmoved" = 1 ] && [ "$hadlock" = 1 ]; then
    keep="$(mktemp "$alock.bak-$(date +%Y%m%d%H%M%S).XXXXXX")" && cp -p "$bkdir/apm.lock.yaml" "$keep" && echo "fleet-install: the previous $alock is kept at $keep" >&2 \
      || echo "fleet-install: warning: could not keep the previous $alock; it is in $bkdir" >&2
  fi
  keep_backup
  [ "$stopreq" = 0 ] || exit 143   # a stop that came during the commit: the run is committed, and ends here
fi

# --- 2b. Codex agents (issue #330): the generated TOMLs, which apm cannot write ------------------------------------------------
# A file in ~/.codex/agents is the toolkit's own only when it is a regular file whose first line says scripts/generate-codex-agents
# wrote it and ends with the sha256 of the rest of the file, and that still matches. Only that kind is ever replaced. Every other
# file this step has a claim on is moved (never overwritten, never deleted) into a dated backup dir beside the agents dir, and the
# output names it and why: a file of a name the toolkit writes now or once wrote through apm that is not its own ("not written by
# the toolkit"), a generated file that was edited ("edited"), and a generated file the chosen --ref no longer ships ("retired").
# Other files stay, and nothing is followed through a symlink.
codex_agents="$HOME/.codex/agents"
sha256_of() { if command -v sha256sum >/dev/null 2>&1; then sha256sum | cut -d' ' -f1; else shasum -a 256 | cut -d' ' -f1; fi; }
# codex_state <path>: own (generated, unedited), edited (generated, since changed) or foreign (anything else, a symlink included)
codex_state() {
  local first
  { [ -f "$1" ] && [ ! -L "$1" ]; } || { echo foreign; return; }
  first="$(head -n 1 -- "$1" 2>/dev/null)"
  case "$first" in
    "# Generated by plugly-toolkit scripts/generate-codex-agents "*" sha256="*) ;;
    *) echo foreign; return ;;
  esac
  if [ "${first##* sha256=}" = "$(tail -n +2 -- "$1" | sha256_of)" ]; then echo own; else echo edited; fi
}
# codex_exists <path>: does a lookup of this name find something (a dangling link counts). A test replaces this line to simulate a filesystem that ignores case.
codex_exists() { [ -e "$1" ] || [ -L "$1" ]; }
gen_names=(); for f in "$work"/codex-gen/*.toml; do [ -e "$f" ] && gen_names+=("$(basename "$f")"); done
in_list() { local n="$1"; shift; local x; for x in "$@"; do [ "$x" = "$n" ] && return 0; done; return 1; }
old_names=(); [ ! -s "$work/toolkit-codex-agents.txt" ] || while IFS= read -r f; do old_names+=("$f"); done <"$work/toolkit-codex-agents.txt"
if [ "${#gen_names[@]}" -gt 0 ] || [ "${#old_names[@]}" -gt 0 ] || [ -d "$codex_agents" ]; then
  if [ -L "$HOME/.codex" ] || [ -L "$codex_agents" ]; then
    echo "fleet-install: warning: $codex_agents is behind a symlink; Codex agents there were not checked or written" >&2
  else
    move_names=(); move_why=(); write_names=()
    if [ -d "$codex_agents" ]; then
      for e in "$codex_agents"/*.toml; do
        { [ -e "$e" ] || [ -L "$e" ]; } || continue
        f="$(basename "$e")"; st="$(codex_state "$e")"
        if in_list "$f" ${gen_names[@]+"${gen_names[@]}"}; then
          case "$st" in own) ;; edited) move_names+=("$f"); move_why+=("edited") ;; *) move_names+=("$f"); move_why+=("not written by the toolkit") ;; esac
        elif [ "$st" = own ] || [ "$st" = edited ]; then
          move_names+=("$f"); move_why+=("$([ "$st" = own ] && echo retired || echo 'edited, and retired')")
        elif in_list "$f" ${old_names[@]+"${old_names[@]}"}; then
          move_names+=("$f"); move_why+=("not written by the toolkit")
        fi
      done
    fi
    # A filesystem that ignores case (the macOS default) lists a person's Fast-Worker.toml under that name, yet looking up
    # fast-worker.toml finds it. Names only: an entry e is the same entry as the generated name f when e is not f, e in lower case
    # is f, the listing holds no exact f, and the lookup of f succeeds. Where case is kept that lookup fails and e stays.
    # The same for the names an earlier install wrote (old_names); force_names: a generated name whose entry is moved away under another spelling.
    listing=(); skip_names=(); force_names=()
    if [ -d "$codex_agents" ]; then
      for e in "$codex_agents"/*.toml; do { [ -e "$e" ] || [ -L "$e" ]; } && listing+=("$(basename "$e")"); done
      for f in ${gen_names[@]+"${gen_names[@]}"} ${old_names[@]+"${old_names[@]}"}; do
        in_list "$f" ${listing[@]+"${listing[@]}"} && continue
        codex_exists "$codex_agents/$f" || continue
        matched=0
        for real in ${listing[@]+"${listing[@]}"}; do
          [ "$(printf '%s' "$real" | tr '[:upper:]' '[:lower:]')" = "$f" ] || continue
          matched=1; force_names+=("$f")
          in_list "$real" ${move_names[@]+"${move_names[@]}"} || { move_names+=("$real"); move_why+=("$([ "$(codex_state "$codex_agents/$real")" = edited ] && echo edited || echo 'not written by the toolkit')"); }
        done
        # The lookup finds the name but no listed entry is it (a filesystem may fold names in ways not known here): fail safe.
        if [ "$matched" = 0 ] && in_list "$f" ${gen_names[@]+"${gen_names[@]}"} && ! in_list "$f" ${skip_names[@]+"${skip_names[@]}"}; then
          skip_names+=("$f")
          echo "fleet-install: warning: Codex agent $f was not written: $codex_agents/$f exists but no listed file matches it, so it may be yours" >&2
        fi
      done
    fi
    for f in ${gen_names[@]+"${gen_names[@]}"}; do
      in_list "$f" ${skip_names[@]+"${skip_names[@]}"} && continue
      if in_list "$f" ${move_names[@]+"${move_names[@]}"} ${force_names[@]+"${force_names[@]}"} || ! codex_exists "$codex_agents/$f" || ! cmp -s "$work/codex-gen/$f" "$codex_agents/$f"; then write_names+=("$f"); fi
    done
    if [ "${#move_names[@]}" -gt 0 ]; then
      if [ "$DRY" = 1 ]; then
        list=""; i=0; while [ "$i" -lt "${#move_names[@]}" ]; do list="$list${list:+, }${move_names[$i]} (${move_why[$i]})"; i=$((i+1)); done
        echo "+ move ${#move_names[@]} file(s) out of $codex_agents into a $HOME/.codex/agents.toolkit-removed-$(date +%Y%m%d).* backup dir: $list"
      else
        moved="$(mktemp -d "$HOME/.codex/agents.toolkit-removed-$(date +%Y%m%d).XXXXXX")" || die "cannot create a backup dir for the Codex agents"
        i=0; while [ "$i" -lt "${#move_names[@]}" ]; do
          f="${move_names[$i]}"
          mv -n -- "$codex_agents/$f" "$moved/$f" || die "could not move $codex_agents/$f into $moved"
          echo "fleet-install: moved aside $codex_agents/$f to $moved/$f (${move_why[$i]}; never overwritten or deleted)" >&2
          i=$((i+1))
        done
      fi
    fi
    if [ "${#write_names[@]}" -gt 0 ]; then
      if [ "$DRY" = 1 ]; then
        echo "+ write ${#write_names[@]} Codex agent(s) (generated) into $codex_agents: ${write_names[*]}"
      else
        mkdir -p "$codex_agents" || die "cannot create $codex_agents"
        for f in "${write_names[@]}"; do
          tmp="$(mktemp "$codex_agents/.tmp-$f.XXXXXX")" || die "cannot write next to $codex_agents/$f"
          cp -- "$work/codex-gen/$f" "$tmp" && chmod 644 "$tmp" && mv -f -- "$tmp" "$codex_agents/$f" || { rm -f -- "$tmp"; die "could not write $codex_agents/$f"; }
        done
        echo "fleet-install: wrote ${#write_names[@]} Codex agent(s) to $codex_agents" >&2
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

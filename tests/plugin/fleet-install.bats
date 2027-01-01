#!/usr/bin/env bats
# scripts/fleet-install.sh against stub apm and claude binaries and a throwaway git checkout: no network, no real HOME.

ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"

absent() { ! grep -q -e "$1" "$CALLS" || { echo "unexpected call: $1" >&2; return 1; }; }

commit_fix() { git -C "$FIX" -c user.name=t -c user.email=t@t -c commit.gpgsign=false commit -qam "$1"; git -C "$FIX" rev-parse HEAD; }

setup() {
  export HOME="$BATS_TEST_TMPDIR/home"; mkdir -p "$HOME"
  unset XDG_STATE_HOME
  SD="$HOME/.local/state/plugly-toolkit"   # where the content backup lives
  STUBS="$BATS_TEST_TMPDIR/stubs"; mkdir -p "$STUBS"
  export CALLS="$BATS_TEST_TMPDIR/calls"; : >"$CALLS"
  export APM_PID="$BATS_TEST_TMPDIR/apm.pid"
  cat >"$STUBS/apm" <<'EOF'
#!/usr/bin/env bash
echo "apm $*" >>"$CALLS"
LOCK="$HOME/.apm/apm.lock.yaml"
if [ "$*" = "install -g" ]; then
  grep -q '^apm pid=' "$HOME/.apm/.fleet-install.journal" 2>/dev/null && echo "apm-record-present" >>"$CALLS"
  echo "apm-env COLUMNS=$COLUMNS TERM=$TERM NO_COLOR=$NO_COLOR" >>"$CALLS"
  if [ -e "$LOCK" ]; then echo "apm-lock present" >>"$CALLS"; else echo "apm-lock absent" >>"$CALLS"; fi
fi
# apm skill dirs: a real copy of each path in APM_DEPLOY (relative to HOME), over whatever is there (a link included)
deploy() { for p in ${APM_DEPLOY:-}; do rm -rf "${HOME:?}/$p"; mkdir -p "$HOME/$p"; echo "# deployed" >"$HOME/$p/SKILL.md"; done; deploy_audit; }
# security-audit, which the ref's apm.yml installs (external skill): APM_SA=new (default) the pinned upstream skill, old the bundled one
# the migration replaces (no upstream markers), none apm exits 0 and deploys nothing of it
# nofile: SKILL.md names both validators but validate-findings.cjs is not there; agents-only: the pinned skill in ~/.agents/skills only,
# the old bundled one still in ~/.claude/skills
pinned_audit() { rm -rf "$1"; mkdir -p "$1"; printf 'validate-findings.cjs\nvalidate-coverage-ledger.cjs\n' >"$1/SKILL.md"; : >"$1/validate-findings.cjs"; }
old_audit() { rm -rf "$1"; mkdir -p "$1"; echo "# security-audit (single-file red/blue/auditor)" >"$1/SKILL.md"; }
deploy_audit() {
  sa="$HOME/.claude/skills/security-audit"
  case "${APM_SA:-new}" in
    new) pinned_audit "$sa" ;;
    old) old_audit "$sa" ;;
    nofile) pinned_audit "$sa"; rm -f "$sa/validate-findings.cjs" ;;
    agents-only) old_audit "$sa"; pinned_audit "$HOME/.agents/skills/security-audit" ;;
  esac
}
# what a killed or failing apm leaves behind: a hook entry merged into settings.json, MCP servers into ~/.claude.json (which the
# harness also rewrites itself: numStartups), more text into the files in APM_TOUCH, the skills in APM_REMOVE gone, a new lock
merge_configs() {
  mkdir -p "$HOME/.claude"; f="$HOME/.claude/settings.json"; [ -f "$f" ] || echo '{}' >"$f"
  # APM_THEME: something the harness wrote meanwhile into the same file
  jq --arg t "${APM_THEME:-}" '.hooks.SessionStart += [{"hooks":[{"type":"command","command":"apm-hook"}]}] | if $t != "" then .theme=$t else . end' "$f" >"$f.n" && cat "$f.n" >"$f" && rm -f "$f.n"
  f="$HOME/.claude.json"; [ -f "$f" ] || echo '{}' >"$f"
  jq '.mcpServers.context7={command:"npx",env:{KEY:"secret-value"}} | .numStartups=99' "$f" >"$f.n" && mv "$f.n" "$f"
  if [ -n "${APM_TOML:-}" ]; then   # apm's MCP table, then the harness's own trust table, in the same file
    mkdir -p "$HOME/.codex"; printf '[mcp_servers.context7]\ncommand = "npx"\n\n[projects."/x"]\ntrust_level = "trusted"\n' >>"$HOME/.codex/config.toml"
  fi
  if [ -n "${APM_JSONSET:-}" ]; then   # "<file under HOME> <key> <json>": apm sets that key, and the harness bumps x
    read -r jf jk jv <<<"$APM_JSONSET"; jq --argjson v "$jv" ".\"$jk\"=\$v | .x=2" "$HOME/$jf" >"$HOME/$jf.n" && mv "$HOME/$jf.n" "$HOME/$jf"
  fi
  if [ -n "${APM_SYMLINK_CFG:-}" ]; then mv "$HOME/.claude.json" "$HOME/.claude.json.real"; ln -s "$HOME/.claude.json.real" "$HOME/.claude.json"; fi
  if [ -n "${APM_SYMLINK_RECORD:-}" ]; then mv "$HOME/.claude/plugins/installed_plugins.json" "$HOME/.claude/plugins/installed_plugins.json.real"; ln -s "$HOME/.claude/plugins/installed_plugins.json.real" "$HOME/.claude/plugins/installed_plugins.json"; fi
  for p in ${APM_TOUCH:-}; do mkdir -p "$(dirname "$HOME/$p")"; echo "apm wrote" >>"$HOME/$p"; done
  for p in ${APM_REMOVE:-}; do rm -rf "${HOME:?}/$p"; done
  deploy
  printf 'lockfile_version: "1"\ndependencies: []\n# apm-new\n' >"$LOCK"
  [ -z "${APM_LOCKDIR:-}" ] || chmod 555 "$HOME/$APM_LOCKDIR"   # nothing in that dir can be removed or written any more
  [ -z "${APM_ARM:-}" ] || : >"$APM_ARM"                        # tells a stub that the restore phase has begun
}
# a good run: apm rewrites its lock, and its stale cleanup deletes the paths (relative to HOME) in APM_REMOVE
good() {
  # a lock like apm's: our own package changed its hash, the third-party one keeps its commit and (unless a test says otherwise) its hash
  printf 'lockfile_version: "1"\ndependencies:\n- repo_url: stevengonsalvez/plugly-toolkit\n  resolved_commit: aaa\n  content_hash: sha256:own2\n- repo_url: vercel-labs/agent-skills\n  resolved_commit: %s\n  content_hash: %s\n' \
    "${APM_TP_COMMIT:-ccc}" "${APM_TP_HASH:-sha256:tp1}" >"$LOCK"
  # APM_LOCK_DEPLOYED: paths (relative to HOME) its lock lists as deployed, as apm 0.29.0 records them; APM_LOCK_BAD: a lock that is no YAML
  if [ -n "${APM_LOCK_DEPLOYED:-}" ]; then { echo '  deployed_files:'; for p in $APM_LOCK_DEPLOYED; do echo "  - $p"; done; } >>"$LOCK"; fi
  [ -z "${APM_LOCK_SCALAR:-}" ] || echo '  deployed_files: not-a-list' >>"$LOCK"   # valid YAML, not a list
  [ -z "${APM_LOCK_EXTRA:-}" ] || printf '%s\n' "$APM_LOCK_EXTRA" >>"$LOCK"   # a line verbatim at the end of the lock
  [ -z "${APM_LOCK_BAD:-}" ] || echo '{{{' >"$LOCK"
  for p in ${APM_REMOVE:-}; do rm -rf "${HOME:?}/$p"; done
  deploy
  for p in ${APM_DANGLE:-}; do rm -rf "${HOME:?}/$p"; ln -s /nonexistent-fleet-install-target "$HOME/$p"; done
  exit 0
}
case "${APM_MODE:-ok}" in
  ok) good ;;
  fail) echo "[x] boom"; exit 1 ;;
  hook-fail) merge_configs; echo "[x] boom"; exit 1 ;;
  merge-ok) merge_configs; good ;;
  hook-hang) merge_configs; echo $$ >"$APM_PID"; exec sleep 30 ;;
  hang) echo $$ >"$APM_PID"; exec sleep 30 ;;
  mismatch-root)
    [ -e "$LOCK" ] || good
    echo "[x] Failed to install APM dependencies: Content hash mismatch for stevengonsalvez/plugly-toolkit: expected a, got b."; exit 1 ;;
  mismatch-subpath)
    [ -e "$LOCK" ] || good
    echo "[x] Failed to install APM dependencies: Content hash mismatch for stevengonsalvez/plugly-toolkit/plugins/agytoggle: expected a, got b."; exit 1 ;;
  mismatch-stubborn)
    echo "[x] Failed to install APM dependencies: Content hash mismatch for stevengonsalvez/plugly-toolkit/plugins/agytoggle: expected a, got b."; exit 1 ;;
  mismatch-wrapped)
    printf '%s\n' "[x] Failed to install APM dependencies: Content hash mismatch for" "stevengonsalvez/plugly-toolkit: expected a, got b."; exit 1 ;;
  mismatch-split-lookalike)
    printf '%s\n' "[x] Failed to install APM dependencies: Content hash mismatch for stevengonsalvez/plugly-toolkit" "-evil/x: expected a, got b."; exit 1 ;;
  mismatch-split-own)
    printf '%s\n' "[x] Content hash mismatch for stevengonsalvez/plugly-toolkit: expected a, got b. Content hash mismatch for stevengonsalvez/plugly-toolkit/plugins/agy" "toggle: expected c, got d."; exit 1 ;;
  mismatch-mixed)
    echo "[x] Content hash mismatch for stevengonsalvez/plugly-toolkit/plugins/agytoggle: expected a, got b. Content hash mismatch for steveyegge/beads: expected c, got d."; exit 1 ;;
  mismatch-lookalike-repo)
    echo "[x] Content hash mismatch for stevengonsalvez/plugly-toolkit-evil/x: expected a, got b."; exit 1 ;;
  mismatch-lookalike-owner)
    echo "[x] Content hash mismatch for evil/plugly-toolkit: expected a, got b."; exit 1 ;;
  mismatch-case)
    echo "[x] Content hash mismatch for Stevengonsalvez/Plugly-Toolkit/plugins/x: expected a, got b."; exit 1 ;;
  mismatch-other)
    echo "[x] Content hash mismatch for steveyegge/beads: expected a, got b."; exit 1 ;;
esac
EOF
  cat >"$STUBS/claude" <<'EOF'
#!/usr/bin/env bash
echo "claude $*" >>"$CALLS"
case "$1 $2" in
  "plugin list")
    [ "${LIST_MODE:-ok}" = fail ] && exit 1
    [ "${LIST_MODE:-ok}" = garbage ] && { echo 'not json'; exit 0; }
    [ "${LIST_MODE:-ok}" = object ] && { echo '{"id":"x"}'; exit 0; }
    cat "$PLUGIN_LIST" 2>/dev/null || echo '[]' ;;
  "plugin install")
    [ "$3" = "${INSTALL_FAIL:-}" ] && exit 1
    # what a test may want to know about the moment of a reinstall
    [ -e "$HOME/.apm/.fleet-install.journal" ] && echo "journal-present-at-install $3" >>"$CALLS"
    ls "$HOME/.local/state/plugly-toolkit" 2>/dev/null | grep -q '^fleet-install-backup' && echo "backup-present-at-install $3" >>"$CALLS"
    [ -f "$HOME/.claude/plugins/installed_plugins.json" ] && echo "record-at-install $3 $(tr -d '\n ' <"$HOME/.claude/plugins/installed_plugins.json")" >>"$CALLS"
    [ "$3" = "${INSTALL_HANG:-}" ] && { echo "hang-started $3" >>"$CALLS"; exec sleep 600; }
    if [ -n "${INSTALL_SLOW:-}" ]; then   # lets a test signal the run in the middle of a reinstall
      echo "$$ $(ps -o pgid= -p $$ | tr -d ' ')" >>"$BATS_TEST_TMPDIR/install.pids"; : >"$BATS_TEST_TMPDIR/install.started"
      sleep "$INSTALL_SLOW"
    fi
    [ "$3" = "${INSTALL_NOOP:-}" ] && exit 0   # claims success and installs nothing
    [ -s "$PLUGIN_LIST" ] || echo '[]' >"$PLUGIN_LIST"
    mkdir -p "$BATS_TEST_TMPDIR/installed/$3"
    jq --arg id "$3" --arg d "$BATS_TEST_TMPDIR/installed/$3" '. + [{id:$id,scope:"user",enabled:true,installPath:$d,projectPath:""}]' "$PLUGIN_LIST" >"$PLUGIN_LIST.new" && mv "$PLUGIN_LIST.new" "$PLUGIN_LIST" ;;
  "plugin uninstall")
    # intent must already be journaled when claude runs
    grep -qx "$3" "$HOME/.apm/.fleet-install.journal" 2>/dev/null && echo "journaled $3" >>"$CALLS"
    [ "$3" = "${UNINSTALL_FAIL:-}" ] && exit 1
    # the real CLI rewrites its own record of installed plugins and drops the plugin
    [ -f "$HOME/.claude/plugins/installed_plugins.json" ] && echo '{"plugins":{}}' >"$HOME/.claude/plugins/installed_plugins.json"
    jq --arg id "$3" 'map(select(.id!=$id))' "$PLUGIN_LIST" >"$PLUGIN_LIST.new" 2>/dev/null && mv "$PLUGIN_LIST.new" "$PLUGIN_LIST"
    [ "$3" = "${UNINSTALL_PARTIAL:-}" ] && exit 1 ;;
esac
exit 0
EOF
  chmod +x "$STUBS/apm" "$STUBS/claude"
  export PATH="$STUBS:$PATH"
  export PLUGIN_LIST="$BATS_TEST_TMPDIR/plugins.json"

  # The manifests are read from the selected commit of the checkout the script lives in: build one.
  FIX="$BATS_TEST_TMPDIR/checkout"; mkdir -p "$FIX/scripts" "$FIX/apm"
  git -C "$FIX" init -q
  cp "$ROOT/scripts/fleet-install.sh" "$FIX/scripts/"; cp "$ROOT/apm.yml" "$ROOT/external-dependencies.yaml" "$FIX/"; cp "$ROOT/apm/apm.yml" "$FIX/apm/"
  for ps in orchestrate/spawn demo/export illustration/illustration; do mkdir -p "$FIX/plugins/${ps%/*}/skills/${ps#*/}"; echo "# ${ps#*/}" >"$FIX/plugins/${ps%/*}/skills/${ps#*/}/SKILL.md"; done
  mkdir -p "$FIX/packages/toolkit-agents"; cp -R "$ROOT/packages/toolkit-agents/.apm" "$ROOT/packages/toolkit-agents/apm.yml" "$FIX/packages/toolkit-agents/"
  mkdir -p "$FIX/packages/toolkit-agents-codex"; cp -R "$ROOT/packages/toolkit-agents-codex/agents" "$FIX/packages/toolkit-agents-codex/"
  git -C "$FIX" add -A
  SHA="$(commit_fix base)"
  FI="$FIX/scripts/fleet-install.sh"
}

# A native copy of a plugin, shipping hooks, at a scope: native_plugin <id> [scope] [projectPath]
native_plugin() {
  local id="$1" scope="${2:-user}" proj="${3:-}" dir="$BATS_TEST_TMPDIR/native-$1-${2:-user}"
  mkdir -p "$dir/hooks"; echo '{}' >"$dir/hooks/hooks.json"
  printf '[{"id":"%s","scope":"%s","enabled":true,"installPath":"%s","projectPath":"%s"}]' "$id" "$scope" "$dir" "$proj" >"$PLUGIN_LIST"
}

# Add a native plugin copy to the listing: add_native <id> <scope> <hooks 0|1> [projectPath]
# It ships the skills in $SK (space separated; default: one skill apm.yml, the repo or apm_skills provides for that plugin).
add_native() {
  local id="$1" scope="$2" hooks="$3" proj="${4:-}" dir="$BATS_TEST_TMPDIR/native-$1-$2" name="${1%@*}" sk
  case "$name" in agy) name=ask ;; demo) name=export ;; orchestrate) name=spawn ;; higgsfield) name=higgsfield-generate ;; esac
  mkdir -p "$dir"; [ "$hooks" = 1 ] && { mkdir -p "$dir/hooks"; echo '{}' >"$dir/hooks/hooks.json"; }
  for sk in ${SK:-$name}; do mkdir -p "$dir/skills/$sk"; echo "# $sk" >"$dir/skills/$sk/SKILL.md"; done
  [ -s "$PLUGIN_LIST" ] || echo '[]' >"$PLUGIN_LIST"
  jq --arg id "$id" --arg s "$scope" --arg d "$dir" --arg p "$proj" '. + [{id:$id,scope:$s,enabled:true,installPath:$d,projectPath:$p}]' "$PLUGIN_LIST" >"$PLUGIN_LIST.new" && mv "$PLUGIN_LIST.new" "$PLUGIN_LIST"
}
# Claude Code's record of installed plugins, which the migration must be able to put back
seed_installed() { mkdir -p "$HOME/.claude/plugins"; echo '{"plugins":{"keep":"me"}}' >"$HOME/.claude/plugins/installed_plugins.json"; }

@test "fresh host: apm installs at the ref; native loop covers what apm leaves out, apm_skills_only plugins are not installed natively" {
  run "$FI" --ref $SHA
  [ "$status" -eq 0 ]
  grep -q "^apm install -g$" "$CALLS"
  grep -q "plugly-toolkit#$SHA" "$HOME/.apm/apm.yml"
  for p in caveman@caveman ponytail@ponytail egm@egm plugly-memory@plugly-memory caveman-stats@plugly-toolkit; do grep -q "claude plugin install $p" "$CALLS"; done
  # skill-only through apm: no native plugin install
  for p in higgsfield cloudflare browser-harness; do absent "claude plugin install $p"; done
  absent "claude plugin install godmode"
  absent "claude plugin install beads"
  for p in ralph-loop code-review skill-creator playground; do absent "claude plugin install $p"; done
  absent "claude plugin install dev-browser"
}

@test "every apm_dependency names an entry of the root apm.yml" {
  yq -o=json '."claude-plugins"' "$ROOT/external-dependencies.yaml" | jq -r '.[]|select(.apm_dependency)|.apm_dependency|ascii_downcase' | sort -u >"$BATS_TEST_TMPDIR/want"
  yq -o=json '.dependencies.apm' "$ROOT/apm.yml" | jq -r '.[]|strings|sub("#.*$";"")|ascii_downcase' | sort -u >"$BATS_TEST_TMPDIR/have"
  [ -s "$BATS_TEST_TMPDIR/want" ]
  run comm -23 "$BATS_TEST_TMPDIR/want" "$BATS_TEST_TMPDIR/have"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "no plugin apm.yml installs, as a whole-repo or plugins/<name> dependency, is also in the native install loop" {
  # a native entry collides when apm installs its whole marketplace repo (owner/repo) or any owner/repo/plugins/<name> of that name
  yq -o=json '."claude-plugins"' "$ROOT/external-dependencies.yaml" >"$BATS_TEST_TMPDIR/native.json"
  yq -o=json '.dependencies.apm' "$ROOT/apm.yml" | jq -r '.[]|strings|sub("#.*$";"")|ascii_downcase' >"$BATS_TEST_TMPDIR/covered"
  [ -s "$BATS_TEST_TMPDIR/covered" ]
  # the native loop installs an entry with a marketplace_id, no apm_skills_only and no apm_dependency apm.yml carries
  run jq -r --rawfile c "$BATS_TEST_TMPDIR/covered" '
    ($c|split("\n")) as $cov
    | .[]|select(.marketplace_id!=null and (.apm_skills_only|not))
    | select(((.apm_dependency//"-")|ascii_downcase) as $a|($cov|index($a))==null)
    | select((.marketplace|ascii_downcase) as $m|(.name|ascii_downcase) as $n|($cov|index($m))!=null or ($cov|map(select(test("^[^/]+/[^/]+/plugins/"+$n+"$")))|length)>0)
    | "\(.name) (\(.marketplace))"' "$BATS_TEST_TMPDIR/native.json"
  [ "$status" -eq 0 ]
  [ -z "$output" ] || { echo "installed by apm.yml AND natively (add apm_dependency in external-dependencies.yaml): $output" >&2; return 1; }
}

@test "--migrate-native dry run lists a native ralph-loop for removal as a hooks duplicate and never reinstalls it natively" {
  native_plugin ralph-loop@claude-plugins-official
  run "$FI" --ref $SHA --dry-run --migrate-native
  [ "$status" -eq 0 ]
  [[ "$output" == *"would run, in this order"*"claude plugin uninstall ralph-loop@claude-plugins-official --scope user   # hooks"* ]]
  [[ "$output" != *"+ claude plugin install ralph-loop"* ]]
  absent "claude plugin install ralph-loop"; absent "claude plugin uninstall"
}

@test "--migrate-native dry run lists a native open-prose for removal as a skills duplicate and never reinstalls it natively" {
  add_native open-prose@openprose user 0   # ships only skills/open-prose, no hooks (whole-repo openprose/prose dependency)
  run "$FI" --ref $SHA --dry-run --migrate-native
  [ "$status" -eq 0 ]
  [[ "$output" == *"would run, in this order"*"claude plugin uninstall open-prose@openprose --scope user   # skills"* ]]
  [[ "$output" != *"+ claude plugin install open-prose"* ]]
  absent "claude plugin install open-prose"; absent "claude plugin uninstall"
}

@test "native godmode with hooks aborts before touching apm, naming the uninstall command" {
  native_plugin godmode@plugly-toolkit
  run "$FI" --ref $SHA
  [ "$status" -ne 0 ]
  [[ "$output" == *"claude plugin uninstall godmode@plugly-toolkit --scope user"* ]]
  absent "^apm"
  [ ! -e "$HOME/.apm/apm.yml" ]
}

@test "the pre-rename marketplace id is a duplicate too" {
  native_plugin godmode@ainb-toolkit
  run "$FI" --ref $SHA
  [ "$status" -ne 0 ]
  [[ "$output" == *"godmode@ainb-toolkit"* ]]
}

@test "the same plugin name from another marketplace is not a duplicate" {
  native_plugin godmode@somebody-else
  run "$FI" --ref $SHA
  [ "$status" -eq 0 ]
  absent "claude plugin uninstall"
}

@test "a project-scope duplicate aborts with scope-specific instructions, even with --migrate-native" {
  native_plugin godmode@plugly-toolkit project /work/proj
  run "$FI" --ref $SHA --migrate-native
  [ "$status" -ne 0 ]
  [[ "$output" == *"(cd /work/proj && claude plugin uninstall godmode@plugly-toolkit --scope project)"* ]]
  absent "claude plugin uninstall"
  absent "^apm"
}

@test "a failing plugin listing aborts instead of assuming there are no duplicates" {
  LIST_MODE=fail run "$FI" --ref $SHA
  [ "$status" -ne 0 ]
  [[ "$output" == *"claude plugin list --json failed"* ]]
  absent "^apm"
}

@test "a listing that is not a JSON array of plugins aborts" {
  LIST_MODE=garbage run "$FI" --ref $SHA
  [ "$status" -ne 0 ]
  LIST_MODE=object run "$FI" --ref $SHA
  [ "$status" -ne 0 ]
  absent "^apm"
}

@test "--migrate-native backs the manifest up, uninstalls the native copy, then installs" {
  mkdir -p "$HOME/.apm"; echo "name: previous" >"$HOME/.apm/apm.yml"
  native_plugin godmode@plugly-toolkit
  run "$FI" --ref $SHA --migrate-native
  [ "$status" -eq 0 ]
  grep -q "claude plugin uninstall godmode@plugly-toolkit --scope user" "$CALLS"
  [ "$(grep -n 'plugin uninstall' "$CALLS" | head -1 | cut -d: -f1)" -lt "$(grep -n '^apm install -g$' "$CALLS" | head -1 | cut -d: -f1)" ]
  run bash -c "cat $HOME/.apm/apm.yml.bak-*"
  [ "$output" = "name: previous" ]
}

@test "--migrate-native: apm fails, so the removed plugin is installed again and the manifest restored" {
  mkdir -p "$HOME/.apm"; echo "name: previous" >"$HOME/.apm/apm.yml"
  native_plugin godmode@plugly-toolkit
  APM_MODE=fail run "$FI" --ref $SHA --migrate-native
  [ "$status" -ne 0 ]
  [ "$(grep '^claude plugin install' "$CALLS" | tail -1)" = "claude plugin install godmode@plugly-toolkit --scope user" ]
  [ "$(cat "$HOME/.apm/apm.yml")" = "name: previous" ]
}

@test "--migrate-native: a failed uninstall stops before apm and reinstalls what was removed" {
  printf '[{"id":"godmode@plugly-toolkit","scope":"user","enabled":true,"installPath":"%s"},{"id":"beads@beads-marketplace","scope":"user","enabled":true,"installPath":"%s"}]' \
    "$BATS_TEST_TMPDIR/g" "$BATS_TEST_TMPDIR/b" >"$PLUGIN_LIST"
  for d in g b; do mkdir -p "$BATS_TEST_TMPDIR/$d/hooks"; echo '{}' >"$BATS_TEST_TMPDIR/$d/hooks/hooks.json"; done
  UNINSTALL_FAIL=beads@beads-marketplace run "$FI" --ref $SHA --migrate-native
  [ "$status" -ne 0 ]
  absent "^apm"
  grep -q "claude plugin install godmode@plugly-toolkit --scope user" "$CALLS"
  [ ! -e "$HOME/.apm/apm.yml" ]
}

@test "coverage comes from the selected ref's manifest, not the work tree or HEAD" {
  native_plugin godmode@plugly-toolkit
  run "$FI" --ref $SHA
  [ "$status" -ne 0 ]                                   # base commit installs godmode through apm: the native copy doubles it
  sed -i '/plugly-toolkit\/plugins\/godmode#/d' "$FIX/apm.yml"
  NEW="$(commit_fix "drop godmode from apm")"
  : >"$CALLS"
  run "$FI" --ref $NEW                                  # this commit leaves godmode native: no duplicate, nothing to remove
  [ "$status" -eq 0 ]
  absent "claude plugin uninstall"
  echo "dependencies: {apm: []}" >"$FIX/apm.yml"          # an uncommitted edit must not matter
  : >"$CALLS"; rm -f "$HOME/.apm/apm.yml"
  run "$FI" --ref $SHA --migrate-native
  [ "$status" -eq 0 ]
  grep -q "claude plugin uninstall godmode@plugly-toolkit --scope user" "$CALLS"
}

seed_lock() {
  mkdir -p "$HOME/.apm"
  printf 'lockfile_version: "1"\ndependencies:\n- repo_url: stevengonsalvez/plugly-toolkit\n  resolved_commit: aaa\n  content_hash: sha256:own1\n- repo_url: vercel-labs/agent-skills\n  resolved_commit: ccc\n  content_hash: sha256:tp1\n' >"$HOME/.apm/apm.lock.yaml"
}
lock_old() { grep -q 'sha256:own1' "$HOME/.apm/apm.lock.yaml"; }
lock_new() { grep -q 'sha256:own2' "$HOME/.apm/apm.lock.yaml"; }
one_apm_call() { [ "$(grep -c '^apm install' "$CALLS")" -eq 1 ]; }

@test "an own-package hash mismatch moves the lock into the backup and runs a plain install again, never --update" {
  for m in mismatch-root mismatch-subpath; do
    : >"$CALLS"; rm -f "$HOME"/.apm/apm.lock.yaml.bak-*; seed_lock
    APM_MODE=$m run "$FI" --ref $SHA --plugins none
    [ "$status" -eq 0 ]
    absent "--update"
    [ "$(grep -c '^apm install -g$' "$CALLS")" -eq 2 ]
    [ "$(grep -c '^apm-env COLUMNS=1000 TERM=dumb NO_COLOR=1$' "$CALLS")" -eq 2 ]
    [ "$(grep '^apm-lock' "$CALLS" | tr '\n' ' ')" = "apm-lock present apm-lock absent " ]
    grep -q 'sha256:own1' "$HOME"/.apm/apm.lock.yaml.bak-*
    lock_new
  done
}

@test "a lock apm replaces on a good run is not left behind as a backup" {
  seed_lock
  run "$FI" --ref $SHA --plugins none
  [ "$status" -eq 0 ]
  lock_new
  ! ls "$HOME"/.apm/apm.lock.yaml.bak-* 2>/dev/null
  # the run leaves no journal and no backup under ~/.apm (the one kept for audit is in the state dir)
  [ ! -e "$HOME/.apm/.fleet-install.journal" ]
  [ -z "$(ls -A "$HOME/.apm" | grep fleet-install-backup)" ]
}

@test "an own-package mismatch whose plain retry also fails restores the lock and the manifest" {
  seed_lock; echo "name: previous" >"$HOME/.apm/apm.yml"
  APM_MODE=mismatch-stubborn run "$FI" --ref $SHA --plugins none
  [ "$status" -ne 0 ]
  absent "--update"
  lock_old
  [ "$(cat "$HOME/.apm/apm.yml")" = "name: previous" ]
}

# the commit the ref's apm.yml pins for a third-party dependency the stub lock carries (vercel-labs/agent-skills)
tp_pin() { grep -o 'vercel-labs/agent-skills#[0-9a-f]\{40\}' "$FIX/apm.yml" | head -1 | sed 's/.*#//'; }

# an own mismatch: one failing apm call, then one reinstall. A refusal after the reinstall makes no further call.
two_apm_calls() { [ "$(grep -c '^apm install -g$' "$CALLS")" -eq 2 ]; }

@test "after an own mismatch, a third-party hash that changed under the same commit refuses and restores" {
  seed_lock; echo "name: previous" >"$HOME/.apm/apm.yml"
  APM_MODE=mismatch-subpath APM_TP_HASH=sha256:tp2 run "$FI" --ref $SHA --plugins none
  [ "$status" -ne 0 ]
  [[ "$output" == *"vercel-labs/agent-skills"* ]]
  absent "--update"
  two_apm_calls
  lock_old
  [ "$(cat "$HOME/.apm/apm.yml")" = "name: previous" ]
}

@test "after an own mismatch, a third-party commit that moved without a matching pin at the ref refuses and restores" {
  seed_lock; echo "name: previous" >"$HOME/.apm/apm.yml"
  for hash in sha256:tp1 sha256:tp2; do   # a moved commit refuses whether or not the hash changed with it
    : >"$CALLS"
    APM_MODE=mismatch-subpath APM_TP_COMMIT=ddd APM_TP_HASH=$hash run "$FI" --ref $SHA --plugins none
    [ "$status" -ne 0 ]
    [[ "$output" == *"vercel-labs/agent-skills"* ]]
    absent "--update"
    two_apm_calls
    lock_old
    [ "$(cat "$HOME/.apm/apm.yml")" = "name: previous" ]
  done
}

@test "after an own mismatch, a third-party commit that moved to a different commit than the ref pins refuses" {
  seed_lock
  pin="$(tp_pin)"; [ -n "$pin" ]
  other="${pin:0:39}$([ "${pin:39:1}" = 0 ] && echo 1 || echo 0)"
  APM_MODE=mismatch-subpath APM_TP_COMMIT=$other APM_TP_HASH=sha256:tp2 run "$FI" --ref $SHA --plugins none
  [ "$status" -ne 0 ]
  lock_old
}

@test "after an own mismatch, a third-party commit that moved to exactly the commit the ref pins is a pin bump and is allowed" {
  seed_lock
  pin="$(tp_pin)"; [ -n "$pin" ]
  APM_MODE=mismatch-subpath APM_TP_COMMIT=$pin APM_TP_HASH=sha256:tp2 run "$FI" --ref $SHA --plugins none
  [ "$status" -eq 0 ]
  two_apm_calls
  lock_new
}

@test "apm runs unwrapped so its message stays on one line" {
  run "$FI" --ref $SHA --plugins none
  [ "$status" -eq 0 ]
  grep -q "^apm-env COLUMNS=1000 TERM=dumb NO_COLOR=1$" "$CALLS"
}

@test "a wrapped mismatch message is refused, never joined" {
  for m in mismatch-wrapped mismatch-split-lookalike mismatch-split-own; do
    : >"$CALLS"; seed_lock
    APM_MODE=$m run "$FI" --ref $SHA --plugins none
    [ "$status" -ne 0 ]
    absent "--update"
    one_apm_call
    lock_old
  done
}

@test "own and third-party mismatches together refuse, no --update, manifest restored" {
  seed_lock; echo "name: previous" >"$HOME/.apm/apm.yml"
  APM_MODE=mismatch-mixed run "$FI" --ref $SHA --plugins none
  [ "$status" -ne 0 ]
  absent "--update"
  one_apm_call
  lock_old
  [ "$(cat "$HOME/.apm/apm.yml")" = "name: previous" ]
}

@test "lookalike or differently-cased owner/repo mismatches refuse" {
  for m in mismatch-lookalike-repo mismatch-lookalike-owner mismatch-case; do
    : >"$CALLS"; seed_lock
    APM_MODE=$m run "$FI" --ref $SHA --plugins none
    [ "$status" -ne 0 ]
    absent "--update"
    one_apm_call
    lock_old
  done
}

@test "a hash mismatch on any other package fails, no --update, manifest and lock restored" {
  seed_lock; echo "name: previous" >"$HOME/.apm/apm.yml"
  APM_MODE=mismatch-other run "$FI" --ref $SHA --plugins none
  [ "$status" -ne 0 ]
  absent "--update"
  one_apm_call
  lock_old
  [ "$(cat "$HOME/.apm/apm.yml")" = "name: previous" ]
}

@test "any other apm failure exits non-zero and rolls the manifest back" {
  mkdir -p "$HOME/.apm"; echo "name: previous" >"$HOME/.apm/apm.yml"
  seed_lock
  APM_MODE=fail run "$FI" --ref $SHA --plugins none
  [ "$status" -ne 0 ]
  one_apm_call
  lock_old
  [ "$(cat "$HOME/.apm/apm.yml")" = "name: previous" ]
}

@test "a first install that fails leaves no manifest behind" {
  APM_MODE=fail run "$FI" --ref $SHA --plugins none
  [ "$status" -ne 0 ]
  [ ! -e "$HOME/.apm/apm.yml" ]
}

@test "an interrupt during apm restores the manifest and the removed plugin" {
  mkdir -p "$HOME/.apm"; echo "name: previous" >"$HOME/.apm/apm.yml"
  native_plugin godmode@plugly-toolkit
  APM_MODE=hang "$FI" --ref $SHA --migrate-native >"$BATS_TEST_TMPDIR/out" 2>&1 &
  pid=$!
  for _ in $(seq 100); do [ -s "$APM_PID" ] && break; sleep 0.1; done
  [ -s "$APM_PID" ]
  kill -TERM "$pid"          # bash runs the trap once its foreground apm ends; a terminal Ctrl-C ends both at once
  sleep 0.3; kill -TERM "$(cat "$APM_PID")"
  wait "$pid" || true
  [ "$(cat "$HOME/.apm/apm.yml")" = "name: previous" ]
  grep -q "claude plugin install godmode@plugly-toolkit --scope user" "$CALLS"
}

@test "a second run while one is in progress is refused and leaves the first alone" {
  mkdir -p "$HOME/.apm"
  flock "$HOME/.apm/.fleet-install.lock" sleep 20 &
  holder=$!
  sleep 0.5
  run "$FI" --ref $SHA --plugins none
  kill "$holder"; wait "$holder" 2>/dev/null || true
  [ "$status" -ne 0 ]
  [[ "$output" == *"another fleet-install is running"* ]]
  absent "^apm"
  [ ! -e "$HOME/.apm/apm.yml" ]
}

@test "the previous manifest is kept as a unique, identical backup" {
  mkdir -p "$HOME/.apm"; echo "name: previous" >"$HOME/.apm/apm.yml"
  run "$FI" --ref $SHA --plugins none
  [ "$status" -eq 0 ]
  run bash -c "cat $HOME/.apm/apm.yml.bak-*"
  [ "$output" = "name: previous" ]
}

@test "a symlinked manifest is refused" {
  mkdir -p "$HOME/.apm"; echo x >"$BATS_TEST_TMPDIR/real.yml"; ln -s "$BATS_TEST_TMPDIR/real.yml" "$HOME/.apm/apm.yml"
  run "$FI" --ref $SHA --plugins none
  [ "$status" -ne 0 ]
  [[ "$output" == *symlink* ]]
  [ "$(cat "$BATS_TEST_TMPDIR/real.yml")" = "x" ]
  absent "^apm"
}

@test "--plugins apm is accepted and ignored with a deprecation warning" {
  run "$FI" --ref $SHA --plugins apm
  [ "$status" -eq 0 ]
  [[ "$output" == *deprecated* ]]
  grep -q "claude plugin install caveman@caveman" "$CALLS"
}

@test "a ref that is not a full commit sha is rejected: main, none, a short sha" {
  for r in main none "${SHA:0:12}"; do
    run "$FI" --ref "$r"
    [ "$status" -ne 0 ]
  done
  absent "^apm"
}

@test "a full sha that is not in the checkout is rejected" {
  run "$FI" --ref 0123456789abcdef0123456789abcdef01234567
  [ "$status" -ne 0 ]
  [[ "$output" == *"is not in"* ]]
  absent "^apm"
}

SKILL_ONLY="illustration@plugly-toolkit beads@beads-marketplace debug-bridge@agent-bridge-marketplace dev-browser@dev-browser-marketplace agy@agy-staff browser-harness@browser-harness cloudflare@cloudflare higgsfield@higgsfield orchestrate@plugly-toolkit demo@plugly-toolkit illustration@ainb-toolkit"

@test "--migrate-native uninstalls skill-only duplicates by full id, before apm, after backing up installed_plugins.json" {
  seed_installed
  for id in $SKILL_ONLY; do add_native "$id" user 0; done
  run "$FI" --ref $SHA --migrate-native
  [ "$status" -eq 0 ]
  for id in $SKILL_ONLY; do grep -q "claude plugin uninstall $id --scope user" "$CALLS"; done
  [ "$(grep -n 'plugin uninstall' "$CALLS" | tail -1 | cut -d: -f1)" -lt "$(grep -n '^apm install -g$' "$CALLS" | head -1 | cut -d: -f1)" ]
  run bash -c "cat $HOME/.claude/plugins/installed_plugins.json.bak-*"
  [ "$output" = '{"plugins":{"keep":"me"}}' ]
}

@test "the whole plugin listing is read: a duplicate after hundreds of other plugins is still found" {
  seed_installed
  for i in $(seq 300); do add_native "filler$i@elsewhere" user 0; done
  add_native cloudflare@cloudflare user 0
  run "$FI" --ref $SHA --migrate-native
  [ "$status" -eq 0 ]
  grep -q "claude plugin uninstall cloudflare@cloudflare --scope user" "$CALLS"
  absent "uninstall filler"
}

@test "--migrate-native: apm fails, so every removed skill-only plugin is installed again and installed_plugins.json restored" {
  seed_installed
  add_native godmode@plugly-toolkit user 1
  add_native beads@beads-marketplace user 0
  add_native cloudflare@cloudflare user 0
  APM_MODE=fail run "$FI" --ref $SHA --migrate-native
  [ "$status" -ne 0 ]
  for id in godmode@plugly-toolkit beads@beads-marketplace cloudflare@cloudflare; do grep -q "claude plugin install $id --scope user" "$CALLS"; done
  [ "$(cat "$HOME/.claude/plugins/installed_plugins.json")" = '{"plugins":{"keep":"me"}}' ]
}

@test "--migrate-native: a failed uninstall of a skill-only plugin stops before apm and puts back what was removed" {
  seed_installed
  add_native cloudflare@cloudflare user 0
  add_native beads@beads-marketplace user 0
  UNINSTALL_FAIL=cloudflare@cloudflare run "$FI" --ref $SHA --migrate-native
  [ "$status" -ne 0 ]
  absent "^apm"
  grep -q "claude plugin install beads@beads-marketplace --scope user" "$CALLS"
  [ "$(cat "$HOME/.claude/plugins/installed_plugins.json")" = '{"plugins":{"keep":"me"}}' ]
}

@test "an interrupt during apm puts back a removed skill-only plugin and installed_plugins.json" {
  seed_installed
  add_native agy@agy-staff user 0
  APM_MODE=hang "$FI" --ref $SHA --migrate-native >"$BATS_TEST_TMPDIR/out" 2>&1 &
  pid=$!
  for _ in $(seq 100); do [ -s "$APM_PID" ] && break; sleep 0.1; done
  [ -s "$APM_PID" ]
  kill -TERM "$pid"; sleep 0.3; kill -TERM "$(cat "$APM_PID")"
  wait "$pid" || true
  grep -q "claude plugin install agy@agy-staff --scope user" "$CALLS"
  [ "$(cat "$HOME/.claude/plugins/installed_plugins.json")" = '{"plugins":{"keep":"me"}}' ]
}

@test "a same-name plugin from another marketplace is left alone, skill-only or not" {
  seed_installed
  for id in beads@somebody-else cloudflare@somebody-else illustration@somebody-else orchestrate@somebody-else; do add_native "$id" user 0; done
  run "$FI" --ref $SHA --migrate-native
  [ "$status" -eq 0 ]
  absent "claude plugin uninstall"
  [ -z "$(ls "$HOME/.claude/plugins" | grep bak)" ]
}

@test "a project-scope skill-only copy is not uninstalled; the scoped command is printed, hooks copies still abort" {
  add_native beads@beads-marketplace project 0 /work/proj
  run "$FI" --ref $SHA --migrate-native
  [ "$status" -eq 0 ]
  [[ "$output" == *"(cd /work/proj && claude plugin uninstall beads@beads-marketplace --scope project)"* ]]
  absent "claude plugin uninstall"
  add_native godmode@plugly-toolkit project 1 /work/proj
  run "$FI" --ref $SHA --migrate-native
  [ "$status" -ne 0 ]
  [[ "$output" == *"(cd /work/proj && claude plugin uninstall godmode@plugly-toolkit --scope project)"* ]]
}

@test "without --migrate-native a skill-only duplicate only warns; a hooks duplicate still refuses" {
  add_native cloudflare@cloudflare user 0
  run "$FI" --ref $SHA
  [ "$status" -eq 0 ]
  [[ "$output" == *"warning"* && "$output" == *"claude plugin uninstall cloudflare@cloudflare --scope user"* ]]
  absent "claude plugin uninstall"
  add_native godmode@plugly-toolkit user 1
  : >"$CALLS"
  run "$FI" --ref $SHA
  [ "$status" -ne 0 ]
  [[ "$output" == *"claude plugin uninstall godmode@plugly-toolkit --scope user"* ]]
  [[ "$output" == *"re-run with --migrate-native"* ]]
  absent "^apm"
}

@test "--dry-run lists hooks and skill-only duplicates, labelled, with the uninstall commands, and changes nothing" {
  seed_installed
  add_native godmode@plugly-toolkit user 1
  add_native beads@beads-marketplace user 0
  add_native higgsfield@higgsfield user 0
  for flags in "--dry-run" "--dry-run --migrate-native"; do
    run "$FI" --ref $SHA $flags
    [ "$status" -eq 0 ]
    [[ "$output" == *"claude plugin uninstall godmode@plugly-toolkit --scope user   # hooks"* ]]
    [[ "$output" == *"claude plugin uninstall beads@beads-marketplace --scope user   # skills only"* ]]
    [[ "$output" == *"claude plugin uninstall higgsfield@higgsfield --scope user   # skills only"* ]]
  done
  absent "claude plugin uninstall"
  absent "^apm"
  [ -z "$(ls "$HOME/.claude/plugins" | grep bak)" ]
}

@test "--dry-run says flock is missing and exits non-zero, like the real run, and changes nothing (issue 352)" {
  # a PATH with every tool of the host except flock
  NOFLOCK="$BATS_TEST_TMPDIR/noflock"; mkdir -p "$NOFLOCK"
  local d f
  IFS=: read -ra dirs <<<"$PATH"
  for d in "${dirs[@]}"; do
    [ -d "$d" ] || continue
    for f in "$d"/*; do
      [ -x "$f" ] && [ "${f##*/}" != flock ] && [ ! -e "$NOFLOCK/${f##*/}" ] && ln -s "$f" "$NOFLOCK/${f##*/}"
    done
  done
  PATH="$NOFLOCK" run command -v flock
  [ "$status" -ne 0 ]
  for flags in "--dry-run" ""; do
    PATH="$NOFLOCK" run "$FI" --ref $SHA $flags
    [ "$status" -ne 0 ]
    [[ "$output" == *"flock is required"* ]]
  done
  absent "^apm"
  absent "claude plugin"
  [ ! -e "$HOME/.apm/.fleet-install.lock" ]
}

@test "a symlinked installed_plugins.json is refused before anything is uninstalled" {
  mkdir -p "$HOME/.claude/plugins"; echo '{}' >"$BATS_TEST_TMPDIR/real.json"; ln -s "$BATS_TEST_TMPDIR/real.json" "$HOME/.claude/plugins/installed_plugins.json"
  add_native cloudflare@cloudflare user 0
  run "$FI" --ref $SHA --migrate-native
  [ "$status" -ne 0 ]
  [[ "$output" == *symlink* ]]
  absent "claude plugin uninstall"
  absent "^apm"
}

# --- the Codex ruling on PR 322 ----------------------------------------------------------------------------------

@test "a skill-only copy is removed only if apm installs EVERY skill it ships" {
  seed_installed
  SK="higgsfield-generate higgsfield-faceless-video" add_native higgsfield@higgsfield user 0   # apm.yml has no faceless-video
  SK="beads extra-skill" add_native beads@beads-marketplace user 0
  add_native cloudflare@cloudflare user 0
  run "$FI" --ref $SHA --migrate-native
  [ "$status" -eq 0 ]
  grep -q "claude plugin uninstall cloudflare@cloudflare --scope user" "$CALLS"
  absent "claude plugin uninstall higgsfield"
  absent "claude plugin uninstall beads"
  [[ "$output" == *"claude plugin uninstall higgsfield@higgsfield --scope user   # ships skills apm does not install: higgsfield-faceless-video"* ]]
  [[ "$output" == *"claude plugin uninstall beads@beads-marketplace --scope user   # ships skills apm does not install: extra-skill"* ]]
}

@test "a skill-only copy that ships hooks, MCP servers or commands is never auto-removed: the command is printed" {
  seed_installed
  add_native browser-harness@browser-harness user 0; d="$BATS_TEST_TMPDIR/native-browser-harness@browser-harness-user"
  mkdir -p "$d/hooks"; echo '{}' >"$d/hooks/hooks.json"
  add_native cloudflare@cloudflare user 0; echo '{}' >"$BATS_TEST_TMPDIR/native-cloudflare@cloudflare-user/.mcp.json"
  add_native dev-browser@dev-browser-marketplace user 0
  mkdir -p "$BATS_TEST_TMPDIR/native-dev-browser@dev-browser-marketplace-user/commands"; echo x >"$BATS_TEST_TMPDIR/native-dev-browser@dev-browser-marketplace-user/commands/c.md"
  add_native agy@agy-staff user 0
  run "$FI" --ref $SHA --migrate-native
  [ "$status" -eq 0 ]
  grep -q "claude plugin uninstall agy@agy-staff --scope user" "$CALLS"
  for id in browser-harness@browser-harness cloudflare@cloudflare dev-browser@dev-browser-marketplace; do
    absent "claude plugin uninstall $id"; [[ "$output" == *"claude plugin uninstall $id --scope user   # ships "* ]]
  done
  [[ "$output" == *"ships hooks that apm does not replace"* && "$output" == *"ships MCP servers"* && "$output" == *"ships commands"* ]]
}

@test "a hooks duplicate whose copy ships skills apm does not install blocks the run" {
  add_native godmode@plugly-toolkit user 1; rm -rf "$BATS_TEST_TMPDIR/native-godmode@plugly-toolkit-user/skills"
  SK="not-in-apm" add_native orchestrate@plugly-toolkit user 1
  run "$FI" --ref $SHA --migrate-native
  [ "$status" -ne 0 ]
  [[ "$output" == *"BLOCKS"*"claude plugin uninstall orchestrate@plugly-toolkit --scope user   # ships skills apm does not install: not-in-apm"* ]]
  absent "claude plugin uninstall"; absent "^apm"
}

@test "each uninstall is journaled before claude runs; the journal is gone after a good run" {
  seed_installed
  add_native cloudflare@cloudflare user 0; add_native beads@beads-marketplace user 0
  run "$FI" --ref $SHA --migrate-native
  [ "$status" -eq 0 ]
  grep -qx "journaled cloudflare@cloudflare" "$CALLS"; grep -qx "journaled beads@beads-marketplace" "$CALLS"
  [ ! -e "$HOME/.apm/.fleet-install.journal" ]
}

@test "an uninstall that dies half way is reconciled: the plugin is gone from the listing, so rollback reinstalls it" {
  seed_installed
  add_native cloudflare@cloudflare user 0
  UNINSTALL_PARTIAL=cloudflare@cloudflare run "$FI" --ref $SHA --migrate-native
  [ "$status" -ne 0 ]
  absent "^apm"
  grep -q "claude plugin install cloudflare@cloudflare --scope user" "$CALLS"
  [ ! -e "$HOME/.apm/.fleet-install.journal" ]
}

@test "an uninstall that failed before changing anything is not reinstalled over the live copy" {
  seed_installed
  add_native cloudflare@cloudflare user 0
  UNINSTALL_FAIL=cloudflare@cloudflare run "$FI" --ref $SHA --migrate-native
  [ "$status" -ne 0 ]
  absent "claude plugin install cloudflare"
}

@test "no backup is published and nothing is uninstalled when the backup cannot be written" {
  seed_installed; add_native cloudflare@cloudflare user 0
  chmod 555 "$HOME/.claude/plugins"
  run "$FI" --ref $SHA --migrate-native
  chmod 755 "$HOME/.claude/plugins"
  [ "$status" -ne 0 ]
  absent "claude plugin uninstall"; absent "^apm"
  [ -z "$(ls "$HOME/.claude/plugins" | grep bak)" ]
}

@test "a symlinked ~/.claude/plugins directory is refused before anything is uninstalled" {
  mkdir -p "$BATS_TEST_TMPDIR/real-plugins" "$HOME/.claude"; echo '{}' >"$BATS_TEST_TMPDIR/real-plugins/installed_plugins.json"
  ln -s "$BATS_TEST_TMPDIR/real-plugins" "$HOME/.claude/plugins"
  add_native cloudflare@cloudflare user 0
  run "$FI" --ref $SHA --migrate-native
  [ "$status" -ne 0 ]
  [[ "$output" == *symlink* ]]
  absent "claude plugin uninstall"; absent "^apm"
}

@test "printed commands are shell-escaped" {
  add_native beads@beads-marketplace project 0 "/work/my proj;touch x"
  run "$FI" --ref $SHA --migrate-native
  [ "$status" -eq 0 ]
  [[ "$output" == *'(cd /work/my\ proj\;touch\ x && claude plugin uninstall beads@beads-marketplace --scope project)'* ]]
}

@test "--dry-run shows a blocking project-scope duplicate first, then labels the rest as remediation, and claims no run" {
  add_native godmode@plugly-toolkit project 1 /work/proj
  add_native cloudflare@cloudflare user 0
  run "$FI" --ref $SHA --dry-run --migrate-native
  [ "$status" -eq 0 ]
  [[ "$output" == *"BLOCKS"*"(cd /work/proj && claude plugin uninstall godmode@plugly-toolkit --scope project)"*"remediation only"*"claude plugin uninstall cloudflare@cloudflare --scope user   # skills only"*"a real run would stop here"* ]]
  [[ "$output" != *"would run, in this order"* ]]
  [[ "$output" != *"install the wrapper"* ]]
  absent "claude plugin uninstall"; absent "^apm"
}

@test "--dry-run --migrate-native lists only what the real run would uninstall, and the kept copies apart" {
  add_native cloudflare@cloudflare user 0
  SK="higgsfield-generate higgsfield-faceless-video" add_native higgsfield@higgsfield user 0
  run "$FI" --ref $SHA --dry-run --migrate-native
  [ "$status" -eq 0 ]
  [[ "$output" == *"would run, in this order"*"claude plugin uninstall cloudflare@cloudflare --scope user   # skills only"*"kept, never removed"*"claude plugin uninstall higgsfield@higgsfield --scope user   # ships skills apm does not install"* ]]
  [[ "$output" == *"install the wrapper"* ]]
}

codex_agents_dir() { echo "$HOME/.codex/agents"; }
file_stamps() { find "$1" -type f -printf '%p %i %T@\n' | sort; }
home_stamps() { find "$HOME" -printf '%p %y %i %T@ %s\n' | sort; }
codex_generated() { find "$ROOT/packages/toolkit-agents-codex/agents" -name '*.toml' -exec basename {} \; | sort; }
is_generated() { head -n 1 "$1" | grep -q '^# Generated by plugly-toolkit scripts/generate-codex-agents'; }
toolkit_codex_names() { find "$ROOT/packages/toolkit-agents/.apm/agents" -name '*.md' | while IFS= read -r f; do echo "$(basename "$f" .md).toml"; done | sort; }

# --- loss check: what a previous install deployed must survive an install, unless the ref dropped it ---------------

# deployed <relative path>...: a file (and its parents) under HOME, as a previous apm install left it
deployed() { local p; for p in "$@"; do mkdir -p "$HOME/$(dirname "$p")"; echo "orig $p" >"$HOME/$p"; done; }

@test "loss: a skill apm deletes although we ship it restores the dirs, lock, manifest and natives, names it, one apm call" {
  seed_lock; echo "name: previous" >"$HOME/.apm/apm.yml"
  seed_installed
  native_plugin godmode@plugly-toolkit
  deployed .claude/skills/spawn/SKILL.md .claude/skills/export/SKILL.md
  APM_REMOVE=".claude/skills/spawn" run "$FI" --ref $SHA --migrate-native --plugins none
  [ "$status" -ne 0 ]
  [[ "$output" == *"LOSS"* ]]
  [[ "$output" == *".claude/skills/spawn"* ]]
  [[ "$output" != *".claude/skills/export  "* ]]
  one_apm_call
  [ "$(cat "$HOME/.claude/skills/spawn/SKILL.md")" = "orig .claude/skills/spawn/SKILL.md" ]   # the deleted skill is back, with its content
  lock_old
  [ "$(cat "$HOME/.apm/apm.yml")" = "name: previous" ]
  [ "$(grep '^claude plugin install' "$CALLS" | tail -1)" = "claude plugin install godmode@plugly-toolkit --scope user" ]
  [ ! -e "$HOME/.apm/.fleet-install.journal" ]
  [ -z "$(ls -A "$HOME/.apm" | grep fleet-install-backup)" ]
  [ -z "$(ls -A "$SD" 2>/dev/null | grep fleet-install-backup)" ]   # a rolled-back run keeps no backup
}

@test "loss: a skill whose SKILL.md vanished counts as lost and is restored" {
  seed_lock
  deployed .claude/skills/spawn/SKILL.md .claude/skills/spawn/notes.txt
  APM_REMOVE=".claude/skills/spawn/SKILL.md" run "$FI" --ref $SHA --plugins none
  [ "$status" -ne 0 ]
  [[ "$output" == *".claude/skills/spawn"* ]]
  one_apm_call
  [ -f "$HOME/.claude/skills/spawn/SKILL.md" ]
  lock_old
}

@test "loss: a skill or agent that became a dangling link counts as lost and is restored" {
  seed_lock
  deployed .claude/skills/spawn/SKILL.md .claude/agents/code-reviewer.md
  APM_DANGLE=".claude/skills/spawn .claude/agents/code-reviewer.md" run "$FI" --ref $SHA --plugins none
  [ "$status" -ne 0 ]
  [[ "$output" == *".claude/skills/spawn"* ]]
  [[ "$output" == *".claude/agents/code-reviewer.md"* ]]
  [ ! -L "$HOME/.claude/skills/spawn" ]
  [ -f "$HOME/.claude/skills/spawn/SKILL.md" ]
  [ -f "$HOME/.claude/agents/code-reviewer.md" ]
}

@test "loss: a skill that was already broken before the run is not blamed on apm" {
  seed_lock
  mkdir -p "$HOME/.claude/skills/spawn"; echo x >"$HOME/.claude/skills/spawn/notes.txt"
  run "$FI" --ref $SHA --plugins none
  [ "$status" -eq 0 ]
}

@test "loss: a third-party skill that vanishes is a loss, and only --accept-drop <name> lets it go" {
  seed_lock
  deployed .claude/skills/some-third-party/SKILL.md
  APM_REMOVE=".claude/skills/some-third-party" run "$FI" --ref $SHA --plugins none
  [ "$status" -ne 0 ]
  [[ "$output" == *"some-third-party"* ]]
  [[ "$output" == *"--accept-drop some-third-party"* ]]
  [ -f "$HOME/.claude/skills/some-third-party/SKILL.md" ]
  : >"$CALLS"
  APM_REMOVE=".claude/skills/some-third-party" run "$FI" --ref $SHA --plugins none --accept-drop some-third-party
  [ "$status" -eq 0 ]
  [ ! -e "$HOME/.claude/skills/some-third-party" ]
  lock_new
}

@test "loss: --accept-drop takes one plain name" {
  for bad in "" "a/b" "a b" ".." ; do
    run "$FI" --ref $SHA --plugins none --accept-drop "$bad"
    [ "$status" -eq 2 ]
  done
  run "$FI" --ref $SHA --plugins none --accept-drop
  [ "$status" -eq 2 ]
  absent "^apm"
}

@test "loss: a skill our own packages dropped at the selected ref is no loss; the same removal is one at the ref that ships it" {
  git -C "$FIX" rm -rq plugins/demo/skills/export
  DROPPED="$(commit_fix "drop the export skill")"
  seed_lock
  run "$FI" --ref $SHA --plugins none      # the last install pinned $SHA: that is the ref the drop is measured against
  [ "$status" -eq 0 ]
  deployed .claude/skills/export/SKILL.md .agents/skills/export/SKILL.md
  APM_REMOVE=".claude/skills/export .agents/skills/export" run "$FI" --ref $DROPPED --plugins none
  [ "$status" -eq 0 ]
  [[ "$output" != *"LOSS"* ]]
  [ ! -e "$HOME/.claude/skills/export" ]
  deployed .claude/skills/export/SKILL.md
  APM_REMOVE=".claude/skills/export" run "$FI" --ref $SHA --plugins none
  [ "$status" -ne 0 ]
  [[ "$output" == *".claude/skills/export"* ]]
}

@test "loss: with no previous ref to measure against, a vanished skill is a loss even if the ref no longer has it" {
  git -C "$FIX" rm -rq plugins/demo/skills/export
  DROPPED="$(commit_fix "drop the export skill")"
  deployed .claude/skills/export/SKILL.md
  APM_REMOVE=".claude/skills/export" run "$FI" --ref $DROPPED --plugins none
  [ "$status" -ne 0 ]
  [[ "$output" == *".claude/skills/export"* ]]
}

@test "loss: Codex agents the ref no longer ships for Codex are not a loss; the same name is one for Claude" {
  seed_lock
  deployed .codex/agents/fast-worker.toml .claude/agents/fast-worker.md
  APM_REMOVE=".codex/agents/fast-worker.toml" run "$FI" --ref $SHA --plugins none
  [ "$status" -eq 0 ]
  [[ "$output" != *"LOSS"* ]]
  is_generated "$HOME/.codex/agents/fast-worker.toml"   # apm's copy is gone; the installer wrote the generated one
  [ -e "$HOME/.claude/agents/fast-worker.md" ]
  deployed .claude/agents/fast-worker.md
  APM_REMOVE=".claude/agents/fast-worker.md" run "$FI" --ref $SHA --plugins none
  [ "$status" -ne 0 ]
}

@test "loss: a loss after the own-mismatch recovery restores the lock that was moved aside" {
  seed_lock
  deployed .claude/skills/spawn/SKILL.md
  APM_MODE=mismatch-subpath APM_REMOVE=".claude/skills/spawn" run "$FI" --ref $SHA --plugins none
  [ "$status" -ne 0 ]
  absent "--update"
  [ "$(grep -c '^apm install -g$' "$CALLS")" -eq 2 ]
  [[ "$output" == *".claude/skills/spawn"* ]]
  lock_old
  [ -f "$HOME/.claude/skills/spawn/SKILL.md" ]
}

@test "loss: skills and agents apm leaves alone, or adds, are no loss" {
  deployed .claude/skills/spawn/SKILL.md .claude/agents/code-reviewer.md .agents/skills/spawn/SKILL.md .config/opencode/agents/code-reviewer.md
  run "$FI" --ref $SHA --plugins none
  [ "$status" -eq 0 ]
  [[ "$output" != *"LOSS"* ]]
}

@test "loss: only the dirs of the manifest's targets are compared" {
  deployed .vibe/skills/spawn/SKILL.md
  APM_REMOVE=".vibe/skills/spawn" run "$FI" --ref $SHA --plugins none
  [ "$status" -eq 0 ]
}

@test "inventory: an unreadable deploy dir aborts before apm runs" {
  [ "$(id -u)" -ne 0 ] || skip "root reads everything"
  deployed .claude/skills/spawn/SKILL.md
  chmod 000 "$HOME/.claude/skills"
  run "$FI" --ref $SHA --plugins none
  chmod 755 "$HOME/.claude/skills"
  [ "$status" -ne 0 ]
  absent "^apm"
  [ ! -e "$HOME/.apm/apm.yml" ]
}

@test "inventory: a deploy dir behind a symlink aborts before apm runs" {
  mkdir -p "$BATS_TEST_TMPDIR/elsewhere" "$HOME/.claude"
  ln -s "$BATS_TEST_TMPDIR/elsewhere" "$HOME/.claude/skills"
  run "$FI" --ref $SHA --plugins none
  [ "$status" -ne 0 ]
  absent "^apm"
}

@test "inventory: a target this script cannot map aborts before anything changes" {
  sed -i 's/^targets: \[claude, /targets: [mystery, claude, /' "$FIX/apm/apm.yml"
  UNK="$(commit_fix "unknown target")"
  run "$FI" --ref $UNK --plugins none
  [ "$status" -ne 0 ]
  [[ "$output" == *"mystery"* ]]
  absent "^apm"
  [ ! -e "$HOME/.apm/apm.yml" ]
}

@test "a symlinked lock is refused before apm runs" {
  mkdir -p "$HOME/.apm"; echo x >"$BATS_TEST_TMPDIR/real-lock"; ln -s "$BATS_TEST_TMPDIR/real-lock" "$HOME/.apm/apm.lock.yaml"
  run "$FI" --ref $SHA --plugins none
  [ "$status" -ne 0 ]
  absent "^apm"
  [ "$(cat "$BATS_TEST_TMPDIR/real-lock")" = x ]
}

# --- the journal: a run killed after its backup is undone at the next start --------------------------------------------

# killed_run <complete 1|0>: the state a SIGKILLed run leaves: a journaled backup, skills apm then deleted, a lock apm rewrote
killed_run() {
  local b="$SD/fleet-install-backup.abc123"
  mkdir -p -m 700 "$SD"
  mkdir -p "$b/tree/.claude/skills/spawn" "$HOME/.claude/skills"
  echo "orig skill" >"$b/tree/.claude/skills/spawn/SKILL.md"
  echo "skills .claude/skills claude" >"$b/slots"
  printf 'lock=1\nmanifest=1\n' >"$b/meta"
  printf 'lockfile_version: "1"\ndependencies: []\n# own1\n' >"$b/apm.lock.yaml"; echo "name: previous" >"$b/apm.yml"
  [ "$1" = 1 ] && : >"$b/complete"
  printf 'backup lock=1 manifest=1 path=%s\n' "$b" >"$HOME/.apm/.fleet-install.journal"
  echo "name: half-written" >"$HOME/.apm/apm.yml"; echo "garbage" >"$HOME/.apm/apm.lock.yaml"
}

@test "journal: a run killed after its backup is restored from the journal at the next start, then the install goes on" {
  mkdir -p "$HOME/.apm"; killed_run 1
  run "$FI" --ref $SHA --plugins none
  [ "$status" -eq 0 ]
  [[ "$output" == *"killed"* ]]
  [ "$(cat "$HOME/.claude/skills/spawn/SKILL.md")" = "orig skill" ]
  [ ! -e "$HOME/.apm/.fleet-install.journal" ]
  [ ! -d "$SD/fleet-install-backup.abc123" ]
}

@test "journal: the backup of a run killed while still copying is discarded, nothing is restored from it" {
  mkdir -p "$HOME/.apm"; killed_run 0
  run "$FI" --ref $SHA --plugins none
  [ "$status" -eq 0 ]
  [[ "$output" == *"incomplete"* ]]
  [ ! -e "$HOME/.claude/skills/spawn" ]
  [ ! -d "$SD/fleet-install-backup.abc123" ]
}

@test "journal: a backup path outside the state dir is refused, nothing is deleted or restored" {
  mkdir -p "$HOME/.apm" "$BATS_TEST_TMPDIR/precious"; echo keep >"$BATS_TEST_TMPDIR/precious/f"
  printf 'backup lock=0 manifest=0 path=%s\n' "$BATS_TEST_TMPDIR/precious" >"$HOME/.apm/.fleet-install.journal"
  run "$FI" --ref $SHA --plugins none
  [ "$status" -ne 0 ]
  absent "^apm"
  [ "$(cat "$BATS_TEST_TMPDIR/precious/f")" = keep ]
}

@test "journal: a backup path under ~/.apm (the old location) is refused, nothing is restored or deleted" {
  mkdir -p "$HOME/.apm/.fleet-install-backup.old/tree"; : >"$HOME/.apm/.fleet-install-backup.old/complete"
  printf 'backup lock=0 manifest=0 path=%s\n' "$HOME/.apm/.fleet-install-backup.old" >"$HOME/.apm/.fleet-install.journal"
  run "$FI" --ref $SHA --plugins none
  [ "$status" -ne 0 ]
  absent "^apm"
  [ -f "$HOME/.apm/.fleet-install-backup.old/complete" ]
}

@test "journal: a backup path with a subpath or a .. under the state dir is refused" {
  mkdir -p -m 700 "$SD/fleet-install-backup.x/sub" "$HOME/.apm"
  for bad in "$SD/fleet-install-backup.x/sub" "$SD/fleet-install-backup.x/../../elsewhere"; do
    printf 'backup lock=0 manifest=0 path=%s\n' "$bad" >"$HOME/.apm/.fleet-install.journal"
    run "$FI" --ref $SHA --plugins none
    [ "$status" -ne 0 ]
    absent "^apm"
  done
  [ -d "$SD/fleet-install-backup.x/sub" ]
}

@test "journal: a symlinked state dir is refused when a killed run's backup is to be restored" {
  mkdir -p "$HOME/.apm" "$BATS_TEST_TMPDIR/elsewhere" "$HOME/.local/state"
  ln -s "$BATS_TEST_TMPDIR/elsewhere" "$SD"
  printf 'backup lock=0 manifest=0 path=%s\n' "$SD/fleet-install-backup.abc123" >"$HOME/.apm/.fleet-install.journal"
  run "$FI" --ref $SHA --plugins none
  [ "$status" -ne 0 ]
  absent "^apm"
}

@test "journal: the backup path is journaled before the dirs are copied" {
  # a stub that watches the journal at the time apm runs: the backup record must be there, and complete
  cat >"$STUBS/apm" <<'EOF'
#!/usr/bin/env bash
echo "apm $*" >>"$CALLS"
j="$HOME/.apm/.fleet-install.journal"
line="$(grep '^backup ' "$j")" && b="${line#*path=}" && [ -f "$b/complete" ] && echo "journaled-and-complete" >>"$CALLS"
mkdir -p "$HOME/.claude/skills/security-audit"; printf 'validate-findings.cjs\nvalidate-coverage-ledger.cjs\n' >"$HOME/.claude/skills/security-audit/SKILL.md"; : >"$HOME/.claude/skills/security-audit/validate-findings.cjs"   # the pinned skill, which the script now requires
echo lock-v2 >"$HOME/.apm/apm.lock.yaml"
exit 0
EOF
  run "$FI" --ref $SHA --plugins none
  [ "$status" -eq 0 ]
  grep -q '^journaled-and-complete$' "$CALLS"
}

@test "codex: toolkit agents left by an earlier run are moved to a dated backup, foreign agents stay" {
  d="$(codex_agents_dir)"; mkdir -p "$d"
  [ "$(toolkit_codex_names | wc -l)" -eq 16 ]
  while IFS= read -r n; do echo "toolkit $n" >"$d/$n"; done < <(toolkit_codex_names)
  echo "mine" >"$d/my-own-agent.toml"; echo "mine too" >"$d/code-reviewer.toml.bak"
  run "$FI" --ref $SHA
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  # the files an earlier run left are gone from the agents dir (the generated agents took their names), foreign files untouched
  while IFS= read -r n; do [ ! -e "$d/$n" ] || is_generated "$d/$n" || { echo "$n in $d is not a generated agent" >&2; return 1; }; done < <(toolkit_codex_names)
  [ ! -e "$d/leader.toml" ] && [ ! -e "$d/worker.toml" ]
  [ "$(cat "$d/my-own-agent.toml")" = mine ]
  [ "$(cat "$d/code-reviewer.toml.bak")" = "mine too" ]
  [ "$(ls "$d" | wc -l)" -eq "$(( $(codex_generated | wc -l) + 2 ))" ]
  # moved, not removed: one dated backup dir holds all 16 with their content
  bk=("$HOME"/.codex/agents.toolkit-removed-"$(date +%Y%m%d)".*)
  [ "${#bk[@]}" -eq 1 ] && [ -d "${bk[0]}" ]
  [ "$(ls "${bk[0]}" | wc -l)" -eq 16 ]
  [ "$(cat "${bk[0]}/code-reviewer.toml")" = "toolkit code-reviewer.toml" ]
  # the backup is outside the agents dir, so Codex never loads it
  [[ "${bk[0]}" != "$d"/* ]]
  # a second run finds nothing to move
  run "$FI" --ref $SHA
  [ "$status" -eq 0 ]
  bk2=("$HOME"/.codex/agents.toolkit-removed-"$(date +%Y%m%d)".*)
  [ "${#bk2[@]}" -eq 1 ]
}

@test "codex: a host with only foreign agents keeps them, and a host with no .codex gets the generated agents" {
  run "$FI" --ref $SHA
  [ "$status" -eq 0 ]
  d="$(codex_agents_dir)"; mkdir -p "$d"; echo mine >"$d/reviewer.toml"
  run "$FI" --ref $SHA
  [ "$status" -eq 0 ]
  [ "$(cat "$d/reviewer.toml")" = mine ]
  bk=("$HOME"/.codex/agents.toolkit-removed-*)
  [ ! -e "${bk[0]}" ]
}

@test "codex: a toolkit agent that is a symlink moves as the link, its target stays, a symlinked agents dir is refused, not followed" {
  d="$(codex_agents_dir)"; mkdir -p "$d" "$BATS_TEST_TMPDIR/elsewhere"
  echo keep >"$BATS_TEST_TMPDIR/elsewhere/real.toml"; ln -s "$BATS_TEST_TMPDIR/elsewhere/real.toml" "$d/fast-worker.toml"
  run "$FI" --ref $SHA
  [ "$status" -eq 0 ]
  [ ! -L "$d/fast-worker.toml" ] && is_generated "$d/fast-worker.toml"   # the link moved aside; the file in its place is the generated one
  [ "$(cat "$BATS_TEST_TMPDIR/elsewhere/real.toml")" = keep ]
  bk=("$HOME"/.codex/agents.toolkit-removed-*)
  [ -L "${bk[0]}/fast-worker.toml" ]
  rm -rf "$HOME/.codex"; mkdir -p "$BATS_TEST_TMPDIR/linked"; echo x >"$BATS_TEST_TMPDIR/linked/code-reviewer.toml"
  mkdir -p "$HOME/.codex"; ln -s "$BATS_TEST_TMPDIR/linked" "$HOME/.codex/agents"
  : >"$CALLS"
  run "$FI" --ref $SHA
  [ "$status" -ne 0 ]                       # a deploy dir behind a symlink cannot be inventoried or restored safely: refused before apm runs
  absent "^apm"
  [ -f "$BATS_TEST_TMPDIR/linked/code-reviewer.toml" ]
  [[ "$output" == *"symlink"* ]]
}

@test "codex: --dry-run names the files it would move and moves nothing" {
  d="$(codex_agents_dir)"; mkdir -p "$d"; echo x >"$d/code-reviewer.toml"; echo y >"$d/foreign.toml"
  run "$FI" --ref $SHA --dry-run
  [ "$status" -eq 0 ]
  [[ "$output" == *"+ move 1 file(s)"*"code-reviewer.toml (not written by the toolkit)"* ]]
  [[ "$output" != *"foreign.toml"* ]]
  [ -f "$d/code-reviewer.toml" ]
  bk=("$HOME"/.codex/agents.toolkit-removed-*)
  [ ! -e "${bk[0]}" ]
}

@test "codex: a fresh HOME gets every generated agent, marked, none read-only and none with sandbox_mode, and a second run rewrites nothing" {
  run "$FI" --ref $SHA --plugins none
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  d="$(codex_agents_dir)"
  [ "$(ls "$d" | wc -l)" -eq "$(codex_generated | wc -l)" ]
  while IFS= read -r n; do
    cmp -s "$ROOT/packages/toolkit-agents-codex/agents/$n" "$d/$n" || { echo "$n differs from the generated file" >&2; return 1; }
    is_generated "$d/$n"
  done < <(codex_generated)
  # no read-only agent is shipped to Codex (it ignores sandbox_mode in a role file), and no file claims a sandbox
  for n in code-reviewer code-archaeologist deep-reasoner web-search-researcher; do [ ! -e "$d/$n.toml" ]; done
  ! grep -q sandbox_mode "$d"/*.toml
  before="$(file_stamps "$d")"
  sleep 1
  run "$FI" --ref $SHA --plugins none
  [ "$status" -eq 0 ]
  [ "$(file_stamps "$d")" = "$before" ]   # same inodes and modification times: nothing was rewritten
  bk=("$HOME"/.codex/agents.toolkit-removed-*)
  [ ! -e "${bk[0]}" ]
}

@test "codex: a foreign file of a generated name is moved aside with its content, never overwritten, and the output says so" {
  d="$(codex_agents_dir)"; mkdir -p "$d"
  echo "my own developer" >"$d/backend-developer.toml"
  run "$FI" --ref $SHA --plugins none
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  [[ "$output" == *"backend-developer.toml"*"not written by the toolkit"* ]]
  bk=("$HOME"/.codex/agents.toolkit-removed-*)
  [ "${#bk[@]}" -eq 1 ]
  [ "$(cat "${bk[0]}/backend-developer.toml")" = "my own developer" ]
  is_generated "$d/backend-developer.toml"
  # a file the toolkit wrote is replaced in place on the next run, nothing is moved aside again
  stale=$'name = "old-fast-worker"\n'   # an older generation: marked, and its hash matches its own content
  { printf '# Generated by plugly-toolkit scripts/generate-codex-agents from x. Do not edit. sha256=%s\n' "$(printf '%s' "$stale" | sha256sum | cut -d' ' -f1)"; printf '%s' "$stale"; } >"$d/fast-worker.toml"
  run "$FI" --ref $SHA --plugins none
  [ "$status" -eq 0 ]
  cmp -s "$ROOT/packages/toolkit-agents-codex/agents/fast-worker.toml" "$d/fast-worker.toml"
  bk2=("$HOME"/.codex/agents.toolkit-removed-*)
  [ "${#bk2[@]}" -eq 1 ] && [ "$(ls "${bk2[0]}" | wc -l)" -eq 1 ]
}

@test "codex: --dry-run on a fresh HOME names what it would write and changes nothing under HOME" {
  before="$(home_stamps)"
  run "$FI" --ref $SHA --plugins none --dry-run
  [ "$status" -eq 0 ]
  [[ "$output" == *"+ write $(codex_generated | wc -l) Codex agent(s)"*"$HOME/.codex/agents"* ]]
  [ ! -e "$HOME/.codex/agents" ]
  [ "$(home_stamps)" = "$before" ]   # the whole HOME: no file, directory, inode or time differs
}

@test "codex: --dry-run counts only the files that differ and calls a user's file by what it is" {
  run "$FI" --ref $SHA --plugins none
  [ "$status" -eq 0 ]
  d="$(codex_agents_dir)"
  run "$FI" --ref $SHA --plugins none --dry-run
  [ "$status" -eq 0 ]
  [[ "$output" != *"+ write"* ]]; [[ "$output" != *"+ move"* ]]
  echo "# my addition" >>"$d/fast-worker.toml"          # a generated file the user edited
  echo "my own agent" >"$d/backend-developer.toml.mine"  # not a toolkit name: stays
  printf '%s\n' "name = 'mine'" >"$d/swarm-leader.toml"   # a user's file at a generated name
  run "$FI" --ref $SHA --plugins none --dry-run
  [ "$status" -eq 0 ]
  [[ "$output" == *"+ write 2 Codex agent(s)"* ]]
  [[ "$output" == *"+ move 2 file(s)"*"fast-worker.toml (edited)"*"swarm-leader.toml (not written by the toolkit)"* ]]
  [[ "$output" != *"toolkit agent(s)"* ]]
}

@test "codex: a generated file the user edited is moved aside and named, then replaced" {
  run "$FI" --ref $SHA --plugins none
  [ "$status" -eq 0 ]
  d="$(codex_agents_dir)"
  echo "# my addition" >>"$d/fast-worker.toml"
  run "$FI" --ref $SHA --plugins none
  [ "$status" -eq 0 ]
  [[ "$output" == *"fast-worker.toml"*"edited"* ]]
  bk=("$HOME"/.codex/agents.toolkit-removed-*)
  [ "${#bk[@]}" -eq 1 ] && grep -q "my addition" "${bk[0]}/fast-worker.toml"
  cmp -s "$ROOT/packages/toolkit-agents-codex/agents/fast-worker.toml" "$d/fast-worker.toml"
}

# a second ref of the checkout whose Codex package differs from the first
second_ref() { # second_ref <git commands run in $FIX/packages/toolkit-agents-codex/agents>
  ( cd "$FIX/packages/toolkit-agents-codex/agents" && eval "$1" ) && git -C "$FIX" add -A && commit_fix second
}

@test "codex: a generated agent the chosen ref no longer ships is moved aside (retired), also when renamed; foreign files stay" {
  run "$FI" --ref $SHA --plugins none
  [ "$status" -eq 0 ]
  d="$(codex_agents_dir)"; echo "mine" >"$d/my-own-agent.toml"
  SHA2="$(second_ref 'git rm -q fast-worker.toml && git mv backend-developer.toml backend-dev.toml')"
  run "$FI" --ref "$SHA2" --plugins none
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  [[ "$output" == *"fast-worker.toml"*"retired"* ]] && [[ "$output" == *"backend-developer.toml"*"retired"* ]]
  [ ! -e "$d/fast-worker.toml" ] && [ ! -e "$d/backend-developer.toml" ]
  [ -f "$d/backend-dev.toml" ] && [ "$(cat "$d/my-own-agent.toml")" = mine ]
  bk=("$HOME"/.codex/agents.toolkit-removed-*)
  [ "${#bk[@]}" -eq 1 ] && [ -f "${bk[0]}/fast-worker.toml" ] && [ -f "${bk[0]}/backend-developer.toml" ]
  # an older ref (before any Codex package) retires all of them and leaves the foreign file
  git -C "$FIX" rm -rq packages/toolkit-agents-codex && SHA3="$(commit_fix older)"
  run "$FI" --ref "$SHA3" --plugins none
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  [ "$(ls "$d" | tr '\n' ' ')" = "my-own-agent.toml " ]
}

# A filesystem that ignores case finds fast-worker.toml when only Fast-Worker.toml is listed. Linux cannot do that, so the one
# lookup function in the installer is replaced in the fixture copy by one that compares lower-cased names from the listing.
ignore_case() {
  sed -i 's|^codex_exists() .*|codex_exists() { local x; for x in "$(dirname "$1")"/*; do [ "$(basename "$x" \| tr "[:upper:]" "[:lower:]")" = "$(basename "$1")" ] \&\& return 0; done; return 1; }|' "$FI"
}

case_setup() {
  run "$FI" --ref $SHA --plugins none
  [ "$status" -eq 0 ]
  d="$(codex_agents_dir)"
  rm "$d/fast-worker.toml"
}

@test "codex: where case is ignored, a person's Fast-Worker.toml is moved aside by its real name, never overwritten" {
  case_setup; ignore_case
  echo "my own fast worker" >"$d/Fast-Worker.toml"
  run "$FI" --ref $SHA --plugins none
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  [[ "$output" == *"Fast-Worker.toml"*"not written by the toolkit"* ]]
  bk=("$HOME"/.codex/agents.toolkit-removed-*)
  [ "${#bk[@]}" -eq 1 ] && [ "$(cat "${bk[0]}/Fast-Worker.toml")" = "my own fast worker" ]
  [ -z "$(ls "$d" | grep -x Fast-Worker.toml)" ]   # the listed name: a lookup finds fast-worker.toml where case is ignored
  cmp -s "$ROOT/packages/toolkit-agents-codex/agents/fast-worker.toml" "$d/fast-worker.toml"
}

@test "codex: where case is ignored, a dangling link Fast-Worker.toml is moved aside as the link, not overwritten" {
  case_setup; ignore_case
  ln -s /nonexistent/target "$d/Fast-Worker.toml"
  run "$FI" --ref $SHA --plugins none
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  bk=("$HOME"/.codex/agents.toolkit-removed-*)
  [ "${#bk[@]}" -eq 1 ] && [ "$(readlink "${bk[0]}/Fast-Worker.toml")" = /nonexistent/target ]
  [ -z "$(ls "$d" | grep -x Fast-Worker.toml)" ]   # the listed name: a lookup finds fast-worker.toml where case is ignored
  cmp -s "$ROOT/packages/toolkit-agents-codex/agents/fast-worker.toml" "$d/fast-worker.toml"
}

@test "codex: where case is ignored, an unedited generated file under another spelling is replaced, not only moved away" {
  case_setup; ignore_case
  cp "$ROOT/packages/toolkit-agents-codex/agents/fast-worker.toml" "$d/Fast-Worker.toml"
  # cmp on such a filesystem finds the file under the generated name too
  printf '%s\n' '#!/usr/bin/env bash' 'a=("$@"); l="${a[$#-1]}"; [ -e "$l" ] || for x in "$(dirname "$l")"/*; do [ "$(basename "$x" | tr "[:upper:]" "[:lower:]")" = "$(basename "$l")" ] && a[$#-1]="$x"; done' "exec $(command -v cmp) \"\${a[@]}\"" >"$BATS_TEST_TMPDIR/cmp"
  chmod +x "$BATS_TEST_TMPDIR/cmp"
  PATH="$BATS_TEST_TMPDIR:$PATH" run "$FI" --ref $SHA --plugins none
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  [ -z "$(ls "$d" | grep -x Fast-Worker.toml)" ]   # the listed name: a lookup finds fast-worker.toml where case is ignored
  cmp -s "$ROOT/packages/toolkit-agents-codex/agents/fast-worker.toml" "$d/fast-worker.toml"
}

@test "codex: where case is ignored, Code-Reviewer.toml of an earlier install is moved aside too" {
  case_setup; ignore_case
  echo "old copy" >"$d/Code-Reviewer.toml"
  run "$FI" --ref $SHA --plugins none
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  bk=("$HOME"/.codex/agents.toolkit-removed-*)
  [ "${#bk[@]}" -eq 1 ] && [ "$(cat "${bk[0]}/Code-Reviewer.toml")" = "old copy" ]
  [ ! -e "$d/Code-Reviewer.toml" ] && [ ! -e "$d/code-reviewer.toml" ]
}

@test "codex: when git cannot list the generated agents the run stops and moves nothing" {
  run "$FI" --ref $SHA --plugins none
  [ "$status" -eq 0 ]
  d="$(codex_agents_dir)"; before="$(ls "$d")"; mkdir -p "$BATS_TEST_TMPDIR/g"
  printf '%s\n' '#!/usr/bin/env bash' 'case "$*" in *ls-tree*toolkit-agents-codex*) exit 128 ;; esac' "exec $(command -v git) \"\$@\"" >"$BATS_TEST_TMPDIR/g/git"
  chmod +x "$BATS_TEST_TMPDIR/g/git"
  PATH="$BATS_TEST_TMPDIR/g:$PATH" run "$FI" --ref $SHA --plugins none
  [ "$status" -ne 0 ]
  [[ "$output" == *"cannot list the generated Codex agents"* ]]
  [ "$(ls "$d")" = "$before" ]
}

@test "codex: a link of another name to a foreign fast-worker.toml stays where it is" {
  case_setup; ignore_case
  echo "foreign" >"$d/fast-worker.toml"
  ln -s fast-worker.toml "$d/my-agent.toml"
  run "$FI" --ref $SHA --plugins none
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  [ -L "$d/my-agent.toml" ]
  bk=("$HOME"/.codex/agents.toolkit-removed-*)
  [ "${#bk[@]}" -eq 1 ] && [ -f "${bk[0]}/fast-worker.toml" ] && [ ! -e "${bk[0]}/my-agent.toml" ]
}

@test "codex: where case is kept, Fast-Worker.toml is another file and stays" {
  probe="$BATS_TEST_TMPDIR/CaseProbe"; : >"$probe"
  [ ! -e "$BATS_TEST_TMPDIR/caseprobe" ] || skip "this temp directory ignores case"
  case_setup
  echo "mine" >"$d/Fast-Worker.toml"
  run "$FI" --ref $SHA --plugins none
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  [ "$(cat "$d/Fast-Worker.toml")" = mine ]
  cmp -s "$ROOT/packages/toolkit-agents-codex/agents/fast-worker.toml" "$d/fast-worker.toml"
  bk=("$HOME"/.codex/agents.toolkit-removed-*)
  [ ! -e "${bk[0]}" ]
}

@test "codex: a name that exists but matches no listed entry is not written, one warning names it, the others are written" {
  case_setup
  sed -i 's|^codex_exists() .*|codex_exists() { case "$1" in */fast-worker.toml) return 0 ;; *) [ -e "$1" ] \|\| [ -L "$1" ] ;; esac; }|' "$FI"
  echo "unrelated" >"$d/odd-name.toml"
  rm "$d/backend-developer.toml" "$d/test-engineer.toml"  # one agent sorts before the skipped name, one after it
  run "$FI" --ref $SHA --dry-run --plugins none
  [ "$status" -eq 0 ]
  [[ "$output" == *"fast-worker.toml"*"not written"* ]]
  [ ! -e "$d/fast-worker.toml" ]
  run "$FI" --ref $SHA --plugins none
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  [ "$(echo "$output" | grep -c 'fast-worker.toml.*not written')" -eq 1 ]
  [ ! -e "$d/fast-worker.toml" ]
  [ "$(cat "$d/odd-name.toml")" = unrelated ]
  cmp -s "$ROOT/packages/toolkit-agents-codex/agents/backend-developer.toml" "$d/backend-developer.toml"
  cmp -s "$ROOT/packages/toolkit-agents-codex/agents/test-engineer.toml" "$d/test-engineer.toml"
  bk=("$HOME"/.codex/agents.toolkit-removed-*)
  [ ! -e "${bk[0]}" ]
}

@test "codex: on a filesystem that really ignores case, the person's file is moved aside" {
  probe="$BATS_TEST_TMPDIR/CaseProbe"; : >"$probe"
  [ -e "$BATS_TEST_TMPDIR/caseprobe" ] || skip "this temp directory keeps case"
  case_setup
  echo "mine" >"$d/Fast-Worker.toml"
  run "$FI" --ref $SHA --plugins none
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  bk=("$HOME"/.codex/agents.toolkit-removed-*)
  [ "$(cat "${bk[0]}/Fast-Worker.toml")" = mine ]
}

@test "codex: --help prints the whole usage, down to --plugins, and no half sentence" {
  run "$FI" --help
  [ "$status" -eq 0 ]
  [[ "$output" == *"--accept-drop <name>"* ]] && [[ "$output" == *"--plugins none"* ]]
  [[ "$output" == *"files in ~/.codex/agents stay."* ]]
  [[ "${lines[-1]}" == *"--plugins none"*"skip step 2"* ]]
}

# --- where the backup lives, and the one kept for audit ------------------------------------------------------------------

# the dir of every run's content backup, and the paths a harness or apm may scan
bk_dirs() { ls -d "$SD"/fleet-install-backup.* 2>/dev/null; }
scanned_dirs() { printf '%s\n' "$HOME/.apm" "$HOME/.claude" "$HOME/.codex" "$HOME/.copilot" "$HOME/.gemini" "$HOME/.config/opencode" "$HOME/.agents"; }

@test "backup: lives in the state dir, mode 0700, never under ~/.apm or a harness config dir" {
  seed_lock; mkdir -p "$HOME/.claude/skills/spawn"; echo orig >"$HOME/.claude/skills/spawn/SKILL.md"
  cat >"$STUBS/apm" <<'STUB'
#!/usr/bin/env bash
echo "apm $*" >>"$CALLS"
line="$(grep '^backup ' "$HOME/.apm/.fleet-install.journal")" && b="${line#*path=}"
echo "journaled-path $b" >>"$CALLS"
echo "mode $(stat -c %a "$b" 2>/dev/null || stat -f %Lp "$b") $(stat -c %a "$(dirname "$b")" 2>/dev/null || stat -f %Lp "$(dirname "$b")")" >>"$CALLS"
mkdir -p "$HOME/.claude/skills/security-audit"; printf 'validate-findings.cjs\nvalidate-coverage-ledger.cjs\n' >"$HOME/.claude/skills/security-audit/SKILL.md"; : >"$HOME/.claude/skills/security-audit/validate-findings.cjs"   # the pinned skill, which the script now requires
echo lock-v2 >"$HOME/.apm/apm.lock.yaml"
exit 0
STUB
  run "$FI" --ref $SHA --plugins none
  [ "$status" -eq 0 ]
  b="$(sed -n 's/^journaled-path //p' "$CALLS")"
  [[ "$b" == "$SD/fleet-install-backup."* ]]
  grep -q '^mode 700 700$' "$CALLS"
  # the path is under no dir apm or a harness reads
  while IFS= read -r d; do [[ "$b/" != "$d/"* ]]; done < <(scanned_dirs)
  # nothing named like a backup sits under any of them, before or after the run
  while IFS= read -r d; do [ -z "$(find "$d" -name '*fleet-install-backup*' 2>/dev/null)" ]; done < <(scanned_dirs)
}

@test "backup: XDG_STATE_HOME moves it; a relative one is ignored" {
  export XDG_STATE_HOME="$BATS_TEST_TMPDIR/xdg"; mkdir -p "$XDG_STATE_HOME"
  run "$FI" --ref $SHA --plugins none
  [ "$status" -eq 0 ]
  [ "$(ls -d "$XDG_STATE_HOME"/plugly-toolkit/fleet-install-backup.* | wc -l)" -eq 1 ]
  [ -z "$(bk_dirs)" ]
  export XDG_STATE_HOME="relative/state"
  run "$FI" --ref $SHA --plugins none
  [ "$status" -eq 0 ]
  [ "$(bk_dirs | wc -l)" -eq 1 ]
}

@test "backup: a state dir inside ~/.apm or a harness config dir is refused before anything changes" {
  for d in "$HOME/.apm/state" "$HOME/.claude" "$HOME/.config/opencode/x" "$HOME/.agents"; do
    : >"$CALLS"
    XDG_STATE_HOME="$d" run "$FI" --ref $SHA --plugins none
    [ "$status" -ne 0 ]
    absent "^apm"
  done
}

@test "backup: a symlinked parent of the state dir is refused before anything changes" {
  mkdir -p "$BATS_TEST_TMPDIR/elsewhere"; ln -s "$BATS_TEST_TMPDIR/elsewhere" "$HOME/.local"
  run "$FI" --ref $SHA --plugins none
  [ "$status" -ne 0 ]
  absent "^apm"
  [ -z "$(ls -A "$BATS_TEST_TMPDIR/elsewhere")" ]
}

@test "backup: a symlinked state dir itself is refused before anything changes" {
  mkdir -p "$BATS_TEST_TMPDIR/elsewhere" "$HOME/.local/state"; ln -s "$BATS_TEST_TMPDIR/elsewhere" "$SD"
  run "$FI" --ref $SHA --plugins none
  [ "$status" -ne 0 ]
  absent "^apm"
  [ -z "$(ls -A "$BATS_TEST_TMPDIR/elsewhere")" ]
}

@test "backup: the last good run's backup is kept, complete and marked, and the journal is gone" {
  seed_lock
  run "$FI" --ref $SHA --plugins none
  [ "$status" -eq 0 ]
  [ "$(bk_dirs | wc -l)" -eq 1 ]
  b="$(bk_dirs)"
  [ -f "$b/complete" ] && [ -f "$b/kept" ]
  [ "$(cat "$SD/last-backup")" = "$b" ]
  grep -q 'sha256:own1' "$b/apm.lock.yaml"   # it holds what the run replaced
  [ ! -e "$HOME/.apm/.fleet-install.journal" ]
}

@test "backup rotation: a new good run moves the previous kept backup into a dated trash dir, nothing is deleted" {
  seed_lock
  run "$FI" --ref $SHA --plugins none; [ "$status" -eq 0 ]
  first="$(bk_dirs)"; echo precious >"$first/audit-note"
  run "$FI" --ref $SHA --plugins none; [ "$status" -eq 0 ]
  [ "$(bk_dirs | wc -l)" -eq 1 ]
  second="$(bk_dirs)"; [ "$second" != "$first" ]
  [ "$(cat "$SD/last-backup")" = "$second" ]
  [ ! -e "$first" ]
  moved="$SD/trash.$(date +%Y%m%d)/${first##*/}"
  [ -f "$moved/complete" ] && [ "$(cat "$moved/audit-note")" = precious ]
  [ "$(stat -c %a "$SD/trash.$(date +%Y%m%d)" 2>/dev/null || stat -f %Lp "$SD/trash.$(date +%Y%m%d)")" = 700 ]
  run "$FI" --ref $SHA --plugins none; [ "$status" -eq 0 ]
  [ "$(bk_dirs | wc -l)" -eq 1 ]
  [ "$(ls "$SD/trash.$(date +%Y%m%d)" | wc -l)" -eq 2 ]
}

@test "backup rotation: a failed run keeps the last good backup where it is, and keeps none of its own" {
  seed_lock
  run "$FI" --ref $SHA --plugins none; [ "$status" -eq 0 ]
  first="$(bk_dirs)"
  APM_MODE=fail run "$FI" --ref $SHA --plugins none
  [ "$status" -ne 0 ]
  [ "$(bk_dirs)" = "$first" ]
  [ "$(cat "$SD/last-backup")" = "$first" ]
  [ -f "$first/complete" ]
  [ ! -e "$SD/trash.$(date +%Y%m%d)" ]
}

@test "backup rotation: only what the pointer and our marker name is moved; a look-alike dir is left alone" {
  seed_lock
  mkdir -p -m 700 "$SD/fleet-install-backup.foreign"; : >"$SD/fleet-install-backup.foreign/complete"   # no kept marker, not the pointer
  run "$FI" --ref $SHA --plugins none; [ "$status" -eq 0 ]
  [ -d "$SD/fleet-install-backup.foreign" ]
  # a pointer to a dir without our marker, to a path outside the state dir, and to a symlink: none is moved
  mkdir -p "$BATS_TEST_TMPDIR/outside"; : >"$BATS_TEST_TMPDIR/outside/complete"; : >"$BATS_TEST_TMPDIR/outside/kept"
  ln -s "$BATS_TEST_TMPDIR/outside" "$SD/fleet-install-backup.link"
  for ptr in "$SD/fleet-install-backup.foreign" "$BATS_TEST_TMPDIR/outside" "$SD/fleet-install-backup.link"; do
    echo "$ptr" >"$SD/last-backup"
    run "$FI" --ref $SHA --plugins none; [ "$status" -eq 0 ]
  done
  [ -d "$SD/fleet-install-backup.foreign" ] && [ -f "$BATS_TEST_TMPDIR/outside/kept" ] && [ -L "$SD/fleet-install-backup.link" ]
  [ ! -e "$SD/trash.$(date +%Y%m%d)" ]
}

@test "recovery: a killed run is restored from the state dir, and its backup is not kept for audit" {
  mkdir -p "$HOME/.apm"; killed_run 1
  run "$FI" --ref $SHA --plugins none
  [ "$status" -eq 0 ]
  [ "$(cat "$HOME/.claude/skills/spawn/SKILL.md")" = "orig skill" ]
  [ ! -d "$SD/fleet-install-backup.abc123" ]
  [ "$(bk_dirs | wc -l)" -eq 1 ]   # only this run's own backup is kept
  [ -z "$(ls -A "$HOME/.apm" | grep fleet-install-backup)" ]
}

# --- hardening: a rollback or a recovery that is signalled, hook and config files, native reinstall, per-skill links ---------

# start_bg <env assignments...>: run the script in the background, output to $BATS_TEST_TMPDIR/out, its pid in $pid
# wait_for <file>: until the file exists (a stub reached the step a test wants to signal)
wait_for() { local _; for _ in $(seq 150); do [ -e "$1" ] && return 0; sleep 0.1; done; return 1; }
# signal_run <sig>: a group-wide kill: the script and the claude stub it is waiting for
signal_run() { kill -"$1" "$pid"; kill -"$1" $(cat "$BATS_TEST_TMPDIR/install.pids") 2>/dev/null || true; }
plugin_ids() { jq -r '.[].id' "$PLUGIN_LIST" | sort | tr '\n' ' '; }

# start_group <command>...: run in the background as the leader of its own process group (and session): $pid is also the group id
# (a background job of a non-interactive shell starts with SIGINT ignored, which nothing can trap again: reset it, as a terminal's job would have it)
start_group() {
  command -v setsid >/dev/null || skip "setsid is not available"
  setsid python3 -c 'import os,signal,sys; signal.signal(signal.SIGINT, signal.SIG_DFL); os.execvp(sys.argv[1], sys.argv[1:])' "$@" >"$BATS_TEST_TMPDIR/out" 2>&1 & pid=$!
}
# signal_group <sig>: a group-wide kill, as a supervisor or a terminal sends it: the script and everything it started in its group
signal_group() { kill -"$1" -- "-$pid"; }

@test "signal: a group-wide TERM, INT or HUP during rollback is deferred: every native is reinstalled, the dirs restored, the journal there until then, exit 143 after" {
  for sig in TERM INT HUP; do
    rm -rf "$HOME" "$BATS_TEST_TMPDIR/install."* "$SD" "$BATS_TEST_TMPDIR/installed"; mkdir -p "$HOME"; : >"$CALLS"; rm -f "$PLUGIN_LIST"
    seed_installed; seed_lock; echo "name: previous" >"$HOME/.apm/apm.yml"
    add_native cloudflare@cloudflare user 0; add_native beads@beads-marketplace user 0
    deployed .claude/skills/spawn/SKILL.md
    INSTALL_SLOW=1 APM_MODE=hook-fail APM_REMOVE=".claude/skills/spawn" start_group "$FI" --ref $SHA --migrate-native
    wait_for "$BATS_TEST_TMPDIR/install.started"       # the first reinstall is running: rollback is under way
    signal_group "$sig"
    status=0; wait "$pid" || status=$?
    [ "$status" -eq 143 ]                                 # the stop request is honoured once the rollback is done
    [ "$(plugin_ids)" = "beads@beads-marketplace cloudflare@cloudflare " ]   # BOTH came back, the second one after the signal
    [ "$(cat "$HOME/.claude/skills/spawn/SKILL.md")" = "orig .claude/skills/spawn/SKILL.md" ]
    [ "$(grep -c '^journal-present-at-install' "$CALLS")" -eq 2 ]        # the journal outlived each reinstall ...
    [ ! -e "$HOME/.apm/.fleet-install.journal" ]                          # ... and is gone once all of it succeeded
    grep -q "restored the deployed skills" "$BATS_TEST_TMPDIR/out"        # the rollback messages still reach stderr, replayed
  done
}

@test "signal: a group-wide TERM during the journal recovery of a killed run is deferred: restore and reinstall finish, then the run exits 143 before apm" {
  mkdir -p "$HOME/.apm"; killed_run 1
  printf 'enabled cloudflare@cloudflare\ncloudflare@cloudflare\n' >>"$HOME/.apm/.fleet-install.journal"
  echo '[]' >"$PLUGIN_LIST"
  INSTALL_SLOW=1 start_group "$FI" --ref $SHA --plugins none
  wait_for "$BATS_TEST_TMPDIR/install.started"
  signal_group TERM
  status=0; wait "$pid" || status=$?
  [ "$status" -eq 143 ]
  [ "$(plugin_ids)" = "cloudflare@cloudflare " ]
  [ "$(cat "$HOME/.claude/skills/spawn/SKILL.md")" = "orig skill" ]
  grep -q '^journal-present-at-install cloudflare@cloudflare' "$CALLS"
  [ ! -e "$HOME/.apm/.fleet-install.journal" ]
  absent "^apm"
}

@test "signal: stderr piped to a dead reader while apm fails: the rollback still reinstalls the natives and restores the dirs" {
  seed_installed; seed_lock; add_native cloudflare@cloudflare user 0
  deployed .claude/skills/spawn/SKILL.md
  status=0
  ( sleep 0.5; APM_MODE=hook-fail APM_REMOVE=".claude/skills/spawn" exec "$FI" --ref $SHA --migrate-native ) 2> >(true) >"$BATS_TEST_TMPDIR/out" || status=$?
  [ "$status" -ne 141 ]
  [ "$status" -ne 0 ]          # not killed by SIGPIPE: it failed because apm failed
  [ "$(plugin_ids)" = "cloudflare@cloudflare " ]
  [ -f "$HOME/.claude/skills/spawn/SKILL.md" ]
  [ ! -e "$HOME/.apm/.fleet-install.journal" ]
}

@test "signal: the rollback writes to a durable log in the state dir" {
  seed_lock
  APM_MODE=fail run "$FI" --ref $SHA --plugins none
  [ "$status" -ne 0 ]
  grep -q "rolling back" "$SD/fleet-install.log"
  [[ "$output" == *"rolling back"* ]]
}

# every file apm 0.29.0 merges into at user scope, with content a user could have
seed_configs() {
  mkdir -p "$HOME/.claude/hooks/pkg" "$HOME/.codex" "$HOME/.gemini/config" "$HOME/.copilot/hooks" "$HOME/.config/opencode"
  echo '{"theme":"dark","hooks":{"Stop":[{"hooks":[{"type":"command","command":"mine"}]}]}}' >"$HOME/.claude/settings.json"
  echo '{"mcpServers":{"mine":{"command":"x","env":{"K":"secret-value"}}},"numStartups":3,"projects":{"/p":{}}}' >"$HOME/.claude.json"
  echo "echo mine" >"$HOME/.claude/hooks/pkg/run.sh"
  echo '{"hooks":{}}' >"$HOME/.codex/hooks.json"; printf '[mcp_servers.mine]\ncommand = "x"\n' >"$HOME/.codex/config.toml"
  echo '{"mcpServers":{}}' >"$HOME/.gemini/settings.json"; echo '{"mcpServers":{"m":{}}}' >"$HOME/.gemini/config/mcp_config.json"
  echo '{"hooks":{}}' >"$HOME/.copilot/hooks/mine.json"; echo '{"mcpServers":{}}' >"$HOME/.copilot/mcp-config.json"
  echo '{"mcp":{}}' >"$HOME/.config/opencode/opencode.json"
}
CFG_FILES=".claude/settings.json .claude/hooks/pkg/run.sh .codex/hooks.json .codex/config.toml .gemini/settings.json .gemini/config/mcp_config.json .copilot/hooks/mine.json .copilot/mcp-config.json .config/opencode/opencode.json"
cfg_sums() { local f; for f in $CFG_FILES; do cksum <"$HOME/$f"; done; }

@test "configs: apm fails after merging hooks and MCP servers: every hook and config file is byte-identical afterwards" {
  seed_configs; seed_lock
  before="$(cfg_sums)"; mcp_before="$(jq -S .mcpServers "$HOME/.claude.json")"
  APM_MODE=hook-fail APM_TOUCH="$CFG_FILES .claude/hooks/new.sh .copilot/hooks/pkg-hooks.json" run "$FI" --ref $SHA --plugins none
  [ "$status" -ne 0 ]
  [ "$(cfg_sums)" = "$before" ]
  [ "$(jq -S .mcpServers "$HOME/.claude.json")" = "$mcp_before" ]
  ! grep -q apm-hook "$HOME/.claude/settings.json"
  lock_old
}

@test "configs: ~/.claude.json gets back only its mcpServers; what the harness wrote meanwhile stays" {
  seed_configs; seed_lock
  APM_MODE=hook-fail run "$FI" --ref $SHA --plugins none
  [ "$status" -ne 0 ]
  [ "$(jq -c .mcpServers.mine.command "$HOME/.claude.json")" = '"x"' ]
  [ "$(jq .numStartups "$HOME/.claude.json")" = 99 ]
  [ "$(jq -c .projects "$HOME/.claude.json")" = '{"/p":{}}' ]
}

@test "configs: files that did not exist before are removed again; an absent mcpServers key is removed" {
  seed_lock; echo '{"numStartups":3}' >"$HOME/.claude.json"
  APM_MODE=hook-fail APM_TOUCH=".codex/hooks.json .gemini/settings.json" run "$FI" --ref $SHA --plugins none
  [ "$status" -ne 0 ]
  [ ! -e "$HOME/.claude/settings.json" ]
  [ ! -e "$HOME/.codex/hooks.json" ]
  [ ! -e "$HOME/.gemini/settings.json" ]
  [ "$(jq -c . "$HOME/.claude.json")" = '{"numStartups":99}' ]
}

@test "configs: a symlinked config file refuses the run before anything is touched" {
  seed_lock; mkdir -p "$HOME/.claude" "$HOME/dotfiles"
  echo '{"theme":"dark"}' >"$HOME/dotfiles/settings.json"; ln -s "$HOME/dotfiles/settings.json" "$HOME/.claude/settings.json"
  run "$FI" --ref $SHA --plugins none
  [ "$status" -ne 0 ]
  [[ "$output" == *"settings.json is a symlink"* ]]
  absent "^apm"
  [ -L "$HOME/.claude/settings.json" ]
  [ ! -e "$HOME/.apm/.fleet-install.journal" ]
  [ -z "$(ls "$SD" 2>/dev/null | grep fleet-install-backup)" ]
}

@test "configs: ~/.claude.json that is not valid JSON refuses the run: no apm, nothing changed" {
  seed_lock; echo '{"mcpServers": ' >"$HOME/.claude.json"
  run "$FI" --ref $SHA --plugins none
  [ "$status" -ne 0 ]
  [[ "$output" == *".claude.json cannot be read as a JSON object"* ]]
  absent "^apm"
  [ "$(cat "$HOME/.claude.json")" = '{"mcpServers": ' ]
  [ ! -e "$HOME/.apm/.fleet-install.journal" ]
  [ -z "$(ls "$SD" 2>/dev/null | grep fleet-install-backup)" ]
}

@test "configs: a key that was there as null or false comes back as null or false, not deleted" {
  for v in null false; do
    seed_lock; mkdir -p "$HOME/.gemini"; echo "{\"mcpServers\":$v,\"x\":1}" >"$HOME/.gemini/settings.json"
    APM_MODE=hook-fail APM_JSONSET='.gemini/settings.json mcpServers {"a":1}' run "$FI" --ref $SHA --plugins none
    [ "$status" -ne 0 ]
    [ "$(jq -c .mcpServers "$HOME/.gemini/settings.json")" = "$v" ] && jq -e 'has("mcpServers")' "$HOME/.gemini/settings.json" >/dev/null
    [ "$(jq .x "$HOME/.gemini/settings.json")" = 2 ]        # not an owned key: left as it is now
  done
}

@test "configs: only apm's own keys and tables are put back: what the harness wrote into the same files meanwhile stays" {
  seed_configs; seed_lock
  printf '[mcp_servers.mine]\ncommand = "x"\n' >"$HOME/.codex/config.toml"
  APM_MODE=hook-fail APM_THEME=light APM_TOML=1 run "$FI" --ref $SHA --plugins none
  [ "$status" -ne 0 ]
  [ "$(jq -r .theme "$HOME/.claude/settings.json")" = light ]                        # the harness's key stays
  [ "$(jq -c '.hooks|keys' "$HOME/.claude/settings.json")" = '["Stop"]' ]            # apm's hook entry is gone
  ! grep -q 'context7' "$HOME/.codex/config.toml"
  grep -q '^\[projects."/x"\]' "$HOME/.codex/config.toml"
  grep -q '^\[mcp_servers.mine\]' "$HOME/.codex/config.toml"
}

@test "configs: the secrets of the MCP servers never appear on a command line" {
  seed_configs; seed_lock
  cat >"$STUBS/jq" <<JQ
#!/usr/bin/env bash
case "\$*" in *--arg*secret-value*) echo "secret-on-argv" >>"\$CALLS" ;; esac
exec $(command -v jq) "\$@"
JQ
  chmod +x "$STUBS/jq"
  APM_MODE=hook-fail run "$FI" --ref $SHA --plugins none
  [ "$status" -ne 0 ]
  absent "secret-on-argv"
  [ "$(jq -c '.mcpServers|keys' "$HOME/.claude.json")" = '["mine"]' ]
}

@test "configs: a write by the harness while a file is being restored is not lost: compare-and-swap, then retry" {
  seed_configs; seed_lock
  cat >"$STUBS/jq" <<JQ
#!/usr/bin/env bash
# after the restore of ~/.claude.json has read the file, the harness writes it once
$(command -v jq) "\$@"; rc=\$?
case "\$*" in *--argjson*mcpServers*) [ -e "$BATS_TEST_TMPDIR/raced" ] || { : >"$BATS_TEST_TMPDIR/raced"; $(command -v jq) '.numStartups=1234' "\$HOME/.claude.json" >"\$HOME/.claude.json.h" && mv "\$HOME/.claude.json.h" "\$HOME/.claude.json"; } ;; esac
exit \$rc
JQ
  chmod +x "$STUBS/jq"
  APM_MODE=hook-fail run "$FI" --ref $SHA --plugins none
  [ "$status" -ne 0 ]
  [ -e "$BATS_TEST_TMPDIR/raced" ]
  [ "$(jq .numStartups "$HOME/.claude.json")" = 1234 ]                       # the harness's write survived
  [ "$(jq -c '.mcpServers|keys' "$HOME/.claude.json")" = '["mine"]' ]       # and apm's keys are still undone
}

@test "configs: a key that cannot be put back keeps the journal and the backup, and fails the rollback loudly" {
  seed_configs; seed_lock
  APM_MODE=hook-fail APM_SYMLINK_CFG=1 run "$FI" --ref $SHA --plugins none
  [ "$status" -ne 0 ]
  [[ "$output" == *".claude.json is a symlink; not restoring it"* ]]
  [[ "$output" == *"ROLLBACK INCOMPLETE"* ]]
  grep -q '^backup ' "$HOME/.apm/.fleet-install.journal"
  [ -n "$(ls "$SD" | grep fleet-install-backup)" ]
}

@test "configs: a good run keeps what apm merged, literally, and the harness's own keys" {
  seed_configs; seed_lock
  APM_MODE=merge-ok APM_THEME=light run "$FI" --ref $SHA --plugins none
  [ "$status" -eq 0 ]
  [ "$(jq -r '.hooks.SessionStart[0].hooks[0].command' "$HOME/.claude/settings.json")" = "apm-hook" ]
  [ "$(jq -r '.hooks.Stop[0].hooks[0].command' "$HOME/.claude/settings.json")" = "mine" ]
  [ "$(jq -r .theme "$HOME/.claude/settings.json")" = light ]
  [ "$(jq -r '.mcpServers.context7.command' "$HOME/.claude.json")" = npx ]
  [ "$(jq -r '.mcpServers.mine.command' "$HOME/.claude.json")" = x ]
  [ "$(jq .numStartups "$HOME/.claude.json")" = 99 ]
}

@test "backup: after a good run the kept audit backup holds no config copies; trash older than 7 days goes, a look-alike stays" {
  seed_configs; seed_lock
  mkdir -p -m 700 "$SD/trash.20200101" "$SD/trash.$(date +%Y%m%d)" "$SD/trash.lookalike"
  touch -d '10 days ago' "$SD/trash.20200101" "$SD/trash.lookalike"
  APM_MODE=merge-ok run "$FI" --ref $SHA --plugins none
  [ "$status" -eq 0 ]
  kept="$(head -1 "$SD/last-backup")"
  [ -f "$kept/complete" ]
  [ ! -e "$kept/cfg" ]
  [ ! -e "$kept/cfgs" ]
  [ ! -e "$SD/trash.20200101" ]
  [ -d "$SD/trash.$(date +%Y%m%d)" ]
  [ -d "$SD/trash.lookalike" ]
}

@test "configs: a run SIGKILLed after apm merged its hooks is undone at the next start: settings.json is byte-identical" {
  seed_configs; seed_lock
  before="$(cfg_sums)"
  APM_MODE=hook-hang APM_TOUCH="$CFG_FILES" "$FI" --ref $SHA --plugins none >"$BATS_TEST_TMPDIR/out" 2>&1 &
  pid=$!
  wait_for "$APM_PID"
  grep -q apm-hook "$HOME/.claude/settings.json"            # apm had written its hook before the kill
  kill -KILL "$pid"; kill -KILL "$(cat "$APM_PID")"; wait "$pid" 2>/dev/null || true
  [ -e "$HOME/.apm/.fleet-install.journal" ]
  run "$FI" --ref $SHA --plugins none
  [ "$status" -eq 0 ]
  [[ "$output" == *"a previous run was killed after its backup; restoring"* ]]
  [ "$(cfg_sums)" = "$before" ]
  ! grep -q apm-hook "$HOME/.claude/settings.json"
  [ ! -e "$HOME/.apm/.fleet-install.journal" ]
}

@test "natives: a rollback whose reinstall installs nothing fails loudly, names the plugin and keeps the journal" {
  seed_installed; seed_lock
  add_native cloudflare@cloudflare user 0; add_native beads@beads-marketplace user 0
  INSTALL_NOOP=beads@beads-marketplace APM_MODE=fail run "$FI" --ref $SHA --migrate-native
  [ "$status" -ne 0 ]
  [[ "$output" == *"NOT INSTALLED"*"beads@beads-marketplace"* ]]
  [[ "$output" == *"claude plugin install beads@beads-marketplace --scope user"* ]]
  [[ "$output" == *"ROLLBACK INCOMPLETE"* ]]
  [[ "$output" != *"NOT INSTALLED after the reinstall: cloudflare"* ]]
  grep -qx 'beads@beads-marketplace' "$HOME/.apm/.fleet-install.journal"
  [ "$(plugin_ids)" = "cloudflare@cloudflare " ]
}

@test "natives: the content is back but a native is not: the backup and its journal line are dropped, only the plugin ids stay" {
  seed_installed; seed_lock; deployed .claude/skills/spawn/SKILL.md
  add_native cloudflare@cloudflare user 0; add_native beads@beads-marketplace user 0
  INSTALL_NOOP=beads@beads-marketplace APM_MODE=hook-fail APM_REMOVE=".claude/skills/spawn" run "$FI" --ref $SHA --migrate-native
  [ "$status" -ne 0 ]
  [ -f "$HOME/.claude/skills/spawn/SKILL.md" ]
  lacks '^backup ' "$HOME/.apm/.fleet-install.journal"
  [ "$(grep -v '^enabled ' "$HOME/.apm/.fleet-install.journal" | sort | tr '\n' ' ')" = "beads@beads-marketplace cloudflare@cloudflare " ]   # both ids stay, with their state lines
  [ -z "$(ls "$SD" | grep fleet-install-backup)" ]
}

@test "natives: a reinstall that fails is named, fails the run and keeps the journal; the next run finishes the job first" {
  seed_installed; seed_lock
  add_native cloudflare@cloudflare user 0
  INSTALL_FAIL=cloudflare@cloudflare APM_MODE=fail run "$FI" --ref $SHA --migrate-native
  [ "$status" -ne 0 ]
  [[ "$output" == *"could not reinstall cloudflare@cloudflare"* ]]
  [[ "$output" == *"ROLLBACK INCOMPLETE"* ]]
  [ -s "$HOME/.apm/.fleet-install.journal" ]
  : >"$CALLS"
  run "$FI" --ref $SHA --plugins none
  [ "$status" -eq 0 ]
  grep -q "^claude plugin install cloudflare@cloudflare --scope user" "$CALLS"
  [ "$(plugin_ids)" = "cloudflare@cloudflare " ]
  [ ! -e "$HOME/.apm/.fleet-install.journal" ]
}

@test "natives: a rollback that reinstalls everything verifies against the listing and clears the journal" {
  seed_installed; seed_lock
  add_native cloudflare@cloudflare user 0; add_native beads@beads-marketplace user 0
  APM_MODE=fail run "$FI" --ref $SHA --migrate-native
  [ "$status" -ne 0 ]
  [ "$(plugin_ids)" = "beads@beads-marketplace cloudflare@cloudflare " ]
  [ "$(grep -c '^claude plugin list' "$CALLS")" -ge 3 ]   # at the start, before the reinstall, and the check after it
  [ ! -e "$HOME/.apm/.fleet-install.journal" ]
}

# --- enabled state: `claude plugin uninstall` also drops the id from enabledPlugins in settings.json, which a rollback does not restore ---

# real_claude <id>...: a claude stub that works like the real CLI: its listing is built from Claude's record of installed plugins
# (~/.claude/plugins/installed_plugins.json) and enabledPlugins in ~/.claude/settings.json; uninstall removes the id from both, install
# adds it to both (enabled), enable and disable only set it in settings. The ids are installed and enabled (godmode ships hooks, the
# others skills). Before an uninstall changes anything, the stub keeps the journal as it is at that moment (journal.at-uninstall.<id>).
real_claude() {
  local id n sk d rec='{"plugins":{}}' en='{}'
  mkdir -p "$HOME/.claude/plugins"
  for id in "$@"; do
    n="${id%@*}"; d="$BATS_TEST_TMPDIR/native-$id"; mkdir -p "$d/skills"
    case "$n" in godmode) mkdir -p "$d/hooks"; echo '{}' >"$d/hooks/hooks.json"; sk=godmode ;; orchestrate) sk=spawn ;; demo) sk=export ;; *) sk=$n ;; esac
    mkdir -p "$d/skills/$sk"; echo "# $sk" >"$d/skills/$sk/SKILL.md"
    rec="$(jq --arg id "$id" --arg d "$d" '.plugins[$id]={installPath:$d}' <<<"$rec")"; en="$(jq --arg id "$id" '.[$id]=true' <<<"$en")"
  done
  echo "$rec" >"$HOME/.claude/plugins/installed_plugins.json"
  echo "{\"theme\":\"dark\",\"enabledPlugins\":$en}" >"$HOME/.claude/settings.json"
  cat >"$STUBS/claude" <<'CLAUDE'
#!/usr/bin/env bash
echo "claude $*" >>"$CALLS"
R="$HOME/.claude/plugins/installed_plugins.json"; S="$HOME/.claude/settings.json"
upd() { jq "${@:2}" "$1" >"$1.n" && mv -f "$1.n" "$1"; }
slow() { echo "$$ $(ps -o pgid= -p $$ | tr -d ' ')" >>"$BATS_TEST_TMPDIR/install.pids"; : >"$BATS_TEST_TMPDIR/install.started"; sleep "$1"; }
case "$1 $2" in
  "plugin list") jq --slurpfile s "$S" '[.plugins|to_entries[]|{id:.key,scope:"user",enabled:($s[0].enabledPlugins[.key]==true),installPath:.value.installPath,projectPath:""}]' "$R" ;;
  "plugin uninstall")
    cp "$HOME/.apm/.fleet-install.journal" "$BATS_TEST_TMPDIR/journal.at-uninstall.$3" 2>/dev/null
    jq -c --arg id "$3" '.enabledPlugins[$id]' "$S" >"$BATS_TEST_TMPDIR/setting.at-uninstall.$3"
    upd "$R" --arg id "$3" 'del(.plugins[$id])'; upd "$S" --arg id "$3" 'del(.enabledPlugins[$id])' ;;
  "plugin install")
    [ "$3" = "${INSTALL_FAIL:-}" ] && exit 1
    mkdir -p "$BATS_TEST_TMPDIR/native-$3"
    upd "$R" --arg id "$3" --arg d "$BATS_TEST_TMPDIR/native-$3" '.plugins[$id]={installPath:$d}'; upd "$S" --arg id "$3" '.enabledPlugins[$id]=true' ;;
  "plugin enable")
    [ "$3" = "${ENABLE_FAIL:-}" ] && exit 1
    [ -z "${ENABLE_SLOW:-}" ] || slow "$ENABLE_SLOW"
    [ "$3" = "${ENABLE_NOOP:-}" ] && exit 0
    upd "$S" --arg id "$3" '.enabledPlugins[$id]=true' ;;
  "plugin disable")
    [ "$3" = "${DISABLE_FAIL:-}" ] && exit 1
    [ "$3" = "${DISABLE_NOOP:-}" ] && exit 0
    upd "$S" --arg id "$3" '.enabledPlugins[$id]=false' ;;
esac
exit 0
CLAUDE
}
# enabled_ids: the ids Claude lists as installed and enabled, sorted
enabled_ids() { claude plugin list --json | jq -r '[.[]|select(.enabled)|.id]|sort|join(" ")'; }
# set_enabled <id> <true|false>: the id's entry in enabledPlugins, as the user left it
set_enabled() { jq --arg id "$1" --argjson v "$2" '.enabledPlugins[$id]=$v' "$HOME/.claude/settings.json" >"$HOME/s.n" && mv "$HOME/s.n" "$HOME/.claude/settings.json"; }
# kill_run: SIGKILL the run started with start_group (its whole group) and the apm stub
kill_run() { kill -KILL -- "-$pid" 2>/dev/null || kill -KILL "$pid"; kill -KILL "$(cat "$APM_PID")" 2>/dev/null || true; wait "$pid" 2>/dev/null || true; }
# lacks <pattern> <file>: the file has no line matching (a bare `! grep` in the middle of a test would not fail it)
lacks() { if grep -q -e "$1" "$2"; then echo "unexpected in $2: $1" >&2; return 1; fi; }
# the processes a test started are reaped even when it fails half way
teardown() {
  [ -z "${pid:-}" ] || kill -KILL -- "-$pid" 2>/dev/null || true
  [ ! -s "${APM_PID:-/nonexistent}" ] || kill -KILL "$(cat "$APM_PID")" 2>/dev/null || true
  [ ! -s "$BATS_TEST_TMPDIR/install.pids" ] || { cut -d' ' -f1 "$BATS_TEST_TMPDIR/install.pids" | xargs kill -KILL 2>/dev/null || true; }
}
MIGRATED="godmode@plugly-toolkit orchestrate@plugly-toolkit demo@plugly-toolkit"
ALL_ON="demo@plugly-toolkit godmode@plugly-toolkit orchestrate@plugly-toolkit"

@test "enabled: a rollback after a loss leaves every migrated native installed AND enabled" {
  seed_lock; deployed .claude/skills/spawn/SKILL.md
  real_claude $MIGRATED
  [ "$(enabled_ids)" = "$ALL_ON" ]
  APM_REMOVE=".claude/skills/spawn" run "$FI" --ref $SHA --migrate-native --plugins none
  [ "$status" -ne 0 ]
  [[ "$output" == *"LOSS"* ]]
  for id in $MIGRATED; do grep -q "^claude plugin uninstall $id --scope user" "$CALLS"; done
  [ "$(enabled_ids)" = "$ALL_ON" ]
  [ "$(jq -r .theme "$HOME/.claude/settings.json")" = dark ]
  [ ! -e "$HOME/.apm/.fleet-install.journal" ]
}

@test "enabled: only the journaled ids are put back; what apm or the user changed in enabledPlugins and elsewhere in settings.json meanwhile stays" {
  seed_lock; real_claude $MIGRATED other@elsewhere
  # the change comes after the uninstalls and before the rollback, from inside the run: a restore of the whole settings snapshot would undo it
  cat >"$STUBS/apm" <<'APM'
#!/usr/bin/env bash
echo "apm $*" >>"$CALLS"
jq '.enabledPlugins["other@elsewhere"]=false | .theme="light"' "$HOME/.claude/settings.json" >"$HOME/s.n" && mv "$HOME/s.n" "$HOME/.claude/settings.json"
exit 1
APM
  run "$FI" --ref $SHA --migrate-native --plugins none
  [ "$status" -ne 0 ]
  [ "$(jq -r '.enabledPlugins["other@elsewhere"]' "$HOME/.claude/settings.json")" = false ]
  [ "$(jq -r .theme "$HOME/.claude/settings.json")" = light ]
  absent "plugin enable other@elsewhere"
  [ "$(enabled_ids)" = "$ALL_ON" ]
}

@test "enabled: a plugin that was disabled before the run is not enabled by the rollback" {
  seed_lock; real_claude $MIGRATED
  set_enabled demo@plugly-toolkit false
  APM_MODE=fail run "$FI" --ref $SHA --migrate-native --plugins none
  [ "$status" -ne 0 ]
  [ "$(enabled_ids)" = "godmode@plugly-toolkit orchestrate@plugly-toolkit" ]
  absent "plugin enable demo@plugly-toolkit"
  [ ! -e "$HOME/.apm/.fleet-install.journal" ]
}

@test "enabled: a plugin that was disabled before the run, and has to be installed again, is disabled again" {
  seed_lock; real_claude $MIGRATED
  set_enabled demo@plugly-toolkit false
  cat >"$STUBS/apm" <<'APM'
#!/usr/bin/env bash
echo "apm $*" >>"$CALLS"
rm -rf "$BATS_TEST_TMPDIR/native-demo@plugly-toolkit"   # its install dir is gone when the rollback looks: the record lists it, the rollback must install it again
exit 1
APM
  run "$FI" --ref $SHA --migrate-native --plugins none
  [ "$status" -ne 0 ]
  grep -q "^claude plugin install demo@plugly-toolkit --scope user" "$CALLS"      # installed again (and a plugin installs enabled) ...
  grep -q "^claude plugin disable demo@plugly-toolkit --scope user" "$CALLS"      # ... so it is disabled again
  [ "$(enabled_ids)" = "godmode@plugly-toolkit orchestrate@plugly-toolkit" ]
  [ ! -e "$HOME/.apm/.fleet-install.journal" ]
}

@test "enabled: a disabled plugin that cannot be disabled again fails the rollback loudly and keeps its journal lines" {
  seed_lock; real_claude $MIGRATED
  set_enabled demo@plugly-toolkit false
  cat >"$STUBS/apm" <<'APM'
#!/usr/bin/env bash
echo "apm $*" >>"$CALLS"
rm -rf "$BATS_TEST_TMPDIR/native-demo@plugly-toolkit"   # its install dir is gone when the rollback looks: the record lists it, the rollback must install it again
exit 1
APM
  DISABLE_NOOP=demo@plugly-toolkit run "$FI" --ref $SHA --migrate-native --plugins none
  [ "$status" -ne 0 ]
  [[ "$output" == *"NOT DISABLED after the reinstall"*"demo@plugly-toolkit"* ]]
  [[ "$output" == *"claude plugin disable demo@plugly-toolkit --scope user"* ]]
  [[ "$output" == *"ROLLBACK INCOMPLETE"* ]]
  grep -qx 'disabled demo@plugly-toolkit' "$HOME/.apm/.fleet-install.journal"
  grep -qx 'demo@plugly-toolkit' "$HOME/.apm/.fleet-install.journal"
}

@test "enabled: the enabled state is in the journal, with the id, when claude uninstalls it" {
  seed_lock; real_claude $MIGRATED
  set_enabled demo@plugly-toolkit false
  run "$FI" --ref $SHA --migrate-native --plugins none
  [ "$status" -eq 0 ]
  # read inside the uninstall stub, before it changed the record or settings.json: writing the lines after the uninstall would not pass
  grep -qx 'disabled demo@plugly-toolkit' "$BATS_TEST_TMPDIR/journal.at-uninstall.demo@plugly-toolkit"
  grep -qx 'demo@plugly-toolkit' "$BATS_TEST_TMPDIR/journal.at-uninstall.demo@plugly-toolkit"
  grep -qx 'enabled godmode@plugly-toolkit' "$BATS_TEST_TMPDIR/journal.at-uninstall.godmode@plugly-toolkit"
  grep -qx 'godmode@plugly-toolkit' "$BATS_TEST_TMPDIR/journal.at-uninstall.godmode@plugly-toolkit"
  lacks '^disabled godmode' "$BATS_TEST_TMPDIR/journal.at-uninstall.godmode@plugly-toolkit"
  lacks '^enabled demo' "$BATS_TEST_TMPDIR/journal.at-uninstall.demo@plugly-toolkit"
  [ "$(cat "$BATS_TEST_TMPDIR/setting.at-uninstall.demo@plugly-toolkit")" = false ]    # and the stub saw the state it describes
  [ "$(cat "$BATS_TEST_TMPDIR/setting.at-uninstall.godmode@plugly-toolkit")" = true ]
}

# a claude whose listing has no "enabled" field at all: the state is only in settings.json
no_enabled_field() { sed -i 's/enabled:(\$s\[0\].enabledPlugins\[.key\]==true),//' "$STUBS/claude"; }

@test "enabled: a listing that does not say is settled from settings.json when the state is journaled" {
  seed_lock; real_claude orchestrate@plugly-toolkit demo@plugly-toolkit
  jq '.enabledPlugins={"demo@plugly-toolkit":false,"orchestrate@plugly-toolkit":true}' "$HOME/.claude/settings.json" >"$HOME/s.n" && mv "$HOME/s.n" "$HOME/.claude/settings.json"
  no_enabled_field
  run "$FI" --ref $SHA --migrate-native --plugins none
  [ "$status" -eq 0 ]
  J="$BATS_TEST_TMPDIR/journal.at-uninstall"
  grep -qx 'disabled demo@plugly-toolkit' "$J.demo@plugly-toolkit"
  grep -qx 'enabled orchestrate@plugly-toolkit' "$J.orchestrate@plugly-toolkit"
}

@test "enabled: a plugin whose state neither the listing nor settings.json gives is not uninstalled: it could not be put back in its state" {
  seed_lock; real_claude $MIGRATED
  jq '.enabledPlugins={}' "$HOME/.claude/settings.json" >"$HOME/s.n" && mv "$HOME/s.n" "$HOME/.claude/settings.json"
  no_enabled_field
  run "$FI" --ref $SHA --migrate-native --plugins none
  [ "$status" -ne 0 ]
  [[ "$output" == *"cannot tell whether godmode@plugly-toolkit is enabled"* ]]
  absent "claude plugin uninstall"; absent "^apm"
}

@test "enabled: a CLI that never lists the enabled field is verified against the live settings.json: the rollback restores, verifies and clears the journal" {
  seed_lock; real_claude $MIGRATED
  set_enabled demo@plugly-toolkit false
  no_enabled_field
  APM_MODE=fail run "$FI" --ref $SHA --migrate-native --plugins none
  [ "$status" -ne 0 ]
  [[ "$output" != *"NOT ENABLED"* ]] && [[ "$output" != *"NOT DISABLED"* ]] && [[ "$output" != *"ROLLBACK INCOMPLETE"* ]]
  [ "$(jq -r '.enabledPlugins|[.["godmode@plugly-toolkit"],.["orchestrate@plugly-toolkit"],.["demo@plugly-toolkit"]]|map(tostring)|join(" ")' "$HOME/.claude/settings.json")" = "true true false" ]
  grep -q "^claude plugin enable godmode@plugly-toolkit --scope user" "$CALLS"
  absent "plugin enable demo@plugly-toolkit"
  [ ! -e "$HOME/.apm/.fleet-install.journal" ]
}

@test "enabled: a plugin that cannot be enabled fails the rollback loudly, names it and keeps its journal line" {
  seed_lock; real_claude $MIGRATED
  ENABLE_FAIL=orchestrate@plugly-toolkit APM_MODE=fail run "$FI" --ref $SHA --migrate-native --plugins none
  [ "$status" -ne 0 ]
  [[ "$output" == *"could not enable orchestrate@plugly-toolkit"* ]]
  [[ "$output" == *"NOT ENABLED after the reinstall"*"orchestrate@plugly-toolkit"* ]]
  [[ "$output" == *"claude plugin enable orchestrate@plugly-toolkit --scope user"* ]]
  [[ "$output" == *"ROLLBACK INCOMPLETE"* ]]
  grep -qx 'orchestrate@plugly-toolkit' "$HOME/.apm/.fleet-install.journal"
  grep -qx 'enabled orchestrate@plugly-toolkit' "$HOME/.apm/.fleet-install.journal"     # its state line stays with it
  [ "$(enabled_ids)" = "demo@plugly-toolkit godmode@plugly-toolkit" ]
}

@test "enabled: after a partial recovery the state lines stay, and the next run uses them: the disabled one stays disabled, the other is enabled" {
  seed_lock; real_claude orchestrate@plugly-toolkit demo@plugly-toolkit
  set_enabled demo@plugly-toolkit false
  ENABLE_FAIL=orchestrate@plugly-toolkit APM_MODE=fail run "$FI" --ref $SHA --migrate-native --plugins none
  [ "$status" -ne 0 ]
  grep -qx 'disabled demo@plugly-toolkit' "$HOME/.apm/.fleet-install.journal"
  grep -qx 'enabled orchestrate@plugly-toolkit' "$HOME/.apm/.fleet-install.journal"
  : >"$CALLS"
  run "$FI" --ref $SHA --plugins none            # the next run finishes the job first, from those lines, and then installs
  [ "$status" -eq 0 ]
  grep -q "^claude plugin enable orchestrate@plugly-toolkit --scope user" "$CALLS"
  absent "plugin enable demo@plugly-toolkit"
  [ "$(enabled_ids)" = "orchestrate@plugly-toolkit" ]
  [ ! -e "$HOME/.apm/.fleet-install.journal" ]
}

@test "enabled: an enable that claims success and changes nothing is caught by the check against the listing" {
  seed_lock; real_claude $MIGRATED
  ENABLE_NOOP=demo@plugly-toolkit APM_MODE=fail run "$FI" --ref $SHA --migrate-native --plugins none
  [ "$status" -ne 0 ]
  [[ "$output" == *"NOT ENABLED after the reinstall"*"demo@plugly-toolkit"* ]]
  [[ "$output" != *"NOT ENABLED after the reinstall"*"godmode"* ]]
  grep -qx 'demo@plugly-toolkit' "$HOME/.apm/.fleet-install.journal"
}

@test "enabled: a run killed after its uninstalls is finished at the next start: every id installed and enabled again" {
  seed_lock; real_claude $MIGRATED
  APM_MODE=hang start_group "$FI" --ref $SHA --migrate-native --plugins none
  wait_for "$APM_PID"
  [ "$(enabled_ids)" = "" ]                                       # uninstalled, and gone from enabledPlugins
  kill_run
  [ -e "$HOME/.apm/.fleet-install.journal" ]
  run "$FI" --ref $SHA --plugins none
  [ "$status" -eq 0 ]
  [[ "$output" == *"a previous run was killed"* ]]
  [ "$(enabled_ids)" = "$ALL_ON" ]
  [ ! -e "$HOME/.apm/.fleet-install.journal" ]
}

@test "enabled: the recovery of a killed run, with the record put back, enables what is installed but disabled" {
  seed_lock; real_claude $MIGRATED
  APM_MODE=hang start_group "$FI" --ref $SHA --migrate-native --plugins none
  wait_for "$APM_PID"
  kill_run
  grep -q '^record ' "$HOME/.apm/.fleet-install.journal"
  : >"$CALLS"
  run "$FI" --ref $SHA --plugins none
  [ "$status" -eq 0 ]
  for id in $MIGRATED; do grep -q "^claude plugin enable $id --scope user" "$CALLS"; done   # the record lists them, so no reinstall
  absent "claude plugin install"
}

@test "enabled: a killed run's journal recovery leaves a plugin that was disabled before disabled" {
  seed_lock; real_claude $MIGRATED
  set_enabled demo@plugly-toolkit false
  APM_MODE=hang start_group "$FI" --ref $SHA --migrate-native --plugins none
  wait_for "$APM_PID"
  kill_run
  grep -qx 'disabled demo@plugly-toolkit' "$HOME/.apm/.fleet-install.journal"
  run "$FI" --ref $SHA --plugins none
  [ "$status" -eq 0 ]
  [ "$(enabled_ids)" = "godmode@plugly-toolkit orchestrate@plugly-toolkit" ]
  absent "plugin enable demo@plugly-toolkit"
}

# ids of plugins apm does not replace: a run with them installed is not refused at the start, so its journal recovery runs
OTHERS="foo@elsewhere bar@elsewhere"
OTHERS_ON="bar@elsewhere foo@elsewhere"

@test "enabled: an old journal (bare ids) is settled from the backup's copy of settings.json: enabled stays enabled, disabled stays disabled" {
  seed_lock; real_claude $OTHERS
  jq '.enabledPlugins={}' "$HOME/.claude/settings.json" >"$HOME/s.n" && mv "$HOME/s.n" "$HOME/.claude/settings.json"   # both installed, neither enabled now
  b="$SD/fleet-install-backup.old1"; mkdir -p -m 700 "$b/tree" "$b/cfg/.claude"
  echo "skills .claude/skills claude" >"$b/slots"; printf 'lock=0\nmanifest=0\n' >"$b/meta"; : >"$b/complete"
  echo '{"enabledPlugins":{"foo@elsewhere":true,"bar@elsewhere":false}}' >"$b/cfg/.claude/settings.json"
  mkdir -p "$HOME/.apm"; printf 'backup lock=0 manifest=0 path=%s\nfoo@elsewhere\nbar@elsewhere\n' "$b" >"$HOME/.apm/.fleet-install.journal"
  run "$FI" --ref $SHA --plugins none
  [ "$status" -eq 0 ]
  [ "$(enabled_ids)" = "foo@elsewhere" ]
  absent "plugin enable bar@elsewhere"
  [ ! -e "$HOME/.apm/.fleet-install.journal" ]
}

@test "enabled: an old journal with no saved state, for a plugin that is installed but disabled, is ambiguous: nothing is enabled, the journal stays, the run stops" {
  seed_lock; real_claude $OTHERS
  set_enabled bar@elsewhere false
  mkdir -p "$HOME/.apm"; printf 'foo@elsewhere\nbar@elsewhere\n' >"$HOME/.apm/.fleet-install.journal"
  run "$FI" --ref $SHA --plugins none
  [ "$status" -ne 0 ]
  [[ "$output" == *"ENABLED STATE UNKNOWN"*"bar@elsewhere"* ]]
  [[ "$output" != *"ENABLED STATE UNKNOWN"*"foo@elsewhere"* ]]
  absent "claude plugin enable"; absent "^apm"
  grep -qx 'bar@elsewhere' "$HOME/.apm/.fleet-install.journal"
  [ "$(enabled_ids)" = "foo@elsewhere" ]
  # the user settles it by hand, as the message says, and the run goes on
  sed -i 's/^bar@elsewhere$/disabled bar@elsewhere\nbar@elsewhere/' "$HOME/.apm/.fleet-install.journal"
  run "$FI" --ref $SHA --plugins none
  [ "$status" -eq 0 ]
  [ "$(enabled_ids)" = "foo@elsewhere" ]
  [ ! -e "$HOME/.apm/.fleet-install.journal" ]
}

@test "enabled: an old journal for a plugin that is NOT installed and has no saved state: it is not installed (an install enables it), named, and its line stays" {
  seed_lock; mkdir -p "$HOME/.apm"; echo '[]' >"$PLUGIN_LIST"
  printf 'cloudflare@cloudflare\n' >"$HOME/.apm/.fleet-install.journal"
  run "$FI" --ref $SHA --plugins none
  [ "$status" -ne 0 ]
  [[ "$output" == *"NOT INSTALLED, STATE UNKNOWN"*"cloudflare@cloudflare"* ]]
  [[ "$output" == *"claude plugin install cloudflare@cloudflare --scope user"* ]]
  absent "claude plugin install cloudflare"; absent "^apm"
  grep -qx 'cloudflare@cloudflare' "$HOME/.apm/.fleet-install.journal"
  [ "$(plugin_ids)" = "" ]
}

@test "enabled: an old journal for a plugin that is not installed, whose backup says it was disabled: it is installed and disabled again, never left enabled" {
  seed_lock; real_claude $OTHERS
  rm -rf "$BATS_TEST_TMPDIR/native-bar@elsewhere"                 # the record lists it, its install dir is gone: it has to be installed again
  b="$SD/fleet-install-backup.old2"; mkdir -p -m 700 "$b/tree" "$b/cfg/.claude"
  echo "skills .claude/skills claude" >"$b/slots"; printf 'lock=0\nmanifest=0\n' >"$b/meta"; : >"$b/complete"
  echo '{"enabledPlugins":{"foo@elsewhere":true,"bar@elsewhere":false}}' >"$b/cfg/.claude/settings.json"
  mkdir -p "$HOME/.apm"; printf 'backup lock=0 manifest=0 path=%s\nfoo@elsewhere\nbar@elsewhere\n' "$b" >"$HOME/.apm/.fleet-install.journal"
  run "$FI" --ref $SHA --plugins none
  [ "$status" -eq 0 ]
  grep -q "^claude plugin install bar@elsewhere --scope user" "$CALLS"
  grep -q "^claude plugin disable bar@elsewhere --scope user" "$CALLS"
  [ "$(enabled_ids)" = "foo@elsewhere" ]
}

@test "enabled: the states read from the backup are in the journal before the backup goes: a recovery that fails half way is retried with them" {
  seed_lock; real_claude $OTHERS
  jq '.enabledPlugins={}' "$HOME/.claude/settings.json" >"$HOME/s.n" && mv "$HOME/s.n" "$HOME/.claude/settings.json"
  b="$SD/fleet-install-backup.old3"; mkdir -p -m 700 "$b/tree" "$b/cfg/.claude"
  echo "skills .claude/skills claude" >"$b/slots"; printf 'lock=0\nmanifest=0\n' >"$b/meta"; : >"$b/complete"
  echo '{"enabledPlugins":{"foo@elsewhere":true,"bar@elsewhere":false}}' >"$b/cfg/.claude/settings.json"
  mkdir -p "$HOME/.apm"; printf 'backup lock=0 manifest=0 path=%s\nfoo@elsewhere\nbar@elsewhere\n' "$b" >"$HOME/.apm/.fleet-install.journal"
  ENABLE_FAIL=foo@elsewhere run "$FI" --ref $SHA --plugins none
  [ "$status" -ne 0 ]
  [ ! -d "$b" ]                                                    # the backup is gone ...
  grep -qx 'enabled foo@elsewhere' "$HOME/.apm/.fleet-install.journal"      # ... and what it said stays in the journal
  grep -qx 'disabled bar@elsewhere' "$HOME/.apm/.fleet-install.journal"
  : >"$CALLS"
  run "$FI" --ref $SHA --plugins none                              # the retry has no backup: it works from those lines
  [ "$status" -eq 0 ]
  [ "$(enabled_ids)" = "foo@elsewhere" ]
  absent "plugin enable bar@elsewhere"
  [ ! -e "$HOME/.apm/.fleet-install.journal" ]
}

@test "enabled: an old journal for a plugin that is installed and enabled is fine: nothing is touched" {
  seed_lock; real_claude $OTHERS
  mkdir -p "$HOME/.apm"; printf '%s\n' $OTHERS >"$HOME/.apm/.fleet-install.journal"
  run "$FI" --ref $SHA --plugins none
  [ "$status" -eq 0 ]
  absent "claude plugin enable"; absent "claude plugin install"
  [ ! -e "$HOME/.apm/.fleet-install.journal" ]
}

@test "enabled: a journal with a disabled line keeps that one disabled and enables the others" {
  seed_lock; real_claude $OTHERS
  jq '.enabledPlugins={}' "$HOME/.claude/settings.json" >"$HOME/s.n" && mv "$HOME/s.n" "$HOME/.claude/settings.json"
  mkdir -p "$HOME/.apm"; printf 'disabled bar@elsewhere\nbar@elsewhere\nenabled foo@elsewhere\nfoo@elsewhere\n' >"$HOME/.apm/.fleet-install.journal"
  run "$FI" --ref $SHA --plugins none
  [ "$status" -eq 0 ]
  [ "$(enabled_ids)" = "foo@elsewhere" ]
  absent "plugin enable bar@elsewhere"
  [ ! -e "$HOME/.apm/.fleet-install.journal" ]
}

@test "enabled: a state line for an id the journal does not list (the run died between the two writes) is ignored" {
  seed_lock; real_claude $OTHERS
  jq '.enabledPlugins={}' "$HOME/.claude/settings.json" >"$HOME/s.n" && mv "$HOME/s.n" "$HOME/.claude/settings.json"
  mkdir -p "$HOME/.apm"; printf 'disabled bar@elsewhere\nenabled foo@elsewhere\nfoo@elsewhere\n' >"$HOME/.apm/.fleet-install.journal"
  run "$FI" --ref $SHA --plugins none
  [ "$status" -eq 0 ]
  [ "$(enabled_ids)" = "foo@elsewhere" ]
  [ ! -e "$HOME/.apm/.fleet-install.journal" ]
}

@test "enabled: a listing with no enabled field, or a null one, is not a verified state: the journal stays and the run stops" {
  seed_lock; mkdir -p "$HOME/.apm"
  add_native foo@elsewhere user 0; add_native bar@elsewhere user 0
  jq 'map(if .id=="foo@elsewhere" then del(.enabled) else .enabled=null end)' "$PLUGIN_LIST" >"$PLUGIN_LIST.n" && mv "$PLUGIN_LIST.n" "$PLUGIN_LIST"
  printf 'enabled foo@elsewhere\nfoo@elsewhere\nenabled bar@elsewhere\nbar@elsewhere\n' >"$HOME/.apm/.fleet-install.journal"
  run "$FI" --ref $SHA --plugins none
  [ "$status" -ne 0 ]
  [[ "$output" == *"NOT ENABLED after the reinstall"*"foo@elsewhere"*"bar@elsewhere"* ]]
  absent "^apm"
  [ -s "$HOME/.apm/.fleet-install.journal" ]
}

@test "enabled: the journal recovery stops the run before apm when an id cannot be enabled, names it and keeps the journal" {
  seed_lock; real_claude $OTHERS
  jq '.enabledPlugins={}' "$HOME/.claude/settings.json" >"$HOME/s.n" && mv "$HOME/s.n" "$HOME/.claude/settings.json"
  mkdir -p "$HOME/.apm"; printf 'enabled foo@elsewhere\nfoo@elsewhere\nenabled bar@elsewhere\nbar@elsewhere\n' >"$HOME/.apm/.fleet-install.journal"
  ENABLE_FAIL=bar@elsewhere run "$FI" --ref $SHA --plugins none
  [ "$status" -ne 0 ]
  [[ "$output" == *"NOT ENABLED after the reinstall"*"bar@elsewhere"* ]]
  [[ "$output" == *"claude plugin enable bar@elsewhere --scope user"* ]]
  absent "^apm"
  grep -qx 'bar@elsewhere' "$HOME/.apm/.fleet-install.journal"
  : >"$CALLS"                                      # once it can be enabled, the next run finishes the job and goes on
  run "$FI" --ref $SHA --plugins none
  [ "$status" -eq 0 ]
  [ "$(enabled_ids)" = "$OTHERS_ON" ]
  [ ! -e "$HOME/.apm/.fleet-install.journal" ]
}

@test "enabled: a disabled line that does not name a plugin id is refused before anything is installed or enabled" {
  seed_lock; real_claude $OTHERS
  mkdir -p "$HOME/.apm"; printf 'disabled not-an-id\nfoo@elsewhere\n' >"$HOME/.apm/.fleet-install.journal"
  run "$FI" --ref $SHA --plugins none
  [ "$status" -ne 0 ]
  [[ "$output" == *"not a plugin id"* ]]
  absent "claude plugin enable"; absent "claude plugin install"; absent "^apm"
  [ -s "$HOME/.apm/.fleet-install.journal" ]
}

@test "enabled: a stop request (TERM) during the enable is deferred: the enable finishes, the journal goes after it, the run exits 143" {
  seed_lock; real_claude $MIGRATED
  ENABLE_SLOW=1 APM_MODE=fail start_group "$FI" --ref $SHA --migrate-native --plugins none
  wait_for "$BATS_TEST_TMPDIR/install.started"                   # the first enable is running: the rollback is under way
  signal_group TERM
  status=0; wait "$pid" || status=$?
  [ "$status" -eq 143 ]
  [ "$(enabled_ids)" = "$ALL_ON" ]                                # every one was enabled, the later ones after the signal
  [ ! -e "$HOME/.apm/.fleet-install.journal" ]                    # and the journal was cleared only then
}

@test "journal: plugins a killed run uninstalled are installed again at the next start, before anything else" {
  seed_installed; mkdir -p "$HOME/.apm"; printf 'enabled cloudflare@cloudflare\ncloudflare@cloudflare\nenabled beads@beads-marketplace\nbeads@beads-marketplace\n' >"$HOME/.apm/.fleet-install.journal"
  echo '[]' >"$PLUGIN_LIST"
  run "$FI" --ref $SHA --plugins none
  [ "$status" -eq 0 ]
  [ "$(plugin_ids)" = "beads@beads-marketplace cloudflare@cloudflare " ]
  [ "$(grep -n 'plugin install cloudflare' "$CALLS" | head -1 | cut -d: -f1)" -lt "$(grep -n '^apm install -g$' "$CALLS" | head -1 | cut -d: -f1)" ]
  [ ! -e "$HOME/.apm/.fleet-install.journal" ]
}

@test "journal: ids that are installed already are a no-op: nothing is installed, the journal is cleared, the run goes on" {
  mkdir -p "$HOME/.apm"; printf 'cloudflare@cloudflare\nbeads@beads-marketplace\n' >"$HOME/.apm/.fleet-install.journal"
  add_native cloudflare@cloudflare user 0; add_native beads@beads-marketplace user 0
  run "$FI" --ref $SHA --plugins none
  [ "$status" -eq 0 ]
  absent "claude plugin install"; absent "claude plugin uninstall"
  [ ! -e "$HOME/.apm/.fleet-install.journal" ]
  grep -q "^apm install -g$" "$CALLS"
}

@test "journal: a plugin that cannot be installed again stops the run before apm, names it and keeps the journal" {
  mkdir -p "$HOME/.apm"; printf 'cloudflare@cloudflare\n' >"$HOME/.apm/.fleet-install.journal"; echo '[]' >"$PLUGIN_LIST"
  INSTALL_NOOP=cloudflare@cloudflare run "$FI" --ref $SHA --migrate-native
  [ "$status" -ne 0 ]
  [[ "$output" == *"cloudflare@cloudflare"*"claude plugin install"* ]]
  absent "^apm"; absent "claude plugin uninstall"
  grep -qx 'cloudflare@cloudflare' "$HOME/.apm/.fleet-install.journal"
}

@test "journal: a line that is not a plugin id is refused, nothing is installed" {
  mkdir -p "$HOME/.apm"; printf -- '--scope=evil\n' >"$HOME/.apm/.fleet-install.journal"
  run "$FI" --ref $SHA --plugins none
  [ "$status" -ne 0 ]
  absent "claude plugin install"; absent "^apm"
  [ -s "$HOME/.apm/.fleet-install.journal" ]
}

# a per-skill link as an earlier skills installer made it: ~/.<harness>/skills/<name> -> ../../.agents/skills/<name>
agents_skill() { mkdir -p "$HOME/.agents/skills/$1"; echo "# deployed" >"$HOME/.agents/skills/$1/SKILL.md"; }
skill_link() { mkdir -p "$HOME/$1"; ln -s "../../.agents/skills/$2" "$HOME/$1/$2"; }

@test "links: a per-skill link to exactly ~/.agents/skills/<name> is moved aside so apm deploys its copy; the agents dir is untouched" {
  seed_lock; agents_skill foo; agents_skill bar; skill_link .claude/skills foo; skill_link .codex/skills foo; skill_link .claude/skills bar
  echo 'own' >"$HOME/.agents/skills/foo/notes.txt"
  APM_DEPLOY=".claude/skills/foo .claude/skills/bar .codex/skills/foo" run "$FI" --ref $SHA --plugins none
  [ "$status" -eq 0 ]
  [[ "$output" == *"3 per-skill link(s)"* ]]
  for l in .claude/skills/foo .claude/skills/bar .codex/skills/foo; do [ -d "$HOME/$l" ] && [ ! -L "$HOME/$l" ]; done   # apm's own copies
  [ "$(cat "$HOME/.agents/skills/foo/notes.txt")" = own ]
  one_apm_call
}

@test "links: the links are gone when apm runs, and the backup holds them as links" {
  seed_lock; agents_skill foo; skill_link .claude/skills foo
  cat >"$STUBS/apm" <<'APM'
#!/usr/bin/env bash
echo "apm $*" >>"$CALLS"
[ -e "$HOME/.claude/skills/foo" ] || [ -L "$HOME/.claude/skills/foo" ] && echo "link-still-there" >>"$CALLS"
b="$(ls -d "$HOME"/.local/state/plugly-toolkit/fleet-install-backup.* | head -1)"
[ -L "$b/tree/.claude/skills/foo" ] && echo "backup-has-link" >>"$CALLS"
echo lock-v2 >"$HOME/.apm/apm.lock.yaml"; exit 0
APM
  APM_MODE=ok run "$FI" --ref $SHA --plugins none
  absent "link-still-there"; grep -q '^backup-has-link$' "$CALLS"
}

@test "links: apm fails after deploying its copy over a link: the link is back, as a link with its text, not a copy of the content" {
  seed_lock; agents_skill foo; skill_link .claude/skills foo; skill_link .codex/skills foo
  APM_MODE=hook-fail APM_DEPLOY=".claude/skills/foo .codex/skills/foo" run "$FI" --ref $SHA --plugins none
  [ "$status" -ne 0 ]
  for d in .claude/skills .codex/skills; do
    [ -L "$HOME/$d/foo" ]
    [ "$(readlink "$HOME/$d/foo")" = "../../.agents/skills/foo" ]
  done
  [ -f "$HOME/.claude/skills/foo/SKILL.md" ]
}

# the skills of our own packages at the fixture's ref: apm must have deployed them where the put-back is to happen
OWN_SKILLS=".claude/skills/spawn .claude/skills/export .claude/skills/illustration"

@test "links: a link whose skill apm does not deploy is put back after a good run, and is no loss; the deployed one stays apm's copy" {
  seed_lock; agents_skill foo; agents_skill mine; skill_link .claude/skills foo; skill_link .claude/skills mine
  APM_DEPLOY="$OWN_SKILLS .claude/skills/foo" APM_LOCK_DEPLOYED=".claude/skills/spawn .claude/skills/export .claude/skills/illustration .claude/skills/foo" run "$FI" --ref $SHA --plugins none
  [ "$status" -eq 0 ]
  [[ "$output" == *"1 link(s) to ~/.agents/skills put back"* ]]
  [ -d "$HOME/.claude/skills/foo" ]
  [ ! -L "$HOME/.claude/skills/foo" ]
  [ -L "$HOME/.claude/skills/mine" ]
  [ "$(readlink "$HOME/.claude/skills/mine")" = "../../.agents/skills/mine" ]
  [[ "$output" != *"LOSS"* ]]
}

@test "links: a link of a skill our own packages ship, which apm then did not deploy, is not put back: it is a loss and the run is undone" {
  seed_lock; agents_skill spawn; skill_link .claude/skills spawn
  APM_DEPLOY=".claude/skills/export .claude/skills/illustration" run "$FI" --ref $SHA --plugins none
  [ "$status" -ne 0 ]
  [[ "$output" == *"skill apm should have deployed"* ]]
  [[ "$output" == *"LOSS"*".claude/skills/spawn"* ]]
  [ -L "$HOME/.claude/skills/spawn" ]                          # undone: the link is back from the backup
}

@test "links: a link in a dir apm does not deploy to (nothing of the lock is under it) is put back and is no loss, whatever else is there" {
  # apm 0.29.0 puts the gemini and codex skills in ~/.agents/skills, so ~/.gemini/skills holds none of the lock's deployments
  seed_lock; agents_skill ego-browser; skill_link .gemini/skills ego-browser
  APM_DEPLOY=".gemini/skills/export" APM_LOCK_DEPLOYED=".agents/skills/ego-browser .agents/skills/export" run "$FI" --ref $SHA --plugins none
  [ "$status" -eq 0 ]
  [[ "$output" != *"LOSS"* ]]
  [[ "$output" == *"1 link(s) to ~/.agents/skills put back"* ]]
  [ -L "$HOME/.gemini/skills/ego-browser" ]
  [ "$(readlink "$HOME/.gemini/skills/ego-browser")" = "../../.agents/skills/ego-browser" ]
  [ -d "$HOME/.gemini/skills/export" ] && [ ! -L "$HOME/.gemini/skills/export" ]   # a name apm did deploy there stays apm's copy
  one_apm_call
}

@test "links: a link in a dir apm does not use, while it deploys the same target to ~/.agents/skills, is put back, and the run commits" {
  seed_lock; agents_skill ego-browser; agents_skill other; skill_link .gemini/skills ego-browser; skill_link .gemini/skills other
  APM_DEPLOY=".claude/skills/spawn" APM_LOCK_DEPLOYED=".agents/skills/spawn .agents/skills/ego-browser" run "$FI" --ref $SHA --plugins none
  [ "$status" -eq 0 ]
  [[ "$output" != *"LOSS"* ]] && [[ "$output" == *"2 link(s) to ~/.agents/skills put back"* ]]
  [ -L "$HOME/.gemini/skills/ego-browser" ] && [ -L "$HOME/.gemini/skills/other" ]
  [ ! -e "$HOME/.apm/.fleet-install.journal" ]
}

@test "links: a skill the user installed, which no package of apm knows, goes back even in a dir apm deploys to" {
  seed_lock; agents_skill mine; skill_link .claude/skills mine
  APM_DEPLOY="$OWN_SKILLS" APM_LOCK_DEPLOYED=".claude/skills/export .agents/skills/export" run "$FI" --ref $SHA --plugins none
  [ "$status" -eq 0 ]
  [[ "$output" != *"LOSS"* ]]
  [ -L "$HOME/.claude/skills/mine" ]
}

@test "links: a link whose name apm's lock lists as deployed to that dir, but is not there, is not put back: a failed deployment is never masked" {
  seed_lock; agents_skill mine; skill_link .claude/skills mine
  APM_DEPLOY="$OWN_SKILLS" APM_LOCK_DEPLOYED=".claude/skills/mine .claude/skills/mine/SKILL.md" run "$FI" --ref $SHA --plugins none
  [ "$status" -ne 0 ]
  [[ "$output" == *"may have meant to deploy ~/.claude/skills/mine"* ]]
  [[ "$output" == *"LOSS"*".claude/skills/mine"* ]]
  [ -L "$HOME/.claude/skills/mine" ]                           # undone: the link is back from the backup
}

@test "links: a package that deployed a skill to other dirs but left it out of a dir apm does deploy to (a failed deployment the lock does not record) is a loss, not a put-back" {
  seed_lock; agents_skill foo; skill_link .claude/skills foo
  # foo is a third-party skill: not one of ours, not a path of this dir in the lock, but the lock has it under ~/.agents/skills and has other skills under ~/.claude/skills
  APM_DEPLOY="$OWN_SKILLS" APM_LOCK_DEPLOYED=".claude/skills/export .agents/skills/foo .agents/skills/export" run "$FI" --ref $SHA --plugins none
  [ "$status" -ne 0 ]
  [[ "$output" == *"LOSS"*".claude/skills/foo"* ]]
  [ -L "$HOME/.claude/skills/foo" ]
}

@test "links: a skill the manifest installs (a path dependency, its folder name), missing from a dir apm deploys to and from the lock, is a loss, not a put-back" {
  seed_lock; agents_skill browser; skill_link .claude/skills browser      # browserbase/skills/skills/browser is in apm.yml
  APM_DEPLOY="$OWN_SKILLS" APM_LOCK_DEPLOYED=".claude/skills/export" run "$FI" --ref $SHA --plugins none
  [ "$status" -ne 0 ]
  [[ "$output" == *"LOSS"*".claude/skills/browser"* ]]
}

@test "links: lock paths written as \$HOME/... or ./... are read as the relative ones" {
  seed_lock; agents_skill mine; skill_link .claude/skills mine
  APM_DEPLOY="$OWN_SKILLS" APM_LOCK_DEPLOYED="$HOME/.claude/skills/mine" run "$FI" --ref $SHA --plugins none
  [ "$status" -ne 0 ]
  [[ "$output" == *"LOSS"*".claude/skills/mine"* ]]
  rm -rf "$HOME" "$SD"; mkdir -p "$HOME"; : >"$CALLS"
  seed_lock; agents_skill mine; skill_link .claude/skills mine
  APM_DEPLOY="$OWN_SKILLS" APM_LOCK_DEPLOYED="./.claude/skills/mine" run "$FI" --ref $SHA --plugins none
  [ "$status" -ne 0 ]
  [[ "$output" == *"LOSS"*".claude/skills/mine"* ]]
}

@test "links: a dir that got none of its deployments, with nothing else of its target in the lock, keeps the loss: the intended paths are not known offline" {
  seed_lock; agents_skill mine; skill_link .claude/skills mine
  # every deployment to ~/.claude/skills failed and the lock does not record the attempts; the claude target has no other skills dir
  APM_DEPLOY="" APM_LOCK_DEPLOYED=".agents/skills/spawn" run "$FI" --ref $SHA --plugins none
  [ "$status" -ne 0 ]
  [[ "$output" == *"LOSS"*".claude/skills/mine"* ]]
  [ -L "$HOME/.claude/skills/mine" ]
}

# lock_case <extra lock lines> <paths the packages deployed>: a lock with those lines. Its other evidence says the link would go back
# (~/.agents/skills holds the same target's skills), so only the malformed field can be what refuses it.
lock_case() {
  rm -rf "$HOME" "$SD"; mkdir -p "$HOME"; : >"$CALLS"
  seed_lock; agents_skill mine; skill_link .gemini/skills mine
  APM_LOCK_DEPLOYED="$2" APM_LOCK_EXTRA="$1" run "$FI" --ref $SHA --plugins none
  [ "$status" -ne 0 ] || { echo "run went through with: $1" >&2; return 1; }
  [[ "$output" == *"the lock cannot be read"* ]] && [[ "$output" == *"LOSS"*".gemini/skills/mine"* ]] || { echo "no refusal for: $1" >&2; return 1; }
}

@test "links: a lock with deployed_files or local_deployed_files present as null or false is malformed, not empty: no link is put back" {
  LOCAL=$'local_deployed_files:\n- .agents/skills/mine'
  lock_case $'  deployed_files: null\n'"$LOCAL" ""
  lock_case $'  deployed_files: false\n'"$LOCAL" ""
  lock_case 'local_deployed_files: null' ".agents/skills/mine"
  lock_case 'local_deployed_files: false' ".agents/skills/mine"
  lock_case 'local_deployed_files: not-a-list' ".agents/skills/mine"
}

@test "links: an absent deployed_files or local_deployed_files is empty, and a present empty list is too" {
  seed_lock; agents_skill ego; skill_link .gemini/skills ego
  APM_LOCK_DEPLOYED=".agents/skills/ego" APM_LOCK_EXTRA='local_deployed_files: []' run "$FI" --ref $SHA --plugins none
  [ "$status" -eq 0 ]
  [ -L "$HOME/.gemini/skills/ego" ]
}

@test "links: a lock whose deployed_files is not a list (valid YAML) is not evidence of no deployment: no link is put back" {
  seed_lock; agents_skill mine; skill_link .gemini/skills mine
  APM_LOCK_SCALAR=1 run "$FI" --ref $SHA --plugins none
  [ "$status" -ne 0 ]
  [[ "$output" == *"the lock cannot be read"* ]] && [[ "$output" == *"LOSS"*".gemini/skills/mine"* ]]
}

@test "links: a lock that cannot be read puts no link back: it cannot be shown that apm did not deploy the name" {
  seed_lock; agents_skill mine; skill_link .gemini/skills mine
  APM_LOCK_BAD=1 run "$FI" --ref $SHA --plugins none
  [ "$status" -ne 0 ]
  [[ "$output" == *"the lock cannot be read"* ]] && [[ "$output" == *"LOSS"*".gemini/skills/mine"* ]]
}

@test "links: a link that changed between the scan and the move (now another target) is not removed, and the run is undone" {
  seed_lock; agents_skill foo; skill_link .claude/skills foo; mkdir -p "$HOME/elsewhere/mine"
  cat >"$STUBS/git" <<GIT
#!/usr/bin/env bash
# the first listing of the toolkit's own skills comes after the scan and before the move
case "\$*" in *"-- skills/"*) [ -e "$BATS_TEST_TMPDIR/swapped" ] || { : >"$BATS_TEST_TMPDIR/swapped"; ln -sfn "$HOME/elsewhere/mine" "$HOME/.claude/skills/foo"; } ;; esac
exec $(command -v git) "\$@"
GIT
  chmod +x "$STUBS/git"
  run "$FI" --ref $SHA --plugins none
  [ "$status" -ne 0 ]
  [ -e "$BATS_TEST_TMPDIR/swapped" ]
  [[ "$output" == *"changed since it was scanned"* ]]
  [ "$(readlink "$HOME/.claude/skills/foo")" = "$HOME/elsewhere/mine" ]
  absent "^apm"
}

@test "links: a name with a tab or a newline in a deploy dir, or a link text with one, refuses the run before anything changes" {
  seed_lock; mkdir -p "$HOME/.claude/skills/$(printf 'a\tb')"; echo "# x" >"$HOME/.claude/skills/$(printf 'a\tb')/SKILL.md"
  run "$FI" --ref $SHA --plugins none
  [ "$status" -ne 0 ]; [[ "$output" == *"a name with a tab or a newline"* ]]
  rm -rf "$HOME/.claude/skills"; mkdir -p "$HOME/.claude/skills"; ln -s "$(printf 'x\ny')" "$HOME/.claude/skills/l"
  run "$FI" --ref $SHA --plugins none
  [ "$status" -ne 0 ]; [[ "$output" == *"a tab or a newline in its target"* ]]
  absent "^apm"; [ ! -e "$HOME/.apm/.fleet-install.journal" ]; [ -z "$(ls "$SD" 2>/dev/null | grep fleet-install-backup)" ]
}

@test "links: any other symlink in a deploy dir refuses the run before apm, naming it, and changes nothing" {
  seed_lock; agents_skill foo; mkdir -p "$HOME/elsewhere/mine" "$HOME/.claude/skills"
  ln -s "$HOME/elsewhere/mine" "$HOME/.claude/skills/mine"                 # a real dir somewhere else
  ln -s ../../.agents/skills/foo "$HOME/.claude/skills/other-name"          # exactly-the-agents-dir, but another name
  ln -s /nonexistent-target "$HOME/.claude/skills/dangling"
  skill_link .claude/skills foo
  run "$FI" --ref $SHA --plugins none
  [ "$status" -ne 0 ]
  for n in mine other-name dangling; do [[ "$output" == *".claude/skills/$n ->"* ]]; done
  [[ "$output" == *"3 other symlink(s)"* ]]
  absent "^apm"
  [ -L "$HOME/.claude/skills/foo" ]
  [ -L "$HOME/.claude/skills/mine" ]    # nothing was moved
  lock_old
  [ -z "$(ls "$SD" 2>/dev/null | grep fleet-install-backup)" ]
  [ ! -e "$HOME/.apm/.fleet-install.journal" ]
}

@test "links: a link to an agents-dir entry that is itself a symlink, or a link inside ~/.agents/skills, is not exactly the agents dir: refused" {
  seed_lock; mkdir -p "$HOME/repo/foo" "$HOME/.agents/skills"; echo "# s" >"$HOME/repo/foo/SKILL.md"
  ln -s "$HOME/repo/foo" "$HOME/.agents/skills/foo"                         # .agents/skills/foo -> a repo
  skill_link .claude/skills foo
  run "$FI" --ref $SHA --plugins none
  [ "$status" -ne 0 ]
  [[ "$output" == *".claude/skills/foo ->"* ]]
  [[ "$output" == *".agents/skills/foo ->"* ]]
  absent "^apm"
}

@test "links: a --dry-run lists both kinds with their counts and changes nothing" {
  seed_lock; agents_skill foo; agents_skill bar; skill_link .claude/skills foo; skill_link .claude/skills bar
  mkdir -p "$HOME/elsewhere/mine"; ln -s "$HOME/elsewhere/mine" "$HOME/.claude/skills/mine"
  run "$FI" --ref $SHA --dry-run --plugins none
  [ "$status" -eq 0 ]
  [[ "$output" == *"2 per-skill link(s)"*"would be moved into the backup"* ]]
  [[ "$output" == *"~/.claude/skills/foo -> ../../.agents/skills/foo"* ]]
  [[ "$output" == *"1 other symlink(s)"* ]]
  [[ "$output" == *"~/.claude/skills/mine -> $HOME/elsewhere/mine"* ]]
  [[ "$output" == *"a real run would stop here"* ]]
  [ -L "$HOME/.claude/skills/foo" ]
  [ -L "$HOME/.claude/skills/bar" ]
  absent "^apm"; [ ! -e "$SD" ]
}

@test "links: a --dry-run with only per-skill links lists them and does not claim to stop" {
  seed_lock; agents_skill foo; skill_link .claude/skills foo
  run "$FI" --ref $SHA --dry-run --plugins none
  [ "$status" -eq 0 ]
  [[ "$output" == *"1 per-skill link(s)"* ]]
  [[ "$output" != *"other symlink"* ]]
  [[ "$output" != *"a real run would stop here"* ]]
}

# the same, into ~/.claude/skills: ~/.<harness>/skills/<name> -> ~/.claude/skills/<name>, relative or as the third argument
claude_skill() { mkdir -p "$HOME/.claude/skills/$1"; echo "# claude's own" >"$HOME/.claude/skills/$1/SKILL.md"; }
claude_link() { mkdir -p "$HOME/$1"; ln -s "${3:-../../.claude/skills/$2}" "$HOME/$1/$2"; }

@test "claude links: a link to exactly ~/.claude/skills/<name>, relative or absolute, is moved aside, so apm deploys its copy; ~/.claude/skills is untouched" {
  seed_lock; claude_skill foo; claude_skill bar
  claude_link .codex/skills foo; claude_link .gemini/skills foo "$HOME/.claude/skills/foo"; claude_link .config/opencode/skills bar "$HOME/.claude/skills/bar"
  echo 'own' >"$HOME/.claude/skills/foo/notes.txt"
  cat >"$STUBS/apm" <<'APM'
#!/usr/bin/env bash
echo "apm $*" >>"$CALLS"
b="$(ls -d "$HOME"/.local/state/plugly-toolkit/fleet-install-backup.* | head -1)"
for p in .codex/skills/foo .gemini/skills/foo .config/opencode/skills/bar; do
  { [ -e "$HOME/$p" ] || [ -L "$HOME/$p" ]; } && echo "link-still-there $p" >>"$CALLS"
  [ -L "$b/tree/$p" ] && echo "backup-has-link $p" >>"$CALLS"
  mkdir -p "$HOME/$p"; echo "# deployed" >"$HOME/$p/SKILL.md"
done
mkdir -p "$HOME/.claude/skills/security-audit"; printf 'validate-findings.cjs\nvalidate-coverage-ledger.cjs\n' >"$HOME/.claude/skills/security-audit/SKILL.md"; : >"$HOME/.claude/skills/security-audit/validate-findings.cjs"   # the pinned skill, which the script now requires
echo lock-v2 >"$HOME/.apm/apm.lock.yaml"; exit 0
APM
  run "$FI" --ref $SHA --plugins none
  [ "$status" -eq 0 ]
  [[ "$output" == *"3 per-skill link(s)"* ]]
  absent "link-still-there"; [ "$(grep -c '^backup-has-link ' "$CALLS")" -eq 3 ]
  for l in .codex/skills/foo .gemini/skills/foo .config/opencode/skills/bar; do [ -d "$HOME/$l" ] && [ ! -L "$HOME/$l" ]; done   # apm's own copies
  [ "$(cat "$HOME/.claude/skills/foo/notes.txt")" = own ]
  [ -f "$HOME/.claude/skills/bar/SKILL.md" ]
  one_apm_call
}

@test "claude links: a link whose skill apm does not deploy is put back as it was, and is no loss; a deployed one stays apm's copy" {
  seed_lock; claude_skill mine; claude_skill export
  claude_link .codex/skills mine; claude_link .gemini/skills mine "$HOME/.claude/skills/mine"; claude_link .codex/skills export
  # the lock has deployments under ~/.agents/skills only: apm does not use ~/.codex/skills or ~/.gemini/skills here
  APM_DEPLOY=".codex/skills/export" APM_LOCK_DEPLOYED=".agents/skills/export" run "$FI" --ref $SHA --plugins none
  [ "$status" -eq 0 ]
  [[ "$output" != *"LOSS"* ]]
  [[ "$output" == *"2 link(s) to ~/.claude/skills put back"* ]]
  [ "$(readlink "$HOME/.codex/skills/mine")" = "../../.claude/skills/mine" ]
  [ "$(readlink "$HOME/.gemini/skills/mine")" = "$HOME/.claude/skills/mine" ]
  [ -d "$HOME/.codex/skills/export" ] && [ ! -L "$HOME/.codex/skills/export" ]
  [ -f "$HOME/.claude/skills/mine/SKILL.md" ]
  one_apm_call
}

@test "claude links: a link of a skill our own packages ship, which apm then did not deploy, is not put back: a loss, and the run is undone" {
  seed_lock; claude_skill spawn; claude_link .codex/skills spawn
  APM_DEPLOY=".claude/skills/export .claude/skills/illustration" run "$FI" --ref $SHA --plugins none
  [ "$status" -ne 0 ]
  [[ "$output" == *"skill apm should have deployed"* ]]
  [ "$(readlink "$HOME/.codex/skills/spawn")" = "../../.claude/skills/spawn" ]   # the rollback gave it back
}

@test "claude links: a failed apm run puts every moved link back, as a link with its text" {
  seed_lock; claude_skill foo; claude_link .codex/skills foo; claude_link .gemini/skills foo "$HOME/.claude/skills/foo"
  APM_MODE=hook-fail APM_DEPLOY=".codex/skills/foo .gemini/skills/foo" run "$FI" --ref $SHA --plugins none
  [ "$status" -ne 0 ]
  [ "$(readlink "$HOME/.codex/skills/foo")" = "../../.claude/skills/foo" ]
  [ "$(readlink "$HOME/.gemini/skills/foo")" = "$HOME/.claude/skills/foo" ]
  [ -f "$HOME/.claude/skills/foo/SKILL.md" ]
  [ ! -e "$HOME/.apm/.fleet-install.journal" ]
}

@test "claude links: a link through another moved link (codex -> claude -> agents) does not fail the run half way" {
  seed_lock; agents_skill foo; skill_link .claude/skills foo; claude_link .codex/skills foo
  APM_DEPLOY=".claude/skills/foo .codex/skills/foo" run "$FI" --ref $SHA --plugins none
  [ "$status" -eq 0 ]
  [[ "$output" == *"2 per-skill link(s)"* ]]
  for l in .claude/skills/foo .codex/skills/foo; do [ -d "$HOME/$l" ] && [ ! -L "$HOME/$l" ]; done
  one_apm_call
}

@test "claude links: a link that is not exactly ~/.claude/skills/<same name> still refuses the run before apm, and nothing is moved" {
  seed_lock; claude_skill foo; claude_skill real; mkdir -p "$HOME/elsewhere/foo" "$HOME/.agents/skills"
  echo "# s" >"$HOME/elsewhere/foo/SKILL.md"
  claude_link .codex/skills foo                                        # exactly: moved
  ln -s ../../.claude/skills/foo "$HOME/.codex/skills/other-name"      # a claude dir, but another name
  ln -s ../../.claude/skills/gone "$HOME/.codex/skills/gone"           # dangling
  mkdir -p "$HOME/.gemini/skills"; ln -s "$HOME/elsewhere/foo" "$HOME/.gemini/skills/foo"   # not under ~/.claude/skills
  ln -s ../../.claude/skills/foo "$HOME/.agents/skills/foo"            # inside ~/.agents/skills: the other target dir
  ln -s ../../elsewhere/foo "$HOME/.claude/skills/via"                 # inside ~/.claude/skills
  run "$FI" --ref $SHA --plugins none
  [ "$status" -ne 0 ]
  for l in .codex/skills/other-name .codex/skills/gone .gemini/skills/foo .agents/skills/foo .claude/skills/via; do [[ "$output" == *"$l ->"* ]]; done
  [[ "$output" == *"5 other symlink(s)"* ]]
  [[ "$output" == *"1 per-skill link(s)"* ]]
  absent "^apm"
  [ -L "$HOME/.codex/skills/foo" ]    # nothing was moved
  [ -z "$(ls "$SD" 2>/dev/null | grep fleet-install-backup)" ]
  [ ! -e "$HOME/.apm/.fleet-install.journal" ]
}

@test "claude links: a link to a ~/.claude/skills entry that is itself a link is not exactly it: refused" {
  seed_lock; mkdir -p "$HOME/repo/foo" "$HOME/.claude/skills"; echo "# s" >"$HOME/repo/foo/SKILL.md"
  ln -s "$HOME/repo/foo" "$HOME/.claude/skills/foo"
  claude_link .codex/skills foo
  run "$FI" --ref $SHA --plugins none
  [ "$status" -ne 0 ]
  [[ "$output" == *".codex/skills/foo ->"* ]] && [[ "$output" == *".claude/skills/foo ->"* ]]
  absent "^apm"
}

@test "claude links: ~/.claude/skills behind a symlink is not a root a link can resolve to exactly: refused, nothing moved" {
  sed -i 's/^targets: \[claude, /targets: [/' "$FIX/apm/apm.yml"; NOCLAUDE="$(commit_fix "no claude target")"
  seed_lock; mkdir -p "$HOME/real-claude/foo" "$HOME/.claude"; echo "# s" >"$HOME/real-claude/foo/SKILL.md"
  ln -s "$HOME/real-claude" "$HOME/.claude/skills"
  claude_link .codex/skills foo "$HOME/.claude/skills/foo"
  run "$FI" --ref $NOCLAUDE --plugins none
  [ "$status" -ne 0 ]
  [[ "$output" == *"1 other symlink(s)"* ]] && [[ "$output" == *".codex/skills/foo ->"* ]]
  absent "^apm"
  [ -L "$HOME/.codex/skills/foo" ]
  [ -z "$(ls "$SD" 2>/dev/null | grep fleet-install-backup)" ]
}

@test "claude links: a link that changed after the check pass, just before its own removal, is not removed, and the run is undone" {
  seed_lock; claude_skill foo; claude_skill bar; claude_link .codex/skills foo; claude_link .codex/skills bar; mkdir -p "$HOME/elsewhere/mine"
  cat >"$STUBS/rm" <<RM
#!/usr/bin/env bash
# removing the first link (bar sorts before foo) is the moment the second one is swapped for another target
case "\$*" in *"$HOME/.codex/skills/bar") [ -e "$BATS_TEST_TMPDIR/swapped" ] || { : >"$BATS_TEST_TMPDIR/swapped"; ln -sfn "$HOME/elsewhere/mine" "$HOME/.codex/skills/foo"; } ;; esac
exec $(command -v rm) "\$@"
RM
  chmod +x "$STUBS/rm"
  run "$FI" --ref $SHA --plugins none
  [ "$status" -ne 0 ]
  [ -e "$BATS_TEST_TMPDIR/swapped" ]
  [[ "$output" == *"changed just before it was moved"* ]]
  absent "^apm"
  [ "$(readlink "$HOME/.codex/skills/bar")" = "../../.claude/skills/bar" ]   # the rollback gave the removed one back
}

@test "claude links: a link of an own-package skill goes back in a dir apm does not deploy to; the same name in a dir it does deploy to is a loss" {
  seed_lock; claude_skill spawn; claude_link .gemini/skills spawn
  # the lock has the target's deployments under ~/.agents/skills only: apm does not use ~/.gemini/skills
  APM_DEPLOY="$OWN_SKILLS" APM_LOCK_DEPLOYED=".claude/skills/spawn .agents/skills/spawn .claude/skills/export" run "$FI" --ref $SHA --plugins none
  [ "$status" -eq 0 ]
  [[ "$output" != *"LOSS"* ]]
  [ "$(readlink "$HOME/.gemini/skills/spawn")" = "../../.claude/skills/spawn" ]
  seed_lock; claude_link .codex/skills spawn
  APM_DEPLOY="$OWN_SKILLS .codex/skills/export" APM_LOCK_DEPLOYED=".codex/skills/export .agents/skills/export" run "$FI" --ref $SHA --plugins none
  [ "$status" -ne 0 ]
  [[ "$output" == *"skill apm should have deployed"* ]]
}

# a put-back that goes wrong: ln is the real one, except once, after the slot was checked: the argument runs first (takes the slot, or makes the link elsewhere)
ln_stub() {
  cat >"$STUBS/ln" <<LN
#!/usr/bin/env bash
if [ "\$1" = -s ] && [ "\$4" = "$HOME/.codex/skills/mine" ] && [ ! -e "$BATS_TEST_TMPDIR/ln-once" ]; then
  : >"$BATS_TEST_TMPDIR/ln-once"
  $1
fi
exec $(command -v ln) "\$@"
LN
  chmod +x "$STUBS/ln"
}

@test "claude links: a put-back whose slot is taken at the last moment fails, and the run is undone" {
  seed_lock; claude_skill mine; claude_skill export; claude_link .codex/skills mine
  ln_stub 'mkdir -p "$4"'
  APM_DEPLOY=".codex/skills/export" APM_LOCK_DEPLOYED=".agents/skills/export" run "$FI" --ref $SHA --plugins none
  [ "$status" -ne 0 ]
  [ -e "$BATS_TEST_TMPDIR/ln-once" ]
  [[ "$output" == *"could not put the link"*".codex/skills/mine back"* ]]
  [ "$(readlink "$HOME/.codex/skills/mine")" = "../../.claude/skills/mine" ]
}

@test "claude links: a put-back link that does not read back as the backup's text fails, and the run is undone" {
  seed_lock; claude_skill mine; claude_skill export; claude_link .codex/skills mine
  ln_stub 'exec $(command -v ln) -s -- /nonexistent-elsewhere "$4"'
  APM_DEPLOY=".codex/skills/export" APM_LOCK_DEPLOYED=".agents/skills/export" run "$FI" --ref $SHA --plugins none
  [ "$status" -ne 0 ]
  [ -e "$BATS_TEST_TMPDIR/ln-once" ]
  [[ "$output" == *"could not put the link"*".codex/skills/mine back"* ]]
  [ "$(readlink "$HOME/.codex/skills/mine")" = "../../.claude/skills/mine" ]
}

@test "claude links: a --dry-run lists them in the section of the ~/.agents/skills links, with the same wording" {
  seed_lock; agents_skill foo; claude_skill bar; skill_link .claude/skills foo; claude_link .codex/skills bar; claude_link .gemini/skills bar "$HOME/.claude/skills/bar"
  run "$FI" --ref $SHA --dry-run --plugins none
  [ "$status" -eq 0 ]
  [[ "$output" == *"3 per-skill link(s)"*"would be moved into the backup"* ]]
  [[ "$output" == *"~/.claude/skills/foo -> ../../.agents/skills/foo"* ]]
  [[ "$output" == *"~/.codex/skills/bar -> ../../.claude/skills/bar"* ]]
  [[ "$output" == *"~/.gemini/skills/bar -> $HOME/.claude/skills/bar"* ]]
  [[ "$output" != *"other symlink"* ]] && [[ "$output" != *"a real run would stop here"* ]]
  [ -L "$HOME/.codex/skills/bar" ]
  absent "^apm"; [ ! -e "$SD" ]
}

@test "links: a --dry-run says what a journal left by a killed run would trigger" {
  mkdir -p "$HOME/.apm"; echo "cloudflare@cloudflare" >"$HOME/.apm/.fleet-install.journal"
  run "$FI" --ref $SHA --dry-run --plugins none
  [ "$status" -eq 0 ]
  [[ "$output" == *"first finish what the journal"* ]]
  [ -s "$HOME/.apm/.fleet-install.journal" ]
}

# --- what apm added is removed, the order of the rollback, the journal checked before it is acted on, a live apm ---------

@test "restore: what apm added to a deploy dir, and a deploy dir that did not exist, are removed again" {
  seed_configs; seed_lock; deployed .claude/skills/spawn/SKILL.md
  APM_MODE=hook-fail APM_TOUCH=".claude/hooks/new.sh .copilot/hooks/pkg-hooks.json" APM_DEPLOY=".claude/skills/newskill .gemini/skills/x" run "$FI" --ref $SHA --plugins none
  [ "$status" -ne 0 ]
  [ ! -e "$HOME/.claude/hooks/new.sh" ]
  [ ! -e "$HOME/.copilot/hooks/pkg-hooks.json" ]   # entries of dirs that existed
  [ ! -e "$HOME/.claude/skills/newskill" ]
  [ -f "$HOME/.claude/skills/spawn/SKILL.md" ]
  [ ! -e "$HOME/.gemini/skills" ]                                                          # a dir that did not exist
  [ -f "$HOME/.claude/hooks/pkg/run.sh" ]
  [ -f "$HOME/.copilot/hooks/mine.json" ]        # what was there stays
}

@test "restore: a killed run's backup is mirrored too: what apm added to a deploy dir is gone after the recovery" {
  seed_lock; deployed .claude/skills/spawn/SKILL.md
  APM_MODE=hook-hang APM_DEPLOY=".claude/skills/newskill" "$FI" --ref $SHA --plugins none >"$BATS_TEST_TMPDIR/out" 2>&1 &
  pid=$!; wait_for "$APM_PID"
  kill -KILL "$pid"; kill -KILL "$(cat "$APM_PID")"; wait "$pid" 2>/dev/null || true
  [ -d "$HOME/.claude/skills/newskill" ]
  run "$FI" --ref $SHA --plugins none
  [ "$status" -eq 0 ]
  [ ! -e "$HOME/.claude/skills/newskill" ]
  [ -f "$HOME/.claude/skills/spawn/SKILL.md" ]
}

@test "order: Claude's plugin record is back before the natives are reinstalled, and a listed plugin whose install dir is gone is reinstalled" {
  seed_installed; seed_lock
  add_native cloudflare@cloudflare user 0; add_native beads@beads-marketplace user 0
  APM_MODE=fail run "$FI" --ref $SHA --migrate-native
  [ "$status" -ne 0 ]
  grep -q 'record-at-install cloudflare@cloudflare {"plugins":{"keep":"me"}}' "$CALLS"      # the saved record, not the one the uninstall left
  # the listing says installed, the directory is gone: not installed
  : >"$CALLS"; rm -f "$HOME/.apm/.fleet-install.journal"; printf 'enabled beads@beads-marketplace\nbeads@beads-marketplace\n' >"$HOME/.apm/.fleet-install.journal"
  rm -rf "$BATS_TEST_TMPDIR/installed/beads@beads-marketplace"
  run "$FI" --ref $SHA --plugins none
  [ "$status" -eq 0 ]
  grep -q '^claude plugin install beads@beads-marketplace --scope user' "$CALLS"
}

@test "journal: a bad line anywhere in the journal refuses before the backup is restored or anything is installed" {
  mkdir -p "$HOME/.apm"; killed_run 1
  printf 'cloudflare@cloudflare\n--scope=evil\n' >>"$HOME/.apm/.fleet-install.journal"
  run "$FI" --ref $SHA --plugins none
  [ "$status" -ne 0 ]
  [ "$(cat "$HOME/.apm/apm.yml")" = "name: half-written" ]            # nothing was restored
  [ -d "$SD/fleet-install-backup.abc123" ]
  absent "claude plugin install"; absent "^apm"
}

@test "journal: a backup missing a part the restore needs refuses before anything is touched" {
  mkdir -p "$HOME/.apm"; killed_run 1; rm "$SD/fleet-install-backup.abc123/apm.lock.yaml"
  printf 'enabled cloudflare@cloudflare\ncloudflare@cloudflare\n' >>"$HOME/.apm/.fleet-install.journal"; echo '[]' >"$PLUGIN_LIST"
  run "$FI" --ref $SHA --plugins none
  [ "$status" -ne 0 ]
  [[ "$output" == *"incomplete or malformed"* ]]
  [ "$(cat "$HOME/.apm/apm.yml")" = "name: half-written" ]
  absent "claude plugin install"
}

@test "journal: the backup is still there while the plugins are reinstalled, and gone once everything worked" {
  mkdir -p "$HOME/.apm"; killed_run 1; printf 'enabled cloudflare@cloudflare\ncloudflare@cloudflare\n' >>"$HOME/.apm/.fleet-install.journal"; echo '[]' >"$PLUGIN_LIST"
  run "$FI" --ref $SHA --plugins none
  [ "$status" -eq 0 ]
  grep -q '^backup-present-at-install cloudflare@cloudflare' "$CALLS"
  [ ! -d "$SD/fleet-install-backup.abc123" ]
}

@test "journal: recovery restored the content but a plugin is not back: the backup is dropped, the plugin id stays, the run stops" {
  mkdir -p "$HOME/.apm"; killed_run 1; printf 'enabled cloudflare@cloudflare\ncloudflare@cloudflare\n' >>"$HOME/.apm/.fleet-install.journal"; echo '[]' >"$PLUGIN_LIST"
  INSTALL_FAIL=cloudflare@cloudflare run "$FI" --ref $SHA --plugins none
  [ "$status" -ne 0 ]
  [ "$(cat "$HOME/.claude/skills/spawn/SKILL.md")" = "orig skill" ]
  [ ! -d "$SD/fleet-install-backup.abc123" ]
  [ "$(cat "$HOME/.apm/.fleet-install.journal")" = "$(printf 'enabled cloudflare@cloudflare\ncloudflare@cloudflare')" ]   # the id, with its state line
  absent "^apm"
}

@test "natives: a reinstall that hangs is stopped after the timeout, named, and keeps the journal" {
  seed_installed; seed_lock; add_native cloudflare@cloudflare user 0
  t0=$SECONDS
  FLEET_INSTALL_TIMEOUT=2 INSTALL_HANG=cloudflare@cloudflare APM_MODE=fail run "$FI" --ref $SHA --migrate-native
  [ "$status" -ne 0 ]
  [ $((SECONDS - t0)) -lt 60 ]                                  # not the 600 s the stub would sleep
  grep -q '^hang-started cloudflare@cloudflare' "$CALLS"
  [[ "$output" == *"could not reinstall cloudflare@cloudflare"* ]]
  [[ "$output" == *"ROLLBACK INCOMPLETE"* ]]
  grep -qx 'cloudflare@cloudflare' "$HOME/.apm/.fleet-install.journal"
}

# a live process the journal can name: sleeps in its own process group; $live is its pid, $liveg its group
start_live() { command -v setsid >/dev/null || skip "setsid is not available"; setsid sleep 60 & live=$!; liveg=$live; sleep 0.2; livestart="$(ps -o lstart= -p "$live")"; }
stop_live() { kill "$live" 2>/dev/null || true; }

@test "writer: the apm record is in the journal while apm runs and gone after" {
  seed_lock
  run "$FI" --ref $SHA --plugins none
  [ "$status" -eq 0 ]
  grep -q '^apm-record-present$' "$CALLS"
  [ ! -e "$HOME/.apm/.fleet-install.journal" ]
}

@test "writer: a live apm named in the journal stops the recovery before anything is touched; once it is gone the recovery goes on" {
  mkdir -p "$HOME/.apm"; killed_run 1; start_live
  printf 'apm pid=%s pgid=%s start=%s\n' "$live" "$liveg" "$livestart" >>"$HOME/.apm/.fleet-install.journal"
  run "$FI" --ref $SHA --plugins none
  stop_live
  [ "$status" -ne 0 ]
  [[ "$output" == *"apm of a previous run is still running"* ]]
  [ "$(cat "$HOME/.apm/apm.yml")" = "name: half-written" ]
  [ -d "$SD/fleet-install-backup.abc123" ]
  absent "^apm"
  sleep 0.3; wait "$live" 2>/dev/null || true
  run "$FI" --ref $SHA --plugins none
  [ "$status" -eq 0 ]
  [ "$(cat "$HOME/.claude/skills/spawn/SKILL.md")" = "orig skill" ]
}

@test "writer: a dead apm pid whose process group still has a member also stops the recovery; a recycled pid does not" {
  mkdir -p "$HOME/.apm"; killed_run 1; start_live
  printf 'apm pid=999999 pgid=%s start=Mon Jan  1 00:00:00 2001\n' "$liveg" >>"$HOME/.apm/.fleet-install.journal"
  run "$FI" --ref $SHA --plugins none
  [ "$status" -ne 0 ]
  [[ "$output" == *"still running"* ]]
  # same pid as a live process, but another start time and a group nobody is in: a recycled pid
  grep -v '^apm ' "$HOME/.apm/.fleet-install.journal" >"$HOME/.apm/j" && mv "$HOME/.apm/j" "$HOME/.apm/.fleet-install.journal"
  printf 'apm pid=%s pgid=999998 start=Mon Jan  1 00:00:00 2001\n' "$live" >>"$HOME/.apm/.fleet-install.journal"
  run "$FI" --ref $SHA --plugins none
  stop_live
  [ "$status" -eq 0 ]
}

# --- round 2: the commit, a malformed backup, the plugin record, ~/.claude.json, an older backup format, shielded restore steps ------

@test "commit: a journal that cannot be removed means the run is not committed: it is undone, not left to be undone by the next run" {
  seed_configs; seed_lock
  cat >"$STUBS/rm" <<RM
#!/usr/bin/env bash
for a in "\$@"; do case "\$a" in */.fleet-install.journal) [ -e "$BATS_TEST_TMPDIR/rm-failed" ] || { : >"$BATS_TEST_TMPDIR/rm-failed"; exit 1; } ;; esac; done
exec $(command -v rm) "\$@"
RM
  chmod +x "$STUBS/rm"
  APM_MODE=merge-ok run "$FI" --ref $SHA --plugins none
  [ "$status" -ne 0 ]
  [ -e "$BATS_TEST_TMPDIR/rm-failed" ]
  [[ "$output" == *"cannot remove the journal"* ]]
  ! grep -q apm-hook "$HOME/.claude/settings.json"        # undone
  [ ! -e "$HOME/.apm/.fleet-install.journal" ]
}

@test "recover: a backup with its tree gone, a malformed meta or a config copy missing is refused before anything is restored or deleted" {
  for broken in tree lock cfg; do
    rm -rf "$SD" "$HOME/.apm" "$HOME/.claude"; mkdir -p "$HOME/.apm"; : >"$CALLS"; killed_run 1; b="$SD/fleet-install-backup.abc123"
    case "$broken" in
      tree) echo "present .claude/skills" >"$b/dirs"; : >"$b/cfgs"; rm -rf "$b/tree" ;;
      lock) printf 'lock=x\nmanifest=1\n' >"$b/meta" ;;
      cfg)  echo "present .claude/skills" >"$b/dirs"; echo "json present .claude/settings.json hooks" >"$b/cfgs" ;;
    esac
    run "$FI" --ref $SHA --plugins none
    [ "$status" -ne 0 ]
    [[ "$output" == *"incomplete or malformed"* ]]
    [ "$(cat "$HOME/.apm/apm.yml")" = "name: half-written" ]
    [ "$(cat "$HOME/.apm/apm.lock.yaml")" = garbage ]               # the live lock is not deleted or replaced
    [ -d "$b" ]
    [ -s "$HOME/.apm/.fleet-install.journal" ]
    absent "^apm"
  done
}

@test "recover: Claude's plugin record is restored from the journal after a killed run, before the plugins are reinstalled" {
  seed_installed; seed_lock; add_native cloudflare@cloudflare user 0
  APM_MODE=hang "$FI" --ref $SHA --migrate-native >"$BATS_TEST_TMPDIR/out" 2>&1 &
  pid=$!; wait_for "$APM_PID"
  grep -q '^record ' "$HOME/.apm/.fleet-install.journal"
  kill -KILL "$pid"; kill -KILL "$(cat "$APM_PID")"; wait "$pid" 2>/dev/null || true
  [ "$(tr -d '\n ' <"$HOME/.claude/plugins/installed_plugins.json")" = '{"plugins":{}}' ]     # what the uninstall left
  : >"$CALLS"
  run "$FI" --ref $SHA --plugins none
  [ "$status" -eq 0 ]
  grep -q 'record-at-install cloudflare@cloudflare {"plugins":{"keep":"me"}}' "$CALLS"
  [ "$(tr -d '\n ' <"$HOME/.claude/plugins/installed_plugins.json")" = '{"plugins":{"keep":"me"}}' ]
  [ ! -e "$HOME/.apm/.fleet-install.journal" ]
}

@test "recover: a journal that names a plugin record copy which is not ours or is gone is refused before anything is touched" {
  mkdir -p "$HOME/.apm"; killed_run 1
  echo "record $HOME/elsewhere/installed_plugins.json" >>"$HOME/.apm/.fleet-install.journal"
  run "$FI" --ref $SHA --plugins none
  [ "$status" -ne 0 ]; [[ "$output" == *"not ours"* ]]
  grep -v '^record ' "$HOME/.apm/.fleet-install.journal" >"$HOME/.apm/j" && mv "$HOME/.apm/j" "$HOME/.apm/.fleet-install.journal"
  echo "record $HOME/.claude/plugins/installed_plugins.json.bak-gone" >>"$HOME/.apm/.fleet-install.journal"
  run "$FI" --ref $SHA --plugins none
  [ "$status" -ne 0 ]; [[ "$output" == *"is gone"* ]]
  [ "$(cat "$HOME/.apm/apm.yml")" = "name: half-written" ]
}

@test "rollback: the plugin record cannot be put back: the content backup and its journal line stay, the rollback is incomplete" {
  seed_installed; seed_lock; add_native cloudflare@cloudflare user 0
  APM_MODE=hook-fail APM_SYMLINK_RECORD=1 run "$FI" --ref $SHA --migrate-native
  [ "$status" -ne 0 ]
  [[ "$output" == *"ROLLBACK INCOMPLETE"* ]]
  grep -q '^backup ' "$HOME/.apm/.fleet-install.journal"
  grep -q '^record ' "$HOME/.apm/.fleet-install.journal"
  [ -n "$(ls "$SD" | grep fleet-install-backup)" ]
}

@test "claude.json: a read that catches the harness mid-write is read again, never answered with a whole-file restore" {
  seed_configs; seed_lock
  cat >"$STUBS/jq" <<JQ
#!/usr/bin/env bash
# once the restore phase has begun, the first check of ~/.claude.json sees a cut-off file
case "\$*" in *'type=="object"'*.claude.json) if [ -e "$BATS_TEST_TMPDIR/arm" ] && [ ! -e "$BATS_TEST_TMPDIR/cut" ]; then : >"$BATS_TEST_TMPDIR/cut"; exit 1; fi ;; esac
exec $(command -v jq) "\$@"
JQ
  chmod +x "$STUBS/jq"
  APM_MODE=hook-fail APM_ARM="$BATS_TEST_TMPDIR/arm" run "$FI" --ref $SHA --plugins none
  [ "$status" -ne 0 ]
  [ -e "$BATS_TEST_TMPDIR/cut" ]
  [ "$(jq .numStartups "$HOME/.claude.json")" = 99 ]                       # the harness's own key was not rolled back to the snapshot
  [ "$(jq -c '.mcpServers|keys' "$HOME/.claude.json")" = '["mine"]' ]      # apm's server is gone
}

@test "claude.json: a file that stays unreadable is never replaced from the snapshot: the rollback fails and keeps the journal" {
  seed_configs; seed_lock
  cat >"$STUBS/jq" <<JQ
#!/usr/bin/env bash
case "\$*" in *'type=="object"'*.claude.json) [ -e "$BATS_TEST_TMPDIR/arm" ] && exit 1 ;; esac
exec $(command -v jq) "\$@"
JQ
  chmod +x "$STUBS/jq"
  APM_MODE=hook-fail APM_ARM="$BATS_TEST_TMPDIR/arm" run "$FI" --ref $SHA --plugins none
  [ "$status" -ne 0 ]
  [[ "$output" == *"cannot be read as JSON"* ]]
  [[ "$output" == *"ROLLBACK INCOMPLETE"* ]]
  [ "$(jq .numStartups "$HOME/.claude.json")" = 99 ]
  grep -q '^backup ' "$HOME/.apm/.fleet-install.journal"
}

@test "configs: a file that cannot be removed is a failed restore, not a good one" {
  seed_lock
  APM_MODE=hook-fail APM_TOUCH=".codex/hooks.json" APM_LOCKDIR=.codex run "$FI" --ref $SHA --plugins none
  chmod 755 "$HOME/.codex"
  [ "$status" -ne 0 ]
  [[ "$output" == *"could not remove"*".codex/hooks.json"* ]]
  [[ "$output" == *"ROLLBACK INCOMPLETE"* ]]
  grep -q '^backup ' "$HOME/.apm/.fleet-install.journal"
}

@test "claude.json: a harness write that lands in place just before the rename is not lost: detected after it, put back, the restore retried" {
  seed_configs; seed_lock
  cat >"$STUBS/mv" <<MV
#!/usr/bin/env bash
# the harness rewrites ~/.claude.json in place, once, right before the restore renames over it
case "\$*" in *" \$HOME/.claude.json") if [ -e "$BATS_TEST_TMPDIR/arm" ] && [ ! -e "$BATS_TEST_TMPDIR/raced" ]; then : >"$BATS_TEST_TMPDIR/raced"; $(command -v jq) '.numStartups=555' "\$HOME/.claude.json" >"$BATS_TEST_TMPDIR/h.json" && cat "$BATS_TEST_TMPDIR/h.json" >"\$HOME/.claude.json"; fi ;; esac
exec $(command -v mv) "\$@"
MV
  chmod +x "$STUBS/mv"
  APM_MODE=hook-fail APM_ARM="$BATS_TEST_TMPDIR/arm" run "$FI" --ref $SHA --plugins none
  [ "$status" -ne 0 ]
  [ -e "$BATS_TEST_TMPDIR/raced" ]
  [ "$(jq .numStartups "$HOME/.claude.json")" = 555 ]
  [ "$(jq -c '.mcpServers|keys' "$HOME/.claude.json")" = '["mine"]' ]
  [ ! -e "$HOME/.apm/.fleet-install.journal" ]
}

@test "legacy: a journal and backup written by the previous version (file and mcp rows without keys) are restored key by key, not misread" {
  mkdir -p "$HOME/.apm" "$HOME/.codex"; killed_run 1; b="$SD/fleet-install-backup.abc123"
  mkdir -p "$b/cfg/.claude"
  echo '{"theme":"dark","hooks":{"Stop":[{"hooks":[{"type":"command","command":"mine"}]}]}}' >"$b/cfg/.claude/settings.json"
  echo '{"mine":{"command":"x"}}' >"$b/cfg/.claude.json"                      # kind mcp: only the mcpServers value
  printf 'file present .claude/settings.json\nmcp present .claude.json\nfile absent .codex/config.toml\n' >"$b/cfgs"
  echo '{"theme":"light","hooks":{"Stop":[{"hooks":[{"type":"command","command":"mine"}]}],"SessionStart":[{"hooks":[{"type":"command","command":"apm-hook"}]}]}}' >"$HOME/.claude/settings.json"
  echo '{"mcpServers":{"mine":{"command":"x"},"context7":{"command":"npx"}},"numStartups":99}' >"$HOME/.claude.json"
  printf '[mcp_servers.context7]\ncommand = "npx"\n\n[projects."/x"]\ntrust_level = "trusted"\n' >"$HOME/.codex/config.toml"
  run "$FI" --ref $SHA --plugins none
  [ "$status" -eq 0 ]
  [ "$(jq -c '.hooks|keys' "$HOME/.claude/settings.json")" = '["Stop"]' ]
  [ "$(jq -r .theme "$HOME/.claude/settings.json")" = light ]
  [ "$(jq -c '.mcpServers|keys' "$HOME/.claude.json")" = '["mine"]' ]
  [ "$(jq .numStartups "$HOME/.claude.json")" = 99 ]
  ! grep -q context7 "$HOME/.codex/config.toml"
  grep -q '^\[projects."/x"\]' "$HOME/.codex/config.toml"
  [ ! -e "$HOME/.apm/.fleet-install.journal" ]
}

@test "signal: a group-wide TERM while a deployed entry is being restored does not cut the copy in half: the restore finishes, then exit 143" {
  seed_lock; deployed .claude/skills/spawn/SKILL.md
  cat >"$STUBS/cp" <<CP
#!/usr/bin/env bash
# the copy of a deployed entry out of a backup tree (its source is inside one): slow, so the group can be signalled while it runs
src="\${@: -2:1}"
case "\$src" in */tree/*) [ -e "$BATS_TEST_TMPDIR/cp-slow" ] || { : >"$BATS_TEST_TMPDIR/cp-slow"; : >"$BATS_TEST_TMPDIR/cp.started"; sleep 1.5; } ;; esac
exec $(command -v cp) "\$@"
CP
  chmod +x "$STUBS/cp"
  APM_MODE=hook-fail APM_REMOVE=".claude/skills/spawn" start_group "$FI" --ref $SHA --plugins none
  wait_for "$BATS_TEST_TMPDIR/cp.started"
  signal_group TERM
  status=0; wait "$pid" || status=$?
  [ "$status" -eq 143 ]
  [ "$(cat "$HOME/.claude/skills/spawn/SKILL.md")" = "orig .claude/skills/spawn/SKILL.md" ]
  [ ! -e "$HOME/.apm/.fleet-install.journal" ]
}

@test "restore: a listing of a deploy dir that dies is a failed restore, never an empty list that counts as done" {
  seed_lock; deployed .claude/skills/spawn/SKILL.md
  cat >"$STUBS/find" <<FIND
#!/usr/bin/env bash
case "\$*" in *-print0*) [ -e "$BATS_TEST_TMPDIR/arm" ] && exit 143 ;; esac
exec $(command -v find) "\$@"
FIND
  chmod +x "$STUBS/find"
  APM_MODE=hook-fail APM_ARM="$BATS_TEST_TMPDIR/arm" APM_DEPLOY=".claude/skills/newskill" run "$FI" --ref $SHA --plugins none
  [ "$status" -ne 0 ]
  [[ "$output" == *"cannot list"* ]]
  [[ "$output" == *"ROLLBACK INCOMPLETE"* ]]
  grep -q '^backup ' "$HOME/.apm/.fleet-install.journal"
}

@test "apm exits 0 but deployed no security-audit skill: the run fails and says which skill is missing" {
  APM_SA=none run "$FI" --ref $SHA --plugins none
  [ "$status" -ne 0 ]
  [[ "$output" == *security-audit* ]]
  [ ! -e "$HOME/.claude/skills/security-audit" ]
}

@test "apm exits 0 but left the old bundled security-audit in place: the run fails, and the old skill is still there" {
  mkdir -p "$HOME/.claude/skills/security-audit"; echo "# security-audit (single-file red/blue/auditor)" >"$HOME/.claude/skills/security-audit/SKILL.md"
  APM_SA=old run "$FI" --ref $SHA --plugins none
  [ "$status" -ne 0 ]
  [[ "$output" == *security-audit* ]]
  grep -q 'red/blue/auditor' "$HOME/.claude/skills/security-audit/SKILL.md"
}

@test "apm deployed the pinned security-audit skill (upstream markers in SKILL.md): the run succeeds" {
  run "$FI" --ref $SHA --plugins none
  [ "$status" -eq 0 ]
  grep -q 'validate-coverage-ledger.cjs' "$HOME/.claude/skills/security-audit/SKILL.md"
}

@test "security-audit: SKILL.md names both validators but validate-findings.cjs is missing: the run fails" {
  APM_SA=nofile run "$FI" --ref $SHA --plugins none
  [ "$status" -ne 0 ]
  [[ "$output" == *security-audit* ]]
}

@test "security-audit: a good copy in ~/.agents/skills does not excuse the old bundled one left in ~/.claude/skills: the run fails" {
  mkdir -p "$HOME/.claude/skills/security-audit"; echo "# security-audit (single-file red/blue/auditor)" >"$HOME/.claude/skills/security-audit/SKILL.md"
  APM_SA=agents-only run "$FI" --ref $SHA --plugins none
  [ "$status" -ne 0 ]
  [[ "$output" == *security-audit* ]]
  grep -q 'red/blue/auditor' "$HOME/.claude/skills/security-audit/SKILL.md"
}

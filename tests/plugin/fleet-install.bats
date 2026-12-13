#!/usr/bin/env bats
# scripts/fleet-install.sh against stub apm and claude binaries and a throwaway git checkout: no network, no real HOME.

ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"

absent() { ! grep -q -e "$1" "$CALLS" || { echo "unexpected call: $1" >&2; return 1; }; }

commit_fix() { git -C "$FIX" -c user.name=t -c user.email=t@t -c commit.gpgsign=false commit -qam "$1"; git -C "$FIX" rev-parse HEAD; }

setup() {
  export HOME="$BATS_TEST_TMPDIR/home"; mkdir -p "$HOME"
  STUBS="$BATS_TEST_TMPDIR/stubs"; mkdir -p "$STUBS"
  export CALLS="$BATS_TEST_TMPDIR/calls"; : >"$CALLS"
  export APM_PID="$BATS_TEST_TMPDIR/apm.pid"
  cat >"$STUBS/apm" <<'EOF'
#!/usr/bin/env bash
echo "apm $*" >>"$CALLS"
case "${APM_MODE:-ok}" in
  ok) exit 0 ;;
  fail) echo "[x] boom"; exit 1 ;;
  hang) echo $$ >"$APM_PID"; exec sleep 30 ;;
  mismatch-root)
    case "$*" in *--update*) exit 0 ;; esac
    echo "[x] Failed to install APM dependencies: Content hash mismatch for"; echo "stevengonsalvez/plugly-toolkit: expected a, got b."; exit 1 ;;
  mismatch-other)
    case "$*" in *--update*) exit 0 ;; esac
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
  "plugin uninstall")
    [ "$3" = "${UNINSTALL_FAIL:-}" ] && exit 1
    # the real CLI rewrites its own record of installed plugins
    [ -f "$HOME/.claude/plugins/installed_plugins.json" ] && echo '{"plugins":{}}' >"$HOME/.claude/plugins/installed_plugins.json" ;;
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
  git -C "$FIX" add -A
  SHA="$(commit_fix base)"
  FI="$FIX/scripts/fleet-install.sh"
}

# A native copy of a plugin, shipping hooks, at a scope: native_plugin <id> [scope] [projectPath]
native_plugin() {
  local id="$1" scope="${2:-user}" proj="${3:-}" dir="$BATS_TEST_TMPDIR/native-$1-${2:-user}"
  mkdir -p "$dir/hooks"; echo '{}' >"$dir/hooks/hooks.json"
  printf '[{"id":"%s","scope":"%s","installPath":"%s","projectPath":"%s"}]' "$id" "$scope" "$dir" "$proj" >"$PLUGIN_LIST"
}

# Add a native plugin copy to the listing: add_native <id> <scope> <hooks 0|1> [projectPath]
add_native() {
  local id="$1" scope="$2" hooks="$3" proj="${4:-}" dir="$BATS_TEST_TMPDIR/native-$1-$2"
  mkdir -p "$dir"; [ "$hooks" = 1 ] && { mkdir -p "$dir/hooks"; echo '{}' >"$dir/hooks/hooks.json"; }
  [ -s "$PLUGIN_LIST" ] || echo '[]' >"$PLUGIN_LIST"
  jq --arg id "$id" --arg s "$scope" --arg d "$dir" --arg p "$proj" '. + [{id:$id,scope:$s,installPath:$d,projectPath:$p}]' "$PLUGIN_LIST" >"$PLUGIN_LIST.new" && mv "$PLUGIN_LIST.new" "$PLUGIN_LIST"
}
# Claude Code's record of installed plugins, which the migration must be able to put back
seed_installed() { mkdir -p "$HOME/.claude/plugins"; echo '{"plugins":{"keep":"me"}}' >"$HOME/.claude/plugins/installed_plugins.json"; }

@test "fresh host: apm installs at the ref; native loop covers what apm leaves out, apm_skills_only plugins are not installed natively" {
  run "$FI" --ref $SHA
  [ "$status" -eq 0 ]
  grep -q "^apm install -g$" "$CALLS"
  grep -q "plugly-toolkit#$SHA" "$HOME/.apm/apm.yml"
  for p in caveman@caveman ponytail@ponytail egm@egm plugly-memory@plugly-memory caveman-stats@plugly-toolkit \
           ralph-loop@claude-plugins-official; do grep -q "claude plugin install $p" "$CALLS"; done
  # skill-only through apm: no native plugin install
  for p in higgsfield cloudflare browser-harness; do absent "claude plugin install $p"; done
  absent "claude plugin install godmode"
  absent "claude plugin install beads"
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
  [ "$(tail -1 "$CALLS")" = "claude plugin install godmode@plugly-toolkit --scope user" ]
  [ "$(cat "$HOME/.apm/apm.yml")" = "name: previous" ]
}

@test "--migrate-native: a failed uninstall stops before apm and reinstalls what was removed" {
  printf '[{"id":"godmode@plugly-toolkit","scope":"user","installPath":"%s"},{"id":"beads@beads-marketplace","scope":"user","installPath":"%s"}]' \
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

@test "a hash mismatch naming only the root package retries with --update" {
  APM_MODE=mismatch-root run "$FI" --ref $SHA --plugins none
  [ "$status" -eq 0 ]
  grep -q "^apm install -g --update$" "$CALLS"
}

@test "a hash mismatch on any other package fails, no --update, manifest restored" {
  mkdir -p "$HOME/.apm"; echo "name: previous" >"$HOME/.apm/apm.yml"
  APM_MODE=mismatch-other run "$FI" --ref $SHA --plugins none
  [ "$status" -ne 0 ]
  absent "--update"
  [ "$(cat "$HOME/.apm/apm.yml")" = "name: previous" ]
}

@test "any other apm failure exits non-zero and rolls the manifest back" {
  mkdir -p "$HOME/.apm"; echo "name: previous" >"$HOME/.apm/apm.yml"
  APM_MODE=fail run "$FI" --ref $SHA --plugins none
  [ "$status" -ne 0 ]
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

@test "a symlinked installed_plugins.json is refused before anything is uninstalled" {
  mkdir -p "$HOME/.claude/plugins"; echo '{}' >"$BATS_TEST_TMPDIR/real.json"; ln -s "$BATS_TEST_TMPDIR/real.json" "$HOME/.claude/plugins/installed_plugins.json"
  add_native cloudflare@cloudflare user 0
  run "$FI" --ref $SHA --migrate-native
  [ "$status" -ne 0 ]
  [[ "$output" == *symlink* ]]
  absent "claude plugin uninstall"
  absent "^apm"
}

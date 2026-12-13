#!/usr/bin/env bats
# scripts/fleet-install.sh against stub apm and claude binaries: no network, no real HOME.

ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
SHA=0123456789abcdef0123456789abcdef01234567

setup() {
  export HOME="$BATS_TEST_TMPDIR/home"; mkdir -p "$HOME"
  STUBS="$BATS_TEST_TMPDIR/stubs"; mkdir -p "$STUBS"
  export CALLS="$BATS_TEST_TMPDIR/calls"; : >"$CALLS"
  cat >"$STUBS/apm" <<'EOF'
#!/usr/bin/env bash
echo "apm $*" >>"$CALLS"
case "${APM_MODE:-ok}" in
  ok) exit 0 ;;
  fail) echo "[x] boom"; exit 1 ;;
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
if [ "$1 $2" = "plugin list" ]; then cat "$PLUGIN_LIST" 2>/dev/null || echo '[]'; fi
exit 0
EOF
  chmod +x "$STUBS/apm" "$STUBS/claude"
  export PATH="$STUBS:$PATH"
  export PLUGIN_LIST="$BATS_TEST_TMPDIR/plugins.json"
}

native_godmode() {
  mkdir -p "$BATS_TEST_TMPDIR/godmode/hooks"; echo '{}' >"$BATS_TEST_TMPDIR/godmode/hooks/hooks.json"
  printf '[{"id":"godmode@plugly-toolkit","scope":"user","installPath":"%s"}]' "$BATS_TEST_TMPDIR/godmode" >"$PLUGIN_LIST"
}

@test "fresh host: apm installs at the pinned ref, native loop covers what apm leaves out" {
  run "$ROOT/scripts/fleet-install.sh" --ref $SHA
  [ "$status" -eq 0 ]
  grep -q "^apm install -g$" "$CALLS"
  grep -q "plugly-toolkit#$SHA" "$HOME/.apm/apm.yml"
  for p in caveman@caveman ponytail@ponytail egm@egm reflect@agents-in-a-box caveman-stats@plugly-toolkit; do grep -q "claude plugin install $p" "$CALLS"; done
  ! grep -q "claude plugin install godmode" "$CALLS"
  ! grep -q "claude plugin install beads" "$CALLS"
}

@test "native godmode with hooks aborts before touching apm, naming the uninstall command" {
  native_godmode
  run "$ROOT/scripts/fleet-install.sh" --ref $SHA
  [ "$status" -ne 0 ]
  [[ "$output" == *"claude plugin uninstall godmode@plugly-toolkit"* ]]
  ! grep -q "^apm" "$CALLS"
  [ ! -e "$HOME/.apm/apm.yml" ]
}

@test "--migrate-native uninstalls the native copy, then installs" {
  native_godmode
  run "$ROOT/scripts/fleet-install.sh" --ref $SHA --migrate-native
  [ "$status" -eq 0 ]
  grep -q "claude plugin uninstall godmode@plugly-toolkit --scope user" "$CALLS"
  grep -q "^apm install -g$" "$CALLS"
}

@test "a hash mismatch naming only the root package retries with --update" {
  APM_MODE=mismatch-root run "$ROOT/scripts/fleet-install.sh" --ref $SHA --plugins none
  [ "$status" -eq 0 ]
  grep -q "^apm install -g --update$" "$CALLS"
}

@test "a hash mismatch on any other package fails, no --update, manifest restored" {
  mkdir -p "$HOME/.apm"; echo "name: previous" >"$HOME/.apm/apm.yml"
  APM_MODE=mismatch-other run "$ROOT/scripts/fleet-install.sh" --ref $SHA --plugins none
  [ "$status" -ne 0 ]
  ! grep -q -- "--update" "$CALLS"
  [ "$(cat "$HOME/.apm/apm.yml")" = "name: previous" ]
}

@test "any other apm failure exits non-zero and rolls the manifest back" {
  mkdir -p "$HOME/.apm"; echo "name: previous" >"$HOME/.apm/apm.yml"
  APM_MODE=fail run "$ROOT/scripts/fleet-install.sh" --ref $SHA --plugins none
  [ "$status" -ne 0 ]
  [ "$(cat "$HOME/.apm/apm.yml")" = "name: previous" ]
}

@test "a first install that fails leaves no manifest behind" {
  APM_MODE=fail run "$ROOT/scripts/fleet-install.sh" --ref $SHA --plugins none
  [ "$status" -ne 0 ]
  [ ! -e "$HOME/.apm/apm.yml" ]
}

@test "the previous manifest is kept as a unique, identical backup" {
  mkdir -p "$HOME/.apm"; echo "name: previous" >"$HOME/.apm/apm.yml"
  run "$ROOT/scripts/fleet-install.sh" --ref $SHA --plugins none
  [ "$status" -eq 0 ]
  run bash -c "cat $HOME/.apm/apm.yml.bak-*"
  [ "$output" = "name: previous" ]
}

@test "a symlinked manifest is refused" {
  mkdir -p "$HOME/.apm"; echo x >"$BATS_TEST_TMPDIR/real.yml"; ln -s "$BATS_TEST_TMPDIR/real.yml" "$HOME/.apm/apm.yml"
  run "$ROOT/scripts/fleet-install.sh" --ref $SHA --plugins none
  [ "$status" -ne 0 ]
  [[ "$output" == *symlink* ]]
  [ "$(cat "$BATS_TEST_TMPDIR/real.yml")" = "x" ]
  ! grep -q "^apm" "$CALLS"
}

@test "--plugins apm is accepted and ignored with a deprecation warning" {
  run "$ROOT/scripts/fleet-install.sh" --ref $SHA --plugins apm
  [ "$status" -eq 0 ]
  [[ "$output" == *deprecated* ]]
  grep -q "claude plugin install caveman@caveman" "$CALLS"
}

@test "a ref that is not a full commit sha is rejected" {
  run "$ROOT/scripts/fleet-install.sh" --ref main
  [ "$status" -ne 0 ]
  ! grep -q "^apm" "$CALLS"
}

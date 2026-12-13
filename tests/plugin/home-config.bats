#!/usr/bin/env bats
# scripts/install-home-config: copies the home config apm does not carry, never over an existing file.

setup() {
  REPO_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/../.." && pwd)"
  export HOME="$BATS_TEST_TMPDIR/home"
  mkdir -p "$HOME"
  unset CLAUDE_CONFIG_DIR CODEX_HOME
}

@test "fresh home gets the Claude config, hooks, output styles and the Codex files" {
  run "$REPO_ROOT/scripts/install-home-config"
  [ "$status" -eq 0 ]
  cmp "$REPO_ROOT/baselines/claude-code-4.5/CLAUDE.md" "$HOME/.claude/CLAUDE.md"
  cmp "$REPO_ROOT/baselines/claude-code-4.5/settings.json" "$HOME/.claude/settings.json"
  cmp "$REPO_ROOT/baselines/claude-code-4.5/statusline.sh" "$HOME/.claude/statusline.sh"
  [ -f "$HOME/.claude/hooks/pre_tool_use.py" ]
  [ -f "$HOME/.claude/hooks/post_tool_use.py" ]
  [ -f "$HOME/.claude/output-styles/direct-objective.md" ]
  [ -f "$HOME/.claude/utils/search-learnings.sh" ]
  [ ! -e "$HOME/.claude/settings.local.json" ]
  [ -f "$HOME/.codex/config.toml" ]
  [ "$(readlink "$HOME/.codex/AGENTS.md")" = "$HOME/.claude/CLAUDE.md" ]
}

@test "existing files are kept byte for byte and a rerun changes nothing" {
  mkdir -p "$HOME/.claude/hooks" "$HOME/.codex"
  echo '{"mine":true}' > "$HOME/.claude/settings.json"
  echo '# mine' > "$HOME/.claude/CLAUDE.md"
  echo 'echo mine' > "$HOME/.claude/statusline.sh"
  echo '# edited hook' > "$HOME/.claude/hooks/pre_tool_use.py"
  echo 'mine = 1' > "$HOME/.codex/config.toml"
  echo '# own agents' > "$HOME/.codex/AGENTS.md"
  run "$REPO_ROOT/scripts/install-home-config"
  [ "$status" -eq 0 ]
  [ "$(cat "$HOME/.claude/settings.json")" = '{"mine":true}' ]
  [ "$(cat "$HOME/.claude/CLAUDE.md")" = '# mine' ]
  [ "$(cat "$HOME/.claude/statusline.sh")" = 'echo mine' ]
  [ "$(cat "$HOME/.claude/hooks/pre_tool_use.py")" = '# edited hook' ]
  [ "$(cat "$HOME/.codex/config.toml")" = 'mine = 1' ]
  [ ! -L "$HOME/.codex/AGENTS.md" ]
  [ "$(cat "$HOME/.codex/AGENTS.md")" = '# own agents' ]
  [ -f "$HOME/.claude/hooks/post_tool_use.py" ]
  before="$(find "$HOME" -type f -exec cksum {} + | sort)"
  run "$REPO_ROOT/scripts/install-home-config"
  [ "$status" -eq 0 ]
  [ "$(find "$HOME" -type f -exec cksum {} + | sort)" = "$before" ]
}

@test "dry run writes nothing" {
  run "$REPO_ROOT/scripts/install-home-config" --dry-run
  [ "$status" -eq 0 ]
  [ ! -e "$HOME/.claude" ]
  [ ! -e "$HOME/.codex" ]
  [[ "$output" == *"copy    $HOME/.claude/hooks/pre_tool_use.py"* ]]
}

@test "CLAUDE_CONFIG_DIR and CODEX_HOME redirect the install" {
  CLAUDE_CONFIG_DIR="$BATS_TEST_TMPDIR/c" CODEX_HOME="$BATS_TEST_TMPDIR/x" run "$REPO_ROOT/scripts/install-home-config"
  [ "$status" -eq 0 ]
  [ -f "$BATS_TEST_TMPDIR/c/hooks/pre_tool_use.py" ]
  [ -L "$BATS_TEST_TMPDIR/x/AGENTS.md" ]
  [ ! -e "$HOME/.claude" ]
}

@test "unknown argument is refused" {
  run "$REPO_ROOT/scripts/install-home-config" --force
  [ "$status" -eq 2 ]
}

@test "a symlinked destination directory is refused and nothing is written" {
  mkdir -p "$HOME/.claude" "$BATS_TEST_TMPDIR/elsewhere"
  ln -s "$BATS_TEST_TMPDIR/elsewhere" "$HOME/.claude/hooks"
  run "$REPO_ROOT/scripts/install-home-config"
  [ "$status" -eq 1 ]
  [[ "$output" == *"symlinked directory: $HOME/.claude/hooks"* ]]
  [ -z "$(ls -A "$BATS_TEST_TMPDIR/elsewhere")" ]
  [ ! -e "$HOME/.claude/CLAUDE.md" ]
  [ ! -e "$HOME/.codex" ]
}

@test "an existing AGENTS.md symlink is kept and never written through" {
  mkdir -p "$HOME/.codex" "$BATS_TEST_TMPDIR/elsewhere"
  echo '# theirs' > "$BATS_TEST_TMPDIR/elsewhere/agents.md"
  ln -s "$BATS_TEST_TMPDIR/elsewhere/agents.md" "$HOME/.codex/AGENTS.md"
  run "$REPO_ROOT/scripts/install-home-config"
  [ "$status" -eq 0 ]
  [ "$(readlink "$HOME/.codex/AGENTS.md")" = "$BATS_TEST_TMPDIR/elsewhere/agents.md" ]
  [ "$(cat "$BATS_TEST_TMPDIR/elsewhere/agents.md")" = '# theirs' ]
}

@test "an interrupted copy leaves nothing at the final path and no temp file" {
  mkdir -p "$BATS_TEST_TMPDIR/bin"
  cat > "$BATS_TEST_TMPDIR/bin/cp" <<'SHIM'
#!/usr/bin/env bash
dest="${@: -1}"; src="${@: -2:1}"
case "$src" in
  */pre_tool_use.py) head -c 7 "$src" > "$dest"; exit 1 ;;
esac
exec /bin/cp "$@"
SHIM
  chmod +x "$BATS_TEST_TMPDIR/bin/cp"
  PATH="$BATS_TEST_TMPDIR/bin:$PATH" run "$REPO_ROOT/scripts/install-home-config"
  [ "$status" -ne 0 ]
  [ ! -e "$HOME/.claude/hooks/pre_tool_use.py" ]
  [ -z "$(find "$HOME" -name '.install-home-config*')" ]
  run "$REPO_ROOT/scripts/install-home-config"
  [ "$status" -eq 0 ]
  cmp "$REPO_ROOT/utilities/hooks/pre_tool_use.py" "$HOME/.claude/hooks/pre_tool_use.py"
}

@test "empty and relative HOME or config dirs are rejected before any write" {
  HOME= run "$REPO_ROOT/scripts/install-home-config"
  [ "$status" -eq 1 ]
  [[ "$output" == *"HOME must be an absolute path"* ]]
  HOME=relative/home run "$REPO_ROOT/scripts/install-home-config"
  [ "$status" -eq 1 ]
  CLAUDE_CONFIG_DIR=rel run "$REPO_ROOT/scripts/install-home-config"
  [ "$status" -eq 1 ]
  [[ "$output" == *"CLAUDE_CONFIG_DIR must be an absolute path"* ]]
  CLAUDE_CONFIG_DIR= run "$REPO_ROOT/scripts/install-home-config"
  [ "$status" -eq 1 ]
  CODEX_HOME=rel run "$REPO_ROOT/scripts/install-home-config"
  [ "$status" -eq 1 ]
  [ ! -e "$HOME/.claude" ]
  [ ! -e "$HOME/.codex" ]
  [ ! -e "$BATS_TEST_DIRNAME/relative" ]
}

@test "a missing source fails loud before any write, dry run included" {
  fake="$BATS_TEST_TMPDIR/repo"
  mkdir -p "$fake/scripts"
  cp -R "$REPO_ROOT/claude-code-4.5" "$REPO_ROOT/utilities" "$REPO_ROOT/codex" "$fake/"
  cp "$REPO_ROOT/scripts/install-home-config" "$fake/scripts/"
  rm "$fake/baselines/claude-code-4.5/statusline.sh"
  run "$fake/scripts/install-home-config"
  [ "$status" -eq 1 ]
  [[ "$output" == *"source missing or unreadable: $fake/baselines/claude-code-4.5/statusline.sh"* ]]
  run "$fake/scripts/install-home-config" --dry-run
  [ "$status" -eq 1 ]
  [ ! -e "$HOME/.claude" ]
  [ ! -e "$HOME/.codex" ]
}

@test "the AGENTS.md link needs a regular CLAUDE.md" {
  mkdir -p "$HOME/.claude/CLAUDE.md"
  run "$REPO_ROOT/scripts/install-home-config"
  [ "$status" -eq 1 ]
  [ ! -e "$HOME/.codex" ]
}

@test "arguments are exactly none or --dry-run" {
  run "$REPO_ROOT/scripts/install-home-config" --dry-run extra
  [ "$status" -eq 2 ]
  run "$REPO_ROOT/scripts/install-home-config" ""
  [ "$status" -eq 2 ]
  run "$REPO_ROOT/scripts/install-home-config" --dry-run --dry-run
  [ "$status" -eq 2 ]
  [ ! -e "$HOME/.claude" ]
}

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
  cmp "$REPO_ROOT/claude-code-4.5/CLAUDE.md" "$HOME/.claude/CLAUDE.md"
  cmp "$REPO_ROOT/claude-code-4.5/settings.json" "$HOME/.claude/settings.json"
  cmp "$REPO_ROOT/claude-code-4.5/statusline.sh" "$HOME/.claude/statusline.sh"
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

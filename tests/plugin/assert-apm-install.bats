#!/usr/bin/env bats
# scripts/assert-apm-install: the agent checks must be exact, recursive and format-aware. HOMEs are built from the repo
# the way an install lays them out, then one thing is broken at a time.

ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
AI="$ROOT/scripts/assert-apm-install"

opencode_home() {
  H="$BATS_TEST_TMPDIR/home"
  mkdir -p "$H/.config/opencode/skills" "$H/.config/opencode/agents"
  cp -R "$ROOT/skills/." "$H/.config/opencode/skills/"
  cp "$ROOT"/packages/toolkit-agents-opencode/.apm/agents/*.md "$H/.config/opencode/agents/"
}

claude_home() {
  H="$BATS_TEST_TMPDIR/home"
  mkdir -p "$H/.claude/skills" "$H/.claude/agents"
  cp -R "$ROOT/skills/." "$H/.claude/skills/"
  while IFS= read -r f; do cp "$f" "$H/.claude/agents/"; done < <(find "$ROOT/packages/toolkit-agents/.apm/agents" -name '*.md')
  echo '{"hooks":"sync.sh"}' >"$H/.claude/settings.json"
}

codex_home() {
  H="$BATS_TEST_TMPDIR/home"
  mkdir -p "$H/.agents/skills" "$H/.codex"
  cp -R "$ROOT/skills/." "$H/.agents/skills/"
  echo '{"hooks":"sync.sh"}' >"$H/.codex/hooks.json"
}

@test "codex: skills and hooks with no agent dir pass (skills only, issue 330)" {
  codex_home
  run "$AI" codex "$H"
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
}

@test "codex: an empty agent dir passes, any file in it fails" {
  codex_home
  mkdir -p "$H/.codex/agents"
  run "$AI" codex "$H"
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  for stray in code-reviewer.toml code-reviewer.md sub/nested.toml; do
    mkdir -p "$(dirname "$H/.codex/agents/$stray")"
    echo x >"$H/.codex/agents/$stray"
    run "$AI" codex "$H"
    [ "$status" -ne 0 ] || { echo "$stray was accepted" >&2; return 1; }
    [[ "$output" == *"must get no agents"* ]]
    rm -rf "$H/.codex/agents"
  done
}

@test "codex negative control: the Claude-format agents package deployed to codex fails" {
  codex_home
  mkdir -p "$H/.codex/agents"
  while IFS= read -r f; do cp "$f" "$H/.codex/agents/$(basename "$f" .md).toml"; done < <(find "$ROOT/packages/toolkit-agents/.apm/agents" -name '*.md')
  run "$AI" codex "$H"
  [ "$status" -ne 0 ]
  [[ "$output" == *"code-reviewer.toml"* ]]
}

@test "codex: an apm log that shows agents integrated for codex fails" {
  codex_home
  echo "  |-- 16 agents integrated -> .codex/agents/" >"$BATS_TEST_TMPDIR/apm.log"
  run "$AI" codex "$H" "$BATS_TEST_TMPDIR/apm.log"
  [ "$status" -ne 0 ]
  [[ "$output" == *"agents integrated"* ]]
  echo "  |-- 300 skills integrated -> .agents/skills/" >"$BATS_TEST_TMPDIR/apm.log"
  run "$AI" codex "$H" "$BATS_TEST_TMPDIR/apm.log"
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
}

@test "codex: a missing skill still fails" {
  codex_home
  rm -rf "$H/.agents/skills/commit"
  run "$AI" codex "$H"
  [ "$status" -ne 0 ]
  [[ "$output" == *"skill commit"* ]]
}

@test "opencode: a home laid out like an install passes" {
  opencode_home
  run "$AI" opencode "$H"
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
}

@test "opencode: a stray file, a nested file or a non-markdown file fails" {
  for stray in extra.md sub/nested.md notes.txt; do
    opencode_home
    mkdir -p "$(dirname "$H/.config/opencode/agents/$stray")"
    echo x >"$H/.config/opencode/agents/$stray"
    run "$AI" opencode "$H"
    [ "$status" -ne 0 ] || { echo "$stray was accepted" >&2; return 1; }
    rm -rf "$BATS_TEST_TMPDIR/home"
  done
}

@test "opencode: a Claude-format agent in place of a generated one fails" {
  opencode_home
  cp "$ROOT/packages/toolkit-agents/.apm/agents/engineering/code-reviewer.md" "$H/.config/opencode/agents/code-reviewer.md"
  run "$AI" opencode "$H"
  [ "$status" -ne 0 ]
  [[ "$output" == *"not a generated OpenCode agent"* ]]
}

@test "opencode: a generated agent that carries a tools mapping fails" {
  opencode_home
  sed -i 's/^mode: subagent$/mode: subagent\ntools:\n  bash: true/' "$H/.config/opencode/agents/code-reviewer.md"
  run "$AI" opencode "$H"
  [ "$status" -ne 0 ]
}

@test "claude: a home laid out like an install passes" {
  claude_home
  run "$AI" claude "$H"
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
}

@test "claude: an OpenCode-format agent, or any extra file, fails" {
  claude_home
  cp "$ROOT/packages/toolkit-agents-opencode/.apm/agents/swarm-leader.md" "$H/.claude/agents/swarm-leader.md"
  run "$AI" claude "$H"
  [ "$status" -ne 0 ]
  [[ "$output" == *"OpenCode format"* ]]
  rm -rf "$BATS_TEST_TMPDIR/home"
  claude_home
  mkdir -p "$H/.claude/agents/sub"
  echo x >"$H/.claude/agents/sub/x.md"
  run "$AI" claude "$H"
  [ "$status" -ne 0 ]
}

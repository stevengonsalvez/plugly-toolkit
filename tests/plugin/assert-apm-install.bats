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

@test "codex: an absent agent dir passes explicitly, an empty one passes, a dir tree with no files passes" {
  codex_home
  run "$AI" codex "$H"
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  [[ "$output" == *"dir absent, as expected"* ]]
  mkdir -p "$H/.codex/agents/sub/deeper"
  run "$AI" codex "$H"
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
}

@test "codex: any file, symlink (dangling too), or nested file in the agent dir fails and is named" {
  for stray in code-reviewer.toml code-reviewer.md sub/nested.toml link; do
    codex_home
    mkdir -p "$H/.codex/agents/sub"
    case "$stray" in
      link) ln -s /nonexistent/target "$H/.codex/agents/link" ;;
      *) echo x >"$H/.codex/agents/$stray" ;;
    esac
    run "$AI" codex "$H"
    [ "$status" -ne 0 ] || { echo "$stray was accepted" >&2; return 1; }
    [[ "$output" == *"must get no agents"*"$stray"* ]] || { echo "diagnostic does not name $stray: $output" >&2; return 1; }
    rm -rf "$H"
  done
}

@test "codex: a plain apm install must put no agent there, even a generated one; only --generated-codex-agents accepts exactly those files" {
  codex_home
  mkdir -p "$H/.codex/agents"
  cp "$BATS_TEST_DIRNAME/../../packages/toolkit-agents-codex/agents/"*.toml "$H/.codex/agents/"
  run "$AI" codex "$H"
  [ "$status" -ne 0 ]
  [[ "$output" == *"must get no agents"*"fast-worker.toml"* ]]
  run "$AI" --generated-codex-agents codex "$H"
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  echo "# my addition" >>"$H/.codex/agents/fast-worker.toml"
  run "$AI" --generated-codex-agents codex "$H"
  [ "$status" -ne 0 ]
  [[ "$output" == *"fast-worker.toml"* ]]
  cp "$BATS_TEST_DIRNAME/../../packages/toolkit-agents-codex/agents/fast-worker.toml" "$H/.codex/agents/fast-worker.toml"
  cp "$H/.codex/agents/fast-worker.toml" "$H/.codex/agents/code-reviewer.toml"
  run "$AI" --generated-codex-agents codex "$H"
  [ "$status" -ne 0 ]
  [[ "$output" == *"code-reviewer.toml"* ]]
}

@test "codex: a symlinked agents dir or .codex dir fails" {
  codex_home
  mkdir -p "$BATS_TEST_TMPDIR/elsewhere"; echo x >"$BATS_TEST_TMPDIR/elsewhere/a.toml"
  mkdir -p "$H/.codex"; ln -s "$BATS_TEST_TMPDIR/elsewhere" "$H/.codex/agents"
  run "$AI" codex "$H"
  [ "$status" -ne 0 ]
  [[ "$output" == *"behind a symlink"* ]]
  rm -rf "$H"; codex_home
  rm -rf "$H/.codex"; mkdir -p "$BATS_TEST_TMPDIR/dotcodex/agents"; ln -s "$BATS_TEST_TMPDIR/dotcodex" "$H/.codex"
  run "$AI" codex "$H"
  [ "$status" -ne 0 ]
  [[ "$output" == *"behind a symlink"* ]]
}

@test "codex: a permission or traversal error fails instead of passing as empty" {
  [ "$(id -u)" -ne 0 ] || skip "root ignores directory permissions"
  codex_home
  mkdir -p "$H/.codex/agents/locked"
  chmod 000 "$H/.codex/agents/locked"
  run "$AI" codex "$H"
  chmod 755 "$H/.codex/agents/locked"
  [ "$status" -ne 0 ]
  [[ "$output" == *"scanning ~/.codex/agents failed"* ]]
  codex_home
  mkdir -p "$H/.codex/agents"; echo x >"$H/.codex/agents/a.toml"
  chmod 000 "$H/.codex"
  run "$AI" codex "$H"
  chmod 755 "$H/.codex"
  [ "$status" -ne 0 ]
}

@test "codex negative control: a clean home passes first, then the agents package deployed to codex fails and names the file" {
  codex_home
  run "$AI" codex "$H"
  [ "$status" -eq 0 ] || { echo "clean home did not pass: $output" >&2; return 1; }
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

@test "an apm log passes with an unrelated OpenCode agent line and fails on the quoted load-time diagnostic" {
  opencode_home
  echo "  |-- 16 OpenCode agent files integrated -> .config/opencode/agents/" >"$BATS_TEST_TMPDIR/apm.log"
  run "$AI" opencode "$H" "$BATS_TEST_TMPDIR/apm.log"
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  echo "  [!] agents/foo.md: OpenCode will reject this agent at load time. tools must be a mapping" >"$BATS_TEST_TMPDIR/apm.log"
  run "$AI" opencode "$H" "$BATS_TEST_TMPDIR/apm.log"
  [ "$status" -ne 0 ]
  [[ "$output" == *"OpenCode will reject"* ]]
}

@test "an apm log wraps its lines at 80 columns: a diagnostic split over two lines still fails the check" {
  opencode_home
  printf '%s\n' "  [!] agents/foo.md: OpenCode will reject this" "      agent at load time. tools must be a mapping" >"$BATS_TEST_TMPDIR/apm.log"
  run "$AI" opencode "$H" "$BATS_TEST_TMPDIR/apm.log"
  [ "$status" -ne 0 ]
  [[ "$output" == *"OpenCode will reject"* ]]
  printf '%s\n' "  [!] a.md: OpenCode will reject this agent at load time." "  [!] b.md: OpenCode will" "      reject this agent at" "      load time." >"$BATS_TEST_TMPDIR/apm.log"
  run "$AI" opencode "$H" "$BATS_TEST_TMPDIR/apm.log"
  [ "$status" -ne 0 ]
  [[ "$output" == *"2 agent(s)"* ]]
}

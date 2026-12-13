---
name: cleanup-agent-worktree
description: Remove Agent Worktree
user-invocable: true
---

# /cleanup-agent-worktree - Remove Agent Worktree

Removes a specific agent worktree and its branch.

## Usage

```bash
/cleanup-agent-worktree {timestamp}
/cleanup-agent-worktree {timestamp} --force
```

## Implementation

```bash
#!/bin/bash

AGENT_ID="$1"
FORCE="$2"

if [ -z "$AGENT_ID" ]; then
    echo "Agent ID required"
    echo "Usage: /cleanup-agent-worktree {timestamp} [--force]"
    exit 1
fi

# Source utilities
# Resolve the installed spawn-agent scripts by absolute path; cwd stays the project directory
SPAWN_SCRIPTS=$(for r in "${AGENT_HOME:-$HOME/.claude}/skills" "$HOME/.agents/skills" "$HOME/.codex/skills" "$HOME/.config/opencode/skills" "$HOME/.gemini/antigravity-cli/skills" .claude/skills .agents/skills; do [ -f "$r/spawn-agent/scripts/spawn-agent-lib.sh" ] && { echo "$(cd "$r" && pwd)/spawn-agent/scripts"; break; }; done)
[ -d "$SPAWN_SCRIPTS" ] || { echo "spawn-agent skill not installed: apm install -g stevengonsalvez/plugly-toolkit" >&2; exit 1; }
source "$SPAWN_SCRIPTS/git-worktree-utils.sh"

# Cleanup worktree
if [ "$FORCE" = "--force" ]; then
    cleanup_agent_worktree "$AGENT_ID" true
else
    cleanup_agent_worktree "$AGENT_ID" false
fi
```

---
name: merge-agent-work
description: Merge Agent Branch
user-invocable: true
---

# /merge-agent-work - Merge Agent Branch

Merges an agent's branch into the current branch.

## Usage

```bash
/merge-agent-work {timestamp}
```

## Implementation

```bash
#!/bin/bash

AGENT_ID="$1"

if [ -z "$AGENT_ID" ]; then
    echo "Agent ID required"
    echo "Usage: /merge-agent-work {timestamp}"
    exit 1
fi

# Source utilities
# Resolve the installed spawn-agent scripts by absolute path; cwd stays the project directory
SPAWN_SCRIPTS=$(for r in "${AGENT_HOME:-$HOME/.claude}/skills" "$HOME/.agents/skills" "$HOME/.codex/skills" "$HOME/.config/opencode/skills" "$HOME/.gemini/antigravity-cli/skills" .claude/skills .agents/skills; do [ -f "$r/spawn-agent/scripts/spawn-agent-lib.sh" ] && { echo "$(cd "$r" && pwd)/spawn-agent/scripts"; break; }; done)
[ -d "$SPAWN_SCRIPTS" ] || { echo "spawn-agent skill not installed: apm install -g stevengonsalvez/plugly-toolkit" >&2; exit 1; }
source "$SPAWN_SCRIPTS/git-worktree-utils.sh"

# Merge agent work
merge_agent_work "$AGENT_ID"
```

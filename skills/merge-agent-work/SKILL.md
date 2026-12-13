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
AGENT_HOME="${AGENT_HOME:-$(h=; if [ -n "${CLAUDECODE:-}${CLAUDE_CODE_ENTRYPOINT:-}" ]; then h="${CLAUDE_CONFIG_DIR:-$HOME/.claude}"; elif [ -n "${CODEX_HOME:-}${CODEX_SANDBOX:-}${CODEX_THREAD_ID:-}${CODEX_COMPANION_SESSION_ID:-}" ]; then h="${CODEX_HOME:-$HOME/.codex}"; elif [ -n "${AGY_HOME:-}${AGY_SESSION:-}" ]; then h="${AGY_HOME:-$HOME/.gemini/antigravity-cli}"; elif [ -n "${GEMINI_CLI:-}" ]; then h="$HOME/.gemini"; elif [ -n "${COPILOT_CLI:-}${COPILOT_HOME:-}" ]; then h="${COPILOT_HOME:-$HOME/.copilot}"; elif [ -n "${OPENCODE:-}" ]; then h="${XDG_CONFIG_HOME:-$HOME/.config}/opencode"; fi; case "$h" in ""|/*) for r in "${h:-$HOME/.agents}" "$HOME/.agents"; do for f in "$r"/skills/*/SKILL.md; do [ -f "$f" ] && { echo "$r"; break 2; }; done; done;; esac)}"
case "$AGENT_HOME" in /*) ;; *) echo "AGENT_HOME must be the absolute config dir of the active harness (unset or relative: '${AGENT_HOME:-}'): set it" >&2; return 1 2>/dev/null || exit 1;; esac
SPAWN_SCRIPTS=$(for r in "${AGENT_HOME:-$HOME/.claude}/skills" "$HOME/.agents/skills" "$HOME/.codex/skills" "$HOME/.config/opencode/skills" "$HOME/.gemini/antigravity-cli/skills"; do [ -f "$r/spawn-agent/scripts/spawn-agent-lib.sh" ] && { echo "$(cd "$r" && pwd)/spawn-agent/scripts"; break; }; done)
[ -d "$SPAWN_SCRIPTS" ] || { echo "spawn-agent skill not installed: apm install -g stevengonsalvez/plugly-toolkit" >&2; exit 1; }
source "$SPAWN_SCRIPTS/git-worktree-utils.sh"

# Merge agent work
merge_agent_work "$AGENT_ID"
```

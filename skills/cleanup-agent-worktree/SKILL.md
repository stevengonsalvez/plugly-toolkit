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
AGENT_HOME_ENV="${AGENT_HOME:-}"; AGENT_HOME="$(h=; if [ -n "${CLAUDECODE:-}${CLAUDE_CODE_ENTRYPOINT:-}" ]; then h="${CLAUDE_CONFIG_DIR:-$HOME/.claude}"; elif [ -n "${CODEX_SANDBOX:-}${CODEX_THREAD_ID:-}${CODEX_COMPANION_SESSION_ID:-}" ]; then h="${CODEX_HOME:-$HOME/.codex}"; elif [ -n "${AGY_SESSION:-}" ]; then h="${AGY_HOME:-$HOME/.gemini/antigravity-cli}"; elif [ -n "${GEMINI_CLI:-}" ]; then h="${GEMINI_CLI_HOME:-$HOME/.gemini}"; elif [ -n "${COPILOT_CLI:-}" ]; then h="${COPILOT_HOME:-$HOME/.copilot}"; elif [ -n "${OPENCODE:-}" ]; then h="${XDG_CONFIG_HOME:-$HOME/.config}/opencode"; fi; case "${h:-$HOME/.agents}" in /*) echo "${h:-$HOME/.agents}";; esac)"
case "$AGENT_HOME" in /*) ;; *) echo "AGENT_HOME must be the absolute config dir of the active harness (unset or relative: '${AGENT_HOME:-}'): set it" >&2; return 1 2>/dev/null || exit 1;; esac; [ -z "$AGENT_HOME_ENV" ] || [ "$AGENT_HOME_ENV" = "$AGENT_HOME" ] || { echo "AGENT_HOME ($AGENT_HOME_ENV) is not the active harness dir ($AGENT_HOME): refusing" >&2; return 1 2>/dev/null || exit 1; }; case "$(cd "$AGENT_HOME" 2>/dev/null && pwd -P)/" in "$(pwd -P)"/*) [ "$(pwd -P)" = "$(cd "$HOME" && pwd -P)" ] || { echo "AGENT_HOME is inside the working directory: refusing to run skill code from the workspace" >&2; return 1 2>/dev/null || exit 1; };; esac
SPAWN_SCRIPTS=$(for r in "$AGENT_HOME/skills" "$HOME/.agents/skills"; do f=$(readlink -f "$r/spawn-agent/scripts/spawn-agent-lib.sh" 2>/dev/null) && rr=$(readlink -f "$r" 2>/dev/null) && [ -f "$f" ] && case "$f" in "$rr"/*) echo "${f%/*}"; break;; esac; done)
[ -d "$SPAWN_SCRIPTS" ] || { echo "spawn-agent skill not installed: apm install -g stevengonsalvez/plugly-toolkit" >&2; exit 1; }
source "$SPAWN_SCRIPTS/git-worktree-utils.sh"

# Cleanup worktree
if [ "$FORCE" = "--force" ]; then
    cleanup_agent_worktree "$AGENT_ID" true
else
    cleanup_agent_worktree "$AGENT_ID" false
fi
```

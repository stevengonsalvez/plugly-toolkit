# Reflections Index

Cross-project learnings extracted from Claude Code sessions via the `/reflect` command.

## Setup

> `$AGENT_HOME` is this harness's user-level config directory. Commands below resolve it when unset from the active harness's session marker (Claude, Codex, Antigravity, Gemini, Copilot or OpenCode; `~/.agents` when none), and look for installed skills only in `$AGENT_HOME/skills` and `~/.agents/skills`. `AGENT_HOME` is honoured only when it is that same directory, and never the working directory or inside it; each helper is resolved with `readlink -f` and must sit inside its canonical skills root.

1. Copy `session/reflect-state.yaml` to `$AGENT_HOME/session/reflect-state.yaml`
2. Set `auto_reflect: true` to enable automatic reflection on context limit
3. Run `/reflect on` in a Claude Code session to enable

## Recent Reflections

<!-- Auto-updated by reflect agent -->

## Statistics

- Total Reflections: 0
- Total Signals: 0
- Acceptance Rate: N/A

## By Project

<!-- Links to project-specific reflections -->

## By Agent

<!-- Links to per-agent learning files -->
| Agent | Learnings | Last Updated |
|-------|-----------|--------------|
| - | - | - |

## Storage Structure

```
# Project-level (versioned with repo)
<project-agent-dir>/reflections/
├── 2026-01-18_10-30-00.md
├── 2026-01-18_14-45-00.md
├── index.md
└── skills/
    └── {skill-name}/SKILL.md

# Global (cross-project)
$AGENT_HOME/reflections/
├── by-project/{project}/
├── by-agent/{agent}/learnings.md
├── index.md
└── metrics.yaml
```

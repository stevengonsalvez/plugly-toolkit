---
name: token-usage
description: 'Show Claude Code token usage across sessions — daily, weekly, per-project, and per-session breakdowns. Parses the session transcripts under the harness projects directory (projects/**/*.jsonl) for consumption data. Use when the user asks about token usage, costs, how many tokens were used, session statistics, or wants a usage report.'
user-invocable: true
argument-hint: "[--days N] [--since YYYY-MM-DD] [--project NAME]"
---

# Token Usage

> `$AGENT_HOME` is this harness's user-level config directory. Commands below resolve it when unset from the active harness's session marker (Claude, Codex, Antigravity, Gemini, Copilot or OpenCode; `~/.agents` when none), and look for installed skills only in `$AGENT_HOME/skills` and `~/.agents/skills`. `AGENT_HOME` is honoured only when it is that same directory, and never the working directory or inside it; each helper is resolved with `readlink -f` and must sit inside its canonical skills root.

> Scripts run by absolute path from the installed skill directory (`$SKILL_DIR`), so the working directory stays where the user is.

Analyze Claude Code token consumption across all sessions.

## How to Run

**IMPORTANT: Always use `--format markdown` and display the full output directly to the user as markdown tables. Do NOT summarize or truncate.**

Run the script and display the FULL output as-is:

```bash
AGENT_HOME_ENV="${AGENT_HOME:-}"; AGENT_HOME="$(h=; if [ -n "${CLAUDECODE:-}${CLAUDE_CODE_ENTRYPOINT:-}" ]; then h="${CLAUDE_CONFIG_DIR:-$HOME/.claude}"; elif [ -n "${CODEX_SANDBOX:-}${CODEX_THREAD_ID:-}${CODEX_COMPANION_SESSION_ID:-}" ]; then h="${CODEX_HOME:-$HOME/.codex}"; elif [ -n "${AGY_SESSION:-}" ]; then h="${AGY_HOME:-$HOME/.gemini/antigravity-cli}"; elif [ -n "${GEMINI_CLI:-}" ]; then h="${GEMINI_CLI_HOME:-$HOME/.gemini}"; elif [ -n "${COPILOT_CLI:-}" ]; then h="${COPILOT_HOME:-$HOME/.copilot}"; elif [ -n "${OPENCODE:-}" ]; then h="${XDG_CONFIG_HOME:-$HOME/.config}/opencode"; fi; case "${h:-$HOME/.agents}" in /*) echo "${h:-$HOME/.agents}";; esac)"
case "$AGENT_HOME" in /*) ;; *) echo "AGENT_HOME must be the absolute config dir of the active harness (unset or relative: '${AGENT_HOME:-}'): set it" >&2; return 1 2>/dev/null || exit 1;; esac; [ -z "$AGENT_HOME_ENV" ] || [ "$AGENT_HOME_ENV" = "$AGENT_HOME" ] || { echo "AGENT_HOME ($AGENT_HOME_ENV) is not the active harness dir ($AGENT_HOME): refusing" >&2; return 1 2>/dev/null || exit 1; }; case "$(cd "$AGENT_HOME" 2>/dev/null && pwd -P)/" in "$(pwd -P)"/*) [ "$(pwd -P)" = "$(cd "$HOME" && pwd -P)" ] || { echo "AGENT_HOME is inside the working directory: refusing to run skill code from the workspace" >&2; return 1 2>/dev/null || exit 1; };; esac
SKILL_DIR=$(for r in "$AGENT_HOME/skills" "$HOME/.agents/skills"; do f=$(readlink -f "$r/token-usage/SKILL.md" 2>/dev/null) && rr=$(readlink -f "$r" 2>/dev/null) && [ -f "$f" ] && case "$f" in "$rr"/*) echo "${f%/*}"; break;; esac; done)
[ -f "$SKILL_DIR/SKILL.md" ] || { echo "token-usage skill not found at $SKILL_DIR" >&2; return 1 2>/dev/null || exit 1; }
python3 "$SKILL_DIR/scripts/token_usage.py" --format markdown [ARGS]
```

Pass through any user-provided arguments (--days, --since, --project, --top-sessions).

### Examples

```bash
AGENT_HOME_ENV="${AGENT_HOME:-}"; AGENT_HOME="$(h=; if [ -n "${CLAUDECODE:-}${CLAUDE_CODE_ENTRYPOINT:-}" ]; then h="${CLAUDE_CONFIG_DIR:-$HOME/.claude}"; elif [ -n "${CODEX_SANDBOX:-}${CODEX_THREAD_ID:-}${CODEX_COMPANION_SESSION_ID:-}" ]; then h="${CODEX_HOME:-$HOME/.codex}"; elif [ -n "${AGY_SESSION:-}" ]; then h="${AGY_HOME:-$HOME/.gemini/antigravity-cli}"; elif [ -n "${GEMINI_CLI:-}" ]; then h="${GEMINI_CLI_HOME:-$HOME/.gemini}"; elif [ -n "${COPILOT_CLI:-}" ]; then h="${COPILOT_HOME:-$HOME/.copilot}"; elif [ -n "${OPENCODE:-}" ]; then h="${XDG_CONFIG_HOME:-$HOME/.config}/opencode"; fi; case "${h:-$HOME/.agents}" in /*) echo "${h:-$HOME/.agents}";; esac)"
case "$AGENT_HOME" in /*) ;; *) echo "AGENT_HOME must be the absolute config dir of the active harness (unset or relative: '${AGENT_HOME:-}'): set it" >&2; return 1 2>/dev/null || exit 1;; esac; [ -z "$AGENT_HOME_ENV" ] || [ "$AGENT_HOME_ENV" = "$AGENT_HOME" ] || { echo "AGENT_HOME ($AGENT_HOME_ENV) is not the active harness dir ($AGENT_HOME): refusing" >&2; return 1 2>/dev/null || exit 1; }; case "$(cd "$AGENT_HOME" 2>/dev/null && pwd -P)/" in "$(pwd -P)"/*) [ "$(pwd -P)" = "$(cd "$HOME" && pwd -P)" ] || { echo "AGENT_HOME is inside the working directory: refusing to run skill code from the workspace" >&2; return 1 2>/dev/null || exit 1; };; esac
SKILL_DIR=$(for r in "$AGENT_HOME/skills" "$HOME/.agents/skills"; do f=$(readlink -f "$r/token-usage/SKILL.md" 2>/dev/null) && rr=$(readlink -f "$r" 2>/dev/null) && [ -f "$f" ] && case "$f" in "$rr"/*) echo "${f%/*}"; break;; esac; done)
[ -f "$SKILL_DIR/SKILL.md" ] || { echo "token-usage skill not found at $SKILL_DIR" >&2; return 1 2>/dev/null || exit 1; }
# All time usage
python3 "$SKILL_DIR/scripts/token_usage.py" --format markdown

# Last 7 days
python3 "$SKILL_DIR/scripts/token_usage.py" --days 7 --format markdown

# Since a specific date
python3 "$SKILL_DIR/scripts/token_usage.py" --since 2026-04-01 --format markdown

# Filter to a specific project
python3 "$SKILL_DIR/scripts/token_usage.py" --project shotclubhouse --format markdown

# Top 20 costliest sessions
python3 "$SKILL_DIR/scripts/token_usage.py" --days 30 --top-sessions 20 --format markdown

# JSON output (for piping to jq)
python3 "$SKILL_DIR/scripts/token_usage.py" --format json | jq '.grand_total'
```

## Display Instructions

After running the script:
1. **Show the ENTIRE markdown output** directly in your response — do not hide it behind a Bash tool call
2. The output is already formatted as markdown tables — just paste it verbatim
3. Do NOT add your own summary or interpretation unless the user asks for one
4. If the output is long, show all of it — the user wants to see the full report

## CLI Flags

| Flag | Description | Default |
|------|-------------|---------|
| `--days N` | Only include last N days | All time |
| `--since YYYY-MM-DD` | Only include since this date | All time |
| `--project NAME` | Filter to project (substring match) | All projects |
| `--top-sessions N` | Number of top sessions to show | 10 |
| `--format text\|markdown\|json` | Output format | text |
| `--projects-dir PATH` | Override projects directory | `$AGENT_HOME/projects` |

## Data Source

Parses `$AGENT_HOME/projects/**/*.jsonl` — Claude Code's session transcript files. Each `assistant` message contains a `usage` block with `input_tokens`, `cache_creation_input_tokens`, `cache_read_input_tokens`, and `output_tokens`.

## Integration with ainb-tui

The ainb-tui has a built-in Usage Analytics screen (press `i` from home screen or select "Stats" in the sidebar) that provides the same data with a visual bar chart and provider selector. This skill is the CLI-only alternative.

## Notes

- Token counts are RAW — they don't map directly to cost since cache reads are heavily discounted and different models have different pricing
- The script is pure Python 3 with no external dependencies (uses only stdlib)
- For cost estimates, multiply by model-specific per-token pricing from Anthropic's pricing page

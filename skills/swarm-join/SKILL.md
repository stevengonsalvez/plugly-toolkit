---
name: swarm-join
description: Join an existing swarm team as a worker agent
user-invocable: true
---

# /swarm-join

> `$AGENT_HOME` is this harness's user-level config directory. Commands below resolve it when unset from the active harness's session marker (Claude, Codex, Antigravity, Gemini, Copilot or OpenCode; `~/.agents` when none), and look for installed skills only in `$AGENT_HOME/skills` and `~/.agents/skills`. `AGENT_HOME` is honoured only when it is that same directory, and never the working directory or inside it; each helper is resolved with `readlink -f` and must sit inside its canonical skills root.

Join an existing swarm team as a worker agent.

## Usage

```bash
/swarm-join <team-id> --as <agent-name>
```

## Arguments

| Argument | Required | Description |
|----------|----------|-------------|
| `<team-id>` | Yes | The swarm team ID to join (e.g., `swarm-1738585396`) |
| `--as` | Yes | Agent name to use (e.g., `agent-3`) |

## Process

When you receive this command:

1. **Parse Arguments**
   ```bash
   TEAM_ID="$1"        # First positional argument
   AGENT_NAME="$2"     # Value after --as
   ```

2. **Validate Team Exists**
   ```bash
   # Resolve the installed swarm lib by absolute path; cwd stays the project directory
   AGENT_HOME_ENV="${AGENT_HOME:-}"; AGENT_HOME="$(h=; if [ -n "${CLAUDECODE:-}${CLAUDE_CODE_ENTRYPOINT:-}" ]; then h="${CLAUDE_CONFIG_DIR:-$HOME/.claude}"; elif [ -n "${CODEX_SANDBOX:-}${CODEX_THREAD_ID:-}${CODEX_COMPANION_SESSION_ID:-}" ]; then h="${CODEX_HOME:-$HOME/.codex}"; elif [ -n "${AGY_SESSION:-}" ]; then h="${AGY_HOME:-$HOME/.gemini/antigravity-cli}"; elif [ -n "${GEMINI_CLI:-}" ]; then h="${GEMINI_CLI_HOME:-$HOME/.gemini}"; elif [ -n "${COPILOT_CLI:-}" ]; then h="${COPILOT_HOME:-$HOME/.copilot}"; elif [ -n "${OPENCODE:-}" ]; then h="${XDG_CONFIG_HOME:-$HOME/.config}/opencode"; fi; case "${h:-$HOME/.agents}" in /*) echo "${h:-$HOME/.agents}";; esac)"
   case "$AGENT_HOME" in /*) ;; *) echo "AGENT_HOME must be the absolute config dir of the active harness (unset or relative: '${AGENT_HOME:-}'): set it" >&2; return 1 2>/dev/null || exit 1;; esac; [ -z "$AGENT_HOME_ENV" ] || [ "$AGENT_HOME_ENV" = "$AGENT_HOME" ] || { echo "AGENT_HOME ($AGENT_HOME_ENV) is not the active harness dir ($AGENT_HOME): refusing" >&2; return 1 2>/dev/null || exit 1; }; case "$(cd "$AGENT_HOME" 2>/dev/null && pwd -P)/" in "$(pwd -P)"/*) [ "$(pwd -P)" = "$(cd "$HOME" && pwd -P)" ] || { echo "AGENT_HOME is inside the working directory: refusing to run skill code from the workspace" >&2; return 1 2>/dev/null || exit 1; };; esac
   SWARM_LIB=$(for r in "$AGENT_HOME/skills" "$HOME/.agents/skills"; do f=$(readlink -f "$r/swarm-orchestration/scripts/swarm-lib.sh" 2>/dev/null) && rr=$(readlink -f "$r" 2>/dev/null) && [ -f "$f" ] && case "$f" in "$rr"/*) echo "$f"; break;; esac; done)
   [ -f "$SWARM_LIB" ] || { echo "swarm-orchestration skill not installed: apm install -g stevengonsalvez/plugly-toolkit" >&2; exit 1; }
   source "$SWARM_LIB"

   if ! swarm_get_team "$TEAM_ID" > /dev/null 2>&1; then
     echo "Error: Team $TEAM_ID not found"
     echo "Available teams:"
     swarm_list_teams
     exit 1
   fi
   ```

3. **Check Capacity**
   ```bash
   TEAM_JSON=$(swarm_get_team "$TEAM_ID")
   MAX_MEMBERS=$(echo "$TEAM_JSON" | jq -r '.config.max_members')
   CURRENT_COUNT=$(echo "$TEAM_JSON" | jq -r '.members | length')

   if [ "$CURRENT_COUNT" -ge "$MAX_MEMBERS" ]; then
     echo "Error: Team at max capacity ($MAX_MEMBERS members)"
     exit 1
   fi
   ```

4. **Check Name Availability**
   ```bash
   if echo "$TEAM_JSON" | jq -e ".members[] | select(.name == \"$AGENT_NAME\")" > /dev/null; then
     echo "Error: Agent name '$AGENT_NAME' already in use"
     exit 1
   fi
   ```

5. **Spawn Agent**
   ```bash
   AGENT_SESSION=$(swarm_spawn_agent "$TEAM_ID" "$AGENT_NAME")
   echo "Joined team as: $AGENT_NAME"
   echo "Session: $AGENT_SESSION"
   ```

6. **Notify Leader**
   ```bash
   swarm_send_message "$TEAM_ID" "$AGENT_NAME" "leader" "status" \
     '{"event": "joined", "message": "Agent '"$AGENT_NAME"' joined the team"}'
   ```

7. **Report**
   ```bash
   echo ""
   echo "========================================"
   echo "Joined Swarm: $TEAM_ID"
   echo "========================================"
   echo "Agent Name: $AGENT_NAME"
   echo "Session: $AGENT_SESSION"
   echo ""
   echo "Your inbox: $SWARM_BASE_DIR/$TEAM_ID/inbox/$AGENT_NAME.jsonl"
   echo ""
   echo "Commands:"
   echo "  Check inbox:    /swarm-inbox"
   echo "  Send to leader: /swarm-inbox --to leader --msg \"message\""
   echo "  Team status:    /swarm-status $TEAM_ID"
   echo "========================================"
   ```

## Example

```bash
AGENT_HOME_ENV="${AGENT_HOME:-}"; AGENT_HOME="$(h=; if [ -n "${CLAUDECODE:-}${CLAUDE_CODE_ENTRYPOINT:-}" ]; then h="${CLAUDE_CONFIG_DIR:-$HOME/.claude}"; elif [ -n "${CODEX_SANDBOX:-}${CODEX_THREAD_ID:-}${CODEX_COMPANION_SESSION_ID:-}" ]; then h="${CODEX_HOME:-$HOME/.codex}"; elif [ -n "${AGY_SESSION:-}" ]; then h="${AGY_HOME:-$HOME/.gemini/antigravity-cli}"; elif [ -n "${GEMINI_CLI:-}" ]; then h="${GEMINI_CLI_HOME:-$HOME/.gemini}"; elif [ -n "${COPILOT_CLI:-}" ]; then h="${COPILOT_HOME:-$HOME/.copilot}"; elif [ -n "${OPENCODE:-}" ]; then h="${XDG_CONFIG_HOME:-$HOME/.config}/opencode"; fi; case "${h:-$HOME/.agents}" in /*) echo "${h:-$HOME/.agents}";; esac)"
case "$AGENT_HOME" in /*) ;; *) echo "AGENT_HOME must be the absolute config dir of the active harness (unset or relative: '${AGENT_HOME:-}'): set it" >&2; return 1 2>/dev/null || exit 1;; esac; [ -z "$AGENT_HOME_ENV" ] || [ "$AGENT_HOME_ENV" = "$AGENT_HOME" ] || { echo "AGENT_HOME ($AGENT_HOME_ENV) is not the active harness dir ($AGENT_HOME): refusing" >&2; return 1 2>/dev/null || exit 1; }; case "$(cd "$AGENT_HOME" 2>/dev/null && pwd -P)/" in "$(pwd -P)"/*) [ "$(pwd -P)" = "$(cd "$HOME" && pwd -P)" ] || { echo "AGENT_HOME is inside the working directory: refusing to run skill code from the workspace" >&2; return 1 2>/dev/null || exit 1; };; esac
# Join an existing team as agent-3
/swarm-join swarm-1738585396 --as agent-3

# List available teams first
# Resolve the installed swarm lib by absolute path; cwd stays the project directory
SWARM_LIB=$(for r in "$AGENT_HOME/skills" "$HOME/.agents/skills"; do f=$(readlink -f "$r/swarm-orchestration/scripts/swarm-lib.sh" 2>/dev/null) && rr=$(readlink -f "$r" 2>/dev/null) && [ -f "$f" ] && case "$f" in "$rr"/*) echo "$f"; break;; esac; done)
[ -f "$SWARM_LIB" ] || { echo "swarm-orchestration skill not installed: apm install -g stevengonsalvez/plugly-toolkit" >&2; exit 1; }
bash "$SWARM_LIB" list-teams
```

## Post-Join Behavior

After joining, the agent should:

1. **Poll Inbox** - Check for task assignments every 5 seconds
2. **Report Ready** - Notify leader you're available for work
3. **Wait for Assignment** - Leader will send task via inbox

## Agent Responsibilities

As a team member, you must:

1. **Monitor Your Inbox**
   ```bash
   # Your inbox location
   $SWARM_BASE_DIR/{team-id}/inbox/{agent-name}.jsonl
   ```

2. **Execute Assigned Tasks**
   - Tasks arrive as inbox messages with type `task`
   - Claim in Beads: `bd update <task-id> --assignee <agent-name> --status in_progress`

3. **Report Progress**
   - Send status updates to leader at key milestones
   - Use `/swarm-inbox --to leader --msg "..."` or library function

4. **Handle Completion**
   - Close task in Beads: `bd close <task-id> --reason "Done"`
   - Notify leader of completion
   - Wait for next assignment

## Error Handling

| Error | Resolution |
|-------|------------|
| Team not found | Check team ID with `swarm_list_teams` |
| At max capacity | Wait for a slot or increase max_members in team.json |
| Name already used | Choose a different agent name |
| Session conflict | An agent with this name may still be running |

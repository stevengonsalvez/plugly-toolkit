---
name: swarm-inbox
description: Read and send inter-agent messages within a swarm team
user-invocable: true
---

# /swarm-inbox

> `$AGENT_HOME` is this harness's user-level config directory. Commands below resolve it when unset from the active harness's session marker (Claude, Codex, Antigravity, Gemini, Copilot or OpenCode; `~/.agents` when none), and look for installed skills only in `$AGENT_HOME/skills` and `~/.agents/skills`. `AGENT_HOME` is honoured only when it is that same directory, and never the working directory or inside it; each helper is resolved with `readlink -f` and must sit inside its canonical skills root.

Read your inbox or send messages to other team members.

## Usage

```bash
# Read your messages
/swarm-inbox

# Read with options
/swarm-inbox --last 10

# Send a message
/swarm-inbox --to <agent> --msg "message"

# Broadcast to all
/swarm-inbox --broadcast --msg "message"
```

## Arguments

| Argument | Description |
|----------|-------------|
| (none) | Read all messages in your inbox |
| `--last N` | Read only the last N messages |
| `--to <agent>` | Send message to specific agent (leader, agent-1, etc.) |
| `--msg "text"` | Message content |
| `--type <type>` | Message type (default: status) |
| `--broadcast` | Send to all team members |

## Message Types

| Type | Usage |
|------|-------|
| `task` | Assign work to an agent |
| `status` | Progress update |
| `handoff` | Pass work to another agent |
| `help` | Request assistance |
| `complete` | Task completion notification |
| `broadcast` | Message to all members |
| `shutdown` | Graceful termination request |

## Process

### Reading Inbox

When you receive `/swarm-inbox` (no send args):

1. **Detect Current Context**
   ```bash
   # Find which team and agent you are
   # This should be set in your session context
   TEAM_ID="$CURRENT_SWARM_TEAM"
   AGENT_NAME="$CURRENT_SWARM_AGENT"

   # Or detect from environment/session name
   SESSION_NAME=$(tmux display-message -p '#S' 2>/dev/null || echo "")
   if [[ "$SESSION_NAME" =~ ^swarm-([0-9]+)-(.+)$ ]]; then
     TEAM_ID="swarm-${BASH_REMATCH[1]}"
     AGENT_NAME="${BASH_REMATCH[2]}"
   fi
   ```

2. **Read Messages**
   ```bash
   # Resolve the installed swarm lib by absolute path; cwd stays the project directory
   AGENT_HOME_ENV="${AGENT_HOME:-}"; AGENT_HOME="$(h=; if [ -n "${CLAUDECODE:-}${CLAUDE_CODE_ENTRYPOINT:-}" ]; then h="${CLAUDE_CONFIG_DIR:-$HOME/.claude}"; elif [ -n "${CODEX_SANDBOX:-}${CODEX_THREAD_ID:-}${CODEX_COMPANION_SESSION_ID:-}" ]; then h="${CODEX_HOME:-$HOME/.codex}"; elif [ -n "${AGY_SESSION:-}" ]; then h="${AGY_HOME:-$HOME/.gemini/antigravity-cli}"; elif [ -n "${GEMINI_CLI:-}" ]; then h="${GEMINI_CLI_HOME:-$HOME/.gemini}"; elif [ -n "${COPILOT_CLI:-}" ]; then h="${COPILOT_HOME:-$HOME/.copilot}"; elif [ -n "${OPENCODE:-}" ]; then h="${XDG_CONFIG_HOME:-$HOME/.config}/opencode"; fi; case "${h:-$HOME/.agents}" in /*) echo "${h:-$HOME/.agents}";; esac)"
   case "$AGENT_HOME" in /*) ;; *) echo "AGENT_HOME must be the absolute config dir of the active harness (unset or relative: '${AGENT_HOME:-}'): set it" >&2; return 1 2>/dev/null || exit 1;; esac; [ -z "$AGENT_HOME_ENV" ] || [ "$AGENT_HOME_ENV" = "$AGENT_HOME" ] || { echo "AGENT_HOME ($AGENT_HOME_ENV) is not the active harness dir ($AGENT_HOME): refusing" >&2; return 1 2>/dev/null || exit 1; }; case "$(cd "$AGENT_HOME" 2>/dev/null && pwd -P)/" in "$(pwd -P)"/*) [ "$(pwd -P)" = "$(cd "$HOME" && pwd -P)" ] || { echo "AGENT_HOME is inside the working directory: refusing to run skill code from the workspace" >&2; return 1 2>/dev/null || exit 1; };; esac
   SWARM_LIB=$(for r in "$AGENT_HOME/skills" "$HOME/.agents/skills"; do f=$(readlink -f "$r/swarm-orchestration/scripts/swarm-lib.sh" 2>/dev/null) && rr=$(readlink -f "$r" 2>/dev/null) && [ -f "$f" ] && case "$f" in "$rr"/*) echo "$f"; break;; esac; done)
   [ -f "$SWARM_LIB" ] || { echo "swarm-orchestration skill not installed: apm install -g stevengonsalvez/plugly-toolkit" >&2; exit 1; }
   source "$SWARM_LIB"

   MESSAGES=$(swarm_read_inbox "$TEAM_ID" "$AGENT_NAME" --last 20)

   if [ "$(echo "$MESSAGES" | jq 'length')" -eq 0 ]; then
     echo "No messages in inbox"
   else
     echo "=== Inbox: $AGENT_NAME ==="
     echo "$MESSAGES" | jq -r '.[] | "[\(.ts | split("T")[1] | split("+")[0])] \(.from) -> \(.type): \(.payload | tostring)"'
   fi
   ```

### Sending Messages

When you receive `/swarm-inbox --to <agent> --msg "text"`:

1. **Parse Arguments**
   ```bash
   TO_AGENT="agent-1"  # from --to
   MESSAGE="Task complete, ready for review"  # from --msg
   MSG_TYPE="${TYPE:-status}"  # from --type or default
   ```

2. **Construct Payload**
   ```bash
   # For simple text messages
   PAYLOAD=$(jq -n --arg msg "$MESSAGE" '{message: $msg}')

   # For task assignments (if type is task)
   # PAYLOAD='{"task_id": "bd-123", "action": "start", "context": "..."}'
   ```

3. **Send Message**
   ```bash
   swarm_send_message "$TEAM_ID" "$AGENT_NAME" "$TO_AGENT" "$MSG_TYPE" "$PAYLOAD"
   echo "Message sent to $TO_AGENT"
   ```

### Broadcasting

When you receive `/swarm-inbox --broadcast --msg "text"`:

```bash
PAYLOAD=$(jq -n --arg msg "$MESSAGE" '{message: $msg}')
swarm_broadcast "$TEAM_ID" "$AGENT_NAME" "broadcast" "$PAYLOAD"
echo "Broadcast sent to all team members"
```

## Example Output

### Reading Inbox
```
=== Inbox: agent-1 ===
[11:30:15] leader -> task: {"task_id":"bd-007","action":"start"}
[11:45:22] agent-2 -> handoff: {"task_id":"bd-007","context":"Backend complete"}
[11:50:00] leader -> status: {"message":"Keep up the good work!"}
```

### Sending Messages
```bash
# Simple progress update
/swarm-inbox --to leader --msg "Task bd-007 at 50% progress"

# Request help
/swarm-inbox --to leader --type help --msg "Blocked on API auth issue"

# Task handoff
/swarm-inbox --to agent-2 --type handoff --msg '{"task_id":"bd-007","context":"Frontend ready for integration"}'

# Broadcast announcement
/swarm-inbox --broadcast --msg "Taking 5 min break, will resume shortly"
```

## Message Format

Messages are stored as JSONL (one JSON object per line):

```json
{
  "ts": "2026-02-03T11:30:15+00:00",
  "from": "leader",
  "to": "agent-1",
  "type": "task",
  "payload": {
    "task_id": "bd-007",
    "action": "start",
    "context": "Implement user authentication endpoint"
  }
}
```

## Polling Workflow

Agents should poll their inbox regularly:

```bash
# Poll loop (conceptual - implement in agent behavior)
while true; do
  NEW_MESSAGES=$(swarm_read_inbox "$TEAM_ID" "$AGENT_NAME" --last 5)

  for msg in $(echo "$NEW_MESSAGES" | jq -c '.[]'); do
    TYPE=$(echo "$msg" | jq -r '.type')
    case $TYPE in
      task)
        # Handle task assignment
        ;;
      shutdown)
        # Graceful shutdown
        ;;
      *)
        # Log other messages
        ;;
    esac
  done

  sleep 5
done
```

## Files

| File | Description |
|------|-------------|
| `$SWARM_BASE_DIR/{team-id}/inbox/leader.jsonl` | Leader's inbox |
| `$SWARM_BASE_DIR/{team-id}/inbox/agent-1.jsonl` | Agent 1's inbox |
| `$SWARM_BASE_DIR/{team-id}/inbox/agent-N.jsonl` | Agent N's inbox |

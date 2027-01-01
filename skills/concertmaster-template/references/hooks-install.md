# Worker hooks: install guide (optional)

Optional. Only useful when the project runs a telemetry sink (a
mission-control style dashboard) and sets `cfg.telemetry.base_url`. The
concertmaster works without it: the tick reads Plugly directly. Nothing here is
installed by the template; installing is a separate, explicit step the owner
approves per host.

```text
┌─────────────┐ stdin JSON ┌───────────────────┐ org repo?  ┌────────────┐
│ Claude Code │───────────▶│ mc-worker-hook.sh │──── no ───▶│ exit 0     │
│ hook event  │            └─────────┬─────────┘            └────────────┘
└─────────────┘                      │ yes, detached
                                     ▼
                           ┌───────────────────┐ 2xx  ┌─────────────────┐
                           │ mc-emit.sh        │─────▶│ telemetry sink  │
                           │ outbox.jsonl      │◀─────│ (keeps on fail) │
                           └───────────────────┘      └─────────────────┘
```

Events: `SessionStart` (status `active`), `Stop` (status `idle`, a turn ended),
`Notification` (status `idle`, carries the notification text: a permission
prompt or "waiting for input"). Each sends one `/api/events` line and one
`/api/fleet/upsert` line. The fleet `agentId` is `<short-hostname>:<session_id>`.

Global hooks fire for every repo on a shared host. The hook exits silently
unless the session's cwd has an `origin` in `github.com/<cfg.github.org>/`
(case-insensitive, `cfg.github.exclude_repo_patterns` excluded), via
`cm_org_slug` in `lib.sh`, so every other repo emits nothing. It prints nothing
to stdout (SessionStart stdout would be injected into the session) and always
exits 0.

## Prerequisites per host

- `bash`, `git`, `jq`, `yq`, `curl` (macOS: `brew install jq yq`; system bash
  3.2 is fine).
- A project checkout on `main` to copy the scripts from.
- A sink token in the file named by `cfg.telemetry.token_file`, mode 600.
- The tenant id (`cfg.telemetry.tenant_id` or `MC_TENANT_ID`), if the sink
  needs one, and the project id (`cfg.telemetry.project_id` or `MC_PROJECT_ID`)
  when the token is project-bound.

## Settings snippet

> Claude's user-level `settings.json` lives in `$CLAUDE_CONFIG_DIR` (default `~/.claude`); the commands below resolve it from that, never from where the skills are installed.

The entries Claude's `settings.json` needs (merged, never replacing existing
hooks):

```json
{
  "hooks": {
    "SessionStart": [ { "hooks": [ { "type": "command", "command": "$HOME/.concertmaster/bin/mc-worker-hook.sh", "timeout": 10 } ] } ],
    "Stop":         [ { "hooks": [ { "type": "command", "command": "$HOME/.concertmaster/bin/mc-worker-hook.sh", "timeout": 10 } ] } ],
    "Notification": [ { "hooks": [ { "type": "command", "command": "$HOME/.concertmaster/bin/mc-worker-hook.sh", "timeout": 10 } ] } ]
  }
}
```

(Use your `cfg.state_dir` in place of `$HOME/.concertmaster` if it differs.)

Idempotent merge (backs up first, appends once, keeps every other hook):

```bash
S="${CLAUDE_CONFIG_DIR:-$HOME/.claude}/settings.json"
case "$S" in /*) ;; *) echo "CLAUDE_CONFIG_DIR must be absolute (got '$S')" >&2; return 1 2>/dev/null || exit 1;; esac
cp "$S" "$S.bak.$(date +%Y%m%d%H%M%S)"
jq --arg cmd '$HOME/.concertmaster/bin/mc-worker-hook.sh' '
  .hooks = (.hooks // {})
  | reduce ("SessionStart", "Stop", "Notification") as $e (.;
      .hooks[$e] = (
        ((.hooks[$e] // []) | map(select(([.hooks[]?.command] | index($cmd)) | not)))
        + [ { "hooks": [ { "type": "command", "command": $cmd, "timeout": 10 } ] } ]))
' "$S" > "$S.tmp" && mv "$S.tmp" "$S"
```

## Common install steps (run ON the host)

```bash
SRC=<project checkout on main>/.agents/skills/concertmaster
mkdir -p ~/.concertmaster/bin && chmod 700 ~/.concertmaster
cp "$SRC/scripts/lib.sh" "$SRC/scripts/mc-emit.sh" "$SRC/scripts/hooks/mc-worker-hook.sh" ~/.concertmaster/bin/
cp "$SRC/config.yaml" ~/.concertmaster/config.yaml   # lib.sh finds it as $CM_HOME/config.yaml
chmod 755 ~/.concertmaster/bin/*.sh
mkdir -p ~/.secrets && chmod 700 ~/.secrets          # token copied in separately, mode 600
grep -m1 '^MC_EMIT_VERSION=' ~/.concertmaster/bin/mc-emit.sh   # must be 3 or later; works on any copy
# (never run `--version` on an unknown copy: a v1 copy takes it as an event type and flushes)
# optional overrides, parsed (never sourced) by mc-emit.sh; a placeholder value is ignored:
#   printf 'MC_TENANT_ID=%s\nMC_BASE_URL=%s\nMC_PROJECT_ID=%s\n' "$TENANT_ID" "$BASE_URL" "$PROJECT_ID" > ~/.concertmaster/mc.env && chmod 600 ~/.concertmaster/mc.env
# then the settings merge above
```

Copying (not symlinking) keeps hooks working while the checkout switches
branches. Re-copy after the skill's scripts or config change on `main`, on every host:
the copies share `~/.concertmaster/outbox.jsonl`, and a copy older than
`MC_EMIT_VERSION` 2 POSTs `tenantId: null` and dead-letters lines a newer copy
kept (recover them with `mc-emit.sh --requeue-dead` once the tenant is set); one
older than 3 never sends a projectId, so a project-bound token answers 400 to
every event it flushes (same recovery once the project id is set: plain
`--requeue-dead` then takes those lines too, although that copy filled their tenant in).
`scripts/sync-from-toolkit.sh` does the copy for the skill tree; the installed
`~/.concertmaster/bin` copy is a separate `cp`.

## Per host

Fill one row per Plugly host (`plugly host list`) in the project's copy:

| host | how to get a shell | checkout to copy from | notes |
|---|---|---|---|
| `<home host>` | the concertmaster's own Plugly terminal | `<path>` | |
| `<remote host>` | `ssh <host>` or a Plugly terminal on it | `<path>` | copy the token with `scp -p`, then `chmod 600` |

On hosts whose checkouts sit idle, `git -C <checkout> pull --ff-only` first.

## Verify on each host (no real traffic needed for the filter)

```bash
H=~/.concertmaster/bin/mc-worker-hook.sh
# 1. repo outside the org: nothing queued
printf '{"hook_event_name":"Stop","cwd":"%s","session_id":"t1"}' "$HOME" | "$H"; sleep 2
wc -l ~/.concertmaster/outbox.jsonl 2>/dev/null || echo "no outbox: correct"
# 2. org repo: two lines, flushed on 2xx
printf '{"hook_event_name":"SessionStart","cwd":"%s","session_id":"t2","source":"startup"}' \
  <project checkout> | "$H"; sleep 6
wc -l ~/.concertmaster/outbox.jsonl 2>/dev/null || echo "outbox empty: both lines accepted"
```

A line still queued after step 2 means the sink refused it (or no base URL is
set): read it with `tail -1 ~/.concertmaster/outbox.jsonl`, and
`~/.concertmaster/bin/mc-emit.sh --flush` prints the HTTP code on stderr.

## Rollback

```bash
S="${CLAUDE_CONFIG_DIR:-$HOME/.claude}/settings.json"
case "$S" in /*) ;; *) echo "CLAUDE_CONFIG_DIR must be absolute (got '$S')" >&2; return 1 2>/dev/null || exit 1;; esac
cp "$S" "$S.bak.$(date +%Y%m%d%H%M%S)"
jq --arg cmd '$HOME/.concertmaster/bin/mc-worker-hook.sh' '
  .hooks |= with_entries(.value |= map(select(([.hooks[]?.command] | index($cmd)) | not)))
' "$S" > "$S.tmp" && mv "$S.tmp" "$S"
```

Queued lines in `~/.concertmaster/outbox.jsonl` are harmless and can be left or
deleted.

## The SendMessage guard

`scripts/hooks/msg-guard-hook.sh` is a separate PreToolUse hook, installed by the snippet in
`references/prompt-stalls.md` ("The SendMessage guard"). It needs two entries: PreToolUse with matcher
`SendMessage` and PostToolUse with matcher `Agent|Task` (`Task` is the tool's legacy name). The PostToolUse `Agent` call records the subagent names this
session spawned, and `SendMessage` to a plain name is allowed only for one of them. Without the PostToolUse entry
every named subagent is denied.

## The no-menu hook

`scripts/hooks/no-menu-hook.sh` is a PreToolUse hook with matcher `AskUserQuestion`. With `owner.asks: page` in the
config it refuses the question menu and tells the agent to run `scripts/owner-ask.sh add "<question>" --default
"<safe default>" --deadline <minutes>` instead: one page, a default, a deadline, and the work carries on. With `owner.asks`
unset or `menu` it allows the call. For the menu tool it fails closed: when it cannot decide (no `jq`, no loadable
`lib.sh`, an unparsable config, a truncated payload, an `owner.asks` that is neither value) it denies with exit 2 and the
reason on stderr; every other tool is allowed without being parsed. `page` is valid only with an `owner.page_command` whose program is named in `owner.page_allow`
(`scripts/config-check.sh` refuses it otherwise), so a fleet with no pager keeps `menu`. It only acts inside this project's checkouts (`worktrees.path_match`, or a git
origin in `github.org`). Test: `scripts/test/no-menu-hook.sh`.

Install per host. Idempotent; keeps every other hook:
```bash
SRC="$(git rev-parse --show-toplevel)/.agents/skills/concertmaster/scripts/hooks/no-menu-hook.sh"
mkdir -p ~/.concertmaster/bin
cp "$SRC" "$(dirname "$SRC")/../lib.sh" ~/.concertmaster/bin/ && chmod +x ~/.concertmaster/bin/no-menu-hook.sh
SETTINGS="$(readlink -f ~/.claude/settings.json 2>/dev/null || echo ~/.claude/settings.json)"
[ -f "$SETTINGS" ] || echo '{}' > "$SETTINGS"
[ -f "$SETTINGS.bak-nomenu" ] || cp "$SETTINGS" "$SETTINGS.bak-nomenu"
HOOK="$HOME/.concertmaster/bin/no-menu-hook.sh"
jq --arg h "$HOOK" '
  def drop($h): map(.hooks = ((.hooks // []) | map(select(.command != $h)))) | map(select((.hooks | length) > 0));
  .hooks.PreToolUse = ((.hooks.PreToolUse // []) | drop($h)
    + [{"matcher":"AskUserQuestion","hooks":[{"type":"command","command":$h,"timeout":5}]}])' \
  "$SETTINGS" > "$SETTINGS.new" && mv "$SETTINGS.new" "$SETTINGS"
```
It takes effect for sessions started after the change. Rollback: restore `settings.json.bak-nomenu`. Applying it to a
running fleet is each fleet's own step, after its own cutover.

## The go-line hook and the ready-gate hook

Two more PreToolUse hooks with matcher `Bash`. Both follow ONE rule: **readable or denied**. They de-quote the command text (quotes and
backslashes removed) and, if it holds `gh` together with their trigger (a comment, a comments path, `graphql`, `addComment`, a review
(`gh pr review`, or a pull request `reviews` path in a part of the command that carries a write flag or method; the command is cut into its parts at an unquoted pipe, `;` or `&`, and a redirection is taken out first, so a read piped into `grep -iF` is not its business) or a body edit (`gh issue edit`, `gh pr edit`) for the go-line hook; `ready` and the ready
mutation for the ready-gate hook; `cm-post.sh` with `comment` for the go-line hook and with `ready` for the ready-gate hook), the command
is their business. It then passes only when
`scripts/hooks/cmd-parse.py` (python3, standard library only, executes nothing) reads it as ONE simple command whose first word is exactly
`gh` (or the path of `cm-post.sh`): no environment prefix, no wrapper (`env`, `command`, `timeout`...), no quoted command or subcommand
word, no comment character, no glob or brace character (`* ? [ ~ {`) in an unquoted word, no operator, pipe, redirection or here-document, and every
flag in a form the reader knows (`--flag value`, `--flag=value`, attached short flags such as `-fbody=x`). Anything else is DENIED (exit 2,
the reason on stderr) with a pointer to `scripts/cm-post.sh`. So is a payload that does not parse, no `jq`, no `python3`, or a missing
`lib.sh`, `cmd-parse.py` or `ready-gate.sh`. A command that merely mentions the words in another program (`echo "gh pr ready"`) is denied
too: that is the price of a rule that does not depend on spelling.

`cm-post.sh` counts only by the file it resolves to, not by its name: the first word is made absolute against the working directory
(a bare `cm-post.sh` is looked up on `PATH`, a relative `PATH` entry counting from the working directory), symlinks are followed, and the command is read only when that file is the skill's own
`scripts/cm-post.sh` (next to the hooks folder) or the installed copy (`$HOME/.concertmaster/bin/cm-post.sh`). Any other file of that name
is denied. A `~` in an unquoted word was and is refused by the glob rule, so it cannot pass.

- `scripts/hooks/go-line-hook.sh`: a comment on the approval thread (`go_line.thread`), or one that cannot be shown to be another thread,
  passes only with a body that is readable inline in the command and is not a go line (`go_line.pattern`). A body from a file, stdin, a
  here-document, a variable or an editor, and a GraphQL comment or a GraphQL call that reads its query from a file or stdin, are denied.
  A review body (`gh pr review -b/-F`, `gh api .../pulls/N/reviews` with a body) and a body edit (`gh issue edit` or `gh pr edit` with
  `--body` or `--body-file`) are read by the same rules; one that carries no body (an approval, a label, a title, an assignee, a milestone)
  passes. In a review or an edit, a target that is not a plain literal (a variable, a substitution, a word that starts with `-` once unquoted) or any word with an unquoted `$`, backtick or backslash makes the command unreadable, so it is denied: this also refuses `gh issue edit "$N" --add-label x`, which is accepted as the price of reading what gh will really get. An unquoted `{owner}/{repo}` is refused like any brace: quote it. A reviews-API field the reader cannot read (`comments[][body]`) makes the body unreadable, and `message` counts as the body of a dismissal. A target URL that does not parse, or several targets one of which is a URL, is unreadable; the repository of an API path comes from the path, never from the working directory. A command that names a comment and was denied as unclassified before reviews and edits were read stays denied.
  A closing or reopening comment (`gh issue close N --comment`, `gh pr close N -c`, `gh issue reopen N -c`, also with the value attached, `-cgo`) is read like a comment body; one with no comment passes. A close or reopen with an expansion among its arguments (it can be the comment flag) is denied.
  `gh issue|pr comment --edit-last` is read by its `--body` (a go line on the thread is denied, another body or another number passes);
  with no inline body it opens an editor and is denied on the thread. To edit the concertmaster's own newest comment, `scripts/cm-post.sh edit <repo> <number> <text | ->` finds it by `post.own_login` and the
  prefix and runs the same checks as `comment` (a go line on the approval thread is refused there too); the hook passes a `cm-post.sh edit` call as one plain helper call, like `comment` and `ready`, whatever words its text holds (the first guard of the hook knows `cm-post.sh` together with `comment` or `edit`, so an edit is read for the same configuration as a comment); `edit` refuses `--send`, `--host` and `--step` when they are written, also with an empty value; `--edit-last` takes whatever the
  `gh` login wrote last. A substitution that holds a `gh` comment, review, edit, close or reopen
  is denied, also inside a `cm-post.sh comment` call; a `cm-post.sh comment` call in a substitution is denied too, another `cm-post.sh` call is not. Checked against the real `gh` (2.106): an attached value
  with one leading `=` (`-b=go`) is accepted and read as `go`, so the hook reads it the same way. Every
  `*.github.com` host reads as `github.com`, also in upper case: `gh repo view` on `www.github.com/OWNER/REPO`, `api.github.com/OWNER/REPO`,
  `zzz.github.com/OWNER/REPO` and `WWW.GitHub.COM/OWNER/REPO` all answered with the `github.com` repository, while `notgithub.com/OWNER/REPO`
  was sent to that host itself (gh 2.106; read-only calls, nothing posted). This is the rule of the library `gh` uses
  (`NormalizeHostname` in `pkg/auth` of `cli/go-gh`: lower-case the host, then a `.github.com` suffix is `github.com`). The same function
  maps `*.github.localhost` and `*.ghe.com` tenancy hosts, but to hosts other than `github.com`, so they stay another repository here.
  Tests: `-R www.github.com/OWNER/REPO`, the upper-case forms, `notgithub.com`, `github.com.example.com` and `acme.ghe.com`.
  Another number (compared as an integer: `099` is `99`) or another repository (`-R [HOST/]OWNER/REPO` or a URL; another host is another
  repository) passes. An empty `CM_GO_LINE_THREAD` or `CM_GO_LINE_PATTERN` falls back to the config. Off while either config key is empty.
  Without `jq` only a command that can post is denied. Test: `scripts/test/go-line-hook.sh`.
- `scripts/hooks/ready-gate-hook.sh`: refuses `gh pr ready` unless that pull request has a fresh clean receipt at its current head
  (`scripts/ready-gate.sh --check`; the step in `ready_gate.hook_step`, else any step). The last `--undo` wins. It reads the head from `gh`
  ONCE (8 s) and hands it to each check, so its `gh` time stays under its limit; the install sets the limits to 10 s and 20 s, and a hook
  that times out is not a denial. Test: `scripts/test/ready-gate-hook.sh`.

### The accepted limit

A hook reads the command line it is given. A script file, an alias, a different HTTP client, a ready call built inside another program,
a repository resolved from another remote, or a variable in the path of an API read that holds more than one word, is outside what it can see. The hooks stop drift and mistakes; they are not a wall. The
guards that do not depend on spelling are inside the helper: the receipt check in `scripts/cm-post.sh ready` and the go-line check in
`scripts/cm-post.sh comment`. Do not chase another spelling in the hooks; fix the rule or use the helper.

Install per host; idempotent, keeps every other hook. The ready-gate hook needs `ready-gate.sh`, `parity.sh` and `cmd-parse.py` beside it, and both hooks accept `cm-post.sh` only as the checkout's file or the link below (the installed `cm-post.sh` is a symlink to the checkout's, so the hooks, the link and the checkout's helper all resolve to the same file):
```bash
SRC="$(git rev-parse --show-toplevel)/.agents/skills/concertmaster/scripts"
mkdir -p ~/.concertmaster/bin
cp "$SRC/lib.sh" "$SRC/ready-gate.sh" "$SRC/parity.sh" "$SRC/hooks/go-line-hook.sh" "$SRC/hooks/ready-gate-hook.sh" "$SRC/hooks/cmd-parse.py" ~/.concertmaster/bin/
chmod +x ~/.concertmaster/bin/*.sh
ln -sf "$SRC/cm-post.sh" ~/.concertmaster/bin/cm-post.sh   # a link, not a copy: cm-post.sh finds lib.sh and ready-gate.sh from the file it links to
# one config for the hooks and the helper: a helper that reads another one is denied
[ -e ~/.concertmaster/config.yaml ] || ln -s "$SRC/../config.yaml" ~/.concertmaster/config.yaml
cmp "$SRC/../config.yaml" ~/.concertmaster/config.yaml   # no output: the same rules
SETTINGS="$(readlink -f ~/.claude/settings.json 2>/dev/null || echo ~/.claude/settings.json)"
[ -f "$SETTINGS" ] || echo '{}' > "$SETTINGS"
[ -f "$SETTINGS.bak-gates" ] || cp "$SETTINGS" "$SETTINGS.bak-gates"
jq --arg a "$HOME/.concertmaster/bin/go-line-hook.sh" --arg b "$HOME/.concertmaster/bin/ready-gate-hook.sh" '
  def drop($h): map(.hooks = ((.hooks // []) | map(select(.command != $h)))) | map(select((.hooks | length) > 0));
  .hooks.PreToolUse = ((.hooks.PreToolUse // []) | drop($a) | drop($b)
    + [{"matcher":"Bash","hooks":[{"type":"command","command":$a,"timeout":10},{"type":"command","command":$b,"timeout":20}]}])' \
  "$SETTINGS" > "$SETTINGS.new" && mv "$SETTINGS.new" "$SETTINGS"
```
It takes effect for sessions started after the change. Rollback: restore `settings.json.bak-gates`. Applying the hooks to a
running fleet is each fleet's own step, after its own cutover.

### Rules that are still only text

Candidates to become hooks or scripts that refuse, in the order they are cheapest to build: a `cm:merge-ready` line without
a clean receipt; a `cm:merge-ready` line on a head that is not the head the gates ran on; a tag push when a tag-triggered
workflow uploads to a store; a second revert of shared host state by the same session; a brief sent with an unfilled
`{{placeholder}}`; a worker brief with no time box or wait cap; an away-window decision outside the rules the owner listed.

## Checked against the real gh

Two forms in `scripts/hooks/cmd-parse.py` were first derived from reading the `gh` source. They were run against the real binary
(`gh version 2.106.1 (2026-12-04)`, Linux) on 2026-12-11, in the work on the branch `dev-247-issue-251`. Nothing was posted: the host
checks used an invalid token (`GH_TOKEN=invalid-for-check GH_DEBUG=api`), so GitHub refused every request with 401; the body check used
a throwaway local HTTPS listener (a self-signed certificate trusted through `SSL_CERT_FILE`, a `GH_HOST` of `localhost:<port>`, an invalid
enterprise token), so no request left the host.

| Command | What gh sent | `cmd-parse.py` reads | Agrees |
|---|---|---|---|
| `gh issue comment 1 -R octocat/hello-world -b=go` | the comment mutation with `"body": "go"` (not `=go`); `-bgo` and `--body=go` send the same | `body` inline, text `go` (`-b=go` and `-bgo` both mean `go`) | yes |
| `gh issue comment 1 -R api.github.com/octocat/hello-world -b x` | `POST https://api.github.com/graphql`, `Host: api.github.com` | `host` empty: the default host | yes |
| `gh issue comment 1 -R foo.github.com/octocat/hello-world -b x` | `POST https://api.github.com/graphql`, `Host: api.github.com` | `host` empty: the default host (`norm_host` drops every `*.github.com`) | yes |

Notes:
- With an invalid token the body of `-b=go` cannot be seen: gh first looks the issue up over GraphQL, gets 401, and stops before it builds
  the comment mutation. That is why the body check used the local listener.
- The upper-case and look-alike hosts (`WWW.GitHub.COM`, `notgithub.com`) were checked on 2027-01-01 with read-only `gh repo view` calls on
  `gh` 2.106.0; see the paragraph on the go-line hook above.
- This is one `gh` version per check. Re-run the commands after a major `gh` upgrade; a disagreement means `cmd-parse.py` needs a change,
  not this table.

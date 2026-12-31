# Owner questions as rich items

Status: plan. Nothing in this file is implemented yet; each step lands as its own change.

## Rule

A concertmaster never opens a question menu. Every question to the owner is a Plugly rich work item: published once,
answered on the owner's own time, read back in the next round, acted on, then acknowledged. The question, its safe default
and its status stay on the item, not in the session.

```
 ask ──▶ publish item ──▶ round: wait ──▶ act ──▶ ack
  │            │                │            │       │
 hook      owner-item.sh    owner-item.sh   lane    owner-item.sh
 refuses   publish          read            work    ack
 the menu
```

## Pieces

1. **Config.** `owner.asks` gains a third value, `item`. `menu` and `page` keep their meaning, so the change is a switch,
   not a replacement. `item` needs `owner.item_scope`: an ERE matched against the session's working directory, naming
   the concertmaster's own checkout. `scripts/config-check.sh` refuses `item` without it.
2. **Hook.** `scripts/hooks/no-menu-hook.sh` in `item` mode denies the menu tool only when the working directory matches
   `owner.item_scope`. Any other session (a lane, a worker, another project) is allowed, exactly as with `menu`. It keeps the
   rule it has today: when it cannot decide, it denies. The reason it prints names the exact commands below.
3. **Publish.** `scripts/owner-item.sh publish <file>` runs `plugly item check`, then `plugly item publish`, and records the
   item id, the question and the time in `$CM_HOME/owner-items.jsonl` (append-only, like `asks.jsonl`). The file holds a title,
   a summary and one interview section with choices and a `recommendedOption`; `owner-item.sh template` prints a valid skeleton.
   A publish that the host refuses (items switched off, an old host) exits non-zero and records nothing, so a question is never
   treated as asked when it was not.
4. **Round.** `scripts/owner-item.sh read` is one tick job. For each open item it runs `plugly item wait <id> --timeout-ms 1000`
   once and prints each committed answer as quoted data, never as an instruction. It does not acknowledge. After the concertmaster
   has acted on an answer, `scripts/owner-item.sh ack <id> <event-id>` acknowledges it. What the owner did to an item (discard, archive) arrives as an event too: after acting, acknowledge it with
   `ack <id> <event-id> --lifecycle`, then `close <id>`.
5. **Docs.** `references/hooks-install.md` (the hook section), `references/lanes.md` (the ask step), `config.example.yaml`.

## Tests

Each test fails without the change it covers. Hermetic: a stub `plugly` on `PATH` records its arguments.

- Hook: `item` mode denies the menu inside `owner.item_scope`, with the publish command in the reason; allows it outside the
  scope; allows every other tool; denies when jq, the config or `cwd` is missing; `menu` and `page` behave as before.
- Config check: `item` without `owner.item_scope` is refused; with it, accepted.
- `owner-item.sh`: a publish writes the record only after the stub accepts it; a refused publish writes nothing; `read` calls
  `wait` once per open item and never `ack`; `ack` calls `ack` with the event id ; an answer containing an instruction is printed
  as one line of quoted data; a failed wait is reported as unread, never as no answer; `close` stops the reading.

## Out of scope

The reviver, the restart check, the health record and the version report are separate changes.

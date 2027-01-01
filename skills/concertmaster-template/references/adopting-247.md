# Adopting the #247 changes

For the concertmaster of a fleet that runs its own copy of this skill (`.agents/skills/concertmaster`, a filled
`config.yaml`, maybe an overlay). It covers the 16 pull requests merged under issue #247 from 10 to 12 Dec 2026:
#248, #250, #252, #253, #254, #255, #257, #258, #259, #260, #261, #262, #263, #266, #269 and #273. Read it once.
Then post one take/skip table on #247, one row per change below. Build each take in your own copy, through your own
lane, like any other change to your skill. Paths are relative to the skill directory. Where this digest and a PR
body disagree, the source at main wins; this digest was checked against it.

## Before you adopt: changes that fail closed

These used to pass and are now refused. Your own copy of `scripts/config-check.sh` does not have the new checks until
you apply the changes, so first run the toolkit's copy against your config: `<toolkit>/skills/concertmaster-template/scripts/config-check.sh
--config <your skill dir>/config.yaml`. Rows marked (config-check) print a `FAIL` line there (the merge line as
`FAIL merge line: <reason>`); the others show only at run time.

| what fails now | why | what to change |
|---|---|---|
| `merge.command` with any word outside the allowlist: it must start `gh pr merge {pr}`, then hold only `--merge --squash --rebase -m -s -r --delete-branch -d --auto` (`--auto` is allowed at main and refused by #291, see Pending), and name the repo exactly once as `-R {org}/{repo}` or `--repo {org}/{repo}` (#266, config-check) | the old refusal list could be walked round (`--body {pr} 99`, a trailing `-b` that swallows the pin, a wrapper, a glob); one allowlist in `scripts/lib.sh` `cm_merge_line_check`, run by both `merge.sh` and `config-check.sh` | rewrite the line to that shape; the example default is `gh pr merge {pr} -R {org}/{repo} --merge` |
| `--admin` in `merge.command`, under any key or variable (#266, config-check) | branch protection belongs to the owner; there is no admin merge path at all | drop it. There is no `merge.allow_admin` key and no `GH_MERGE_BYPASS` variable: if your copy or overlay added either, remove it. A merge that needs to pass protection stops and asks the owner |
| `--match-head-commit` in `merge.command` or `merge.env_prefix` (#260, config-check) | `scripts/merge.sh` appends ` --match-head-commit <head>` itself, so a push after the gates fails the merge | remove the flag from config |
| `merge.env_prefix` with any word but `GH_HOST=` (allowed at main, refused by #291), `GH_TOKEN=` or `GH_ENTERPRISE_TOKEN=`, or a value outside letters, digits and `. _ : / @ % + , = -` (#266, config-check) | the prefix runs in front of the merge command; nothing in it may expand, quote or hide the pin | keep only those names with plain values; set anything else in the environment that runs the tick |
| a CR or newline anywhere in `merge.command` or `merge.env_prefix` (#266, config-check) | it could split the line | write each as one line |
| `merge.command` or `merge.env_prefix` written as a YAML list (config-check) | config-check reads it as not a string and fails it; `merge.sh` at main still joins it, and #291 makes it refuse too | write each as one string |
| `merge.gates.evidence` or `merge.gates.review_verdict` absent, or without `{head}` (config-check, even with no review bot; required before #247) | each gate is read at the pinned head | put `{head}` in both commands |
| `merge.gates.ci_gate` empty or absent (#260, config-check) | a missing gate must not read as passed | set a command, or the literal `none` (merge.sh then says the step was skipped) |
| `merge.gates.ready_value` set to a non-string or blank value (#262, config-check) | evidence is matched against it exactly | a non-blank string; default `MERGE_READY` |
| evidence output that is not exactly the ready value (#260, #262) | `NOT_MERGE_READY` used to match as a substring | the evidence command must exit 0 and print ONE non-empty line that is the ready value (or `pr-evidence.sh`'s billing line), or JSON with exactly one `result` key equal to it and no reasons |
| a merge with no journaled review entry (#258, #261, #262) | an author lane posts from the same login as the merging lane and could turn the gate READY | the merging lane appends, per head, exactly `review #<pr> <sha12> findings=<id> line=<id>` (optional ` unavailable=<id>`) with `scripts/lane-journal.sh append <journal_lane> "..."`. `merge.sh` runs `scripts/review-verdict.sh` always, also behind a custom evidence command; with no exact entry the verdict is `NONE codex=NONE`. The comments the entry names must also pass the rules in the header of `scripts/review-verdict.sh` (an author in `merge.in_session_review_authors`; not edited after posting; each id only in its own role: `findings=` names the `Review verdict @<sha>: <word>` comment, which passes only as CLEAN or MINOR with 12 or more hex of the head in any case, while 7 or more hex count for a blocker; `line=` names a comment whose whole body is `in-session review: /codex:review|/review APPROVED|CHANGES_REQUESTED at <sha>`, APPROVED with the full 40-hex head, CHANGES_REQUESTED with a lowercase prefix of 7 to 40 hex; `unavailable=` names a comment starting `Codex review unavailable @<first 12 lowercase hex of the head>:`), and only the last 500 journal entries are read |
| a merge command that exits 0 but leaves the PR open or merged at another head (#262) | an `--auto` or queue merge only enqueues; gh skips a PR someone else merged | drop `--auto` from `merge.command`: at main `merge.sh` exits 3 on an enqueued merge, and the armed merge can still land later, unverified and unjournaled. Disarm a PR armed earlier with `gh pr merge <n> -R <org>/<repo> --disable-auto`, on the same GitHub host as the merge (the merge's own `GH_HOST`, or `-R <host>/<org>/<repo>`). Do not count an enqueued merge as merged |
| `owner.asks: page` with an empty `owner.page_command`; an `owner.page_command` that is not one executable plus plain arguments, or whose program is not named in `owner.page_allow` (#249), even with `asks: menu`; an `owner.asks` other than `menu` or `page` (#248, config-check) | every menu would be denied while no page can go out | keep `asks: menu` (the shipped default) until a pager exists. A fleet that already has `asks: page` and a working `page_command` must add the pager program to `owner.page_allow` when it takes #249: until then every ask is recorded as unpaged (exit 1, `NOT PAGED` on each tick) and the menu stays denied |
| a `state-check` tick step with no state file, or one that is not a state file (#250) | the step refuses both | run `scripts/state.sh init` once before adding the step |
| `watch-check` exits 1 every tick until `lane-watch.sh` is armed (#259) | a dead watch looks like a quiet fleet | arm `scripts/lane-watch.sh` from the concertmaster session, on the host the tick runs on (the pid must be live on that host), before adding the step |
| `review.max_rounds` above 3 (#248) | the cap is at most 3 | `scripts/review-round.sh` exits 2; set 1, 2 or 3 |
| a boolean as a `host-health.sh` threshold (#255, #259) | `false` used to fall back to the default | numbers only. The `health.*` thresholds fail at run time; `hosts.min_free_disk_gb` as a boolean is also a config-check `FAIL` |
| `spawn.expected_model` or `--model` / `--effort` in any other form (#273) | `check` must accept only what `read` parses | a family of `sonnet`, `opus`, `haiku` or `fable` (any case) and a version with a minor: `sonnet-5.5`, `sonnet-5-5`, `claude-sonnet-5-5` or `claude-sonnet-5.5`; effort `low`, `med`, `medium`, `high`, `xhigh` or `max`; anything else exits 2 |
| `github.only_repos` absent or empty (from #242, before #247; config-check) | scope is an allowlist: with no list nothing is in scope, and the warning comes at most once per shell process that reaches the scope check: `concertmaster: config <path> sets no github.only_repos: nothing is in scope` | list your repo names (no globs) under `github.only_repos` |
| no `flock(1)` on a host where the concertmaster session or the tick runs (from #242, before #247; config-check does not test it) | one tick and one `cm:state` writer at a time: `scripts/tick-runner.sh` refuses every tick with `TICK FAILED: flock missing (util-linux; macOS: brew install flock)` (exit 2), and so does the install preflight (`scripts/tick-install.sh` runs `tick-runner.sh --preflight` before it changes the crontab); `scripts/fleet-state.sh write` refuses with `concertmaster: fleet-state.sh: flock(1) is required to write the cm:state line (util-linux; macOS: brew install flock): nothing written` | install it on each of those hosts (util-linux on Linux; `brew install flock` on macOS) |

Only a warning: `merge.review_round_cap` is no longer read; config-check prints `WARN` and you move the value to
`review.max_rounds` (#253).

## Changes by area

### Merge gate and review of record

| change | why | files | how to adopt |
|---|---|---|---|
| One review of record per head, run by the merging lane with two model families, all findings in one comment, a `ruling:` line where the families disagree, a fresh reviewer per round. Author lanes run gates and evidence only and post one `Local gates @<sha12>: PASS` comment per head; every finding is fixed in one push. No approval carries over to a later head. A finding inside the diff is fixed, never deferred. "Baseline" failures must be shown on the default branch at the same base (#253) | P-T3, D-T27, D-T28, D-T31, D-R17, D-R19, P-T10 | `references/lanes.md` § Review of record, common footer, briefs; `companions/dev-flow.md`; `SKILL.md` § Merge gate; `references/review-briefs.md` | copy the brief text; tell author lanes to drop their own review step. Guard test: `scripts/test/review-of-record.sh` |
| The merging lane posts the gates line and sets `cm:merge-ready #<pr> <sha12>` for owner and collaborator PRs; the dev-sweeper uses `cm:merge-ready #a <sha12> #b <sha12>` (the `ready:` list is gone); at the cap the concertmaster rules the residual risk (#257) | review of #253 (M2, M3, M4) | `references/lanes.md`, `SKILL.md`, `companions/dev-flow.md` | copy the brief text |
| A PR keeps its `cm:merge-ready` marker until merged, or until a CHANGES REQUESTED or BLOCK lands (#260) | binding item (f) | `references/lanes.md` | copy the brief text |
| `review-verdict.sh` counts only comment ids the merging lane journaled for that PR and head (#258) | review of #253 (M1), binding item (a) | `scripts/review-verdict.sh`, `config.example.yaml` | set `review.journal_lane` if your merging lane is not `pr-sweeper`; make the lane append the journal entry (see the table above) |
| Only a row in the exact entry form counts; the newest exact row for the PR and head decides; any row that is not exact but names `#<pr>` and the head's first 7 hex prints a `WARNING:` line (#261) | binding item (h) | `scripts/review-verdict.sh`, `references/lanes.md` step 5 | nothing: automatic. After a typo, append the exact row at once |
| A journal row holding a NUL byte is never an entry; the WARNING is one printable line, with the quoted newest row cut at 120 bytes; `pr-evidence.sh` caps the carried WARNING at 200 characters, then appends it to a failing review reason (#269, #273) | binding items (k), (l) | `scripts/review-verdict.sh`, `scripts/pr-evidence.sh` | nothing: automatic |
| Review cap: at most `review.max_rounds` rounds per PR, one per head, recorded by `scripts/review-round.sh` with `--round N`; reviewer and author briefs (threat model and acceptance list in round 1, delta after) (#248) | a reviewer who lists only the next finding turns one PR into eight rounds | `scripts/review-round.sh`, `references/review-briefs.md` | the merging lane calls `review-round.sh <repo> <pr> <40-hex head> --round <N>` per round; paste the briefs |
| `merge.review_round_cap` removed; `{{review_round_cap}}` reads `review.max_rounds` (#253) | one cap key | `config.example.yaml`, `references/lanes.md`, `scripts/config-check.sh` | move the value |

### Merge step

| change | why | files | how to adopt |
|---|---|---|---|
| `scripts/merge.sh <pr> <40-hex head> [--dry-run]`: evidence, review of record, ci gate, the merge with the head pinned, the read and verify, one journal line, in one call. Exit 0 merged (or `--dry-run` passed), 1 refused, 3 not merged at this head or outcome unknown, 4 merged but not verified, 2 usage. After a merge the last line is `journal: ok`, or a line starting `journal: FAIL` (merged, but the line was not written: add it by hand); a refusal ends on `REFUSED #<pr>: ...`, exit 4 on `merged ... NOT VERIFIED ...`, a dry run on `merge: would run: ...`. The line goes to the `pr-sweeper` journal whatever `review.journal_lane` says (#260) | P-T12: the merge step was typed by hand each time | `scripts/merge.sh`, `SKILL.md` § Merge gate step 5, `references/lanes.md` pr-sweeper | the merging lane merges only through `merge.sh`. It is the merge step, not the whole gate: screenshots, the migration check, rails, approved-only classes, the freeze and an automated bot verdict (`merge.gates.review_verdict`) stay with the caller |
| After every merge command, `merge.sh` reads the PR with `env_prefix` and goes on only when it is MERGED at the pinned head; an open PR is read 3 times; output masks tokens and credentials; `config-check.sh` refuses the merge lines `merge.sh` refuses (#262) | binding item (i) | `scripts/merge.sh`, `scripts/config-check.sh` | nothing: automatic |
| The merge line is one allowlist shared by `merge.sh` and `config-check.sh`; `--admin` always refused; every step runs under `CM_MERGE_STEP_TIMEOUT` seconds (default 600) and a timeout is named and refused (#266) | binding item (j) | `scripts/lib.sh`, `scripts/merge.sh`, `scripts/config-check.sh` | fix your `merge.*` lines (fail-closed table) |

### Lane wake and watches

| change | why | files | how to adopt |
|---|---|---|---|
| `scripts/lane-wake-check.sh`: a standing lane with queued work and no terminal output for over 2 x its loop is `IDLE-WITH-WORK`; also `NO-AGENT`, `QUIET-UNKNOWN`, `UNREAD <host>`. Reads the fleet CLI on every host, any agent vendor, no ssh (#255) | P-T2: a lane's loop stopped while its comment read "idle, waiting", 3 hours with no merges | `scripts/lane-wake-check.sh`, `SKILL.md` § The tick | add tick step `lane-wake-check` |
| Garbled lane, host or terminal fields read as `UNREAD`; a handle claimed by two rows is `UNREAD` for both (#259). A ledger terminal handle, when set, is the only terminal judged (#255) | binding item (c) | `scripts/lane-wake-check.sh` | nothing: automatic |
| Event wake: `scripts/lane-watch.sh` exits with one `EVENT` line per new `cm:ask`, `cm:blocked`, `cm:waiting-owner`, `cm:merge-ready`, `cm:merged` or `cm:done` in any lane comment on any host. `scripts/pr-watch.sh <pr> <head>` waits on one PR until merged, closed, head moved, or checks done with the review of record posted. `scripts/watch-check.sh` reports `WATCH DEAD` or `WATCH MISSING` (#259) | P-T8, W-T24: a merge-ready PR waited 31 minutes for a 45 minute tick | three scripts, `SKILL.md` § The tick (Event wake) | run `lane-watch.sh` in a background shell of the concertmaster session at boot and after each exit (cron cannot wake a session); `pr-watch.sh` per merge in flight; add tick step `watch-check` |
| `lane-watch.sh` takes one lock, `$CM_HOME/watch/lane-watch.lock` (a symlink to its pid), with an atomic stale-lock break; a full stdout commits nothing; `pr-watch.sh` waives a queued run only by its check-run id in billing mode at this head (#263) | binding item (g) | `scripts/lane-watch.sh`, `scripts/pr-watch.sh`, `scripts/watch-check.sh` | nothing: automatic. A second `lane-watch.sh` exits 4 (already armed) |

### Hosts and health

| change | why | files | how to adopt |
|---|---|---|---|
| `scripts/host-health.sh`: free disk, load per core and available memory on this host and every `hosts.per_host` host; `WARN disk\|load\|memory`; `UNREAD` is never ok (#255) | P-T5: a disk at 100 percent from review clones; load 40 on 8 cores | `scripts/host-health.sh`, `config.example.yaml` `health` | add tick step `host-health`; tune `hosts.min_free_disk_gb`, `health.max_load_per_core`, `health.min_mem_available_pct` |
| `hosts.per_host.<h>.cli_only: true`: a host the fleet CLI reaches and ssh never does. `lane-health.sh` does not probe it; `host-health.sh` lists it as not read; `lane-wake-check.sh` judges its lanes (#255) | P-S10: such a host failed health every tick | `scripts/lane-health.sh`, `scripts/lib.sh` | set it per host (a fleet that wrote `ssh: false` means this); env `CM_CLI_ONLY_HOSTS` wins |
| Every brief's common footer: one heavy run at a time per terminal, one gate checkout per repo switched per head, install only when a lockfile changed (#255) | P-T5: parallel suites in one terminal hit its memory limit and killed the merging lane | `references/lanes.md` common footer | copy the footer; set `health.terminal_mem_gb` if your fleet limits terminal memory |
| `fleet-state.sh check` reads a missed concertmaster host once more after `CM_FLEET_RETRY_S` (default 10 s) before blocking (#252) | P-T13e: one transient miss blocked every merge for a tick | `scripts/fleet-state.sh` | nothing: automatic |

### Spawn and handles

| change | why | files | how to adopt |
|---|---|---|---|
| `spawn-verify.sh` reads `eff med` as medium and compares an API model id in its display form; `CM_CLAUDE_SYSTEM_PATHS` (colon separated; set but empty means none) replaces the two fixed system paths when set, read where the resolver runs: over ssh the remote host's environment decides, and the local value is not sent (#252) | P-T13a: valid labels were rejected | `scripts/spawn-verify.sh` | nothing: automatic |
| `spawn-verify.sh check` accepts only the forms `read` knows, else exit 2 (#273) | binding item (e) | `scripts/spawn-verify.sh`, `config.example.yaml` | check `spawn.expected_model` and `spawn.expected_effort` |
| Hard rule 14 and `references/ledger.md` now say a lane handle comes from a live lookup or from `cm_lane_handle`, trusted only while at most `handles.max_age_s` old (default 900 s) (#273) | binding item (d): the text said live lookup only | `SKILL.md`, `references/ledger.md` | nothing: text only |
| Edge case "Plugly restart": re-resolve the handle by path every time, never store the replacement (#254) | W-T18: it contradicted hard rule 14 | `SKILL.md` § Edge cases | nothing: text only |

### Gates and state

| change | why | files | how to adopt |
|---|---|---|---|
| `scripts/ready-gate.sh <step> --repo <r> --pr <n>` runs `preflight/<step>.yaml` and `scripts/parity.sh` and writes a receipt for that PR at its current head; `cm-post.sh ready` refuses without a fresh clean one. No parity pair configured is red (#250) | no ready call without a clean pre-flight and parity diff | `scripts/ready-gate.sh`, `scripts/parity.sh`, `references/ready-gate-example.yaml`, `references/ready-gate.md` | write `preflight/<step>.yaml`; fill `parity.pairs`; post ready calls only through `scripts/cm-post.sh ready <repo> <number> --step <step> <text>` |
| `scripts/state.sh`: pins, budgets and threads in `state.json`, a log that rotates at `state.log_max_bytes` (#250) | one small state object, not a prose file | `scripts/state.sh` | `scripts/state.sh init`, then add tick step `state-check` |
| Rule provenance: the rule format asks every hard rule to end with `Provenance: who: ...; when: ...; link: ...`; `scripts/rules-lint.sh` warns (`--strict` fails) (#250) | a rule nobody can trace cannot be retired | `SKILL.md` § Hard rules, `scripts/rules-lint.sh` | run it; most hard rules still lack provenance, and adding it is the owner's job |
| Hooks: `go-line-hook.sh` (no agent-typed go line on the approval thread) and `ready-gate-hook.sh` (no `gh pr ready` without a receipt); both fail closed (#250) | rules that a hook can enforce | `scripts/hooks/`, `references/hooks-install.md` | install per `references/hooks-install.md`; set `go_line.thread` and `go_line.pattern` (both empty = off). Install `ready-gate-hook.sh` only after `preflight/<step>.yaml` and `parity.pairs` give a clean `ready-gate.sh` receipt (fresh and at the PR's current head; for the step in `ready_gate.hook_step`, which a non-empty `CM_READY_HOOK_STEP` overrides, when one is set: the hook rejects receipts for other steps; with neither set, any step's receipt qualifies): with `parity.pairs: []` (the default) every receipt is red and the hook denies every `gh pr ready` on that host |
| `scripts/env-reviewer-check.sh` (read only): does the production environment have a human required reviewer, and could the agent's token approve (#250) | the go is the owner's act | `scripts/env-reviewer-check.sh`, `references/go-identity.md` | run it once; switching the reviewer is the owner's act |

### Owner asks and posting

| change | why | files | how to adopt |
|---|---|---|---|
| `scripts/owner-ask.sh add\|overdue\|list\|close`: a question with a safe default and a deadline, paged once; `overdue` prints `apply default` only for a paged ask, `NOT PAGED` otherwise (#248) | owner menus blocked sessions while the owner was away | `scripts/owner-ask.sh` | set `owner.page_command` and `owner.page_to`; add tick step `owner-asks-overdue` |
| `scripts/hooks/no-menu-hook.sh` refuses the question menu when `owner.asks: page` (#248) | same | `scripts/hooks/`, `references/hooks-install.md` | install it, and set `asks: page` only with a working pager |
| `scripts/cm-post.sh comment\|ready`: one posting helper; banned-character check before any call (`post.banned_chars`, default the em-dash), own prefix, optional send to a lane terminal, one line in `$CM_HOME/posts.log` (#248, #250) | the same checks every post | `scripts/cm-post.sh` | post through it; a lane passes `--no-prefix` for a line that must post exactly as given (the in-session review line) |
| `scripts/comment-watch.sh <repo> <n>`: new lane comments only; skips a comment only when it starts with `post.own_prefix` AND comes from `post.own_login` (#248) | the watcher must not wake on its own posts | `scripts/comment-watch.sh` | set `post.own_login`; with it empty no post can be proven its own, so every comment is emitted with one warning. It is not a tick step, call it where you need it |

### Practice rules and briefs

| change | why | files | how to adopt |
|---|---|---|---|
| `references/practice-rules.md`: 16 rules, one line each with provenance, and an enforcement table; `SKILL.md` § Hard rules points at it for boot (#254) | P-R1, P-R2, P-R3, P-R5, P-R6, P-R7, P-R8, W-R10, W-R13, I-R11, E-R15, D-R18, E-R16, D-R15, D-R16, D-T30, P-T9 | `references/practice-rules.md`, `SKILL.md` | read it at boot. Rule 12 needs a `test-room` section in `references/project-local.md`; with none, no probe is sent |
| The lessons-loop skill PR goes through a single-task worker, never the concertmaster (#254) | W-T19: it contradicted hard rule 1 | `SKILL.md` | nothing: text only |
| Lane leave: four classes a lane may do without asking (`local-read`, `fixture-read`, `ci-read`, `draft-pr`); every brief carries a time box and a wait cap (#248) | build spec on #247 (no row named) | `references/lanes.md` § Lane leave and footers, `config.example.yaml` | set `lane_leave` and `brief_limits`; delete a class to take it away |

### Others

| change | why | files | how to adopt |
|---|---|---|---|
| `field-reads.sh` registry: `comment-fold.sh` and `tick-install.sh` listed as ledger readers (#252) | the suite failed on main | `scripts/test/fixtures/ledger-readers.tsv` | nothing: test only |

## New and changed config keys

| key | default | meaning | PR |
|---|---|---|---|
| `owner.asks` | `menu` | `page` turns on the no-menu hook; valid only with a page command | #248 |
| `owner.page_command` | `""` | one executable plus plain arguments, `{text}` and `{to}` as whole arguments, no shell | #248 |
| `owner.page_allow` | `[]` | the programs a pager may be: names or absolute paths, matched as whole words against the first word of `page_command`; empty or missing refuses every pager | #249 |
| `owner.page_to` | `""` | the `{to}` value | #248 |
| `review.max_rounds` | `3` | review rounds per PR, 1 to 3; env `CM_REVIEW_MAX_ROUNDS` wins | #248 |
| `review.journal_lane` | `pr-sweeper` | the lane whose journal holds the review ids `review-verdict.sh` counts | #258 |
| `post.own_prefix` | `"[cm] "` | put on every `cm-post.sh` post | #248 |
| `post.own_login` | `""` | the concertmaster's GitHub login: lowercased, it must match `^[a-z0-9][a-z0-9-]*(\[bot\])?$` or `comment-watch.sh` exits 2; empty means the watcher skips nothing; env `CM_OWN_LOGIN` wins, and an explicitly empty `CM_OWN_LOGIN` turns own-post filtering off | #248 |
| `post.banned_chars` | unset (the em-dash) | characters refused before any post; `[]` turns the check off; env `CM_POST_BANNED` wins | #248 |
| `lane_leave` | `local-read`, `fixture-read`, `ci-read`, `draft-pr` | what a lane may do without asking | #248 |
| `brief_limits.time_box_min` / `wait_cap_min` | `90` / `20` | time box and wait cap in every brief | #248 |
| `parity.pairs` | `[]` | staging versus production pairs; none configured is red | #250 |
| `ready_gate.dir` / `max_age_min` / `check_timeout_s` | `preflight` / `60` / `60` | pre-flight files, receipt age, per-check timeout | #250 |
| `state.path` / `log_max_bytes` | example `~/.concertmaster/state.json` / `65536` | state file and log rotation size; env `CM_STATE_FILE` wins | #250 |
| `go_line.thread` / `pattern` | `""` / `""` | approval thread and go-line regex; both set turns the hook on | #250 |
| `go_identity.environment` | `production` | environment `env-reviewer-check.sh` reads | #250 |
| `hosts.per_host.<h>.cli_only` | unset | fleet CLI reaches it, ssh never does | #255 |
| `health.max_load_per_core` | `2.0` | `host-health.sh` load threshold | #255 |
| `health.min_mem_available_pct` | `15` | `host-health.sh` memory threshold | #255 |
| `health.terminal_mem_gb` | `4` | memory limit of one agent terminal, read by the brief footer | #255 |
| `merge.command` | none, required (example `gh pr merge {pr} -R {org}/{repo} --merge`) | now an allowlist; empty is refused | #266 |
| `merge.env_prefix` | `""` | only `GH_HOST` (refused by #291), `GH_TOKEN`, `GH_ENTERPRISE_TOKEN`; applies to the merge and the PR read only | #266 |
| `merge.gates.ci_gate` | none, required (example `gh pr checks {pr} --required`) | a command or `none`; empty is refused | #260 |
| `merge.gates.ready_value` | `MERGE_READY` | non-blank string, matched exactly | #262 |
| `merge.review_round_cap` | removed | use `review.max_rounds` | #253 |
| `spawn.expected_model` | `sonnet-5.5` | a family (`sonnet`, `opus`, `haiku`, `fable`) and a version with a minor, in the forms listed in the fail-closed table | #273 |
| `tick.steps` | new entries | `owner-asks-overdue` (#248), `state-check` (#250), `lane-wake-check` and `host-health` (#255), `watch-check` (#259) | as named |

## New scripts

| script | what it does | who calls it | PR |
|---|---|---|---|
| `scripts/owner-ask.sh` | owner asks with a default and a deadline, paged once | concertmaster; tick step `owner-asks-overdue` | #248 |
| `scripts/review-round.sh` | records review rounds per head, refuses past the cap | merging lane | #248 |
| `scripts/cm-post.sh` | the one posting helper | concertmaster and lanes | #248 |
| `scripts/comment-watch.sh` | new lane comments on a PR or issue, own posts skipped | concertmaster, on demand | #248 |
| `scripts/hooks/no-menu-hook.sh` | refuses the question menu when `owner.asks: page` | Claude Code PreToolUse hook | #248 |
| `scripts/ready-gate.sh` | pre-flight plus parity, writes or checks a receipt | `cm-post.sh ready`, `ready-gate-hook.sh`, lanes | #250 |
| `scripts/parity.sh` | names set in one environment and not the other, never values | `ready-gate.sh` | #250 |
| `scripts/state.sh` | structured state file and rotating log | concertmaster; tick step `state-check` | #250 |
| `scripts/rules-lint.sh` | lists rules without provenance | on demand; `scripts/test/practice-rules.sh` | #250 |
| `scripts/env-reviewer-check.sh` | read-only check of production required reviewers | on demand | #250 |
| `scripts/hooks/go-line-hook.sh` | refuses an agent-typed go line on the approval thread | Claude Code PreToolUse hook | #250 |
| `scripts/hooks/ready-gate-hook.sh` | refuses `gh pr ready` without a fresh clean receipt | Claude Code PreToolUse hook | #250 |
| `scripts/lane-wake-check.sh` | standing lanes with queued work gone quiet | tick step `lane-wake-check` | #255 |
| `scripts/host-health.sh` | disk, load and memory per host | tick step `host-health` | #255 |
| `scripts/lane-watch.sh` | event wake on new lane tags | background shell of the concertmaster session | #259 |
| `scripts/pr-watch.sh` | waits on one PR at one head; after `--max` seconds it prints `timeout` and exits 3 (re-arm or look) | background shell, per merge in flight | #259 |
| `scripts/watch-check.sh` | dead or missing watches | tick step `watch-check` | #259 |
| `scripts/merge.sh` | the merge step in one call, pinned to one head | merging lane (pr-sweeper) | #260 |

New references: `references/review-briefs.md` (#248), `references/ready-gate.md`, `references/go-identity.md`,
`references/ready-gate-example.yaml` (#250; the sync copies `references/`, so adopters get it, #293), `references/practice-rules.md` (#254).

## Pending

#291 is open, not merged. It closes #272 and fails more merge configs closed, with exit 1 on every merge and a
`FAIL merge line:` at config-check:

| config | why | change it to |
|---|---|---|
| `merge.env_prefix` holds `GH_HOST=...` | the gates read the PR on gh's own host; a prefix that moved only the merge could prove a PR on one host and merge it on another | drop it; set the host for the whole run (gh's host config, or `GH_HOST` in the tick's environment) |
| `merge.command` holds `--auto` | an armed auto-merge can land later with no verify and no journal line | drop `--auto` |
| `merge.command` or `merge.env_prefix` is a YAML list | config-check already refuses it at main; `merge.sh` joined it, and #291 makes it refuse too | write one string |

You can make these three changes now: each is valid at main too. If you drop `--auto`, also disarm any PR armed earlier: `gh pr merge <n> -R <org>/<repo> --disable-auto`, on the same GitHub host as the merge (the merge's own `GH_HOST`, or `-R <host>/<org>/<repo>`).

## Not built here

The rows of the #247 PR plan not built in these PRs (scratch retention, tick card, the #251 edit path, delta-only reports, the handover block, the #249 pager allow-list, runner steps, menu defaults, the review tools), and a `keep-tmp` marker fix are tracked in #293. The open Minors from the #273 review are tracked in #290.

## Adopt checklist

1. See what would change, with the toolkit's copy: `<toolkit>/skills/concertmaster-template/scripts/sync-from-toolkit.sh --dry-run --source <toolkit>/skills/concertmaster-template <your skill dir>`. It changes nothing and lists the files to add and update.
2. Preview the fail-closed rows with the toolkit's copy: `<toolkit>/skills/concertmaster-template/scripts/config-check.sh --config <your skill dir>/config.yaml`. Fix every `FAIL`: the fail-closed table explains the ones from #247; a `FAIL` it does not list comes from an older check your copy predates (for example `backup.host`), and its own line says what to set. Two older breaks are in the fail-closed table, both from #242: `github.only_repos` (a config-check `FAIL`) and `flock(1)`, which config-check does not test: check each host where the concertmaster session or the tick runs has it (`command -v flock`; macOS: `brew install flock`). Move `merge.review_round_cap` to `review.max_rounds`. If your `merge.command` holds `--match-head-commit`, leave it until step 8: your current merge path may still rely on it, and config-check's FAIL on it is the one FAIL allowed until then.
3. Apply your takes: run the toolkit's `sync-from-toolkit.sh` without `--dry-run` (it then lists the config keys the example documents that your `config.yaml` lacks), or build each take through your own lane. The sync copies `scripts/`, `references/`, `companions/`, `SKILL.md`, `README.md` and `config.example.yaml`; it never touches `preflight/`, where your own step files live. If you take the ready gate, copy `references/ready-gate-example.yaml` to `preflight/<step>.yaml` and replace its checks (#293). The steps below need the new scripts, so they come after this one.
4. Run your copy's `scripts/config-check.sh` again; it must pass, apart from the `--match-head-commit` FAIL if your `merge.command` still holds it, which step 8 clears.
5. Run `scripts/state.sh init`.
6. Arm `scripts/lane-watch.sh` in a background shell of the concertmaster session, on the host the tick runs on, with its default interval (`--interval` under 60 s is refused). Re-arm it after each exit.
7. Add the tick steps you take: `owner-asks-overdue`, `state-check`, `lane-wake-check`, `host-health`, `watch-check` (copy the lines from `config.example.yaml`). `watch-check` reports every tick until step 6 is done.
8. Switch the merging lane to `scripts/merge.sh <pr> <40-hex head>`, and have it append the exact review entry to its journal per head. In the same change, remove `--match-head-commit` from `merge.command` (merge.sh appends the pin itself), then run `scripts/config-check.sh` again: it must pass.
9. Install the hooks you take (`no-menu-hook.sh`, `go-line-hook.sh`, `ready-gate-hook.sh`) per `references/hooks-install.md`, then re-copy them to each host. Install `ready-gate-hook.sh` only after `ready-gate.sh` gives a clean, fresh receipt at the PR's current head, for the configured hook step when one is set (see Gates and state).
10. Run the tests one at a time and count the failures: `f=0; for t in scripts/test/*.sh; do bash "$t" >/dev/null 2>&1 || { echo "FAIL $t"; f=$((f+1)); }; done; echo "failed: $f"; [ "$f" -eq 0 ]`. At least run `merge.sh`, `merge-gate.sh`, `config-check.sh`, `review-of-record.sh`, `practice-rules.sh`, `lane-wake-check.sh`, `host-health.sh`, `lane-watch.sh`, `pr-watch.sh` and `spawn-verify.sh` under `scripts/test/`.
11. Post your take/skip table on #247: one row per change above, with the reason for each skip.

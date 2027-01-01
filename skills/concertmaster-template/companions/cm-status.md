---
name: cm-status
description: The owner's status page for one project: what needs you, what is new since you looked, every feature with a colour and why, finished work by version with how to try it, and where it runs. One living rich item, or the short form in the chat. The old view by computer (a NEEDS A LOOK box, then every host, lead and session with a mark and one word such as running, idle, waiting on you, stuck, stopped, asleep) is `detail`. Use when the owner asks what is going on, what is stuck, what they got, in which version, what runs where, or what stopped after a reboot. Read-only. Template copy: place at .agents/skills/cm-status/SKILL.md next to the concertmaster skill.
argument-hint: "[chat | explain <feature> | detail [--lead <worker-id>] | words] [--publish]"
---

# /cm-status

For the owner, not for an agent: no codes, no legend, a change is what you get and then its number. Order: 1 Needs you,
2 New since you looked, 3 Features with a colour and the reason, 4 Finished work by version with how to try it, 5 Where it runs.

```bash
SKILL=.agents/skills/concertmaster        # the concertmaster skill directory in this repo
"$SKILL/scripts/status.sh" page --publish # build the page, check it, publish the ONE living item, show its card, one sentence
"$SKILL/scripts/status.sh" page           # the same without publishing (checked with `plugly item check`)
"$SKILL/scripts/status.sh" chat           # the short form as text: needs you, news, one line per feature
"$SKILL/scripts/status.sh" explain <feature>   # a page of its own: what it is, a drawing, where it stands, how to use it, what is open
"$SKILL/scripts/status.sh" detail         # the old view by computer, for faults (below)
"$SKILL/scripts/status.sh" words          # write the missing plain sentences once and store them (a model call per batch)
```

Everything of a project is in `features.yaml` beside `SKILL.md` (start from `features.example.yaml`) (features, repositories, how a version is recognised,
computers, labels); the code reads only that. `HOW-TO-ADOPT-STATUS.md` says how to fill it. A project without versions works.

## Colours (worked out by a script, first matching rule wins)

| Colour | Rule |
| --- | --- |
| Red | a required check failed on main or on the change; an open blocker; a live fault (an issue with the fault label); an agent with work and no sign of life for two check intervals |
| Amber | waits for the owner; facts missing or older than two intervals; work assigned and every agent of it idle; "Not sorted" |
| Blue | in work, in review, or merged and not in a published version |
| Green | every change of the feature is in a published version and nothing is open |
| Grey | asleep, nothing assigned |

A feature takes its worst colour, says why, and for how long. An agent gives facts, never a colour. A merged change is never green.

## Rules

- Report the page as built. Lead the turn-end report with the "Needs you" rows; each gets a thread row.
- Publish only with `--publish`; the page is one living item, republished in place and marked `living` so it stays pinned in To read (`page.living: false` turns the mark off; an older host gets the page without it). A dated snapshot is kept then.
- A change without a stored sentence shows its title with the type, scope and numbers taken off. Run `words` to store sentences.
- The page never acts. It reads the ledger, GitHub, git history and the paired computers.

# The old view: `status.sh detail`

Read-only. One fresh `lane-health.sh` pass that writes nothing, rendered for a human.

```bash
SKILL=.agents/skills/concertmaster        # the concertmaster skill directory in this repo
"$SKILL/scripts/cm-status.sh"             # attention box, then host > lead > sessions
"$SKILL/scripts/cm-status.sh" --detail    # plus pid, session id, handle, runtime, model, effort, last write, host events
"$SKILL/scripts/cm-status.sh" --lead <id> # one lead's children only (a lead on its own host)
```

Run it with a 600000 ms timeout: each host is read once (over ssh for a remote one) and each agent pane once.

## How to read it

```text
NEEDS A LOOK (3)
  ✗ lead-a            stopped         the server restarted at 10:27 and this one did not come back; retry 1 failed
  ? review-b          waiting on you  a question menu is open: Which option?
  · old-task          unknown         not in the ledger; branch merged and tree clean: put to sleep

host-a (Spot, rebooted 10:27)
  epic-lead           ● running        cm:running route guard PR #10
    ├ task-1          ● running        cm:running review of PR #12
    └ task-2          ○ idle           fine, nothing to do
```

| mark | word           | means                                                                              |
| ---- | -------------- | ---------------------------------------------------------------------------------- |
| ●    | running        | doing work now                                                                     |
| ○    | idle           | fine, nothing to do                                                                |
| ?    | waiting on you | needs the owner: a question menu, a `cm:blocked` ask, or two copies of one session |
| ⚠    | stuck          | a usage limit, an error, or a menu that has waited 30 minutes                      |
| ✗    | stopped        | should run, but no process; the meaning says why and what happens next             |
| z    | asleep         | put to sleep on purpose; never resumed by the check or a reboot                    |
| ·    | unknown        | not in the ledger, or the host did not answer                                      |

Every row ends with `[idle <time> · <verdict>]` from `scripts/auto-reap.sh --verdicts` (it reads the saved sweep files, so a row has no bracket when they are missing): `reap now` (a merged lane, nothing known blocks it; the tick's teardown dry run is the last word) or `keep: <reason>` (a standing lane, a `cm:keep`, the owner, a nudge first, no merged PR, or the one named blocker of the last tick, for example `blocked: beads: 2 open bead(s) under epic x-9`).

## Rules

- Report the view as printed. Lead the turn-end report with the NEEDS A LOOK rows; each gets a thread row.
- The view never acts. Resuming, sleeping and alerts are `lane-health.sh --all --act` (the concertmaster tick) and
  `lane-health.sh --lead <id> --act` (each lead's loop): `references/lane-health.md`.
- Never clean up, retire or tear down a lead from what this view shows. Only the owner cleans up a lead, after
  confirming it; a lead that must stop is put to sleep (`lane-health.sh sleep <id> --apply`, concertmaster hard rule 27).
- Exit 3 means something needs a look; 1 means the pass could not run (no ledger here: use `--lead <id>` on a lead's host).

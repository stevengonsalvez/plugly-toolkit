# How to adopt the /cm-status page for your project

The status page is made from one file, `features.yaml`. Copy `features.example.yaml` (made-up project, every block explained) to `features.yaml` beside `SKILL.md`, or to `$CM_HOME/features.yaml`, and change the values. The code in `scripts/status/` reads that file and
nothing else about your project: no name, repository, computer, tag or feature is written in code. To use it for another
project you change the file, not a script.

## Words used here

- **concertmaster**: the agent that runs one project's fleet of agents. Its files live in `$CM_HOME` (default `~/.concertmaster`).
- **ledger**: the concertmaster's own record, `$CM_HOME/ledger.json`: `workers` (the agents it knows), `blockers`, and a list of what needs the owner (`ownerNeeds`, named by `needs.ledger_key`).
- **agent**: one coding session working on one task. **rich item**: a page in the Plugly app that the owner reads (this status page is one). **paired computer**: a computer whose Plugly is connected to this one, so its running version can be asked.

## Get it into your project, and run it

1. Put the skill in the project: `scripts/sync-from-toolkit.sh --fetch <project>/.agents/skills/concertmaster` (or copy the directory; `README.md` has the whole adoption list).
2. Make the `/cm-status` command: `mkdir -p <project>/.agents/skills/cm-status && ln -s ../concertmaster/companions/cm-status.md <project>/.agents/skills/cm-status/SKILL.md`.
3. Copy `features.example.yaml` to `<project>/.agents/skills/concertmaster/features.yaml` and fill it in (below).
4. Run every command from the skill directory (`cd <project>/.agents/skills/concertmaster`), or with its full path: `scripts/status.sh page` does not exist anywhere else.

The smallest ledger that works is `{"workers": {}, "blockers": {}, "ownerNeeds": []}` in `$CM_HOME/ledger.json`: every feature then reads as asleep, with nothing assigned. With no ledger at all every feature is amber ("facts missing") and the page says what waits for you is unknown, not empty.

`plugly item check` and `--publish` only answer inside a Plugly agent terminal: anywhere else they refuse with `item_caller_forbidden`. The page and `chat` text are built without it, but its check and a publish need that terminal. `detail` (the view by computer) needs the ledger and runs on the concertmaster's own host.

## What you need

- `node` 20 or newer, `yq`, `gh` (signed in) and `git` on the computer that runs the concertmaster.
- A ledger at `$CM_HOME/ledger.json` (the concertmaster's own), which gives the agents, the blockers and the open asks.
- The `plugly` command, for the rich item and for the version each paired computer runs. Without it the page still builds,
  those two parts say "unknown".

## Fill in features.yaml, top to bottom

| Block | What to put | If you have none |
|---|---|---|
| `project` | name, time zone, how often the concertmaster checks (`interval_minutes`), the id the page is published under | required |
| `repos` | the repositories whose merged changes the page reports; the first is the main one | required |
| `versions` | where published versions are recorded (`tracks`: a tag pattern and how the release text names its build commit), where cut but unpublished versions live (`cuts`), the issue that holds the notes and try-out list of a version | **leave `versions` out** and set `project.merge_ships: true` if a merge really deploys: a merged change is then green. Without that setting a merge alone is never evidence of a release and stays blue |
| `hosts` | `source: plugly` to ask each paired computer for its version; `alias` renames a computer on the page (computer names appear as reported, so alias any that carries a person's name) | leave out: "Where it runs" says unknown |
| `checks` | the names of required checks. A failed one turns the change red; `feature` is the feature that turns red when one fails on the main branch | `required: []`: GitHub checks are not part of the gate |
| `faults` | the issue labels that mean a live fault | `labels: []` |
| `technical` | title types and scopes of small technical changes: one line with a count, no sentence | leave the defaults |
| `cli` | the command that publishes rich items and lists paired computers | `plugly` |
| `needs` | `ledger_key`: the ledger list the concertmaster keeps for what needs the owner (id, text, feature, since, optional item). Agent states never go there: they show inside their feature | required |
| `features` | your features, at most a dozen | see below |

## The features

One entry per thing the owner would name. A change belongs to exactly one feature, found in this order: the issue it
closes (`issues`), then the scope of its title (`feat(voice): ...` is `voice`), then the agent that made it (`lanes`, names
with `*`), and `words` (a word of the title that names it). A feature marked `fallback: true` (for example "The app itself") is read last, so an issue, a title word or an agent of another feature wins over its scopes. A change that still fits nothing is named by the model that writes its sentence (marked "placed by a guess"). What matches nothing is "Not sorted" and turns amber, so the list is never silently wrong: add the line that
sorts it. `blockers` names the ledger blockers that hold a feature. `versions.skipped` lists a version that will never be published: its changes count for the next cut that holds them. `faults.amber` lists known faults that are only amber. `hosts.alias` renames a computer on the page.

An agent the ledger knows but the health check does not find alive, or that is silent for 7 days, is not shown and sets no colour; its name is printed at the end of each run so the ledger can be cleaned.

## Run it

```bash
scripts/status.sh page              # builds the page, checks it with `plugly item check`, publishes nothing
scripts/status.sh page --publish    # the same, then publishes the one living item and keeps a dated snapshot
scripts/status.sh chat              # the short form as text
scripts/status.sh explain <feature> # a page of its own for one feature; <feature> is an id from features[].id
scripts/status.sh words             # writes the missing plain sentences once and stores them
scripts/status.sh detail            # the old view by computer, for faults
```

- The page is published as a living page: it stays pinned in the owner's To read column, one for each project, and an unchanged republish does not make it unread again. A Plugly host from before reading refuses the mark; the page then goes without it and says so. Set `page.living: false` in `features.yaml` to leave the mark off.
- One publish of a page runs at a time (a lock file with the process id). A first publish whose answer was lost leaves a marker; the next run looks for the page by its title and revises it instead of making a second one. A failed check or publish is exit code 1 and does not move the "new since you looked" baseline; `--save` keeps a snapshot on purpose.
- `words.batch` must be a whole number above 0, and `words.timeout_seconds` (default 180) stops a model that does not answer.
- The first run compares with the last 24 hours. A snapshot is kept when you publish or pass `--save`. Until the host can say that a page was opened, a publish within `news.min_gap_hours` (12) of the previous one keeps comparing with the older snapshot, so an unread page does not use up the news.
- `words` asks a model once per change and stores the answer in `$CM_HOME/status/words.json`. Until a change has its
  sentence the page shows its title with the type, the scope and the numbers taken off. Change the model in `words.command`: a list such as `[claude, -p, --tools, "", --strict-mcp-config]` keeps the empty argument, and the model should run with no tools and no MCP servers, because what it reads (titles and texts of pull requests) is never trusted. It runs in an empty folder, and only an answer about a change of the batch it was asked about is taken. Text from outside the page writer loses its links, images, tags and web addresses before it reaches the page.
- The colours are computed by `scripts/status/model.mjs` from facts. An agent supplies facts, never a colour; a merged
  change is never green; a project with versions is green only when every change is in a published version.

## Check your adoption

```bash
node --test .agents/skills/concertmaster/scripts/status/status.test.mjs   # the rules, on made-up data
scripts/status.sh chat                                        # your real data, in the chat form
```

Read the chat form once and check three things: nothing important is "Not sorted", every feature says why it has its
colour, and the numbers of merged but unpublished changes match what you know.

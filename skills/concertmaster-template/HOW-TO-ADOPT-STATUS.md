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
| `repos` | the repositories the page reports; the first is the main one. Each has its own `branch` (default `main`): only changes merged into it count. See "Several repositories" below | required |
| `versions` | where published versions are recorded (`tracks`: a tag pattern and, with `built_from`, how the release text names its build commit. Without `built_from` the commit is the one the release tag points to in `repo`; with it, a text that does not match leaves the version unknown), where cut but unpublished versions live (`cuts`), the issue that holds the notes and try-out list of a version | **leave `versions` out** and set `project.merge_ships: true` if a merge really deploys: a merged change is then green. Without that setting a merge alone is never evidence of a release and stays blue |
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
with `*`), and `words` (a word of the title that names it). A feature marked `fallback: true` (for example "The app itself") is read last, so an issue, a title word or an agent of another feature wins over its scopes and words. A change that stays under "Not sorted" for good is sorted by a word of its title, on any feature. A change that still fits nothing is named by the model that writes its sentence (marked "placed by a guess"). What matches nothing is "Not sorted" and turns amber, so the list is never silently wrong: add the line that
sorts it. `blockers` names the ledger blockers that hold a feature. `versions.skipped` lists a version that will never be published: its changes count for the next cut that holds them. `faults.amber` lists known faults that are only amber. `hosts.alias` renames a computer on the page.

A stopped agent with work turns its feature red. An agent the ledger knows but the health check cannot place, or that is silent for 7 days, is not shown and sets no colour; its name is printed at the end of each run so the ledger can be cleaned.

## Several repositories

Every entry of `repos` is read: merged changes, open pull requests, failed checks and live faults. With one entry nothing below applies.

- A change or an issue of a repository other than the first is written `name#12` on the page, `owner/name#12` when two entries share the name; one of the first is `#12`. Names are compared without regard to case. What was stored by number alone is read as the first entry's of that moment; `words` rewrites its sentences so, and a run that saves a snapshot rewrites the snapshots.
- A feature can name repositories (`repos: [owner/name]`, slugs from `repos`). A change of such a repository belongs to that feature unless an issue it closes sorts it elsewhere; scopes and words are looked at after that. A feature's `issues` are numbers of the repositories it names, or of the first one when it names none. `faults.amber` numbers are of the first repository; write `owner/name#12` for another.
- A version track belongs to the entry whose `slug` is its `repo`; a track that names any other repository (a separate releases repository) belongs to the first. The release history is read from that entry's `checkout`. A repository with no track follows `project.merge_ships` on its own; what it ships by merging has its own list under Finished work. Two tracks may not share an `id`.
- A `versions.skipped` or `versions.stopped` version is of the first repository; write `track:1.2.0` for one track. A release note belongs to the tracks of the repository that holds `notes_issue`.
- Required checks are `checks.required` on each repository's own main branch; `required_checks` on an entry replaces the list for that repository (`[]`: none).
- A repository that cannot be read is named under "Facts missing" and in the news as unknown; what was seen of it before is kept, so it is not reported as new later. A repository the last page never read is compared with the last 24 hours. An unreadable repository also makes unsure only its own part: the features that name it, and, when it is the first repository or no feature names it, the features that name none.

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
- Publish from the folder that published the page before. The app knows who holds an item by the folder, so a publish from another folder is refused.
- Write everything that waits for the owner into the ledger's `ownerNeeds` list. The page cannot see a question asked only in a chat or a comment, and then says nothing waits.
- One publish of a page runs at a time: a folder `status/item-<page>-<project>.lock`, made with mkdir. A lock left behind is never taken over by a script: the message names the process and the time, and says to remove the folder by hand (`rm -r`) once that run is gone.
- A first publish whose answer is lost leaves a pending marker with its time, and the next publish refuses: the script never guesses. Look for the page in the app, or with `plugly item list`. If it is there, run with `--item <id>`; if it is not, run with `--new`. The item, the marker and the lock are kept for each `project.item_scope`.
- The first run compares with the last 24 hours. A snapshot is kept when you publish or pass `--save`. Until the host can say that a page was opened, a publish within `news.min_gap_hours` (12) of the previous one keeps comparing with the older snapshot, so an unread page does not use up the news.
- `words` is off until `words.command` is set. It asks a model once per change and keeps the answers in `$CM_HOME/status/words-<project>.json`. Until a change has a sentence the page shows its title with the type, the scope and the numbers taken off. What it sends is each change's title and the first 1800 characters of its description, with credentials removed. Private names in that text are not removed: it goes to the same model provider the agents of the project already use on these repositories, so turn words on only where that is acceptable. Use a list such as `[claude, -p, --tools, "", --strict-mcp-config]` (it keeps the empty argument), so the model has no tools and no MCP servers; it runs in an empty folder and is killed, with everything it started, at `words.timeout_seconds` (default 180). `words.batch` must be a whole number above 0. A model that answers nothing, or nothing usable, is a failed run.
- The colours are computed by `scripts/status/model.mjs` from facts. An agent supplies facts, never a colour; a merged
  change is never green; a project with versions is green only when every change is in a published version.

## Check your adoption

```bash
node --test .agents/skills/concertmaster/scripts/status/status.test.mjs   # the rules, on made-up data
scripts/status.sh chat                                        # your real data, in the chat form
```

Read the chat form once and check three things: nothing important is "Not sorted", every feature says why it has its
colour, and the numbers of merged but unpublished changes match what you know.

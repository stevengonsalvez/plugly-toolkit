# plugly-toolkit: Portable AI-Agent Skills & Configs

One canonical source. Many AI tools. Write a skill once, install it into
Claude Code, Codex, Copilot, Gemini and Antigravity through `apm`, plus any
harness that reads `~/.agents/skills` (OpenCode, Kimi Code). Hermes reads
`~/.claude/skills`, so a Claude install covers it. Amazon Q, Cursor, Cline, Roo and
Clawdhub were only served by the removed installer: they are archived at tag
`archive/pre-apm-cleanup` and their rule directories stay here for reference.

This repository is the **sole canonical home** for the skills, agents and
plugins, installed through `apm` (see below). The legacy `bootstrap.js` installer
is archived at tag and branch `archive/pre-apm-cleanup`. It is consumed as an external
source by [`ainb`](https://github.com/stevengonsalvez/agents-in-a-box)
(the Rust unit manager) and is installable directly by any SKILL.md-aware
agent harness.

## Renamed from ainb-toolkit

This repository was `stevengonsalvez/ainb-toolkit`. GitHub redirects the old
URL, and the old names keep working:

| Old | New | What keeps working |
|---|---|---|
| `stevengonsalvez/ainb-toolkit` | `stevengonsalvez/plugly-toolkit` | old clone, apm and web URLs redirect. A raw URL to a file that no longer exists on `main` (for example `bootstrap.js`) returns 404: use the [archived installer](https://github.com/stevengonsalvez/plugly-toolkit/blob/archive/pre-apm-cleanup/bootstrap.js) |
| marketplace id `ainb-toolkit` | `plugly-toolkit` | plugins already registered as `<plugin>@ainb-toolkit` keep updating in place with `claude plugin marketplace update ainb-toolkit && claude plugin update <plugin>@ainb-toolkit`; fresh machines install `<plugin>@plugly-toolkit` |
| `AINB_TOOLKIT_DIR` | `PLUGLY_TOOLKIT_DIR` | the old variable is still read; the checkout probe also tries `~/d/git/ainb-toolkit` |

A plugin registered as `<plugin>@ainb-toolkit` needs no action: refresh it with
`claude plugin marketplace update ainb-toolkit`, then update each plugin in place with
`claude plugin update <plugin>@ainb-toolkit`. `tests/plugin/e2e-legacy-upgrade.sh`
(`npm run test:plugin:e2e:legacy`) exercises these commands, a rerun and the move below
against the real Claude CLI in a sandbox HOME. It is not run in CI and skips without the
`claude` CLI. Its legacy tree is the pinned pre-rename commit only in a clone with full
history; a shallow clone falls back to the current manifest renamed to `ainb-toolkit`,
which proves the update mechanics but not the shipped pre-rename plugin contents. To move a machine to the new marketplace id
yourself, keep the working copy until the new one is confirmed:

Run it as one chain, so a failure stops before anything is removed:

```bash
claude plugin marketplace add stevengonsalvez/plugly-toolkit \
  && claude plugin install godmode@plugly-toolkit \
  && LIST="$(claude plugin list --json)" \
  && printf '%s' "$LIST" | jq -es 'length == 1 and (.[0] | type == "array") and (.[0] | any(.[]; .id == "godmode@plugly-toolkit" and .enabled == true and .scope == "user"))' >/dev/null \
  && claude plugin uninstall godmode@ainb-toolkit
```

The old copy is only uninstalled after the new marketplace is registered, the new
plugin is installed, and the parsed registry shows that exact id enabled in the
user scope. The listing is captured first, so a call that prints valid output and then fails
does not pass either. Needs `jq`. If any step fails, the old
`godmode@ainb-toolkit` is still installed and keeps working: nothing was removed,
so fix the cause and rerun the chain, or keep using the old id with
`claude plugin marketplace update ainb-toolkit && claude plugin update godmode@ainb-toolkit`.
Never run the uninstall on its own first: a fresh
`claude plugin marketplace add stevengonsalvez/ainb-toolkit` now registers the
renamed manifest as `plugly-toolkit`, so the old id cannot be recreated once the
old copy is gone.

The `ainb` CLI, its `AINB_*` variables and the `test-ainb` skill belong to
[agents-in-a-box](https://github.com/stevengonsalvez/agents-in-a-box) and are
not renamed.

## Status

Active and experimental. The repository contains installable agent skills,
plugins, utilities, and a generated catalogue. Pin revisions for production
use, review external dependencies before installation, and run the checks
listed in [CONTRIBUTING.md](CONTRIBUTING.md) before submitting a change.

## Related repositories

| Repo | What it holds |
|---|---|
| **stevengonsalvez/plugly-toolkit** (this repo) | Canonical skills (`skills/`), agents (`packages/toolkit-agents/.apm/agents/`), utilities, home baselines (`baselines/`), the `external-dependencies.yaml` manifest, and the frozen `catalog.yaml` snapshot. The legacy `bootstrap.js` installer is archived at tag `archive/pre-apm-cleanup`. |
| [stevengonsalvez/agents-in-a-box](https://github.com/stevengonsalvez/agents-in-a-box) | The `ainb` TUI/CLI unit manager (Rust). Installs/browses skills from this repo as a pinned external source, generates the enriched `catalog-index.json` release asset, and ships the `reflect` plugin + `reflect-kb` retrieval CLI. |

---

## Install with `ainb` (recommended)

`ainb` (from the agents-in-a-box repo) treats this repo as an external
skill provider and handles install / update / sync / drift across tool
home dirs:

```bash
# Browse this repo's curated catalog
ainb skill browse "" --catalog ainb

# Add this repo as a source, then install any skill
ainb source add gh:stevengonsalvez/plugly-toolkit
ainb skill install gh:stevengonsalvez/plugly-toolkit@main/skills/<name> --targets claude --yes

# Verify + sync changes back to this repo
ainb skill check
ainb skill sync --to-repo
```

See the agents-in-a-box repo for `ainb` install (homebrew tap or
`cargo install`).

---

## Install with `apm` (fleet hosts)

One command installs the toolkit's skills, agents, hooks and plugins for Claude, Codex, Copilot, Gemini and
Antigravity, its skills and agents for OpenCode, and its skills for any harness that reads `~/.agents/skills` (Kimi Code):

```bash
apm install -g stevengonsalvez/plugly-toolkit#<sha> -t claude,codex,copilot,gemini,antigravity,opencode,agent-skills
```

`scripts/fleet-install.sh` does the same from a checkout, adds the context7 MCP server (declared in the
`apm/apm.yml` wrapper), and installs natively the Claude plugins apm cannot carry (caveman, ponytail, egm, reflect,
ainb-fleet, codex, caveman-stats):

```bash
scripts/fleet-install.sh                    # apm install -g at this checkout's commit, then native plugins
scripts/fleet-install.sh --ref <sha>        # a specific full 40-hex commit of this checkout; its manifests decide what is installed
scripts/fleet-install.sh --migrate-native   # first uninstall user-scope native copies of plugins apm now installs (hooks and skill-only)
scripts/fleet-install.sh --dry-run          # print what would run
```

It refuses to run while a native copy of a plugin apm installs (godmode, ...) still ships hooks, in any scope, because
both copies would register them. Native copies that only duplicate skills warn, with the uninstall commands.
`--migrate-native` removes a user-scope copy only when apm replaces all of it: the copy's hooks are ones apm installs,
and apm installs EVERY skill the copy ships. A skill-only copy that ships hooks, MCP servers or commands, or a skill
apm does not install (the higgsfield plugin ships one apm.yml leaves out; cloudflare ships an MCP server), is never
removed: the exact command is printed instead. Project and local scope copies are listed with the command to remove them.
Before the first uninstall it copies `~/.claude/plugins/installed_plugins.json` (verified with `cmp`, then published under a
unique name; symlinked `~/.claude` paths are refused) and journals each plugin in `~/.apm/.fleet-install.journal` before
uninstalling it. If apm fails or the run is interrupted, every journaled plugin that is no longer installed is installed
again by full id, each one checked against `claude plugin list --json` (listed, with its install dir on disk), after the saved
`installed_plugins.json` is put back. The rollback defers TERM, INT and HUP while it works (the run exits 143 afterwards), writes
to `<state dir>/fleet-install.log`, runs each reinstall in its own session under a timeout (`FLEET_INSTALL_TIMEOUT`, default 300
seconds), and clears the journal only when every step, the reinstalls included, succeeded; a plugin that is still missing fails
the run loudly (it is named, with the command) and its id stays in the journal. A journal left by a run
that was killed outright is finished at the next start, before anything else, with or without `--migrate-native`: the backup
it names is restored and every plugin it lists that is not installed is installed again (ones that are installed already
are left alone, and the journal is cleared). Run it with no other plugin operation on the host: it does not detect another `claude` process installing or
removing plugins. Duplicates are matched by full plugin id (`name@marketplace`, and the pre-rename marketplace id), read
from the selected ref's manifests: a same-name plugin from another marketplace is never touched. The skills apm installs
come from that ref: skill-folder dependencies in `apm.yml`, this repo's `skills/` and `plugins/<name>/skills/`, and
`apm_skills` in `external-dependencies.yaml` for a dependency that is a whole repo (it cannot be listed offline).
apm 0.29.0 can fail a second run with `Content hash mismatch` on our own packages. When every mismatched key is
`stevengonsalvez/plugly-toolkit` or one of its subpaths, the script moves `~/.apm/apm.lock.yaml` aside and runs a plain
`apm install -g` once more. It never runs `apm install -g --update`: that run once deleted the deployed skills of our own
plugins. Any other failure, including a mismatch on a third-party package, is final after one apm call. After the
reinstall, any third-party package whose resolved commit or content hash differs from the backed-up lock refuses the run
and restores the backup, unless the selected ref's `apm.yml` pins that dependency to exactly the new resolved commit (a pin bump).

Before anything changes, the script copies (`cp -a`) the skill and agent dirs of every target in the manifest
(`~/.claude/skills`, `~/.agents/skills`, `~/.claude/agents`, `~/.codex/agents`, `~/.config/opencode/...`, ...), the apm lock
and the manifest into a backup dir under `~/.local/state/plugly-toolkit` (`$XDG_STATE_HOME`), and journals its path first. The
files apm merges hook entries and MCP servers into are in that backup too (`~/.claude/settings.json`, `~/.codex/hooks.json`,
`~/.codex/config.toml`, `~/.gemini/settings.json`, `~/.copilot/mcp-config.json`, `~/.gemini/config/mcp_config.json`, and the
hook script dirs `~/.<harness>/hooks`), so a failed or killed apm run cannot leave a hook entry behind that then fires twice
next to the reinstalled native plugin. A restore puts every deploy dir back to its listing (what apm added is removed) and puts
back only the keys apm owns in the config files (`hooks`, `mcpServers`, the `[mcp_servers]` tables), never a whole file: the
harnesses write the same files themselves (compare-and-swap, retried). A symlinked config file, or a `~/.claude.json` that is
not valid JSON, refuses the run before anything changes. A killed run's journal also names its apm (pid, process group, start
time); while that apm is alive the next run refuses to recover. A backup that is incomplete or malformed is refused before anything
is restored or deleted, and the saved copy of Claude's plugin record is journaled so a recovery puts it back too. After apm succeeds, every skill (a folder with
a `SKILL.md`) and agent file that was healthy before and is gone or broken now (a dangling link, a missing `SKILL.md`) is a
loss: its name is printed, everything is restored from the backup (dirs, lock, manifest, removed native plugins), and the run
exits non-zero. Two things are not a loss: a name one of OUR packages no longer ships for that target at the selected ref (read
with `git ls-tree`, measured against the ref the previous run installed, for example Codex agents since issue #330), and a name
passed as `--accept-drop <name>` (repeat the flag per name). A third-party or unknown name that vanishes is a loss. A deploy dir
that cannot be read completely, or is behind a symlink, or a target this script does not know, aborts the run before apm runs.
A run killed outright is undone from the journal at the next start. apm refuses to deploy a skill over a symlink, and an earlier
skills installer leaves per-skill links `~/.claude/skills/<name> -> ../../.agents/skills/<name>`. A link in a skill deploy dir
that resolves to exactly `~/.agents/skills/<name>` is moved into the backup so apm deploys its own copy (put back on rollback,
and after a good run for a name our own packages do not ship, in a dir where apm deployed everything they ship); any other
symlink in a skill deploy dir refuses the run before apm runs. `--dry-run` changes nothing and lists both kinds with counts.
`--dry-run` prints blockers first, then only what a real run would do, and labels the rest remediation. Only plugins named
by an `apm_dependency` or `apm_skills_only` in `external-dependencies.yaml`, or by a `plugins/<name>` entry of this repo in
`apm.yml`, count as installed by apm. One run at a
time (`flock`); a failed or interrupted run restores the previous `~/.apm/apm.yml`. `--plugins native|apm` is deprecated and
ignored; `--plugins none` still skips the native plugins. Every entry in `apm.yml` is pinned to a commit
(`scripts/apm-pin.py` refreshes the pins from `~/.apm/apm.lock.yaml` after an `apm install -g`, and CI runs
`scripts/apm-pin.py --check apm.yml`, which also rejects branch, tag and short-sha refs); pinned is not reviewed, so read a skill before trusting it with credentials
(the Google Workspace, gogcli and cookie skills do touch them).

What each default target receives (what CI asserts on a fresh HOME per target):

| Target | Skills | Agents | Hooks | MCP (context7) |
|---|---|---|---|---|
| `claude` | yes | yes | yes | yes |
| `codex` | yes | yes | yes | yes |
| `copilot` | yes | yes | yes | yes |
| `gemini` | yes | no | yes | yes |
| `antigravity` | yes | no | no | no |
| `opencode` | yes | yes | no | no |
| `agent-skills` (`~/.agents/skills`) | yes | no | no | no |

OpenCode agents are not the Claude-format files. apm copies agent files unchanged, OpenCode refuses to load an agent
whose `tools` is not a name-to-boolean mapping, and Claude Code reads that mapping as all tools, so one file cannot serve
both. The Claude-format agents live in `packages/toolkit-agents` (not deployed to opencode); the OpenCode ones live in
`packages/toolkit-agents-opencode` (deployed to opencode only), generated by `scripts/generate-opencode-agents`.
A writer agent carries deny rules for every tool its Claude source does not list (tools it lists stay under your own
OpenCode permission policy). A read-only agent (one whose source lists no Write, Edit or MultiEdit) starts from `"*": deny`,
so nothing unmapped or added by an MCP server reaches it, then gets read, grep, glob and list, `ask` for bash and the web
tools where its source grants them, and keeps OpenCode's `ask` rule for env files. `scripts/opencode-agent-policy.json`
pins exactly which rules each agent may have, and CI runs mutations (Bash or Edit added to a read-only agent, a scoped
allow) against the real CLI. CI fails when the two trees drift, and loads every installed agent in the real OpenCode CLI and checks the
permissions it resolves. The root `plugin.json` must not name `agents`: apm would deploy them to every target.

Skills deliberately not installed by apm, so a diff against a long-lived host shows them as extra: the NanoClaw
and OpenClaw sets (handled separately), plugin-owned skills (caveman, beads, higgsfield, cloudflare,
browser-harness; Orca's own skills ship with Orca), the plugly project skills, and the machine-local
`concertmaster`, `review-this` and `orca-model-fleet`. The fpl skills live in `stevengonsalvez/fpl`.

`apm.yml` at the repo root is the package; `apm/apm.yml` is the thin wrapper that adds the MCP servers. apm can only relocate a hook written as `"${CLAUDE_PLUGIN_ROOT}/path"`, so a plugin whose hooks build
the root another way ships a generated `hooks/claude-codex-hooks.json` for apm (see
`plugins/godmode/scripts/gen-claude-codex-hooks.cjs`); the native runtimes keep reading `hooks/hooks.json`.

---

## Home config (not installed by apm)

apm installs skills, agents, plugin hooks and MCP servers. It does not install the tool home config: `baselines/claude-code-4.5/{CLAUDE.md,settings.json,statusline.sh,output-styles}`, `utilities/hooks` (the `pre_tool_use.py` family that `langfuse-setup` relies on), `utilities/utils`, `utilities/reflections`, and the Codex `baselines/codex/config.toml` and `AGENTS.md` symlink. `scripts/install-home-config` copies them and never overwrites an existing file, so a machine's own `settings.json`, statusline and `CLAUDE.md` survive. It requires absolute `HOME`, `CLAUDE_CONFIG_DIR` and `CODEX_HOME`, refuses to write through a symlinked directory below the config root, checks every source before the first write and renames each file into place, so an interrupted run leaves no truncated file. An `AGENTS.md` that already exists (including a symlink) is kept; a new one links to the Claude `CLAUDE.md`, which must be a regular file:

```bash
scripts/install-home-config --dry-run   # list what would be copied or kept
scripts/install-home-config             # copy only what is missing
```

`CLAUDE_CONFIG_DIR` and `CODEX_HOME` override `~/.claude` and `~/.codex`. Repo-side changes to a file that already exists on a machine do not propagate; adopting one is a hand-merge (see `skills/sync-learnings/SKILL.md`, "Files the archived installer did NOT redeploy over").

---

## Legacy installer (archived)

The `bootstrap.js` node installer, the Nix flake, the catalog generator and the manifest
scripts are no longer on `main`. They are kept at tag and branch `archive/pre-apm-cleanup`; check
that ref out if you need one. Install through `apm` or `ainb` (above). To use the flake,
pin the archive ref, since `main` no longer has a `flake.nix`:

```bash
nix build "github:stevengonsalvez/plugly-toolkit?ref=archive/pre-apm-cleanup#skills"
```

---

## Plugins (in-repo marketplace)

This repo is also a Claude Code plugin **marketplace**
(`.claude-plugin/marketplace.json`). Plugins live under `plugins/<name>/` and
install via the plugin CLI or `apm` (strangler pattern: families migrate from
`skills/` to plugins when touched):

```bash
claude plugin marketplace add stevengonsalvez/plugly-toolkit
claude plugin install godmode@plugly-toolkit
```

First migrant: **godmode** (hook-enforced status publishing, cross-machine
sidecar sync on `refs/godmode/<slug>`, single-driver lease). Details:
`docs/godmode-plugin.md`. Updating own plugins: edit here, bump the version
(all three provider manifests together; `claude plugin update` delivers ONLY
on a version change, observed 2026-07-16), push, then
`claude plugin marketplace update <id>` then `claude plugin update <name>@<id>` on each machine, where `<id>` is the marketplace id you registered (`plugly-toolkit`, or `ainb-toolkit` on a machine not yet migrated).

## Repository layout

This repo is **flattened**: the canonical source trees live directly at
the repo root (there is no `packages/` wrapper). `apm` and `scripts/fleet-install.sh`
install the skills, agents and plugins listed in `apm.yml` (or individually
by `ainb`); `scripts/install-home-config` installs the home config. The per-tool
rule directories and the rest of the tree are not installed.

```
skills/                 91 skills: agent-invokable SKILL.md bundles
packages/toolkit-agents/.apm/agents/   16 agents across 5 categories
├── (root)              distinguished-engineer, web-search-researcher
├── engineering/        code-archaeologist, code-reviewer, docs, perf, security, test-engineer
├── meta/               agentmaker (create new agents)
├── swarm/              leader/worker primitives for multi-agent work
└── universal/          backend, frontend, superstar, deep-reasoner, fast-worker
utilities/
├── config/             Shared tool config templates
├── hooks/              Event hooks (session-start, pre-commit, etc.)
├── reflections/        Session reflection templates
└── utils/              Shell utility libraries
```

Home config baselines for Claude Code, Codex, Copilot, Gemini and Antigravity live in `baselines/` (reference copies, not installed by apm; see `baselines/README.md`).

> The **plugly-memory** Claude Code plugin and its retrieval CLI are NOT in
> this repo: they live in
> [stevengonsalvez/plugly-memory](https://github.com/stevengonsalvez/plugly-memory)
> and replace the retired `reflect` plugin and `reflect-kb` CLI. Install with
> `claude plugin marketplace add stevengonsalvez/plugly-memory && claude plugin install plugly-memory@plugly-memory`;
> `scripts/fleet-install.sh` does this from `external-dependencies.yaml`.

### Skills at a glance (91 total, grouped by purpose)

<details>
<summary><b>Planning & Workflow</b> (15)</summary>

`plan` · `plan-gh` · `plan-tdd` · `implement` · `validate` · `workflow` · `discuss` · `brainstorm` · `interview` · `critique` · `research` · `handover` · `prime` · `recover-sessions` · `make-a-goal`
</details>

<details>
<summary><b>Coding & GitHub</b> (13)</summary>

`coding-agent` · `spawn-agent` · `attach-agent-worktree` · `list-agent-worktrees` · `cleanup-agent-worktree` · `merge-agent-work` · `do-issues` · `gh-issue` · `make-github-issues` · `find-missing-tests` · `commit` · `sync-learnings` · `git-history-surgery`
</details>

<details>
<summary><b>Multi-agent / Swarm</b> (7)</summary>

`swarm-create` · `swarm-join` · `swarm-status` · `swarm-inbox` · `swarm-shutdown` · `swarm-orchestration` · `swarm-agent-troubleshooting`

> Read more: [Progressive subagents](https://stevengonsalvez.com/tools-tips/progressive-subagents), chaining agents without blowing the context budget.
</details>

<details>
<summary><b>Session & Learning</b> (8)</summary>

`session-info` · `session-metrics` · `session-summary` · `health-check` · `instincts` · `reflect` · `compound-docs` · `research-cache`
</details>

<details>
<summary><b>Testing</b> (5)</summary>

`expect-test` · `webapp-testing` · `browser-verify` · `test-driven-development` · `mobile-e2e-mcp`
</details>

<details>
<summary><b>Design & UI</b> (13)</summary>

`frontend-design` · `frontend-slides` · `liquid-glass` · `tui-style-guide` · `ui-ux-pro-max` · `react-components` · `stitch-design` · `stitch-loop` · `shadcn-ui` · `design-md` · `enhance-prompt` · `remotion` · `remotion-best-practices`
</details>

<details>
<summary><b>Dev infra & tooling</b> (12)</summary>

`tmux-monitor` · `tmux-status` · `start-local` · `start-ios` · `start-android` · `expose` · `plugins` · `oracle` · `debug-bridge` · `media-processing` · `standup` · `tmux-message`

> Read more: [oracle](https://stevengonsalvez.com/tools-tips/oracle), reaching for a second-opinion reasoning pass mid-task.
</details>

<details>
<summary><b>Security & Observability</b> (6)</summary>

`security-audit` (external, Cloudflare) · `security-scan` · `sentry-cli` · `posthog-replay-analysis` · `claude-langfuse` · `langfuse-setup`
</details>

<details>
<summary><b>Research & Knowledge</b> (4)</summary>

`crypto-research` · `nano-banana-pro` · `notebooklm` · `explain-to-me`
</details>

<details>
<summary><b>Productivity</b> (5)</summary>

`resume-formatter` · `ats-resume-matcher` · `retro-pdf` · `skill-creator` · `token-usage`
</details>

<details>
<summary><b>Meta / autonomous patterns</b> (5)</summary>

`autonomous-loops` · `agent-ops` · `cost-aware-pipeline` · `scrapling-official` · `fireworks-tech-graph`

> Read more: [The Token Optimisation Playbook](https://stevengonsalvez.com/blog/token-optimisation-playbook) and [Token Optimisation 101](https://stevengonsalvez.com/tools-tips/token-optimisation-101), the thinking behind `cost-aware-pipeline` and the token/burndown skills.
</details>

---

## External dependencies (`external-dependencies.yaml`)

Skills and plugins authored elsewhere, installed by `apm` and
`scripts/fleet-install.sh` into each tool's home dir. Sections in the manifest:

| Section | Install mechanism | Target |
|---|---|---|
| `bundled-skills` | (included in `skills/`) | deployed by apm |
| `agent-skills` | pinned apm git dependency in `apm.yml` | `~/.TOOL/skills/<name>/` |
| `claude-plugins` | `claude plugin marketplace install` | Claude plugin cache |
| `npx-skills` | `npx skills add <pkg> --yes` | `~/.agents/skills/` (then symlinked into tool dirs) |
| `nanoclaw-skills` | Synced from `stevengonsalvez/nanoclaw` container/skills/ | `~/.claude/skills/` (shared with claude-code-4.5) |
| `security-skills` | Installed into security-focused agents | tool-specific |
| `mcp-servers` | `claude mcp add` (user scope) | `~/.claude.json` |
| `mcporter-servers` | `mcporter.json` | `~/.mcporter/` |
| `marketplaces` | `claude plugin marketplace add` | Claude plugin cache |

> On why we lean on `mcporter` rather than piling on raw MCP servers, see [Why MCP is mostly the wrong abstraction](https://stevengonsalvez.com/blog/death-of-mcp).

### Key manifest flags

- **`applies-to: [claude, codex, copilot, gemini, hermes-agent, nanoclaw]`**: controls which tools install this entry
- **`catalog-only: true`**: listed for discoverability, never installed (useful for documenting alternatives)
- **`subpath: <dir>`**: repo has `SKILL.md` under a subdirectory; the installer extracts just that
- **`multi-subpath: <dir>`**: repo bundles multiple skills under `<dir>/<name>/SKILL.md`; the installer flattens each as a sibling install

### How the manifest is used

`scripts/fleet-install.sh` reads the entries carrying an `apm_dependency` and installs them through apm. Other entries document external sources. The legacy installer that generated per-tool `setup-external.sh` scripts from this manifest is archived at tag `archive/pre-apm-cleanup`.

### Migrating `security-audit` (bundled to external)

`security-audit` is no longer bundled in `skills/`. It is Cloudflare's [security-audit-skill](https://github.com/cloudflare/security-audit-skill), pinned to one commit and installed through `external-dependencies.yaml` and `apm/apm.yml`. The `/security-audit` trigger is unchanged; the old single-file red/blue/auditor behaviour is not.

| Removed | Now |
|---|---|
| `--quick` (secrets + OWASP top 10) | Ask for the `quick` profile in the request (`standard` unless you ask otherwise; `deep` is available) |
| `--scope auth\|api\|data\|infra` | Name the paths or area in the request (recorded as `scope_paths`) |
| `--report` (report from last audit) | Every full run writes `REPORT.md`, `FINDINGS-DETAIL.md`, `NEEDS-VALIDATION.md` and `findings.json`; read those |
| `fix`, `fix critical` (apply verified patches) | No equivalent: source inspection is read-only. Apply fixes yourself from the report |

Machines that still have the old real directory at `~/.claude/skills/security-audit/` (a plain directory, not a symlink) keep running the old skill until it is replaced, and the install replaces it with no backup of its own. Do not use the archived `bootstrap.js` (tag `archive/pre-apm-cleanup`) for this: on a home install it rewrote `~/.claude/CLAUDE.md` and can overwrite custom instructions. The blocks below need bash or zsh (process substitution) and GNU `find` (`-printf`) and `diff` (`--no-dereference`).

**1. Back up once, outside `skills/`** (a copy inside `skills/` would load as a second `security-audit`):

```bash
SK=~/.claude/skills/security-audit
BK=~/security-audit.old-$(date +%Y%m%d-%H%M%S)
meta() { find "$1" -printf '%m %u %g %y %l %P\n' | sort; }
if [ -d "$SK" ] && [ ! -L "$SK" ]; then
  cp -a "$SK" "$BK" \
    && diff -r --no-dereference "$SK" "$BK" \
    && diff <(meta "$SK") <(meta "$BK") \
    && touch "$BK.verified" && echo "backup OK: $BK" || echo "backup FAILED: stop here"
else
  echo "no real old directory at $SK (absent, or already a symlink): skip the backup"
fi
```

Continue only after `backup OK` or the skip message. `diff -r` proves file contents match; `meta` proves relative paths, modes, owners, types and link targets match (no sizes, totals or times). It does not prove ACLs or extended attributes.

**2. Install the pinned skill** (the `security-audit` `install:` line in `external-dependencies.yaml`, commit `c1c8a8c1471069fb0e188eeaff69b8e8db6564a8`):

```bash
npx skills add 'https://github.com/cloudflare/security-audit-skill#c1c8a8c1471069fb0e188eeaff69b8e8db6564a8' --skill security-audit -g -y -a claude-code codex github-copilot antigravity gemini-cli
```

**apm instead of npx:** plain `apm install` is project scope and does not restore a global skill. After step 1, move the old directory aside with `mv "$SK" ~/security-audit.moved-$(date +%Y%m%d-%H%M%S)`, then run `scripts/fleet-install.sh --plugins none` from the root of this checkout (it needs `apm`, `yq`, `jq`, `git` and `flock`, copies `apm/apm.yml` to `~/.apm/apm.yml` and runs `apm install -g`). If it fails, fix the cause and rerun only `scripts/fleet-install.sh --plugins none`, never the step 1 block. The script exits non-zero when `apm install -g` fails (and restores your previous `~/.apm/apm.yml`); the next check is still required.

**3. Check the new skill before calling the migration done.** It needs `SKILL.md` and the shipped `validate-findings.cjs` to be regular files (symlinks to regular files pass; a FIFO or other special file fails before `grep` can block on it), then looks for two markers from the pinned upstream `SKILL.md` that the old bundled skill lacks. A missing file or any `grep` error counts as failure:

```bash
if [ -f "${SK:?set SK as in step 1}/SKILL.md" ] && [ -f "$SK/validate-findings.cjs" ] && grep -qF 'validate-findings.cjs' "$SK/SKILL.md" && grep -qF 'validate-coverage-ledger.cjs' "$SK/SKILL.md"; then
  echo "new skill in place"
else
  echo "new skill NOT in place (missing, unreadable or still the old skill)"
fi
```

**Recovery:** if step 3 does not print `new skill in place`, restore the backup. Set `SK` and `BK` as in step 1 (the backup path from then). Nothing is moved unless a non-empty backup with its `$BK.verified` stamp (written by step 1, next to the backup) exists. The `mv` moves any existing path aside, including a dangling symlink; `cp -a` runs only once the path is absent, so a failed `mv` never nests the backup inside a leftover directory, and a failed copy is reported separately:

```bash
SK=${SK:?set SK as in step 1}; BK=${BK:?set BK to the step 1 backup path}
if [ -d "$BK" ] && [ -n "$(ls -A "$BK")" ] && [ -f "$BK.verified" ]; then
  { [ ! -e "$SK" ] && [ ! -L "$SK" ]; } || mv "$SK" ~/security-audit.failed-$(date +%Y%m%d-%H%M%S)
  { [ ! -e "$SK" ] && [ ! -L "$SK" ]; } && { cp -a "$BK" "$SK" || echo "restore copy FAILED"; } || echo "path still present: not restoring"
else
  echo "no verified backup at $BK (needs a non-empty directory and $BK.verified): nothing moved"
fi
```

---

## Supported tools

`apm` targets: `claude`, `codex`, `copilot`, `gemini`, `antigravity`, `opencode` and `agent-skills` (any harness that reads `~/.agents/skills`, such as Kimi Code). OpenCode gets skills and agents (see above).

| apm target | Home dir | Notes |
|---|---|---|
| `claude` | `~/.claude/` | Skills, agents, plugin hooks. Hermes and nanoclaw read this dir |
| `codex` | `~/.codex/` | Skills, agents, hooks |
| `copilot` | `~/.copilot/` | GitHub Copilot CLI |
| `gemini` | `~/.gemini/` | Gemini CLI |
| `antigravity` | `~/.gemini/antigravity-cli/` | Antigravity CLI |
| `opencode` | `~/.config/opencode/` | Skills and agents (generated, OpenCode format) |
| `agent-skills` | `~/.agents/skills/` | Skills only |

Not served by the current installer, archived at tag `archive/pre-apm-cleanup` (the directories `amazonq/`, `cursor/`, `cline/`, `roo/`, `clawdhub/`, `general-rules/`, `claude-desktop/`, `ccstatusline/`, `otel/`, `knowledge/` and `workflows/` were removed from main and live in that tag): Amazon Q, Cursor, Cline, Roo and Clawdhub. Copy their rule files by hand, or check out the tag and run its `bootstrap.js`.

---

## Workflow: add a new skill end-to-end

1. **Author**: create `skills/<name>/SKILL.md` with frontmatter `name`, `description`, and a matching body.
2. **Test locally**: copy to `~/.claude/skills/<name>/` and invoke via the skill harness. (Or run `scripts/fleet-install.sh --dry-run` to see what apm would deploy.)
3. **Propagate**: `scripts/fleet-install.sh` for apm targets, or `ainb skill install` per tool.
4. **Verify**, from the repo root: `scripts/check-agentskills-conformance skills` and `python -m pytest -c tests/pytest.ini tests/e2e -m "not heavy"`.
5. **Commit**: canonical changes go in `skills/<name>/`.

For **externally-authored** skills (git clones), add an entry to
`external-dependencies.yaml` under `agent-skills:` and set `applies-to`
appropriately; add an `apm_dependency` for `scripts/fleet-install.sh` to install it.

---

## Spec-Driven Development (SDD)

Spec Kit integration drives a spec → plan → tasks workflow via slash
commands in Claude Code.

```bash
# The `--sdd` installer step went away with `bootstrap.js` (tag `archive/pre-apm-cleanup`).
# Install Spec Kit assets into the project from its own repository, then in Claude Code:
/specify "Your feature"
/plan
/tasks
```

- Artifacts land under `specs/<feature-branch>/` (spec.md, plan.md, research.md, data-model.md, contracts/, quickstart.md, tasks.md)
- Works on any `^[0-9]{3}-` feature branch

---

## References

- **Manifest**: [`external-dependencies.yaml`](external-dependencies.yaml)
- **Internal catalog**: [`catalog.yaml`](catalog.yaml), auto-generated filesystem-derived manifest of every skill, agent and utility this repo owned (the "internal" set; anything installed but not listed here is external). Frozen: its generator is archived at tag `archive/pre-apm-cleanup`, and its `workflows` and `output-styles` entries now live in that tag and in `baselines/`.
- **Legacy installer source**: tag `archive/pre-apm-cleanup` (`bootstrap.js`)
- **Unit manager (`ainb`)**: [stevengonsalvez/agents-in-a-box](https://github.com/stevengonsalvez/agents-in-a-box)

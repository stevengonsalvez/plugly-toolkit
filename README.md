# plugly-toolkit

Skills, agents, hooks and MCP servers for AI coding harnesses, kept in one repo and installed with [apm](https://github.com/microsoft/apm). The root `apm.yml` is the only install path: `apm install -g` on one machine, or `scripts/fleet-install.sh` on a host that also needs the Claude plugins apm cannot carry. Every manifest entry is pinned to a commit; pin your own install the same way and read a skill before trusting it with credentials (the Google Workspace, gogcli and cookie skills touch them).

Status: active and experimental. The legacy installers are archived (see [Archive](#archive)).

- [Install](#install): apm one-liner, fleet script, `--migrate-native`
- [Harness support](#harness-support): what each harness receives, and what is not verified
- [Home config](#home-config): `baselines/` and `scripts/install-home-config`
- [Upgrading](#upgrading): from the old installer or `<plugin>@ainb-toolkit` ids
- [Archive](#archive): what moved to `archive/pre-apm-cleanup`
- [Contributing and testing](#contributing-and-testing): the gate commands

---

## Install

### 1. Get apm

CI pins apm 0.29.0, the version this repo is verified against.

```bash
pip install "apm-cli==0.29.0"      # as CI does
uv tool install apm-cli==0.29.0    # or with uv
apm --version
```

### 2. One machine: `apm install -g`

```bash
SHA="$(git ls-remote https://github.com/stevengonsalvez/plugly-toolkit refs/heads/main | cut -f1)" \
  && [[ "$SHA" =~ ^[0-9a-f]{40}$ ]] \
  && apm install -g "stevengonsalvez/plugly-toolkit#$SHA" -t claude,codex,copilot,gemini,antigravity,opencode,agent-skills
```

The chain stops, with nothing installed, if the lookup fails or does not return a full commit (bash or zsh).

Drop the targets you do not use. This installs skills, agents and hooks. It does not install the context7 MCP server: that lives in the `apm/apm.yml` wrapper, because a package that declares MCP makes apm exit 1 for a target with no MCP client (opencode, agent-skills) when it is the only target.

### 3. A fleet host: `scripts/fleet-install.sh`

Needs `apm`, `yq`, `jq` and `git` (plus `flock` for a real run). `claude` is optional: without it the native plugin step is skipped.

```bash
git clone https://github.com/stevengonsalvez/plugly-toolkit && cd plugly-toolkit
scripts/fleet-install.sh --dry-run        # read this output first
scripts/fleet-install.sh                  # then the real run, at this checkout's HEAD
```

Variants (run one; every line is valid as written):

| Flag | Example | Meaning |
|---|---|---|
| `--dry-run` | `scripts/fleet-install.sh --dry-run --migrate-native` | Preview. Limits are listed under "Preflight order". |
| `--ref` | `scripts/fleet-install.sh --ref "$(git rev-parse HEAD)"` | A full 40-hex commit of this checkout (default: its `HEAD`). `apm.yml`, `external-dependencies.yaml` and `apm/apm.yml` are read from that commit, not from the work tree. |
| `--migrate-native` | `scripts/fleet-install.sh --migrate-native` | Uninstall the native copies apm replaces. Read the exposure under [`--migrate-native`](#--migrate-native) first. |
| `--plugins none` | `scripts/fleet-install.sh --plugins none` | Skip the native plugin step. Any other `--plugins` value is deprecated and ignored. |
| `--accept-drop` | `scripts/fleet-install.sh --accept-drop code-reviewer` | A skill or agent name that may vanish or break this run without counting as a loss (repeat the flag per name). See the loss check. |

#### Preflight order

A real run goes through these in order; the first refusal ends it.

1. Tools present; `--ref` is a full 40-hex commit that exists in this checkout; the three manifests are read from it.
2. Native duplicate check, which runs `claude plugin list --json` (the run dies if that fails). A blocker stops the run here (see `--migrate-native`).
3. `~/.apm` and its lock file `~/.apm/.fleet-install.lock` are created and locked (`flock`): a second run is refused.
4. Journal recovery of a killed earlier run (below).
5. If `~/.apm/apm.yml` exists and differs from the wrapper, a copy `~/.apm/apm.yml.bak-<time>.<random>` is written.
6. Input checks and inventory: a symlinked config file, a name with a tab or newline in a deploy dir, an unreadable or symlinked deploy dir, or a symlink in a skill deploy dir that is not one of the movable links (below) refuses the run.
7. The content backup, then the install.

A refusal at step 6 or 7 ends with `nothing was changed`; steps 3 and 5 may already have left the lock file, `~/.apm` and a `.bak-*` copy behind.

`--dry-run` is a preview, not a guarantee:

- It exits 0 even where a real run would stop; it prints `a real run would stop here` instead. Blockers come first, and anything a real run would not do is labelled remediation.
- It runs steps 1, 2 and the input checks, and lists symlinks in the skill deploy dirs. It takes no lock, does not run journal recovery (it only mentions a pending journal), does not inventory the deploy dirs and does not try the backup. An unreadable or symlinked agent dir, an unreadable `~/.claude.json` or a state dir it cannot use is only found by a real run.
- The script writes nothing. The `claude` CLI it calls may write its own files.

#### What a real run does after preflight

1. **Install.** Pins `apm/apm.yml` (the wrapper: the root package plus context7) to `--ref`, installs it as `~/.apm/apm.yml` and runs `apm install -g`. With `--migrate-native`, the matched native plugins are uninstalled first (journaled one by one).
2. **Own-package hash mismatch retry, third-party check, loss check** (below). Any refusal here restores the backup and exits non-zero.
3. **Commit.** The journal is removed and the backup is kept for audit.
4. **Codex agent cleanup** (below). It runs after the commit.
5. **Native Claude plugins** that apm does not carry, with `claude plugin install`. The list comes from `external-dependencies.yaml`; `--dry-run` prints it. (plugly-memory lives in [stevengonsalvez/plugly-memory](https://github.com/stevengonsalvez/plugly-memory).)

Run it as the only plugin operation on the host: it does not detect another `claude` process installing or removing plugins.

#### Loss check

After apm succeeds, the script compares what was deployed before with what is deployed now, by name only:

- a **skill** is a folder with a `SKILL.md` (links followed) in a skill deploy dir; an **agent** is any non-directory file in an agent deploy dir;
- it is a loss when one of those paths is gone, or a skill lost its `SKILL.md` or became a dangling link.

Not detected: changes inside a skill or agent that is still there, extra or edited files in a skill folder, and the content of hook and config files. A loss prints the names, restores the backup and exits non-zero.

A gone name is not a loss when:

- one of this repo's own packages stopped shipping it: a skill that the previously installed ref shipped and `--ref` does not, or an agent that `--ref` does not ship for that target, when `--ref` ships it for another target or the previous ref shipped it (for any target). The previous ref is read from the old `~/.apm/apm.yml` when its pin is a commit of this checkout; otherwise nothing counts as dropped by ref;
- it is named by `--accept-drop`. The match is case-insensitive, on the folder name of a skill or the file name of an agent (a `.agent.md`, `.md` or `.toml` suffix stripped), in any target and of either kind: one name covers every target and both a skill and an agent of that name.

Do not edit the skill and agent deploy dirs, or run a harness that writes to them, while a run or a recovery is in progress: a rollback puts each deploy dir back to the backup listing, so an entry that differs is replaced and an entry the backup does not have is removed, including anything added after the backup was taken.

#### Backup and recovery

- **Where.** Before anything changes, the deployed skill and agent dirs of every target in the manifest, the hook and config files apm merges into (`settings.json`, `hooks.json`, `config.toml`, the MCP server lists), the hook script dirs, `~/.apm/apm.lock.yaml` and the manifest are copied into a backup dir under `${XDG_STATE_HOME:-~/.local/state}/plugly-toolkit` (mode 0700; a relative `XDG_STATE_HOME` is treated as unset). It is never under `~/.apm` or a harness config dir, where apm or an agent could read it as primitives. A `complete` marker is written last.
- **Rollback.** If apm fails, a check fails or the run is interrupted, deploy dirs go back to the backup listing (what apm added is removed), the previous manifest and lock are restored, and removed native plugins are installed again. Of the config files only the keys apm owns (hooks, `mcpServers`, `[mcp_servers]`) are put back, never a whole file, because the harnesses write the same files.
- **Killed run.** The run is journaled in `~/.apm/.fleet-install.journal`. The next start finishes the job first, with or without `--migrate-native`: it restores the backup and reinstalls every journaled plugin that is missing. A backup without its `complete` marker is discarded (that run had changed nothing). A backup that has the marker but is malformed, or a journal that names a backup outside the state dir, refuses the run and is kept. While the apm of the killed run is still alive, the next run refuses and changes nothing.
- **After a good run** the backup stays for audit, with its config copies removed (they can hold secrets). The next good run moves the previous one to `<state dir>/trash.<date>/`; `trash.<date>` dirs older than 7 days are removed. The log is `<state dir>/fleet-install.log`.
- **Hash mismatch.** apm 0.29.0 can fail a re-run with `Content hash mismatch` on this repo's own packages. When every mismatched key is `stevengonsalvez/plugly-toolkit` or a subpath of it, the script moves `~/.apm/apm.lock.yaml` aside and runs a plain `apm install -g` once more. It never runs `--update` (apm 0.29.0 then deleted the deployed skills of our own plugins). Any other key, or a wrapped or truncated message, is final.
- **Third-party pins.** Only after such a retry, and only when a previous lock existed, the new lock is compared with the old one for third-party entries present in both. A changed resolved commit or content hash refuses the run and restores the backup, unless the commit changed and `apm.yml` at `--ref` pins that package to exactly the new commit (a pin bump). A changed hash under the same commit always refuses.
- **Symlinks.** apm refuses to deploy a skill over a symlink. A per-skill link `~/.<harness>/skills/<name>` that resolves to exactly `~/.agents/skills/<name>` or exactly `~/.claude/skills/<name>` (an earlier skills installer made them; a link inside either of those two dirs is never moved) is moved into the backup and put back on rollback. Any other symlink in a skill deploy dir refuses the run before apm runs. `--dry-run` lists both kinds.

#### Codex agents: generated, copied by fleet-install

Codex gets 12 of the 16 toolkit agents, the ones whose Claude source may write, and none through apm: apm converts a Claude agent for Codex to a file with only `name`, `description` and `developer_instructions`. The 4 agents that are read-only in their Claude source (`code-reviewer`, `code-archaeologist`, `deep-reasoner`, `web-search-researcher`) are **not shipped to Codex**, because Codex cannot make them read-only: it reads `sandbox_mode` in a role file and drops it, and the only thing a role can switch off (its features: shell, apps, plugins, memories) leaves the `apply_patch` tool and any MCP tool able to write. Both were measured with the real CLI and a mock model that tries to write ([issue 330](https://github.com/stevengonsalvez/plugly-toolkit/issues/330), kept true by `tests/e2e/test_codex_agents.py`), and issue 330 stays open for those four. No Codex agent file claims a restriction; Codex agents get no tool restriction at all. The agents are generated by `scripts/generate-codex-agents` into `packages/toolkit-agents-codex/agents/<name>.toml` (the first line says the file is generated and ends with the sha256 of the rest), and every real run of `scripts/fleet-install.sh`, after the install is committed, copies them to `~/.codex/agents`. A file there counts as the toolkit's own only if that first line is there and the hash still matches; only those are replaced in place. Any other file the step has a claim on is moved, never overwritten or deleted, into `~/.codex/agents.toolkit-removed-<date>.<id>/`, and the output names each one and why: a file of the same name that the toolkit did not write (an earlier apm copy, or yours), a generated file you edited, or a generated file the `--ref` no longer ships (retired). Other files stay. `--dry-run` prints what it would write and move. CI copies the generated files into a fresh home and runs the real Codex CLI there (pinned, no sign-in): `codex doctor --json` must report no unreadable agent role and `codex debug prompt-input` must list every agent. That checks the generated files and that Codex loads them, not the installer, which `tests/plugin/fleet-install.bats` covers in a throwaway home. Ten of the 12 still name one of the four in their instructions, so each of those files opens with a note to do that step in the main session instead; `baselines/codex/AGENTS.md` carries the same correction. The installer still links `~/.codex/AGENTS.md` to the Claude `CLAUDE.md` (tracked in a follow-up issue).

This step is outside the loss check and the rollback. A failed move ends the run after the install is committed. Run `scripts/fleet-install.sh --dry-run` first: it prints `+ move N toolkit agent(s) ... : <names>`, so check that list for your own agents. To undo, move the files back from the dated dir.

A symlinked `~/.codex` or `~/.codex/agents` is different at the two stages: the inventory before the install refuses the real run (nothing changed), and the cleanup's own check, which a dry run also reaches, only warns and skips the move.

#### `--migrate-native`

apm now installs some plugins that used to be native (godmode and others). A native copy next to the apm copy registers hooks twice or doubles skills.

| Situation | Without `--migrate-native` | With `--migrate-native` |
|---|---|---|
| User-scope copy that ships hooks apm installs, and apm installs every skill the copy ships | run aborts, exact uninstall command printed | copy uninstalled, **even if it also ships MCP servers or commands** |
| User-scope copy with no hooks, MCP servers or commands, and apm installs every skill it ships | warns, command printed | copy uninstalled |
| User-scope copy without hooks that ships MCP servers, commands or hooks apm does not replace, ships no skills, or ships a skill apm does not install | kept, reason and command printed | kept, never removed |
| User-scope hooks copy that ships a skill apm does not install | run aborts | run aborts, copy kept |
| Project or local scope copy | hooks copy aborts, skill-only copy warns, scoped command printed | same: only user scope is ever removed |

**Exposure.** For a hooks copy the script checks the skill names only. It does not check for MCP servers (`.mcp.json` or `mcpServers` in `plugin.json`) or a `commands/` folder, which apm skill folders do not replace. Such a copy is uninstalled and what it provided is gone. Before running with `--migrate-native`, read the `--dry-run --migrate-native` list of `claude plugin uninstall` commands and, for each plugin on it, look in its install dir (`installPath` in `claude plugin list --json`) for `.mcp.json` and `commands/`. If either is there, reinstall or replace it by hand afterwards, or do not migrate that plugin.

- **Matching** is by full plugin id (`name@marketplace`, plus the pre-rename marketplace id), never by bare name: a same-name plugin from another marketplace is untouched.
- **Before the first uninstall** it copies `~/.claude/plugins/installed_plugins.json` and journals each plugin before uninstalling it. On failure or interruption the file is put back and every removed plugin is installed again by full id, each checked against `claude plugin list --json`. A plugin still missing fails the run loudly (named, with the command) and its id stays in the journal.

---

## Harness support

What `apm install -g` delivers per harness. **yes** means CI asserts it on a fresh HOME: skills, agents and hooks per target by `scripts/assert-apm-install`, MCP once, in the wrapper-install HOME, by `scripts/assert-apm-inventory`. **no** means the repo's manifests or CI show none is installed. **not verified** means nothing in the repo asserts it either way.

| Harness | apm target | Skills | Agents | Hooks | MCP (context7) |
|---|---|---|---|---|---|
| Claude Code | `claude` | yes, `~/.claude/skills` | yes | yes | yes |
| Codex | `codex` | yes, `~/.agents/skills` | none through apm; 12 generated agents copied by `fleet-install.sh`, the 4 read-only ones not shipped (issue 330) | yes | yes |
| Copilot | `copilot` | yes, `~/.agents/skills` | yes | yes | yes |
| Gemini CLI | `gemini` | yes, `~/.agents/skills` | not verified | yes | yes |
| Antigravity | `antigravity` | yes, `~/.gemini/antigravity-cli/skills` | not verified | not verified | not verified |
| OpenCode | `opencode` | yes, `~/.config/opencode/skills` | yes (generated OpenCode format) | not verified | not verified |
| Kimi Code | `agent-skills` | yes, `~/.agents/skills` | not verified | not verified | not verified |
| freebuff | none | not supported | not supported | not supported | not supported |

Notes:

- **MCP** is installed only by `scripts/fleet-install.sh` (the wrapper), not by the plain `apm install -g stevengonsalvez/plugly-toolkit#<sha>`. `apm.yml` records that apm exits 1 for a package that declares MCP when the only target has no MCP client (`opencode`, `agent-skills`), which is why context7 lives in the wrapper. CI asserts context7 only for claude, copilot, gemini and codex; the other cells are not verified.
- **Codex agents**: apm installs none (it compiles the Claude-format agents for Codex without their `tools` restriction); CI asserts `~/.codex/agents` holds no files after a plain `apm install -g` (only the wrapper check, which runs `fleet-install.sh`, passes `--generated-codex-agents` and accepts exactly the generated files) and rejects an injected agent. `scripts/fleet-install.sh` copies the 12 generated agents that may write there instead, and the 4 read-only ones are not shipped to Codex: see [Codex agents: generated, copied by fleet-install](#codex-agents-generated-copied-by-fleet-install). A plain `apm install -g` does not touch them.
- **Agents** for `gemini`, `antigravity` and `agent-skills`: `packages/toolkit-agents` lists those targets in its `apm.yml`, but `assert-apm-install` has no agents dir for them, so nothing here proves they receive or load the agents.
- **Hooks** asserted in CI are the godmode hooks (`sync.sh`), for claude, codex, copilot and gemini only. Other plugin hooks arrive with their plugin dependencies and are not asserted per harness.
- **Kimi Code** has no apm target of its own. The `agent-skills` target writes `~/.agents/skills`, which the Kimi Code CLI docs list as a user-level skills directory (https://www.kimi.com/code/docs/en/kimi-code-cli/customization/skills). CI checks that files land there and never runs Kimi Code, so Kimi loading them is not verified here.
- **freebuff**: apm 0.29.0 has no freebuff `--target` value, so nothing installs for it.
- **OpenCode agents** are not the Claude-format files. apm copies agent files unchanged, OpenCode refuses an agent whose `tools` is not a name-to-boolean mapping, and Claude Code reads that mapping as all tools, so one file cannot serve both. The Claude-format agents live in `packages/toolkit-agents` (declared for claude, copilot, gemini, antigravity and agent-skills; not opencode, and not codex while issue 330 is open); the OpenCode ones live in `packages/toolkit-agents-opencode` (deployed to opencode only), generated by `scripts/generate-opencode-agents` with permissions pinned in `scripts/opencode-agent-policy.json`. CI fails when the two trees drift, loads every installed agent in the real OpenCode CLI (1.19.6), and checks that read-only agents stay read-only. The root `plugin.json` must not name `agents`: apm would deploy them to every target.
- Apart from the OpenCode agent load, no harness CLI is run by CI; the other cells are file placement.
- apm only deploys to harnesses it detects when no `-t` is given (CI creates `~/.claude`, `~/.codex`, `~/.copilot`, `~/.gemini/antigravity-cli`, `~/.config/opencode` and `~/.agents` before a wrapper install). The explicit `-t` form above does not need them.

---

## Home config

apm installs skills, agents, plugin hooks and MCP servers. It does not install tool home config. `baselines/` holds reference copies of it (Claude Code, Codex, Copilot, Gemini, Antigravity); apm reads nothing in that folder. See [`baselines/README.md`](baselines/README.md).

`scripts/install-home-config` copies the supported files and never overwrites an existing file or symlink:

- Claude Code: `CLAUDE.md`, `settings.json`, `statusline.sh`, `output-styles/`, plus `utilities/hooks`, `utilities/utils` and `utilities/reflections`
- Codex: `config.toml`, and `AGENTS.md` as a link to the Claude `CLAUDE.md` (an existing `AGENTS.md` is kept)

```bash
scripts/install-home-config --dry-run   # list what would be copied or kept
scripts/install-home-config             # copy only what is missing
```

`HOME`, `CLAUDE_CONFIG_DIR` and `CODEX_HOME` must be absolute (the last two override `~/.claude` and `~/.codex`). It checks every source before the first write, refuses to write through a symlinked directory below the config root, and renames each file into place. The Copilot, Gemini and Antigravity baselines are copied by hand.

Going the other way, the `sync-learnings` skill writes machine changes back into `baselines/`, neutralizing machine paths and filtering Codex `config.toml`. It finds this checkout through `PLUGLY_TOOLKIT_DIR` (the pre-rename `AINB_TOOLKIT_DIR` is still read). A file that already exists on a machine is not updated by a repo change: adopting it is a hand merge.

---

## Upgrading

### From the old installer

`bootstrap.js` and its siblings are gone from `main`. To move a host to apm:

```bash
scripts/fleet-install.sh --dry-run --migrate-native   # see what would be removed and installed
scripts/fleet-install.sh --migrate-native             # do it
scripts/install-home-config --dry-run                 # then check the home config
```

Not verified: how apm treats a skill folder the old installer left in a harness skills directory. The one case documented below is `security-audit`.

### From `<plugin>@ainb-toolkit` ids

This repository was `stevengonsalvez/ainb-toolkit`. GitHub redirects the old URL, so old clones and apm sources keep working. A raw URL to a file that no longer exists on `main` (for example `bootstrap.js`) returns 404: use the [archived copy](https://github.com/stevengonsalvez/plugly-toolkit/blob/archive/pre-apm-cleanup/bootstrap.js).

A plugin registered as `<plugin>@ainb-toolkit` needs no action: refresh it with `claude plugin marketplace update ainb-toolkit`, then update each plugin in place with `claude plugin update <plugin>@ainb-toolkit`. Fresh machines install `<plugin>@plugly-toolkit`. `tests/plugin/e2e-legacy-upgrade.sh` (`npm run test:plugin:e2e:legacy`) exercises these commands, a rerun and the move below against the real Claude CLI in a sandbox HOME. It is not run in CI and skips without the `claude` CLI.

To move a machine to the new marketplace id, run this as one chain, so a failure stops before anything is removed:

```bash
claude plugin marketplace add stevengonsalvez/plugly-toolkit \
  && claude plugin install godmode@plugly-toolkit \
  && LIST="$(claude plugin list --json)" \
  && printf '%s' "$LIST" | jq -es 'length == 1 and (.[0] | type == "array") and (.[0] | any(.[]; .id == "godmode@plugly-toolkit" and .enabled == true and .scope == "user"))' >/dev/null \
  && test -d "$(printf '%s' "$LIST" | jq -er 'first(.[] | select(.id == "godmode@plugly-toolkit" and .enabled == true and .scope == "user") | .installPath | select(type == "string" and length > 0))')" \
  && claude plugin uninstall godmode@ainb-toolkit
```

The old copy is only uninstalled after the new marketplace is registered, the new plugin is installed, the parsed registry shows that exact id enabled in the user scope, and its `installPath` is a directory on disk. The listing is captured first, so a call that prints valid output and then fails does not pass either. Needs `jq`. The guarantee covers a failure before the uninstall: then the old `godmode@ainb-toolkit` is still installed and keeps working, so fix the cause and rerun the chain, or keep using the old id. If the uninstall itself fails or is interrupted, the state is not guaranteed: run `claude plugin list --json` and check both ids before anything else. Never run the uninstall on its own first: a fresh `claude plugin marketplace add stevengonsalvez/ainb-toolkit` now registers the renamed manifest as `plugly-toolkit`, so the old id cannot be recreated once the old copy is gone.

The `ainb` CLI, its `AINB_*` variables and the `test-ainb` skill belong to [agents-in-a-box](https://github.com/stevengonsalvez/agents-in-a-box) and are not renamed.

<details>
<summary><b>security-audit: bundled skill to external (read before upgrading a host that has the old directory)</b></summary>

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

</details>

---

## Archive

The pre-apm tree is kept at the annotated tag and the branch `archive/pre-apm-cleanup`. Nothing there is maintained.

What moved there (removed from `main`):

- Installers and generators: `bootstrap.js`, `bootstrap.test.js`, `bin/generate-catalog.sh`, `scripts/{build-catalog,publish,validate-manifests,update-externals}.sh`, `flake.nix`, `skills-lock.json`, and the stale root `.claude-plugin/plugin.json`
- Per-tool rule trees: `amazonq/`, `cursor/`, `cline/`, `roo/`, `clawdhub/`, `general-rules/`, `claude-desktop/`, `ccstatusline/`, `otel/`, `knowledge/`, `workflows/`
- Amazon Q, Cursor, Cline, Roo and Clawdhub are no longer served by anything on `main`. Copy their rule files from the archive by hand.

The home baselines (`claude-code-4.5/`, `codex/`, `copilot/`, `gemini/`, `antigravity/`) were not archived: they moved to [`baselines/`](baselines/README.md). `catalog.yaml` stays as a frozen snapshot; its generator is in the archive.

Get it:

```bash
git clone --branch archive/pre-apm-cleanup https://github.com/stevengonsalvez/plugly-toolkit.git plugly-toolkit-archive
# or, inside an existing clone:
git fetch origin tag archive/pre-apm-cleanup && git checkout archive/pre-apm-cleanup
```

---

## Plugins (in-repo marketplace)

This repo is also a Claude Code plugin marketplace (`.claude-plugin/marketplace.json`). Plugins live under `plugins/<name>/`; apm installs the ones listed in `apm.yml`, and the plugin CLI installs any of them natively:

```bash
claude plugin marketplace add stevengonsalvez/plugly-toolkit
claude plugin install godmode@plugly-toolkit
```

Details: [`docs/godmode-plugin.md`](docs/godmode-plugin.md), [`docs/orchestrate-plugin.md`](docs/orchestrate-plugin.md). To ship a plugin change, edit it here, bump the version in all three provider manifests together (`claude plugin update` delivers only on a version change), push, then `claude plugin marketplace update <id>` and `claude plugin update <name>@<id>` on each machine. `scripts/apm-pin.py` refreshes the apm pins of own plugins and packages.

---

## Repository layout

```
apm.yml                  root package: the one install manifest
apm/apm.yml              wrapper used by fleet-install: root package + context7 MCP
plugin.json              names the package for apm (must not name agents)
skills/                  SKILL.md bundles, installed for every harness
packages/toolkit-agents/             Claude-format agents (claude, copilot)
packages/toolkit-agents-opencode/    generated OpenCode-format agents (opencode only)
packages/qe-agent-pack, test-writer-pack   separately installable packs
plugins/                 godmode, orchestrate, illustration, demo, agytoggle, caveman-stats
baselines/               reference home config, not installed by apm
utilities/               hooks, utils and reflections copied by install-home-config
scripts/                 fleet-install.sh, install-home-config, apm-pin.py, asserts, generators
tests/                   bats (plugin), pytest (e2e), apm inventory
external-dependencies.yaml   third-party plugins and skills; fleet-install reads claude-plugins from it
catalog.yaml             frozen snapshot of what this repo owned
```

---

## Contributing and testing

Read [CONTRIBUTING.md](CONTRIBUTING.md) first. To add a skill: create `skills/<name>/SKILL.md` (frontmatter `name` and `description`), run the conformance check below, and commit it; apm picks up everything under `skills/`.

One-time setup, from the repo root:

```bash
pip install -r tests/requirements-test.txt
npm ci
npm install -g bats@1.13.0      # CI uses this version; add sudo if your npm prefix needs it
```

The gates CI runs (`.github/workflows/ci.yml`):

```bash
bats tests/plugin
(cd tests && python -m pytest e2e -m "not heavy")
scripts/check-agentskills-conformance skills packages/qe-agent-pack/.apm/skills packages/test-writer-pack/.apm/skills
scripts/generate-backstage-catalog --check
scripts/validate-backstage-catalog packages/qe-agent-pack/catalog-info.yaml
scripts/generate-opencode-agents --check
scripts/sync-qe-agent-pack --check
python3 scripts/apm-pin.py --check apm.yml
python3 scripts/apm-pin.py --check --wrapper apm/apm.yml
```

CI also proves that the conformance check rejects `tests/fixtures/agentskills/broken` and the catalogue validator rejects `tests/fixtures/backstage/invalid-catalog-info.yaml`.

**apm install asserts.** These install a pushed commit into a throwaway HOME, so push first:

```bash
SHA="$(git rev-parse HEAD)"; H="$(mktemp -d)"; set -o pipefail   # pipefail: a failed apm must stop the chain
HOME="$H" apm install -g "stevengonsalvez/plugly-toolkit#$SHA" --target claude 2>&1 | tee "$H/apm.log" \
  && scripts/assert-apm-install claude "$H" "$H/apm.log"     # targets: claude codex copilot gemini antigravity opencode agent-skills
```

```bash
# the wrapper path, twice, then the fixed inventory (what apm-wrapper-install runs); SHA is the one set above
H="$(mktemp -d)"; mkdir -p "$H"/.claude "$H"/.codex "$H"/.copilot "$H"/.gemini/antigravity-cli "$H"/.config/opencode "$H"/.agents \
  && HOME="$H" scripts/fleet-install.sh --ref "$SHA" --plugins none \
  && HOME="$H" scripts/fleet-install.sh --ref "$SHA" --plugins none \
  && scripts/assert-apm-inventory "$H" tests/apm/inventory.txt
```

```bash
# opencode only: load every installed agent in the real CLI, then the policy mutations
npm install --prefix "$H/oc" opencode-ai@1.19.6 --no-audit --no-fund \
  && scripts/assert-opencode-agents "$H" "$H/oc/node_modules/.bin/opencode" \
  && scripts/check-opencode-policy-mutations "$H/oc/node_modules/.bin/opencode"
```

`npm test` is not run by CI (tracked in #383). It runs the agytoggle suite through `node --test` (the runner it is written for, with Google calls stubbed), then jest for the rest, so arguments after `--` reach jest. Generated files (the Backstage catalogue, the OpenCode agents) change only through their generator; CI checks they are in sync.

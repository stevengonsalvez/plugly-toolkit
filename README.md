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
SHA="$(git ls-remote https://github.com/stevengonsalvez/plugly-toolkit refs/heads/main | cut -f1)"
apm install -g "stevengonsalvez/plugly-toolkit#$SHA" -t claude,codex,copilot,gemini,antigravity,opencode,agent-skills
```

Drop the targets you do not use. This installs skills, agents and hooks. It does not install the context7 MCP server: that lives in the `apm/apm.yml` wrapper, because a package that declares MCP makes apm exit 1 for a target with no MCP client (opencode, agent-skills) when it is the only target.

### 3. A fleet host: `scripts/fleet-install.sh`

Needs `apm`, `yq`, `jq` and `git` (plus `flock` for a real run). `claude` is optional: without it the native plugin step is skipped.

```bash
git clone https://github.com/stevengonsalvez/plugly-toolkit && cd plugly-toolkit
scripts/fleet-install.sh --dry-run        # change nothing; print what a real run would do
scripts/fleet-install.sh                  # apm install -g at this checkout's HEAD, then native Claude plugins
scripts/fleet-install.sh --ref <sha>      # a full 40-hex commit of this checkout; its manifests decide what is installed
scripts/fleet-install.sh --migrate-native # first uninstall native copies that apm fully replaces (below)
scripts/fleet-install.sh --plugins none   # skip the native plugin step
scripts/fleet-install.sh --accept-drop <name>   # a skill or agent that may vanish this run (repeat per name)
```

| Flag | Meaning |
|---|---|
| `--dry-run` | Changes nothing. Prints blockers first, then only what a real run would do; anything a real run would not do is labelled remediation, and `a real run would stop here` marks where a real run would refuse. |
| `--ref <sha>` | Full 40-hex commit (default: this checkout's `HEAD`). `apm.yml`, `external-dependencies.yaml` and `apm/apm.yml` are read from that commit, not from the work tree. |
| `--migrate-native` | Uninstall the native copies apm replaces. See below. |
| `--plugins none` | Skip the native plugin step. Any other `--plugins` value is deprecated and ignored. |
| `--accept-drop <name>` | Name of a deployed skill or agent that may vanish or break without counting as a loss (see the loss check). |

What a real run does, in order:

1. **Journal recovery.** If an earlier run was killed, it is undone first (below).
2. **Checks, then a content backup.** If anything refuses the run here, the message ends `nothing was changed`.
3. **Install.** Pins `apm/apm.yml` (the wrapper: the root package plus context7) to `--ref`, installs it as `~/.apm/apm.yml` and runs `apm install -g`. The previous `~/.apm/apm.yml` is kept as a `.bak-<time>` file when it differs.
4. **Loss check.** Every skill (a folder with a `SKILL.md`) and agent file that was healthy before and is gone or broken now is a loss, unless one of this repo's own packages stopped shipping it at `--ref`, or `--accept-drop` names it. A loss prints the names, restores the backup and exits non-zero.
5. **Codex agents.** Codex gets skills only (interim, [issue 330](https://github.com/stevengonsalvez/plugly-toolkit/issues/330)). Toolkit agents an earlier run left in `~/.codex/agents` (exact `<name>.toml` names) are moved, never deleted, into `~/.codex/agents.toolkit-removed-<date>.<id>/`. Other files there stay; a symlinked `~/.codex` or `~/.codex/agents` is not followed (warning only).
6. **Native Claude plugins** that apm does not carry, with `claude plugin install`. The list comes from `external-dependencies.yaml`; `--dry-run` prints it. (plugly-memory lives in [stevengonsalvez/plugly-memory](https://github.com/stevengonsalvez/plugly-memory).)

One run at a time (`flock` on `~/.apm/.fleet-install.lock`). It must be the only plugin operation on the host: it does not detect another `claude` process installing or removing plugins.

#### Backup and recovery

- **Where.** Before anything changes, the deployed skill and agent dirs of every target in the manifest, the hook and config files apm merges into (`settings.json`, `hooks.json`, `config.toml`, the MCP server lists), the hook script dirs, `~/.apm/apm.lock.yaml` and the manifest are copied into a backup dir under `${XDG_STATE_HOME:-~/.local/state}/plugly-toolkit` (mode 0700). It is never under `~/.apm` or a harness config dir, where apm or an agent could read it as primitives. A `complete` marker is written last, so a half-made backup is never used.
- **Rollback.** If apm fails, the loss check fails, or the run is interrupted, deploy dirs go back to their listing (what apm added is removed), the previous manifest is restored, and removed native plugins are installed again. Of the config files only the keys apm owns (hooks, `mcpServers`, `[mcp_servers]`) are put back, never a whole file, because the harnesses write the same files.
- **Killed run.** The run is journaled in `~/.apm/.fleet-install.journal`. The next start finishes the job first (restores the backup, reinstalls any journaled plugin that is missing), with or without `--migrate-native`. While the apm of the killed run is still alive, the next run refuses and changes nothing. A journal or backup that is incomplete, malformed or outside the state dir is refused too, and kept.
- **After a good run** the backup stays for audit, with its config copies removed (they can hold secrets). The next good run moves the previous one to `<state dir>/trash.<date>/`; `trash.<date>` dirs older than 7 days are removed. The log is `<state dir>/fleet-install.log`.
- **Hash mismatch.** apm 0.29.0 can fail a re-run with `Content hash mismatch` on this repo's own packages. When every mismatched key is `stevengonsalvez/plugly-toolkit` or a subpath of it, the script moves `~/.apm/apm.lock.yaml` aside and runs a plain `apm install -g` once more. It never runs `--update` (apm 0.29.0 then deleted the deployed skills of our own plugins). Any other key, or a wrapped or truncated message, is final. After a retry, a third-party package whose commit or hash changed refuses the run, unless `--ref` pins exactly the new commit.
- **Symlinks.** apm refuses to deploy a skill over a symlink. A per-skill link `~/.<harness>/skills/<name>` that resolves to exactly `~/.agents/skills/<name>` (an earlier skills installer made them) is moved into the backup and put back on rollback. Any other symlink in a skill deploy dir, a symlinked config file or an unreadable `~/.claude.json` refuses the run before anything changes. `--dry-run` lists both kinds.

#### `--migrate-native`

apm now installs some plugins that used to be native (godmode and others). A native copy next to the apm copy registers hooks twice or doubles skills.

| Situation | Without `--migrate-native` | With `--migrate-native` |
|---|---|---|
| User-scope copy that ships hooks apm installs, and apm installs every skill the copy ships | run aborts, exact uninstall command printed | copy uninstalled |
| User-scope copy with no hooks, MCP servers or commands, and apm installs every skill it ships | warns, command printed | copy uninstalled |
| User-scope copy that ships MCP servers, commands or hooks apm does not replace, ships no skills, or ships a skill apm does not install | kept, reason and command printed | kept, never removed |
| User-scope hooks copy that ships a skill apm does not install | run aborts | run aborts, copy kept |
| Project or local scope copy | hooks copy aborts, skill-only copy warns, scoped command printed | same: only user scope is ever removed |

- **Matching** is by full plugin id (`name@marketplace`, plus the pre-rename marketplace id), never by bare name: a same-name plugin from another marketplace is untouched.
- **Before the first uninstall** it copies `~/.claude/plugins/installed_plugins.json` and journals each plugin before uninstalling it. On failure or interruption the file is put back and every removed plugin is installed again by full id, each checked against `claude plugin list --json`. A plugin still missing fails the run loudly (named, with the command) and its id stays in the journal.

---

## Harness support

What `apm install -g` delivers per harness. **yes** means CI asserts it on a fresh HOME per target (`scripts/assert-apm-install`, `scripts/assert-apm-inventory`). **no** means this repo installs none for that harness. **not verified** means nothing in the repo proves it.

| Harness | apm target | Skills | Agents | Hooks | MCP (context7) |
|---|---|---|---|---|---|
| Claude Code | `claude` | yes, `~/.claude/skills` | yes | yes | yes |
| Codex | `codex` | yes, `~/.agents/skills` | no (interim, issue 330) | yes | yes |
| Copilot | `copilot` | yes, `~/.agents/skills` | yes | yes | yes |
| Gemini CLI | `gemini` | yes, `~/.agents/skills` | no | yes | yes |
| Antigravity | `antigravity` | yes, `~/.gemini/antigravity-cli/skills` | no | no | not verified |
| OpenCode | `opencode` | yes, `~/.config/opencode/skills` | yes (generated OpenCode format) | no | no |
| Kimi Code | `agent-skills` | yes, `~/.agents/skills` | no | no | no |
| freebuff | none | not supported | not supported | not supported | not supported |

Notes:

- **MCP** is installed only by `scripts/fleet-install.sh` (the wrapper), not by the plain `apm install -g stevengonsalvez/plugly-toolkit#<sha>`. The apm manifest has no MCP client for `opencode` and `agent-skills`. CI does not assert context7 for Antigravity.
- **Codex agents** are not installed (interim, issue 330): apm compiles the Claude-format agents for Codex without their `tools` restriction, so read-only agents would run with full tools. CI asserts `~/.codex/agents` holds no files and rejects an injected agent. Toolkit agents an earlier install left there are moved to `~/.codex/agents.toolkit-removed-<date>.<id>/` by every real `scripts/fleet-install.sh` run (covered by `tests/plugin/fleet-install.bats`); a plain `apm install -g` does not move them.
- **Hooks** asserted in CI are the godmode hooks (`sync.sh`). Other plugin hooks arrive with their plugin dependencies and are not asserted per harness.
- **Kimi Code** has no apm target of its own. The `agent-skills` target writes `~/.agents/skills`, which the Kimi Code CLI docs list as a user-level skills directory (https://www.kimi.com/code/docs/en/kimi-code-cli/customization/skills). CI checks that files land there and never runs Kimi Code, so Kimi loading them is not verified here.
- **freebuff**: apm 0.29.0 has no freebuff `--target` value, so nothing installs for it.
- **OpenCode agents** are not the Claude-format files. apm copies agent files unchanged, OpenCode refuses an agent whose `tools` is not a name-to-boolean mapping, and Claude Code reads that mapping as all tools, so one file cannot serve both. The Claude-format agents live in `packages/toolkit-agents` (deployed to claude and copilot; not to opencode, and not to codex while issue 330 is open); the OpenCode ones live in `packages/toolkit-agents-opencode` (deployed to opencode only), generated by `scripts/generate-opencode-agents` with permissions pinned in `scripts/opencode-agent-policy.json`. CI fails when the two trees drift, loads every installed agent in the real OpenCode CLI (1.19.6), and checks that read-only agents stay read-only. The root `plugin.json` must not name `agents`: apm would deploy them to every target.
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
  && claude plugin uninstall godmode@ainb-toolkit
```

The old copy is only uninstalled after the new marketplace is registered, the new plugin is installed, and the parsed registry shows that exact id enabled in the user scope. The listing is captured first, so a call that prints valid output and then fails does not pass either. Needs `jq`. If any step fails, the old `godmode@ainb-toolkit` is still installed and keeps working: fix the cause and rerun the chain, or keep using the old id. Never run the uninstall on its own first: a fresh `claude plugin marketplace add stevengonsalvez/ainb-toolkit` now registers the renamed manifest as `plugly-toolkit`, so the old id cannot be recreated once the old copy is gone.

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
python -m pytest -c tests/pytest.ini tests/e2e -m "not heavy"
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
SHA="$(git rev-parse HEAD)"; H="$(mktemp -d)"
HOME="$H" apm install -g "stevengonsalvez/plugly-toolkit#$SHA" --target claude 2>&1 | tee "$H/apm.log"
scripts/assert-apm-install claude "$H" "$H/apm.log"     # targets: claude codex copilot gemini antigravity opencode agent-skills
```

```bash
# the wrapper path, twice, then the fixed inventory (what apm-wrapper-install runs)
H="$(mktemp -d)"; mkdir -p "$H"/.claude "$H"/.codex "$H"/.copilot "$H"/.gemini/antigravity-cli "$H"/.config/opencode "$H"/.agents
HOME="$H" scripts/fleet-install.sh --ref "$SHA" --plugins none
HOME="$H" scripts/fleet-install.sh --ref "$SHA" --plugins none
scripts/assert-apm-inventory "$H" tests/apm/inventory.txt
```

```bash
# opencode only: load every installed agent in the real CLI, then the policy mutations
npm install --prefix "$H/oc" opencode-ai@1.19.6 --no-audit --no-fund
scripts/assert-opencode-agents "$H" "$H/oc/node_modules/.bin/opencode"
scripts/check-opencode-policy-mutations "$H/oc/node_modules/.bin/opencode"
```

`npm test` (jest) is not run by CI. Today it passes `godmode-apm-hooks.test.js` and fails to load `plugins/agytoggle/agytoggle.test.js` (an ESM `import` under jest). Generated files (the Backstage catalogue, the OpenCode agents) change only through their generator; CI checks they are in sync.

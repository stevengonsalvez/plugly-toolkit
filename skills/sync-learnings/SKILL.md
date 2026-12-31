---
name: sync-learnings
description: Sync user-level agent config changes back to the plugly-toolkit repo (works for Claude, Codex, Copilot, Antigravity/Gemini)
user-invocable: true
---

# Sync Learnings

Bidirectionally sync `$AGENT_HOME/` (deployed user-level config) with the **plugly-toolkit repo** (canonical source). Skills/agents/utilities live flattened at the repo root. `/reflect` writes learnings into user-level files; this skill pushes them back to the repo (and pulls newer repo files down).

- **→repo**: new/richer file in `$AGENT_HOME` → plugly-toolkit repo
- **→home**: newer file in plugly-toolkit repo → `$AGENT_HOME`

```
$AGENT_HOME/  <--sync-->  plugly-toolkit repo  --apm install deploys-->  $AGENT_HOME/
 (deployed copy)     (canonical: skills/ agents/ utilities/ + baselines/claude-code-4.5/)
```

`apm install -g stevengonsalvez/plugly-toolkit` deploys skills, agents and plugin hooks to home. The home baselines in `baselines/` are not installed by apm: they deploy through `scripts/install-home-config` (the files it supports) or by hand (the legacy `bootstrap.js` flow is superseded; its pre-cleanup copy is kept at tag and branch `archive/pre-apm-cleanup`). Repo files carry no substitution placeholders: home paths are written as `$AGENT_HOME` and resolved at runtime. `baselines/claude-code-4.5/CLAUDE.md` is the canonical agent-instructions file; codex/copilot/gemini symlink their `AGENTS.md` / `GEMINI.md` to it.

## When NOT to use

| Situation | Use instead |
|-----------|-------------|
| Capture a new learning INTO an agent/skill file | `/reflect` |
| Index learnings into the global knowledge base | `/ingest` (`reflect:ingest`) |
| Merge orphaned worktree memory dirs | `/consolidate` (`reflect:consolidate`) |
| Sync config files repo↔home | **this skill** |

## Step 0 — Resolve repo location & cd there (MANDATORY first action)

The repo is a SEPARATE sibling checkout, NOT a subdir of the current project. Every repo-relative path below assumes this ran:

```bash
TOOLKIT_REPO="${PLUGLY_TOOLKIT_DIR:-${AINB_TOOLKIT_DIR:-}}"   # AINB_TOOLKIT_DIR: pre-rename name, still read
if [ -z "$TOOLKIT_REPO" ]; then
  for d in "$HOME/d/git/plugly-toolkit" "$HOME/d/git/ainb-toolkit"; do
    [ -d "$d/.git" ] && { TOOLKIT_REPO="$d"; break; }
  done
fi
[ -d "${TOOLKIT_REPO:-/nonexistent}/.git" ] || { echo "plugly-toolkit not found — set PLUGLY_TOOLKIT_DIR"; exit 1; }
cd "$TOOLKIT_REPO"
git fetch origin   # compare against origin/main, not just local HEAD
```

TO_REPO commits land in THIS repo. The `$AGENT_HOME/` side is NOT a git repo, with ONE exception: own-marketplace plugin clones (see Step 0b). Ship via branch → PR → merge on `main`, then redeploy: `apm install -g stevengonsalvez/plugly-toolkit`.

### Step 0b — Own-plugin git flow (v2)

Skills that migrated into `plugins/<name>/` (manifest flag `own-plugin: true`, e.g. godmode) do NOT sync by copy-diff. Their deployed copies are git artifacts:

```bash
bash "$TOOLKIT_REPO/skills/sync-learnings/scripts/own-plugin-sync.sh"
```

The script resolves own marketplaces from `~/.claude/plugins/known_marketplaces.json` `installLocation` (covers BOTH github-cloned marketplaces under `plugins/marketplaces/` AND directory-source local-path installs, which never get a clone dir). A marketplace counts as own only when its origin is exactly `stevengonsalvez/plugly-toolkit` or the pre-rename `stevengonsalvez/ainb-toolkit` on github.com, or its path is listed in `TOOLKIT_TRUSTED_PATHS` (colon-separated; needed for directory sources with no origin), then diffs the installed CACHE copy (`~/.claude/plugins/cache/<mkt>/<name>/<ver>/`) against the marketplace clone HEAD — in-session hot-fixes land in the cache and are DESTROYED by the next `claude plugin update` unless surfaced here.

For candidates it emits: edit in the marketplace clone (own code, own repo), then `git add plugins/<name>/ && git commit && git push origin` (always the explicit remote, never a bare `git push`; or branch → PR per this skill's conventions), then on each other machine `claude plugin marketplace update <id>` followed by `claude plugin update <name>@<id>`, where `<id>` is the marketplace id registered on THAT machine (`plugly-toolkit`, or `ainb-toolkit` before it migrates; `claude plugin marketplace list` shows it). The push destination is checked against the same owner/repo allowlist, so `git push origin` is safe only for a marketplace this script reported with `push: git push origin`; a path trusted via `TOOLKIT_TRUSTED_PATHS` is reported but never authorised to push. Bump the plugin version per the godmode version policy (all provider manifests move together).

## Runbook

1. **List the internal set**: `skills/*/` dirs + `agents/**/*.md` straight from the checkout. There is no catalog or generator step.
2. **Diff** each category (Step 5 commands). Decide direction by CONTENT ASYMMETRY, never mtime (Step 4).
3. **Reverse scan** for orphans (Step 2).
4. **Plugin audit** against `external-dependencies.yaml` (Step 3).
5. **Emit the assessment** in the exact tidied format (Step 6). Ask `Proceed? [Y/n]` ONCE.
6. On `Y`: copy files (Step 7 path rules), commit, print the receipt.

---

## Directory Mappings — route each file to its repo target

| Source (user-level) | Target (repo) |
|---------------------|---------------|
| `$AGENT_HOME/agents/{engineering,universal,orchestrators,design,meta,swarm}/` | `agents/<same>/` |
| `$AGENT_HOME/agents/*.md` (root) | `agents/` |
| `$AGENT_HOME/skills/` | `skills/` |
| `$AGENT_HOME/utils/` | `utilities/utils/` |
| `$AGENT_HOME/hooks/` | `utilities/hooks/` |
| `$AGENT_HOME/output-styles/` | `baselines/claude-code-4.5/output-styles/` |
| `$AGENT_HOME/CLAUDE.md` | `baselines/claude-code-4.5/CLAUDE.md` (neutralize paths, Step 7) |
| `$AGENT_HOME/settings.json` | `baselines/claude-code-4.5/settings.json` (neutralize paths) |
| `$AGENT_HOME/statusline.sh` | `baselines/claude-code-4.5/statusline.sh` (+x preserved) |
| `~/.gemini/settings.json` | `baselines/gemini/settings.json` (neutralize paths) |
| `~/.gemini/GEMINI.md` | `baselines/gemini/GEMINI.md` (symlink/neutralize paths) |
| `~/.codex/config.toml` | `baselines/codex/config.toml`: sole Codex preferences file; repo-ward only through the filter below |

Notes:
- **Commands are NOT synced.** No `commands/` in the repo: they migrated to skills. The old `workflows/` tree is archived at tag `archive/pre-apm-cleanup` and is not synced.
- **No `utilities/templates/`.** Skill-owned templates live inside the skill (e.g. `skills/explain-to-me/assets/templates/`) and sync as part of that skill.

## Exclusion Categories (never sync)

| Category | Pattern | Reason |
|----------|---------|--------|
| Personal instrumentation | `hooks/*.py` with Langfuse/telemetry/personal API | don't pollute shared repo |
| Project-specific commands | `commands/data-setup-*.md`, `commands/load-frameworks.md` | private-project only |
| Session/ephemeral | `session/`, `reflections/`, `plans/`, `*.json` session files | runtime state |
| Machine-local override | `settings.local.json` | host-specific; NEVER sync |
| Plugin-managed | `plugins/` cache, skills provided by plugins | tracked in `external-dependencies.yaml`, not in `skills/`+`agents/` |

`settings.json` (no `.local`) IS synced — canonical shared config; neutralize paths.

### Files the archived installer did NOT redeploy over (`PRESERVE_IF_EXISTS`)

Legacy behaviour of the superseded `bootstrap.js` (pre-cleanup copy at tag and branch `archive/pre-apm-cleanup`); kept as the reference list of machine-owned files that a deploy must not overwrite. `scripts/install-home-config` keeps the same rule: it copies only what is missing and never overwrites.

Keyed **per tool**, not by bare filename:

| Tool | Preserved | Machine-side writer |
|------|-----------|---------------------|
| `codex` | `config.toml` | codex appends project trust levels, hook state, app-injected MCP servers |
| `claude-code-4.5` | `settings.json`, `statusline.sh` | e.g. AgentPeek rewrites `statusLine` in place |
| `antigravity` / `gemini` | `settings.json` | user/IDE manages MCP servers and environment locally |

Everything else still deploys normally.

On a machine that already had one of these, the archived installer kept the live file and printed what it skipped,
naming the differing top-level keys for JSON. It kept exactly **one** backup
(`<file>.pre-bootstrap-backup-<stamp>`, older ones pruned) and wrote **no** backup when the live file
is byte-identical to the repo copy or was authored by that same run — otherwise routine re-runs would
pile up full copies of a file holding `env` vars and hook commands.

Consequence: **repo-side changes to these files do not propagate automatically.** This skill's
repo-ward diff is how they travel, and adopting one on an existing machine is a hand-merge.
`CLAUDE.md` / `AGENTS.md` are deliberately NOT preserved — they are repo-authored and must keep
propagating.

### `~/.codex/config.toml` — filtered, one-way, never redeployed over a live file

Codex has no `config.local.toml`, so the ONE file mixes preferences with runtime state. A live copy is
~25 KB of which ~99% is machine junk: a `[projects."<abs path>"]` trust block per directory ever
approved (temp worktrees included), `[hooks.state.*]`, `[marketplaces.*]` / `[plugins."..."]` install
state, and `[mcp_servers.*]` + `[shell_environment_policy]` injected by the ChatGPT desktop app with
absolute `/Applications` paths and build SHAs. **This repo is public.** Never copy the whole file.

```bash
bash skills/sync-learnings/scripts/codex-config-shareable.sh --out baselines/codex/config.toml   # then review the diff
bash skills/sync-learnings/scripts/codex-config-shareable.sh --self-check              # verify the filter
```

Use `--out`, never `> baselines/codex/config.toml`: the shell truncates a redirect target *before* the script
runs, so a fail-closed refusal would leave the baseline empty and look like a clean sync. `--out`
writes a temp file and moves it into place only on success.

The filter reads the file with a real TOML parser (`python3` with `tomllib`, Python 3.11 or newer) and
never slices it as text, so a trailing comment, a double key, a multiline string or a quoted or escaped
key cannot step around it. It is an **allow-list** at every level, and the result is written fresh, with
**no comment from the source**:

- **Keys.** Only `[tui]`, `[notice]`, `[features]`, `[desktop]` and a fixed set of top-level preference keys
  survive. Inside a section a key passes only when its name is on the list for that section (a key name can
  itself hold a path, a host or an address). The one exception is `[features]`, where a name matching
  `^[a-z][a-z0-9_]*$` passes when its value is a boolean and the name is not a credential word or a token
  shape.
- **Values.** A value is a boolean, a whole number up to 2^31, or a text from a **fixed set of exact values for
  its key** (models, effort, verbosity, personality, the desktop settings, and the items of `status_line`,
  `terminal_title`, `notifications` and `project_doc_fallback_filenames`, a list of at most 32 items). No
  pattern takes a value: free text can carry a host, an account name or a secret, so a text that is not in its
  set is dropped. To export a new value, add its exact text to the set of its key in the script (the comment
  above the sets says how) and add a case for it in `tests/e2e/test_codex_config_shareable.py`.
- **What stderr says.** A known key whose value is not allowed is named, never the value
  (`dropped values: model`, `dropped values: tui.status_line`). A key that is not on its section's list is only
  counted, one line per section (`dropped keys in [tui]: 2`), as are the other top-level keys
  (`dropped top-level keys: 3`). A dropped table is named only when it is a known Codex section
  (`dropped sections: mcp_servers, projects`); any other table is counted
  (`dropped sections not named: 2`). A line is not printed for a count of zero.

A host with no `python3` that has `tomllib`, a file that does not parse, and a double key are all a
refusal: exit code 2, the reason on stderr with a line number only, and the `--out` file left as it was.
No allowed key holds a path, so `$HOME` is no longer rewritten; a value with a path in it is not in any set
and is dropped.

A credential-shaped line that somehow survives still makes the script exit non-zero, reporting **line
numbers only**: printing the matched line would move the secret from the repo into the session
transcript and CI logs.

Note `[otel]` is NOT shareable: it points at a `localhost:4318` collector that exists on one machine
and turns on `log_user_prompt`, which no one should inherit by default.

### Category 5b — bundled vs pulled: presence in the manifest is NOT "external"

A skill appearing in `external-dependencies.yaml` does NOT mean "don't sync". The **section+key** discriminate, not mere presence. Why: a misclassification here cost real cycles 2026-06-05.

| Manifest shape | Meaning | Sync? |
|----------------|---------|-------|
| `bundled-skills:` with `path: skills/<name>` | committed in repo, deployed FROM repo | **YES — both directions** |
| `agent-skills:` with `repo:` + `multi-subpath:` | installed from its own repo (apm or git clone) | NO (external); bump its pin in `external-dependencies.yaml` |
| `nanoclaw-skills:` | synced from nanoclaw fork (`container/skills/`) | NO — edit in the fork |

Discriminator = **`path:` → bundled → sync** vs **`repo:`/`multi-subpath:` → cloned → skip**. `source:` is provenance ONLY, never an exclusion marker (e.g. `media-processing` has both `source:` and `path:` — it IS bundled and DOES sync). Before dropping a skill that exists in BOTH `~/.claude` and repo `skills/`, grep its manifest entry: if it has `path:`, sync it.

### Category 5c — own plugins: never copy-diff, always git flow

| Manifest shape | Meaning | Sync? |
|----------------|---------|-------|
| `claude-plugins:` with `own-plugin: true` | source of truth in THIS repo under `plugins/<name>/`; deployed via `claude plugin install`, not copied as a skill | NO copy-diff: git flow via Step 0b (`own-plugin-sync.sh`) |

A lingering `~/.claude/skills/<name>` copy of an own-plugin skill is a MIGRATION LEFTOVER, not a sync candidate. The archived installer (tag `archive/pre-apm-cleanup`) removed it automatically; nothing does now, so check it with `diff -r` against `plugins/<name>/skills/<name>/`, move it aside to `.<name>.pre-plugin-backup-<date>/` if it has local edits, and delete it if pristine. Reconcile backups by porting their edits into `plugins/<name>/` in the repo, then delete the backup.

## Step 2 — Reverse scan (orphan detection)

Enumerate `$AGENT_HOME/` items not owned by this repo, surface ONLY genuine orphans. Internal set = `skills/*/` (dirs) ∪ `agents/**/*.md`. The **reflect** plugin sub-skills (`reflect`, `recall`, `consolidate`, `ingest`, `reflect-status`) live in the `plugly-memory` plugin (stevengonsalvez/plugly-memory), deploy via that plugin → treat as external (in `REFLECT_SUBSKILLS`).

Build the internal set from the checkout first, then:

```bash
REFLECT_SUBSKILLS=$'reflect\nrecall\nconsolidate\ningest\nreflect-status'

internal_skills=$(
  {
    find skills -mindepth 1 -maxdepth 1 -type d -exec basename {} \;
    # own-plugin sub-skills (plugins/<name>/skills/*) are internal too
    find plugins -mindepth 3 -maxdepth 3 -path 'plugins/*/skills/*' -type d -exec basename {} \; 2>/dev/null
    echo "$REFLECT_SUBSKILLS"
  } | sort -u
)

echo "=== Orphan Detection: Skills ==="
for skill_dir in "$HOME"/.claude/skills/*/; do
  [ -d "$skill_dir" ] || continue
  skill_name=$(basename "$skill_dir")
  grep -qx "$skill_name" <<< "$internal_skills" && continue                       # internal → skip
  grep -q "^[[:space:]]*-[[:space:]]*name:[[:space:]]*$skill_name\b\|^[[:space:]]*-[[:space:]]*$skill_name:" \
     external-dependencies.yaml 2>/dev/null && continue                            # tracked external → skip
  echo "ORPHAN: skills/$skill_name (not internal, not in external-dependencies.yaml)"
done

echo "=== Orphan Detection: Agents ==="
for agent_file in "$HOME"/.claude/agents/**/*.md; do
  rel_path="${agent_file#$HOME/.claude/}"
  [ -f "$rel_path" ] || echo "ORPHAN: $rel_path (in ~/.claude only, missing from repo)"
done
```

Classify surviving orphans:

| Class | Meaning | Action |
|-------|---------|--------|
| SYNC TO REPO | generic reusable skill/agent | copy to matching dir |
| EXTERNAL (untracked) | real external missing from manifest | add entry to `external-dependencies.yaml` |
| PERSONAL | user-specific tooling | ignore |
| DEPRECATED | no longer needed | candidate for removal from `$AGENT_HOME/` |

## Step 3 — Plugin & external-dependency audit

```bash
MANIFEST="external-dependencies.yaml"

echo "=== Plugin Audit ==="
for plugin_dir in "$HOME"/.claude/plugins/cache/*/; do
  plugin_name=$(basename "$plugin_dir" | sed 's/-marketplace$//')
  grep -q "name: $plugin_name" "$MANIFEST" 2>/dev/null || echo "UNTRACKED PLUGIN: $plugin_name"
done

echo "=== Dependency Cross-Check (skills needing 'bd'/Beads CLI) ==="
for skill_dir in skills/*/; do
  skill_file="$skill_dir/SKILL.md"; [ -f "$skill_file" ] || continue
  if grep -qE '\bbd\b.*(show|ready|create|swarm)' "$skill_file"; then
    echo "EXTERNAL DEP: $(basename "$skill_dir") → requires 'bd' (Beads)"
    grep -q "name: beads" "$MANIFEST" 2>/dev/null || echo "  WARNING: beads not tracked"
  fi
done
```

## Step 4 — Decide sync direction by CONTENT ASYMMETRY (never mtime)

Why: bulk deploys cluster-touch mtimes, so "newer→older" is wrong. Canonicalize both sides, then count unique lines:

```bash
canon() { perl -pe '
  s|\$AGENT_HOME|@H@|g;
  s|/Users/[^/]+/\.(claude|gemini|codex|copilot)|@H@|g; s|~/\.(claude|gemini|codex|copilot)|@H@|g; s|\$HOME/\.(claude|gemini|codex|copilot)|@H@|g;
  s|(?<!/)\.(claude|gemini|codex|copilot)|@T@|g;' "$1"; }

only_repo=$(diff <(canon REPO_FILE) <(canon HOME_FILE) | grep -c '^<')
only_home=$(diff <(canon REPO_FILE) <(canon HOME_FILE) | grep -c '^>')
```

| Result | Direction |
|--------|-----------|
| `only_home > only_repo` | home richer → **→repo** |
| `only_repo > only_home` | repo richer → **→home** |
| both sides have unique lines | REAL bidirectional divergence → inspect/merge, NEVER blind-overwrite |

## Step 5 — Diff commands

```bash
# Tool-specific config files (use canon() to hide false path diffs)
diff <(canon baselines/claude-code-4.5/CLAUDE.md) <(canon "$HOME/.claude/CLAUDE.md")
diff baselines/claude-code-4.5/settings.json "$HOME/.claude/settings.json"
diff baselines/claude-code-4.5/statusline.sh "$HOME/.claude/statusline.sh"

# Directory diffs
diff -rq "$HOME/.claude/agents/" agents/ 2>/dev/null
diff -rq "$HOME/.claude/skills/" skills/ 2>/dev/null | head -20
diff -rq "$HOME/.claude/agents/" agents/ 2>/dev/null | grep "Only in $HOME"   # →repo candidates

# Orphans (in ~/.claude but not in repo)
comm -23 <(ls -1 "$HOME/.claude/skills/" 2>/dev/null | sort) <(ls -1 skills/ 2>/dev/null | sort)
comm -23 \
  <(find "$HOME/.claude/agents/" -name '*.md' -exec basename {} \; 2>/dev/null | sort) \
  <(find agents/ -name '*.md' -exec basename {} \; 2>/dev/null | sort)

# Skills referencing 'bd' (Beads)
grep -rl '\bbd\b' skills/*/SKILL.md 2>/dev/null
```

## Step 6 — Assessment output contract (EXACT — do not regress)

Stevie explicitly requested terse output. These rules are a contract, not taste:

1. **One combined plan table** with `dir | file | target | note`, covering both directions. No separate SYNC-TO-REPO / SYNC-TO-HOME sub-sections. `note` = one word: `new`/`updated`/`newer`/`older`.
2. **One line per file.** No `**Purpose:**`/`**Action:**` multi-bullet blocks.
3. **Hide empty sections.** Omit orphans/plugin-audit/don't-sync entirely if zero items — no "✓ none" lines. Plan table always shows (empty → single line `Nothing to sync.`).
4. **Single Y/n gate.** Show plan, ask `Proceed? [Y/n]` ONCE. No per-section prompts.
5. **Silent execution.** Don't echo each `cp`. After sync, print the 3-line receipt.
6. **Orphans + plugin audit are INFORMATIONAL, not gated.** The Y/n covers ONLY plan-table file-sync rows. Orphans + untracked-plugin rows go under `## Informational`, acted on only if the user explicitly asks. Treating them as part of the plan is a regression (corrected 2026-05-19).

**Output template:**

```markdown
# Sync Assessment

| dir   | file                      | target                        | note    |
|-------|---------------------------|-------------------------------|---------|
| →repo | skills/foo/SKILL.md       | skills/foo/                   | new     |
| →repo | agents/engineering/bar.md | agents/engineering/           | updated |
| →home | skills/baz/SKILL.md       | ~/.claude/skills/baz/         | newer   |

Proceed? [Y/n]

## Informational (NOT part of the gate above)

[Orphans / Plugin audit / Drift — ONLY if non-empty, each a small one-row-per-item table.]
```

**Receipt template (after execution):**

```
Receipt:
  N files → repo
  M files → home
  commit <sha> on <branch>
```

**Anti-patterns (never emit):** top-level count-only summary table; `### 1. file.md (NEW)` + multi-bullet blocks; "✓ none" placeholders; per-section Y/n; per-`cp` echo during execution.

## Step 7 — Execution & path neutralization

Repo files carry no deploy-time placeholders. Home paths in repo files are written as `$AGENT_HOME` (the harness's user-level config dir) and resolved at runtime, so →home copies need no substitution.

### Neutralize paths (→repo — CRITICAL)

User-level files have resolved paths (`~/.claude`, `$HOME/.claude`, other harness dirs). Convert them to `$AGENT_HOME` before writing to the repo.

**Two files are EXEMPT and keep literal paths: `baselines/claude-code-4.5/statusline.sh` and `baselines/claude-code-4.5/settings.json`.** They are copied verbatim and read by one harness only.

```bash
# .md docs and skill scripts (home forms only). Run from the checkout root and call the checkout's own helper (as Step 0b
# does): skills live in ~/.agents/skills for some agents, so no harness home is assumed.
# The subshell keeps its variables and cleanup to itself, and every step has its own guard. A tracked symlink is resolved first and must lie inside the checkout.
# The result is built in a temporary file with the tracked file's mode and renamed over it only when the source is readable and the
# result is not empty, so any failure leaves the tracked file as it was.
src="$HOME/.claude/skills/some-skill/SKILL.md"; dest=skills/some-skill/SKILL.md
(
  dest="$(perl -MCwd=abs_path -e 'print abs_path(shift)' "$dest")" || exit 1
  case "$dest" in "$(pwd -P)"/*) ;; *) echo "not inside this checkout: $dest" >&2; exit 1 ;; esac
  tmp="$(mktemp "$(dirname "$dest")/.SKILL.XXXXXX")" || exit 1
  trap 'rm -f "$tmp"' EXIT
  if [ -e "$dest" ]; then cp -p "$dest" "$tmp" || exit 1; fi
  [ -r "$src" ] || exit 1
  bash skills/sync-learnings/scripts/neutralize-home-paths.sh "$src" > "$tmp" || exit 1
  [ -s "$tmp" ] || exit 1
  mv "$tmp" "$dest" || exit 1
)
```

The script lifts every `${VAR:-...}` fallback expression out whole (for example `${AGENT_HOME:-$HOME/.claude}` or `${CODEX_HOME:-"$HOME/.codex"}`, and the resolver line) and rewrites only the bare paths around it: the fallbacks are what make a block run when `AGENT_HOME`, `CODEX_HOME` and `CLAUDE_CONFIG_DIR` are all unset.

Verify (must return ZERO hits in the repo-side file):

```bash
grep -nE '(~|\$HOME)/\.(claude|codex|copilot|gemini)\b' skills/some-skill/SKILL.md | grep -vE ':-"?\$HOME/\.|\$\{AGENT_HOME:-'
```

Do NOT rewrite `.claude` used as a plain directory-name segment (e.g. `Check .claude/session/`), nor `.claude` inside an unrelated word/domain.

### →home

Copy verbatim. Never leave `$AGENT_HOME` literal inside a file that is executed directly by a harness hook or settings entry (those need a resolved path); skill docs and commands may keep it.

### Copy operations (use `\cp` to bypass the `cp -i` alias)

```bash
\cp "$HOME/.claude/agents/engineering/new-agent.md" agents/engineering/
\cp -R "$HOME/.claude/skills/new-skill/" skills/
\cp "$HOME/.claude/hooks/new-hook.py" utilities/hooks/
```

### Commit format

```
chore: sync learnings to repo

- Add [new-file]: [brief description]
- Update [updated-file]: [what changed]
```

## Safety Checks (gate before any overwrite)

- **Assess first** — never overwrite without an assessment.
- **Direction by content asymmetry, not mtime** (Step 4). Unique on BOTH sides → merge, don't blind-copy.
- **Bundled vs pulled before any drop** — `bundled-skills` + `path:` DOES sync; only `agent-skills`/`nanoclaw-skills` are external. `source:` is provenance (Category 5b).
- **Compare against `origin/main`** when local is behind (`git fetch` done in Step 0) to avoid clobbering syncs.
- **Tool-specific files (statusline.sh, settings.json, CLAUDE.md) can diverge BOTH ways** — if each side has unique blocks, do a surgical per-block merge by content anchor; never overwrite.
- **Deleting a bundled skill = 3 steps:** (1) remove skill dir, (2) remove its `bundled-skills` entry from `external-dependencies.yaml`, (3) grep the toolkit for dangling refs.
- **Skip binaries** — never `perl -i` a compiled file; copy raw.
- **Validate** markdown frontmatter before copying agent files.

## Example Session

```
User: /sync-learnings

Claude:
# Sync Assessment

| dir   | file                                | target                                    | note  |
|-------|-------------------------------------|-------------------------------------------|-------|
| →repo | agents/engineering/new-validator.md | agents/engineering/                       | new   |
| →repo | skills/new-helper/SKILL.md          | skills/new-helper/                        | new   |
| →home | skills/sync-learnings/SKILL.md      | $AGENT_HOME/skills/sync-learnings/  | newer |

Proceed? [Y/n]

User: Y

Claude:
Receipt:
  2 files → repo
  1 file  → home
  commit a1b2c3d on main
```

If orphans/untracked plugins exist, append them UNDER the plan table as small one-row-per-item tables in `## Informational` — never bundled into the gated plan.

## Automation Tip

Session-start hook for auto-detection:

```bash
# In hooks/session-start (run after cd "$TOOLKIT_REPO")
DIFF_COUNT=$(diff -rq "$HOME/.claude/agents/" agents/ 2>/dev/null | grep -c "differ")
[ "$DIFF_COUNT" -gt 0 ] && echo "  $DIFF_COUNT agent files differ from the repo. Run /sync-learnings."
```

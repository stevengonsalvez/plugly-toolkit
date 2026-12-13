# clawdhub

ClawdHub-ready skill packages. Each subdirectory here is a published (or publishable) skill that ships through the ClawdHub registry.

The archived `bootstrap.js` (tag `archive/pre-apm-cleanup`) read this dir when the user picked `clawdhub` as their tool: the user selected which skills they wanted, and it copied the chosen skills into the target workspace's `skills/` directory.

| Skill | Purpose |
|-------|---------|
| `reflect/` | The reflect skill packaged for ClawdHub distribution (legacy name of plugly-memory, see stevengonsalvez/plugly-memory) |

## Adding a skill

1. Create `clawdhub/<name>/` with the standard structure: `SKILL.md`, `README.md`, `skill.json`, `data/`.
2. Manually curate — only skills intended for public distribution belong here.
3. Confirm the skill directory has the files listed in step 1.

To publish: `clawdhub publish <target-dir>/<skill-name>` after copying.

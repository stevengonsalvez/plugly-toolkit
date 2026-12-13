# Home config baselines

Reference copies of the tool home config. apm does NOT install anything in this folder, and no apm manifest lists these files.

| Folder | Files | Home target |
|---|---|---|
| `claude-code-4.5/` | `CLAUDE.md`, `settings.json`, `statusline.sh`, `output-styles/` | `~/.claude/` |
| `codex/` | `AGENTS.md`, `config.toml` | `~/.codex/` |
| `copilot/` | `AGENTS.md`, `statusline.sh`, `statusline.README.md`, `test_statusline.sh`, `README.md` | `~/.copilot/` |
| `gemini/` | `GEMINI.md`, `settings.json` | `~/.gemini/` |
| `antigravity/` | `statusline.sh`, `test_statusline.sh`, `README.md` | `~/.gemini/antigravity-cli/` |

How a file gets from here to a machine, and back:

- Copied by the owner, by hand.
- Copied by `scripts/install-home-config` (Claude Code files and Codex `config.toml`): it only adds what is missing and never overwrites.
- Written back by the `sync-learnings` skill, which neutralizes machine paths and filters Codex `config.toml` before it lands here.

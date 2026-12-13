#!/usr/bin/env bash
# Rewrite resolved harness home paths to $AGENT_HOME. Every ${VAR:-...} fallback
# expression is lifted out whole (nested braces, quoted defaults, command
# substitutions) before the rewrite and put back after, so a block still runs
# with AGENT_HOME, CODEX_HOME and CLAUDE_CONFIG_DIR all unset.
set -euo pipefail
exec perl -pe '
  @k = ();
  s{(\$\{\w+:-(?&br)\})(?(DEFINE)(?<br>(?:[^{}]++|\{(?&br)\})*))}{push @k, $1; "\0K" . $#k . "\0"}ge;
  s{\$HOME/\.(?:claude|codex|copilot|gemini)\b}{\$AGENT_HOME}g;
  s{(?<![\w\$])~/\.(?:claude|codex|copilot|gemini)\b}{\$AGENT_HOME}g;
  s{\0K(\d+)\0}{$k[$1]}g;
' -- "$@"

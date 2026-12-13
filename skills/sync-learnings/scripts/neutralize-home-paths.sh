#!/usr/bin/env bash
# Rewrite resolved harness home paths to $AGENT_HOME. Fallback expressions
# (${VAR:-$HOME/.claude}) and any line holding a ${AGENT_HOME:-...} fallback are left untouched.
set -euo pipefail
exec perl -pe '
  next if /\$\{AGENT_HOME:-/;
  s{(?<!:-)\$HOME/\.(?:claude|codex|copilot|gemini)\b}{\$AGENT_HOME}g;
  s{(?<![\w\$])~/\.(?:claude|codex|copilot|gemini)\b}{\$AGENT_HOME}g;
' -- "$@"

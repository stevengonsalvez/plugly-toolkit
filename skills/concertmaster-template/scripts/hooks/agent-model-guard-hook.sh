#!/usr/bin/env bash
# agent-model-guard-hook.sh: Claude Code PreToolUse hook (matcher: Agent|Task) that keeps Opus for code review only.
#
# Why: a seven-day log scan of one fleet showed 72 percent of the Opus spend came from Opus subagents spawned by
# sessions that were themselves on Sonnet (general-purpose, Plan and engineer subagents started with model=opus, review
# rounds over and over). Switching a session to Sonnet does not touch what it spawns.
#
# Rule: an Opus subagent that is not a reviewer is denied. Reviewer types: code-reviewer, review-opus, security-agent
#   (CM_OPUS_REVIEW_TYPES, space separated, matched on the last ":" segment too). A type whose agent definition pins
#   Opus (CM_OPUS_PINNED_TYPES, default "deep-reasoner distinguished-engineer") counts as Opus with no model set.
# An Opus REVIEW is never denied and never tracked: the one-Opus-review-per-PR rule is the soft guard of
#   scripts/review-plan.sh (the planner counts the reviews on the PR), so a repeat the owner asks for goes through, and the hook
#   keeps no ledger and no lock (it used to, #320; a ledger an older hook left behind is ignored).
# Allowed: any other tool, a non-Opus model, a missing jq, unreadable input, a session outside this project's checkouts
# (worktrees.path_match, or a git origin in github.org, same scope as rm-guard-hook.sh) and CM_ALLOW_OPUS_AGENT=1 (any Opus agent).
#
# Install: references/prompt-stalls.md. Exit code is always 0; the verdict is the JSON.
set -u
umask 077   # the hook writes no file; kept so that anything a later change writes stays owner-only (#403)
input="$(cat 2>/dev/null || true)"
command -v jq >/dev/null 2>&1 || exit 0
case "$(printf '%s' "$input" | jq -r '.tool_name // empty' 2>/dev/null)" in Agent|Task) ;; *) exit 0 ;; esac
[ "${CM_ALLOW_OPUS_AGENT:-0}" = 1 ] && exit 0
model="$(printf '%s' "$input" | jq -r '.tool_input.model // empty' 2>/dev/null | tr '[:upper:]' '[:lower:]')"
stype="$(printf '%s' "$input" | jq -r '.tool_input.subagent_type // "general-purpose"' 2>/dev/null)"
base="${stype##*:}"
in_list() { local t; for t in $1; do if [ "$t" = "$stype" ] || [ "$t" = "$base" ]; then return 0; fi; done; return 1; }
reviewer=0; in_list "${CM_OPUS_REVIEW_TYPES:-code-reviewer review-opus security-agent}" && reviewer=1
# the pinned list must match the agent definitions that pin model: opus
pinned=0; in_list "${CM_OPUS_PINNED_TYPES:-deep-reasoner distinguished-engineer}" && pinned=1
case "$model" in
  *opus*) ;;
  "") [ "$pinned" = 1 ] || [ "$reviewer" = 1 ] || exit 0 ;;   # no model: only a pinned type or a reviewer may be Opus
  *) exit 0 ;;                                                   # an explicit non-Opus model wins over a definition pin
esac

# Scope: this project's checkouts only (a global hook must not change other projects).
here="$(cd "$(dirname "$0")" && pwd)"
lib=""
for c in "$here/lib.sh" "$here/../lib.sh" "$HOME/.concertmaster/bin/lib.sh"; do
  if [ -r "$c" ]; then lib="$c"; break; fi
done
[ -n "$lib" ] || exit 0
# shellcheck source=SCRIPTDIR/../lib.sh
. "$lib" 2>/dev/null || exit 0
cwd="$(printf '%s' "$input" | jq -r '.cwd // empty' 2>/dev/null)"
in_scope=0
if [ -n "${CM_PATH_MATCH:-}" ] && [ -n "$cwd" ]; then
  shopt -s nocasematch
  [[ "$cwd/" =~ $CM_PATH_MATCH ]] && in_scope=1
  shopt -u nocasematch
fi
if [ -n "$cwd" ] && [ -d "$cwd" ] && command -v git >/dev/null 2>&1; then
  url="$(git -C "$cwd" remote get-url origin 2>/dev/null || true)"
  if [ "$in_scope" = 0 ] && [ -n "$url" ] && cm_org_slug "$url" >/dev/null 2>&1; then in_scope=1; fi
fi
# A CM_CONFIG that names a file which cannot be read leaves no path match and no org (lib.sh, #497): nothing can show that the session
# is outside this project, so it counts as inside and the checks below run.
[ "${CM_CFG_BROKEN:-0}" = 1 ] && [ -z "${CM_CONFIG_FILE:-}" ] && in_scope=1
[ "$in_scope" = 1 ] || exit 0

deny() {
  jq -n --arg r "$1" '{hookSpecificOutput:{hookEventName:"PreToolUse",permissionDecision:"deny",permissionDecisionReason:$r}}'
  exit 0
}

if [ "$reviewer" = 0 ]; then
  if [ -n "$model" ]; then what="'$stype' with model $model"; else what="'$stype' (its agent definition pins Opus)"; fi
  deny "Opus subagents are for code review only here ($what is not a review). Spawn it again with model sonnet, or leave the model out so it inherits this session. A real review uses subagent_type code-reviewer. Owner rule: no working session or helper runs on Opus; Opus is for the final review."
fi
exit 0

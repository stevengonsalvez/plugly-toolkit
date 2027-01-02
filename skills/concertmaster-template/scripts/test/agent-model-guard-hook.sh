#!/usr/bin/env bash
# cm-test: rm-cleanup (its EXIT trap rm -rf-s its own mktemp dir; CM_TEST_KEEP_TMP=1 keeps it)
# shellcheck disable=SC2015  # "A && ok || bad": ok never fails
# agent-model-guard-hook.sh test: feeds Agent tool calls to the hook as Claude Code does and asserts deny
# (an Opus subagent that is not a review) or allow. An Opus review is never denied and never tracked (#320): the one-review-per-PR
# rule is the soft guard of scripts/review-plan.sh, so a repeat the owner asks for goes through.
#
#   scripts/test/agent-model-guard-hook.sh        # exit 0 when every case passes
set -uo pipefail
HOOK="$(cd "$(dirname "$0")/../hooks" && pwd)/agent-model-guard-hook.sh"
fail=0
TMP="$(mktemp -d)" || { echo "cannot create a temp dir" >&2; exit 1; }
[ -n "$TMP" ] && [ -d "$TMP" ] || { echo "temp dir missing" >&2; exit 1; }
trap '[ "${CM_TEST_KEEP_TMP:-}" = 1 ] && echo "cm-test: CM_TEST_KEEP_TMP set, kept $TMP" >&2 || rm -rf -- "${TMP:?}"' EXIT
export CM_CONFIG=none CM_PATH_MATCH="/acme-app/" CM_ORG=acme CM_HOME="$TMP/cm"
unset CM_ALLOW_OPUS_AGENT CM_OPUS_PINNED_TYPES CM_OPUS_REVIEW_TYPES
CWD="${CWD:-/home/user/plugly/workspaces/acme-app/lane}"
run() { # $1 = subagent_type, $2 = model ("" = none), $3 = prompt, $4 = cwd (optional)
  jq -n --arg t "$1" --arg m "$2" --arg p "$3" --arg w "${4:-$CWD}" \
    '{tool_name:"Agent",cwd:$w,tool_input:({subagent_type:$t,description:"d",prompt:$p} + (if $m == "" then {} else {model:$m} end))}' | "$HOOK"
}
want() { # $1 = deny|allow, $2 = label, then run args
  local w="$1" label="$2"; shift 2
  local out got=allow; out="$(run "$@")"
  [ -n "$out" ] && got=deny
  if [ "$w" = deny ] && [ -n "$out" ] && [ "$(printf '%s' "$out" | jq -r '.hookSpecificOutput.permissionDecision' 2>/dev/null)" != deny ]; then got=malformed; fi
  if [ "$got" = "$w" ]; then echo "ok   $w: $label"; else echo "FAIL want $w got $got: $label"; fail=1; fi
}
# Opus that is not a review
want deny  "general-purpose model opus"            general-purpose opus "survey the repo"
want deny  "Plan model claude-opus-5-5"            Plan claude-opus-5-5 "plan it"
want deny  "superstar-engineer model Opus (case)"  superstar-engineer Opus "build it"
want deny  "deep-reasoner with no model (pinned)"  deep-reasoner "" "think hard"
want deny  "plugin-prefixed pinned type"           some-plugin:deep-reasoner "" "think hard"
# not Opus
want allow "general-purpose model sonnet"          general-purpose sonnet "survey the repo"
want allow "general-purpose inherits (no model)"   general-purpose "" "survey the repo"
want allow "deep-reasoner forced to sonnet"        deep-reasoner sonnet "think hard"
want allow "haiku"                                 general-purpose haiku "list files"
# reviews: never denied, never tracked (#320). A repeat of the same PR head, with or without a sha, is allowed: the owner may ask for one
want allow "review PR 60 @ abc1234 first time"     code-reviewer opus "Review PR #60, head abc1234, read-only"
want allow "review PR 60 @ abc1234 again"          code-reviewer opus "Round 2 review of PR #60 at abc1234"
want allow "review PR 60 @ abc1234 a third time"   code-reviewer opus "The owner asks for a repeat review of PR #60 at abc1234"
want allow "review PR 61 no sha first time"        code-reviewer opus "Pre-merge review of PR 61"
want allow "review PR 61 no sha again"             code-reviewer opus "Pre-merge review of PR 61 again"
want allow "reviewer with no model, first"         code-reviewer "" "Review PR #90 at 1a2b3c4"
want allow "reviewer with no model, again"         code-reviewer "" "Review PR #90 at 1a2b3c4 again"
want allow "plugin-prefixed reviewer repeats"      claudecode-bootstrap:engineering:code-reviewer opus "Review PR #60 at abc1234"
want allow "security-agent repeats"                security-agent opus "Security review of pull/70"
want allow "security-agent repeats, again"         security-agent opus "Security review of pull/70"
want allow "review-opus repeats"                   review-opus opus "Review PR #7 at abc1234"
want allow "review-opus repeats, again"            review-opus opus "Review PR #7 at abc1234"
want allow "reviewer on sonnet"                    code-reviewer sonnet "Review PR #60 at abc1234"
# a ledger left by the old hook (still on a host that installed it) is ignored: the rows no longer deny anything
now="$(date +%s)"
mkdir -p "$CM_HOME"; printf '%s\t%s\t%s\t%s\n' "$now" "?#80" "aaa1111" "code-reviewer" "$now" "?#81" "" "code-reviewer" >> "$CM_HOME/opus-reviews.tsv"
want allow "a recorded review of PR 80 is not a repeat" code-reviewer opus "Review PR #80 head aaa1111"
want allow "a recorded no-sha review of PR 81 is not a repeat" code-reviewer opus "Review PR #81"
# nothing is written: no ledger, no lock, no temp file, under any umask
rm -rf -- "${CM_HOME:?}"; mkdir -p "$CM_HOME"
run code-reviewer opus "Review PR #82 at abc1234" >/dev/null; run code-reviewer opus "Review PR #82 at abc1234" >/dev/null
[ -z "$(ls -A "$CM_HOME")" ] && echo "ok   a review leaves nothing behind (no ledger, no lock)" || { echo "FAIL the hook wrote: $(ls -A "$CM_HOME")"; fail=1; }
( umask 0400; run code-reviewer opus "Review PR #83 at abc1234" >/dev/null; run code-reviewer opus "Review PR #83 at abc1234" >/dev/null )
[ -z "$(ls -A "$CM_HOME")" ] && echo "ok   umask 0400: nothing left behind either" || { echo "FAIL umask 0400 wrote: $(ls -A "$CM_HOME")"; fail=1; }
# parallel spawns of one fresh review: all allowed
for i in 1 2 3 4 5; do ( run code-reviewer opus "Review PR #95 head 4444ddd" > "$TMP/par$i" ) & done; wait
denied=0; for i in 1 2 3 4 5; do [ -s "$TMP/par$i" ] && denied=$((denied + 1)); done
[ "$denied" = 0 ] && echo "ok   parallel: 5 allowed" || { echo "FAIL parallel: $denied denied, wanted 0"; fail=1; }
# the hook no longer reads a retired switch
[ -z "$(CM_ALLOW_OPUS_REVIEW_AGAIN=0 run code-reviewer opus 'Review PR #96 at abc1234')" ] && echo "ok   allow: no repeat switch is needed" || { echo "FAIL repeat switch"; fail=1; }
# the rest of the guard is unchanged: an Opus subagent that is not a review is denied, the escape works
[ -z "$(CM_ALLOW_OPUS_AGENT=1 run general-purpose opus 'survey')" ] && echo "ok   allow: CM_ALLOW_OPUS_AGENT=1" || { echo "FAIL opus-agent escape"; fail=1; }
want allow "outside the project"                   general-purpose opus "survey" /home/user/other-project
[ -z "$(jq -n --arg w "$CWD" '{tool_name:"Bash",cwd:$w,tool_input:{command:"ls"}}' | "$HOOK")" ] && echo "ok   allow: other tool" || { echo "FAIL other tool"; fail=1; }
[ -z "$(printf 'not json' | "$HOOK")" ] && echo "ok   allow: garbage input" || { echo "FAIL garbage input"; fail=1; }
# the deny output names the fix
out="$(run general-purpose opus 'survey')"
printf '%s' "$out" | jq -r '.hookSpecificOutput.permissionDecisionReason' | grep -q 'model sonnet' && echo "ok   deny reason names the fix" || { echo "FAIL deny reason"; fail=1; }
# a CM_CONFIG that names a file which cannot be read: the session still counts as inside the project (#497)
nocfg() { env -u CM_PATH_MATCH -u CM_ORG CM_CONFIG="$TMP/no-such.yaml" bash -c 'jq -n --arg t "$1" --arg m "$2" --arg w "$3" "{tool_name:\"Agent\",cwd:\$w,tool_input:{subagent_type:\$t,description:\"d\",prompt:\"p\",model:\$m}}" | "$4" 2>/dev/null' _ "$1" "$2" "$CWD" "$HOOK"; }
out="$(nocfg general-purpose opus)"
[ "$(printf '%s' "$out" | jq -r '.hookSpecificOutput.permissionDecision' 2>/dev/null)" = deny ] && echo "ok   unreadable CM_CONFIG: an Opus agent that is no review is denied" || { echo "FAIL unreadable CM_CONFIG: Opus agent allowed"; fail=1; }
[ -z "$(nocfg code-reviewer opus)" ] && [ -z "$(nocfg general-purpose sonnet)" ] && echo "ok   unreadable CM_CONFIG: a review agent and a Sonnet agent pass" || { echo "FAIL unreadable CM_CONFIG: ordinary agent denied"; fail=1; }
exit $fail

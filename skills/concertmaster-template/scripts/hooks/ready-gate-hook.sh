#!/usr/bin/env bash
# ready-gate-hook.sh: Claude Code PreToolUse hook (matcher: Bash) that refuses a raw ready call without a fresh, clean receipt from
# scripts/ready-gate.sh (references/ready-gate.md) FOR THAT PULL REQUEST AT ITS CURRENT HEAD. The hard gate is in scripts/cm-post.sh
# ready; this hook closes the side door: `gh pr ready` typed straight into a shell.
#
# THE RULE: readable or denied. The command text is de-quoted (quotes and backslashes removed) before anything is decided; if that text
# holds the word gh together with ready (or the ready mutation) the command is this hook's business, and it passes only when
# scripts/hooks/cmd-parse.py reads it as ONE simple command whose first word is exactly gh (no environment prefix, no wrapper, no
# quoted command word, no comment character, no glob character in an unquoted word, every flag in a form the reader knows). Anything
# else is denied with a pointer to scripts/cm-post.sh ready. For a readable `gh pr ready`:
#   - the LAST --undo wins (`--undo --undo=false` is a ready call); --undo true exempts the command
#   - -R takes [HOST/]OWNER/REPO or a URL, before or after pr, as `-R x`, `--repo x`, `--repo=x`, `-Rx`; a repository of another host or
#     another organisation is not this project's gate
#   - the target must be a plain number (compared as an integer, 099 is 99) or a pull request URL, else it is denied
#   - the head is read from gh ONCE (8 s, under the hook's limit) and handed to ready-gate.sh --check for each candidate receipt
#     (the step in config ready_gate.hook_step, env CM_READY_HOOK_STEP wins and an empty value falls back to the config; with none
#     set, any step); no receipt for this repo, number and head means denied
# Also denied: the GraphQL ready mutation, a payload that does not parse, and a missing lib.sh, cmd-parse.py, python3, ready-gate.sh
# or jq (the hook cannot decide, so it denies). Not seen, by design: a ready call built in a script file, an alias, another HTTP
# client, or a repository resolved from another remote (references/hooks-install.md). Exit 0 or 2. Install: references/hooks-install.md.
set -u
input="$(cat 2>/dev/null || true)"
deny_hard() { printf 'ready-gate-hook: a ready call is denied: %s\n' "$1" >&2; exit 2; }
# de-quote: JSON escapes for a tab, newline or return (a raw payload) and the characters themselves (a decoded command) become spaces, then
# quotes and backslashes are removed, so `gh pr<TAB>ready` is the words gh pr ready
RAW=1
dequote() {
  local t e=''; [ "$RAW" = 1 ] && e='s/\\[tnr]/ /g'   # JSON escapes only in the raw payload: in a decoded command \r is an escaped letter r
  t="$(printf '%s' "$1" | sed -e "$e" | tr '\t\r\n' '   ' | tr -d "\\\\'\"")"
  # a brace list ({ready,12}) is split into its words (the parser refuses the brace itself)
  if printf '%s' "$t" | grep -Eq '\{[^[:space:]{}]*,[^[:space:]{}]*\}'; then t="$(printf '%s' "$t" | tr '{},' '   ')"; fi
  printf '%s' "$t"
}
GUARDED_GH() { # the de-quoted text holds gh with ready, or the ready mutation
  local t; t="$(dequote "$1")"
  printf '%s' "$t" | grep -q 'markPullRequestReadyForReview' && return 0
  printf '%s' "$t" | grep -Eq '(^|[^A-Za-z0-9_-])gh([^A-Za-z0-9_-]|$)' && printf '%s' "$t" | grep -Eq '(^|[^A-Za-z0-9_-])ready([^A-Za-z0-9_-]|$)'
}
GUARDED_CM() { # cm-post.sh with ready: it passes only when it is the skill's own helper (the resolved file)
  local t; t="$(dequote "$1")"
  printf '%s' "$t" | grep -q 'cm-post\.sh' && printf '%s' "$t" | grep -Eq '(^|[^A-Za-z0-9_-])ready([^A-Za-z0-9_-]|$)'
}
# the shell takes a backslash-newline out before it reads the words (re\<newline>ady is ready): the text is read as written and once more joined,
# with an encoded letter of an API path (rev%69ews) as that letter
JOINED() { local bn=$'\\\n' t; [ "$RAW" = 1 ] && bn='\\\n'; t="${1//"$bn"/}"
  case "$t" in *%[4-7][0-9A-Fa-f]*) t="$(printf '%s' "$t" | sed 's/\\/ /g; s/%\([4-7][0-9A-Fa-f]\)/\\x\1/g')"; t="$(printf '%b' "$t")" ;; esac
  [ "$t" != "$1" ] && printf '%s' "$t"; }
GUARDED() { GUARDED_GH "$1" || GUARDED_CM "$1" || { local j; j="$(JOINED "$1")" && { GUARDED_GH "$j" || GUARDED_CM "$j"; }; }; }
# The filter that decides whether a command is this hook's business runs on the command AFTER jq has decoded it (a tab or a newline
# between words is then a plain separator). The loose read of the raw payload is only the path where jq cannot be used.
if ! command -v jq >/dev/null 2>&1; then GUARDED "$input" && deny_hard "jq is not installed, so the call cannot be read"; exit 0; fi
tool="$(printf '%s' "$input" | jq -r '.tool_name // empty' 2>/dev/null)" || { GUARDED "$input" && deny_hard "the payload is not JSON"; exit 0; }
[ "$tool" = Bash ] || exit 0
event="$(printf '%s' "$input" | jq -r '.hook_event_name // empty' 2>/dev/null)"
[ "$event" = "" ] || [ "$event" = PreToolUse ] || exit 0
cmd="$(printf '%s' "$input" | jq -r '.tool_input.command // empty' 2>/dev/null)"
[ -n "$cmd" ] || exit 0
RAW=0
GUARDED "$cmd" || exit 0

POINT="Use scripts/cm-post.sh ready <repo> <number> --step <step> <text>."
here="$(cd "$(dirname "$0")" && pwd)"
find_one() { local c; for c in "$@"; do [ -r "$c" ] && { printf '%s' "$c"; return 0; }; done; return 1; }
lib="$(find_one "$here/lib.sh" "$here/../lib.sh" "$HOME/.concertmaster/bin/lib.sh")" || deny_hard "lib.sh was not found next to the hook"
cfghome="${CM_HOME:-$HOME/.concertmaster}"   # where lib.sh looks for a config, before state_dir moves CM_HOME
# shellcheck source=SCRIPTDIR/../lib.sh
. "$lib" >/dev/null 2>&1 || deny_hard "lib.sh did not load"
type cm_cfg >/dev/null 2>&1 && type cm_org_slug >/dev/null 2>&1 && type cm_pr_head >/dev/null 2>&1 || deny_hard "lib.sh is not the expected one"
[ "${CM_CFG_BROKEN:-0}" = 0 ] || deny_hard "the config could not be read"
parser="$(find_one "$here/cmd-parse.py" "$HOME/.concertmaster/bin/cmd-parse.py")" || deny_hard "cmd-parse.py was not found next to the hook"
command -v python3 >/dev/null 2>&1 || deny_hard "python3 is not installed, so the command cannot be read"
gate=""; for c in "$here/ready-gate.sh" "$here/../ready-gate.sh" "$HOME/.concertmaster/bin/ready-gate.sh"; do [ -x "$c" ] && { gate="$c"; break; }; done
[ -n "$gate" ] || deny_hard "ready-gate.sh was not found next to this hook, so the gate cannot be checked (it fails closed); install it with the hook"

printf '%s' "$cmd" | grep -q 'markPullRequestReadyForReview' && deny_hard "the GraphQL ready mutation cannot be tied to a pull request here. $POINT"
pcwd="$(printf '%s' "$input" | jq -r '.cwd // empty' 2>/dev/null)"
# cm-post.sh counts by the file it resolves to: the skill's own copy next to this hook, or the installed copy
[ "${here##*/}" = hooks ] && own="$here/../cm-post.sh" || own="$here/cm-post.sh"   # a checkout (scripts/hooks/) or a flat install (bin/)
parsed="$(printf '%s' "$cmd" | python3 -I "$parser" --cwd "$pcwd" --allow "$own" --allow "$HOME/.concertmaster/bin/cm-post.sh" --config "${CM_CONFIG_FILE:-}" --home "$cfghome" 2>/dev/null)" || deny_hard "the command could not be read"
pj() { printf '%s' "$parsed" | jq -r "$1" 2>/dev/null; }
[ "$(pj '.readable')" = true ] || deny_hard "the command is not one plain gh command this hook can read ($(pj '.why')). $POINT"
# a substitution runs its own command, also inside double quotes: a ready call in it is not covered by the reading of the outer command
subs="$(pj '.subs')"; [ -z "$subs" ] || { GUARDED "$subs" && deny_hard "a substitution holds a ready call of its own. $POINT"; }
# the skill's own helper (the resolved file): it holds the receipt check itself. A command that also holds gh with ready was denied here
# before the helper was recognised, and stays denied
[ "$(pj '.prog')" = cm-post ] && ! GUARDED_GH "$cmd" && exit 0
[ "$(pj '.prog')" = gh ] && [ "$(pj '.kind')" = ready ] || deny_hard "the command mentions a ready call but is not a plain gh pr ready. $POINT"
[ "$(pj '.undo')" = true ] && exit 0
[ "$(pj '.unknown')" = false ] && [ -n "$(pj '.number')" ] || deny_hard "the pull request is not a plain number or a pull request URL (no argument, a variable or a branch name). $POINT"
num="$(pj '.number')"; repo="$(pj '.repo')"; owner="$(pj '.owner')"; host="$(pj '.host')"
[ -z "$host" ] || exit 0                                       # a repository on another host is not this project's gate
if [ -z "$repo" ]; then
  cwd="$(printf '%s' "$input" | jq -r '.cwd // empty' 2>/dev/null)"
  [ -n "$cwd" ] || deny_hard "the payload has no cwd and the command names no repository, so the pull request cannot be placed"
  slug="$(git -C "$cwd" remote get-url origin 2>/dev/null | { read -r u; cm_org_slug "$u" 2>/dev/null; })"
  if [ -z "$slug" ]; then
    # not a repository of this project's organisation: another project's ready call, unless the checkout is inside this project's paths
    cm_in_project_scope "$cwd" && deny_hard "the repository of the current directory cannot be read, so the pull request cannot be placed"
    exit 0
  fi
  owner="${slug%%/*}"; repo="${slug#*/}"
fi
[ "$(cm_lower "$owner")" = "$(cm_lower "$CM_ORG")" ] || exit 0   # another organisation's pull request: not this project's gate
[[ $repo =~ ^[A-Za-z0-9._-]+$ ]] && [[ $num =~ ^[1-9][0-9]*$ ]] || deny_hard "the repository or number is not a plain name"

# the head is read ONCE (8 s) and given to every check, so the hook's gh time stays under its limit however many receipts there are
head="$(CM_GH_TIMEOUT=8 cm_pr_head "$repo" "$num")" || deny_hard "the head of $CM_ORG/$repo#$num could not be read from gh"
step="${CM_READY_HOOK_STEP:-$(cm_cfg .ready_gate.hook_step)}"
if [ -n "$step" ]; then
  "$gate" --check "$step" --repo "$repo" --pr "$num" --head "$head" >/dev/null 2>&1 && exit 0
  why="a fresh, clean receipt for step '$step'"
else
  ks="$(printf '%s' "$CM_ORG/$repo#$num" | tr '[:upper:]' '[:lower:]' | tr -c 'a-z0-9\n-' '_')"
  for f in "$CM_HOME"/receipts/*."$ks".json; do
    [ -f "$f" ] || continue
    s="$(basename "$f" ".$ks.json")"
    "$gate" --check "$s" --repo "$repo" --pr "$num" --head "$head" >/dev/null 2>&1 && exit 0
  done
  why="a fresh, clean receipt"
fi
reason="No ready call without $why for $CM_ORG/$repo#$num at its current head. Run scripts/ready-gate.sh <step> --repo $repo --pr $num (pre-flight checks plus the staging versus production parity diff); fix what it reports; then call ready through scripts/cm-post.sh ready $repo $num --step <step> <text>. See references/ready-gate.md."
jq -n --arg r "$reason" '{hookSpecificOutput:{hookEventName:"PreToolUse",permissionDecision:"deny",permissionDecisionReason:$r}}' || deny_hard "$reason"
exit 0

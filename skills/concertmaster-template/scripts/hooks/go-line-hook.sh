#!/usr/bin/env bash
# go-line-hook.sh: Claude Code PreToolUse hook (matcher: Bash) that stops an agent from typing the go line. The go line on the
# production approval thread is the human owner's act: the owner is the required reviewer on the production environment and no
# agent approves. An agent that writes "go" there has approved in the owner's name.
#
# Config (both required; either unset turns the hook off):
#   go_line.thread    the approval thread as `<repo>#<number>`, or just `<number>` (then the repository is github.main_repo)
#   go_line.pattern   an extended regex: a comment body that matches it is a go line (matched case-insensitively against the body,
#                     trimmed), e.g. '^(go|approved|ship it)([ .!]|$)'
# Env CM_GO_LINE_THREAD and CM_GO_LINE_PATTERN win; an EMPTY value falls back to the config (it never switches the hook off).
#
# A review body (gh pr review -b/-F, the reviews API) and a body edit (gh issue|pr edit with --body or --body-file) are read by the same
# rules as a comment; one that carries no body (an approval, a label, a title or an assignee edit) passes. cm-post.sh counts only by the
# file it resolves to (the skill's own scripts/cm-post.sh or the installed copy); any other file of that name is denied.
# THE RULE: readable or denied. The command text is de-quoted (quotes and backslashes removed) before anything is decided; if that
# text holds gh together with a comment, a comments path, graphql or addComment, or cm-post.sh together with comment, the command is this
# hook's business, and it passes only when scripts/hooks/cmd-parse.py reads it as ONE simple command whose first word is exactly gh (or
# the path of cm-post.sh): no environment prefix, no wrapper, no quoted command word, no comment character, no glob character in an
# unquoted word, every flag in a form the reader knows. Anything else is denied with a pointer to cm-post.sh. Then:
#   - a comment whose target is the approval thread, or that cannot be shown to be ANOTHER thread, is allowed only when its body is
#     readable inline (a plain literal, no variable, substitution or glob) and is not a go line; a body from a file, stdin, a
#     here-document, a variable or an editor, and a GraphQL comment or a GraphQL call that reads its query from a file or stdin, are denied
#   - another thread = a number that is known and differs as an INTEGER (099 is 99), or a repository that is known and differs;
#     -R takes [HOST/]OWNER/REPO or a URL, before or after the subcommand; a repository of another host is another repository
#   - `scripts/cm-post.sh comment ...` as one plain command passes: the helper reads and checks the body and refuses a go line itself
# Without jq only a command that can post is denied (gh issue|pr comment, gh api with a write, addComment, cm-post.sh); a read passes.
# Fails closed: a payload that does not parse, or a missing lib.sh, cmd-parse.py or python3, denies a command that can post. Not seen, by
# design: a go line built in a script file, an alias, another HTTP client, or a repository resolved from another remote
# (references/hooks-install.md). Exit 0 or 2. Install: references/hooks-install.md.
set -u
input="$(cat 2>/dev/null || true)"
deny_hard() { printf 'go-line-hook: a comment command is denied because this hook cannot decide: %s\n' "$1" >&2; exit 2; }
# de-quote: JSON escapes for a tab, newline or return (a raw payload) and the characters themselves (a decoded command) become spaces, then
# quotes and backslashes are removed, so `gh issue<TAB>comment` is the words gh issue comment
dequote() {
  local t e=''; [ "$RAW" = 1 ] && e='s/\\[tnr]/ /g'   # JSON escapes only in the raw payload: in a decoded command \r is an escaped letter r
  t="$(printf '%s' "$1" | sed -e "$e" | tr '\t\r\n' '   ' | tr -d "\\\\'\"")"
  # a brace list ({comment,99}) is split into its words, so the words a shell would build are seen by the filter (the parser refuses the brace itself)
  if printf '%s' "$t" | grep -Eq '\{[^[:space:]{}]*,[^[:space:]{}]*\}'; then t="$(printf '%s' "$t" | tr '{},' '   ')"; fi
  printf '%s' "$t"
}
RAW=1
PARSER="$(dirname "$0")/cmd-parse.py"; [ -r "$PARSER" ] || PARSER="$HOME/.concertmaster/bin/cmd-parse.py"
GH_RE='(^|[^A-Za-z0-9_-])gh([^A-Za-z0-9_-]|$)'
GUARDED_COMMENT() { # the de-quoted text holds gh with a comment, a comments path, graphql or addComment, or cm-post.sh with comment
  local t; t="$(dequote "$1")"
  printf '%s' "$t" | grep -Eq "$GH_RE" && printf '%s' "$t" | grep -Eq '(^|[[:space:]/])comments?($|[[:space:]/?])|(^|[[:space:]/])graphql($|[[:space:]?])|addComment' && return 0
  printf '%s' "$t" | grep -q 'cm-post\.sh' && printf '%s' "$t" | grep -Eq '(^|[^A-Za-z0-9_-])comment($|[^A-Za-z0-9_-])' && return 0
  return 1
}
# a review or a body edit: gh pr review, gh issue|pr edit (an -R pair may stand between the words), or a pull request reviews path
# the repo flag in any spelling: attached (-Rowner/repo), =, spaced, repeated; one pattern for the guard and the no-jq path
REPOFLAG='((-R|--repo)[[:space:]=]*[^[:space:]]+[[:space:]]+)*'
# one line per part of a pipeline or a list, cut only at a | ; or & that no quote and no backslash protects and that is no part of a
# redirection (2>&1, &>f, >|f), or at a newline. A part with a $'..' string starts with \001. Where the quotes cannot be followed (an open quote, a comment,
# a here-document, a substitution inside double quotes) the whole text is a part too, marked \002.
segments() {
  printf '%s' "$1" | tr '\n\r\001\002' '\002   ' | awk '{ n = length($0); o = ""; q = ""; p = " "; m = ""; whole = 0
    for (i = 1; i <= n; i++) { c = substr($0, i, 1); x = substr($0, i + 1, 1)
      if (q == "\047") { if (c == q) q = "" }
      else if (c == "\\") { o = o c x; i++; p = "\\"; continue }
      else if (q == "A") { if (c == "\047") q = "" }
      else if (q == "\"") { if (c == q) q = ""; else if (c == "`" || (c == "$" && x == "(")) whole = 1 }
      else if (c == "\047") { if (p == "$") { q = "A"; m = "\001" } else q = c }
      else if (c == "\"") q = c
      else if ((c == "#" && p ~ /[ \t;&|()\002]/) || (c == "<" && x == "<") || ((c == "<" || c == ">") && x == "(")) whole = 1
      else if (c == "<" || c == ">") { # a redirection goes, with its number and its target: the shell takes it out before gh sees the words
        sub(/(^|[ \t])[0-9]+$|&$/, " ", o)
        while (i < n && substr($0, i + 1, 1) ~ /[<>&|]/) i++
        while (i < n && substr($0, i + 1, 1) ~ /[ \t]/) i++
        q = ""
        while (i < n) { x = substr($0, i + 1, 1)
          if (q == "" && x ~ /[ \t;|&<>()\002]/) break
          i++
          if (x == "\\" && q != "\047") i++
          else if (x == q) q = ""
          else if (q == "" && (x == "\047" || x == "\"")) q = x
          else if (q != "\047" && (x == "`" || x == "$")) whole = 1 }
        o = o " "; p = " "; continue }
      else if (c == ";" || c == "\002" || (c == "|" && p != ">") || (c == "&" && p != ">" && p != "<" && x != ">")) { printf "%s%s\n", m, o; o = ""; m = ""; p = c; continue }
      o = o c; p = c }
    print m o; if (q != "" || whole) print "\002" $0 }' | sed $'s/\\(.\\)\002/\\1 /g'
}
WRITEFLAG() { # a gh part that carries a write flag or a method; a $'..' string in it can hold any flag, so it counts as one
  local l a; while IFS= read -r l; do a=0; case "$l" in $'\001'*) a=1; l="${l#?}" ;; esac
    # the reader of commands knows the method (an explicit GET with fields is a read); a part it cannot read counts as a write
    [ "$a" = 0 ] && printf '%s' "$l" | python3 -I "$PARSER" 2>/dev/null | jq -e '.prog == "gh" and .readable == true and .posts == false and (.kind == "api-review" or .kind == "none")' >/dev/null 2>&1 && continue
    l="$(dequote "$l")"; printf '%s' "$l" | grep -Eq "$GH_RE" || continue
    [ "$a" = 1 ] && return 0
    printf '%s' "$l" | grep -Eq '[[:space:]](-[A-Za-z]*[XfF]|--method|--field|--raw-field|--input)' && return 0
  done < <(segments "$1")
  return 1
}
NOREDIR() { sed -E 's/[0-9&]*[<>][<>&|]*[[:space:]]*[^[:space:]<>;|&]+/ /g'; } # for a text whose quotes are gone
GUARDED_WRITE() {
  local l t; t="$(segments "$1" | while IFS= read -r l; do dequote "$l" | NOREDIR; echo; done)"
  printf '%s' "$t" | grep -Eq "$GH_RE" || return 1
  printf '%s' "$t" | grep -Eq "(^|[[:space:]])(pr|issue)[[:space:]]+${REPOFLAG}(review|edit)($|[^A-Za-z0-9_-])" && return 0
  # the bare word reviews guards only with a write flag or a method (a read, a --json reviews, a pipe into jq, is not this hook's business)
  printf '%s' "$t" | grep -Eq '(^|[^A-Za-z0-9_-])reviews($|[^A-Za-z0-9_-])' && WRITEFLAG "$1"
}
GUARDED() { GUARDED_COMMENT "$1" || GUARDED_WRITE "$1"; }
CANPOST() { # without jq: only a command that can post
  local t; t="$(dequote "$1" | NOREDIR)"
  printf '%s' "$t" | grep -Eq "$GH_RE" && printf '%s' "$t" | grep -Eq '(issue|pr)[[:space:]]+comment|addComment|api.*([[:space:]]-[A-Za-z]*X[[:space:]]*(POST|PUT|PATCH|DELETE)|--method|[[:space:]]-[A-Za-z]*[fF]|--(raw-)?field|--input)' && return 0
  printf '%s' "$t" | grep -Eq "$GH_RE" && printf '%s' "$t" | grep -Eq '(^|[[:space:]])pr[[:space:]]+'"${REPOFLAG}"'review($|[[:space:]])|(issue|pr)[[:space:]]+'"${REPOFLAG}"'edit.*([[:space:]]-[bF]|--body)' && return 0
  printf '%s' "$t" | grep -q 'cm-post\.sh' && return 0
  return 1
}
# The filter that decides whether a command is this hook's business runs on the command AFTER jq has decoded it (a tab or a newline
# between words is then a plain separator). The loose read of the raw payload is only the path where jq cannot be used.
if ! command -v jq >/dev/null 2>&1; then CANPOST "$input" && deny_hard "jq is not installed (a command that can post a comment was found)"; exit 0; fi
tool="$(printf '%s' "$input" | jq -r '.tool_name // empty' 2>/dev/null)" || { GUARDED "$input" && deny_hard "the payload is not JSON"; exit 0; }
[ "$tool" = Bash ] || exit 0
event="$(printf '%s' "$input" | jq -r '.hook_event_name // empty' 2>/dev/null)"
[ "$event" = "" ] || [ "$event" = PreToolUse ] || exit 0
cmd="$(printf '%s' "$input" | jq -r '.tool_input.command // empty' 2>/dev/null)"
[ -n "$cmd" ] || exit 0
RAW=0
GUARDED "$cmd" || exit 0

POINT="Post it with scripts/cm-post.sh comment <repo> <number> <text | ->: it reads and checks the body and refuses a go line on the approval thread. The owner types the go line; no agent does."
here="$(cd "$(dirname "$0")" && pwd)"
find_one() { local c; for c in "$@"; do [ -r "$c" ] && { printf '%s' "$c"; return 0; }; done; return 1; }
lib="$(find_one "$here/lib.sh" "$here/../lib.sh" "$HOME/.concertmaster/bin/lib.sh")" || deny_hard "lib.sh was not found next to the hook"
# shellcheck source=SCRIPTDIR/../lib.sh
. "$lib" >/dev/null 2>&1 || deny_hard "lib.sh did not load"
type cm_cfg >/dev/null 2>&1 && type cm_org_slug >/dev/null 2>&1 || deny_hard "lib.sh is not the expected one"
[ "${CM_CFG_BROKEN:-0}" = 0 ] || deny_hard "the config could not be read"
thread="${CM_GO_LINE_THREAD:-$(cm_cfg .go_line.thread)}"
pattern="${CM_GO_LINE_PATTERN:-$(cm_cfg .go_line.pattern)}"
[ -n "$thread" ] && [ -n "$pattern" ] || exit 0          # the go-line rule is not configured: nothing to guard
tnum="${thread##*#}"; trepo="${thread%#*}"; [ "$trepo" = "$thread" ] && trepo="$CM_REPO"
[[ $tnum =~ ^[1-9][0-9]*$ ]] || deny_hard "go_line.thread '$thread' is not <repo>#<number>"
echo x | grep -Eq -- "$pattern" 2>/dev/null; [ $? -le 1 ] || deny_hard "go_line.pattern does not compile"
parser="$(find_one "$here/cmd-parse.py" "$HOME/.concertmaster/bin/cmd-parse.py")" || deny_hard "cmd-parse.py was not found next to the hook"
command -v python3 >/dev/null 2>&1 || deny_hard "python3 is not installed, so the command cannot be read"
pcwd="$(printf '%s' "$input" | jq -r '.cwd // empty' 2>/dev/null)"
# cm-post.sh counts by the file it resolves to: the skill's own copy next to this hook, or the installed copy
[ "${here##*/}" = hooks ] && own="$here/../cm-post.sh" || own="$here/cm-post.sh"   # a checkout (scripts/hooks/) or a flat install (bin/)
parsed="$(printf '%s' "$cmd" | python3 -I "$parser" --cwd "$pcwd" --allow "$own" --allow "$HOME/.concertmaster/bin/cm-post.sh" 2>/dev/null)" || deny_hard "the command could not be read"
pj() { printf '%s' "$parsed" | jq -r "$1" 2>/dev/null; }
[ "$(pj '.readable')" = true ] || deny_hard "the command is not one plain gh or cm-post.sh command this hook can read ($(pj '.why')). $POINT"
kind="$(pj '.kind')"
case "$kind" in
  cm-post-comment|cm-post-ready) exit 0 ;;                       # the helper checks the body itself and refuses a go line on the thread
  graphql) [ "$(pj '.posts')" = true ] && deny_hard "a GraphQL comment, or a GraphQL call whose query is read from a file or stdin, cannot be tied to a thread or its body read. $POINT"; exit 0 ;;
  api-comment) [ "$(pj '.posts')" = true ] || exit 0 ;;          # a read of a comments path is not a post
  comment) ;;
  # a review body and a body edit are read like a comment. A command that the comment guard already caught (it names a comment) was
  # denied here as unclassified before reviews and edits were read: it stays denied
  api-review|review|edit)
    GUARDED_COMMENT "$cmd" && deny_hard "the command mentions a comment but is not one this hook can classify. $POINT"
    [ "$kind" != api-review ] || [ "$(pj '.posts')" = true ] || exit 0 ;;   # a read of a reviews path is not a post
  *) GUARDED_COMMENT "$cmd" && deny_hard "the command mentions a comment but is not one this hook can classify. $POINT"; exit 0 ;;
esac

# the target: shown to be ANOTHER thread, or the approval thread, or unknown (which counts as the thread)
num="$(pj '.number')"; repo="$(pj '.repo')"; owner="$(pj '.owner')"; host="$(pj '.host')"; unknown="$(pj '.unknown')"
other=0
[ -z "$host" ] || other=1                                        # a repository on another host is another repository
if [ "$unknown" = false ] && [[ $num =~ ^[0-9]+$ ]] && [ "$((10#$num))" -ne "$((10#$tnum))" ]; then other=1; fi
if [ -z "$repo" ]; then
  cwd="$(printf '%s' "$input" | jq -r '.cwd // empty' 2>/dev/null)"
  if [ -n "$cwd" ]; then
    url="$(git -C "$cwd" remote get-url origin 2>/dev/null)"
    slug="$(printf '%s' "$url" | { read -r u; cm_org_slug "$u" 2>/dev/null; })"
    [ -n "$slug" ] || slug="$(printf '%s' "$url" | sed -e 's#^.*github\.com[:/]##' -e 's#\.git$##')"
    case "$slug" in */*) owner="${slug%%/*}"; repo="${slug#*/}" ;; esac
  fi
fi
if [ -n "$repo" ] && [ -n "$owner" ] && [ "$(cm_lower "$owner/$repo")" != "$(cm_lower "$CM_ORG/$trepo")" ]; then other=1; fi
[ "$other" = 1 ] && exit 0

# the approval thread, or a target that cannot be shown to be another thread: the body must be readable inline and must not be a go line
bkind="$(pj '.body.kind')"
# a review or a body edit that carries no body (an approval, a label, a title, an assignee) types nothing: it passes
if [ "$bkind" = none ]; then case "$kind" in review|edit|api-review) exit 0 ;; esac; fi
[ "$bkind" = inline ] || deny_hard "the comment body is not readable inline in the command (from a file, stdin, a here-document, a variable, or an editor), and the target is the approval thread $thread or cannot be shown to be another thread. $POINT"
body="$(pj '.body.text' | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//')"
if printf '%s' "$body" | grep -Eiq -- "$pattern"; then
  reason="An agent may not type the go line on the approval thread ($thread). The owner is the required reviewer on the production environment and approves it themselves: no agent approves, in any wording. $POINT"
  jq -n --arg r "$reason" '{hookSpecificOutput:{hookEventName:"PreToolUse",permissionDecision:"deny",permissionDecisionReason:$r}}' || deny_hard "$reason"
fi
exit 0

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
# text holds gh together with a comment, a comments path, graphql or addComment, or cm-post.sh together with comment or edit, the command is this
# hook's business, and it passes only when scripts/hooks/cmd-parse.py reads it as ONE simple command whose first word is exactly gh (or
# the path of cm-post.sh): no environment prefix, no wrapper, no quoted command word, no comment character, no glob character in an
# unquoted word, every flag in a form the reader knows. Anything else is denied with a pointer to cm-post.sh. Then:
#   - a comment whose target is the approval thread, or that cannot be shown to be ANOTHER thread, is allowed only when its body is
#     readable inline (a plain literal, no variable, substitution or glob) and is not a go line; a body from a file, stdin, a
#     here-document, a variable or an editor, and a GraphQL comment or a GraphQL call that reads its query from a file or stdin, are denied
#   - another thread = a number that is known and differs as an INTEGER (099 is 99), or a repository that is known and differs;
#     -R takes [HOST/]OWNER/REPO or a URL, before or after the subcommand; a repository of another host is another repository
#   - `scripts/cm-post.sh comment ...`, `ready ...` or `edit ...` as one plain command passes: the helper reads and checks the body and refuses a go line itself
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
  # the $ of a $'..' or $".." word goes with its quotes
  t="$(printf '%s' "$1" | sed -e "$e" -e "s/[\$]\(['\"]\)/\1/g" | tr '\t\r\n' '   ' | tr -d "\\\\'\"")"
  # a brace list ({comment,99}) is split into its words, so the words a shell would build are seen by the filter (the parser refuses the brace itself)
  if printf '%s' "$t" | grep -Eq '\{[^[:space:]{}]*,[^[:space:]{}]*\}'; then t="$(printf '%s' "$t" | tr '{},' '   ')"; fi
  printf '%s' "$t"
}
RAW=1
PARSER="$(dirname "$0")/cmd-parse.py"; [ -r "$PARSER" ] || PARSER="$HOME/.concertmaster/bin/cmd-parse.py"
GH_RE='(^|[^A-Za-z0-9_-])gh([^A-Za-z0-9_-]|$)'
GUARDED_COMMENT() { # the de-quoted text holds gh with a comment, a comments path, graphql or addComment, or cm-post.sh with comment or edit
  local t; t="$(dequote "$1")"
  printf '%s' "$t" | grep -Eq "$GH_RE" && printf '%s' "$t" | grep -Eq '(^|[[:space:]/])comments?($|[[:space:]/?#%])|(^|[[:space:]/])graphql($|[[:space:]?#%])|addComment' && return 0
  printf '%s' "$t" | grep -q 'cm-post\.sh' && printf '%s' "$t" | grep -Eq '(^|[^A-Za-z0-9_-])(comment|edit)($|[^A-Za-z0-9_-])' && return 0
  return 1
}
# a review or a body edit: gh pr review, gh issue|pr edit (an -R pair may stand between the words), or a pull request reviews path
# gh takes flags (the repository, a body) between the noun and the verb too; one pattern for the guard and the no-jq path
FLAGS_BETWEEN='(-.*[[:space:]])?'
# one line per part of a pipeline or a list, cut only at a | ; or & that no quote and no backslash protects and that is no part of a
# redirection (2>&1, &>f, >|f), or at a newline. A part with a $'..' string starts with \001, one with a brace list or range outside quotes with \004, one with a brace in the text of a shell with \005 (read for a close only). A comment is left out. Where the quotes cannot be followed (an open quote,
# a here-document, a substitution inside double quotes) the whole text is a part too, marked \002.
segments() { local o; o="$(cutparts "$1")" && [ -n "$o" ] && printf '%s\n' "$o" || printf '\002%s\n' "$(printf '%s' "$1" | tr '\n\r' '  ')"; } # no awk, or it failed: one whole part
cutparts() {
  set -o pipefail; printf '%s' "$1" | tr '\n\r\001\002\004\005' '\002     ' | awk 'function mark(o, m,   t) { # a shell reads its text once more (sh -c, eval): any brace, or a $ with a quote, counts inside its quotes too. Its inner parts are not read one by one: a close beside an unrelated brace is refused as well
      if (m != "" || o !~ /[{]|[$]\047/) return m
      t = o; gsub(/["\047\\]/, "", t)
      return (t ~ /(^|[^A-Za-z0-9_\/-])eval[ \t]|(^|[^A-Za-z0-9_-])(ba|da|k|z)?sh[ \t]+[-+]/ && t ~ /(^|[^A-Za-z0-9_-])gh([^A-Za-z0-9_-]|$)/) ? "\005" : m }
    { n = length($0); o = ""; q = ""; p = " "; m = ""; whole = 0
    for (i = 1; i <= n; i++) { c = substr($0, i, 1); x = substr($0, i + 1, 1)
      if (q == "\047") { if (c == q) q = "" }
      else if (c == "\\" && x == "\002" && q != "A") { i++; continue } # a line that goes on
      else if (c == "\\") { o = o c x; i++; p = "\\"; continue }
      else if (q == "A") { if (c == "\047") q = "" }
      else if (q == "\"") { if (c == q) q = ""; else if (c == "`" || (c == "$" && x == "(")) { r = substr($0, i + 1) # a plain one ("$(date)") hides no quote: the parts stay right
        if ((c == "`" && match(r, /^[^"\047\\`$()#;\002]*`/)) || (c == "$" && match(r, /^\([^"\047\\`()#;\002]*\)/))) { o = o c substr(r, 1, RLENGTH); i += RLENGTH; p = " "; continue }
        whole = 1 } }
      else if (c == "\047") { if (p == "$") { q = "A"; m = "\001" } else q = c }
      else if (c == "\"") q = c
      else if (c == "{" && match(substr($0, i), /^[{]([^ \t\002{}"\047\\]|\\.|"[^"]*"|\047[^\047]*\047)*(,|[.][.])([^ \t\002{}"\047\\]|\\.|"[^"]*"|\047[^\047]*\047)*[}]/)) { if (m == "") m = "\004" } # a brace list or range
      else if (c == "#" && p ~ /[ \t;&|()\002]/) { while (i < n && substr($0, i + 1, 1) != "\002") i++; continue } # a comment: to the end of its line
      else if ((c == "<" && x == "<" && substr($0, i + 2, 1) != "<") || ((c == "<" || c == ">") && x == "(")) whole = 1
      else if (c == "<" || c == ">") { # a redirection goes, with its number and its target: the shell takes it out before gh sees the words
        if (c == x) whole = 1 # a here-string can hold a command: its text is read in the whole part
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
      else if (c == ";" || c == "\002" || (c == "|" && p != ">") || (c == "&" && p != ">" && p != "<" && x != ">")) { printf "%s%s\n", mark(o, m), o; o = ""; m = ""; p = c; continue }
      o = o c; p = c }
    print mark(o, m) o; if (q != "" || whole) print "\002" $0 }' | sed $'s/\\(.\\)\002/\\1 /g'
}
EXPANDS='(^|[[:space:]])(""|'"''"')*-*[A-Za-z-]*=?(\$\(|`|\$[^/[:space:]"]*($|[[:space:]]))|"\$(@|\{@|\{[A-Za-z_0-9]+\[@\])'
EXPANDED() { # <text> <the same without quotes>: a gh api call on a reviews path, or an edit, with such a word
  printf '%s' "$2" | grep -Eq "$GH_RE" || return 1
  local flags='-q|--jq|-t|--template|-H|--header|--cache|-p|--preview|--hostname'
  if printf '%s' "$2" | grep -Eq "(^|[[:space:]])(pr|issue)[[:space:]]+${FLAGS_BETWEEN}edit(\$|[[:space:]])"; then flags='--?[A-Za-z-]+'
  else printf '%s' "$2" | grep -Eq '(^|[[:space:]])api[[:space:]]' && printf '%s' "$2" | grep -Eq '(^|[^A-Za-z0-9_-])reviews($|[^A-Za-z0-9_-])' || return 1; fi
  # a brace list or range outside quotes becomes words, a flag among them
  printf '%s' "$1" | sed -E 's/\\.|"([^"\\]|\\.)*"|'"'[^']*'"'//g' | grep -Eq '\{[^[:space:]]*(,|\.\.)[^[:space:]]*\}' && return 0
  # a single-quoted string with a $ in it (a jq filter) expands nothing: it is left out
  local s; s="$(printf '%s' "$1" | sed -E 's/(\\.|"([^"\\]|\\.)*"|'"'[^'\$\`]*'"')|'"'[^']*'"'/\1/g')"
  printf '%s' "$s" | grep -Eq "$EXPANDS" && return 0
  printf '%s' "$s" | sed -E "s/[[:space:]]($flags)([[:space:]]+|=)\"[^\"]*\"/ /g" | grep -Eq '[[:space:]]"\$[^"/]*"([[:space:]]|$)'
}
SUBST2='^([^$`(]*)[$][(]([^()]*)[)](.*)$'
BEFORE='^[[:space:]]*(([(]|(do|then|else|if|elif|while|until|time|!|[{]|nice|command|timeout[[:space:]]+[0-9]+[smh]?|[A-Za-z_][A-Za-z_0-9]*=[A-Za-z0-9_./:-]*)[[:space:]])[[:space:]]*)(.*)$'
SUBST='^([^$`(]*)[$][(](.*)[)]"?[[:space:]]*$'; SUBST1='^([^$`(]*)[$][(]([^)]*)$'
NOTREAD() { # a gh api part on a reviews path that is not shown to be a read: the parser must read it, whatever the spelling of its flags
  local l a t pre in n=0; while IFS= read -r l; do [[ ${l//[\\\'\"]/} =~ $GH_RE ]] || continue   # without a fork: a long command has many parts
    n=$((n+1)); [ $n -le 25 ] || return 0                                                 # too many to read inside the time limit of the hook
    a=0; case "$l" in $'\001'*) a=1; l="${l#?}" ;; [$'\002\005']*) l="${l#?}" ;; $'\004'*) a=4; l="${l#?}" ;; esac
    # what stands before the command: a word of the shell (for ..; do gh api ..), a subshell, a plain X=y, timeout 30
    in=; while [[ $l =~ $BEFORE ]]; do [[ ${BASH_REMATCH[1]} != \(* ]] || in=')'; l="${BASH_REMATCH[4]}"; [ -z "$in" ] || { l="${l%"${l##*[![:space:]]}"}"; l="${l%)}"; in=; }; done
    t="$(dequote "$l")"; printf '%s' "$t" | grep -Eq "$GH_RE" || continue
    [ "$a" = 1 ] && return 0
    if [ "$a" = 4 ]; then [[ $l =~ ^[[:space:]]*gh[[:space:]]+(pr|issue|repo|run|release|search)[[:space:]]+(list|view|status|diff|checks|prs|issues)[[:space:]] && $l != *[\$\`\(]* ]] && continue; return 0; fi   # braces: only a read verb written out in full, with no substitution behind it, is shown to be a read
    # only a part that names the reviews path, or whose words are known at run time only, is this rule's business
    printf '%s' "$t" | grep -Eq '(^|[^A-Za-z0-9_-])api($|[^A-Za-z0-9_-])|[$`]' || continue
    printf '%s' "$t" | grep -Eq '(^|[^A-Za-z0-9_-])reviews($|[^A-Za-z0-9_-])|[$`]' || continue
    # x=$(gh api ..): the command inside is read on its own, when nothing but plain text stands before it and nothing behind it
    if [[ $l =~ $SUBST ]]; then pre="${BASH_REMATCH[1]}"; in="${BASH_REMATCH[2]}"; if ! [[ $pre =~ $GH_RE ]]; then NOTREAD "$in" && return 0; continue; fi; fi
    if [[ $l =~ $SUBST2 ]]; then pre="${BASH_REMATCH[1]}"; in="${BASH_REMATCH[2]}"; a="${BASH_REMATCH[3]}"   # [ "$(gh api ..)" -gt 0 ]: the same, with other words behind it
      if [[ $in =~ $GH_RE && $in == *api*reviews* && ! $pre$a =~ $GH_RE && $pre$a != *api* && $pre$a != *reviews* && $pre$a != *[\$\`\\]* ]]; then NOTREAD "$in" && return 0; continue; fi; fi
    if [[ $l =~ $SUBST1 ]]; then pre="${BASH_REMATCH[1]}"; in="${BASH_REMATCH[2]}"; [[ $pre =~ $GH_RE ]] || l="$in"; fi   # its first part, before a pipe
    # the reader of commands knows the method (an explicit GET with fields is a read) and a literal path that is no review; a part it cannot read counts as a write
    pre="$(printf '%s' "$l" | python3 -I "$PARSER" 2>/dev/null)"; printf '%s' "$pre" | jq -e '.prog == "gh" and .readable == true and (.kind == "none" or (.kind == "api-review" and .posts == false))' >/dev/null 2>&1 || return 0
    in="$(printf '%s' "$pre" | jq -r '.subs' 2>/dev/null)"   # a substitution runs a command of its own: it must be a read too
    [ -z "$in" ] || { in="${in%[)\`]*}"; NOTREAD "$in" && return 0; }
  done < <(segments "$1")
  return 1
}
# for a text whose quotes are gone. A here-string and a process substitution can hold a command and can stand between the words of one, so
# each line is given twice: with their text kept, and with them taken out
NOREDIR() {
  local t; t="$(cat)"; local cut='s/[0-9&]*[<>][<>&|]*[[:space:]]*[^[:space:]<>;|&(]+/ /g'
  printf '%s\n' "$t" | sed -E -e 's/<<<+/ /g' -e "$cut"
  case "$t" in *'<<<'*|*[\<\>]'('*) printf '%s\n' "$t" | sed -E -e 's/[<>][[:space:]]*[<>]\([^()]*\)/ /g' -e 's/[<>]\([^()]*\)/ /g' -e "$cut" ;; esac
}
PARTS() { # the words of each part, one part per line; a raw payload is one line
  if [ "$RAW" = 1 ]; then dequote "$1" | NOREDIR; return; fi
  local t; t="$(segments "$1" | tr '\n' '\003')"; dequote "$t" | tr '\003' '\n' | NOREDIR
}
ENCODED='(^|[^A-Za-z0-9_-])(gh|pr|issue)[[:space:]]+[$]'"'[^']*\\\\"   # an escape in a $'..' word where the noun or the verb stands: any word can be meant
# a close or a reopen that can carry a comment, in ONE part (the parts are the lines of $1): a comment flag anywhere in it (a short
# cluster takes its value attached: -cgo, -dcgo, -c"go"; only -d can stand before the c, -R and -r take the rest as their value;
# --comment needs a space, = or the end), or an expansion, which can be the flag: a $ or a backtick, a brace list or range, a word
# in $'..' (segments marks its part with \001, \004 or \005; where the parts are not known, a raw payload or \002, the text of $2 is read). A close with no comment posts nothing and is not this
# hook's business.
CLOSEPART() {
  local l
  while IFS= read -r l; do
    [[ $l =~ $GH_RE ]] || continue
    printf '%s' "$l" | grep -Eq "(^|[[:space:]])(pr|issue)[[:space:]]+${FLAGS_BETWEEN}(close|reopen)($|[^A-Za-z0-9_-])" || continue
    printf '%s' "$l" | grep -Eq '(^|[[:space:]])(-d*c|--comment($|[[:space:]=]))|[$`]' && return 0
    [[ $l == *[$'\001\004\005']* ]] && return 0
    if [ "$RAW" = 1 ] || [[ $l == *$'\002'* ]]; then
      [[ $2 == *"$'"* ]] && return 0
      printf '%s' "$2" | grep -Eq '\{[^[:space:]]*(,|\.\.)[^[:space:]]*\}' && return 0
    fi
  done <<<"$1"
  return 1
}
GUARDED_WRITE() {
  local t; t="$(PARTS "$1")"
  printf '%s' "$t" | grep -Eq "$GH_RE" || return 1
  printf '%s' "$t" | grep -Eq "(^|[[:space:]])(pr|issue)[[:space:]]+${FLAGS_BETWEEN}(review|edit)($|[^A-Za-z0-9_-])" && return 0
  CLOSEPART "$t" "$1" && return 0
  printf '%s' "$1" | grep -Eq "$ENCODED" && return 0
  # the same in any word of a gh api call: the path can stand anywhere among its flags (the value of a field, x=$'..', is no path)
  printf '%s' "$t" | grep -Eq '(^|[^A-Za-z0-9_-])api($|[^A-Za-z0-9_-])' && printf '%s' "$1" | grep -Eq "(^|[^=])[$]'[^']*\\\\" && return 0
  # the bare word reviews guards only in a gh api part that is not shown to be a read (a --json reviews, a pipe into jq, is not this hook's business)
  printf '%s' "$t" | grep -Eq '(^|[^A-Za-z0-9_-])reviews($|[^A-Za-z0-9_-])' && NOTREAD "$1"
}
# the shell takes a backslash-newline out before it reads the words (rev\<newline>iew is review): the text is read as written and once more joined,
# with an encoded letter of an API path (rev%69ews) as that letter
JOINED() { local bn=$'\\\n' t; [ "$RAW" = 1 ] && bn='\\\n'; t="${1//"$bn"/}"
  case "$t" in *%[4-7][0-9A-Fa-f]*) t="$(printf '%s' "$t" | sed 's/\\/ /g; s/%\([4-7][0-9A-Fa-f]\)/\\x\1/g')"; t="$(printf '%b' "$t")" ;; esac
  [ "$t" != "$1" ] && printf '%s' "$t"; }
GUARDED() { GUARDED_COMMENT "$1" || GUARDED_WRITE "$1" || { local j; j="$(JOINED "$1")" && { GUARDED_COMMENT "$j" || GUARDED_WRITE "$j"; }; }; }
CANPOST() { # without jq: only a command that can post
  local t; t="$(PARTS "$1")"
  printf '%s' "$t" | grep -Eq "$GH_RE" && printf '%s' "$t" | grep -Eq '(issue|pr)[[:space:]]+'"${FLAGS_BETWEEN}"'comment|addComment|api.*([[:space:]]-[A-Za-z]*X[[:space:]]*(POST|PUT|PATCH|DELETE)|--method|[[:space:]]-[A-Za-z]*[fF]|--(raw-)?field|--input)' && return 0
  printf '%s' "$t" | grep -Eq "$GH_RE" && printf '%s' "$t" | grep -Eq '(^|[[:space:]])pr[[:space:]]+'"${FLAGS_BETWEEN}"'review($|[[:space:]])|(issue|pr)[[:space:]]+'"${FLAGS_BETWEEN}"'edit.*([[:space:]]-[bF]|--body)|(issue|pr)[[:space:]]+-.*([[:space:]]?-[bF]|--body).*[[:space:]]edit($|[[:space:]])' && return 0
  CLOSEPART "$t" "$1" && return 0
  # an edit with no flag but the repository opens a prompt or an editor
  printf '%s' "$t" | grep -E "$GH_RE" | sed -E 's/(-R|--repo)[[:space:]=]*[^[:space:]]+/ /g' | grep -Eq '(issue|pr)[[:space:]]+edit([[:space:]]+[^-[:space:]][^[:space:]]*)*[[:space:]]*("?[]}].*)?$' && return 0
  EXPANDED "$1" "$(dequote "$1")" && return 0
  printf '%s' "$t" | grep -q 'cm-post\.sh' && return 0
  return 1
}
# The filter that decides whether a command is this hook's business runs on the command AFTER jq has decoded it (a tab or a newline
# between words is then a plain separator). The loose read of the raw payload is only the path where jq cannot be used.
if ! command -v jq >/dev/null 2>&1; then
  # python3 can still decode the payload: then the parts are known, and a flag behind a pipe is not read as one of gh
  if c="$(printf '%s' "$input" | python3 -I -c 'import json,sys; v=json.load(sys.stdin)["tool_input"]["command"]; assert isinstance(v,str); sys.stdout.write(v)' 2>/dev/null)"; then RAW=0; input="$c"; fi
  { CANPOST "$input" || { j="$(JOINED "$input")" && CANPOST "$j"; }; } && deny_hard "jq is not installed (a command that can post a comment was found)"; exit 0; fi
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
cfghome="${CM_HOME:-$HOME/.concertmaster}"   # where lib.sh looks for a config, before state_dir moves CM_HOME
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
parsed="$(printf '%s' "$cmd" | python3 -I "$parser" --cwd "$pcwd" --allow "$own" --allow "$HOME/.concertmaster/bin/cm-post.sh" --config "${CM_CONFIG_FILE:-}" --home "$cfghome" 2>/dev/null)" || deny_hard "the command could not be read"
pj() { printf '%s' "$parsed" | jq -r "$1" 2>/dev/null; }
[ "$(pj '.readable')" = true ] || deny_hard "the command is not one plain gh or cm-post.sh command this hook can read ($(pj '.why')). $POINT"
# a substitution runs its own command, also inside double quotes: one that this hook guards is not covered by the reading of the outer command
subs="$(pj '.subs')"; [ -z "$subs" ] || { GUARDED "${subs%[)\`]*}" && deny_hard "a substitution holds a comment, a review or an edit of its own. $POINT"; }
kind="$(pj '.kind')"
case "$kind" in
  cm-post-comment|cm-post-ready|cm-post-edit) exit 0 ;;          # the helper checks the body itself and refuses a go line on the thread
  graphql) [ "$(pj '.posts')" = true ] && deny_hard "a GraphQL comment, or a GraphQL call whose query is read from a file or stdin, cannot be tied to a thread or its body read. $POINT"; exit 0 ;;
  api-comment) [ "$(pj '.posts')" = true ] || exit 0 ;;          # a read of a comments path is not a post
  comment) ;;
  # a review body and a body edit are read like a comment. A command that the comment guard already caught (it names a comment) was
  # denied here as unclassified before reviews and edits were read: it stays denied
  api-review|review|edit|close)
    GUARDED_COMMENT "$cmd" && deny_hard "the command mentions a comment but is not one this hook can classify. $POINT"
    [ "$kind" != api-review ] || [ "$(pj '.posts')" = true ] || exit 0 ;;   # a read of a reviews path is not a post
  *) GUARDED_COMMENT "$cmd" && deny_hard "the command mentions a comment but is not one this hook can classify. $POINT"; exit 0 ;;
esac

# the target: shown to be ANOTHER thread, or the approval thread, or unknown (which counts as the thread)
num="$(pj '.number')"; repo="$(pj '.repo')"; owner="$(pj '.owner')"; host="$(pj '.host')"; unknown="$(pj '.unknown')"
other=0
[ -z "$host" ] || other=1                                        # a repository on another host is another repository
if [ "$unknown" = false ] && [[ $num =~ ^[0-9]+$ ]] && [ "$((10#$num))" -ne "$((10#$tnum))" ]; then other=1; fi
# several targets of one edit: another thread only when every number is known and none is the thread
[ "$(printf '%s' "$parsed" | jq -r --arg t "$tnum" '(.numbers | length > 0) and (.numbers | index($t) == null)' 2>/dev/null)" = true ] && other=1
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
if [ "$bkind" = none ]; then case "$kind" in review|edit|api-review|close) exit 0 ;; esac; fi
[ "$bkind" = inline ] || deny_hard "the comment body is not readable inline in the command (from a file, stdin, a here-document, a variable, or an editor), and the target is the approval thread $thread or cannot be shown to be another thread. $POINT"
body="$(pj '.body.text' | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//')"
if printf '%s' "$body" | grep -Eiq -- "$pattern"; then
  reason="An agent may not type the go line on the approval thread ($thread). The owner is the required reviewer on the production environment and approves it themselves: no agent approves, in any wording. $POINT"
  jq -n --arg r "$reason" '{hookSpecificOutput:{hookEventName:"PreToolUse",permissionDecision:"deny",permissionDecisionReason:$r}}' || deny_hard "$reason"
fi
exit 0

#!/usr/bin/env python3
"""cmd-parse.py: read one shell command on stdin and print ONE JSON object saying whether it is READABLE and what it is.

Used by the go-line and ready-gate hooks, so both read a command the same way. It never runs anything. The one rule: a command is
readable only when it is ONE simple command whose first word is exactly `gh` (or the path of cm-post.sh), with no environment prefix,
no wrapper, no comment character, no glob character (* ? [ ~) in an unquoted word, no operator, pipe, redirection, substitution or
here-document, and every flag in a form this reader knows (`--flag value`, `--flag=value`, attached short flags such as -fbody=x).
Anything else is `readable: false`, and a hook that finds a guarded command unreadable denies it.

cm-post.sh counts only by where it resolves to: the hook passes the working directory (--cwd) and the files that are the skill's own
copy (--allow, repeated). The first word is made absolute against the working directory (a bare cm-post.sh is looked up on PATH), symlinks
are resolved, and the command is readable only when that file is one of the allowed ones; any other file of that name is not readable.
Without --allow nothing is allowed. With --config (and --home) the helper is also not readable when it would read a config with other content
than the hook did.

Output keys:
  readable  true only for a command that meets all of the above
  why       when not readable, the first reason (for the message)
  prog      gh, cm-post or other
  kind      ready (gh pr ready), comment (gh issue|pr comment), close (gh issue|pr close and reopen; the comment is the body), api-comment (gh api .../comments), graphql, cm-post-comment,
            cm-post-ready, cm-post-edit, review (gh pr review), api-review (gh api .../pulls/N/reviews...), edit (gh issue|pr edit), or none
  undo      the LAST --undo / --undo=<bool> given (true or false)
  host      the host of -R/--repo or a URL ("" when none given); a repository on another host is another repository
  owner, repo  the repository, from -R/--repo, a URL or an API path ("" when none)
  number    the target number as an integer string without leading zeros ("" when unknown); `unknown` is true when the target is a
            variable, a substitution, a branch name or missing
  body      {kind: inline|file|stdin|var|editor|none, text}: inline only when the text is a plain literal (no $ ` \\ and, unquoted, no glob)
  posts     for gh api: true when the call writes
  query     for gh api graphql: inline | file | stdin | none
  subs      the text from the first substitution the shell would run to the end ("" when none): the hooks look for a guarded command in it
"""
import json, os, re, shutil, sys, urllib.parse

cmd = sys.stdin.read()
ARG_CWD = ""; ARG_ALLOW = []; ARG_CONFIG = None; ARG_HOME = ""
_a = sys.argv[1:]
while _a:
    if _a[0] == "--cwd" and len(_a) > 1: ARG_CWD = _a[1]; _a = _a[2:]
    elif _a[0] == "--allow" and len(_a) > 1: ARG_ALLOW.append(_a[1]); _a = _a[2:]
    elif _a[0] == "--config" and len(_a) > 1: ARG_CONFIG = _a[1]; _a = _a[2:]     # the config file the hook read ("" for none)
    elif _a[0] == "--home" and len(_a) > 1: ARG_HOME = _a[1]; _a = _a[2:]         # CM_HOME, the last place lib.sh looks for one
    else: _a = _a[1:]
out = {"readable": False, "why": "", "prog": "other", "kind": "none", "undo": False, "host": "", "owner": "", "repo": "",
       "number": "", "numbers": [], "unknown": False, "body": {"kind": "none", "text": ""}, "posts": False, "query": "none", "subs": ""}

def live_subs(text):
    """The text from the first $( or backtick that the shell would run (not inside single quotes, not escaped); "" when there is none."""
    q = ""; i = 0
    while i < len(text):
        c = text[i]
        if q == "'": q = "" if c == "'" else q
        elif c == "\\": i += 1
        elif c == '"': q = "" if q else '"'
        elif c == "'" and not q: q = "'"
        elif c == "`" or text.startswith("$(", i): return text[i:].lstrip("$(`")
        i += 1
    return ""
def join_lines(text):
    """The text as the shell reads it: a backslash-newline outside single quotes is taken out (a comment is refused below, so it needs no care here)."""
    q = ""; i = 0; o = []
    while i < len(text):
        c = text[i]
        if c == "\\" and q != "'" and i + 1 < len(text):
            if text[i + 1] != "\n": o.append(text[i:i + 2])
            i += 2; continue
        if q: q = "" if c == q else q
        elif c in "'\"": q = c
        o.append(c); i += 1
    return "".join(o)
cmd = join_lines(cmd)
out["subs"] = live_subs(cmd)

def done(why=""):
    if why and not out["why"]:
        out["why"] = why
    print(json.dumps(out)); sys.exit(0)

def unquoted_has(tok, chars):
    """True when tok holds one of chars outside single and double quotes."""
    q = ""; esc = False
    for c in tok:
        if esc: esc = False; continue
        if c == "\\" and q != "'":      # it takes the character after it out of the reading, a quote too
            if not q and c in chars: return True
            esc = True; continue
        if q:
            if c == q: q = ""
        elif c in "'\"": q = c
        elif c in chars: return True
    return False

def tokenize(text):
    """Split like a shell for READING only. Quotes are kept inside the word, also when they start mid-word (query="a b"); an operator
    character outside quotes is a token of its own; a backslash outside quotes stays in the word. Raises ValueError for an open quote."""
    toks = []; cur = ""; q = ""; i = 0
    while i < len(text):
        c = text[i]
        if q:
            cur += c
            if c == q: q = ""
            elif q == '"' and c == "\\" and i + 1 < len(text): cur += text[i + 1]; i += 1
        elif c in "'\"": q = c; cur += c
        elif c == "\\" and i + 1 < len(text): cur += c + text[i + 1]; i += 1
        elif c.isspace():
            if cur: toks.append(cur); cur = ""
        elif c in ";&|<>()":
            if cur: toks.append(cur); cur = ""
            toks.append(c)
        else: cur += c
        i += 1
    if q: raise ValueError("open quote")
    if cur: toks.append(cur)
    return toks

try:
    toks = tokenize(cmd)
except ValueError:
    done("an unterminated quote")
if not toks: done("empty")
if any(re.fullmatch(r"[;&|<>()]", t) for t in toks) or unquoted_has(cmd.strip(), "\n"):
    done("an operator, pipe, redirection, here-document or more than one command")
def quote_shape_ok(tok):
    """A quote may open at the start of a word or right after an = (key="value", --flag="value") and must close at the END of the
    word. A quote that opens or closes anywhere else makes the shell's word differ from the text, so it is not guessed at."""
    q = ""; esc = False
    for i, c in enumerate(tok):
        if esc: esc = False; continue
        if q:
            if c == "\\" and q == '"': esc = True; continue      # the character after it closes nothing
            if c == q:
                if i != len(tok) - 1: return False
                q = ""
        elif c in "'\"":
            if i != 0 and tok[i - 1] != "=": return False
            q = c
    return not q
if not all(quote_shape_ok(t) for t in toks):
    done("a quote that opens or closes in the middle of a word (the shell's word could differ from the text; quote the whole word)")
if any(t.startswith("#") for t in toks):
    done("a comment character")
if any(unquoted_has(t, "*?[~{") for t in toks):
    done("a glob or brace character in an unquoted word (quote it: '{owner}/{repo}' is plain text, {a,b} is not)")
def many_words(t):
    """True when a word holds an expansion that can become several words, also inside double quotes: "$@", "${a[@]}", "${!p@}"."""
    q = ""; i = 0
    while i < len(t):
        c = t[i]
        if q == "'": q = "" if c == "'" else q       # nothing expands inside single quotes
        elif c == "\\": i += 1
        elif c == '"': q = "" if q else '"'
        elif c == "'" and not q: q = "'"
        elif c == "$" and re.match(r"\$@|\$\{[^}]*@", t[i:]): return True
        i += 1
    return False
if any(many_words(t) for t in toks):
    done("an expansion that can become several words, a flag among them ($@ or an array)")
if re.search(r"`|\$\(", cmd):
    pass  # a substitution inside a word makes that value unreadable (below); it does not make the command unreadable by itself

def unquote(t):
    """(text, literal) for one word: single quotes are literal, double quotes are literal when they hold no $ ` \\ or quote, an
    unquoted word is literal when it holds only plain characters."""
    if len(t) >= 2 and t[0] == "'" and t[-1] == "'" and "'" not in t[1:-1]:
        return t[1:-1], True
    if len(t) >= 2 and t[0] == '"' and t[-1] == '"':
        inner = t[1:-1]
        return inner, not re.search(r'["$`\\]', inner)
    return t, bool(re.fullmatch(r"[A-Za-z0-9._,:/@%+=#!^-]+", t))

first = toks[0]
NOTGH = "the first word is not exactly gh or the path of cm-post.sh (an environment prefix, a wrapper, another program or a quoted command word); a commit message that names the command goes in a file: git commit -F <file>"
if first == "gh":
    out["prog"] = "gh"
elif re.fullmatch(r"(\./|/)?([A-Za-z0-9._/-]*/)?cm-post\.sh", first):
    out["prog"] = "cm-post"
else:
    done(NOTGH)

def cm_post_is_own(word):
    """True when the first word resolves (against --cwd, or PATH for a bare name; symlinks followed) to one of the --allow files."""
    if "/" in word:
        if word.startswith("/"): p = word
        elif ARG_CWD: p = os.path.join(ARG_CWD, word)
        else: return False
    else:
        path = os.environ.get("PATH", os.defpath).split(os.pathsep)
        if not ARG_CWD and any(not os.path.isabs(e) for e in path): return False
        p = shutil.which(word, path=os.pathsep.join(os.path.join(ARG_CWD, e) for e in path)) or ""   # a relative entry counts from --cwd, not from this process
        if not p: return False
    real = os.path.realpath(p)
    own = {os.path.realpath(a) for a in ARG_ALLOW if a and os.path.isfile(a)}
    return os.path.isfile(real) and real in own and same_config(real)

def same_config(helper):
    """The helper reads its own config (lib.sh: CM_CONFIG, the one beside its scripts folder, CM_HOME). The hook steps aside for it, so it
    must hold the same rules: the same file, or one with the same bytes."""
    env = os.environ.get("CM_CONFIG", "")
    if ARG_CONFIG is None or env == "none": return True
    here = lambda f: f if os.path.isabs(f) or not f else (os.path.join(ARG_CWD, f) if ARG_CWD else "")   # the helper runs in --cwd, this reader does not
    # a named CM_CONFIG is the only candidate, as in lib.sh; the other two count when it is empty
    names = (here(env),) if env else (os.path.join(os.path.dirname(helper), "../config.yaml"), here(os.path.join(ARG_HOME, "config.yaml")) if ARG_HOME else "")
    mine = next((f for f in names if f and os.access(f, os.R_OK)), "")
    if not mine or not ARG_CONFIG: ok = mine == ARG_CONFIG
    else:
        with open(mine, "rb") as a, open(ARG_CONFIG, "rb") as b: ok = a.read() == b.read()
    if not ok: done("cm-post.sh reads another config (%s) than this hook (%s), so its rules can differ: make them the same file" % (mine or "none", ARG_CONFIG or "none"))
    return True

if out["prog"] == "cm-post":
    if not cm_post_is_own(first):
        done("a file named cm-post.sh that is not the skill's own scripts/cm-post.sh or the installed copy (it counts by the path it resolves to, not by its name)")
    args = toks[1:]
    if args and args[0] in ("comment", "ready", "edit"):
        out["kind"] = "cm-post-" + args[0]
    out["readable"] = True
    done()

# ---- gh ----
def parse_flags(args, spec):
    """spec = {long: {name: bool|val}, short: {char: bool|val}}. Returns (flags [(name, value)], positionals, bad_reason)."""
    flags = []; pos = []; bad = ""
    i = 0
    while i < len(args):
        t = args[i]
        if t.startswith("--"):
            name, eq, val = t[2:].partition("=")
            kind = spec["long"].get(name)
            if kind is None:
                bad = bad or "a flag this reader does not know: " + t; i += 1; continue
            if kind == "bool":
                flags.append((name, val if eq else "true")); i += 1
            elif eq:
                flags.append((name, val)); i += 1
            elif i + 1 < len(args):
                flags.append((name, args[i + 1])); i += 2
            else:
                bad = bad or "a flag with no value: " + t; i += 1
        elif t.startswith("-") and len(t) > 1:
            c = t[1]; kind = spec["short"].get(c)
            if kind is None:
                bad = bad or "a flag this reader does not know: " + t; i += 1; continue
            if kind == "bool":
                if len(t) > 2: bad = bad or "combined short flags: " + t
                flags.append((c, "true")); i += 1
            elif len(t) > 2:
                v = t[2:]
                flags.append((c, v[1:] if v.startswith("=") else v)); i += 1   # -b=go and -bgo both mean go
            elif i + 1 < len(args):
                flags.append((c, args[i + 1])); i += 2
            else:
                bad = bad or "a flag with no value: " + t; i += 1
        else:
            pos.append(t); i += 1
    return flags, pos, bad

REPO_SPEC = {"long": {"repo": "val"}, "short": {"R": "val"}}
READY_SPEC = {"long": {"repo": "val", "undo": "bool"}, "short": {"R": "val"}}
COMMENT_SPEC = {"long": {"repo": "val", "body": "val", "body-file": "val", "editor": "bool", "web": "bool", "edit-last": "bool",
                         "create-if-none": "bool"}, "short": {"R": "val", "b": "val", "F": "val", "e": "bool", "w": "bool"}}
# the flags of gh issue|pr close and reopen --help (2.106): the comment, the reason and --duplicate-of (issue close), the branch (pr close)
CLOSE_SPEC = {"long": {"repo": "val", "comment": "val", "reason": "val", "duplicate-of": "val", "delete-branch": "bool"},
              "short": {"R": "val", "c": "val", "r": "val", "d": "bool"}}
REVIEW_SPEC = {"long": {"repo": "val", "body": "val", "body-file": "val", "approve": "bool", "comment": "bool", "request-changes": "bool", "help": "bool"},
               "short": {"R": "val", "b": "val", "F": "val", "a": "bool", "c": "bool", "r": "bool"}}
# the flags of gh issue|pr edit --help (2.106); --attach is left out on purpose: it puts a file into the body
EDIT_SPEC = {"long": {"repo": "val", "body": "val", "body-file": "val", "title": "val", "add-assignee": "val", "remove-assignee": "val",
                      "add-label": "val", "remove-label": "val", "add-project": "val", "remove-project": "val", "milestone": "val",
                      "remove-milestone": "bool", "add-reviewer": "val", "remove-reviewer": "val", "base": "val",
                      "add-blocked-by": "val", "remove-blocked-by": "val", "add-blocking": "val", "remove-blocking": "val", "add-sub-issue": "val",
                      "remove-sub-issue": "val", "parent": "val", "remove-parent": "bool", "type": "val", "remove-type": "bool", "help": "bool"},
             "short": {"R": "val", "b": "val", "F": "val", "t": "val", "m": "val", "B": "val"}}
API_SPEC = {"long": {"method": "val", "field": "val", "raw-field": "val", "input": "val", "jq": "val", "header": "val", "paginate": "bool",
                     "silent": "bool", "include": "bool", "hostname": "val", "cache": "val", "slurp": "bool", "template": "val",
                     "verbose": "bool", "preview": "val", "allow-escape-sequences": "bool"}, "short": {"X": "val", "p": "val", "f": "val", "F": "val", "q": "val", "H": "val", "i": "bool", "t": "val"}}

def norm_host(h):
    """github.com and every *.github.com host (www.github.com, api.github.com) are the default host; any other host is another one."""
    h = h.lower()
    return "" if (h == "github.com" or h.endswith(".github.com")) else h

def parse_repo(v):
    """(host, owner, repo) from [HOST/]OWNER/REPO or a URL; None when it is not readable."""
    lit, ok = unquote(v)
    if not ok: return None
    lit = re.sub(r"^https://", "", lit).rstrip("/")
    lit = re.sub(r"\.git$", "", lit)
    parts = lit.split("/")
    if len(parts) == 2 and all(re.fullmatch(r"[A-Za-z0-9._-]+", p) for p in parts): return "", parts[0], parts[1]
    if len(parts) == 3 and re.fullmatch(r"[A-Za-z0-9.-]+", parts[0]) and all(re.fullmatch(r"[A-Za-z0-9._-]+", p) for p in parts[1:]):
        return norm_host(parts[0]), parts[1], parts[2]
    return None

def set_repo(v):
    r = parse_repo(v)
    if r is None:
        out["unknown"] = True; return False
    out["host"], out["owner"], out["repo"] = r
    return True

def int_str(d): return str(int(d))

def target(word):
    """Set number (and repo, from a URL) from a target word: a number or an issue / pull request URL; else unknown."""
    lit, ok = unquote(word)
    if ok and re.fullmatch(r"[0-9]+", lit):
        out["number"] = int_str(lit); return
    m = re.fullmatch(r"https://([A-Za-z0-9.-]+)/([A-Za-z0-9._-]+)/([A-Za-z0-9._-]+)/(?:issues|pull)/([0-9]+)(?:#.*)?", lit) if ok else None
    if m:
        out["host"] = norm_host(m.group(1))
        out["owner"], out["repo"], out["number"] = m.group(2), m.group(3), int_str(m.group(4)); return
    if "://" in word: done("a target URL that is not an issue or pull request URL this reader can parse (https://HOST/OWNER/REPO/issues|pull/N)")
    out["unknown"] = True

args = toks[1:]
# the subcommand words, with -R allowed in between (gh -R o/r pr ready 5, gh pr -R o/r ready 5)
words = []; i = 0; pre_repo = None
while i < len(args) and len(words) < 2:
    t = args[i]
    if t in ("-R", "--repo") and i + 1 < len(args):
        pre_repo = args[i + 1]; i += 2; continue
    if t.startswith("--repo="):
        pre_repo = t.split("=", 1)[1]; i += 1; continue
    if t.startswith("-"):
        done("a flag before the subcommand that this reader does not know: " + t)
    if not re.fullmatch(r"[a-z]+", t):
        done("a subcommand word that is quoted or not a plain word: " + t)
    words.append(t); i += 1
    if words[0] == "api": break
rest = args[i:]
sub = " ".join(words)
if pre_repo is not None and not set_repo(pre_repo):
    done("the -R value is not [HOST/]OWNER/REPO")

if sub == "pr ready":
    out["kind"] = "ready"
    flags, pos, bad = parse_flags(rest, READY_SPEC)
    if bad: done(bad)
    undo = False
    for n, v in flags:
        if n in ("R", "repo"):
            if not set_repo(v): done("the -R value is not [HOST/]OWNER/REPO")
        elif n == "undo":
            if v not in ("true", "false"): done("--undo takes true or false")
            undo = (v == "true")
    out["undo"] = undo
    if len(pos) > 1: done("more than one target")
    if pos: target(pos[0])
    else: out["unknown"] = True
    out["readable"] = True; done()
elif sub in ("issue comment", "pr comment"):
    out["kind"] = "comment"
    flags, pos, bad = parse_flags(rest, COMMENT_SPEC)
    if bad: done(bad)
    body = {"kind": "none", "text": ""}; sources = 0; edit_last = False
    for n, v in flags:
        if n in ("R", "repo"):
            if not set_repo(v): done("the -R value is not [HOST/]OWNER/REPO")
        elif n in ("b", "body"):
            lit, ok = unquote(v); sources += 1
            body = {"kind": "inline", "text": lit} if ok else {"kind": "var", "text": ""}
        elif n in ("F", "body-file"):
            sources += 1; lit, ok = unquote(v)
            body = {"kind": "stdin" if (ok and lit == "-") else "file", "text": ""}
        elif n in ("e", "editor", "w", "web") and v == "true":
            sources += 1; body = {"kind": "editor", "text": ""}
        elif n in ("edit-last", "create-if-none") and v == "true":
            edit_last = True        # it edits the last comment: the body is the one given beside it, else an editor opens on it
    if sources > 1: done("more than one body source")
    if edit_last and sources == 0: body = {"kind": "editor", "text": ""}
    out["body"] = body
    if len(pos) > 1: done("more than one target")
    if pos: target(pos[0])
    else: out["unknown"] = True
    out["readable"] = True; done()
elif sub in ("issue close", "pr close", "issue reopen", "pr reopen"):
    # a closing or reopening comment is a comment: read like one. One with no comment types nothing (body none)
    out["kind"] = "close"
    if any(unquoted_has(t, "$`\\") for t in rest): done("a word with an unquoted $, backtick or backslash in a close")
    flags, pos, bad = parse_flags(rest, CLOSE_SPEC)
    if bad: done(bad)
    for t in pos:
        lit, ok = unquote(t)
        if not ok or lit.startswith("-"): done("a target that is not a plain literal (a quoted flag, a variable or a substitution)")
    body = {"kind": "none", "text": ""}; sources = 0
    for n, v in flags:
        if n in ("R", "repo"):
            if not set_repo(v): done("the -R value is not [HOST/]OWNER/REPO")
        elif n in ("c", "comment"):
            lit, ok = unquote(v); sources += 1
            body = {"kind": "inline", "text": lit} if ok else {"kind": "var", "text": ""}
    if sources > 1: done("more than one closing comment")
    out["body"] = body
    if len(pos) > 1: done("more than one target")
    if pos: target(pos[0])
    else: out["unknown"] = True
    out["readable"] = True; done()
elif sub in ("pr review", "issue edit", "pr edit"):
    review = sub == "pr review"
    out["kind"] = "review" if review else "edit"
    # a word the shell would change before gh sees it (an unquoted $, backtick or backslash) can hide a flag: not read
    if any(unquoted_has(t, "$`\\") for t in rest): done("a word with an unquoted $, backtick or backslash in a review or an edit")
    flags, pos, bad = parse_flags(rest, REVIEW_SPEC if review else EDIT_SPEC)
    if bad: done(bad)
    # a positional is a plain literal that does not start with - (a quoted or escaped flag such as "--body=go" is a flag to gh, not a target)
    for t in pos:
        lit, ok = unquote(t)
        if not ok or lit.startswith("-"): done("a target that is not a plain literal (a quoted flag, a variable or a substitution)")
    body = {"kind": "none", "text": ""}; sources = 0
    for n, v in flags:
        if n in ("R", "repo"):
            if not set_repo(v): done("the -R value is not [HOST/]OWNER/REPO")
        elif n in ("b", "body"):
            lit, ok = unquote(v); sources += 1
            body = {"kind": "inline", "text": lit} if ok else {"kind": "var", "text": ""}
        elif n in ("F", "body-file"):
            sources += 1; lit, ok = unquote(v)
            body = {"kind": "stdin" if (ok and lit == "-") else "file", "text": ""}
    if sources > 1: done("more than one body source")
    # with no flag but the repository, gh asks for the text itself (a prompt or an editor)
    # An action, and help, counts by its last value, and only a plain true selects it (--approve=false, --approve="$A", --help --help=false do not count)
    acts = {"a": "approve", "approve": "approve", "c": "comment", "comment": "comment", "r": "request-changes", "request-changes": "request-changes", "remove-milestone": "remove-milestone", "remove-parent": "remove-parent", "remove-type": "remove-type", "h": "help", "help": "help"}
    last = {acts[n]: unquote(v) for n, v in flags if n in acts}
    if not any(ok and v in ("true", "True", "TRUE", "t", "T", "1") for v, ok in last.values()) and all(n in ("R", "repo") or n in acts for n, _ in flags): body = {"kind": "editor", "text": ""}
    out["body"] = body
    if len(pos) > 1 and any("://" in t for t in pos): done("several targets, one of them a URL")
    if len(pos) > 1 and not review:       # gh issue|pr edit takes several numbers: no single target, but the numbers are known when all are literals
        out["unknown"] = True
        nums = [unquote(t)[0] for t in pos]
        if all(re.fullmatch(r"[0-9]+", x) for x in nums): out["numbers"] = [int_str(x) for x in nums]
    elif len(pos) > 1: done("more than one target")
    elif pos: target(pos[0])
    else: out["unknown"] = True
    out["readable"] = True; done()
elif words and words[0] == "api":
    flags, pos, bad = parse_flags(rest, API_SPEC)
    if bad: done(bad)
    path_tok = words[1] if len(words) > 1 else (pos.pop(0) if pos else "")
    if pos: done("more than one path")
    path = unquote(path_tok)[0] if path_tok else ""
    if "://" in path:
        # a full API URL: the host and the path are read from it (never the working directory's repository)
        mu = re.fullmatch(r"https://([A-Za-z0-9.-]+)/(?:api/v3/)?((?:repos/.*)|graphql)", path)
        if not mu: done("an API URL this reader cannot parse (https://HOST/repos/OWNER/REPO/... or https://HOST/graphql)")
        if norm_host(mu.group(1)): done("an API URL on a host other than the default one (read only with the default host)")
        path = mu.group(2)
    # what the server gets: no fragment, and an encoded letter is that letter
    head, q, tail = path.split("#", 1)[0].partition("?")
    path = urllib.parse.unquote(head).rstrip("/") + q + tail
    posts = False; method = ""; body = {"kind": "none", "text": ""}; query = "none"; has_input = False; input_val = ""
    badfield = False; msgbody = None
    for n, v in flags:
        if n in ("X", "method"):
            method = unquote(v)[0]
            if method.upper() in ("POST", "PUT", "PATCH", "DELETE"): posts = True
        elif n == "input":
            has_input = True; input_val = unquote(v)[0]
            posts = True; body = {"kind": "stdin" if unquote(v)[0] == "-" else "file", "text": ""}
            query = "stdin" if unquote(v)[0] == "-" else "file"
        elif n in ("f", "raw-field", "F", "field"):
            posts = True
            m = re.match(r"^(['\"]?)([A-Za-z_][A-Za-z0-9_]*)=(.*)$", v, re.S)
            if not m:
                body = {"kind": "var", "text": ""} if "$" in v else body
                badfield = True      # a field whose name this reader cannot read (comments[][body]=x, bo\\dy=x): the body is unreadable on a reviews path
                continue
            key = m.group(2); raw = m.group(3)
            if m.group(1):
                raw = raw[:-1] if raw.endswith(m.group(1)) else raw
                lit, ok = raw, not re.search(r'[$`\\]', raw) if m.group(1) == '"' else True
            else:
                lit, ok = unquote(raw) if raw[:1] in "'\"" else (raw, bool(re.fullmatch(r"[A-Za-z0-9._,:/@%+=#!^-]*", raw)))
                if raw[:1] in "'\"" and not ok: pass
            special = n in ("F", "field") and lit.startswith("@")
            if n in ("F", "field") and re.search(r"\{(owner|repo|branch)\}|:(owner|repo|branch)", lit): ok = False   # gh fills these in itself, also inside quotes
            kind_here = ("stdin" if lit == "@-" else "file") if special else ("inline" if ok else "var")
            if key == "body": body = {"kind": kind_here, "text": lit if kind_here == "inline" else ""}
            if key == "message": msgbody = {"kind": kind_here, "text": lit if kind_here == "inline" else ""}
            if key == "query":
                # a query that starts with @ is read from a file (@-: stdin) whichever flag carried it: refuse to guess
                query = ("stdin" if lit == "@-" else "file") if lit.startswith("@") else kind_here
    if has_input:
        # --input carries the real body: fields beside it only become query parameters, so they must not decide what the body is
        body = {"kind": "stdin" if input_val == "-" else "file", "text": ""}
        if path == "graphql": query = body["kind"]
    split = any(unquoted_has(t, "$`") for t in rest)      # an unquoted expansion can hold a later method
    if method == "GET" and not has_input and not split: posts = False   # the last method wins; with GET the fields are query parameters
    out["posts"] = posts; out["body"] = body
    if posts and unquoted_has(path_tok, "\\"): done("a backslash in the path of a write (the shell removes it, so the path is not the one written)")
    if path == "graphql":
        out["kind"] = "graphql"; out["query"] = query
        out["posts"] = query != "inline" or bool(re.search(r"addComment|mutation", cmd))   # a GraphQL read is a POST too: only the query decides
    else:
        m = re.fullmatch(r"/?repos/([A-Za-z0-9._-]+)/([A-Za-z0-9._-]+)/(?:issues|pulls)/([0-9]+)/comments", path)
        mr = re.fullmatch(r"/?repos/([A-Za-z0-9._-]+)/([A-Za-z0-9._-]+)/pulls/([0-9]+)/reviews(?:/[0-9]+(?:/(?:events|dismissals))?)?(?:\?.*)?", path)
        tail = re.sub(r"^/?repos/[A-Za-z0-9._-]+/[A-Za-z0-9._-]+(?=/|$)", "repos", path.split("?", 1)[0])   # no query (it names no endpoint), and a repository can be named reviews or comments itself
        old_comments = bool(re.search(r"(^|/)comments?(/|$|\?)", tail))   # read as a comments path before this reader knew reviews
        hidden = bool(re.search(r"[$`]", path))      # a part of the path is known only at run time
        if mr and not old_comments and not hidden:
            out["kind"] = "api-review"; out["owner"], out["repo"], out["number"] = mr.group(1), mr.group(2), int_str(mr.group(3))
        elif re.search(r"(^|/)reviews?(/|$|\?)", tail) and not m and not old_comments:
            out["kind"] = "api-review"; out["unknown"] = True
        elif m:
            out["kind"] = "api-comment"; out["owner"], out["repo"], out["number"] = m.group(1), m.group(2), int_str(m.group(3))
        elif re.search(r"(^|/)comments?(/|$|\?)", tail) or re.search(r"[$`]", path):
            out["kind"] = "api-comment"; out["unknown"] = True
        elif posts and re.search(r"review|comment", tail, re.I):
            done("a write to a path that names reviews or comments in a form this reader does not know (a fragment, an encoded character)")
        if out["kind"] == "api-review":
            # an unquoted $, backtick or backslash can become more words, a body field among them
            # (in the path of a read it is taken as one word: an accepted limit)
            if any(unquoted_has(t, "$`\\") for t in rest if posts or t != path_tok): done("a word with an unquoted $, backtick or backslash in a call on a reviews path (quote it)")
            if badfield: out["body"] = {"kind": "var", "text": ""}
            elif msgbody is not None and out["body"]["kind"] in ("none", "inline"):
                # message is the body of a dismissal; where the path hides whether it is one, both fields together are not read
                if re.search(r"/dismissals$", path.split("?", 1)[0]): out["body"] = msgbody
                elif hidden or not mr: out["body"] = msgbody if out["body"]["kind"] == "none" else {"kind": "var", "text": ""}
        if out["kind"] in ("api-comment", "api-review") and out["posts"] and not (out["owner"] and out["repo"]):
            # a write whose number cannot be read still names its repository in the path; if that cannot be read either, the call is not read
            # (never the repository of the working directory)
            mo = re.match(r"/?repos/([A-Za-z0-9._-]+)/([A-Za-z0-9._-]+)/", path)
            if mo: out["owner"], out["repo"] = mo.group(1), mo.group(2)
            elif out["kind"] != "api-review" or out["body"]["kind"] != "none":   # an approval with no body types nothing, on any repository ('{owner}/{repo}')
                done("a write to a comments or reviews path whose repository cannot be read from the path")
    out["readable"] = True; done()
else:
    out["readable"] = True; done()

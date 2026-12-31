#!/usr/bin/env bash
# pipe-lint.sh (test): no test file pipes a captured value through one grep into a grep -q (`printf ... | grep A | grep -q B`).
# grep -q leaves at the first match, so the grep in front of it can get SIGPIPE (rc 141) when its output is larger than one pipe
# buffer, and under `set -o pipefail` the check then fails now and then, or a negated check passes for the wrong reason. Capture the
# middle result instead: `grep -q B <<<"$(printf ... | grep A)"`.
#
# A pipeline counts when its last stage has a q flag (-q, -vq, -qx, --quiet, --silent, before any --) and every stage between that and
# the first is a grep (grep, egrep, fgrep) or a head: `printf ... | grep A | grep -q B`, `git ... | grep A | grep -q B`,
# `printf ... | head -n 1 | grep -q B`. A grep that reads a here-string and feeds a quiet grep counts too
# (`grep A <<<"$x" | grep -q B`). A single-quoted word of a line is scanned on its own, so the body of a `check "label" '...'` call is
# covered. It is a line scan, not a shell parser, so these stay uncovered: a middle stage that is not grep or head (`sed`, `awk`,
# `sort`), a pipeline split over several lines, one inside a double-quoted string or a command substitution, and a pipeline in a
# trailing comment (reported, a false hit). Other quoting forms are not covered either (here-documents, $"...", a quote that spans
# lines). The run fails when it reads no test file. Read only.
#
#   scripts/test/pipe-lint.sh        # exit 0 when no such pipeline is left
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
command -v python3 >/dev/null 2>&1 || { echo "missing dependency: python3" >&2; exit 1; }
PYSRC="$(cat <<'PY'
import os, re, sys
d = sys.argv[1]
nfiles = 0
def pipelines(line):
    """The pipelines of one line: a list of stage lists. Split on | outside single and double quotes; && || ; start a new pipeline."""
    out, stages, cur, q, sq, ansi, i = [], [], [], False, False, False, 0
    while i < len(line):
        c = line[i]
        if c == '\\' and (not sq or ansi) and i + 1 < len(line):   # a backslash escapes, except inside plain '...' ($'...' keeps it)
            cur.append(line[i:i + 2]); i += 2; continue
        if c == '"' and not sq:
            q = not q
        elif c == "'" and not q:
            ansi = not sq and cur[-1:] == ['$']
            sq = not sq
        elif (q or sq) and c.isspace():
            c = '_'   # a quoted word stays one word for quiet()
        if not q and not sq and c == '|' and line[i:i + 2] != '||':
            stages.append(''.join(cur)); cur = []; i += 1; continue
        if not q and not sq and (line[i:i + 2] in ('&&', '||') or c == ';'):
            stages.append(''.join(cur)); out.append(stages); stages, cur = [], []
            i += 1 if c == ';' else 2; continue
        cur.append(c); i += 1
    stages.append(''.join(cur)); out.append(stages)
    return out
is_grep = re.compile(r"^\s*(?:grep|egrep|fgrep)\b")
def quiet(stage):
    """A grep stage with a q flag (-q, -vq, -qx ...) or --quiet/--silent before any --."""
    for w in stage.split()[1:]:
        if w == '--':
            return False
        if w in ('--quiet', '--silent'):
            return True
        if re.fullmatch(r"-[A-Za-z0-9]+", w):
            for c in w[1:]:   # a flag that takes an argument (-e -f -m -A -B -C -d -D) ends the cluster: the rest is its argument
                if c == 'q':
                    return True
                if c in 'efmABCdD':
                    break
    return False
starts = re.compile(r"(^|[\s'(!])(printf|echo)\s")
is_head = re.compile(r"^\s*head\b")
def named(st):
    """A racy pipeline: any first stage, then grep or head stages, then a quiet grep; or a grep on a here-string, then a quiet grep."""
    if len(st) < 2 or not (is_grep.match(st[-1]) and quiet(st[-1])):
        return False
    if not all(is_grep.match(x) or is_head.match(x) for x in st[1:-1]):
        return False
    if len(st) >= 3:
        return True
    return bool(is_grep.match(st[0])) and '<<<' in re.sub(r"'[^']*'|\"[^\"]*\"", '', st[0])
for f in sorted(os.listdir(d)):
    if not f.endswith('.sh') or f == 'pipe-lint.sh':
        continue
    nfiles += 1
    for n, line in enumerate(open(os.path.join(d, f), errors='replace'), 1):
        if line.lstrip().startswith('#'):
            continue
        text = line.rstrip('\n')
        # the line itself, and each single-quoted word of it on its own (a `check "label" 'printf ... | grep ... | grep -q ...'` body)
        if any(named(st) for t in [text] + re.findall(r"'([^']*)'", text) for st in pipelines(t)):
            print(f"{f}:{n}")
print(f'FILES={nfiles}')
PY
)"
# scan <dir>: prints "<file>:<line>" per hit, then "FILES=<n>"
scan() { python3 -I -c "$PYSRC" "$1"; }
PASS=0; FAIL=0
pass() { PASS=$((PASS + 1)); printf 'PASS %s\n' "$1"; }
fail() { FAIL=$((FAIL + 1)); printf 'FAIL %s\n' "$1"; }

# the real scan: every test file next to this one
# PIPE_LINT_DIR points the real scan at another directory (the self-test below uses it; it then skips the self-tests)
OUT="$(scan "${PIPE_LINT_DIR:-$HERE}")"; rc=$?
[ "$rc" -eq 0 ] || { echo "FAIL pipe-lint: the scan itself failed (rc=$rc)"; echo "pipe-lint: 0 passed, 1 failed"; exit 1; }
N="$(sed -n 's/^FILES=//p' <<<"$OUT")"; HITS="$(grep -v '^FILES=' <<<"$OUT")"
if [ "${N:-0}" -eq 0 ]; then fail "the scan read no test file in ${PIPE_LINT_DIR:-$HERE}"
elif [ -n "$HITS" ]; then fail "pipelines of the class (printf|echo|grep <<<) | grep|head | grep -q are left: $(tr '\n' ' ' <<<"$HITS")"
else pass "no (printf|echo|grep <<<) ... | grep|head ... | grep -q pipeline is left in $N test files"; fi

if [ -n "${PIPE_LINT_DIR:-}" ]; then printf 'pipe-lint: %d passed, %d failed\n' "$PASS" "$FAIL"; [ "$FAIL" = 0 ]; exit; fi

# the scan itself: what it must report and what it must leave alone (fixtures in a fresh temp dir, left for the OS reaper)
FX="$(mktemp -d "${TMPDIR:-/tmp}/cm-pipelint.XXXXXX")" || { echo "cannot create a temp dir" >&2; exit 1; }
EMPTY="$FX/empty"; mkdir -p "$EMPTY"
BAD="$FX/bad"; mkdir -p "$BAD"
cat > "$BAD/a.sh" <<'FIX'
printf '%s\n' "$X" | grep -q B
printf '%s\n' "$X" | grep A | grep -q B
printf '%s\n' "$X" | grep -E 'a|b' | grep -q B
printf '%s\n' "$X" | egrep A | grep -q B
printf '%s\n' "$X" | grep A | fgrep -q B
printf '%s\n' "$X" | grep A | grep -F -q B
printf '%s\n' "$X" | grep A | grep --quiet B
printf '%s\n' "$X" | grep A | grep -e B -q
grep -q B <<<"$(printf '%s\n' "$X" | grep A)"
printf '%s\n' "$X" | grep A | grep B
printf '%s\n' "$X" | grep A | grep -qm1 B
echo "don't" | grep 'A' | grep -q B
printf '%s\n' "$X" | grep A | grep -eq B
echo X | grep A | grep -E 'a|b -q foo'
echo X | grep A | grep -E 'a|b -- foo' -q
echo $'don\'t' | grep A | grep -q B
echo \$'abc\' | grep A | grep -q B
printf '%s\n' "$X" | head -n 1 | grep -q B
grep A <<<"$X" | grep -q B
grep A <<<"$X" | grep B
grep -q B <<<"$(printf x | head -n 1)"
echo X | head -n 1 | sed p | grep -q B
git status | grep A | grep -q B
grep A file | grep -q B
check "l" 'printf "%s\n" "$C" | grep A | grep -q B'
grep 'a <<< b' file | grep -q B
FIX
OUT="$(scan "$BAD")"
hits="$(grep -v '^FILES=' <<<"$OUT" | sed 's/^a.sh://' | tr '\n' ' ')"
[ "$hits" = "2 3 4 5 6 7 8 11 12 15 16 17 18 19 23 25 " ] && pass "reports the plain, single-quoted, egrep, fgrep, flag-split, --quiet, late -q, -qm1 and apostrophe-in-double-quotes, a head stage, any first stage, a grep on a here-string and a single-quoted check body, -q after a quoted pattern with a blank and $'..\'..' forms; not the converted lines, a sed stage, a grep of a file, a <<< inside quotes, a grep without q, -eq (q is a pattern there) or a -q inside a quoted pattern" || fail "scan of the fixture reported lines [$hits], wanted [2 3 4 5 6 7 8 11 12 15 16 17 ]"
[ "$(sed -n 's/^FILES=//p' <<<"$OUT")" = 1 ] && pass "counts the files it read" || fail "file count of the fixture"
[ "$(sed -n 's/^FILES=//p' <<<"$(scan "$EMPTY")")" = 0 ] && pass "a directory with no .sh file counts 0 files" || fail "empty directory count"
PIPE_LINT_DIR="$EMPTY" bash "$0" >/dev/null 2>&1; [ "$?" = 1 ] && pass "a run that read no file fails (exit 1), it does not pass" || fail "a run that read no file must exit 1"
PIPE_LINT_DIR="$BAD" bash "$0" >/dev/null 2>&1; [ "$?" = 1 ] && pass "a run that finds a pipeline fails (exit 1)" || fail "a run that finds a pipeline must exit 1"

printf 'pipe-lint: %d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" = 0 ]

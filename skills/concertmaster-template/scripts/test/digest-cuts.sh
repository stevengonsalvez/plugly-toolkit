#!/usr/bin/env bash
# cm-test: rm-cleanup (its EXIT trap rm -rf-s its own mktemp dir; CM_TEST_KEEP_TMP=1 keeps it)
# digest-cuts.sh (#444): every text the digest cuts is checked for a credential WHOLE, in the form the report prints it, before any cut: a token
# that starts inside the cut part never prints its first characters. Covers .task, .question, .blockedQuestion, .what, .meaning (ledger), .text (a
# lane comment), a run of tabs, a keyword and its value on two lines, a NUL, and a worker key. A row with a withheld text keeps its other fields.
# Controls: a long path, a 40-hex sha and a URL still print. The pass fails closed (a failing jq, an unwritable temp dir). gh and the fleet CLI are
# PATH stubs; CM_HOME, HOME and the ledger live in a mktemp dir. No credential-shaped string sits in this file: the token is built from pieces.
#
#   scripts/test/digest-cuts.sh     # exit 0 when every case passes
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
SCRIPT="$HERE/../digest.sh"
ROOT="$(mktemp -d "${TMPDIR:-/tmp}/cm-digest-gh.XXXXXX")" || { echo "cannot create a temp dir" >&2; exit 1; }
if [ -z "$ROOT" ] || [ ! -d "$ROOT" ]; then echo "temp dir missing" >&2; exit 1; fi
trap '[ "${CM_TEST_KEEP_TMP:-}" = 1 ] && echo "cm-test: CM_TEST_KEEP_TMP set, kept $ROOT" >&2 || rm -rf -- "${ROOT:?}"' EXIT
command -v jq >/dev/null 2>&1 || { echo "missing dependency: jq" >&2; exit 1; }
STUB="$ROOT/stub"
mkdir -p "$ROOT/bin" "$ROOT/home" "$ROOT/cm" "$STUB"
unset CM_NOW CM_LEDGER CM_LEDGER_BAK CM_ORG CM_REPO CM_PROJECT CM_DIGEST_GH_TIMEOUT CM_TZ CM_TZ_LABEL
export HOME="$ROOT/home" CM_HOME="$ROOT/cm" STUB_DIR="$STUB" PATH="$ROOT/bin:$PATH"
cp "$HERE/fixtures/config.test.yaml" "$ROOT/config.yaml"
export CM_CONFIG="$ROOT/config.yaml"
# The fixture declares no github.only_repos: only a test run (CM_TEST=1) may match repos without one.
export CM_TEST=1
L="$ROOT/cm/ledger.json"

# gh stub: `gh pr list -R <repo> --state merged|open ...` answers from $STUB/<state>.json; `gh run list`
# answers from $STUB/runs.json; `gh run view <id>` answers from $STUB/run-<id>.json. Each exits with
# $STUB/<key>.rc (default 0); $STUB/<key>.sleep makes it hang first.
cat > "$ROOT/bin/gh" <<'S'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$STUB_DIR/gh.args"
state=""
if [ "${1:-}" = run ]; then
  case "${2:-}" in list) state=runs ;; view) state="run-${3:-}" ;; esac
else
  while [ $# -gt 0 ]; do case "$1" in --state) state="$2"; shift 2 ;; *) shift ;; esac; done
fi
[ -f "$STUB_DIR/$state.sleep" ] && exec sleep "$(cat "$STUB_DIR/$state.sleep")"
[ -f "$STUB_DIR/$state.json" ] && cat "$STUB_DIR/$state.json"
rc=0; [ -f "$STUB_DIR/$state.rc" ] && rc="$(cat "$STUB_DIR/$state.rc")"
[ "$rc" != 0 ] && echo "gh: HTTP 401 stub" >&2
exit "$rc"
S
# Fleet CLI stub: the lanes read finds no CLI answer (host list fails), so these cases never touch a real plugly.
# scripts/test/digest-progress.sh covers the lanes themselves.
cat > "$ROOT/bin/plugly" <<'S'
#!/bin/sh
case "$1 $2" in
  "host list") printf '{"ok":true,"result":{"hosts":[{"kind":"local","name":"this machine"}]}}' ;;
  "worktree list") printf '{"ok":true,"result":{"worktrees":[{"path":"/w/acme/lane-tok","displayName":"lane-tok","comment":"cm:blocked %s"}]}}' "$STUB_LANE_TEXT" ;;
  *) echo "fleet cli stub: not available" >&2; exit 1 ;;
esac
S
chmod +x "$ROOT/bin/gh" "$ROOT/bin/plugly"
export PLUGLY_CLI_COMMAND="$ROOT/bin/plugly"

PASS=0; FAIL=0
check() { # check <label> <got> <want>
  if [ "$2" = "$3" ]; then PASS=$((PASS + 1)); printf 'PASS %s\n' "$1"
  else FAIL=$((FAIL + 1)); printf 'FAIL %s: got "%s" want "%s"\n' "$1" "$2" "$3"; fi
}
has() { # has <label> <text> <fixed string that must be in it>
  case "$2" in *"$3"*) PASS=$((PASS + 1)); printf 'PASS %s\n' "$1" ;; *) FAIL=$((FAIL + 1)); printf 'FAIL %s: "%s" not in:\n%s\n' "$1" "$3" "$2" ;; esac
}
lacks() { # lacks <label> <text> <fixed string that must NOT be in it>
  case "$2" in *"$3"*) FAIL=$((FAIL + 1)); printf 'FAIL %s: "%s" found in:\n%s\n' "$1" "$3" "$2" ;; *) PASS=$((PASS + 1)); printf 'PASS %s\n' "$1" ;; esac
}
reset() { rm -rf -- "${STUB:?}"/*; }
# ago <hours>: an ISO UTC time that many hours ago.
ago() { jq -nr --argjson h "$1" 'now - $h * 3600 | floor | todate'; }
# ledger [lastSentAt]: the emptied ledger of the 25 Oct wipe (no PRs, no workers), optionally with lastSentAt.
ledger() { jq -n --arg ls "${1:-}" '{schema: "concertmaster.ledger/v1", workers: {}, prs: {}}
  | if $ls != "" then .digests = {lastSentAt: $ls} else . end' > "$L"; }
# pr <number> <title> <hours ago> [login]
pr() { jq -nc --argjson n "$1" --arg t "$2" --arg at "$(ago "$3")" --arg login "${4:-alice}" \
  '{number: $n, title: $t, mergedAt: $at, author: {login: $login}, url: "https://github.com/AcmeOrg/acme-app/pull/\($n)"}'; }

run() { "$SCRIPT" "$@" 2>"$ROOT/err"; }
# the token is built from pieces so that no credential-shaped string sits in this file
TOK="Zq7Kd2Wm9X""bR4tYn6HpL""3sVcA8eJf5""GuQ1oTx0Ni"
PW="hunter2""xyz99"
KW="pass""word:"   # the keyword is built at run time so no label-and-value literal sits in the file for a secret scanner to flag
WH='[withheld: looks like a credential]'
fill() { printf 'abc %.0s' $(seq 1 $(( $1 / 4 ))); }   # words of 4 characters, N or so in all, so the token starts (after a space) inside the cut part
rc_is() { check "$1" "$([ "$2" = "$3" ] && echo yes || echo no)" "yes"; }
reset; ledger
printf '[]' > "$STUB/merged.json"; printf '[]' > "$STUB/open.json"
# a ledger where ONE field holds the value V (the others are plain), so a leak names its field
valledger() { # valledger <field> <value>
  jq -n --arg v0 "$2" --arg f "$1" --arg at "$(ago 1)" '($v0 | gsub("@@NL@@"; "\n") | gsub("@@NUL@@"; "\u0000")) as $v | {schema: "concertmaster.ledger/v1", prs: {},
    workers: {"w1": {state: "blocked-on-owner", lane: "L1",
        task: (if $f == "task" then $v else "MARKtask" end),
        blockedQuestion: (if $f == "blockedQuestion" then $v else "MARKblocked" end)}},
    asks: [{state: "decided", decidedBy: "verdict-agent", decidedAt: $at, issue: 77, question: (if $f == "question" then $v else "MARKquestion" end), verdictRef: "https://example.test/v"}],
    priorities: [{id: "p1", rank: 1, state: "open", owner: "o", what: (if $f == "what" then $v else "MARKwhat" end)}],
    health: {checkedAt: $at, summary: {}, attention: [{name: "n1", host: "h1", word: "w1", meaning: (if $f == "meaning" then $v else "MARKmeaning" end)}]}}' > "$L"
}
remnant() { case "$1" in task|blockedQuestion) echo "L1 " ;; question) echo "#77" ;; what) echo "[p1, owner o]" ;; meaning) echo "n1 on h1: w1" ;; text) echo "lane-tok on local" ;; esac; }
# leak_case <label> <field> <value>: the digest exits 0, prints the withheld text, and nothing of the value's start
leak_case() {
  if [ "$2" = text ]; then valledger none x; export STUB_LANE_TEXT="$3"; else valledger "$2" "$3"; export STUB_LANE_TEXT="MARKtext"; fi
  OUT="$(run --full)"; RC=$?
  rc_is "$1: the digest exits 0" "$RC" 0
  has "$1: the withheld text is printed" "$OUT" "$WH"
  has "$1: the rest of the row still prints (the replaced text is safe, the row is not dropped)" "$OUT" "$(remnant "$2")"
  lacks "$1: none of the value's start is printed" "$OUT" "$4"
}
valledger none x; export STUB_LANE_TEXT="MARKtext"
CTRL="$(run --full)"
for m in MARKtask MARKblocked MARKquestion MARKwhat MARKmeaning MARKtext; do has "control: the plain $m prints in --full (so a leak would show)" "$CTRL" "$m"; done
# 1. a token that starts inside the cut part, in each of the six fields
for f in task blockedQuestion question what meaning text; do
  case "$f" in task) n=54 ;; meaning) n=80 ;; text) n=110 ;; what) n=110 ;; *) n=130 ;; esac
  leak_case ".$f token past the cut" "$f" "$(fill $n)$TOK" "Zq7Kd"
done
# 2. the lane text is cut after the check, not before: a long run of tabs folds to one space, so the start of a token past the first cut was printed
leak_case ".text with a run of tabs before the token" text "x$(printf '\\t%.0s' $(seq 1 595))$TOK" "Zq7Kd"
# 3. the check reads the text the report prints: a keyword on one line and the value on the next. The filler puts the cut right after
# the keyword, a colon and the value's first six letters, which the final line check does not flag alone, so a check that reads the raw lines leaks it.
for n in 136 140 144 148 152; do
  leak_case ".blockedQuestion keyword and value on two lines (filler $n)" blockedQuestion "$(fill $n)${KW}@@NL@@$PW" "hunter"
done
for n in 36 40 44 48 52; do leak_case ".task keyword and value on two lines (filler $n)" task "$(fill $n)${KW}@@NL@@$PW" "hunter"; done
# 4. a NUL in the text: the check fires and the replacement has to as well
for n in 36 40 44 48 52; do leak_case ".task keyword, a NUL, the value (filler $n)" task "$(fill $n)${KW}@@NUL@@$PW" "hunter"; done
# 4b. a worker or a lane row named like a key the pass skips is still checked
for wk in status files tag path; do
  jq -n --arg k "$wk" --arg t "$(fill 50)$KW $PW" '{schema: "concertmaster.ledger/v1", prs: {}, workers: {($k): {state: "blocked-on-owner", lane: "L1", task: $t, blockedQuestion: $t}}}' > "$L"
  OUT="$(run --full)"; RC=$?
  check "a worker named '$wk': the digest is built and none of the value is printed" "$RC:$(printf '%s' "$OUT" | grep -c hunter)" "0:0"
  check "a worker named '$wk': its text is withheld" "$(printf '%s' "$OUT" | grep -q 'L1 \[withheld' && echo yes)" "yes"
done

# 4c. whose ask it is comes from the text as written, not from the words that replace it
LONGID="Zq7Kd2Wm9X""bR4tYn6HpL""3sVcA8eJf5""GuQ1oTx0Ni"
askcase() { # askcase <question>: how many lines of Blocked on you and Needs show the one open code ask
  jq -n --arg q "$1" --arg at "$(jq -nr 'now - 3600 | floor | todate')" '{schema: "concertmaster.ledger/v1", prs: {}, workers: {}, asks: [{id: "a1", kind: "code", state: "open", lane: "dev-sweeper", issue: 900, question: $q, files: ["src/components/Card.tsx"], askedAt: $at}]}' > "$L"
  OUT="$(run --full)" || { echo "no digest"; return; }
  printf '%s\n' "$OUT" | sed -n '/^Blocked on you/,/^$/p;/^Needs /,/^$/p' | grep -cE 'split the card|withheld'
}
check "control: a code ask the lane may decide is not the owner's" "$(askcase "split the card list")" "0"
check "the same ask with a long mixed id in its text is still not the owner's" "$(askcase "split the card list $LONGID")" "0"
check "an ask about a migration with a long mixed id in its text is the owner's, in both places" "$(askcase "split the card migration $LONGID")" "2"
check "its text is withheld" "$(run --full | grep -c "$LONGID")" "0"

# 4d. the same with the lane of the worker, and a ledger that holds the name of the carried field itself
wkcase() { # wkcase <lane of the worker> <askRaw as JSON>
  jq -n --arg lane "$1" --argjson raw "$2" --arg at "$(jq -nr 'now - 3600 | floor | todate')" '{schema: "concertmaster.ledger/v1", prs: {}, workers: {w1: {state: "running", lane: $lane, task: "t"}}, asks: [{id: "a1", kind: "code", state: "open", worker: "w1", issue: 900, question: "split the card list", files: ["src/components/Card.tsx"], askedAt: $at} + (if $raw == null then {} else {askRaw: $raw} end)]}' > "$L"
  OUT="$(run --full)" || { echo "no digest"; return; }
  printf '%s\n' "$OUT" | sed -n '/^Blocked on you/,/^$/p;/^Needs /,/^$/p' | grep -c 'split the card'
}
check "control: an ask of a worker of an ops lane is the owner's" "$(wkcase "ops-sweeper" null)" "2"
check "the same with a long mixed id in the lane" "$(wkcase "ops-sweeper $LONGID" null)" "2"
check "control: an ask of a dev worker is not the owner's" "$(wkcase "dev-sweeper" null)" "0"
check "an askRaw that stands in the ledger decides nothing" "$(wkcase "dev-sweeper" '{"question":"run the migration"}')" "0"
check "an askRaw that is a text does not stop the digest" "$(wkcase "ops-sweeper" '"x"')" "2"
# 4e. a large comment of text and control characters in turn is cleaned in linear time
BIGC="$(jq -nr '[range(40000) | "a\\t"] | join("")')"; L0="$(date +%s)"
printf '{"schema":"concertmaster.ledger/v1","prs":{},"workers":{}}' > "$L"; OUT="$(STUB_LANE_TEXT="$BIGC" run --full)"; RC=$?
check "an 80000 character comment of letters and tabs: built within 8 s" "$RC:$([ $(( $(date +%s) - L0 )) -le 8 ] && echo yes || echo no)" "0:yes"
has "the same comment of letters and tabs is in the report" "$OUT" "a a a a a a"

# 4f. the cheap gate is linear too: letters and dots in turn, as in a URL scheme that never ends; and a URL with a login in it is still caught
DOTS="$(jq -nr '[range(20000) | "a."] | join("")')"; L0="$(date +%s)"
printf '{"schema":"concertmaster.ledger/v1","prs":{},"workers":{}}' > "$L"; OUT="$(STUB_LANE_TEXT="$DOTS" run --full)"; RC=$?
check "a 40000 character comment of letters and dots: built within 5 s" "$RC:$([ $(( $(date +%s) - L0 )) -le 5 ] && echo yes || echo no)" "0:yes"
has "the same comment of letters and dots is in the report" "$OUT" "a.a.a.a.a.a."
leak_case ".task with a login in a URL (scheme://name:value@host)" task "$(fill 40)db://bob:""$PW""@h.example" "hunter"
# 4g. a name that stands in the ledger as if this pass had made it decides nothing: the text says who is waited on
for pair in "asks question" "workers blockedQuestion"; do
  set -- $pair
  jq -n --arg at "$(jq -nr 'now - 3600 | floor | todate')" --arg w "$1" --arg k "$2" --arg n "Reviewer" '{schema: "concertmaster.ledger/v1", prs: {}, workers: {}} + (if $w == "asks" then {asks: [{id: "a1", kind: "secrets", state: "open", question: "who decides this", askedAt: $at} + {($k + "Who"): $n}]} else {workers: {w1: {state: "blocked-on-owner", lane: "L1", task: "t", blockedQuestion: "who decides this", ($k + "Who"): $n}}} end)' > "$L"
  OUT="$(run --full)"
  check "a ${2}Who that stands in the ledger is not read" "$(printf '%s\n' "$OUT" | sed -n "/^Waiting on Reviewer/,/^\$/p" | grep -c 'who decides')" "0"
done

# 4h. a withheld worker id never takes the place of another worker, and keeps the white space the report complains about
jq -n --arg id "$LONGID" --arg wh "$WH #1" '{schema: "concertmaster.ledger/v1", prs: {}, workers: {($id): {state: "blocked-on-owner", lane: "L1", blockedQuestion: "first row"}, ($wh): {state: "blocked-on-owner", lane: "L1", blockedQuestion: "second row"}}}' > "$L"
OUT="$(run --full)"
check "a worker whose id reads like the replacement: both rows are in the report" "$(printf '%s' "$OUT" | grep -q 'first row' && printf '%s' "$OUT" | grep -q 'second row' && echo yes)" "yes"
padded() { jq -n --arg id "$1" '{schema: "concertmaster.ledger/v1", prs: {}, workers: {($id): {state: "running", lane: "L1", task: "t"}}}' > "$L"; run --full | grep -c 'unreadable (ledger .workers'; }
check "control: a worker id with a space at its end is named as unreadable" "$([ "$(padded "w1 ")" -gt 0 ] && echo yes)" "yes"
check "a withheld worker id with a space at its end is named as unreadable too" "$([ "$(padded "$LONGID ")" -gt 0 ] && echo yes)" "yes"

# 5. controls: a long path, a 40-hex sha and a URL in the same fields still print
jq -n --arg at "$(ago 1)" '{schema: "concertmaster.ledger/v1", prs: {},
  workers: {"w2": {state: "blocked-on-owner", lane: "L2", task: "/srv/data/releases/current/shared/config", blockedQuestion: "0123456789abcdef0123456789abcdef01234567 https://example.test/some/long/path/name"}}}' > "$L"
export STUB_LANE_TEXT="MARKtext"
OUT="$(run --full)"
has "a long path in a .task still prints" "$OUT" "/srv/data/releases/current/shared/config"
has "a 40-hex sha in a .blockedQuestion still prints" "$OUT" "0123456789abcdef0123456789abcdef01234567"
has "a URL in a .blockedQuestion still prints" "$OUT" "https://example.test/some/long/path/name"
# 6. a worker key is shown when .task is missing: it is checked like the text
jq -n --arg k "$(fill 54)$TOK" '{schema: "concertmaster.ledger/v1", prs: {}, workers: {($k): {state: "blocked-on-owner", lane: "L3", blockedQuestion: "need a call"}}}' > "$L"
OUT="$(run --full)"; RC=$?
rc_is "a worker key that looks like a credential: exit 0" "$RC" 0
lacks "a worker key that looks like a credential: none of its start is printed" "$OUT" "Zq7Kd"
has "a worker key that looks like a credential: the row is still there" "$OUT" "need a call"
# 7. a row with a withheld text keeps the rest of the row (the lane, the id)
valledger task "$(fill 54)$TOK"; export STUB_LANE_TEXT="MARKtext"
OUT="$(run --full)"
has "the row with a withheld text keeps its lane" "$OUT" "L1 "
has "the row with a withheld text keeps the other fields" "$OUT" "MARKblocked"
# 8. the pass fails closed: a jq that fails on the pass, and a temp dir that cannot be written
valledger task "$(fill 54)$TOK"
REALJQ="$(command -v jq)"; mkdir -p "$ROOT/jqstub"
cat > "$ROOT/jqstub/jq" <<STUB
#!/bin/sh
case "\$*" in *"keys_unsorted"*) exit 5 ;; esac
exec "$REALJQ" "\$@"
STUB
chmod +x "$ROOT/jqstub/jq"
OUT="$(PATH="$ROOT/jqstub:$PATH" run --full)"; RC=$?
check "the listing jq fails: the digest exits non-zero" "$([ "$RC" != 0 ] && echo yes || echo no)" "yes"
lacks "the listing jq fails: no token in what was printed" "$OUT" "Zq7Kd"
mkdir -p "$ROOT/tmpd"
cat > "$ROOT/jqstub/jq" <<STUB
#!/bin/sh
"$REALJQ" "\$@"; rc=\$?
case "\$*" in *"keys_unsorted"*) chmod a-w "$ROOT"/tmpd/cm-digest.* 2>/dev/null ;; esac
exit \$rc
STUB
OUT="$(TMPDIR="$ROOT/tmpd" PATH="$ROOT/jqstub:$PATH" run --full)"; RC=$?
check "the temp dir cannot be written after the listing: the digest exits non-zero" "$([ "$RC" != 0 ] && echo yes || echo no)" "yes"
lacks "the temp dir cannot be written: no token in what was printed" "$OUT" "Zq7Kd"
chmod -R u+w "$ROOT/tmpd" 2>/dev/null

# 9. round 2, point 2: a withheld text keeps the person it names. Two configured names (Owner, Reviewer): the second one is named in the text.
waiting_reviewer() { sed -n '/^Waiting on Reviewer/,/^$/p' <<<"$1"; }
waiting_owner() { sed -n '/^Waiting on Owner/,/^$/p' <<<"$1"; }
attr_case() { # attr_case <label>: $OUT is the digest; the withheld row sits under Reviewer, not under Owner
  has "$1: the withheld row is under the person the text names" "$(waiting_reviewer "$OUT")" "$WH"
  lacks "$1: and not under the other person" "$(waiting_owner "$OUT")" "$WH"
  lacks "$1: none of the text is printed" "$OUT" "Zq7Kd"
}
jq -n --arg t "Reviewer please decide: $(fill 60)$TOK" --arg at "$(ago 1)" '{schema: "concertmaster.ledger/v1", prs: {}, workers: {},
  asks: [{state: "open", id: "a1", issue: 5, question: $t, askedAt: $at}]}' > "$L"
export STUB_LANE_TEXT="MARKtext"; OUT="$(run --full)"; attr_case "an open ask question naming the second person"
jq -n --arg t "Reviewer please decide: $(fill 60)$TOK" '{schema: "concertmaster.ledger/v1", prs: {},
  workers: {"w1": {state: "blocked-on-owner", lane: "L1", task: "t", blockedQuestion: $t}}}' > "$L"
OUT="$(run --full)"; attr_case "a blocked question naming the second person"
jq -n '{schema: "concertmaster.ledger/v1", prs: {}, workers: {}}' > "$L"
export STUB_LANE_TEXT="Reviewer please decide: $(fill 60)$TOK"; OUT="$(run --full)"; attr_case "a lane comment naming the second person"
export STUB_LANE_TEXT="MARKtext"

# 10. round 2, point 3: the ledger snapshot. A cp stub makes the snapshot (ledger.snap.json) not JSON, or not readable.
mkdir -p "$ROOT/cpstub"; REALCP="$(command -v cp)"
cat > "$ROOT/cpstub/cp" <<STUB
#!/bin/sh
"$REALCP" "\$@" || exit \$?
for last; do :; done
case "\$last" in *ledger.snap.json)
  case "\${STUB_CP:-}" in garbage) printf '{"oops' > "\$last" ;; unreadable) chmod 000 "\$last" ;; esac ;;
esac
STUB
chmod +x "$ROOT/cpstub/cp"
jq -n --arg t "$(fill 60)$TOK" '{schema: "concertmaster.ledger/v1", prs: {}, workers: {"w1": {state: "blocked-on-owner", lane: "L1", task: "t", blockedQuestion: $t}}}' > "$L"
OUT="$(STUB_CP=garbage PATH="$ROOT/cpstub:$PATH" run --full)"; RC=$?
check "a snapshot that is not JSON: no digest (exit non-zero)" "$([ "$RC" != 0 ] && echo yes || echo no)" "yes"
lacks "a snapshot that is not JSON: nothing of the text is printed" "$OUT" "Zq7Kd"
has "a snapshot that is not JSON: the report names a ledger it cannot read, not a failed check" "$(cat "$ROOT/err")" "has a shape this report cannot read"
OUT="$(STUB_CP=unreadable PATH="$ROOT/cpstub:$PATH" run --full)"; RC=$?
check "a snapshot that cannot be read: no digest (exit non-zero)" "$([ "$RC" != 0 ] && echo yes || echo no)" "yes"
lacks "a snapshot that cannot be read: nothing of the text is printed" "$OUT" "Zq7Kd"
has "a snapshot that cannot be read: the pass says so" "$(cat "$ROOT/err")" "snapshot cannot be read"
chmod -R u+rw "$ROOT" 2>/dev/null

# 11. round 3, point 1: the JSON check of the snapshot fails for a reason other than bad JSON (a jq stub fails its `empty` once, on the ledger
# that holds the token): the report must never read the unchecked snapshot
mkdir -p "$ROOT/jqstub"; REALJQ="$(command -v jq)"
cat > "$ROOT/jqstub/jq" <<STUB
#!/bin/sh
if [ "\$1" = empty ]; then
  in="\$(cat)"
  case "\$in" in *hunter2xyz99*) if [ ! -e "$ROOT/jqstub/failed-once" ]; then : > "$ROOT/jqstub/failed-once"; exit 3; fi ;; esac
  printf '%s' "\$in" | "$REALJQ" "\$@"; exit \$?
fi
exec "$REALJQ" "\$@"
STUB
chmod +x "$ROOT/jqstub/jq"; rm -f "$ROOT/jqstub/failed-once"
jq -n --arg t "$(fill 144)${KW}@@NL@@$PW" '($t | gsub("@@NL@@"; "\n")) as $v | {schema: "concertmaster.ledger/v1", prs: {}, workers: {"w1": {state: "blocked-on-owner", lane: "L1", task: "t", blockedQuestion: $v}}}' > "$L"
OUT="$(PATH="$ROOT/jqstub:$PATH" run --full)"; RC=$?
check "the JSON check fails once on a valid ledger: the stub did fail" "$([ -e "$ROOT/jqstub/failed-once" ] && echo yes || echo no)" "yes"
check "the JSON check fails once on a valid ledger: no digest (exit non-zero)" "$([ "$RC" != 0 ] && echo yes || echo no)" "yes"
lacks "the JSON check fails once on a valid ledger: none of the text is printed" "$OUT" "hunter"
lacks "the JSON check fails once on a valid ledger: none of the text is on stderr" "$(cat "$ROOT/err")" "hunter"
chmod -R u+rw "$ROOT" 2>/dev/null

# 12. a ledger that can be read and not written (mode 0444): the snapshot is this run's own file, so the digest is built
chmod 0444 "$L"; OUT="$(run --full)"; RC=$?; chmod 0644 "$L"
check "a read-only ledger: the digest is built" "$RC" "0"
lacks "a read-only ledger: its texts are still checked" "$OUT" "hunter"

printf '\n%s passed, %s failed\n' "$PASS" "$FAIL"
[ "$FAIL" = 0 ]

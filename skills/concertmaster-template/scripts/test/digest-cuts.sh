#!/usr/bin/env bash
# cm-test: rm-cleanup (its EXIT trap rm -rf-s its own mktemp dir; CM_TEST_KEEP_TMP=1 keeps it)
# digest-cuts.sh (#444): every free text the digest cuts is checked for a credential WHOLE first: a token that starts inside the cut part
# never prints its first characters. Covers .task, .question, .blockedQuestion, .what, .meaning (ledger) and .text (a lane comment). Controls: a long path,
# a 40-hex sha and a URL still print. gh and the fleet CLI are PATH stubs; CM_HOME, HOME and the ledger live in a mktemp dir.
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
TOK="Zq7Kd2Wm9XbR4tYn6HpL3sVcA8eJf5GuQ1oTx0Ni"
fill() { printf 'abc %.0s' $(seq 1 $(( $1 / 4 ))); }   # words of 4 characters, N or so in all, so the token starts (after a space) inside the cut part
reset; ledger
printf '[]' > "$STUB/merged.json"; printf '[]' > "$STUB/open.json"
# a ledger where ONE field holds the token (the others are plain), so a leak names its field
tokledger() { # tokledger <field>
  jq -n --arg tok "$TOK" --arg f "$1" --arg fl "$(fill 54)" --arg f130 "$(fill 130)" --arg at "$(ago 1)" '{schema: "concertmaster.ledger/v1", prs: {},
    workers: {"w1": {state: "blocked-on-owner", lane: "L1",
        task: (if $f == "task" then $fl + $tok else "MARKtask" end),
        blockedQuestion: (if $f == "blockedQuestion" then $f130 + $tok else "MARKblocked" end)}},
    asks: [{state: "decided", decidedBy: "verdict-agent", decidedAt: $at, issue: 77, question: (if $f == "question" then $fl + $tok else "MARKquestion" end), verdictRef: "https://example.test/v"}],
    priorities: [{id: "p1", rank: 1, state: "open", owner: "o", what: (if $f == "what" then $fl + $fl + $tok else "MARKwhat" end)}],
    health: {checkedAt: $at, summary: {}, attention: [{name: "n1", host: "h1", word: "w1", meaning: (if $f == "meaning" then $fl + $tok else "MARKmeaning" end)}]}}' > "$L"
}
tokledger none; export STUB_LANE_TEXT="MARKtext"
CTRL="$(run --full)"
for m in MARKtask MARKblocked MARKquestion MARKwhat MARKmeaning MARKtext; do has "control: the plain $m prints in --full (so a leak would show)" "$CTRL" "$m"; done
for f in task blockedQuestion question what meaning text; do
  if [ "$f" = text ]; then tokledger none; export STUB_LANE_TEXT="$(fill 148)$TOK"; else tokledger "$f"; export STUB_LANE_TEXT="plain lane text"; fi
  lacks ".$f: a token that starts inside the cut part prints none of it" "$(run --full)" "Zq7Kd"
done
# controls: a long path, a 40-hex sha and a URL in the same fields still print
jq -n --arg at "$(ago 1)" '{schema: "concertmaster.ledger/v1", prs: {},
  workers: {"w2": {state: "blocked-on-owner", lane: "L2", task: "/srv/data/releases/current/shared/config", blockedQuestion: "0123456789abcdef0123456789abcdef01234567 https://example.test/some/long/path/name"}}}' > "$L"
export STUB_LANE_TEXT="plain lane text"
OUT="$(run --full)"
has "a long path in a .task still prints" "$OUT" "/srv/data/releases/current/shared/config"
has "a 40-hex sha in a .blockedQuestion still prints" "$OUT" "0123456789abcdef0123456789abcdef01234567"
has "a URL in a .blockedQuestion still prints" "$OUT" "https://example.test/some/long/path/name"

printf '\n%s passed, %s failed\n' "$PASS" "$FAIL"
[ "$FAIL" = 0 ]

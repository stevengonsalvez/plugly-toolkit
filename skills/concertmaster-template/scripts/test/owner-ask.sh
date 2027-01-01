#!/usr/bin/env bash
# cm-test: rm-cleanup (its EXIT trap rm -rf-s its own mktemp dir; CM_TEST_KEEP_TMP=1 keeps it)
# shellcheck disable=SC2016  # check bodies are single-quoted on purpose (eval-ed later) and read variables set outside them
# owner-ask.sh (test): an ask is recorded, the configured pager is run with the question and the default as whole arguments
# (no shell), and a paged line is written; an ask past its deadline is listed as "apply default" only when it was paged;
# a failed pager or no pager records "unpaged" with the first 200 bytes of its stderr and the tick prints NOT PAGED, never
# "apply default"; a pager command with a shell operator is refused and records nothing; a closed ask is gone; a close answer
# is screened like the question. Touches nothing outside a mktemp dir.
#
#   scripts/test/owner-ask.sh       # exit 0 when every case passes
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
SCRIPTS="$(cd "$HERE/.." && pwd)"
unset CM_ORG CM_REPO CM_PROJECT CM_OWNER_NAME CM_OWNER_ID CM_TZ CM_TZ_LABEL CM_EXCLUDE_REPOS CM_ONLY_REPOS CM_PATH_MATCH CM_SELF_WORKTREE CM_LEDGER CM_OWNER_PAGE_COMMAND CM_OWNER_PAGE_TO CM_OWNER_PAGE_ALLOW
ROOT="$(mktemp -d "${TMPDIR:-/tmp}/cm-owner-ask.XXXXXX")" || { echo "cannot create a temp dir" >&2; exit 1; }
[ -n "$ROOT" ] && [ -d "$ROOT" ] || { echo "temp dir missing" >&2; exit 1; }
trap '[ "${CM_TEST_KEEP_TMP:-}" = 1 ] && echo "cm-test: CM_TEST_KEEP_TMP set, kept $ROOT" >&2 || rm -rf -- "${ROOT:?}"' EXIT
command -v jq >/dev/null 2>&1 || { echo "missing dependency: jq" >&2; exit 1; }
command -v yq >/dev/null 2>&1 || { echo "missing dependency: yq" >&2; exit 1; }
export HOME="$ROOT/home" CM_HOME="$ROOT/cm"
mkdir -p "$HOME" "$CM_HOME" "$ROOT/bin"
PAGED="$ROOT/paged.txt"
cat > "$ROOT/bin/pager" <<STUB
#!/usr/bin/env bash
if [ -n "\${STUB_PAGER_FAIL:-}" ]; then printf 'pager says no: %s\n' "\$(printf 'x%.0s' \$(seq 1 300))" >&2; exit 7; fi
printf '%s|%s|%s\n' "\$#" "\$1" "\$2" >> "$PAGED"
STUB
chmod +x "$ROOT/bin/pager"
CFG="$ROOT/config.yaml"
{ cat "$HERE/fixtures/config.test.yaml"
  printf 'owner:\n  page_to: owner-handle\n  page_command: "%s/bin/pager {to} {text}"\n  page_allow:\n    - "%s/bin/pager"\n' "$ROOT" "$ROOT"; } > "$CFG"
export CM_CONFIG="$CFG"

PASS=0; FAIL=0
ok() { PASS=$((PASS + 1)); printf 'PASS %s\n' "$1"; }
bad() { FAIL=$((FAIL + 1)); printf 'FAIL %s\n' "$1"; }
check() { if (eval "$2"); then ok "$1"; else bad "$1"; fi; }
A="$SCRIPTS/owner-ask.sh"
F="$CM_HOME/asks.jsonl"
T0=1800000000

echo "--- add, paged"
OUT="$(CM_NOW=$T0 "$A" add "Ship the config change to staging?" --default "hold, do not ship" --deadline 30 2>&1)"; RC=$?
check "add exits 0" '[ "$RC" = 0 ]'
check "the ask then a paged line are in asks.jsonl, the due time 30 minutes on" '[ "$(wc -l < "$F" | tr -d " ")" = 2 ] && [ "$(jq -r "select(.ev == \"ask\") | (.due | tostring) + \" \" + .default" "$F")" = "1800001800 hold, do not ship" ] && [ "$(sed -n 2p "$F" | jq -r .ev)" = paged ]'
check "the pager ran once with TWO arguments: the handle and the whole text" '[ "$(wc -l < "$PAGED" | tr -d " ")" = 1 ] && grep -q "^2|owner-handle|\[ask-.*\] Ship the config change to staging? Default if no answer in 30 min: hold, do not ship$" "$PAGED"'
ID="$(jq -r 'select(.ev == "ask") | .id' "$F")"

echo "--- overdue (paged)"
check "not yet due: overdue prints nothing" '[ -z "$(CM_NOW=$((T0 + 1799)) "$A" overdue)" ]'
check "past the deadline and paged: apply default with the default and the question" '[ "$(CM_NOW=$((T0 + 1800 + 120)) "$A" overdue)" = "apply default: $ID: hold, do not ship (asked: Ship the config change to staging?; 2 min overdue)" ]'
check "list shows the open ask as due" 'CM_NOW=$T0 "$A" list | grep -q "^$ID	due in 30 min	"'

echo "--- close"
"$A" close "$ID" "yes, ship" >/dev/null
check "a closed ask is no longer overdue or listed" '[ -z "$(CM_NOW=$((T0 + 9999)) "$A" overdue)" ] && [ -z "$("$A" list)" ]'
check "close of an unknown id exits 2" '"$A" close ask-nope >/dev/null 2>&1; [ "$?" = 2 ]'
check "close is a line in the file, nothing rewritten" '[ "$(wc -l < "$F" | tr -d " ")" = 3 ] && [ "$(sed -n 3p "$F" | jq -r .answer)" = "yes, ship" ]'
TOK="ghp_$(printf 'a%.0s' $(seq 1 36))"   # built at run time: no token-shaped literal in the file
CM_NOW=$T0 "$A" add "second" --default "d" --deadline 5 >/dev/null 2>&1; ID2="$(jq -r 'select(.ev == "ask") | .id' "$F" | tail -n 1)"
"$A" close "$ID2" "the key is $TOK" >/dev/null 2>&1; A1=$?
"$A" close "$ID2" "$(printf 'x%.0s' $(seq 1 501))" >/dev/null 2>&1; A2=$?
check "a credential-shaped or over-long close answer is refused (exit 3) and the ask stays open" '[ "$A1" = 3 ] && [ "$A2" = 3 ] && "$A" list | grep -q "^$ID2"'
"$A" close "$ID2" "fine" >/dev/null

echo "--- the text never runs, and is one argument"
: > "$PAGED"
CM_NOW=$T0 "$A" add 'quoted "$(touch '"$ROOT"'/pwned)" `id` ; done?' --default 'wait' --deadline 5 >/dev/null 2>&1
check "command substitution in the question reaches the pager as text and never runs" '[ ! -e "$ROOT/pwned" ] && grep -qF "touch" "$PAGED" && grep -q "^2|" "$PAGED"'

echo "--- a failed page is NOT PAGED, never apply default"
N0="$(wc -l < "$F" | tr -d ' ')"
OUT="$(STUB_PAGER_FAIL=1 CM_NOW=$T0 "$A" add "third ask" --default "skip it" --deadline 10 2>&1)"; RC=$?
ID3="$(jq -r 'select(.ev == "ask") | .id' "$F" | tail -n 1)"
check "a failing pager: exit 1, the message says NOT paged, the ask and an unpaged line are recorded, no paged line" '[ "$RC" = 1 ] && grep -q "NOT paged" <<<"$OUT" && [ "$(wc -l < "$F" | tr -d " ")" = $((N0 + 2)) ] && [ "$(tail -n 1 "$F" | jq -r .ev)" = unpaged ] && ! grep -q "\"ev\":\"paged\".*$ID3" "$F"'
check "the unpaged line keeps at most 200 bytes of the pager stderr" 'E="$(tail -n 1 "$F" | jq -r .err)"; [ "${#E}" -le 200 ] && [ "${#E}" -gt 20 ] && grep -q "^pager says no" <<<"$E"'
O="$(CM_NOW=$((T0 + 100000)) "$A" overdue | grep "$ID3")"
check "long past its deadline it prints NOT PAGED and never apply default" 'grep -q "^NOT PAGED: $ID3" <<<"$O" && ! grep -qi "apply default" <<<"$O" && grep -q "pager says no" <<<"$O"'
check "it is NOT PAGED even before its deadline, and list says so" 'CM_NOW=$T0 "$A" overdue | grep -q "^NOT PAGED: $ID3" && _l="$(CM_NOW=$T0 "$A" list | grep "^$ID3")" && grep -q "NOT PAGED" <<<"$_l"'
OUT="$(CM_OWNER_PAGE_COMMAND='' CM_NOW=$T0 "$A" add "fourth ask" --default "skip" --deadline 10 2>&1)"; RC=$?
ID4="$(jq -r 'select(.ev == "ask") | .id' "$F" | tail -n 1)"
check "no pager configured: exit 1, recorded as unpaged, printed as NOT PAGED" '[ "$RC" = 1 ] && CM_NOW=$((T0 + 100000)) "$A" overdue | grep -q "^NOT PAGED: $ID4" && ! grep -qi "apply default" <<<"$(CM_NOW=$((T0 + 100000)) "$A" overdue | grep "$ID4")"'
printf '%s\n' "$(jq -nc --arg id ask-crash '{ev:"ask", id:$id, at:1, due:2, question:"q", default:"d"}')" >> "$F"
check "an ask with no paged line at all (a crash between the two writes) is NOT PAGED too" 'CM_NOW=$((T0 + 100000)) "$A" overdue | grep -q "^NOT PAGED: ask-crash"'

echo "--- a pager command is one executable plus plain arguments, no shell"
N1="$(wc -l < "$F" | tr -d ' ')"; RCS=""
for c in "$ROOT/bin/pager {text}; touch $ROOT/pwned2" "$ROOT/bin/pager {text} || true" "$ROOT/bin/pager {text} && true" "$ROOT/bin/pager {text} | cat" "$ROOT/bin/pager {text} > $ROOT/out" 'echo $(id)' 'echo `id`' "$ROOT/bin/pager '{text}'" 'FOO=1 /bin/true {text}' '{text} /bin/true'; do
  CM_OWNER_PAGE_COMMAND="$c" "$A" add "q" --default "d" --deadline 5 >/dev/null 2>&1; RCS="$RCS$? "
done
check "each compound, piped, redirected, quoted, substituted or env-prefixed command is refused with exit 2" '[ "$RCS" = "2 2 2 2 2 2 2 2 2 2 " ]'
check "none recorded an ask and the shell tail never ran" '[ "$(wc -l < "$F" | tr -d " ")" = "$N1" ] && [ ! -e "$ROOT/pwned2" ] && [ ! -e "$ROOT/out" ]'
check "the same shape is what lib.sh accepts: a plain path, flags and a placeholder inside a word" '. "$SCRIPTS/lib.sh"; CM_TEST=1 CM_OWNER_PAGE_ALLOW="/usr/bin/true"; cm_page_command_ok "/usr/bin/true --to={to} --message={text} -q" && ! cm_page_command_ok "" && ! cm_page_command_ok "a;b"'

echo "--- a shell or launcher is not a pager unless the owner lists it: off the list it is recorded as unpaged, exit 1, and never run (round 2 fix 2, #249)"
N5="$(grep -c '"ev":"paged"' "$F")"; RCS=""
for c in "bash -c {text}" "/bin/sh -c {text}" "zsh -c {text}" "dash -c {text}" "env sh -c {text}" "/usr/bin/env {text}" "xargs {text}" "eval {text}" "sudo $ROOT/bin/pager {text}" "nohup $ROOT/bin/pager {text}" "timeout 5 $ROOT/bin/pager {text}" "busybox sh -c {text}"; do
  CM_OWNER_PAGE_COMMAND="$c" "$A" add "q" --default "d" --deadline 5 >/dev/null 2>&1; RCS="$RCS$? "
done
check "a shell, env, xargs, eval, sudo, nohup, timeout and busybox as the executable are off the list: exit 1 (unpaged), none paged" '[ "$RCS" = "1 1 1 1 1 1 1 1 1 1 1 1 " ] && [ "$(grep -c "\"ev\":\"paged\"" "$F")" = "$N5" ]'
check "lib.sh refuses them too, so config-check does" '. "$SCRIPTS/lib.sh"; CM_TEST=1 CM_OWNER_PAGE_ALLOW="/usr/local/bin/notify"; ! cm_page_command_ok "bash -c {text}" && ! cm_page_command_ok "/usr/bin/env sh {text}" && cm_page_command_ok "/usr/local/bin/notify {to} {text}"'

echo "--- round 3 fix 2: interpreters are not pagers either (off the list: exit 1, unpaged)"
N7="$(grep -c '"ev":"paged"' "$F")"; RCS=""; NAMES=""
for x in rbash python python2 python3 python3.11 pypy3 perl perl5 ruby ruby3.2 node nodejs php php8 lua lua5.4 luajit awk gawk mawk nawk pwsh powershell osascript /usr/bin/python3 /usr/bin/perl; do
  CM_OWNER_PAGE_COMMAND="$x -c {text}" "$A" add "q" --default "d" --deadline 5 >/dev/null 2>&1; RC=$?
  [ "$RC" = 1 ] || NAMES="$NAMES $x=$RC"
done
check "rbash, python*, pypy, perl, ruby, node, php, lua, awk variants, pwsh and osascript as the executable are each off the list (exit 1)" '[ -z "$NAMES" ]'
check "none of them was paged" '[ "$(grep -c "\"ev\":\"paged\"" "$F")" = "$N7" ]'
check "lib.sh refuses them too (so config-check does), and still accepts an ordinary notifier" '. "$SCRIPTS/lib.sh"; CM_TEST=1 CM_OWNER_PAGE_ALLOW="/usr/local/bin/notify-owner notify"; ! cm_page_command_ok "python3 -c {text}" && ! cm_page_command_ok "/usr/bin/perl -e {text}" && ! cm_page_command_ok "awk {text}" && ! cm_page_command_ok "rbash -c {text}" && cm_page_command_ok "/usr/local/bin/notify-owner --to={to} {text}" && cm_page_command_ok "notify {text}"'

echo "--- an allow-list, not a deny list (#249): owner.page_allow names the programs a pager may be"
printf '#!/usr/bin/env bash\nexit 0\n' > "$ROOT/bin/other"; chmod +x "$ROOT/bin/other"
# refused <name> <env...>: add with those env words; the ask is recorded, then an unpaged line naming owner.page_allow, exit 1 (never a silent refusal)
refused() { local name="$1" N; shift; N="$(wc -l < "$F" | tr -d ' ')"
  env "$@" "$A" add "q $name" --default "d" --deadline 5 >"$ROOT/o.txt" 2>&1; RC=$?
  [ "$RC" = 1 ] && [ "$(wc -l < "$F" | tr -d ' ')" = "$((N + 2))" ] && [ "$(tail -n 1 "$F" | jq -r .ev)" = unpaged ] && tail -n 1 "$F" | jq -r .err | grep -q "owner.page_allow" && grep -q "NOT paged" "$ROOT/o.txt"; }
check "a program that is not on the list: the ask is recorded as unpaged naming owner.page_allow, exit 1, so every tick prints NOT PAGED" 'refused a CM_OWNER_PAGE_COMMAND="$ROOT/bin/other {text}"'
check "a * in the test override is one bad entry, not the files of the folder" '(cd "$ROOT/bin" && . "$SCRIPTS/lib.sh" && CM_TEST=1 CM_OWNER_PAGE_ALLOW="*" && ! cm_page_command_ok "pager {text}")'
check "an empty list does the same for every pager" 'refused b CM_TEST=1 CM_OWNER_PAGE_ALLOW= CM_OWNER_PAGE_COMMAND="$ROOT/bin/pager {to} {text}"'
check "and the tick prints NOT PAGED for it, never apply default" 'ID5="$(jq -r "select(.ev == \"unpaged\") | .id" "$F" | tail -n 1)"; O5="$(CM_NOW=$((T0 + 100000)) "$A" overdue)"; grep -q "^NOT PAGED: $ID5" <<<"$O5" && ! grep -qi "apply default.*$ID5" <<<"$O5"'
N9="$(wc -l < "$F" | tr -d ' ')"
CM_TEST=1 CM_OWNER_PAGE_ALLOW="$ROOT/bin/pager" CM_OWNER_PAGE_COMMAND="$ROOT/bin/pager {to} {text}" "$A" add "q on the list" --default "d" --deadline 5 >/dev/null 2>&1; RC=$?
check "a program on the list (an absolute path) is accepted and paged" '[ "$RC" = 0 ] && [ "$(wc -l < "$F" | tr -d " ")" -gt "$N9" ]'
CM_TEST=1 CM_OWNER_PAGE_ALLOW="$ROOT/bin/other $ROOT/bin/pager" CM_OWNER_PAGE_COMMAND="$ROOT/bin/other {text}" "$A" add "q2" --default "d" --deadline 5 >/dev/null 2>&1; RC=$?
check "the list holds several programs: each one on it is accepted" '[ "$RC" = 0 ]'
CM_TEST=1 CM_OWNER_PAGE_ALLOW="pager" PATH="$ROOT/bin:$PATH" CM_OWNER_PAGE_COMMAND="pager {to} {text}" "$A" add "q3 bare" --default "d" --deadline 5 >/dev/null 2>&1; RC=$?
check "a bare name on the list accepts that bare name" '[ "$RC" = 0 ]'
check "a bare name on the list does not accept an absolute path of that name (it could be any folder)" 'refused c CM_TEST=1 CM_OWNER_PAGE_ALLOW=pager PATH="$ROOT/bin:$PATH" CM_OWNER_PAGE_COMMAND="$ROOT/bin/pager {to} {text}"'
check "an absolute path on the list does not accept the bare name (PATH could resolve it anywhere)" 'refused d CM_TEST=1 CM_OWNER_PAGE_ALLOW="$ROOT/bin/pager" PATH="$ROOT/bin:$PATH" CM_OWNER_PAGE_COMMAND="pager {to} {text}"'
check "a path that only starts with an entry (a .. detour) is refused" 'refused e CM_TEST=1 CM_OWNER_PAGE_ALLOW="$ROOT/bin/pager" CM_OWNER_PAGE_COMMAND="$ROOT/bin/pager/../other {text}"'
check "a program name that is not the list entry is refused by the whole word, not a prefix" '. "$SCRIPTS/lib.sh"; CM_TEST=1 CM_OWNER_PAGE_ALLOW="/usr/local/bin/notify" ; ! cm_page_command_ok "/usr/local/bin/notify-extra {text}" && ! cm_page_command_ok "/usr/local/bin/notif {text}" && cm_page_command_ok "/usr/local/bin/notify {to} {text}"'
check "an entry that is not a plain program name or absolute path matches nothing (a relative path, a space, a glob)" '. "$SCRIPTS/lib.sh"; CM_TEST=1; for e in "./pager" "bin/pager" "*" "/usr/local/bin/*" "pa ger"; do CM_OWNER_PAGE_ALLOW="$e"; ! cm_page_command_ok "$ROOT/bin/pager {text}" || exit 1; ! cm_page_command_ok "pager {text}" || exit 1; done'
check "the shape rules still hold with the program on the list" '. "$SCRIPTS/lib.sh"; CM_TEST=1 CM_OWNER_PAGE_ALLOW="/usr/local/bin/notify"; ! cm_page_command_ok "/usr/local/bin/notify {text}; true" && ! cm_page_command_ok "/usr/local/bin/notify {text} || true" && ! cm_page_command_ok "FOO=1 /usr/local/bin/notify {text}"'
check "a shape error is still refused outright (exit 2, nothing recorded)" 'N="$(wc -l < "$F" | tr -d " ")"; CM_TEST=1 CM_OWNER_PAGE_ALLOW="$ROOT/bin/pager" CM_OWNER_PAGE_COMMAND="$ROOT/bin/pager {text}; true" "$A" add "q9" --default "d" --deadline 5 >/dev/null 2>&1; [ "$?" = 2 ] && [ "$(wc -l < "$F" | tr -d " ")" = "$N" ]'
check "the list is read from owner.page_allow in the config when no env is set, and a program off it is unpaged" 'refused f CM_OWNER_PAGE_COMMAND="$ROOT/bin/other {text}"'
check "a config without the key leaves every pager unpaged" '{ cat "$HERE/fixtures/config.test.yaml"; printf "owner:\n  page_to: x\n  page_command: \"%s/bin/pager {to} {text}\"\n" "$ROOT"; } > "$ROOT/nolist.yaml"; refused g CM_CONFIG="$ROOT/nolist.yaml"'
# point 1 of round 1: one config entry that holds a space is one entry, never two
{ cat "$HERE/fixtures/config.test.yaml"; printf 'owner:\n  page_to: x\n  page_command: "/bin/sh -c {text}"\n  page_allow:\n    - "%s/bin/pager /bin/sh"\n' "$ROOT"; } > "$ROOT/spacelist.yaml"
check "one list entry that holds a space ('<pager> /bin/sh') does not put /bin/sh on the list" 'refused h CM_CONFIG="$ROOT/spacelist.yaml" CM_OWNER_PAGE_COMMAND="/bin/sh -c {text}"'
# #457: one entry of two lines is one entry that matches nothing, never two allowed programs
{ cat "$HERE/fixtures/config.test.yaml"; printf 'owner:\n  page_to: x\n  page_command: "/bin/sh -c {text}"\n  page_allow:\n    - "%s/bin/pager\\n/bin/sh"\n' "$ROOT"; } > "$ROOT/breaklist.yaml"
check "one list entry with a line break ('<pager>' then '/bin/sh') does not put /bin/sh on the list" 'refused k CM_CONFIG="$ROOT/breaklist.yaml" CM_OWNER_PAGE_COMMAND="/bin/sh -c {text}"'
check "the list from the config has no line of an entry that holds a line break, a carriage return included" '. "$SCRIPTS/lib.sh"; CM_CFG_JSON="$(jq -cn --arg a "$ROOT/bin/pager"$'"'"'\n'"'"'"/bin/sh" --arg b "pager"$'"'"'\r'"'"'"sh" --arg c "/usr/bin/ok" "{owner:{page_allow:[\$a,\$b,\$c]}}")"; [ "$(cm_page_allow_list)" = "/usr/bin/ok" ]'
{ cat "$HERE/fixtures/config.test.yaml"; printf 'owner:\n  page_to: x\n  page_command: "%s/bin/pager {to} {text}"\n  page_allow: "%s/bin/pager"\n' "$ROOT" "$ROOT"; } > "$ROOT/stringlist.yaml"
check "a plain string in place of the list counts as an empty list at run time" 'refused i CM_CONFIG="$ROOT/stringlist.yaml"'
# point 4: the env list is a test hook
check "CM_OWNER_PAGE_ALLOW is ignored outside a test run (it cannot widen the config list)" 'refused j CM_TEST= CM_OWNER_PAGE_ALLOW="$ROOT/bin/other" CM_OWNER_PAGE_COMMAND="$ROOT/bin/other {text}"'

echo "--- a failed JSON encode writes nothing and exits non-zero (round 2 fix 2)"
REALJQ="$(command -v jq)"; mkdir -p "$ROOT/badjq"
cat > "$ROOT/badjq/jq" <<STUB
#!/usr/bin/env bash
case "\$*" in *-nc*) exit 5 ;; esac
exec "$REALJQ" "\$@"
STUB
chmod +x "$ROOT/badjq/jq"
: > "$PAGED"; N6="$(wc -l < "$F" | tr -d ' ')"
PATH="$ROOT/badjq:$PATH" "$A" add "will not encode" --default "d" --deadline 5 >/dev/null 2>&1; RC=$?
check "jq failing to encode: exit non-zero, no line (not even a blank one) written, the pager never called" '[ "$RC" != 0 ] && [ "$(wc -l < "$F" | tr -d " ")" = "$N6" ] && ! grep -q "^$" "$F" && [ ! -s "$PAGED" ]'

echo "--- refusals record nothing"
N2="$(wc -l < "$F" | tr -d ' ')"
"$A" add "q" --default "d" --deadline 0 >/dev/null 2>&1; R1=$?
"$A" add "q" --default "d" --deadline soon >/dev/null 2>&1; R2=$?
"$A" add "q" --default "d" --deadline 10081 >/dev/null 2>&1; R3=$?
"$A" add "q" --deadline 10 >/dev/null 2>&1; R4=$?
"$A" add "use token $TOK" --default "d" --deadline 10 >/dev/null 2>&1; R5=$?
check "a zero, non-numeric or too long deadline and a missing default exit 2; a credential-shaped question exits 3" '[ "$R1" = 2 ] && [ "$R2" = 2 ] && [ "$R3" = 2 ] && [ "$R4" = 2 ] && [ "$R5" = 3 ]'
check "none of them wrote a line" '[ "$(wc -l < "$F" | tr -d " ")" = "$N2" ]'
check "an unknown subcommand exits 2" '"$A" frobnicate >/dev/null 2>&1; [ "$?" = 2 ]'

printf '\n%s passed, %s failed\n' "$PASS" "$FAIL"
[ "$FAIL" = 0 ]

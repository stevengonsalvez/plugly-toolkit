#!/usr/bin/env bash
# cm-test: rm-cleanup (its EXIT trap rm -rf-s its own mktemp dir; CM_TEST_KEEP_TMP=1 keeps it)
# shellcheck disable=SC2015,SC2016  # pass/ok always succeed; stub bodies and assertions are single-quoted on purpose
# orphan-check.sh (test): hermetic tests for scripts/orphan-check.sh and SKILL.md remote-spawn contract.
# Covers:
#   - root concertmaster excluded by self_host + self_path (not name suffix)
#   - full parent-chain verification to configured root (same-host, cross-host via installationId+instanceId, multi-hop local+cross, broken chain, dangling parent, unreachable parent)
#   - canonical owner/repo scope + exclude_repo_patterns (foreign clones and excluded repos ignored)
#   - host list SSH targets skipped and environment names with spaces preserved
#   - hostScope.omittedHostIds reported as UNREACHABLE (exit 3)
#   - folder workspaces (kind: folder / workspaceKind: folder-workspace) never flagged ROOT-TERM / ORPHAN-WT
#   - failed/truncated host reads exit 3 and print UNREACHABLE <env>
#   - cm_timeout and CM_ORPHAN_BUDGET bound hung CLI calls
#   - worktree show failure / ok:false prints UNKNOWN-WT ... (ERR), not NONE
#   - worktrees.never_touch honoured (exact match, never prefix)
#   - ROOT-TERM only with live-PTY evidence (saved/exited/unverifiable panes ignored)
#   - ambiguous/unresolved root fails closed (exit 3, ROOT-UNRESOLVED, no ORPHAN-WT)
#   - self_host named by this machine's hostname resolves to local
#   - remote spawn in SKILL.md / references/lanes.md uses --parent-worktree id:<id> --parent-environment local, never active
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
SCRIPTS="$(cd "$HERE/.." && pwd)"
SKILL="$(cd "$SCRIPTS/.." && pwd)"
SCRIPT="$SCRIPTS/orphan-check.sh"
ROOT="$(mktemp -d "${TMPDIR:-/tmp}/cm-orphan-check.XXXXXX")" || exit 1
[ -n "$ROOT" ] && [ -d "$ROOT" ] || exit 1
trap '[ "${CM_TEST_KEEP_TMP:-}" = 1 ] && echo "cm-test: CM_TEST_KEEP_TMP set, kept $ROOT" >&2 || rm -rf -- "${ROOT:?}"' EXIT

PASS=0; FAIL=0
ok() { PASS=$((PASS + 1)); printf 'PASS %s\n' "$1"; }
bad() { FAIL=$((FAIL + 1)); printf 'FAIL %s: %s\n' "$1" "${2:-}"; }
has() { grep -qF -- "$2" <<<"$OUT" && ok "$1" || bad "$1" "missing [$2] in [$OUT]"; }
hasnt() { grep -qF -- "$2" <<<"$OUT" && bad "$1" "unexpected [$2] in [$OUT]" || ok "$1"; }

BIN="$ROOT/bin"; mkdir -p "$BIN"
cat > "$BIN/plugly" <<'STUB'
#!/usr/bin/env bash
env="local"; wt=""; prev=""
for arg in "$@"; do
  case "$prev" in
    --environment) env="$arg"; prev="" ;;
    --worktree) wt="$arg"; prev="" ;;
    *) case "$arg" in --environment|--worktree) prev="$arg" ;; esac ;;
  esac
done
if [ -n "${FX:-}" ] && [ -d "$FX" ]; then
  printf '%s\t%s\n' "$1 $2" "$env" >> "$FX/env-calls.log"
fi
case "$1 $2" in
  "host list")
    if [ -n "${STUB_SLEEP_HOST:-}" ]; then sleep "$STUB_SLEEP_HOST"; fi
    if [ -r "$FX/hosts.rc" ]; then rc=$(cat "$FX/hosts.rc"); [ "$rc" = 0 ] || exit "$rc"; fi
    cat "$FX/hosts.json" ;;
  "repo list")
    if [ -r "$FX/repos-$env.rc" ]; then rc=$(cat "$FX/repos-$env.rc"); [ "$rc" = 0 ] || exit "$rc"; fi
    if [ -r "$FX/repos-$env.json" ]; then cat "$FX/repos-$env.json"
    else printf '{"ok":true,"result":{"repos":[]}}\n'; fi ;;
  "worktree ps")
    if [ "${STUB_SLEEP_WL_ENV:-}" = "$env" ]; then sleep "${STUB_SLEEP_WL:-2}"; fi
    if [ -r "$FX/ps-$env.rc" ]; then rc=$(cat "$FX/ps-$env.rc"); [ "$rc" = 0 ] || exit "$rc"; fi
    if [ -r "$FX/wl-$env.rc" ]; then rc=$(cat "$FX/wl-$env.rc"); [ "$rc" = 0 ] || exit "$rc"; fi
    if [ -r "$FX/ps-$env.json" ]; then cat "$FX/ps-$env.json"
    else cat "$FX/wl-$env.json"; fi ;;
  "worktree list")
    if [ "${STUB_SLEEP_WL_ENV:-}" = "$env" ]; then sleep "${STUB_SLEEP_WL:-2}"; fi
    if [ -r "$FX/wl-$env.rc" ]; then rc=$(cat "$FX/wl-$env.rc"); [ "$rc" = 0 ] || exit "$rc"; fi
    cat "$FX/wl-$env.json" ;;
  "worktree show")
    key="${wt#id:}"; key="${key//\//_}"; key="${key//:/_}"
    if [ "${STUB_SLEEP_SHOW_KEY:-}" = "$key" ] || [ "${STUB_SLEEP_SHOW_KEY:-}" = "*" ]; then sleep "${STUB_SLEEP_SHOW:-2}"; fi
    if [ -r "$FX/show-$key.rc" ]; then rc=$(cat "$FX/show-$key.rc"); [ "$rc" = 0 ] || exit "$rc"; fi
    if [ -r "$FX/show-$env-$key.json" ]; then cat "$FX/show-$env-$key.json"
    elif [ -r "$FX/show-$key.json" ]; then cat "$FX/show-$key.json"
    else printf '{"ok":false}\n'; fi ;;
  "terminal list")
    if [ "${STUB_SLEEP_TL_ENV:-}" = "$env" ]; then sleep "${STUB_SLEEP_TL:-2}"; fi
    if [ -r "$FX/tl-$env.rc" ]; then rc=$(cat "$FX/tl-$env.rc"); [ "$rc" = 0 ] || exit "$rc"; fi
    if [ -r "$FX/tl-$env.json" ]; then cat "$FX/tl-$env.json"
    else printf '{"ok":true,"result":{"terminals":[]}}\n'; fi ;;
  *) printf '{"ok":true}\n' ;;
esac
STUB
chmod +x "$BIN/plugly"

cat > "$ROOT/config.yaml" <<'CFG'
schema: concertmaster.config/v1
cli: plugly
project: { name: Acme, id: acme, owner: { name: Alex, id: alex } }
github: { org: acme, main_repo: alpha, only_repos: [alpha, beta], exclude_repo_patterns: ["mirror-*"] }
worktrees:
  plugly_repo: alpha
  self_name: alpha-cm-1
  self_host: local
  self_path: /home/u/plugly/workspaces/alpha/alpha-cm-1
  never_touch: [exempt-wt]
hosts: { home: local }
health: { ignore_hosts: [dup-host] }
CFG

run_check() {
  FX="$1"
  shift || true
  rm -f -- "$FX/env-calls.log"
  env PATH="$BIN:$PATH" FX="$FX" CM_TEST=1 CM_CONFIG="${TEST_CFG:-$ROOT/config.yaml}" CM_CLI_KIND=plugly PLUGLY_CLI_COMMAND="$BIN/plugly" bash "$SCRIPT" "$@" 2>&1
}

echo "--- 1. clean tree: root skipped, full chain OK, cross-host lineage OK, ignored host & never_touch skipped"
FX1="$ROOT/fx1"; mkdir -p "$FX1"
cat > "$FX1/hosts.json" <<'JSON'
{"ok":true,"result":{"hosts":[{"kind":"local","name":"this machine"},{"kind":"environment","id":"env-mac-1","name":"mac-1"},{"kind":"environment","id":"env-dup","name":"dup-host"}]}}
JSON
# the same host list without the ignored host: the missing-parent checks below must not meet a server that health.ignore_hosts left out
jq 'del(.result.hosts[] | select(.name == "dup-host"))' "$FX1/hosts.json" > "$ROOT/hosts-noign.json"
cat > "$FX1/repos-local.json" <<'JSON'
{"ok":true,"result":{"repos":[
  {"id":"r1","displayName":"alpha","path":"/home/u/code/alpha","gitRemoteIdentity":{"canonicalKey":"github.com/acme/alpha","remoteUrl":"https://github.com/acme/alpha.git"}},
  {"id":"r3","displayName":"other-repo","path":"/home/u/code/other-repo","gitRemoteIdentity":{"canonicalKey":"github.com/other/other-repo","remoteUrl":"https://github.com/other/other-repo.git"}},
  {"id":"r9","displayName":"unrelated-main","path":"/home/u/unrelated-main","gitRemoteIdentity":{"canonicalKey":"github.com/other/unrelated-main","remoteUrl":"https://github.com/other/unrelated-main.git"}}
]}}
JSON
cat > "$FX1/repos-mac-1.json" <<'JSON'
{"ok":true,"result":{"repos":[
  {"id":"r2","displayName":"beta","path":"/Users/u/code/beta","gitRemoteIdentity":{"canonicalKey":"github.com/acme/beta","remoteUrl":"https://github.com/acme/beta.git"}}
]}}
JSON
cat > "$FX1/wl-local.json" <<'JSON'
{"ok":true,"result":{"installationId":"inst-local","worktrees":[
  {"id":"r1::/home/u/plugly/workspaces/alpha/alpha-cm-1","instanceId":"inst-cm-1","repoId":"r1","path":"/home/u/plugly/workspaces/alpha/alpha-cm-1","isMainWorktree":false},
  {"id":"r1::/home/u/plugly/workspaces/alpha/dev-sweeper","instanceId":"inst-dev-1","repoId":"r1","path":"/home/u/plugly/workspaces/alpha/dev-sweeper","isMainWorktree":false,"parentWorktreeId":"r1::/home/u/plugly/workspaces/alpha/alpha-cm-1"},
  {"id":"r1::/home/u/plugly/workspaces/alpha/exempt-wt","instanceId":"inst-ex-1","repoId":"r1","path":"/home/u/plugly/workspaces/alpha/exempt-wt","isMainWorktree":false},
  {"id":"r3::/home/u/plugly/workspaces/other-repo/unrelated","instanceId":"inst-unr-1","repoId":"r3","path":"/home/u/plugly/workspaces/other-repo/unrelated","isMainWorktree":false},
  {"id":"r9::/home/u/unrelated-main","instanceId":"inst-unr-2","repoId":"r9","path":"/home/u/unrelated-main","isMainWorktree":true},
  {"id":"r1::/home/u/code/alpha","instanceId":"inst-main-1","repoId":"r1","path":"/home/u/code/alpha","isMainWorktree":true}
]}}
JSON
cat > "$FX1/wl-mac-1.json" <<'JSON'
{"ok":true,"result":{"installationId":"inst-mac-1","worktrees":[
  {"id":"r2::/Users/u/plugly/workspaces/beta/worker-1","instanceId":"inst-w-1","repoId":"r2","path":"/Users/u/plugly/workspaces/beta/worker-1","isMainWorktree":false}
]}}
JSON
cat > "$FX1/wl-dup-host.json" <<'JSON'
{"ok":true,"result":{"installationId":"inst-dup","worktrees":[
  {"id":"r1::/home/u/plugly/workspaces/alpha/would-fail-if-checked","instanceId":"inst-dup-1","repoId":"r1","path":"/home/u/plugly/workspaces/alpha/would-fail-if-checked","isMainWorktree":false}
]}}
JSON
echo '{"ok":true,"result":{"worktree":{"parentWorktreeId":"r1::/home/u/plugly/workspaces/alpha/alpha-cm-1"}}}' > "$FX1/show-r1___home_u_plugly_workspaces_alpha_dev-sweeper.json"
echo '{"ok":true,"result":{"worktree":{"parentWorktreeId":null,"crossStoreLineage":{"parent":{"installationId":"inst-local","workspaceKey":"worktree:r1::/home/u/plugly/workspaces/alpha/dev-sweeper","instanceId":"inst-dev-1"}}}}}' > "$FX1/show-r2___Users_u_plugly_workspaces_beta_worker-1.json"
echo '{"ok":true,"result":{"terminals":[{"handle":"term_111","worktreeId":"r1::/home/u/plugly/workspaces/alpha/dev-sweeper","worktreePath":"/home/u/plugly/workspaces/alpha/dev-sweeper","ptyId":"pty-111","connected":true,"writable":true},{"handle":"term_112","worktreeId":"r9::/home/u/unrelated-main","worktreePath":"/home/u/unrelated-main","ptyId":"pty-112","connected":true,"writable":true},{"handle":"term_saved","worktreeId":"r1::/home/u/code/alpha","worktreePath":"/home/u/code/alpha","ptyId":null,"connected":false,"writable":false},{"handle":"term_exited","worktreeId":"r1::/home/u/code/alpha","worktreePath":"/home/u/code/alpha","ptyId":"pty-ex","verdict":"exited"},{"handle":"term_nolive","worktreeId":"r1::/home/u/code/alpha","worktreePath":"/home/u/code/alpha"}]}}' > "$FX1/tl-local.json"
echo '{"ok":true,"result":{"terminals":[]}}' > "$FX1/tl-mac-1.json"

OUT="$(run_check "$FX1")"; rc=$?
[ "$rc" -eq 0 ] && ok "clean tree exits 0 (never_touch + saved/exited panes ignored)" || bad "clean tree exit" "rc=$rc out=$OUT"
[ -z "$OUT" ] && ok "clean tree prints nothing" || bad "clean tree output" "$OUT"

echo "--- 2. orphans, UNKNOWN-WT on show failure/ok:false, never_touch exact vs prefix, root resolution, metadata + live PTY"
FX2="$ROOT/fx2"; mkdir -p "$FX2"
cp "$ROOT/hosts-noign.json" "$FX2/hosts.json"
cp "$FX1/repos-local.json" "$FX2/repos-local.json"
cp "$FX1/repos-mac-1.json" "$FX2/repos-mac-1.json"
cat > "$FX2/wl-local.json" <<'JSON'
{"ok":true,"result":{"installationId":"inst-local","worktrees":[
  {"id":"r1::/home/u/plugly/workspaces/alpha/alpha-cm-1","instanceId":"inst-cm-1","repoId":"r1","path":"/home/u/plugly/workspaces/alpha/alpha-cm-1","isMainWorktree":false},
  {"id":"r1::/home/u/plugly/workspaces/alpha/nested/alpha-cm-1","instanceId":"inst-ncm-1","repoId":"r1","path":"/home/u/plugly/workspaces/alpha/nested/alpha-cm-1","isMainWorktree":false},
  {"id":"r1::/home/u/plugly/workspaces/alpha/exempt-wt-2","instanceId":"inst-ex-2","repoId":"r1","path":"/home/u/plugly/workspaces/alpha/exempt-wt-2","isMainWorktree":false},
  {"id":"r1::/home/u/plugly/workspaces/alpha/unparented-task","instanceId":"inst-ut-1","repoId":"r1","path":"/home/u/plugly/workspaces/alpha/unparented-task","isMainWorktree":false},
  {"id":"r1::/home/u/plugly/workspaces/alpha/broken-show","instanceId":"inst-bs-1","repoId":"r1","path":"/home/u/plugly/workspaces/alpha/broken-show","isMainWorktree":false},
  {"id":"r1::/home/u/plugly/workspaces/alpha/ok-false-show","instanceId":"inst-of-1","repoId":"r1","path":"/home/u/plugly/workspaces/alpha/ok-false-show","isMainWorktree":false},
  {"id":"r1::/srv/lanes/custom/custom-wt","instanceId":"inst-cw-1","repoId":"r1","path":"/srv/lanes/custom/custom-wt","isMainWorktree":false},
  {"id":"r1::/srv/workspaces/checkouts/alpha","instanceId":"inst-m-2","repoId":"r1","path":"/srv/workspaces/checkouts/alpha","isMainWorktree":true},
  {"id":"r1::/home/u/plugly/workspaces/alpha/orphan-grandparent","instanceId":"inst-og-1","repoId":"r1","path":"/home/u/plugly/workspaces/alpha/orphan-grandparent","isMainWorktree":false},
  {"id":"r1::/home/u/plugly/workspaces/alpha/broken-chain-child","instanceId":"inst-bc-1","repoId":"r1","path":"/home/u/plugly/workspaces/alpha/broken-chain-child","isMainWorktree":false,"parentWorktreeId":"r1::/home/u/plugly/workspaces/alpha/orphan-grandparent"}
]}}
JSON
cat > "$FX2/wl-mac-1.json" <<'JSON'
{"ok":true,"result":{"installationId":"inst-mac-1","worktrees":[
  {"id":"r2::/home/u/plugly/workspaces/alpha/alpha-cm-1","instanceId":"inst-m-cm","repoId":"r2","path":"/home/u/plugly/workspaces/alpha/alpha-cm-1","isMainWorktree":false},
  {"id":"r2::/Users/u/plugly/workspaces/beta/dangling-cross","instanceId":"inst-dc-1","repoId":"r2","path":"/Users/u/plugly/workspaces/beta/dangling-cross","isMainWorktree":false}
]}}
JSON
echo '{"ok":true,"result":{"worktree":{"parentWorktreeId":null}}}' > "$FX2/show-r1___home_u_plugly_workspaces_alpha_nested_alpha-cm-1.json"
echo '{"ok":true,"result":{"worktree":{"parentWorktreeId":null}}}' > "$FX2/show-r1___home_u_plugly_workspaces_alpha_exempt-wt-2.json"
echo '{"ok":true,"result":{"worktree":{"parentWorktreeId":null}}}' > "$FX2/show-r1___home_u_plugly_workspaces_alpha_unparented-task.json"
printf 'not json\n' > "$FX2/show-r1___home_u_plugly_workspaces_alpha_broken-show.json"
echo '{"ok":false,"error":"transient"}' > "$FX2/show-r1___home_u_plugly_workspaces_alpha_ok-false-show.json"
echo '{"ok":true,"result":{"worktree":{"parentWorktreeId":null}}}' > "$FX2/show-r1___srv_lanes_custom_custom-wt.json"
echo '{"ok":true,"result":{"worktree":{"parentWorktreeId":null}}}' > "$FX2/show-r1___home_u_plugly_workspaces_alpha_orphan-grandparent.json"
echo '{"ok":true,"result":{"worktree":{"parentWorktreeId":"r1::/home/u/plugly/workspaces/alpha/orphan-grandparent"}}}' > "$FX2/show-r1___home_u_plugly_workspaces_alpha_broken-chain-child.json"
echo '{"ok":true,"result":{"worktree":{"parentWorktreeId":null}}}' > "$FX2/show-r2___home_u_plugly_workspaces_alpha_alpha-cm-1.json"
echo '{"ok":true,"result":{"worktree":{"parentWorktreeId":null,"crossStoreLineage":{"parent":{"installationId":"inst-local","workspaceKey":"worktree:r1::/home/u/plugly/workspaces/alpha/deleted-parent","instanceId":"inst-deleted"}}}}}' > "$FX2/show-r2___Users_u_plugly_workspaces_beta_dangling-cross.json"
cat > "$FX2/tl-local.json" <<'JSON'
{"ok":true,"result":{"terminals":[
  {"handle":"term_201","worktreeId":"r1::/srv/workspaces/checkouts/alpha","worktreePath":"/srv/workspaces/checkouts/alpha","ptyId":"pty-201","connected":true,"writable":true},
  {"handle":"term_202","worktreeId":"r1::/home/u/plugly/workspaces/alpha/alpha-cm-1","worktreePath":"/home/u/plugly/workspaces/alpha/alpha-cm-1","ptyId":"pty-202","connected":true,"writable":true},
  {"handle":"term_saved_main","worktreeId":"r1::/srv/workspaces/checkouts/alpha","worktreePath":"/srv/workspaces/checkouts/alpha","ptyId":null,"connected":false,"writable":false}
]}}
JSON
echo '{"ok":true,"result":{"terminals":[]}}' > "$FX2/tl-mac-1.json"

OUT="$(run_check "$FX2")"; rc=$?
[ "$rc" -eq 1 ] && ok "orphans found exits 1" || bad "orphans exit" "rc=$rc out=$OUT"
has "self_path suffix on same host not exempt" "ORPHAN-WT local acme/alpha/alpha-cm-1 (NONE)"
has "same self_path on other host not exempt" "ORPHAN-WT mac-1 acme/beta/alpha-cm-1 (NONE)"
has "never_touch prefix not exempt" "ORPHAN-WT local acme/alpha/exempt-wt-2 (NONE)"
has "unparented worktree flagged" "ORPHAN-WT local acme/alpha/unparented-task (NONE)"
has "custom path derived from CLI metadata flagged" "ORPHAN-WT local acme/alpha/custom-wt (NONE)"
has "broken parent chain flagged" "ORPHAN-WT local acme/alpha/broken-chain-child (BROKEN-CHAIN)"
has "dangling cross-store parent flagged" "ORPHAN-WT mac-1 acme/beta/dangling-cross (MISSING-PARENT)"
has "invalid show JSON prints UNKNOWN-WT (ERR)" "UNKNOWN-WT local acme/alpha/broken-show (ERR)"
has "ok:false show prints UNKNOWN-WT (ERR) not NONE" "UNKNOWN-WT local acme/alpha/ok-false-show (ERR)"
hasnt "ok:false does not print NONE" "ok-false-show (NONE)"
has "isMainWorktree:true with /workspaces/ in path + live PTY flagged ROOT-TERM" "ROOT-TERM local term_201 /srv/workspaces/checkouts/alpha"
hasnt "isMainWorktree:true saved pane not flagged ROOT-TERM" "term_saved_main"
hasnt "workspace terminal not flagged ROOT-TERM" "term_202"

echo "--- 3. CM_PATH_MATCH fallback when worktree omits repo metadata"
FX3="$ROOT/fx3"; mkdir -p "$FX3"
echo '{"ok":true,"result":{"hosts":[{"kind":"local","name":"this machine"}]}}' > "$FX3/hosts.json"
echo '{"ok":true,"result":{"repos":[]}}' > "$FX3/repos-local.json"
cat > "$FX3/wl-local.json" <<'JSON'
{"ok":true,"result":{"worktrees":[
  {"id":"x::/srv/custom-proj/alpha-cm-1","path":"/srv/custom-proj/alpha-cm-1","isMainWorktree":false},
  {"id":"x::/srv/custom-proj/unparented-pm","path":"/srv/custom-proj/unparented-pm","isMainWorktree":false}
]}}
JSON
echo '{"ok":true,"result":{"worktree":{"parentWorktreeId":null}}}' > "$FX3/show-x___srv_custom-proj_unparented-pm.json"
echo '{"ok":true,"result":{"terminals":[]}}' > "$FX3/tl-local.json"
OUT="$(CM_ORPHAN_REPOS="" CM_PATH_MATCH="/custom-proj/" CM_SELF_HOST=local CM_SELF_PATH=/srv/custom-proj/alpha-cm-1 run_check "$FX3")"; rc=$?
[ "$rc" -eq 1 ] && has "CM_PATH_MATCH matches non-/workspaces/ path" "ORPHAN-WT local /srv/custom-proj/unparented-pm (NONE)" || bad "CM_PATH_MATCH" "rc=$rc out=$OUT"

echo "--- 4. failed or truncated host reads exit 3 and print UNREACHABLE"
FX4="$ROOT/fx4"; mkdir -p "$FX4"
cp "$FX1/hosts.json" "$FX4/hosts.json"
cp "$FX1/repos-local.json" "$FX4/repos-local.json"
cp "$FX1/repos-mac-1.json" "$FX4/repos-mac-1.json"
cp "$FX1/wl-local.json" "$FX4/wl-local.json"
echo '1' > "$FX4/wl-mac-1.rc"
echo 'not-json' > "$FX4/wl-mac-1.json"
cp "$FX1/tl-local.json" "$FX4/tl-local.json"
cp "$FX1/tl-mac-1.json" "$FX4/tl-mac-1.json"
cp "$FX1/show-"* "$FX4/"
OUT="$(run_check "$FX4")"; rc=$?
[ "$rc" -eq 3 ] && has "failed worktree list prints UNREACHABLE mac-1 and exits 3" "UNREACHABLE mac-1" || bad "failed wl" "rc=$rc out=$OUT"

# Cross-store child pointing to unreadable host must report incomplete (exit 3), not ORPHAN-WT.
FX4B="$ROOT/fx4b"; mkdir -p "$FX4B"
cp "$FX1/hosts.json" "$FX4B/hosts.json"
cp "$FX1/repos-local.json" "$FX4B/repos-local.json"
cp "$FX1/repos-mac-1.json" "$FX4B/repos-mac-1.json"
echo '1' > "$FX4B/wl-local.rc"; echo '{}' > "$FX4B/wl-local.json"
cp "$FX1/wl-mac-1.json" "$FX4B/wl-mac-1.json"
cp "$FX1/tl-local.json" "$FX4B/tl-local.json"
cp "$FX1/tl-mac-1.json" "$FX4B/tl-mac-1.json"
echo '{"ok":true,"result":{"worktree":{"parentWorktreeId":null,"crossStoreLineage":{"parent":{"installationId":"inst-local","workspaceKey":"worktree:r1::/home/u/plugly/workspaces/alpha/dev-sweeper","instanceId":"inst-dev-1"}}}}}' > "$FX4B/show-r2___Users_u_plugly_workspaces_beta_worker-1.json"
OUT="$(run_check "$FX4B")"; rc=$?
[ "$rc" -eq 3 ] && has "unreadable parent host prints UNREACHABLE" "UNREACHABLE local" && hasnt "unreadable parent host not misclassified as ORPHAN-WT" "ORPHAN-WT" || bad "unreadable parent" "rc=$rc out=$OUT"

# Truncated worktree list -> exit 3 + UNREACHABLE
FX4T="$ROOT/fx4t"; mkdir -p "$FX4T"
cp "$FX1/hosts.json" "$FX4T/hosts.json"
cp "$FX1/repos-local.json" "$FX4T/repos-local.json"
cp "$FX1/repos-mac-1.json" "$FX4T/repos-mac-1.json"
cp "$FX1/wl-local.json" "$FX4T/wl-local.json"
echo '{"ok":true,"result":{"truncated":true,"totalCount":99,"worktrees":[]}}' > "$FX4T/wl-mac-1.json"
cp "$FX1/tl-local.json" "$FX4T/tl-local.json"
cp "$FX1/tl-mac-1.json" "$FX4T/tl-mac-1.json"
cp "$FX1/show-"* "$FX4T/"
OUT="$(run_check "$FX4T")"; rc=$?
[ "$rc" -eq 3 ] && has "truncated worktree list prints UNREACHABLE mac-1 and exits 3" "UNREACHABLE mac-1 worktree-list-truncated" || bad "trunc wl" "rc=$rc out=$OUT"

# Truncated terminal list -> exit 3 + UNREACHABLE
FX4TL="$ROOT/fx4tl"; mkdir -p "$FX4TL"
cp "$FX1/hosts.json" "$FX4TL/hosts.json"
cp "$FX1/repos-local.json" "$FX4TL/repos-local.json"
cp "$FX1/repos-mac-1.json" "$FX4TL/repos-mac-1.json"
cp "$FX1/wl-local.json" "$FX4TL/wl-local.json"
cp "$FX1/wl-mac-1.json" "$FX4TL/wl-mac-1.json"
cp "$FX1/tl-local.json" "$FX4TL/tl-local.json"
echo '{"ok":true,"result":{"truncated":true,"totalCount":10,"terminals":[]}}' > "$FX4TL/tl-mac-1.json"
cp "$FX1/show-"* "$FX4TL/"
OUT="$(run_check "$FX4TL")"; rc=$?
[ "$rc" -eq 3 ] && has "truncated terminal list prints UNREACHABLE mac-1 and exits 3" "UNREACHABLE mac-1 terminal-list-truncated" || bad "trunc tl" "rc=$rc out=$OUT"

# A list with exactly its row limit and neither `truncated` nor `totalCount` may be cut: never read as whole (#235)
for key in wl tl; do
  FX4Z="$ROOT/fx4z-$key"; mkdir -p "$FX4Z"; cp -R "$FX4TL/." "$FX4Z/"; cp "$FX1/tl-mac-1.json" "$FX4Z/tl-mac-1.json"; cp "$FX1/wl-mac-1.json" "$FX4Z/wl-mac-1.json"
  field=worktrees; name=worktree; [ "$key" = wl ] || { field=terminals; name=terminal; }
  jq -cn --arg f "$field" '{ok:true,result:{($f):[range(10000) | {id:"r\(.)", path:"/elsewhere/w\(.)", worktreeId:"r::\(.)"}]}}' > "$FX4Z/$key-mac-1.json"
  OUT="$(run_check "$FX4Z")"; rc=$?
  [ "$rc" -eq 3 ] && has "$name list of exactly 10000 rows with no count: cut" "UNREACHABLE mac-1 $name-list-truncated" || bad "full $name list" "rc=$rc out=$(head -c 300 <<<"$OUT")"
  jq -c '.result.truncated = false' "$FX4Z/$key-mac-1.json" > "$FX4Z/x" && mv "$FX4Z/x" "$FX4Z/$key-mac-1.json"
  OUT="$(run_check "$FX4Z")"
  hasnt "...and with truncated false it is whole" "$name-list-truncated"
done

# Failed host list -> exit 3 + UNREACHABLE host-list
FX4H="$ROOT/fx4h"; mkdir -p "$FX4H"
echo '1' > "$FX4H/hosts.rc"; echo '{}' > "$FX4H/hosts.json"
OUT="$(run_check "$FX4H")"; rc=$?
[ "$rc" -eq 3 ] && has "failed host list prints UNREACHABLE host-list and exits 3" "UNREACHABLE host-list" || bad "failed hosts" "rc=$rc out=$OUT"

echo "--- 5. cm_timeout bounds hung CLI calls"
FX5="$ROOT/fx5"; mkdir -p "$FX5"
cp "$FX1/hosts.json" "$FX5/hosts.json"
cp "$FX1/repos-local.json" "$FX5/repos-local.json"
cp "$FX1/repos-mac-1.json" "$FX5/repos-mac-1.json"
cp "$FX1/wl-local.json" "$FX5/wl-local.json"
cp "$FX1/wl-mac-1.json" "$FX5/wl-mac-1.json"
cp "$FX1/tl-local.json" "$FX5/tl-local.json"
cp "$FX1/tl-mac-1.json" "$FX5/tl-mac-1.json"
cp "$FX1/show-"* "$FX5/"
OUT="$(CM_HOST_TIMEOUT=1 STUB_SLEEP_WL_ENV=mac-1 STUB_SLEEP_WL=3 run_check "$FX5")"; rc=$?
[ "$rc" -eq 3 ] && has "hung worktree list timed out by cm_timeout -> UNREACHABLE mac-1" "UNREACHABLE mac-1" || bad "timeout wl" "rc=$rc out=$OUT"

OUT="$(CM_HOST_TIMEOUT=1 STUB_SLEEP_SHOW_KEY=r1___home_u_plugly_workspaces_alpha_dev-sweeper STUB_SLEEP_SHOW=3 run_check "$FX5")"; rc=$?
[ "$rc" -eq 1 ] && has "hung worktree show timed out by cm_timeout -> UNKNOWN-WT (ERR)" "UNKNOWN-WT local acme/alpha/dev-sweeper (ERR)" || bad "timeout show" "rc=$rc out=$OUT"

echo "--- 6. unresolved/ambiguous root fails closed (exit 3, ROOT-UNRESOLVED, no ORPHAN-WT)"
FX6="$ROOT/fx6"; mkdir -p "$FX6"
cp "$FX2/hosts.json" "$FX6/hosts.json"
cp "$FX2/repos-local.json" "$FX6/repos-local.json"
cp "$FX2/repos-mac-1.json" "$FX6/repos-mac-1.json"
cat > "$FX6/wl-local.json" <<'JSON'
{"ok":true,"result":{"installationId":"inst-local","worktrees":[
  {"id":"r1::/home/u/plugly/workspaces/alpha/missing-cm","repoId":"r1","path":"/home/u/plugly/workspaces/alpha/missing-cm","isMainWorktree":false,"isArchived":true},
  {"id":"r1::/home/u/plugly/workspaces/alpha/unparented-task","repoId":"r1","path":"/home/u/plugly/workspaces/alpha/unparented-task","isMainWorktree":false}
]}}
JSON
cat > "$FX6/wl-mac-1.json" <<'JSON'
{"ok":true,"result":{"installationId":"inst-mac-1","worktrees":[
  {"id":"r2::/home/u/plugly/workspaces/alpha/missing-cm","repoId":"r2","path":"/home/u/plugly/workspaces/alpha/missing-cm","isMainWorktree":false},
  {"id":"r2::/Users/u/plugly/workspaces/beta/unparented-remote","repoId":"r2","path":"/Users/u/plugly/workspaces/beta/unparented-remote","isMainWorktree":false}
]}}
JSON
echo '{"ok":true,"result":{"terminals":[]}}' > "$FX6/tl-local.json"
echo '{"ok":true,"result":{"terminals":[]}}' > "$FX6/tl-mac-1.json"
echo '{"ok":true,"result":{"worktree":{"parentWorktreeId":null}}}' > "$FX6/show-r1___home_u_plugly_workspaces_alpha_unparented-task.json"
echo '{"ok":true,"result":{"worktree":{"parentWorktreeId":null}}}' > "$FX6/show-r2___home_u_plugly_workspaces_alpha_missing-cm.json"
echo '{"ok":true,"result":{"worktree":{"parentWorktreeId":null}}}' > "$FX6/show-r2___Users_u_plugly_workspaces_beta_unparented-remote.json"
OUT="$(CM_SELF_HOST=local CM_SELF_PATH=/home/u/plugly/workspaces/alpha/missing-cm run_check "$FX6")"; rc=$?
[ "$rc" -eq 3 ] && ok "unresolved root (missing self_path on self_host) exits 3" || bad "unresolved root exit" "rc=$rc out=$OUT"
has "unresolved root prints ROOT-UNRESOLVED <self_host> <self_path>" "ROOT-UNRESOLVED local /home/u/plugly/workspaces/alpha/missing-cm"
hasnt "unresolved root prints no ORPHAN-WT" "ORPHAN-WT"
hasnt "unresolved root prints no UNKNOWN-WT" "UNKNOWN-WT"

OUT="$(CM_SELF_HOST=missing-host CM_SELF_PATH=/home/u/plugly/workspaces/alpha/alpha-cm-1 run_check "$FX2")"; rc=$?
[ "$rc" -eq 3 ] && ok "unresolved root (missing self_host) exits 3" || bad "missing self_host exit" "rc=$rc out=$OUT"
has "missing self_host prints ROOT-UNRESOLVED <self_host> <self_path>" "ROOT-UNRESOLVED missing-host /home/u/plugly/workspaces/alpha/alpha-cm-1"
hasnt "missing self_host prints no ORPHAN-WT" "ORPHAN-WT"

FX6A="$ROOT/fx6a"; mkdir -p "$FX6A"
cp "$FX1/hosts.json" "$FX6A/hosts.json"
cp "$FX1/repos-local.json" "$FX6A/repos-local.json"
cp "$FX1/repos-mac-1.json" "$FX6A/repos-mac-1.json"
cat > "$FX6A/wl-local.json" <<'JSON'
{"ok":true,"result":{"installationId":"inst-local","worktrees":[
  {"id":"r1::/home/u/plugly/workspaces/alpha/alpha-cm-1","repoId":"r1","path":"/home/u/plugly/workspaces/alpha/alpha-cm-1","isMainWorktree":false},
  {"id":"r1::/home/u/plugly/workspaces/alpha/copy/alpha-cm-1","repoId":"r1","path":"/home/u/plugly/workspaces/alpha/copy/alpha-cm-1","isMainWorktree":false},
  {"id":"r1::/home/u/plugly/workspaces/alpha/unparented-task","repoId":"r1","path":"/home/u/plugly/workspaces/alpha/unparented-task","isMainWorktree":false}
]}}
JSON
echo '{"ok":true,"result":{"installationId":"inst-mac-1","worktrees":[]}}' > "$FX6A/wl-mac-1.json"
echo '{"ok":true,"result":{"terminals":[]}}' > "$FX6A/tl-local.json"
echo '{"ok":true,"result":{"terminals":[]}}' > "$FX6A/tl-mac-1.json"
OUT="$(CM_SELF_HOST=local CM_SELF_PATH="" CM_SELF_WORKTREE=alpha-cm-1 run_check "$FX6A")"; rc=$?
[ "$rc" -eq 3 ] && ok "ambiguous root exits 3" || bad "ambiguous root exit" "rc=$rc out=$OUT"
has "ambiguous root prints UNREACHABLE ambiguous-root-worktree" "UNREACHABLE local ambiguous-root-worktree"
has "ambiguous root prints ROOT-UNRESOLVED" "ROOT-UNRESOLVED local alpha-cm-1"
hasnt "ambiguous root prints no ORPHAN-WT" "ORPHAN-WT"

# self_host given by its fleet name resolves to `local` when this machine answers as that name (hostname stub below)
printf '#!/bin/sh\necho claude-hetzner\n' > "$BIN/hostname"; chmod +x "$BIN/hostname"
OUT="$(CM_SELF_HOST=claude-hetzner run_check "$FX1")"; rc=$?
[ "$rc" -eq 0 ] && ok "self_host named by hostname resolves to local (exit 0)" || bad "self_host hostname exit" "rc=$rc out=$OUT"
hasnt "self_host named by hostname prints no ROOT-UNRESOLVED" "ROOT-UNRESOLVED"
OUT="$(CM_SELF_HOST=other-host run_check "$FX1")"; rc=$?
[ "$rc" -eq 3 ] && ok "self_host naming a different machine still fails closed (exit 3)" || bad "other self_host exit" "rc=$rc out=$OUT"
# the name may come from hosts.per_host.<h>.hostname instead (the stub answers "claude", not the fleet name)
printf '#!/bin/sh\necho claude\n' > "$BIN/hostname"
sed 's/^hosts: { home: local }$/hosts: { home: local, per_host: { claude-hetzner: { hostname: claude } } }/' "$ROOT/config.yaml" > "$ROOT/config-ph.yaml"
OUT="$(TEST_CFG="$ROOT/config-ph.yaml" CM_SELF_HOST=claude-hetzner run_check "$FX1")"; rc=$?
[ "$rc" -eq 0 ] && ok "self_host named by hosts.per_host.<h>.hostname resolves to local (exit 0)" || bad "per_host hostname exit" "rc=$rc out=$OUT"
OUT="$(CM_SELF_HOST=claude-hetzner run_check "$FX1")"; rc=$?
[ "$rc" -eq 3 ] && ok "the same name with no per_host hostname still fails closed (exit 3)" || bad "unnamed per_host exit" "rc=$rc out=$OUT"
printf '#!/bin/sh\necho box\n' > "$BIN/hostname"

echo "--- 7. usage errors"
OUT="$(run_check "$FX1" --bogus)"; rc=$?
[ "$rc" -eq 2 ] && ok "unknown flag exits 2" || bad "unknown flag exit" "rc=$rc"

echo "--- 8. P1: canonical owner/repo scope + exclude_repo_patterns (foreign clones & excluded repos ignored)"
FX8="$ROOT/fx8"; mkdir -p "$FX8"
cp "$FX1/hosts.json" "$FX8/hosts.json"
cp "$FX1/repos-mac-1.json" "$FX8/repos-mac-1.json"
cp "$FX1/wl-mac-1.json" "$FX8/wl-mac-1.json"
cp "$FX1/tl-mac-1.json" "$FX8/tl-mac-1.json"
cp "$FX1/show-"* "$FX8/"
cat > "$FX8/repos-local.json" <<'JSON'
{"ok":true,"result":{"repos":[
  {"id":"r1","displayName":"alpha","path":"/home/u/code/alpha","gitRemoteIdentity":{"canonicalKey":"github.com/acme/alpha","remoteUrl":"https://github.com/acme/alpha.git"}},
  {"id":"r_foreign","displayName":"alpha","path":"/home/u/code/foreign-alpha","gitRemoteIdentity":{"canonicalKey":"github.com/other-owner/alpha","remoteUrl":"https://github.com/other-owner/alpha.git"}},
  {"id":"r_excl","displayName":"mirror-alpha","path":"/home/u/code/mirror-alpha","gitRemoteIdentity":{"canonicalKey":"github.com/acme/mirror-alpha","remoteUrl":"https://github.com/acme/mirror-alpha.git"}}
]}}
JSON
cat > "$FX8/wl-local.json" <<'JSON'
{"ok":true,"result":{"installationId":"inst-local","worktrees":[
  {"id":"r1::/home/u/plugly/workspaces/alpha/alpha-cm-1","instanceId":"inst-cm-1","repoId":"r1","path":"/home/u/plugly/workspaces/alpha/alpha-cm-1","isMainWorktree":false},
  {"id":"r1::/home/u/plugly/workspaces/alpha/dev-sweeper","instanceId":"inst-dev-1","repoId":"r1","path":"/home/u/plugly/workspaces/alpha/dev-sweeper","isMainWorktree":false,"parentWorktreeId":"r1::/home/u/plugly/workspaces/alpha/alpha-cm-1"},
  {"id":"r_foreign::/home/u/plugly/workspaces/alpha/foreign-wt","instanceId":"inst-for-1","repo":"alpha","repoId":"r_foreign","path":"/home/u/plugly/workspaces/alpha/foreign-wt","isMainWorktree":false},
  {"id":"r_foreign::/home/u/code/foreign-alpha","instanceId":"inst-for-m","repo":"alpha","repoId":"r_foreign","path":"/home/u/code/foreign-alpha","isMainWorktree":true},
  {"id":"r_excl::/home/u/plugly/workspaces/mirror-alpha/excl-wt","instanceId":"inst-exc-1","repo":"mirror-alpha","repoId":"r_excl","path":"/home/u/plugly/workspaces/mirror-alpha/excl-wt","isMainWorktree":false}
]}}
JSON
cat > "$FX8/tl-local.json" <<'JSON'
{"ok":true,"result":{"terminals":[
  {"handle":"term_foreign_main","worktreeId":"r_foreign::/home/u/code/foreign-alpha","worktreePath":"/home/u/code/foreign-alpha","ptyId":"pty-fm","connected":true,"writable":true}
]}}
JSON
OUT="$(CM_ORPHAN_REPOS="alpha mirror-alpha" CM_EXCLUDE_REPOS="mirror-*" CM_PATH_MATCH="/workspaces/alpha/" run_check "$FX8")"; rc=$?
[ "$rc" -eq 0 ] && ok "foreign same-named repo and excluded repo ignored (exit 0)" || bad "canonical scope" "rc=$rc out=$OUT"
hasnt "foreign clone not flagged ORPHAN-WT" "foreign-wt"
hasnt "foreign main checkout not flagged ROOT-TERM" "term_foreign_main"
hasnt "excluded repo not flagged ORPHAN-WT" "excl-wt"

echo "--- 9. P1: cross-store parent matching requires unique (installationId, instanceId)"
FX9="$ROOT/fx9"; mkdir -p "$FX9"
cp "$ROOT/hosts-noign.json" "$FX9/hosts.json"
cp "$FX1/repos-local.json" "$FX9/repos-local.json"
cp "$FX1/repos-mac-1.json" "$FX9/repos-mac-1.json"
cp "$FX1/tl-local.json" "$FX9/tl-local.json"
cp "$FX1/tl-mac-1.json" "$FX9/tl-mac-1.json"
cp "$FX1/wl-mac-1.json" "$FX9/wl-mac-1.json"
cp "$FX1/show-"* "$FX9/"
# Parent recreated at the SAME workspaceKey / path with a NEW instanceId (inst-dev-v2 != inst-dev-1).
sed 's/"inst-dev-1"/"inst-dev-v2"/' "$FX1/wl-local.json" > "$FX9/wl-local.json"
OUT="$(run_check "$FX9")"; rc=$?
[ "$rc" -eq 1 ] && has "recreated parent (same key, new instanceId) rejected as MISSING-PARENT" "ORPHAN-WT mac-1 acme/beta/worker-1 (MISSING-PARENT)" || bad "stale instanceId" "rc=$rc out=$OUT"

# Same instanceId on a host with a DIFFERENT installationId must also fail.
FX9B="$ROOT/fx9b"; mkdir -p "$FX9B"
cp "$ROOT/hosts-noign.json" "$FX9B/hosts.json"
cp "$FX1/repos-local.json" "$FX9B/repos-local.json"
cp "$FX1/repos-mac-1.json" "$FX9B/repos-mac-1.json"
cp "$FX1/tl-local.json" "$FX9B/tl-local.json"
cp "$FX1/tl-mac-1.json" "$FX9B/tl-mac-1.json"
cp "$FX1/wl-mac-1.json" "$FX9B/wl-mac-1.json"
cp "$FX1/show-"* "$FX9B/"
sed 's/"inst-local"/"inst-local-reinstalled"/' "$FX1/wl-local.json" > "$FX9B/wl-local.json"
OUT="$(run_check "$FX9B")"; rc=$?
[ "$rc" -eq 1 ] && has "mismatched installationId (same instanceId) rejected as MISSING-PARENT" "ORPHAN-WT mac-1 acme/beta/worker-1 (MISSING-PARENT)" || bad "stale installationId" "rc=$rc out=$OUT"

echo "--- 10. P2: host list skips SSH targets and preserves environment names with spaces"
FX10="$ROOT/fx10"; mkdir -p "$FX10"
cat > "$FX10/hosts.json" <<'JSON'
{"ok":true,"result":{"hosts":[
  {"kind":"local","name":"this machine","id":"local"},
  {"kind":"ssh","name":"ssh box","id":"ssh-1"},
  {"kind":"environment","name":"Mac Studio","id":"env-mac-studio"}
]}}
JSON
cp "$FX1/repos-local.json" "$FX10/repos-local.json"
cp "$FX1/repos-mac-1.json" "$FX10/repos-Mac Studio.json"
cp "$FX1/wl-local.json" "$FX10/wl-local.json"
sed 's/"inst-mac-1"/"inst-mac-studio"/' "$FX1/wl-mac-1.json" > "$FX10/wl-Mac Studio.json"
cp "$FX1/tl-local.json" "$FX10/tl-local.json"
cp "$FX1/tl-mac-1.json" "$FX10/tl-Mac Studio.json"
cp "$FX1/show-"* "$FX10/"
OUT="$(run_check "$FX10")"; rc=$?
[ "$rc" -eq 0 ] && ok "SSH target skipped and spaced env name passes (exit 0)" || bad "hosts spaces/ssh" "rc=$rc out=$OUT"
if grep -qxF $'worktree ps\tMac Studio' "$FX10/env-calls.log" && ! grep -qF "ssh box" "$FX10/env-calls.log"; then
  ok "Mac Studio sent unsplit and ssh box never sent to --environment"
else
  bad "host list env calls" "$(cat "$FX10/env-calls.log")"
fi

echo "--- 11. P2: hostScope.omittedHostIds reports UNREACHABLE (exit 3)"
FX11="$ROOT/fx11"; mkdir -p "$FX11"
cp "$FX1/hosts.json" "$FX11/hosts.json"
cp "$FX1/repos-local.json" "$FX11/repos-local.json"
cp "$FX1/repos-mac-1.json" "$FX11/repos-mac-1.json"
cp "$FX1/wl-mac-1.json" "$FX11/wl-mac-1.json"
cp "$FX1/tl-local.json" "$FX11/tl-local.json"
cp "$FX1/tl-mac-1.json" "$FX11/tl-mac-1.json"
cp "$FX1/show-"* "$FX11/"
sed 's/"installationId":"inst-local",/"installationId":"inst-local","hostScope":{"hostIds":["local"],"omittedHostIds":["ssh:offline-box"]},/' "$FX1/wl-local.json" > "$FX11/wl-local.json"
OUT="$(run_check "$FX11")"; rc=$?
[ "$rc" -eq 3 ] && has "omitted ssh host in hostScope prints UNREACHABLE and exits 3" "UNREACHABLE local" || bad "omittedHostIds ssh" "rc=$rc out=$OUT"

# runtime:<known-env-id> in omittedHostIds (already queried directly) must NOT fail.
FX11B="$ROOT/fx11b"; mkdir -p "$FX11B"
cp "$FX1/hosts.json" "$FX11B/hosts.json"
cp "$FX1/repos-local.json" "$FX11B/repos-local.json"
cp "$FX1/repos-mac-1.json" "$FX11B/repos-mac-1.json"
cp "$FX1/wl-mac-1.json" "$FX11B/wl-mac-1.json"
cp "$FX1/tl-local.json" "$FX11B/tl-local.json"
cp "$FX1/tl-mac-1.json" "$FX11B/tl-mac-1.json"
cp "$FX1/show-"* "$FX11B/"
sed 's/"installationId":"inst-local",/"installationId":"inst-local","hostScope":{"hostIds":["local"],"omittedHostIds":["runtime:env-mac-1"]},/' "$FX1/wl-local.json" > "$FX11B/wl-local.json"
OUT="$(run_check "$FX11B")"; rc=$?
[ "$rc" -eq 0 ] && ok "runtime:<known-env-id> in hostScope.omittedHostIds does not false-fail" || bad "omittedHostIds runtime" "rc=$rc out=$OUT"

# A cross-store parent that no host answers to, while a server was left out through health.ignore_hosts, is parent-unverified,
# not a missing parent: the row must not ask for a new parent, and each such worktree gets its own line with its host and label,
# never a server id named as if it were known (#384).
FX11C="$ROOT/fx11c"; mkdir -p "$FX11C"
cp "$ROOT/hosts-noign.json" "$FX11C/hosts.json"
cp "$FX1/repos-local.json" "$FX11C/repos-local.json"
cp "$FX1/repos-mac-1.json" "$FX11C/repos-mac-1.json"
cat > "$FX11C/wl-mac-1.json" <<'JSON'
{"ok":true,"result":{"installationId":"inst-mac-1","worktrees":[
  {"id":"r2::/Users/u/plugly/workspaces/beta/worker-1","instanceId":"inst-w-1","repoId":"r2","path":"/Users/u/plugly/workspaces/beta/worker-1","isMainWorktree":false},
  {"id":"r2::/Users/u/plugly/workspaces/beta/worker-2","instanceId":"inst-w-2","repoId":"r2","path":"/Users/u/plugly/workspaces/beta/worker-2","isMainWorktree":false}
]}}
JSON
cp "$FX1/tl-local.json" "$FX11C/tl-local.json"
cp "$FX1/tl-mac-1.json" "$FX11C/tl-mac-1.json"
cp "$FX1/show-"* "$FX11C/"
cp "$FX1/show-r2___Users_u_plugly_workspaces_beta_worker-1.json" "$FX11C/show-r2___Users_u_plugly_workspaces_beta_worker-2.json"
sed -e 's/"inst-local"/"inst-local-reinstalled"/' -e 's/"installationId":"inst-local-reinstalled",/"installationId":"inst-local-reinstalled","hostScope":{"hostIds":["local"],"omittedHostIds":["runtime:0a1b2c3d-0000-4000-8000-000000000001"]},/' "$FX1/wl-local.json" > "$FX11C/wl-local.json"
sed 's/ignore_hosts: \[dup-host\]/ignore_hosts: [dup-host, "0a1b2c3d-0000-4000-8000-000000000001"]/' "$ROOT/config.yaml" > "$ROOT/config-ign.yaml"
OUT="$(TEST_CFG="$ROOT/config-ign.yaml" run_check "$FX11C")"; rc=$?
hasnt "unknown cross parent with an ignored server left out is not MISSING-PARENT" "acme/beta/worker-1 (MISSING-PARENT)"
has "unknown cross parent with an ignored server left out: one line with host and label" "UNVERIFIED-WT mac-1 acme/beta/worker-1 (parent-unverified)"
has "a second worktree with an unverifiable parent gets its own line" "UNVERIFIED-WT mac-1 acme/beta/worker-2 (parent-unverified)"
hasnt "no server id is named as if it were known" "0a1b2c3d-0000-4000-8000-000000000001"
[ "$rc" -eq 3 ] && ok "parent-unverified on an ignored server still exits 3 (unknown, never clean)" || bad "ignored parent rc" "rc=$rc out=$OUT"
# Same tree, nothing left out and no ignored host listed: still a missing parent.
OUT="$(TEST_CFG="$ROOT/config-ign.yaml" run_check "$FX9B")"; rc=$?
[ "$rc" -eq 1 ] && has "no ignored server and no ignored host: still MISSING-PARENT" "ORPHAN-WT mac-1 acme/beta/worker-1 (MISSING-PARENT)" || bad "control missing parent" "rc=$rc out=$OUT"
# A server that IS in the host list and is ignored (dup-host) is read as left out too: the parent may sit there.
FX11D="$ROOT/fx11d"; mkdir -p "$FX11D"
cp "$FX9B/"* "$FX11D/"
cp "$FX1/hosts.json" "$FX11D/hosts.json"
cp "$FX1/wl-dup-host.json" "$FX11D/wl-dup-host.json" 2>/dev/null || true
OUT="$(run_check "$FX11D")"; rc=$?
hasnt "ignored listed host: not MISSING-PARENT" "acme/beta/worker-1 (MISSING-PARENT)"
has "ignored listed host: parent-unverified line with host and label" "UNVERIFIED-WT mac-1 acme/beta/worker-1 (parent-unverified)"
[ "$rc" -eq 3 ] && ok "ignored listed host: exit 3" || bad "ignored listed host rc" "rc=$rc out=$OUT"
# An ignored server left out of only the TERMINAL list, or only the REPO list, hides no worktree: the missing parent is still a
# missing parent (ORPHAN-WT, exit 1), never UNVERIFIED-WT. Only a gap in the worktree list may turn it unverified (#384).
OMIT='{"hostIds":["local"],"omittedHostIds":["runtime:0a1b2c3d-0000-4000-8000-000000000001"]}'
FX11E="$ROOT/fx11e"; mkdir -p "$FX11E"; cp "$FX11C/"* "$FX11E/"
sed -e 's/"inst-local"/"inst-local-reinstalled"/' "$FX1/wl-local.json" > "$FX11E/wl-local.json"
jq --argjson hs "$OMIT" '.result.hostScope = $hs' "$FX1/tl-local.json" > "$FX11E/tl-local.json"
OUT="$(TEST_CFG="$ROOT/config-ign.yaml" run_check "$FX11E")"; rc=$?
hasnt "ignored server left out of the terminal list only: not parent-unverified" "UNVERIFIED-WT"
[ "$rc" -eq 1 ] && has "terminal list gap only: still a missing parent" "ORPHAN-WT mac-1 acme/beta/worker-1 (MISSING-PARENT)" || bad "terminal-list gap rc" "rc=$rc out=$OUT"
FX11F="$ROOT/fx11f"; mkdir -p "$FX11F"; cp "$FX11C/"* "$FX11F/"
sed -e 's/"inst-local"/"inst-local-reinstalled"/' "$FX1/wl-local.json" > "$FX11F/wl-local.json"
jq --argjson hs "$OMIT" '.result.hostScope = $hs' "$FX1/repos-local.json" > "$FX11F/repos-local.json"
OUT="$(TEST_CFG="$ROOT/config-ign.yaml" run_check "$FX11F")"; rc=$?
hasnt "ignored server left out of the repo list only: not parent-unverified" "UNVERIFIED-WT"
[ "$rc" -eq 1 ] && has "repo list gap only: still a missing parent" "ORPHAN-WT mac-1 acme/beta/worker-1 (MISSING-PARENT)" || bad "repo-list gap rc" "rc=$rc out=$OUT"

echo "--- 12. P2: folder workspaces (kind:folder / workspaceKind:folder-workspace / mergeRuntimeFolderWorkspace) not flagged"
FX12="$ROOT/fx12"; mkdir -p "$FX12"
cp "$FX1/hosts.json" "$FX12/hosts.json"
cp "$FX1/repos-mac-1.json" "$FX12/repos-mac-1.json"
cp "$FX1/wl-mac-1.json" "$FX12/wl-mac-1.json"
cp "$FX1/tl-mac-1.json" "$FX12/tl-mac-1.json"
cp "$FX1/show-"* "$FX12/"
cat > "$FX12/repos-local.json" <<'JSON'
{"ok":true,"result":{"repos":[
  {"id":"r1","displayName":"alpha","path":"/home/u/code/alpha","gitRemoteIdentity":{"canonicalKey":"github.com/acme/alpha","remoteUrl":"https://github.com/acme/alpha.git"}},
  {"id":"rf","displayName":"alpha","kind":"folder","path":"/home/u/notes/alpha-folder"}
]}}
JSON
cat > "$FX12/wl-local.json" <<'JSON'
{"ok":true,"result":{"installationId":"inst-local","worktrees":[
  {"id":"r1::/home/u/plugly/workspaces/alpha/alpha-cm-1","instanceId":"inst-cm-1","repoId":"r1","path":"/home/u/plugly/workspaces/alpha/alpha-cm-1","isMainWorktree":false},
  {"id":"r1::/home/u/plugly/workspaces/alpha/dev-sweeper","instanceId":"inst-dev-1","repoId":"r1","path":"/home/u/plugly/workspaces/alpha/dev-sweeper","isMainWorktree":false,"parentWorktreeId":"r1::/home/u/plugly/workspaces/alpha/alpha-cm-1"},
  {"id":"rf::/home/u/notes/alpha-folder","instanceId":"inst-fld-1","repoId":"rf","path":"/home/u/notes/alpha-folder","branch":"","head":"","isMainWorktree":true},
  {"id":"folder:fw-1","instanceId":"fw-1","workspaceKind":"folder-workspace","repoId":"rf","path":"/home/u/notes/group-folder","branch":"","isMainWorktree":false}
]}}
JSON
cat > "$FX12/tl-local.json" <<'JSON'
{"ok":true,"result":{"terminals":[
  {"handle":"term_fld_1","worktreeId":"rf::/home/u/notes/alpha-folder","worktreePath":"/home/u/notes/alpha-folder","ptyId":"pty-f1","connected":true,"writable":true},
  {"handle":"term_fld_2","worktreeId":"folder:fw-1","worktreePath":"/home/u/notes/group-folder","ptyId":"pty-f2","connected":true,"writable":true}
]}}
JSON
OUT="$(run_check "$FX12")"; rc=$?
[ "$rc" -eq 0 ] && ok "folder workspaces never flagged ROOT-TERM or ORPHAN-WT (exit 0)" || bad "folder workspace" "rc=$rc out=$OUT"
hasnt "folder workspace not ROOT-TERM" "ROOT-TERM"
hasnt "folder workspace not ORPHAN-WT" "ORPHAN-WT"

echo "--- 13. P2: verdict:unverifiable terminal not counted live from stale connected/writable flags"
FX13="$ROOT/fx13"; mkdir -p "$FX13"
cp "$FX1/hosts.json" "$FX13/hosts.json"
cp "$FX1/repos-local.json" "$FX13/repos-local.json"
cp "$FX1/repos-mac-1.json" "$FX13/repos-mac-1.json"
cp "$FX1/wl-local.json" "$FX13/wl-local.json"
cp "$FX1/wl-mac-1.json" "$FX13/wl-mac-1.json"
cp "$FX1/tl-mac-1.json" "$FX13/tl-mac-1.json"
cp "$FX1/show-"* "$FX13/"
cat > "$FX13/tl-local.json" <<'JSON'
{"ok":true,"result":{"terminals":[
  {"handle":"term_unv","worktreeId":"r1::/home/u/code/alpha","worktreePath":"/home/u/code/alpha","ptyId":"pty-unv","verdict":"unverifiable","connected":true,"writable":true}
]}}
JSON
OUT="$(run_check "$FX13")"; rc=$?
[ "$rc" -eq 0 ] && ok "verdict:unverifiable terminal ignored (exit 0)" || bad "verdict unverifiable" "rc=$rc out=$OUT"
hasnt "verdict:unverifiable not flagged ROOT-TERM" "term_unv"

echo "--- 14. P2: multi-hop local edges walked before cross-store lookup"
FX14="$ROOT/fx14"; mkdir -p "$FX14"
cp "$FX1/hosts.json" "$FX14/hosts.json"
cp "$FX1/repos-local.json" "$FX14/repos-local.json"
cp "$FX1/repos-mac-1.json" "$FX14/repos-mac-1.json"
cp "$FX1/wl-local.json" "$FX14/wl-local.json"
cp "$FX1/tl-local.json" "$FX14/tl-local.json"
cp "$FX1/tl-mac-1.json" "$FX14/tl-mac-1.json"
cp "$FX1/show-"* "$FX14/"
# child -> (show) mid1 -> (list parentWorktreeId) mid2 -> (show crossStoreLineage) local/dev-sweeper -> alpha-cm-1
cat > "$FX14/wl-mac-1.json" <<'JSON'
{"ok":true,"result":{"installationId":"inst-mac-1","worktrees":[
  {"id":"r2::/Users/u/plugly/workspaces/beta/mid2","instanceId":"inst-mid2","repoId":"r2","path":"/Users/u/plugly/workspaces/beta/mid2","isMainWorktree":false},
  {"id":"r2::/Users/u/plugly/workspaces/beta/mid1","instanceId":"inst-mid1","repoId":"r2","path":"/Users/u/plugly/workspaces/beta/mid1","isMainWorktree":false,"parentWorktreeId":"r2::/Users/u/plugly/workspaces/beta/mid2"},
  {"id":"r2::/Users/u/plugly/workspaces/beta/child","instanceId":"inst-child","repoId":"r2","path":"/Users/u/plugly/workspaces/beta/child","isMainWorktree":false}
]}}
JSON
echo '{"ok":true,"result":{"worktree":{"parentWorktreeId":"r2::/Users/u/plugly/workspaces/beta/mid1"}}}' > "$FX14/show-r2___Users_u_plugly_workspaces_beta_child.json"
echo '{"ok":true,"result":{"worktree":{"parentWorktreeId":"r2::/Users/u/plugly/workspaces/beta/mid2"}}}' > "$FX14/show-r2___Users_u_plugly_workspaces_beta_mid1.json"
echo '{"ok":true,"result":{"worktree":{"parentWorktreeId":null,"crossStoreLineage":{"parent":{"installationId":"inst-local","workspaceKey":"worktree:r1::/home/u/plugly/workspaces/alpha/dev-sweeper","instanceId":"inst-dev-1"}}}}}' > "$FX14/show-r2___Users_u_plugly_workspaces_beta_mid2.json"
OUT="$(run_check "$FX14")"; rc=$?
[ "$rc" -eq 0 ] && ok "multi-hop local+cross-store chain resolves without BROKEN-CHAIN (exit 0)" || bad "multi-hop chain" "rc=$rc out=$OUT"

echo "--- 15. P2: CM_ORPHAN_BUDGET bounds overall runtime on hung shows (exit 3)"
FX15="$ROOT/fx15"; mkdir -p "$FX15"
cp "$FX1/hosts.json" "$FX15/hosts.json"
cp "$FX1/repos-local.json" "$FX15/repos-local.json"
cp "$FX1/repos-mac-1.json" "$FX15/repos-mac-1.json"
cp "$FX1/wl-local.json" "$FX15/wl-local.json"
cp "$FX1/tl-local.json" "$FX15/tl-local.json"
cp "$FX1/tl-mac-1.json" "$FX15/tl-mac-1.json"
cat > "$FX15/wl-mac-1.json" <<'JSON'
{"ok":true,"result":{"installationId":"inst-mac-1","worktrees":[
  {"id":"r2::/Users/u/plugly/workspaces/beta/w1","repoId":"r2","path":"/Users/u/plugly/workspaces/beta/w1","isMainWorktree":false},
  {"id":"r2::/Users/u/plugly/workspaces/beta/w2","repoId":"r2","path":"/Users/u/plugly/workspaces/beta/w2","isMainWorktree":false},
  {"id":"r2::/Users/u/plugly/workspaces/beta/w3","repoId":"r2","path":"/Users/u/plugly/workspaces/beta/w3","isMainWorktree":false},
  {"id":"r2::/Users/u/plugly/workspaces/beta/w4","repoId":"r2","path":"/Users/u/plugly/workspaces/beta/w4","isMainWorktree":false}
]}}
JSON
t0=$(date +%s)
OUT="$(CM_ORPHAN_BUDGET=2 CM_HOST_TIMEOUT=1 STUB_SLEEP_SHOW_KEY="*" STUB_SLEEP_SHOW=2 run_check "$FX15")"; rc=$?
t1=$(date +%s)
[ "$rc" -eq 3 ] && has "overall budget expiry exits 3 with UNREACHABLE" "UNREACHABLE" || bad "budget exit" "rc=$rc out=$OUT"
[ "$((t1 - t0))" -le 6 ] && ok "overall budget bounded runtime ($((t1 - t0))s <= 6s)" || bad "budget runtime" "$((t1 - t0))s"

echo "--- 16. P1: remote spawn recipe in SKILL.md & lanes.md uses id:<id> + --parent-environment local, never active"
RECIPE="$(awk '/^## Spawn recipe/{f=1;next} f&&/^```bash/{g=1;next} g&&/^```/{exit} g{print}' "$SKILL/SKILL.md")"
if grep -q -- '--parent-environment local' <<<"$RECIPE" && grep -q -- '--parent-worktree "id:\$PARENT_ID"' <<<"$RECIPE" \
   && ! grep -q -- '--parent-worktree active' <<<"$(grep -E 'worktree create \$ENV' <<<"$RECIPE")"; then
  ok "SKILL.md Spawn recipe never passes --parent-worktree active on \$ENV and uses id:\$PARENT_ID + --parent-environment local"
else
  bad "SKILL.md Spawn recipe remote parent flags" "$RECIPE"
fi
if grep -q -- '--parent-environment local' "$SKILL/references/lanes.md"; then
  ok "references/lanes.md documents --parent-environment local for remote spawns"
else
  bad "references/lanes.md missing --parent-environment local"
fi

echo "--- 17. #235: deferred hardening (hostScope, narrowed hosts, identity, provider, allowlist, Windows paths, root terminals, bad replies)"
HS_OK='{"hostIds":["local"],"omittedHostIds":[]}'
ROOTWT='{"id":"root-1","instanceId":"i-root","repoId":"r1","path":"/home/u/plugly/workspaces/alpha/alpha-cm-1","isMainWorktree":false}'
mkfx() { # mkfx <dir>: one local host, repo alpha with an identity, no terminals
  mkdir -p "$1"
  echo '{"ok":true,"result":{"hosts":[{"kind":"local","name":"this machine"}]}}' > "$1/hosts.json"
  echo '{"ok":true,"result":{"repos":[{"id":"r1","displayName":"alpha","path":"/home/u/code/alpha","gitRemoteIdentity":{"canonicalKey":"github.com/acme/alpha"}}]}}' > "$1/repos-local.json"
  echo '{"ok":true,"result":{"terminals":[]}}' > "$1/tl-local.json"
}
mkps() { # mkps <dir> <json array of extra worktrees> [hostScope json | none] [installationId | none]
  local hs="${3:-$HS_OK}" inst="${4:-inst-local}"
  jq -n --argjson root "$ROOTWT" --argjson x "$2" --arg hs "$hs" --arg inst "$inst" \
    '{ok:true,result:({worktrees:([$root] + $x)} + (if $hs == "none" then {} else {hostScope:($hs | fromjson)} end) + (if $inst == "none" then {} else {installationId:$inst} end))}' > "$1/ps-local.json"
}
wt() { # wt <id> [parent id] -> a worktree row of repo r1 under the plugly workspaces
  jq -nc --arg id "$1" --arg par "${2:-}" '{id:$id,instanceId:("i-"+$id),repoId:"r1",path:("/home/u/plugly/workspaces/alpha/"+$id),isMainWorktree:false} + (if $par != "" then {parentWorktreeId:$par} else {} end)'
}
show_none() { echo '{"ok":true,"result":{"worktree":{"parentWorktreeId":null}}}' > "$1/show-$2.json"; }
cfg_with() { sed -e "$1" "$ROOT/config.yaml" > "$ROOT/$2"; }

# an empty hostIds, or a hostScope that is no object, is a reply that read nothing for certain: UNREACHABLE. No hostScope at all is still accepted (an older CLI)
FX20="$ROOT/fx20"; mkfx "$FX20"; show_none "$FX20" wt-a
mkps "$FX20" "[$(wt wt-a)]" '{"hostIds":[],"omittedHostIds":[]}'
OUT="$(run_check "$FX20")"; rc=$?
[ "$rc" -eq 3 ] && has "empty hostScope.hostIds is unverifiable, UNREACHABLE" "UNREACHABLE local" || bad "empty hostIds" "rc=$rc out=$OUT"
mkps "$FX20" "[$(wt wt-a)]" '"all"'
OUT="$(run_check "$FX20")"; rc=$?
[ "$rc" -eq 3 ] && has "a hostScope that is no object is UNREACHABLE" "UNREACHABLE local" || bad "string hostScope" "rc=$rc out=$OUT"
mkps "$FX20" "[$(wt wt-a)]" none
OUT="$(run_check "$FX20")"; rc=$?
[ "$rc" -eq 1 ] && has "no hostScope at all is still read (older CLI)" "ORPHAN-WT local acme/alpha/wt-a (NONE)" || bad "absent hostScope" "rc=$rc out=$OUT"

# CM_ENVS narrowing leaves a runtime host unread: a parent that only that host's installation could hold is parent-unverified, not missing
FX21="$ROOT/fx21"; mkfx "$FX21"
mkps "$FX21" "[$(wt wt-b)]" '{"hostIds":["local"],"omittedHostIds":["runtime:env-mac-1"]}'
echo '{"ok":true,"result":{"worktree":{"parentWorktreeId":null,"crossStoreLineage":{"parent":{"installationId":"inst-mac","workspaceKey":"w","instanceId":"i-gone"}}}}}' > "$FX21/show-wt-b.json"
OUT="$(CM_ENVS="local" run_check "$FX21")"; rc=$?
[ "$rc" -eq 3 ] && has "CM_ENVS narrowing: the cross-store parent is parent-unverified" "UNVERIFIED-WT local acme/alpha/wt-b (parent-unverified)" || bad "narrowed host" "rc=$rc out=$OUT"
hasnt "CM_ENVS narrowing: not a missing parent" "MISSING-PARENT"

# a repo the allowlist names but whose identity is not known yet is reported, never dropped silently; an unrelated one stays quiet
FX22="$ROOT/fx22"; mkfx "$FX22"
echo '{"ok":true,"result":{"repos":[{"id":"r1","displayName":"alpha","path":"/home/u/code/alpha","gitRemoteIdentity":{"canonicalKey":"github.com/acme/alpha"}},{"id":"r5","displayName":"beta","path":"/home/u/code/beta"},{"id":"r6","displayName":"scratch","path":"/home/u/code/scratch"}]}}' > "$FX22/repos-local.json"
mkps "$FX22" '[]'
OUT="$(run_check "$FX22")"; rc=$?
[ "$rc" -eq 3 ] && has "an allowlisted repo with no identity is UNREACHABLE" "UNREACHABLE local repo-no-identity(beta)" || bad "no identity" "rc=$rc out=$OUT"
hasnt "an unrelated repo with no identity stays quiet" "scratch"

# the host in a remote is part of the identity: gitlab.com/acme/alpha is not github acme/alpha; a dotless ssh alias is the GitHub host
FX23="$ROOT/fx23"; mkfx "$FX23"
echo '{"ok":true,"result":{"repos":[
 {"id":"r1","displayName":"alpha","path":"/home/u/code/alpha","gitRemoteIdentity":{"canonicalKey":"github.com/acme/alpha"}},
 {"id":"r2","displayName":"gl-key","path":"/home/u/code/gl-key","gitRemoteIdentity":{"canonicalKey":"gitlab.com/acme/alpha"}},
 {"id":"r3","displayName":"wk-key","path":"/home/u/code/wk-key","gitRemoteIdentity":{"canonicalKey":"github-work/acme/alpha"}},
 {"id":"r4","displayName":"gl-url","path":"/home/u/code/gl-url","gitRemoteIdentity":{"remoteUrl":"git@gitlab.com:acme/alpha.git"}}]}}' > "$FX23/repos-local.json"
W23="$(jq -nc --argjson a "$(wt gl-key-wt)" --argjson b "$(wt wk-key-wt)" --argjson c "$(wt gl-url-wt)" \
  '[$a+{repoId:"r2"}, $b+{repoId:"r3"}, $c+{repoId:"r4"}]')"
mkps "$FX23" "$W23"
for w in gl-key-wt wk-key-wt gl-url-wt; do show_none "$FX23" "$w"; done
OUT="$(run_check "$FX23")"; rc=$?
has "a dotless ssh alias in a canonical key is the GitHub host" "ORPHAN-WT local acme/alpha/wk-key-wt (NONE)"
hasnt "gitlab.com/acme/alpha (canonical key) is not the GitHub repo" "gl-key-wt"
hasnt "git@gitlab.com:acme/alpha (remote url) is not the GitHub repo" "gl-url-wt"

# an env CM_ONLY_REPOS narrows the allowlist for this check too; the config list is not added back
FX24="$ROOT/fx24"; mkfx "$FX24"
echo '{"ok":true,"result":{"repos":[{"id":"r1","displayName":"alpha","path":"/home/u/code/alpha","gitRemoteIdentity":{"canonicalKey":"github.com/acme/alpha"}},{"id":"r2","displayName":"beta","path":"/home/u/code/beta","gitRemoteIdentity":{"canonicalKey":"github.com/acme/beta"}}]}}' > "$FX24/repos-local.json"
mkps "$FX24" "[$(wt wt-beta | jq -c '.repoId="r2"')]"; show_none "$FX24" wt-beta
OUT="$(run_check "$FX24")"; rc=$?
has "control: without CM_ONLY_REPOS the beta worktree is checked" "ORPHAN-WT local acme/beta/wt-beta (NONE)"
OUT="$(CM_ONLY_REPOS="alpha" run_check "$FX24")"; rc=$?
hasnt "CM_ONLY_REPOS=alpha leaves beta out" "wt-beta"

# never_touch on a Windows path: the folder name is the last part after a backslash
FX25="$ROOT/fx25"; mkfx "$FX25"
WIN1="$(jq -nc '{id:"wt-win1",instanceId:"i-w1",repoId:"r1",path:"C:\\Users\\u\\plugly\\workspaces\\alpha\\exempt-wt",isMainWorktree:false}')"
WIN2="$(jq -nc '{id:"wt-win2",instanceId:"i-w2",repoId:"r1",path:"C:\\Users\\u\\plugly\\workspaces\\alpha\\other-wt",isMainWorktree:false}')"
mkps "$FX25" "[$WIN1,$WIN2]"; show_none "$FX25" wt-win1; show_none "$FX25" wt-win2
OUT="$(run_check "$FX25")"; rc=$?
hasnt "never_touch exempt-wt on a Windows path is skipped" "exempt-wt"
has "another Windows worktree is still checked" "other-wt"

# a verified ROOT-TERM is printed even when the root cannot be resolved, or the budget ran out
FX26="$ROOT/fx26"; mkfx "$FX26"
MAIN26='{"id":"main-1","instanceId":"i-main","repoId":"r1","path":"/home/u/code/alpha","isMainWorktree":true}'
mkps "$FX26" "[$MAIN26]"
echo '{"ok":true,"result":{"terminals":[{"handle":"term_901","worktreeId":"main-1","worktreePath":"/home/u/code/alpha","ptyId":"pty-901","connected":true,"writable":true}]}}' > "$FX26/tl-local.json"
cfg_with 's|self_path: .*|self_path: /nowhere/no-root|' cfg26.yaml
OUT="$(TEST_CFG="$ROOT/cfg26.yaml" run_check "$FX26")"; rc=$?
[ "$rc" -eq 3 ] && has "unresolved root still exits 3" "ROOT-UNRESOLVED" || bad "unresolved root" "rc=$rc out=$OUT"
has "a live terminal in a main checkout is reported with the root unresolved" "ROOT-TERM local term_901 /home/u/code/alpha"
mkps "$FX26" "[$MAIN26,$(wt wt-slow)]"; show_none "$FX26" wt-slow
OUT="$(CM_ORPHAN_BUDGET=2 CM_HOST_TIMEOUT=20 STUB_SLEEP_SHOW_KEY="*" STUB_SLEEP_SHOW=8 run_check "$FX26")"; rc=$?
[ "$rc" -eq 3 ] && has "budget exhausted still exits 3" "UNREACHABLE" || bad "budget exit" "rc=$rc out=$OUT"
has "a live terminal in a main checkout is reported with the budget exhausted" "ROOT-TERM local term_901 /home/u/code/alpha"

# a show reply whose result is no object marks that worktree UNKNOWN-WT and the report goes on
FX27="$ROOT/fx27"; mkfx "$FX27"
mkps "$FX27" "[$(wt wt-n1),$(wt wt-n2)]"
echo '{"ok":true,"result":"boom"}' > "$FX27/show-wt-n1.json"; show_none "$FX27" wt-n2
OUT="$(run_check "$FX27")"; rc=$?
has "a non-object show result prints UNKNOWN-WT (ERR)" "UNKNOWN-WT local acme/alpha/wt-n1 (ERR)"
has "the other worktrees are still reported" "ORPHAN-WT local acme/alpha/wt-n2 (NONE)"
hasnt "no Python traceback reaches the report" "Traceback"

# an ancestor chain longer than the old fetch cap of 16 is walked to the root
FX28="$ROOT/fx28"; mkfx "$FX28"
cfg_with 's|never_touch: \[exempt-wt\]|never_touch: [exempt-wt, chainnt]|' cfg28.yaml
CH='[]'
for i in $(seq 1 20); do
  CH="$(jq -c --arg id "a$i" '. + [{id:$id,instanceId:("i-"+$id),repoId:"r1",path:("/home/u/plugly/workspaces/alpha/chainnt/"+$id),isMainWorktree:false}]' <<<"$CH")"
  if [ "$i" -eq 20 ]; then nxt="root-1"; else nxt="a$((i + 1))"; fi
  echo "{\"ok\":true,\"result\":{\"worktree\":{\"parentWorktreeId\":\"$nxt\"}}}" > "$FX28/show-a$i.json"
done
mkps "$FX28" "$(jq -c --argjson h "$(wt wt-h)" '[$h] + .' <<<"$CH")"
echo '{"ok":true,"result":{"worktree":{"parentWorktreeId":"a1"}}}' > "$FX28/show-wt-h.json"
OUT="$(TEST_CFG="$ROOT/cfg28.yaml" run_check "$FX28")"; rc=$?
[ "$rc" -eq 0 ] && ok "a 20-ancestor chain reaches the root (exit 0)" || bad "long chain" "rc=$rc out=$OUT"
hasnt "no BROKEN-CHAIN on a long chain" "BROKEN-CHAIN"

# duplicate rows of one worktree (same path) are one worktree
FX29="$ROOT/fx29"; mkfx "$FX29"
D1="$(wt wt-dup)"; D2="$(wt wt-dup | jq -c '.id="wt-dup-copy"')"
mkps "$FX29" "[$D1,$D2]"; show_none "$FX29" wt-dup; show_none "$FX29" wt-dup-copy
OUT="$(run_check "$FX29")"; rc=$?
n="$(grep -c 'ORPHAN-WT local acme/alpha/wt-dup' <<<"$OUT")"
[ "$n" -eq 1 ] && ok "two rows with one path are reported once" || bad "dedupe" "count=$n out=$OUT"

# #457: the parent of BOTH rows of one path is read; when they disagree the path is unverified, whatever the order of the list
SHP='/home/u/plugly/workspaces/alpha/twin'
par_root='{"ok":true,"result":{"worktree":{"parentWorktreeId":"root-1"}}}'
for ord in ab ba; do
  FXT="$ROOT/fx457-$ord"; mkfx "$FXT"
  TA="$(wt twin-a | jq -c --arg p "$SHP" '.path=$p')"; TB="$(wt twin-b | jq -c --arg p "$SHP" '.path=$p')"
  if [ "$ord" = ab ]; then mkps "$FXT" "[$TA,$TB]"; else mkps "$FXT" "[$TB,$TA]"; fi
  show_none "$FXT" twin-a; echo "$par_root" > "$FXT/show-twin-b.json"
  OUT="$(run_check "$FXT")"; rc=$?
  [ "$rc" -eq 3 ] && has "two rows of one path, one with a parent and one without ($ord): unverified, exit 3" "UNVERIFIED-WT local acme/alpha/twin (parent-unverified)" || bad "twin rows $ord" "rc=$rc out=$OUT"
  hasnt "two rows of one path that disagree ($ord): no ORPHAN-WT line" "ORPHAN-WT"
  n="$(grep -c 'twin' <<<"$OUT")"
  [ "$n" -eq 1 ] && ok "two rows of one path that disagree ($ord): one line for the path" || bad "twin one line $ord" "count=$n out=$OUT"
done
FXT="$ROOT/fx457-both"; mkfx "$FXT"
mkps "$FXT" "[$(wt twin-a | jq -c --arg p "$SHP" '.path=$p'),$(wt twin-b | jq -c --arg p "$SHP" '.path=$p')]"
echo "$par_root" > "$FXT/show-twin-a.json"; echo "$par_root" > "$FXT/show-twin-b.json"
OUT="$(run_check "$FXT")"; rc=$?
[ "$rc" -eq 0 ] && ok "two rows of one path that both have the root as parent: clean" || bad "twin rows both parented" "rc=$rc out=$OUT"

# #460: a path whose rows disagree also makes every worktree whose chain passes through it unverified, whichever row its parent names
# and whatever the order of the list: on the same host (a parent id) and across stores (a parent instance, one row listed first)
for ord in ab ba; do
  FXK="$ROOT/fx460-$ord"; mkfx "$FXK"
  TA="$(wt twin-a | jq -c --arg p "$SHP" '.path=$p | .instanceId="i-twin"')"; TB="$(wt twin-b | jq -c --arg p "$SHP" '.path=$p | .instanceId="i-twin"')"
  KA="$(wt kid-a twin-a)"; KB="$(wt kid-b twin-b)"
  KX="$(wt kid-x)"
  if [ "$ord" = ab ]; then mkps "$FXK" "[$TA,$TB,$KA,$KB,$KX]"; else mkps "$FXK" "[$TB,$TA,$KX,$KB,$KA]"; fi
  show_none "$FXK" twin-a; echo "$par_root" > "$FXK/show-twin-a.json"; show_none "$FXK" twin-b
  echo '{"ok":true,"result":{"worktree":{"parentWorktreeId":"twin-a"}}}' > "$FXK/show-kid-a.json"
  echo '{"ok":true,"result":{"worktree":{"parentWorktreeId":"twin-b"}}}' > "$FXK/show-kid-b.json"
  echo '{"ok":true,"result":{"worktree":{"parentWorktreeId":null,"crossStoreLineage":{"parent":{"installationId":"inst-local","workspaceKey":"w","instanceId":"i-twin"}}}}}' > "$FXK/show-kid-x.json"
  OUT="$(run_check "$FXK")"; rc=$?
  [ "$rc" -eq 3 ] && ok "rows of a parent path disagree ($ord): exit 3" || bad "disagreeing parent rc $ord" "rc=$rc out=$OUT"
  has "a child naming the row with a parent ($ord): unverified" "UNVERIFIED-WT local acme/alpha/kid-a (parent-unverified)"
  has "a child naming the row without a parent ($ord): unverified" "UNVERIFIED-WT local acme/alpha/kid-b (parent-unverified)"
  has "a child naming the parent by its instance ($ord): unverified" "UNVERIFIED-WT local acme/alpha/kid-x (parent-unverified)"
  has "the path itself stays unverified ($ord)" "UNVERIFIED-WT local acme/alpha/twin (parent-unverified)"
  hasnt "no ORPHAN-WT line for a chain through the disagreeing path ($ord)" "ORPHAN-WT"
  # the rows agree: the children are clean
  echo "$par_root" > "$FXK/show-twin-b.json"
  OUT="$(run_check "$FXK")"; rc=$?
  [ "$rc" -eq 0 ] && ok "rows of the parent path agree ($ord): the children are clean" || bad "agreeing parent rows $ord" "rc=$rc out=$OUT"
done
# a path that starts to disagree only through another one: mid has a row under the disagreeing twin and a row under the root, and the kid
# names the row under the root
for ord in ab ba; do
  FXN="$ROOT/fx460n-$ord"; mkfx "$FXN"
  TA="$(wt twin-a | jq -c --arg p "$SHP" '.path=$p')"; TB="$(wt twin-b | jq -c --arg p "$SHP" '.path=$p')"
  MA="$(wt mid-a twin-a | jq -c --arg p "$SHP-mid" '.path=$p')"; MB="$(wt mid-b | jq -c --arg p "$SHP-mid" '.path=$p')"
  KN="$(wt kid-n mid-b)"
  if [ "$ord" = ab ]; then mkps "$FXN" "[$TA,$TB,$MA,$MB,$KN]"; else mkps "$FXN" "[$KN,$MB,$MA,$TB,$TA]"; fi
  echo "$par_root" > "$FXN/show-twin-a.json"; show_none "$FXN" twin-b; echo "$par_root" > "$FXN/show-mid-b.json"
  echo '{"ok":true,"result":{"worktree":{"parentWorktreeId":"twin-a"}}}' > "$FXN/show-mid-a.json"
  echo '{"ok":true,"result":{"worktree":{"parentWorktreeId":"mid-b"}}}' > "$FXN/show-kid-n.json"
  OUT="$(run_check "$FXN")"; rc=$?
  [ "$rc" -eq 3 ] && ok "a path that disagrees through another path ($ord): exit 3" || bad "nested disagreement rc $ord" "rc=$rc out=$OUT"
  has "a child of a path that disagrees through another path ($ord): unverified" "UNVERIFIED-WT local acme/alpha/kid-n (parent-unverified)"
  echo "$par_root" > "$FXN/show-twin-b.json"
  OUT="$(run_check "$FXN")"; rc=$?
  [ "$rc" -eq 0 ] && ok "the same paths, all rows agree ($ord): clean" || bad "nested agreement $ord" "rc=$rc out=$OUT"
done
# a parent on another host: the child is on mac-1, its parent instance is on this host
for ord in ab ba; do
  FXM="$ROOT/fx460m-$ord"; mkfx "$FXM"
  echo '{"ok":true,"result":{"hosts":[{"kind":"local","name":"this machine"},{"kind":"environment","id":"env-mac-1","name":"mac-1"}]}}' > "$FXM/hosts.json"
  echo '{"ok":true,"result":{"repos":[{"id":"r2","displayName":"beta","path":"/Users/u/code/beta","gitRemoteIdentity":{"canonicalKey":"github.com/acme/beta"}}]}}' > "$FXM/repos-mac-1.json"
  echo '{"ok":true,"result":{"terminals":[]}}' > "$FXM/tl-mac-1.json"
  TA="$(wt twin-a | jq -c --arg p "$SHP" '.path=$p | .instanceId="i-twin"')"; TB="$(wt twin-b | jq -c --arg p "$SHP" '.path=$p | .instanceId="i-twin"')"
  if [ "$ord" = ab ]; then mkps "$FXM" "[$TA,$TB]"; else mkps "$FXM" "[$TB,$TA]"; fi
  echo "$par_root" > "$FXM/show-twin-a.json"; show_none "$FXM" twin-b
  cat > "$FXM/wl-mac-1.json" <<'JSON'
{"ok":true,"result":{"installationId":"inst-mac-1","worktrees":[
  {"id":"r2::/Users/u/plugly/workspaces/beta/kid-m","instanceId":"inst-kid-m","repoId":"r2","path":"/Users/u/plugly/workspaces/beta/kid-m","isMainWorktree":false}
]}}
JSON
  echo '{"ok":true,"result":{"worktree":{"parentWorktreeId":null,"crossStoreLineage":{"parent":{"installationId":"inst-local","workspaceKey":"w","instanceId":"i-twin"}}}}}' > "$FXM/show-r2___Users_u_plugly_workspaces_beta_kid-m.json"
  OUT="$(run_check "$FXM")"; rc=$?
  [ "$rc" -eq 3 ] && has "a child on another host, parent path rows disagree ($ord): unverified" "UNVERIFIED-WT mac-1 acme/beta/kid-m (parent-unverified)" || bad "other host child $ord" "rc=$rc out=$OUT"
  hasnt "a child on another host, parent rows disagree ($ord): no ORPHAN-WT" "ORPHAN-WT"
  echo "$par_root" > "$FXM/show-twin-b.json"
  OUT="$(run_check "$FXM")"; rc=$?
  [ "$rc" -eq 0 ] && ok "a child on another host, parent rows agree ($ord): clean" || bad "other host agree $ord" "rc=$rc out=$OUT"
done

# a reply the report cannot read ends as UNREACHABLE (exit 3), never as findings (exit 1) with a traceback
FX30="$ROOT/fx30"; mkfx "$FX30"
BADROW='{"id":"wt-bad","instanceId":"i-bad","repoId":[1],"path":"/home/u/plugly/workspaces/alpha/wt-bad","isMainWorktree":false}'
mkps "$FX30" "[$BADROW]"
OUT="$(run_check "$FX30")"; rc=$?
[ "$rc" -eq 3 ] && has "an unreadable worktree row ends as UNREACHABLE, exit 3" "UNREACHABLE" || bad "internal error" "rc=$rc out=$OUT"
hasnt "no Python traceback on an unreadable row" "Traceback"

# a host whose reply names no installationId cannot rule out a cross-store parent that sits on it: another host's child is unverified;
# the child's own host, or a host the lineage does not name, is not a reason
LIN='{"ok":true,"result":{"worktree":{"parentWorktreeId":null,"crossStoreLineage":{"parent":{"installationId":"inst-gone","workspaceKey":"w","instanceId":"i-gone"__HINT__}}}}}'
FX31="$ROOT/fx31"; mkfx "$FX31"
echo '{"ok":true,"result":{"hosts":[{"kind":"local","name":"this machine"},{"kind":"environment","id":"env-mac-1","name":"mac-1"}]}}' > "$FX31/hosts.json"
echo '{"ok":true,"result":{"hostScope":{"hostIds":["env-mac-1"],"omittedHostIds":[]},"worktrees":[]}}' > "$FX31/ps-mac-1.json"
mkps "$FX31" "[$(wt wt-i)]"
echo "${LIN/__HINT__/}" > "$FX31/show-wt-i.json"
OUT="$(run_check "$FX31")"; rc=$?
[ "$rc" -eq 3 ] && has "another host without installationId: the parent is unverified" "UNREACHABLE mac-1 parent-unverified" || bad "other host no installationId" "rc=$rc out=$OUT"
hasnt "another host without installationId: not a missing parent" "MISSING-PARENT"
echo "${LIN/__HINT__/,\"environment\":\"local\"}" > "$FX31/show-wt-i.json"
OUT="$(run_check "$FX31")"; rc=$?
[ "$rc" -eq 1 ] && has "a lineage that names a host with an installationId is a missing parent" "ORPHAN-WT local acme/alpha/wt-i (MISSING-PARENT)" || bad "hint" "rc=$rc out=$OUT"
FX31B="$ROOT/fx31b"; mkfx "$FX31B"; mkps "$FX31B" "[$(wt wt-i)]" "$HS_OK" none
echo "${LIN/__HINT__/}" > "$FX31B/show-wt-i.json"
OUT="$(run_check "$FX31B")"; rc=$?
[ "$rc" -eq 1 ] && has "the child's own host without installationId is not a reason" "ORPHAN-WT local acme/alpha/wt-i (MISSING-PARENT)" || bad "own host" "rc=$rc out=$OUT"

# pin: a reachable host with nothing on it is not UNREACHABLE
FX32="$ROOT/fx32"; mkfx "$FX32"
echo '{"ok":true,"result":{"hosts":[{"kind":"local","name":"this machine"},{"kind":"environment","id":"env-mac-1","name":"mac-1"}]}}' > "$FX32/hosts.json"
echo '{"ok":true,"result":{"repos":[]}}' > "$FX32/repos-mac-1.json"
echo '{"ok":true,"result":{"installationId":"inst-mac","hostScope":{"hostIds":["env-mac-1"],"omittedHostIds":[]},"worktrees":[]}}' > "$FX32/ps-mac-1.json"
echo '{"ok":true,"result":{"terminals":[]}}' > "$FX32/tl-mac-1.json"
mkps "$FX32" '[]'
OUT="$(run_check "$FX32")"; rc=$?
[ "$rc" -eq 0 ] && [ -z "$OUT" ] && ok "an empty reachable host is clean" || bad "empty host" "rc=$rc out=$OUT"

# round 1 (#446): rows are not merged before the filters
SHARED='/home/u/plugly/workspaces/alpha/shared'
FX40="$ROOT/fx40"; mkfx "$FX40"
mkps "$FX40" "[$(wt arch-1 | jq -c --arg p "$SHARED" '.path=$p|.isArchived=true'),$(wt live-1 | jq -c --arg p "$SHARED" '.path=$p')]"; show_none "$FX40" live-1
OUT="$(run_check "$FX40")"; rc=$?
[ "$rc" -eq 1 ] && has "an archived row first does not hide the live worktree of the same path" "ORPHAN-WT local acme/alpha/shared (NONE)" || bad "archived first" "rc=$rc out=$OUT"
FX41="$ROOT/fx41"; mkfx "$FX41"
mkps "$FX41" "[{\"id\":\"folder:f1\",\"repoId\":\"r1\",\"path\":\"/home/u/code/alpha\",\"workspaceKind\":\"folder-workspace\",\"isMainWorktree\":false},$MAIN26]"
echo '{"ok":true,"result":{"terminals":[{"handle":"term_910","worktreeId":"main-1","worktreePath":"/home/u/code/alpha","ptyId":"pty-910","connected":true,"writable":true}]}}' > "$FX41/tl-local.json"
OUT="$(run_check "$FX41")"; rc=$?
has "a folder row first does not hide the main checkout: ROOT-TERM" "ROOT-TERM local term_910 /home/u/code/alpha"
FX42="$ROOT/fx42"; mkfx "$FX42"
mkps "$FX42" "[$(wt dup-a | jq -c --arg p "$SHARED" '.path=$p'),$(wt dup-b | jq -c --arg p "$SHARED" '.path=$p'),$(wt kid dup-b)]"
echo '{"ok":true,"result":{"worktree":{"parentWorktreeId":"root-1"}}}' > "$FX42/show-dup-a.json"; cp "$FX42/show-dup-a.json" "$FX42/show-dup-b.json"
echo '{"ok":true,"result":{"worktree":{"parentWorktreeId":"dup-b"}}}' > "$FX42/show-kid.json"
OUT="$(run_check "$FX42")"; rc=$?
[ "$rc" -eq 0 ] && ok "a child of the second row of a shared path reaches the root" || bad "dropped parent id" "rc=$rc out=$OUT"
hasnt "no false MISSING-PARENT for the dropped row" "MISSING-PARENT"

# round 1: git hosts (GitHub Enterprise, a configured host, user and port in the remote)
FX43="$ROOT/fx43"; mkfx "$FX43"; mkps "$FX43" "[$(wt wt-g)]"; show_none "$FX43" wt-g
ident() { jq -nc --argjson i "$1" '{ok:true,result:{repos:[{id:"r1",displayName:"alpha",path:"/home/u/code/alpha",gitRemoteIdentity:$i}]}}' > "$FX43/repos-local.json"; }
ident '{"canonicalKey":"acme.ghe.com/acme/alpha"}'
OUT="$(run_check "$FX43")"; has "a *.ghe.com canonical key is in scope" "ORPHAN-WT local acme/alpha/wt-g (NONE)"
ident '{"remoteUrl":"https://user@acme.ghe.com:8443/acme/alpha.git"}'
OUT="$(run_check "$FX43")"; has "an https remote with a user and a port on *.ghe.com is in scope" "ORPHAN-WT local acme/alpha/wt-g (NONE)"
ident '{"remoteUrl":"git@acme.ghe.com:acme/alpha.git"}'
OUT="$(run_check "$FX43")"; has "an scp remote on *.ghe.com is in scope" "ORPHAN-WT local acme/alpha/wt-g (NONE)"
ident '{"canonicalKey":"github.acme.corp/acme/alpha"}'
OUT="$(run_check "$FX43")"; hasnt "an unlisted host is another provider" "wt-g"
OUT="$(CM_GIT_HOSTS="github.acme.corp" run_check "$FX43")"; has "a host named in CM_GIT_HOSTS is GitHub" "ORPHAN-WT local acme/alpha/wt-g (NONE)"
cfg_with 's|github: {|github: { hosts: [github.acme.corp],|' cfg43.yaml
OUT="$(TEST_CFG="$ROOT/cfg43.yaml" run_check "$FX43")"; has "a host named in github.hosts is GitHub" "ORPHAN-WT local acme/alpha/wt-g (NONE)"

# round 1: a CM_ENVS host that was read is not an omitted host (runtime id and name are one host)
FX44="$ROOT/fx44"; mkfx "$FX44"
echo '{"ok":true,"result":{"hosts":[{"kind":"local","name":"this machine"},{"kind":"environment","id":"env-mac-1","name":"mac-1"}]}}' > "$FX44/hosts.json"
echo '{"ok":true,"result":{"installationId":"inst-mac","hostScope":{"hostIds":["env-mac-1"],"omittedHostIds":[]},"worktrees":[]}}' > "$FX44/ps-mac-1.json"
mkps "$FX44" "[$(wt wt-m)]" '{"hostIds":["local"],"omittedHostIds":["runtime:env-mac-1"]}'
echo "${LIN/__HINT__/}" > "$FX44/show-wt-m.json"
OUT="$(CM_ENVS="local mac-1" run_check "$FX44")"; rc=$?
[ "$rc" -eq 1 ] && has "a read host named by its runtime id: the missing parent is reported" "ORPHAN-WT local acme/alpha/wt-m (MISSING-PARENT)" || bad "read host as omitted" "rc=$rc out=$OUT"
hasnt "a read host is not UNVERIFIED-WT" "UNVERIFIED-WT"

# round 1: a hostScope present must say which hosts it read
FX45="$ROOT/fx45"; mkfx "$FX45"
for hs in '{}' '{"hostIds":null}' '{"hostIds":"local"}' '{"hostIds":[""]}' '{"hostIds":["local"],"omittedHostIds":"x"}'; do
  mkps "$FX45" "[$(wt wt-s)]" "$hs"; show_none "$FX45" wt-s
  OUT="$(run_check "$FX45")"; rc=$?
  [ "$rc" -eq 3 ] && has "hostScope $hs is UNREACHABLE" "UNREACHABLE local" || bad "hostScope $hs" "rc=$rc out=$OUT"
done

# round 1: a repo the bare-name allowlist already puts in scope is not reported as unreadable
FX46="$ROOT/fx46"; mkfx "$FX46"
echo '{"ok":true,"result":{"repos":[{"id":"r1","displayName":"alpha","path":"/home/u/code/alpha"}]}}' > "$FX46/repos-local.json"
mkps "$FX46" "[$(wt wt-r)]"; show_none "$FX46" wt-r
cfg_with 's|org: acme, ||' cfg46.yaml
OUT="$(TEST_CFG="$ROOT/cfg46.yaml" run_check "$FX46")"; rc=$?
hasnt "an in-scope repo with no identity is not repo-no-identity" "repo-no-identity"
[ "$rc" -eq 1 ] && has "and its worktrees are checked" "ORPHAN-WT local alpha/wt-r (NONE)" || bad "in scope no identity" "rc=$rc out=$OUT"

# round 1: CM_ONLY_REPOS as sets; a list that matches nothing is a usage error
FX47="$ROOT/fx47"; mkfx "$FX47"
echo '{"ok":true,"result":{"repos":[{"id":"r1","displayName":"alpha","path":"/home/u/code/alpha","gitRemoteIdentity":{"canonicalKey":"github.com/acme/alpha"}},{"id":"r7","displayName":"gamma","path":"/home/u/code/gamma","gitRemoteIdentity":{"canonicalKey":"github.com/acme/gamma"}}]}}' > "$FX47/repos-local.json"
mkps "$FX47" "[$(wt wt-gam | jq -c '.repoId="r7"')]"; show_none "$FX47" wt-gam
cfg_with 's|github: {|github: { repos_on_request: [gamma],|' cfg47.yaml
OUT="$(TEST_CFG="$ROOT/cfg47.yaml" CM_ONLY_REPOS="beta alpha" run_check "$FX47")"; rc=$?
has "the config's list in another order is no narrowing" "ORPHAN-WT local acme/gamma/wt-gam (NONE)"
OUT="$(TEST_CFG="$ROOT/cfg47.yaml" CM_ONLY_REPOS="zzz" run_check "$FX47")"; rc=$?
[ "$rc" -eq 2 ] && ok "a CM_ONLY_REPOS that matches nothing exits 2" || bad "no match" "rc=$rc out=$OUT"

# round 1: a crossStoreLineage that is no object does not end the report
FX48="$ROOT/fx48"; mkfx "$FX48"
mkps "$FX48" "[$(wt wt-c1),$(wt wt-c2)]"
echo '{"ok":true,"result":{"worktree":{"parentWorktreeId":null,"crossStoreLineage":"x"}}}' > "$FX48/show-wt-c1.json"
echo '{"ok":true,"result":{"worktree":{"parentWorktreeId":null,"crossStoreLineage":["x"]}}}' > "$FX48/show-wt-c2.json"
OUT="$(run_check "$FX48")"; rc=$?
[ "$rc" -eq 1 ] && ok "a lineage that is no object exits 1 with findings" || bad "lineage type" "rc=$rc out=$OUT"
has "a string lineage is a worktree with no parent" "ORPHAN-WT local acme/alpha/wt-c1 (NONE)"
has "a list lineage is a worktree with no parent" "ORPHAN-WT local acme/alpha/wt-c2 (NONE)"

# round 2 (#446): rows that share a path are one worktree wherever worktrees are counted
ROOTPATH='/home/u/plugly/workspaces/alpha/alpha-cm-1'
ROOT2="$(jq -nc --arg p "$ROOTPATH" '{id:"root-2",instanceId:"i-root2",repoId:"r1",path:$p,isMainWorktree:false}')"
FX50="$ROOT/fx50"; mkfx "$FX50"
mkps "$FX50" "[$ROOT2,$(wt kid2 root-2)]"
echo '{"ok":true,"result":{"worktree":{"parentWorktreeId":"root-2"}}}' > "$FX50/show-kid2.json"
OUT="$(run_check "$FX50")"; rc=$?
[ "$rc" -eq 0 ] && ok "a child of the second row of the root path reaches the root (self_path)" || bad "second root id" "rc=$rc out=$OUT"
cfg_with 's|  self_path: .*||' cfg50.yaml
OUT="$(TEST_CFG="$ROOT/cfg50.yaml" run_check "$FX50")"; rc=$?
[ "$rc" -eq 0 ] && ok "two rows of the root path are one root (self_name)" || bad "two root rows by name" "rc=$rc out=$OUT"
hasnt "no ambiguous root for one path" "ambiguous-root-worktree"
ROOT3="$(jq -nc '{id:"root-3",instanceId:"i-root3",repoId:"r1",path:"/home/u/plugly/workspaces/alpha/other/alpha-cm-1",isMainWorktree:false}')"
mkps "$FX50" "[$ROOT3]"
OUT="$(TEST_CFG="$ROOT/cfg50.yaml" run_check "$FX50")"; rc=$?
[ "$rc" -eq 3 ] && has "two root paths of one name stay ambiguous" "ambiguous-root-worktree" || bad "ambiguous root paths" "rc=$rc out=$OUT"

# a cross-store parent listed twice (one path, one instanceId) is one parent; two paths stay ambiguous
FX51="$ROOT/fx51"; mkfx "$FX51"
PA="$(wt par-a | jq -c '.instanceId="i-par"')"; PB="$(wt par-b | jq -c '.instanceId="i-par" | .path="/home/u/plugly/workspaces/alpha/par-a"')"
mkps "$FX51" "[$PA,$PB,$(wt kid3)]"
for k in par-a par-b; do echo '{"ok":true,"result":{"worktree":{"parentWorktreeId":"root-1"}}}' > "$FX51/show-$k.json"; done
echo '{"ok":true,"result":{"worktree":{"parentWorktreeId":null,"crossStoreLineage":{"parent":{"installationId":"inst-local","workspaceKey":"w","instanceId":"i-par"}}}}}' > "$FX51/show-kid3.json"
OUT="$(run_check "$FX51")"; rc=$?
[ "$rc" -eq 0 ] && ok "a cross-store parent listed twice on one path is found" || bad "twice listed parent" "rc=$rc out=$OUT"
hasnt "no MISSING-PARENT for a parent listed twice" "MISSING-PARENT"
mkps "$FX51" "[$PA,$(wt par-b | jq -c '.instanceId="i-par"'),$(wt kid3)]"
OUT="$(run_check "$FX51")"; rc=$?
has "one instanceId on two paths stays ambiguous" "MISSING-PARENT"

# a totalCount below the rows counted worktrees: rows of one path are one worktree
FX52="$ROOT/fx52"; mkfx "$FX52"
DUPS="[$(wt d1),$(wt d1 | jq -c '.id="d1b"'),$(wt d2),$(wt d2 | jq -c '.id="d2b"')]"
mkps "$FX52" "$DUPS"; for k in d1 d1b d2 d2b; do show_none "$FX52" "$k"; done
jq '.result.totalCount = 4' "$FX52/ps-local.json" > "$FX52/ps.tmp" && cp "$FX52/ps.tmp" "$FX52/ps-local.json"
OUT="$(run_check "$FX52")"; rc=$?
[ "$rc" -eq 3 ] && has "5 rows, 3 worktrees, totalCount 4: the list was cut" "worktree-list-truncated" || bad "totalCount above the worktrees" "rc=$rc out=$OUT"
jq '.result.totalCount = 3' "$FX52/ps-local.json" > "$FX52/ps.tmp" && cp "$FX52/ps.tmp" "$FX52/ps-local.json"
OUT="$(run_check "$FX52")"; rc=$?
hasnt "5 rows, 3 worktrees, totalCount 3: whole" "truncated"

# round 3 (#446): a second row of the root path under another display name is the root too, and a trailing slash is no second worktree
FX54="$ROOT/fx54"; mkfx "$FX54"
mkps "$FX54" "[$(jq -c '.displayName="renamed" | .path += "/"' <<<"$ROOT2"),$(wt kid4 root-2)]"; show_none "$FX54" root-2
jq '(.result.worktrees[] | select(.id=="root-1")) |= (.displayName="alpha-cm-1" | .path="/home/u/plugly/workspaces/alpha/shown-name") | (.result.worktrees[] | select(.id=="root-2")).path="/home/u/plugly/workspaces/alpha/shown-name"' "$FX54/ps-local.json" > "$FX54/ps.tmp" && cp "$FX54/ps.tmp" "$FX54/ps-local.json"
echo '{"ok":true,"result":{"worktree":{"parentWorktreeId":"root-2"}}}' > "$FX54/show-kid4.json"
OUT="$(TEST_CFG="$ROOT/cfg50.yaml" run_check "$FX54")"; rc=$?
[ "$rc" -eq 0 ] && ok "a row of the root path under another name is the root (self_name)" || bad "renamed second root row" "rc=$rc out=$OUT"
mkps "$FX52" "[$(wt d1),$(wt d1 | jq -c '.id="d1b" | .path += "/"'),$(wt d2),$(wt d2 | jq -c '.id="d2b"')]"
jq '.result.totalCount = 4' "$FX52/ps-local.json" > "$FX52/ps.tmp" && cp "$FX52/ps.tmp" "$FX52/ps-local.json"
OUT="$(run_check "$FX52")"; rc=$?
[ "$rc" -eq 3 ] && has "a trailing slash is not counted as one more worktree" "worktree-list-truncated" || bad "slash in the distinct count" "rc=$rc out=$OUT"

# an IPv6 remote is no ssh alias, and its last group is no port
FX53="$ROOT/fx53"; mkfx "$FX53"; mkps "$FX53" "[$(wt wt-v6)]"; show_none "$FX53" wt-v6
ident6() { jq -nc --argjson i "$1" '{ok:true,result:{repos:[{id:"r1",displayName:"alpha",path:"/home/u/code/alpha",gitRemoteIdentity:$i}]}}' > "$FX53/repos-local.json"; }
ident6 '{"remoteUrl":"ssh://git@[2001:db8::1]/acme/alpha.git"}'
OUT="$(run_check "$FX53")"; hasnt "an IPv6 ssh remote is not the GitHub repo" "wt-v6"
ident6 '{"remoteUrl":"ssh://git@[2001:db8::1]:2222/acme/alpha.git"}'
OUT="$(run_check "$FX53")"; hasnt "an IPv6 ssh remote with a port is not the GitHub repo" "wt-v6"
ident6 '{"canonicalKey":"[2001:db8::1]:8443/acme/alpha"}'
OUT="$(run_check "$FX53")"; hasnt "an IPv6 canonical key is not the GitHub repo" "wt-v6"
ident6 '{"canonicalKey":"2001:db8::1/acme/alpha"}'
OUT="$(run_check "$FX53")"; hasnt "an unbracketed IPv6 canonical key is not the GitHub repo" "wt-v6"
ident6 '{"remoteUrl":"git@github-work:acme/alpha.git"}'
OUT="$(run_check "$FX53")"; has "a dotless alias is still GitHub" "ORPHAN-WT local acme/alpha/wt-v6 (NONE)"

if grep -q 'repo-no-identity' "$SKILL/SKILL.md"; then ok "SKILL.md explains repo-no-identity"; else bad "SKILL.md repo-no-identity"; fi

# SKILL.md says what ROOT-UNRESOLVED means
if grep -n 'ROOT-UNRESOLVED' "$SKILL/SKILL.md" | grep -qi 'config'; then ok "SKILL.md calls ROOT-UNRESOLVED a config error"; else bad "SKILL.md ROOT-UNRESOLVED"; fi

printf '%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]

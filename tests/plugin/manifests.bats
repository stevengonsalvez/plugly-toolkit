#!/usr/bin/env bats
load helpers

@test "all three provider manifests carry the same version" {
  V1="$(jq -r .version "$REPO_ROOT/plugins/godmode/.claude-plugin/plugin.json")"
  V2="$(jq -r .version "$REPO_ROOT/plugins/godmode/.codex-plugin/plugin.json")"
  V3="$(jq -r .version "$REPO_ROOT/.github/plugin/plugin.json")"
  [ "$V1" = "$V2" ]
  [ "$V1" = "$V3" ]
}

@test "Godmode 0.4.0 removes false Claude-only driving claims" {
  jq -e '.version == "0.4.0"' "$REPO_ROOT/plugins/godmode/.claude-plugin/plugin.json"
  jq -e '.version == "0.4.0"' "$REPO_ROOT/plugins/godmode/.codex-plugin/plugin.json"
  jq -e '.version == "0.4.0"' "$REPO_ROOT/.github/plugin/plugin.json"
  ! grep -qi 'driving the loop is Claude-only' "$REPO_ROOT/plugins/godmode/.codex-plugin/plugin.json"
  ! grep -qi 'driving the loop is Claude-only' "$REPO_ROOT/.github/plugin/marketplace.json"
}

@test "Godmode ships its deterministic programme policy" {
  POLICY="$REPO_ROOT/plugins/godmode/scripts/programme_policy.py"
  [ -x "$POLICY" ]
  grep -q 'validate-state' "$REPO_ROOT/plugins/godmode/scripts/on-state-write.sh"
  grep -q 'creative-route' "$REPO_ROOT/plugins/godmode/skills/godmode/SKILL.md"
}

@test "marketplace declares godmode sourced from ./plugins/godmode" {
  jq -e '.plugins[] | select(.name == "godmode") | .source == "./plugins/godmode"' \
    "$REPO_ROOT/.claude-plugin/marketplace.json"
}

@test "Copilot marketplace entry has a source (its absence broke copilot install)" {
  # copilot plugin marketplace add rejects an entry with no source:
  # "Invalid marketplace.json: plugins.0.source: Invalid input". Paths are
  # relative to that source, so they must be plugin-dir-relative, not repo-root.
  M="$REPO_ROOT/.github/plugin/marketplace.json"
  jq -e '.plugins[0].source == "./plugins/godmode"' "$M"
  jq -e '.plugins[0].skills == "skills/"' "$M"
  jq -e '.plugins[0].hooks == "hooks/copilot-hooks.json"' "$M"
}

@test "every Copilot marketplace entry resolves to an in-repo plugin with skills" {
  # brag (a github source) and demo's dependency on it stay Claude-only: Copilot
  # does not resolve plugin dependencies, so listing brag here installs nothing
  # demo can rely on.
  M="$REPO_ROOT/.github/plugin/marketplace.json"
  jq -e '.plugins[] | select(.name == "demo") | .source == "./plugins/demo"' "$M"
  # Types first: a github-source object or a missing skills key must fail here,
  # not slip through a string loop that never sees them.
  jq -e 'all(.plugins[]; (.source | type) == "string" and (.source | startswith("./plugins/")) and (.skills | type) == "string")' "$M"
  for dir in $(jq -r '.plugins[] | .source + "/" + .skills' "$M"); do
    [ -d "$REPO_ROOT/$dir" ] || return 1
  done
}

@test "hooks.json wires gate AND heartbeat on Stop, sync on SessionStart/PreCompact" {
  H="$REPO_ROOT/plugins/godmode/hooks/hooks.json"
  jq -e '.hooks.Stop[0].hooks | length == 2' "$H"
  jq -e '.hooks.Stop[0].hooks[0].command | contains("explainer-gate.sh")' "$H"
  jq -e '.hooks.SessionStart[0].hooks[0].command | contains("sync.sh")' "$H"
  jq -e '.hooks.PostToolUse[0].matcher == "Write|Edit|apply_patch"' "$H"
}

@test "shared hooks resolve Claude and Codex plugin roots" {
  H="$REPO_ROOT/plugins/godmode/hooks/hooks.json"
  ROOT="$BATS_TEST_TMPDIR/godmode"
  mkdir -p "$ROOT/scripts"
  for script in sync.sh on-state-write.sh explainer-gate.sh sync-hook.sh; do
    printf '#!/bin/sh\nexit 0\n' > "$ROOT/scripts/$script"
    chmod +x "$ROOT/scripts/$script"
  done

  while IFS= read -r command; do
    run env -u PLUGIN_ROOT CLAUDE_PLUGIN_ROOT="$ROOT" sh -c "$command" < "$FX/stop-event.json"
    [ "$status" -eq 0 ]
    run env -u CLAUDE_PLUGIN_ROOT PLUGIN_ROOT="$ROOT" sh -c "$command" < "$FX/stop-event.json"
    [ "$status" -eq 0 ]
  done < <(jq -r '[.hooks.SessionStart[0].hooks[], .hooks.PostToolUse[0].hooks[], .hooks.Stop[0].hooks[], .hooks.PreCompact[0].hooks[]] | .[].command' "$H")
}

@test "MUTATING hooks route through sync-hook.sh so the session id is threaded" {
  # Stop/PreCompact fire in EVERY session; without the firing session's id they
  # fell back to a checkout-global token and a bystander heartbeated the
  # driver's lease (A2). SessionStart is pull-only, so it needs no id.
  H="$REPO_ROOT/plugins/godmode/hooks/hooks.json"
  jq -e '.hooks.Stop[0].hooks[1].command | contains("sync-hook.sh")' "$H"
  jq -e '.hooks.PreCompact[0].hooks[0].command | contains("sync-hook.sh")' "$H"
  [ -x "$REPO_ROOT/plugins/godmode/scripts/sync-hook.sh" ]
  # and the wrapper actually exports what it read from stdin
  grep -q 'GODMODE_SESSION_ID="\$SID"' "$REPO_ROOT/plugins/godmode/scripts/sync-hook.sh"
}

@test "copilot hooks use the copilot schema (camelCase, bash/timeoutSec)" {
  C="$REPO_ROOT/plugins/godmode/hooks/copilot-hooks.json"
  jq -e '.version == 1' "$C"
  jq -e '.hooks.sessionStart[0].bash | length > 0' "$C"
  jq -e '.hooks.userPromptSubmitted[0].timeoutSec' "$C"
}

# own-plugin-sync helpers: one known_marketplaces.json entry pointing at $1
own_sync() { # own_sync <installLocation> [extra env...]
  local loc="$1"; shift
  jq --arg p "$loc" '{"mk": (.["plugly-toolkit"] | .installLocation = $p)}' \
    "$FX/known_marketplaces.json" > "$BATS_TEST_TMPDIR/km.json"
  # GIT_ALLOW_PROTOCOL: the script fetches from origin, here a real GitHub URL. A fetch that succeeds leaves git's automatic
  # maintenance writing in the clone in the background, which broke the `rm -rf` of the next URL (#503). No test fetches.
  run env GIT_ALLOW_PROTOCOL=file KNOWN_MARKETPLACES_FILE="$BATS_TEST_TMPDIR/km.json" PLUGIN_CACHE_DIR=/nonexistent "$@" \
      bash "$REPO_ROOT/skills/sync-learnings/scripts/own-plugin-sync.sh"
  [ "$status" -eq 0 ]
}
clone_with_origin() { # clone_with_origin <dir> <url>
  mkdir -p "$1"; git -C "$1" init -q; git -C "$1" remote add origin "$2"
}

@test "own-plugin-sync.sh trusts a directory source only when its path is explicitly trusted" {
  T="$BATS_TEST_TMPDIR/plugly-toolkit"; mkdir -p "$T"
  own_sync "$T" TOOLKIT_TRUSTED_PATHS="$T"
  [[ "$output" == *"own marketplace: mk"* ]]
}

@test "own-plugin-sync.sh does not trust a directory just because its name says toolkit" {
  for n in plugly-toolkit ainb-toolkit; do
    T="$BATS_TEST_TMPDIR/$n"; mkdir -p "$T"
    own_sync "$T"
    [[ "$output" == *"no own marketplaces registered"* ]]
  done
}

@test "own-plugin-sync.sh recognises a clone whose origin is exactly the new or the pre-rename repository" {
  for url in https://github.com/stevengonsalvez/plugly-toolkit.git https://github.com/stevengonsalvez/ainb-toolkit \
             git@github.com:stevengonsalvez/ainb-toolkit.git ssh://git@github.com/Stevengonsalvez/Plugly-Toolkit.git; do
    rm -rf "$BATS_TEST_TMPDIR/c"; clone_with_origin "$BATS_TEST_TMPDIR/c" "$url"
    own_sync "$BATS_TEST_TMPDIR/c"
    [[ "$output" == *"own marketplace: mk"* ]] || { echo "not recognised: $url"; return 1; }
    [ ! -s "$BATS_TEST_TMPDIR/c/.git/FETCH_HEAD" ] || { echo "the test fetched from $url"; return 1; }
  done
}

@test "own-plugin-sync.sh recognises a worktree of an owned clone" {
  clone_with_origin "$BATS_TEST_TMPDIR/main" https://github.com/stevengonsalvez/ainb-toolkit.git
  git -C "$BATS_TEST_TMPDIR/main" -c user.name=t -c user.email=t@t -c commit.gpgsign=false commit -q --allow-empty -m init
  git -C "$BATS_TEST_TMPDIR/main" worktree add -q "$BATS_TEST_TMPDIR/wt"
  own_sync "$BATS_TEST_TMPDIR/wt"
  [[ "$output" == *"own marketplace: mk"* ]]
}

@test "own-plugin-sync.sh does not let a directory nested inside an owned clone inherit its origin" {
  clone_with_origin "$BATS_TEST_TMPDIR/owned" https://github.com/stevengonsalvez/plugly-toolkit.git
  mkdir -p "$BATS_TEST_TMPDIR/owned/some/marketplace"
  own_sync "$BATS_TEST_TMPDIR/owned/some/marketplace"
  [[ "$output" == *"no own marketplaces registered"* ]]
  own_sync "$BATS_TEST_TMPDIR/owned"            # the worktree root itself is still owned
  [[ "$output" == *"own marketplace: mk"* ]]
}

@test "own-plugin-sync.sh requires the push destination to be an owned repository too" {
  clone_with_origin "$BATS_TEST_TMPDIR/c" https://github.com/stevengonsalvez/plugly-toolkit.git
  git -C "$BATS_TEST_TMPDIR/c" remote set-url --push origin https://github.com/evil/elsewhere.git
  own_sync "$BATS_TEST_TMPDIR/c"
  [[ "$output" == *"no own marketplaces registered"* ]]
  git -C "$BATS_TEST_TMPDIR/c" remote set-url --push origin git@github.com:stevengonsalvez/ainb-toolkit.git
  own_sync "$BATS_TEST_TMPDIR/c"                # an owned push destination (old name) is fine
  [[ "$output" == *"own marketplace: mk"* ]]
}

@test "own-plugin-sync.sh checks every push URL of the remote" {
  clone_with_origin "$BATS_TEST_TMPDIR/c" https://github.com/stevengonsalvez/plugly-toolkit.git
  git -C "$BATS_TEST_TMPDIR/c" remote set-url --add --push origin https://github.com/stevengonsalvez/plugly-toolkit.git
  git -C "$BATS_TEST_TMPDIR/c" remote set-url --add --push origin git@github.com:stevengonsalvez/ainb-toolkit.git
  own_sync "$BATS_TEST_TMPDIR/c"
  [[ "$output" == *"own marketplace: mk"* ]]
  git -C "$BATS_TEST_TMPDIR/c" remote set-url --add --push origin https://github.com/evil/elsewhere.git   # a third push target
  own_sync "$BATS_TEST_TMPDIR/c"
  [[ "$output" == *"no own marketplaces registered"* ]]
}

@test "own-plugin-sync.sh authorises a push only for a verified origin, via an explicit remote" {
  clone_with_origin "$BATS_TEST_TMPDIR/c" https://github.com/stevengonsalvez/plugly-toolkit.git
  own_sync "$BATS_TEST_TMPDIR/c"
  [[ "$output" == *"push: git push origin"* ]]
  mkdir -p "$BATS_TEST_TMPDIR/trusted"
  own_sync "$BATS_TEST_TMPDIR/trusted" TOOLKIT_TRUSTED_PATHS="$BATS_TEST_TMPDIR/trusted"
  [[ "$output" == *"own marketplace: mk"* ]]
  [[ "$output" == *"push: not authorised"* ]]
  [[ "$output" != *"push: git push origin"* ]]
}

@test "sync-learnings tells users to push to the explicit origin remote" {
  grep -q 'git push origin' "$REPO_ROOT/skills/sync-learnings/SKILL.md"
  ! grep -qE 'git commit && git push[^ ]' "$REPO_ROOT/skills/sync-learnings/SKILL.md"
}

@test "own-plugin-sync.sh rejects look-alike origins" {
  for url in https://github.com/evil/ainb-toolkit.git https://github.com/stevengonsalvez/ainb-toolkit-fork.git \
             https://github.com/stevengonsalvez/ainb-toolkit.git.evil/x https://evil.example/stevengonsalvez/ainb-toolkit.git \
             https://github.com/evil/stevengonsalvez/ainb-toolkit.git https://github.com/xstevengonsalvez/plugly-toolkit.git; do
    rm -rf "$BATS_TEST_TMPDIR/c"; clone_with_origin "$BATS_TEST_TMPDIR/c" "$url"
    own_sync "$BATS_TEST_TMPDIR/c"
    [[ "$output" == *"no own marketplaces registered"* ]] || { echo "wrongly owned: $url"; return 1; }
  done
}

@test "README migration check accepts only the exact id, enabled, in user scope" {
  FILTER="$(grep -o "jq -es '[^']*'" "$REPO_ROOT/README.md" | head -1 | sed "s/^jq -es '//; s/'\$//")"
  [ -n "$FILTER" ]
  ok='[{"id":"godmode@plugly-toolkit","enabled":true,"scope":"user"}]'
  printf '%s' "$ok" | jq -es "$FILTER" >/dev/null
  for bad in '[{"id":"godmode@plugly-toolkit","enabled":false,"scope":"user"}]' \
             '[{"id":"godmode@plugly-toolkit","enabled":true,"scope":"project"}]' \
             '[{"id":"godmode@plugly-toolkit-fork","enabled":true,"scope":"user"}]' \
             '[{"id":"other@plugly-toolkit","enabled":true,"scope":"user"}]' \
             '' '[' '{"id":"godmode@plugly-toolkit"}'; do
    ! printf '%s' "$bad" | jq -es "$FILTER" >/dev/null 2>&1 || { echo "wrongly accepted: $bad"; return 1; }
  done
}

@test "README migration chain removes the old copy only after a successful, enabled listing" {
  CHAIN="$(sed -n '/^claude plugin marketplace add stevengonsalvez\/plugly-toolkit \\$/,/uninstall godmode@ainb-toolkit$/p' "$REPO_ROOT/README.md")"
  [[ "$CHAIN" == *'LIST="$(claude plugin list --json)"'* ]]
  mkdir -p "$BATS_TEST_TMPDIR/bin"
  cat > "$BATS_TEST_TMPDIR/bin/claude" <<'STUB'
#!/usr/bin/env bash
echo "$*" >> "$CALLS"
if [ "$1 $2 $3" = "plugin list --json" ]; then printf '%s' "$LIST_JSON"; exit "${LIST_RC:-0}"; fi
exit 0
STUB
  chmod +x "$BATS_TEST_TMPDIR/bin/claude"
  run_chain() {
    : > "$BATS_TEST_TMPDIR/calls"
    run env PATH="$BATS_TEST_TMPDIR/bin:$PATH" CALLS="$BATS_TEST_TMPDIR/calls" LIST_JSON="$1" LIST_RC="${2:-0}" bash -c "$CHAIN"
  }
  mkdir -p "$BATS_TEST_TMPDIR/installed"
  GOOD='[{"id":"godmode@plugly-toolkit","enabled":true,"scope":"user","installPath":"'"$BATS_TEST_TMPDIR"'/installed"}]'
  run_chain "$GOOD"
  [ "$status" -eq 0 ]
  grep -q 'plugin uninstall godmode@ainb-toolkit' "$BATS_TEST_TMPDIR/calls"
  # valid, enabled output followed by a non-zero exit must NOT reach the uninstall
  run_chain "$GOOD" 1
  [ "$status" -ne 0 ]
  run grep -Fq 'plugin uninstall' "$BATS_TEST_TMPDIR/calls"; [ "$status" -eq 1 ]
  # an install dir that is not on disk, or no install dir at all: never uninstall
  for bad in '[{"id":"godmode@plugly-toolkit","enabled":true,"scope":"user","installPath":"'"$BATS_TEST_TMPDIR"'/missing"}]' \
             '[{"id":"godmode@plugly-toolkit","enabled":true,"scope":"user"}]'; do
    run_chain "$bad"
    [ "$status" -ne 0 ]
    run grep -Fq 'plugin uninstall' "$BATS_TEST_TMPDIR/calls"; [ "$status" -eq 1 ]
  done
  # disabled, other scope, empty, or anything but ONE top-level array (an array then []): never uninstall
  for bad in '[{"id":"godmode@plugly-toolkit","enabled":false,"scope":"user"}]' '[{"id":"godmode@plugly-toolkit","enabled":true,"scope":"project"}]' '' \
             "${GOOD}[]" "[]${GOOD}" "${GOOD}${GOOD}"; do
    run_chain "$bad"
    [ "$status" -ne 0 ]
    run grep -Fq 'plugin uninstall' "$BATS_TEST_TMPDIR/calls"; [ "$status" -eq 1 ]
  done
}

@test "own-plugin-sync.sh treats a failed or empty URL query as unknown, not as nothing to object to" {
  clone_with_origin "$BATS_TEST_TMPDIR/c" https://github.com/stevengonsalvez/plugly-toolkit.git
  REAL_GIT="$(command -v git)"
  mkdir -p "$BATS_TEST_TMPDIR/shim"
  cat > "$BATS_TEST_TMPDIR/shim/git" <<SHIM
#!/usr/bin/env bash
# a failing URL query that still printed an owned URL before it died
case " \$* " in
  *" get-url "*)
    if [[ " \$* " == *" --push "* ]]; then
      [ "\${FAIL:-}" = push ] && { echo https://github.com/stevengonsalvez/plugly-toolkit.git; exit 1; }
      [ "\${FAIL:-}" = push-empty ] && exit 0                    # succeeds but prints nothing
    else
      [ "\${FAIL:-}" = fetch ] && { echo https://github.com/stevengonsalvez/plugly-toolkit.git; exit 1; }
      [ "\${FAIL:-}" = fetch-empty ] && exit 0
      # ONE line holding two owned URLs: word splitting would see two owned values, one value is not a repo
      [ "\${FAIL:-}" = fetch-spaces ] && { echo "https://github.com/stevengonsalvez/plugly-toolkit.git https://github.com/stevengonsalvez/plugly-toolkit.git"; exit 0; }
      [ -n "\${FETCH_VALUE:-}" ] && { printf '%s\n' "\$FETCH_VALUE"; exit 0; }       # exactly this one fetch value
    fi ;;
esac
exec "$REAL_GIT" "\$@"
SHIM
  chmod +x "$BATS_TEST_TMPDIR/shim/git"
  own_sync "$BATS_TEST_TMPDIR/c" PATH="$BATS_TEST_TMPDIR/shim:$PATH"          # control: the shim alone changes nothing
  [[ "$output" == *"own marketplace: mk"* ]]
  for failing in push fetch push-empty fetch-empty fetch-spaces; do
    own_sync "$BATS_TEST_TMPDIR/c" PATH="$BATS_TEST_TMPDIR/shim:$PATH" FAIL="$failing"
    [[ "$output" == *"no own marketplaces registered"* ]] || { echo "owned despite a failing $failing query"; return 1; }
  done
  # one value with whitespace inside it, whose pieces are each owned on their own: still one value, not owned
  A="https://github.com/stevengonsalvez/plugly-toolkit.git" B="git@github.com:stevengonsalvez/plugly-toolkit.git"
  for piece in "$A" "$B"; do                                                  # controls: each piece alone is owned
    own_sync "$BATS_TEST_TMPDIR/c" PATH="$BATS_TEST_TMPDIR/shim:$PATH" FETCH_VALUE="$piece"
    [[ "$output" == *"own marketplace: mk"* ]] || { echo "piece not owned alone: $piece"; return 1; }
  done
  own_sync "$BATS_TEST_TMPDIR/c" PATH="$BATS_TEST_TMPDIR/shim:$PATH" FETCH_VALUE="$A $B"
  [[ "$output" == *"no own marketplaces registered"* ]] || { echo "split a fetch value at whitespace"; return 1; }
  # a repository with no remote returns nothing for both queries: not owned either
  rm -rf "$BATS_TEST_TMPDIR/empty"; mkdir -p "$BATS_TEST_TMPDIR/empty"; git -C "$BATS_TEST_TMPDIR/empty" init -q
  own_sync "$BATS_TEST_TMPDIR/empty"
  [[ "$output" == *"no own marketplaces registered"* ]]
}

@test "own-plugin-sync.sh takes TOOLKIT_REMOTE_MATCH literally, never as a glob" {
  clone_with_origin "$BATS_TEST_TMPDIR/c" https://github.com/stevengonsalvez/plugly-toolkit.git
  # a file the pattern '*/*' would expand to if the match list were an unquoted word list
  mkdir -p "$BATS_TEST_TMPDIR/globdir/stevengonsalvez" && : > "$BATS_TEST_TMPDIR/globdir/stevengonsalvez/plugly-toolkit"
  cd "$BATS_TEST_TMPDIR/globdir"
  own_sync "$BATS_TEST_TMPDIR/c"                                              # control: the default list owns it
  [[ "$output" == *"own marketplace: mk"* ]]
  own_sync "$BATS_TEST_TMPDIR/c" TOOLKIT_REMOTE_MATCH='stevengonsalvez/plugly-toolkit'    # an exact literal still owns it
  [[ "$output" == *"own marketplace: mk"* ]]
  # a repository the default list denies: only an explicit literal for it grants ownership, a glob never does
  clone_with_origin "$BATS_TEST_TMPDIR/d" https://github.com/someone/other-repo.git
  mkdir -p "$BATS_TEST_TMPDIR/globdir/someone" && : > "$BATS_TEST_TMPDIR/globdir/someone/other-repo"
  own_sync "$BATS_TEST_TMPDIR/d"
  [[ "$output" == *"no own marketplaces registered"* ]] || { echo "the default list owned an unlisted repo"; return 1; }
  own_sync "$BATS_TEST_TMPDIR/d" TOOLKIT_REMOTE_MATCH='someone/other-repo'
  [[ "$output" == *"own marketplace: mk"* ]] || { echo "an explicit literal did not grant ownership"; return 1; }
  own_sync "$BATS_TEST_TMPDIR/d" TOOLKIT_REMOTE_MATCH='*/*'
  [[ "$output" == *"no own marketplaces registered"* ]] || { echo "a glob granted ownership of an unlisted repo"; return 1; }
  own_sync "$BATS_TEST_TMPDIR/c" TOOLKIT_REMOTE_MATCH='*/*'
  [[ "$output" == *"no own marketplaces registered"* ]] || { echo "a glob in TOOLKIT_REMOTE_MATCH was expanded"; return 1; }
  own_sync "$BATS_TEST_TMPDIR/c" TOOLKIT_REMOTE_MATCH='*'
  [[ "$output" == *"no own marketplaces registered"* ]]
}

@test "opencode is a default apm target and gets agents it can load, not the Claude-format ones" {
  # apm copies agent files unchanged. OpenCode refuses an agent whose tools is not a name-to-boolean mapping, and
  # Claude Code reads such a mapping as all tools. Each agent set is its own package, scoped to the targets that load it.
  for m in "$REPO_ROOT/apm.yml" "$REPO_ROOT/apm/apm.yml"; do
    yq -r '.targets[]' "$m" | grep -qx opencode || { echo "$m: opencode is not a default target" >&2; return 1; }
  done
  [ ! -e "$REPO_ROOT/.apm/agents" ] || { echo "root .apm/agents would deploy Claude-format agents to opencode" >&2; return 1; }
  [ "$(yq -o=json -I0 '.targets' "$REPO_ROOT/packages/toolkit-agents-opencode/apm.yml")" = '["opencode"]' ]
  # exact lists: a negated pipeline (! a | grep) never fails a bats test, so compare the whole value
  [ "$(yq -o=json -I0 '.targets' "$REPO_ROOT/packages/toolkit-agents/apm.yml")" = '["claude","copilot","gemini","antigravity","agent-skills"]' ]
  # Codex gets skills only until it has per-target agents that keep read-only agents read-only (issue #330)
  [ "$(yq -r '.targets[] | select(. == "codex")' "$REPO_ROOT/packages/toolkit-agents/apm.yml")" = "" ]
  yq -r '.targets[]' "$REPO_ROOT/apm.yml" | grep -qx codex || { echo "codex is not a default target, so it gets no skills" >&2; return 1; }
  for p in toolkit-agents toolkit-agents-opencode; do
    yq -r '.dependencies.apm[]' "$REPO_ROOT/apm.yml" | grep -q "^stevengonsalvez/plugly-toolkit/packages/$p#" \
      || { echo "root apm.yml does not depend on packages/$p" >&2; return 1; }
  done
  n=0
  while IFS= read -r f; do
    n=$((n + 1))
    [ "$(yq --front-matter=extract -r '.permission | type' "$f")" = "!!map" ] || { echo "$f: permission is not a mapping" >&2; return 1; }
    [ "$(yq --front-matter=extract -r 'has("tools")' "$f")" = false ] || { echo "$f: a tools mapping would be written as allow rules" >&2; return 1; }
    [ "$(yq --front-matter=extract -r '.mode' "$f")" = subagent ] || { echo "$f: mode is not subagent" >&2; return 1; }
  done < <(find "$REPO_ROOT/packages/toolkit-agents-opencode/.apm/agents" -type f)
  [ "$n" -eq "$(find "$REPO_ROOT/packages/toolkit-agents/.apm/agents" -name '*.md' | wc -l)" ]
  while IFS= read -r f; do
    # not yq: several Claude descriptions are not valid YAML, which Claude Code tolerates
    awk '/^---$/ {n++} n == 1 && /^tools:/ {t = 1; next} t && /^[[:space:]]+"?[A-Za-z*]+"?: *(true|false)/ {bad = 1} t && /^[^[:space:]]/ {t = 0} END {exit bad}' "$f" \
      || { echo "$f: a tools mapping makes Claude Code grant all tools" >&2; return 1; }
  done < <(find "$REPO_ROOT/packages/toolkit-agents/.apm/agents" -name '*.md')
}

@test "the root plugin.json names no agents: apm would deploy them to every target, opencode included" {
  # apm reads plugin.json as a package manifest and copies what its agents key names to every target of the install. The
  # agents reach each target through packages/toolkit-agents (Claude format) and packages/toolkit-agents-opencode.
  [ "$(jq -r 'has("agents")' "$REPO_ROOT/plugin.json")" = false ]
  [ "$(jq -r '.skills' "$REPO_ROOT/plugin.json")" = "./skills/" ]
}

@test "external-dependencies.yaml and apm manifests carry no retired memory id" {
  # plugly-memory replaced reflect + reflect-kb; a leftover entry would install a second set of memory hooks.
  mapfile -t FILES < <(find "$REPO_ROOT" -path "$REPO_ROOT/.git" -prune -o \( -name apm.yml -o -name apm.yaml -o -name external-dependencies.yaml \) -print)
  [ "${#FILES[@]}" -ge 2 ]
  run grep -nE 'reflect@agents-in-a-box|reflect-learning@agents-in-a-box|@ainb-reflect-memory|@ainb-toolkit|stevengonsalvez/reflect-kb' "${FILES[@]}"
  [ "$status" -eq 1 ]
  [ -z "$output" ]
}

@test "the removed rule trees and old baseline locations stay gone" {
  # Archived at tag archive/pre-apm-cleanup; baselines now live only under baselines/.
  # Tracked files, not directories: an empty leftover directory is not on main.
  local p tracked
  for p in cursor cline roo amazonq claude-desktop general-rules clawdhub ccstatusline otel knowledge workflows \
           claude-code-4.5 codex gemini copilot antigravity utilities/output-styles; do
    tracked="$(git -C "$REPO_ROOT" ls-files -- "$p")" || { echo "git ls-files failed for $p" >&2; return 1; }
    [ -z "$tracked" ] || { echo "$p is back on main" >&2; return 1; }
  done
}

@test "baselines hold the reference home files and no apm manifest or apm-readable file lists or shapes them" {
  local f found
  for f in claude-code-4.5/CLAUDE.md claude-code-4.5/settings.json claude-code-4.5/statusline.sh \
           claude-code-4.5/output-styles/direct-objective.md codex/AGENTS.md codex/config.toml \
           copilot/AGENTS.md copilot/statusline.sh copilot/test_statusline.sh antigravity/statusline.sh \
           antigravity/test_statusline.sh gemini/GEMINI.md gemini/settings.json README.md; do
    [ -f "$REPO_ROOT/baselines/$f" ] || { echo "baselines/$f missing" >&2; return 1; }
  done
  # Nothing apm reads as a skill, agent, instruction or package may sit under baselines/.
  found="$(find "$REPO_ROOT/baselines" \( -name SKILL.md -o -name .apm -o -name '*.agent.md' -o -name '*.instructions.md' \) -print)" \
    || { echo "find failed under baselines" >&2; return 1; }
  [ -z "$found" ] || { echo "apm-readable files under baselines/: $found" >&2; return 1; }
  # bash 3.2 (macOS) has no mapfile
  local FILES=()
  while IFS= read -r f; do FILES[${#FILES[@]}]="$f"; done < <(find "$REPO_ROOT" -path "$REPO_ROOT/.git" -prune -o -path "$REPO_ROOT/node_modules" -prune -o \
    \( -name apm.yml -o -name apm.yaml -o -name plugin.json -o -name marketplace.json \) -print)
  [ "${#FILES[@]}" -ge 2 ]
  run grep -nE 'baselines' "${FILES[@]}"
  [ "$status" -eq 1 ]
  [ -z "$output" ]
}

@test "a CLI tool is listed under external-packages, never under agent-skills (issue 62)" {
  # agent-skills entries are skill repos cloned or pinned for their SKILL.md; an entry with a cli: and an install: line is a tool
  # that its install line installs, and a clone of its source repo leaves a directory with no SKILL.md.
  M="$REPO_ROOT/external-dependencies.yaml"
  run bash -c "yq -o=json '.\"agent-skills\"' '$M' | jq -r '.[] | select(has(\"cli\") or has(\"install\")) | .name'"
  [ "$status" -eq 0 ]
  [ -z "$output" ] || { echo "CLI tools under agent-skills: $output" >&2; return 1; }
  for n in mcporter graphify; do
    [ "$(yq -o=json '."external-packages"' "$M" | jq -r --arg n "$n" '[.[] | select(.name==$n and (.cli|type=="string") and (.install|type=="string"))] | length')" = 1 ] \
      || { echo "$n is not an external-packages entry with a cli and an install line" >&2; return 1; }
  done
}

#!/usr/bin/env bash
# Sandbox-HOME proof of the marketplace rename upgrade path with the REAL Claude CLI.
#
# A machine registered under the pre-rename marketplace id (ainb-toolkit) must keep
# updating in place with the documented commands, and must be able to move to the new
# id with the documented chain (README, "Renamed from ainb-toolkit"):
#   claude plugin marketplace update ainb-toolkit
#   claude plugin update <plugin>@ainb-toolkit
#
# Isolation: HOME and CLAUDE_CONFIG_DIR are throwaway and git traffic for the GitHub
# sources is rewritten to a local repository, so nothing touches the network or the
# real config. Plugins sourced from external repositories are dropped from both
# manifests: only the plugins this repo ships are exercised.
#
# Fails when the CLI is available and any scenario misbehaves. Skips only when
# claude, jq or git is not installed.
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
for tool in claude jq git; do
  command -v "$tool" >/dev/null 2>&1 || { echo "SKIP: $tool not available"; exit 0; }
done

SB="$(mktemp -d)"
trap 'rm -rf "$SB"' EXIT
export GIT_CONFIG_NOSYSTEM=1
# Sandbox git and claude config before the first call of either: nothing reads or writes the real ones.
export GIT_CONFIG_GLOBAL="$SB/gitconfig" XDG_CONFIG_HOME="$SB/xdg"
mkdir -p "$XDG_CONFIG_HOME"
fail() { echo "FAIL: $*" >&2; exit 1; }

# PIN is the last main commit before the rename merged: its manifest and plugin sources
# are exactly what shipped under the old name.
PIN=1d58c802fa7de5fb1b9b531a435c7ba2775f9840
SRC="$SB/src"; mkdir -p "$SRC/legacy" "$SRC/renamed"
git -C "$REPO_ROOT" archive HEAD | tar -x -C "$SRC/renamed"
if git -C "$REPO_ROOT" cat-file -e "$PIN^{commit}" 2>/dev/null; then
  git -C "$REPO_ROOT" archive "$PIN" | tar -x -C "$SRC/legacy"
  echo "legacy tree: pinned pre-rename revision ${PIN:0:12}"
else
  echo "NOTE: $PIN is not in this clone (shallow?); using a legacy tree rewritten from HEAD."
  git -C "$REPO_ROOT" archive HEAD | tar -x -C "$SRC/legacy"
  jq '.name = "ainb-toolkit"' "$SRC/legacy/.claude-plugin/marketplace.json" > "$SB/m.json" \
    && mv "$SB/m.json" "$SRC/legacy/.claude-plugin/marketplace.json" || fail "legacy manifest rewrite"
fi
[ "$(jq -r .name "$SRC/legacy/.claude-plugin/marketplace.json")" = ainb-toolkit ] || fail "legacy marketplace is not named ainb-toolkit"

for tree in legacy renamed; do
  manifest="$SRC/$tree/.claude-plugin/marketplace.json"
  jq '.plugins |= map(select(.source | type == "string"))' "$manifest" > "$SB/m.json" \
    && mv "$SB/m.json" "$manifest" || fail "$tree manifest rewrite"
done
PLUGINS="$(jq -r '.plugins[].name' "$SRC/legacy/.claude-plugin/marketplace.json")" || fail "cannot list the legacy plugins"
[ "$(echo "$PLUGINS" | wc -l)" -ge 4 ] || fail "expected the locally shipped plugins, got: $PLUGINS"

set_versions() { # set_versions <tree> <version>: every locally shipped plugin manifest
  local plugin file
  for plugin in $PLUGINS; do
    for file in "$1/plugins/$plugin/.claude-plugin/plugin.json" "$1/plugins/$plugin/plugin.json"; do
      if [ -f "$file" ]; then
        jq --arg v "$2" '.version = $v' "$file" > "$SB/p.json" && mv "$SB/p.json" "$file" || return 1
      fi
    done
  done
  return 0
}
set_versions "$SRC/renamed" 9.9.9 || fail "version rewrite"

ORIGIN="$SB/origin.git"
git init -q --bare "$ORIGIN"
publish() { # publish <tree> <message>
  local work="$SB/work"; rm -rf "$work"; git clone -q "$ORIGIN" "$work" 2>/dev/null
  git -C "$work" checkout -q -B main
  find "$work" -mindepth 1 -maxdepth 1 -not -name .git -exec rm -rf {} +
  cp -R "$1"/. "$work"/
  git -C "$work" add -A
  git -C "$work" -c user.name=t -c user.email=t@t -c commit.gpgsign=false commit -q -m "$2"
  git -C "$work" push -q origin main:main
  git -C "$ORIGIN" symbolic-ref HEAD refs/heads/main
}

new_home() { # new_home <name>: fresh HOME whose GitHub sources resolve to the local origin
  export HOME="$SB/home-$1"; mkdir -p "$HOME"
  export CLAUDE_CONFIG_DIR="$HOME/.claude"
  export GIT_CONFIG_GLOBAL="$HOME/.gitconfig" XDG_CONFIG_HOME="$HOME/.config"
  mkdir -p "$XDG_CONFIG_HOME"
  local name url
  git config --global uploadpack.allowAnySHA1InWant true
  for name in ainb-toolkit plugly-toolkit; do
    for url in "https://github.com/stevengonsalvez/$name.git" "https://github.com/stevengonsalvez/$name"; do
      git config --global --add "url.file://$ORIGIN.insteadOf" "$url"
    done
  done
}

registry() { REG="$(claude plugin list --json)" || fail "claude plugin list --json failed"; }
count_of() { registry; jq -r --arg p "$1" '[.[] | select((.id | split("@")[0]) == $p and .scope != "session")] | length' <<<"$REG"; }
field_of() { registry; jq -r --arg id "$1" --arg f "$2" '.[] | select(.id == $id) | .[$f]' <<<"$REG"; }

# --- 1. legacy machine: every shipped plugin registered under ainb-toolkit -------
echo "== legacy machine: the documented update commands upgrade in place =="
publish "$SRC/legacy" "legacy manifest"
new_home legacy
claude plugin marketplace add stevengonsalvez/ainb-toolkit >/dev/null || fail "legacy marketplace add"
mkdir -p "$SB/oldver"   # no associative arrays: macOS ships Bash 3.2
for plugin in $PLUGINS; do
  claude plugin install "$plugin@ainb-toolkit" >/dev/null || fail "legacy install of $plugin"
  field_of "$plugin@ainb-toolkit" version > "$SB/oldver/$plugin"
  [ "$(cat "$SB/oldver/$plugin")" != 9.9.9 ] || fail "$plugin legacy version is already the new one"
done
publish "$SRC/renamed" "rename + newer plugins"
claude plugin marketplace update ainb-toolkit >/dev/null || fail "marketplace update ainb-toolkit"
for plugin in $PLUGINS; do
  claude plugin update "$plugin@ainb-toolkit" >/dev/null || fail "plugin update $plugin@ainb-toolkit"
  [ "$(field_of "$plugin@ainb-toolkit" version)" = 9.9.9 ] || fail "$plugin did not update from $(cat "$SB/oldver/$plugin") to 9.9.9"
  [ "$(field_of "$plugin@ainb-toolkit" enabled)" = true ] || fail "$plugin is not enabled after the upgrade"
  [ "$(count_of "$plugin")" = 1 ] || { echo "$REG" | jq -c '.[].id'; fail "$plugin is registered $(count_of "$plugin") times"; }
  claude plugin details "$plugin@ainb-toolkit" >/dev/null 2>&1 || fail "$plugin does not load after the upgrade"
  echo "  ok $plugin $(cat "$SB/oldver/$plugin") -> 9.9.9, enabled, one registration"
done
echo "PASS: all $(echo "$PLUGINS" | wc -l | tr -d ' ') shipped plugins upgraded under ainb-toolkit"

# --- 2. rerunning the same commands is a no-op success ----------------------------
claude plugin marketplace update ainb-toolkit >/dev/null || fail "rerun: marketplace update"
for plugin in $PLUGINS; do
  claude plugin update "$plugin@ainb-toolkit" >/dev/null || fail "rerun: plugin update $plugin"
  [ "$(count_of "$plugin")" = 1 ] || fail "rerun duplicated $plugin"
done
echo "PASS: rerun is idempotent"

# --- 3. the documented move to the new id keeps a working copy until the new one is confirmed
echo "== move to the plugly-toolkit id =="
claude plugin marketplace add stevengonsalvez/plugly-toolkit >/dev/null || fail "new marketplace add"
claude plugin install godmode@plugly-toolkit >/dev/null || fail "godmode install under the new id"
[ "$(field_of godmode@plugly-toolkit enabled)" = true ] || fail "godmode@plugly-toolkit is not enabled"
claude plugin uninstall godmode@ainb-toolkit >/dev/null || fail "uninstall of the old godmode copy"
[ "$(count_of godmode)" = 1 ] || fail "godmode must be registered exactly once after the move"
[ "$(field_of godmode@plugly-toolkit version)" = 9.9.9 ] || fail "godmode@plugly-toolkit is not at 9.9.9"
echo "PASS: godmode moved from ainb-toolkit to plugly-toolkit with one registration"

echo "E2E legacy upgrade: all green"

#!/usr/bin/env bats
# scripts/apm-pin.py --check: every dependency must be pinned to a full commit sha.

ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
SHA=0123456789abcdef0123456789abcdef01234567

manifest() { printf 'dependencies:\n  apm:\n    - %s\n' "$1" >"$BATS_TEST_TMPDIR/m.yml"; }

@test "a full 40-hex sha passes" {
  manifest "owner/repo#$SHA"
  run python3 "$ROOT/scripts/apm-pin.py" --check "$BATS_TEST_TMPDIR/m.yml"
  [ "$status" -eq 0 ]
}

@test "unpinned, branch, tag and short-sha refs fail" {
  for ref in "owner/repo" "owner/repo#main" "owner/repo#v1.2.3" "owner/repo#${SHA:0:12}" "owner/repo/sub/dir#HEAD"; do
    manifest "$ref"
    run python3 "$ROOT/scripts/apm-pin.py" --check "$BATS_TEST_TMPDIR/m.yml"
    [ "$status" -ne 0 ]
  done
}

@test "the wrapper may leave only the own root entry unpinned" {
  manifest "stevengonsalvez/plugly-toolkit"
  run python3 "$ROOT/scripts/apm-pin.py" --check --wrapper "$BATS_TEST_TMPDIR/m.yml"
  [ "$status" -eq 0 ]
  run python3 "$ROOT/scripts/apm-pin.py" --check "$BATS_TEST_TMPDIR/m.yml"
  [ "$status" -ne 0 ]
  manifest "stevengonsalvez/plugly-toolkit#main"
  run python3 "$ROOT/scripts/apm-pin.py" --check --wrapper "$BATS_TEST_TMPDIR/m.yml"
  [ "$status" -ne 0 ]
  manifest "someone/else"
  run python3 "$ROOT/scripts/apm-pin.py" --check --wrapper "$BATS_TEST_TMPDIR/m.yml"
  [ "$status" -ne 0 ]
}

@test "an own package pin that is neither the last commit that touched the package nor content-identical to it is stale" {
  cd "$ROOT"
  [ "$(git rev-parse --is-shallow-repository)" = false ] || skip "shallow clone"
  last="$(git log -1 --format=%H -- packages/qe-agent-pack)"
  manifest "stevengonsalvez/plugly-toolkit/packages/qe-agent-pack#$last"
  run python3 scripts/apm-pin.py --check "$BATS_TEST_TMPDIR/m.yml"
  [ "$status" -eq 0 ]
  manifest "stevengonsalvez/plugly-toolkit/packages/qe-agent-pack#$SHA"
  run python3 scripts/apm-pin.py --check "$BATS_TEST_TMPDIR/m.yml"
  [ "$status" -ne 0 ]
  [[ "$output" == *"stale own pin (want $last)"* ]]
}

@test "the committed manifests pass" {
  cd "$ROOT"
  # own plugin pins are compared with git history; the CI job APM manifest pins runs this on a full clone
  [ "$(git rev-parse --is-shallow-repository)" = false ] || skip "shallow clone"
  run python3 scripts/apm-pin.py --check apm.yml
  [ "$status" -eq 0 ]
  run python3 scripts/apm-pin.py --check --wrapper apm/apm.yml
  [ "$status" -eq 0 ]
}

# Own pins after a squash merge (issue 333). A throwaway repo: commit A, a side branch with commit B that changes the package,
# and a main branch where one squash commit C has the same package content as B but is a different commit.
squash_repo() {
  R="$BATS_TEST_TMPDIR/repo"; mkdir -p "$R/packages/foo"; cd "$R"
  git init -q -b main; git config user.email t@t; git config user.name t; git config commit.gpgsign false
  echo one >packages/foo/f.txt; git add .; git commit -qm A; A=$(git rev-parse HEAD)
  git checkout -q -b side; echo two >packages/foo/f.txt; git commit -qam B; B=$(git rev-parse HEAD)
  git checkout -q main; echo two >packages/foo/f.txt; git commit -qam "squash of B"; C=$(git rev-parse HEAD)
  echo other >other.txt; git add .; git commit -qm "later change elsewhere"
  PIN() { printf 'dependencies:\n  apm:\n    - stevengonsalvez/plugly-toolkit/packages/foo#%s\n' "$1" >"$BATS_TEST_TMPDIR/m.yml"; }
}

@test "an own pin to a commit whose package content equals main passes (a squash merge replaced that commit)" {
  squash_repo
  PIN "$B"
  run python3 "$ROOT/scripts/apm-pin.py" --check "$BATS_TEST_TMPDIR/m.yml"
  [ "$status" -eq 0 ]
}

@test "an own pin to the last-touch commit still passes" {
  squash_repo
  PIN "$C"
  run python3 "$ROOT/scripts/apm-pin.py" --check "$BATS_TEST_TMPDIR/m.yml"
  [ "$status" -eq 0 ]
}

@test "an own pin to a commit whose package content differs from main fails as stale" {
  squash_repo
  PIN "$A"
  run python3 "$ROOT/scripts/apm-pin.py" --check "$BATS_TEST_TMPDIR/m.yml"
  [ "$status" -ne 0 ]
  [[ "$output" == *"stale own pin (want $C)"* ]]
}

@test "an own pin to a commit that is not in the checkout fails, not passes" {
  squash_repo
  PIN "$SHA"
  run python3 "$ROOT/scripts/apm-pin.py" --check "$BATS_TEST_TMPDIR/m.yml"
  [ "$status" -ne 0 ]
  [[ "$output" == *"stale own pin"* ]]
}

@test "an own pin set to a tree id is refused, even when that tree holds the same package content (point 2)" {
  squash_repo
  PIN "$(git rev-parse "$C^{tree}")"
  run python3 "$ROOT/scripts/apm-pin.py" --check "$BATS_TEST_TMPDIR/m.yml"
  [ "$status" -ne 0 ]
  [[ "$output" == *"stale own pin"* ]]
}

@test "an own pin to a commit that only the origin holds is fetched and passes (the pull request branch is gone from the clone)" {
  squash_repo
  git init -q --bare "$BATS_TEST_TMPDIR/origin.git"
  git remote add origin "$BATS_TEST_TMPDIR/origin.git"
  git push -q origin main side
  # file:// so the clone copies only what it needs: a plain path would hard-link every object, the missing commit included
  git clone -q --single-branch --branch main "file://$BATS_TEST_TMPDIR/origin.git" "$BATS_TEST_TMPDIR/clone"
  cd "$BATS_TEST_TMPDIR/clone"
  if git cat-file -e "$B" 2>/dev/null; then echo "the clone already holds the pinned commit" >&2; false; fi
  PIN "$B"
  run python3 "$ROOT/scripts/apm-pin.py" --check "$BATS_TEST_TMPDIR/m.yml"
  [ "$status" -eq 0 ]
  git cat-file -e "$B"
}

@test "an own pin to a commit the origin does not hold fails and says the fetch failed" {
  squash_repo
  git init -q --bare "$BATS_TEST_TMPDIR/origin.git"
  git remote add origin "$BATS_TEST_TMPDIR/origin.git"
  git push -q origin main
  PIN "$SHA"
  run python3 "$ROOT/scripts/apm-pin.py" --check "$BATS_TEST_TMPDIR/m.yml"
  [ "$status" -ne 0 ]
  [[ "$output" == *"stale own pin"* ]]
  [[ "$output" == *"fetch"* ]]
}

@test "the fetch runs the ssh command the caller set, GIT_SSH_COMMAND or core.sshCommand, and does not replace it" {
  squash_repo
  printf '#!/bin/sh\necho "$0" >> "%s"\nexit 1\n' "$BATS_TEST_TMPDIR/ssh-used" >"$BATS_TEST_TMPDIR/my-ssh"
  chmod +x "$BATS_TEST_TMPDIR/my-ssh"
  git remote add origin ssh://nohost.invalid/repo.git
  PIN "$SHA"
  GIT_SSH_COMMAND="$BATS_TEST_TMPDIR/my-ssh" run python3 "$ROOT/scripts/apm-pin.py" --check "$BATS_TEST_TMPDIR/m.yml"
  [ "$status" -ne 0 ]
  [ -s "$BATS_TEST_TMPDIR/ssh-used" ]
  : >"$BATS_TEST_TMPDIR/ssh-used"
  unset GIT_SSH_COMMAND
  git config core.sshCommand "$BATS_TEST_TMPDIR/my-ssh"
  run python3 "$ROOT/scripts/apm-pin.py" --check "$BATS_TEST_TMPDIR/m.yml"
  [ "$status" -ne 0 ]
  [ -s "$BATS_TEST_TMPDIR/ssh-used" ]
}

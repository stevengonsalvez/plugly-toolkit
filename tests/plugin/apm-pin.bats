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

@test "an own package pin must be the last commit that touched the package" {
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

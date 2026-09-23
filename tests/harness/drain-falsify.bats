#!/usr/bin/env bats
#
# scripts/drain/falsify.sh (AB#546 falsification-as-evidence, mechanised) and
# scripts/drain/check-batch-belongs.sh (AB#597 wrong-backlog belt). Both replace
# a fragile manual step from the AB#592–598 drain with a checkable mechanism.

setup() {
  REPO="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
  FAL="${REPO}/scripts/drain/falsify.sh"
  BEL="${REPO}/scripts/drain/check-batch-belongs.sh"
  TMP="$(mktemp -d)"
}
teardown() {
  [ -n "${TMP:-}" ] && rm -rf "$TMP"
  true
}

# A worktree whose base has NO feature and whose branch adds the feature plus a
# NEW test that depends on it. Sets W and BASE in the CALLER's shell — never via
# command substitution, which would trap BASE in a subshell.
_fixture() {
  W="$TMP/repo"
  mkdir -p "$W"
  git -C "$W" init -q
  git -C "$W" config user.email t@t
  git -C "$W" config user.name t
  printf 'feature() { return 1; }\n' >"$W/impl.sh"
  git -C "$W" add impl.sh
  git -C "$W" commit -qm base
  BASE="$(git -C "$W" rev-parse HEAD)"
  printf 'feature() { return 0; }\n' >"$W/impl.sh"
  printf '. ./impl.sh; feature && echo PASS || { echo FAIL; exit 1; }\n' >"$W/test.sh"
  git -C "$W" add impl.sh test.sh
  git -C "$W" commit -qm feat
}

@test "falsify: a test that depends on the impl fails on base (exit 0, falsified)" {
  _fixture
  run bash "$FAL" --worktree "$W" --base "$BASE" --impl impl.sh --test 'bash test.sh' --quiet
  echo "status=$status output=$output"
  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | jq -r '.falsified')" = "true" ]
}

@test "falsify: restores the working tree byte-for-byte afterwards" {
  _fixture
  before="$(cat "$W/impl.sh")"
  run bash "$FAL" --worktree "$W" --base "$BASE" --impl impl.sh --test 'bash test.sh' --quiet
  [ "$status" -eq 0 ]
  [ "$(cat "$W/impl.sh")" = "$before" ]
}

@test "falsify: a test that does NOT depend on the impl passes on base (exit 3)" {
  _fixture
  run bash "$FAL" --worktree "$W" --base "$BASE" --impl impl.sh --test 'true' --quiet
  echo "status=$status output=$output"
  [ "$status" -eq 3 ]
  [ "$(printf '%s' "$output" | jq -r '.falsified')" = "false" ]
}

@test "falsify: a base that does not resolve fails closed (exit 65), not silently green" {
  _fixture
  run bash "$FAL" --worktree "$W" --base 0000000000000000000000000000000000000000 --impl impl.sh --test 'true' --quiet
  [ "$status" -eq 65 ]
}

@test "belongs: every item carrying the component passes (exit 0)" {
  run bash -c "echo '[{\"id\":1,\"fields\":{\"C\":\"252\"}},{\"id\":2,\"fields\":{\"C\":\"252\"}}]' | bash '$BEL' --items - --field '.fields.C' --value 252 --quiet"
  echo "status=$status output=$output"
  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | jq -r '.belongs')" = "true" ]
}

@test "belongs: a mismatched OR an unset component both stop the batch (exit 3, fail closed)" {
  run bash -c "echo '{\"items\":[{\"id\":1,\"fields\":{\"C\":\"252\"}},{\"number\":2,\"fields\":{\"C\":\"999\"}},{\"id\":3,\"fields\":{}}]}' | bash '$BEL' --items - --field '.fields.C' --value 252 --quiet"
  echo "status=$status output=$output"
  [ "$status" -eq 3 ]
  [ "$(printf '%s' "$output" | jq -r '.foreign | length')" -eq 2 ]
}

@test "belongs: a malformed field path fails closed (exit 65), not green" {
  run bash -c "echo '[]' | bash '$BEL' --items - --field '.fields[' --value 252 --quiet"
  [ "$status" -eq 65 ]
}

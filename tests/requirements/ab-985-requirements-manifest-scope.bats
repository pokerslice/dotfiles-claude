#!/usr/bin/env bats
# @verifies REQ-636
# AB#985 spec pass — REQ-636 "Requirement-mapped verification is a precondition
# of governed work". One test per Requirement scenario, named
# `REQ-636: <scenario> - <detail>`.
#
# Actor: the Operator. Task: Start governed work on a change. Questions: the
# scope verdict (scripts/drain/check-scope.sh: exit 0 in scope, 3 excess) and
# the adoption verdict (scripts/verify-requirement-adoption.sh: exit 0 adopted,
# 3 refused). This item's slice: a change that adds ids to
# .claude/requirements.json which its own new tests name keeps the manifest
# current and must not trip a scope stop; any other manifest change still does.
#
# The annotation token is assembled at runtime: tests/ is a scanned adoption
# root, so a literal token plus a fixture id would enrol the fixture in this
# repository's own adoption scan.
bats_require_minimum_version 1.5.0
ann() { printf '# @%s REQ-%s\n' 'verifies' "$1"; }

setup() {
  REPO="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd -P)"
  SCOPE="${REPO}/scripts/drain/check-scope.sh"
  ADOPT="${REPO}/scripts/verify-requirement-adoption.sh"
  export DRAIN_HOOK_LIB="${REPO}/home/hooks/lib.sh"
  WS="$BATS_TEST_TMPDIR/proj"
}

# --- Givens -----------------------------------------------------------------

a_project_with_requirement_mapped_verification() {
  mkdir -p "$WS/.claude" "$WS/tests"
  git init -q -b main "$WS"
  git -C "$WS" config user.email tester@example.com
  git -C "$WS" config user.name Tester
  git -C "$WS" config commit.gpgsign false
  printf '{"component":"fixture","test_roots":["tests"],"requirements":[{"id":"REQ-9001"}]}' \
    >"$WS/.claude/requirements.json"
  ann 9001 >"$WS/tests/sample-9001.bats"
  git -C "$WS" add -f -A
  git -C "$WS" commit -q -m base
  git -C "$WS" checkout -q -b change
}

a_change_commits() {  # <message>
  git -C "$WS" add -f -A
  git -C "$WS" commit -q -m "$1"
}

# --- Tasks / Questions -------------------------------------------------------

operator_checks_scope_of_change() {
  bash "$SCOPE" --worktree "$WS" --base main --item "AB#985" --glob 'tests/**'
}

operator_checks_adoption() {
  bash "$ADOPT" --repo "$WS"
}

# --- Scenarios --------------------------------------------------------------

@test "REQ-636: A project with requirement-mapped verification is operated on - its own new test and manifest id raise no scope stop" {
  a_project_with_requirement_mapped_verification
  ann 9002 >"$WS/tests/sample-9002.bats"
  printf '{"component":"fixture","test_roots":["tests"],"requirements":[{"id":"REQ-9001"},{"id":"REQ-9002"}]}' \
    >"$WS/.claude/requirements.json"
  a_change_commits "add a requirement and the test that verifies it"

  run --separate-stderr operator_checks_scope_of_change
  [ "$status" -eq 0 ]
  [ "$(jq -r '.excess | length' <<<"$output")" -eq 0 ]

  run --separate-stderr operator_checks_adoption
  [ "$status" -eq 0 ]
  [ "$(jq -r '.adopted' <<<"$output")" = "true" ]
}

@test "REQ-636: A project without requirement-mapped verification is refused - a manifest id no test names is a scope stop and an adoption refusal" {
  a_project_with_requirement_mapped_verification
  printf '{"component":"fixture","test_roots":["tests"],"requirements":[{"id":"REQ-9001"},{"id":"REQ-9003"}]}' \
    >"$WS/.claude/requirements.json"
  a_change_commits "declare a requirement nothing verifies"

  run --separate-stderr operator_checks_scope_of_change
  [ "$status" -eq 3 ]
  [ "$(jq -r '.excess | index(".claude/requirements.json") != null' <<<"$output")" = "true" ]

  run --separate-stderr operator_checks_adoption
  [ "$status" -eq 3 ]
  [ "$(jq -r '.adopted' <<<"$output")" = "false" ]
  # the missing adoption artifact is named
  [[ "$output" == *"REQ-9003"* ]]
}

@test "REQ-636: Adoption is enforced by a gate, not by prose - a manifest edit that is not purely adding ids its own tests name is a scope stop" {
  a_project_with_requirement_mapped_verification
  # a new test AND a manifest edit that also drops an existing id and
  # redirects the scanned roots: not "ids its own new tests name"
  ann 9002 >"$WS/tests/sample-9002.bats"
  printf '{"component":"fixture","test_roots":["."],"requirements":[{"id":"REQ-9002"}]}' \
    >"$WS/.claude/requirements.json"
  a_change_commits "rewrite the manifest"

  run --separate-stderr operator_checks_scope_of_change
  [ "$status" -eq 3 ]                                  # the exit status is the gate
  [ "$(jq -r '.excess | index(".claude/requirements.json") != null' <<<"$output")" = "true" ]
}

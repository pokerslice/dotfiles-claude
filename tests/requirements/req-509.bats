#!/usr/bin/env bats
# @verifies REQ-509
# REQ-509 — "Board platforms plug in behind a stable port interface"
#
# The acceptance suite for REQ-509 is the adapter-conformance suite itself,
# which lives at tests/harness/port-conformance.bats (it is a mechanism's own
# fixture set, and it is parameterized by adapter). record-verification.sh only
# harvests tests/requirements/, so this file is the requirements-lane record:
# the cheap static properties are asserted directly, and the behavioural core is
# asserted by RUNNING the conformance suite and requiring it to pass with a
# non-empty plan — a filter that matched nothing would otherwise "pass".
#
# Companion coverage: board-port-adapter-defects.bats (the AzDO adapter defects
# found during v2 refinement) also carries @verifies REQ-509.
REPO_ROOT="${BATS_TEST_DIRNAME}/../.."

setup() {
  cd "$REPO_ROOT" || exit 1
  export AZDO_DISABLE_AAD=1
  unset AZURE_DEVOPS_EXT_PAT
  # shellcheck source=/dev/null
  source scripts/boards/contract.sh
}

# run_conformance <filter> — run the conformance suite against the reference
# adapter, restricted to matching tests. Fails if the suite fails OR if the
# filter selected nothing.
# DEFERRED: AB#970 — duplicate-helper
run_conformance() {
  run env BOARD_CONFORMANCE_ADAPTER=mock bats -f "$1" --tap tests/harness/port-conformance.bats
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  local plan count
  # No plan line falls through to the check below, which names it.
  plan="$(grep -m1 -oE '^1\.\.[0-9]+' <<<"$output" || true)"
  count="${plan#1..}"
  [ -n "$count" ] || { echo "the conformance filter '$1' printed no TAP plan — this assertion would pass vacuously"; return 1; }
  [ "$count" -gt 0 ] || { echo "the conformance filter '$1' selected no tests — this assertion would pass vacuously"; return 1; }
}

@test "REQ-509: the port's contract is normative and carries a version" {
  run board_contract_version
  [ "$status" -eq 0 ]
  [[ "$output" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]
  # It declares every operation's inputs, output and outcomes...
  grep -q 'Output on stdout' docs/board-port.md
  grep -q 'PERFORMED means' docs/board-port.md
  # ...and the configuration each platform requires.
  grep -q '## Configuration contract' docs/board-port.md
}

@test "REQ-509: the contract and the dispatcher declare the same operation set" {
  local from_doc from_port
  from_doc="$(board_contract_operations | LC_ALL=C sort)"
  from_port="$(board_port_public_operations | LC_ALL=C sort)"
  [ -n "$from_doc" ]
  [ "$from_doc" = "$from_port" ]
}

@test "REQ-509: unsupported is a distinct outcome, reserved and not reused" {
  # Reserved in the document...
  grep -qi 'Never returned for any other reason' docs/board-port.md
  # ...and observable at the port: an operation the reference platform cannot
  # express exits 2, while a genuine failure does not.
  local cfg="${BATS_TEST_TMPDIR}/board.env"
  printf 'BOARD_PLATFORM=mock\n' >"$cfg"

  run env BOARD_CONFIG="$cfg" MOCK_BOARD_STATE="${BATS_TEST_TMPDIR}/b.json" \
    bash scripts/boards/port.sh query "SELECT [System.Id] FROM WorkItems"
  [ "$status" -eq 2 ]

  run env BOARD_CONFIG="$cfg" MOCK_BOARD_STATE="${BATS_TEST_TMPDIR}/b.json" \
    bash scripts/boards/port.sh link_items 1 2 NotALinkType
  [ "$status" -ne 2 ]
  [ "$status" -ne 0 ]
}

@test "REQ-509: no platform-specific board access exists outside an adapter" {
  local hits
  hits="$(find ./scripts ./home -type f -name '*.sh' \
    ! -path './scripts/boards/*' ! -path './scripts/validate-config.sh' -print0 2>/dev/null \
    | xargs -0 grep -nE 'az boards|dev\.azure\.com/[^ "]*/_apis/wit|gh (issue|project) (create|edit|close|delete|comment|item-edit)' \
    | grep -v 'board-port-access-ok' || true)"
  [ -z "$hits" ] || { echo "$hits"; return 1; }
}

@test "REQ-509: every adapter answers the whole contract, and a non-conforming one is rejected" {
  run_conformance 'implements each contract operation|omits an operation is rejected|no adapter'
}

@test "REQ-509: an adapter never reports success without performing the operation" {
  run_conformance 'reports success only when|announcing it cannot perform|stub that returns success'
}

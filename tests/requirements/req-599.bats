#!/usr/bin/env bats
# @verifies REQ-599
#
# AB#597 — the drain's ready-work query must be scoped to THIS board's configured
# component AND readiness marker, so a drain for one component is never handed
# another component's ready work. Scope is enforced in the query the board
# evaluates (asserted here via the DRY-RUN echo of the exact WIQL), not by the
# drain filtering results afterwards. Distinctive test config proves selection is
# driven only by configuration.

REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
PORT="${REPO_ROOT}/scripts/boards/port.sh"

setup() {
  TMP="$(mktemp -d "${TMPDIR:-/tmp}/req-599.XXXXXX")"
  cat >"$TMP/board.env" <<'EOF'
BOARD_PLATFORM=azuredevops
AZDO_ORG=test-org
AZDO_PROJECT=test-project
AZDO_COMPONENT=test-component
AZDO_COMPONENT_ID=999
AZDO_READY_TAG=test-ready-tag
EOF
  export BOARD_CONFIG="$TMP/board.env"
  # Hermetic: force the adapter's DRY-RUN path (no live credentials / AAD), which
  # echoes the exact WIQL it would run.
  export AZDO_DISABLE_AAD=1
  unset AZDO_PAT AZURE_DEVOPS_EXT_PAT 2>/dev/null || true
}

teardown() {
  [ -n "${TMP:-}" ] && rm -rf "$TMP"
  true
}

@test "REQ-599: query_ready scopes to the configured component and readiness marker" {
  run bash "$PORT" query_ready
  echo "$output"
  [ "$status" -eq 0 ]
  [[ "$output" == *"DRY-RUN"* ]]
  # Readiness marker comes from THIS board's config, overriding the process default.
  [[ "$output" == *"CONTAINS 'test-ready-tag'"* ]]
  # Component scope: this component OR unset (legacy items), in the query itself.
  [[ "$output" == *"[Custom.targetComponentID] = 'test-component'"* ]]
  [[ "$output" == *"[Custom.targetComponentID] = ''"* ]]
}

@test "REQ-599: query_ready does not select on the overridden process-default tag, and is never component-blind" {
  run bash "$PORT" query_ready
  [ "$status" -eq 0 ]
  # The process default (agent-ready) is overridden by AZDO_READY_TAG.
  ! [[ "$output" == *"CONTAINS 'agent-ready'"* ]]
  # A component predicate is always present (the pre-fix query had none).
  [[ "$output" == *"targetComponentID"* ]]
}

@test "REQ-599: stale-claim reclamation is scoped to the configured component" {
  run bash "$PORT" query_stale_claims 240
  echo "$output"
  [ "$status" -eq 0 ]
  [[ "$output" == *"DRY-RUN"* ]]
  [[ "$output" == *"test-component"* ]]
  [[ "$output" == *"targetComponentID"* ]]
}

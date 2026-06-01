#!/usr/bin/env bats
# REQ-257 — "Tracking formats (PROGRESS, exec-plan) SHALL be reproducible templates."
REPO_ROOT="${BATS_TEST_DIRNAME}/../.."
PROGRESS="${REPO_ROOT}/templates/progress.md"
EXECPLAN="${REPO_ROOT}/templates/exec-plan.md"

@test "REQ-257: progress template exists with the documented fields" {
  [ -f "$PROGRESS" ]
  for k in "Current item" "Status" "Completed" "Blocked"; do
    grep -qF "$k" "$PROGRESS" || { echo "progress template missing: $k"; return 1; }
  done
}

@test "REQ-257: exec-plan template exists with the documented sections" {
  [ -f "$EXECPLAN" ]
  for k in "Backlog" "Acceptance" "Verify" "Routing"; do
    grep -qF "$k" "$EXECPLAN" || { echo "exec-plan template missing: $k"; return 1; }
  done
}

#!/usr/bin/env bats
# @verifies REQ-308
# REQ-308 — "Tracking formats (PROGRESS, exec-plan) SHALL be reproducible templates
#            that mirror the Requirement/Story split."
REPO_ROOT="${BATS_TEST_DIRNAME}/../.."
PROGRESS="${REPO_ROOT}/templates/progress.md"
EXECPLAN="${REPO_ROOT}/templates/exec-plan.md"

@test "REQ-308: progress template exists with the documented fields" {
  [ -f "$PROGRESS" ]
  for k in "Current item" "Status" "Completed" "Blocked"; do
    grep -qF "$k" "$PROGRESS" || { echo "progress template missing: $k"; return 1; }
  done
}

@test "REQ-308: exec-plan template separates Requirements from Stories" {
  [ -f "$EXECPLAN" ]
  for k in "Requirements" "Behavior" "Stories" "Satisfies" "Verify" "Routing"; do
    grep -qF "$k" "$EXECPLAN" || { echo "exec-plan template missing: $k"; return 1; }
  done
}

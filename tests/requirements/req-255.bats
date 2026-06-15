#!/usr/bin/env bats
# @verifies REQ-255
# REQ-255 — "The orchestrator SHALL define a structured item->agent handoff and completion report."
REPO_ROOT="${BATS_TEST_DIRNAME}/../.."
ORCH="${REPO_ROOT}/agents/orchestration/orchestrator.md"

@test "REQ-255: orchestrator.md exists" {
  [ -f "$ORCH" ]
}

@test "REQ-255: defines an item->agent handoff block" {
  grep -qF '```handoff' "$ORCH"
}

@test "REQ-255: defines an agent->orchestrator completion report block" {
  grep -qF '```completion-report' "$ORCH"
}

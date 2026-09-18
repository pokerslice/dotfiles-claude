#!/usr/bin/env bats
# @verifies REQ-306
# REQ-306 — "The orchestrator SHALL define a structured item->agent handoff and completion report."
REPO_ROOT="${BATS_TEST_DIRNAME}/../.."
ORCH="${REPO_ROOT}/home/agents/orchestration/orchestrator.md"

@test "REQ-306: orchestrator.md exists" {
  [ -f "$ORCH" ]
}

@test "REQ-306: defines an item->agent handoff block" {
  grep -qF '```handoff' "$ORCH"
}

@test "REQ-306: defines an agent->orchestrator completion report block" {
  grep -qF '```completion-report' "$ORCH"
}

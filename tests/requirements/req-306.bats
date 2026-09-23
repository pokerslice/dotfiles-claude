#!/usr/bin/env bats
# @verifies REQ-306
# REQ-306 — "The orchestrator SHALL define a structured item->agent handoff and completion report."
# Orchestrator retired (AB#502); the drain skill's handoff reference now owns this contract.
REPO_ROOT="${BATS_TEST_DIRNAME}/../.."
HANDOFF="${REPO_ROOT}/home/skills/drain/references/handoff.md"

@test "REQ-306: handoff reference exists" {
  [ -f "$HANDOFF" ]
}

@test "REQ-306: defines an item->agent handoff block" {
  grep -qF '```handoff' "$HANDOFF"
}

@test "REQ-306: defines an agent->orchestrator completion report block" {
  grep -qF '```completion-report' "$HANDOFF"
}

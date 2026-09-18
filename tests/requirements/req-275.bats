#!/usr/bin/env bats
# @verifies REQ-275
# REQ-275 — "Post-plan retrospective is triggered at end of drain."
REPO_ROOT="${BATS_TEST_DIRNAME}/../.."

@test "REQ-275: orchestrator.md references the retrospective agent" {
  grep -qF "retrospective" "${REPO_ROOT}/home/agents/orchestration/orchestrator.md"
}

@test "REQ-275: orchestrator.md documents invoking retrospective at end-of-drain" {
  grep -qiE "(end-of-drain|dispatch loop ends)" "${REPO_ROOT}/home/agents/orchestration/orchestrator.md"
  grep -qF "retrospective" "${REPO_ROOT}/home/agents/orchestration/orchestrator.md"
}

@test "REQ-275: orchestrator.md documents the skip-when-nothing-completed condition" {
  grep -qiE "(zero Stories|no Stories|at least one Story)" "${REPO_ROOT}/home/agents/orchestration/orchestrator.md"
  grep -qiE "(skip|skip the retrospective)" "${REPO_ROOT}/home/agents/orchestration/orchestrator.md"
}

@test "REQ-275: retrospective appears in the dispatch table" {
  grep -A 15 "Dispatch Table" "${REPO_ROOT}/home/agents/orchestration/orchestrator.md" | grep -qF "retrospective"
}

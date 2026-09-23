#!/usr/bin/env bats
# @verifies REQ-275
# REQ-275 — "Post-plan retrospective is triggered at end of drain."
REPO_ROOT="${BATS_TEST_DIRNAME}/../.."
# AB#502: the orchestrator retired; the /drain skill owns the drain loop and the
# end-of-drain retrospective trigger now lives in SKILL.md § "Close the batch".
DRAIN_SKILL="${REPO_ROOT}/home/skills/drain/SKILL.md"

@test "REQ-275: the drain skill references the retrospective" {
  grep -qF "retrospective" "${DRAIN_SKILL}"
}

@test "REQ-275: the drain skill documents invoking retrospective at end-of-drain" {
  grep -qiE "(end-of-drain|dispatch loop ends)" "${DRAIN_SKILL}"
  grep -qF "retrospective" "${DRAIN_SKILL}"
}

@test "REQ-275: the drain skill documents the skip-when-nothing-completed condition" {
  grep -qiE "(zero Stories|no Stories|at least one Story)" "${DRAIN_SKILL}"
  grep -qiE "(skip|skip the retrospective)" "${DRAIN_SKILL}"
}

@test "REQ-275: retrospective appears in the batch-close step" {
  grep -A 15 "Close the batch" "${DRAIN_SKILL}" | grep -qF "retrospective"
}

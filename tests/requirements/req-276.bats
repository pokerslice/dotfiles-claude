#!/usr/bin/env bats
# @verifies REQ-276
# REQ-276 — "Retrospective identifies repetitions and avoidable errors from evidence."
REPO_ROOT="${BATS_TEST_DIRNAME}/../.."

@test "REQ-276: docs/phase6-pending-agents/retrospective.md exists" {
  [ -f "${REPO_ROOT}/docs/phase6-pending-agents/retrospective.md" ]
}

@test "REQ-276: retrospective references session transcript as evidence source" {
  grep -qi "session transcript" "${REPO_ROOT}/docs/phase6-pending-agents/retrospective.md"
}

@test "REQ-276: retrospective references git/PR diff as evidence source" {
  grep -qi "git.*diff\|PR.*diff\|commits.*pull requests" "${REPO_ROOT}/docs/phase6-pending-agents/retrospective.md"
}

@test "REQ-276: retrospective references work items and PROGRESS as evidence source" {
  grep -qi "work.items.*PROGRESS\|PROGRESS.md" "${REPO_ROOT}/docs/phase6-pending-agents/retrospective.md"
}

@test "REQ-276: retrospective documents detecting repetitions" {
  grep -qi "repetition" "${REPO_ROOT}/docs/phase6-pending-agents/retrospective.md"
}

@test "REQ-276: retrospective documents detecting avoidable errors" {
  grep -qi "avoidable.error" "${REPO_ROOT}/docs/phase6-pending-agents/retrospective.md"
}

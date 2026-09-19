#!/usr/bin/env bats
#
# @verifies REQ-317
# REQ-317 — "Each drain ends with a single consolidated follow-up PR for improvements"
# Component: dotfiles-claude | Verification: Automated Test (BATS/TAP)
# Under test: home/agents/orchestration/retrospective.md, orchestrator.md

REPO_ROOT="${BATS_TEST_DIRNAME}/../.."
RETROSPECTIVE="${REPO_ROOT}/home/agents/orchestration/retrospective.md"
ORCHESTRATOR="${REPO_ROOT}/home/agents/orchestration/orchestrator.md"

@test "REQ-317: retrospective.md documents ONE consolidated follow-up PR per drain" {
  content=$(cat "$RETROSPECTIVE")
  grep -qE "(single consolidated|consolidated follow-up PR)" <<<"$content"
  grep -qE "(per drain|bundling all improvements)" <<<"$content"
}

@test "REQ-317: retrospective.md documents the no-findings -> no-PR rule" {
  content=$(cat "$RETROSPECTIVE")
  grep -qE "(actionable: 0|nothing actionable)" <<<"$content"
  grep -qE "(no PR|Open \*\*no PR\*\*)" <<<"$content"
}

@test "REQ-317: retrospective.md enforces meta-only constraint (no feature/product code)" {
  content=$(cat "$RETROSPECTIVE")
  grep -qE "(meta-only|Meta-only)" <<<"$content"
  grep -qE "Never include feature or product code" <<<"$content"
}

@test "REQ-317: retrospective.md documents filing larger improvements as Requirement/Story" {
  content=$(cat "$RETROSPECTIVE")
  grep -qE "(too large|Triage threshold)" <<<"$content"
  grep -qE "(new Requirement or Story|filed as)" <<<"$content"
}

@test "REQ-317: retrospective.md documents agent/skill + doc + process scope" {
  content=$(cat "$RETROSPECTIVE")
  # Must mention all three categories
  grep -qE "agent" <<<"$content"
  grep -qE "documentation" <<<"$content"
  grep -qE "process" <<<"$content"
}

@test "REQ-317: retrospective.md branch naming follows fix/retrospective-<plan-or-epic> pattern" {
  content=$(cat "$RETROSPECTIVE")
  grep -qE "fix/retrospective-" <<<"$content"
  grep -qE "(plan-or-epic|plan or Epic)" <<<"$content"
}

@test "REQ-317: orchestrator.md references consolidated follow-up PR at end-of-drain" {
  content=$(cat "$ORCHESTRATOR")
  grep -qE "(End-of-drain retrospective|end-of-drain retrospective)" <<<"$content"
  grep -qE "(consolidated follow-up PR|single.*PR)" <<<"$content"
}

@test "REQ-317: orchestrator.md documents retrospective bundles improvements" {
  content=$(cat "$ORCHESTRATOR")
  grep -qE "(bundling|bundle)" <<<"$content"
  grep -qE "improvements" <<<"$content"
}

#!/usr/bin/env bats
#
# @verifies REQ-336
# REQ-336 — "Authoring is decoupled from execution (a standing backlog)."
# Component: dotfiles-claude | Verification: Automated Test (BATS/TAP)
# Under test: home/agents/orchestration/refinement.md, home/agents/orchestration/orchestrator.md

REPO_ROOT="${BATS_TEST_DIRNAME}/../.."
REFINEMENT="${REPO_ROOT}/home/agents/orchestration/refinement.md"
ORCHESTRATOR="${REPO_ROOT}/home/agents/orchestration/orchestrator.md"

@test "REQ-336: refinement.md states authoring is decoupled from execution" {
  content=$(cat "$REFINEMENT")
  grep -qE "Authoring is decoupled from execution" <<<"$content"
}

@test "REQ-336: refinement.md states it does not drain or execute the backlog" {
  content=$(cat "$REFINEMENT")
  grep -qE "does not drain|never drain" <<<"$content"
  grep -qE "does not.*execute|never.*execute" <<<"$content"
}

@test "REQ-336: refinement.md states Stories remain in New as backlog (authoring only)" {
  content=$(cat "$REFINEMENT")
  grep -qE "remain.*New.*backlog|New.*standing backlog" <<<"$content"
}

@test "REQ-336: refinement.md states execution is a separate step" {
  content=$(cat "$REFINEMENT")
  grep -qE "separate.*orchestrator|orchestrator.*separate" <<<"$content"
}

@test "REQ-336: orchestrator.md states authoring is decoupled from execution" {
  content=$(cat "$ORCHESTRATOR")
  grep -qE "Authoring is decoupled from execution" <<<"$content"
}

@test "REQ-336: orchestrator.md states execution drains across all plans (unified backlog)" {
  content=$(cat "$ORCHESTRATOR")
  grep -qE "across.*all plans|all plans.*unified" <<<"$content"
}

@test "REQ-336: orchestrator.md states refinement leaves items in New and does not drain" {
  content=$(cat "$ORCHESTRATOR" | tr '\n' ' ')
  grep -qE "refinement.*New.*does not drain" <<<"$content"
}

@test "REQ-336: orchestrator.md states execution is a separate, cadence-driven step" {
  content=$(cat "$ORCHESTRATOR")
  grep -qE "separate.*step|cadence-driven" <<<"$content"
}

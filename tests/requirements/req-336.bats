#!/usr/bin/env bats
#
# @verifies REQ-336
# REQ-336 — "Authoring is decoupled from execution (a standing backlog)."
# Component: dotfiles-claude | Verification: Automated Test (BATS/TAP)
# Under test: docs/phase6-pending-agents/refinement.md, home/skills/drain/SKILL.md
# AB#502: orchestrator.md retired; the drain loop it documented now lives in the
# /drain skill (home/skills/drain/SKILL.md). refinement.md moved to
# docs/phase6-pending-agents/ (pure path rename).

REPO_ROOT="${BATS_TEST_DIRNAME}/../.."
REFINEMENT="${REPO_ROOT}/docs/phase6-pending-agents/refinement.md"
DRAIN="${REPO_ROOT}/home/skills/drain/SKILL.md"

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

@test "REQ-336: drain SKILL.md states authoring is decoupled from execution" {
  content=$(cat "$DRAIN")
  grep -qE "Authoring is decoupled from execution" <<<"$content"
}

@test "REQ-336: drain SKILL.md states execution drains across all plans (unified backlog)" {
  content=$(cat "$DRAIN")
  grep -qE "across.*all plans|all plans.*unified" <<<"$content"
}

@test "REQ-336: drain SKILL.md states refinement leaves items in New and does not drain" {
  content=$(cat "$DRAIN" | tr '\n' ' ')
  grep -qE "refinement.*New.*does not drain" <<<"$content"
}

@test "REQ-336: drain SKILL.md states execution is a separate, cadence-driven step" {
  content=$(cat "$DRAIN")
  grep -qE "separate.*step|cadence-driven" <<<"$content"
}

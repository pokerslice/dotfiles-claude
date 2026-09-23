#!/usr/bin/env bats
#
# @verifies REQ-336
# REQ-336 — "Authoring is decoupled from execution (a standing backlog)."
# Component: dotfiles-claude | Verification: Automated Test (BATS/TAP)
# Under test: home/skills/refine/SKILL.md, home/skills/drain/SKILL.md
# AB#502: orchestrator.md retired; the drain loop it documented now lives in the
# /drain skill (home/skills/drain/SKILL.md). AB#503: the refinement + requirements
# agents retired; their behavior merged into the /refine skill
# (home/skills/refine/SKILL.md).

REPO_ROOT="${BATS_TEST_DIRNAME}/../.."
REFINE="${REPO_ROOT}/home/skills/refine/SKILL.md"
DRAIN="${REPO_ROOT}/home/skills/drain/SKILL.md"

@test "REQ-336: /refine skill states authoring is decoupled from execution" {
  content=$(cat "$REFINE")
  grep -qE "Authoring is decoupled from execution" <<<"$content"
}

@test "REQ-336: /refine skill states it does not drain or execute the backlog" {
  content=$(cat "$REFINE")
  grep -qE "does not drain|never drain" <<<"$content"
  grep -qE "does not.*execute|never.*execute" <<<"$content"
}

@test "REQ-336: /refine skill states Stories remain in New as backlog (authoring only)" {
  content=$(cat "$REFINE")
  grep -qE "remain.*New.*backlog|New.*standing backlog" <<<"$content"
}

@test "REQ-336: /refine skill states execution is a separate step" {
  content=$(cat "$REFINE")
  # AB#503: orchestrator retired (AB#502); execution is now the separate /drain step.
  grep -qE "separate.*/drain|/drain.*separate|execution is a .*separate" <<<"$content"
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

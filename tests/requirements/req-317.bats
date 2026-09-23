#!/usr/bin/env bats
#
# @verifies REQ-317
# REQ-317 — "Each drain ends with a single consolidated follow-up PR for improvements"
# Component: dotfiles-claude | Verification: Automated Test (BATS/TAP)
# Under test: home/skills/retro/SKILL.md, home/skills/drain/SKILL.md

REPO_ROOT="${BATS_TEST_DIRNAME}/../.."
# Retrospective + qa-critique agents retired (AB#504); the /retro skill now owns the
# end-of-drain retrospective. QA-health content -> home/skills/retro/references/qa-health-rubric.md.
RETRO="${REPO_ROOT}/home/skills/retro/SKILL.md"
# Orchestrator retired (AB#502); the drain loop's batch-close step now owns the
# end-of-drain retrospective / consolidated follow-up PR reference.
ORCHESTRATOR="${REPO_ROOT}/home/skills/drain/SKILL.md"

@test "REQ-317: /retro skill documents ONE consolidated follow-up PR per drain" {
  content=$(cat "$RETRO")
  grep -qE "(single consolidated|consolidated follow-up PR)" <<<"$content"
  grep -qE "(per drain|bundling all improvements)" <<<"$content"
}

@test "REQ-317: /retro skill documents the no-findings -> no-PR rule" {
  content=$(cat "$RETRO")
  grep -qE "(actionable: 0|nothing actionable)" <<<"$content"
  grep -qE "(no PR|Open \*\*no PR\*\*)" <<<"$content"
}

@test "REQ-317: /retro skill enforces meta-only constraint (no feature/product code)" {
  content=$(cat "$RETRO")
  grep -qE "(meta-only|Meta-only)" <<<"$content"
  grep -qE "Never include feature or product code" <<<"$content"
}

@test "REQ-317: /retro skill documents filing larger improvements as Requirement/Story" {
  content=$(cat "$RETRO")
  grep -qE "(too large|Triage threshold)" <<<"$content"
  grep -qE "(new Requirement or Story|filed as)" <<<"$content"
}

@test "REQ-317: /retro skill documents agent/skill + doc + process scope" {
  content=$(cat "$RETRO")
  # Must mention all three categories
  grep -qE "agent" <<<"$content"
  grep -qE "documentation" <<<"$content"
  grep -qE "process" <<<"$content"
}

@test "REQ-317: /retro skill branch naming follows fix/retrospective-<plan-or-epic> pattern" {
  content=$(cat "$RETRO")
  grep -qE "fix/retrospective-" <<<"$content"
  grep -qE "(plan-or-epic|plan or Epic)" <<<"$content"
}

@test "REQ-317: drain SKILL.md references consolidated follow-up PR at end-of-drain" {
  content=$(cat "$ORCHESTRATOR")
  grep -qE "(End-of-drain retrospective|end-of-drain retrospective)" <<<"$content"
  grep -qE "(consolidated follow-up PR|single.*PR)" <<<"$content"
}

@test "REQ-317: drain SKILL.md documents retrospective bundles improvements" {
  content=$(cat "$ORCHESTRATOR")
  grep -qE "(bundling|bundle)" <<<"$content"
  grep -qE "improvements" <<<"$content"
}

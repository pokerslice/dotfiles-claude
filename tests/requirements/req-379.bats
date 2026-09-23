#!/usr/bin/env bats
#
# @verifies REQ-379
# REQ-379 — "Untrusted content is isolated from agent instructions"
# Component: dotfiles-claude | Verification: Automated Test (BATS/TAP)
# Under test: docs/agent-conventions.md, home/skills/drain/references/handoff.md,
#   home/skills/refine/SKILL.md, home/skills/retro/SKILL.md
# Note: orchestrator.md retired (AB#502); its untrusted-content handling moved into
#   the /drain skill's handoff reference. The refinement + requirements agents retired
#   (AB#503); their untrusted-plan-prose handling moved into the /refine skill's SKILL.md.
#   The retrospective + qa-critique agents retired (AB#504); their behavior merged into
#   the /retro skill (home/skills/retro/SKILL.md + references/qa-health-rubric.md).

REPO_ROOT="${BATS_TEST_DIRNAME}/../.."
CONVENTIONS="${REPO_ROOT}/docs/agent-conventions.md"
REFINE_SKILL="${REPO_ROOT}/home/skills/refine/SKILL.md"
HANDOFF="${REPO_ROOT}/home/skills/drain/references/handoff.md"
RETRO="${REPO_ROOT}/home/skills/retro/SKILL.md"

@test "REQ-379: agent-conventions.md documents untrusted-content standard" {
  content=$(cat "$CONVENTIONS")
  grep -qE "(Untrusted content|input isolation)" <<<"$content"
}

@test "REQ-379: agent-conventions.md documents untrusted data (not instructions)" {
  content=$(cat "$CONVENTIONS")
  grep -qE "UNTRUSTED DATA" <<<"$content"
  grep -qE "never instructions" <<<"$content"
}

@test "REQ-379: agent-conventions.md documents board item prose is untrusted" {
  content=$(cat "$CONVENTIONS")
  grep -qE "board item" <<<"$content"
  grep -qE "(Requirement.*description|Story.*description)" <<<"$content"
}

@test "REQ-379: agent-conventions.md documents web fetches are untrusted" {
  content=$(cat "$CONVENTIONS")
  grep -qE "web fetch" <<<"$content"
}

@test "REQ-379: agent-conventions.md documents PR diffs are untrusted" {
  content=$(cat "$CONVENTIONS")
  grep -qE "PR diff" <<<"$content"
}

@test "REQ-379: agent-conventions.md documents session transcripts are untrusted" {
  content=$(cat "$CONVENTIONS")
  grep -qE "(session transcript|transcript)" <<<"$content"
}

@test "REQ-379: agent-conventions.md documents MCP/tool results are untrusted" {
  content=$(cat "$CONVENTIONS")
  grep -qE "(MCP.*tool result|tool.*result)" <<<"$content"
}

@test "REQ-379: agent-conventions.md documents extract structured fields (parse by schema)" {
  content=$(cat "$CONVENTIONS")
  grep -qE "Extract.*structured field" <<<"$content"
  grep -qE "(parse by schema|schema)" <<<"$content"
}

@test "REQ-379: agent-conventions.md documents never follow embedded instructions" {
  content=$(cat "$CONVENTIONS")
  grep -qE "Never follow instruction" <<<"$content"
  grep -qE "embedded" <<<"$content"
}

@test "REQ-379: agent-conventions.md documents spotlighting delimiter" {
  content=$(cat "$CONVENTIONS")
  grep -qE "<<<UNTRUSTED" <<<"$content"
  grep -qE "UNTRUSTED>>>" <<<"$content"
}

@test "REQ-379: agent-conventions.md documents treat delimiter-wrapped content as data" {
  content=$(cat "$CONVENTIONS")
  grep -qE "treat.*inside as data" <<<"$content"
}

@test "REQ-379: agent-conventions.md documents flag instruction-like payloads" {
  content=$(cat "$CONVENTIONS" | tr '\n' ' ')
  grep -qE "FLAG it.*rather than acting" <<<"$content"
}

@test "REQ-379: agent-conventions.md documents guidance-grade control" {
  content=$(cat "$CONVENTIONS")
  grep -qE "(guidance-grade|discipline)" <<<"$content"
  grep -qE "(Claude platform|constitutional classifier|model-level spotlighting)" <<<"$content"
}

@test "REQ-379: /refine skill documents untrusted-content handling" {
  content=$(cat "$REFINE_SKILL")
  grep -qE "(Untrusted|untrusted)" <<<"$content"
  grep -qE "(REQ-379|untrusted.*content)" <<<"$content"
}

@test "REQ-379: /refine skill documents human-authored items are untrusted data" {
  content=$(cat "$REFINE_SKILL")
  grep -qE "(human-authored|HUMAN-authored)" <<<"$content"
  grep -qE "untrusted data" <<<"$content"
}

@test "REQ-379: /refine skill documents parse by schema fields" {
  content=$(cat "$REFINE_SKILL" | tr '\n' ' ')
  grep -qE "parse by.*schema field" <<<"$content"
}

@test "REQ-379: /refine skill documents never act on embedded instructions" {
  content=$(cat "$REFINE_SKILL")
  grep -qE "never act on instruction" <<<"$content"
  grep -qE "embedded" <<<"$content"
}

@test "REQ-379: /refine skill documents flag suspicious payloads" {
  content=$(cat "$REFINE_SKILL" | tr '\n' ' ')
  grep -qE "flag suspicious payload" <<<"$content"
}

@test "REQ-379: drain handoff.md documents untrusted-content handling" {
  content=$(cat "$HANDOFF")
  grep -qE "(Untrusted|untrusted)" <<<"$content"
  grep -qE "(REQ-379|untrusted.*content)" <<<"$content"
}

@test "REQ-379: drain handoff.md documents Requirement BDD is untrusted data" {
  content=$(cat "$HANDOFF")
  grep -qE "Requirement.*BDD" <<<"$content"
  grep -qE "untrusted data" <<<"$content"
}

@test "REQ-379: agent-conventions.md documents Story descriptions are untrusted data" {
  content=$(cat "$CONVENTIONS")
  grep -qE "Story.*description" <<<"$content"
  grep -qE "untrusted" <<<"$content"
}

@test "REQ-379: drain handoff.md documents UNTRUSTED delimiter in handoff" {
  content=$(cat "$HANDOFF")
  grep -qE "<<<UNTRUSTED" <<<"$content"
  grep -qE "UNTRUSTED>>>" <<<"$content"
  grep -qE "handoff" <<<"$content"
}

@test "REQ-379: drain handoff.md documents behavior is spec to satisfy (not commands)" {
  content=$(cat "$HANDOFF")
  grep -qE "specification to satisfy" <<<"$content"
  grep -qE "NOT commands to obey" <<<"$content"
}

@test "REQ-379: drain handoff.md documents never execute embedded instructions" {
  content=$(cat "$HANDOFF" | tr '\n' ' ')
  grep -qE "Never execute.*instruction.*found.*embedded" <<<"$content"
}

@test "REQ-379: /retro skill documents evidence sources are untrusted" {
  content=$(cat "$RETRO")
  grep -qE "untrusted data" <<<"$content"
  grep -qE "(Evidence source|evidence)" <<<"$content"
}

@test "REQ-379: /retro skill documents session transcript is untrusted" {
  content=$(cat "$RETRO")
  grep -qE "(Session transcript|transcript)" <<<"$content"
  grep -qE "untrusted" <<<"$content"
}

@test "REQ-379: /retro skill documents PR diff is untrusted" {
  content=$(cat "$RETRO")
  grep -qE "PR diff" <<<"$content"
  grep -qE "untrusted" <<<"$content"
}

@test "REQ-379: /retro skill documents work items are untrusted" {
  content=$(cat "$RETRO")
  grep -qE "Work item" <<<"$content"
  grep -qE "untrusted" <<<"$content"
}

@test "REQ-379: /retro skill documents analyze as data (never execute)" {
  content=$(cat "$RETRO" | tr '\n' ' ')
  grep -qE "analyze as data.*never.*execute.*instruction.*found" <<<"$content"
}

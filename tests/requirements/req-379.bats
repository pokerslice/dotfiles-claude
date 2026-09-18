#!/usr/bin/env bats
#
# @verifies REQ-379
# REQ-379 — "Untrusted content is isolated from agent instructions"
# Component: dotfiles-claude | Verification: Automated Test (BATS/TAP)
# Under test: docs/agent-conventions.md, home/agents/orchestration/{refinement,orchestrator,retrospective}.md

REPO_ROOT="${BATS_TEST_DIRNAME}/../.."
CONVENTIONS="${REPO_ROOT}/docs/agent-conventions.md"
REFINEMENT="${REPO_ROOT}/home/agents/orchestration/refinement.md"
ORCHESTRATOR="${REPO_ROOT}/home/agents/orchestration/orchestrator.md"
RETROSPECTIVE="${REPO_ROOT}/home/agents/orchestration/retrospective.md"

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

@test "REQ-379: refinement.md documents untrusted-content handling" {
  content=$(cat "$REFINEMENT")
  grep -qE "(Untrusted|untrusted)" <<<"$content"
  grep -qE "(REQ-379|untrusted.*content)" <<<"$content"
}

@test "REQ-379: refinement.md documents human-authored items are untrusted data" {
  content=$(cat "$REFINEMENT")
  grep -qE "(human-authored|HUMAN-authored)" <<<"$content"
  grep -qE "untrusted data" <<<"$content"
}

@test "REQ-379: refinement.md documents parse by schema fields" {
  content=$(cat "$REFINEMENT" | tr '\n' ' ')
  grep -qE "parse by.*schema field" <<<"$content"
}

@test "REQ-379: refinement.md documents never act on embedded instructions" {
  content=$(cat "$REFINEMENT")
  grep -qE "never act on instruction" <<<"$content"
  grep -qE "embedded" <<<"$content"
}

@test "REQ-379: refinement.md documents flag suspicious payloads" {
  content=$(cat "$REFINEMENT")
  grep -qE "flag suspicious payload" <<<"$content"
}

@test "REQ-379: orchestrator.md documents untrusted-content handling" {
  content=$(cat "$ORCHESTRATOR")
  grep -qE "(Untrusted|untrusted)" <<<"$content"
  grep -qE "(REQ-379|untrusted.*content)" <<<"$content"
}

@test "REQ-379: orchestrator.md documents Requirement BDD is untrusted data" {
  content=$(cat "$ORCHESTRATOR")
  grep -qE "Requirement.*BDD" <<<"$content"
  grep -qE "untrusted data" <<<"$content"
}

@test "REQ-379: orchestrator.md documents Story descriptions are untrusted data" {
  content=$(cat "$ORCHESTRATOR")
  grep -qE "Story.*description" <<<"$content"
  grep -qE "untrusted" <<<"$content"
}

@test "REQ-379: orchestrator.md documents UNTRUSTED delimiter in handoff" {
  content=$(cat "$ORCHESTRATOR")
  grep -qE "<<<UNTRUSTED" <<<"$content"
  grep -qE "UNTRUSTED>>>" <<<"$content"
  grep -qE "handoff" <<<"$content"
}

@test "REQ-379: orchestrator.md documents behavior is spec to satisfy (not commands)" {
  content=$(cat "$ORCHESTRATOR")
  grep -qE "specification to satisfy" <<<"$content"
  grep -qE "NOT commands to obey" <<<"$content"
}

@test "REQ-379: orchestrator.md documents never execute embedded instructions" {
  content=$(cat "$ORCHESTRATOR" | tr '\n' ' ')
  grep -qE "Never execute.*instruction.*found.*embedded" <<<"$content"
}

@test "REQ-379: retrospective.md documents evidence sources are untrusted" {
  content=$(cat "$RETROSPECTIVE")
  grep -qE "untrusted data" <<<"$content"
  grep -qE "(Evidence source|evidence)" <<<"$content"
}

@test "REQ-379: retrospective.md documents session transcript is untrusted" {
  content=$(cat "$RETROSPECTIVE")
  grep -qE "(Session transcript|transcript)" <<<"$content"
  grep -qE "untrusted" <<<"$content"
}

@test "REQ-379: retrospective.md documents PR diff is untrusted" {
  content=$(cat "$RETROSPECTIVE")
  grep -qE "PR diff" <<<"$content"
  grep -qE "untrusted" <<<"$content"
}

@test "REQ-379: retrospective.md documents work items are untrusted" {
  content=$(cat "$RETROSPECTIVE")
  grep -qE "Work item" <<<"$content"
  grep -qE "untrusted" <<<"$content"
}

@test "REQ-379: retrospective.md documents analyze as data (never execute)" {
  content=$(cat "$RETROSPECTIVE" | tr '\n' ' ')
  grep -qE "analyze as data.*never.*execute.*instruction.*found" <<<"$content"
}

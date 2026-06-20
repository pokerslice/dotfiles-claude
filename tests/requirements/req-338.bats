#!/usr/bin/env bats
#
# @verifies REQ-338
# REQ-338 — "Work is prioritized (assignment across people is a later story)."
# Component: dotfiles-claude | Verification: Automated Test (BATS/TAP)
# Under test: agents/orchestration/orchestrator.md

REPO_ROOT="${BATS_TEST_DIRNAME}/../.."
ORCHESTRATOR="${REPO_ROOT}/agents/orchestration/orchestrator.md"

@test "REQ-338: orchestrator.md documents selecting highest-priority ready Story" {
  content=$(cat "$ORCHESTRATOR")
  grep -qE "highest-priority.*ready Story|highest priority.*Story" <<<"$content"
}

@test "REQ-338: orchestrator.md documents cross-plan selection (across all plans)" {
  content=$(cat "$ORCHESTRATOR")
  grep -qE "across all plans|across.*all plans" <<<"$content"
}

@test "REQ-338: orchestrator.md documents prioritization by Microsoft.VSTS.Common.Priority" {
  content=$(cat "$ORCHESTRATOR")
  grep -qE "Microsoft\.VSTS\.Common\.Priority" <<<"$content"
}

@test "REQ-338: orchestrator.md documents Priority field ordering (lower number = higher priority)" {
  content=$(cat "$ORCHESTRATOR")
  grep -qE "lower number.*higher priority|1.*highest" <<<"$content"
}

@test "REQ-338: orchestrator.md documents that drain selects from unified backlog (not per-plan)" {
  content=$(cat "$ORCHESTRATOR")
  grep -qE "unified backlog|not per-plan" <<<"$content"
}

@test "REQ-338: orchestrator.md Prioritize section exists and contains priority logic" {
  content=$(cat "$ORCHESTRATOR")
  grep -qE "Prioritize" <<<"$content"
  grep -A 10 "Prioritize" <<<"$content" | grep -qE "Microsoft\.VSTS\.Common\.Priority|highest-priority"
}

#!/usr/bin/env bats
#
# @verifies REQ-338
# REQ-338 — "Work is prioritized (assignment across people is a later story)."
# Component: dotfiles-claude | Verification: Automated Test (BATS/TAP)
# Under test: home/skills/drain/references/board-ops.md (§ Selection)
#   (orchestrator.md retired in AB#502 Phase 5; the drain loop's selection /
#    prioritization behavior is owned by the /drain skill, board-ops.md § Selection)

REPO_ROOT="${BATS_TEST_DIRNAME}/../.."
BOARD_OPS="${REPO_ROOT}/home/skills/drain/references/board-ops.md"

@test "REQ-338: board-ops.md documents selecting highest-priority ready Story" {
  content=$(cat "$BOARD_OPS")
  grep -qE "highest-priority.*ready Story|highest priority.*Story" <<<"$content"
}

@test "REQ-338: board-ops.md documents cross-plan selection (across all plans)" {
  content=$(cat "$BOARD_OPS")
  grep -qE "across all plans|across.*all plans" <<<"$content"
}

@test "REQ-338: board-ops.md documents prioritization by Microsoft.VSTS.Common.Priority" {
  content=$(cat "$BOARD_OPS")
  grep -qE "Microsoft\.VSTS\.Common\.Priority" <<<"$content"
}

@test "REQ-338: board-ops.md documents Priority field ordering (lower number = higher priority)" {
  content=$(cat "$BOARD_OPS")
  grep -qE "lower number.*higher priority|1.*highest" <<<"$content"
}

@test "REQ-338: board-ops.md documents that drain selects from unified backlog (not per-plan)" {
  content=$(cat "$BOARD_OPS")
  grep -qE "unified backlog|not per-plan" <<<"$content"
}

@test "REQ-338: board-ops.md Prioritize section exists and contains priority logic" {
  content=$(cat "$BOARD_OPS")
  grep -qE "Prioritize" <<<"$content"
  grep -A 10 "Prioritize" <<<"$content" | grep -qE "Microsoft\.VSTS\.Common\.Priority|highest-priority"
}

# -----------------------------------------------------------------------------
# Assignment-aware selection (added for REQ-338 — assignment across people)
# -----------------------------------------------------------------------------

@test "REQ-338: board-ops.md documents assignment-aware selection" {
  content=$(cat "$BOARD_OPS")
  grep -qE "Assignment-aware selection|assignment across people" <<<"$content"
}

@test "REQ-338: board-ops.md documents skipping Stories assigned to a different owner" {
  content=$(cat "$BOARD_OPS")
  grep -qE "assigned to a different owner.*skipped|skip.*different owner" <<<"$content"
}

@test "REQ-338: board-ops.md documents unassigned Stories may be picked up by any runner" {
  content=$(cat "$BOARD_OPS")
  grep -qE "Unassigned Stories.*any runner|unassigned.*picked up" <<<"$content"
}

@test "REQ-338: board-ops.md documents Stories assigned to current runner are eligible" {
  content=$(cat "$BOARD_OPS")
  grep -qE "assigned to the current runner.*eligible|assigned to.*runner.*eligible" <<<"$content"
}

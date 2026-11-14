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

# AB#988: priority is the backlog rank. These two pin the docs wording of the
# mechanism (supporting evidence); the behavioral proof that query_ready returns
# that order is tests/requirements/ab-988-ready-order-by-rank.bats.
@test "REQ-338: board-ops.md documents prioritization by Stack Rank (Microsoft.VSTS.Common.StackRank)" {
  content=$(sed -n '/^### Prioritize/,/^### /p' "$BOARD_OPS")
  [ -n "$content" ]   # an empty extraction must fail, not pass vacuously
  grep -qF "Microsoft.VSTS.Common.StackRank" <<<"$content"
  grep -qE "fields\.rank\` ascending, then id" <<<"$content"
}

@test "REQ-338: board-ops.md documents rank ordering (lower Stack Rank = higher priority; unranked last)" {
  content=$(sed -n '/^### Prioritize/,/^### /p' "$BOARD_OPS")
  [ -n "$content" ]   # an empty extraction must fail, not pass vacuously
  grep -qE "lower Stack Rank is a higher priority" <<<"$content"
  grep -qE "unranked.*after every ranked one" <<<"$content"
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

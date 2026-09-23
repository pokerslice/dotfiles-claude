#!/usr/bin/env bats
#
# @verifies REQ-482
# REQ-482 — "The harness selects its work-tracking mode by a deterministic ladder
#   (declared board, else a project plan file, else an in-session list) and FAILS
#   rather than degrades when a declared mode is unusable."
# Component: dotfiles-claude | Verification: Automated Test (BATS/TAP)
# Under test: home/skills/refine/SKILL.md (§ 0, the shared mode ladder /refine
#   obeys; the /drain half is documented in board-ops.md § Modes).

REPO_ROOT="${BATS_TEST_DIRNAME}/../.."
REFINE="${REPO_ROOT}/home/skills/refine/SKILL.md"

@test "REQ-482: the /refine skill exists with name and description frontmatter" {
  [ -f "$REFINE" ]
  grep -qE '^name:[[:space:]]*refine' "$REFINE"
  grep -qE '^description:' "$REFINE"
}

# Scenario Outline: the declared configuration determines the mode.
@test "REQ-482: board.env selects board mode" {
  grep -qE 'board\.env.*\bboard\b' "$REFINE"
}

@test "REQ-482: a plan file (no board) selects file mode" {
  grep -qE 'exec-plan\.md.*\bfile\b' "$REFINE"
}

@test "REQ-482: neither selects ephemeral mode" {
  content=$(cat "$REFINE")
  grep -qiE 'ephemeral' <<<"$content"
  grep -qiE 'session summary only|session-only' <<<"$content"
}

# Both a board declaration and a plan file -> board (first hit wins).
@test "REQ-482: the ladder is deterministic (first hit wins, board over file)" {
  grep -qiE 'first hit wins' "$REFINE"
}

# Scenario: a declared board that cannot be reached fails closed, no fallback.
@test "REQ-482: a declared but unreachable board fails closed, not degraded" {
  content=$(cat "$REFINE" | tr '\n' ' ')
  grep -qiE 'DECLARED board that cannot be reached' <<<"$content"
  grep -qiE 'not[^.]*fall back' <<<"$content"
}

@test "REQ-482: failing closed creates no file-mode or ephemeral record" {
  content=$(cat "$REFINE" | tr '\n' ' ')
  grep -qiE 'creates[^.]*no' <<<"$content"
  grep -qiE 'exec-plan\.md.*and.*no.*ephemeral' <<<"$content"
}

# Scenario: the operator is told which mode is in force before work begins.
@test "REQ-482: the selected mode is stated to the operator before work begins" {
  grep -qiE 'state the selected mode to the operator before' "$REFINE"
}

# Scenario Outline: every mode supports the same work-item contract.
@test "REQ-482: the work-item contract round-trips across all modes" {
  content=$(cat "$REFINE")
  grep -qiE 'round-trips' <<<"$content"
  grep -qiE 'same work-item fields' <<<"$content"
}

# Scenario: ephemeral mode is honest about its durability.
@test "REQ-482: ephemeral mode is declared non-durable to the operator" {
  content=$(cat "$REFINE")
  grep -qiE 'session-only, nothing persisted|no persistent record|nothing persisted' <<<"$content"
}

# The retired agents' behavior is absorbed, not merely deleted.
@test "REQ-482: the retired refinement and requirements agents are gone" {
  [ ! -e "${REPO_ROOT}/home/agents/refinement.md" ]
  [ ! -e "${REPO_ROOT}/home/agents/requirements.md" ]
  [ ! -e "${REPO_ROOT}/docs/phase6-pending-agents/refinement.md" ]
  [ ! -e "${REPO_ROOT}/docs/phase6-pending-agents/requirements.md" ]
}

@test "REQ-482: Screenplay requirement-authoring reference ships with the skill" {
  [ -f "${REPO_ROOT}/home/skills/refine/references/requirement-authoring.md" ]
  grep -qiE 'Screenplay' "${REPO_ROOT}/home/skills/refine/references/requirement-authoring.md"
}

# AB#507: /onboard-project picks the tracking mode on the declared ladder at
# onboarding, and forbids ephemeral for a gated repo (a protected-path marker needs
# a durable work-item id) — REQ-482 x REQ-478.
ONBOARD="${REPO_ROOT}/home/skills/onboard-project/SKILL.md"

@test "REQ-482: /onboard-project chooses the tracking mode explicitly (board/file/ephemeral)" {
  content=$(cat "$ONBOARD" | tr '\n' ' ')
  grep -qiE 'board\.env' <<<"$content"
  grep -qiE 'exec-plan\.md' <<<"$content"
  grep -qiE 'ephemeral' <<<"$content"
}

@test "REQ-482: /onboard-project forbids ephemeral mode for a gated repo" {
  content=$(cat "$ONBOARD" | tr '\n' ' ')
  grep -qiE 'ephemeral is (invalid|forbidden) for a gated|gated repo must onboard' <<<"$content"
}

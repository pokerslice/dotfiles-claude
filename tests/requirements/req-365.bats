#!/usr/bin/env bats
# @verifies REQ-365
# REQ-365 — "This project's coordinates live in its own config, not the global agents"
REPO_ROOT="${BATS_TEST_DIRNAME}/../.."

@test "REQ-365: board.env exists at repo root" {
  [ -f "${REPO_ROOT}/board.env" ]
}

@test "REQ-365: board.env declares AZDO_ORG" {
  grep -qE '^AZDO_ORG=' "${REPO_ROOT}/board.env"
}

@test "REQ-365: board.env declares AZDO_PROJECT" {
  grep -qE '^AZDO_PROJECT=' "${REPO_ROOT}/board.env"
}

@test "REQ-365: board.env declares AZDO_COMPONENT" {
  grep -qE '^AZDO_COMPONENT=' "${REPO_ROOT}/board.env"
}

@test "REQ-365: home/agents/orchestration/refinement.md does not hardcode kjell0687" {
  ! grep -qE 'kjell0687' "${REPO_ROOT}/home/agents/orchestration/refinement.md"
}

@test "REQ-365: home/agents/orchestration/refinement.md does not hardcode KjellDev" {
  ! grep -qE 'KjellDev' "${REPO_ROOT}/home/agents/orchestration/refinement.md"
}

@test "REQ-365: home/agents/orchestration/refinement.md does not hardcode dotfiles-claude" {
  ! grep -qE 'dotfiles-claude' "${REPO_ROOT}/home/agents/orchestration/refinement.md"
}

@test "REQ-365: home/agents/orchestration/orchestrator.md does not hardcode kjell0687" {
  ! grep -qE 'kjell0687' "${REPO_ROOT}/home/agents/orchestration/orchestrator.md"
}

@test "REQ-365: home/agents/orchestration/orchestrator.md does not hardcode KjellDev" {
  ! grep -qE 'KjellDev' "${REPO_ROOT}/home/agents/orchestration/orchestrator.md"
}

@test "REQ-365: home/agents/orchestration/orchestrator.md does not hardcode dotfiles-claude" {
  ! grep -qE 'dotfiles-claude' "${REPO_ROOT}/home/agents/orchestration/orchestrator.md"
}

@test "REQ-365: home/agents/orchestration/retrospective.md does not hardcode kjell0687" {
  ! grep -qE 'kjell0687' "${REPO_ROOT}/home/agents/orchestration/retrospective.md"
}

@test "REQ-365: home/agents/orchestration/retrospective.md does not hardcode KjellDev" {
  ! grep -qE 'KjellDev' "${REPO_ROOT}/home/agents/orchestration/retrospective.md"
}

@test "REQ-365: home/agents/orchestration/retrospective.md does not hardcode dotfiles-claude" {
  ! grep -qE 'dotfiles-claude' "${REPO_ROOT}/home/agents/orchestration/retrospective.md"
}

@test "REQ-365: refinement.md references taking board target from configuration" {
  grep -qE 'board\.env|load-config|configuration' "${REPO_ROOT}/home/agents/orchestration/refinement.md"
}

@test "REQ-365: refinement.md instructs using configured org/project/component" {
  grep -qE 'configured.*(org|project|component)' "${REPO_ROOT}/home/agents/orchestration/refinement.md"
}

@test "REQ-365: orchestrator.md references taking board target from configuration" {
  grep -qE 'board\.env|load-config|configuration' "${REPO_ROOT}/home/agents/orchestration/orchestrator.md"
}

@test "REQ-365: orchestrator.md instructs using configured component" {
  grep -qE 'configured component' "${REPO_ROOT}/home/agents/orchestration/orchestrator.md"
}

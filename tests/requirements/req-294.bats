#!/usr/bin/env bats
#
# @verifies REQ-294
# REQ-294 — "Parent work items reflect their children's rolled-up state."
# Component: dotfiles-claude | Verification: Automated Test (BATS/TAP)
# Under test: home/agents/orchestration/orchestrator.md

REPO_ROOT="${BATS_TEST_DIRNAME}/../.."
ORCHESTRATOR="${REPO_ROOT}/home/agents/orchestration/orchestrator.md"

@test "REQ-294: orchestrator.md documents parent state roll-up at end-of-drain" {
  content=$(cat "$ORCHESTRATOR")
  grep -qiE "(end-of-drain|dispatch loop ends)" <<<"$content"
  grep -qE "Parent state roll-up" <<<"$content"
}

@test "REQ-294: orchestrator.md documents the Closed condition (all children Released/Closed)" {
  content=$(cat "$ORCHESTRATOR")
  grep -qE "(All children Released|Released.*Closed)" <<<"$content"
  grep -qE "Closed" <<<"$content"
}

@test "REQ-294: orchestrator.md documents the Resolved condition (all Deployed+)" {
  content=$(cat "$ORCHESTRATOR")
  grep -qE "(Deployed\+|All children Deployed)" <<<"$content"
  grep -qE "Resolved" <<<"$content"
}

@test "REQ-294: orchestrator.md documents the Active condition (any past New)" {
  content=$(cat "$ORCHESTRATOR")
  grep -qE "(at least one child past New|child past New)" <<<"$content"
  grep -qE "Active" <<<"$content"
}

@test "REQ-294: orchestrator.md documents bottom-up roll-up (Story→Feature→Epic)" {
  content=$(cat "$ORCHESTRATOR")
  grep -qE "(Story.*Feature.*Epic|Feature.*Epic|bottom-up)" <<<"$content"
}

@test "REQ-294: orchestrator.md contains the parent state mapping table" {
  content=$(cat "$ORCHESTRATOR")
  # Table must contain mapping from conditions to parent states
  grep -qE "Parent state" <<<"$content"
  grep -qE "Released.*(Story|Feature)" <<<"$content"
  grep -qE "Deployed\+.*Resolved" <<<"$content"
  grep -qE "(at least one|child past New)" <<<"$content"
}

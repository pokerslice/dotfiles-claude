#!/usr/bin/env bats
#
# @verifies REQ-294
# REQ-294 — "Parent work items reflect their children's rolled-up state."
# Component: dotfiles-claude | Verification: Automated Test (BATS/TAP)
# Under test: home/skills/drain/references/board-ops.md
#   (Parent state roll-up moved here from the retired orchestrator agent; the
#    /drain skill now owns the drain loop — AB#502.)

REPO_ROOT="${BATS_TEST_DIRNAME}/../.."
ROLLUP_DOC="${REPO_ROOT}/home/skills/drain/references/board-ops.md"  # AB#508: roll-up owned by the drain board-ops reference

@test "REQ-294: board-ops.md documents parent state roll-up at end-of-drain" {
  content=$(cat "$ROLLUP_DOC")
  grep -qiE "(end-of-drain|dispatch loop ends)" <<<"$content"
  grep -qE "Parent state roll-up" <<<"$content"
}

@test "REQ-294: board-ops.md documents the Closed condition (all children Released/Closed)" {
  content=$(cat "$ROLLUP_DOC")
  grep -qE "(All children Released|Released.*Closed)" <<<"$content"
  grep -qE "Closed" <<<"$content"
}

@test "REQ-294: board-ops.md documents the Resolved condition (all Deployed+)" {
  content=$(cat "$ROLLUP_DOC")
  grep -qE "(Deployed\+|All children Deployed)" <<<"$content"
  grep -qE "Resolved" <<<"$content"
}

@test "REQ-294: board-ops.md documents the Active condition (any past New)" {
  content=$(cat "$ROLLUP_DOC")
  grep -qE "(at least one child past New|child past New)" <<<"$content"
  grep -qE "Active" <<<"$content"
}

@test "REQ-294: board-ops.md documents bottom-up roll-up (Story→Feature→Epic)" {
  content=$(cat "$ROLLUP_DOC")
  grep -qE "(Story.*Feature.*Epic|Feature.*Epic|bottom-up)" <<<"$content"
}

@test "REQ-294: board-ops.md contains the parent state mapping table" {
  content=$(cat "$ROLLUP_DOC")
  # Table must contain mapping from conditions to parent states
  grep -qE "Parent state" <<<"$content"
  grep -qE "Released.*(Story|Feature)" <<<"$content"
  grep -qE "Deployed\+.*Resolved" <<<"$content"
  grep -qE "(at least one|child past New)" <<<"$content"
}

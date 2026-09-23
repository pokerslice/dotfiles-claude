#!/usr/bin/env bats
#
# @verifies REQ-351
# REQ-351 — "Refinement refines human-authored items bidirectionally"
# Component: dotfiles-claude | Verification: Automated Test (BATS/TAP)
# Under test: docs/phase6-pending-agents/refinement.md

REPO_ROOT="${BATS_TEST_DIRNAME}/../.."
REFINEMENT="${REPO_ROOT}/docs/phase6-pending-agents/refinement.md"

@test "REQ-351: refinement.md documents refining existing human-authored Epic into children" {
  content=$(cat "$REFINEMENT")
  grep -qE "(human-authored|human-created)" <<<"$content"
  grep -qE "Epic" <<<"$content"
}

@test "REQ-351: refinement.md documents refining existing human-authored Requirement into children" {
  content=$(cat "$REFINEMENT")
  grep -qE "(human-authored|human-created)" <<<"$content"
  grep -qE "Requirement" <<<"$content"
}

@test "REQ-351: refinement.md documents preserving human stated intent" {
  content=$(cat "$REFINEMENT")
  grep -qE "(preserving|preserve)" <<<"$content"
  grep -qE "(human.*intent|stated intent)" <<<"$content"
}

@test "REQ-351: refinement.md documents creating right-sized children from human item" {
  content=$(cat "$REFINEMENT")
  grep -qE "(right-sized|altitude)" <<<"$content"
  grep -qE "children" <<<"$content"
}

@test "REQ-351: refinement.md documents iterative reconcile is idempotent" {
  content=$(cat "$REFINEMENT")
  grep -qE "idempotent" <<<"$content"
  grep -qE "(iterative|re-run)" <<<"$content"
}

@test "REQ-351: refinement.md documents reconcile is non-clobbering" {
  content=$(cat "$REFINEMENT")
  grep -qE "(non-clobbering|not overwrite|does not overwrite)" <<<"$content"
  grep -qE "(human edit|human-authored)" <<<"$content"
}

@test "REQ-351: refinement.md documents preserving human edits on re-run" {
  content=$(cat "$REFINEMENT")
  grep -qE "(preserv|leave.*intact)" <<<"$content"
  grep -qE "(human edit|human-authored)" <<<"$content"
}

@test "REQ-351: refinement.md documents surfacing conflicts rather than overwriting" {
  content=$(cat "$REFINEMENT")
  grep -qE "(surface|surfacing|flag)" <<<"$content"
  grep -qE "conflict" <<<"$content"
}

@test "REQ-351: refinement.md documents human resolution of conflicts" {
  content=$(cat "$REFINEMENT")
  grep -qE "human resolution" <<<"$content"
}

@test "REQ-351: refinement.md documents matching existing children by stable key" {
  content=$(cat "$REFINEMENT")
  grep -qE "(match|matching)" <<<"$content"
  grep -qE "stable key" <<<"$content"
}

@test "REQ-351: refinement.md documents adding what is missing without clobbering" {
  content=$(cat "$REFINEMENT")
  grep -qE "ADD.*missing" <<<"$content"
}

@test "REQ-351: refinement.md documents distinguishing human-authored from agent-authored fields" {
  content=$(cat "$REFINEMENT")
  grep -qE "(distinguish|differentiating)" <<<"$content"
  grep -qE "(human-authored|agent-authored)" <<<"$content"
}

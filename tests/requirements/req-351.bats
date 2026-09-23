#!/usr/bin/env bats
#
# @verifies REQ-351
# REQ-351 — "Refinement refines human-authored items bidirectionally"
# Component: dotfiles-claude | Verification: Automated Test (BATS/TAP)
# Under test: home/skills/refine/SKILL.md

REPO_ROOT="${BATS_TEST_DIRNAME}/../.."
REFINE="${REPO_ROOT}/home/skills/refine/SKILL.md"

@test "REQ-351: /refine skill documents refining existing human-authored Epic into children" {
  content=$(cat "$REFINE")
  grep -qE "(human-authored|human-created)" <<<"$content"
  grep -qE "Epic" <<<"$content"
}

@test "REQ-351: /refine skill documents refining existing human-authored Requirement into children" {
  content=$(cat "$REFINE")
  grep -qE "(human-authored|human-created)" <<<"$content"
  grep -qE "Requirement" <<<"$content"
}

@test "REQ-351: /refine skill documents preserving human stated intent" {
  content=$(cat "$REFINE")
  grep -qE "(preserving|preserve)" <<<"$content"
  grep -qE "(human.*intent|stated intent)" <<<"$content"
}

@test "REQ-351: /refine skill documents creating right-sized children from human item" {
  content=$(cat "$REFINE")
  grep -qE "(right-sized|altitude)" <<<"$content"
  grep -qE "children" <<<"$content"
}

@test "REQ-351: /refine skill documents iterative reconcile is idempotent" {
  content=$(cat "$REFINE")
  grep -qE "idempotent" <<<"$content"
  grep -qE "(iterative|re-run)" <<<"$content"
}

@test "REQ-351: /refine skill documents reconcile is non-clobbering" {
  content=$(cat "$REFINE")
  grep -qE "(non-clobbering|not overwrite|does not overwrite)" <<<"$content"
  grep -qE "(human edit|human-authored)" <<<"$content"
}

@test "REQ-351: /refine skill documents preserving human edits on re-run" {
  content=$(cat "$REFINE")
  grep -qE "(preserv|leave.*intact)" <<<"$content"
  grep -qE "(human edit|human-authored)" <<<"$content"
}

@test "REQ-351: /refine skill documents surfacing conflicts rather than overwriting" {
  content=$(cat "$REFINE")
  grep -qE "(surface|surfacing|flag)" <<<"$content"
  grep -qE "conflict" <<<"$content"
}

@test "REQ-351: /refine skill documents human resolution of conflicts" {
  content=$(cat "$REFINE")
  grep -qE "human resolution" <<<"$content"
}

@test "REQ-351: /refine skill documents matching existing children by stable key" {
  content=$(cat "$REFINE")
  grep -qE "(match|matching)" <<<"$content"
  grep -qE "stable key" <<<"$content"
}

@test "REQ-351: /refine skill documents adding what is missing without clobbering" {
  content=$(cat "$REFINE")
  grep -qE "ADD.*missing" <<<"$content"
}

@test "REQ-351: /refine skill documents distinguishing human-authored from agent-authored fields" {
  content=$(cat "$REFINE")
  grep -qE "(distinguish|differentiating)" <<<"$content"
  grep -qE "(human-authored|agent-authored)" <<<"$content"
}

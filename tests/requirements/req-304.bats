#!/usr/bin/env bats
#
# @verifies REQ-304
# REQ-304 — "The process SHALL provide a documented, machine-parseable schema that
#            separates business-level Requirements from the work-item hierarchy."
# Component: dotfiles-claude | Verification: Automated Test (BATS/TAP)
# Under test: docs/work-item-schema.md + templates/requirement.md + templates/work-item.md

REPO_ROOT="${BATS_TEST_DIRNAME}/../.."
SCHEMA="${REPO_ROOT}/docs/work-item-schema.md"
REQ_TPL="${REPO_ROOT}/templates/requirement.md"
WI_TPL="${REPO_ROOT}/templates/work-item.md"

REQ_SECTIONS=("Context" "Behavior" "Governance")
STORY_SECTIONS=("Goal" "Satisfies" "Approach" "Target files" "Verify" "Feature toggle" "Dependencies" "Routing")

@test "REQ-304: docs/work-item-schema.md exists" {
  [ -f "$SCHEMA" ]
}

@test "REQ-304: requirement and work-item templates exist" {
  [ -f "$REQ_TPL" ]
  [ -f "$WI_TPL" ]
}

@test "REQ-304: schema documents the three Requirement sections" {
  for s in "${REQ_SECTIONS[@]}"; do
    grep -qF "$s" "$SCHEMA" || { echo "missing requirement section in schema: $s"; return 1; }
  done
}

@test "REQ-304: schema documents the Story sections" {
  for s in "${STORY_SECTIONS[@]}"; do
    grep -qF "$s" "$SCHEMA" || { echo "missing story section in schema: $s"; return 1; }
  done
}

@test "REQ-304: requirement template contains the three sections as headings" {
  for s in "${REQ_SECTIONS[@]}"; do
    grep -qE "^## ${s}\$" "$REQ_TPL" || { echo "missing heading in requirement template: ## $s"; return 1; }
  done
}

@test "REQ-304: work-item template contains all Story sections as headings" {
  for s in "${STORY_SECTIONS[@]}"; do
    grep -qE "^## ${s}\$" "$WI_TPL" || { echo "missing heading in work-item template: ## $s"; return 1; }
  done
}

@test "REQ-304: a Requirement carries no implementation specifics" {
  # Business-level Requirement template must not name files, commands, or agents.
  ! grep -qE '^## (Target files|Verify|Routing)\$' "$REQ_TPL"
}

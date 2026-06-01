#!/usr/bin/env bats
#
# REQ-253 — "The process SHALL provide a documented, machine-parseable work-item schema."
# Component: dotfiles-claude | Verification: Automated Test (BATS/TAP)
# Schema under test: docs/work-item-schema.md + templates/work-item.md

REPO_ROOT="${BATS_TEST_DIRNAME}/../.."
SCHEMA="${REPO_ROOT}/docs/work-item-schema.md"
TEMPLATE="${REPO_ROOT}/templates/work-item.md"

SECTIONS=("Context" "Target files" "Acceptance" "Verify" "Definition of Done" "Routing")

@test "REQ-253: docs/work-item-schema.md exists" {
  [ -f "$SCHEMA" ]
}

@test "REQ-253: templates/work-item.md exists" {
  [ -f "$TEMPLATE" ]
}

@test "REQ-253: schema documents all six template sections" {
  for s in "${SECTIONS[@]}"; do
    grep -qF "$s" "$SCHEMA" || { echo "missing section in schema: $s"; return 1; }
  done
}

@test "REQ-253: work-item template contains all six sections as headings" {
  for s in "${SECTIONS[@]}"; do
    grep -qE "^## ${s}\$" "$TEMPLATE" || { echo "missing heading in template: ## $s"; return 1; }
  done
}

#!/usr/bin/env bats
#
# @verifies REQ-322
# REQ-322 — "Work-item hierarchy depth matches plan scope"
# Component: dotfiles-claude | Verification: Automated Test (BATS/TAP)
# Under test: docs/phase6-pending-agents/refinement.md, docs/work-item-schema.md

REPO_ROOT="${BATS_TEST_DIRNAME}/../.."
REFINEMENT="${REPO_ROOT}/docs/phase6-pending-agents/refinement.md"
SCHEMA="${REPO_ROOT}/docs/work-item-schema.md"

@test "REQ-322: refinement.md documents the right-sizing/altitude rule" {
  content=$(cat "$REFINEMENT")
  grep -qE "(Altitude|right-sizing)" <<<"$content"
  grep -qE "minimum hierarchy" <<<"$content"
}

@test "REQ-322: refinement.md documents small plan creates Story-only (no Epic/Feature)" {
  content=$(cat "$REFINEMENT")
  grep -qE "(Small plan|one independent unit)" <<<"$content"
  grep -qE "(single Story|Story linked directly)" <<<"$content"
  grep -qE "(no Epic|no Feature)" <<<"$content"
}

@test "REQ-322: refinement.md documents Feature created when >=2 related Stories" {
  content=$(cat "$REFINEMENT")
  grep -qE "(Related or dependent Stories|≥2 Stories)" <<<"$content"
  grep -qE "Feature" <<<"$content"
}

@test "REQ-322: refinement.md documents Epic created when >=2 related Features" {
  content=$(cat "$REFINEMENT")
  grep -qE "(Related Features|≥2 Features)" <<<"$content"
  grep -qE "Epic" <<<"$content"
}

@test "REQ-322: refinement.md documents no-empty-containers rule" {
  content=$(cat "$REFINEMENT")
  grep -qE "Never.*create" <<<"$content"
  grep -qE "(single child|exactly one child)" <<<"$content"
  grep -qE "no extra (content|information)" <<<"$content"
}

@test "REQ-322: work-item-schema.md documents Epic is optional" {
  content=$(cat "$SCHEMA")
  grep -qE "Epic.*Optional" <<<"$content"
}

@test "REQ-322: work-item-schema.md documents Feature is optional" {
  content=$(cat "$SCHEMA")
  grep -qE "Feature.*Optional" <<<"$content"
}

@test "REQ-322: work-item-schema.md documents Story may attach directly to Requirement" {
  content=$(cat "$SCHEMA")
  grep -qE "(Story.*directly|linked directly)" <<<"$content"
  grep -qE "Requirement" <<<"$content"
}

@test "REQ-322: work-item-schema.md documents hierarchy depth matches scope" {
  content=$(cat "$SCHEMA")
  grep -qE "Hierarchy depth" <<<"$content"
  grep -qE "(matches scope|flexes)" <<<"$content"
}

@test "REQ-322: work-item-schema.md documents small plan = Story-only" {
  content=$(cat "$SCHEMA")
  grep -qE "(Small plan|one independent unit)" <<<"$content"
  grep -qE "single Story" <<<"$content"
}

@test "REQ-322: work-item-schema.md documents no empty Epic/Feature containers" {
  content=$(cat "$SCHEMA")
  grep -qE "Never.*create" <<<"$content"
  grep -qE "(Epic or Feature|exactly one child)" <<<"$content"
}

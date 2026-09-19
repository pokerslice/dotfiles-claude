#!/usr/bin/env bats
# @verifies REQ-425
# REQ-425 — "Board process model is per-project configurable"
# Story 428 — Agent docs reference configured process profile instead of hardcoded WIT/field/state names
REPO_ROOT="${BATS_TEST_DIRNAME}/../.."

setup() {
  # No board access needed for documentation verification
  :
}

# -----------------------------------------------------------------------------
# Agent documentation references process profile
# -----------------------------------------------------------------------------

@test "REQ-425: refinement.md references the process profile for WIT/field/state names" {
  cd "$REPO_ROOT" || exit 1

  # Should mention the process profile and where it's configured
  grep -qE 'process profile' home/agents/orchestration/refinement.md
  grep -qE 'scripts/boards/default-process\.json' home/agents/orchestration/refinement.md
  grep -qE 'board-process\.json|BOARD_PROFILE' home/agents/orchestration/refinement.md

  # Should indicate WIT/field/state names come from the profile, not hardcoded
  grep -qE 'configured|profile.*values|from.*profile' home/agents/orchestration/refinement.md
}

@test "REQ-425: refinement.md WIT cheat-sheet labels names as examples from default profile" {
  cd "$REPO_ROOT" || exit 1

  # The WIT cheat-sheet should indicate these are default/example values
  grep -qE 'default profile|example' home/agents/orchestration/refinement.md
}

@test "REQ-425: orchestrator.md references the process profile for WIT/field/state names" {
  cd "$REPO_ROOT" || exit 1

  # Should mention the process profile and where it's configured
  grep -qE 'process profile|Process profile' home/agents/orchestration/orchestrator.md
  grep -qE 'scripts/boards/default-process\.json' home/agents/orchestration/orchestrator.md
  grep -qE 'board-process\.json|BOARD_PROFILE' home/agents/orchestration/orchestrator.md
}

@test "REQ-425: orchestrator.md references configured state names from profile" {
  cd "$REPO_ROOT" || exit 1

  # Should reference state names as coming from the profile (not only hardcoded)
  # Look for patterns like "ready state" (from process profile; default: New)
  grep -qE 'from.*profile.*default:|state.*from.*profile|ready state.*from.*profile' home/agents/orchestration/orchestrator.md
}

@test "REQ-425: orchestrator.md parent state roll-up notes default profile state names" {
  cd "$REPO_ROOT" || exit 1

  # The parent state mapping table should indicate these are default profile values
  grep -qE 'default profile.*state|default.*state.*names|Parent state.*default' home/agents/orchestration/orchestrator.md
}

# -----------------------------------------------------------------------------
# Project integration docs document the process profile override
# -----------------------------------------------------------------------------

@test "REQ-425: project-integration.md documents board-process.json override" {
  cd "$REPO_ROOT" || exit 1

  # Should document how to create board-process.json for a different process
  grep -qE 'board-process\.json' docs/usage/project-integration.md

  # Should mention BOARD_PROFILE as an alternative
  grep -qE 'BOARD_PROFILE' docs/usage/project-integration.md
}

@test "REQ-425: project-integration.md points to default-process.json as template" {
  cd "$REPO_ROOT" || exit 1

  # Should reference the default profile as the schema/template
  grep -qE 'scripts/boards/default-process\.json' docs/usage/project-integration.md
}

@test "REQ-425: project-integration.md explains when to create custom profile" {
  cd "$REPO_ROOT" || exit 1

  # Should explain use cases for overriding (different process, different WIT names, etc.)
  grep -qE 'different.*process|custom.*process|different.*WIT|different.*field' docs/usage/project-integration.md
}

@test "REQ-425: project-integration.md documents resolution order" {
  cd "$REPO_ROOT" || exit 1

  # Should document the profile resolution order (BOARD_PROFILE, board-process.json, default)
  grep -qE 'Resolution order|resolution order' docs/usage/project-integration.md
}

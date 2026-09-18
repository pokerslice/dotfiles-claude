#!/usr/bin/env bats
#
# @verifies REQ-387
# REQ-387 — "Team adoption and documentation"
# Component: dotfiles-claude | Verification: Automated Test (BATS/TAP)
# Under test: docs/usage/*.md, README.md

REPO_ROOT="${BATS_TEST_DIRNAME}/../.."
USAGE_DIR="${REPO_ROOT}/docs/usage"

setup() {
  # Prevent live AAD token acquisition (hermetic test safety)
  export AZDO_DISABLE_AAD=1
}

# -----------------------------------------------------------------------------
# Story 391: Single-person parallel workflow doc
# -----------------------------------------------------------------------------

@test "REQ-387: docs/usage/parallel-single.md exists" {
  [ -f "${USAGE_DIR}/parallel-single.md" ]
}

@test "REQ-387: parallel-single.md documents the two-step refine-then-drain process" {
  content=$(cat "${USAGE_DIR}/parallel-single.md")
  grep -qE "Refinement.*execution are decoupled|refine.*then drain" <<<"$content"
}

@test "REQ-387: parallel-single.md documents priority-driven cross-plan selection" {
  content=$(cat "${USAGE_DIR}/parallel-single.md")
  grep -qE "Priority.*cross-plan|Microsoft.VSTS.Common.Priority" <<<"$content"
}

@test "REQ-387: parallel-single.md documents claim-before-work even solo" {
  content=$(cat "${USAGE_DIR}/parallel-single.md")
  grep -qE "claim.*atomically|claim_item" <<<"$content"
}

@test "REQ-387: parallel-single.md documents state lifecycle New->InDevelopment->Deployed->Released" {
  content=$(cat "${USAGE_DIR}/parallel-single.md")
  grep -qE "New.*InDevelopment.*Deployed.*Released" <<<"$content"
}

@test "REQ-387: parallel-single.md documents parent roll-up at end-of-drain" {
  content=$(cat "${USAGE_DIR}/parallel-single.md")
  grep -qE "Parent roll-up|rolls up parent" <<<"$content"
}

# -----------------------------------------------------------------------------
# Story 392: Multi-person parallel workflow doc
# -----------------------------------------------------------------------------

@test "REQ-387: docs/usage/parallel-multi.md exists" {
  [ -f "${USAGE_DIR}/parallel-multi.md" ]
}

@test "REQ-387: parallel-multi.md documents atomic claim protocol" {
  content=$(cat "${USAGE_DIR}/parallel-multi.md")
  grep -qE "atomic claim|claim_item" <<<"$content"
}

@test "REQ-387: parallel-multi.md documents runner-id convention" {
  content=$(cat "${USAGE_DIR}/parallel-multi.md")
  grep -qE "runner-id|Runner-id convention" <<<"$content"
}

@test "REQ-387: parallel-multi.md documents assignment-aware selection" {
  content=$(cat "${USAGE_DIR}/parallel-multi.md")
  grep -qE "assignment-aware|System.AssignedTo" <<<"$content"
}

@test "REQ-387: parallel-multi.md documents stale-claim reclamation" {
  content=$(cat "${USAGE_DIR}/parallel-multi.md")
  grep -qE "stale.*claim|query_stale_claims" <<<"$content"
}

@test "REQ-387: parallel-multi.md documents per-person credentials and shared board.env" {
  content=$(cat "${USAGE_DIR}/parallel-multi.md")
  grep -qE "Per-person credentials|each person uses their own" <<<"$content"
}

# -----------------------------------------------------------------------------
# Story 393: Board flow doc
# -----------------------------------------------------------------------------

@test "REQ-387: docs/usage/board-flow.md exists" {
  [ -f "${USAGE_DIR}/board-flow.md" ]
}

@test "REQ-387: board-flow.md documents the work-item model Requirement->Epic->Feature->Story->RD" {
  content=$(cat "${USAGE_DIR}/board-flow.md")
  grep -qE "Requirement.*Epic.*Feature.*Story|work-item model" <<<"$content"
}

@test "REQ-387: board-flow.md documents right-sizing hierarchy to match scope" {
  content=$(cat "${USAGE_DIR}/board-flow.md")
  grep -qE "right-sizing|hierarchy depth matches scope" <<<"$content"
}

@test "REQ-387: board-flow.md documents the plan->refinement->orchestrator->release loop" {
  content=$(cat "${USAGE_DIR}/board-flow.md")
  grep -qE "refinement.*orchestrator.*release|plan.*refinement" <<<"$content"
}

@test "REQ-387: board-flow.md documents the scheduled read-only detector" {
  content=$(cat "${USAGE_DIR}/board-flow.md")
  grep -qE "scheduled detector|detect-candidates|read-only" <<<"$content"
}

@test "REQ-387: board-flow.md documents bidirectional refinement of human-authored items" {
  content=$(cat "${USAGE_DIR}/board-flow.md")
  grep -qE "bidirectional|human-authored|non-clobbering" <<<"$content"
}

@test "REQ-387: board-flow.md documents the orchestrator draining New+agent-ready Stories" {
  content=$(cat "${USAGE_DIR}/board-flow.md")
  grep -qE "orchestrator.*drain|New.*agent-ready" <<<"$content"
}

@test "REQ-387: board-flow.md documents the release write-back stamping RDs" {
  content=$(cat "${USAGE_DIR}/board-flow.md")
  grep -qE "release.*write-back|record-verification|@verifies" <<<"$content"
}

# -----------------------------------------------------------------------------
# Story 394: Feedback doc
# -----------------------------------------------------------------------------

@test "REQ-387: docs/usage/feedback.md exists" {
  [ -f "${USAGE_DIR}/feedback.md" ]
}

@test "REQ-387: feedback.md documents filing feedback via board work items" {
  content=$(cat "${USAGE_DIR}/feedback.md")
  grep -qE "board work item|file.*board|az boards work-item create" <<<"$content"
}

@test "REQ-387: feedback.md shows az boards work-item create command" {
  content=$(cat "${USAGE_DIR}/feedback.md")
  grep -qE "az boards work-item create" <<<"$content"
}

@test "REQ-387: feedback.md documents Requirement vs Story distinction for feedback" {
  content=$(cat "${USAGE_DIR}/feedback.md")
  grep -qE "Requirement.*Story|feature request.*bug" <<<"$content"
}

@test "REQ-387: feedback.md documents the dogfood loop (detector->refinement->orchestrator->release)" {
  content=$(cat "${USAGE_DIR}/feedback.md")
  grep -qE "detector.*refinement.*orchestrator|dogfood" <<<"$content"
}

@test "REQ-387: feedback.md documents board UI path as alternative to CLI" {
  content=$(cat "${USAGE_DIR}/feedback.md")
  grep -qE "board UI|web UI|dev.azure.com" <<<"$content"
}

# -----------------------------------------------------------------------------
# Story 395: Install doc
# -----------------------------------------------------------------------------

@test "REQ-387: docs/usage/install.md exists" {
  [ -f "${USAGE_DIR}/install.md" ]
}

@test "REQ-387: install.md documents the clone-and-install flow and flags the retired setup.sh" {
  # SUPERSEDES an assertion that the page teaches `bash setup.sh`. setup.sh is
  # now retired and inert — it made ~/.claude a symlink to the repo, passed the
  # PAT in argv, ran npx unpinned and sourced secrets.env — so teaching it is
  # the defect. The requirement ("install.md tells a new machine how to
  # install") is unchanged; only the command it must name has.
  content=$(cat "${USAGE_DIR}/install.md")
  grep -qE "git clone" <<<"$content"
  grep -qE "scripts/install\.sh" <<<"$content"
  grep -qiE "deprecated|retired" <<<"$content"
}

@test "REQ-387: install.md documents filling secrets (PAT) in secrets.env" {
  content=$(cat "${USAGE_DIR}/install.md")
  grep -qE "secrets.env|AZURE_DEVOPS_EXT_PAT" <<<"$content"
}

@test "REQ-387: install.md documents AZURE_DEVOPS_AUTH_METHOD=pat requirement" {
  content=$(cat "${USAGE_DIR}/install.md")
  grep -qE "AZURE_DEVOPS_AUTH_METHOD=pat" <<<"$content"
}

@test "REQ-387: install.md documents creating per-project board.env from template" {
  content=$(cat "${USAGE_DIR}/install.md")
  grep -qE "board.env|templates/board.env.example" <<<"$content"
}

@test "REQ-387: install.md documents git pull for updates" {
  content=$(cat "${USAGE_DIR}/install.md")
  grep -qE "git pull|update.*git" <<<"$content"
}

@test "REQ-387: install.md documents backup and restore of prior local skills/agents" {
  content=$(cat "${USAGE_DIR}/install.md")
  grep -qE "backup|restore.*backup" <<<"$content"
}

# -----------------------------------------------------------------------------
# Story 396: Project integration doc
# -----------------------------------------------------------------------------

@test "REQ-387: docs/usage/project-integration.md exists" {
  [ -f "${USAGE_DIR}/project-integration.md" ]
}

@test "REQ-387: project-integration.md documents layering verification onto existing pipelines" {
  content=$(cat "${USAGE_DIR}/project-integration.md")
  grep -qE "layer.*verification|existing.*pipeline" <<<"$content"
}

@test "REQ-387: project-integration.md documents adding board.env to project root" {
  content=$(cat "${USAGE_DIR}/project-integration.md")
  grep -qE "board.env|project root" <<<"$content"
}

@test "REQ-387: project-integration.md documents @verifies REQ-<id> annotation" {
  content=$(cat "${USAGE_DIR}/project-integration.md")
  grep -qE "@verifies REQ-" <<<"$content"
}

@test "REQ-387: project-integration.md documents record-verification step in pipeline" {
  content=$(cat "${USAGE_DIR}/project-integration.md")
  grep -qE "record-verification|scripts/record-verification.sh" <<<"$content"
}

@test "REQ-387: project-integration.md documents Java (JUnit) stack" {
  content=$(cat "${USAGE_DIR}/project-integration.md")
  grep -qE "Java|JUnit" <<<"$content"
}

@test "REQ-387: project-integration.md documents .NET (xUnit) stack" {
  content=$(cat "${USAGE_DIR}/project-integration.md")
  grep -qE ".NET|xUnit" <<<"$content"
}

@test "REQ-387: project-integration.md documents React/JS (Jest) stack" {
  content=$(cat "${USAGE_DIR}/project-integration.md")
  grep -qE "React|Jest|JavaScript" <<<"$content"
}

@test "REQ-387: project-integration.md documents board-agnostic port (BOARD_PLATFORM)" {
  content=$(cat "${USAGE_DIR}/project-integration.md")
  grep -qE "board-agnostic|BOARD_PLATFORM" <<<"$content"
}

# -----------------------------------------------------------------------------
# Story 397: Onboarding index/hub
# -----------------------------------------------------------------------------

@test "REQ-387: docs/usage/README.md exists" {
  [ -f "${USAGE_DIR}/README.md" ]
}

@test "REQ-387: usage README.md links to parallel-single.md" {
  content=$(cat "${USAGE_DIR}/README.md")
  grep -qE "parallel-single.md" <<<"$content"
}

@test "REQ-387: usage README.md links to parallel-multi.md" {
  content=$(cat "${USAGE_DIR}/README.md")
  grep -qE "parallel-multi.md" <<<"$content"
}

@test "REQ-387: usage README.md links to board-flow.md" {
  content=$(cat "${USAGE_DIR}/README.md")
  grep -qE "board-flow.md" <<<"$content"
}

@test "REQ-387: usage README.md links to feedback.md" {
  content=$(cat "${USAGE_DIR}/README.md")
  grep -qE "feedback.md" <<<"$content"
}

@test "REQ-387: usage README.md links to install.md" {
  content=$(cat "${USAGE_DIR}/README.md")
  grep -qE "install.md" <<<"$content"
}

@test "REQ-387: usage README.md links to project-integration.md" {
  content=$(cat "${USAGE_DIR}/README.md")
  grep -qE "project-integration.md" <<<"$content"
}

@test "REQ-387: usage README.md provides a quickstart path" {
  content=$(cat "${USAGE_DIR}/README.md")
  grep -qE "Quickstart|quickstart" <<<"$content"
}

@test "REQ-387: top-level README.md references docs/usage/" {
  content=$(cat "${REPO_ROOT}/README.md")
  grep -qE "docs/usage|Team adoption|usage docs" <<<"$content"
}

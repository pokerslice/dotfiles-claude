#!/usr/bin/env bats
#
# @verifies REQ-385
# REQ-385 — "Security governance & incident response (Zero Trust R9)"
# Component: dotfiles-claude | Verification: Automated Test (BATS/TAP)
# Under test: docs/security.md § Incident response + Governance

REPO_ROOT="${BATS_TEST_DIRNAME}/../.."
INCIDENT_RESPONSE_DOC="${REPO_ROOT}/docs/security.md"
GOVERNANCE_DOC="${REPO_ROOT}/docs/security.md"
USAGE_README="${REPO_ROOT}/README.md"

setup() {
  # Prevent live AAD token acquisition (hermetic test safety)
  export AZDO_DISABLE_AAD=1
}

# -----------------------------------------------------------------------------
# Story 421: Incident-response runbook
# -----------------------------------------------------------------------------

@test "REQ-385: docs/security.md exists" {
  [ -f "$INCIDENT_RESPONSE_DOC" ]
}

@test "REQ-385: security.md documents detection signals" {
  content=$(cat "$INCIDENT_RESPONSE_DOC")
  grep -qE "Detection signals?|detection" <<<"$content"
}

@test "REQ-385: security.md documents containment step: revoke/rotate credentials" {
  content=$(cat "$INCIDENT_RESPONSE_DOC")
  grep -qE "revoke.*PAT|rotate.*PAT|Revoke.*Azure DevOps|AZURE_DEVOPS_EXT_PAT" <<<"$content"
}

@test "REQ-385: security.md documents containment step: sign out az / kill tokens" {
  content=$(cat "$INCIDENT_RESPONSE_DOC")
  grep -qE "az logout|sign out.*az|kill.*token" <<<"$content"
}

@test "REQ-385: security.md documents containment step: disable the runner" {
  content=$(cat "$INCIDENT_RESPONSE_DOC")
  grep -qE "disable.*runner|stop.*runner|workflow disable|systemctl stop" <<<"$content"
}

@test "REQ-385: security.md documents containment step: stop scheduled workflows/cron" {
  content=$(cat "$INCIDENT_RESPONSE_DOC")
  grep -qE "cron|scheduled.*workflow|launchd|systemd.*timer" <<<"$content"
}

@test "REQ-385: security.md documents containment step: reclaim/clear claims" {
  content=$(cat "$INCIDENT_RESPONSE_DOC")
  grep -qE "reclaim.*claim|clear.*assignment|System.AssignedTo" <<<"$content"
}

@test "REQ-385: security.md documents scope assessment: review board History attribution" {
  content=$(cat "$INCIDENT_RESPONSE_DOC")
  grep -qE "System.History|board History|RUNNER_ID" <<<"$content"
}

@test "REQ-385: security.md documents scope assessment: review git history" {
  content=$(cat "$INCIDENT_RESPONSE_DOC")
  grep -qE "git log|commit history|git.*author" <<<"$content"
}

@test "REQ-385: security.md documents scope assessment: review PRs" {
  content=$(cat "$INCIDENT_RESPONSE_DOC")
  grep -qE "gh pr list|pull request|PR.*history" <<<"$content"
}

@test "REQ-385: security.md documents recovery step: git revert / rollback" {
  content=$(cat "$INCIDENT_RESPONSE_DOC")
  grep -qE "git revert|rollback|revert.*commit" <<<"$content"
}

@test "REQ-385: security.md documents recovery step: roll back board state" {
  content=$(cat "$INCIDENT_RESPONSE_DOC")
  grep -qE "roll back.*board|restore.*board.*state|az boards work-item update.*state" <<<"$content"
}

@test "REQ-385: security.md documents recovery step: restore from backup" {
  content=$(cat "$INCIDENT_RESPONSE_DOC")
  grep -qE "restore.*backup|backup|known-good" <<<"$content"
}

@test "REQ-385: security.md documents recovery step: re-run verification tests" {
  content=$(cat "$INCIDENT_RESPONSE_DOC")
  grep -qE "re-run.*verification|bats tests/requirements|record-verification" <<<"$content"
}

@test "REQ-385: security.md documents postmortem template" {
  content=$(cat "$INCIDENT_RESPONSE_DOC")
  grep -qE "Postmortem|postmortem|blameless.*postmortem" <<<"$content"
}

# -----------------------------------------------------------------------------
# Story 421: Governance extensions (acceptable/prohibited actions, shadow AI)
# -----------------------------------------------------------------------------

@test "REQ-385: security.md documents acceptable agent actions catalog" {
  content=$(cat "$GOVERNANCE_DOC")
  grep -qE "Acceptable.*action|acceptable.*agent|permitted to" <<<"$content"
}

@test "REQ-385: security.md documents prohibited agent actions catalog" {
  content=$(cat "$GOVERNANCE_DOC")
  grep -qE "Prohibited.*action|prohibited.*agent|prohibited from" <<<"$content"
}

@test "REQ-385: security.md lists credential-file access as prohibited" {
  content=$(cat "$GOVERNANCE_DOC")
  grep -qE "Accessing credential files|secrets\.env.*~/.ssh|credential.*files.*prohibited" <<<"$content"
}

@test "REQ-385: security.md lists sudo/privileged commands as prohibited" {
  content=$(cat "$GOVERNANCE_DOC")
  grep -qE "sudo.*prohibit|privileged.*command.*prohibit|escalate.*privilege" <<<"$content"
}

@test "REQ-385: security.md documents shadow AI policy" {
  content=$(cat "$GOVERNANCE_DOC")
  grep -qE "shadow AI|Shadow AI|unmanaged.*AI|unapproved.*AI" <<<"$content"
}

@test "REQ-385: security.md requires sanctioned configuration (no unmanaged side installs)" {
  content=$(cat "$GOVERNANCE_DOC")
  grep -qE "sanctioned.*config|approved.*config|unapproved.*tool|not approved" <<<"$content"
}

@test "REQ-385: security.md governance section references the incident-response runbook" {
  content=$(cat "$GOVERNANCE_DOC")
  grep -qE "incident-response runbook|Incident response" <<<"$content"
}

# -----------------------------------------------------------------------------
# Story 421: README links incident-response.md
# -----------------------------------------------------------------------------

@test "REQ-385: README.md links docs/security.md (incident-response home)" {
  content=$(cat "$USAGE_README")
  grep -qE "security\.md" <<<"$content"
}

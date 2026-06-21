#!/usr/bin/env bats
#
# @verifies REQ-380
# REQ-380 — "Zero Trust R4 — sandboxed execution & blast-radius containment (Story 411, Epic 376)"
# Component: dotfiles-claude | Verification: Automated Test (BATS/TAP)
# Under test: settings.example.json (sandbox enabled, filesystem + network allowlists),
#             managed-settings.example.json (sandbox enabled),
#             docs/usage/sandboxing.md (documentation)

REPO_ROOT="${BATS_TEST_DIRNAME}/../.."
SETTINGS="${REPO_ROOT}/settings.example.json"
MANAGED="${REPO_ROOT}/managed-settings.example.json"
SANDBOX_DOC="${REPO_ROOT}/docs/usage/sandboxing.md"

@test "REQ-380: settings.example.json is valid JSON" {
  jq empty "$SETTINGS"
}

@test "REQ-380: settings.example.json has sandbox.enabled set to true" {
  jq -e '.sandbox.enabled == true' "$SETTINGS"
}

@test "REQ-380: settings.example.json has sandbox.filesystem section" {
  jq -e '.sandbox.filesystem | type == "object"' "$SETTINGS"
}

@test "REQ-380: settings.example.json sandbox.filesystem.allowRead is a non-empty array" {
  jq -e '.sandbox.filesystem.allowRead | length > 0' "$SETTINGS"
}

@test "REQ-380: settings.example.json sandbox.filesystem.allowWrite is a non-empty array" {
  jq -e '.sandbox.filesystem.allowWrite | length > 0' "$SETTINGS"
}

@test "REQ-380: settings.example.json has sandbox.network.allowedDomains" {
  jq -e '.sandbox.network.allowedDomains | type == "array"' "$SETTINGS"
}

@test "REQ-380: settings.example.json network allowlist contains dev.azure.com" {
  domains=$(jq -r '.sandbox.network.allowedDomains[]' "$SETTINGS")
  grep -qE '^dev\.azure\.com$' <<<"$domains"
}

@test "REQ-380: settings.example.json network allowlist contains github.com" {
  domains=$(jq -r '.sandbox.network.allowedDomains[]' "$SETTINGS")
  grep -qE '^github\.com$' <<<"$domains"
}

@test "REQ-380: settings.example.json network allowlist contains raw.githubusercontent.com" {
  domains=$(jq -r '.sandbox.network.allowedDomains[]' "$SETTINGS")
  grep -qE '^raw\.githubusercontent\.com$' <<<"$domains"
}

@test "REQ-380: settings.example.json network allowlist contains objects.githubusercontent.com" {
  domains=$(jq -r '.sandbox.network.allowedDomains[]' "$SETTINGS")
  grep -qE '^objects\.githubusercontent\.com$' <<<"$domains"
}

@test "REQ-380: settings.example.json network allowlist contains codeload.github.com" {
  domains=$(jq -r '.sandbox.network.allowedDomains[]' "$SETTINGS")
  grep -qE '^codeload\.github\.com$' <<<"$domains"
}

@test "REQ-380: settings.example.json permissions block is still present (autonomy preserved)" {
  jq -e '.permissions.allow | length > 0' "$SETTINGS"
  jq -e '.permissions.deny | length > 0' "$SETTINGS"
}

@test "REQ-380: managed-settings.example.json is valid JSON" {
  jq empty "$MANAGED"
}

@test "REQ-380: managed-settings.example.json has sandbox.enabled set to true" {
  jq -e '.sandbox.enabled == true' "$MANAGED"
}

@test "REQ-380: managed-settings.example.json has sandbox.network.allowedDomains" {
  jq -e '.sandbox.network.allowedDomains | type == "array"' "$MANAGED"
}

@test "REQ-380: managed-settings.example.json network allowlist contains dev.azure.com" {
  domains=$(jq -r '.sandbox.network.allowedDomains[]' "$MANAGED")
  grep -qE '^dev\.azure\.com$' <<<"$domains"
}

@test "REQ-380: managed-settings.example.json network allowlist contains github.com" {
  domains=$(jq -r '.sandbox.network.allowedDomains[]' "$MANAGED")
  grep -qE '^github\.com$' <<<"$domains"
}

@test "REQ-380: docs/usage/sandboxing.md exists" {
  [ -f "$SANDBOX_DOC" ]
}

@test "REQ-380: docs/usage/sandboxing.md documents filesystem isolation" {
  grep -qE 'filesystem.*isolation|Filesystem isolation' "$SANDBOX_DOC"
}

@test "REQ-380: docs/usage/sandboxing.md documents network isolation" {
  grep -qE 'network.*isolation|Network isolation' "$SANDBOX_DOC"
}

@test "REQ-380: docs/usage/sandboxing.md documents blast-radius containment" {
  grep -qE 'blast.radius|blast-radius' "$SANDBOX_DOC"
}

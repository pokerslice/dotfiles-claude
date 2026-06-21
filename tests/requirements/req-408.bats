#!/usr/bin/env bats
#
# @verifies REQ-408
# REQ-408 — "Centrally-enforced, non-overridable security policy (Story 409, Epic 376)"
# Component: dotfiles-claude | Verification: Automated Test (BATS/TAP)
# Under test: managed-settings.example.json (OS-level policy template)

REPO_ROOT="${BATS_TEST_DIRNAME}/../.."
MANAGED_SETTINGS="${REPO_ROOT}/managed-settings.example.json"
DOCS_GOVERNANCE="${REPO_ROOT}/docs/usage/governance.md"
DOCS_README="${REPO_ROOT}/docs/usage/README.md"

@test "REQ-408: managed-settings.example.json is valid JSON" {
  jq empty "$MANAGED_SETTINGS"
}

@test "REQ-408: permissions.deny is a non-empty array" {
  jq -e '.permissions.deny | length > 0' "$MANAGED_SETTINGS"
}

@test "REQ-408: deny list includes Bash(sudo:*)" {
  deny_list=$(jq -r '.permissions.deny[]' "$MANAGED_SETTINGS")
  grep -qE '^Bash\(sudo:\*\)$' <<<"$deny_list"
}

@test "REQ-408: deny list includes secrets.env credential-file denies" {
  deny_list=$(jq -r '.permissions.deny[]' "$MANAGED_SETTINGS")
  grep -qE 'secrets\.env' <<<"$deny_list"
}

@test "REQ-408: permissions.disableBypassPermissionsMode is set to disable" {
  jq -e '.permissions.disableBypassPermissionsMode == "disable"' "$MANAGED_SETTINGS"
}

@test "REQ-408: allowManagedMcpServersOnly is set to true" {
  jq -e '.allowManagedMcpServersOnly == true' "$MANAGED_SETTINGS"
}

@test "REQ-408: allowedMcpServers contains azure-devops" {
  allowed_list=$(jq -r '.allowedMcpServers[]' "$MANAGED_SETTINGS")
  grep -qE '^azure-devops$' <<<"$allowed_list"
}

@test "REQ-408: strictKnownMarketplaces is set to true" {
  jq -e '.strictKnownMarketplaces == true' "$MANAGED_SETTINGS"
}

@test "REQ-408: does NOT set allowManagedPermissionRulesOnly (autonomy preserved)" {
  jq -e 'has("allowManagedPermissionRulesOnly") | not' "$MANAGED_SETTINGS"
}

@test "REQ-408: does NOT set strictPluginOnlyCustomization (agents/skills compatibility)" {
  jq -e 'has("strictPluginOnlyCustomization") | not' "$MANAGED_SETTINGS"
}

@test "REQ-408: docs/usage/governance.md exists" {
  [ -f "$DOCS_GOVERNANCE" ]
}

@test "REQ-408: governance.md documents OS-level managed paths" {
  content=$(cat "$DOCS_GOVERNANCE")
  grep -qE '/Library/Application Support/ClaudeCode/managed-settings\.json' <<<"$content"
  grep -qE '/etc/claude-code/managed-settings\.json' <<<"$content"
}

@test "REQ-408: governance.md documents non-overridable precedence" {
  content=$(cat "$DOCS_GOVERNANCE")
  grep -qE 'non-overridable|precedence' <<<"$content"
}

@test "REQ-408: docs/usage/README.md links governance.md" {
  content=$(cat "$DOCS_README")
  grep -qE 'governance\.md' <<<"$content"
}

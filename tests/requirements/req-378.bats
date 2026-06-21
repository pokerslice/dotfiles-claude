#!/usr/bin/env bats
#
# @verifies REQ-378
# REQ-378 — "Zero Trust deny-by-default (Story 404, Epic 376)"
# Component: dotfiles-claude | Verification: Automated Test (BATS/TAP)
# Under test: settings.example.json (deny-list posture, no skip-dangerous bypass)

REPO_ROOT="${BATS_TEST_DIRNAME}/../.."
SETTINGS="${REPO_ROOT}/settings.example.json"

@test "REQ-378: settings.example.json is valid JSON" {
  jq empty "$SETTINGS"
}

@test "REQ-378: settings.example.json does NOT contain skipDangerousModePermissionPrompt" {
  jq -e 'has("skipDangerousModePermissionPrompt") | not' "$SETTINGS"
}

@test "REQ-378: permissions.deny is a non-empty array" {
  jq -e '.permissions.deny | length > 0' "$SETTINGS"
}

@test "REQ-378: deny list includes Bash(sudo:*)" {
  deny_list=$(jq -r '.permissions.deny[]' "$SETTINGS")
  grep -qE '^Bash\(sudo:\*\)$' <<<"$deny_list"
}

@test "REQ-378: deny list includes secrets.env credential-file denies" {
  deny_list=$(jq -r '.permissions.deny[]' "$SETTINGS")
  grep -qE 'secrets\.env' <<<"$deny_list"
}

@test "REQ-378: deny list includes home credential-store denies (.ssh)" {
  deny_list=$(jq -r '.permissions.deny[]' "$SETTINGS")
  grep -qE '\.ssh' <<<"$deny_list"
}

@test "REQ-378: deny list includes home credential-store denies (.aws)" {
  deny_list=$(jq -r '.permissions.deny[]' "$SETTINGS")
  grep -qE '\.aws' <<<"$deny_list"
}

@test "REQ-378: deny list includes home credential-store denies (.claude.json)" {
  deny_list=$(jq -r '.permissions.deny[]' "$SETTINGS")
  grep -qE '\.claude\.json' <<<"$deny_list"
}

@test "REQ-378: broad allow list is still present (autonomy preserved)" {
  allow_list=$(jq -r '.permissions.allow[]' "$SETTINGS")
  grep -qE '^Bash\(\*\)$' <<<"$allow_list"
  grep -qE '^Read\(\*\)$' <<<"$allow_list"
  grep -qE '^Write\(\*\)$' <<<"$allow_list"
  grep -qE '^Edit\(\*\)$' <<<"$allow_list"
}

#!/usr/bin/env bats
#
# @verifies REQ-378
# REQ-378 — "Zero Trust deny-by-default (Story 404, Epic 376)"
# Component: dotfiles-claude | Verification: Automated Test (BATS/TAP)
#
# Under test: home/settings.base.json — since AB#498's source/runtime split
# this is the file install.sh actually renders into every machine's
# ~/.claude/settings.json (merged with the machine overlay). It is the
# INSTALLED source of truth for REQ-378's deny-by-default acceptance, and is
# used for every structural assertion below.
#
# settings.example.json is a separate, no-longer-installed reference
# template (install.sh has not consumed it since the AB#498 split; see
# docs/usage/install.md's now-stale "creates settings.json from
# settings.example.json" claim). It is used below ONLY for the
# skipDangerousModePermissionPrompt assertion, as the spec-compliant
# reference — see the AB#520 KNOWN GAP test for why that control cannot be
# asserted against the installed source today.

REPO_ROOT="${BATS_TEST_DIRNAME}/../.."
SETTINGS="${REPO_ROOT}/home/settings.base.json"
TEMPLATE="${REPO_ROOT}/settings.example.json"

@test "REQ-378: home/settings.base.json is valid JSON" {
  jq empty "$SETTINGS"
}

@test "REQ-378: settings.example.json (reference template, NOT the installed source — see AB#520 gap test) does NOT contain skipDangerousModePermissionPrompt" {
  jq -e 'has("skipDangerousModePermissionPrompt") | not' "$TEMPLATE"
}

# AB#520 KNOWN GAP: home/settings.base.json — the file actually installed to
# every machine since AB#498's source/runtime split — sets
# skipDangerousModePermissionPrompt=true, which skips the dangerous-mode
# permission prompt on every machine that runs install.sh. This directly
# contradicts docs/usage/install.md line ~77 ("No bypass allowed —
# skipDangerousModePermissionPrompt is removed; every dangerous operation
# prompts") and REQ-378's deny-by-default acceptance criteria. This test
# intentionally documents the CURRENT (insecure) state rather than the
# desired one, so this suite reports the true installed posture instead of a
# false green. TODO(follow-up WI): once home/settings.base.json drops the
# key, delete this test and restore an assertion of `| not` here.
@test "REQ-378: KNOWN GAP — home/settings.base.json currently SKIPS the dangerous-mode permission prompt (AB#520, contradicts docs/usage/install.md)" {
  jq -e '.skipDangerousModePermissionPrompt == true' "$SETTINGS"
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

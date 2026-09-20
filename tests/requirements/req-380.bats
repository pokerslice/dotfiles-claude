#!/usr/bin/env bats
#
# @verifies REQ-380
# REQ-380 — "Zero Trust R4 — sandboxed execution & blast-radius containment (Story 411, Epic 376)"
# Component: dotfiles-claude | Verification: Automated Test (BATS/TAP)
#
# Under test:
#   - settings.example.json (sandbox enabled, filesystem + network allowlists)
#     — CONSUMER-TEMPLATE-ONLY EVIDENCE. Since AB#498's source/runtime split,
#     install.sh renders ~/.claude/settings.json from home/settings.base.json
#     + the machine overlay, NOT from settings.example.json. Every
#     `$SETTINGS`-scoped assertion below proves the template documents a
#     sandbox posture a user could adopt manually — it does NOT prove any
#     installed machine is sandboxed. See the AB#520 KNOWN GAP test for what
#     actually ships.
#   - home/settings.base.json — the actual installed source; used for the
#     one assertion that legitimately holds there (autonomy preserved) and
#     for the new gap test that documents what does not.
#   - managed-settings.example.json — a separate, still-directly-deployed
#     governance artifact (`cp managed-settings.example.json
#     /path/to/deployment/package/` per docs/usage/governance.md); untouched
#     by the source/runtime split, so its assertions are unchanged.
#   - docs/usage/sandboxing.md (documentation; unchanged)

REPO_ROOT="${BATS_TEST_DIRNAME}/../.."
SETTINGS="${REPO_ROOT}/settings.example.json"
BASE="${REPO_ROOT}/home/settings.base.json"
MANAGED="${REPO_ROOT}/managed-settings.example.json"
SANDBOX_DOC="${REPO_ROOT}/docs/usage/sandboxing.md"

@test "REQ-380: settings.example.json (consumer-template-only — see AB#520 gap test) is valid JSON" {
  jq empty "$SETTINGS"
}

@test "REQ-380: settings.example.json (consumer-template-only — see AB#520 gap test) has sandbox.enabled set to true" {
  jq -e '.sandbox.enabled == true' "$SETTINGS"
}

@test "REQ-380: settings.example.json (consumer-template-only — see AB#520 gap test) has sandbox.filesystem section" {
  jq -e '.sandbox.filesystem | type == "object"' "$SETTINGS"
}

@test "REQ-380: settings.example.json (consumer-template-only — see AB#520 gap test) sandbox.filesystem.allowRead is a non-empty array" {
  jq -e '.sandbox.filesystem.allowRead | length > 0' "$SETTINGS"
}

@test "REQ-380: settings.example.json (consumer-template-only — see AB#520 gap test) sandbox.filesystem.allowWrite is a non-empty array" {
  jq -e '.sandbox.filesystem.allowWrite | length > 0' "$SETTINGS"
}

@test "REQ-380: settings.example.json (consumer-template-only — see AB#520 gap test) has sandbox.network.allowedDomains" {
  jq -e '.sandbox.network.allowedDomains | type == "array"' "$SETTINGS"
}

@test "REQ-380: settings.example.json (consumer-template-only — see AB#520 gap test) network allowlist contains dev.azure.com" {
  domains=$(jq -r '.sandbox.network.allowedDomains[]' "$SETTINGS")
  grep -qE '^dev\.azure\.com$' <<<"$domains"
}

@test "REQ-380: settings.example.json (consumer-template-only — see AB#520 gap test) network allowlist contains github.com" {
  domains=$(jq -r '.sandbox.network.allowedDomains[]' "$SETTINGS")
  grep -qE '^github\.com$' <<<"$domains"
}

@test "REQ-380: settings.example.json (consumer-template-only — see AB#520 gap test) network allowlist contains raw.githubusercontent.com" {
  domains=$(jq -r '.sandbox.network.allowedDomains[]' "$SETTINGS")
  grep -qE '^raw\.githubusercontent\.com$' <<<"$domains"
}

@test "REQ-380: settings.example.json (consumer-template-only — see AB#520 gap test) network allowlist contains objects.githubusercontent.com" {
  domains=$(jq -r '.sandbox.network.allowedDomains[]' "$SETTINGS")
  grep -qE '^objects\.githubusercontent\.com$' <<<"$domains"
}

@test "REQ-380: settings.example.json (consumer-template-only — see AB#520 gap test) network allowlist contains codeload.github.com" {
  domains=$(jq -r '.sandbox.network.allowedDomains[]' "$SETTINGS")
  grep -qE '^codeload\.github\.com$' <<<"$domains"
}

@test "REQ-380: home/settings.base.json permissions block is still present (autonomy preserved)" {
  jq -e '.permissions.allow | length > 0' "$BASE"
  jq -e '.permissions.deny | length > 0' "$BASE"
}

# AB#520 KNOWN GAP: home/settings.base.json — the file actually installed to
# every machine since AB#498's source/runtime split — has NO `sandbox` key
# at all, so no machine that runs install.sh gets filesystem/network
# isolation, regardless of what settings.example.json or
# home/settings.machine.example.json show. (home/settings.machine.example.json
# does carry a sandbox block, but it is DEAD CONFIG today: install.sh's
# MACHINE_KEY_ALLOWLIST only lets `model`, `effortLevel`, `tui` survive the
# merge into the rendered settings.json — see scripts/install.sh
# render_settings — so that block is silently dropped and never reaches a
# live machine either.) This test documents the CURRENT (unsandboxed) state
# so this suite reports the true installed posture instead of a false green.
# TODO(follow-up WI): decide whether to port sandbox.* from
# settings.example.json / home/settings.machine.example.json into
# home/settings.base.json (and add it to MACHINE_KEY_ALLOWLIST review if the
# machine overlay should be allowed to widen/narrow the allowlists); once
# ported, delete this test and add positive sandbox.* assertions against
# home/settings.base.json instead.
@test "REQ-380: KNOWN GAP — home/settings.base.json has no sandbox block; installed machines are not sandboxed (AB#520)" {
  jq -e 'has("sandbox") | not' "$BASE"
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

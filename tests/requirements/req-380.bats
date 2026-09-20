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
#     installed machine is sandboxed. See the waived assertion below (AB#534)
#     for what actually ships.
#   - home/settings.base.json — the actual installed source; used for the
#     one assertion that legitimately holds there (autonomy preserved) and
#     for the compliant-polarity assertion, waived pending AB#534, that
#     states what REQ-380 actually requires of it.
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

@test "REQ-380: settings.example.json (consumer-template-only — see AB#534) is valid JSON" {
  jq empty "$SETTINGS"
}

@test "REQ-380: settings.example.json (consumer-template-only — see AB#534) has sandbox.enabled set to true" {
  jq -e '.sandbox.enabled == true' "$SETTINGS"
}

@test "REQ-380: settings.example.json (consumer-template-only — see AB#534) has sandbox.filesystem section" {
  jq -e '.sandbox.filesystem | type == "object"' "$SETTINGS"
}

@test "REQ-380: settings.example.json (consumer-template-only — see AB#534) sandbox.filesystem.allowRead is a non-empty array" {
  jq -e '.sandbox.filesystem.allowRead | length > 0' "$SETTINGS"
}

@test "REQ-380: settings.example.json (consumer-template-only — see AB#534) sandbox.filesystem.allowWrite is a non-empty array" {
  jq -e '.sandbox.filesystem.allowWrite | length > 0' "$SETTINGS"
}

@test "REQ-380: settings.example.json (consumer-template-only — see AB#534) has sandbox.network.allowedDomains" {
  jq -e '.sandbox.network.allowedDomains | type == "array"' "$SETTINGS"
}

@test "REQ-380: settings.example.json (consumer-template-only — see AB#534) network allowlist contains dev.azure.com" {
  domains=$(jq -r '.sandbox.network.allowedDomains[]' "$SETTINGS")
  grep -qE '^dev\.azure\.com$' <<<"$domains"
}

@test "REQ-380: settings.example.json (consumer-template-only — see AB#534) network allowlist contains github.com" {
  domains=$(jq -r '.sandbox.network.allowedDomains[]' "$SETTINGS")
  grep -qE '^github\.com$' <<<"$domains"
}

@test "REQ-380: settings.example.json (consumer-template-only — see AB#534) network allowlist contains raw.githubusercontent.com" {
  domains=$(jq -r '.sandbox.network.allowedDomains[]' "$SETTINGS")
  grep -qE '^raw\.githubusercontent\.com$' <<<"$domains"
}

@test "REQ-380: settings.example.json (consumer-template-only — see AB#534) network allowlist contains objects.githubusercontent.com" {
  domains=$(jq -r '.sandbox.network.allowedDomains[]' "$SETTINGS")
  grep -qE '^objects\.githubusercontent\.com$' <<<"$domains"
}

@test "REQ-380: settings.example.json (consumer-template-only — see AB#534) network allowlist contains codeload.github.com" {
  domains=$(jq -r '.sandbox.network.allowedDomains[]' "$SETTINGS")
  grep -qE '^codeload\.github\.com$' <<<"$domains"
}

@test "REQ-380: home/settings.base.json permissions block is still present (autonomy preserved)" {
  jq -e '.permissions.allow | length > 0' "$BASE"
  jq -e '.permissions.deny | length > 0' "$BASE"
}

# AB#520 security re-review found home/settings.base.json — the file
# actually installed to every machine since AB#498's source/runtime split —
# has NO `sandbox` key at all, so no machine that runs install.sh gets
# filesystem/network isolation, regardless of what settings.example.json
# shows. (home/settings.machine.example.json does NOT carry a sandbox block
# today either — its only keys are `model`, `effortLevel`, `tui` — but even
# if it did, install.sh's MACHINE_KEY_ALLOWLIST only lets those three keys
# survive the merge into the rendered settings.json (see scripts/install.sh
# render_settings), so the machine overlay is not a viable route to REQ-380
# compliance regardless of its current content.)
#
# This assertion is written COMPLIANT (states what REQ-380 actually
# requires: sandbox.enabled == true on the installed source) and WAIVED per
# docs/golden-path-producer-contract.md §4 ("skipped/xfail/suppressed tests
# MUST reference a linked waiver work item"), because porting sandbox.* into
# home/settings.base.json is a real behavior change requiring its own smoke
# pass (e.g. the PROJECT_DIR/TMPDIR write allowlist vs. hooks writing
# ~/.claude/gate-log.jsonl) — out of scope for this evidence re-base. Do not
# resolve the skip here; when AB#534 lands, remove the skip line so this
# assertion runs and passes.
@test "REQ-380: home/settings.base.json has sandbox.enabled set to true (AB#520; remediation AB#534)" {
  skip "WAIVED: no sandbox in installed source — remediation AB#534"
  jq -e '.sandbox.enabled == true' "$BASE"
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

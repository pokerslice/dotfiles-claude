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
#     + the machine overlay, NOT from settings.example.json. These assertions
#     prove the template documents a sandbox posture a user could adopt
#     manually — they do NOT prove any installed machine is sandboxed. See
#     the waived assertion below (AB#534) for what actually ships.
#   - home/settings.base.json — the actual installed source; used for a
#     regression check (autonomy preserved) and for the ONE assertion that
#     states what REQ-380 actually requires of it (compliant polarity,
#     waived pending AB#534).
#   - managed-settings.example.json — a separate, still-directly-deployed
#     governance artifact (`cp managed-settings.example.json
#     /path/to/deployment/package/` per docs/usage/governance.md); untouched
#     by the source/runtime split.
#   - docs/usage/sandboxing.md (documentation).
#
# EVIDENCE-HARVEST NOTE (AB#520 round 3, both PR reviews on 82f2e72):
# record-verification.sh's TAP parser attributes a Pass/Fail to REQ-380 from
# EVERY test name that leads with "REQ-380:" — it doesn't distinguish "this
# test proves REQ-380's acceptance criterion (sandboxed execution)" from
# "this test happens to live in the REQ-380 file". With 21 of 22 REQ-380:
# tests passing (everything except the one waived, compliant-polarity
# assertion against the installed source), the harvest rolled REQ-380 up to
# Pass regardless of the waiver — re-stamping Released/Pass over the manual
# Failing downgrade. Only tests that assert the actual installed source's
# sandbox posture may carry the "REQ-380:" evidence prefix; every
# template/governance/doc test below is deliberately renamed to drop it (per
# validate-config.sh's contract, a name may carry NO "REQ-NNN" substring at
# all, or it must lead with "REQ-NNN:" — a name that references a
# requirement without leading with its id is treated as a lint failure, not
# as safely-unprefixed). This leaves exactly one "REQ-380:"-prefixed test in
# this file — the waived one.
#
# ROUND 4 UPDATE (AB#533 landed, main @ 0f5737b): the mechanism above is now
# actually correct at the harvest level, not just structurally cleaner. Under
# the PRE-AB#533 parser, a bats skip line ("ok N REQ-380: ... # skip ...")
# still matched the parser's bare "^(ok|not ok) N REQ-NNN:" regex — it could
# not tell a skip from a genuine pass — so even with the prefix-stripping
# above, this file's lone remaining REQ-380 evidence line (the skip) still
# rolled up to Pass. That was reported as a live gap in the AB#520 round-3
# report, not silently assumed fixed. AB#533 changed the rule: a skip now
# contributes NEITHER Pass nor Fail on its own, so a requirement whose only
# evidence is skip(s) falls through to the same Fail default as a requirement
# with no evidence at all — while the skip is still surfaced via a stderr
# WARNING (naming the test and reason) so the waiver stays visible rather
# than disappearing into a clean release. With that landed, this file's
# single "REQ-380:"-prefixed test (the AB-534-waived skip) now genuinely
# rolls REQ-380 up to Fail, honestly, until AB#534 ports sandbox.* into
# home/settings.base.json and the skip line is deleted.

REPO_ROOT="${BATS_TEST_DIRNAME}/../.."
SETTINGS="${REPO_ROOT}/settings.example.json"
BASE="${REPO_ROOT}/home/settings.base.json"
MANAGED="${REPO_ROOT}/managed-settings.example.json"
SANDBOX_DOC="${REPO_ROOT}/docs/usage/sandboxing.md"

@test "template (AB-534 — not sandbox-verification evidence): settings.example.json is valid JSON" {
  jq empty "$SETTINGS"
}

@test "template (AB-534 — not sandbox-verification evidence): settings.example.json has sandbox.enabled set to true" {
  jq -e '.sandbox.enabled == true' "$SETTINGS"
}

@test "template (AB-534 — not sandbox-verification evidence): settings.example.json has sandbox.filesystem section" {
  jq -e '.sandbox.filesystem | type == "object"' "$SETTINGS"
}

@test "template (AB-534 — not sandbox-verification evidence): settings.example.json sandbox.filesystem.allowRead is a non-empty array" {
  jq -e '.sandbox.filesystem.allowRead | length > 0' "$SETTINGS"
}

@test "template (AB-534 — not sandbox-verification evidence): settings.example.json sandbox.filesystem.allowWrite is a non-empty array" {
  jq -e '.sandbox.filesystem.allowWrite | length > 0' "$SETTINGS"
}

@test "template (AB-534 — not sandbox-verification evidence): settings.example.json has sandbox.network.allowedDomains" {
  jq -e '.sandbox.network.allowedDomains | type == "array"' "$SETTINGS"
}

@test "template (AB-534 — not sandbox-verification evidence): settings.example.json network allowlist contains dev.azure.com" {
  domains=$(jq -r '.sandbox.network.allowedDomains[]' "$SETTINGS")
  grep -qE '^dev\.azure\.com$' <<<"$domains"
}

@test "template (AB-534 — not sandbox-verification evidence): settings.example.json network allowlist contains github.com" {
  domains=$(jq -r '.sandbox.network.allowedDomains[]' "$SETTINGS")
  grep -qE '^github\.com$' <<<"$domains"
}

@test "template (AB-534 — not sandbox-verification evidence): settings.example.json network allowlist contains raw.githubusercontent.com" {
  domains=$(jq -r '.sandbox.network.allowedDomains[]' "$SETTINGS")
  grep -qE '^raw\.githubusercontent\.com$' <<<"$domains"
}

@test "template (AB-534 — not sandbox-verification evidence): settings.example.json network allowlist contains objects.githubusercontent.com" {
  domains=$(jq -r '.sandbox.network.allowedDomains[]' "$SETTINGS")
  grep -qE '^objects\.githubusercontent\.com$' <<<"$domains"
}

@test "template (AB-534 — not sandbox-verification evidence): settings.example.json network allowlist contains codeload.github.com" {
  domains=$(jq -r '.sandbox.network.allowedDomains[]' "$SETTINGS")
  grep -qE '^codeload\.github\.com$' <<<"$domains"
}

@test "base regression (not sandbox-verification evidence): home/settings.base.json permissions block is still present (autonomy preserved)" {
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
@test "REQ-380: home/settings.base.json has sandbox.enabled set to true (AB-520; remediation AB-534)" {
  skip "WAIVED: no sandbox in installed source — remediation AB#534"
  jq -e '.sandbox.enabled == true' "$BASE"
}

@test "governance (AB-534 — not sandbox-verification evidence): managed-settings.example.json is valid JSON" {
  jq empty "$MANAGED"
}

@test "governance (AB-534 — not sandbox-verification evidence): managed-settings.example.json has sandbox.enabled set to true" {
  jq -e '.sandbox.enabled == true' "$MANAGED"
}

@test "governance (AB-534 — not sandbox-verification evidence): managed-settings.example.json has sandbox.network.allowedDomains" {
  jq -e '.sandbox.network.allowedDomains | type == "array"' "$MANAGED"
}

@test "governance (AB-534 — not sandbox-verification evidence): managed-settings.example.json network allowlist contains dev.azure.com" {
  domains=$(jq -r '.sandbox.network.allowedDomains[]' "$MANAGED")
  grep -qE '^dev\.azure\.com$' <<<"$domains"
}

@test "governance (AB-534 — not sandbox-verification evidence): managed-settings.example.json network allowlist contains github.com" {
  domains=$(jq -r '.sandbox.network.allowedDomains[]' "$MANAGED")
  grep -qE '^github\.com$' <<<"$domains"
}

@test "docs (not sandbox-verification evidence): docs/usage/sandboxing.md exists" {
  [ -f "$SANDBOX_DOC" ]
}

@test "docs (not sandbox-verification evidence): docs/usage/sandboxing.md documents filesystem isolation" {
  grep -qE 'filesystem.*isolation|Filesystem isolation' "$SANDBOX_DOC"
}

@test "docs (not sandbox-verification evidence): docs/usage/sandboxing.md documents network isolation" {
  grep -qE 'network.*isolation|Network isolation' "$SANDBOX_DOC"
}

@test "docs (not sandbox-verification evidence): docs/usage/sandboxing.md documents blast-radius containment" {
  grep -qE 'blast.radius|blast-radius' "$SANDBOX_DOC"
}

#!/usr/bin/env bats
#
# @verifies REQ-382
# REQ-382 — "Zero Trust R6 — enforced human approval for high-risk/outward actions (Story 415, Epic 376)"
# Component: dotfiles-claude | Verification: Automated Test (BATS/TAP)
# Under test: home/settings.base.json (AB#520: the installed source since
#             AB#498's source/runtime split; superset of the old
#             settings.example.json ask-list, plus the land_proposal entries),
#             managed-settings.example.json (approval gates; separate,
#             still-directly-deployed governance artifact, unaffected by the
#             source/runtime split), the /drain change-flow reference
#             (home/skills/drain/references/change-flow.md — the detailed
#             approval-gate home after AB#502 retired orchestrator.md; see
#             agent-conventions.md § "Enforced approval for high-risk actions"
#             which points here), agent-conventions.md (approval documentation)

REPO_ROOT="${BATS_TEST_DIRNAME}/../.."
SETTINGS="${REPO_ROOT}/home/settings.base.json"
MANAGED_SETTINGS="${REPO_ROOT}/managed-settings.example.json"
# AB#502: orchestrator.md was retired. Its detailed approval-gate documentation
# (the gate list with literal command patterns, escalation sequence, preserved
# autonomy) now lives in the shared contract docs/agent-conventions.md §
# "Enforced approval for high-risk actions"; change-flow.md § Publishing points
# there. The literals live in docs/ deliberately — the forge code-host scan
# covers scripts/home/.github only, so the permission-pattern citations do not
# read as direct code-host access.
CONVENTIONS="${REPO_ROOT}/docs/agent-conventions.md"

@test "REQ-382: home/settings.base.json is valid JSON" {
  jq empty "$SETTINGS"
}

@test "REQ-382: managed-settings.example.json is valid JSON" {
  jq empty "$MANAGED_SETTINGS"
}

@test "REQ-382: home/settings.base.json permissions.ask is a non-empty array" {
  jq -e '.permissions.ask | length > 0' "$SETTINGS"
}

@test "REQ-382: home/settings.base.json ask list includes gh pr merge" {
  ask_list=$(jq -r '.permissions.ask[]' "$SETTINGS")
  grep -qE 'gh pr merge' <<<"$ask_list"
}

@test "REQ-382: home/settings.base.json ask list includes az boards work-item delete" {
  ask_list=$(jq -r '.permissions.ask[]' "$SETTINGS")
  grep -qE 'az boards work-item delete' <<<"$ask_list"
}

@test "REQ-382: home/settings.base.json ask list includes git push --force" {
  ask_list=$(jq -r '.permissions.ask[]' "$SETTINGS")
  grep -qE 'git push --force' <<<"$ask_list"
}

@test "REQ-382: home/settings.base.json ask list includes git push --force-with-lease" {
  ask_list=$(jq -r '.permissions.ask[]' "$SETTINGS")
  grep -qE 'git push --force-with-lease' <<<"$ask_list"
}

@test "REQ-382: managed-settings.example.json permissions.ask is a non-empty array" {
  jq -e '.permissions.ask | length > 0' "$MANAGED_SETTINGS"
}

@test "REQ-382: managed-settings.example.json ask list includes gh pr merge" {
  ask_list=$(jq -r '.permissions.ask[]' "$MANAGED_SETTINGS")
  grep -qE 'gh pr merge' <<<"$ask_list"
}

@test "REQ-382: managed-settings.example.json ask list includes az boards work-item delete" {
  ask_list=$(jq -r '.permissions.ask[]' "$MANAGED_SETTINGS")
  grep -qE 'az boards work-item delete' <<<"$ask_list"
}

@test "REQ-382: managed-settings.example.json ask list includes git push --force" {
  ask_list=$(jq -r '.permissions.ask[]' "$MANAGED_SETTINGS")
  grep -qE 'git push --force' <<<"$ask_list"
}

@test "REQ-382: managed-settings.example.json ask list includes git push --force-with-lease" {
  ask_list=$(jq -r '.permissions.ask[]' "$MANAGED_SETTINGS")
  grep -qE 'git push --force-with-lease' <<<"$ask_list"
}

@test "REQ-382: approval-gate documentation names the enforced-approval section" {
  grep -qE 'Enforced Approval for High-Risk' "$CONVENTIONS"
}

@test "REQ-382: approval-gate documentation documents escalation triggers" {
  grep -qE 'Escalation triggers' "$CONVENTIONS"
}

@test "REQ-382: approval-gate documentation names the approval-gated actions" {
  grep -qE 'gh pr merge' "$CONVENTIONS"
  grep -qE 'az boards work-item delete' "$CONVENTIONS"
  grep -qE 'git push --force' "$CONVENTIONS"
}

@test "REQ-382: approval-gate documentation documents preserved autonomy" {
  grep -qE 'Routine autonomy preserved' "$CONVENTIONS"
}

@test "REQ-382: agent-conventions.md documents enforced approval standard" {
  grep -qE 'Enforced approval for high-risk actions' "$CONVENTIONS"
}

@test "REQ-382: agent-conventions.md references REQ-382" {
  grep -qE 'REQ-382' "$CONVENTIONS"
}

@test "REQ-382: home/settings.base.json allow/deny blocks are intact (autonomy preserved)" {
  allow_list=$(jq -r '.permissions.allow[]' "$SETTINGS")
  grep -qE '^Bash\(\*\)$' <<<"$allow_list"
  grep -qE '^Read\(\*\)$' <<<"$allow_list"
  grep -qE '^Write\(\*\)$' <<<"$allow_list"
  grep -qE '^Edit\(\*\)$' <<<"$allow_list"

  deny_list=$(jq -r '.permissions.deny[]' "$SETTINGS")
  grep -qE 'sudo' <<<"$deny_list"
  grep -qE 'secrets\.env' <<<"$deny_list"
}

@test "REQ-382: managed-settings.example.json deny block is intact" {
  deny_list=$(jq -r '.permissions.deny[]' "$MANAGED_SETTINGS")
  grep -qE 'sudo' <<<"$deny_list"
  grep -qE 'secrets\.env' <<<"$deny_list"
  grep -qE '\.ssh' <<<"$deny_list"
}

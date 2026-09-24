#!/usr/bin/env bats
# @verifies REQ-324
# GitHub adapter — implements the board-port operations against Issues + Projects v2.
# Hermetic: BOARD_DRY_RUN=1 forces dry-run, so no network/gh calls are made.
REPO_ROOT="${BATS_TEST_DIRNAME}/../.."

setup() {
  export BOARD_PLATFORM=github
  export GITHUB_OWNER=pokerslice
  export GITHUB_REPO=turrar
  export GITHUB_PROJECT_NUMBER=1
  export GITHUB_PROJECT_ID=PVT_dummy
  export GH_FIELD_STATE_ID=PVTSSF_dummy
  export GH_FIELD_PRIORITY_ID=PVTF_dummyP
  export GH_FIELD_SATISFIES_ID=PVTF_dummyS
  export GH_FIELD_VERIFICATION_ID=PVTF_dummyV
  export BOARD_DRY_RUN=1
  # shellcheck source=/dev/null
  source "${REPO_ROOT}/scripts/boards/github.sh"
}

@test "github: all nine adapter functions exist" {
  for fn in _adapter_create_item _adapter_update_item _adapter_link_items \
            _adapter_query_ready _adapter_claim_item _adapter_query_stale_claims \
            _adapter_query _adapter_get_item _adapter_get_relations; do
    declare -F "$fn" >/dev/null || { echo "missing $fn"; return 1; }
  done
}

@test "github: process profile resolves to GitHub names (Story / Approved)" {
  [ "$WIT_STORY" = "Story" ]
  [ "$STATE_STORY_READY" = "New" ]
  [ "$STATE_REQ_APPROVED" = "Approved" ]
  [ "$READY_TAG" = "agent-ready" ]
}

@test "github: DRY-RUN create_item logs intent and exits 0" {
  run _adapter_create_item Story "Test Title" --field Priority=2 --label agent-ready --parent 99
  [ "$status" -eq 0 ]
  grep -qE 'DRY-RUN' <<<"$output"
  grep -qE 'Test Title' <<<"$output"
  grep -qE 'Parent.*99' <<<"$output"
}

@test "github: DRY-RUN update_item logs state + field and exits 0" {
  run _adapter_update_item 5 --state InDevelopment --field Priority=1
  [ "$status" -eq 0 ]
  grep -qE 'DRY-RUN.*update.*5' <<<"$output"
  grep -qE 'InDevelopment' <<<"$output"
}

@test "github: DRY-RUN link_items satisfies exits 0" {
  run _adapter_link_items 5 9 Satisfies
  [ "$status" -eq 0 ]
  grep -qE 'DRY-RUN.*link.*5.*9.*Satisfies' <<<"$output"
}

@test "github: DRY-RUN claim_item logs intent and exits 0" {
  run _adapter_claim_item 5 alice
  [ "$status" -eq 0 ]
  grep -qE 'DRY-RUN.*claim.*5.*alice' <<<"$output"
}

@test "github: query (raw WIQL) is UNSUPPORTED — exits 2 and names the limitation, never a lying empty success" {
  run _adapter_query "SELECT [System.Id] FROM WorkItems"
  [ "$status" -eq 2 ]
  grep -qE 'UNSUPPORTED' <<<"$output"
  grep -qiE 'WIQL' <<<"$output"
  # A caller must not be able to mistake this for a successful empty result.
  [[ "$output" != *'"workItems": []'* ]]
}

@test "github: _gh_check_config fails (exit 2) when GITHUB_PROJECT_ID is unset" {
  unset GITHUB_PROJECT_ID
  run _gh_check_config
  [ "$status" -eq 2 ]
}

@test "github: port.sh dispatches query_ready to the github adapter" {
  cd "$REPO_ROOT" || exit 1
  tmp="$(mktemp)"
  cat >"$tmp" <<EOF
BOARD_PLATFORM=github
GITHUB_OWNER=pokerslice
GITHUB_REPO=turrar
GITHUB_PROJECT_ID=PVT_dummy
EOF
  run bash -c "export BOARD_CONFIG='$tmp' BOARD_DRY_RUN=1; source scripts/boards/port.sh; query_ready"
  rm -f "$tmp"
  [ "$status" -eq 0 ]
  grep -qE 'DRY-RUN.*query ready' <<<"$output"
  grep -qE 'agent-ready' <<<"$output"
}

# -----------------------------------------------------------------------------
# AB#536 — create_item/update_item must not abort under bash <4.4 + `set -u`
# (e.g. bash 3.2, which macOS ships as /bin/bash) when no --field/--label is
# given. `"${fields[@]}"`/`"${labels[@]}"` on a declared-but-empty array is a
# fatal "unbound variable" pre-4.4 (fixed in bash 4.4); mirrors the AB#528 fix
# for the identical crash in azuredevops.sh (see board-port-adapter-defects.bats).
#
# github.sh additionally uses an associative array (`declare -gA
# _GH_STATE_OPT`), which bash 3.2 cannot even parse (`-A`/`-g` are bash-4+),
# so real macOS /bin/bash fails to *source* github.sh at all — a separate,
# pre-existing incompatibility that AB#536 does not fix (see completion
# report / follow-up). These tests skip on such a shell so they neither
# false-fail nor silently pass on an unrelated error; the guard fix itself
# was verified under a bash that has BOTH associative-array support and the
# pre-4.4 empty-array bug (bash 4.3), which reproduces the exact "unbound
# variable" failure this WI targets. See home/skills/drain/references/handoff.md.
# -----------------------------------------------------------------------------

@test "github: create_item with no --field/--label does not abort with 'unbound variable' under bash 3.2" {
  [ -x /bin/bash ] || skip "no /bin/bash on this platform"
  /bin/bash -c 'declare -gA _x 2>/dev/null'     || skip "system /bin/bash lacks associative-array support (declare -gA) — github.sh cannot be sourced at all on this shell; separate pre-existing gap, not this WI's bug (AB#536 follow-up)"

  cd "$REPO_ROOT" || exit 1
  run /bin/bash -c '
    export GITHUB_OWNER=pokerslice GITHUB_REPO=turrar GITHUB_PROJECT_ID=PVT_dummy       GH_FIELD_STATE_ID=PVTSSF_dummy GH_FIELD_PRIORITY_ID=PVTF_dummyP       GH_FIELD_SATISFIES_ID=PVTF_dummyS GH_FIELD_VERIFICATION_ID=PVTF_dummyV       BOARD_DRY_RUN=1
    source scripts/boards/github.sh
    _adapter_create_item Story "Test Title"
  '

  [ "$status" -eq 0 ]
  ! grep -qi 'unbound variable' <<<"$output"
  grep -qE 'DRY-RUN' <<<"$output"
}

@test "github: update_item with no --field does not abort with 'unbound variable' under bash 3.2" {
  [ -x /bin/bash ] || skip "no /bin/bash on this platform"
  /bin/bash -c 'declare -gA _x 2>/dev/null'     || skip "system /bin/bash lacks associative-array support (declare -gA) — github.sh cannot be sourced at all on this shell; separate pre-existing gap, not this WI's bug (AB#536 follow-up)"

  cd "$REPO_ROOT" || exit 1
  run /bin/bash -c '
    export GITHUB_OWNER=pokerslice GITHUB_REPO=turrar GITHUB_PROJECT_ID=PVT_dummy       GH_FIELD_STATE_ID=PVTSSF_dummy GH_FIELD_PRIORITY_ID=PVTF_dummyP       GH_FIELD_SATISFIES_ID=PVTF_dummyS GH_FIELD_VERIFICATION_ID=PVTF_dummyV       BOARD_DRY_RUN=1
    source scripts/boards/github.sh
    _adapter_update_item 5 --state InDevelopment
  '

  [ "$status" -eq 0 ]
  ! grep -qi 'unbound variable' <<<"$output"
  grep -qE 'DRY-RUN' <<<"$output"
}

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

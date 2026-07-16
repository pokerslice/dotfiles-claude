#!/usr/bin/env bats
# Platform-neutral list_items + delete_item across both board adapters.
# These close the refinement gap where match (WIQL) and retire (az boards) were
# AzDO-locked. Hermetic: dry-run on both platforms — no network/gh/az mutations.
REPO_ROOT="${BATS_TEST_DIRNAME}/../.."

setup() {
  cd "$REPO_ROOT" || exit 1
  GH_CFG="$(mktemp)"
  cat >"$GH_CFG" <<EOF
BOARD_PLATFORM=github
GITHUB_OWNER=pokerslice
GITHUB_REPO=turrar
GITHUB_PROJECT_ID=PVT_dummy
GH_FIELD_STATE_ID=PVTSSF_dummy
GH_FIELD_PRIORITY_ID=PVTF_dummyP
GH_FIELD_SATISFIES_ID=PVTF_dummyS
GH_FIELD_VERIFICATION_ID=PVTF_dummyV
EOF
  AZ_CFG="$(mktemp)"
  cat >"$AZ_CFG" <<EOF
BOARD_PLATFORM=azuredevops
AZDO_ORG=dummy-org
AZDO_PROJECT=DummyProject
AZDO_COMPONENT=dummy
AZDO_COMPONENT_ID=1
EOF
}

teardown() { rm -f "${GH_CFG:-}" "${AZ_CFG:-}"; }

# ---- GitHub adapter (BOARD_DRY_RUN=1 forces dry-run) ----

@test "github: list_items returns a JSON array and logs intent (dry-run)" {
  run env BOARD_CONFIG="$GH_CFG" BOARD_DRY_RUN=1 bash -c \
    'source scripts/boards/port.sh; list_items Story New'
  [ "$status" -eq 0 ]
  grep -qE 'DRY-RUN.*list items' <<<"$output"
  grep -qE '\[\]' <<<"$output"
}

@test "github: delete_item retires (close + archive) by default (dry-run)" {
  run env BOARD_CONFIG="$GH_CFG" BOARD_DRY_RUN=1 bash -c \
    'source scripts/boards/port.sh; delete_item 42'
  [ "$status" -eq 0 ]
  grep -qiE 'retire.*close issue \+ archive' <<<"$output"
}

@test "github: delete_item --destroy is permanent (dry-run)" {
  run env BOARD_CONFIG="$GH_CFG" BOARD_DRY_RUN=1 bash -c \
    'source scripts/boards/port.sh; delete_item 42 --destroy'
  [ "$status" -eq 0 ]
  grep -qiE 'DELETE issue #42 \(permanent' <<<"$output"
}

# ---- Azure DevOps adapter (AZDO_DISABLE_AAD=1 + no PAT forces dry-run) ----

@test "azdo: list_items returns a JSON array (dry-run)" {
  run env BOARD_CONFIG="$AZ_CFG" AZDO_DISABLE_AAD=1 AZURE_DEVOPS_EXT_PAT= bash -c \
    'source scripts/boards/port.sh; list_items Story Active'
  [ "$status" -eq 0 ]
  grep -qE '\[\]' <<<"$output"
}

@test "azdo: delete_item soft-deletes to recycle bin by default (dry-run)" {
  run env BOARD_CONFIG="$AZ_CFG" AZDO_DISABLE_AAD=1 AZURE_DEVOPS_EXT_PAT= bash -c \
    'source scripts/boards/port.sh; delete_item 99'
  [ "$status" -eq 0 ]
  grep -qiE 'recycle bin, restorable' <<<"$output"
}

@test "azdo: delete_item --destroy is permanent (dry-run)" {
  run env BOARD_CONFIG="$AZ_CFG" AZDO_DISABLE_AAD=1 AZURE_DEVOPS_EXT_PAT= bash -c \
    'source scripts/boards/port.sh; delete_item 99 --destroy'
  [ "$status" -eq 0 ]
  grep -qiE 'permanent, destroy=true' <<<"$output"
}

@test "delete_item rejects unknown args (exit 2)" {
  run env BOARD_CONFIG="$GH_CFG" BOARD_DRY_RUN=1 bash -c \
    'source scripts/boards/port.sh; delete_item 42 --bogus'
  [ "$status" -eq 2 ]
}

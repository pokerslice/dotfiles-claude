#!/usr/bin/env bats
# @verifies REQ-324
# REQ-324 — "Azure DevOps adapter implements all five board-port operations"
REPO_ROOT="${BATS_TEST_DIRNAME}/../.."

setup() {
  # Set up minimal config for the adapter (from repo's board.env)
  export AZDO_ORG=kjell0687
  export AZDO_PROJECT=KjellDev
  export AZDO_COMPONENT=dotfiles-claude
  export AZDO_COMPONENT_ID=252
  export BOARD_PLATFORM=azuredevops

  # Prevent live AAD token acquisition (hermetic test safety)
  export AZDO_DISABLE_AAD=1

  # Source the adapter to test its functions
  # shellcheck source=/dev/null
  source "${REPO_ROOT}/scripts/boards/azuredevops.sh"
}

@test "REQ-324: _adapter_create_item function exists" {
  declare -F _adapter_create_item >/dev/null
}

@test "REQ-324: _adapter_update_item function exists" {
  declare -F _adapter_update_item >/dev/null
}

@test "REQ-324: _adapter_link_items function exists" {
  declare -F _adapter_link_items >/dev/null
}

@test "REQ-324: _adapter_query_ready function exists" {
  declare -F _adapter_query_ready >/dev/null
}

@test "REQ-324: _adapter_claim_item function exists" {
  declare -F _adapter_claim_item >/dev/null
}

@test "REQ-324: port.sh dispatches create_item to azuredevops adapter" {
  cd "$REPO_ROOT" || exit 1

  run bash -c '
    BOARD_PLATFORM=azuredevops
    source scripts/boards/port.sh
    unset AZURE_DEVOPS_EXT_PAT
    create_item Story "Test Story" --field State=New
  '

  [ "$status" -eq 0 ]
  grep -qE 'DRY-RUN.*Would create' <<<"$output"
  grep -qE 'Test Story' <<<"$output"
}

@test "REQ-324: port.sh dispatches update_item to azuredevops adapter" {
  cd "$REPO_ROOT" || exit 1

  run bash -c '
    BOARD_PLATFORM=azuredevops
    source scripts/boards/port.sh
    unset AZURE_DEVOPS_EXT_PAT
    update_item 123 --state InDevelopment
  '

  [ "$status" -eq 0 ]
  grep -qE 'DRY-RUN.*Would update.*123' <<<"$output"
  grep -qE 'InDevelopment' <<<"$output"
}

@test "REQ-324: port.sh dispatches link_items to azuredevops adapter" {
  cd "$REPO_ROOT" || exit 1

  run bash -c '
    BOARD_PLATFORM=azuredevops
    source scripts/boards/port.sh
    unset AZURE_DEVOPS_EXT_PAT
    link_items 100 200 related
  '

  [ "$status" -eq 0 ]
  grep -qE 'DRY-RUN.*Would link' <<<"$output"
  grep -qE '100' <<<"$output"
  grep -qE '200' <<<"$output"
}

@test "REQ-324: port.sh dispatches query_ready to azuredevops adapter" {
  cd "$REPO_ROOT" || exit 1

  run bash -c '
    BOARD_PLATFORM=azuredevops
    source scripts/boards/port.sh
    unset AZURE_DEVOPS_EXT_PAT
    query_ready
  '

  [ "$status" -eq 0 ]
  grep -qE 'DRY-RUN.*Would query' <<<"$output"
  grep -qE "CONTAINS '" <<<"$output"   # a readiness-tag filter is present (value is board-configured; AB#597)
}

@test "REQ-324: port.sh dispatches claim_item to azuredevops adapter" {
  cd "$REPO_ROOT" || exit 1

  run bash -c '
    BOARD_PLATFORM=azuredevops
    source scripts/boards/port.sh
    unset AZURE_DEVOPS_EXT_PAT
    claim_item 456 "agent-1"
  '

  [ "$status" -eq 0 ]
  grep -qE 'DRY-RUN.*Would claim.*456' <<<"$output"
  grep -qE 'agent-1' <<<"$output"
}

@test "REQ-324: DRY-RUN create_item logs intent and exits 0" {
  cd "$REPO_ROOT" || exit 1

  unset AZURE_DEVOPS_EXT_PAT
  run _adapter_create_item "Story" "Test Title" --field "State=New" --parent "999"

  [ "$status" -eq 0 ]
  grep -qE 'DRY-RUN' <<<"$output"
  grep -qE 'Test Title' <<<"$output"
  grep -qE 'Parent.*999' <<<"$output"
}

@test "REQ-324: DRY-RUN update_item logs intent and exits 0" {
  cd "$REPO_ROOT" || exit 1

  unset AZURE_DEVOPS_EXT_PAT
  run _adapter_update_item "123" --state "Active" --field "Custom.Field=Value"

  [ "$status" -eq 0 ]
  grep -qE 'DRY-RUN' <<<"$output"
  grep -qE 'Active' <<<"$output"
  grep -qE 'Custom.Field=Value' <<<"$output"
}

@test "REQ-324: claim_item returns already-claimed when state != New" {
  cd "$REPO_ROOT" || exit 1

  local stubdir
  stubdir="$(mktemp -d "${TMPDIR:-/tmp}/req-324-stubdir.XXXXXX")"

  # Create curl stub that returns work item in InDevelopment state
  cat >"$stubdir/curl" <<'SH'
#!/bin/bash
out=""; prev=""
for a in "$@"; do [ "$prev" = "-o" ] && out="$a"; prev="$a"; done

# Determine if this is a GET or PATCH
method="GET"
for a in "$@"; do
  [ "$a" = "-X" ] && { read -r method; break; } <<< "${!#}"
  [[ "$a" == *"-X"* ]] && method="${a#-X}"
done

if [ -n "$out" ]; then
  if [[ "$method" == "PATCH" || " $* " == *" -X PATCH "* ]]; then
    # PATCH - return success but claim should fail because state changed
    echo '{"id": 456, "rev": 2}' > "$out"
    printf '%s' "200"
  else
    # GET - return work item in InDevelopment state with rev 1
    echo '{"id": 456, "rev": 1, "fields": {"System.State": "InDevelopment"}}' > "$out"
    printf '%s' "200"
  fi
fi
SH
  chmod +x "$stubdir/curl"

  # Run claim_item with stubbed curl
  PATH="$stubdir:$PATH" AZURE_DEVOPS_EXT_PAT=dummy \
    run _adapter_claim_item 456 "agent-1"

  # Should return 1 (already-claimed) when state is not New
  [ "$status" -eq 1 ]
  grep -qE 'already-claimed' <<<"$output"

  # Cleanup
  rm -rf "$stubdir"
}

@test "REQ-324: claim_item returns claimed when state is New and rev matches" {
  cd "$REPO_ROOT" || exit 1

  local stubdir
  stubdir="$(mktemp -d "${TMPDIR:-/tmp}/req-324-stubdir.XXXXXX")"

  # Create curl stub that simulates successful atomic claim
  cat >"$stubdir/curl" <<'SH'
#!/bin/bash
out=""; prev=""
for a in "$@"; do [ "$prev" = "-o" ] && out="$a"; prev="$a"; done

# Check if this is a PATCH request
is_patch=false
for a in "$@"; do
  if [ "$a" = "PATCH" ] || [[ "$a" == *"PATCH"* ]]; then
    is_patch=true
    break
  fi
done

if [ -n "$out" ]; then
  if [ "$is_patch" = true ]; then
    # PATCH - return success (atomic claim succeeded)
    echo '{"id": 789, "rev": 2, "fields": {"System.State": "InDevelopment"}}' > "$out"
    printf '%s' "200"
  else
    # GET - return work item in New state with rev 1
    echo '{"id": 789, "rev": 1, "fields": {"System.State": "New"}}' > "$out"
    printf '%s' "200"
  fi
fi
SH
  chmod +x "$stubdir/curl"

  # Run claim_item with stubbed curl
  PATH="$stubdir:$PATH" AZURE_DEVOPS_EXT_PAT=dummy \
    run _adapter_claim_item 789 "agent-2"

  # Should return 0 (claimed) when state is New and PATCH succeeds
  [ "$status" -eq 0 ]
  grep -qE 'claimed' <<<"$output"

  # Cleanup
  rm -rf "$stubdir"
}

@test "REQ-324: claim_item handles rev conflict (409) as already-claimed" {
  cd "$REPO_ROOT" || exit 1

  local stubdir
  stubdir="$(mktemp -d "${TMPDIR:-/tmp}/req-324-stubdir.XXXXXX")"

  # Create curl stub that simulates revision conflict
  cat >"$stubdir/curl" <<'SH'
#!/bin/bash
out=""; prev=""
for a in "$@"; do [ "$prev" = "-o" ] && out="$a"; prev="$a"; done

# Check if this is a PATCH request
is_patch=false
for a in "$@"; do
  if [ "$a" = "PATCH" ] || [[ "$a" == *"PATCH"* ]]; then
    is_patch=true
    break
  fi
done

if [ -n "$out" ]; then
  if [ "$is_patch" = true ]; then
    # PATCH - return 409 conflict (rev changed)
    echo '{"message": "Revision mismatch"}' > "$out"
    printf '%s' "409"
  else
    # GET - return work item in New state
    echo '{"id": 555, "rev": 1, "fields": {"System.State": "New"}}' > "$out"
    printf '%s' "200"
  fi
fi
SH
  chmod +x "$stubdir/curl"

  # Run claim_item with stubbed curl
  PATH="$stubdir:$PATH" AZURE_DEVOPS_EXT_PAT=dummy \
    run _adapter_claim_item 555 "agent-3"

  # Should return 1 (already-claimed) on 409 conflict
  [ "$status" -eq 1 ]
  grep -qE 'already-claimed' <<<"$output"

  # Cleanup
  rm -rf "$stubdir"
}

@test "REQ-324: create_item with parent link generates correct operations" {
  cd "$REPO_ROOT" || exit 1

  unset AZURE_DEVOPS_EXT_PAT
  run _adapter_create_item "Story" "Child Story" --parent "100" --field "State=New"

  [ "$status" -eq 0 ]
  grep -qE 'DRY-RUN' <<<"$output"
  grep -qE 'Parent.*100' <<<"$output"
}

@test "REQ-324: query_ready uses WIQL scoped by the configured ready tag" {
  cd "$REPO_ROOT" || exit 1

  unset AZURE_DEVOPS_EXT_PAT
  run _adapter_query_ready

  [ "$status" -eq 0 ]
  grep -qE "CONTAINS '" <<<"$output"   # a readiness-tag filter is present (value is board-configured; AB#597)
  grep -qE "Agent Enabled User Story|Would query" <<<"$output"
}

@test "REQ-324: link_items maps parent link type correctly" {
  cd "$REPO_ROOT" || exit 1

  unset AZURE_DEVOPS_EXT_PAT
  run _adapter_link_items 10 20 "parent"

  [ "$status" -eq 0 ]
  grep -qE 'DRY-RUN' <<<"$output"
  grep -qE 'parent' <<<"$output"
}

@test "REQ-324: link_items maps related link type correctly" {
  cd "$REPO_ROOT" || exit 1

  unset AZURE_DEVOPS_EXT_PAT
  run _adapter_link_items 10 20 "related"

  [ "$status" -eq 0 ]
  grep -qE 'DRY-RUN' <<<"$output"
  grep -qE 'related' <<<"$output"
}

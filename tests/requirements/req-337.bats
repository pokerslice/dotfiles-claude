#!/usr/bin/env bats
#
# @verifies REQ-337
# REQ-337 — "Concurrent runners claim work atomically without races"
# Component: dotfiles-claude | Verification: Automated Test (BATS/TAP)
# Under test: home/skills/drain/references/board-ops.md, scripts/boards/port.sh,
#             scripts/boards/azuredevops.sh
#
# NOTE: the orchestrator agent was retired (AB#502 Phase 5). The claim / stale-
# reclamation behavior it documented now lives in the /drain skill's board-ops
# reference; these assertions were repointed there.

REPO_ROOT="${BATS_TEST_DIRNAME}/../.."
BOARD_OPS="${REPO_ROOT}/home/skills/drain/references/board-ops.md"

setup() {
  # Unset ambient credentials to ensure hermetic testing
  unset AZURE_DEVOPS_EXT_PAT

  # Set up minimal config for the adapter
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

# -----------------------------------------------------------------------------
# Story 344: Atomic claim protocol documentation
# -----------------------------------------------------------------------------

@test "REQ-337: board-ops.md documents claim-before-work via port claim_item" {
  content=$(cat "$BOARD_OPS")
  grep -qE "claim_item.*story-id|claim it atomically" <<<"$content"
}

@test "REQ-337: board-ops.md documents skip-on-already-claimed behavior" {
  content=$(cat "$BOARD_OPS")
  grep -qE "already-claimed.*skip|Exit 1.*already-claimed" <<<"$content"
}

@test "REQ-337: board-ops.md documents atomic claim protocol section" {
  content=$(cat "$BOARD_OPS")
  grep -qE "Atomic claim protocol|REQ-337" <<<"$content"
}

@test "REQ-337: board-ops.md documents runner-id convention" {
  content=$(cat "$BOARD_OPS")
  grep -qE "runner-id|Runner-id convention" <<<"$content"
}

@test "REQ-337: board-ops.md documents claim exit codes (0=claimed, 1=already-claimed)" {
  content=$(cat "$BOARD_OPS")
  grep -qE "Exit 0.*claimed|Exit 1.*already-claimed" <<<"$content"
}

# -----------------------------------------------------------------------------
# Story 345: Stale-claim detection and reclamation
# -----------------------------------------------------------------------------

@test "REQ-337: _adapter_query_stale_claims function exists" {
  declare -F _adapter_query_stale_claims >/dev/null
}

@test "REQ-337: port.sh exposes query_stale_claims" {
  cd "$REPO_ROOT" || exit 1

  run bash -c '
    BOARD_PLATFORM=azuredevops
    source scripts/boards/port.sh
    unset AZURE_DEVOPS_EXT_PAT
    query_stale_claims 60
  '

  [ "$status" -eq 0 ]
  grep -qE "DRY-RUN.*stale claims|DRY-RUN.*InDevelopment" <<<"$output"
}

@test "REQ-337: query_stale_claims dry-run logs threshold" {
  unset AZURE_DEVOPS_EXT_PAT
  run _adapter_query_stale_claims 30

  [ "$status" -eq 0 ]
  grep -qE "DRY-RUN.*30.*ago|DRY-RUN.*30m" <<<"$output"
}

@test "REQ-337: board-ops.md documents stale-claim reclamation" {
  content=$(cat "$BOARD_OPS")
  grep -qE "Stale-claim detection|reclamation" <<<"$content"
}

@test "REQ-337: board-ops.md documents reclamation threshold (STALE_CLAIM_THRESHOLD)" {
  content=$(cat "$BOARD_OPS")
  grep -qE "60 minutes|STALE_CLAIM_THRESHOLD" <<<"$content"
}

@test "REQ-337: board-ops.md documents reclamation via update_item --state New" {
  content=$(cat "$BOARD_OPS")
  grep -qE "update_item.*--state New|return.*ready pool" <<<"$content"
}

@test "REQ-337: board-port.md documents query_stale_claims operation" {
  content=$(cat "${REPO_ROOT}/docs/board-port.md")
  grep -qE "query_stale_claims" <<<"$content"
}

# -----------------------------------------------------------------------------
# Claim dispatch: dry-run behavior
# -----------------------------------------------------------------------------

@test "REQ-337: claim_item dry-run logs intent and exits 0" {
  cd "$REPO_ROOT" || exit 1

  run bash -c '
    BOARD_PLATFORM=azuredevops
    source scripts/boards/port.sh
    unset AZURE_DEVOPS_EXT_PAT
    claim_item 999 "test-runner"
  '

  [ "$status" -eq 0 ]
  grep -qE "DRY-RUN.*claim.*999" <<<"$output"
  grep -qE "test-runner" <<<"$output"
}

@test "REQ-337: query_stale_claims accepts minutes parameter in dry-run" {
  cd "$REPO_ROOT" || exit 1

  run bash -c '
    BOARD_PLATFORM=azuredevops
    source scripts/boards/port.sh
    unset AZURE_DEVOPS_EXT_PAT
    query_stale_claims 120
  '

  [ "$status" -eq 0 ]
  grep -qE "DRY-RUN.*120" <<<"$output"
}

# -----------------------------------------------------------------------------
# Hermetic curl-stub tests for claim semantics
# -----------------------------------------------------------------------------

@test "REQ-337: claim_item returns already-claimed when state != New (hermetic)" {
  cd "$REPO_ROOT" || exit 1

  local stubdir
  stubdir="$(mktemp -d "${TMPDIR:-/tmp}/req-337-stubdir.XXXXXX")"

  # Create curl stub that returns work item in InDevelopment state
  cat >"$stubdir/curl" <<'SH'
#!/bin/bash
out=""; prev=""
for a in "$@"; do [ "$prev" = "-o" ] && out="$a"; prev="$a"; done

if [ -n "$out" ]; then
  # GET - return work item in InDevelopment state
  echo '{"id": 456, "rev": 1, "fields": {"System.State": "InDevelopment"}}' > "$out"
  printf '%s' "200"
fi
SH
  chmod +x "$stubdir/curl"

  # Run claim_item with stubbed curl
  PATH="$stubdir:$PATH" AZURE_DEVOPS_EXT_PAT=dummy \
    run _adapter_claim_item 456 "agent-1"

  # Should return 1 (already-claimed) when state is not New
  [ "$status" -eq 1 ]
  grep -qE "already-claimed" <<<"$output"

  rm -rf "$stubdir"
}

@test "REQ-337: claim_item returns claimed on successful atomic claim (hermetic)" {
  cd "$REPO_ROOT" || exit 1

  local stubdir
  stubdir="$(mktemp -d "${TMPDIR:-/tmp}/req-337-stubdir.XXXXXX")"

  # Create curl stub that simulates successful atomic claim
  cat >"$stubdir/curl" <<'SH'
#!/bin/bash
out=""; prev=""
for a in "$@"; do [ "$prev" = "-o" ] && out="$a"; prev="$a"; done

# Check if this is a PATCH request
is_patch=false
for a in "$@"; do
  if [ "$a" = "PATCH" ]; then
    is_patch=true
    break
  fi
done

if [ -n "$out" ]; then
  if [ "$is_patch" = true ]; then
    # PATCH success
    echo '{"id": 789, "rev": 2}' > "$out"
    printf '%s' "200"
  else
    # GET - return work item in New state
    echo '{"id": 789, "rev": 1, "fields": {"System.State": "New"}}' > "$out"
    printf '%s' "200"
  fi
fi
SH
  chmod +x "$stubdir/curl"

  PATH="$stubdir:$PATH" AZURE_DEVOPS_EXT_PAT=dummy \
    run _adapter_claim_item 789 "agent-2"

  [ "$status" -eq 0 ]
  grep -qE "claimed" <<<"$output"

  rm -rf "$stubdir"
}

@test "REQ-337: claim_item handles 409 conflict as already-claimed (hermetic)" {
  cd "$REPO_ROOT" || exit 1

  local stubdir
  stubdir="$(mktemp -d "${TMPDIR:-/tmp}/req-337-stubdir.XXXXXX")"

  # Create curl stub that simulates revision conflict
  cat >"$stubdir/curl" <<'SH'
#!/bin/bash
out=""; prev=""
for a in "$@"; do [ "$prev" = "-o" ] && out="$a"; prev="$a"; done

# Check if this is a PATCH request
is_patch=false
for a in "$@"; do
  if [ "$a" = "PATCH" ]; then
    is_patch=true
    break
  fi
done

if [ -n "$out" ]; then
  if [ "$is_patch" = true ]; then
    # PATCH - return 409 conflict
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

  PATH="$stubdir:$PATH" AZURE_DEVOPS_EXT_PAT=dummy \
    run _adapter_claim_item 555 "agent-3"

  [ "$status" -eq 1 ]
  grep -qE "already-claimed" <<<"$output"

  rm -rf "$stubdir"
}

@test "REQ-337: query_stale_claims WIQL targets InDevelopment state (hermetic)" {
  cd "$REPO_ROOT" || exit 1

  local stubdir
  stubdir="$(mktemp -d "${TMPDIR:-/tmp}/req-337-stubdir.XXXXXX")"

  # Create curl stub that captures the WIQL query
  cat >"$stubdir/curl" <<'SH'
#!/bin/bash
out=""; prev=""
for a in "$@"; do [ "$prev" = "-o" ] && out="$a"; prev="$a"; done

# Find the -d argument (query payload)
payload=""
prev=""
for a in "$@"; do
  if [ "$prev" = "-d" ]; then
    payload="$a"
    break
  fi
  prev="$a"
done

# Verify query contains InDevelopment
if echo "$payload" | grep -q "InDevelopment"; then
  if [ -n "$out" ]; then
    echo '{"workItems": [{"id": 100}, {"id": 200}]}' > "$out"
  fi
  printf '%s' "200"
else
  printf '%s' "400"
fi
SH
  chmod +x "$stubdir/curl"

  PATH="$stubdir:$PATH" AZURE_DEVOPS_EXT_PAT=dummy \
    run _adapter_query_stale_claims 60

  [ "$status" -eq 0 ]
  grep -qE "100" <<<"$output"
  grep -qE "200" <<<"$output"

  rm -rf "$stubdir"
}

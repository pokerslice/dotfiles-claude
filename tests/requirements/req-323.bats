#!/usr/bin/env bats
# @verifies REQ-323
# REQ-323 — "Board operations go through a platform-neutral port"
REPO_ROOT="${BATS_TEST_DIRNAME}/../.."

# The stub adapters below carry a `# @port-adapter:` marker, because port.sh
# selects only marked adapters (AB#742). A marked stub left behind would be
# discovered as an adapter by every later conformance test, so teardown removes
# them whether or not the test reached its own cleanup.
teardown() {
  rm -f "${REPO_ROOT}/scripts/boards/stubplatform.sh" \
    "${REPO_ROOT}/scripts/boards/incompleteplatform.sh"
}

@test "REQ-323: docs/board-port.md exists" {
  [ -f "${REPO_ROOT}/docs/board-port.md" ]
}

@test "REQ-323: docs/board-port.md documents create_item operation" {
  grep -qE 'create_item' "${REPO_ROOT}/docs/board-port.md"
}

@test "REQ-323: docs/board-port.md documents update_item operation" {
  grep -qE 'update_item' "${REPO_ROOT}/docs/board-port.md"
}

@test "REQ-323: docs/board-port.md documents link_items operation" {
  grep -qE 'link_items' "${REPO_ROOT}/docs/board-port.md"
}

@test "REQ-323: docs/board-port.md documents query_ready operation" {
  grep -qE 'query_ready' "${REPO_ROOT}/docs/board-port.md"
}

@test "REQ-323: docs/board-port.md documents claim_item operation" {
  grep -qE 'claim_item' "${REPO_ROOT}/docs/board-port.md"
}

@test "REQ-323: docs/board-port.md documents BOARD_PLATFORM selection" {
  grep -qE 'BOARD_PLATFORM' "${REPO_ROOT}/docs/board-port.md"
}

@test "REQ-323: scripts/boards/port.sh exists" {
  [ -f "${REPO_ROOT}/scripts/boards/port.sh" ]
}

@test "REQ-323: port.sh selects adapter via BOARD_PLATFORM" {
  grep -qE 'BOARD_PLATFORM' "${REPO_ROOT}/scripts/boards/port.sh"
}

@test "REQ-323: port.sh contains no dev.azure.com references" {
  ! grep -qE 'dev\.azure\.com' "${REPO_ROOT}/scripts/boards/port.sh"
}

@test "REQ-323: port.sh contains no az CLI calls" {
  ! grep -qE 'az boards' "${REPO_ROOT}/scripts/boards/port.sh"
  ! grep -qE '\baz \b' "${REPO_ROOT}/scripts/boards/port.sh"
}

@test "REQ-323: port.sh contains no AZURE_DEVOPS references" {
  ! grep -qE 'AZURE_DEVOPS' "${REPO_ROOT}/scripts/boards/port.sh"
}

@test "REQ-323: port.sh sources adapter from scripts/boards/" {
  # port.sh builds the adapter path from BOARD_PORT_DIR and BOARD_PLATFORM
  grep -qE 'BOARD_PORT_DIR.*BOARD_PLATFORM.*\.sh' "${REPO_ROOT}/scripts/boards/port.sh"
}

@test "REQ-323: port.sh defaults to azuredevops platform" {
  grep -qE 'BOARD_PLATFORM=.*azuredevops' "${REPO_ROOT}/scripts/boards/port.sh"
}

@test "REQ-323: port.sh exposes create_item function" {
  grep -qE '^create_item\(\)' "${REPO_ROOT}/scripts/boards/port.sh"
}

@test "REQ-323: port.sh exposes update_item function" {
  grep -qE '^update_item\(\)' "${REPO_ROOT}/scripts/boards/port.sh"
}

@test "REQ-323: port.sh exposes link_items function" {
  grep -qE '^link_items\(\)' "${REPO_ROOT}/scripts/boards/port.sh"
}

@test "REQ-323: port.sh exposes query_ready function" {
  grep -qE '^query_ready\(\)' "${REPO_ROOT}/scripts/boards/port.sh"
}

@test "REQ-323: port.sh exposes claim_item function" {
  grep -qE '^claim_item\(\)' "${REPO_ROOT}/scripts/boards/port.sh"
}

@test "REQ-323: port.sh is shellcheck-clean" {
  run shellcheck "${REPO_ROOT}/scripts/boards/port.sh"
  [ "$status" -eq 0 ]
}

@test "REQ-323: port.sh errors when adapter not found" {
  cd "$REPO_ROOT" || exit 1

  # Try to source port.sh with a nonexistent platform
  run bash -c 'BOARD_PLATFORM=nonexistent source scripts/boards/port.sh 2>&1'

  [ "$status" -ne 0 ]
  grep -qE 'not found' <<<"$output"
}

@test "REQ-323: port.sh delegates to adapter functions" {
  cd "$REPO_ROOT" || exit 1

  # Create a test adapter with stub implementations
  cat >"${REPO_ROOT}/scripts/boards/stubplatform.sh" <<'EOF'
#!/usr/bin/env bash
# @port-adapter: stubplatform
_adapter_create_item() { echo "STUB_CREATE:$*"; }
_adapter_update_item() { echo "STUB_UPDATE:$*"; }
_adapter_link_items() { echo "STUB_LINK:$*"; }
_adapter_query_ready() { echo "STUB_QUERY:$*"; }
_adapter_claim_item() { echo "STUB_CLAIM:$*"; }
EOF
  chmod +x "${REPO_ROOT}/scripts/boards/stubplatform.sh"

  # Source port with stub platform and call functions
  run bash -c '
    BOARD_PLATFORM=stubplatform
    source scripts/boards/port.sh
    create_item Story "Test" State=New
    update_item 123 State=Active
    link_items 1 2 Parent
    query_ready Component=test
    claim_item 456 agent-1
  '

  [ "$status" -eq 0 ]
  grep -qE 'STUB_CREATE:Story Test State=New' <<<"$output"
  grep -qE 'STUB_UPDATE:123 State=Active' <<<"$output"
  grep -qE 'STUB_LINK:1 2 Parent' <<<"$output"
  grep -qE 'STUB_QUERY:Component=test' <<<"$output"
  grep -qE 'STUB_CLAIM:456 agent-1' <<<"$output"

  # Cleanup
  rm -f "${REPO_ROOT}/scripts/boards/stubplatform.sh"
}

@test "REQ-323: port.sh errors when adapter missing required function" {
  cd "$REPO_ROOT" || exit 1

  # Create an incomplete adapter
  cat >"${REPO_ROOT}/scripts/boards/incompleteplatform.sh" <<'EOF'
#!/usr/bin/env bash
# @port-adapter: incompleteplatform
# Missing all _adapter_* functions
EOF
  chmod +x "${REPO_ROOT}/scripts/boards/incompleteplatform.sh"

  # Should error when calling a function the adapter doesn't implement
  run bash -c '
    BOARD_PLATFORM=incompleteplatform
    source scripts/boards/port.sh
    create_item Story "Test"
  '

  [ "$status" -ne 0 ]
  grep -qE 'does not implement' <<<"$output"

  # Cleanup
  rm -f "${REPO_ROOT}/scripts/boards/incompleteplatform.sh"
}

@test "REQ-323: /refine skill references scripts/boards/port.sh" {
  grep -qE 'scripts/boards/port\.sh' "${REPO_ROOT}/home/skills/refine/SKILL.md"
}

@test "REQ-323: /refine skill instructs using port for board operations" {
  # Check for port usage guidance — create_item / update_item / link_items / query_ready
  content=$(cat "${REPO_ROOT}/home/skills/refine/SKILL.md")
  grep -qE 'create_item' <<<"$content"
  grep -qE 'update_item' <<<"$content"
  grep -qE 'link_items' <<<"$content"
  grep -qE 'query_ready' <<<"$content"
}

@test "REQ-323: drain board-ops reference names scripts/boards/port.sh" {
  # Orchestrator retired (AB#502); the drain loop's board operations now live in
  # home/skills/drain/references/board-ops.md.
  grep -qE 'scripts/boards/port\.sh' "${REPO_ROOT}/home/skills/drain/references/board-ops.md"
}

@test "REQ-323: drain board-ops reference instructs using port for state updates" {
  content=$(cat "${REPO_ROOT}/home/skills/drain/references/board-ops.md")
  grep -qE 'update_item' <<<"$content"
}

@test "REQ-323: drain board-ops reference instructs using port for query_ready" {
  content=$(cat "${REPO_ROOT}/home/skills/drain/references/board-ops.md")
  grep -qE 'query_ready' <<<"$content"
}

@test "REQ-323: drain board-ops reference instructs using port for claim_item" {
  content=$(cat "${REPO_ROOT}/home/skills/drain/references/board-ops.md")
  grep -qE 'claim_item' <<<"$content"
}

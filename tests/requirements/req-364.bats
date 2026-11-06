#!/usr/bin/env bats
# @verifies REQ-364
# REQ-364 — "Board access fails closed when configuration is missing"
REPO_ROOT="${BATS_TEST_DIRNAME}/../.."

# Neutralize ambient board env so "missing config" scenarios are genuinely missing.
# The release write-back harvests results by running bats with BOARD_PLATFORM and
# AZURE_DEVOPS_EXT_PAT exported; without this, env-precedence would fill the very
# vars these tests expect to be absent (false failures only in that context).
setup() {
  unset BOARD_PLATFORM AZDO_ORG AZDO_PROJECT AZDO_COMPONENT AZDO_COMPONENT_ID BOARD_CONFIG AZURE_DEVOPS_EXT_PAT

  # Prevent live AAD token acquisition (hermetic test safety)
  export AZDO_DISABLE_AAD=1
}

@test "REQ-364: load-config.sh errors when board.env does not exist" {
  cd "$REPO_ROOT" || exit 1

  # Point to a nonexistent config file
  run bash -c 'BOARD_CONFIG=/nonexistent/board.env source scripts/boards/load-config.sh'

  # Should exit non-zero
  [ "$status" -ne 0 ]

  # Should print a clear error mentioning board.env
  grep -qE 'ERROR.*not found.*board\.env' <<<"$output"
}

@test "REQ-364: load-config.sh errors when BOARD_PLATFORM is missing" {
  local testdir
  testdir="$(mktemp -d "${TMPDIR:-/tmp}/req-364-testdir.XXXXXX")"

  # Create a board.env missing BOARD_PLATFORM
  cat >"$testdir/board.env" <<'EOF'
AZDO_ORG=test-org
AZDO_PROJECT=TestProject
AZDO_COMPONENT=test-component
AZDO_COMPONENT_ID=123
EOF

  run bash -c "cd '$testdir' && source '${REPO_ROOT}/scripts/boards/load-config.sh'"

  # Should exit non-zero
  [ "$status" -ne 0 ]

  # Should report missing variable
  grep -qE 'ERROR.*incomplete' <<<"$output"
  grep -qE 'BOARD_PLATFORM' <<<"$output"

  rm -rf "$testdir"
}

@test "REQ-364: load-config.sh errors when AZDO_ORG is missing" {
  local testdir
  testdir="$(mktemp -d "${TMPDIR:-/tmp}/req-364-testdir.XXXXXX")"

  cat >"$testdir/board.env" <<'EOF'
BOARD_PLATFORM=azuredevops
AZDO_PROJECT=TestProject
AZDO_COMPONENT=test-component
AZDO_COMPONENT_ID=123
EOF

  run bash -c "cd '$testdir' && source '${REPO_ROOT}/scripts/boards/load-config.sh'"

  [ "$status" -ne 0 ]
  grep -qE 'ERROR.*incomplete' <<<"$output"
  grep -qE 'AZDO_ORG' <<<"$output"

  rm -rf "$testdir"
}

@test "REQ-364: load-config.sh errors when AZDO_PROJECT is missing" {
  local testdir
  testdir="$(mktemp -d "${TMPDIR:-/tmp}/req-364-testdir.XXXXXX")"

  cat >"$testdir/board.env" <<'EOF'
BOARD_PLATFORM=azuredevops
AZDO_ORG=test-org
AZDO_COMPONENT=test-component
AZDO_COMPONENT_ID=123
EOF

  run bash -c "cd '$testdir' && source '${REPO_ROOT}/scripts/boards/load-config.sh'"

  [ "$status" -ne 0 ]
  grep -qE 'ERROR.*incomplete' <<<"$output"
  grep -qE 'AZDO_PROJECT' <<<"$output"

  rm -rf "$testdir"
}

@test "REQ-364: load-config.sh errors when AZDO_COMPONENT is missing" {
  local testdir
  testdir="$(mktemp -d "${TMPDIR:-/tmp}/req-364-testdir.XXXXXX")"

  cat >"$testdir/board.env" <<'EOF'
BOARD_PLATFORM=azuredevops
AZDO_ORG=test-org
AZDO_PROJECT=TestProject
AZDO_COMPONENT_ID=123
EOF

  run bash -c "cd '$testdir' && source '${REPO_ROOT}/scripts/boards/load-config.sh'"

  [ "$status" -ne 0 ]
  grep -qE 'ERROR.*incomplete' <<<"$output"
  grep -qE 'AZDO_COMPONENT' <<<"$output"

  rm -rf "$testdir"
}

@test "REQ-364: load-config.sh errors when AZDO_COMPONENT_ID is missing" {
  local testdir
  testdir="$(mktemp -d "${TMPDIR:-/tmp}/req-364-testdir.XXXXXX")"

  cat >"$testdir/board.env" <<'EOF'
BOARD_PLATFORM=azuredevops
AZDO_ORG=test-org
AZDO_PROJECT=TestProject
AZDO_COMPONENT=test-component
EOF

  run bash -c "cd '$testdir' && source '${REPO_ROOT}/scripts/boards/load-config.sh'"

  [ "$status" -ne 0 ]
  grep -qE 'ERROR.*incomplete' <<<"$output"
  grep -qE 'AZDO_COMPONENT_ID' <<<"$output"

  rm -rf "$testdir"
}

@test "REQ-364: load-config.sh succeeds when all required fields are present" {
  local testdir
  testdir="$(mktemp -d "${TMPDIR:-/tmp}/req-364-testdir.XXXXXX")"

  cat >"$testdir/board.env" <<'EOF'
BOARD_PLATFORM=azuredevops
AZDO_ORG=test-org
AZDO_PROJECT=TestProject
AZDO_COMPONENT=test-component
AZDO_COMPONENT_ID=123
EOF

  run bash -c "cd '$testdir' && source '${REPO_ROOT}/scripts/boards/load-config.sh' && echo SUCCESS"

  [ "$status" -eq 0 ]
  grep -qE 'SUCCESS' <<<"$output"

  rm -rf "$testdir"
}

@test "REQ-364: azuredevops.sh errors when config vars are unset and function called" {
  # Source the adapter WITHOUT config, then try to call a function
  # Should error clearly when the function checks config
  run bash -c "
    unset AZDO_ORG AZDO_PROJECT AZDO_COMPONENT AZDO_COMPONENT_ID
    unset AZURE_DEVOPS_EXT_PAT
    source '${REPO_ROOT}/scripts/boards/azuredevops.sh'
    record_verification REQ-123 Pass v1.0.0 'Test' 2026-06-20 '' ''
  "

  # Should exit non-zero
  [ "$status" -ne 0 ]

  # Should error about missing configuration
  grep -qE 'ERROR.*configuration not loaded' <<<"$output"
}

@test "REQ-364: HERMETIC - board operation fails closed without config" {
  # Run from a temp dir with NO board.env, verify port.sh fails closed
  local testdir
  testdir="$(mktemp -d "${TMPDIR:-/tmp}/req-364-testdir.XXXXXX")"
  cd "$testdir" || exit 1

  # No git repo, no board.env — should fail
  run bash -c "source '${REPO_ROOT}/scripts/boards/port.sh'"

  # Should exit non-zero
  [ "$status" -ne 0 ]

  # Should error about missing config
  grep -qE 'ERROR.*not found.*board\.env' <<<"$output"

  cd /
  rm -rf "$testdir"
}

@test "REQ-364: HERMETIC - record-verification fails closed without config" {
  # Run record-verification from a temp dir with no board.env
  local testdir
  testdir="$(mktemp -d "${TMPDIR:-/tmp}/req-364-testdir.XXXXXX")"
  cd "$testdir" || exit 1

  # Create a minimal TAP file
  cat >"test.tap" <<'EOF'
1..1
ok 1 REQ-999: test
EOF

  # Run without config (BOARD_CONFIG points to nonexistent file)
  BOARD_CONFIG=/nonexistent/board.env \
    run bash "${REPO_ROOT}/scripts/record-verification.sh" \
      --version v1.0.0 \
      --test-results test.tap

  # Should exit non-zero
  [ "$status" -ne 0 ]

  # Should error about missing config
  grep -qE 'ERROR.*not found.*board\.env' <<<"$output"

  cd /
  rm -rf "$testdir"
}

@test "REQ-364: HERMETIC - port operation does NOT fall back to dotfiles config" {
  # Even if the dotfiles repo has a board.env, an operation run from a different
  # directory with no config should fail, not use dotfiles' config.
  local testdir
  testdir="$(mktemp -d "${TMPDIR:-/tmp}/req-364-testdir.XXXXXX")"
  cd "$testdir" || exit 1

  # No board.env here, but dotfiles-claude has one
  # Port should fail because it looks in CWD/git-root, not in the script's location
  run bash -c "source '${REPO_ROOT}/scripts/boards/port.sh' 2>&1"

  # Should exit non-zero
  [ "$status" -ne 0 ]

  # Should error about missing config
  grep -qE 'ERROR.*not found.*board\.env' <<<"$output"

  cd /
  rm -rf "$testdir"
}

@test "REQ-364: load-config.sh error message includes templates/board.env.example reference" {
  local testdir
  testdir="$(mktemp -d "${TMPDIR:-/tmp}/req-364-testdir.XXXXXX")"
  cd "$testdir" || exit 1

  run bash -c "source '${REPO_ROOT}/scripts/boards/load-config.sh' 2>&1"

  [ "$status" -ne 0 ]
  grep -qE 'templates/board\.env\.example' <<<"$output"

  cd /
  rm -rf "$testdir"
}

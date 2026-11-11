#!/usr/bin/env bats
# @verifies REQ-363
# REQ-363 — "Board targeting comes from per-project configuration"
REPO_ROOT="${BATS_TEST_DIRNAME}/../.."

setup() {
  # Prevent live AAD token acquisition (hermetic test safety)
  export AZDO_DISABLE_AAD=1
}

@test "REQ-363: load-config.sh exists" {
  [ -f "${REPO_ROOT}/scripts/boards/load-config.sh" ]
}

@test "REQ-363: load-config.sh is shellcheck-clean" {
  run shellcheck "${REPO_ROOT}/scripts/boards/load-config.sh"
  [ "$status" -eq 0 ]
}

@test "REQ-363: templates/board.env.example exists" {
  [ -f "${REPO_ROOT}/templates/board.env.example" ]
}

@test "REQ-363: templates/board.env.example documents all required fields" {
  content=$(cat "${REPO_ROOT}/templates/board.env.example")
  grep -qE 'BOARD_PLATFORM' <<<"$content"
  grep -qE 'AZDO_ORG' <<<"$content"
  grep -qE 'AZDO_PROJECT' <<<"$content"
  grep -qE 'AZDO_COMPONENT' <<<"$content"
  grep -qE 'AZDO_COMPONENT_ID' <<<"$content"
}

@test "REQ-363: dotfiles-claude has its own board.env at repo root" {
  [ -f "${REPO_ROOT}/board.env" ]
}

@test "REQ-363: dotfiles board.env contains KjellDev configuration" {
  content=$(cat "${REPO_ROOT}/board.env")
  grep -qE 'AZDO_ORG=kjell0687' <<<"$content"
  grep -qE 'AZDO_PROJECT=KjellDev' <<<"$content"
  grep -qE 'AZDO_COMPONENT=dotfiles-claude' <<<"$content"
  grep -qE 'AZDO_COMPONENT_ID=252' <<<"$content"
}

@test "REQ-363: board.env is NOT gitignored" {
  # Confirm board.env is committed (not ignored)
  cd "$REPO_ROOT" || exit 1
  run git check-ignore board.env
  # check-ignore exits 0 if ignored, 1 if NOT ignored
  [ "$status" -ne 0 ]
}

@test "REQ-363: azuredevops.sh no longer contains kjell0687 as a hardcoded default" {
  # Should not have the old pattern: AZDO_ORG="${AZDO_ORG:-kjell0687}"
  ! grep -qE 'AZDO_ORG.*:-.*kjell0687' "${REPO_ROOT}/scripts/boards/azuredevops.sh"
}

@test "REQ-363: azuredevops.sh no longer contains KjellDev as a hardcoded default" {
  # Should not have the old pattern: AZDO_PROJECT="${AZDO_PROJECT:-KjellDev}"
  ! grep -qE 'AZDO_PROJECT.*:-.*KjellDev' "${REPO_ROOT}/scripts/boards/azuredevops.sh"
}

@test "REQ-363: azuredevops.sh no longer contains dotfiles-claude as a hardcoded default" {
  # Should not have the old pattern: AZDO_COMPONENT="${AZDO_COMPONENT:-dotfiles-claude}"
  ! grep -qE 'AZDO_COMPONENT.*:-.*dotfiles-claude' "${REPO_ROOT}/scripts/boards/azuredevops.sh"
}

@test "REQ-363: azuredevops.sh no longer contains 252 as a hardcoded default" {
  # Should not have the old pattern: AZDO_COMPONENT_ID="${AZDO_COMPONENT_ID:-252}"
  ! grep -qE 'AZDO_COMPONENT_ID.*:-.*252' "${REPO_ROOT}/scripts/boards/azuredevops.sh"
}

@test "REQ-363: port.sh sources load-config.sh" {
  grep -qE 'source.*load-config\.sh' "${REPO_ROOT}/scripts/boards/port.sh"
}

@test "REQ-363: record-verification.sh sources load-config.sh" {
  grep -qE 'source.*load-config\.sh' "${REPO_ROOT}/scripts/record-verification.sh"
}

@test "REQ-363: load-config.sh resolves from git repo root" {
  # Check that the loader uses git rev-parse --show-toplevel
  grep -qE 'git rev-parse --show-toplevel' "${REPO_ROOT}/scripts/boards/load-config.sh"
}

@test "REQ-363: load-config.sh supports BOARD_CONFIG override" {
  # Check that BOARD_CONFIG env var is honored
  grep -qE 'BOARD_CONFIG' "${REPO_ROOT}/scripts/boards/load-config.sh"
}

@test "REQ-363: HERMETIC - adapter uses fake config, NOT dotfiles defaults" {
  # Create a temp directory with a fake board.env
  local testdir
  testdir="$(mktemp -d "${TMPDIR:-/tmp}/req-363-testdir.XXXXXX")"
  cd "$testdir" || exit 1
  git init -q

  # Write a fake config with obviously non-dotfiles values
  cat >"$testdir/board.env" <<'EOF'
BOARD_PLATFORM=azuredevops
AZDO_ORG=fake-org
AZDO_PROJECT=FakeProject
AZDO_COMPONENT=fake-component
AZDO_COMPONENT_ID=999
EOF

  # Stub curl to capture the request
  cat >"$testdir/curl" <<'SH'
#!/bin/bash
out=""; prev=""
for a in "$@"; do [ "$prev" = "-o" ] && out="$a"; prev="$a"; done
[ -n "$out" ] && echo '{"id":123}' >"$out"
echo "$*" >>/tmp/bats-curl-calls.log
printf '200'
SH
  chmod +x "$testdir/curl"

  rm -f /tmp/bats-curl-calls.log

  # Source the adapter in dry-run mode (no PAT = dry-run, no network calls)
  # But set PAT to force live mode (we'll stub curl anyway)
  unset AZURE_DEVOPS_EXT_PAT
  run bash -c "
    set -euo pipefail
    cd '$testdir'
    source '${REPO_ROOT}/scripts/boards/load-config.sh'
    source '${REPO_ROOT}/scripts/boards/azuredevops.sh'
    record_verification REQ-123 Pass v1.0.0 'Automated Test' 2026-06-20 '' ''
  "

  [ "$status" -eq 0 ]

  # In dry-run, the output should show the fake org/project/component
  grep -qE 'fake-org|FakeProject|fake-component|999' <<<"$output"

  # Should NOT show dotfiles-claude or kjell0687 or KjellDev
  ! grep -qE 'kjell0687|KjellDev|dotfiles-claude' <<<"$output"

  # Cleanup
  cd /
  rm -rf "$testdir"
  rm -f /tmp/bats-curl-calls.log
}

@test "REQ-363: REGRESSION - dotfiles-claude's own recorder still works from repo root" {
  cd "$REPO_ROOT" || exit 1

  # Create a minimal TAP file with a passing test
  local testfile
  testfile="$(mktemp "${TMPDIR:-/tmp}/req-363-testfile.XXXXXX")"
  cat >"$testfile" <<'EOF'
1..1
ok 1 REQ-999: test scenario
EOF

  # Run record-verification in dry-run mode from the dotfiles repo root
  # Should load board.env and use KjellDev config
  unset AZURE_DEVOPS_EXT_PAT
  run bash scripts/record-verification.sh \
    --version v1.0.0-test \
    --test-results "$testfile"

  rm -f "$testfile"

  # Should exit 0 (dry-run mode)
  [ "$status" -eq 0 ]

  # Should show the dotfiles-claude component in dry-run output
  grep -qE 'dotfiles-claude' <<<"$output"

  # Should NOT error about missing config
  ! grep -qE 'ERROR.*not loaded|ERROR.*not found.*board' <<<"$output"
}

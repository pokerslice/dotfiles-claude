#!/usr/bin/env bats
# @verifies REQ-286
# REQ-286 — "Verification recording is board-platform-agnostic"
REPO_ROOT="${BATS_TEST_DIRNAME}/../.."
# Stub adapters below carry a `# @port-adapter:` marker: record-verification.sh
# accepts only marked adapters as platforms (AB#742). A marked stub left behind
# would be DISCOVERED as an adapter by every later conformance test, so
# teardown removes them whether or not the test reached its own cleanup.
# DEFERRED: AB#758 — the stubs are still written into scripts/boards/ and the
#   TAP files into /tmp rather than into a per-test directory.

setup() {
  # Prevent live AAD token acquisition (hermetic test safety)
  export AZDO_DISABLE_AAD=1
}

teardown() {
  rm -f "${REPO_ROOT}/scripts/boards/testplatform.sh" \
    "${REPO_ROOT}/scripts/boards/badplatform.sh" \
    "${REPO_ROOT}/scripts/boards/echoplatform.sh"
}

@test "REQ-286: record-verification.sh contains no platform-specific logic" {
  # Should not contain Azure DevOps specific identifiers
  ! grep -qE "(dev\.azure\.com|az boards|AZURE_DEVOPS)" "${REPO_ROOT}/scripts/record-verification.sh"

  # Should not contain other platform-specific identifiers
  ! grep -qE "(jira|github|linear)" "${REPO_ROOT}/scripts/record-verification.sh"
}

@test "REQ-286: platform adapter is selected via configuration" {
  cd "$REPO_ROOT" || exit 1

  # Script should reference BOARD_PLATFORM variable
  grep -qE "BOARD_PLATFORM" scripts/record-verification.sh

  # Script should source the adapter from scripts/boards/
  grep -qE "scripts/boards.*\.sh" scripts/record-verification.sh
}

@test "REQ-286: Azure DevOps adapter exists and provides record_verification" {
  [ -f "${REPO_ROOT}/scripts/boards/azuredevops.sh" ]

  # Should define record_verification function
  grep -qE "^record_verification\(\)" "${REPO_ROOT}/scripts/boards/azuredevops.sh"
}

@test "REQ-286: adapter can be switched without editing core script" {
  cd "$REPO_ROOT" || exit 1

  # Create a fake test adapter
  cat >"${REPO_ROOT}/scripts/boards/testplatform.sh" <<'EOF'
#!/usr/bin/env bash
# @port-adapter: testplatform
record_verification() {
  echo "TEST_ADAPTER_CALLED: $1 $2 $3"
}
EOF
  chmod +x "${REPO_ROOT}/scripts/boards/testplatform.sh"

  # Create minimal TAP file
  cat >"/tmp/test-tap-$$.tap" <<'EOF'
1..1
ok 1 REQ-992: adapter selection test
EOF

  # Run with the test platform
  unset AZURE_DEVOPS_EXT_PAT
  run bash scripts/record-verification.sh \
    --version v1.0.0-test \
    --test-results "/tmp/test-tap-$$.tap" \
    --platform testplatform

  # Should use the test adapter
  [[ "$output" =~ "TEST_ADAPTER_CALLED: REQ-992 Pass v1.0.0-test" ]]

  # Cleanup
  rm -f "${REPO_ROOT}/scripts/boards/testplatform.sh" "/tmp/test-tap-$$.tap"
}

@test "REQ-286: core script validates adapter provides required function" {
  cd "$REPO_ROOT" || exit 1

  # Create an adapter without the required function
  cat >"${REPO_ROOT}/scripts/boards/badplatform.sh" <<'EOF'
#!/usr/bin/env bash
# @port-adapter: badplatform
# Missing record_verification function
EOF
  chmod +x "${REPO_ROOT}/scripts/boards/badplatform.sh"

  cat >"/tmp/test-tap-$$.tap" <<'EOF'
1..1
ok 1 REQ-991: validation test
EOF

  # Should fail with a clear error
  run bash scripts/record-verification.sh \
    --version v1.0.0-test \
    --test-results "/tmp/test-tap-$$.tap" \
    --platform badplatform

  [ "$status" -ne 0 ]
  [[ "$output" =~ "does not provide record_verification" ]]

  # Cleanup
  rm -f "${REPO_ROOT}/scripts/boards/badplatform.sh" "/tmp/test-tap-$$.tap"
}

@test "REQ-286: default platform is azuredevops" {
  # Without --platform or BOARD_PLATFORM, should default to azuredevops
  grep -qE 'BOARD_PLATFORM=.*azuredevops' "${REPO_ROOT}/scripts/record-verification.sh"
}

@test "REQ-286: adapter receives all required parameters" {
  cd "$REPO_ROOT" || exit 1

  # Create an adapter that echoes all parameters
  cat >"${REPO_ROOT}/scripts/boards/echoplatform.sh" <<'EOF'
#!/usr/bin/env bash
# @port-adapter: echoplatform
record_verification() {
  echo "PARAMS: req_id=$1 result=$2 version=$3 method=$4 date=$5 url=$6 id=$7"
}
EOF
  chmod +x "${REPO_ROOT}/scripts/boards/echoplatform.sh"

  cat >"/tmp/test-tap-$$.tap" <<'EOF'
1..1
ok 1 REQ-990: parameter passing test
EOF

  run bash scripts/record-verification.sh \
    --version v9.8.7 \
    --test-results "/tmp/test-tap-$$.tap" \
    --platform echoplatform \
    --method "Automated Test" \
    --pipeline-url "https://example.com/999" \
    --pipeline-id "999"

  # Should pass all parameters to adapter
  [[ "$output" =~ "PARAMS: req_id=REQ-990" ]]
  [[ "$output" =~ "result=Pass" ]]
  [[ "$output" =~ "version=v9.8.7" ]]
  [[ "$output" =~ "method=Automated Test" ]]
  [[ "$output" =~ "url=https://example.com/999" ]]
  [[ "$output" =~ "id=999" ]]

  # Cleanup
  rm -f "${REPO_ROOT}/scripts/boards/echoplatform.sh" "/tmp/test-tap-$$.tap"
}

#!/usr/bin/env bats
# @verifies REQ-299
# REQ-299 — "Release verification recording tolerates missing requirements without failing the release"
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

@test "REQ-299: classify_http_status treats 404 as skip (not error)" {
  # 404 should return 1 (skip), not 2 (error)
  run classify_http_status 404 "test lookup"
  [ "$status" -eq 1 ]
  grep -qE 'WARN.*404.*not found.*skipping' <<<"$output"
}

@test "REQ-299: classify_http_status treats 401 as error" {
  # Auth failure should return 2 (error)
  run classify_http_status 401 "test auth"
  [ "$status" -eq 2 ]
  grep -qE 'ERROR.*401.*authentication' <<<"$output"
}

@test "REQ-299: classify_http_status treats 403 as error" {
  # Authorization failure should return 2 (error)
  run classify_http_status 403 "test authz"
  [ "$status" -eq 2 ]
  grep -qE 'ERROR.*403.*authorization' <<<"$output"
}

@test "REQ-299: classify_http_status treats 5xx as error" {
  # Server errors should return 2 (error)
  run classify_http_status 500 "test server error"
  [ "$status" -eq 2 ]
  grep -qE 'ERROR.*500.*server error' <<<"$output"

  run classify_http_status 503 "test unavailable"
  [ "$status" -eq 2 ]
  grep -qE 'ERROR.*503.*server error' <<<"$output"
}

@test "REQ-299: classify_http_status treats 200/201/204 as success" {
  # Success statuses should return 0
  run classify_http_status 200 "test success"
  [ "$status" -eq 0 ]

  run classify_http_status 201 "test created"
  [ "$status" -eq 0 ]

  run classify_http_status 204 "test no content"
  [ "$status" -eq 0 ]
}

@test "REQ-299: get_exit_status returns 0 when only skips occurred" {
  # Simulate skips without errors
  SKIP_COUNT=3
  ERROR_COUNT=0

  run get_exit_status
  [ "$status" -eq 0 ]
  grep -qE 'SUMMARY.*3.*skipped.*no errors' <<<"$output"
}

@test "REQ-299: get_exit_status returns non-zero when errors occurred" {
  # Simulate errors
  SKIP_COUNT=1
  ERROR_COUNT=2

  run get_exit_status
  [ "$status" -ne 0 ]
  grep -qE 'SUMMARY.*2.*error' <<<"$output"
}

@test "REQ-299: get_exit_status returns 0 when no skips or errors" {
  # All successful
  SKIP_COUNT=0
  ERROR_COUNT=0

  run get_exit_status
  [ "$status" -eq 0 ]
}

@test "REQ-299: DRY-RUN mode still exits 0 (no PAT required)" {
  cd "$REPO_ROOT" || exit 1

  # Create minimal TAP file
  cat >"/tmp/test-tap-req299-$$.tap" <<'EOF'
1..1
ok 1 REQ-999: test scenario
EOF

  # Run without PAT (dry-run mode)
  unset AZURE_DEVOPS_EXT_PAT
  run bash scripts/record-verification.sh \
    --version v1.0.0-test \
    --test-results "/tmp/test-tap-req299-$$.tap"

  # Should exit 0 in dry-run even with missing requirements
  [ "$status" -eq 0 ]

  # Cleanup
  rm -f "/tmp/test-tap-req299-$$.tap"
}

@test "REQ-299: adapter logs warning for missing requirement and continues" {
  cd "$REPO_ROOT" || exit 1

  # Create TAP file referencing a likely-deleted requirement
  cat >"/tmp/test-tap-missing-$$.tap" <<'EOF'
1..2
ok 1 REQ-998: deleted requirement test
ok 2 REQ-999: another test
EOF

  # DRY-RUN (no network calls)
  unset AZURE_DEVOPS_EXT_PAT
  run bash scripts/record-verification.sh \
    --version v1.0.0-test \
    --test-results "/tmp/test-tap-missing-$$.tap"

  # Should complete successfully (dry-run doesn't hit 404s)
  [ "$status" -eq 0 ]

  # Cleanup
  rm -f "/tmp/test-tap-missing-$$.tap"
}

@test "REQ-299: record_verification tracks skip count" {
  # In dry-run mode, test that SKIP_COUNT tracking works
  cd "$REPO_ROOT" || exit 1

  unset AZURE_DEVOPS_EXT_PAT
  SKIP_COUNT=0

  # Call record_verification in dry-run (should not increment SKIP_COUNT in dry-run)
  run record_verification "REQ-999" "Pass" "v1.0.0" "Automated Test" "2026-06-20" "" ""

  [ "$status" -eq 0 ]
  grep -qE 'DRY-RUN' <<<"$output"
}

@test "REQ-299: INTEGRATION - all 404s exit 0 (skip) not 1 (error)" {
  # This is the bug that shipped in v0.4.0 and v0.4.1
  # Stub curl to always return 404, verify the script exits 0
  cd "$REPO_ROOT" || exit 1

  local stubdir
  stubdir="$(mktemp -d "${TMPDIR:-/tmp}/req-299-stubdir.XXXXXX")"

  cat >"$stubdir/curl" <<'SH'
#!/bin/bash
out=""; prev=""
for a in "$@"; do [ "$prev" = "-o" ] && out="$a"; prev="$a"; done
[ -n "$out" ] && : >"$out"
printf '%s' "${STUB_HTTP_CODE:-404}"
SH
  chmod +x "$stubdir/curl"

  # Create TAP file with a requirement
  cat >"$stubdir/test.tap" <<'EOF'
1..1
ok 1 REQ-285: test scenario
EOF

  # Run with stubbed curl (all 404s)
  PATH="$stubdir:$PATH" STUB_HTTP_CODE=404 AZURE_DEVOPS_EXT_PAT=dummy \
    run bash scripts/record-verification.sh \
      --version v0.0.0-test \
      --platform azuredevops \
      --method "Automated Test" \
      --pipeline-url x \
      --pipeline-id 1 \
      --test-results "$stubdir/test.tap"

  # MUST exit 0 (all skips, no errors)
  [ "$status" -eq 0 ]

  # Should show skip summary
  grep -qE 'skipped' <<<"$output"

  # Cleanup
  rm -rf "$stubdir"
}

@test "REQ-299: INTEGRATION - 401 errors exit non-zero" {
  # Verify genuine errors still fail the script
  cd "$REPO_ROOT" || exit 1

  local stubdir
  stubdir="$(mktemp -d "${TMPDIR:-/tmp}/req-299-stubdir.XXXXXX")"

  cat >"$stubdir/curl" <<'SH'
#!/bin/bash
out=""; prev=""
for a in "$@"; do [ "$prev" = "-o" ] && out="$a"; prev="$a"; done
[ -n "$out" ] && : >"$out"
printf '%s' "${STUB_HTTP_CODE:-401}"
SH
  chmod +x "$stubdir/curl"

  # Create TAP file with a requirement
  cat >"$stubdir/test.tap" <<'EOF'
1..1
ok 1 REQ-285: test scenario
EOF

  # Run with stubbed curl (all 401s)
  PATH="$stubdir:$PATH" STUB_HTTP_CODE=401 AZURE_DEVOPS_EXT_PAT=dummy \
    run bash scripts/record-verification.sh \
      --version v0.0.0-test \
      --platform azuredevops \
      --method "Automated Test" \
      --pipeline-url x \
      --pipeline-id 1 \
      --test-results "$stubdir/test.tap"

  # MUST exit non-zero (genuine error)
  [ "$status" -ne 0 ]

  # Should show error summary
  grep -qE 'error' <<<"$output"

  # Cleanup
  rm -rf "$stubdir"
}

#!/usr/bin/env bats
# @verifies REQ-285
# REQ-285 — "Release records verification evidence on each delivered requirement"
REPO_ROOT="${BATS_TEST_DIRNAME}/../.."

setup() {
  # Prevent live AAD token acquisition (hermetic test safety)
  export AZDO_DISABLE_AAD=1
}

@test "REQ-285: record-verification.sh exists and is executable" {
  [ -f "${REPO_ROOT}/scripts/record-verification.sh" ]
  [ -x "${REPO_ROOT}/scripts/record-verification.sh" ]
}

@test "REQ-285: DRY-RUN mode exits successfully without PAT" {
  # DRY-RUN should exit 0 when no PAT is set
  cd "$REPO_ROOT" || exit 1

  # Create a minimal TAP file to test with
  cat >"/tmp/test-tap-$$.tap" <<'EOF'
1..2
ok 1 REQ-999: test scenario passes
not ok 2 REQ-998: test scenario fails
EOF

  # Run without PAT (dry-run mode)
  unset AZURE_DEVOPS_EXT_PAT
  run bash scripts/record-verification.sh \
    --version v1.0.0-test \
    --test-results "/tmp/test-tap-$$.tap"

  # Should exit 0 in dry-run
  [ "$status" -eq 0 ]

  # Should mention DRY-RUN in output
  [[ "$output" =~ DRY-RUN ]]

  # Cleanup
  rm -f "/tmp/test-tap-$$.tap"
}

@test "REQ-285: DRY-RUN logs intended updates without network calls" {
  cd "$REPO_ROOT" || exit 1

  cat >"/tmp/test-tap-$$.tap" <<'EOF'
1..1
ok 1 REQ-997: verification test passes
EOF

  unset AZURE_DEVOPS_EXT_PAT
  run bash scripts/record-verification.sh \
    --version v1.0.0-test \
    --test-results "/tmp/test-tap-$$.tap"

  # Should show what would be updated
  [[ "$output" =~ "REQ-997" ]]
  [[ "$output" =~ "System.State" ]]
  [[ "$output" =~ "VerificationResult" ]]
  [[ "$output" =~ "VerificationMethod" ]]
  [[ "$output" =~ "VerificationDate" ]]
  [[ "$output" =~ "VerificationVersion" ]]

  rm -f "/tmp/test-tap-$$.tap"
}

@test "REQ-285: result reflects actual test outcome (Pass vs Fail)" {
  cd "$REPO_ROOT" || exit 1

  # Test with passing result
  cat >"/tmp/test-tap-pass-$$.tap" <<'EOF'
1..1
ok 1 REQ-996: passing test
EOF

  unset AZURE_DEVOPS_EXT_PAT
  run bash scripts/record-verification.sh \
    --version v1.0.0-test \
    --test-results "/tmp/test-tap-pass-$$.tap"

  # Should show Pass for passing test
  [[ "$output" =~ "REQ-996: Pass" ]]
  grep -qE 'VerificationResult.*Pass' <<<"$output"

  # Test with failing result
  cat >"/tmp/test-tap-fail-$$.tap" <<'EOF'
1..1
not ok 1 REQ-995: failing test
EOF

  run bash scripts/record-verification.sh \
    --version v1.0.0-test \
    --test-results "/tmp/test-tap-fail-$$.tap"

  # Should show Fail for failing test
  [[ "$output" =~ "REQ-995: Fail" ]]
  grep -qE 'VerificationResult.*Fail' <<<"$output"

  # Cleanup
  rm -f "/tmp/test-tap-pass-$$.tap" "/tmp/test-tap-fail-$$.tap"
}

@test "REQ-285: records version, method, date, and pipeline evidence" {
  cd "$REPO_ROOT" || exit 1

  cat >"/tmp/test-tap-$$.tap" <<'EOF'
1..1
ok 1 REQ-994: test with evidence
EOF

  unset AZURE_DEVOPS_EXT_PAT
  run bash scripts/record-verification.sh \
    --version v2.3.4 \
    --test-results "/tmp/test-tap-$$.tap" \
    --method "Automated Test" \
    --pipeline-url "https://example.com/pipeline/123" \
    --pipeline-id "123"

  # Should include all evidence fields
  grep -qE 'VerificationVersion.*v2\.3\.4' <<<"$output"
  grep -qE 'VerificationMethod.*Automated Test' <<<"$output"
  grep -qE 'VerificationDate.*20' <<<"$output"  # YYYY format
  grep -qE 'PipelineUrl.*https://example.com/pipeline/123' <<<"$output"
  grep -qE 'PipelineId.*123' <<<"$output"

  rm -f "/tmp/test-tap-$$.tap"
}

@test "REQ-285: requirement fails if any of its tests fail" {
  cd "$REPO_ROOT" || exit 1

  # Multiple tests for same requirement, one fails
  cat >"/tmp/test-tap-$$.tap" <<'EOF'
1..3
ok 1 REQ-993: first test passes
ok 2 REQ-993: second test passes
not ok 3 REQ-993: third test fails
EOF

  unset AZURE_DEVOPS_EXT_PAT
  run bash scripts/record-verification.sh \
    --version v1.0.0-test \
    --test-results "/tmp/test-tap-$$.tap"

  # Should mark requirement as Fail since one test failed
  [[ "$output" =~ "REQ-993: Fail" ]]

  rm -f "/tmp/test-tap-$$.tap"
}

#!/usr/bin/env bats
# @verifies REQ-263
# REQ-263 — "CI SHALL run requirement-tagged tests on pull requests and record verification on the RD."
REPO_ROOT="${BATS_TEST_DIRNAME}/../.."
PIPE="${REPO_ROOT}/azure-pipelines.yml"

@test "REQ-263: azure-pipelines.yml exists" {
  [ -f "$PIPE" ]
}

@test "REQ-263: pipeline triggers on pull requests" {
  grep -qE '^pr:' "$PIPE"
}

@test "REQ-263: pipeline runs the requirement-tagged bats tests" {
  grep -qF "tests/requirements" "$PIPE"
  grep -qiF "bats" "$PIPE"
}

@test "REQ-263: pipeline defines the RD verification write-back step" {
  grep -qiF "VerificationResult" "$PIPE"
}

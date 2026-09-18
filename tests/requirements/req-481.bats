#!/usr/bin/env bats
# @verifies REQ-481
# REQ-481 — "Harness configuration is mechanically validated before it ships"
#
# Regression coverage for AB#519: a bats test named "REQ-509(a): ..." doesn't
# match record-verification.sh's TAP parser (which requires "REQ-NNN:" to be
# the test name's leading token), so a fully green 14-test suite silently
# recorded REQ-509 as Fail in the v0.28.2 release write-back. This locks in:
#   1. record-verification.sh's own contract — a conforming "REQ-NNN: ..."
#      name parses to Pass, and a requirement whose tests didn't run in the
#      supplied TAP output still correctly falls back to Fail (that fallback
#      is intentional and must not regress).
#   2. scripts/validate-config.sh mechanically rejects a nonconforming test
#      name before it ever reaches a release run.
REPO_ROOT="${BATS_TEST_DIRNAME}/../.."

setup() {
  export AZDO_DISABLE_AAD=1
  unset AZURE_DEVOPS_EXT_PAT
}

@test "REQ-481: record-verification.sh parses a conforming 'REQ-NNN: ...' test name to Pass" {
  cd "$REPO_ROOT" || exit 1
  local tap; tap="$(mktemp)"
  cat >"$tap" <<'EOF'
1..1
ok 1 REQ-509: (a) create_item with a spaced work-item type never puts a literal space in the request URL
EOF

  TEST_RESULTS_FILE="$tap" run bash scripts/record-verification.sh --version v1.0.0-test

  [ "$status" -eq 0 ]
  [[ "$output" =~ "REQ-509: Pass" ]]

  rm -f "$tap"
}

@test "REQ-481: record-verification.sh still falls back to Fail when a requirement's tests didn't run" {
  cd "$REPO_ROOT" || exit 1
  local tap; tap="$(mktemp)"
  # No REQ-509 line at all — simulates the "genuinely didn't run" case. The
  # fallback loop (harvesting @verifies annotations straight from the real
  # tests/requirements/*.bats files) must still mark it Fail; that fallback
  # is correct and is not the bug — the bug was in the test *names*.
  cat >"$tap" <<'EOF'
1..1
ok 1 REQ-1: unrelated test with no requirement suffix
EOF

  TEST_RESULTS_FILE="$tap" run bash scripts/record-verification.sh --version v1.0.0-test

  [ "$status" -eq 0 ]
  [[ "$output" =~ "REQ-509: Fail" ]]

  rm -f "$tap"
}

@test "REQ-481: validate-config.sh rejects a test name that references a requirement without a leading 'REQ-NNN:'" {
  cd "$REPO_ROOT" || exit 1
  local fixture_dir; fixture_dir="$(mktemp -d)"
  # Built via concatenation, not a literal heredoc: bats' own file loader
  # preprocesses any line that looks like "@test ..." wherever it appears in
  # the source file, including inside a heredoc, which would otherwise mangle
  # this fixture before it's ever written to disk.
  local at="@"
  {
    echo '#!/usr/bin/env bats'
    echo "${at}test \"REQ-1(a): a nonconforming name that record-verification.sh's parser can't see\" {"
    echo "  true"
    echo "}"
  } >"$fixture_dir/bad.bats"

  REQ_BATS_DIR="$fixture_dir" run bash scripts/validate-config.sh

  [ "$status" -ne 0 ]
  grep -qF 'REQ-1(a): a nonconforming name' <<<"$output"
  grep -qi "does not lead with 'REQ-NNN:'" <<<"$output"

  rm -rf "$fixture_dir"
}

@test "REQ-481: validate-config.sh accepts a conforming 'REQ-NNN: ...' test name" {
  cd "$REPO_ROOT" || exit 1
  local fixture_dir; fixture_dir="$(mktemp -d)"
  local at="@"
  {
    echo '#!/usr/bin/env bats'
    echo "${at}test \"REQ-1: (a) a conforming name\" {"
    echo "  true"
    echo "}"
  } >"$fixture_dir/good.bats"

  REQ_BATS_DIR="$fixture_dir" run bash scripts/validate-config.sh

  [ "$status" -eq 0 ]

  rm -rf "$fixture_dir"
}

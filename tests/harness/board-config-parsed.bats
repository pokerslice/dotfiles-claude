#!/usr/bin/env bats
# @verifies REQ-384
# AB#742 — board.env is parsed as data with a key allowlist, never sourced.
#
# scripts/boards/load-config.sh used to `source` board.env, so a `$(…)`, a
# backtick or a `; cmd` in a branch's board.env executed at the next board
# operation — before review, and before any check could look at it. These tests
# pin the replacement: the file is read as KEY=value data, only allowlisted keys
# are accepted, nothing is expanded, and any refusal returns 65 naming the line
# and assigns NOTHING. The injection tests assert the marker file is never
# created, which is the property that actually matters: a refusal that comes
# after the payload ran would be no defence at all.
#
# Hermetic: every test writes its own config under BATS_TEST_TMPDIR and points
# BOARD_CONFIG at it; no board is contacted.
bats_require_minimum_version 1.5.0

REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
LOADER="${REPO_ROOT}/scripts/boards/load-config.sh"

# Every key the loader accepts, plus the credential names a developer may have
# exported — none may leak into a test from the caller's shell.
_ALL_KEYS="BOARD_PLATFORM AZDO_ORG AZDO_PROJECT AZDO_COMPONENT AZDO_COMPONENT_ID
  AZDO_READY_TAG AZDO_DISABLE_AAD GITHUB_OWNER GITHUB_REPO GITHUB_PROJECT_NUMBER
  GITHUB_PROJECT_ID GH_FIELD_STATE_ID GH_FIELD_PRIORITY_ID GH_FIELD_SATISFIES_ID
  GH_FIELD_VERIFICATION_ID MOCK_BOARD_STATE BOARD_DRY_RUN OPERATOR_ID
  AZURE_DEVOPS_EXT_PAT GH_TOKEN GITHUB_TOKEN BOARD_CONFIG"

setup() {
  # shellcheck disable=SC2086
  unset $_ALL_KEYS
  CFG="${BATS_TEST_TMPDIR}/board.env"
  MARKER="${BATS_TEST_TMPDIR}/marker"
  cd "$BATS_TEST_TMPDIR" || exit 1
}

# load_cfg <file> [VAR=value ...] — source the loader in a clean bash with the
# given environment, then print every accepted key's resulting value.
load_cfg() {
  local file="$1"; shift
  run --separate-stderr env "$@" BOARD_CONFIG="$file" bash -c '
    source "$1" || exit $?
    for k in BOARD_PLATFORM AZDO_ORG AZDO_PROJECT AZDO_COMPONENT AZDO_COMPONENT_ID \
      AZDO_READY_TAG AZDO_DISABLE_AAD GITHUB_OWNER GITHUB_REPO GITHUB_PROJECT_NUMBER \
      GITHUB_PROJECT_ID GH_FIELD_STATE_ID GH_FIELD_PRIORITY_ID GH_FIELD_SATISFIES_ID \
      GH_FIELD_VERIFICATION_ID MOCK_BOARD_STATE BOARD_DRY_RUN OPERATOR_ID; do
      printf "%s=%s\n" "$k" "${!k:-}"
    done' _ "$LOADER"
}

# assert_refused <line-number> — the load returned 65 and named the line.
assert_refused() {
  [ "$status" -eq 65 ]
  [[ "$stderr" == *"line $1:"* ]]
}

# --- the injection payloads ---------------------------------------------------

@test "AB742: \$(touch marker) in a value is refused (65, names the line) and never executes" {
  printf 'BOARD_PLATFORM=mock\nMOCK_BOARD_STATE=$(touch %s)\n' "$MARKER" >"$CFG"
  load_cfg "$CFG"
  assert_refused 2
  [ ! -e "$MARKER" ]
}

@test "AB742: a backtick in a value is refused (65, names the line) and never executes" {
  printf 'BOARD_PLATFORM=mock\nAZDO_READY_TAG=`touch %s`\n' "$MARKER" >"$CFG"
  load_cfg "$CFG"
  assert_refused 2
  [ ! -e "$MARKER" ]
}

@test "AB742: '; cmd' after a value is refused (65, names the line) and never executes" {
  printf '# comment\n\nBOARD_PLATFORM=mock; touch %s\n' "$MARKER" >"$CFG"
  load_cfg "$CFG"
  assert_refused 3
  [ ! -e "$MARKER" ]
}

@test "AB742: the payload is refused in every quoting, and in the key position" {
  local payload
  for payload in "MOCK_BOARD_STATE=\"\$(touch $MARKER)\"" \
                 "MOCK_BOARD_STATE='\$(touch $MARKER)'" \
                 "MOCK_BOARD_STATE=\"x\`touch $MARKER\`\"" \
                 "MOCK_BOARD_STATE=x && touch $MARKER" \
                 "MOCK_BOARD_STATE=x | touch $MARKER" \
                 "MOCK_BOARD_STATE=x touch $MARKER" \
                 "touch $MARKER" \
                 "X\$(touch $MARKER)=1"; do
    printf 'BOARD_PLATFORM=mock\n%s\n' "$payload" >"$CFG"
    load_cfg "$CFG"
    [ "$status" -eq 65 ] || { echo "not refused: $payload (status $status)"; return 1; }
    [[ "$stderr" == *"line 2:"* ]]
    [ ! -e "$MARKER" ] || { echo "EXECUTED: $payload"; return 1; }
  done
}

@test "AB742: the payload never executes through the port either (end to end)" {
  printf 'BOARD_PLATFORM=mock\nMOCK_BOARD_STATE=$(touch %s)\n' "$MARKER" >"$CFG"
  run --separate-stderr env BOARD_CONFIG="$CFG" bash "${REPO_ROOT}/scripts/boards/port.sh" get_item 1
  [ "$status" -ne 0 ]
  [[ "$stderr" == *"line 2:"* ]]
  [ ! -e "$MARKER" ]
}

@test "AB742: a refused file assigns nothing — valid lines before the bad one are not loaded" {
  printf 'BOARD_PLATFORM=mock\nAZDO_READY_TAG=leaked\nOPERATOR_ID=$(id)\n' >"$CFG"
  # The loader turns on `set -e`, so capture its status with `||`.
  run --separate-stderr env BOARD_CONFIG="$CFG" bash -c '
    rc=0; source "$1" || rc=$?
    echo "rc=$rc P=${BOARD_PLATFORM:-} R=${AZDO_READY_TAG:-}"' _ "$LOADER"
  [ "$output" = "rc=65 P= R=" ]
}

# --- the allowlist ------------------------------------------------------------

@test "AB742: an unknown key is refused (65), naming the key and the line" {
  printf 'BOARD_PLATFORM=mock\nPATH=/tmp/evil\n' >"$CFG"
  load_cfg "$CFG"
  assert_refused 2
  [[ "$stderr" == *"unknown key 'PATH'"* ]]
}

@test "AB742: credential-shaped keys are refused specifically, and their value is never echoed" {
  local key
  for key in AZURE_DEVOPS_EXT_PAT AZURE_DEVOPS_PAT GH_TOKEN GITHUB_TOKEN AZURE_CLIENT_SECRET BOARD_PASSWORD; do
    printf 'BOARD_PLATFORM=mock\n%s=s3cr3t-value-742\n' "$key" >"$CFG"
    load_cfg "$CFG"
    assert_refused 2
    [[ "$stderr" == *"must never carry a credential"* ]] || { echo "$key: $stderr"; return 1; }
    [[ "$stderr" != *"s3cr3t-value-742"* ]]
  done
}

@test "AB742: a line that is not KEY=value, or whose key is not an identifier, is refused" {
  local line
  for line in "just some words" "AZDO_ORG =spaced" "1KEY=x" "export AZDO_ORG"; do
    printf 'BOARD_PLATFORM=mock\n%s\n' "$line" >"$CFG"
    load_cfg "$CFG"
    [ "$status" -eq 65 ] || { echo "not refused: $line"; return 1; }
    [[ "$stderr" == *"line 2:"* ]]
  done
}

# --- values are literal, never expanded ---------------------------------------

@test "AB742: a single-quoted \$HOME stays literal; double-quoted or unquoted \$ is refused, not expanded" {
  printf "BOARD_PLATFORM=mock\nMOCK_BOARD_STATE='\$HOME/board.json'\n" >"$CFG"
  load_cfg "$CFG"
  [ "$status" -eq 0 ]
  [[ "$output" == *'MOCK_BOARD_STATE=$HOME/board.json'* ]]

  printf 'BOARD_PLATFORM=mock\nMOCK_BOARD_STATE="$HOME/board.json"\n' >"$CFG"
  load_cfg "$CFG"
  assert_refused 2

  printf 'BOARD_PLATFORM=mock\nMOCK_BOARD_STATE=${HOME}/board.json\n' >"$CFG"
  load_cfg "$CFG"
  assert_refused 2

  printf 'BOARD_PLATFORM=mock\nMOCK_BOARD_STATE=~/board.json\n' >"$CFG"
  load_cfg "$CFG"
  assert_refused 2
}

@test "AB742: quotes are stripped, trailing comments dropped, export/declare -x and CRLF accepted" {
  printf '%s\r\n' \
    'export BOARD_PLATFORM=azuredevops' \
    'declare -x AZDO_ORG="my-org"   # the org' \
    "AZDO_PROJECT='My Project'" \
    'AZDO_COMPONENT=comp-1 # trailing comment' \
    'AZDO_COMPONENT_ID=42' \
    'OPERATOR_ID="Jane Doe <jane@example.invalid>"' >"$CFG"
  load_cfg "$CFG"
  [ "$status" -eq 0 ]
  [[ "$output" == *$'BOARD_PLATFORM=azuredevops\n'* ]]
  [[ "$output" == *$'AZDO_ORG=my-org\n'* ]]
  [[ "$output" == *$'AZDO_PROJECT=My Project\n'* ]]
  [[ "$output" == *$'AZDO_COMPONENT=comp-1\n'* ]]
  [[ "$output" == *$'AZDO_COMPONENT_ID=42\n'* ]]
  [[ "$output" == *'OPERATOR_ID=Jane Doe <jane@example.invalid>'* ]]
}

@test "AB742: a repeated key resolves last-assignment-wins, as sourcing did" {
  printf 'BOARD_PLATFORM=mock\nMOCK_BOARD_STATE=/first\nMOCK_BOARD_STATE=/second\n' >"$CFG"
  load_cfg "$CFG"
  [ "$status" -eq 0 ]
  [[ "$output" == *'MOCK_BOARD_STATE=/second'* ]]
}

@test "AB742: the loader leaves no temporaries or helper functions behind, on success or refusal" {
  printf 'BOARD_PLATFORM=mock\n' >"$CFG"
  run env BOARD_CONFIG="$CFG" bash -c 'source "$1"; compgen -v | grep -iE "^_board_cfg|^_BOARD_ALLOWED" || true; declare -F _board_cfg_refuse || true' _ "$LOADER"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  printf 'BOARD_PLATFORM=mock\nNOPE=1\n' >"$CFG"
  run env BOARD_CONFIG="$CFG" bash -c 'source "$1" 2>/dev/null || true; compgen -v | grep -iE "^_board_cfg|^_BOARD_ALLOWED" || true; declare -F _board_cfg_refuse || true' _ "$LOADER"
  [ -z "$output" ]
}

# --- every legitimate board.env still loads -----------------------------------

@test "AB742: every templates/board.env*.example and the repo's own board.env load" {
  local f n=0
  for f in "${REPO_ROOT}"/templates/board.env*.example "${REPO_ROOT}/board.env"; do
    [ -e "$f" ] || continue
    load_cfg "$f"
    [ "$status" -eq 0 ] || { echo "$f failed to load: $stderr"; return 1; }
    n=$((n + 1))
  done
  [ "$n" -ge 4 ]
}

@test "AB742: every key the configuration contract declares, required and optional, is accepted" {
  # shellcheck source=/dev/null
  source "${REPO_ROOT}/scripts/boards/contract.sh"
  local platform key n=0
  while IFS= read -r platform; do
    : >"$CFG"
    echo "BOARD_PLATFORM=$platform" >>"$CFG"
    while IFS= read -r key; do
      [ -n "$key" ] || continue
      echo "${key}=placeholder-1" >>"$CFG"
      n=$((n + 1))
    done < <(board_contract_config_keys "$platform" required; board_contract_config_keys "$platform" optional)
    load_cfg "$CFG"
    [ "$status" -eq 0 ] || { echo "$platform: $stderr"; return 1; }
  done < <(board_contract_platforms)
  [ "$n" -ge 10 ]
}

@test "AB742: the drain smoke fixture's board.env (OPERATOR_ID) loads" {
  # home/skills/drain/references/smoke.md § 1 writes exactly this shape.
  printf 'BOARD_PLATFORM=mock\nOPERATOR_ID=%s\n' "smoke@example.invalid" >"$CFG"
  load_cfg "$CFG"
  [ "$status" -eq 0 ]
  [[ "$output" == *'OPERATOR_ID=smoke@example.invalid'* ]]
}

# --- precedence -----------------------------------------------------------------

@test "AB742: a pre-set environment variable still wins over the file" {
  printf 'BOARD_PLATFORM=azuredevops\nAZDO_ORG=file-org\nAZDO_PROJECT=file-proj\nAZDO_COMPONENT=c\nAZDO_COMPONENT_ID=1\n' >"$CFG"
  load_cfg "$CFG" AZDO_ORG=env-org
  [ "$status" -eq 0 ]
  [[ "$output" == *$'AZDO_ORG=env-org\n'* ]]
  [[ "$output" == *$'AZDO_PROJECT=file-proj\n'* ]]
}

@test "AB742: precedence holds for every accepted key — a board.env cannot clear an operator's BOARD_DRY_RUN=1" {
  printf 'BOARD_PLATFORM=mock\nBOARD_DRY_RUN=0\nAZDO_READY_TAG=file-tag\n' >"$CFG"
  load_cfg "$CFG" BOARD_DRY_RUN=1 AZDO_READY_TAG=env-tag
  [ "$status" -eq 0 ]
  [[ "$output" == *$'BOARD_DRY_RUN=1\n'* ]]
  [[ "$output" == *$'AZDO_READY_TAG=env-tag\n'* ]]
}

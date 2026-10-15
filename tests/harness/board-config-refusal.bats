#!/usr/bin/env bats
# @verifies REQ-384
# AB#742 — an unauthorized change to board.env is DETECTED and refused before it
# can influence behaviour.
#
# scripts/boards/load-config.sh used to `source` board.env, so a `$(…)`, a
# backtick or a `; cmd` in a branch's board.env executed at the next board
# operation, before review. And two values selected code or a write target:
# BOARD_PLATFORM chose the file port.sh sources, MOCK_BOARD_STATE the file the
# mock board writes. Every test here plants such a change and asserts it is
# refused (exit 65, naming the line) and that its effect never happens — the
# marker file is never created, the outside file never written. A refusal that
# came after the payload ran would be no defence at all.
#
# Only refusal/detection tests live here. The accept path, compatibility,
# precedence and hygiene tests are in board-config-parsed.bats.
#
# Hermetic: every test writes its own config under BATS_TEST_TMPDIR and points
# BOARD_CONFIG at it; no board is contacted.
bats_require_minimum_version 1.5.0

REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
LOADER="${REPO_ROOT}/scripts/boards/load-config.sh"
PORT="${REPO_ROOT}/scripts/boards/port.sh"

_ALL_KEYS="BOARD_PLATFORM AZDO_ORG AZDO_PROJECT AZDO_COMPONENT AZDO_COMPONENT_ID
  AZDO_READY_TAG AZDO_DISABLE_AAD GITHUB_OWNER GITHUB_REPO GITHUB_PROJECT_NUMBER
  GITHUB_PROJECT_ID GH_FIELD_STATE_ID GH_FIELD_PRIORITY_ID GH_FIELD_SATISFIES_ID
  GH_FIELD_VERIFICATION_ID MOCK_BOARD_STATE BOARD_DRY_RUN OPERATOR_ID
  AZURE_DEVOPS_EXT_PAT GH_TOKEN GITHUB_TOKEN BOARD_CONFIG BOARD_PROFILE"

setup() {
  # shellcheck disable=SC2086
  unset $_ALL_KEYS
  CFG="${BATS_TEST_TMPDIR}/board.env"
  MARKER="${BATS_TEST_TMPDIR}/marker"
  cd "$BATS_TEST_TMPDIR" || exit 1
}

# load_cfg <file> [VAR=value ...] — source the loader in a clean bash.
load_cfg() {
  local file="$1"; shift
  run --separate-stderr env "$@" BOARD_CONFIG="$file" bash -c 'source "$1"' _ "$LOADER"
}

# assert_refused <line-number> — the load returned 65 and named the line.
assert_refused() {
  [ "$status" -eq 65 ] || { echo "status $status, stderr: $stderr"; return 1; }
  [[ "$stderr" == *"line $1:"* ]] || { echo "line $1 not named: $stderr"; return 1; }
}

# evil_adapter — a script that would create the marker if it were ever sourced,
# carrying a valid adapter marker so only the path check can stop it. Prints a
# BOARD_PLATFORM value that, interpolated into scripts/boards/<value>.sh,
# reaches it by traversal.
evil_adapter() {
  printf '#!/usr/bin/env bash\n# @port-adapter: evil\ntouch "%s"\n' "$MARKER" >"${BATS_TEST_TMPDIR}/evil.sh"
  local up="" i
  for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do up="${up}../"; done
  printf '%s%s/evil' "$up" "${BATS_TEST_TMPDIR#/}"
}

# --- code-execution payloads -----------------------------------------------------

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

@test "AB742: the payload is refused in every quoting, after a closing quote, and in the key position" {
  local payload
  for payload in "MOCK_BOARD_STATE=\"\$(touch $MARKER)\"" \
                 "MOCK_BOARD_STATE='\$(touch $MARKER)'" \
                 "MOCK_BOARD_STATE=\"x\`touch $MARKER\`\"" \
                 "MOCK_BOARD_STATE='x';touch $MARKER" \
                 "MOCK_BOARD_STATE='x' && touch $MARKER" \
                 "MOCK_BOARD_STATE=x && touch $MARKER" \
                 "MOCK_BOARD_STATE=x | touch $MARKER" \
                 "MOCK_BOARD_STATE=x touch $MARKER" \
                 "MOCK_BOARD_STATE=\$(touch $MARKER) # trailing comment" \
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
  run --separate-stderr env BOARD_CONFIG="$CFG" bash "$PORT" get_item 1
  [ "$status" -eq 65 ]
  [[ "$stderr" == *"line 2:"* ]]
  [ ! -e "$MARKER" ]
}

@test "AB742: a refused board.env makes port.sh claim_item exit 65 — never 1, which a drain reads as skip" {
  printf 'BOARD_PLATFORM=mock\nAZDO_READY_TAG=`id`\n' >"$CFG"
  run --separate-stderr env BOARD_CONFIG="$CFG" bash "$PORT" claim_item 1 someone@example.invalid
  [ "$status" -eq 65 ]
  [[ "$stderr" == *"line 2:"* ]]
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
  for line in "just some words" "AZDO_ORG =spaced" "1KEY=x" "export AZDO_ORG" "AZDO_ORG+=x"; do
    printf 'BOARD_PLATFORM=mock\n%s\n' "$line" >"$CFG"
    load_cfg "$CFG"
    [ "$status" -eq 65 ] || { echo "not refused: $line"; return 1; }
    [[ "$stderr" == *"line 2:"* ]]
  done
}

# --- spellings the shell would read differently -----------------------------------

@test "AB742: \$ outside single quotes, and a ~ the shell would expand, are refused rather than taken literally" {
  local v
  for v in '"$HOME/board.json"' '${HOME}/board.json' '$HOME' '~/board.json' 'a:~/x' '"a\b"'; do
    printf 'BOARD_PLATFORM=mock\nAZDO_READY_TAG=%s\n' "$v" >"$CFG"
    load_cfg "$CFG"
    assert_refused 2 || { echo "value: $v"; return 1; }
  done
}

@test "AB742: an unterminated quote, or text after a closing quote, is refused" {
  local v
  for v in "'abc" '"abc' '"x"#c' "'x'#c" '"x" y' "'a''b'" '"x"y'; do
    printf 'BOARD_PLATFORM=mock\nAZDO_READY_TAG=%s\n' "$v" >"$CFG"
    load_cfg "$CFG"
    assert_refused 2 || { echo "value: $v"; return 1; }
  done
}

# --- byte level -------------------------------------------------------------------

@test "AB742: invalid UTF-8 in front of a \$ does not slip the refusal (UTF-8 locale)" {
  printf 'BOARD_PLATFORM=mock\nAZDO_READY_TAG=\303$x\n' >"$CFG"
  load_cfg "$CFG" LC_ALL=en_US.UTF-8
  assert_refused 2
  printf 'BOARD_PLATFORM=mock\nAZDO_READY_TAG="\377$HOME"\n' >"$CFG"
  load_cfg "$CFG" LC_ALL=en_US.UTF-8
  assert_refused 2
}

@test "AB742: a NUL byte, an ESC in a single-quoted value, or a mid-line CR is refused" {
  printf 'BOARD_PLATFORM=mock\nAZDO_READY_TAG=ab\000$(touch %s)\n' "$MARKER" >"$CFG"
  load_cfg "$CFG"
  assert_refused 2
  [ ! -e "$MARKER" ]

  printf "BOARD_PLATFORM=mock\nAZDO_READY_TAG='a\033[31mb'\n" >"$CFG"
  load_cfg "$CFG"
  assert_refused 2

  printf 'BOARD_PLATFORM=mock\nAZDO_READY_TAG=a\rb\n' >"$CFG"
  load_cfg "$CFG"
  assert_refused 2
}

# --- values that select code: BOARD_PLATFORM ---------------------------------------

@test "AB742: a BOARD_PLATFORM path in board.env is refused by the loader (65, names the line)" {
  local trav; trav="$(evil_adapter)"
  printf 'BOARD_PLATFORM=%s\n' "$trav" >"$CFG"
  load_cfg "$CFG"
  assert_refused 1
  [ ! -e "$MARKER" ]
}

@test "AB742: a BOARD_PLATFORM path in board.env never reaches the port's source (end to end)" {
  local trav; trav="$(evil_adapter)"
  printf 'BOARD_PLATFORM=%s\n' "$trav" >"$CFG"
  run --separate-stderr env BOARD_CONFIG="$CFG" bash "$PORT" get_item 1
  [ "$status" -eq 65 ]
  [ ! -e "$MARKER" ]
}

@test "AB742: port.sh refuses a BOARD_PLATFORM path from the ENVIRONMENT (65) and never sources it" {
  local trav; trav="$(evil_adapter)"
  printf 'BOARD_PLATFORM=mock\n' >"$CFG"
  run --separate-stderr env BOARD_PLATFORM="$trav" BOARD_CONFIG="$CFG" bash "$PORT" get_item 1
  [ "$status" -eq 65 ]
  [[ "$stderr" == *"not a valid platform name"* ]]
  [ ! -e "$MARKER" ]

  # ...and a newline cannot smuggle a path past the check on another line.
  run --separate-stderr env BOARD_PLATFORM="mock
${trav}" BOARD_CONFIG="$CFG" bash "$PORT" get_item 1
  [ "$status" -eq 65 ]
  [ ! -e "$MARKER" ]
}

@test "AB742: port.sh selects only a marked adapter — never port.sh's own helpers, never a symlink" {
  printf 'BOARD_PLATFORM=mock\n' >"$CFG"
  local p
  for p in load-config contract load-process check-board-readiness; do
    run --separate-stderr env BOARD_PLATFORM="$p" BOARD_CONFIG="$CFG" bash "$PORT" get_item 1
    [ "$status" -eq 65 ] || { echo "$p selected (status $status)"; return 1; }
    [[ "$stderr" == *"Board adapter not found"* ]]
  done

  # A symlinked "adapter" carrying a valid marker is not an adapter.
  local dst="${BATS_TEST_TMPDIR}/boards"
  mkdir -p "$dst"
  cp "${REPO_ROOT}"/scripts/boards/*.sh "${REPO_ROOT}"/scripts/boards/*.json "$dst/"
  evil_adapter >/dev/null
  ln -s "${BATS_TEST_TMPDIR}/evil.sh" "$dst/evil.sh"
  run --separate-stderr env BOARD_PLATFORM=evil BOARD_CONFIG="$CFG" bash "$dst/port.sh" get_item 1
  [ "$status" -eq 65 ]
  [ ! -e "$MARKER" ]
}

@test "AB742: record-verification.sh refuses a BOARD_PLATFORM path from --platform or the environment (65)" {
  local trav; trav="$(evil_adapter)"
  printf 'BOARD_PLATFORM=mock\n' >"$CFG"
  printf '1..1\nok 1 REQ-992: adapter selection test\n' >"${BATS_TEST_TMPDIR}/t.tap"

  run --separate-stderr env BOARD_CONFIG="$CFG" bash "${REPO_ROOT}/scripts/record-verification.sh" \
    --version v0.0.0-test --test-results "${BATS_TEST_TMPDIR}/t.tap" --platform "$trav"
  [ "$status" -eq 65 ]
  [ ! -e "$MARKER" ]

  run --separate-stderr env BOARD_PLATFORM="$trav" BOARD_CONFIG="$CFG" bash "${REPO_ROOT}/scripts/record-verification.sh" \
    --version v0.0.0-test --test-results "${BATS_TEST_TMPDIR}/t.tap"
  [ "$status" -eq 65 ]
  [ ! -e "$MARKER" ]
}

# --- values that select a write target: MOCK_BOARD_STATE ---------------------------

@test "AB742: MOCK_BOARD_STATE in board.env may not be absolute, contain '..', or pass a symlink" {
  local v
  for v in "${BATS_TEST_TMPDIR}/outside.json" "../outside.json" "a/../../outside.json" "~/outside.json"; do
    printf 'BOARD_PLATFORM=mock\nMOCK_BOARD_STATE=%s\n' "$v" >"$CFG"
    load_cfg "$CFG"
    assert_refused 2 || { echo "value: $v"; return 1; }
  done

  mkdir -p "${BATS_TEST_TMPDIR}/elsewhere"
  ln -s "${BATS_TEST_TMPDIR}/elsewhere" "${BATS_TEST_TMPDIR}/link"
  printf 'BOARD_PLATFORM=mock\nMOCK_BOARD_STATE=link/board.json\n' >"$CFG"
  load_cfg "$CFG"
  assert_refused 2
}

@test "AB742: a board.env cannot make the mock board write outside its directory (end to end)" {
  local outside="${BATS_TEST_TMPDIR}/outside/board.json"
  mkdir -p "${BATS_TEST_TMPDIR}/outside" "${BATS_TEST_TMPDIR}/repo"
  printf 'BOARD_PLATFORM=mock\nMOCK_BOARD_STATE=%s\n' "$outside" >"${BATS_TEST_TMPDIR}/repo/board.env"
  local wit
  wit="$(jq -r '.workItemTypes.story' "${REPO_ROOT}/scripts/boards/default-process.json")"
  run --separate-stderr env BOARD_CONFIG="${BATS_TEST_TMPDIR}/repo/board.env" bash "$PORT" create_item "$wit" "AB742 escape"
  [ "$status" -eq 65 ]
  [ ! -e "$outside" ]
}

#!/usr/bin/env bats
# AB#742 — board.env parsing: the ACCEPT path, compatibility, precedence and
# hygiene of scripts/boards/load-config.sh.
#
# These tests pin what a legitimate board.env still does under the parser:
# every shipped template and fixture loads, values arrive literally, the
# environment wins, and the loader leaves nothing behind in the caller's shell.
# They are deliberately NOT requirement-tagged: they show the parser is
# compatible, not that an unauthorized change is detected. The refusal tests
# that do show that live in board-config-refusal.bats.
#
# Hermetic: every test writes its own config under BATS_TEST_TMPDIR.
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

# --- values arrive literally --------------------------------------------------

@test "AB742 accept: a single-quoted \$HOME stays literal" {
  printf "BOARD_PLATFORM=mock\nAZDO_READY_TAG='\$HOME-tag'\n" >"$CFG"
  load_cfg "$CFG"
  [ "$status" -eq 0 ]
  [[ "$output" == *'AZDO_READY_TAG=$HOME-tag'* ]]
}

@test "AB742 accept: quotes are stripped, trailing comments dropped, prefixes and CRLF accepted" {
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

@test "AB742 accept: a ; or \$( inside a trailing comment is not part of the value" {
  printf 'BOARD_PLATFORM=mock\nAZDO_READY_TAG=agent-ops # tags; see docs $(x)\nOPERATOR_ID="a@b.invalid"\t# who; claims\n' >"$CFG"
  load_cfg "$CFG"
  [ "$status" -eq 0 ]
  [[ "$output" == *$'AZDO_READY_TAG=agent-ops\n'* ]]
  [[ "$output" == *$'\nOPERATOR_ID=a@b.invalid' ]]
}

@test "AB742 accept: a # with no whitespace before it is part of an unquoted value, as in the shell" {
  printf 'BOARD_PLATFORM=mock\nAZDO_READY_TAG=a#b\n' >"$CFG"
  load_cfg "$CFG"
  [ "$status" -eq 0 ]
  [[ "$output" == *$'AZDO_READY_TAG=a#b\n'* ]]
}

@test "AB742 accept: readonly / export prefixes are accepted but are no-ops (documented)" {
  printf 'BOARD_PLATFORM=mock\nreadonly AZDO_READY_TAG=ro\nexport OPERATOR_ID=ex\n' >"$CFG"
  run --separate-stderr env BOARD_CONFIG="$CFG" bash -c '
    source "$1"
    AZDO_READY_TAG=changed && echo "writable=$AZDO_READY_TAG"
    bash -c "echo exported=\${OPERATOR_ID:-no}"' _ "$LOADER"
  [ "$status" -eq 0 ]
  [[ "$output" == *"writable=changed"* ]]
  [[ "$output" == *"exported=no"* ]]
}

@test "AB742 accept: a repeated key resolves last-assignment-wins, as sourcing did" {
  printf 'BOARD_PLATFORM=mock\nAZDO_READY_TAG=first\nAZDO_READY_TAG=second\n' >"$CFG"
  load_cfg "$CFG"
  [ "$status" -eq 0 ]
  [[ "$output" == *$'AZDO_READY_TAG=second\n'* ]]
}

@test "AB742 accept: a relative MOCK_BOARD_STATE resolves against the board.env's directory, not the cwd" {
  mkdir -p "${BATS_TEST_TMPDIR}/repo" "${BATS_TEST_TMPDIR}/elsewhere"
  printf 'BOARD_PLATFORM=mock\nMOCK_BOARD_STATE=.claude/scratch.json\n' >"${BATS_TEST_TMPDIR}/repo/board.env"
  cd "${BATS_TEST_TMPDIR}/elsewhere" || return 1
  load_cfg "${BATS_TEST_TMPDIR}/repo/board.env"
  [ "$status" -eq 0 ]
  local dir; dir="$(cd "${BATS_TEST_TMPDIR}/repo" && pwd -P)"
  [[ "$output" == *"MOCK_BOARD_STATE=${dir}/.claude/scratch.json"* ]]
}

@test "AB742 accept: an absolute MOCK_BOARD_STATE from the environment is the operator's and is untouched" {
  printf 'BOARD_PLATFORM=mock\n' >"$CFG"
  load_cfg "$CFG" MOCK_BOARD_STATE=/somewhere/else/board.json
  [ "$status" -eq 0 ]
  [[ "$output" == *$'MOCK_BOARD_STATE=/somewhere/else/board.json\n'* ]]
}

@test "AB742 accept: an environment-only key in board.env is refused with a hint to export it" {
  printf 'BOARD_PLATFORM=mock\nBOARD_PROFILE=x.json\n' >"$CFG"
  load_cfg "$CFG"
  [ "$status" -eq 65 ]
  [[ "$stderr" == *"environment variable, not a board.env key"* ]]
}

# --- every legitimate board.env still loads -----------------------------------

@test "AB742 compat: every templates/board.env*.example and the repo's own board.env load" {
  local f n=0
  for f in "${REPO_ROOT}"/templates/board.env*.example "${REPO_ROOT}/board.env"; do
    [ -e "$f" ] || continue
    load_cfg "$f"
    [ "$status" -eq 0 ] || { echo "$f failed to load: $stderr"; return 1; }
    n=$((n + 1))
  done
  [ "$n" -ge 4 ]
}

@test "AB742 compat: every key the configuration contract declares, required and optional, is accepted" {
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

@test "AB742 compat: the drain smoke fixture's board.env (OPERATOR_ID) loads" {
  # home/skills/drain/references/smoke.md § 1 writes exactly this shape.
  printf 'BOARD_PLATFORM=mock\nOPERATOR_ID=%s\n' "smoke@example.invalid" >"$CFG"
  load_cfg "$CFG"
  [ "$status" -eq 0 ]
  [[ "$output" == *'OPERATOR_ID=smoke@example.invalid'* ]]
}

@test "AB742 compat: a missing board.env makes port.sh exit 65, not 1 (DECLINED)" {
  run --separate-stderr env BOARD_CONFIG="${BATS_TEST_TMPDIR}/absent.env" bash "$PORT" get_item 1
  [ "$status" -eq 65 ]
  [[ "$stderr" == *"not found"* ]]
}

# --- precedence -----------------------------------------------------------------

@test "AB742 precedence: a pre-set environment variable still wins over the file" {
  printf 'BOARD_PLATFORM=azuredevops\nAZDO_ORG=file-org\nAZDO_PROJECT=file-proj\nAZDO_COMPONENT=c\nAZDO_COMPONENT_ID=1\n' >"$CFG"
  load_cfg "$CFG" AZDO_ORG=env-org
  [ "$status" -eq 0 ]
  [[ "$output" == *$'AZDO_ORG=env-org\n'* ]]
  [[ "$output" == *$'AZDO_PROJECT=file-proj\n'* ]]
}

@test "AB742 precedence: holds for every accepted key — a board.env cannot clear an operator's BOARD_DRY_RUN=1" {
  printf 'BOARD_PLATFORM=mock\nBOARD_DRY_RUN=0\nAZDO_READY_TAG=file-tag\n' >"$CFG"
  load_cfg "$CFG" BOARD_DRY_RUN=1 AZDO_READY_TAG=env-tag
  [ "$status" -eq 0 ]
  [[ "$output" == *$'BOARD_DRY_RUN=1\n'* ]]
  [[ "$output" == *$'AZDO_READY_TAG=env-tag\n'* ]]
}

@test "AB742 precedence: re-sourcing with a different BOARD_CONFIG keeps the first load's values (documented)" {
  printf 'BOARD_PLATFORM=mock\nAZDO_READY_TAG=one\n' >"${BATS_TEST_TMPDIR}/one.env"
  printf 'BOARD_PLATFORM=mock\nAZDO_READY_TAG=two\n' >"${BATS_TEST_TMPDIR}/two.env"
  run --separate-stderr bash -c '
    BOARD_CONFIG="$2" source "$1"
    BOARD_CONFIG="$3" source "$1"
    echo "tag=$AZDO_READY_TAG"' _ "$LOADER" "${BATS_TEST_TMPDIR}/one.env" "${BATS_TEST_TMPDIR}/two.env"
  [ "$status" -eq 0 ]
  [ "$output" = "tag=one" ]
}

# --- hygiene ----------------------------------------------------------------------

# loader_footprint <file> [LC_ALL value or "unset"] — source the loader into a
# shell and print every variable and function name it introduced, plus LC_ALL
# afterwards. The baseline is taken with every name the probe itself uses
# already declared, so nothing but the loader's own residue can appear.
loader_footprint() {
  run --separate-stderr env BOARD_CONFIG="$1" bash -c '
    if [ "$2" = unset ]; then unset LC_ALL; else export LC_ALL="$2"; fi
    bv=""; bf=""; av=""; af=""; rc=0
    bv="$(compgen -v | LC_ALL=C sort)"; bf="$(declare -F | LC_ALL=C sort)"
    source "$1" || rc=$?
    av="$(compgen -v | LC_ALL=C sort)"; af="$(declare -F | LC_ALL=C sort)"
    echo "rc=$rc"
    echo "LC_ALL=${LC_ALL-<unset>}"
    LC_ALL=C comm -13 <(printf "%s\n" "$bv") <(printf "%s\n" "$av") | sed "s/^/var:/"
    LC_ALL=C comm -13 <(printf "%s\n" "$bf") <(printf "%s\n" "$af") | sed "s/^/fn:/"' _ "$LOADER" "${2:-unset}"
}

@test "AB742 hygiene: on success the loader adds only the configuration keys it assigned, and restores the locale" {
  printf 'BOARD_PLATFORM=azuredevops\nAZDO_ORG=o\nAZDO_PROJECT=p\nAZDO_COMPONENT=c\nAZDO_COMPONENT_ID=1\nAZDO_READY_TAG=t\n' >"$CFG"
  loader_footprint "$CFG" unset
  [ "$status" -eq 0 ]
  local expected
  expected="$(printf '%s\n' rc=0 'LC_ALL=<unset>' var:AZDO_COMPONENT var:AZDO_COMPONENT_ID var:AZDO_ORG var:AZDO_PROJECT var:AZDO_READY_TAG var:BOARD_PLATFORM)"
  [ "$output" = "$expected" ] || { echo "got:"; echo "$output"; return 1; }

  loader_footprint "$CFG" en_US.UTF-8
  [[ "$output" == *$'\nLC_ALL=en_US.UTF-8\n'* ]]
}

@test "AB742 hygiene: on refusal and on a missing file the loader leaves nothing at all behind" {
  printf 'BOARD_PLATFORM=mock\nNOPE=1\n' >"$CFG"
  loader_footprint "$CFG" unset
  [ "$output" = "$(printf '%s\n' rc=65 'LC_ALL=<unset>')" ] || { echo "$output"; return 1; }

  loader_footprint "${BATS_TEST_TMPDIR}/absent.env" unset
  [ "$output" = "$(printf '%s\n' rc=1 'LC_ALL=<unset>')" ] || { echo "$output"; return 1; }

  printf 'BOARD_PLATFORM=azuredevops\n' >"$CFG"
  loader_footprint "$CFG" unset
  [ "$output" = "$(printf '%s\n' rc=1 'LC_ALL=<unset>' var:BOARD_PLATFORM)" ] || { echo "$output"; return 1; }
}

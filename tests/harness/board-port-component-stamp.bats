#!/usr/bin/env bats
# AB#665 — create_item stamps the configured component on delivery items.
#
# Items made through a bare `create_item` carried neither the component field
# (Custom.targetComponentID) nor the Related link to the Component item, so
# scripts/drain/check-batch-belongs.sh — which fails closed on an unset field —
# made them silently undrainable. The adapters now default both from board.env
# (AZDO_COMPONENT / AZDO_COMPONENT_ID) for the profile's delivery types
# (story/feature/epic), never for the Component type itself (no self-link), and
# an explicit component --field always wins.
#
# Hermetic. azuredevops: curl and az are exported PATH stubs whose every call is
# recorded and asserted, against a DUMMY org/project; any recorded URL outside
# that dummy org fails the test. mock: a per-test state file. No live board.
bats_require_minimum_version 1.5.0

REPO_ROOT="${BATS_TEST_DIRNAME}/../.."
PORT="${REPO_ROOT}/scripts/boards/port.sh"
PROFILE="${REPO_ROOT}/scripts/boards/default-process.json"
BELONGS="${REPO_ROOT}/scripts/drain/check-batch-belongs.sh"

DUMMY_ORG=dummy-org-665
DUMMY_PROJECT=DummyProject665
COMP=dummy-component-665
COMP_ID=77

setup() {
  cd "$REPO_ROOT" || exit 1
  # Never inherit a developer's real board coordinates or credentials.
  unset AZDO_ORG AZDO_PROJECT AZDO_COMPONENT AZDO_COMPONENT_ID AZURE_DEVOPS_EXT_PAT BOARD_DRY_RUN BOARD_PROFILE
  export AZDO_DISABLE_AAD=1

  # Every name below comes from the process profile, never a hard-coded display name.
  WIT_STORY="$(jq -r '.workItemTypes.story' "$PROFILE")"
  WIT_FEATURE="$(jq -r '.workItemTypes.feature' "$PROFILE")"
  WIT_EPIC="$(jq -r '.workItemTypes.epic' "$PROFILE")"
  WIT_COMPONENT="$(jq -r '.workItemTypes.component' "$PROFILE")"
  WIT_REQUIREMENT="$(jq -r '.workItemTypes.requirement' "$PROFILE")"
  WIT_RD="$(jq -r '.workItemTypes.requirementDelivery' "$PROFILE")"
  FIELD="$(jq -r '.fields.targetComponentId' "$PROFILE")"

  AZ_CFG="${BATS_TEST_TMPDIR}/board-azdo.env"
  printf 'BOARD_PLATFORM=azuredevops\nAZDO_ORG=%s\nAZDO_PROJECT=%s\nAZDO_COMPONENT=%s\nAZDO_COMPONENT_ID=%s\n' \
    "$DUMMY_ORG" "$DUMMY_PROJECT" "$COMP" "$COMP_ID" >"$AZ_CFG"

  # Transport stubs. The curl stub records each call's URL (last argument) and
  # -d body, answers a created item, and 201.
  STUB_DIR="${BATS_TEST_TMPDIR}/stubs"
  export STUB_CALLS="${BATS_TEST_TMPDIR}/calls"
  mkdir -p "$STUB_DIR" "$STUB_CALLS"
  cat >"$STUB_DIR/curl" <<'SH'
#!/bin/bash
n=$(( $(find "$STUB_CALLS" -name 'url.*' | wc -l) + 1 ))
out=""; body=""; prev=""
for a in "$@"; do
  [ "$prev" = "-o" ] && out="$a"
  [ "$prev" = "-d" ] && body="$a"
  prev="$a"
done
printf '%s' "${@: -1}" >"$STUB_CALLS/url.$n"
printf '%s' "$body" >"$STUB_CALLS/body.$n"
[ -n "$out" ] && echo '{"id": 4242}' >"$out"
printf '%s' "201"
SH
  cat >"$STUB_DIR/az" <<'SH'
#!/bin/bash
echo "az stub called: $*" >>"$STUB_CALLS/az.log"
exit 1
SH
  chmod +x "$STUB_DIR/curl" "$STUB_DIR/az"
  export PATH="$STUB_DIR:$PATH"
}

# assert_stubbed_transport — curl resolves to the stub, at least one call was
# recorded, and every recorded URL is inside the dummy org/project.
assert_stubbed_transport() {
  [ "$(command -v curl)" = "$STUB_DIR/curl" ]
  local n; n="$(find "$STUB_CALLS" -name 'url.*' | wc -l | tr -d ' ')"
  [ "$n" -ge 1 ]
  local u
  for u in "$STUB_CALLS"/url.*; do
    case "$(cat "$u")" in
      "https://dev.azure.com/${DUMMY_ORG}/${DUMMY_PROJECT}/"*) ;;
      *) echo "live-call guard: request outside the dummy org: $(cat "$u")" >&2; return 1 ;;
    esac
  done
}

# azdo_create <type> [args...] — create through the port, LIVE mode (dummy PAT)
# against the stubs; the create POST body lands in $STUB_CALLS/body.1.
azdo_create() {
  run --separate-stderr env BOARD_CONFIG="$AZ_CFG" AZURE_DEVOPS_EXT_PAT=dummy-not-a-credential \
    bash "$PORT" create_item "$1" "AB665 probe" "${@:2}"
}

# The create POST's ops for the component field / the Related relation.
field_values() { jq -r --arg p "/fields/${FIELD}" '[.[] | select(.path == $p) | .value] | join(",")' "$STUB_CALLS/body.1"; }
related_urls() { jq -r '[.[] | select(.path == "/relations/-") | select(.value.rel == "System.LinkTypes.Related") | .value.url] | join(",")' "$STUB_CALLS/body.1"; }

# --- azuredevops ------------------------------------------------------------

@test "AB665 azdo: a Story created with no component carries field == AZDO_COMPONENT and a Related link to AZDO_COMPONENT_ID, in the create request" {
  azdo_create "$WIT_STORY" --field State=New
  [ "$status" -eq 0 ]
  [ "$output" = "4242" ]
  assert_stubbed_transport
  # One request: the stamp and the link travel with the create, never a follow-up.
  [ "$(find "$STUB_CALLS" -name 'url.*' | wc -l | tr -d ' ')" -eq 1 ]
  [ "$(field_values)" = "$COMP" ]
  [ "$(related_urls)" = "https://dev.azure.com/${DUMMY_ORG}/${DUMMY_PROJECT}/_apis/wit/workitems/${COMP_ID}" ]
}

@test "AB665 azdo: Feature and Epic are stamped the same way" {
  local wit
  for wit in "$WIT_FEATURE" "$WIT_EPIC"; do
    rm -f "$STUB_CALLS"/*
    azdo_create "$wit"
    [ "$status" -eq 0 ]
    assert_stubbed_transport
    [ "$(field_values)" = "$COMP" ]
    [[ "$(related_urls)" == *"/workitems/${COMP_ID}" ]]
  done
}

@test "AB665 azdo: negative control — creating the Component type adds NO self-link and no component field" {
  azdo_create "$WIT_COMPONENT"
  [ "$status" -eq 0 ]
  assert_stubbed_transport
  [ -z "$(field_values)" ]
  [ -z "$(related_urls)" ]
  run jq -e '[.[] | select(.path == "/relations/-")] | length == 0' "$STUB_CALLS/body.1"
  [ "$status" -eq 0 ]
}

@test "AB665 azdo: Requirement and Requirement Delivery are not delivery items — unchanged, no stamp" {
  local wit
  for wit in "$WIT_REQUIREMENT" "$WIT_RD"; do
    rm -f "$STUB_CALLS"/*
    azdo_create "$wit"
    [ "$status" -eq 0 ]
    assert_stubbed_transport
    [ -z "$(field_values)" ]
    [ -z "$(related_urls)" ]
  done
}

@test "AB665 azdo: an explicit foreign component --field wins — sent once, no default, no link to our component" {
  azdo_create "$WIT_STORY" --field "${FIELD}=someone-else"
  [ "$status" -eq 0 ]
  assert_stubbed_transport
  [ "$(field_values)" = "someone-else" ]
  [ -z "$(related_urls)" ]
}

@test "AB665 azdo: an explicit component field naming OUR component keeps the link and is not duplicated" {
  azdo_create "$WIT_STORY" --field "${FIELD}=${COMP}"
  [ "$status" -eq 0 ]
  assert_stubbed_transport
  [ "$(field_values)" = "$COMP" ]
  [[ "$(related_urls)" == *"/workitems/${COMP_ID}" ]]
}

@test "AB665 azdo: the explicit-component match is case-insensitive (AzDO reference names are) — no default overwrites it" {
  local lower; lower="$(printf '%s' "$FIELD" | tr '[:upper:]' '[:lower:]')"
  azdo_create "$WIT_STORY" --field "${lower}=someone-else"
  [ "$status" -eq 0 ]
  assert_stubbed_transport
  [ -z "$(field_values)" ]   # no default op at the canonical-cased path
  [ -z "$(related_urls)" ]
}

@test "AB665 azdo: the document the create writes passes check-batch-belongs.sh for this component" {
  azdo_create "$WIT_STORY" --field State=New
  [ "$status" -eq 0 ]
  assert_stubbed_transport
  # Project the create ops onto the item document the board will hold.
  jq -c '[{id: 4242, fields: (map(select(.path | startswith("/fields/"))) | map({key: (.path | ltrimstr("/fields/")), value: .value}) | from_entries)}]' \
    "$STUB_CALLS/body.1" >"${BATS_TEST_TMPDIR}/items.json"
  run bash "$BELONGS" --items "${BATS_TEST_TMPDIR}/items.json" --field ".fields[\"${FIELD}\"]" --value "$COMP" --quiet
  [ "$status" -eq 0 ]
}

@test "AB665 azdo: DRY-RUN (no credentials) previews the stamp and the link, and sends nothing" {
  run --separate-stderr env BOARD_CONFIG="$AZ_CFG" bash "$PORT" create_item "$WIT_STORY" "AB665 dry"
  [ "$status" -eq 0 ]
  [[ "$output" == *"DRY-RUN"* ]]
  [[ "$output" == *"Field: ${FIELD}=${COMP}"* ]]
  [[ "$output" == *"Related link to Component: ${COMP_ID}"* ]]
  [ "$(command -v curl)" = "$STUB_DIR/curl" ]
  [ "$(find "$STUB_CALLS" -name 'url.*' | wc -l | tr -d ' ')" -eq 0 ]
}

# --- mock (reference adapter) ----------------------------------------------

# mock_board_with_component — a fresh mock board that also hosts the Component
# type and holds this component's item at COMP_ID.
mock_board_with_component() {
  export MOCK_BOARD_STATE="${BATS_TEST_TMPDIR}/mock-board.json"
  local empty
  empty="$(env BOARD_CONFIG=/dev/null BOARD_PLATFORM=mock bash -c 'source scripts/boards/mock.sh; _mock_empty_state')"
  printf '%s' "$empty" | jq -c --arg ct "$WIT_COMPONENT" --arg cid "$COMP_ID" --arg cname "$COMP" '
    .board.itemTypes += [$ct]
    | .items[$cid] = {id: ($cid|tonumber), type: $ct, title: $cname, description: "", state: null,
                      tags: [], assignedTo: null, fields: {}, comments: [], changed: "2026-01-01T00:00:00Z", retired: false}
    | .nextId = 100' >"$MOCK_BOARD_STATE"
}

mock_cfg() {
  MOCK_CFG="${BATS_TEST_TMPDIR}/board-mock.env"
  printf 'BOARD_PLATFORM=mock\nAZDO_COMPONENT=%s\nAZDO_COMPONENT_ID=%s\n' "$COMP" "$COMP_ID" >"$MOCK_CFG"
}

mock_port() { env BOARD_CONFIG="$MOCK_CFG" bash "$PORT" "$@"; }

@test "AB665 mock: a Story created via the port with no component carries the field and a Related link, and passes check-batch-belongs.sh" {
  mock_board_with_component; mock_cfg
  local id
  id="$(mock_port create_item "$WIT_STORY" "AB665 mock story" --field State=New)"
  [ -n "$id" ]
  run mock_port get_item "$id"
  [ "$status" -eq 0 ]
  [ "$(jq -r --arg f "$FIELD" '.fields[$f]' <<<"$output")" = "$COMP" ]
  printf '[%s]' "$output" >"${BATS_TEST_TMPDIR}/items.json"
  run mock_port get_relations "$id"
  [ "$status" -eq 0 ]
  jq -e --argjson c "$COMP_ID" 'any(.[]; .type == "Related" and .id == $c)' <<<"$output"
  run bash "$BELONGS" --items "${BATS_TEST_TMPDIR}/items.json" --field ".fields[\"${FIELD}\"]" --value "$COMP" --quiet
  [ "$status" -eq 0 ]
}

@test "AB665 mock: control — on a board with no component configured, the item carries no field and check-batch-belongs.sh fails closed" {
  export MOCK_BOARD_STATE="${BATS_TEST_TMPDIR}/mock-board.json"
  MOCK_CFG="${BATS_TEST_TMPDIR}/board-mock-bare.env"
  printf 'BOARD_PLATFORM=mock\n' >"$MOCK_CFG"
  local id
  id="$(mock_port create_item "$WIT_STORY" "AB665 bare")"
  run mock_port get_item "$id"
  [ "$status" -eq 0 ]
  [ "$(jq -r --arg f "$FIELD" '.fields[$f] // "unset"' <<<"$output")" = "unset" ]
  printf '[%s]' "$output" >"${BATS_TEST_TMPDIR}/items.json"
  run bash "$BELONGS" --items "${BATS_TEST_TMPDIR}/items.json" --field ".fields[\"${FIELD}\"]" --value "$COMP" --quiet
  [ "$status" -eq 3 ]
}

@test "AB665 mock: negative control — creating the Component type adds NO self-link and no component field" {
  mock_board_with_component; mock_cfg
  local id
  id="$(mock_port create_item "$WIT_COMPONENT" "another component")"
  run mock_port get_item "$id"
  [ "$status" -eq 0 ]
  [ "$(jq -r --arg f "$FIELD" '.fields[$f] // "unset"' <<<"$output")" = "unset" ]
  run mock_port get_relations "$id"
  [ "$status" -eq 0 ]
  [ "$output" = "[]" ]
  # ...and the existing component item gained no relation either.
  run mock_port get_relations "$COMP_ID"
  [ "$output" = "[]" ]
}

@test "AB665 mock: an explicit foreign component --field wins and suppresses the link" {
  mock_board_with_component; mock_cfg
  local id
  id="$(mock_port create_item "$WIT_STORY" "AB665 foreign" --field "${FIELD}=someone-else")"
  run mock_port get_item "$id"
  [ "$(jq -r --arg f "$FIELD" '.fields[$f]' <<<"$output")" = "someone-else" ]
  run mock_port get_relations "$id"
  [ "$output" = "[]" ]
}

@test "AB665 mock: a configured component that is not on the board — field stamped, named WARN, no dangling link" {
  export MOCK_BOARD_STATE="${BATS_TEST_TMPDIR}/mock-board.json"
  mock_cfg
  run --separate-stderr mock_port create_item "$WIT_STORY" "AB665 no component item"
  [ "$status" -eq 0 ]
  local id="$output"
  [[ "$stderr" == *"WARN"*"component item (${COMP_ID})"* ]]
  run mock_port get_item "$id"
  [ "$(jq -r --arg f "$FIELD" '.fields[$f]' <<<"$output")" = "$COMP" ]
  run mock_port get_relations "$id"
  [ "$output" = "[]" ]
}

# --- github ----------------------------------------------------------------

@test "AB665 github: no component default is stamped (the repo is the component; the profile field is the shared Verification field)" {
  local cfg="${BATS_TEST_TMPDIR}/board-gh.env"
  printf 'BOARD_PLATFORM=github\nGITHUB_OWNER=dummy-owner\nGITHUB_REPO=dummy-repo\nGITHUB_PROJECT_ID=PVT_dummy\n' >"$cfg"
  run --separate-stderr env BOARD_CONFIG="$cfg" BOARD_DRY_RUN=1 bash "$PORT" create_item Story "AB665 gh"
  [ "$status" -eq 0 ]
  [[ "$output" == *"DRY-RUN"* ]]
  [[ "$output" != *"Field:"* ]]
  [[ "$output" != *"Related link"* ]]
}

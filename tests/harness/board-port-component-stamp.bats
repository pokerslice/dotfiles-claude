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
  # Never inherit a developer's real board coordinates, credentials, adapter
  # selection or board state: every test names its own config and state, so an
  # exported BOARD_PLATFORM / BOARD_CONFIG / MOCK_BOARD_STATE / GITHUB_* in the
  # caller's shell must not be able to route a test to another adapter or board
  # (load-config.sh lets an exported variable override board.env).
  unset AZDO_ORG AZDO_PROJECT AZDO_COMPONENT AZDO_COMPONENT_ID AZURE_DEVOPS_EXT_PAT BOARD_DRY_RUN BOARD_PROFILE
  unset BOARD_PLATFORM BOARD_CONFIG MOCK_BOARD_STATE
  unset GITHUB_OWNER GITHUB_REPO GITHUB_PROJECT_ID GITHUB_PROJECT_NUMBER
  unset GH_FIELD_STATE_ID GH_FIELD_PRIORITY_ID GH_FIELD_SATISFIES_ID GH_FIELD_VERIFICATION_ID
  unset STUB_GET_STATUS STUB_GET_RAW STUB_GET_EMPTY STUB_POST_STATUS STUB_POST_NOID STUB_REJECT_RELATION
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

  # Transport stubs. The curl stub records each call's method, URL (last
  # argument) and -d body. It is a tiny stateful board for item 4242: a POST
  # (create) remembers the relations the create sent; a GET answers them back
  # the way AzDO does — "workItems" and the project GUID in the URL, not the
  # URL the adapter wrote; a PATCH succeeds. STUB_GET_STATUS overrides the GET
  # status (e.g. 404).
  STUB_DIR="${BATS_TEST_TMPDIR}/stubs"
  export STUB_CALLS="${BATS_TEST_TMPDIR}/calls"
  export STUB_STATE="${BATS_TEST_TMPDIR}/stub-state"
  mkdir -p "$STUB_DIR" "$STUB_CALLS" "$STUB_STATE"
  cat >"$STUB_DIR/curl" <<'SH'
#!/bin/bash
n=$(( $(find "$STUB_CALLS" -name 'url.*' | wc -l) + 1 ))
out=""; body=""; method=GET; prev=""
for a in "$@"; do
  [ "$prev" = "-o" ] && out="$a"
  [ "$prev" = "-d" ] && body="$a"
  [ "$prev" = "-X" ] && method="$a"
  prev="$a"
done
printf '%s' "${@: -1}" >"$STUB_CALLS/url.$n"
printf '%s' "$body" >"$STUB_CALLS/body.$n"
printf '%s' "$method" >"$STUB_CALLS/method.$n"
case "$method" in
  POST)
    printf '%s' "$body" | jq -c '[.[] | select(.path == "/relations/-") | .value]' >"$STUB_STATE/rels.json"
    # STUB_REJECT_RELATION=1: AzDO rejects a relation to a work item that does
    # not exist (a wrong AZDO_COMPONENT_ID) — the whole create is refused.
    if [ -n "${STUB_REJECT_RELATION:-}" ] && [ "$(jq 'length' "$STUB_STATE/rels.json")" -gt 0 ]; then
      [ -n "$out" ] && echo '{"message":"relation target does not exist"}' >"$out"
      printf '%s' "400"; exit 0
    fi
    # STUB_POST_STATUS=<code>: the create answers that status (e.g. 404).
    if [ -n "${STUB_POST_STATUS:-}" ]; then
      [ -n "$out" ] && echo '{"message":"stubbed create failure"}' >"$out"
      printf '%s' "$STUB_POST_STATUS"; exit 0
    fi
    # STUB_POST_NOID=1: a success status whose body carries no work item id.
    if [ -n "${STUB_POST_NOID:-}" ]; then
      [ -n "$out" ] && echo '{}' >"$out"
      printf '%s' "201"; exit 0
    fi
    [ -n "$out" ] && echo '{"id": 4242}' >"$out"
    printf '%s' "201" ;;
  PATCH)
    [ -n "$out" ] && echo '{"id": 4242}' >"$out"
    printf '%s' "200" ;;
  *)
    if [ -n "${STUB_GET_STATUS:-}" ] && [ "$STUB_GET_STATUS" != "200" ]; then
      [ -n "$out" ] && echo '{}' >"$out"
      printf '%s' "$STUB_GET_STATUS"; exit 0
    fi
    # STUB_GET_EMPTY=1: a 200 with an EMPTY body (STUB_GET_RAW cannot say that).
    if [ -n "${STUB_GET_EMPTY:-}" ]; then
      [ -n "$out" ] && : >"$out"
      printf '%s' "200"; exit 0
    fi
    # STUB_GET_RAW=<text>: a 200 whose body is that text verbatim (e.g. not JSON).
    if [ -n "${STUB_GET_RAW:-}" ]; then
      [ -n "$out" ] && printf '%s' "$STUB_GET_RAW" >"$out"
      printf '%s' "200"; exit 0
    fi
    rels="$(cat "$STUB_STATE/rels.json" 2>/dev/null || echo '[]')"
    [ -n "$out" ] && jq -n -c --argjson r "$rels" \
      '{id: 4242, relations: ($r | map(.url |= sub("/[^/]+/_apis/wit/workitems/"; "/0f0e0d0c-1111-2222-3333-444455556666/_apis/wit/workItems/")))}' >"$out"
    printf '%s' "200" ;;
esac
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

# --- azuredevops: link_items is idempotent ---------------------------------

# azdo_port <op> [args...] — the port in LIVE mode (dummy PAT) against the stubs.
azdo_port() {
  run --separate-stderr env BOARD_CONFIG="$AZ_CFG" AZURE_DEVOPS_EXT_PAT=dummy-not-a-credential \
    bash "$PORT" "$@"
}
calls_with_method() { grep -lx "$1" "$STUB_CALLS"/method.* 2>/dev/null | wc -l | tr -d ' '; }

@test "AB665 azdo: link_items for the Related->Component link create_item already added is PERFORMED with no second PATCH" {
  azdo_create "$WIT_STORY"
  [ "$status" -eq 0 ]
  [ "$output" = "4242" ]
  azdo_port link_items 4242 "$COMP_ID" Related
  [ "$status" -eq 0 ]
  [[ "$stderr" == *"already exists"* ]]
  assert_stubbed_transport
  [ "$(calls_with_method POST)" -eq 1 ]
  [ "$(calls_with_method GET)" -eq 1 ]
  [ "$(calls_with_method PATCH)" -eq 0 ]
}

@test "AB665 azdo: a genuinely new link still PATCHes — new target, and same target under a different link type" {
  azdo_create "$WIT_STORY"
  [ "$status" -eq 0 ]
  azdo_port link_items 4242 500 Related
  [ "$status" -eq 0 ]
  azdo_port link_items 4242 "$COMP_ID" Parent
  [ "$status" -eq 0 ]
  assert_stubbed_transport
  [ "$(calls_with_method PATCH)" -eq 2 ]
  local f bodies=""
  for f in $(grep -lx PATCH "$STUB_CALLS"/method.*); do
    bodies+="$(cat "${f/method./body.}")"$'\n'
  done
  [[ "$bodies" == *'System.LinkTypes.Related'*'/workitems/500'* ]]
  [[ "$bodies" == *'System.LinkTypes.Hierarchy-Forward'*"/workitems/${COMP_ID}"* ]]
}

@test "AB665 azdo: a WRONG AZDO_COMPONENT_ID fails the create (exit 2, FAILED) and claims no item id" {
  export STUB_REJECT_RELATION=1
  azdo_create "$WIT_STORY"
  [ "$status" -eq 2 ]
  # No id on stdout: no partial item is claimed.
  [ -z "$output" ]
  assert_stubbed_transport
  # The relation travelled in the one create request; there was no follow-up write.
  [ "$(find "$STUB_CALLS" -name 'url.*' | wc -l | tr -d ' ')" -eq 1 ]
  [[ "$(related_urls)" == *"/workitems/${COMP_ID}" ]]
}

# GUARD (passes on the base too): idempotency matches target id exactly, so a
# Related link to an id that merely shares a prefix/suffix with the existing one
# (77 vs 7, 770) is a different link and still PATCHes.
@test "AB665 azdo: guard — link_items to an id that only resembles the existing Related target (7, 770) still PATCHes" {
  azdo_create "$WIT_STORY"
  [ "$status" -eq 0 ]
  azdo_port link_items 4242 7 Related
  [ "$status" -eq 0 ]
  azdo_port link_items 4242 770 Related
  [ "$status" -eq 0 ]
  assert_stubbed_transport
  [ "$(calls_with_method PATCH)" -eq 2 ]
}

@test "AB665 azdo: link_items from an item that does not exist is DECLINED before any write" {
  export STUB_GET_STATUS=404
  azdo_port link_items 4242 "$COMP_ID" Related
  [ "$status" -eq 1 ]
  assert_stubbed_transport
  [ "$(calls_with_method PATCH)" -eq 0 ]
}

# assert_no_requests — curl is the stub, and it was never called.
assert_no_requests() {
  [ "$(command -v curl)" = "$STUB_DIR/curl" ]
  [ "$(find "$STUB_CALLS" -name 'url.*' | wc -l | tr -d ' ')" -eq 0 ]
}

@test "AB665 azdo: link_items pre-read answering 401 is FAILED (exit 2) with zero PATCHes" {
  export STUB_GET_STATUS=401
  azdo_port link_items 4242 "$COMP_ID" Related
  [ "$status" -eq 2 ]
  assert_stubbed_transport
  [ "$(calls_with_method GET)" -eq 1 ]
  [ "$(calls_with_method PATCH)" -eq 0 ]
}

@test "AB665 azdo: link_items pre-read answering 500 is FAILED (exit 2) with zero PATCHes" {
  export STUB_GET_STATUS=500
  azdo_port link_items 4242 "$COMP_ID" Related
  [ "$status" -eq 2 ]
  assert_stubbed_transport
  [ "$(calls_with_method GET)" -eq 1 ]
  [ "$(calls_with_method PATCH)" -eq 0 ]
}

@test "AB665 azdo: link_items pre-read answering non-JSON is exit 2 (never jq's 4/5) with zero PATCHes" {
  export STUB_GET_RAW='<html>proxy error</html>'
  azdo_port link_items 4242 "$COMP_ID" Related
  [ "$status" -eq 2 ]
  assert_stubbed_transport
  [ "$(calls_with_method PATCH)" -eq 0 ]
}

@test "AB665 azdo: link_items pre-read answering an EMPTY 200 body is exit 2 with zero PATCHes (never 'already exists')" {
  export STUB_GET_EMPTY=1
  azdo_port link_items 4242 "$COMP_ID" Related
  [ "$status" -eq 2 ]
  [[ "$stderr" != *"already exists"* ]]
  assert_stubbed_transport
  [ "$(calls_with_method GET)" -eq 1 ]
  [ "$(calls_with_method PATCH)" -eq 0 ]
}

@test "AB665 azdo: link_items pre-read answering a whitespace-only 200 body is exit 2 with zero PATCHes" {
  export STUB_GET_RAW=$'   \n\t\n'
  azdo_port link_items 4242 "$COMP_ID" Related
  [ "$status" -eq 2 ]
  [[ "$stderr" != *"already exists"* ]]
  assert_stubbed_transport
  [ "$(calls_with_method PATCH)" -eq 0 ]
}

@test "AB665 azdo: link_items pre-read with a STRING-typed relations field is exit 2 with zero PATCHes" {
  export STUB_GET_RAW="{\"id\":4242,\"relations\":\"[{\\\"rel\\\":\\\"System.LinkTypes.Related\\\",\\\"url\\\":\\\"https://dev.azure.com/${DUMMY_ORG}/${DUMMY_PROJECT}/_apis/wit/workitems/${COMP_ID}\\\"}]\"}"
  jq -e '.relations | type == "string"' <<<"$STUB_GET_RAW"   # the probe really is string-typed
  azdo_port link_items 4242 "$COMP_ID" Related
  [ "$status" -eq 2 ]
  [[ "$stderr" != *"already exists"* ]]
  assert_stubbed_transport
  [ "$(calls_with_method PATCH)" -eq 0 ]
}

@test "AB665 azdo: link_items pre-read answering several JSON documents is exit 2 with zero PATCHes" {
  export STUB_GET_RAW='{"id":4242,"relations":[]}{"id":4242,"relations":[]}'
  azdo_port link_items 4242 "$COMP_ID" Related
  [ "$status" -eq 2 ]
  assert_stubbed_transport
  [ "$(calls_with_method PATCH)" -eq 0 ]
}

# GUARD (documented safe direction): a work item with no relations key reads as
# [] and the link IS written — never a false "already exists".
@test "AB665 azdo: guard — a work item without a relations key ({}) reads as no relations and the link is written" {
  export STUB_GET_RAW='{"id":4242}'
  azdo_port link_items 4242 "$COMP_ID" Related
  [ "$status" -eq 0 ]
  assert_stubbed_transport
  [ "$(calls_with_method PATCH)" -eq 1 ]
}

@test "AB665 azdo: get_relations on an EMPTY 200 body is FAILED (exit 2) with nothing on stdout" {
  export STUB_GET_EMPTY=1
  azdo_port get_relations 4242
  [ "$status" -eq 2 ]
  [ -z "$output" ]
  assert_stubbed_transport
}

@test "AB665 azdo: get_relations output is compact JSON (-c), and a real relation set round-trips" {
  azdo_create "$WIT_STORY"
  [ "$status" -eq 0 ]
  azdo_port get_relations 4242
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | wc -l | tr -d ' ')" -eq 1 ]
  jq -e --arg id "$COMP_ID" 'length == 1 and (.[0].url | ascii_downcase | endswith("/workitems/" + $id))' <<<"$output"
}

@test "AB665 azdo: create_item --parent with a non-numeric id is FAILED (exit 2) before any request" {
  azdo_create "$WIT_STORY" --parent '1"}},{"op":"remove","path":"/relations/0'
  [ "$status" -eq 2 ]
  [ -z "$output" ]
  [[ "$stderr" == *"create_item (--parent)"* ]]
  assert_no_requests
}

# GUARD: a numeric --parent still produces exactly one well-formed op.
@test "AB665 azdo: guard — create_item --parent 100 sends one Hierarchy-Reverse op to item 100 after the create" {
  azdo_create "$WIT_STORY" --parent 100
  [ "$status" -eq 0 ]
  [ "$output" = "4242" ]
  assert_stubbed_transport
  [ "$(calls_with_method PATCH)" -eq 1 ]
  local f; f="$(grep -lx PATCH "$STUB_CALLS"/method.*)"
  jq -e 'length == 1 and .[0].op == "add" and .[0].value.rel == "System.LinkTypes.Hierarchy-Reverse"
         and (.[0].value.url | endswith("/_apis/wit/workitems/100"))' "${f/method./body.}"
}

@test "AB665 azdo: create_item when mktemp fails is FAILED (exit 2), not a DECLINED exit 1, and sends nothing" {
  local faildir="${BATS_TEST_TMPDIR}/failing-mktemp"
  mkdir -p "$faildir"
  printf '#!/bin/bash\nexit 1\n' >"$faildir/mktemp"
  chmod +x "$faildir/mktemp"
  run --separate-stderr env PATH="$faildir:$PATH" BOARD_CONFIG="$AZ_CFG" AZURE_DEVOPS_EXT_PAT=dummy-not-a-credential \
    bash "$PORT" create_item "$WIT_STORY" "AB665 no temp"
  [ "$status" -eq 2 ]
  [ -z "$output" ]
  [[ "$stderr" == *"cannot allocate temp file"* ]]
  assert_no_requests
}

@test "AB665 azdo: a create answered 404 prints the ERROR and not the reads' 'skipping' WARN" {
  export STUB_POST_STATUS=404
  azdo_create "$WIT_STORY"
  [ "$status" -eq 2 ]
  [[ "$stderr" == *"no item was created"* ]]
  [[ "$stderr" != *"skipping"* ]]
}

@test "AB665 azdo: link_items with a non-numeric to_id is FAILED (exit 2) before any request, named as link_items" {
  azdo_port link_items 4242 '../../../other-org/OtherProject/_apis/wit/workitems/1' Related
  [ "$status" -eq 2 ]
  [[ "$stderr" == *"link_items (to_id)"* ]]
  assert_no_requests
}

@test "AB665 azdo: link_items with a non-numeric from_id is FAILED (exit 2) before any request, named as link_items" {
  azdo_port link_items 'x42' "$COMP_ID" Related
  [ "$status" -eq 2 ]
  [[ "$stderr" == *"link_items (from_id)"* ]]
  assert_no_requests
}

@test "AB665 azdo: a non-numeric AZDO_COMPONENT_ID is a config error — create_item is FAILED (exit 2) before any request" {
  printf 'BOARD_PLATFORM=azuredevops\nAZDO_ORG=%s\nAZDO_PROJECT=%s\nAZDO_COMPONENT=%s\nAZDO_COMPONENT_ID=%s\n' \
    "$DUMMY_ORG" "$DUMMY_PROJECT" "$COMP" '../../../other-org/OtherProject/_apis/wit/workitems/1' >"$AZ_CFG"
  azdo_create "$WIT_STORY"
  [ "$status" -eq 2 ]
  [ -z "$output" ]
  [[ "$stderr" == *"AZDO_COMPONENT_ID"* ]]
  assert_no_requests
}

@test "AB665 azdo: a create answered 404 (e.g. relation target missing) is FAILED (exit 2), never a DECLINED skip" {
  export STUB_POST_STATUS=404
  azdo_create "$WIT_STORY"
  [ "$status" -eq 2 ]
  [ -z "$output" ]
  assert_stubbed_transport
  [ "$(find "$STUB_CALLS" -name 'url.*' | wc -l | tr -d ' ')" -eq 1 ]
}

@test "AB665 azdo: a create answered 201 without a work item id is FAILED (exit 2), and no id is printed" {
  export STUB_POST_NOID=1
  azdo_create "$WIT_STORY"
  [ "$status" -eq 2 ]
  [ -z "$output" ]
  assert_stubbed_transport
}

@test "AB665 azdo: the delivery type is matched case-insensitively — a lower-cased Story is still stamped" {
  local lower; lower="$(printf '%s' "$WIT_STORY" | tr '[:upper:]' '[:lower:]')"
  [ "$lower" != "$WIT_STORY" ]   # the probe really differs in case
  azdo_create "$lower"
  [ "$status" -eq 0 ]
  assert_stubbed_transport
  [ "$(field_values)" = "$COMP" ]
  [[ "$(related_urls)" == *"/workitems/${COMP_ID}" ]]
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

@test "AB665 mock: Feature and Epic are stamped (field + Related link) like a Story" {
  mock_board_with_component; mock_cfg
  local wit id
  for wit in "$WIT_FEATURE" "$WIT_EPIC"; do
    id="$(mock_port create_item "$wit" "AB665 mock $wit")"
    run mock_port get_item "$id"
    [ "$(jq -r --arg f "$FIELD" '.fields[$f]' <<<"$output")" = "$COMP" ]
    run mock_port get_relations "$id"
    jq -e --argjson c "$COMP_ID" 'any(.[]; .type == "Related" and .id == $c)' <<<"$output"
  done
}

@test "AB665 mock: AZDO_COMPONENT set but AZDO_COMPONENT_ID unset — field stamped, no link, no failure" {
  mock_board_with_component
  MOCK_CFG="${BATS_TEST_TMPDIR}/board-mock-noid.env"
  printf 'BOARD_PLATFORM=mock\nAZDO_COMPONENT=%s\n' "$COMP" >"$MOCK_CFG"
  local id
  id="$(mock_port create_item "$WIT_STORY" "AB665 no id")"
  run mock_port get_item "$id"
  [ "$(jq -r --arg f "$FIELD" '.fields[$f]' <<<"$output")" = "$COMP" ]
  run mock_port get_relations "$id"
  [ "$output" = "[]" ]
}

@test "AB665 mock: link_items for an existing relation (either direction for Related; Parent==reverse Child) adds no duplicate" {
  mock_board_with_component; mock_cfg
  local id parent
  id="$(mock_port create_item "$WIT_STORY" "AB665 idempotent link")"
  parent="$(mock_port create_item "$WIT_FEATURE" "AB665 parent")"
  run mock_port link_items "$parent" "$id" Parent
  [ "$status" -eq 0 ]
  local before; before="$(jq '.relations | length' "$MOCK_BOARD_STATE")"
  run --separate-stderr mock_port link_items "$id" "$COMP_ID" Related
  [ "$status" -eq 0 ]
  [[ "$stderr" == *"already exists"* ]]
  run mock_port link_items "$COMP_ID" "$id" Related
  [ "$status" -eq 0 ]
  run mock_port link_items "$id" "$parent" Child
  [ "$status" -eq 0 ]
  [ "$(jq '.relations | length' "$MOCK_BOARD_STATE")" -eq "$before" ]
  # ...while a genuinely new relation is still written.
  run mock_port link_items "$id" "$parent" Related
  [ "$status" -eq 0 ]
  [ "$(jq '.relations | length' "$MOCK_BOARD_STATE")" -eq $((before + 1)) ]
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

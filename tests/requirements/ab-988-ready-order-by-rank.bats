#!/usr/bin/env bats
# @verifies REQ-338
#
# AB#988 — query_ready returns ready work in backlog order: the process
# profile's rank field (fields.rank; Stack Rank on Azure DevOps) ascending, then
# id, with every unranked item after every ranked one. That is the order the
# drain follows (board-ops.md § Prioritize), so "highest priority first"
# (REQ-338) is whatever query_ready prints first.
#
# Proven through two adapters:
#   - mock (scripts/boards/mock.sh), the reference adapter, through port.sh
#     against a per-test board file;
#   - azuredevops (scripts/boards/azuredevops.sh), sourced, with curl stubbed on
#     PATH (dummy PAT, AZDO_DISABLE_AAD=1): the WIQL names the profile's rank
#     field, and the adapter re-sorts the answer itself, reading ranks in one
#     batched request per 200 ids, never one request per item.
# The github adapter has no rank field and keeps its order (docs/board-port.md
# § query_ready); it is not under test here.
#
# Tests named "REQ-338: ..." demonstrate the order (or, for assignment, that it
# does not override ownership); "AB988 ..." tests are supporting robustness
# coverage of the adapter's rank read.
#
# Hermetic: no network, no live board, no credential.
bats_require_minimum_version 1.5.0

REPO_ROOT="${BATS_TEST_DIRNAME}/../.."
PORT="${REPO_ROOT}/scripts/boards/port.sh"
PROFILE="${REPO_ROOT}/scripts/boards/default-process.json"

setup() {
  cd "$REPO_ROOT" || exit 1
  # Never inherit a developer's board selection, coordinates, profile or state.
  unset AZDO_ORG AZDO_PROJECT AZDO_COMPONENT AZDO_COMPONENT_ID AZDO_READY_TAG
  unset AZURE_DEVOPS_EXT_PAT BOARD_DRY_RUN BOARD_PROFILE BOARD_PLATFORM BOARD_CONFIG
  unset MOCK_BOARD_STATE RUNNER_ID CLAUDE_SESSION_ID FIELD_RANK

  # Every name comes from the process profile, never a hard-coded one.
  RANK="$(jq -r '.fields.rank // empty' "$PROFILE")"
  WIT_STORY="$(jq -r '.workItemTypes.story' "$PROFILE")"
  READY_STATE="$(jq -r '.states.storyReady' "$PROFILE")"
  READY_TAG_NAME="$(jq -r '.readyTag' "$PROFILE")"
  [ -n "$RANK" ]   # the shipped profile declares a rank field

  # A profile identical to the shipped one but with no rank field.
  NORANK_PROFILE="${BATS_TEST_TMPDIR}/norank-process.json"
  jq 'del(.fields.rank)' "$PROFILE" >"$NORANK_PROFILE"

  export MOCK_BOARD_STATE="${BATS_TEST_TMPDIR}/mock-board.json"
  MOCK_CFG="${BATS_TEST_TMPDIR}/board-mock.env"
  printf 'BOARD_PLATFORM=mock\n' >"$MOCK_CFG"
}

# --------------------------------------------------------------------------
# mock adapter
# --------------------------------------------------------------------------

mock_port() { env BOARD_CONFIG="$MOCK_CFG" bash "$PORT" "$@"; }

# ready_story <rank|-> — create one ready Story; '-' = no rank field at all.
# Prints the new id.
ready_story() {
  local rank_arg=()
  [ "$1" = "-" ] || rank_arg=(--field "${RANK}=$1")
  mock_port create_item "$WIT_STORY" "story rank $1" \
    --field "State=${READY_STATE}" --field "Tags=${READY_TAG_NAME}" \
    ${rank_arg[@]+"${rank_arg[@]}"}
}

# ids_line — the ids query_ready printed, space-joined.
ids_line() { printf '%s\n' "$output" | grep -E '^[0-9]+$' | tr '\n' ' ' | sed 's/ $//'; }

@test "REQ-338: mock — ranked ready Stories come back in rank order regardless of id" {
  ready_story 30 >/dev/null   # id 1
  ready_story 10 >/dev/null   # id 2
  ready_story 20 >/dev/null   # id 3
  run --separate-stderr mock_port query_ready
  [ "$status" -eq 0 ]
  [ "$(ids_line)" = "2 3 1" ]
}

@test "REQ-338: mock — Stories with the same rank fall back to id order, whatever the board's storage order" {
  ready_story 7 >/dev/null    # id 1
  ready_story 5 >/dev/null    # id 2
  ready_story 5 >/dev/null    # id 3
  ready_story 5 >/dev/null    # id 4
  # Store the items newest-first, so storage order and id order disagree.
  local tmp="${BATS_TEST_TMPDIR}/rev.json"
  jq '.items |= (to_entries | reverse | from_entries)' "$MOCK_BOARD_STATE" >"$tmp"
  mv "$tmp" "$MOCK_BOARD_STATE"
  run --separate-stderr mock_port query_ready
  [ "$status" -eq 0 ]
  [ "$(ids_line)" = "2 3 4 1" ]
}

@test "REQ-338: mock — unranked Stories (absent, empty or non-numeric rank) come after every ranked one" {
  ready_story -   >/dev/null  # id 1: no rank field
  ready_story 50  >/dev/null  # id 2
  ready_story n/a >/dev/null  # id 3: non-numeric
  ready_story 2.5 >/dev/null  # id 4: decimal rank
  ready_story ""  >/dev/null  # id 5: empty
  ready_story 900 >/dev/null  # id 6
  run --separate-stderr mock_port query_ready
  [ "$status" -eq 0 ]
  [ "$(ids_line)" = "4 2 6 1 3 5" ]
}

@test "REQ-338: mock — the rank field is the profile's: a profile without one gets id order and one NOTE" {
  ready_story 30 >/dev/null   # id 1
  ready_story 10 >/dev/null   # id 2
  local tmp="${BATS_TEST_TMPDIR}/rev.json"
  jq '.items |= (to_entries | reverse | from_entries)' "$MOCK_BOARD_STATE" >"$tmp"
  mv "$tmp" "$MOCK_BOARD_STATE"
  BOARD_PROFILE="$NORANK_PROFILE" run --separate-stderr mock_port query_ready
  [ "$status" -eq 0 ]
  [ "$(ids_line)" = "1 2" ]
  [ "$(grep -c 'NOTE: query_ready.*no fields.rank' <<<"$stderr")" -eq 1 ]
}

@test "REQ-338: mock — targeted assignment still holds under rank order: another owner's Story is not claimable" {
  ready_story 1 >/dev/null    # id 1: the highest-ranked, but assigned below
  ready_story 2 >/dev/null    # id 2
  # Assigned to a specific owner while still in the ready state (a human or
  # queue assignment), written as a board fixture.
  local tmp="${BATS_TEST_TMPDIR}/assigned.json"
  jq '.items["1"].assignedTo = "someone-else"' "$MOCK_BOARD_STATE" >"$tmp"
  mv "$tmp" "$MOCK_BOARD_STATE"
  run --separate-stderr mock_port query_ready
  [ "$status" -eq 0 ]
  [ "$(ids_line)" = "1 2" ]                  # ordering does not hide or reorder it...
  RUNNER_ID=this-runner run --separate-stderr mock_port claim_item 1
  [ "$status" -eq 1 ]                         # ...but this runner cannot take it
  [ "$(jq -r '.items["1"].assignedTo' "$MOCK_BOARD_STATE")" = "someone-else" ]
  RUNNER_ID=this-runner run --separate-stderr mock_port claim_item 2
  [ "$status" -eq 0 ]                         # the next eligible one is claimed
  [ "$(jq -r '.items["2"].assignedTo' "$MOCK_BOARD_STATE")" = "this-runner" ]
}

# --------------------------------------------------------------------------
# azuredevops adapter (curl stubbed on PATH)
# --------------------------------------------------------------------------

# azdo_setup [profile] — configure and source the adapter, and install a curl
# stub that answers the WIQL POST from $STUB_WIQL (a JSON id array, in the order
# the platform would return it) and each workitemsbatch POST from $STUB_RANKS
# ({"<id>": <rank>}; an id absent from it has no rank). $STUB_DROP names one id
# the batch answer leaves out. Every request is logged to $STUB_LOG as
# "<METHOD> <URL> <BODY>".
azdo_setup() {
  export AZDO_ORG=dummy-org AZDO_PROJECT=DummyProject AZDO_COMPONENT=dummy AZDO_COMPONENT_ID=1
  export BOARD_PLATFORM=azuredevops AZDO_DISABLE_AAD=1
  [ -z "${1:-}" ] || export BOARD_PROFILE="$1"
  # shellcheck source=/dev/null
  source "${REPO_ROOT}/scripts/boards/azuredevops.sh"

  STUBDIR="${BATS_TEST_TMPDIR}/stub"
  mkdir -p "$STUBDIR"
  export STUB_LOG="${BATS_TEST_TMPDIR}/curl.log" STUB_WIQL="${BATS_TEST_TMPDIR}/wiql.json"
  export STUB_RANKS="${BATS_TEST_TMPDIR}/ranks.json" STUB_DROP=""
  : >"$STUB_LOG"
  echo '{}' >"$STUB_RANKS"
  cat >"$STUBDIR/curl" <<'SH'
#!/bin/bash
method=GET out="" data="" prev=""
for a in "$@"; do
  case "$prev" in -X) method="$a" ;; -o) out="$a" ;; -d) data="$a" ;; esac
  prev="$a"
done
url="${*: -1}"
printf '%s %s %s\n' "$method" "$url" "$data" >>"$STUB_LOG"
case "$url" in
  */_apis/wit/wiql\?*)
    jq -c '{workItems: map({id: .})}' "$STUB_WIQL" >"$out" ;;
  */_apis/wit/workitemsbatch\?*)
    printf '%s' "$data" | jq -c --slurpfile r "$STUB_RANKS" --arg drop "$STUB_DROP" '
      .fields[1] as $f
      | {value: [ .ids[] | tostring as $k | select($k != $drop)
                  | {id: ., fields: ({"System.Id": .}
                      + (if ($r[0] | has($k)) then {($f): $r[0][$k]} else {} end))} ]}
      | .count = (.value | length)' >"$out" ;;
  *)
    echo '{"message":"unexpected request in stub"}' >"$out"; printf '404'; exit 0 ;;
esac
printf '200'
SH
  chmod +x "$STUBDIR/curl"
}

azdo_run_live() { PATH="$STUBDIR:$PATH" AZURE_DEVOPS_EXT_PAT=dummy run --separate-stderr _adapter_query_ready; }

@test "REQ-338: azuredevops — the WIQL orders by the profile's rank field, then id (dry-run echo)" {
  azdo_setup
  run --separate-stderr _adapter_query_ready
  [ "$status" -eq 0 ]
  [[ "$output" == *"ORDER BY [${RANK}] ASC, [System.Id] ASC"* ]]

  # A different profile rank field is used verbatim: read from the profile.
  local custom="${BATS_TEST_TMPDIR}/custom-rank.json"
  jq '.fields.rank = "Custom.BacklogOrder"' "$PROFILE" >"$custom"
  BOARD_PROFILE="$custom" run --separate-stderr bash -c \
    'source scripts/boards/azuredevops.sh && _adapter_query_ready'
  [ "$status" -eq 0 ]
  [[ "$output" == *"ORDER BY [Custom.BacklogOrder] ASC, [System.Id] ASC"* ]]
}

@test "REQ-338: azuredevops — ranked ready Stories come back in rank order regardless of id or WIQL order" {
  azdo_setup
  echo '[101,102,103]' >"$STUB_WIQL"
  echo '{"101": 3000, "102": 1000, "103": 2000}' >"$STUB_RANKS"
  azdo_run_live
  [ "$status" -eq 0 ]
  [ "$(ids_line)" = "102 103 101" ]
}

@test "REQ-338: azuredevops — equal ranks fall back to id order" {
  azdo_setup
  echo '[205,203,204,201]' >"$STUB_WIQL"
  echo '{"201": 9, "203": 4.5, "204": 4.5, "205": 4.5}' >"$STUB_RANKS"
  azdo_run_live
  [ "$status" -eq 0 ]
  [ "$(ids_line)" = "203 204 205 201" ]
}

@test "REQ-338: azuredevops — unranked Stories come after every ranked one, even when WIQL puts them first" {
  azdo_setup
  # The platform's own null placement: empty ranks first.
  echo '[305,303,302,301,304]' >"$STUB_WIQL"
  echo '{"301": 30, "302": 10, "304": 10}' >"$STUB_RANKS"
  azdo_run_live
  [ "$status" -eq 0 ]
  [ "$(ids_line)" = "302 304 301 303 305" ]
}

@test "REQ-338: azuredevops — ranks are read in batches of at most 200 ids, never one request per item" {
  azdo_setup
  jq -n -c '[range(1000; 1201)] | reverse' >"$STUB_WIQL"            # 201 ids
  jq -n -c '[range(1000; 1201) | {key: tostring, value: (2000 - .)}] | from_entries' >"$STUB_RANKS"
  azdo_run_live
  [ "$status" -eq 0 ]
  # Rank 2000 - id: the highest id ranks first.
  [ "$(printf '%s\n' "$output" | grep -cE '^[0-9]+$')" -eq 201 ]
  [ "$(printf '%s\n' "$output" | head -1)" = "1200" ]
  [ "$(printf '%s\n' "$output" | tail -1)" = "1000" ]
  # One WIQL query + two batch reads (200 + 1), and nothing else.
  [ "$(grep -cE '^(GET|POST|PATCH|PUT|DELETE) ' "$STUB_LOG")" -eq 3 ]
  [ "$(grep -c '^POST .*/_apis/wit/wiql?' "$STUB_LOG")" -eq 1 ]
  [ "$(grep -c '^POST .*/_apis/wit/workitemsbatch?' "$STUB_LOG")" -eq 2 ]
  [ "$(grep -cE '^GET .*/_apis/wit/workitems/[0-9]+' "$STUB_LOG")" -eq 0 ]
  local sizes
  sizes="$(grep '^POST .*/_apis/wit/workitemsbatch?' "$STUB_LOG" | sed 's/^[^{]*//' | jq -r '.ids | length' | tr '\n' ' ')"
  [ "$sizes" = "200 1 " ]
  # Each batch asks for the profile's rank field.
  [ "$(grep '^POST .*/_apis/wit/workitemsbatch?' "$STUB_LOG" | sed 's/^[^{]*//' \
        | jq -r --arg f "$RANK" 'select(.fields == ["System.Id", $f]) | 1' | grep -c 1)" -eq 2 ]
}

@test "AB988 azuredevops — a rank read that does not return every ready item is FAILED, never a partial list" {
  azdo_setup
  echo '[401,402,403]' >"$STUB_WIQL"
  echo '{"401": 1, "402": 2, "403": 3}' >"$STUB_RANKS"
  export STUB_DROP=402
  azdo_run_live
  [ "$status" -eq 2 ]
  [ -z "$(ids_line)" ]
  [[ "$stderr" == *"did not return every ready item"* ]]
}

@test "REQ-338: azuredevops — a profile without a rank field gets id order, one NOTE, and no batch read" {
  azdo_setup "$NORANK_PROFILE"
  echo '[501,502,503]' >"$STUB_WIQL"
  azdo_run_live
  [ "$status" -eq 0 ]
  [ "$(ids_line)" = "501 502 503" ]
  [ "$(grep -c 'NOTE: query_ready.*no fields.rank' <<<"$stderr")" -eq 1 ]
  grep -q 'ORDER BY \[System.Id\]' "$STUB_LOG"
  [ "$(grep -c 'workitemsbatch' "$STUB_LOG")" -eq 0 ]
}

@test "AB988 azuredevops — no ready Stories is an empty answer with no batch read" {
  azdo_setup
  echo '[]' >"$STUB_WIQL"
  azdo_run_live
  [ "$status" -eq 0 ]
  [ -z "$(ids_line)" ]
  [ "$(grep -c 'workitemsbatch' "$STUB_LOG")" -eq 0 ]
}

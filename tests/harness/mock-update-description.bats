#!/usr/bin/env bats
# AB#680 — the mock board applies `--field System.Description=<html>` the way
# the azuredevops adapter does.
#
# create_item stores the description in the item's top-level .description and
# get_item returns that record, but update_item parked
# `--field System.Description=...` in .fields, so a description update never
# reached the slot readers use. azuredevops PATCHes both --description-html and
# a System.Description field onto /fields/System.Description, so on a real
# board the update lands. The mock now folds System.Description into
# .description on create and update alike.
#
# Hermetic: a per-test MOCK_BOARD_STATE file; no live board.
bats_require_minimum_version 1.5.0

REPO_ROOT="${BATS_TEST_DIRNAME}/../.."
PORT="${REPO_ROOT}/scripts/boards/port.sh"
PROFILE="${REPO_ROOT}/scripts/boards/default-process.json"

setup() {
  cd "$REPO_ROOT" || exit 1
  # Never inherit a developer's board selection, coordinates or state.
  unset AZDO_ORG AZDO_PROJECT AZDO_COMPONENT AZDO_COMPONENT_ID AZURE_DEVOPS_EXT_PAT BOARD_DRY_RUN BOARD_PROFILE
  unset BOARD_PLATFORM BOARD_CONFIG MOCK_BOARD_STATE
  export MOCK_BOARD_STATE="${BATS_TEST_TMPDIR}/mock-board.json"
  MOCK_CFG="${BATS_TEST_TMPDIR}/board-mock.env"
  printf 'BOARD_PLATFORM=mock\n' >"$MOCK_CFG"
  WIT_STORY="$(jq -r '.workItemTypes.story' "$PROFILE")"
}

mock_port() { env BOARD_CONFIG="$MOCK_CFG" bash "$PORT" "$@"; }

@test "AB680 mock: update_item --field System.Description then get_item round-trips the changed description" {
  id="$(mock_port create_item "$WIT_STORY" "AB680 story" --description-html "<p>before</p>")"
  new_desc=$'<h2>Goal</h2>\n<p>after "quoted" & changed</p>'

  run mock_port update_item "$id" --field "System.Description=${new_desc}"
  [ "$status" -eq 0 ]

  run mock_port get_item "$id"
  [ "$status" -eq 0 ]
  [ "$(jq -r '.description' <<<"$output")" = "$new_desc" ]
  # One slot, not two: the description is not also parked as a custom field.
  [ "$(jq -r '.fields | has("System.Description")' <<<"$output")" = "false" ]
}

@test "AB680 mock: an update_item that does not name System.Description leaves the description unchanged" {
  id="$(mock_port create_item "$WIT_STORY" "AB680 keep" --description-html "<p>keep me</p>")"

  run mock_port update_item "$id" --field "Custom.Other=x"
  [ "$status" -eq 0 ]

  run mock_port get_item "$id"
  [ "$status" -eq 0 ]
  [ "$(jq -r '.description' <<<"$output")" = "<p>keep me</p>" ]
  [ "$(jq -r '.fields["Custom.Other"]' <<<"$output")" = "x" ]
}

@test "AB680 mock: create_item --field System.Description lands in .description and wins over --description-html" {
  id="$(mock_port create_item "$WIT_STORY" "AB680 create" --field "System.Description=<p>field</p>")"
  run mock_port get_item "$id"
  [ "$status" -eq 0 ]
  [ "$(jq -r '.description' <<<"$output")" = "<p>field</p>" ]
  [ "$(jq -r '.fields | has("System.Description")' <<<"$output")" = "false" ]

  # azuredevops emits the field op after the description op, so the field wins.
  id2="$(mock_port create_item "$WIT_STORY" "AB680 both" --description-html "<p>flag</p>" \
    --field "System.Description=<p>field</p>")"
  run mock_port get_item "$id2"
  [ "$status" -eq 0 ]
  [ "$(jq -r '.description' <<<"$output")" = "<p>field</p>" ]
}

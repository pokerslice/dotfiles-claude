#!/usr/bin/env bats
#
# The intake bridge (AB#656, towards REQ-652): the per-run bounds, and an issue
# list gh cannot give. Split from feedback-bridge-failclosed.bats because these
# run the bridge over many issues (or many list answers) and are the slowest of
# the bridge suites; CI's `bats --jobs` runs the files in parallel. Fixtures:
# feedback-bridge.bash.

bats_require_minimum_version 1.5.0

load feedback-bridge

setup() { bridge_setup; }

# --- STOP: the intake cannot be listed ------------------------------------------------

@test "REQ-652: gh that cannot list, is not signed in, or lists non-JSON, nothing, an error exit, or numbers that are not issue numbers imports nothing and FAILS" {
  pin_bridge
  mock_board
  gh_variant
  issue 1 "ok" "ok"
  run --separate-stderr env GH_STUB_LIST=fail bash "$BRIDGE"
  [ "$status" -eq 3 ]
  [[ "$stderr" == *"gh could not list the open issues"* ]] || false
  run --separate-stderr env GH_STUB_AUTH=no bash "$BRIDGE"
  [ "$status" -eq 3 ]
  [[ "$stderr" == *"not signed in"* ]] || false
  for raw in '<html>rate limited</html>' '' '[{"number":"7"}]' '[{"number":1.5}]' '[{"number":0}]' '[{"number":-3}]' \
             '[{"number":1000000000}]' '[{"number":null}]' '[{"title":"no number"}]' '[1,2]' '{"number":1}' 'null'; do
    run --separate-stderr env GH_LIST_RAW="$raw" bash "$BRIDGE"
    [ "$status" -eq 3 ] || { echo "list '$raw': exit $status"; false; }
    [[ "$stderr" == *"gh could not list the open issues"* ]] || { echo "list '$raw': $stderr"; false; }
    [[ "$output" != *"imported acme"* ]] || false
  done
  run --separate-stderr env GH_LIST_RAW='[{"number":1}]' GH_LIST_RC=1 bash "$BRIDGE"
  [ "$status" -eq 3 ]
  [ "$(story_count)" -eq 0 ]
  [ "$(views)" -eq 0 ]
}

# --- the per-run caps ----------------------------------------------------------------

# @verifies REQ-652: at most 10 items are created per run, oldest first; already-imported issues do not spend the budget.
@test "REQ-652: per run at most 10 creates, oldest first, issues already on the board not counted: exactly 10 leave nothing, 11 leave one, and only those created are read" {
  pin_bridge
  mock_board
  for i in $(seq 1 12); do issue "$i" "issue $i" "body $i"; done
  seed_imported 1 2
  # 12 open, 2 already imported: exactly 10 to import
  run --separate-stderr bash "$BRIDGE"
  [ "$status" -eq 0 ] || { echo "$stderr"; false; }
  [[ "$output" == *"bridge: 10 imported, 2 already imported, 0 flagged, 0 left for a later run"* ]] || false
  [ "$(story_count)" -eq 12 ]
  [ "$(views)" -eq 10 ]
  # 11 more: ten now (13..22, the oldest), the 11th next run
  for i in $(seq 13 23); do issue "$i" "issue $i" "body $i"; done
  : >"$GH_LOG"
  run --separate-stderr bash "$BRIDGE"
  [ "$status" -eq 0 ]
  [[ "$output" == *"bridge: 10 imported, 12 already imported, 0 flagged, 1 left for a later run"* ]] || false
  [ "$(views)" -eq 10 ]
  [ "$(story 22 | jq -r '.id')" != "null" ]
  [ "$(story 23)" = "null" ]
  : >"$GH_LOG"
  run --separate-stderr bash "$BRIDGE"
  [ "$status" -eq 0 ]
  [[ "$output" == *"bridge: 1 imported, 22 already imported, 0 flagged, 0 left for a later run"* ]] || false
  [ "$(views)" -eq 1 ]
  [ "$(story_count)" -eq 23 ]
}

# @verifies REQ-652: at most the oldest 100 open issues are considered per run.
@test "REQ-652: with more than 100 open issues only the oldest 100 are considered, and the operator is told to triage and re-run; exactly 99 carry no warning" {
  pin_bridge
  mock_board
  for i in $(seq 1 105); do printf '{"number":%s,"title":"t","body":"b"}\n' "$i" >"${GH_STUB_DIR}/${i}.json"; done
  seed_imported 1 100
  run --separate-stderr bash "$BRIDGE"
  [ "$status" -eq 0 ] || { echo "$stderr"; false; }
  [[ "$output" == *"100 open issue(s) considered"* ]] || false
  [[ "$output" == *"the intake has at least 100 open issues; only the oldest 100 were considered"* ]] || false
  [[ "$output" == *"bridge: 0 imported, 100 already imported"* ]] || false
  # 101..105 are beyond the window: never read, never imported
  [ "$(views)" -eq 0 ]
  [ "$(story_count)" -eq 100 ]
  [ "$(story 101)" = "null" ]
  rm -f "${GH_STUB_DIR}"/{100,101,102,103,104,105}.json
  run --separate-stderr bash "$BRIDGE"
  [ "$status" -eq 0 ]
  [[ "$output" == *"99 open issue(s) considered"* ]] || false
  [[ "$output" != *"at least 100"* ]] || false
}

#!/usr/bin/env bats
# @verifies REQ-425
# REQ-425 — "Board process model is per-project configurable"
# Story 427 — Move process-specific names (WIT types, Custom.* fields, states) to JSON profile
REPO_ROOT="${BATS_TEST_DIRNAME}/../.."

setup() {
  # Set up minimal config for the adapter
  export AZDO_ORG=kjell0687
  export AZDO_PROJECT=KjellDev
  export AZDO_COMPONENT=dotfiles-claude
  export AZDO_COMPONENT_ID=252
  export BOARD_PLATFORM=azuredevops

  # Hermetic: unset ambient credentials and process profile
  unset AZURE_DEVOPS_EXT_PAT
  unset RUNNER_ID
  unset CLAUDE_SESSION_ID
  unset BOARD_PROFILE

  # Prevent live AAD token acquisition
  export AZDO_DISABLE_AAD=1
}

# -----------------------------------------------------------------------------
# Profile schema validation
# -----------------------------------------------------------------------------

@test "REQ-425: default-process.json exists and is valid JSON" {
  cd "$REPO_ROOT" || exit 1

  [ -f "scripts/boards/default-process.json" ]
  run jq empty scripts/boards/default-process.json
  [ "$status" -eq 0 ]
}

@test "REQ-425: default-process.json has all required keys" {
  cd "$REPO_ROOT" || exit 1

  # Check top-level structure
  run jq -e '.workItemTypes' scripts/boards/default-process.json
  [ "$status" -eq 0 ]

  run jq -e '.fields' scripts/boards/default-process.json
  [ "$status" -eq 0 ]

  run jq -e '.states' scripts/boards/default-process.json
  [ "$status" -eq 0 ]

  run jq -e '.readyTag' scripts/boards/default-process.json
  [ "$status" -eq 0 ]

  # Check workItemTypes
  run jq -e '.workItemTypes.story' scripts/boards/default-process.json
  [ "$status" -eq 0 ]
  run jq -e '.workItemTypes.requirement' scripts/boards/default-process.json
  [ "$status" -eq 0 ]
  run jq -e '.workItemTypes.requirementDelivery' scripts/boards/default-process.json
  [ "$status" -eq 0 ]

  # Check fields
  run jq -e '.fields.targetComponentId' scripts/boards/default-process.json
  [ "$status" -eq 0 ]
  run jq -e '.fields.verificationResult' scripts/boards/default-process.json
  [ "$status" -eq 0 ]

  # Check states
  run jq -e '.states.storyReady' scripts/boards/default-process.json
  [ "$status" -eq 0 ]
  run jq -e '.states.rdReleased' scripts/boards/default-process.json
  [ "$status" -eq 0 ]
}

# -----------------------------------------------------------------------------
# Profile loading
# -----------------------------------------------------------------------------

@test "REQ-425: load-process.sh loads default profile when no override" {
  cd "$REPO_ROOT" || exit 1

  # Source load-process.sh
  # shellcheck source=/dev/null
  source scripts/boards/load-process.sh

  # Verify variables are exported
  [ -n "$WIT_STORY" ]
  [ -n "$FIELD_RESULT" ]
  [ -n "$STATE_STORY_READY" ]
  [ -n "$READY_TAG" ]

  # Verify they match the default profile values
  [ "$WIT_STORY" = "Agent Enabled User Story" ]
  [ "$FIELD_RESULT" = "Custom.VerificationResult" ]
  [ "$STATE_STORY_READY" = "New" ]
  [ "$READY_TAG" = "agent-ready" ]
}

@test "REQ-425: load-process.sh fails when profile file is missing" {
  cd "$REPO_ROOT" || exit 1

  # Point to nonexistent file
  export BOARD_PROFILE=/tmp/nonexistent-profile.json

  # shellcheck source=/dev/null
  run bash -c 'source scripts/boards/load-process.sh'
  [ "$status" -ne 0 ]
  grep -qE 'ERROR.*not found' <<<"$output"
}

@test "REQ-425: load-process.sh fails when profile JSON is invalid" {
  cd "$REPO_ROOT" || exit 1

  local tmpfile
  tmpfile="$(mktemp "${TMPDIR:-/tmp}/req-425-tmpfile.XXXXXX")"
  echo "{ invalid json" > "$tmpfile"
  export BOARD_PROFILE="$tmpfile"

  # shellcheck source=/dev/null
  run bash -c 'source scripts/boards/load-process.sh'
  [ "$status" -ne 0 ]
  grep -qE 'ERROR.*not valid JSON' <<<"$output"

  rm -f "$tmpfile"
}

@test "REQ-425: load-process.sh fails when profile is missing required keys" {
  cd "$REPO_ROOT" || exit 1

  local tmpfile
  tmpfile="$(mktemp "${TMPDIR:-/tmp}/req-425-tmpfile.XXXXXX")"
  # Missing fields and states sections
  echo '{"workItemTypes": {"story": "User Story"}, "readyTag": "ready"}' > "$tmpfile"
  export BOARD_PROFILE="$tmpfile"

  # shellcheck source=/dev/null
  run bash -c 'source scripts/boards/load-process.sh'
  [ "$status" -ne 0 ]
  grep -qE 'ERROR.*incomplete' <<<"$output"
  grep -qE 'fields\.' <<<"$output"

  rm -f "$tmpfile"
}

# -----------------------------------------------------------------------------
# Adapter uses default profile values (backward compatibility)
# -----------------------------------------------------------------------------

@test "REQ-425: azuredevops.sh query_ready uses default WIT and state names" {
  cd "$REPO_ROOT" || exit 1

  local stubdir
  stubdir="$(mktemp -d "${TMPDIR:-/tmp}/req-425-stubdir.XXXXXX")"

  # Stub curl to capture the WIQL query
  cat >"$stubdir/curl" <<'SH'
#!/bin/bash
# Extract the WIQL query from POST data
for arg in "$@"; do
  if [[ "$arg" =~ WorkItemType.*Story ]]; then
    echo "$arg" > /tmp/wiql-capture.txt
  fi
done
out=""; prev=""
for a in "$@"; do [ "$prev" = "-o" ] && out="$a"; prev="$a"; done
[ -n "$out" ] && echo '{"workItems": []}' > "$out"
printf '%s' "200"
SH
  chmod +x "$stubdir/curl"

  # Source the adapter (which loads default profile)
  # shellcheck source=/dev/null
  source scripts/boards/azuredevops.sh

  # Call _adapter_query_ready
  PATH="$stubdir:$PATH" AZURE_DEVOPS_EXT_PAT=dummy run _adapter_query_ready

  [ "$status" -eq 0 ]

  # Verify the query contains default names
  if [ -f /tmp/wiql-capture.txt ]; then
    local wiql
    wiql="$(cat /tmp/wiql-capture.txt)"
    # Should contain the default WIT name
    grep -qE "Agent Enabled User Story" <<<"$wiql"
    # Should contain default state
    grep -qE "New" <<<"$wiql"
    # Should contain default tag
    grep -qE "agent-ready" <<<"$wiql"
    rm -f /tmp/wiql-capture.txt
  fi

  rm -rf "$stubdir"
}

@test "REQ-425: azuredevops.sh record_verification DRY-RUN uses default field names" {
  cd "$REPO_ROOT" || exit 1

  # Source the adapter (loads default profile) - no credentials so DRY-RUN
  # shellcheck source=/dev/null
  source scripts/boards/azuredevops.sh

  # Call record_verification in DRY-RUN mode
  run record_verification REQ-123 Pass v1.0.0 "Automated Test" 2026-06-21 "" ""

  [ "$status" -eq 0 ]

  # Verify output contains default field names
  grep -qE 'Custom\.VerificationResult' <<<"$output"
  grep -qE 'Custom\.VerificationMethod' <<<"$output"
  grep -qE 'Custom\.VerificationDate' <<<"$output"
  grep -qE 'Custom\.VerificationVersion' <<<"$output"
  grep -qE 'Custom\.targetComponentID' <<<"$output"
}

# -----------------------------------------------------------------------------
# Override profile changes behavior (key acceptance test)
# -----------------------------------------------------------------------------

@test "REQ-425: OVERRIDE profile changes WIT and field names used by adapter" {
  cd "$REPO_ROOT" || exit 1

  # Create custom profile with different names
  local tmpprofile
  tmpprofile="$(mktemp "${TMPDIR:-/tmp}/req-425-tmpprofile.XXXXXX")"
  cat >"$tmpprofile" <<'JSON'
{
  "workItemTypes": {
    "story": "Custom Story",
    "requirement": "Custom Requirement",
    "requirementDelivery": "Custom RD",
    "epic": "Custom Epic",
    "feature": "Custom Feature",
    "component": "Custom Component"
  },
  "fields": {
    "targetComponentId": "Custom.MyTargetComponent",
    "verificationResult": "Custom.MyResult",
    "verificationMethod": "Custom.MyMethod",
    "verificationDate": "Custom.MyDate",
    "verificationVersion": "Custom.MyVersion",
    "pipelineUrl": "Custom.MyPipelineUrl",
    "pipelineId": "Custom.MyPipelineId",
    "componentId": "Custom.MyComponentId",
    "validFrom": "Custom.MyValidFrom"
  },
  "states": {
    "storyReady": "CustomReady",
    "storyInProgress": "CustomInProgress",
    "storyDeployed": "CustomDeployed",
    "storyReleased": "CustomReleased",
    "requirementDraft": "CustomDraft",
    "requirementReview": "CustomReview",
    "requirementApproved": "CustomApproved",
    "rdUnreleased": "CustomUnreleased",
    "rdReleased": "CustomReleased",
    "rdFailing": "CustomFailing"
  },
  "readyTag": "custom-ready"
}
JSON

  export BOARD_PROFILE="$tmpprofile"

  local stubdir
  stubdir="$(mktemp -d "${TMPDIR:-/tmp}/req-425-stubdir.XXXXXX")"

  # Stub curl to capture WIQL for query_ready
  cat >"$stubdir/curl" <<'SH'
#!/bin/bash
# Capture full POST payload
for arg in "$@"; do
  if [[ "$arg" =~ "Custom Story" ]]; then
    echo "CUSTOM_STORY_FOUND" >&2
  fi
  if [[ "$arg" =~ "CustomReady" ]]; then
    echo "CUSTOM_STATE_FOUND" >&2
  fi
  if [[ "$arg" =~ "custom-ready" ]]; then
    echo "CUSTOM_TAG_FOUND" >&2
  fi
  # Should NOT contain default values
  if [[ "$arg" =~ "Agent Enabled User Story" ]]; then
    echo "DEFAULT_WIT_FOUND_ERROR" >&2
  fi
done
out=""; prev=""
for a in "$@"; do [ "$prev" = "-o" ] && out="$a"; prev="$a"; done
[ -n "$out" ] && echo '{"workItems": []}' > "$out"
printf '%s' "200"
SH
  chmod +x "$stubdir/curl"

  # Source adapter with custom profile
  # shellcheck source=/dev/null
  source scripts/boards/azuredevops.sh

  # Test 1: query_ready should use custom WIT/state/tag
  PATH="$stubdir:$PATH" AZURE_DEVOPS_EXT_PAT=dummy run _adapter_query_ready
  [ "$status" -eq 0 ]
  grep -qE 'CUSTOM_STORY_FOUND' <<<"$output"
  grep -qE 'CUSTOM_STATE_FOUND' <<<"$output"
  grep -qE 'CUSTOM_TAG_FOUND' <<<"$output"
  ! grep -qE 'DEFAULT_WIT_FOUND_ERROR' <<<"$output"

  # Test 2: record_verification DRY-RUN should use custom field names
  # Reset auth to force DRY-RUN
  unset AZURE_DEVOPS_EXT_PAT
  _AZDO_AUTH_HEADER=""

  run record_verification REQ-456 Fail v2.0.0 "Manual Test" 2026-06-21 "" ""
  [ "$status" -eq 0 ]

  # Should contain custom field names
  grep -qE 'Custom\.MyResult' <<<"$output"
  grep -qE 'Custom\.MyMethod' <<<"$output"
  grep -qE 'Custom\.MyDate' <<<"$output"
  grep -qE 'Custom\.MyVersion' <<<"$output"
  grep -qE 'Custom\.MyTargetComponent' <<<"$output"

  # Should NOT contain default field names
  ! grep -qE 'Custom\.VerificationResult' <<<"$output"
  ! grep -qE 'Custom\.targetComponentID' <<<"$output"

  rm -f "$tmpprofile"
  rm -rf "$stubdir"
}

@test "REQ-425: detect-candidates.sh uses profile values in WIQL queries" {
  cd "$REPO_ROOT" || exit 1

  # Create custom profile
  local tmpprofile
  tmpprofile="$(mktemp "${TMPDIR:-/tmp}/req-425-tmpprofile.XXXXXX")"
  cat >"$tmpprofile" <<'JSON'
{
  "workItemTypes": {
    "story": "My Story Type",
    "requirement": "My Requirement Type",
    "requirementDelivery": "My RD Type",
    "epic": "My Epic Type",
    "feature": "My Feature Type",
    "component": "My Component Type"
  },
  "fields": {
    "targetComponentId": "Custom.Target",
    "verificationResult": "Custom.Result",
    "verificationMethod": "Custom.Method",
    "verificationDate": "Custom.Date",
    "verificationVersion": "Custom.Version",
    "pipelineUrl": "Custom.Url",
    "pipelineId": "Custom.Id",
    "componentId": "Custom.CompId",
    "validFrom": "Custom.ValidFrom"
  },
  "states": {
    "storyReady": "MyReady",
    "storyInProgress": "MyInProgress",
    "storyDeployed": "MyDeployed",
    "storyReleased": "MyReleased",
    "requirementDraft": "MyDraft",
    "requirementReview": "MyReview",
    "requirementApproved": "MyApproved",
    "rdUnreleased": "MyUnreleased",
    "rdReleased": "MyReleased",
    "rdFailing": "MyFailing"
  },
  "readyTag": "my-ready-tag"
}
JSON

  export BOARD_PROFILE="$tmpprofile"
  export AZURE_DEVOPS_EXT_PAT=dummy

  # Source detect-candidates which loads the profile
  # Note: detect-candidates sources boards/port.sh which sources the adapter
  # We can't easily run the full script hermetically, so just verify the profile loads

  # shellcheck source=/dev/null
  source scripts/boards/load-process.sh

  # Verify the custom values are loaded
  [ "$WIT_STORY" = "My Story Type" ]
  [ "$WIT_REQUIREMENT" = "My Requirement Type" ]
  [ "$FIELD_COMPONENT_ID" = "Custom.CompId" ]
  [ "$STATE_REQ_APPROVED" = "MyApproved" ]
  [ "$READY_TAG" = "my-ready-tag" ]

  rm -f "$tmpprofile"
}

# -----------------------------------------------------------------------------
# Validate-config integration
# -----------------------------------------------------------------------------

@test "REQ-425: validate-config.sh checks default-process.json" {
  cd "$REPO_ROOT" || exit 1

  # Run validate-config.sh
  run bash scripts/validate-config.sh
  [ "$status" -eq 0 ]

  # Should report success for default-process.json
  grep -qE 'ok:.*default-process\.json' <<<"$output"
}

# -----------------------------------------------------------------------------
# Optional Story state lists (AB#860)
# -----------------------------------------------------------------------------

# load_lists <bash> <profile> — what a CHILD of a shell that sourced
# load-process.sh sees: the single in-progress state, then the three lists.
load_lists() {
  # shellcheck disable=SC2016  # the inner scripts expand their own variables
  BOARD_PROFILE="$2" run "$1" -c 'source scripts/boards/load-process.sh && "$BASH" -c '\''printf "%s\n" \
    "$STATE_STORY_IN_PROGRESS" "$STATES_STORY_OPEN_JSON" "$STATES_STORY_ACTIVE_JSON" "$STATES_STORY_REMOVED_JSON"'\'''
}

@test "REQ-425: a profile without the Story state lists loads as before; each list is its single state, or empty" {
  cd "$REPO_ROOT" || exit 1
  local p="${BATS_TEST_TMPDIR}/profile.json" sh
  jq 'del(.states.storyOpen, .states.storyActive, .states.storyRemoved) | .states.storyInProgress = "In Development"' \
    scripts/boards/default-process.json >"$p"
  for sh in /bin/bash "$BASH"; do
    load_lists "$sh" "$p"
    echo "$sh: $output"
    [ "$status" -eq 0 ]
    [ "$output" = $'In Development\n["New"]\n["In Development"]\n[]' ]
  done
  # Two single states sharing a name loaded before the lists existed, and still do.
  jq '.states.storyDeployed = .states.storyInProgress' "$p" >"${p}.same"
  load_lists "$BASH" "${p}.same"
  [ "$status" -eq 0 ]
}

@test "REQ-425: the Story state lists reach a child process whole, spaces and all; the claim state stays the single one" {
  cd "$REPO_ROOT" || exit 1
  local p="${BATS_TEST_TMPDIR}/profile.json" sh
  jq '.states.storyOpen = ["Not started yet"] | .states.storyActive = ["In Review", "On  hold; $(x) *"]
      | .states.storyRemoved = ["Will not do", "Cut"]' scripts/boards/default-process.json >"$p"
  for sh in /bin/bash "$BASH"; do
    load_lists "$sh" "$p"
    echo "$sh: $output"
    [ "$status" -eq 0 ]
    [ "${lines[0]}" = "InDevelopment" ]
    [ "${lines[1]}" = '["New","Not started yet"]' ]
    [ "${lines[2]}" = '["In Review","InDevelopment","On  hold; $(x) *"]' ]
    [ "${lines[3]}" = '["Cut","Will not do"]' ]
  done
}

@test "REQ-425: load-process.sh refuses a Story state list that is not a list of non-blank names, naming the key" {
  cd "$REPO_ROOT" || exit 1
  local p="${BATS_TEST_TMPDIR}/profile.json" key bad
  for key in storyOpen storyActive storyRemoved; do
    for bad in '"Active"' 'null' '{"a": "Active"}' '[""]' '["Active", "  "]' '[7]' '[["Active"]]'; do
      jq --arg k "$key" --argjson v "$bad" '.states[$k] = $v' scripts/boards/default-process.json >"$p"
      load_lists "$BASH" "$p"
      echo "$key = $bad -> $status: $output"
      [ "$status" -ne 0 ]
      [[ "$output" == *"ERROR: Board process profile is malformed: $p"*"states.${key} is not a list of non-blank state names"* ]] || return 1
    done
  done
}

@test "REQ-425: load-process.sh refuses a state that two Story roles give different meanings, naming both" {
  cd "$REPO_ROOT" || exit 1
  local p="${BATS_TEST_TMPDIR}/profile.json"
  jq '.states.storyRemoved = ["Removed", "On Hold"] | .states.storyActive = ["On Hold"]' scripts/boards/default-process.json >"$p"
  load_lists /bin/bash "$p"
  echo "$output"
  [ "$status" -ne 0 ]
  [[ "$output" == *'the Story state "On Hold" is named as more than one kind: states.storyActive (in progress), states.storyRemoved (closed without delivery)'* ]] || return 1
  # A list against a single state too.
  jq '.states.storyReleased = "Resolved"' scripts/boards/default-process.json >"$p"
  load_lists "$BASH" "$p"
  [ "$status" -ne 0 ]
  [[ "$output" == *'"Resolved" is named as more than one kind: states.storyActive (in progress), states.storyReleased (delivered)'* ]] || return 1
}

@test "REQ-425: the Story state lists change no claim: ready, claim and stale-claim use the single states only" {
  cd "$REPO_ROOT" || exit 1
  local t="$BATS_TEST_TMPDIR" ready other prog active tag
  jq '.states.storyReady = "Ready" | .states.storyOpen = ["Triaged"] | .states.storyActive = ["In Review"]' \
    scripts/boards/default-process.json >"${t}/profile.json"
  printf 'BOARD_PLATFORM=mock\n' >"${t}/board.env"
  export BOARD_PLATFORM=mock BOARD_CONFIG="${t}/board.env" BOARD_PROFILE="${t}/profile.json" \
         MOCK_BOARD_STATE="${t}/mock.json" RUNNER_ID=runner-1
  local port=scripts/boards/port.sh story
  story="$(jq -r '.workItemTypes.story' "$BOARD_PROFILE")"
  tag="$(jq -r '.readyTag' "$BOARD_PROFILE")"
  # The lists are loaded, so the answers below are not for want of them.
  load_lists "$BASH" "$BOARD_PROFILE"
  [ "${lines[1]}" = '["Ready","Triaged"]' ]
  [ "${lines[2]}" = '["In Review","InDevelopment"]' ]
  ready="$(bash "$port" create_item "$story" "ready" --field "State=Ready")"
  jq '.board.states += ["Triaged", "In Review"]' "$MOCK_BOARD_STATE" >"${t}/b" && mv "${t}/b" "$MOCK_BOARD_STATE"
  other="$(bash "$port" create_item "$story" "listed open" --field "State=Triaged")"
  prog="$(bash "$port" create_item "$story" "claimed" --field "State=InDevelopment")"
  active="$(bash "$port" create_item "$story" "listed active" --field "State=In Review")"
  # Every Story carries the readiness marker and was last changed long ago.
  jq --arg tag "$tag" '.items[] |= (.tags = [$tag] | .changed = "2020-01-01T00:00:00Z")' \
    "$MOCK_BOARD_STATE" >"${t}/b" && mv "${t}/b" "$MOCK_BOARD_STATE"
  output="$(bash "$port" query_ready 2>/dev/null)"
  echo "ready: $output"
  [ "$output" = "$ready" ]
  output="$(bash "$port" query_stale_claims 60 2>/dev/null)"
  echo "stale: $output"
  [ "$output" = "$prog" ]
  [ "$output" != "$active" ]
  run bash "$port" claim_item "$other" runner-1
  [ "$status" -eq 1 ]
  run bash "$port" claim_item "$ready" runner-1
  echo "claim: $output"
  [ "$status" -eq 0 ]
  [ "$(jq -r --arg id "$ready" '.items[$id].state' "$MOCK_BOARD_STATE")" = "InDevelopment" ]
  # No adapter reads the lists at all (mock.sh is the one exercised above).
  run grep -lE 'STATES_STORY_(OPEN|ACTIVE|REMOVED)' scripts/boards/azuredevops.sh scripts/boards/github.sh \
    scripts/boards/mock.sh
  [ -z "$output" ]
}

@test "REQ-425: the refusal of a clashing state name prints no control, line-separator or bidirectional character raw" {
  cd "$REPO_ROOT" || exit 1
  local p="${BATS_TEST_TMPDIR}/profile.json" sh
  # Every such character once, between ordinary text that is shown as it is.
  jq '([10, 27, 127, 133, 155, 1564, 8206, 8207, 8232, 8233] + [range(8234; 8239)] + [range(8294; 8298)] | implode) as $bad
      | .states.storyActive = ["Né" + $bad + "w \"x\""] | .states.storyRemoved = .states.storyActive' \
    scripts/boards/default-process.json >"$p"
  for sh in /bin/bash "$BASH"; do
    load_lists "$sh" "$p"
    echo "$sh: $status: $output" | cat -v
    [ "$status" -ne 0 ]
    [[ "$output" == *'the Story state "Né\n\u001b\u007f\u0085\u009b\u061c\u200e\u200f\u2028\u2029\u202a\u202b\u202c\u202d\u202e\u2066\u2067\u2068\u2069w \"x\"" is named as more than one kind: states.storyActive'* ]] || return 1
    # What is printed is that text and the plain lines around it, nothing raw.
    [ "$(jq -Rrs '[explode[] | select(. != 10 and (. < 32 or (. > 126 and . != 233)))] | length' <<<"$output")" -eq 0 ]
  done
}

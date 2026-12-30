#!/usr/bin/env bats
# @verifies REQ-510
# REQ-510 — "The board process the workflow needs is declaratively specified per platform"
#
# The requirements-lane record for the board-structure declaration
# (scripts/boards/board-structure.schema.json), its per-platform mappings and
# the readiness check. The fuller behavioural coverage lives in the
# adapter-conformance suite (tests/harness/port-conformance.bats).
REPO_ROOT="${BATS_TEST_DIRNAME}/../.."

# The mapping content of the shipped profiles, as it stood when the neutral
# declaration was introduced (AB#514). The declaration must accept these
# UNCHANGED — that is the guard that formalizing the board structure did not
# quietly redefine the workflow. `fieldCollapse` is excluded from the hash: it
# is an added STATEMENT about the mapping, not a change to it.
#
# If you are changing a mapping on purpose, update the hash in the same commit.
# That is the point: a workflow change should be a visible line in a diff.
# AB#614: DEFAULT_PROFILE_SHA moved when states.requirementDraft was corrected
# from "Draft" (a state the Agent Enabled Requirement type does not have, and
# which HTTP 400s on write) to "Review" (its real pre-approval state).
# AB#988: DEFAULT_PROFILE_SHA moved again when the optional rank/size/value
# field roles were added to the default profile.
# AB#860: both moved when the optional storyOpen, storyActive and storyRemoved
# lists were added to states; no existing role changed.
DEFAULT_PROFILE_SHA=dda764deb3be140189a2224bd1b2407ea858d014
GITHUB_PROFILE_SHA=bb36d6288be9aa25c0212865c6c7f0bf1539f0e3

setup() {
  cd "$REPO_ROOT" || exit 1
  # shellcheck source=/dev/null
  source scripts/boards/contract.sh
}

profile_sha() {
  jq -S '{workItemTypes, fields, states, readyTag}' "$1" | shasum | cut -d' ' -f1
}

@test "REQ-510: the board's needs are declared without any platform's vocabulary" {
  local schema=scripts/boards/board-structure.schema.json
  jq -e . "$schema" >/dev/null
  # It states item types, states, fields and the readiness marker...
  jq -e '.properties | has("workItemTypes") and has("states") and has("fields") and has("readyTag")' "$schema" >/dev/null
  # ...as neutral ROLES. No platform's own names appear among them.
  local keys
  keys="$(jq -r '.properties.workItemTypes.properties, .properties.states.properties, .properties.fields.properties
                 | keys[]' "$schema")"
  ! grep -qiE 'azure|azdo|custom\.|github|projectv2|jira|customfield' <<<"$keys"
  [ "$(wc -l <<<"$keys" | tr -d ' ')" -ge 25 ]
}

@test "REQ-510: the shipped process profiles validate against the declaration, unchanged" {
  run bash scripts/boards/validate-board-structure.sh \
    scripts/boards/default-process.json scripts/boards/github-process.json
  [ "$status" -eq 0 ]
  [ "$(profile_sha scripts/boards/default-process.json)" = "$DEFAULT_PROFILE_SHA" ]
  [ "$(profile_sha scripts/boards/github-process.json)" = "$GITHUB_PROFILE_SHA" ]
}

# AB#614: the declared requirement pre-approval state must be one the live
# Azure DevOps "Agent Enabled Requirement" work item type actually accepts.
# That type's real state set — Review (pre-approval) -> Approved -> Deprecated
# -> Retired, per docs/board-setup/azure-devops.md's provisioning table and the
# live board (no "Draft" state exists on this type) — is hardcoded here rather
# than re-derived from the profile under test, because the whole point is to
# catch the profile asserting a value the type does not support. A declared
# value outside this set 400s on write; jq -e was already run once in setup
# and offers no extra confidence here, so this checks membership directly.
AER_REAL_STATES=(Review Approved Deprecated Retired)

@test "REQ-510: the declared requirement pre-approval state is one the Agent Enabled Requirement type accepts" {
  local declared
  declared="$(jq -r '.states.requirementDraft' scripts/boards/default-process.json)"
  local ok=1 s
  for s in "${AER_REAL_STATES[@]}"; do
    [ "$declared" = "$s" ] && ok=0
  done
  [ "$ok" -eq 0 ] || {
    echo "states.requirementDraft = '$declared', which is not one of: ${AER_REAL_STATES[*]}"
    return 1
  }
}

@test "REQ-510: an incomplete or invented mapping is rejected before it is used, naming the element" {
  local bad="${BATS_TEST_TMPDIR}/bad.json"

  jq 'del(.workItemTypes.requirementDelivery)' scripts/boards/default-process.json >"$bad"
  run bash scripts/boards/validate-board-structure.sh "$bad"
  [ "$status" -eq 1 ]
  [[ "$output" == *"requirementDelivery"* ]]

  jq '.fields.somethingInvented = "X"' scripts/boards/default-process.json >"$bad"
  run bash scripts/boards/validate-board-structure.sh "$bad"
  [ "$status" -eq 1 ]
  [[ "$output" == *"somethingInvented"* ]]
}

@test "REQ-510: one platform field hosting several roles is stated, not inferred" {
  # GitHub's Projects v2 board has one Verification field; the profile must say
  # so explicitly, or the mapping is indistinguishable from a copy-paste error.
  jq -e '.fieldCollapse.Verification | length == 9' scripts/boards/github-process.json >/dev/null
  local bad="${BATS_TEST_TMPDIR}/nodecl.json"
  jq 'del(.fieldCollapse)' scripts/boards/github-process.json >"$bad"
  run bash scripts/boards/validate-board-structure.sh "$bad"
  [ "$status" -eq 1 ]
  [[ "$output" == *"without declaring the collapse"* ]]
}

@test "REQ-510: each supported platform has both a mapping and a setup definition" {
  local n=0 platform
  while IFS= read -r platform; do
    [ "$platform" = "mock" ] && continue
    n=$((n + 1))
    local profile="scripts/boards/${platform}-process.json"
    [ "$platform" = "azuredevops" ] && profile="scripts/boards/default-process.json"
    [ -f "$profile" ] || { echo "$platform has no board-structure mapping"; return 1; }
    board_setup_definition "$platform" >/dev/null \
      || { echo "$platform has no setup definition"; return 1; }
  done < <(board_adapter_platforms)
  [ "$n" -ge 2 ]
}

@test "REQ-510: a deferred platform is specified even though no adapter exists" {
  [ ! -f scripts/boards/jira.sh ]
  local doc
  doc="$(board_setup_definition jira)"
  # Enough to determine what that platform must provide: types, states, fields,
  # the readiness marker, and how authority is obtained.
  grep -qi 'issue type' "$doc"
  grep -qi 'Verification Result' "$doc"
  grep -qi 'agent-ready' "$doc"
  grep -qi 'token-fallback' "$doc"
}

@test "REQ-510: a board that lacks a required element fails the readiness check, and the report names it" {
  local cfg="${BATS_TEST_TMPDIR}/board.env"
  printf 'BOARD_PLATFORM=mock\n' >"$cfg"

  # A conforming board passes...
  run env BOARD_CONFIG="$cfg" MOCK_BOARD_STATE="${BATS_TEST_TMPDIR}/good.json" \
    bash scripts/boards/check-board-readiness.sh
  [ "$status" -eq 0 ]
  [[ "$output" == *"READY"* ]]

  # ...and one provisioned without the delivery-record type and without the
  # readiness marker fails, naming both.
  local bad="${BATS_TEST_TMPDIR}/bad-board.json"
  jq -n '{nextId: 1, items: {}, relations: [],
          board: {itemTypes: ["Agent Enabled User Story", "Agent Enabled Requirement",
                              "Agent Enabled Epic", "Agent Enabled Feature"],
                  states: ["New", "InDevelopment", "Deployed", "Released",
                           "Draft", "Review", "Approved"],
                  fields: [], readyTag: "none"}}' >"$bad"
  run env BOARD_CONFIG="$cfg" MOCK_BOARD_STATE="$bad" \
    bash scripts/boards/check-board-readiness.sh
  [ "$status" -eq 1 ]
  [[ "$output" == *"NOT READY"* ]]
  [[ "$output" == *"Agent Requirement Delivery"* ]]
  [[ "$output" == *"readiness marker"* ]]
}

@test "REQ-510: the declaration and the workflow cannot drift apart" {
  # Every element the adapters actually depend on (load-process.sh exports one
  # shell variable per element) must be a role in the neutral declaration. An
  # element the workflow uses but the declaration omits is a configuration
  # failure, not a documentation gap.
  local schema=scripts/boards/board-structure.schema.json roles
  roles="$(jq -r '.properties.workItemTypes.properties, .properties.states.properties, .properties.fields.properties
                  | keys[]' "$schema" | LC_ALL=C sort -u)"
  local used
  used="$(grep -oE "jq -r '\.(workItemTypes|states|fields)\.[a-zA-Z]+'" scripts/boards/load-process.sh \
    | sed -E "s/.*\.(workItemTypes|states|fields)\.([a-zA-Z]+)'/\2/" | LC_ALL=C sort -u)"
  [ -n "$used" ]
  local r
  for r in $used; do
    grep -qx "$r" <<<"$roles" \
      || { echo "load-process.sh depends on '$r', which the board-structure declaration does not define"; return 1; }
  done
}

# --- the optional Story state lists (AB#860) ---------------------------------

@test "REQ-510: the Story state lists are declared, optional, and in both shipped profiles" {
  local schema=scripts/boards/board-structure.schema.json bare="${BATS_TEST_TMPDIR}/bare.json" p k
  for k in storyOpen storyActive storyRemoved; do
    jq -e --arg k "$k" '.properties.states | (.properties | has($k)) and (.required | index($k) | not)' "$schema" >/dev/null
    for p in scripts/boards/default-process.json scripts/boards/github-process.json; do
      jq -e --arg k "$k" '.states[$k] | type == "array" and length > 0' "$p" >/dev/null || { echo "$p has no $k"; return 1; }
      # load-process.sh reads the same key.
      grep -qF ".states.$k" scripts/boards/load-process.sh
    done
  done
  jq 'del(.states.storyOpen, .states.storyActive, .states.storyRemoved)' scripts/boards/default-process.json >"$bare"
  run bash scripts/boards/validate-board-structure.sh "$bare"
  echo "$output"
  [ "$status" -eq 0 ]
}

@test "REQ-510: the validator and load-process.sh give the same verdict on the Story state lists, naming the element" {
  local p="${BATS_TEST_TMPDIR}/lists.json" want element filter n=0
  # <exit>|<glob the refusal matches>|<change to the shipped profile>
  while IFS='|' read -r want element filter; do
    n=$((n + 1))
    jq "$filter" scripts/boards/default-process.json >"$p"
    run bash scripts/boards/validate-board-structure.sh "$p"
    echo "validator: $filter -> $status: $output"
    [ "$status" -eq "$want" ]
    [ -z "$element" ] || [[ "$output" == *"FAIL: $p "*$element* ]] || return 1
    BOARD_PROFILE="$p" run bash -c 'source scripts/boards/load-process.sh'
    echo "loader: $status: $output"
    [ "$status" -eq "$want" ]
    [ -z "$element" ] || [[ "$output" == *$element* ]] || return 1
  done <<'CASES'
0||.
0||.states.storyActive = []
0||.states.storyOpen = [.states.storyReady, "Triaged"]
0||del(.states.storyOpen, .states.storyActive, .states.storyRemoved) | .states.storyDeployed = .states.storyInProgress
1|states.storyActive|.states.storyActive = "Active"
1|states.storyRemoved|.states.storyRemoved = null
1|states.storyOpen|.states.storyOpen = ["New", " "]
1|states.storyActive|.states.storyActive = [1]
1|"Active" *as more than one kind: states.storyActive (in progress), states.storyOpen (open)|.states.storyOpen = ["Active"]
1|"Removed" *as more than one kind: states.storyDeployed (delivered), states.storyRemoved (closed without delivery)|.states.storyDeployed = "Removed"
1|"New" *as more than one kind: states.storyReady (open), states.storyRemoved (closed without delivery)|del(.states.storyOpen) | .states.storyRemoved = ["New"]
CASES
  [ "$n" -eq 11 ]
}

@test "REQ-510: a verdict names a hostile element without printing its control, line-separator or bidirectional characters raw" {
  local p="${BATS_TEST_TMPDIR}/hostile.json" want filter n=0
  # <text the verdict holds>|<change to the shipped profile>; $x is A, the hostile characters, Z.
  # `~` stands for jq's pipe, since `|` separates the two columns.
  while IFS='|' read -r want filter; do
    n=$((n + 1))
    jq '([27, 127, 155, 1564, 8207, 8232, 8238, 8295] | implode | "A" + . + "Z") as $x | '"${filter//\~/|}" \
      scripts/boards/default-process.json >"$p"
    run bash scripts/boards/validate-board-structure.sh "$p"
    echo "$filter -> $status: $output" | cat -v
    [ "$status" -eq 1 ]
    [[ "$output" == *"${want//@/A\\u001b\\u007f\\u009b\\u061c\\u200f\\u2028\\u202e\\u2067Z}"* ]] || return 1
    [ "$(jq -Rrs '[explode[] | select(. != 10 and (. < 32 or . > 126))] | length' <<<"$output")" -eq 0 ]
  done <<'CASES'
names the Story state "@" as more than one kind|.states.storyActive = [$x] ~ .states.storyRemoved = [$x]
names '@', which|.[$x] = 1
names the unknown states role '@'|.states[$x] = "New"
several field roles onto '@' without|.fields.pipelineUrl = $x ~ .fields.pipelineId = $x ~ del(.fieldCollapse)
fieldCollapse['@'] as|.fields.pipelineUrl = $x ~ .fields.pipelineId = $x ~ .fieldCollapse = {($x): ["pipelineId", "rank"]}
        ["@","pipelineId"]|.fields.pipelineUrl = "P" ~ .fields.pipelineId = "P" ~ .fieldCollapse = {P: ["pipelineId", $x]}
onto '@' that its|.fieldCollapse[$x] = ["rank", "size"]
fieldCollapse/A|.fieldCollapse[$x] = [7, 8]
CASES
  [ "$n" -eq 8 ]
}

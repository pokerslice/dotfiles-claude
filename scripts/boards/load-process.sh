#!/usr/bin/env bash
# load-process.sh — Load per-project board process profile and fail closed when missing/incomplete.
#
# Resolves a process profile JSON containing work item types, custom fields, states, and tags
# specific to the project's process template (e.g., Agile-with-Agent-Support).
#
# Resolution order:
#   1. $BOARD_PROFILE if set (explicit path)
#   2. board-process.json at git repo root (git rev-parse --show-toplevel)
#   3. scripts/boards/default-process.json (shipped default for this project)
#
# FAIL CLOSED: If a referenced profile file is missing or required keys are absent,
# prints a clear error and returns non-zero.
#
# Exports shell variables for use by board adapters:
#   WIT_STORY, WIT_REQUIREMENT, WIT_RD, WIT_EPIC, WIT_FEATURE, WIT_COMPONENT
#   FIELD_TARGET_COMPONENT_ID, FIELD_RESULT, FIELD_METHOD, FIELD_DATE, FIELD_VERSION,
#   FIELD_PIPELINE_URL, FIELD_PIPELINE_ID, FIELD_COMPONENT_ID, FIELD_VALID_FROM
#   FIELD_RANK — OPTIONAL: empty when the profile has no fields.rank (AB#988).
#     fields.size / fields.value are recorded profile data with no reader, so
#     they are not exported.
#   STATE_STORY_READY, STATE_STORY_IN_PROGRESS, STATE_STORY_DEPLOYED, STATE_STORY_RELEASED,
#   STATE_REQ_DRAFT, STATE_REQ_REVIEW, STATE_REQ_APPROVED,
#   STATE_RD_UNRELEASED, STATE_RD_RELEASED, STATE_RD_FAILING
#   READY_TAG
#   STATES_STORY_OPEN_JSON, STATES_STORY_ACTIVE_JSON, STATES_STORY_REMOVED_JSON
#     — each a JSON array of Story state names on one line (AB#860), so a name
#     holding spaces needs no word-splitting: read it with jq (--argjson).
#     OPEN is storyReady plus the optional states.storyOpen; ACTIVE is
#     storyInProgress plus the optional states.storyActive; REMOVED is the
#     optional states.storyRemoved, else []. They say how a report counts a
#     Story. Claims and the ready query use the single STATE_STORY_* above.
# and sets (not exported) BOARD_PROCESS_PROFILE_FILE, the resolved profile path.
#
# Usage: source this file before calling board adapters.
set -euo pipefail
# Every jq here runs without the user's ~/.jq (AB#1054): see home/hooks/jq-neutral.sh.
# shellcheck source=/dev/null
[ ! -f "$(dirname -- "${BASH_SOURCE[0]}")/../../home/hooks/jq-neutral.sh" ] \
  || . "$(dirname -- "${BASH_SOURCE[0]}")/../../home/hooks/jq-neutral.sh"

# Resolve process profile file location
_process_profile_file="${BOARD_PROFILE:-}"

if [ -z "$_process_profile_file" ]; then
  # Try to find git repo root for board-process.json
  if git rev-parse --show-toplevel >/dev/null 2>&1; then
    _git_root="$(git rev-parse --show-toplevel)"
    if [ -f "${_git_root}/board-process.json" ]; then
      _process_profile_file="${_git_root}/board-process.json"
    fi
  fi
fi

# Fallback to the shipped default for the active platform. BOARD_PLATFORM is set
# by load-config.sh (sourced by port.sh before the adapter sources this file).
if [ -z "$_process_profile_file" ]; then
  # Find the default profile relative to this script
  _script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
  if [ "${BOARD_PLATFORM:-azuredevops}" = "github" ] && [ -f "${_script_dir}/github-process.json" ]; then
    _process_profile_file="${_script_dir}/github-process.json"
  else
    _process_profile_file="${_script_dir}/default-process.json"
  fi
fi

# Check if profile file exists
if [ ! -f "$_process_profile_file" ]; then
  echo "ERROR: Board process profile not found: $_process_profile_file" >&2
  echo "" >&2
  echo "Board operations require a process profile JSON containing work item types," >&2
  echo "custom field names, states, and tags for your Azure DevOps process template." >&2
  echo "" >&2
  echo "Create board-process.json at your project root to override the default," >&2
  echo "or set BOARD_PROFILE=/path/to/profile.json to use a custom location." >&2
  return 1
fi

# Validate JSON format
if ! jq empty "$_process_profile_file" >/dev/null 2>&1; then
  echo "ERROR: Board process profile is not valid JSON: $_process_profile_file" >&2
  return 1
fi

# Extract and validate required keys
_missing_keys=()

# Work Item Types
if ! jq -e '.workItemTypes.story' "$_process_profile_file" >/dev/null 2>&1; then
  _missing_keys+=("workItemTypes.story")
fi
if ! jq -e '.workItemTypes.requirement' "$_process_profile_file" >/dev/null 2>&1; then
  _missing_keys+=("workItemTypes.requirement")
fi
if ! jq -e '.workItemTypes.requirementDelivery' "$_process_profile_file" >/dev/null 2>&1; then
  _missing_keys+=("workItemTypes.requirementDelivery")
fi
if ! jq -e '.workItemTypes.epic' "$_process_profile_file" >/dev/null 2>&1; then
  _missing_keys+=("workItemTypes.epic")
fi
if ! jq -e '.workItemTypes.feature' "$_process_profile_file" >/dev/null 2>&1; then
  _missing_keys+=("workItemTypes.feature")
fi
if ! jq -e '.workItemTypes.component' "$_process_profile_file" >/dev/null 2>&1; then
  _missing_keys+=("workItemTypes.component")
fi

# Fields
if ! jq -e '.fields.targetComponentId' "$_process_profile_file" >/dev/null 2>&1; then
  _missing_keys+=("fields.targetComponentId")
fi
if ! jq -e '.fields.verificationResult' "$_process_profile_file" >/dev/null 2>&1; then
  _missing_keys+=("fields.verificationResult")
fi
if ! jq -e '.fields.verificationMethod' "$_process_profile_file" >/dev/null 2>&1; then
  _missing_keys+=("fields.verificationMethod")
fi
if ! jq -e '.fields.verificationDate' "$_process_profile_file" >/dev/null 2>&1; then
  _missing_keys+=("fields.verificationDate")
fi
if ! jq -e '.fields.verificationVersion' "$_process_profile_file" >/dev/null 2>&1; then
  _missing_keys+=("fields.verificationVersion")
fi
if ! jq -e '.fields.pipelineUrl' "$_process_profile_file" >/dev/null 2>&1; then
  _missing_keys+=("fields.pipelineUrl")
fi
if ! jq -e '.fields.pipelineId' "$_process_profile_file" >/dev/null 2>&1; then
  _missing_keys+=("fields.pipelineId")
fi
if ! jq -e '.fields.componentId' "$_process_profile_file" >/dev/null 2>&1; then
  _missing_keys+=("fields.componentId")
fi
if ! jq -e '.fields.validFrom' "$_process_profile_file" >/dev/null 2>&1; then
  _missing_keys+=("fields.validFrom")
fi

# States
if ! jq -e '.states.storyReady' "$_process_profile_file" >/dev/null 2>&1; then
  _missing_keys+=("states.storyReady")
fi
if ! jq -e '.states.storyInProgress' "$_process_profile_file" >/dev/null 2>&1; then
  _missing_keys+=("states.storyInProgress")
fi
if ! jq -e '.states.storyDeployed' "$_process_profile_file" >/dev/null 2>&1; then
  _missing_keys+=("states.storyDeployed")
fi
if ! jq -e '.states.storyReleased' "$_process_profile_file" >/dev/null 2>&1; then
  _missing_keys+=("states.storyReleased")
fi
if ! jq -e '.states.requirementDraft' "$_process_profile_file" >/dev/null 2>&1; then
  _missing_keys+=("states.requirementDraft")
fi
if ! jq -e '.states.requirementReview' "$_process_profile_file" >/dev/null 2>&1; then
  _missing_keys+=("states.requirementReview")
fi
if ! jq -e '.states.requirementApproved' "$_process_profile_file" >/dev/null 2>&1; then
  _missing_keys+=("states.requirementApproved")
fi
if ! jq -e '.states.rdUnreleased' "$_process_profile_file" >/dev/null 2>&1; then
  _missing_keys+=("states.rdUnreleased")
fi
if ! jq -e '.states.rdReleased' "$_process_profile_file" >/dev/null 2>&1; then
  _missing_keys+=("states.rdReleased")
fi
if ! jq -e '.states.rdFailing' "$_process_profile_file" >/dev/null 2>&1; then
  _missing_keys+=("states.rdFailing")
fi

# Ready tag
if ! jq -e '.readyTag' "$_process_profile_file" >/dev/null 2>&1; then
  _missing_keys+=("readyTag")
fi

# Check for missing keys
if [ ${#_missing_keys[@]} -gt 0 ]; then
  echo "ERROR: Board process profile is incomplete: $_process_profile_file" >&2
  echo "" >&2
  echo "Missing required keys:" >&2
  for key in "${_missing_keys[@]}"; do
    echo "  - $key" >&2
  done
  echo "" >&2
  echo "See scripts/boards/default-process.json for the required schema." >&2
  return 1
fi

# The OPTIONAL Story state lists (AB#860). Each must be a list of non-blank
# names, and a listed state may not also be named as another kind of Story
# state: a reader would have to pick one of the two silently. A profile with none
# of the lists has nothing to refuse here. The kinds are the x-storyKind
# annotations of board-structure.schema.json, restated so that loading a profile
# needs no second file; tests/requirements/req-510.bats holds the two to the
# same verdicts. A state name is shown as JSON with DEL, the C1 controls, the
# line separators and the bidirectional controls escaped too (tojson escapes only
# the C0 ones), so the message carries none of them to the terminal.
# DEFERRED: AB#1143 — report-list-fault-stops-port: a fault in these lists, which only a report reads, refuses the whole profile, claims included.
_profile_faults="$(jq -r '
  def hex4: [(. / 4096 | floor) % 16, (. / 256 | floor) % 16, (. / 16 | floor) % 16, . % 16]
            | map("0123456789abcdef"[.:(. + 1)]) | add;
  def shown: tojson | explode
    | map(if (. >= 127 and . <= 159) or . == 1564 or . == 8206 or . == 8207
             or (. >= 8232 and . <= 8238) or (. >= 8294 and . <= 8297)
          then "\\u" + hex4 else [.] | implode end) | add;
  .states as $s
  | [("storyOpen", "storyActive", "storyRemoved") | select(. as $k | $s | has($k))] as $lists
  | [$lists[] | select($s[.] | type != "array" or any(.[]; type != "string" or (test("\\S") | not)))] as $bad
  | if $bad != [] then $bad[] | "states.\(.) is not a list of non-blank state names"
    else
      [ {storyReady: "open", storyOpen: "open", storyInProgress: "in progress", storyActive: "in progress",
         storyDeployed: "delivered", storyReleased: "delivered", storyRemoved: "closed without delivery"}
        | to_entries[] | . as $r | $s[$r.key] | (arrays | .[]), strings
        | {name: ., role: $r.key, kind: $r.value} ]
      | group_by(.name)[]
      | select((map(.kind) | unique | length) > 1 and any(.[]; .role | IN($lists[])))
      | "the Story state \(.[0].name | shown) is named as more than one kind: "
        + (map("states.\(.role) (\(.kind))") | unique | join(", "))
    end' "$_process_profile_file")" || _profile_faults="the Story state lists could not be read"
if [ -n "$_profile_faults" ]; then
  echo "ERROR: Board process profile is malformed: $_process_profile_file" >&2
  echo "" >&2
  while IFS= read -r _fault; do
    echo "  - $_fault" >&2
  done <<<"$_profile_faults"
  echo "" >&2
  echo "See scripts/boards/board-structure.schema.json for the declaration." >&2
  return 1
fi

# Export all variables from the profile
export WIT_STORY
WIT_STORY="$(jq -r '.workItemTypes.story' "$_process_profile_file")"
export WIT_REQUIREMENT
WIT_REQUIREMENT="$(jq -r '.workItemTypes.requirement' "$_process_profile_file")"
export WIT_RD
WIT_RD="$(jq -r '.workItemTypes.requirementDelivery' "$_process_profile_file")"
export WIT_EPIC
WIT_EPIC="$(jq -r '.workItemTypes.epic' "$_process_profile_file")"
export WIT_FEATURE
WIT_FEATURE="$(jq -r '.workItemTypes.feature' "$_process_profile_file")"
export WIT_COMPONENT
WIT_COMPONENT="$(jq -r '.workItemTypes.component' "$_process_profile_file")"

export FIELD_TARGET_COMPONENT_ID
FIELD_TARGET_COMPONENT_ID="$(jq -r '.fields.targetComponentId' "$_process_profile_file")"
export FIELD_RESULT
FIELD_RESULT="$(jq -r '.fields.verificationResult' "$_process_profile_file")"
export FIELD_METHOD
FIELD_METHOD="$(jq -r '.fields.verificationMethod' "$_process_profile_file")"
export FIELD_DATE
FIELD_DATE="$(jq -r '.fields.verificationDate' "$_process_profile_file")"
export FIELD_VERSION
FIELD_VERSION="$(jq -r '.fields.verificationVersion' "$_process_profile_file")"
export FIELD_PIPELINE_URL
FIELD_PIPELINE_URL="$(jq -r '.fields.pipelineUrl' "$_process_profile_file")"
export FIELD_PIPELINE_ID
FIELD_PIPELINE_ID="$(jq -r '.fields.pipelineId' "$_process_profile_file")"
export FIELD_COMPONENT_ID
FIELD_COMPONENT_ID="$(jq -r '.fields.componentId' "$_process_profile_file")"
export FIELD_VALID_FROM
FIELD_VALID_FROM="$(jq -r '.fields.validFrom' "$_process_profile_file")"

# OPTIONAL role (AB#988): not in the required set above, so a profile without
# it still loads. Empty when absent; the adapters treat an empty FIELD_RANK as
# "this board has no backlog rank" and say so, never guess a field name. The
# optional size and value roles have no reader and are not exported.
export FIELD_RANK
FIELD_RANK="$(jq -r '.fields.rank // empty' "$_process_profile_file")"

export STATE_STORY_READY
STATE_STORY_READY="$(jq -r '.states.storyReady' "$_process_profile_file")"
export STATE_STORY_IN_PROGRESS
STATE_STORY_IN_PROGRESS="$(jq -r '.states.storyInProgress' "$_process_profile_file")"
export STATE_STORY_DEPLOYED
STATE_STORY_DEPLOYED="$(jq -r '.states.storyDeployed' "$_process_profile_file")"
export STATE_STORY_RELEASED
STATE_STORY_RELEASED="$(jq -r '.states.storyReleased' "$_process_profile_file")"
# AB#614: "requirementDraft"/STATE_REQ_DRAFT is a historical name — the Agent
# Enabled Requirement type has no "Draft" state (Review -> Approved ->
# Deprecated -> Retired), so default-process.json's value here is "Review",
# the type's actual pre-approval state. Kept rather than renamed: the ripple
# reaches docs, the schema and other scripts beyond the board-port layer.
export STATE_REQ_DRAFT
STATE_REQ_DRAFT="$(jq -r '.states.requirementDraft' "$_process_profile_file")"
export STATE_REQ_REVIEW
STATE_REQ_REVIEW="$(jq -r '.states.requirementReview' "$_process_profile_file")"
export STATE_REQ_APPROVED
STATE_REQ_APPROVED="$(jq -r '.states.requirementApproved' "$_process_profile_file")"
export STATE_RD_UNRELEASED
STATE_RD_UNRELEASED="$(jq -r '.states.rdUnreleased' "$_process_profile_file")"
export STATE_RD_RELEASED
STATE_RD_RELEASED="$(jq -r '.states.rdReleased' "$_process_profile_file")"
export STATE_RD_FAILING
STATE_RD_FAILING="$(jq -r '.states.rdFailing' "$_process_profile_file")"

# One line of JSON each, never a space-joined string: see the header.
export STATES_STORY_OPEN_JSON
STATES_STORY_OPEN_JSON="$(jq -c '[.states.storyReady] + (.states.storyOpen // []) | unique' "$_process_profile_file")"
export STATES_STORY_ACTIVE_JSON
STATES_STORY_ACTIVE_JSON="$(jq -c '[.states.storyInProgress] + (.states.storyActive // []) | unique' "$_process_profile_file")"
export STATES_STORY_REMOVED_JSON
STATES_STORY_REMOVED_JSON="$(jq -c '.states.storyRemoved // [] | unique' "$_process_profile_file")"

export READY_TAG
READY_TAG="$(jq -r '.readyTag' "$_process_profile_file")"

# The resolved profile path, for a caller in THIS shell that needs the whole
# profile rather than the named roles above (the mock adapter provisions every
# declared item type and state, AB#738). Deliberately not exported: a child
# process resolves its own profile.
# shellcheck disable=SC2034  # read by the sourcing adapter (mock.sh)
BOARD_PROCESS_PROFILE_FILE="$_process_profile_file"
# ...and not inherited as exported either, if the caller's environment had it.
export -n BOARD_PROCESS_PROFILE_FILE

# Profile loaded successfully
unset _process_profile_file _git_root _script_dir _missing_keys _profile_faults _fault

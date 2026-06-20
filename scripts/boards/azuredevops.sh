#!/usr/bin/env bash
# azuredevops.sh — Azure DevOps board platform adapter for verification recording.
#
# Implements the record_verification interface for updating Requirement Delivery
# work items in Azure DevOps (org: kjell0687, project: KjellDev).
#
# DRY-RUN mode: when AZURE_DEVOPS_EXT_PAT is unset/empty, logs intended updates
# without making API calls. Keeps CI green without requiring secrets.
#
# Resilience: HTTP 404 (missing work item or RD) is logged and skipped, not fatal.
# Genuine errors (auth/connectivity/5xx) still fail the script.
set -euo pipefail

# Track outcomes across the run
SKIP_COUNT=0
ERROR_COUNT=0

# Azure DevOps configuration
AZDO_ORG="${AZDO_ORG:-kjell0687}"
AZDO_PROJECT="${AZDO_PROJECT:-KjellDev}"
AZDO_COMPONENT="${AZDO_COMPONENT:-dotfiles-claude}"
AZDO_COMPONENT_ID="${AZDO_COMPONENT_ID:-252}"  # Component work item ID for dotfiles-claude
AZDO_API_VERSION="7.1"

# classify_http_status — determine outcome for an HTTP status code
# Returns: 0 (success), 1 (skip/not-found), 2 (error)
classify_http_status() {
  local status="$1"
  local context="${2:-request}"

  case "$status" in
    200|201|204)
      # Success
      return 0
      ;;
    404)
      # Not found - skip, don't fail
      echo "  WARN: $context returned 404 (not found), skipping" >&2
      return 1
      ;;
    401|403)
      # Auth failure - hard error
      echo "  ERROR: $context returned $status (authentication/authorization failure)" >&2
      return 2
      ;;
    5*)
      # Server error - hard error
      echo "  ERROR: $context returned $status (server error)" >&2
      return 2
      ;;
    *)
      # Other client errors - hard error
      echo "  ERROR: $context returned $status (unexpected status)" >&2
      return 2
      ;;
  esac
}

# http_get — wrapper for GET requests with status classification
# Usage: http_get <url> <output_file> <context_description>
# Returns: 0 (success), 1 (skip), 2 (error)
http_get() {
  local url="$1"
  local output_file="$2"
  local context="$3"

  local http_status
  http_status="$(curl -s -w '%{http_code}' -o "$output_file" -u :"${AZURE_DEVOPS_EXT_PAT}" "$url")"

  classify_http_status "$http_status" "$context"
}

# http_patch — wrapper for PATCH requests with status classification
# Usage: http_patch <url> <json_data> <context_description>
# Returns: 0 (success), 1 (skip), 2 (error)
http_patch() {
  local url="$1"
  local data="$2"
  local context="$3"

  local response_file
  response_file="$(mktemp)"
  trap 'rm -f "${response_file:-}"' RETURN

  local http_status
  http_status="$(curl -s -w '%{http_code}' -o "$response_file" \
    -X PATCH \
    -u :"${AZURE_DEVOPS_EXT_PAT}" \
    -H "Content-Type: application/json-patch+json" \
    -d "$data" \
    "$url")"

  classify_http_status "$http_status" "$context"
}

# record_verification — update a requirement's RD with verification results
# Arguments: req_id result version method date pipeline_url pipeline_id
record_verification() {
  local req_id="$1"
  local result="$2"          # Pass or Fail
  local version="$3"         # e.g., v1.2.3
  local method="$4"          # e.g., "Automated Test"
  local date="$5"            # YYYY-MM-DD
  local pipeline_url="$6"
  local pipeline_id="$7"

  # Determine target state based on result
  local target_state
  if [ "$result" = "Pass" ]; then
    target_state="Released"
  else
    target_state="Failing"
  fi

  # DRY-RUN: if PAT is not set, log intended update and return
  if [ -z "${AZURE_DEVOPS_EXT_PAT:-}" ]; then
    echo "  [DRY-RUN] Would update RD for $req_id:"
    echo "    System.State: $target_state"
    echo "    Custom.VerificationResult: $result"
    echo "    Custom.VerificationMethod: $method"
    echo "    Custom.VerificationDate: $date"
    echo "    Custom.VerificationVersion: $version"
    echo "    Custom.targetComponentID: $AZDO_COMPONENT"
    if [ -n "$pipeline_url" ]; then
      echo "    Custom.PipelineUrl: $pipeline_url"
    fi
    if [ -n "$pipeline_id" ]; then
      echo "    Custom.PipelineId: $pipeline_id"
    fi
    echo "    Related link to Component: $AZDO_COMPONENT_ID"
    return 0
  fi

  # LIVE mode: update via Azure DevOps REST API
  # Set auth method to PAT (required per memory/azdo-mcp-auth-pat.md)
  export AZURE_DEVOPS_AUTH_METHOD=pat

  # Find the requirement work item by ID
  local req_work_item_id
  req_work_item_id="$(echo "$req_id" | grep -oE '[0-9]+')"

  # Find the RD child of this requirement
  # RDs are children of Requirements (System.Parent relationship)
  local azdo_base_url="https://dev.azure.com/${AZDO_ORG}/${AZDO_PROJECT}/_apis"
  local rd_id

  # Query for child work items (RDs) of the requirement
  local relations_url="${azdo_base_url}/wit/workitems/${req_work_item_id}?api-version=${AZDO_API_VERSION}&\$expand=relations"
  local relations_file
  relations_file="$(mktemp)"
  trap 'rm -f "${relations_file:-}"' RETURN

  local rc=0
  http_get "$relations_url" "$relations_file" "requirement $req_id lookup" || rc=$?
  case "$rc" in
    0)
      # Success, continue
      ;;
    1)
      # 404 - skip, non-fatal
      SKIP_COUNT=$((SKIP_COUNT + 1))
      return 0
      ;;
    *)
      # Error - record but do not abort
      ERROR_COUNT=$((ERROR_COUNT + 1))
      return 0
      ;;
  esac

  local relations_response
  relations_response="$(cat "$relations_file")"

  # Extract child work item IDs (rel="System.LinkTypes.Hierarchy-Forward")
  # and find the one that is an RD (filter by work item type)
  rd_id="$(echo "$relations_response" | jq -r '
    .relations[]?
    | select(.rel == "System.LinkTypes.Hierarchy-Forward")
    | .url
    | split("/")[-1]
  ' | while read -r child_id; do
    # Check if this child is an RD
    local child_url="${azdo_base_url}/wit/workitems/${child_id}?api-version=${AZDO_API_VERSION}"
    local child_file
    child_file="$(mktemp)"

    # Use http_get wrapper for resilient status handling
    local http_status
    http_status="$(curl -s -w '%{http_code}' -o "$child_file" -u :"${AZURE_DEVOPS_EXT_PAT}" "$child_url")"

    if [ "$http_status" = "200" ]; then
      local work_item_type
      work_item_type="$(jq -r '.fields."System.WorkItemType"' "$child_file")"
      rm -f "$child_file"
      if [ "$work_item_type" = "Agent Requirement Delivery" ]; then
        echo "$child_id"
        break
      fi
    else
      rm -f "$child_file"
    fi
  done | head -n1)"

  if [ -z "$rd_id" ]; then
    echo "  WARN: No RD found for $req_id (work item $req_work_item_id), skipping" >&2
    SKIP_COUNT=$((SKIP_COUNT + 1))
    return 0
  fi

  # Build JSON PATCH document for the RD update
  local patch_doc='[
    {"op": "add", "path": "/fields/System.State", "value": "'"$target_state"'"},
    {"op": "add", "path": "/fields/Custom.VerificationResult", "value": "'"$result"'"},
    {"op": "add", "path": "/fields/Custom.VerificationMethod", "value": "'"$method"'"},
    {"op": "add", "path": "/fields/Custom.VerificationDate", "value": "'"$date"'"},
    {"op": "add", "path": "/fields/Custom.VerificationVersion", "value": "'"$version"'"},
    {"op": "add", "path": "/fields/Custom.targetComponentID", "value": "'"$AZDO_COMPONENT"'"}
  '

  # Add pipeline evidence if provided
  if [ -n "$pipeline_url" ]; then
    patch_doc+=',{"op": "add", "path": "/fields/Custom.PipelineUrl", "value": "'"$pipeline_url"'"}'
  fi
  if [ -n "$pipeline_id" ]; then
    patch_doc+=',{"op": "add", "path": "/fields/Custom.PipelineId", "value": "'"$pipeline_id"'"}'
  fi

  patch_doc+=']'

  # PATCH the RD work item
  local update_url="${azdo_base_url}/wit/workitems/${rd_id}?api-version=${AZDO_API_VERSION}"
  rc=0
  http_patch "$update_url" "$patch_doc" "RD $rd_id update" || rc=$?
  case "$rc" in
    0)
      # Success, continue
      ;;
    1)
      # 404 - RD disappeared between lookup and update, skip non-fatal
      SKIP_COUNT=$((SKIP_COUNT + 1))
      return 0
      ;;
    *)
      # Error - record but do not abort
      ERROR_COUNT=$((ERROR_COUNT + 1))
      return 0
      ;;
  esac

  # Ensure the RD → Component Related link exists
  # Check existing relations
  local rd_relations_url="${azdo_base_url}/wit/workitems/${rd_id}?api-version=${AZDO_API_VERSION}&\$expand=relations"
  local rd_relations_file
  rd_relations_file="$(mktemp)"
  trap 'rm -f "${rd_relations_file:-}"' RETURN

  rc=0
  http_get "$rd_relations_url" "$rd_relations_file" "RD $rd_id relations lookup" || rc=$?
  if [ "$rc" -ne 0 ]; then
    # Already updated the RD fields, just log warning about link
    echo "  WARN: Could not verify component link for RD $rd_id" >&2
    return 0
  fi

  local rd_relations
  rd_relations="$(cat "$rd_relations_file")"

  # Check if Related link to component already exists
  local has_component_link
  has_component_link="$(echo "$rd_relations" | jq -r --arg comp_id "$AZDO_COMPONENT_ID" '
    .relations[]?
    | select(.rel == "System.LinkTypes.Related")
    | select(.url | endswith("/workitems/" + $comp_id))
    | "true"
  ' | head -n1)"

  if [ "$has_component_link" != "true" ]; then
    # Add the Related link to the component
    local component_url="https://dev.azure.com/${AZDO_ORG}/${AZDO_PROJECT}/_apis/wit/workitems/${AZDO_COMPONENT_ID}"
    local link_patch='[
      {"op": "add", "path": "/relations/-", "value": {
        "rel": "System.LinkTypes.Related",
        "url": "'"$component_url"'",
        "attributes": {"comment": "Component link"}
      }}
    ]'

    if ! http_patch "$update_url" "$link_patch" "RD $rd_id component link"; then
      # Non-fatal - RD already updated
      echo "  WARN: Could not add component link to RD $rd_id" >&2
    fi
  fi

  echo "  Updated RD $rd_id for $req_id: $result"
}

# get_exit_status — determine overall script exit status
# Returns 0 if only skips occurred, non-zero if any errors occurred
get_exit_status() {
  if [ "$ERROR_COUNT" -gt 0 ]; then
    echo "SUMMARY: $ERROR_COUNT error(s), $SKIP_COUNT skipped" >&2
    return 1
  elif [ "$SKIP_COUNT" -gt 0 ]; then
    echo "SUMMARY: $SKIP_COUNT missing requirement(s) skipped, no errors" >&2
    return 0
  else
    return 0
  fi
}

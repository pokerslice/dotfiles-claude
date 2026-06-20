#!/usr/bin/env bash
# azuredevops.sh — Azure DevOps board platform adapter for verification recording.
#
# Implements the record_verification interface for updating Requirement Delivery
# work items in Azure DevOps (org: kjell0687, project: KjellDev).
#
# DRY-RUN mode: when AZURE_DEVOPS_EXT_PAT is unset/empty, logs intended updates
# without making API calls. Keeps CI green without requiring secrets.
set -euo pipefail

# Azure DevOps configuration
AZDO_ORG="${AZDO_ORG:-kjell0687}"
AZDO_PROJECT="${AZDO_PROJECT:-KjellDev}"
AZDO_COMPONENT="${AZDO_COMPONENT:-dotfiles-claude}"
AZDO_COMPONENT_ID="${AZDO_COMPONENT_ID:-252}"  # Component work item ID for dotfiles-claude
AZDO_API_VERSION="7.1"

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
  local relations_response
  relations_response="$(curl -sSf -u :"${AZURE_DEVOPS_EXT_PAT}" "$relations_url")"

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
    local child_response
    child_response="$(curl -sSf -u :"${AZURE_DEVOPS_EXT_PAT}" "$child_url")"
    local work_item_type
    work_item_type="$(echo "$child_response" | jq -r '.fields."System.WorkItemType"')"
    if [ "$work_item_type" = "Agent Requirement Delivery" ]; then
      echo "$child_id"
      break
    fi
  done | head -n1)"

  if [ -z "$rd_id" ]; then
    echo "  Warning: No RD found for $req_id (work item $req_work_item_id), skipping" >&2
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
  curl -sSf -X PATCH \
    -u :"${AZURE_DEVOPS_EXT_PAT}" \
    -H "Content-Type: application/json-patch+json" \
    -d "$patch_doc" \
    "$update_url" >/dev/null

  # Ensure the RD → Component Related link exists
  # Check existing relations
  local rd_relations_url="${azdo_base_url}/wit/workitems/${rd_id}?api-version=${AZDO_API_VERSION}&\$expand=relations"
  local rd_relations
  rd_relations="$(curl -sSf -u :"${AZURE_DEVOPS_EXT_PAT}" "$rd_relations_url")"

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

    curl -sSf -X PATCH \
      -u :"${AZURE_DEVOPS_EXT_PAT}" \
      -H "Content-Type: application/json-patch+json" \
      -d "$link_patch" \
      "$update_url" >/dev/null
  fi

  echo "  Updated RD $rd_id for $req_id: $result"
}

#!/usr/bin/env bats
# @verifies REQ-353
# REQ-353 — "Board detector surfaces component coverage gaps"
REPO_ROOT="${BATS_TEST_DIRNAME}/../.."

setup() {
  # Isolate from ambient environment
  unset AZURE_DEVOPS_EXT_PAT
  unset BOARD_PLATFORM
  unset BOARD_CONFIG
  unset AZDO_ORG
  unset AZDO_PROJECT
  unset AZDO_COMPONENT
  unset AZDO_COMPONENT_ID

  # Prevent live AAD token acquisition (hermetic test safety)
  export AZDO_DISABLE_AAD=1

  # Create temp directory for stubs
  STUBDIR="$(mktemp -d "${TMPDIR:-/tmp}/req-353-stubdir.XXXXXX")"
  export STUBDIR

  # Create board.env for tests
  cat >"$STUBDIR/board.env" <<'EOF'
BOARD_PLATFORM=azuredevops
AZDO_ORG=test-org
AZDO_PROJECT=test-project
AZDO_COMPONENT=test-component
AZDO_COMPONENT_ID=999
EOF
  export BOARD_CONFIG="$STUBDIR/board.env"
}

teardown() {
  rm -rf "$STUBDIR"
}

@test "REQ-353: produces COVERAGE-GAP section" {
  # Create curl stub that returns empty results
  cat >"$STUBDIR/curl" <<'SH'
#!/bin/bash
out=""; prev=""
for a in "$@"; do [ "$prev" = "-o" ] && out="$a"; prev="$a"; done
if [ -n "$out" ]; then
  echo '{"workItems": []}' > "$out"
fi
printf '%s' "200"
SH
  chmod +x "$STUBDIR/curl"

  AZURE_DEVOPS_EXT_PAT=dummy PATH="$STUBDIR:$PATH" \
    run bash "${REPO_ROOT}/scripts/detect-candidates.sh"

  [ "$status" -eq 0 ]
  grep -qE '## COVERAGE-GAP' <<<"$output"
}

@test "REQ-353: Requirement with no delivering Story surfaces as COVERAGE-GAP" {
  # Create curl stub that returns a Requirement with no Story children
  cat >"$STUBDIR/curl" <<'SH'
#!/bin/bash
out=""; prev=""
for a in "$@"; do [ "$prev" = "-o" ] && out="$a"; prev="$a"; done

url="${!#}"

if [ -n "$out" ]; then
  if [[ "$url" == *"/wiql"* ]]; then
    # Check what type of query
    if [[ "$*" == *"Requirement"* ]] && [[ "$*" != *"Approved"* ]]; then
      # All Requirements query (for coverage gaps)
      echo '{"workItems": [{"id": 400}]}' > "$out"
    else
      echo '{"workItems": []}' > "$out"
    fi
  elif [[ "$url" == *"/workitems/400"* ]]; then
    # Get work item 400 - Requirement with no children (Approved state so it's checked)
    echo '{
      "id": 400,
      "fields": {
        "System.WorkItemType": "Requirement",
        "System.Title": "Orphan Requirement",
        "System.State": "Approved"
      },
      "relations": []
    }' > "$out"
  else
    echo '{"workItems": []}' > "$out"
  fi
fi
printf '%s' "200"
SH
  chmod +x "$STUBDIR/curl"

  AZURE_DEVOPS_EXT_PAT=dummy PATH="$STUBDIR:$PATH" \
    run bash "${REPO_ROOT}/scripts/detect-candidates.sh"

  [ "$status" -eq 0 ]
  grep -qE 'COVERAGE-GAP' <<<"$output"
  grep -qE '400.*Requirement.*Orphan Requirement.*No delivering Story' <<<"$output"
}

@test "REQ-353: Requirement with Story but no passing RD surfaces as COVERAGE-GAP" {
  # Create curl stub that returns a Requirement with Story but no passing RD
  cat >"$STUBDIR/curl" <<'SH'
#!/bin/bash
out=""; prev=""
for a in "$@"; do [ "$prev" = "-o" ] && out="$a"; prev="$a"; done

url="${!#}"

if [ -n "$out" ]; then
  if [[ "$url" == *"/wiql"* ]]; then
    # Check what type of query
    if [[ "$*" == *"Requirement"* ]] && [[ "$*" != *"Approved"* ]]; then
      # All Requirements query (for coverage gaps)
      echo '{"workItems": [{"id": 500}]}' > "$out"
    else
      echo '{"workItems": []}' > "$out"
    fi
  elif [[ "$url" == *"/workitems/500"* ]]; then
    # Get work item 500 - Requirement with Story child and RD child (failing)
    echo '{
      "id": 500,
      "fields": {
        "System.WorkItemType": "Requirement",
        "System.Title": "Uncovered Requirement",
        "System.State": "Approved"
      },
      "relations": [
        {"rel": "System.LinkTypes.Hierarchy-Forward", "url": "https://dev.azure.com/test-org/test-project/_apis/wit/workitems/501"},
        {"rel": "System.LinkTypes.Hierarchy-Forward", "url": "https://dev.azure.com/test-org/test-project/_apis/wit/workitems/502"}
      ]
    }' > "$out"
  elif [[ "$url" == *"/workitems/501"* ]]; then
    # Get work item 501 - Story (not an RD)
    echo '{
      "id": 501,
      "fields": {
        "System.WorkItemType": "Agent Enabled User Story",
        "System.Title": "Test Story",
        "System.State": "Done"
      },
      "relations": []
    }' > "$out"
  elif [[ "$url" == *"/workitems/502"* ]]; then
    # Get work item 502 - RD in Failing state (not Released)
    echo '{
      "id": 502,
      "fields": {
        "System.WorkItemType": "Agent Requirement Delivery",
        "System.Title": "RD for REQ-500",
        "System.State": "Failing"
      },
      "relations": []
    }' > "$out"
  else
    echo '{"workItems": []}' > "$out"
  fi
fi
printf '%s' "200"
SH
  chmod +x "$STUBDIR/curl"

  AZURE_DEVOPS_EXT_PAT=dummy PATH="$STUBDIR:$PATH" \
    run bash "${REPO_ROOT}/scripts/detect-candidates.sh"

  [ "$status" -eq 0 ]
  grep -qE 'COVERAGE-GAP' <<<"$output"
  grep -qE '500.*Requirement.*Uncovered Requirement.*No passing RD' <<<"$output"
}

@test "REQ-353: Requirement with passing RD does NOT appear in COVERAGE-GAP" {
  # Create curl stub that returns a Requirement with a passing RD
  cat >"$STUBDIR/curl" <<'SH'
#!/bin/bash
out=""; prev=""
for a in "$@"; do [ "$prev" = "-o" ] && out="$a"; prev="$a"; done

url="${!#}"

if [ -n "$out" ]; then
  if [[ "$url" == *"/wiql"* ]]; then
    # Check what type of query
    if [[ "$*" == *"Requirement"* ]] && [[ "$*" != *"Approved"* ]]; then
      # All Requirements query (for coverage gaps)
      echo '{"workItems": [{"id": 600}]}' > "$out"
    else
      echo '{"workItems": []}' > "$out"
    fi
  elif [[ "$url" == *"/workitems/600"* ]]; then
    # Get work item 600 - Requirement with passing RD
    echo '{
      "id": 600,
      "fields": {
        "System.WorkItemType": "Requirement",
        "System.Title": "Covered Requirement",
        "System.State": "Approved"
      },
      "relations": [
        {"rel": "System.LinkTypes.Hierarchy-Forward", "url": "https://dev.azure.com/test-org/test-project/_apis/wit/workitems/601"},
        {"rel": "System.LinkTypes.Hierarchy-Forward", "url": "https://dev.azure.com/test-org/test-project/_apis/wit/workitems/602"}
      ]
    }' > "$out"
  elif [[ "$url" == *"/workitems/601"* ]]; then
    # Get work item 601 - Story
    echo '{
      "id": 601,
      "fields": {
        "System.WorkItemType": "Agent Enabled User Story",
        "System.Title": "Test Story",
        "System.State": "Done"
      },
      "relations": []
    }' > "$out"
  elif [[ "$url" == *"/workitems/602"* ]]; then
    # Get work item 602 - RD in Released state (passing)
    echo '{
      "id": 602,
      "fields": {
        "System.WorkItemType": "Agent Requirement Delivery",
        "System.Title": "RD for REQ-600",
        "System.State": "Released"
      },
      "relations": []
    }' > "$out"
  else
    echo '{"workItems": []}' > "$out"
  fi
fi
printf '%s' "200"
SH
  chmod +x "$STUBDIR/curl"

  AZURE_DEVOPS_EXT_PAT=dummy PATH="$STUBDIR:$PATH" \
    run bash "${REPO_ROOT}/scripts/detect-candidates.sh"

  [ "$status" -eq 0 ]
  # The 600 Requirement should NOT appear in COVERAGE-GAP since it has a passing RD
  ! grep -qE '600.*Covered Requirement' <<<"$output" || grep -qE '\(none\)' <<<"$output"
}

@test "REQ-353: Requirements still in Review are skipped (not yet approved)" {
  # AB#614: the Agent Enabled Requirement type has no "Draft" state — its
  # pre-approval state is "Review" (Review -> Approved -> Deprecated ->
  # Retired). Create curl stub that returns a pre-approval Requirement.
  cat >"$STUBDIR/curl" <<'SH'
#!/bin/bash
out=""; prev=""
for a in "$@"; do [ "$prev" = "-o" ] && out="$a"; prev="$a"; done

url="${!#}"

if [ -n "$out" ]; then
  if [[ "$url" == *"/wiql"* ]]; then
    # Check what type of query
    if [[ "$*" == *"Requirement"* ]] && [[ "$*" != *"Approved"* ]]; then
      # All Requirements query (for coverage gaps)
      echo '{"workItems": [{"id": 700}]}' > "$out"
    else
      echo '{"workItems": []}' > "$out"
    fi
  elif [[ "$url" == *"/workitems/700"* ]]; then
    # Get work item 700 - Requirement in Review state (pre-approval, should be skipped)
    echo '{
      "id": 700,
      "fields": {
        "System.WorkItemType": "Requirement",
        "System.Title": "Review Requirement",
        "System.State": "Review"
      },
      "relations": []
    }' > "$out"
  else
    echo '{"workItems": []}' > "$out"
  fi
fi
printf '%s' "200"
SH
  chmod +x "$STUBDIR/curl"

  AZURE_DEVOPS_EXT_PAT=dummy PATH="$STUBDIR:$PATH" \
    run bash "${REPO_ROOT}/scripts/detect-candidates.sh"

  [ "$status" -eq 0 ]
  # Review (pre-approval) Requirement should NOT appear in COVERAGE-GAP
  ! grep -qE '700.*Review Requirement' <<<"$output"
}

@test "REQ-353: summary shows coverage gap count" {
  # Create curl stub that returns empty results
  cat >"$STUBDIR/curl" <<'SH'
#!/bin/bash
out=""; prev=""
for a in "$@"; do [ "$prev" = "-o" ] && out="$a"; prev="$a"; done
if [ -n "$out" ]; then
  echo '{"workItems": []}' > "$out"
fi
printf '%s' "200"
SH
  chmod +x "$STUBDIR/curl"

  AZURE_DEVOPS_EXT_PAT=dummy PATH="$STUBDIR:$PATH" \
    run bash "${REPO_ROOT}/scripts/detect-candidates.sh"

  [ "$status" -eq 0 ]
  grep -qE 'SUMMARY:.*coverage gaps' <<<"$output"
}

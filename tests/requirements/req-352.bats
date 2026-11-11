#!/usr/bin/env bats
# @verifies REQ-352
# REQ-352 — "Board detector triages items into refinement and implementation candidates"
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
  STUBDIR="$(mktemp -d "${TMPDIR:-/tmp}/req-352-stubdir.XXXXXX")"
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

@test "REQ-352: detect-candidates.sh exists and is executable" {
  [ -x "${REPO_ROOT}/scripts/detect-candidates.sh" ]
}

@test "REQ-352: detect-candidates.sh is read-only (no create_item calls)" {
  ! grep -qE '\bcreate_item\b' "${REPO_ROOT}/scripts/detect-candidates.sh"
}

@test "REQ-352: detect-candidates.sh is read-only (no update_item calls)" {
  ! grep -qE '\bupdate_item\b' "${REPO_ROOT}/scripts/detect-candidates.sh"
}

@test "REQ-352: detect-candidates.sh is read-only (no link_items calls)" {
  ! grep -qE '\blink_items\b' "${REPO_ROOT}/scripts/detect-candidates.sh"
}

@test "REQ-352: detect-candidates.sh is read-only (no claim_item calls)" {
  ! grep -qE '\bclaim_item\b' "${REPO_ROOT}/scripts/detect-candidates.sh"
}

@test "REQ-352: detect-candidates.sh is read-only (no POST method in curl)" {
  # The script should not issue POST requests (WIQL uses POST but that's in the adapter)
  ! grep -qE 'curl.*-X POST' "${REPO_ROOT}/scripts/detect-candidates.sh"
}

@test "REQ-352: detect-candidates.sh is read-only (no PATCH method in curl)" {
  ! grep -qE 'curl.*-X PATCH' "${REPO_ROOT}/scripts/detect-candidates.sh"
}

@test "REQ-352: no-PAT exits 0 with clear message" {
  unset AZURE_DEVOPS_EXT_PAT

  run bash "${REPO_ROOT}/scripts/detect-candidates.sh"

  [ "$status" -eq 0 ]
  grep -qE 'no credential.*skipping' <<<"$output"
}

@test "REQ-352: produces REFINE section" {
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
  grep -qE '## REFINE' <<<"$output"
}

@test "REQ-352: produces IMPLEMENT section" {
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
  grep -qE '## IMPLEMENT' <<<"$output"
}

@test "REQ-352: classifies childless Epic as REFINE" {
  # Create curl stub that returns an Epic with no children
  cat >"$STUBDIR/curl" <<'SH'
#!/bin/bash
out=""; prev=""
for a in "$@"; do [ "$prev" = "-o" ] && out="$a"; prev="$a"; done

# Check URL to determine response
url="${!#}"

if [ -n "$out" ]; then
  if [[ "$url" == *"/wiql"* ]]; then
    # WIQL query - return one work item for Epic/Feature query
    if [[ "$*" == *"Epic"* ]] || [[ "$*" == *"Feature"* ]]; then
      echo '{"workItems": [{"id": 100}]}' > "$out"
    else
      echo '{"workItems": []}' > "$out"
    fi
  elif [[ "$url" == *"/workitems/100"* ]]; then
    # Get work item 100 - Epic with no children
    echo '{"id": 100, "fields": {"System.WorkItemType": "Epic", "System.Title": "Test Epic", "System.State": "New"}, "relations": []}' > "$out"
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
  grep -qE 'REFINE' <<<"$output"
  grep -qE '100.*Epic.*Test Epic.*No children' <<<"$output"
}

@test "REQ-352: classifies New+agent-ready Story with Approved Requirement as IMPLEMENT" {
  # Create curl stub that returns an agent-ready Story with Approved parent Requirement
  cat >"$STUBDIR/curl" <<'SH'
#!/bin/bash
out=""; prev=""
for a in "$@"; do [ "$prev" = "-o" ] && out="$a"; prev="$a"; done

url="${!#}"

if [ -n "$out" ]; then
  if [[ "$url" == *"/wiql"* ]]; then
    # Check what type of query
    if [[ "$*" == *"agent-ready"* ]]; then
      # Query for agent-ready stories
      echo '{"workItems": [{"id": 200}]}' > "$out"
    else
      echo '{"workItems": []}' > "$out"
    fi
  elif [[ "$url" == *"/workitems/200"* ]]; then
    # Get work item 200 - agent-ready Story with parent Requirement
    echo '{
      "id": 200,
      "fields": {
        "System.WorkItemType": "Agent Enabled User Story",
        "System.Title": "Test Story",
        "System.State": "New",
        "System.Tags": "agent-ready"
      },
      "relations": [
        {"rel": "System.LinkTypes.Hierarchy-Reverse", "url": "https://dev.azure.com/test-org/test-project/_apis/wit/workitems/300"}
      ]
    }' > "$out"
  elif [[ "$url" == *"/workitems/300"* ]]; then
    # Get work item 300 - Approved Requirement
    echo '{
      "id": 300,
      "fields": {
        "System.WorkItemType": "Requirement",
        "System.Title": "Test Requirement",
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
  grep -qE 'IMPLEMENT' <<<"$output"
  grep -qE '200.*Story.*Test Story.*Approved' <<<"$output"
}

@test "REQ-352: a board whose 'query' is UNSUPPORTED (github) refuses with exit 3, never a clean report" {
  # AB#526 regression: _has_credential never consults BOARD_PLATFORM, so a
  # credentialed run against a github-configured board used to reach the five
  # WIQL scans anyway. Before this fix each one silently swallowed query's
  # UNSUPPORTED (exit 2) into "found nothing", so the script printed a clean,
  # empty TRIAGE REPORT and exited 0 — a false all-clear for a board it never
  # actually read. This guard was previously covered only by an AB#514 upfront
  # check against the known-deviations register, which went untested and was
  # silently disabled the moment AB#526 fixed the underlying adapter bug (the
  # register no longer has a 'query' row for any platform). This test covers
  # the guard directly against adapter behaviour, not a doc table.
  cat >"$STUBDIR/github-board.env" <<'EOF'
BOARD_PLATFORM=github
GITHUB_OWNER=pokerslice
GITHUB_REPO=turrar
GITHUB_PROJECT_ID=PVT_dummy
AZDO_COMPONENT=test-component
AZDO_COMPONENT_ID=999
EOF

  AZURE_DEVOPS_EXT_PAT=dummy BOARD_CONFIG="$STUBDIR/github-board.env" \
    run bash "${REPO_ROOT}/scripts/detect-candidates.sh"

  [ "$status" -eq 3 ]
  grep -qE "refusing to report.*'github'" <<<"$output"
  grep -qE "'query'.*UNSUPPORTED" <<<"$output"
  ! grep -qE 'BOARD TRIAGE REPORT' <<<"$output"
  ! grep -qE 'SUMMARY: [0-9]+ refine' <<<"$output"
}

@test "REQ-352: detect.yml exists and its schedule is PARKED (on-demand only, AB505)" {
  # AB#505 (operator-approved): REQ-352's "runs on a cadence/schedule" acceptance
  # was retired — the detector is on-demand only. detect.yml's cron is removed;
  # the workflow is retained and manually dispatchable.
  [ -f "${REPO_ROOT}/.github/workflows/detect.yml" ]
  ! grep -qE '^\s*schedule:' "${REPO_ROOT}/.github/workflows/detect.yml"
  ! grep -qE 'cron:' "${REPO_ROOT}/.github/workflows/detect.yml"
}

@test "REQ-352: detect.yml has workflow_dispatch trigger" {
  grep -qE 'workflow_dispatch' "${REPO_ROOT}/.github/workflows/detect.yml"
}

@test "REQ-352: detect.yml does NOT trigger on push" {
  ! grep -qE '^\s*push:' "${REPO_ROOT}/.github/workflows/detect.yml"
}

@test "REQ-352: detect.yml does NOT trigger on pull_request" {
  ! grep -qE '^\s*pull_request:' "${REPO_ROOT}/.github/workflows/detect.yml"
}

@test "REQ-352: port.sh exposes query function" {
  cd "$REPO_ROOT" || exit 1

  run bash -c '
    source scripts/boards/port.sh
    declare -F query >/dev/null
  '

  [ "$status" -eq 0 ]
}

@test "REQ-352: port.sh exposes get_item function" {
  cd "$REPO_ROOT" || exit 1

  run bash -c '
    source scripts/boards/port.sh
    declare -F get_item >/dev/null
  '

  [ "$status" -eq 0 ]
}

@test "REQ-352: port.sh exposes get_relations function" {
  cd "$REPO_ROOT" || exit 1

  run bash -c '
    source scripts/boards/port.sh
    declare -F get_relations >/dev/null
  '

  [ "$status" -eq 0 ]
}

@test "REQ-352: adapter implements _adapter_query (read-only)" {
  cd "$REPO_ROOT" || exit 1

  run bash -c '
    source scripts/boards/azuredevops.sh
    declare -F _adapter_query >/dev/null
  '

  [ "$status" -eq 0 ]
}

@test "REQ-352: adapter implements _adapter_get_item (read-only)" {
  cd "$REPO_ROOT" || exit 1

  run bash -c '
    source scripts/boards/azuredevops.sh
    declare -F _adapter_get_item >/dev/null
  '

  [ "$status" -eq 0 ]
}

@test "REQ-352: adapter implements _adapter_get_relations (read-only)" {
  cd "$REPO_ROOT" || exit 1

  run bash -c '
    source scripts/boards/azuredevops.sh
    declare -F _adapter_get_relations >/dev/null
  '

  [ "$status" -eq 0 ]
}

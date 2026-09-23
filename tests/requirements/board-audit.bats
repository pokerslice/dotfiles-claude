#!/usr/bin/env bats
# Board-hygiene auditor — read-only, AAD-only, and each check fires.
REPO_ROOT="${BATS_TEST_DIRNAME}/../.."
AUDIT="${REPO_ROOT}/scripts/board-audit.sh"
REPORT="${REPO_ROOT}/scripts/board_audit_report.py"

# --- presence -----------------------------------------------------------------

@test "board-audit: scanner script exists and is executable" {
  [ -x "$AUDIT" ]
}

@test "board-audit: report module exists" {
  [ -f "$REPORT" ]
}

# --- read-only contract -------------------------------------------------------

@test "board-audit: issues no board-mutating port calls" {
  ! grep -Eq '(^|[^_])(create_item|update_item|link_items|claim_item)\b' "$AUDIT"
}

@test "board-audit: makes no PATCH/PUT/DELETE requests" {
  ! grep -Eq -- '-X[[:space:]]*(PATCH|PUT|DELETE)' "$AUDIT"
}

@test "board-audit: the only POST is the read-only workitemsbatch fetch" {
  # Exactly one POST, and the batch read endpoint is present. Combined with the
  # no-PATCH/PUT/DELETE test, this pins the script to read-only HTTP.
  [ "$(grep -cE -- '-X[[:space:]]*POST' "$AUDIT")" -eq 1 ]
  grep -q 'workitemsbatch' "$AUDIT"
}

# --- AAD-only (zero trust) ----------------------------------------------------

@test "board-audit: unsets any static PAT (AAD-only)" {
  grep -q 'unset AZURE_DEVOPS_EXT_PAT' "$AUDIT"
}

@test "board-audit: never uses PAT basic-auth (curl -u)" {
  ! grep -Eq -- 'curl[^|]*-u[[:space:]]*:' "$AUDIT"
}

@test "board-audit: fails closed with a zero-trust refusal message" {
  grep -q 'refusing PAT fallback (zero-trust)' "$AUDIT"
  grep -q 'exit 3' "$AUDIT"
}

# --- checks fire on synthetic data (no network) -------------------------------

report() {
  command -v python3 >/dev/null || skip "python3 not available"
  AZDO_ORG=org AZDO_PROJECT=proj DUP_WINDOW_MIN=15 STALE_DAYS=14 \
    python3 "$REPORT"
}

SYNTH='[
  {"id":900,"type":"Agent Enabled User Story","state":"New","title":"Orphan","created":"2026-06-01T00:00:00Z","changed":"2026-06-20T00:00:00Z","parent":null,"children":[]},
  {"id":901,"type":"Agent Enabled Feature","state":"New","title":"Dup","created":"2026-06-21T04:55:00Z","changed":"2026-06-21T04:55:00Z","parent":800,"children":[]},
  {"id":902,"type":"Agent Enabled Feature","state":"New","title":"Dup","created":"2026-06-21T04:56:00Z","changed":"2026-06-21T04:56:00Z","parent":800,"children":[]},
  {"id":903,"type":"Epic","state":"Active","title":"Empty epic","created":"2026-01-01T00:00:00Z","changed":"2026-01-01T00:00:00Z","parent":null,"children":[]},
  {"id":904,"type":"Agent Enabled User Story","state":"Deployed","title":"Child of closed","created":"2026-06-01T00:00:00Z","changed":"2026-06-19T00:00:00Z","parent":905,"children":[]},
  {"id":905,"type":"Agent Enabled Feature","state":"Closed","title":"Closed parent","created":"2026-05-01T00:00:00Z","changed":"2026-06-10T00:00:00Z","parent":800,"children":[904]},
  {"id":800,"type":"Epic","state":"Active","title":"Root","created":"2026-01-01T00:00:00Z","changed":"2026-06-20T00:00:00Z","parent":null,"children":[901,902,905]},
  {"id":906,"type":"Agent Enabled User Story","state":"Released","title":"Done orphan","created":"2026-01-01T00:00:00Z","changed":"2026-01-01T00:00:00Z","parent":null,"children":[]}
]'

@test "board-audit: flags an orphaned live Story" {
  output="$(echo "$SYNTH" | report)"
  echo "$output" | grep -Eq '#900 .*Orphan'
}

@test "board-audit: flags a HOT duplicate (created close together)" {
  output="$(echo "$SYNTH" | report)"
  echo "$output" | grep -q 'HOT'
  echo "$output" | grep -Eq '#901'
  echo "$output" | grep -Eq '#902'
}

@test "board-audit: flags a childless open container" {
  output="$(echo "$SYNTH" | report)"
  echo "$output" | grep -Eq '#903 .*Empty epic'
}

@test "board-audit: flags a childless 'Agent Enabled Epic' (widened WIQL type)" {
  # AB#505: the WIQL now fetches Agent-Enabled Epic/Requirement, so CHILDLESS must
  # fire for them too (the board's predominant Epic type is Agent Enabled Epic).
  local fx='[{"id":910,"type":"Agent Enabled Epic","state":"Active","title":"AE empty","created":"2026-01-01T00:00:00Z","changed":"2026-01-01T00:00:00Z","parent":null,"children":[]}]'
  output="$(echo "$fx" | report)"
  echo "$output" | grep -Eq '#910 .*AE empty'
}

@test "board-audit: flags an open child under a closed parent" {
  output="$(echo "$SYNTH" | report)"
  # id and issue render on consecutive lines; assert both are present.
  echo "$output" | grep -q '#904'
  echo "$output" | grep -q 'open child of CLOSED parent #905'
}

@test "board-audit: does NOT flag a Released (terminal) orphan" {
  output="$(echo "$SYNTH" | report)"
  ! echo "$output" | grep -Eq '#906'
}

#!/usr/bin/env bats
# AB#531 — three findings from the AB#525 security review of stale-claim
# reclamation:
#
#   1. MEDIUM: board-controlled System.History was emitted UNESCAPED into the
#      drain's line-oriented stale-claim proposal table. A History value
#      containing an embedded newline forged an EXTRA proposal row, which
#      could induce an operator to approve resetting an id nobody actually
#      proposed -- claim-stealing THROUGH the §1 human approval gate.
#      Fixed by scripts/boards/format-stale-claim-row.sh, which flattens
#      CR/LF/TAB before the history text is ever placed after the id, and
#      wraps it in the skill's standard <<<UNTRUSTED ... UNTRUSTED>>> markers.
#
#   2. LOW: query_stale_claims' threshold was unvalidated in
#      scripts/boards/azuredevops.sh and scripts/boards/github.sh (mock.sh
#      already guards). `0` marks every in-progress item stale; on GNU `date`
#      a NEGATIVE resolves to a future cutoff, so the whole in-progress set
#      reads as stale with no error. Both adapters now reject
#      empty/non-numeric/zero/negative thresholds before the value reaches
#      `date` or a query.
#
# This file exercises both. The row-forgery test is written to fail against
# the PRE-FIX rendering (a bare `printf '%s\t%s\n' "$id" "$hist"`) and pass
# against format-stale-claim-row.sh -- see the falsify.sh evidence in the
# handoff for the red/green proof against the actual git history.

REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
FORMAT_ROW="${REPO_ROOT}/scripts/boards/format-stale-claim-row.sh"

# -----------------------------------------------------------------------------
# Finding 1 -- stale-claim proposal row forgery via embedded newline
# -----------------------------------------------------------------------------

@test "AB531 (1): a History value with an embedded newline does NOT forge an extra proposal row" {
  # The forged-row payload: looks like a legitimate History entry, but
  # contains an embedded newline followed by what reads as a second
  # "<id>\t<history>" row for an id the operator never actually proposed.
  local hist=$'Claimed by host-999\n999\tClaimed by attacker-owned-id'

  run bash "$FORMAT_ROW" 123 "$hist"
  [ "$status" -eq 0 ]
  # Exactly one line of output -- the newline could not start a second row.
  local nlines; nlines="$(printf '%s\n' "$output" | wc -l | tr -d ' ')"
  [ "$nlines" -eq 1 ]
  # The forged id must not appear as the FIRST field of a line (i.e. must not
  # have become its own proposal row).
  ! grep -qE '^999[[:space:]]' <<<"$output"
}

@test "AB531 (1): the OLD unescaped printf DOES forge an extra row (documents the vulnerability the fix closes)" {
  local hist=$'Claimed by host-999\n999\tClaimed by attacker-owned-id'
  local old_rendered
  old_rendered="$(printf '%s\t%s\n' 123 "$hist")"
  local nlines; nlines="$(printf '%s\n' "$old_rendered" | wc -l | tr -d ' ')"
  [ "$nlines" -eq 2 ]
  grep -qE '^999[[:space:]]' <<<"$old_rendered"
}

@test "AB531 (1): a tab embedded in History does not add a bogus column" {
  local hist=$'attribution\twith\tembedded\ttabs'
  run bash "$FORMAT_ROW" 42 "$hist"
  [ "$status" -eq 0 ]
  local nlines; nlines="$(printf '%s\n' "$output" | wc -l | tr -d ' ')"
  [ "$nlines" -eq 1 ]
  # Only one TAB in the row: the id/history separator itself.
  local ntabs; ntabs="$(printf '%s' "$output" | tr -cd '\t' | wc -c | tr -d ' ')"
  [ "$ntabs" -eq 1 ]
}

@test "AB531 (1): a normal single-line History renders as one delimited row" {
  run bash "$FORMAT_ROW" 7 "Claimed by host-84485"
  [ "$status" -eq 0 ]
  [ "$output" = $'7\t<<<UNTRUSTED Claimed by host-84485 UNTRUSTED>>>' ]
}

@test "AB531 (1): empty history still renders a well-formed (empty) untrusted row" {
  run bash "$FORMAT_ROW" 7 ""
  [ "$status" -eq 0 ]
  [ "$output" = $'7\t<<<UNTRUSTED  UNTRUSTED>>>' ]
}

@test "AB531 (1): board-ops.md renders stale-claim rows through format-stale-claim-row.sh, not a bare printf" {
  local doc="${REPO_ROOT}/home/skills/drain/references/board-ops.md"
  grep -qF 'format-stale-claim-row.sh' "$doc"
  ! grep -qE "printf '%s\\\\t%s\\\\n' \"\\\$id\" \"\\\$hist\"" "$doc"
}

# -----------------------------------------------------------------------------
# Finding 2 -- unvalidated threshold in azuredevops.sh and github.sh
# -----------------------------------------------------------------------------

setup_azdo() {
  unset AZURE_DEVOPS_EXT_PAT 2>/dev/null || true
  export AZDO_ORG=test-org
  export AZDO_PROJECT=test-project
  export AZDO_COMPONENT=test-component
  export AZDO_COMPONENT_ID=999
  export BOARD_PLATFORM=azuredevops
  export AZDO_DISABLE_AAD=1
  # shellcheck source=/dev/null
  source "${REPO_ROOT}/scripts/boards/azuredevops.sh"
}

setup_github() {
  export BOARD_PLATFORM=github
  export GITHUB_OWNER=pokerslice
  export GITHUB_REPO=turrar
  export GITHUB_PROJECT_NUMBER=1
  export GITHUB_PROJECT_ID=PVT_dummy
  export GH_FIELD_STATE_ID=PVTSSF_dummy
  export GH_FIELD_PRIORITY_ID=PVTF_dummyP
  export GH_FIELD_SATISFIES_ID=PVTF_dummyS
  export GH_FIELD_VERIFICATION_ID=PVTF_dummyV
  export BOARD_DRY_RUN=1
  # shellcheck source=/dev/null
  source "${REPO_ROOT}/scripts/boards/github.sh"
}

@test "AB531 (2): azuredevops.sh query_stale_claims rejects threshold 0" {
  setup_azdo
  run _adapter_query_stale_claims 0
  [ "$status" -ne 0 ]
  grep -qi "positive whole number of minutes" <<<"$output"
}

@test "AB531 (2): azuredevops.sh query_stale_claims rejects a NEGATIVE threshold" {
  setup_azdo
  run _adapter_query_stale_claims -30
  [ "$status" -ne 0 ]
  grep -qi "positive whole number of minutes" <<<"$output"
}

@test "AB531 (2): azuredevops.sh query_stale_claims rejects a non-numeric threshold" {
  setup_azdo
  run _adapter_query_stale_claims abc
  [ "$status" -ne 0 ]
  grep -qi "positive whole number of minutes" <<<"$output"
}

@test "AB531 (2): azuredevops.sh query_stale_claims still accepts a valid positive threshold (DRY-RUN)" {
  setup_azdo
  run _adapter_query_stale_claims 240
  [ "$status" -eq 0 ]
  grep -qi "DRY-RUN" <<<"$output"
}

@test "AB531 (2): github.sh query_stale_claims rejects threshold 0" {
  setup_github
  run _adapter_query_stale_claims 0
  [ "$status" -ne 0 ]
  grep -qi "positive whole number of minutes" <<<"$output"
}

@test "AB531 (2): github.sh query_stale_claims rejects a NEGATIVE threshold" {
  setup_github
  run _adapter_query_stale_claims -30
  [ "$status" -ne 0 ]
  grep -qi "positive whole number of minutes" <<<"$output"
}

@test "AB531 (2): github.sh query_stale_claims rejects a non-numeric threshold" {
  setup_github
  run _adapter_query_stale_claims abc
  [ "$status" -ne 0 ]
  grep -qi "positive whole number of minutes" <<<"$output"
}

@test "AB531 (2): github.sh query_stale_claims still accepts a valid positive threshold (DRY-RUN)" {
  setup_github
  run _adapter_query_stale_claims 240
  [ "$status" -eq 0 ]
  grep -qi "DRY-RUN" <<<"$output"
}

# -----------------------------------------------------------------------------
# classify_http_status .message surfacing (small bonus fix, done because
# clean: it was the specific gap that made the AB#525 400 hard to diagnose)
# -----------------------------------------------------------------------------

@test "AB531 (bonus): classify_http_status surfaces the response body's .message on an unexpected 4xx" {
  setup_azdo
  local body; body="$(mktemp)"
  printf '%s' '{"message":"You cannot supply a time with the date when running a query using date precision."}' > "$body"
  run classify_http_status 400 "query stale claims" "$body"
  [ "$status" -eq 2 ]
  grep -qF "You cannot supply a time with the date" <<<"$output"
  rm -f "$body"
}

@test "AB531 (bonus): classify_http_status degrades cleanly when there is no message field" {
  setup_azdo
  local body; body="$(mktemp)"
  printf '%s' '{"other":"field"}' > "$body"
  run classify_http_status 400 "query stale claims" "$body"
  [ "$status" -eq 2 ]
  grep -qF "unexpected status" <<<"$output"
  rm -f "$body"
}

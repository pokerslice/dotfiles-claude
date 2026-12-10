#!/usr/bin/env bash
# detect-candidates.sh — Read-only board scanner for triage candidates.
#
# Scans the board and reports three categories:
#   REFINE: work items needing refinement (childless Epics/Features,
#           Approved Requirements with no delivering Story,
#           Stories that are New but not agent-ready)
#   IMPLEMENT: Stories ready for implementation (New + agent-ready + linked to Approved Requirement)
#   COVERAGE-GAP: Requirements with no delivering Story or no passing RD
#
# This script is READ-ONLY. It performs NO create/update/link/claim operations
# and issues NO POST/PATCH requests to mutate the board.
#
# Exit: 0 on clean scan (or dry-run), non-zero on errors
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# Every jq here runs without the user's ~/.jq (AB#1054): see home/hooks/jq-neutral.sh.
# shellcheck source=/dev/null
[ ! -f "${SCRIPT_DIR}/../home/hooks/jq-neutral.sh" ] \
  || . "${SCRIPT_DIR}/../home/hooks/jq-neutral.sh"

# _has_credential — mirror scripts/boards/azuredevops.sh's _resolve_auth probe:
# proceed if either an AAD bearer token is obtainable via the logged-in az CLI
# session, or the legacy PAT fallback is set. Neither present -> dry-run/skip.
#
# KNOWN BOARD-PORT BYPASS (AB#514 review). "Mirror" is precisely the problem:
# this is a hand-copy of the adapter's identity resolution living outside
# scripts/boards/, so it is platform-specific and it drifts from the adapter in
# silence — it still names the credential fallback the adapter is moving away
# from. The port has no "do I have authority" operation to call instead. This
# script's scheduled runner is parked, so the site is MARKED rather than
# rewritten — visible to the gate, not invisible to it.
_has_credential() {
  if [ "${AZDO_DISABLE_AAD:-}" != "1" ] && command -v az >/dev/null 2>&1; then
    local _t  # board-port-access-ok (next line): hand-copy of the adapter's identity probe; parked script (AB#514 review)
    if _t="$(az account get-access-token --resource 499b84ac-1321-427f-aa17-267ca6975798 --query accessToken -o tsv 2>/dev/null)" && [ -n "$_t" ]; then  # board-port-access-ok: see above
      return 0
    fi
  fi
  [ -n "${AZURE_DEVOPS_EXT_PAT:-}" ]
}

# Load process profile first (needed by port.sh)
# shellcheck source=/dev/null
if ! source "${SCRIPT_DIR}/boards/load-process.sh"; then
  echo "detect-candidates: process profile load failed" >&2
  exit 1
fi

# Source board port (loads config and adapter)
# shellcheck source=/dev/null
if ! source "${SCRIPT_DIR}/boards/port.sh" 2>/dev/null; then
  # Config loading failed - check if it's a credential issue
  if ! _has_credential; then
    echo "detect-candidates: no credential, skipping" >&2
    exit 0
  fi
  echo "detect-candidates: board config load failed" >&2
  exit 1
fi

# Check for credentials (AAD session or legacy PAT) - if neither, log and exit cleanly
if ! _has_credential; then
  echo "detect-candidates: no credential, skipping" >&2
  exit 0
fi

# Every scan below is a `query` call. A platform whose `query` answers
# "nothing matched" when it means "I cannot query" (exit 2) would otherwise
# converge on a clean, empty report the board was never actually read to
# produce — a false all-clear, worse than an error, because nobody goes
# looking after one. Exit 2 is therefore FATAL for the whole scan (see
# _refuse_if_query_unsupported below), not a per-category skip: every
# category issues the same kind of query, so if the platform can't answer one
# it can't answer any of them.
#
# Exit 2 is not only UNSUPPORTED: both adapters shipping today (azuredevops,
# github) declare `@failure-vocabulary: legacy-exit2`, which collapses FAILED
# onto the same exit 2 (see docs/board-port.md "Known deviations"). The
# refusal message below names both outcomes, so an expired-token or
# 5xx-during-query debugging session isn't told the board has no query
# language. The `[ "$rc" -ne 0 ] && return 0` per-category skip further down
# exists for a genuine FAILED (exit 3) from some future
# `@failure-vocabulary: strict` adapter — it does not fire for either adapter
# shipping today, since legacy-exit2 never lets a real 3 reach this function.
#
# (This used to be a single upfront check against the contract's
# known-deviations register — board_deviation_registered("$BOARD_PLATFORM",
# query) — but that register only tracks bugs, not "this platform genuinely
# has no free-form query language", so fixing AB#526's github lying-success
# bug silently disabled the guard for github without anyone touching this
# file. Checking the adapter's actual exit code at each call site instead
# doesn't depend on a doc table staying in sync with adapter behaviour.)
_refuse_if_query_unsupported() {
  local rc="$1"
  [ "$rc" -eq 2 ] || return 0
  echo "detect-candidates: refusing to report — the '${BOARD_PLATFORM:-azuredevops}' adapter" >&2
  echo "  cannot answer 'query' (exit 2 — UNSUPPORTED or FAILED; this adapter declares" >&2
  echo "  @failure-vocabulary: legacy-exit2, which collapses them). A scan here would" >&2
  echo "  report a board it never actually read." >&2
  exit 3
}

# _get_item_quiet — wraps get_item, discarding its per-item stderr (a 404 or
# transient error on ONE scanned item, out of the dozens a scan walks, is
# expected and would otherwise make a normal run noisy) while still letting
# the REQ-524 clause-4 PAT-fallback NOTICE reach the operator (AB#542).
# get_item's stderr used to be blanket-discarded at every call site
# (2>/dev/null), which meant the one PAT-mode consumer that can reach
# _resolve_auth's announcement showed the operator nothing — the credential
# was used silently. _resolve_auth caches its result for the process, so the
# NOTICE (if any) is emitted at most once regardless of how many items are
# scanned.
#
# The stderr/stdout split needs a real temp file (there is no bash-3.2-safe
# way to capture two separate streams from one command into two separate
# variables without one), but this script is `set -euo pipefail` and runs
# once PER SCANNED ITEM in a loop -- under the integration queue's
# concurrent `bats --jobs` gate (many detect-candidates.sh processes,
# thousands of mktemp/rm calls racing) an occasional `mktemp` call can fail
# transiently (AB#542 review round 3: this shipped once and was ejected
# twice). The ORIGINAL bug: `errfile="$(mktemp)"` with no fallback -- a
# failing assignment with no `||` on it is exactly the "unguarded failing
# command substitution aborts under set -e" hazard this file's OTHER curl
# call sites already document and guard against (see http_get in
# scripts/boards/azuredevops.sh). One transient mktemp failure on one
# scanned item killed the WHOLE scan, including every item that was
# correctly 404-skipping to a clean exit 0.
#
# Fixed the same way this codebase already fixes that class of bug: guard
# the mktemp call with `||` so a transient failure cannot trip set -e, and
# degrade to the pre-AB#542 behavior (2>/dev/null, blanket-suppressed --
# already proven never to fail this way, since it opens no file) for JUST
# that one call instead of aborting the script. mktemp failing is rare and
# _resolve_auth's NOTICE is cached process-wide and so is normally already
# delivered by an earlier, successful call in the same run -- losing it on
# one degraded call is an acceptable trade against killing the scan.
_get_item_quiet() {
  local out rc=0 errfile=""
  errfile="$(mktemp "${TMPDIR:-/tmp}/detect-candidates-errfile.XXXXXX" 2>/dev/null)" || errfile=""
  if [ -n "$errfile" ]; then
    out="$(get_item "$@" 2>"$errfile")" || rc=$?
    grep -i 'NOTICE' "$errfile" >&2 || true
    rm -f "$errfile"
  else
    # mktemp itself failed (transient, under heavy concurrent load) --
    # degrade to blanket suppression for this one call rather than let a
    # missing temp file kill the whole scan.
    out="$(get_item "$@" 2>/dev/null)" || rc=$?
  fi
  [ "$rc" -eq 0 ] || return "$rc"
  printf '%s' "$out"
}

# -----------------------------------------------------------------------------
# Report accumulators
# -----------------------------------------------------------------------------
declare -a REFINE_ITEMS=()
declare -a IMPLEMENT_ITEMS=()
declare -a COVERAGE_GAP_ITEMS=()

# -----------------------------------------------------------------------------
# Helper: check if item has children (Hierarchy-Forward relations)
# -----------------------------------------------------------------------------
has_children() {
  local item_json="$1"
  local child_count
  child_count="$(echo "$item_json" | jq '[.relations[]? | select(.rel == "System.LinkTypes.Hierarchy-Forward")] | length')"
  [ "$child_count" -gt 0 ]
}

# -----------------------------------------------------------------------------
# Helper: check if item has an agent-ready tag
# -----------------------------------------------------------------------------
is_agent_ready() {
  local item_json="$1"
  local tags
  tags="$(echo "$item_json" | jq -r '.fields."System.Tags" // ""')"
  [[ "$tags" == *"$READY_TAG"* ]]
}

# -----------------------------------------------------------------------------
# Helper: get linked Requirement ID (Satisfies relation for Story)
# -----------------------------------------------------------------------------
get_linked_requirement_id() {
  local item_json="$1"
  # Stories link to Requirements via "Satisfies" (System.LinkTypes.Dependency-Forward)
  # or as a child of Requirement (Hierarchy-Reverse to parent)
  echo "$item_json" | jq -r '
    .relations[]?
    | select(.rel == "System.LinkTypes.Hierarchy-Reverse")
    | .url
    | split("/")[-1]
  ' | head -n1
}

# -----------------------------------------------------------------------------
# Helper: check if Requirement is Approved
# -----------------------------------------------------------------------------
is_requirement_approved() {
  local req_id="$1"
  local req_json
  req_json="$(_get_item_quiet "$req_id")" || return 1
  local state
  state="$(echo "$req_json" | jq -r '.fields."System.State" // ""')"
  [ "$state" = "$STATE_REQ_APPROVED" ]
}

# -----------------------------------------------------------------------------
# Helper: check if Requirement has a delivering Story
# -----------------------------------------------------------------------------
has_delivering_story() {
  local req_json="$1"
  # Look for child Stories (Hierarchy-Forward relations)
  local story_count
  story_count="$(echo "$req_json" | jq '[.relations[]? | select(.rel == "System.LinkTypes.Hierarchy-Forward")] | length')"
  [ "$story_count" -gt 0 ]
}

# -----------------------------------------------------------------------------
# Helper: check if Requirement has a passing RD
# -----------------------------------------------------------------------------
has_passing_rd() {
  local req_json="$1"
  # Look for child RDs with Released state
  local children
  children="$(echo "$req_json" | jq -r '
    .relations[]?
    | select(.rel == "System.LinkTypes.Hierarchy-Forward")
    | .url
    | split("/")[-1]
  ')"

  while IFS= read -r child_id; do
    [ -z "$child_id" ] && continue
    local child_json
    child_json="$(_get_item_quiet "$child_id")" || continue
    local wit
    wit="$(echo "$child_json" | jq -r '.fields."System.WorkItemType" // ""')"
    if [ "$wit" = "$WIT_RD" ]; then
      local state
      state="$(echo "$child_json" | jq -r '.fields."System.State" // ""')"
      if [ "$state" = "$STATE_RD_RELEASED" ]; then
        return 0
      fi
    fi
  done <<< "$children"

  return 1
}

# -----------------------------------------------------------------------------
# Scan: Refinement candidates
# -----------------------------------------------------------------------------
scan_refinement_candidates() {
  echo "Scanning refinement candidates..." >&2

  # 1. Epics/Features with no children
  local wiql="SELECT [System.Id] FROM WorkItems WHERE ([System.WorkItemType] = '$WIT_EPIC' OR [System.WorkItemType] = '$WIT_FEATURE') AND [$FIELD_COMPONENT_ID] = '${AZDO_COMPONENT}' ORDER BY [System.Id]"
  local result rc=0
  result="$(query "$wiql")" || rc=$?
  _refuse_if_query_unsupported "$rc"
  [ "$rc" -ne 0 ] && return 0

  local ids
  ids="$(echo "$result" | jq -r '.workItems[]?.id // empty')"

  while IFS= read -r id; do
    [ -z "$id" ] && continue
    local item_json
    item_json="$(_get_item_quiet "$id")" || continue
    if ! has_children "$item_json"; then
      local title
      title="$(echo "$item_json" | jq -r '.fields."System.Title" // "Untitled"')"
      local wit
      wit="$(echo "$item_json" | jq -r '.fields."System.WorkItemType" // ""')"
      REFINE_ITEMS+=("$id|$wit|$title|No children")
    fi
  done <<< "$ids"

  # 2. Approved Requirements with no delivering Story
  wiql="SELECT [System.Id] FROM WorkItems WHERE [System.WorkItemType] = '$WIT_REQUIREMENT' AND [System.State] = '$STATE_REQ_APPROVED' AND [$FIELD_COMPONENT_ID] = '${AZDO_COMPONENT}' ORDER BY [System.Id]"
  result="$(query "$wiql")" || rc=$?
  _refuse_if_query_unsupported "$rc"
  [ "$rc" -ne 0 ] && return 0
  ids="$(echo "$result" | jq -r '.workItems[]?.id // empty')"

  while IFS= read -r id; do
    [ -z "$id" ] && continue
    local item_json
    item_json="$(_get_item_quiet "$id")" || continue
    if ! has_delivering_story "$item_json"; then
      local title
      title="$(echo "$item_json" | jq -r '.fields."System.Title" // "Untitled"')"
      REFINE_ITEMS+=("$id|Requirement|$title|No delivering Story")
    fi
  done <<< "$ids"

  # 3. Stories that are New but NOT agent-ready
  wiql="SELECT [System.Id] FROM WorkItems WHERE [System.WorkItemType] = '$WIT_STORY' AND [System.State] = '$STATE_STORY_READY' AND [$FIELD_COMPONENT_ID] = '${AZDO_COMPONENT}' ORDER BY [System.Id]"
  result="$(query "$wiql")" || rc=$?
  _refuse_if_query_unsupported "$rc"
  [ "$rc" -ne 0 ] && return 0
  ids="$(echo "$result" | jq -r '.workItems[]?.id // empty')"

  while IFS= read -r id; do
    [ -z "$id" ] && continue
    local item_json
    item_json="$(_get_item_quiet "$id")" || continue
    if ! is_agent_ready "$item_json"; then
      local title
      title="$(echo "$item_json" | jq -r '.fields."System.Title" // "Untitled"')"
      REFINE_ITEMS+=("$id|Story|$title|Not agent-ready")
    fi
  done <<< "$ids"
}

# -----------------------------------------------------------------------------
# Scan: Implementation candidates
# -----------------------------------------------------------------------------
scan_implementation_candidates() {
  echo "Scanning implementation candidates..." >&2

  # New + agent-ready Stories with an Approved linked Requirement
  local wiql="SELECT [System.Id] FROM WorkItems WHERE [System.WorkItemType] = '$WIT_STORY' AND [System.State] = '$STATE_STORY_READY' AND [System.Tags] CONTAINS '$READY_TAG' AND [$FIELD_COMPONENT_ID] = '${AZDO_COMPONENT}' ORDER BY [System.Id]"
  local result rc=0
  result="$(query "$wiql")" || rc=$?
  _refuse_if_query_unsupported "$rc"
  [ "$rc" -ne 0 ] && return 0

  local ids
  ids="$(echo "$result" | jq -r '.workItems[]?.id // empty')"

  while IFS= read -r id; do
    [ -z "$id" ] && continue
    local item_json
    item_json="$(_get_item_quiet "$id")" || continue

    local req_id
    req_id="$(get_linked_requirement_id "$item_json")"

    if [ -n "$req_id" ]; then
      if is_requirement_approved "$req_id"; then
        local title
        title="$(echo "$item_json" | jq -r '.fields."System.Title" // "Untitled"')"
        IMPLEMENT_ITEMS+=("$id|Story|$title|Linked to Approved REQ-$req_id")
      fi
    fi
  done <<< "$ids"
}

# -----------------------------------------------------------------------------
# Scan: Coverage gaps
# -----------------------------------------------------------------------------
scan_coverage_gaps() {
  echo "Scanning coverage gaps..." >&2

  # Requirements linked to our component with no delivering Story or no passing RD
  local wiql="SELECT [System.Id] FROM WorkItems WHERE [System.WorkItemType] = '$WIT_REQUIREMENT' AND [$FIELD_COMPONENT_ID] = '${AZDO_COMPONENT}' ORDER BY [System.Id]"
  local result rc=0
  result="$(query "$wiql")" || rc=$?
  _refuse_if_query_unsupported "$rc"
  [ "$rc" -ne 0 ] && return 0

  local ids
  ids="$(echo "$result" | jq -r '.workItems[]?.id // empty')"

  while IFS= read -r id; do
    [ -z "$id" ] && continue
    local item_json
    item_json="$(_get_item_quiet "$id")" || continue

    local title
    title="$(echo "$item_json" | jq -r '.fields."System.Title" // "Untitled"')"
    local state
    state="$(echo "$item_json" | jq -r '.fields."System.State" // ""')"

    # Skip if Requirement is still in early states (not yet approved)
    if [ "$state" = "$STATE_STORY_READY" ] || [ "$state" = "$STATE_REQ_DRAFT" ]; then
      continue
    fi

    local gap_reason=""

    if ! has_delivering_story "$item_json"; then
      gap_reason="No delivering Story"
    elif ! has_passing_rd "$item_json"; then
      gap_reason="No passing RD"
    fi

    if [ -n "$gap_reason" ]; then
      COVERAGE_GAP_ITEMS+=("$id|Requirement|$title|$gap_reason")
    fi
  done <<< "$ids"
}

# -----------------------------------------------------------------------------
# Output report
# -----------------------------------------------------------------------------
print_report() {
  echo ""
  echo "========================================================================"
  echo "BOARD TRIAGE REPORT"
  echo "Component: ${AZDO_COMPONENT}"
  echo "Generated: $(date -u +%Y-%m-%dT%H:%M:%SZ)"
  echo "========================================================================"
  echo ""

  echo "## REFINE"
  echo "Items needing refinement before implementation."
  echo ""
  if [ ${#REFINE_ITEMS[@]} -eq 0 ]; then
    echo "(none)"
  else
    printf "%-8s %-15s %-50s %s\n" "ID" "TYPE" "TITLE" "REASON"
    printf "%-8s %-15s %-50s %s\n" "--------" "---------------" "--------------------------------------------------" "--------------------"
    for item in "${REFINE_ITEMS[@]}"; do
      IFS='|' read -r id wit title reason <<< "$item"
      printf "%-8s %-15s %-50s %s\n" "$id" "$wit" "${title:0:50}" "$reason"
    done
  fi
  echo ""

  echo "## IMPLEMENT"
  echo "Stories ready for agent implementation."
  echo ""
  if [ ${#IMPLEMENT_ITEMS[@]} -eq 0 ]; then
    echo "(none)"
  else
    printf "%-8s %-15s %-50s %s\n" "ID" "TYPE" "TITLE" "REASON"
    printf "%-8s %-15s %-50s %s\n" "--------" "---------------" "--------------------------------------------------" "--------------------"
    for item in "${IMPLEMENT_ITEMS[@]}"; do
      IFS='|' read -r id wit title reason <<< "$item"
      printf "%-8s %-15s %-50s %s\n" "$id" "$wit" "${title:0:50}" "$reason"
    done
  fi
  echo ""

  echo "## COVERAGE-GAP"
  echo "Requirements missing test coverage."
  echo ""
  if [ ${#COVERAGE_GAP_ITEMS[@]} -eq 0 ]; then
    echo "(none)"
  else
    printf "%-8s %-15s %-50s %s\n" "ID" "TYPE" "TITLE" "REASON"
    printf "%-8s %-15s %-50s %s\n" "--------" "---------------" "--------------------------------------------------" "--------------------"
    for item in "${COVERAGE_GAP_ITEMS[@]}"; do
      IFS='|' read -r id wit title reason <<< "$item"
      printf "%-8s %-15s %-50s %s\n" "$id" "$wit" "${title:0:50}" "$reason"
    done
  fi
  echo ""

  echo "========================================================================"
  echo "SUMMARY: ${#REFINE_ITEMS[@]} refine, ${#IMPLEMENT_ITEMS[@]} implement, ${#COVERAGE_GAP_ITEMS[@]} coverage gaps"
  echo "========================================================================"
}

# -----------------------------------------------------------------------------
# Main
# -----------------------------------------------------------------------------
main() {
  scan_refinement_candidates
  scan_implementation_candidates
  scan_coverage_gaps
  print_report
}

main "$@"

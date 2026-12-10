#!/usr/bin/env bash
# board-audit.sh — Read-only board-hygiene auditor.
#
# Scans the configured Azure DevOps board (board.env) and reports four classes
# of structural inconsistency, one section per check:
#
#   ORPHANS          Features/Stories with no parent (the model requires one).
#   DUPLICATES       Two+ live items sharing a normalized title; flagged HOT
#                    when created within DUP_WINDOW_MIN of each other (the
#                    399/400 double-submit case).
#   CHILDLESS        Epics/Requirements/Features in New/Active with no children.
#   STALE            Open child under a closed parent, or a non-terminal item
#                    untouched for more than STALE_DAYS.
#
# This script is READ-ONLY. It performs NO create/update/link operations and
# issues NO POST/PATCH requests that mutate the board (the single WIQL POST is
# a read query). It never modifies work items — it only reports.
#
# AUTH IS AAD-ONLY (zero trust). It authenticates exclusively with a short-lived
# AAD token from `az`; it never uses a static PAT and FAILS CLOSED if no AAD
# token is available (e.g. `az login` has lapsed). This is intentional — the
# board moved off static PATs (REQ-377/ZT). Keep `az` logged in for the runner.
#
# Self-contained: it bootstraps its own PATH so `az`/`jq`/`python3` resolve even
# under launchd's minimal PATH. No env setup is required by the caller — any
# agent or human can invoke it directly.
#
# Exit: 0 on a successful scan (findings or not); 3 if AAD auth is unavailable
# (fail closed); non-zero on other hard errors. In `epic-complete <id>` mode,
# exit 1 is the EXPECTED "NOT CERTIFIED" signal (the subtree has blockers), not a
# bug — a caller wiring this into CI should treat exit 1 there as "not done yet".
#
# Tunables (env, with defaults):
#   DUP_WINDOW_MIN   minutes within which same-title items are "HOT"   (default 15)
#   STALE_DAYS       days untouched before a non-terminal item is stale (default 14)
set -euo pipefail

# launchd (and bare cron) hand us a minimal PATH that omits Homebrew, where az,
# jq and python3 live. Put it first so the tools resolve with zero caller setup.
export PATH="/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin:${PATH:-}"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# Every jq here runs without the user's ~/.jq (AB#1054): see home/hooks/jq-neutral.sh.
# shellcheck source=/dev/null
[ ! -f "${SCRIPT_DIR}/../home/hooks/jq-neutral.sh" ] \
  || . "${SCRIPT_DIR}/../home/hooks/jq-neutral.sh"

DUP_WINDOW_MIN="${DUP_WINDOW_MIN:-15}"
STALE_DAYS="${STALE_DAYS:-14}"

# Mode: default = the four hygiene checks; `epic-complete <id>` = certify that an
# Epic's whole subtree is terminal (REQ-615) — exits non-zero unless it is.
EPIC_COMPLETE_ID=""
case "${1:-}" in
  epic-complete|--epic)
    EPIC_COMPLETE_ID="${2:-}"
    [[ "$EPIC_COMPLETE_ID" =~ ^[0-9]+$ ]] || {
      echo "usage: board-audit.sh epic-complete <epic-id>" >&2; exit 64; }
    ;;
  "") : ;;  # default: full hygiene report
  *) echo "usage: board-audit.sh [epic-complete <epic-id>]" >&2; exit 64 ;;
esac

# Source board port (loads board.env config + the platform adapter).
# shellcheck source=/dev/null
if ! source "${SCRIPT_DIR}/boards/port.sh" 2>/dev/null; then
  echo "board-audit: board config load failed" >&2
  exit 1
fi

# KNOWN BOARD-PORT BYPASS (AB#514 review). This script reaches around the port
# in three places: it reads the adapter's private resolved-auth variable, builds
# platform API URLs itself, and curls them. The port has no operation for the
# batched relation walk the audit needs, and the audit is scheduled to be
# retired with the board-audit cron in Phase 6c, so each site is MARKED rather
# than rewritten. Marked, not hidden: validate-config.sh's gate has to be able
# to see the violations that are already here, or its silence about new ones
# means nothing. Each marker names why the site exists and what retires it.
#
# Zero-trust: refuse any static PAT outright, then require a short-lived AAD
# token. _resolve_auth tries AAD (az) first; with no PAT present its only other
# outcomes are DRY-RUN — both of which we treat as "no AAD" and fail closed.
unset AZURE_DEVOPS_EXT_PAT 2>/dev/null || true
export AZDO_DISABLE_AAD=0
_resolve_auth
case "${_AZDO_AUTH_HEADER:-}" in  # board-port-access-ok: reads the adapter's resolved auth state; retired with the audit in Phase 6c
  Authorization:\ Bearer\ *) : ;;  # good — short-lived AAD token
  *)
    echo "board-audit: no AAD token (run 'az login'); refusing PAT fallback (zero-trust). Aborting." >&2
    exit 3
    ;;
esac

# -----------------------------------------------------------------------------
# 1. Pull candidate IDs (model work-item types only) via one WIQL query.
# -----------------------------------------------------------------------------
WIQL="SELECT [System.Id] FROM WorkItems \
WHERE [System.TeamProject] = '${AZDO_PROJECT}' \
AND [System.WorkItemType] IN ( \
  'Epic', 'Agent Enabled Epic', \
  'Requirement', 'Agent Enabled Requirement', \
  'Agent Enabled Feature', 'Feature', \
  'Agent Enabled User Story', 'User Story' ) \
ORDER BY [System.Id]"

ids_json="$(query "$WIQL")" || {
  echo "board-audit: WIQL query failed" >&2
  exit 1
}
mapfile -t IDS < <(echo "$ids_json" | jq -r '.workItems[]?.id // empty')

if [ "${#IDS[@]}" -eq 0 ]; then
  echo "board-audit: no work items returned for project ${AZDO_PROJECT}" >&2
  exit 0
fi

# -----------------------------------------------------------------------------
# 2. Fetch fields + relations for all IDs in ONE batch call per 200 items
#    (workitemsbatch), then reduce each to a compact record:
#      parent   = single Hierarchy-Reverse target id (or null)
#      children = list of Hierarchy-Forward target ids
#    This replaces 1-call-per-item (which was minutes under launchd throttling).
# -----------------------------------------------------------------------------
azdo_base="https://dev.azure.com/${AZDO_ORG}/${AZDO_PROJECT}/_apis"  # board-port-access-ok: batched relation walk the port has no operation for; retired with the audit in Phase 6c

# auth_curl — run curl with the AAD bearer token resolved above (AAD-only).
auth_curl() {
  curl -s -H "$_AZDO_AUTH_HEADER" "$@"  # board-port-access-ok: same bypass as azdo_base above; retired with the audit in Phase 6c
}

records_file="$(mktemp "${TMPDIR:-/tmp}/board-audit-records-file.XXXXXX")"
trap 'rm -f "${records_file:-}"' EXIT

# reduce_batch — map a workitemsbatch response to compact NDJSON records.
reduce_batch() {
  jq -c '.value[]? | {
    id:       .id,
    type:     .fields["System.WorkItemType"],
    state:    .fields["System.State"],
    title:    (.fields["System.Title"] // ""),
    created:  .fields["System.CreatedDate"],
    changed:  .fields["System.ChangedDate"],
    parent:   ([.relations[]? | select(.rel == "System.LinkTypes.Hierarchy-Reverse")
                 | (.url | split("/") | last | tonumber)] | first),
    children: [.relations[]? | select(.rel == "System.LinkTypes.Hierarchy-Forward")
                 | (.url | split("/") | last | tonumber)],
    related:  [.relations[]? | select(.rel == "System.LinkTypes.Related")
                 | (.url | split("/") | last | tonumber)]
  }'
}

# Batch in chunks of 200 (the workitemsbatch ceiling).
chunk=()
flush_chunk() {
  [ "${#chunk[@]}" -eq 0 ] && return 0
  local ids_json body
  ids_json="$(printf '%s\n' "${chunk[@]}" | jq -s '.')"
  body="$(jq -n --argjson ids "$ids_json" '{ids: $ids, "$expand": "Relations"}')"
  auth_curl -X POST -H "Content-Type: application/json" -d "$body" \
    "${azdo_base}/wit/workitemsbatch?api-version=${AZDO_API_VERSION}" \
    | reduce_batch >> "$records_file"
  chunk=()
}
for id in "${IDS[@]}"; do
  chunk+=("$id")
  [ "${#chunk[@]}" -ge 200 ] && flush_chunk
done
flush_chunk

# -----------------------------------------------------------------------------
# 3. Analyse the records and print the grouped report.
# -----------------------------------------------------------------------------
jq -s '.' "$records_file" | DUP_WINDOW_MIN="$DUP_WINDOW_MIN" STALE_DAYS="$STALE_DAYS" \
  AZDO_ORG="$AZDO_ORG" AZDO_PROJECT="$AZDO_PROJECT" EPIC_COMPLETE_ID="$EPIC_COMPLETE_ID" \
  python3 "${SCRIPT_DIR}/board_audit_report.py"

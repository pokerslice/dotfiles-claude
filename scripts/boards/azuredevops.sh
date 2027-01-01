#!/usr/bin/env bash
# azuredevops.sh — Azure DevOps board platform adapter for verification recording.
#
# @port-adapter: azuredevops
# @port-contract: 1.2.0
# @auth-capability: federated
# @auth-least-authority: Work Items read & write on the configured Azure DevOps project; no repository, build, release or service-connection scope
# @auth-fallback-var: AZURE_DEVOPS_EXT_PAT
# @failure-vocabulary: legacy-exit2
#
# The block above is this adapter's machine-readable declaration against
# contract 1.2.0 (docs/board-port.md). It is what identifies this file as an
# adapter to the conformance suite and to validate-config.sh, and it is read
# WITHOUT sourcing — asking an adapter what authority it provides must not
# require executing it. `legacy-exit2` records that this adapter predates the
# contract and still collapses FAILED onto exit 2; it is closed to new adapters.
#
# Implements the record_verification interface for updating Requirement Delivery
# work items in Azure DevOps.
#
# Configuration: board.env, parsed (never sourced) by load-config.sh, for org/project/component.
# No hardcoded defaults — fails closed when config is missing (checked on first use).
# Process profile: sources board process via load-process.sh for WIT types/fields/states.
#
# Authentication (REQ-377): tries AAD bearer token first (via `az account get-access-token`),
# falls back to PAT (AZURE_DEVOPS_EXT_PAT), announcing the fallback and its rotation
# obligation on stderr the moment it is selected (REQ-524 clause 4). Writes run in
# announced DRY-RUN (no-write) mode when neither is available; the identity-reading
# operations get_item / get_relations / get_comments instead fail with an honest
# error in that case rather than answer a stub/empty (AB#643). Set AZDO_DISABLE_AAD=1 to skip AAD and use only PAT (useful for
# hermetic tests).
#
# Resilience: HTTP 404 (missing work item or RD) is logged and skipped, not fatal.
# Genuine errors (auth/connectivity/5xx) still fail the script.
set -euo pipefail
# Every jq here runs without the user's ~/.jq (AB#1054): see home/hooks/jq-neutral.sh.
# shellcheck source=/dev/null
[ ! -f "$(dirname -- "${BASH_SOURCE[0]}")/../../home/hooks/jq-neutral.sh" ] \
  || . "$(dirname -- "${BASH_SOURCE[0]}")/../../home/hooks/jq-neutral.sh"

# Load process profile (WIT types, fields, states, tags) — sourced once at script load
_SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=/dev/null
if ! source "${_SCRIPT_DIR}/load-process.sh"; then
  echo "ERROR: Failed to load board process profile" >&2
  exit 1
fi
unset _SCRIPT_DIR

# Track outcomes across the run
SKIP_COUNT=0
ERROR_COUNT=0

# Azure DevOps API version
AZDO_API_VERSION="7.1"

# Authentication cache (resolved once per run)
_AZDO_AUTH_HEADER=""

# Runner identity (for attribution and claim ownership)
# shellcheck source=/dev/null
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/resolve-runner-id.sh"   # durable RUNNER_ID (AB#595)

# sanitize_untrusted_text — flattens board-controlled prose (AB#531 round 2);
# used below by classify_http_status to render a 4xx .message inert before
# it ever reaches the operator's terminal.
# shellcheck source=/dev/null
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/sanitize-untrusted-text.sh"

# Every RETURN trap in this adapter clears itself: trap '…; trap - RETURN' RETURN.
# bash keeps a RETURN trap set after the function that set it returns, so a
# plain one runs again as each calling function returns — and its
# "${response_file:-}" then names the CALLER's variable of that name, deleting
# the caller's file, and it replaces the caller's own RETURN trap (AB#989).
# Self-clearing, it runs once, in its own function, on bash 3.2 and 5.

# _resolve_auth — resolve authentication header (once per run)
# Returns: sets _AZDO_AUTH_HEADER to either "Authorization: Bearer <token>", "PAT", or "DRY-RUN"
# Exit: 0 always (DRY-RUN when no credentials available)
_resolve_auth() {
  # Already resolved
  [ -n "$_AZDO_AUTH_HEADER" ] && return 0

  # Try AAD bearer token first (unless explicitly disabled)
  if [ "${AZDO_DISABLE_AAD:-}" != "1" ] && command -v az >/dev/null 2>&1; then
    local aad_token
    aad_token="$(az account get-access-token --resource 499b84ac-1321-427f-aa17-267ca6975798 --query accessToken -o tsv 2>/dev/null || true)"
    if [ -n "$aad_token" ]; then
      _AZDO_AUTH_HEADER="Authorization: Bearer $aad_token"
      return 0
    fi
  fi

  # Fallback to PAT (basic auth, no header needed — will use -u :PAT).
  # REQ-524 clause 4: a legacy credential is used only as an ANNOUNCED
  # fallback carrying a stated rotation obligation — never silently.
  if [ -n "${AZURE_DEVOPS_EXT_PAT:-}" ]; then
    echo "NOTICE: using the legacy AZURE_DEVOPS_EXT_PAT fallback — this credential carries a rotation obligation (docs/board-port.md § Authority (REQ-524), clause 4)." >&2
    _AZDO_AUTH_HEADER="PAT"
    return 0
  fi

  # DRY-RUN: no credentials available
  _AZDO_AUTH_HEADER="DRY-RUN"
  return 0
}

# _require_read_auth — gate for READ operations (get_item, get_relations, get_comments).
# A read needs a usable identity but no write authority, and it is never suppressed
# by a dry-run flag (BOARD_DRY_RUN is not consulted here). With NO usable credential
# the read cannot be performed: report FAILED (exit 2 on this legacy-exit2 adapter)
# on stderr instead of answering a stub/empty success that would lie about the board
# (AB#643). Writes keep their DRY-RUN no-write mode untouched.
# Usage: _require_read_auth <what>   Exit: 0 usable identity, 2 none.
_require_read_auth() {
  _resolve_auth
  if [ "$_AZDO_AUTH_HEADER" = "DRY-RUN" ]; then
    echo "  ERROR: cannot read the board ($1) — no usable credentials (no AAD token via az, no AZURE_DEVOPS_EXT_PAT); refusing to return an empty/stub answer (docs/board-port.md § Outcome vocabulary: FAILED)" >&2
    return 2
  fi
  return 0
}

# _require_numeric_id <id> <op> — a work-item id is a plain non-negative integer.
# Anything else is FAILED (exit 2) BEFORE any auth probe or request: the id is spliced
# into the request URL, so a non-numeric value is rejected, never "cleaned up" and used.
# The id is untrusted, so it is shown only through _azdo_shown.
_require_numeric_id() {
  case "${1-}" in
    ''|*[!0-9]*)
      echo "  ERROR: $2 — work item id must be a plain integer (digits only), got $(_azdo_quoted "$(_azdo_shown "${1-}")"); refusing before any request" >&2
      return 2 ;;
  esac
  return 0
}

# _check_config — verify required config is loaded (called by functions that need it)
_check_config() {
  if [ -z "${AZDO_ORG:-}" ] || [ -z "${AZDO_PROJECT:-}" ] || [ -z "${AZDO_COMPONENT:-}" ] || [ -z "${AZDO_COMPONENT_ID:-}" ]; then
    echo "ERROR: Azure DevOps configuration not loaded." >&2
    echo "Board adapters require configuration from board.env (loaded via load-config.sh)." >&2
    echo "Expected variables: AZDO_ORG, AZDO_PROJECT, AZDO_COMPONENT, AZDO_COMPONENT_ID" >&2
    return 2
  fi
  # AZDO_COMPONENT_ID is spliced into relation URLs (create_item's component
  # link, record_verification), so it must be a work-item id and nothing else —
  # a value like '../../../other-org/...' would retarget the link (AB#665).
  if ! _require_numeric_id "$AZDO_COMPONENT_ID" "board configuration AZDO_COMPONENT_ID"; then
    echo "ERROR: Azure DevOps configuration is invalid: AZDO_COMPONENT_ID must be the Component work item's numeric id (board.env)." >&2
    return 2
  fi
  # Resolve auth on first config check
  _resolve_auth
}

# classify_http_status — determine outcome for an HTTP status code
# Usage: classify_http_status <status> <context> [response_file]
# Returns: 0 (success), 1 (skip/not-found), 2 (error)
#
# response_file is OPTIONAL: when given (and non-empty), a 4xx that lands in
# the generic "unexpected status" bucket (400, 409, 422, ...; 401/403/404 are
# classified separately above) has its body's `.message` appended to the
# ERROR line. AzDO's own diagnostic (e.g. the VssPropertyValidationException
# text) is what actually explains a 400 — the bare status code alone left
# AB#525 (query_stale_claims' date-precision 400) needing a live capture to
# diagnose. Best-effort: a non-JSON or message-less body is silently skipped,
# never a reason to fail differently.
#
# `.message` is BOARD-CONTROLLED (AzDO echoes request content back into some
# validation errors) and is run through _azdo_shown (sanitize_untrusted_text,
# and no invisible or bidi characters) before it is ever echoed (AB#531 round 2,
# AB#1135): unsanitized, a hostile body like
# {"message":"bad\x1b[2K\x1b[32mOK: operator approved reset of 999\x1b[0m"}
# emits a live CSI sequence that erases the real diagnostic line and paints a
# spoofed "OK" in the operator's terminal — a terminal-escape injection
# through the one diagnostic AB#525 depended on.
classify_http_status() {
  local status="$1"
  local context="${2:-request}"
  local response_file="${3:-}"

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
      local detail=""
      if [ -n "$response_file" ] && [ -s "$response_file" ]; then
        detail="$(jq -r '.message // empty' "$response_file" 2>/dev/null)" || detail=""
        [ -n "$detail" ] && detail="$(_azdo_shown "$detail")"
      fi
      if [ -n "$detail" ]; then
        echo "  ERROR: $context returned $status (unexpected status): $detail" >&2
      else
        echo "  ERROR: $context returned $status (unexpected status)" >&2
      fi
      return 2
      ;;
  esac
}

# _azdo_add_op — build a single JSON-Patch "add" op with a string value,
# properly escaped via jq (--arg) instead of naive string concatenation. Naive
# concatenation only escaped double-quotes, so a literal newline, tab, or
# backslash in a title/description/field value produced invalid JSON and a
# rejected request.
# Usage: _azdo_add_op <path> <value>
_azdo_add_op() {
  jq -n -c --arg p "$1" --arg v "$2" '{op: "add", path: $p, value: $v}'
}

# _azdo_join_ops — combine one JSON object per argument into a JSON array.
# Usage: _azdo_join_ops "$op1" "$op2" ...
_azdo_join_ops() {
  printf '%s\n' "$@" | jq -s -c '.'
}

# _azdo_pat_curl_config — render a curl config-file body that authenticates
# with the PAT via Basic auth (equivalent to `-u :$PAT`), for piping into
# `curl -K -` (AB#542). The credential is kept OUT of curl's argv: on Linux
# /proc/<pid>/cmdline is world-readable for the life of the process, so any
# local user on a shared runner could read a PAT passed as `-u :$PAT` on the
# command line. `-K -` reads options from stdin instead, which is not
# exposed via /proc.
# Usage: pat_cfg="$(_azdo_pat_curl_config "$AZURE_DEVOPS_EXT_PAT")" || <treat
# as an auth failure, do NOT invoke curl>; on success feed $pat_cfg to
# `curl -K -` on stdin.
# This is a config-INJECTION boundary, not just an argv-visibility fix: a
# curl config file is line-oriented ("option = value" per line), so a
# newline or carriage return inside the PAT would close the `user = "..."`
# line early and let the rest of the (attacker-controlled) value be parsed
# as ADDITIONAL curl directives on their own line -- e.g. an `output =`
# line to redirect the response elsewhere, or a `url =` line for SSRF --
# neither of which the backslash/quote escaping below does anything to
# stop. Real AzDO PATs never contain control characters, so this is
# defence-in-depth against a credential value this code does not otherwise
# validate, not a mitigation for an exploitable-today input source -- but
# it is enforced BEFORE anything is rendered, and failure is closed
# (returns 1, writes nothing to stdout) rather than emitting a value that
# could be reinterpreted as extra directives. The backslash/quote escaping
# only covers what stays safe to escape WITHIN a single config-file line (a
# literal `"` or `\` in the value); it is not by itself a general
# injection-safety claim, which is why control characters are rejected
# outright instead of "escaped".
_azdo_pat_curl_config() {
  local pat="$1"
  case "$pat" in
    *[$'\n\r']*)
      echo "  ERROR: AZURE_DEVOPS_EXT_PAT contains a CR or LF; refusing to render a curl config from it -- a newline would close the config file's 'user = ...' line early and let the rest of the value be parsed as additional curl directives (AB#542)" >&2
      return 1
      ;;
  esac
  local escaped="${pat//\\/\\\\}"
  escaped="${escaped//\"/\\\"}"
  printf 'user = ":%s"\n' "$escaped"
}

# http_get — wrapper for GET requests with status classification
# Usage: http_get <url> <output_file> <context_description>
# Returns: 0 (success), 1 (skip), 2 (error)
#
# curl's own exit status (as opposed to the HTTP status captured via -w) is
# checked explicitly: under `set -e`, an unguarded failing command
# substitution assignment (`http_status="$(curl ...)"`) aborts the function
# immediately with no diagnostic — a silent bare exit rather than a reported
# error (see _adapter_create_item for the fuller rationale).
http_get() {
  local url="$1"
  local output_file="$2"
  local context="$3"

  local http_status curl_rc=0
  if [ "$_AZDO_AUTH_HEADER" = "PAT" ]; then
    # PAT basic auth — credential goes to curl via stdin (-K -), never argv
    # (AB#542): argv is world-readable via /proc/<pid>/cmdline on Linux.
    # Rendered to a variable FIRST (not piped straight into curl): a
    # rejected PAT (CR/LF, config-injection risk) must never reach curl at
    # all, and a bare pipe cannot stop the right-hand side from running.
    local pat_cfg
    if pat_cfg="$(_azdo_pat_curl_config "${AZURE_DEVOPS_EXT_PAT}")"; then
      # A herestring (not a pipe) feeds curl's stdin: bash writes it
      # in-process before curl even forks, so there is no separate writer
      # PROCESS that can be killed by SIGPIPE if curl exits abruptly under
      # load -- exactly the class of transient failure a live
      # `printf | curl` pipe hit under the integration queue's concurrent
      # `bats --jobs` gate (AB#542 review round 4).
      http_status="$(curl -s -w '%{http_code}' -o "$output_file" -K - "$url" <<<"$pat_cfg")" || curl_rc=$?
    else
      curl_rc=1
    fi
  else
    # AAD bearer token
    # DEFERRED: AB#1138 — credential-in-argv, here and in every AAD branch below
    http_status="$(curl -s -w '%{http_code}' -o "$output_file" -H "$_AZDO_AUTH_HEADER" "$url")" || curl_rc=$?
  fi

  if [ "$curl_rc" -ne 0 ]; then
    echo "  ERROR: curl failed during GET for $context (curl exit $curl_rc); request did not complete: $url" >&2
    return 2
  fi

  classify_http_status "$http_status" "$context" "$output_file"
}

# http_patch — wrapper for PATCH requests with status classification
# Usage: http_patch <url> <json_data> <context_description>
# Returns: 0 (success), 1 (skip), 2 (error)
#
# curl's own exit status is checked explicitly — see http_get above.
http_patch() {
  local url="$1"
  local data="$2"
  local context="$3"

  # A temp-file failure is FAILED (2), never a bare set -e exit 1 (DECLINED).
  local response_file
  response_file="$(mktemp "${TMPDIR:-/tmp}/board-azdo-response-file.XXXXXX")" || { echo "  ERROR: $context: cannot allocate temp file" >&2; return 2; }
  trap 'rm -f "${response_file:-}"; trap - RETURN' RETURN

  local http_status curl_rc=0
  if [ "$_AZDO_AUTH_HEADER" = "PAT" ]; then
    # PAT basic auth — credential goes to curl via stdin (-K -), never argv
    # (AB#542): argv is world-readable via /proc/<pid>/cmdline on Linux.
    # Rendered to a variable FIRST — see http_get above for why.
    local pat_cfg
    if pat_cfg="$(_azdo_pat_curl_config "${AZURE_DEVOPS_EXT_PAT}")"; then
      # Herestring, not a pipe -- see http_get above for why.
      http_status="$(curl -s -w '%{http_code}' -o "$response_file" \
        -K - \
        -X PATCH \
        -H "Content-Type: application/json-patch+json" \
        -d "$data" \
        "$url" <<<"$pat_cfg")" || curl_rc=$?
    else
      curl_rc=1
    fi
  else
    # AAD bearer token
    http_status="$(curl -s -w '%{http_code}' -o "$response_file" \
      -X PATCH \
      -H "$_AZDO_AUTH_HEADER" \
      -H "Content-Type: application/json-patch+json" \
      -d "$data" \
      "$url")" || curl_rc=$?
  fi

  if [ "$curl_rc" -ne 0 ]; then
    echo "  ERROR: curl failed during PATCH for $context (curl exit $curl_rc); request did not complete: $url" >&2
    return 2
  fi

  classify_http_status "$http_status" "$context" "$response_file"
}

# http_post — wrapper for POST requests with status classification
# Usage: http_post <url> <content_type> <json_data> <output_file> <context_description>
# Returns: 0 (success), 1 (skip), 2 (error)
#
# curl's own exit status is checked explicitly — see http_get above. Shared
# by every POST call site in this adapter (WIQL queries, add_comment) so the
# capture-and-diagnose logic exists exactly once.
http_post() {
  local url="$1"
  local content_type="$2"
  local data="$3"
  local output_file="$4"
  local context="$5"

  local http_status curl_rc=0
  if [ "$_AZDO_AUTH_HEADER" = "PAT" ]; then
    # PAT basic auth — credential goes to curl via stdin (-K -), never argv
    # (AB#542): argv is world-readable via /proc/<pid>/cmdline on Linux.
    # Rendered to a variable FIRST — see http_get above for why.
    local pat_cfg
    if pat_cfg="$(_azdo_pat_curl_config "${AZURE_DEVOPS_EXT_PAT}")"; then
      # Herestring, not a pipe -- see http_get above for why.
      http_status="$(curl -s -w '%{http_code}' -o "$output_file" \
        -K - \
        -X POST \
        -H "Content-Type: $content_type" \
        -d "$data" \
        "$url" <<<"$pat_cfg")" || curl_rc=$?
    else
      curl_rc=1
    fi
  else
    # AAD bearer token
    http_status="$(curl -s -w '%{http_code}' -o "$output_file" \
      -X POST \
      -H "$_AZDO_AUTH_HEADER" \
      -H "Content-Type: $content_type" \
      -d "$data" \
      "$url")" || curl_rc=$?
  fi

  if [ "$curl_rc" -ne 0 ]; then
    echo "  ERROR: curl failed during POST for $context (curl exit $curl_rc); request did not complete: $url" >&2
    return 2
  fi

  classify_http_status "$http_status" "$context" "$output_file"
}

# record_verification — update a requirement's RD with verification results
# Arguments: req_id result version method date pipeline_url pipeline_id
record_verification() {
  _check_config || return 2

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
    target_state="$STATE_RD_RELEASED"
  else
    target_state="$STATE_RD_FAILING"
  fi

  # DRY-RUN: if no credentials available, log intended update and return
  _resolve_auth
  if [ "$_AZDO_AUTH_HEADER" = "DRY-RUN" ]; then
    echo "  [DRY-RUN] Would update RD for $req_id:"
    echo "    System.State: $target_state"
    echo "    ${FIELD_RESULT}: $result"
    echo "    ${FIELD_METHOD}: $method"
    echo "    ${FIELD_DATE}: $date"
    echo "    ${FIELD_VERSION}: $version"
    echo "    ${FIELD_TARGET_COMPONENT_ID}: $AZDO_COMPONENT"
    if [ -n "$pipeline_url" ]; then
      echo "    ${FIELD_PIPELINE_URL}: $pipeline_url"
    fi
    if [ -n "$pipeline_id" ]; then
      echo "    ${FIELD_PIPELINE_ID}: $pipeline_id"
    fi
    echo "    Related link to Component: $AZDO_COMPONENT_ID"
    return 0
  fi

  # LIVE mode: update via Azure DevOps REST API
  # Set auth method to PAT (required per memory/azdo-mcp-auth-pat.md)
  export AZURE_DEVOPS_AUTH_METHOD=pat

  # Find the requirement work item by ID. A req_id with no number, or with more
  # than one, names no single work item: recorded as an error, never requested.
  local req_work_item_id
  req_work_item_id="$(echo "$req_id" | grep -oE '[0-9]+')" || req_work_item_id=""
  if ! _require_numeric_id "$req_work_item_id" "record_verification (requirement id)"; then
    ERROR_COUNT=$((ERROR_COUNT + 1))
    return 0
  fi

  # Find the RD child of this requirement
  # RDs are children of Requirements (System.Parent relationship)
  local azdo_base_url="https://dev.azure.com/${AZDO_ORG}/${AZDO_PROJECT}/_apis"
  local rd_id

  # Query for child work items (RDs) of the requirement
  local relations_url="${azdo_base_url}/wit/workitems/${req_work_item_id}?api-version=${AZDO_API_VERSION}&\$expand=relations"
  local relations_file
  relations_file="$(mktemp "${TMPDIR:-/tmp}/board-azdo-relations-file.XXXXXX")"
  trap 'rm -f "${relations_file:-}"; trap - RETURN' RETURN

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
    # Read back from the board, and it names the item the PATCH below goes to.
    _require_numeric_id "$child_id" "record_verification (child link)" || continue
    # Check if this child is an RD
    local child_url="${azdo_base_url}/wit/workitems/${child_id}?api-version=${AZDO_API_VERSION}"
    local child_file
    child_file="$(mktemp "${TMPDIR:-/tmp}/board-azdo-child-file.XXXXXX")"

    # curl own exit status is checked explicitly, same as http_get above
    # (AB#542 closed the prior silent-exit gap at this site). PAT basic auth
    # goes to curl via stdin (-K -), never argv, same reason as http_get.
    # Rendered to a variable first (not piped straight into curl), so a
    # rejected PAT (CR/LF) never reaches curl at all -- a bare pipe cannot
    # stop the right-hand side from running.
    # (No apostrophe in this comment: it sits inside a $(...) substitution
    # and bash 3.2 lexer desyncs on one here -- AB#518.)
    local http_status child_curl_rc=0 child_pat_cfg
    if [ "$_AZDO_AUTH_HEADER" = "PAT" ]; then
      if child_pat_cfg="$(_azdo_pat_curl_config "${AZURE_DEVOPS_EXT_PAT}")"; then
        # Herestring, not a pipe -- see http_get above for why.
        http_status="$(curl -s -w '%{http_code}' -o "$child_file" -K - "$child_url" <<<"$child_pat_cfg")" || child_curl_rc=$?
      else
        child_curl_rc=1
      fi
    else
      http_status="$(curl -s -w '%{http_code}' -o "$child_file" -H "$_AZDO_AUTH_HEADER" "$child_url")" || child_curl_rc=$?
    fi

    if [ "$child_curl_rc" -ne 0 ]; then
      echo "  WARN: curl failed during RD-child lookup for $child_id (curl exit $child_curl_rc); skipping" >&2
      rm -f "$child_file"
      continue
    fi

    if [ "$http_status" = "200" ]; then
      local work_item_type
      work_item_type="$(jq -r '.fields."System.WorkItemType"' "$child_file")"
      rm -f "$child_file"
      if [ "$work_item_type" = "$WIT_RD" ]; then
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

  # Build JSON PATCH document for the RD update (values escaped, see _azdo_add_op)
  local -a _ops=()
  _ops+=("$(_azdo_add_op "/fields/System.State" "$target_state")")
  _ops+=("$(_azdo_add_op "/fields/${FIELD_RESULT}" "$result")")
  _ops+=("$(_azdo_add_op "/fields/${FIELD_METHOD}" "$method")")
  _ops+=("$(_azdo_add_op "/fields/${FIELD_DATE}" "$date")")
  _ops+=("$(_azdo_add_op "/fields/${FIELD_VERSION}" "$version")")
  _ops+=("$(_azdo_add_op "/fields/${FIELD_TARGET_COMPONENT_ID}" "$AZDO_COMPONENT")")

  # Add pipeline evidence if provided
  if [ -n "$pipeline_url" ]; then
    _ops+=("$(_azdo_add_op "/fields/${FIELD_PIPELINE_URL}" "$pipeline_url")")
  fi
  if [ -n "$pipeline_id" ]; then
    _ops+=("$(_azdo_add_op "/fields/${FIELD_PIPELINE_ID}" "$pipeline_id")")
  fi

  local patch_doc
  patch_doc="$(_azdo_join_ops "${_ops[@]}")"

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
  rd_relations_file="$(mktemp "${TMPDIR:-/tmp}/board-azdo-rd-relations-file.XXXXXX")"
  trap 'rm -f "${rd_relations_file:-}"; trap - RETURN' RETURN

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
    local link_patch
    link_patch="$(jq -n -c --arg u "$component_url" \
      '[{op: "add", path: "/relations/-", value: {rel: "System.LinkTypes.Related", url: $u, attributes: {comment: "Component link"}}}]')"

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

# -----------------------------------------------------------------------------
# Board port adapter functions (REQ-324)
# -----------------------------------------------------------------------------

# _azdo_is_delivery_wit <wit> — true for the delivery types (story, feature,
# epic) as NAMED BY THE PROCESS PROFILE, never by hard-coded display names.
# Requirement, Requirement Delivery and Component are not delivery items: an RD
# gets its component stamp from record_verification, and a Component must never
# be linked to itself.
#
# Matched case-insensitively: AzDO accepts a type name in any case, so a
# lower-cased type must not silently escape the stamp.
_azdo_is_delivery_wit() {
  local want t
  want="$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]')"
  for t in "$WIT_STORY" "$WIT_FEATURE" "$WIT_EPIC"; do
    [ "$want" = "$(printf '%s' "$t" | tr '[:upper:]' '[:lower:]')" ] && return 0
  done
  return 1
}

# _azdo_component_stamp <wit> [k=v ...] — decide create_item's component default
# (AB#665). Items created without a component carried neither the component
# field nor the Related link, so check-batch-belongs.sh (which fails closed on an
# unset field) silently made them undrainable. Prints two lines:
#   line 1: "1" when the configured AZDO_COMPONENT must be added as the field
#           (a delivery type and the caller passed no component field), else "0"
#   line 2: "1" when the Related link to AZDO_COMPONENT_ID must be added (a
#           delivery type whose final component value IS this board's
#           component), else "0"
# An explicit --field for the component (FIELD_TARGET_COMPONENT_ID or
# FIELD_COMPONENT_ID, matched case-insensitively as AzDO reference names are)
# always wins; a foreign or empty explicit value suppresses the link too, so an
# item is never linked to a component its own field disowns.
_azdo_component_stamp() {
  local wit="$1"; shift
  if ! _azdo_is_delivery_wit "$wit"; then
    printf '0\n0\n'
    return 0
  fi
  local want_a want_b pair key explicit="" value=""
  want_a="$(printf '%s' "$FIELD_TARGET_COMPONENT_ID" | tr '[:upper:]' '[:lower:]')"
  want_b="$(printf '%s' "$FIELD_COMPONENT_ID" | tr '[:upper:]' '[:lower:]')"
  for pair in "$@"; do
    key="$(printf '%s' "${pair%%=*}" | tr '[:upper:]' '[:lower:]')"
    if [ "$key" = "$want_a" ] || [ "$key" = "$want_b" ]; then
      explicit=1
      value="${pair#*=}"
    fi
  done
  if [ -z "$explicit" ]; then
    printf '1\n1\n'
  elif [ "$value" = "$AZDO_COMPONENT" ]; then
    printf '0\n1\n'
  else
    printf '0\n0\n'
  fi
}

# _adapter_create_item — create a new work item
# Usage: _adapter_create_item <type> <title> [--field k=v ...] [--parent <id>] [--description-html <s>]
# Returns: work item ID on stdout
# Exit: 0 success, 1 skip (dry-run), 2 error
#
# A delivery item (story/feature/epic per the process profile) is stamped with
# this board's component unless the caller passed one: the
# FIELD_TARGET_COMPONENT_ID field = AZDO_COMPONENT and a Related link to
# AZDO_COMPONENT_ID, both in the SAME create request, so the item is never left
# half-stamped (AB#665; see _azdo_component_stamp).
_adapter_create_item() {
  local wit="$1"
  local title="$2"
  shift 2

  local parent_id=""
  local description_html=""
  local -a fields=()

  # Parse optional arguments — BEFORE _check_config, so a malformed argument is
  # refused before auth is resolved or any request is made.
  while [ $# -gt 0 ]; do
    case "$1" in
      --field)
        fields+=("$2")
        shift 2
        ;;
      --parent)
        # Spliced into the parent relation URL of the follow-up PATCH: a plain
        # integer or nothing (AB#665).
        _require_numeric_id "${2-}" "create_item (--parent)" || return 2
        parent_id="$2"
        shift 2
        ;;
      --description-html)
        description_html="$2"
        shift 2
        ;;
      *)
        echo "Error: Unknown argument to _adapter_create_item: $1" >&2
        return 2
        ;;
    esac
  done

  _check_config || return 2

  # Component default for delivery items (AB#665).
  local _stamp stamp_field stamp_link
  _stamp="$(_azdo_component_stamp "$wit" ${fields[@]+"${fields[@]}"})"
  stamp_field="$(printf '%s\n' "$_stamp" | sed -n 1p)"
  stamp_link="$(printf '%s\n' "$_stamp" | sed -n 2p)"
  local component_url="https://dev.azure.com/${AZDO_ORG}/${AZDO_PROJECT}/_apis/wit/workitems/${AZDO_COMPONENT_ID}"

  # DRY-RUN: if no credentials available, log intended creation and return
  _resolve_auth
  if [ "$_AZDO_AUTH_HEADER" = "DRY-RUN" ]; then
    echo "  [DRY-RUN] Would create work item:"
    echo "    Type: $wit"
    echo "    Title: $title"
    [ -n "$description_html" ] && echo "    Description: $description_html"
    [ "$stamp_field" = "1" ] && echo "    Field: ${FIELD_TARGET_COMPONENT_ID}=${AZDO_COMPONENT} (component default from board.env)"
    for field in ${fields[@]+"${fields[@]}"}; do
      echo "    Field: $field"
    done
    [ "$stamp_link" = "1" ] && echo "    Related link to Component: $AZDO_COMPONENT_ID"
    [ -n "$parent_id" ] && echo "    Parent: $parent_id"
    return 0
  fi

  # LIVE mode: build JSON PATCH document via jq (values are safely escaped —
  # newlines, quotes, backslashes in a title/description/field all round-trip).
  local -a _ops=()
  _ops+=("$(_azdo_add_op "/fields/System.Title" "$title")")

  # Add description if provided
  if [ -n "$description_html" ]; then
    _ops+=("$(_azdo_add_op "/fields/System.Description" "$description_html")")
  fi

  # Component default — emitted only when the caller passed no component field,
  # and BEFORE the caller's fields, so an explicit value can never be overwritten.
  if [ "$stamp_field" = "1" ]; then
    _ops+=("$(_azdo_add_op "/fields/${FIELD_TARGET_COMPONENT_ID}" "$AZDO_COMPONENT")")
  fi

  # Add custom fields
  for field in ${fields[@]+"${fields[@]}"}; do
    local key="${field%%=*}"
    local value="${field#*=}"
    _ops+=("$(_azdo_add_op "/fields/$key" "$value")")
  done

  # Related link to this board's Component item, in the create request itself.
  if [ "$stamp_link" = "1" ]; then
    _ops+=("$(jq -n -c --arg u "$component_url" \
      '{op: "add", path: "/relations/-", value: {rel: "System.LinkTypes.Related", url: $u, attributes: {comment: "Component link"}}}')")
  fi

  # Add System.History attribution
  _ops+=("$(_azdo_add_op "/fields/System.History" "Created by $RUNNER_ID")")

  local patch_doc
  patch_doc="$(_azdo_join_ops "${_ops[@]}")"

  # Create the work item. The work-item type is percent-encoded: every custom
  # type in this process has a space in its display name ("Agent Enabled
  # Requirement"), and an unencoded space makes the URL malformed — curl
  # rejects it locally (CURLE_URL_MALFORMAT, exit 3) before any request is
  # sent, so the item is silently never created.
  local azdo_base_url="https://dev.azure.com/${AZDO_ORG}/${AZDO_PROJECT}/_apis"
  local wit_encoded
  wit_encoded="$(jq -rn --arg s "$wit" '$s | @uri')"
  local create_url="${azdo_base_url}/wit/workitems/\$${wit_encoded}?api-version=${AZDO_API_VERSION}"

  # A temp-file failure is FAILED (2): under `set -e` a bare failing
  # assignment would exit 1, which reads as a benign DECLINED skip.
  local response_file
  response_file="$(mktemp "${TMPDIR:-/tmp}/board-azdo-response-file.XXXXXX")" || { echo "  ERROR: create_item: cannot allocate temp file" >&2; return 2; }
  trap 'rm -f "${response_file:-}"; trap - RETURN' RETURN

  # curl's own exit status (as opposed to the HTTP status captured via -w)
  # must be checked explicitly: under `set -e`, an unguarded failing command
  # substitution assignment (`http_status="$(curl ...)"`) aborts the function
  # immediately with no diagnostic — a silent bare exit rather than a
  # reported error.
  local http_status curl_rc=0
  if [ "$_AZDO_AUTH_HEADER" = "PAT" ]; then
    # PAT basic auth — credential goes to curl via stdin (-K -), never argv
    # (AB#542): argv is world-readable via /proc/<pid>/cmdline on Linux.
    # Rendered to a variable FIRST — see http_get above for why.
    local pat_cfg
    if pat_cfg="$(_azdo_pat_curl_config "${AZURE_DEVOPS_EXT_PAT}")"; then
      # Herestring, not a pipe -- see http_get above for why.
      http_status="$(curl -s -w '%{http_code}' -o "$response_file" \
        -K - \
        -X POST \
        -H "Content-Type: application/json-patch+json" \
        -d "$patch_doc" \
        "$create_url" <<<"$pat_cfg")" || curl_rc=$?
    else
      curl_rc=1
    fi
  else
    http_status="$(curl -s -w '%{http_code}' -o "$response_file" \
      -X POST \
      -H "$_AZDO_AUTH_HEADER" \
      -H "Content-Type: application/json-patch+json" \
      -d "$patch_doc" \
      "$create_url")" || curl_rc=$?
  fi

  if [ "$curl_rc" -ne 0 ]; then
    echo "  ERROR: curl failed while creating work item (type='$wit', curl exit $curl_rc); request did not complete: $create_url" >&2
    return 2
  fi

  # A create that produced no item is FAILED, never the benign 404 "skip"
  # classify_http_status gives reads: there was nothing to skip — the type,
  # the project, or a relation target (e.g. a wrong AZDO_COMPONENT_ID) does
  # not exist, and the caller must not proceed as if an item were made. The
  # 404 is handled here so the reads' "WARN … skipping" line is not printed.
  if [ "$http_status" = "404" ]; then
    echo "  ERROR: create work item $wit returned 404 — no item was created (unknown type, project, or relation target such as AZDO_COMPONENT_ID=$AZDO_COMPONENT_ID)" >&2
    return 2
  fi
  local rc=0
  classify_http_status "$http_status" "create work item $wit" "$response_file" || rc=$?
  if [ "$rc" -ne 0 ]; then
    return 2
  fi

  # Extract work item ID — a success status without a numeric id is not a create.
  local work_item_id
  work_item_id="$(jq -r '.id // empty' "$response_file" 2>/dev/null)" || work_item_id=""
  case "$work_item_id" in
    ''|*[!0-9]*)
      echo "  ERROR: create work item $wit answered $http_status without a work item id — treating as not created" >&2
      return 2 ;;
  esac

  # If parent link requested, add it
  if [ -n "$parent_id" ]; then
    local parent_url="https://dev.azure.com/${AZDO_ORG}/${AZDO_PROJECT}/_apis/wit/workitems/${parent_id}"
    # Built with jq --arg, never by string splicing: a crafted value must not be
    # able to inject extra JSON-Patch ops (e.g. one removing the component link).
    local link_patch
    link_patch="$(jq -n -c --arg u "$parent_url" \
      '[{op: "add", path: "/relations/-", value: {rel: "System.LinkTypes.Hierarchy-Reverse", url: $u}}]')" || link_patch=""

    local update_url="${azdo_base_url}/wit/workitems/${work_item_id}?api-version=${AZDO_API_VERSION}"
    if [ -z "$link_patch" ] || ! http_patch "$update_url" "$link_patch" "add parent link to $work_item_id"; then
      echo "  WARN: Created work item $work_item_id but could not link to parent $parent_id" >&2
    fi
  fi

  echo "$work_item_id"
}

# _adapter_update_item — update fields/state on an existing work item
# Usage: _adapter_update_item <id> [--state <s>] [--field k=v ...]
# Exit: 0 success, 1 skip (404), 2 error
_adapter_update_item() {
  _require_numeric_id "${1-}" "update_item" || return 2
  _check_config || return 2

  local work_item_id="$1"
  shift

  local state=""
  local -a fields=()

  # Parse optional arguments
  while [ $# -gt 0 ]; do
    case "$1" in
      --state)
        state="$2"
        shift 2
        ;;
      --field)
        fields+=("$2")
        shift 2
        ;;
      *)
        echo "Error: Unknown argument to _adapter_update_item: $1" >&2
        return 2
        ;;
    esac
  done

  # DRY-RUN: if no credentials available, log intended update and return
  _resolve_auth
  if [ "$_AZDO_AUTH_HEADER" = "DRY-RUN" ]; then
    echo "  [DRY-RUN] Would update work item $work_item_id:"
    [ -n "$state" ] && echo "    System.State: $state"
    for field in ${fields[@]+"${fields[@]}"}; do
      echo "    Field: $field"
    done
    return 0
  fi

  # LIVE mode: build JSON PATCH document via jq (values are safely escaped —
  # see _azdo_add_op).
  local -a _ops=()

  if [ -n "$state" ]; then
    _ops+=("$(_azdo_add_op "/fields/System.State" "$state")")
  fi

  for field in ${fields[@]+"${fields[@]}"}; do
    local key="${field%%=*}"
    local value="${field#*=}"
    _ops+=("$(_azdo_add_op "/fields/$key" "$value")")
  done

  # Add System.History attribution
  _ops+=("$(_azdo_add_op "/fields/System.History" "Updated by $RUNNER_ID")")

  local patch_doc
  patch_doc="$(_azdo_join_ops "${_ops[@]}")"

  # Update the work item
  local azdo_base_url="https://dev.azure.com/${AZDO_ORG}/${AZDO_PROJECT}/_apis"
  local update_url="${azdo_base_url}/wit/workitems/${work_item_id}?api-version=${AZDO_API_VERSION}"

  http_patch "$update_url" "$patch_doc" "update work item $work_item_id"
}

# _azdo_link_type <text> — the link type <text> names, ignoring ASCII case, as
# one of parent, child, related, satisfies, predecessor or successor. Returns 1,
# printing nothing, unless the WHOLE value is one of them. Callers show and send
# only the name printed here, or their own spelling of it, never <text> itself.
_azdo_link_type() {
  # Lowercase via tr, not ${var,,}: bash 3.2 (stock macOS) has no case
  # expansion, and a "bad substitution" there exits 1, which reads as DECLINED.
  # Under LC_ALL=C, because in a UTF-8 locale macOS tr stops at a malformed byte
  # after printing what came before it, so "child<0xFF>..." would read as child.
  # The '.' keeps a trailing newline, which $(...) would otherwise drop.
  case "$(printf '%s.' "${1-}" | LC_ALL=C tr '[:upper:]' '[:lower:]')" in
    parent.)    echo parent ;;
    child.)     echo child ;;
    related.)   echo related ;;
    satisfies.) echo satisfies ;;
    predecessor.) echo predecessor ;;
    successor.) echo successor ;;
    *) return 1 ;;
  esac
}

# _adapter_link_items — create a relationship between two work items
# Usage: _adapter_link_items <from_id> <to_id> <link_type>
# Link types (matched ignoring case): Parent, Child, Related, Predecessor,
# Successor. Satisfies is UNSUPPORTED: Azure DevOps has no such relation type
# (docs/board-port.md § link_items). An order link (Predecessor, Successor) from
# an item to itself is refused before any request; one that would close a circle
# is left to Azure DevOps to refuse, and a refusal is reported as FAILED. That it
# does refuse one over REST is not verified (docs/board-port.md § link_items).
# Exit: 0 success, 1 skip (404), 2 error or UNSUPPORTED — the same code under
# this adapter's registered legacy-exit2 deviation; only the "UNSUPPORTED:" line
# on stderr tells them apart.
_adapter_link_items() {
  # Both ids are spliced into request URLs (the PATCH target and the relation
  # url), so both are plain integers or the call is refused before any request.
  _require_numeric_id "${1-}" "link_items (from_id)" || return 2
  _require_numeric_id "${2-}" "link_items (to_id)" || return 2
  # A missing type is FAILED: "$3" unset would end the shell with exit 1, which
  # reads as DECLINED.
  if [ $# -lt 3 ]; then
    echo "  ERROR: link_items requires <from_id> <to_id> <link_type>" >&2
    return 2
  fi

  # Without leading zeros, as unlink_items has them: "09" never ends a relation
  # URL that the pre-read below looks for.
  local from_id to_id link_type
  from_id="$(_azdo_canon_id "$1")"
  to_id="$(_azdo_canon_id "$2")"
  link_type="$(_azdo_link_type "$3")" || link_type=""

  # Map port link types to AzDO relation types. The relation is written on
  # from_id and its rel says what to_id is to from_id, so Parent (from is the
  # parent of to) is -Forward ("Child" in the AzDO UI) and Child is -Reverse
  # ("Parent" there). Azure DevOps keeps the other end itself, so Child(a,b) is
  # the same link as Parent(b,a), and the pre-read below finds it either way.
  # Likewise Predecessor (from lands first) is Dependency-Forward ("Successor" in
  # the AzDO UI: to is the successor) and Successor is Dependency-Reverse.
  local rel_type
  case "$link_type" in
    parent)
      rel_type="System.LinkTypes.Hierarchy-Forward"
      ;;
    child)
      rel_type="System.LinkTypes.Hierarchy-Reverse"
      ;;
    related)
      rel_type="System.LinkTypes.Related"
      ;;
    predecessor)
      rel_type="System.LinkTypes.Dependency-Forward"
      ;;
    successor)
      rel_type="System.LinkTypes.Dependency-Reverse"
      ;;
    satisfies)
      # Said, not substituted: writing a Related link here would report a
      # relationship the board does not hold.
      echo "  UNSUPPORTED: link_items Satisfies is not supported on the azuredevops adapter — Azure DevOps has no Satisfies relation type; link the Story to its Requirement as Related instead (docs/board-port.md § link_items)" >&2
      return 2
      ;;
    *)
      echo "Error: Unsupported link type: $(_azdo_quoted "$(_azdo_shown "$3")")" >&2
      return 2
      ;;
  esac
  case "$link_type" in
    predecessor|successor)
      if [ "$from_id" = "$to_id" ]; then
        echo "  ERROR: link_items $from_id -> $to_id ($link_type) — an item cannot be ordered before or after itself; refusing before any request" >&2
        return 2
      fi ;;
  esac
  _check_config || return 2

  # DRY-RUN: if no credentials available, log intended link and return
  _resolve_auth
  if [ "$_AZDO_AUTH_HEADER" = "DRY-RUN" ]; then
    echo "  [DRY-RUN] Would link work items:"
    echo "    From: $from_id"
    echo "    To: $to_id"
    echo "    Type: $link_type ($rel_type)"
    return 0
  fi

  # Idempotent (AB#665): read the source item's relations first and, when the
  # identical relation (same rel type, same target id) is already there, report
  # PERFORMED without writing — its postcondition "the relationship exists" holds.
  # AzDO rejects a duplicate relation (400), and create_item now adds the Related
  # link to the component itself, so a caller (/refine) that applies the same
  # link afterwards must not fail. The target is matched on its trailing
  # /_apis/wit/workitems/<id>, case-insensitively: AzDO answers with
  # "workItems" and the project GUID, not the URL this adapter writes.
  # Only 0/1/2 leave this pre-read: 1 (source item not found) is DECLINED; any
  # other failure — including a jq parse failure (4/5) on a non-JSON answer — is
  # 2, and an answer that is not a relation array is never read as "no link yet".
  local existing rel_rc=0
  existing="$(_adapter_get_relations "$from_id")" || rel_rc=$?
  if [ "$rel_rc" -eq 1 ]; then
    return 1
  elif [ "$rel_rc" -ne 0 ]; then
    return 2
  fi
  # Slurped, so empty input is [] (length 0) and fails closed, and a
  # multi-document answer is rejected — `jq -e` with no input exits 0.
  if ! printf '%s' "$existing" | jq -s -e 'length == 1 and (.[0] | type == "array")' >/dev/null 2>&1; then
    echo "  ERROR: link_items $from_id -> $to_id — could not read the existing relations (not a relation array); refusing to write" >&2
    return 2
  fi
  # jq -e exits 0 for true and 1 for false; anything else is a relation it could
  # not search, which is not "no such link yet".
  rel_rc=0
  printf '%s' "$existing" | jq -e --arg rel "$rel_type" --arg id "$to_id" '
      any(.[]; .rel == $rel and ((.url // "") | ascii_downcase | endswith("/_apis/wit/workitems/" + $id)))' >/dev/null 2>&1 || rel_rc=$?
  case "$rel_rc" in
    0) echo "  INFO: link $from_id -> $to_id ($link_type) already exists; nothing to write" >&2
       return 0 ;;
    1) ;;
    *) echo "  ERROR: link_items $from_id -> $to_id — could not search the existing relations; refusing to write" >&2
       return 2 ;;
  esac

  # LIVE mode: add the link
  local azdo_base_url="https://dev.azure.com/${AZDO_ORG}/${AZDO_PROJECT}/_apis"
  local target_url="https://dev.azure.com/${AZDO_ORG}/${AZDO_PROJECT}/_apis/wit/workitems/${to_id}"

  local link_patch
  link_patch="$(jq -n -c --arg rel "$rel_type" --arg u "$target_url" \
    '[{op: "add", path: "/relations/-", value: {rel: $rel, url: $u}}]')" || {
    echo "  ERROR: link_items $from_id -> $to_id — could not build the request body" >&2
    return 2
  }

  local update_url="${azdo_base_url}/wit/workitems/${from_id}?api-version=${AZDO_API_VERSION}"
  local rc=0
  http_patch "$update_url" "$link_patch" "link work items $from_id -> $to_id" || rc=$?
  if [ "$rc" -eq 2 ]; then
    case "$link_type" in
      predecessor|successor)
        echo "  ERROR: link_items $from_id -> $to_id ($link_type) — the order was not reported as recorded (see the error above). If Azure DevOps refused it, the link may close a circle; after a transport or server error the outcome is unknown, so read the relations again before retrying." >&2 ;;
    esac
  fi
  return "$rc"
}

# _adapter_query_ready — query for Stories ready to be claimed
# Returns: newline-separated work item IDs on stdout, in backlog order (AB#988):
#   the profile's rank field (fields.rank, Stack Rank) ascending, then id; an
#   item with no rank comes after every ranked one. With no rank field in the
#   profile the order is id ascending, and one NOTE line on stderr says so.
#   The WIQL also carries ORDER BY rank, id, but the order printed is the
#   explicit re-sort below, never the WIQL's.
# Exit: 0 success (empty list is valid), 2 FAILED (this adapter declares
#   legacy-exit2, so FAILED is 2). Every failure of the rank read — a 404
#   included — is 2 with nothing on stdout, never a skip or an empty list. The
#   WIQL request itself still passes http_post's status through (1 on a 404),
#   as it did before AB#988.
_adapter_query_ready() {
  _check_config || return 2

  # The rank field is spliced into the WIQL and the batch read, so it must be a
  # field reference name (letters, digits, '.', '_') and nothing else.
  local rank_field="${FIELD_RANK:-}"
  if [ -n "$rank_field" ] && ! [[ "$rank_field" =~ ^[A-Za-z][A-Za-z0-9_.]*$ ]]; then
    echo "  ERROR: query_ready — the process profile's fields.rank '$(sanitize_untrusted_text "$rank_field")' is not a field reference name; refusing to build a query from it" >&2
    return 2
  fi
  local order_by="ORDER BY [System.Id]"
  if [ -n "$rank_field" ]; then
    order_by="ORDER BY [${rank_field}] ASC, [System.Id] ASC"
  else
    echo "NOTE: query_ready — the process profile declares no fields.rank; ready Stories are returned in id order" >&2
  fi

  # Scope the ready query to THIS board's configuration (AB#597 / REQ-599), so a
  # drain for one component is never handed another component's ready work:
  #   - readiness marker: board.env's AZDO_READY_TAG overrides the process
  #     default (this repo uses 'agent-ops', not the default 'agent-ready').
  #   - component: items this adapter creates carry FIELD_TARGET_COMPONENT_ID =
  #     AZDO_COMPONENT; legacy items of this component left it unset. Both are
  #     ours, so accept the field EQUAL to our component OR empty. A foreign
  #     component sets it to its own value and is thereby excluded. The scope is
  #     enforced in the query the board evaluates, not by filtering afterwards.
  local ready_tag="${AZDO_READY_TAG:-$READY_TAG}"
  local comp_scope="([${FIELD_TARGET_COMPONENT_ID}] = '${AZDO_COMPONENT}' OR [${FIELD_TARGET_COMPONENT_ID}] = '')"
  local wiql_query="SELECT [System.Id] FROM WorkItems WHERE [System.WorkItemType] = '$WIT_STORY' AND [System.State] = '$STATE_STORY_READY' AND [System.Tags] CONTAINS '$ready_tag' AND ${comp_scope} ${order_by}"

  # DRY-RUN: if no credentials available, log the intended query and return.
  _resolve_auth
  if [ "$_AZDO_AUTH_HEADER" = "DRY-RUN" ]; then
    echo "  [DRY-RUN] Would query for ready Stories: ${wiql_query}"
    return 0
  fi

  # LIVE mode: execute WIQL query
  local azdo_base_url="https://dev.azure.com/${AZDO_ORG}/${AZDO_PROJECT}/_apis"

  local query_payload
  query_payload="$(jq -n --arg q "$wiql_query" '{query: $q}')"

  local response_file
  response_file="$(mktemp "${TMPDIR:-/tmp}/board-azdo-response-file.XXXXXX")" \
    || { echo "  ERROR: query_ready: cannot allocate temp file" >&2; return 2; }
  trap 'rm -f "${response_file:-}"; trap - RETURN' RETURN

  local rc=0
  http_post "${azdo_base_url}/wit/wiql?api-version=${AZDO_API_VERSION}" \
    "application/json" "$query_payload" "$response_file" "query ready stories" || rc=$?
  if [ "$rc" -ne 0 ]; then
    return "$rc"
  fi

  # The ids become the batch read's request body, so every one must be a plain
  # positive integer, and the answer must be exactly one JSON document whose
  # workItems is an array. Anything else — no workItems, an empty body, two
  # documents — is FAILED, never read as "nothing ready".
  local ids
  if ! ids="$(jq -c -s 'if length == 1 and (.[0] | type == "object" and (.workItems | type == "array"))
        then .[0].workItems | map(.id) else error("not a WIQL answer") end
      | if all(.[]; type == "number" and . >= 1 and . == floor and . < 1e12) then . else error("non-numeric id") end' \
      "$response_file" 2>/dev/null)" || [ -z "$ids" ]; then
    echo "  ERROR: query_ready — the WIQL answer is not a list of numeric work-item ids" >&2
    return 2
  fi
  if [ -z "$rank_field" ]; then
    printf '%s' "$ids" | jq -r '.[]' || return 2
    return 0
  fi
  # Capture the rc and return it explicitly: port.sh runs under set -e, so a
  # failing call left as the function's last command would exit the shell
  # before the RETURN trap above removes the WIQL response file.
  rc=0
  _azdo_order_by_rank "$rank_field" "$ids" || rc=$?
  if [ "$rc" -ne 0 ]; then
    return 2
  fi
  return 0
}

# _azdo_order_by_rank <rank-field> <ids-json-array> — print the ids in backlog
# order: ranked ascending, ties by id, unranked after every ranked one (AB#988).
# The order is applied here by an explicit rule rather than trusted to WIQL,
# whose placement of empty ranks is the platform's choice. Ranks come from ONE
# batched fields read per chunk of at most 200 ids (POST wit/workitemsbatch,
# the API's per-request cap) — never one call per item. Only ids the WIQL
# answer named are printed, and every one of them must come back from the
# batch, or the whole read is FAILED (2): no partial or padded ready list.
# Every failure — an HTTP error of any status (a 404 included: one ready item
# deleted between the WIQL and the batch read fails the whole batch), a
# malformed answer, a missing item — returns 2 and prints nothing. The caller
# runs this in an `|| rc=$?` context, where errexit is off, so every step
# checks its own status.
# A subshell body, so its temp-file cleanup is an EXIT trap of its own and does
# not replace the caller's RETURN trap.
_azdo_order_by_rank() (
  local rank_field="$1" ids="$2"
  local n
  n="$(printf '%s' "$ids" | jq 'length' 2>/dev/null)" || return 2
  [[ "$n" =~ ^[0-9]+$ ]] || return 2
  [ "$n" -gt 0 ] || return 0

  local azdo_base_url="https://dev.azure.com/${AZDO_ORG}/${AZDO_PROJECT}/_apis"
  local batch_file acc
  batch_file="$(mktemp "${TMPDIR:-/tmp}/board-azdo-rank-batch.XXXXXX")" || { echo "  ERROR: query_ready: cannot allocate temp file" >&2; return 2; }
  acc="$(mktemp "${TMPDIR:-/tmp}/board-azdo-rank-acc.XXXXXX")" || { rm -f "$batch_file"; echo "  ERROR: query_ready: cannot allocate temp file" >&2; return 2; }
  trap 'rm -f "${batch_file:-}" "${acc:-}"' EXIT

  # The id list heads the accumulator, so the final jq reads it from the file,
  # not from one command-line argument (no argv cap on a large ready set).
  printf '%s\n' "$ids" >"$acc" || return 2

  local max_ids=200 start chunk body rc
  for ((start = 0; start < n; start += max_ids)); do
    chunk="$(printf '%s' "$ids" | jq -c --argjson s "$start" --argjson m "$max_ids" '.[$s:($s + $m)]')" || return 2
    body="$(jq -n -c --argjson ids "$chunk" --arg f "$rank_field" '{ids: $ids, fields: ["System.Id", $f]}')" || return 2
    rc=0
    http_post "${azdo_base_url}/wit/workitemsbatch?api-version=${AZDO_API_VERSION}" \
      "application/json" "$body" "$batch_file" "query ready stories: rank batch read" || rc=$?
    if [ "$rc" -ne 0 ]; then
      echo "  ERROR: query_ready rank batch read failed; refusing to report a partial or empty ready list" >&2
      return 2
    fi
    if ! jq -s -e 'length == 1 and (.[0] | type == "object" and (.value | type == "array"))' \
        "$batch_file" >/dev/null 2>&1; then
      echo "  ERROR: query_ready rank batch read — the board's answer is not a work-item batch; refusing to report an order" >&2
      return 2
    fi
    jq -c '.value' "$batch_file" >>"$acc" || return 2
  done

  # .[0] is the WIQL id list; .[1:] the batch values. id -> rank (a number, or
  # null when the item carries none).
  local ordered
  if ! ordered="$(jq -r -s --arg f "$rank_field" '
    .[0] as $ids
    | (.[1:] | add | map({key: (.id | tostring),
                          value: (.fields[$f] | if type == "number" then . else null end)})
         | from_entries) as $rank
    | if all($ids[]; tostring as $k | $rank | has($k)) then . else error("missing") end
    | $ids
    | map(tostring as $k | {id: ., rank: $rank[$k]})
    | sort_by([(if .rank == null then 1 else 0 end), (.rank // 0), .id])
    | .[].id' "$acc" 2>/dev/null)"; then
    echo "  ERROR: query_ready rank batch read — the board did not return every ready item; refusing to report a partial or reordered list" >&2
    return 2
  fi
  printf '%s\n' "$ordered"
)

# _adapter_query_stale_claims — find Stories with stale claims
# Usage: _adapter_query_stale_claims <minutes>
# Returns: newline-separated work item IDs on stdout
# Exit: 0 success (empty list is valid), 1 skip, 2 error
_adapter_query_stale_claims() {
  _check_config || return 2

  # `${1-60}` (no colon): defaults ONLY when no argument was passed at all.
  # An explicit empty string ("$1" set-but-empty) must fall through to the
  # guard below and be REJECTED, not silently coerced to the default — the
  # earlier `${1:-60}` form made the `''` arm of the guard dead code (an
  # explicit "" always became 60 before the case statement ever saw it).
  local threshold_minutes="${1-60}"

  # Positive-integer guard (AB#531; mirrors mock.sh's validation, which this
  # adapter lacked). An empty/non-numeric value used to reach the WIQL
  # literal verbatim; a `0` (or `00`, `000`, ...) silently marks every
  # InDevelopment Story stale (cutoff == now), and on GNU `date` a NEGATIVE
  # value runs `date -d "-N minutes ago"` which resolves to a FUTURE cutoff,
  # so the whole in-progress set reads as stale with no error at all.
  #
  # The digit-only shape check catches empty/non-numeric/negative (a `-` is
  # not a digit), but NOT `00`/`000`: those are all-digit strings that are
  # not literally the string "0", so a naive `|0)` case arm lets them
  # through. The numeric comparison below closes that: `10#` forces base-10
  # interpretation so a leading-zero value like `08`/`09` is read as eight/
  # nine, not rejected as an invalid octal digit (bash arithmetic without
  # `10#` on a leading-0 numeral tries octal and "08" is not valid octal).
  case "$threshold_minutes" in
    ''|*[!0-9]*)
      echo "  ERROR: query_stale_claims takes a positive whole number of minutes, got '$threshold_minutes'" >&2
      return 2
      ;;
  esac
  if [ "$((10#$threshold_minutes))" -le 0 ]; then
    echo "  ERROR: query_stale_claims takes a positive whole number of minutes, got '$threshold_minutes'" >&2
    return 2
  fi

  # Reclamation is scoped to THIS component the same way ready-selection is
  # (AB#597 / REQ-599): never reclaim another component's stale claims. Accept
  # the component field EQUAL to our component OR empty (legacy items).
  local comp_scope="([${FIELD_TARGET_COMPONENT_ID}] = '${AZDO_COMPONENT}' OR [${FIELD_TARGET_COMPONENT_ID}] = '')"

  # DRY-RUN: if no credentials available, log intended query and return
  _resolve_auth
  if [ "$_AZDO_AUTH_HEADER" = "DRY-RUN" ]; then
    echo "  [DRY-RUN] Would query for stale claims (State=$STATE_STORY_IN_PROGRESS, ChangedDate > ${threshold_minutes}m ago, component-scoped: ${comp_scope})"
    return 0
  fi

  # LIVE mode: execute WIQL query
  local azdo_base_url="https://dev.azure.com/${AZDO_ORG}/${AZDO_PROJECT}/_apis"

  # Calculate the threshold date (WIQL uses @Today - N for days, but we need minutes)
  # WIQL doesn't support minute-level offsets directly, so we compute an ISO date in the shell
  local threshold_date
  if date --version >/dev/null 2>&1; then
    # GNU date
    threshold_date="$(date -u -d "${threshold_minutes} minutes ago" +%Y-%m-%dT%H:%M:%SZ)"
  else
    # BSD date (macOS)
    threshold_date="$(date -u -v-"${threshold_minutes}"M +%Y-%m-%dT%H:%M:%SZ)"
  fi

  # WIQL query for Stories in InDevelopment with ChangedDate older than threshold
  local wiql_query="SELECT [System.Id] FROM WorkItems WHERE [System.WorkItemType] = '$WIT_STORY' AND [System.State] = '$STATE_STORY_IN_PROGRESS' AND [System.ChangedDate] < '${threshold_date}' AND ${comp_scope} ORDER BY [System.Id]"

  local query_payload
  query_payload="$(jq -n --arg q "$wiql_query" '{query: $q}')"

  # timePrecision=true is REQUIRED whenever the WIQL includes a full
  # date-TIME literal (as opposed to a date-only literal): without it AzDO
  # rejects the query with HTTP 400 VssPropertyValidationException ("You
  # cannot supply a time with the date when running a query using date
  # precision"), because WIQL date comparisons default to day precision.
  # query_ready's WIQL has no date/time comparison so it doesn't need this.
  local response_file
  response_file="$(mktemp "${TMPDIR:-/tmp}/board-azdo-response-file.XXXXXX")"
  trap 'rm -f "${response_file:-}"; trap - RETURN' RETURN

  local rc=0
  http_post "${azdo_base_url}/wit/wiql?timePrecision=true&api-version=${AZDO_API_VERSION}" \
    "application/json" "$query_payload" "$response_file" "query stale claims" || rc=$?
  if [ "$rc" -ne 0 ]; then
    return "$rc"
  fi

  # Extract work item IDs from response
  jq -r '.workItems[]?.id // empty' "$response_file"
}

# _adapter_claim_item — atomically claim a work item
# Usage: _adapter_claim_item <id> [owner]
# NOTE: <owner> is written to System.AssignedTo, which Azure DevOps identity-
# validates server-side — it MUST be a resolvable platform identity (a project
# member's email/UPN or display name). An arbitrary runner id (e.g.
# "orchestrator-1", "drain-run-42") is rejected with HTTP 400. Attribution for
# non-identity runner ids is recorded separately via System.History ("Claimed
# by $RUNNER_ID"); pass a valid AzDO identity as <owner>, or omit it to default
# to RUNNER_ID (which itself must then be a resolvable identity to succeed).
# Exit: 0 success (claimed), 1 already-claimed, 2 error
_adapter_claim_item() {
  # Exit 1 here means another runner won, so a bad or missing id must be 2.
  _require_numeric_id "${1-}" "claim_item" || return 2
  _check_config || return 2

  local work_item_id="$1"
  local owner="${2:-$RUNNER_ID}"  # Default to RUNNER_ID if not supplied

  # DRY-RUN: if no credentials available, log intended claim and return
  _resolve_auth
  if [ "$_AZDO_AUTH_HEADER" = "DRY-RUN" ]; then
    echo "  [DRY-RUN] Would claim work item $work_item_id for $owner"
    return 0
  fi

  # LIVE mode: read current state and revision
  local azdo_base_url="https://dev.azure.com/${AZDO_ORG}/${AZDO_PROJECT}/_apis"
  local get_url="${azdo_base_url}/wit/workitems/${work_item_id}?api-version=${AZDO_API_VERSION}"

  local response_file
  response_file="$(mktemp "${TMPDIR:-/tmp}/board-azdo-response-file.XXXXXX")"
  trap 'rm -f "${response_file:-}"; trap - RETURN' RETURN

  local rc=0
  http_get "$get_url" "$response_file" "read work item $work_item_id for claim" || rc=$?
  if [ "$rc" -ne 0 ]; then
    return "$rc"
  fi

  # Extract current state
  local current_state
  current_state="$(jq -r '.fields."System.State"' "$response_file")"

  # Check if already claimed (state != New)
  if [ "$current_state" != "$STATE_STORY_READY" ]; then
    echo "already-claimed"
    return 1
  fi

  # Attempt atomic claim using JSON-Patch test operation. One jq builds the whole
  # body, so owner and RUNNER_ID are always data and it is never sent without
  # its /rev test: an answer with no integer revision is refused.
  local claim_patch
  if ! claim_patch="$(jq -c --arg state "$STATE_STORY_IN_PROGRESS" --arg owner "$owner" --arg by "Claimed by $RUNNER_ID" '
      if .rev | type == "number" and . == floor and . >= 1 then
        [ {op: "test", path: "/rev", value: .rev},
          {op: "add", path: "/fields/System.State", value: $state},
          {op: "add", path: "/fields/System.AssignedTo", value: $owner},
          {op: "add", path: "/fields/System.History", value: $by} ]
      else error("no revision") end' "$response_file" 2>/dev/null)"; then
    echo "  ERROR: claim_item $work_item_id — the board's answer has no integer revision; refusing to write" >&2
    return 2
  fi

  local update_url="${azdo_base_url}/wit/workitems/${work_item_id}?api-version=${AZDO_API_VERSION}"

  local claim_response_file
  claim_response_file="$(mktemp "${TMPDIR:-/tmp}/board-azdo-claim-response-file.XXXXXX")"
  trap 'rm -f "${claim_response_file:-}"; trap - RETURN' RETURN

  # curl's own exit status is checked explicitly — see http_get above
  # (AB#542 closed the prior silent-exit gap at this site). PAT basic auth
  # to curl via stdin (-K -), never argv, for the same reason as http_get.
  local http_status claim_curl_rc=0
  if [ "$_AZDO_AUTH_HEADER" = "PAT" ]; then
    # Rendered to a variable FIRST — see http_get above for why.
    local pat_cfg
    if pat_cfg="$(_azdo_pat_curl_config "${AZURE_DEVOPS_EXT_PAT}")"; then
      # Herestring, not a pipe -- see http_get above for why.
      http_status="$(curl -s -w '%{http_code}' -o "$claim_response_file" \
        -K - \
        -X PATCH \
        -H "Content-Type: application/json-patch+json" \
        -d "$claim_patch" \
        "$update_url" <<<"$pat_cfg")" || claim_curl_rc=$?
    else
      claim_curl_rc=1
    fi
  else
    http_status="$(curl -s -w '%{http_code}' -o "$claim_response_file" \
      -X PATCH \
      -H "$_AZDO_AUTH_HEADER" \
      -H "Content-Type: application/json-patch+json" \
      -d "$claim_patch" \
      "$update_url")" || claim_curl_rc=$?
  fi

  if [ "$claim_curl_rc" -ne 0 ]; then
    echo "  ERROR: curl failed while claiming work item $work_item_id (curl exit $claim_curl_rc); request did not complete: $update_url" >&2
    return 2
  fi

  # Check result
  case "$http_status" in
    200|204)
      # Success - claimed
      echo "claimed"
      return 0
      ;;
    409)
      # Conflict - revision changed, item was claimed concurrently
      echo "already-claimed"
      return 1
      ;;
    404)
      # Not found - skip
      echo "  WARN: Work item $work_item_id not found during claim" >&2
      return 1
      ;;
    400)
      # Bad request - almost always System.AssignedTo rejecting a non-identity
      # owner value. AzDO identity-validates AssignedTo server-side, so this
      # is a common, fixable misuse rather than a generic error.
      echo "  ERROR: claim work item $work_item_id returned 400 (bad request) — Azure DevOps identity-validates System.AssignedTo, so owner '$owner' must be a resolvable platform identity (project member email/UPN or display name), not an arbitrary runner id" >&2
      return 2
      ;;
    *)
      # Other error
      classify_http_status "$http_status" "claim work item $work_item_id" "$claim_response_file"
      ;;
  esac
}

# -----------------------------------------------------------------------------
# Read-only query functions (REQ-352, REQ-353)
# -----------------------------------------------------------------------------

# _adapter_query — execute a WIQL query (read-only)
# Usage: _adapter_query <wiql>
# Returns: JSON response on stdout (caller parses)
# Exit: 0 success, 1 skip, 2 error
_adapter_query() {
  _check_config || return 2

  local wiql="$1"

  # DRY-RUN: if no credentials available, log intended query and return empty result
  _resolve_auth
  if [ "$_AZDO_AUTH_HEADER" = "DRY-RUN" ]; then
    echo "  [DRY-RUN] Would query: ${wiql:0:80}..." >&2
    echo '{"workItems": []}'
    return 0
  fi

  # LIVE mode: execute WIQL query
  local azdo_base_url="https://dev.azure.com/${AZDO_ORG}/${AZDO_PROJECT}/_apis"

  local query_payload
  query_payload="$(jq -n --arg q "$wiql" '{query: $q}')"

  local response_file
  response_file="$(mktemp "${TMPDIR:-/tmp}/board-azdo-response-file.XXXXXX")"
  trap 'rm -f "${response_file:-}"; trap - RETURN' RETURN

  local rc=0
  http_post "${azdo_base_url}/wit/wiql?api-version=${AZDO_API_VERSION}" \
    "application/json" "$query_payload" "$response_file" "WIQL query" || rc=$?
  if [ "$rc" -ne 0 ]; then
    return "$rc"
  fi

  cat "$response_file"
}

# _adapter_get_item — get a single work item with fields (read-only)
# Usage: _adapter_get_item <id>
# Returns: JSON response on stdout
# Exit: 0 success, 1 skip (404), 2 error
_adapter_get_item() {
  _require_numeric_id "${1-}" "get_item" || return 2
  _check_config || return 2

  local work_item_id="$1"

  # A read never answers a stub: with no credentials it is an honest error (AB#643).
  _require_read_auth "get work item $work_item_id" || return 2

  # LIVE mode: fetch work item
  local azdo_base_url="https://dev.azure.com/${AZDO_ORG}/${AZDO_PROJECT}/_apis"
  local get_url="${azdo_base_url}/wit/workitems/${work_item_id}?api-version=${AZDO_API_VERSION}&\$expand=relations"

  local response_file
  response_file="$(mktemp "${TMPDIR:-/tmp}/board-azdo-response-file.XXXXXX")"
  trap 'rm -f "${response_file:-}"; trap - RETURN' RETURN

  local rc=0
  http_get "$get_url" "$response_file" "get work item $work_item_id" || rc=$?
  if [ "$rc" -ne 0 ]; then
    return "$rc"
  fi

  cat "$response_file"
}

# _adapter_get_relations — get relations for a work item (read-only)
# Usage: _adapter_get_relations <id>
# Returns: JSON array of relations on stdout
#   as Azure DevOps answers them: rel says what the TARGET is to this item, so
#   Dependency-Reverse points at an item that lands before this one
# Exit: 0 success, 1 skip (404), 2 error
_adapter_get_relations() {
  _require_numeric_id "${1-}" "get_relations" || return 2
  _check_config || return 2

  local work_item_id="$1"

  # A read never answers empty relations: with no credentials it is an honest error (AB#643).
  _require_read_auth "get relations for work item $work_item_id" || return 2

  # LIVE mode: fetch work item with relations
  local azdo_base_url="https://dev.azure.com/${AZDO_ORG}/${AZDO_PROJECT}/_apis"
  local get_url="${azdo_base_url}/wit/workitems/${work_item_id}?api-version=${AZDO_API_VERSION}&\$expand=relations"

  # A temp-file failure is FAILED (2), never a bare set -e exit 1 (DECLINED).
  local response_file
  response_file="$(mktemp "${TMPDIR:-/tmp}/board-azdo-response-file.XXXXXX")" || { echo "  ERROR: get relations for $work_item_id: cannot allocate temp file" >&2; return 2; }
  trap 'rm -f "${response_file:-}"; trap - RETURN' RETURN

  local rc=0
  http_get "$get_url" "$response_file" "get relations for $work_item_id" || rc=$?
  if [ "$rc" -ne 0 ]; then
    return "$rc"
  fi

  # The answer must be exactly ONE work-item object whose .relations is an array
  # or absent/null (→ []). Anything else — an empty or whitespace-only body (jq
  # emits nothing and exits 0 on empty input, which once read as "no relations"
  # AND passed link_items' array check), several documents, a non-object, a
  # string-typed .relations — is FAILED (2), never a relation set. -c, not -r:
  # -r would unwrap a string-typed .relations into text that parses as an array.
  local relations
  if ! relations="$(jq -s -c '
      if length == 1 and (.[0] | type == "object") and ((.[0].relations // []) | type == "array")
      then (.[0].relations // [])
      else error("not a single work item with a relation array") end' "$response_file" 2>/dev/null)"; then
    echo "  ERROR: get relations for $work_item_id — the board's answer is not a work item with a relation array; refusing to report a relation set" >&2
    return 2
  fi
  printf '%s\n' "$relations"
}

# _adapter_list_items <wit> [state] — enumerate existing items of a type (optionally
# filtered by state) in the configured project, for plan-matching. Runs a flat WIQL
# query for the ids, then a batch GET for titles+states. Returns a JSON array of
# {id, title, state}. Exit: 0 success (empty array valid), 1 skip, 2 error.
_adapter_list_items() {
  _check_config || return 2
  local wit="$1" state="${2:-}"

  # In WIQL a quote inside a string literal is written twice; left single, it
  # would end the literal and the rest of the value would read as query text.
  local q="'"
  wit="${wit//$q/$q$q}" state="${state//$q/$q$q}"

  local wiql="SELECT [System.Id] FROM WorkItems WHERE [System.TeamProject] = @project AND [System.WorkItemType] = '${wit}'"
  [ -n "$state" ] && wiql="${wiql} AND [System.State] = '${state}'"

  local qresp rc=0
  qresp="$(_adapter_query "$wiql")" || rc=$?
  [ "$rc" -ne 0 ] && return "$rc"

  # The batch GET accepts at most 200 ids per request (more → HTTP 500), so the
  # WIQL id list is split into comma-joined chunks of <=200, one per line, in
  # WIQL order (AB#798/AB#799). The ids are spliced into the request URL, so
  # every one must be a plain positive integer; anything else (or an answer
  # that is not JSON) is FAILED, never filtered out or "cleaned up".
  local max_ids=200
  local chunks
  if ! chunks="$(printf '%s' "$qresp" | jq -r --argjson n "$max_ids" '
      [.workItems[]?.id]
      | if all(.[]; type == "number" and . >= 1 and . == floor and . < 1e12) then . else error("non-numeric id") end
      | map(tostring) | . as $a | range(0; length; $n) | $a[.:(. + $n)] | join(",")' 2>/dev/null)"; then
    echo "  ERROR: list_items — the WIQL answer is not a list of numeric work-item ids; refusing to build a batch request from it" >&2
    return 2
  fi
  [ -z "$chunks" ] && { echo '[]'; return 0; }   # covers DRY-RUN (empty) and no matches

  local -a chunk_list=()
  local line
  while IFS= read -r line; do
    [ -n "$line" ] && chunk_list+=("$line")
  done <<<"$chunks"

  # Each chunk's projection is appended to $acc; nothing reaches stdout until
  # every chunk succeeded, so a failing chunk fails the whole op (no partial result).
  # A 200 answer is a chunk only when it is ONE JSON object whose .value is an
  # array holding exactly as many items as the chunk asked for: an empty body,
  # `{}`, a missing .value or a short one would otherwise read as fewer items.
  local azdo_base_url="https://dev.azure.com/${AZDO_ORG}/${AZDO_PROJECT}/_apis"
  local f acc rc2 chunk batch_url want
  f="$(mktemp "${TMPDIR:-/tmp}/board-azdo.XXXXXX")"; acc="$(mktemp "${TMPDIR:-/tmp}/board-azdo.XXXXXX")"; trap 'rm -f "${f:-}" "${acc:-}"; trap - RETURN' RETURN
  for chunk in "${chunk_list[@]}"; do
    batch_url="${azdo_base_url}/wit/workitems?ids=${chunk}&fields=System.Id,System.Title,System.State&api-version=${AZDO_API_VERSION}"
    rc2=0
    http_get "$batch_url" "$f" "list_items batch get" || rc2=$?
    [ "$rc2" -ne 0 ] && return "$rc2"
    want="$(printf '%s' "$chunk" | tr ',' '\n' | wc -l | tr -d ' ')"; want=$((want + 1))
    if ! jq -s -e --argjson n "$want" \
        'length == 1 and (.[0] | type == "object" and (.value | type == "array") and (.value | length) == $n)' \
        "$f" >/dev/null 2>&1; then
      echo "  ERROR: list_items batch get — the board's answer is not a batch of the $want work items asked for (empty, not an object, no .value array, or a short one); refusing to report a partial list" >&2
      return 2
    fi
    jq -c '[.value[]? | {id: .id, title: .fields["System.Title"], state: .fields["System.State"]}]' "$f" >>"$acc" || {
      echo "  ERROR: list_items batch get — the board's answer is not a work-item batch; refusing to report a partial list" >&2
      return 2
    }
  done
  jq -s -c 'add // []' "$acc"
}

# _adapter_delete_item <id> [--destroy] — retire an item the plan dropped.
# Default: soft-delete to the recycle bin (~30-day restore). With --destroy:
# permanent, irreversible. Exit: 0 success, 1 skip (404), 2 error.
_adapter_delete_item() {
  # An id carrying its own query string could ask for destroy=true.
  _require_numeric_id "${1-}" "delete_item" || return 2
  _check_config || return 2
  local id="$1"; shift || true
  local destroy=""
  while [ $# -gt 0 ]; do
    case "$1" in
      --destroy) destroy=1; shift ;;
      *) echo "Error: unknown arg to delete_item: $1" >&2; return 2 ;;
    esac
  done

  _resolve_auth
  if [ "$_AZDO_AUTH_HEADER" = "DRY-RUN" ]; then
    if [ -n "$destroy" ]; then echo "  [DRY-RUN] Would DELETE work item ${id} (permanent, destroy=true)" >&2
    else echo "  [DRY-RUN] Would delete work item ${id} (recycle bin, restorable)" >&2; fi
    return 0
  fi

  local azdo_base_url="https://dev.azure.com/${AZDO_ORG}/${AZDO_PROJECT}/_apis"
  local del_url="${azdo_base_url}/wit/workitems/${id}?api-version=${AZDO_API_VERSION}"
  [ -n "$destroy" ] && del_url="${del_url}&destroy=true"

  local response_file; response_file="$(mktemp "${TMPDIR:-/tmp}/board-azdo-response-file.XXXXXX")"; trap 'rm -f "${response_file:-}"; trap - RETURN' RETURN
  local http_status curl_rc=0
  if [ "$_AZDO_AUTH_HEADER" = "PAT" ]; then
    # PAT basic auth — credential goes to curl via stdin (-K -), never argv
    # (AB#542): argv is world-readable via /proc/<pid>/cmdline on Linux.
    # Rendered to a variable FIRST — see http_get above for why.
    local pat_cfg
    if pat_cfg="$(_azdo_pat_curl_config "${AZURE_DEVOPS_EXT_PAT}")"; then
      # Herestring, not a pipe -- see http_get above for why.
      http_status="$(curl -s -w '%{http_code}' -o "$response_file" -K - -X DELETE "$del_url" <<<"$pat_cfg")" || curl_rc=$?
    else
      curl_rc=1
    fi
  else
    http_status="$(curl -s -w '%{http_code}' -o "$response_file" -X DELETE -H "$_AZDO_AUTH_HEADER" "$del_url")" || curl_rc=$?
  fi

  if [ "$curl_rc" -ne 0 ]; then
    echo "  ERROR: curl failed while deleting work item ${id} (curl exit $curl_rc); request did not complete: $del_url" >&2
    return 2
  fi

  classify_http_status "$http_status" "delete work item ${id}" "$response_file"
}

# _adapter_add_comment <id> <text> — add a discussion comment to a work item,
# via the Azure DevOps work-item comments REST API (api-version
# 7.1-preview.3 — comments are not yet GA on the main wit API surface).
# Exit: 0 success, 1 skip (404), 2 error.
_adapter_add_comment() {
  _require_numeric_id "${1-}" "add_comment" || return 2
  _check_config || return 2
  local work_item_id="$1"
  local text="$2"

  _resolve_auth
  if [ "$_AZDO_AUTH_HEADER" = "DRY-RUN" ]; then
    echo "  [DRY-RUN] Would add comment to work item $work_item_id:"
    echo "    $text"
    return 0
  fi

  local azdo_base_url="https://dev.azure.com/${AZDO_ORG}/${AZDO_PROJECT}/_apis"
  local comment_url="${azdo_base_url}/wit/workItems/${work_item_id}/comments?api-version=7.1-preview.3"
  local payload
  payload="$(jq -n --arg t "$text" '{text: $t}')"

  local response_file; response_file="$(mktemp "${TMPDIR:-/tmp}/board-azdo-response-file.XXXXXX")"; trap 'rm -f "${response_file:-}"; trap - RETURN' RETURN
  http_post "$comment_url" "application/json" "$payload" "$response_file" "add comment to work item $work_item_id"
}

# _adapter_get_comments <id> — a work item's comments as a JSON array of
# {text, author, date} on stdout. Each comment's text is board-controlled and thus
# UNTRUSTED — run through sanitize_untrusted_text before it is returned (same rule as
# every other retrieved prose in this adapter, AB#531). Exit: 0 success, 1 skip (404),
# 2 error.
_adapter_get_comments() {
  _require_numeric_id "${1-}" "get_comments" || return 2
  _check_config || return 2
  local work_item_id="$1"

  # A read never answers "no comments" it did not verify: with no credentials it is an
  # honest error (AB#643).
  _require_read_auth "get comments for work item $work_item_id" || return 2

  local azdo_base_url="https://dev.azure.com/${AZDO_ORG}/${AZDO_PROJECT}/_apis"
  local url="${azdo_base_url}/wit/workItems/${work_item_id}/comments?api-version=7.1-preview.3"
  local rf; rf="$(mktemp "${TMPDIR:-/tmp}/board-azdo.XXXXXX")"; trap 'rm -f "${rf:-}"; trap - RETURN' RETURN
  local rc=0
  http_get "$url" "$rf" "get comments for work item $work_item_id" || rc=$?
  [ "$rc" -ne 0 ] && return "$rc"
  # A 2xx with a body that does not parse is a genuine failure, not zero comments;
  # so is one that is not ONE object with a .comments array (an empty body, `{}`),
  # which `(.comments // [])` would otherwise read as "no comments" (AB#798).
  jq -s -e 'length == 1 and (.[0] | type == "object" and (.comments | type == "array"))' "$rf" >/dev/null 2>&1 \
    || { echo "  ERROR: get comments for $work_item_id — the board's answer is not a comment list (not JSON, or no .comments array); refusing to report zero comments" >&2; return 2; }

  # Build the array one comment at a time so each free-form field can be sanitized;
  # jq alone cannot call the shell sanitizer. text AND author are board-controlled
  # (createdBy.displayName is free-form), so both are flattened.
  local out="[]" n i text author date
  n="$(jq '(.comments // []) | length' "$rf")"
  i=0
  while [ "$i" -lt "$n" ]; do
    text="$(jq -r --argjson i "$i" '.comments[$i].text // ""' "$rf")"
    text="$(sanitize_untrusted_text "$text")"
    author="$(jq -r --argjson i "$i" '.comments[$i].createdBy.displayName // ""' "$rf")"
    author="$(sanitize_untrusted_text "$author")"
    date="$(jq -r --argjson i "$i" '.comments[$i].createdDate // ""' "$rf")"
    out="$(jq -c --arg t "$text" --arg a "$author" --arg d "$date" \
      '. += [{text:$t, author:(if $a=="" then null else $a end), date:(if $d=="" then null else $d end)}]' <<<"$out")"
    i=$((i + 1))
  done
  printf '%s\n' "$out"
}

# _AZDO_INVISIBLE_CHARS — the invisible and bidi formatting characters (U+061C ALM,
# U+200B-200F zero-width and LRM/RLM, U+202A-202E embeddings and overrides,
# U+2066-2069 isolates) as UTF-8 byte strings. sanitize_untrusted_text leaves
# them in place, and they can reorder or hide what an operator reads (AB#989).
_AZDO_INVISIBLE_CHARS=(
  $'\xd8\x9c' $'\xe2\x80\x8b' $'\xe2\x80\x8c' $'\xe2\x80\x8d' $'\xe2\x80\x8e' $'\xe2\x80\x8f'
  $'\xe2\x80\xaa' $'\xe2\x80\xab' $'\xe2\x80\xac' $'\xe2\x80\xad' $'\xe2\x80\xae'
  $'\xe2\x81\xa6' $'\xe2\x81\xa7' $'\xe2\x81\xa8' $'\xe2\x81\xa9'
)

# _azdo_shown <text> — <text> as it is safe to echo: sanitize_untrusted_text,
# then every character in _AZDO_INVISIBLE_CHARS replaced by '?'. Byte-wise
# (LC_ALL=C in a subshell body), so the result does not depend on the
# caller's locale and the caller's locale is untouched.
_azdo_shown() (
  export LC_ALL=C
  local out s
  out="$(sanitize_untrusted_text "${1-}")"
  for s in "${_AZDO_INVISIBLE_CHARS[@]}"; do out="${out//"$s"/?}"; done
  printf '%s' "$out"
)

# _azdo_quoted <text> — <text> as one JSON string ("a'b", with a '"' or '\' in
# it escaped), the one form every message shows a caller's tag or link type in:
# a quote character inside the value cannot end it early and make the rest of
# the line read as the adapter's own words (AB#989). Quote only text that is
# already terminal-inert — an accepted tag, or the _azdo_shown form of one.
_azdo_quoted() {
  jq -nr --arg t "${1-}" '$t | @json'
}

# _azdo_check_tag <operation> <tag> — a tag is one non-empty name: no ';' (the
# separator of System.Tags) or ',', no control character, no leading or
# trailing whitespace (Azure DevOps trims those, so the name would not be the
# one asked for). An accepted tag is echoed as it is, so it must also be
# terminal-inert already (AB#738): _azdo_shown must leave it unchanged — nothing
# sanitize_untrusted_text would rewrite (C0/C1 controls, DEL, NEL, U+2028/2029,
# a run of whitespace) and no character in _AZDO_INVISIBLE_CHARS. Anything else
# is FAILED (2) before any request, and is shown only through _azdo_shown.
_azdo_check_tag() (
  local LC_ALL=C   # bash's own pattern matching, on bytes; _shown sets its own
  local tag="${2-}"
  case "$tag" in
    ''|*[,\;]*|[[:space:]]*|*[[:space:]]|*[[:cntrl:]]*) ;;
    *) [ "$(_azdo_shown "$tag")" = "$tag" ] && return 0 ;;
  esac
  echo "  ERROR: $1 — $(_azdo_quoted "$(_azdo_shown "$tag")") is not one tag name (empty, a separator, a control, invisible or bidi character, or surrounding or repeated whitespace); refusing before any request" >&2
  return 2
)

# _azdo_canon_id <digits> — the id without leading zeros ("09" -> "9", "0" ->
# "0"), so an id is compared as the number it names. Textual, not $((10#…)):
# a long digit string must not wrap to a different id. Call it only on an id
# _require_numeric_id has accepted.
_azdo_canon_id() {
  local id="${1#"${1%%[!0]*}"}"
  printf '%s' "${id:-0}"
}

# _adapter_remove_tag <id> <tag> — remove one tag and keep every other tag
# (AB#989). Reads the item with its revision, drops the tag from System.Tags
# (matched ignoring ASCII case, as Azure DevOps compares tags), and writes the
# rest back in ONE PATCH that opens with `test /rev`: if the item changed after
# it was read, the write fails rather than overwrite that change.
# Exit: 0 removed, 1 skip (item not found, or the tag is not on it), 2 error
# (FAILED, legacy-exit2 — a stale revision included).
# A subshell body, so its temp-file cleanup is an EXIT trap of its own and runs
# on every path, set -e exits included (the _azdo_order_by_rank pattern).
_adapter_remove_tag() (
  _require_numeric_id "${1-}" "remove_tag" || return 2
  if [ $# -lt 2 ]; then
    echo "  ERROR: remove_tag requires <id> <tag>" >&2
    return 2
  fi
  _azdo_check_tag "remove_tag" "$2" || return 2
  _check_config || return 2
  local work_item_id tag="$2"
  work_item_id="$(_azdo_canon_id "$1")"

  if [ "$_AZDO_AUTH_HEADER" = "DRY-RUN" ]; then
    echo "  [DRY-RUN] Would remove tag $(_azdo_quoted "$tag") from work item $work_item_id"
    return 0
  fi

  local item_url="https://dev.azure.com/${AZDO_ORG}/${AZDO_PROJECT}/_apis/wit/workitems/${work_item_id}?api-version=${AZDO_API_VERSION}"
  local rf
  rf="$(mktemp "${TMPDIR:-/tmp}/board-azdo-remove-tag.XXXXXX")" \
    || { echo "  ERROR: remove_tag: cannot allocate temp file" >&2; return 2; }
  trap 'rm -f "${rf:-}"' EXIT

  local rc=0
  http_get "$item_url" "$rf" "read work item $work_item_id for remove_tag" || rc=$?
  [ "$rc" -eq 0 ] || return "$rc"

  # Exactly one work item with an integer revision and a string (or absent)
  # System.Tags, or nothing is written. The patch is built here, from the same
  # parse, so the revision tested is the one the tag list was read at.
  # System.History is an HTML field and the tag is caller (and board) text, so
  # it goes in HTML-escaped; RUNNER_ID is the operator's own, as in every other
  # History entry this adapter writes.
  local plan
  if ! plan="$(jq -s -c --arg t "$tag" --arg h "${RUNNER_ID}" '
      if length == 1 and (.[0] | type == "object")
         and (.[0].rev | type == "number" and . == floor and . >= 1)
         and ((.[0].fields["System.Tags"] // "") | type == "string")
      then .[0]
      else error("not a work item with a revision and a tag list") end
      | .rev as $rev
      | ((.fields["System.Tags"] // "") | split(";") | map(gsub("^\\s+|\\s+$"; "")) | map(select(. != ""))) as $tags
      | ($t | ascii_downcase) as $lt
      | { present: any($tags[]; ascii_downcase == $lt),
          rev: $rev,
          patch: [ {op: "test", path: "/rev", value: $rev},
                   {op: "replace", path: "/fields/System.Tags",
                    value: ($tags | map(select(ascii_downcase != $lt)) | join("; "))},
                   {op: "add", path: "/fields/System.History",
                    value: ("Tag '"'"'" + ($t | @html) + "'"'"' removed by " + $h)} ] }' "$rf" 2>/dev/null)"; then
    echo "  ERROR: remove_tag $work_item_id — the board's answer is not a work item with a revision and a tag list; refusing to write" >&2
    return 2
  fi
  if [ "$(printf '%s' "$plan" | jq -r '.present')" != "true" ]; then
    echo "  INFO: remove_tag $work_item_id — tag $(_azdo_quoted "$tag") is not on the item; nothing to remove" >&2
    return 1
  fi

  rc=0
  http_patch "$item_url" "$(printf '%s' "$plan" | jq -c '.patch')" "remove tag from work item $work_item_id" || rc=$?
  if [ "$rc" -eq 2 ]; then
    _azdo_write_not_done "remove_tag $work_item_id" "$(printf '%s' "$plan" | jq -r '.rev')"
  fi
  return "$rc"
)

# _azdo_write_not_done <what> <rev> — the diagnostic for a guarded PATCH that
# exited 2. Exit 2 covers a refused `test /rev` (nothing was written) but also
# a transport failure, a 5xx or an auth error, after which whether the write
# landed is not known — so this says which case is which, and never that
# nothing was written.
_azdo_write_not_done() {
  echo "  ERROR: $1 — the write did not report success (see the error above). If it was refused because the item changed after it was read (rev $2), nothing was overwritten; after a transport or server error its outcome is unknown. Read the item again before retrying." >&2
}

# _adapter_unlink_items <from_id> <to_id> <Parent|Related|Predecessor|Successor>
# — remove the one link that link_items <from_id> <to_id> <type> makes (AB#989):
# the relation on from_id whose rel is that type and whose target is to_id. Azure
# DevOps keeps the reverse end itself, so removing it here removes both ends, and
# Successor(b,a) finds a link made as Predecessor(a,b). One PATCH,
# opening with `test /rev`, so a concurrent edit fails the write rather than
# shift the relation index under it.
# Exit: 0 removed, 1 skip (no such link, or from_id not found), 2 error
# (FAILED, legacy-exit2 — a stale revision included).
# A subshell body for the same reason as _adapter_remove_tag.
_adapter_unlink_items() (
  _require_numeric_id "${1-}" "unlink_items (from_id)" || return 2
  _require_numeric_id "${2-}" "unlink_items (to_id)" || return 2
  if [ $# -lt 3 ]; then
    echo "  ERROR: unlink_items requires <from_id> <to_id> <link_type>" >&2
    return 2
  fi
  # Ids without leading zeros: to_id is matched against the end of a relation
  # URL, where "09" would never match ".../9".
  local from_id to_id link_type rel_type
  from_id="$(_azdo_canon_id "$1")"
  to_id="$(_azdo_canon_id "$2")"
  link_type="$(_azdo_link_type "$3")" || link_type=""
  case "$link_type" in
    parent)  link_type=Parent;  rel_type="System.LinkTypes.Hierarchy-Forward" ;;
    related) link_type=Related; rel_type="System.LinkTypes.Related" ;;
    predecessor) link_type=Predecessor; rel_type="System.LinkTypes.Dependency-Forward" ;;
    successor)   link_type=Successor;   rel_type="System.LinkTypes.Dependency-Reverse" ;;
    *)
      echo "  ERROR: unlink_items — unknown link type $(_azdo_quoted "$(_azdo_shown "$3")") (Parent|Related|Predecessor|Successor)" >&2
      return 2 ;;
  esac
  _check_config || return 2

  if [ "$_AZDO_AUTH_HEADER" = "DRY-RUN" ]; then
    echo "  [DRY-RUN] Would unlink work items:"
    echo "    From: $from_id"
    echo "    To: $to_id"
    echo "    Type: $link_type ($rel_type)"
    return 0
  fi

  local azdo_base_url="https://dev.azure.com/${AZDO_ORG}/${AZDO_PROJECT}/_apis"
  local rf
  rf="$(mktemp "${TMPDIR:-/tmp}/board-azdo-unlink.XXXXXX")" \
    || { echo "  ERROR: unlink_items: cannot allocate temp file" >&2; return 2; }
  trap 'rm -f "${rf:-}"' EXIT

  local rc=0
  http_get "${azdo_base_url}/wit/workitems/${from_id}?api-version=${AZDO_API_VERSION}&\$expand=relations" \
    "$rf" "read work item $from_id for unlink_items" || rc=$?
  [ "$rc" -eq 0 ] || return "$rc"

  # Exactly one work item with an integer revision and a relation array (or
  # none), or nothing is written. The target is matched as link_items matches
  # it: trailing /_apis/wit/workitems/<id>, ignoring case. Every matching index
  # is removed, highest first, so an earlier removal cannot shift a later one.
  # The History text (an HTML field) carries only the two canonical ids, the
  # canonical type name and RUNNER_ID — no caller spelling.
  local plan
  if ! plan="$(jq -s -c --arg rel "$rel_type" --arg id "$to_id" \
      --arg h "Link ${from_id} -> ${to_id} (${link_type}) removed by ${RUNNER_ID}" '
      if length == 1 and (.[0] | type == "object")
         and (.[0].rev | type == "number" and . == floor and . >= 1)
         and ((.[0].relations // []) | type == "array")
      then .[0]
      else error("not a work item with a revision and a relation array") end
      | .rev as $rev
      | [ (.relations // []) | to_entries[]
          | select(.value.rel == $rel
                   and ((.value.url // "") | type == "string")
                   and ((.value.url // "") | ascii_downcase | endswith("/_apis/wit/workitems/" + $id)))
          | .key ] as $idx
      | { present: ($idx | length > 0),
          rev: $rev,
          patch: ( [ {op: "test", path: "/rev", value: $rev} ]
                   + ($idx | sort | reverse | map({op: "remove", path: "/relations/\(.)"}))
                   + [ {op: "add", path: "/fields/System.History", value: $h} ] ) }' "$rf" 2>/dev/null)"; then
    echo "  ERROR: unlink_items $from_id -> $to_id — the board's answer is not a work item with a revision and a relation array; refusing to write" >&2
    return 2
  fi
  if [ "$(printf '%s' "$plan" | jq -r '.present')" != "true" ]; then
    echo "  INFO: unlink_items — no $link_type link $from_id -> $to_id; nothing to remove" >&2
    return 1
  fi

  rc=0
  http_patch "${azdo_base_url}/wit/workitems/${from_id}?api-version=${AZDO_API_VERSION}" \
    "$(printf '%s' "$plan" | jq -c '.patch')" "unlink work items $from_id -> $to_id" || rc=$?
  if [ "$rc" -eq 2 ]; then
    _azdo_write_not_done "unlink_items $from_id -> $to_id" "$(printf '%s' "$plan" | jq -r '.rev')"
  fi
  return "$rc"
)

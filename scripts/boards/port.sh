#!/usr/bin/env bash
# port.sh — Platform-neutral board-port dispatcher.
#
# Selects the active board adapter via BOARD_PLATFORM (default: azuredevops)
# and delegates all operations to it. This file contains NO vendor-specific
# logic; all platform details live in the adapters.
#
# Usage: source this file, then call the port functions.
#   source scripts/boards/port.sh
#   create_item Story "My story title" --field State=New
#
# See docs/board-port.md for the full interface contract.

# Must run under bash — BASH_SOURCE plus the bashisms throughout this file and
# the adapters (associative arrays, [[ ]], etc.) are undefined in zsh/dash and
# previously failed with a confusing bash-internals error (e.g. "BASH_SOURCE:
# parameter not set") instead of an actionable message.
if [ -z "${BASH_VERSION:-}" ]; then
  echo "port.sh requires bash (run with bash or from a bash shell)" >&2
  exit 64  # EX_USAGE
fi

set -euo pipefail

# Locate repo root relative to this script
BOARD_PORT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# Load per-project board configuration (fail closed if missing).
#
# Every load failure — no board.env, a missing required variable, or a file
# refused as invalid data (load-config.sh returns 1 or 65) — exits 65
# (EX_DATAERR). Exit 1 is DECLINED in the port's outcome vocabulary ("the
# caller may proceed"): a drain reads it as skip / already claimed, and a
# configuration failure is never that.
# shellcheck source=/dev/null
if ! source "${BOARD_PORT_DIR}/load-config.sh"; then
  # load-config.sh already printed the reason
  exit 65
fi

# Platform selection (from config, default: azuredevops)
BOARD_PLATFORM="${BOARD_PLATFORM:-azuredevops}"

# _board_port_adapters — the shipped adapters: regular files (not symlinks)
# directly in BOARD_PORT_DIR whose `# @port-adapter: <name>` marker names the
# file. The marker is what identifies an adapter (docs/board-port.md § Adapter
# declarations), so port.sh, load-config.sh and contract.sh are never
# selectable however BOARD_PLATFORM is spelled.
_board_port_adapters() {
  local f n
  for f in "$BOARD_PORT_DIR"/*.sh; do
    [ -f "$f" ] && [ ! -L "$f" ] || continue
    n="$(basename "$f" .sh)"
    case "$n" in
      [!abcdefghijklmnopqrstuvwxyz0123456789]*|*[!abcdefghijklmnopqrstuvwxyz0123456789_-]*) continue ;;
    esac
    if grep -qE "^# @port-adapter:[[:space:]]*${n}[[:space:]]*$" "$f"; then
      printf '%s ' "$n"
    fi
  done
  return 0
}

# BOARD_PLATFORM is interpolated into a path that is then SOURCED, and it may
# come from the environment as well as from board.env — so it is checked here,
# whatever its origin, before the path is built (the forge port does the same
# for FORGE_PLATFORM). A case glob over an explicit character set, not a
# line-oriented tool: a value carrying a newline must not pass on one line and
# be used on another.
case "$BOARD_PLATFORM" in
  [!abcdefghijklmnopqrstuvwxyz0123456789]*|*[!abcdefghijklmnopqrstuvwxyz0123456789_-]*)
    echo "ERROR: BOARD_PLATFORM is not a valid platform name" >&2
    printf "       received: %q\n" "$BOARD_PLATFORM" >&2
    echo "       Set BOARD_PLATFORM to one of: $(_board_port_adapters)" >&2
    exit 65 ;;
esac
_board_port_known=0
for _board_port_p in $(_board_port_adapters); do
  if [ "$_board_port_p" = "$BOARD_PLATFORM" ]; then _board_port_known=1; fi
done
unset _board_port_p

# Source the selected adapter
_adapter_path="${BOARD_PORT_DIR}/${BOARD_PLATFORM}.sh"
if [ "$_board_port_known" -ne 1 ]; then
  echo "Error: Board adapter not found: $_adapter_path" >&2
  echo "Set BOARD_PLATFORM to one of: $(_board_port_adapters)" >&2
  exit 65
fi
unset _board_port_known

# shellcheck source=/dev/null
source "$_adapter_path"

# -----------------------------------------------------------------------------
# Port interface — delegates to adapter functions
# -----------------------------------------------------------------------------

# create_item — create a new work item
# Usage: create_item <type> <title> [--field k=v ...] [--parent <id>] [--description-html <s>]
# Returns: work item ID on stdout
# Exit: 0 success, 1 skip, 2 error
create_item() {
  if ! declare -F _adapter_create_item >/dev/null; then
    echo "Error: Adapter $BOARD_PLATFORM does not implement _adapter_create_item" >&2
    return 2
  fi
  _adapter_create_item "$@"
}

# update_item — update fields/state on an existing work item
# Usage: update_item <id> [--state <s>] [--field k=v ...]
# Exit: 0 success, 1 skip (404), 2 error
update_item() {
  if ! declare -F _adapter_update_item >/dev/null; then
    echo "Error: Adapter $BOARD_PLATFORM does not implement _adapter_update_item" >&2
    return 2
  fi
  _adapter_update_item "$@"
}

# link_items — create a relationship between two work items
# Usage: link_items <from_id> <to_id> <link_type>
# link_type says what from is to to: Parent, Child, Related, Satisfies,
# Predecessor (from lands first) or Successor (docs/board-port.md § link_items)
# Exit: 0 success, 1 skip (404), 2 error
link_items() {
  if ! declare -F _adapter_link_items >/dev/null; then
    echo "Error: Adapter $BOARD_PLATFORM does not implement _adapter_link_items" >&2
    return 2
  fi
  _adapter_link_items "$@"
}

# query_ready — query for Stories ready to be claimed
# Usage: query_ready [filter ...]
# Returns: newline-separated work item IDs on stdout
# Exit: 0 success, 1 skip, 2 error
query_ready() {
  if ! declare -F _adapter_query_ready >/dev/null; then
    echo "Error: Adapter $BOARD_PLATFORM does not implement _adapter_query_ready" >&2
    return 2
  fi
  _adapter_query_ready "$@"
}

# claim_item — atomically claim a work item for processing
# Usage: claim_item <id> <owner>
# Exit: 0 success (claimed), 1 already-claimed, 2 error
claim_item() {
  if ! declare -F _adapter_claim_item >/dev/null; then
    echo "Error: Adapter $BOARD_PLATFORM does not implement _adapter_claim_item" >&2
    return 2
  fi
  _adapter_claim_item "$@"
}

# query_stale_claims — find Stories with stale claims (stuck in InDevelopment)
# Usage: query_stale_claims [minutes]
# Returns: newline-separated work item IDs on stdout
# Exit: 0 success (empty list is valid), 1 skip, 2 error
query_stale_claims() {
  if ! declare -F _adapter_query_stale_claims >/dev/null; then
    echo "Error: Adapter $BOARD_PLATFORM does not implement _adapter_query_stale_claims" >&2
    return 2
  fi
  _adapter_query_stale_claims "$@"
}

# -----------------------------------------------------------------------------
# Read-only query functions (REQ-352, REQ-353)
# -----------------------------------------------------------------------------

# query — execute a WIQL query (read-only)
# Usage: query <wiql>
# Returns: JSON response on stdout (caller parses)
# Exit: 0 success, 1 skip, 2 error
query() {
  if ! declare -F _adapter_query >/dev/null; then
    echo "Error: Adapter $BOARD_PLATFORM does not implement _adapter_query" >&2
    return 2
  fi
  _adapter_query "$@"
}

# get_item — get a single work item with fields (read-only)
# Usage: get_item <id>
# Returns: JSON response on stdout
# Exit: 0 success, 1 skip (404), 2 error
get_item() {
  if ! declare -F _adapter_get_item >/dev/null; then
    echo "Error: Adapter $BOARD_PLATFORM does not implement _adapter_get_item" >&2
    return 2
  fi
  _adapter_get_item "$@"
}

# get_relations — get relations for a work item (read-only)
# Usage: get_relations <id>
# Returns: JSON array of relations on stdout
# Exit: 0 success, 1 skip (404), 2 error
get_relations() {
  if ! declare -F _adapter_get_relations >/dev/null; then
    echo "Error: Adapter $BOARD_PLATFORM does not implement _adapter_get_relations" >&2
    return 2
  fi
  _adapter_get_relations "$@"
}

# list_items — enumerate existing items of a type for plan-matching (read-only)
# Usage: list_items <wit> [state]
# Returns: JSON array of {id, title, state} on stdout
# Exit: 0 success (empty array is valid), 1 skip, 2 error
list_items() {
  if ! declare -F _adapter_list_items >/dev/null; then
    echo "Error: Adapter $BOARD_PLATFORM does not implement _adapter_list_items" >&2
    return 2
  fi
  _adapter_list_items "$@"
}

# delete_item — retire an item the plan dropped (guarded; caller confirms first)
# Usage: delete_item <id> [--destroy]
#   default   — reversible retire (AzDO recycle bin; GitHub close + archive)
#   --destroy — permanent, irreversible
# Exit: 0 success, 1 skip (404), 2 error
delete_item() {
  if ! declare -F _adapter_delete_item >/dev/null; then
    echo "Error: Adapter $BOARD_PLATFORM does not implement _adapter_delete_item" >&2
    return 2
  fi
  _adapter_delete_item "$@"
}

# add_comment — add a discussion comment to a work item
# Usage: add_comment <id> <text>
# An adapter that cannot express comments on its platform returns 2 (not
# implemented) rather than faking success — the port never silently drops a
# write it cannot perform.
# Exit: 0 success, 1 skip (404), 2 error (or not-implemented)
add_comment() {
  if ! declare -F _adapter_add_comment >/dev/null; then
    echo "Error: Adapter $BOARD_PLATFORM does not implement _adapter_add_comment" >&2
    return 2
  fi
  _adapter_add_comment "$@"
}

# get_comments — read a work item's discussion comments (read-only).
# Usage: get_comments <id>  ->  a JSON array of {text, author, date} on stdout, each
# comment's text SANITIZED (comments are untrusted board content — AB#531). The mirror
# of add_comment: the drain's review-copy check and /retro read the `Independent review
# (round N)` comments back through this — untrusted copies of the drain's local review
# record, never its source. An adapter that cannot express comments
# returns 2 (not implemented) — never a lying empty success.
# Exit: 0 success, 1 skip (404), 2 error (or not-implemented)
get_comments() {
  if ! declare -F _adapter_get_comments >/dev/null; then
    echo "Error: Adapter $BOARD_PLATFORM does not implement _adapter_get_comments" >&2
    return 2
  fi
  _adapter_get_comments "$@"
}

# remove_tag — remove one tag from a work item (AB#989)
# Usage: remove_tag <id> <tag>
# The tag is matched ignoring ASCII case; every other tag is left as it was.
# Exit: 0 removed, 1 skip (tag not on the item, or item not found), 2 error
# (or not-implemented)
remove_tag() {
  if ! declare -F _adapter_remove_tag >/dev/null; then
    echo "Error: Adapter $BOARD_PLATFORM does not implement _adapter_remove_tag" >&2
    return 2
  fi
  _adapter_remove_tag "$@"
}

# unlink_items — remove one relationship between two work items (AB#989)
# Usage: unlink_items <from_id> <to_id> <Parent|Related|Predecessor|Successor>
# The mirror of link_items: the same (from, to, type) names the same link.
# Exit: 0 removed, 1 skip (no such link, or either end not found), 2 error
# (or not supported on this platform, e.g. Related on GitHub)
unlink_items() {
  if ! declare -F _adapter_unlink_items >/dev/null; then
    echo "Error: Adapter $BOARD_PLATFORM does not implement _adapter_unlink_items" >&2
    return 2
  fi
  _adapter_unlink_items "$@"
}

# -----------------------------------------------------------------------------
# CLI dispatch — active ONLY when the file is executed, not when sourced.
# The documented path is `source port.sh` then call a function. But executing
# `port.sh <cmd> [args]` used to silently source-and-exit (arg ignored, exit 0,
# no dispatch), which read as "empty result" rather than "wrong invocation" and
# caused a false-positive in board-setup verification. Dispatch or fail loudly —
# never a silent no-op.
_PORT_PUBLIC_FNS="create_item update_item link_items query_ready claim_item query_stale_claims query get_item get_relations list_items delete_item add_comment get_comments remove_tag unlink_items"
if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  _cmd="${1:-}"; shift || true
  if [ -n "$_cmd" ] && case " $_PORT_PUBLIC_FNS " in *" $_cmd "*) true ;; *) false ;; esac; then
    "$_cmd" "$@"
  else
    echo "usage: port.sh <command> [args...]" >&2
    echo "commands: $_PORT_PUBLIC_FNS" >&2
    echo "(or 'source port.sh' and call the function directly)" >&2
    exit 64  # EX_USAGE
  fi
fi

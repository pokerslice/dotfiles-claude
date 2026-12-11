#!/usr/bin/env bash
# check-board-readiness.sh — does this project's board actually provide what the
# workflow needs?
#
# REQ-510: "a project configured for board mode whose board lacks an element the
# declaration requires is told so, and the report identifies what the board is
# missing." Without this, that question is answered by starting a drain and
# watching it fail mid-flight.
#
# Two layers, both reported:
#
#   mapping — the platform's process profile is validated against the neutral
#             declaration (board-structure.schema.json). Catches a mapping that
#             omits a required element or names an unknown one, before the board
#             is touched at all.
#   board   — the board itself is probed THROUGH THE PORT, never with
#             platform-specific calls: list_items for every declared item type,
#             query_ready for the ready state and the readiness marker.
#
# Probe coverage is bounded by the port's operation set, and the report says so:
# no port operation enumerates a board's states or fields, so the remaining
# states and every field are covered by the mapping layer and by the platform's
# setup definition (docs/board-setup/<platform>.md). Enumerating them on the
# board would be a thirteenth operation and a new major contract version.
#
# Usage: check-board-readiness.sh [--config <board.env>] [--profile <profile.json>]
# Exit: 0 ready · 1 not ready (report names what is missing) · 2 environment error
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# Every jq here runs without the user's ~/.jq (AB#1054): see home/hooks/jq-neutral.sh.
# shellcheck source=/dev/null
[ ! -f "$(dirname -- "${BASH_SOURCE[0]}")/../../home/hooks/jq-neutral.sh" ] \
  || . "$(dirname -- "${BASH_SOURCE[0]}")/../../home/hooks/jq-neutral.sh"

while [ $# -gt 0 ]; do
  case "$1" in
    --config) export BOARD_CONFIG="${2:-}"; shift 2 ;;
    --profile) export BOARD_PROFILE="${2:-}"; shift 2 ;;
    -h|--help) sed -n '2,27p' "${BASH_SOURCE[0]}"; exit 0 ;;
    *) echo "usage: check-board-readiness.sh [--config <board.env>] [--profile <profile.json>]" >&2; exit 2 ;;
  esac
done

{ type -P jq >/dev/null 2>&1 && jq -n true >/dev/null 2>&1; } || { echo "ERROR: jq is required" >&2; exit 2; }

# The port loads config and the process profile, and exposes the operations this
# check probes with. Sourcing it is the only supported way in: a readiness check
# that reached the platform directly would be the very thing the port exists to
# prevent.
# shellcheck source=/dev/null
if ! source "${SCRIPT_DIR}/port.sh"; then
  echo "ERROR: could not load the board port (is board.env present?)" >&2
  exit 2
fi
# port.sh sets -e. This script's whole job is to run probes that are EXPECTED to
# fail and to report which ones did, so inheriting errexit would abort at the
# first missing element and report only that one. Every probe below checks its
# own status explicitly.
set +e

platform="${BOARD_PLATFORM:-azuredevops}"
profile="${BOARD_PROFILE_FILE:-}"
if [ -z "$profile" ]; then
  # load-process.sh keeps the path it resolved in BOARD_PROCESS_PROFILE_FILE
  # (set in this shell, not exported) since AB#738; this check still repeats
  # its resolution order here rather than guessing.
  if [ -n "${BOARD_PROFILE:-}" ]; then
    profile="$BOARD_PROFILE"
  elif root="$(git rev-parse --show-toplevel 2>/dev/null)" && [ -n "$root" ] && [ -f "$root/board-process.json" ]; then
    profile="$root/board-process.json"
  elif [ "$platform" = "github" ] && [ -f "${SCRIPT_DIR}/github-process.json" ]; then
    profile="${SCRIPT_DIR}/github-process.json"
  else
    profile="${SCRIPT_DIR}/default-process.json"
  fi
fi

missing=()
fail=0

echo "Board readiness — platform: $platform"
echo "  profile: $profile"
echo ""
echo "  mapping (against the neutral declaration)"
if mapping_out="$(bash "${SCRIPT_DIR}/validate-board-structure.sh" "$profile" 2>&1)"; then
  printf '%s\n' "$mapping_out" | sed 's/^/    /'
else
  printf '%s\n' "$mapping_out" | sed 's/^/    /'
  missing+=("the process profile does not satisfy the board-structure declaration")
  fail=1
fi

echo ""
echo "  board (probed through the port)"

# Item types: list_items is the read-only, platform-neutral enumeration. A type
# the board does not host cannot be listed.
for spec in \
  "story:${WIT_STORY:-}" \
  "requirement:${WIT_REQUIREMENT:-}" \
  "requirementDelivery:${WIT_RD:-}" \
  "epic:${WIT_EPIC:-}" \
  "feature:${WIT_FEATURE:-}"
do
  role="${spec%%:*}"
  name="${spec#*:}"
  if [ -z "$name" ] || [ "$name" = "null" ]; then
    echo "    MISSING: item type for role '$role' is not mapped"
    missing+=("item type for role '$role'")
    fail=1
    continue
  fi
  out="$(list_items "$name" 2>&1)"; rc=$?
  case "$rc" in
    0) echo "    ok:      item type '$name' ($role)" ;;
    2) echo "    note:    list_items is UNSUPPORTED on $platform — item types not probed"
       break ;;
    *) echo "    MISSING: item type '$name' ($role) — list_items exited $rc"
       printf '%s\n' "$out" | sed 's/^/             /'
       missing+=("item type '$name' (role $role)")
       fail=1 ;;
  esac
done

# Ready state + readiness marker: query_ready is the one operation that depends
# on both, so it is the probe for both.
out="$(query_ready 2>&1)"; rc=$?
case "$rc" in
  0) echo "    ok:      ready state '${STATE_STORY_READY:-?}' and readiness marker '${READY_TAG:-?}'" ;;
  2) echo "    note:    query_ready is UNSUPPORTED on $platform — readiness not probed" ;;
  *) echo "    MISSING: the board cannot express readiness — query_ready exited $rc"
     printf '%s\n' "$out" | sed 's/^/             /'
     missing+=("ready state '${STATE_STORY_READY:-?}' or readiness marker '${READY_TAG:-?}'")
     fail=1 ;;
esac

# The setup definition is found by the platform it declares, not by its
# filename (azure-devops.md defines the `azuredevops` platform).
# shellcheck source=/dev/null
source "${SCRIPT_DIR}/contract.sh"
setup_doc="$(board_setup_definition "$platform" 2>/dev/null)" || setup_doc=""
if [ -n "$setup_doc" ]; then
  setup_doc="${setup_doc#"${SCRIPT_DIR}/../../"}"
else
  setup_doc="docs/board-setup/ (this platform has no setup definition yet)"
fi
echo "    note:    the port has no operation that enumerates a board's states or"
echo "             fields, so the remaining states and all fields are covered by the"
echo "             mapping layer above and by ${setup_doc}."

echo ""
if [ "$fail" -eq 0 ]; then
  echo "READY: the board provides everything the workflow declares it needs."
  exit 0
fi

echo "NOT READY: the board is missing ${#missing[@]} required element(s):"
for m in "${missing[@]}"; do
  echo "  - $m"
done
echo ""
echo "Provision them by following ${setup_doc}, then re-run this check."
exit 1

#!/usr/bin/env bash
# load-config.sh — Load per-project board configuration and fail closed when missing.
#
# Sources a board.env file containing:
#   BOARD_PLATFORM=azuredevops
#   AZDO_ORG=...
#   AZDO_PROJECT=...
#   AZDO_COMPONENT=...
#   AZDO_COMPONENT_ID=...
#
# Resolution order:
#   1. $BOARD_CONFIG if set (explicit path)
#   2. board.env at git repo root (git rev-parse --show-toplevel)
#   3. ./board.env in current directory
#
# FAIL CLOSED: If the config file is missing or required variables are unset,
# prints a clear error and returns non-zero. No fallback to any hardcoded defaults.
#
# Usage: source this file before calling board adapters or port functions.
set -euo pipefail

# Resolve config file location
_board_config_file="${BOARD_CONFIG:-}"

if [ -z "$_board_config_file" ]; then
  # Try to find git repo root
  if git rev-parse --show-toplevel >/dev/null 2>&1; then
    _git_root="$(git rev-parse --show-toplevel)"
    _board_config_file="${_git_root}/board.env"
  else
    # Not in a git repo, try ./board.env
    _board_config_file="./board.env"
  fi
fi

# Check if config file exists
if [ ! -f "$_board_config_file" ]; then
  echo "ERROR: Board configuration file not found: $_board_config_file" >&2
  echo "" >&2
  echo "Board operations require a board.env file at your project root containing:" >&2
  echo "  BOARD_PLATFORM=azuredevops" >&2
  echo "  AZDO_ORG=your-org" >&2
  echo "  AZDO_PROJECT=your-project" >&2
  echo "  AZDO_COMPONENT=your-component" >&2
  echo "  AZDO_COMPONENT_ID=123" >&2
  echo "" >&2
  echo "See templates/board.env.example for a template." >&2
  echo "Set BOARD_CONFIG=/path/to/board.env to use a non-default location." >&2
  return 1
fi

# Source the config file — but environment variables take precedence over the file
# (12-factor: an explicitly-set env var wins; the file fills in the rest). Capture
# any pre-set values first, source, then restore the pre-set ones. The var list
# spans every platform's config keys; only the active platform's are validated below.
_cfg_vars="BOARD_PLATFORM \
  AZDO_ORG AZDO_PROJECT AZDO_COMPONENT AZDO_COMPONENT_ID \
  GITHUB_OWNER GITHUB_REPO GITHUB_PROJECT_NUMBER GITHUB_PROJECT_ID \
  GH_FIELD_STATE_ID GH_FIELD_PRIORITY_ID GH_FIELD_SATISFIES_ID GH_FIELD_VERIFICATION_ID"
for _v in $_cfg_vars; do
  eval "_pre_${_v}=\${${_v}:-}"
done
# shellcheck source=/dev/null
source "$_board_config_file"
for _v in $_cfg_vars; do
  eval "_p=\${_pre_${_v}}"
  [ -n "${_p}" ] && eval "${_v}=\${_pre_${_v}}"
  unset "_pre_${_v}"
done
unset _v _p _cfg_vars

# Validate required variables for the selected platform. Adding a platform means
# adding a case here; the AzDO branch is unchanged from the original behaviour.
_missing_vars=()
[ -z "${BOARD_PLATFORM:-}" ] && _missing_vars+=("BOARD_PLATFORM")

case "${BOARD_PLATFORM:-azuredevops}" in
  azuredevops)
    [ -z "${AZDO_ORG:-}" ] && _missing_vars+=("AZDO_ORG")
    [ -z "${AZDO_PROJECT:-}" ] && _missing_vars+=("AZDO_PROJECT")
    [ -z "${AZDO_COMPONENT:-}" ] && _missing_vars+=("AZDO_COMPONENT")
    [ -z "${AZDO_COMPONENT_ID:-}" ] && _missing_vars+=("AZDO_COMPONENT_ID")
    ;;
  github)
    [ -z "${GITHUB_OWNER:-}" ] && _missing_vars+=("GITHUB_OWNER")
    [ -z "${GITHUB_REPO:-}" ] && _missing_vars+=("GITHUB_REPO")
    [ -z "${GITHUB_PROJECT_ID:-}" ] && _missing_vars+=("GITHUB_PROJECT_ID")
    ;;
  *)
    # Unknown platform: nothing platform-specific to validate here. If no matching
    # scripts/boards/<platform>.sh exists, port.sh fails later with "adapter not
    # found" — which is the contract REQ-323 pins for an unrecognised platform.
    : ;;
esac

if [ ${#_missing_vars[@]} -gt 0 ]; then
  echo "ERROR: Board configuration is incomplete: $_board_config_file" >&2
  echo "" >&2
  echo "Missing required variables:" >&2
  for var in "${_missing_vars[@]}"; do
    echo "  - $var" >&2
  done
  echo "" >&2
  echo "See templates/board.env.example for required configuration." >&2
  return 1
fi

# Config loaded successfully
unset _board_config_file _git_root _missing_vars

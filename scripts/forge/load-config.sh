#!/usr/bin/env bash
# load-config.sh — Load per-project forge configuration and fail closed when missing.
#
# Sources a forge.env file containing coordinates ONLY — never credentials
# (REQ-524: configuration carries coordinates, authority comes from ambient
# identity at runtime). See docs/forge-port.md § Configuration.
#
#   FORGE_PLATFORM=github
#   FORGE_GITHUB_OWNER=...
#   FORGE_GITHUB_REPO=...
#
# Resolution order:
#   1. $FORGE_CONFIG if set (explicit path)
#   2. forge.env at git repo root (git rev-parse --show-toplevel)
#   3. ./forge.env in the current directory
#
# FAIL CLOSED: a missing file or a missing required variable prints a clear
# error and returns non-zero. There is no fallback to a hardcoded default —
# guessing an organisation or repository is how a harness proposes a change to
# the wrong place.
#
# The variables are FORGE_-prefixed rather than sharing the board port's
# GITHUB_OWNER / AZDO_ORG: a project's board and its code host are frequently
# different platforms (this repo's board is Azure DevOps, its code is GitHub),
# so board.env and forge.env must not collide in a shell that loads both.
#
# Usage: source this file before calling forge adapters or port functions.
set -euo pipefail

# Resolve config file location
_forge_config_file="${FORGE_CONFIG:-}"

if [ -z "$_forge_config_file" ]; then
  if git rev-parse --show-toplevel >/dev/null 2>&1; then
    _forge_git_root="$(git rev-parse --show-toplevel)"
    _forge_config_file="${_forge_git_root}/forge.env"
  else
    _forge_config_file="./forge.env"
  fi
fi

if [ ! -f "$_forge_config_file" ]; then
  echo "ERROR: Forge configuration file not found: $_forge_config_file" >&2
  echo "" >&2
  echo "Forge operations require a forge.env file at your project root containing:" >&2
  echo "  FORGE_PLATFORM=github" >&2
  echo "  FORGE_GITHUB_OWNER=your-org" >&2
  echo "  FORGE_GITHUB_REPO=your-repo" >&2
  echo "" >&2
  echo "See templates/forge.env.example for a template." >&2
  echo "Set FORGE_CONFIG=/path/to/forge.env to use a non-default location." >&2
  echo "This file holds coordinates only — never a token, key or password." >&2
  return 65
fi

# Environment variables take precedence over the file (12-factor: an explicitly
# set env var wins; the file fills in the rest). Capture pre-set values, source,
# then restore. The list spans every platform's keys; only the active
# platform's are validated below.
_forge_cfg_vars="FORGE_PLATFORM FORGE_REMOTE \
  FORGE_GITHUB_OWNER FORGE_GITHUB_REPO \
  FORGE_AZDO_ORG FORGE_AZDO_PROJECT FORGE_AZDO_REPO \
  FORGE_MOCK_STATE"
for _fv in $_forge_cfg_vars; do
  eval "_forge_pre_${_fv}=\${${_fv}:-}"
done
# shellcheck source=/dev/null
source "$_forge_config_file"
for _fv in $_forge_cfg_vars; do
  eval "_forge_p=\${_forge_pre_${_fv}}"
  [ -n "${_forge_p}" ] && eval "${_fv}=\${_forge_pre_${_fv}}"
  unset "_forge_pre_${_fv}"
done
unset _fv _forge_p _forge_cfg_vars

# A credential in forge.env is a contract violation, not a convenience. Catch it
# at load time: the file is committed config, and a credential that can live
# there will eventually be committed there (REQ-524 governance, incident 3).
for _fv in FORGE_TOKEN FORGE_PAT GH_TOKEN GITHUB_TOKEN AZURE_DEVOPS_EXT_PAT; do
  if grep -qE "^[[:space:]]*(export[[:space:]]+)?${_fv}=" "$_forge_config_file" 2>/dev/null; then
    echo "ERROR: $_forge_config_file assigns '$_fv' — forge configuration must never carry a credential." >&2
    echo "       Authority is resolved at runtime from ambient identity; see docs/forge-port.md § Authorization." >&2
    unset _fv
    return 65
  fi
done
unset _fv

_forge_missing_vars=()
[ -z "${FORGE_PLATFORM:-}" ] && _forge_missing_vars+=("FORGE_PLATFORM")

case "${FORGE_PLATFORM:-}" in
  github)
    [ -z "${FORGE_GITHUB_OWNER:-}" ] && _forge_missing_vars+=("FORGE_GITHUB_OWNER")
    [ -z "${FORGE_GITHUB_REPO:-}" ] && _forge_missing_vars+=("FORGE_GITHUB_REPO")
    ;;
  azuredevops)
    [ -z "${FORGE_AZDO_ORG:-}" ] && _forge_missing_vars+=("FORGE_AZDO_ORG")
    [ -z "${FORGE_AZDO_PROJECT:-}" ] && _forge_missing_vars+=("FORGE_AZDO_PROJECT")
    [ -z "${FORGE_AZDO_REPO:-}" ] && _forge_missing_vars+=("FORGE_AZDO_REPO")
    ;;
  mock)
    # The reference adapter is offline and file-backed: no coordinates needed.
    : ;;
  *)
    # Unknown platform: nothing platform-specific to validate here. port.sh
    # fails closed with "adapter not found" and lists the available platforms,
    # which is the contract's outcome for an unrecognised code host.
    : ;;
esac

if [ ${#_forge_missing_vars[@]} -gt 0 ]; then
  echo "ERROR: Forge configuration is incomplete: $_forge_config_file" >&2
  echo "" >&2
  echo "Missing required variables for FORGE_PLATFORM=${FORGE_PLATFORM:-<unset>}:" >&2
  for _fv in "${_forge_missing_vars[@]}"; do
    echo "  - $_fv" >&2
  done
  echo "" >&2
  echo "See templates/forge.env.example for required configuration." >&2
  unset _fv
  return 65
fi

unset _forge_config_file _forge_git_root _forge_missing_vars

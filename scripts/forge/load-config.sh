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

# forge.env is PARSED, never sourced.
#
# Sourcing made this file executable code, and put every check downstream of
# execution: a `$(curl …)` in a value, or a credential assignment that the
# later grep was meant to catch, had already run by the time anything looked at
# it. The loader now reads the file as data, accepts ONLY the keys below, and
# performs no expansion or substitution on their values. An unrecognised key —
# a credential name included — stops the load before anything is set.
#
# Consequence worth stating plainly: forge.env is data, not code. It remains a
# security-relevant file (it names the repository changes are proposed to and
# landed on), but a malicious one can no longer execute anything.
_FORGE_ALLOWED_KEYS="FORGE_PLATFORM FORGE_REMOTE \
  FORGE_GITHUB_OWNER FORGE_GITHUB_REPO \
  FORGE_AZDO_ORG FORGE_AZDO_PROJECT FORGE_AZDO_REPO \
  FORGE_MOCK_STATE"

# Reported specifically rather than as a generic unknown key: a credential in
# committed config is the condition that makes a committed credential possible
# at all (REQ-524 governance, incident 3).
_FORGE_CREDENTIAL_KEYS="FORGE_TOKEN FORGE_PAT FORGE_SECRET \
  GH_TOKEN GITHUB_TOKEN GH_ENTERPRISE_TOKEN \
  AZURE_DEVOPS_EXT_PAT AZURE_DEVOPS_PAT AZURE_CLIENT_SECRET"

_forge_lineno=0
while IFS= read -r _forge_line || [ -n "$_forge_line" ]; do
  _forge_lineno=$((_forge_lineno + 1))
  # strip a trailing CR (a file edited on Windows), then surrounding whitespace
  _forge_line="${_forge_line%$'\r'}"
  _forge_line="${_forge_line#"${_forge_line%%[![:space:]]*}"}"
  _forge_line="${_forge_line%"${_forge_line##*[![:space:]]}"}"
  case "$_forge_line" in ''|'#'*) continue ;; esac

  # `export KEY=value` and `declare -x KEY=value` are accepted spellings of an
  # assignment; anything else on a line is not an assignment at all.
  case "$_forge_line" in
    'export '*)     _forge_line="${_forge_line#export }" ;;
    'declare -x '*) _forge_line="${_forge_line#declare -x }" ;;
    'readonly '*)   _forge_line="${_forge_line#readonly }" ;;
  esac

  _forge_key="${_forge_line%%=*}"
  if [ "$_forge_key" = "$_forge_line" ]; then
    echo "ERROR: $_forge_config_file line $_forge_lineno is not a KEY=value assignment:" >&2
    echo "       $_forge_line" >&2
    echo "       forge.env is configuration data, not a shell script." >&2
    return 65
  fi
  _forge_val="${_forge_line#*=}"

  case " $_FORGE_CREDENTIAL_KEYS " in
    *" $_forge_key "*)
      echo "ERROR: $_forge_config_file assigns '$_forge_key' — forge configuration must never carry a credential." >&2
      echo "       Authority is resolved at runtime from ambient identity; see docs/forge-port.md § Authorization." >&2
      return 65 ;;
  esac
  case " $_FORGE_ALLOWED_KEYS " in
    *" $_forge_key "*) ;;
    *) echo "ERROR: $_forge_config_file line $_forge_lineno sets unknown key '$_forge_key'." >&2
       echo "       Accepted keys: $_FORGE_ALLOWED_KEYS" >&2
       return 65 ;;
  esac

  # Strip one layer of matching quotes; otherwise drop an unquoted trailing
  # comment. No expansion happens either way — the value is taken literally.
  case "$_forge_val" in
    '"'*'"') _forge_val="${_forge_val#\"}"; _forge_val="${_forge_val%\"}" ;;
    "'"*"'") _forge_val="${_forge_val#\'}"; _forge_val="${_forge_val%\'}" ;;
    *)
      case "$_forge_val" in *' #'*) _forge_val="${_forge_val%% #*}" ;; esac
      _forge_val="${_forge_val%"${_forge_val##*[![:space:]]}"}" ;;
  esac

  # An explicitly set environment variable wins; the file fills in the rest
  # (12-factor). printf -v assigns without eval.
  eval "_forge_existing=\${${_forge_key}:-}"
  if [ -z "$_forge_existing" ]; then
    printf -v "$_forge_key" '%s' "$_forge_val"
  fi
done <"$_forge_config_file"
unset _forge_line _forge_key _forge_val _forge_lineno _forge_existing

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

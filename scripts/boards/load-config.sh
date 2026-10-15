#!/usr/bin/env bash
# load-config.sh — Load per-project board configuration and fail closed when missing.
#
# PARSES (never sources) a board.env file of KEY=value lines, e.g.:
#   BOARD_PLATFORM=azuredevops
#   AZDO_ORG=...
#   AZDO_PROJECT=...
#   AZDO_COMPONENT=...
#   AZDO_COMPONENT_ID=...
# Only the keys in _BOARD_ALLOWED_KEYS below are accepted, and no expansion or
# substitution is performed on any value (AB#742, REQ-384). See the parser
# section for the exact grammar.
#
# Resolution order:
#   1. $BOARD_CONFIG if set (explicit path)
#   2. board.env at git repo root (git rev-parse --show-toplevel)
#   3. ./board.env in current directory
#
# FAIL CLOSED: If the config file is missing or required variables are unset,
# prints a clear error and returns 1. A file that is not valid board.env data
# (unknown key, credential key, malformed line, shell syntax in a value) returns
# 65 naming the file and line, and sets NOTHING. No fallback to any hardcoded
# defaults.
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

# board.env is PARSED, never sourced (AB#742, REQ-384).
#
# Sourcing made this file executable code: a `$(…)`, a backtick or a `; cmd` in
# a branch's board.env ran at the next board operation — before any review
# looked at the change, and before anything below could check it. The loader
# now reads the file as data, the same way scripts/forge/load-config.sh reads
# forge.env. The parser is deliberately MIRRORED here rather than shared with
# the forge loader: the two differ in their key sets, credential lists and
# missing-file exit codes, and the forge loader is pinned by its own suite, so a
# shared lib would put both trust boundaries behind one edit.
#
# Grammar, per line (after stripping a trailing CR and surrounding whitespace):
#   * blank, or `# comment`                → ignored
#   * [export |declare -x |readonly ]KEY=VALUE
#       KEY    a shell identifier, in _BOARD_ALLOWED_KEYS
#       VALUE  'single quoted'   taken literally
#              "double quoted"   taken literally; `$`, `\` and `"` refused
#              unquoted          taken literally; whitespace, quotes and
#                                `$ \ | & < > ( )` refused, as is a leading `~`
#              optionally followed by whitespace and a `# comment`
# A value containing `$(`, a backtick or `;` is refused in ANY quoting. Every
# other refusal exists because the shell would have read that value differently
# (expanded it, unescaped it, run a word of it as a command): rather than
# silently assign a different string than the file appears to say, the loader
# stops and names the line. Every refusal returns 65 and assigns nothing — the
# whole file is validated before the first variable is set.
#
# An explicitly set (non-empty) environment variable wins over the file for
# EVERY accepted key; the file fills in the rest (12-factor). Before AB#742 that
# held only for the coordinate keys; the remaining accepted keys (AZDO_READY_TAG,
# AZDO_DISABLE_AAD, MOCK_BOARD_STATE, BOARD_DRY_RUN, OPERATOR_ID) let the file
# override the operator. That was the wrong way round for a file a branch can
# change: an unreviewed board.env could clear an operator's BOARD_DRY_RUN=1.
#
# Accepted keys — each is read from board.env by a real consumer:
#   BOARD_PLATFORM                      port.sh adapter selection; validated below
#   AZDO_ORG AZDO_PROJECT AZDO_COMPONENT AZDO_COMPONENT_ID
#                                       azuredevops.sh coordinates; the last two
#                                       also mock.sh's component stamp (AB#665)
#   AZDO_READY_TAG                      azuredevops.sh query_ready (AB#597)
#   AZDO_DISABLE_AAD                    azuredevops.sh auth (contract optional key)
#   GITHUB_OWNER GITHUB_REPO GITHUB_PROJECT_ID GITHUB_PROJECT_NUMBER
#   GH_FIELD_STATE_ID GH_FIELD_PRIORITY_ID GH_FIELD_SATISFIES_ID GH_FIELD_VERIFICATION_ID
#                                       github.sh coordinates and field ids
#   MOCK_BOARD_STATE                    mock.sh state path (contract optional key)
#   BOARD_DRY_RUN                       github.sh / mock.sh no-write mode
#                                       (templates/board.env.mock.example)
#   OPERATOR_ID                         the drain's claim owner, read from
#                                       board.env (drain references/board-ops.md)
# Adding a key means adding a consumer first; docs/board-port.md § Configuration
# contract lists the per-platform keys and the suite checks every one loads.
_BOARD_ALLOWED_KEYS="BOARD_PLATFORM \
  AZDO_ORG AZDO_PROJECT AZDO_COMPONENT AZDO_COMPONENT_ID AZDO_READY_TAG AZDO_DISABLE_AAD \
  GITHUB_OWNER GITHUB_REPO GITHUB_PROJECT_NUMBER GITHUB_PROJECT_ID \
  GH_FIELD_STATE_ID GH_FIELD_PRIORITY_ID GH_FIELD_SATISFIES_ID GH_FIELD_VERIFICATION_ID \
  MOCK_BOARD_STATE BOARD_DRY_RUN OPERATOR_ID"

# _board_cfg_refuse <line> <message> — report a refusal naming file and line,
# and clear every temporary. The caller returns 65.
_board_cfg_refuse() {
  echo "ERROR: $_board_config_file line $1: $2" >&2
  echo "       board.env is configuration data, not a shell script; nothing from it was loaded." >&2
  unset _board_cfg_line _board_cfg_lineno _board_cfg_key _board_cfg_val _board_cfg_inner \
    _board_cfg_rest _board_cfg_q _board_cfg_i _board_cfg_keys _board_cfg_vals _board_cfg_pre \
    _board_cfg_ident_re _board_cfg_unquoted_bad_re _BOARD_ALLOWED_KEYS
  unset -f _board_cfg_refuse
}

_board_cfg_ident_re='^[A-Za-z_][A-Za-z0-9_]*$'
_board_cfg_unquoted_bad_re='[[:space:]"'\''$\\|&<>()]'
_board_cfg_keys=()
_board_cfg_vals=()
_board_cfg_pre=()
_board_cfg_lineno=0
while IFS= read -r _board_cfg_line || [ -n "$_board_cfg_line" ]; do
  _board_cfg_lineno=$((_board_cfg_lineno + 1))
  _board_cfg_line="${_board_cfg_line%$'\r'}"
  _board_cfg_line="${_board_cfg_line#"${_board_cfg_line%%[![:space:]]*}"}"
  _board_cfg_line="${_board_cfg_line%"${_board_cfg_line##*[![:space:]]}"}"
  case "$_board_cfg_line" in ''|'#'*) continue ;; esac

  case "$_board_cfg_line" in
    'export '*)     _board_cfg_line="${_board_cfg_line#export }" ;;
    'declare -x '*) _board_cfg_line="${_board_cfg_line#declare -x }" ;;
    'readonly '*)   _board_cfg_line="${_board_cfg_line#readonly }" ;;
  esac

  _board_cfg_key="${_board_cfg_line%%=*}"
  if [ "$_board_cfg_key" = "$_board_cfg_line" ]; then
    _board_cfg_refuse "$_board_cfg_lineno" "not a KEY=value assignment."
    return 65
  fi
  if ! [[ "$_board_cfg_key" =~ $_board_cfg_ident_re ]]; then
    _board_cfg_refuse "$_board_cfg_lineno" "the key is not a valid variable name."
    return 65
  fi
  _board_cfg_val="${_board_cfg_line#*=}"

  # Credential-shaped keys are reported specifically: board configuration
  # carries coordinates, never authority (REQ-524). The value is not echoed.
  case "$_board_cfg_key" in
    *_TOKEN|*_PAT|*_SECRET|*_PASSWORD|*_API_KEY|TOKEN|PAT|SECRET|PASSWORD)
      _board_cfg_refuse "$_board_cfg_lineno" "assigns '$_board_cfg_key' — board configuration must never carry a credential (docs/board-port.md § Authorization)."
      return 65 ;;
  esac
  case " $_BOARD_ALLOWED_KEYS " in
    *" $_board_cfg_key "*) ;;
    *) _board_cfg_refuse "$_board_cfg_lineno" "unknown key '$_board_cfg_key'. Accepted keys: $(printf '%s' "$_BOARD_ALLOWED_KEYS" | tr -s ' ')"
       return 65 ;;
  esac

  # shellcheck disable=SC2016  # the literal two characters $( are the target
  case "$_board_cfg_val" in
    *'$('*|*'`'*|*';'*)
      _board_cfg_refuse "$_board_cfg_lineno" "the value of $_board_cfg_key contains shell command syntax (\$(, a backtick or ;)."
      return 65 ;;
  esac

  case "$_board_cfg_val" in
    "'"*|'"'*)
      # Quoted: one opening quote, the matching closing quote, then at most
      # whitespace and a comment.
      _board_cfg_q="${_board_cfg_val:0:1}"
      _board_cfg_inner="${_board_cfg_val:1}"
      case "$_board_cfg_inner" in
        *"$_board_cfg_q"*) ;;
        *) _board_cfg_refuse "$_board_cfg_lineno" "the value of $_board_cfg_key has an unterminated quote."
           return 65 ;;
      esac
      _board_cfg_rest="${_board_cfg_inner#*"$_board_cfg_q"}"
      _board_cfg_inner="${_board_cfg_inner%%"$_board_cfg_q"*}"
      _board_cfg_rest="${_board_cfg_rest#"${_board_cfg_rest%%[![:space:]]*}"}"
      case "$_board_cfg_rest" in
        ''|'#'*) ;;
        *) _board_cfg_refuse "$_board_cfg_lineno" "the value of $_board_cfg_key has text after its closing quote."
           return 65 ;;
      esac
      if [ "$_board_cfg_q" = '"' ]; then
        # shellcheck disable=SC1003  # '\' is a literal backslash, not an escape
        case "$_board_cfg_inner" in
          *'$'*|*'\'*)
            _board_cfg_refuse "$_board_cfg_lineno" "the value of $_board_cfg_key contains \$ or \\ inside double quotes; no expansion is performed — single-quote the literal value."
            return 65 ;;
        esac
      fi
      unset _board_cfg_q
      _board_cfg_val="$_board_cfg_inner" ;;
    *)
      # Unquoted: drop a trailing ` # comment`, then trailing whitespace.
      _board_cfg_val="${_board_cfg_val%%[[:space:]]#*}"
      _board_cfg_val="${_board_cfg_val%"${_board_cfg_val##*[![:space:]]}"}"
      if [[ "$_board_cfg_val" =~ $_board_cfg_unquoted_bad_re ]]; then
        _board_cfg_refuse "$_board_cfg_lineno" "the unquoted value of $_board_cfg_key contains whitespace, a quote or one of \$ \\ | & < > ( ) — quote the literal value."
        return 65
      fi
      case "$_board_cfg_val" in
        '~'*)
          _board_cfg_refuse "$_board_cfg_lineno" "the unquoted value of $_board_cfg_key starts with ~; no tilde expansion is performed — write the full path."
          return 65 ;;
      esac ;;
  esac

  _board_cfg_keys+=("$_board_cfg_key")
  _board_cfg_vals+=("$_board_cfg_val")
  # Precedence is decided against the environment as it was BEFORE the file,
  # so a key the file repeats still resolves last-assignment-wins.
  if [ -n "${!_board_cfg_key:-}" ]; then _board_cfg_pre+=(1); else _board_cfg_pre+=(0); fi
done <"$_board_config_file"

# The whole file is valid: assign. printf -v assigns without eval.
_board_cfg_i=0
while [ "$_board_cfg_i" -lt "${#_board_cfg_keys[@]}" ]; do
  if [ "${_board_cfg_pre[$_board_cfg_i]}" = "0" ]; then
    printf -v "${_board_cfg_keys[$_board_cfg_i]}" '%s' "${_board_cfg_vals[$_board_cfg_i]}"
  fi
  _board_cfg_i=$((_board_cfg_i + 1))
done
unset _board_cfg_line _board_cfg_lineno _board_cfg_key _board_cfg_val _board_cfg_inner \
  _board_cfg_rest _board_cfg_i _board_cfg_keys _board_cfg_vals _board_cfg_pre \
  _board_cfg_ident_re _board_cfg_unquoted_bad_re _BOARD_ALLOWED_KEYS
unset -f _board_cfg_refuse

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

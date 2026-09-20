#!/usr/bin/env bash
# port.sh — Platform-neutral forge-port dispatcher.
#
# Selects the active code-host adapter via FORGE_PLATFORM and delegates every
# operation to it. This file contains NO vendor-specific logic; all platform
# details live in the adapters (scripts/forge/<platform>.sh).
#
# Usage:
#   bash scripts/forge/port.sh <operation> [args...]
#   # or: source scripts/forge/port.sh && propose_change …
#
# See docs/forge-port.md for the full, versioned interface contract.

# Must run under bash — BASH_SOURCE plus the bashisms here and in the adapters
# are undefined in zsh/dash and fail with a confusing bash-internals error
# instead of an actionable message (same guard as the board port).
if [ -z "${BASH_VERSION:-}" ]; then
  echo "port.sh requires bash (run with bash or from a bash shell)" >&2
  exit 64  # EX_USAGE
fi

set -euo pipefail

FORGE_PORT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# shellcheck source=/dev/null
source "${FORGE_PORT_DIR}/lib.sh"

# The contract version this dispatcher implements. Must match the
# Contract-Version line in docs/forge-port.md (validate-config.sh gates it).
FORGE_CONTRACT_VERSION="1.0.0"

# The operations the contract declares. The normative list is the heading set in
# docs/forge-port.md § Operation set; this registry is what the CLI dispatches,
# and the conformance suite asserts the two agree — so an operation added to the
# contract and not wired here fails immediately.
_FORGE_PUBLIC_FNS="create_branch propose_change get_proposal get_checks get_reviews land_proposal get_capability get_auth_capability get_required_authority"

# The capability keys the contract declares (docs/forge-port.md § Capability
# declaration). This is a registry of QUESTIONS, not of answers: every answer is
# resolved by the adapter from the platform's own metadata.
_FORGE_CAPABILITY_KEYS="native_merge_queue batched_merging required_checks_enforcement auto_merge_on_green strategy_squash strategy_rebase"

# _forge_available_platforms — adapters actually present on disk
_forge_available_platforms() {
  find "$FORGE_PORT_DIR" -maxdepth 1 -name '*.sh' \
    ! -name 'port.sh' ! -name 'load-config.sh' ! -name 'lib.sh' \
    -exec basename {} .sh \; | LC_ALL=C sort | tr '\n' ' '
}

# Load per-project forge configuration (fail closed if missing)
# shellcheck source=/dev/null
if ! source "${FORGE_PORT_DIR}/load-config.sh"; then
  # load-config.sh already printed the reason
  exit 65
fi

# The platform name is interpolated into a path, so it is validated before it is
# used as one: a config value is untrusted input, and "../../something" must be
# an unknown platform rather than a traversal.
if ! printf '%s' "${FORGE_PLATFORM}" | grep -qE '^[a-z0-9][a-z0-9_-]*$'; then
  echo "ERROR: FORGE_PLATFORM='${FORGE_PLATFORM}' is not a valid platform name" >&2
  echo "       Available platforms: $(_forge_available_platforms)" >&2
  exit 65
fi

# Fail closed on a platform with no adapter: GitLab is specified by the contract
# but deliberately unimplemented, and "no adapter" must announce itself rather
# than degrade into a default.
_forge_adapter_path="${FORGE_PORT_DIR}/${FORGE_PLATFORM}.sh"
if [ ! -f "$_forge_adapter_path" ]; then
  echo "ERROR: No forge adapter for FORGE_PLATFORM='${FORGE_PLATFORM}'" >&2
  echo "       Available platforms: $(_forge_available_platforms)" >&2
  echo "       See docs/forge-port.md for what an adapter must answer." >&2
  exit 65
fi

# shellcheck source=/dev/null
source "$_forge_adapter_path"

# _forge_require_adapter — the reserved "not supported on this platform" outcome
_forge_require_adapter() {
  local fn="$1"
  if ! declare -F "$fn" >/dev/null; then
    echo "ERROR: Adapter '${FORGE_PLATFORM}' does not implement ${fn} — not supported on this platform" >&2
    return 2
  fi
  return 0
}

# -----------------------------------------------------------------------------
# Port interface
# -----------------------------------------------------------------------------

# create_branch <name> [--from <ref>]
# Returns: branch name on stdout. Exit: 0 / 64 usage / non-zero failure.
create_branch() {
  local name="" from=""
  while [ $# -gt 0 ]; do
    case "$1" in
      --from) from="${2:-}"; shift 2 || true ;;
      --from=*) from="${1#--from=}"; shift ;;
      -*) echo "usage: create_branch <name> [--from <ref>]" >&2; return 64 ;;
      *) if [ -z "$name" ]; then name="$1"; shift; else
           echo "usage: create_branch <name> [--from <ref>]" >&2; return 64
         fi ;;
    esac
  done
  if [ -z "$name" ]; then
    echo "usage: create_branch <name> [--from <ref>]" >&2
    return 64
  fi
  _forge_require_adapter _adapter_create_branch || return $?
  _adapter_create_branch "$name" "$from"
}

# propose_change <branch> --base <b> --title <t> --body-file <f>
# --base is REQUIRED and has no default (REQ-488 made mechanical): the target
# branch is stated before the proposal exists, and an omission is a usage error
# that never reaches the platform.
propose_change() {
  local branch="" base="" title="" body_file=""
  while [ $# -gt 0 ]; do
    case "$1" in
      --base) base="${2:-}"; shift 2 || true ;;
      --base=*) base="${1#--base=}"; shift ;;
      --title) title="${2:-}"; shift 2 || true ;;
      --title=*) title="${1#--title=}"; shift ;;
      --body-file) body_file="${2:-}"; shift 2 || true ;;
      --body-file=*) body_file="${1#--body-file=}"; shift ;;
      -*) echo "usage: propose_change <branch> --base <b> --title <t> --body-file <f>" >&2; return 64 ;;
      *) if [ -z "$branch" ]; then branch="$1"; shift; else
           echo "usage: propose_change <branch> --base <b> --title <t> --body-file <f>" >&2; return 64
         fi ;;
    esac
  done
  if [ -z "$branch" ]; then
    echo "usage: propose_change <branch> --base <b> --title <t> --body-file <f>" >&2
    return 64
  fi
  if [ -z "$base" ]; then
    echo "ERROR: propose_change requires an explicit --base; there is no default target branch." >&2
    echo "       State the branch the change is proposed onto before proposing it." >&2
    return 64
  fi
  if [ -z "$title" ]; then
    echo "ERROR: propose_change requires --title" >&2
    return 64
  fi
  if [ -z "$body_file" ]; then
    echo "ERROR: propose_change requires --body-file" >&2
    return 64
  fi
  if [ ! -f "$body_file" ]; then
    echo "ERROR: propose_change --body-file not found: $body_file" >&2
    return 64
  fi
  _forge_require_adapter _adapter_propose_change || return $?
  _adapter_propose_change "$branch" "$base" "$title" "$body_file"
}

# get_proposal <id> — proposal record in the contract's vocabulary (JSON)
get_proposal() {
  if [ $# -ne 1 ] || [ -z "${1:-}" ]; then
    echo "usage: get_proposal <id>" >&2; return 64
  fi
  _forge_require_adapter _adapter_get_proposal || return $?
  _adapter_get_proposal "$1"
}

# get_checks <id> — check results in the contract's vocabulary (JSON)
get_checks() {
  if [ $# -ne 1 ] || [ -z "${1:-}" ]; then
    echo "usage: get_checks <id>" >&2; return 64
  fi
  _forge_require_adapter _adapter_get_checks || return $?
  _adapter_get_checks "$1"
}

# get_reviews <id> — review verdicts in the contract's vocabulary (JSON)
get_reviews() {
  if [ $# -ne 1 ] || [ -z "${1:-}" ]; then
    echo "usage: get_reviews <id>" >&2; return 64
  fi
  _forge_require_adapter _adapter_get_reviews || return $?
  _adapter_get_reviews "$1"
}

# get_capability <key> | --all
# Answers come from the adapter, which resolves them from the platform's own
# metadata under the authorization in force.
get_capability() {
  local key="${1:-}"
  if [ -z "$key" ]; then
    echo "usage: get_capability <key>|--all" >&2
    echo "keys: $_FORGE_CAPABILITY_KEYS" >&2
    return 64
  fi
  _forge_require_adapter _adapter_get_capability || return $?

  if [ "$key" = "--all" ]; then
    local k v rc=0 out="{"
    local first=1
    for k in $_FORGE_CAPABILITY_KEYS; do
      v=""
      v="$(_adapter_get_capability "$k")" || rc=$?
      [ "$rc" -ne 0 ] && return "$rc"
      case "$v" in true|false) ;; *)
        echo "ERROR: adapter '${FORGE_PLATFORM}' answered '$v' for capability '$k' (expected true/false)" >&2
        return 1 ;;
      esac
      [ "$first" -eq 1 ] || out="${out},"
      out="${out}\"${k}\":${v}"
      first=0
    done
    echo "${out}}"
    return 0
  fi

  case " $_FORGE_CAPABILITY_KEYS " in
    *" $key "*) ;;
    *) echo "ERROR: unknown capability key '$key'" >&2
       echo "keys: $_FORGE_CAPABILITY_KEYS" >&2
       return 64 ;;
  esac
  _adapter_get_capability "$key"
}

# get_auth_capability — exactly one of federated | user-session | token-fallback
get_auth_capability() {
  _forge_require_adapter _adapter_get_auth_capability || return $?
  local v rc=0
  v="$(_adapter_get_auth_capability)" || rc=$?
  [ "$rc" -ne 0 ] && return "$rc"
  case "$v" in
    federated|user-session|token-fallback) ;;
    *) echo "ERROR: adapter '${FORGE_PLATFORM}' declared auth capability '$v', which is not one of federated|user-session|token-fallback" >&2
       return 1 ;;
  esac
  if [ "$v" = "token-fallback" ]; then
    _forge_announce "operating on a fallback credential — it carries a rotation obligation"
  fi
  echo "$v"
}

# get_required_authority — least platform permissions, one per line
get_required_authority() {
  _forge_require_adapter _adapter_get_required_authority || return $?
  local out rc=0
  out="$(_adapter_get_required_authority)" || rc=$?
  [ "$rc" -ne 0 ] && return "$rc"
  if [ -z "$out" ]; then
    echo "ERROR: adapter '${FORGE_PLATFORM}' declared no least-authority set" >&2
    return 1
  fi
  printf '%s\n' "$out"
}

# land_proposal <id> --strategy squash|rebase [--enqueue]
#
# Capability-gated AT THE PORT BOUNDARY (docs/forge-port.md § Capability
# gating). An undeclared capability is never passed through to the adapter:
# the port picks a declared alternative and says so, or reports that it cannot
# proceed (exit 2) without making any platform call. Enforcing it here rather
# than in each caller is what makes "no caller attempts an undeclared
# capability" a property of the system instead of a convention.
land_proposal() {
  local id="" strategy="" enqueue=0
  while [ $# -gt 0 ]; do
    case "$1" in
      --strategy) strategy="${2:-}"; shift 2 || true ;;
      --strategy=*) strategy="${1#--strategy=}"; shift ;;
      --enqueue) enqueue=1; shift ;;
      -*) echo "usage: land_proposal <id> --strategy squash|rebase [--enqueue]" >&2; return 64 ;;
      *) if [ -z "$id" ]; then id="$1"; shift; else
           echo "usage: land_proposal <id> --strategy squash|rebase [--enqueue]" >&2; return 64
         fi ;;
    esac
  done
  if [ -z "$id" ]; then
    echo "usage: land_proposal <id> --strategy squash|rebase [--enqueue]" >&2
    return 64
  fi
  case "$strategy" in
    squash|rebase) ;;
    "") echo "ERROR: land_proposal requires --strategy squash|rebase" >&2; return 64 ;;
    *)  echo "ERROR: unknown merge strategy '$strategy' (expected squash|rebase)" >&2; return 64 ;;
  esac
  _forge_require_adapter _adapter_land_proposal || return $?

  local substituted="false" rc=0
  local want other declared
  want="strategy_${strategy}"
  if [ "$strategy" = "squash" ]; then other="rebase"; else other="squash"; fi

  declared="$(get_capability "$want")" || rc=$?
  [ "$rc" -ne 0 ] && return "$rc"
  if [ "$declared" != "true" ]; then
    local alt_declared
    alt_declared="$(get_capability "strategy_${other}")" || rc=$?
    [ "$rc" -ne 0 ] && return "$rc"
    if [ "$alt_declared" = "true" ]; then
      _forge_announce "'$strategy' is not a declared strategy here; using declared alternative '$other'"
      strategy="$other"
      substituted="true"
    else
      echo "ERROR: neither squash nor rebase is declared available on '${FORGE_PLATFORM}' for this repository." >&2
      echo "       Not attempting the merge; cannot proceed." >&2
      return 2
    fi
  fi

  local outcome="landed" requested_outcome="land"
  if [ "$enqueue" -eq 1 ]; then
    requested_outcome="enqueue"
    local queue
    queue="$(get_capability native_merge_queue)" || rc=$?
    [ "$rc" -ne 0 ] && return "$rc"
    if [ "$queue" = "true" ]; then
      outcome="enqueued"
    else
      _forge_announce "no native merge queue is declared here; landing directly with '$strategy' instead"
      enqueue=0
      substituted="true"
    fi
  fi

  _adapter_land_proposal "$id" "$strategy" "$enqueue" || return $?
  # 'requested' is the landing route the caller asked for (land|enqueue);
  # 'strategy' is the one actually used. Either may differ from the request
  # when a declared alternative was substituted — hence 'substituted'.
  printf '{"id":"%s","outcome":"%s","strategy":"%s","requested":"%s","substituted":%s}\n' \
    "$id" "$outcome" "$strategy" "$requested_outcome" "$substituted"
}

# -----------------------------------------------------------------------------
# CLI dispatch — active ONLY when executed, not when sourced. An executed file
# that silently sources-and-exits reads as "empty result" rather than "wrong
# invocation"; dispatch or fail loudly (same lesson as the board port).
# -----------------------------------------------------------------------------
if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  _cmd="${1:-}"; shift || true
  if [ -n "$_cmd" ] && case " $_FORGE_PUBLIC_FNS " in *" $_cmd "*) true ;; *) false ;; esac; then
    "$_cmd" "$@"
  else
    echo "usage: port.sh <command> [args...]" >&2
    echo "commands: $_FORGE_PUBLIC_FNS" >&2
    echo "contract: docs/forge-port.md (v${FORGE_CONTRACT_VERSION})" >&2
    echo "(or 'source port.sh' and call the function directly)" >&2
    exit 64  # EX_USAGE
  fi
fi

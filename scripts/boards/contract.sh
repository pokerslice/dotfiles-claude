#!/usr/bin/env bash
# contract.sh — read the board-port contract and the adapters' declarations.
#
# This is the shared parser that makes the contract executable. The conformance
# suite (tests/harness/port-conformance.bats) and the static gate
# (scripts/validate-config.sh) both enumerate operations, platforms and adapter
# declarations THROUGH here, so neither of them keeps a hand-maintained list of
# its own — a hand-maintained list is the vacuous version of a conformance
# check, since it can only ever agree with itself.
#
# Sources of truth:
#   docs/board-port.md        — operation set, contract version, config contract
#   scripts/boards/<p>.sh     — per-adapter declaration header block
#
# Every function FAILS LOUDLY (non-zero + stderr) rather than returning an empty
# list when it cannot parse its source. An empty enumeration would turn every
# caller's loop into a vacuous pass.
#
# This file is a library: it sets no shell options and is not an adapter (it
# carries no @port-adapter marker, so adapter discovery skips it).
#
# Usage:
#   source scripts/boards/contract.sh
#   board_contract_version
#   board_contract_operations
#   board_adapter_declaration github auth-capability

BOARD_CONTRACT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BOARD_CONTRACT_REPO_ROOT="$(cd "${BOARD_CONTRACT_DIR}/../.." && pwd)"
# Overridable so tests can point the parser at a fixture document.
BOARD_CONTRACT_DOC="${BOARD_CONTRACT_DOC:-${BOARD_CONTRACT_REPO_ROOT}/docs/board-port.md}"

# The authority classes REQ-524 pins. Deliberately not extended for the offline
# reference adapter — see "Adapter declaration" in the contract. Consumed by the
# conformance suite and validate-config.sh, hence exported rather than local.
# shellcheck disable=SC2034  # read by sourcing callers, not by this file
BOARD_AUTH_CAPABILITIES="federated user-session token-fallback"
# Failure-vocabulary values. legacy-exit2 is transitional and closed to new
# adapters; validate-config.sh holds the allowlist of who may still declare it.
# shellcheck disable=SC2034  # read by sourcing callers, not by this file
BOARD_FAILURE_VOCABULARIES="strict legacy-exit2"

# _board_contract_require_doc — the contract document must exist to be parsed.
_board_contract_require_doc() {
  if [ ! -f "$BOARD_CONTRACT_DOC" ]; then
    echo "contract.sh: contract document not found: $BOARD_CONTRACT_DOC" >&2
    return 1
  fi
}

# _board_contract_table — emit the rows of the anchored table named by $1.
# Anchors are "<!-- contract:<name>:begin -->" / ":end -->". The markdown header
# row and its separator are dropped; each remaining row is emitted verbatim.
_board_contract_table() {
  local name="$1"
  _board_contract_require_doc || return 1
  awk -v begin="<!-- contract:${name}:begin -->" -v end="<!-- contract:${name}:end -->" '
    index($0, begin) { inblock = 1; next }
    index($0, end)   { inblock = 0; next }
    inblock && /^\|/ {
      row++
      if (row <= 2) next          # header row + separator row
      print
    }
  ' "$BOARD_CONTRACT_DOC"
}

# _board_contract_cell — column $2 (1-based) of a markdown table row on stdin,
# stripped of backticks, bold markers and surrounding whitespace.
_board_contract_cell() {
  local col="$1"
  awk -F'|' -v c="$((col + 1))" '{
    v = $c
    gsub(/`/, "", v)
    gsub(/\*/, "", v)
    gsub(/^[ \t]+|[ \t]+$/, "", v)
    print v
  }'
}

# board_contract_version — the contract version this document declares.
board_contract_version() {
  _board_contract_require_doc || return 1
  local v
  v="$(awk '/^Contract version: /{print $3; exit}' "$BOARD_CONTRACT_DOC")"
  if [ -z "$v" ]; then
    echo "contract.sh: $BOARD_CONTRACT_DOC declares no 'Contract version: X.Y.Z' line" >&2
    return 1
  fi
  printf '%s\n' "$v"
}

# board_contract_major — the major component of the contract version.
board_contract_major() {
  local v
  v="$(board_contract_version)" || return 1
  printf '%s\n' "${v%%.*}"
}

# board_contract_operations — the operation set, one per line, in document order.
board_contract_operations() {
  local ops
  ops="$(_board_contract_table operations | _board_contract_cell 1 | grep -v '^$')"
  if [ -z "$ops" ]; then
    echo "contract.sh: no operations parsed from $BOARD_CONTRACT_DOC" >&2
    echo "             (expected a table between <!-- contract:operations:begin --> and :end)" >&2
    return 1
  fi
  printf '%s\n' "$ops"
}

# board_contract_operation_args — the declared argument shape of one operation.
board_contract_operation_args() {
  local op="$1" row
  row="$(_board_contract_table operations | awk -F'|' -v op="$op" '
    { name = $2; gsub(/[` \t]/, "", name); if (name == op) { print; exit } }')"
  if [ -z "$row" ]; then
    echo "contract.sh: operation '$op' is not in the contract's operation table" >&2
    return 1
  fi
  printf '%s\n' "$row" | _board_contract_cell 2
}

# board_contract_platforms — platforms with a declared configuration contract.
board_contract_platforms() {
  local p
  p="$(_board_contract_table config | _board_contract_cell 1 | grep -v '^$')"
  if [ -z "$p" ]; then
    echo "contract.sh: no platforms parsed from the configuration-contract table" >&2
    return 1
  fi
  printf '%s\n' "$p"
}

# board_contract_config_keys <platform> [required|optional]
# The required (default) or optional configuration keys for a platform, one per
# line. "(none)" in the document yields an empty list and exit 0.
board_contract_config_keys() {
  local platform="$1" which="${2:-required}" col row keys
  case "$which" in
    required) col=2 ;;
    optional) col=3 ;;
    *) echo "contract.sh: board_contract_config_keys: expected 'required' or 'optional', got '$which'" >&2; return 1 ;;
  esac
  row="$(_board_contract_table config | awk -F'|' -v p="$platform" '
    { name = $2; gsub(/[` \t]/, "", name); if (name == p) { print; exit } }')"
  if [ -z "$row" ]; then
    echo "contract.sh: platform '$platform' has no row in the configuration-contract table" >&2
    return 1
  fi
  keys="$(printf '%s\n' "$row" | _board_contract_cell "$col")"
  [ "$keys" = "(none)" ] && return 0
  printf '%s\n' "$keys" | tr ',' '\n' | sed 's/^[[:space:]]*//; s/[[:space:]]*$//' | grep -v '^$'
  return 0
}

# board_adapter_files — every adapter source, discovered by its @port-adapter
# marker. Nothing enumerates adapters by name: a platform added later is checked
# by every caller of this function without being listed anywhere.
board_adapter_files() {
  local dir="${1:-$BOARD_CONTRACT_DIR}" f found=0
  for f in "$dir"/*.sh; do
    [ -f "$f" ] || continue
    if grep -qE '^# @port-adapter:[[:space:]]*[A-Za-z0-9_-]+[[:space:]]*$' "$f"; then
      printf '%s\n' "$f"
      found=1
    fi
  done
  if [ "$found" -eq 0 ]; then
    echo "contract.sh: no adapters found in $dir (none carries a '# @port-adapter:' marker)" >&2
    return 1
  fi
}

# board_adapter_platforms — the platform name of every discovered adapter.
board_adapter_platforms() {
  local f
  board_adapter_files "$@" | while IFS= read -r f; do
    basename "$f" .sh
  done
}

# _board_adapter_path <platform-or-path> — resolve either form to a file path.
_board_adapter_path() {
  local ref="$1"
  if [ -f "$ref" ]; then printf '%s\n' "$ref"; return 0; fi
  if [ -f "${BOARD_CONTRACT_DIR}/${ref}.sh" ]; then
    printf '%s\n' "${BOARD_CONTRACT_DIR}/${ref}.sh"; return 0
  fi
  echo "contract.sh: no adapter source for '$ref'" >&2
  return 1
}

# board_adapter_declaration <platform-or-path> <key>
# Read one key of an adapter's declaration header block WITHOUT sourcing the
# adapter — asking an adapter what authority it provides must not require
# executing it, and must work for an adapter whose platform is not configured.
# Keys: port-adapter, port-contract, auth-capability, auth-least-authority,
#       failure-vocabulary.
board_adapter_declaration() {
  local ref="$1" key="$2" file value
  file="$(_board_adapter_path "$ref")" || return 1
  value="$(awk -v k="# @${key}:" '
    index($0, k) == 1 {
      sub(/^# @[A-Za-z0-9_-]+:[[:space:]]*/, "")
      sub(/[[:space:]]+$/, "")
      print
      exit
    }' "$file")"
  if [ -z "$value" ]; then
    echo "contract.sh: $file declares no '@${key}'" >&2
    return 1
  fi
  printf '%s\n' "$value"
}

# board_adapter_declares_operation <platform-or-path> <operation>
# True when the adapter defines _adapter_<operation>. An adapter that does NOT
# is not broken: the dispatcher reports UNSUPPORTED (exit 2) for it, which is a
# declared outcome of the contract.
board_adapter_declares_operation() {
  local ref="$1" op="$2" file
  file="$(_board_adapter_path "$ref")" || return 1
  grep -qE "^_adapter_${op}\(\)" "$file"
}

# board_setup_definitions — every per-platform setup definition, discovered by
# the "Platform: <key>" line each one declares. Discovery is by declaration, not
# by filename, for the same reason adapters are: a platform whose file is named
# differently from its key (azure-devops.md for `azuredevops`) must not fall
# through a check silently.
# Emits "<platform><TAB><path>" per definition.
board_setup_definitions() {
  local dir="${1:-${BOARD_CONTRACT_REPO_ROOT}/docs/board-setup}" f key
  [ -d "$dir" ] || { echo "contract.sh: no setup-definition directory: $dir" >&2; return 1; }
  for f in "$dir"/*.md; do
    [ -f "$f" ] || continue
    key="$(awk '/^Platform:[[:space:]]*[A-Za-z0-9_-]+[[:space:]]*$/ {
                  sub(/^Platform:[[:space:]]*/, ""); sub(/[[:space:]]+$/, ""); print; exit }' "$f")"
    [ -n "$key" ] && printf '%s\t%s\n' "$key" "$f"
  done
}

# board_setup_definition <platform> — the path of one platform's setup
# definition, or non-zero if it has none.
board_setup_definition() {
  local platform="$1" hit
  hit="$(board_setup_definitions | awk -F'\t' -v p="$platform" '$1 == p {print $2; exit}')"
  if [ -z "$hit" ]; then
    echo "contract.sh: no setup definition declares 'Platform: $platform'" >&2
    return 1
  fi
  printf '%s\n' "$hit"
}

# board_port_public_operations — the operation set the DISPATCHER exposes, read
# from port.sh's own list. Compared against the contract document so the two
# cannot drift.
board_port_public_operations() {
  local port="${BOARD_CONTRACT_DIR}/port.sh" ops
  if [ ! -f "$port" ]; then
    echo "contract.sh: dispatcher not found: $port" >&2
    return 1
  fi
  ops="$(awk -F'"' '/^_PORT_PUBLIC_FNS=/{print $2; exit}' "$port" | tr ' ' '\n' | grep -v '^$')"
  if [ -z "$ops" ]; then
    echo "contract.sh: could not parse _PORT_PUBLIC_FNS from $port" >&2
    return 1
  fi
  printf '%s\n' "$ops"
}

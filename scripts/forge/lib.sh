#!/usr/bin/env bash
# lib.sh — helpers shared by the forge dispatcher and every forge adapter.
#
# Not an adapter: scripts/forge/port.sh excludes this file when it enumerates
# the available platforms. Sourcing is idempotent so an adapter can source it
# defensively when it is loaded without the dispatcher (e.g. in a test).
#
# See docs/forge-port.md for the contract these helpers serve.

# Every jq in the forge port runs without the user's ~/.jq (AB#1054). Sourced
# BEFORE the load guard, so a _FORGE_LIB_LOADED that arrives from the
# environment cannot skip it. The file is a byte-identical copy of
# home/hooks/jq-neutral.sh kept beside this one: ~/.claude/forge is projected
# file by file, so from there home/hooks/ is not reachable by this file's own
# path (validate-config.sh holds the two equal).
case "${BASH_SOURCE[0]}" in
  */*) _forge_lib_dir="${BASH_SOURCE[0]%/*}" ;;
  *) _forge_lib_dir=. ;;
esac
# shellcheck source=/dev/null
[ ! -f "$_forge_lib_dir/jq-neutral.sh" ] || . "$_forge_lib_dir/jq-neutral.sh"
# Missing (a stale projection: the runtime forge directory holds this lib.sh before
# install.sh has linked jq-neutral.sh beside it): the same one-line function
# inline, never the bare jq. validate-config.sh holds this line equal to the
# file's definition.
[ -f "$_forge_lib_dir/jq-neutral.sh" ] || {
  jq() { HOME=/dev/null command jq "$@"; }
}
unset _forge_lib_dir

[ -n "${_FORGE_LIB_LOADED:-}" ] && return 0
_FORGE_LIB_LOADED=1

# _forge_announce — something the caller must be able to see: a capability
# substitution, a mode change, a rotation obligation. Always stderr, so it never
# contaminates the operation's machine-readable stdout.
_forge_announce() {
  echo "  forge[${FORGE_PLATFORM:-?}]: $*" >&2
}

# _forge_nowrite_intent — report an intended write as an intention (REQ-524).
# The operation is NOT performed and the caller gets a DRYRUN- prefixed id, so
# no announced intention can be mistaken for a real platform object.
_forge_nowrite_intent() {
  local op="$1" detail="$2"
  echo "  forge[${FORGE_PLATFORM:-?}] NO-WRITE: would $op — $detail" >&2
  echo "  forge[${FORGE_PLATFORM:-?}] NO-WRITE: nothing was written; reason: no platform identity available" >&2
}

# _forge_nowrite_read_refusal — a read in no-write mode FAILS.
# A write can be honestly reported as an intention; a read cannot. Answering
# "the checks passed" without asking the platform is precisely the failure this
# contract exists to prevent, so no-write mode refuses reads instead of
# inventing them.
_forge_nowrite_read_refusal() {
  local op="$1"
  echo "ERROR: forge[${FORGE_PLATFORM:-?}] is in no-write mode (no platform identity); '$op' cannot be performed." >&2
  echo "       A read is not fakeable: reporting a check or review verdict that was never asked for is worse than failing." >&2
  echo "       Restore identity — see docs/forge-port.md § Authorization — and retry." >&2
  return 1
}

# _forge_reject_identity — a rejected identity (expired / revoked / insufficient)
# is a hard failure naming the identity and the remedy. It is explicitly NOT
# mapped onto no-write mode: the 2026-09 incident was a credential that expired
# while runs kept reporting success.
_forge_reject_identity() {
  local identity="$1" reason="$2" remedy="$3"
  echo "ERROR: forge[${FORGE_PLATFORM:-?}] identity rejected: $identity ($reason)" >&2
  echo "       Restore with: $remedy" >&2
  echo "       This is a failure, not a no-write run — the operation was attempted and refused." >&2
  return 1
}

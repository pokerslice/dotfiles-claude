# shellcheck shell=bash
# resolve-runner-id.sh — set RUNNER_ID to a DURABLE per-runner identity.
#
# Sourced (never executed): it assigns RUNNER_ID in the caller's shell. Every
# board adapter sources it, and the drain resolves RUNNER_ID the same way
# (board-ops.md § Identities), so the id a claim is attributed to and the id the
# one-writer marker records (AB#529) are always the same value.
#
# REQ-337 gave RUNNER_ID a session/PID-derived default. AB#529 then made the
# marker's `runner` a one-writer lock compared against RUNNER_ID. Those combine
# badly on a legitimate SELF-RESUME — same human, same worktree, a new process,
# hence a new $$, hence a different RUNNER_ID — which is then DENIED by the
# runner's own earlier marker (AB#595). Resolve a durable id instead, in
# precedence order:
#
#   1. RUNNER_ID already set   — explicit wins. Parallel runners each export
#                               their own distinct id (parallel.md § One writer).
#   2. CLAUDE_SESSION_ID       — stable for the life of a Claude session.
#   3. ${CLAUDE_CONFIG_DIR:-$HOME/.claude}/runner-id — an OPT-IN durable id the
#                               operator writes ONCE; survives session restarts,
#                               which is the AB#595 fix for the self-resume case.
#   4. $(hostname)-$$          — last resort, NOT durable across restarts. Kept
#                               deliberately: it leaves the no-config default
#                               unchanged, so two runners that BOTH fall through
#                               still get distinct ids rather than colliding on a
#                               shared per-host id (which would silently disable
#                               the one-writer lock between them).
#
# The value is sanitised (all control chars and all whitespace stripped, capped
# at 64 chars) to match what gate-tracked-edit.sh compares and prints.

if [ -z "${RUNNER_ID:-}" ]; then
  if [ -n "${CLAUDE_SESSION_ID:-}" ]; then
    RUNNER_ID="$CLAUDE_SESSION_ID"
  else
    _rid_file="${CLAUDE_CONFIG_DIR:-$HOME/.claude}/runner-id"
    # `-r` as well as `-f`/`-s`: a present-but-unreadable file (wrong perms from
    # a container image, a restored backup, a stray chmod) must degrade to the
    # fallback tier, never abort the SOURCING adapter under `set -euo pipefail`.
    # The `2>/dev/null || true` is belt-and-suspenders for the -r-check race:
    # an unreadable read yields empty, and the final `${RUNNER_ID:-…}` below
    # then supplies the fallback.
    if [ -f "$_rid_file" ] && [ -r "$_rid_file" ] && [ -s "$_rid_file" ]; then
      RUNNER_ID="$(tr -d '[:cntrl:]' <"$_rid_file" 2>/dev/null | tr -d '[:space:]' | cut -c1-64 || true)"
    fi
    unset _rid_file
  fi
fi

# Still empty (no explicit id, no session id, no/blank config file): fall back
# to the non-durable per-process id, so the value is never empty.
RUNNER_ID="${RUNNER_ID:-$(hostname)-$$}"
export RUNNER_ID

#!/usr/bin/env bash
# PreToolUse guard (Bash): refuse the merge-to-main action — `queue.sh integrate` —
# when the INSTALLED runtime is stale, i.e. `scripts/install.sh --check` exits
# non-zero.
#
# Why this exists: AB#620 established that the harness in effect is whatever the
# runtime projection (~/.claude symlinks) points at, and that a stale projection
# silently drains with retired agents, superseded hooks and already-fixed bugs. Its
# fix was skill PROSE (a step in /new-wi, /drain, /retro) — the weakest tier, which
# a session can simply skip. This gate makes the check ENFORCEABLE at the one
# irreversible governed action: nothing merges onto the default branch while the
# hooks/agents/skills actually in effect are out of sync with the repo. `--check` is
# pure by construction (scripts/install.sh) and touches nothing.
#
# Scope: the integrate (merge-to-main) call only — the irreversible step, and a rare
# one, so running `--check` here costs nothing on the hot path. It is NOT wired to
# claim_item: a claim is reversible (the item returns to New), and gating every claim
# would run --check constantly for far less benefit.
#
# PARSING: the whole command goes through hook_tokenize (lib.sh) exactly once —
# quote-aware, so `bash "scripts/forge/queue.sh" integrate` and
# `bash scripts/forge/queue.sh integrate` are recognised identically, and a mere
# mention of the word "integrate" in some other command's string argument is not.
# Each sub-command (split on && || ; | &) is judged on its own.
#
# Contract (Claude Code PreToolUse):
#   stdin  — {"tool_name":"Bash","tool_input":{"command":"…"},"cwd":"…"}
#   exit 0 — allow; exit 2 — deny, with the reason on stderr.
#
# Escape hatch: CLAUDE_GATE_OVERRIDE=1 allows — and records — the operation.

set -uo pipefail

HOOK_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck disable=SC1091  # sibling helper, resolved at runtime
. "$HOOK_DIR/lib.sh"

input="$(cat)"

hook_require_jq gate-runtime-currency || exit 0

cmd="$(hook_json_str "$input" '.tool_input.command')"
[ -n "$cmd" ] || exit 0

# The command runs in the Bash tool's live cwd (which a prior `cd` may have moved),
# carried as .cwd — not the hook process's own $PWD. Same reasoning as
# guard-default-branch.sh.
cwd="$(hook_json_str "$input" '.cwd')"
[ -n "$cwd" ] && [ -d "$cwd" ] || cwd="$PWD"

# Tokenize once and look for a `queue.sh` command token whose first POSITIONAL
# argument (flags skipped) is `integrate`, before any command separator. A token is
# a queue.sh invocation when its basename is queue.sh — covering an absolute path, a
# repo-relative path, or a bare name.
# hook_tokenize populates the global HOOK_TOKENS[] array (it does not print) —
# same consumption as guard-default-branch.sh.
hook_tokenize "$cmd"
tokens=( ${HOOK_TOKENS[@]+"${HOOK_TOKENS[@]}"} )

_is_integrate=0
_qtok=""
_n=${#tokens[@]}
_i=0
while [ "$_i" -lt "$_n" ]; do
  case "${tokens[$_i]}" in
    */queue.sh|queue.sh)
      _j=$((_i + 1))
      while [ "$_j" -lt "$_n" ]; do
        case "${tokens[$_j]}" in
          '&&'|'||'|';'|'|'|'&') break ;;   # end of this sub-command
          -*) _j=$((_j + 1)); continue ;;    # skip flags/options
          integrate) _is_integrate=1; _qtok="${tokens[$_i]}"; break ;;
          *) break ;;                         # first positional is not `integrate`
        esac
      done
      ;;
  esac
  [ "$_is_integrate" -eq 1 ] && break
  _i=$((_i + 1))
done

[ "$_is_integrate" -eq 1 ] || exit 0   # not a merge-to-main call — nothing to gate

# Resolve the repo whose queue.sh is ACTUALLY being run — from the queue.sh token's
# own directory, NOT the command's cwd. The gate's job is to check the runtime of the
# harness whose integrate is executing; keying on cwd would let a session whose cwd
# happens to sit in a hostile repo make THIS hook execute that repo's install.sh even
# when the integrate targets a trusted queue.sh elsewhere (AB#629 security review,
# Case B — the only new code-execution surface this gate could add). The token's dir
# is resolved against the command's cwd; a bare `queue.sh` (on PATH) falls back to cwd.
_qdir=""
case "$_qtok" in
  queue.sh) _qdir="$cwd" ;;
  /*)       _qdir="$(dirname -- "$_qtok")" ;;
  *)        _qdir="$cwd/$(dirname -- "$_qtok")" ;;
esac
top="$(git -C "$_qdir" rev-parse --show-toplevel 2>/dev/null)" || exit 0
[ -n "$top" ] || exit 0
# Only this harness has a projecting installer; elsewhere there is nothing to check.
[ -f "$top/scripts/install.sh" ] || exit 0

if bash "$top/scripts/install.sh" --check >/dev/null 2>&1; then
  exit 0
fi

reason="the installed runtime is STALE — 'scripts/install.sh --check' reports the projection is out of sync with the repo; refusing to merge onto the default branch until it is reconciled (AB#629)"
if [ "${CLAUDE_GATE_OVERRIDE:-}" = "1" ]; then
  hook_log_event override gate-runtime-currency "$top" "queue.sh integrate" "$reason" "$cmd"
  exit 0
fi
hook_log_event deny gate-runtime-currency "$top" "queue.sh integrate" "$reason" "$cmd"
cat >&2 <<EOF
BLOCKED: $reason

See what --check reports, then reconcile and retry:

  bash scripts/install.sh --check   # shows exactly what is out of sync
  bash scripts/install.sh           # re-projects hooks/agents/skills/settings
  bash scripts/install.sh --check   # expect exit 0

(--check also asserts a few non-projection invariants — e.g. secrets.env perms —
which install.sh will not fix; the first command tells you which it is.)

If the runtime genuinely IS current despite --check, re-run with an explicit,
recorded override:  CLAUDE_GATE_OVERRIDE=1
EOF
exit 2

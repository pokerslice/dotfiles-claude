#!/usr/bin/env bash
# PreToolUse gate (Edit|Write|MultiEdit): a protected path may only be modified
# while a work-item context is active for that project.
#
# Why this exists as code and not as prose: the rule "tracked, trust-boundary or
# production-shipping work goes through the governed process" has been written
# in the global instructions five times and broken five times, always with the
# same rationalization ("it's only a few lines", "I'm just finishing existing
# work"). Prose cannot enforce it, because the moment of violation is exactly
# the moment the prose is not being read. As a precondition on the edit itself
# the rule becomes unrationalizable: the edit either has a work-item context
# attached or it does not happen.
#
# Contract (Claude Code PreToolUse):
#   stdin  — {"tool_name":"Edit","tool_input":{"file_path":"…"}, …}
#   exit 0 — allow; exit 2 — deny, with the reason on stderr.
#
# Project declares its protected paths in <toplevel>/.claude/gate.json:
#   {"protected": ["home/**", "scripts/**", ".github/**"]}
# No gate.json (or an empty list) → the project is not gated at all.
#
# The work-item context is <toplevel>/.claude/wi-context.json:
#   {"id": "AB#500", "title": "…", "branch": "feat/…"}
# It is resolved from the EDITED FILE's toplevel, so it travels with the
# worktree: inheriting a half-finished worktree is a fresh checkpoint, not an
# inherited permission, and a marker in one project never authorizes an edit in
# another.
#
# Escape hatch: CLAUDE_GATE_OVERRIDE=1 allows the edit — and records it. An
# unlogged override would convert this gate back into prose within a week.
#
# FAILS OPEN on its own faults (unreadable/unparseable gate.json). A gate that
# fails closed on a typo bricks every session in the project, which guarantees
# it gets deleted. The fault is recorded instead.

set -uo pipefail

HOOK_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck disable=SC1091  # sibling helper, resolved at runtime
. "$HOOK_DIR/lib.sh"

input="$(cat)"

tool="$(hook_json_str "$input" '.tool_name')"
file="$(hook_json_str "$input" '.tool_input.file_path')"
[ -n "$file" ] || file="$(hook_json_str "$input" '.tool_input.path')"
[ -n "$file" ] || exit 0

abs="$(hook_abs_path "$file")" || exit 0
top="$(hook_git_toplevel "$abs")" || exit 0
[ -n "$top" ] || exit 0

gate="$top/.claude/gate.json"
[ -f "$gate" ] || exit 0

marker="$top/.claude/wi-context.json"
# The marker itself is never gated, or a project that protects '**' could never
# acquire the context that would let it be edited.
[ "$abs" != "$marker" ] || exit 0

rel="${abs#"$top"/}"
[ "$rel" != "$abs" ] || exit 0   # edited file lives outside the toplevel

if ! jq -e 'type == "object"' "$gate" >/dev/null 2>&1; then
  hook_log_event fault gate-tracked-edit "$top" "$rel" \
    "gate.json is not parseable JSON — failing open" "$tool"
  exit 0
fi

if ! jq -e 'has("protected") and (.protected | type == "array")' "$gate" >/dev/null 2>&1; then
  hook_log_event fault gate-tracked-edit "$top" "$rel" \
    "gate.json has no 'protected' array — failing open" "$tool"
  exit 0
fi

globs=()
while IFS= read -r g; do
  [ -n "$g" ] && globs+=("$g")
done < <(jq -r '.protected[] | select(type == "string")' "$gate" 2>/dev/null)

[ "${#globs[@]}" -gt 0 ] || exit 0
hook_path_matches "$rel" "${globs[@]}" || exit 0

# --- the path is protected from here down -----------------------------------

if [ -f "$marker" ] && jq -e 'type == "object" and (.id? | type == "string") and (.id | length > 0)' \
    "$marker" >/dev/null 2>&1; then
  exit 0
fi

if [ "${CLAUDE_GATE_OVERRIDE:-}" = "1" ]; then
  hook_log_event override gate-tracked-edit "$top" "$rel" \
    "protected path edited without a work-item context under CLAUDE_GATE_OVERRIDE=1" "$tool"
  exit 0
fi

if [ -f "$marker" ]; then
  why="$marker exists but is not a valid work-item context (needs a non-empty \"id\")"
else
  why="no work-item context is active for this project"
fi

hook_log_event deny gate-tracked-edit "$top" "$rel" "$why" "$tool"

cat >&2 <<EOF
BLOCKED: '$rel' is a protected path in $top, and $why.

Protected paths change only as part of tracked work. Diff size is not a reason
to skip that — "it's only a few lines" and "I'm just finishing existing work"
are the two rationalizations this gate exists to make impossible.

To obtain a work-item context, write the marker for the item you are draining
(id is required; title and branch are optional):

  $marker
  {"id": "AB#123", "title": "<story title>", "branch": "<branch>"}

The marker lives in THIS worktree and travels with it — inheriting a worktree
someone else started is a fresh checkpoint, not a waiver.

If this edit genuinely is not tracked work, re-run it with an explicit,
recorded override:  CLAUDE_GATE_OVERRIDE=1
EOF

exit 2

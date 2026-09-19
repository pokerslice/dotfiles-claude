#!/usr/bin/env bash
# SessionStart hook: one-line advisories about the state a session is starting
# in. Purely informational.
#
# It NEVER pulls, fetches, commits, or writes anything — a hook that mutates the
# repository before the operator has said a word is a hook that gets uninstalled
# after it first destroys something. It always exits 0, so a session can never
# fail to start because of it.
#
# Everything it reports is read from local state only (no network): whether the
# checkout is behind its already-fetched upstream, whether the tree is dirty,
# and whether the work-item marker gate-tracked-edit.sh looks for is missing or
# stale.

set -uo pipefail

HOOK_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck disable=SC1091  # sibling helper, resolved at runtime
. "$HOOK_DIR/lib.sh"

input="$(cat 2>/dev/null || true)"
cwd="$(hook_json_str "$input" '.cwd')"
[ -n "$cwd" ] && [ -d "$cwd" ] || cwd="$PWD"

top="$(git -C "$cwd" rev-parse --show-toplevel 2>/dev/null)" || exit 0
[ -n "$top" ] || exit 0

notes=()

branch="$(hook_current_branch "$top")" || branch=""
default="$(hook_default_branch "$top")" || default=""

if [ -n "$branch" ] && [ -n "$default" ] && [ "$branch" = "$default" ]; then
  notes+=("on '$branch', the default branch — commits here are refused by guard-default-branch.sh; branch before you start.")
fi

upstream="$(git -C "$top" rev-parse --abbrev-ref '@{upstream}' 2>/dev/null)" || upstream=""
if [ -n "$upstream" ]; then
  behind="$(git -C "$top" rev-list --count "HEAD..$upstream" 2>/dev/null)" || behind=""
  if [ -n "$behind" ] && [ "$behind" -gt 0 ] 2>/dev/null; then
    notes+=("$behind commit(s) behind $upstream (as of the last fetch) — consider updating before you start.")
  fi
fi

dirty="$(git -C "$top" status --porcelain 2>/dev/null | wc -l | tr -d ' ')"
if [ -n "$dirty" ] && [ "$dirty" -gt 0 ] 2>/dev/null; then
  notes+=("working tree is dirty ($dirty changed path(s)) — this is someone else's unfinished work until you have confirmed it is yours.")
fi

gate="$top/.claude/gate.json"
marker="$top/.claude/wi-context.json"
if [ -f "$gate" ]; then
  if [ ! -f "$marker" ]; then
    notes+=("no .claude/wi-context.json — edits to this project's protected paths will be denied until you record the work item you are draining.")
  elif ! jq -e 'type == "object" and (.id? | type == "string") and (.id | length > 0)' "$marker" >/dev/null 2>&1; then
    notes+=(".claude/wi-context.json is present but has no work-item id — protected-path edits will be denied.")
  else
    wi_id="$(jq -r '.id' "$marker" 2>/dev/null)"
    wi_branch="$(jq -r '.branch // empty' "$marker" 2>/dev/null)"
    if [ -n "$wi_branch" ] && [ -n "$branch" ] && [ "$wi_branch" != "$branch" ]; then
      notes+=("work-item context $wi_id was recorded for branch '$wi_branch' but this checkout is on '$branch' — stale marker; confirm what you are draining.")
    else
      notes+=("work-item context: $wi_id (inheriting a worktree is a fresh checkpoint — confirm this is still the item you are draining).")
    fi
  fi
fi

if [ "${#notes[@]}" -gt 0 ]; then
  printf 'session-context (%s):\n' "$top"
  printf -- '- %s\n' "${notes[@]}"
fi

exit 0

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

# Without jq nothing below can read its inputs, and — far more importantly —
# neither gate runs at all. Say so and stop; never imply enforcement is active.
if ! type -P jq >/dev/null 2>&1; then  # the binary, not the neutral function (AB#1054)
  echo "session-context: jq is not on PATH — the tracked-edit gate and the default-branch guard are INERT this session." >&2
  exit 0
fi

cwd="$(hook_json_str "$input" '.cwd')"
[ -n "$cwd" ] && [ -d "$cwd" ] || cwd="$PWD"

top="$(git -C "$cwd" rev-parse --show-toplevel 2>/dev/null)" || exit 0
[ -n "$top" ] || exit 0

notes=()

# An overridden gate is a gate that is not running. Announcing it FIRST, and
# withholding every note that would otherwise assert enforcement, is the whole
# point: a session that believes it is protected while it is not is worse off
# than one that knows it is unprotected.
override=0
if [ "${CLAUDE_GATE_OVERRIDE:-}" = "1" ]; then
  override=1
  notes+=("CLAUDE_GATE_OVERRIDE=1 is set — tracked-edit gate and default-branch guard are BYPASSED this session; bypasses are recorded in ~/.claude/gate-log.jsonl.")
fi

branch="$(hook_current_branch "$top")" || branch=""
default="$(hook_default_branch "$top")" || default=""

if [ -n "$branch" ] && [ -n "$default" ] && [ "$branch" = "$default" ] && [ "$override" -eq 0 ]; then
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
    [ "$override" -eq 1 ] || \
      notes+=("no .claude/wi-context.json — edits to this project's protected paths will be denied until you record the work item you are draining.")
  elif ! jq -e 'type == "object" and (.id? | type == "string") and (.id | length > 0)' "$marker" >/dev/null 2>&1; then
    [ "$override" -eq 1 ] || \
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

# An overridden gate that is bypassed on purpose is announced above. A gate
# that silently fails to WIRE at all is a different, worse failure: Claude
# Code treats any non-2 hook exit as non-blocking, so a hook whose command
# does not resolve to an executable -- wrong path, chmod -x'd away, or a
# "$HOME/..." path install.sh absolutized against a HOME that has since
# moved -- fails OPEN and SILENTLY. There is no error, no block, nothing in
# the transcript. Nothing in-repo can repair that hook from here; all this
# can do is make the breakage loud at the very first prompt of the next
# session, alongside install.sh --check drift.
settings_file="${CLAUDE_CONFIG_DIR:-$HOME/.claude}/settings.json"
if [ -f "$settings_file" ]; then
  broken=()
  while IFS= read -r cmd; do
    [ -n "$cmd" ] || continue
    exe="${cmd%% *}"
    # Path-spelling variants: the literal, un-rendered "$HOME/..." spelling
    # (the source files keep it that way on purpose -- see settings.base.json)
    # and "~/..." both expand against the REAL, current $HOME. An already-
    # absolutized path (what install.sh normally renders) is left exactly as
    # written -- re-expanding it against today's $HOME would hide the one case
    # this exists to catch: a HOME that has moved since install, leaving a
    # stale absolute path that used to resolve and silently does not anymore.
    # shellcheck disable=SC2088  # both patterns below match a LITERAL
    # leading "$HOME/" or "~/", then expand it by hand against the real,
    # current $HOME on the right-hand side — shell expansion of the pattern
    # itself would defeat the point (see the HOME-moved comment above).
    case "$exe" in
      "\$HOME/"*) exe="$HOME/${exe#\$HOME/}" ;;
      "~/"*) exe="$HOME/${exe#\~/}" ;;
    esac
    case "$exe" in
      /*)
        [ -f "$exe" ] && [ -x "$exe" ] && continue
        ;;
      *)
        command -v "$exe" >/dev/null 2>&1 && continue
        ;;
    esac
    broken+=("$cmd")
  done < <(jq -r '.hooks[]?[]?.hooks[]?.command // empty' "$settings_file" 2>/dev/null | sort -u)

  if [ "${#broken[@]}" -gt 0 ]; then
    notes+=("!!! HOOK WIRING BROKEN !!! ${#broken[@]} wired hook command(s) in $settings_file do NOT resolve to an executable in this environment -- they fail OPEN and SILENTLY (no error, no block, no log entry). Fix the path or restore +x, then start a new session:")
    for b in ${broken[@]+"${broken[@]}"}; do
      notes+=("    -> $b")
    done
  fi
fi

if [ "${#notes[@]}" -gt 0 ]; then
  printf 'session-context (%s):\n' "$top"
  printf -- '- %s\n' "${notes[@]}"
fi

exit 0

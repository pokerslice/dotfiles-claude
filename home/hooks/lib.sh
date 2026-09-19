#!/usr/bin/env bash
# Shared helpers for the governance hooks in this directory.
#
# Sourced, not executed (running it is a harmless no-op, which keeps the
# "every hook is executable" invariant in scripts/validate-config.sh simple).
#
# Design rules every helper here obeys:
#   * Never abort the caller. A hook that crashes on its own helper is a hook
#     that wedges every session, so helpers return non-zero instead of exiting
#     and swallow tool errors.
#   * Never let bookkeeping change a decision. hook_log_event always returns 0.

# Extract one field from a JSON document. Prints nothing (and still returns 0)
# when the document is unparseable or the field is absent, so callers can treat
# "missing" and "malformed" alike where that is the right behaviour.
hook_json_str() {
  printf '%s' "$1" | jq -r "$2 // empty" 2>/dev/null || true
}

# Absolutise a path WITHOUT requiring it to exist — a Write hook fires before
# the file (or its parent directories) exist. Resolves the deepest existing
# ancestor physically so that /tmp/x and /private/tmp/x compare equal on macOS.
hook_abs_path() {
  local p="$1" d b
  [ -n "$p" ] || return 1
  case "$p" in
    /*) ;;
    *) p="$PWD/$p" ;;
  esac
  d="$(dirname -- "$p")"
  b="$(basename -- "$p")"
  while [ ! -d "$d" ]; do
    case "$d" in
      /|.) break ;;
    esac
    b="$(basename -- "$d")/$b"
    d="$(dirname -- "$d")"
  done
  [ -d "$d" ] || return 1
  d="$(cd -P -- "$d" 2>/dev/null && pwd)" || return 1
  printf '%s/%s' "${d%/}" "$b"
}

# The git toplevel that OWNS a path. In a linked worktree this is the worktree
# root, not the main checkout — which is the whole point: the work-item marker
# travels with the worktree, so inheriting someone else's worktree is a fresh
# checkpoint rather than an inherited permission.
hook_git_toplevel() {
  local p="$1" d
  [ -n "$p" ] || return 1
  d="$(dirname -- "$p")"
  while [ ! -d "$d" ]; do
    case "$d" in
      /|.) break ;;
    esac
    d="$(dirname -- "$d")"
  done
  [ -d "$d" ] || return 1
  d="$(cd -P -- "$d" 2>/dev/null && pwd)" || return 1
  git -C "$d" rev-parse --show-toplevel 2>/dev/null
}

# Translate a gitignore-style glob into an ERE anchored at both ends.
#   *   → one path segment, no '/'
#   **  → any number of segments
#   /**/ → any number of segments INCLUDING none ('a/**/b' matches 'a/b')
# Doing this explicitly matters: bash's own [[ $p == $glob ]] lets a bare '*'
# cross '/' boundaries, which would silently over-protect.
hook_glob_to_regex() {
  local glob="$1" out="" i ch nxt
  for (( i = 0; i < ${#glob}; i++ )); do
    ch="${glob:i:1}"
    nxt="${glob:i+1:1}"
    case "$ch" in
      '*')
        if [ "$nxt" = '*' ]; then
          i=$((i + 1))
          if [ "${glob:i+1:1}" = '/' ]; then
            i=$((i + 1))
            out+='(.*/)?'
          else
            out+='.*'
          fi
        else
          out+='[^/]*'
        fi
        ;;
      '?') out+='[^/]' ;;
      '.'|'+'|'('|')'|'['|']'|'{'|'}'|'^'|'$'|'|'|\\) out+="\\$ch" ;;
      *) out+="$ch" ;;
    esac
  done
  printf '^%s$' "$out"
}

# hook_path_matches <relative-path> <glob>...
hook_path_matches() {
  local rel="$1" g re
  shift
  for g in "$@"; do
    [ -n "$g" ] || continue
    re="$(hook_glob_to_regex "$g")"
    if [[ "$rel" =~ $re ]]; then
      return 0
    fi
  done
  return 1
}

# The default branch OF THIS REPOSITORY. Never hard-coded: a repo whose trunk
# is called 'trunk', 'release' or 'develop' is protected exactly like one
# called 'main'. Returns non-zero when the default genuinely cannot be
# determined, and callers then allow — guessing would deny legitimate work.
hook_default_branch() {
  local d="$1" b
  b="$(git -C "$d" symbolic-ref --quiet --short refs/remotes/origin/HEAD 2>/dev/null)" || true
  if [ -n "$b" ]; then
    printf '%s' "${b#origin/}"
    return 0
  fi
  b="$(git -C "$d" config --get init.defaultBranch 2>/dev/null)" || true
  if [ -n "$b" ]; then
    printf '%s' "$b"
    return 0
  fi
  return 1
}

# The checked-out branch, or non-zero when HEAD is detached. symbolic-ref (not
# rev-parse) so an unborn branch — a fresh `git init` with no commit yet — still
# reports its name.
hook_current_branch() {
  git -C "$1" symbolic-ref --quiet --short HEAD 2>/dev/null
}

# Append one gate-evidence record. Denials, overrides and faults only — routine
# allowances are deliberately NOT recorded, or the log's signal (where is the
# governed process fighting the work?) drowns in noise.
#
# hook_log_event <deny|override|fault> <hook> <project> <path> <reason> [detail]
#
# ALWAYS returns 0, and every failure mode is swallowed: the evidence log is
# bookkeeping, and bookkeeping must never be able to change a gate decision.
hook_log_event() {
  local event="$1" hook="$2" project="$3" path="$4" reason="$5" detail="${6:-}"
  local log dir line
  [ -n "${HOME:-}" ] || return 0
  log="$HOME/.claude/gate-log.jsonl"
  dir="$(dirname -- "$log")"
  line="$(jq -nc \
    --arg ts "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
    --arg event "$event" \
    --arg hook "$hook" \
    --arg project "$project" \
    --arg path "$path" \
    --arg reason "$reason" \
    --arg detail "$detail" \
    '{ts:$ts, event:$event, hook:$hook, project:$project, path:$path, reason:$reason, detail:$detail}
     | if .detail == "" then del(.detail) else . end' 2>/dev/null)" || return 0
  [ -n "$line" ] || return 0
  { mkdir -p "$dir" && printf '%s\n' "$line" >>"$log"; } 2>/dev/null || true
  return 0
}

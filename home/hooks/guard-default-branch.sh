#!/usr/bin/env bash
# PreToolUse guard (Bash): refuse to commit to, or push to, a repository's
# DEFAULT branch.
#
# Why here and not only on the remote: remote branch protection catches the
# push, but only after a session has built local history on the wrong branch,
# which is expensive to unwind mid-drain. Refusing at the moment of the commit
# keeps every change on a branch that can become a reviewable proposal — the
# precondition for independent review meaning anything.
#
# The default branch is resolved PER REPOSITORY (origin/HEAD, then
# init.defaultBranch). A repo whose trunk is 'trunk', 'develop' or 'release' is
# protected exactly like one called 'main'; nothing here hard-codes a name.
# When the default genuinely cannot be determined, the command is allowed —
# guessing would deny legitimate work in repos that have no remote.
#
# Read-only git (status, log, diff, show, branch, fetch, …) is never denied, and
# neither is a non-git command that merely mentions "git commit" in a string:
# each shell segment is judged by its own leading token.
#
# Contract (Claude Code PreToolUse):
#   stdin  — {"tool_name":"Bash","tool_input":{"command":"…"}}
#   exit 0 — allow; exit 2 — deny, with the reason on stderr.
#
# Escape hatch: CLAUDE_GATE_OVERRIDE=1 allows — and records — the operation.

set -uo pipefail

HOOK_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck disable=SC1091  # sibling helper, resolved at runtime
. "$HOOK_DIR/lib.sh"

input="$(cat)"
cmd="$(hook_json_str "$input" '.tool_input.command')"
[ -n "$cmd" ] || exit 0

deny() {
  local top="$1" reason="$2" advice="$3"
  if [ "${CLAUDE_GATE_OVERRIDE:-}" = "1" ]; then
    hook_log_event override guard-default-branch "$top" "$branch" "$reason" "$cmd"
    return 0
  fi
  hook_log_event deny guard-default-branch "$top" "$branch" "$reason" "$cmd"
  printf 'BLOCKED: %s\n\n%s\n' "$reason" "$advice" >&2
  exit 2
}

# Destination ref of a push refspec: '+src:dst' → dst, 'name' → name,
# ':name' (delete) → name. 'HEAD' resolves to the checked-out branch.
refspec_dst() {
  local r="${1#+}" dst
  if [[ "$r" == *:* ]]; then
    dst="${r##*:}"
  else
    dst="$r"
  fi
  dst="${dst#refs/heads/}"
  if [ "$dst" = "HEAD" ]; then
    dst="$branch"
  fi
  printf '%s' "$dst"
}

# Split the command into shell segments so only a segment that actually STARTS
# with git is judged. Order matters: && before &, || before |.
normalized="${cmd//&&/$'\n'}"
normalized="${normalized//||/$'\n'}"
normalized="${normalized//;/$'\n'}"
normalized="${normalized//|/$'\n'}"
normalized="${normalized//&/$'\n'}"

cwd="$PWD"
branch=""
declare -A assumed=()

while IFS= read -r segment; do
  [ -n "${segment//[[:space:]]/}" ] || continue
  read -r -a words <<<"$segment"
  [ "${#words[@]}" -gt 0 ] || continue

  # Skip leading environment assignments and transparent wrappers.
  i=0
  while [ "$i" -lt "${#words[@]}" ]; do
    case "${words[i]}" in
      *=*|env|command|nohup|time) i=$((i + 1)) ;;
      *) break ;;
    esac
  done
  [ "$i" -lt "${#words[@]}" ] || continue

  leader="$(basename -- "${words[i]}")"

  # Track `cd` so a `cd other-repo && git commit` is judged against the repo it
  # would actually commit in.
  if [ "$leader" = "cd" ]; then
    target="${words[i + 1]:-}"
    target="${target%\"}"; target="${target#\"}"
    target="${target%\'}"; target="${target#\'}"
    case "$target" in
      ''|-|~*|'$'*) continue ;;
      /*) : ;;
      *) target="$cwd/$target" ;;
    esac
    if [ -d "$target" ]; then
      cwd="$(cd -P -- "$target" 2>/dev/null && pwd)" || true
    fi
    continue
  fi

  [ "$leader" = "git" ] || continue

  # Consume git's global options to find the subcommand (and any -C dir).
  gitdir="$cwd"
  sub=""
  j=$((i + 1))
  while [ "$j" -lt "${#words[@]}" ]; do
    case "${words[j]}" in
      -C)
        target="${words[j + 1]:-}"
        case "$target" in
          /*) : ;;
          '') target="$gitdir" ;;
          *) target="$gitdir/$target" ;;
        esac
        [ -d "$target" ] && gitdir="$target"
        j=$((j + 2))
        ;;
      -c|--git-dir|--work-tree|--namespace|--exec-path) j=$((j + 2)) ;;
      -*) j=$((j + 1)) ;;
      *) sub="${words[j]}"; j=$((j + 1)); break ;;
    esac
  done
  [ -n "$sub" ] || continue
  case "$sub" in
    commit|push|switch|checkout) ;;
    *) continue ;;
  esac

  top="$(git -C "$gitdir" rev-parse --show-toplevel 2>/dev/null)" || continue
  [ -n "$top" ] || continue

  args=()
  while [ "$j" -lt "${#words[@]}" ]; do
    args+=("${words[j]}")
    j=$((j + 1))
  done

  # A hook runs BEFORE the command, so `git switch trunk && git commit` would
  # otherwise be judged against the branch the checkout is on now rather than
  # the one it is about to be on. Remember the branch a switch/checkout earlier
  # in the same command would leave us on.
  if [ "$sub" = "switch" ] || [ "$sub" = "checkout" ]; then
    for w in "${args[@]}"; do
      [ "$w" = "--" ] && break
      case "$w" in
        -*) continue ;;
      esac
      assumed["$top"]="$w"
      break
    done
    continue
  fi

  default="$(hook_default_branch "$top")" || continue
  [ -n "$default" ] || continue
  branch="${assumed["$top"]:-}"
  if [ -z "$branch" ]; then
    branch="$(hook_current_branch "$top")" || continue   # detached HEAD → allow
  fi
  [ -n "$branch" ] || continue

  if [ "$sub" = "commit" ]; then
    if [ "$branch" = "$default" ]; then
      deny "$top" \
        "refusing to commit on '$branch', the default branch of $top" \
        "Create a branch first, then commit there:
  git -C $top switch -c type/short-description
Every change belongs on a branch that can become a reviewable proposal."
    fi
    continue
  fi

  # push
  push_everything=0
  positional=()
  for w in "${args[@]}"; do
    case "$w" in
      --all|--mirror) push_everything=1 ;;
      -*) : ;;
      *) positional+=("$w") ;;
    esac
  done

  if [ "$push_everything" -eq 1 ]; then
    deny "$top" \
      "refusing 'git push --all/--mirror' in $top: it would push '$default', the default branch" \
      "Push the single branch you are working on instead:
  git -C $top push -u origin $branch"
  fi

  refspecs=()
  if [ "${#positional[@]}" -gt 1 ]; then
    refspecs=("${positional[@]:1}")
  fi

  if [ "${#refspecs[@]}" -eq 0 ]; then
    # No refspec: git pushes the current branch to its counterpart.
    if [ "$branch" = "$default" ]; then
      deny "$top" \
        "refusing to push '$branch', the default branch of $top" \
        "Move the work onto a branch and open a pull request:
  git -C $top switch -c type/short-description && git -C $top push -u origin HEAD"
    fi
    continue
  fi

  for r in "${refspecs[@]}"; do
    dst="$(refspec_dst "$r")"
    [ -n "$dst" ] || continue
    if [ "$dst" = "$default" ]; then
      deny "$top" \
        "refusing to push to '$default', the default branch of $top (refspec '$r')" \
        "Push your own branch and let a pull request carry it to '$default':
  git -C $top push -u origin $branch"
    fi
  done
done <<<"$normalized"

exit 0

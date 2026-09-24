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
# each command in the line is judged by its own leading token.
#
# PARSING: the whole command goes through hook_tokenize (lib.sh) exactly once —
# quote-aware, backslash-aware, quote-removing, and emitting `&&`/`||`/`;`/`|`/
# `&` as their own tokens. Nothing here splits a string on whitespace, and
# nothing here unquotes a token by hand. Four review rounds found four separate
# bypasses of the old whitespace splitting (quoted env value, escaped env value,
# quoted `-C` path, quoted `cd` path), all with the same shape: the leading
# token was a fragment, so the command was never recognised as git and the
# entire line was skipped, unlogged. One scanner, used everywhere, is the fix
# for the class rather than for its instances.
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

hook_require_jq guard-default-branch || exit 0

cmd="$(hook_json_str "$input" '.tool_input.command')"
[ -n "$cmd" ] || exit 0

# The hook process's OWN cwd is not necessarily where the command is about to
# run: Claude Code spawns each hook fresh, while the Bash tool's shell -- and
# any `cd` an earlier command left it on -- persists across the session. The
# hook payload carries that live cwd as `.cwd` (the same field session-context.sh
# already reads, for the same reason); trusting $PWD instead judges the
# command against the wrong repository whenever the two have diverged, and it
# is wrong in the SAME direction every time: it blames whatever repo happened
# to spawn the hook -- default branch and all -- for a commit that actually
# lands somewhere else entirely.
cwd="$(hook_json_str "$input" '.cwd')"
[ -n "$cwd" ] && [ -d "$cwd" ] || cwd="$PWD"
branch=""
# The branch an earlier `git switch`/`checkout` on this same line would leave us
# on, and the toplevel it applies to. Deliberately two scalars rather than an
# associative array: `declare -A` is bash 4+, and on macOS's /bin/bash 3.2 it
# aborts the hook — which fails OPEN and silently. A line that switches branches
# in two different repositories keeps only the later one; that degrades to
# judging the earlier repo by its real branch, which is the safe direction.
assumed_top=""
assumed_branch=""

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
# ':name' (delete) → name. 'HEAD' resolves to the checked-out branch. The token
# arrives quote-removed, so `"trunk"`, `'HEAD:trunk'` and `tr"unk"` are already
# the same string by the time they get here.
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

# Resolve a directory argument against a base, keeping the base if it does not
# name a real directory.
resolve_dir() {
  local base="$1" d="$2"
  if [ -z "$d" ]; then printf '%s' "$base"; return 0; fi
  case "$d" in
    /*) ;;
    *) d="$base/$d" ;;
  esac
  if [ -d "$d" ]; then printf '%s' "$d"; else printf '%s' "$base"; fi
}

# `--git-dir=…/.git` names the repository; the work tree is its parent. Same
# code path as -C once resolved, which is why it is handled at all: a guard that
# understands `git -C X commit` but not `git --git-dir=X/.git commit` is a guard
# with a documented hole.
worktree_of_gitdir() {
  local base="$1" d="$2"
  case "$d" in
    */.git) d="${d%/.git}" ;;
  esac
  resolve_dir "$base" "$d"
}

# Is this token a redirection (`>`, `2>`, `<`, `2>&1`, `>out`, …)? A redirection
# may legally sit before the command name (`>out git commit`) or between git and
# its subcommand, so it is skipped in both places rather than mistaken for one.
is_redirect() {
  case "$1" in
    '>'*|'<'*|[0-9]'>'*|[0-9]'<'*) return 0 ;;
  esac
  return 1
}

# Does a redirection token carry its target, or is the target the NEXT token?
redirect_takes_next() {
  local t="$1"
  t="${t#[0-9]}"
  t="${t#[<>]}"
  t="${t#[<>]}"
  t="${t#&}"
  [ -z "$t" ]
}

judge_command() {
  local -a words=()
  words=( "$@" )
  local n=${#words[@]}
  local i=0 leader gitdir sub j w target top default dst r
  local -a args=()
  local creates positionals push_everything
  local -a positional=()
  local -a refspecs=()

  [ "$n" -gt 0 ] || return 0

  # Leading environment assignments, transparent wrappers and redirections sit
  # in front of the command name without changing what is being run.
  while [ "$i" -lt "$n" ]; do
    w="${words[i]}"
    case "$w" in
      [A-Za-z_]*=*) i=$((i + 1)); continue ;;
      env|command|nohup|time) i=$((i + 1)); continue ;;
    esac
    if is_redirect "$w"; then
      if redirect_takes_next "$w"; then i=$((i + 2)); else i=$((i + 1)); fi
      continue
    fi
    break
  done
  [ "$i" -lt "$n" ] || return 0

  # Same answer as `basename -- "$w"` for a command name, without the fork. One
  # fork per command sounds free until a 2300-line heredoc is 2301 commands and
  # the forks alone cost 4.7s of a session's time.
  leader="${words[i]##*/}"

  # Track `cd` so a `cd other-repo && git commit` is judged against the repo it
  # would actually commit in.
  if [ "$leader" = "cd" ]; then
    target="${words[i + 1]:-}"
    case "$target" in
      ''|-|~*|'$'*) return 0 ;;
      /*) : ;;
      *) target="$cwd/$target" ;;
    esac
    if [ -d "$target" ]; then
      cwd="$(cd -P -- "$target" 2>/dev/null && pwd)" || true
    fi
    return 0
  fi

  [ "$leader" = "git" ] || return 0

  # Consume git's global options to find the subcommand and the repository it
  # would act on.
  gitdir="$cwd"
  sub=""
  j=$((i + 1))
  while [ "$j" -lt "$n" ]; do
    w="${words[j]}"
    case "$w" in
      -C) gitdir="$(resolve_dir "$gitdir" "${words[j + 1]:-}")"; j=$((j + 2)); continue ;;
      --git-dir=*) gitdir="$(worktree_of_gitdir "$gitdir" "${w#--git-dir=}")"; j=$((j + 1)); continue ;;
      --git-dir) gitdir="$(worktree_of_gitdir "$gitdir" "${words[j + 1]:-}")"; j=$((j + 2)); continue ;;
      --work-tree=*) gitdir="$(resolve_dir "$gitdir" "${w#--work-tree=}")"; j=$((j + 1)); continue ;;
      --work-tree) gitdir="$(resolve_dir "$gitdir" "${words[j + 1]:-}")"; j=$((j + 2)); continue ;;
      -c|--namespace|--exec-path) j=$((j + 2)); continue ;;
    esac
    if is_redirect "$w"; then
      if redirect_takes_next "$w"; then j=$((j + 2)); else j=$((j + 1)); fi
      continue
    fi
    case "$w" in
      -*) j=$((j + 1)); continue ;;
      *) sub="$w"; j=$((j + 1)); break ;;
    esac
  done
  [ -n "$sub" ] || return 0
  case "$sub" in
    commit|push|switch|checkout) ;;
    *) return 0 ;;
  esac

  top="$(git -C "$gitdir" rev-parse --show-toplevel 2>/dev/null)" || return 0
  [ -n "$top" ] || return 0

  while [ "$j" -lt "$n" ]; do
    args+=("${words[j]}")
    j=$((j + 1))
  done

  # A hook runs BEFORE the command, so `git switch trunk && git commit` would
  # otherwise be judged against the branch the checkout is on now rather than
  # the one it is about to be on. Remember the branch a switch/checkout earlier
  # on the same line would leave us on.
  #
  # `git checkout` in its RESTORE form is not a branch switch — it rewrites file
  # content and leaves HEAD alone. Treating it as a switch denied a perfectly
  # legal commit on a feature branch, which is the expensive kind of false
  # positive: it teaches people to disable the guard. Two restore shapes, both
  # verified against git 2.50.1:
  #   git checkout <ref> -- <path>   an explicit pathspec separator
  #   git checkout <ref> <path>      no separator, and it still only restores —
  #                                  a branch switch takes exactly ONE positional
  #                                  ref, so a second positional means restore.
  # -b/-B/-c/-C create a branch, so their extra positional is a start-point and
  # the command is unambiguously a switch. `git switch` has no pathspec form and
  # is unaffected by either rule.
  if [ "$sub" = "switch" ] || [ "$sub" = "checkout" ]; then
    creates=0
    for w in ${args[@]+"${args[@]}"}; do
      case "$w" in
        -b|-B|-c|-C) creates=1 ;;
      esac
    done
    if [ "$sub" = "checkout" ] && [ "$creates" -eq 0 ]; then
      positionals=0
      for w in ${args[@]+"${args[@]}"}; do
        [ "$w" = "--" ] && return 0
        case "$w" in
          -*) continue ;;
        esac
        positionals=$((positionals + 1))
      done
      [ "$positionals" -le 1 ] || return 0
    fi
    for w in ${args[@]+"${args[@]}"}; do
      case "$w" in
        -*) continue ;;
      esac
      assumed_top="$top"
      assumed_branch="$w"
      break
    done
    return 0
  fi

  default="$(hook_default_branch "$top")" || return 0
  [ -n "$default" ] || return 0
  branch=""
  if [ -n "$assumed_top" ] && [ "$assumed_top" = "$top" ]; then
    branch="$assumed_branch"
  fi
  if [ -z "$branch" ]; then
    branch="$(hook_current_branch "$top")" || return 0   # detached HEAD → allow
  fi
  [ -n "$branch" ] || return 0

  if [ "$sub" = "commit" ]; then
    if [ "$branch" = "$default" ]; then
      deny "$top" \
        "refusing to commit on '$branch', the default branch of $top" \
        "Create a branch first, then commit there:
  git -C $top switch -c type/short-description
Every change belongs on a branch that can become a reviewable proposal."
    fi
    return 0
  fi

  # push
  push_everything=0
  for w in ${args[@]+"${args[@]}"}; do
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
    return 0
  fi

  for r in ${refspecs[@]+"${refspecs[@]}"}; do
    dst="$(refspec_dst "$r")"
    [ -n "$dst" ] || continue
    if [ "$dst" = "$default" ]; then
      deny "$top" \
        "refusing to push to '$default', the default branch of $top (refspec '$r')" \
        "Push your own branch and let a pull request carry it to '$default':
  git -C $top push -u origin $branch"
    fi
  done
  return 0
}

# O(n) prefilter: a command that cannot possibly run git never gets scanned.
#
# The only thing this guard can deny is `git commit` or `git push`, so a command
# whose text cannot assemble the token `git` is decidable without parsing it.
# Without a quote or a backslash there is no way to build that token except from
# the literal bytes g-i-t, so the presence of any of those four byte classes is
# a sound over-approximation — it can only cause extra scanning, never a miss.
# The adversarial forms are all covered because every one of them needs a quote
# or a backslash to exist at all: gi\t, gi""t, gi''t, g"i"t (all pinned by test).
#
# This is what keeps the residual superlinear scan off the common path: a large
# heredoc write, the shape that hurt, exits here in microseconds.
case "$cmd" in
  *git*|*\\*|*\"*|*\'*) ;;
  *) exit 0 ;;
esac

# One scan of the whole line; operator tokens are the command boundaries.
hook_tokenize "$cmd"
all=( ${HOOK_TOKENS[@]+"${HOOK_TOKENS[@]}"} )
segment=()
for (( k = 0; k < ${#all[@]}; k++ )); do
  case "${all[k]}" in
    '&&'|'||'|';'|'|'|'&')
      if [ "${#segment[@]}" -gt 0 ]; then
        judge_command ${segment[@]+"${segment[@]}"}
      fi
      segment=()
      ;;
    *) segment+=("${all[k]}") ;;
  esac
done
if [ "${#segment[@]}" -gt 0 ]; then
  judge_command ${segment[@]+"${segment[@]}"}
fi

exit 0

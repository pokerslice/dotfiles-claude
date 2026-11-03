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
# VARIABLES: nothing is expanded. A `-C "$NAME"` is looked up against a literal
# `NAME=/absolute/path` assignment made earlier on the same line, but only in
# the one allowlisted shape spelled out above resolve_use/note_segment; anything
# else stays unresolved and is judged exactly as before (AB#870, REQ-871). The
# lookup trusts the shell to start the command without state the hook cannot
# see (a function named git, a DEBUG trap, an attribute on NAME); see there.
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

# --- `git -C "$VAR"` after a literal assignment on the same line (AB#870) ----
#
# An agent that names its worktree once — `WT=/abs/worktree; git -C "$WT" add
# -A && git -C "$WT" commit …` — was judged against the session's cwd, because
# the hook cannot expand a variable. On a checkout sitting on the default branch
# that refused a commit landing on a feature branch. The hook still EXPANDS
# nothing; it only LOOKS UP, and only in one narrow shape (an ALLOWLIST — round
# 1 tried to enumerate what could change the variable, and every enumeration
# missed a spelling):
#
#   NAME=/absolute/path          a segment of exactly that one plain assignment,
#                                at the start of the line or after `;`/newline,
#                                followed by `;`, `&&` or a newline
#   git … ; git … && git …       then ONLY segments whose command word is
#                                exactly `git` (no prefix assignment, wrapper or
#                                redirection before it), joined by `;`, `&&` or
#                                a newline, that never mention NAME except as
#                                the exact -C argument
#   git -C "$NAME" …             the use: `$NAME` or `${NAME}`, bare or in
#                                double quotes, as the argument of -C
#
# Every segment BEFORE the assignment must itself be a plain assignment or a
# plain `git` segment, and none of them may mention NAME other than by assigning
# it (an earlier `readonly NAME` or `typeset -i NAME` would make the later
# assignment fail or change its value). Every word of every one of those
# segments must be spelled so that this hook's tokenizer and the shell agree on
# where it ends and what it does: no assigning, arithmetic or indirect expansion
# (`${…}` other than a plain `${NAME}`, `$((`, `$[`), no backslash, no comment,
# heredoc or process substitution, no unquoted parenthesis. A command
# substitution in an argument (a commit message from `$(…)`, including the
# `"$(cat <<'EOF' … EOF)"` heredoc form) is accepted when its spelling is fully
# validated, because it runs in a subshell and cannot change NAME. The value
# itself must be a plain absolute path (^/[A-Za-z0-9._/+@,-]*$) spelled with no
# backslash. Anything else anywhere in that span leaves -C unresolved, and an
# unresolved -C keeps the old behaviour: resolve_dir falls back to the cwd.
#
# What this does NOT see, and so does not claim: state the shell already had
# before the command started — a shell function or alias named `git`, a DEBUG
# trap, or an attribute on NAME (readonly, integer, case-folding) set by the
# profile or an earlier Bash call. Under that state the shell's value can differ
# from the literal one. Within the command itself, a mistake here is a missed
# resolution rather than a new allowance only for the spellings this
# allowlist admits; it is not a general shell parser.
#
# DEFERRED: AB#880 — cd "$VAR" resolution (the cd branch in judge_command)
# DEFERRED: AB#879 — env -C leader (the wrapper skip in judge_command)

# Resolution is attempted only on a line within both budgets; past either, no
# -C resolves at all and the line costs what it cost before AB#870. Without the
# bound a crafted line (thousands of `V=/x;` segments ahead of the use) could
# push the hook past its timeout, and a killed hook fails OPEN (SR-1/F7).
RES_MAX_BYTES=16384
RES_MAX_TOKENS=2048

NL=$'\n'
# 1 once the line holds anything outside the allowlist; nothing resolves after.
res_frozen=0
# The single live candidate: the latest plain NAME=/abs assignment segment that
# only allowlisted `git` segments have followed. Empty when there is none.
cand_name=""
cand_value=""
# Length of $seen when the candidate was assigned, and the cached verdict of
# the earlier-mention check ("" = not yet run, 0 = clean, 1 = mentioned).
cand_seen=0
cand_early=""
# The words of every allowlisted segment so far (assignment VALUES, all words of
# git segments), so an earlier mention of NAME can be found. Bounded by the
# budget above, so it cannot grow without limit (CR8).
seen=""
# Index in all[] of the first word of the segment being judged.
seg_base=0
# Set by resolve_use (a global rather than stdout, so no subshell per -C: CR6).
RES=""

# Raw spellings are read through a window that only moves forward, so reading
# each word's spelling costs O(window) rather than a copy of the whole command
# per word (SR-1). RAW receives the bytes.
RAW=""
RAW_WIN=4096
raw_win=""
raw_wbase=-1
raw_at() {
  local LC_ALL=C off="$1" len="$2"
  if [ "$len" -gt "$RAW_WIN" ]; then
    RAW="${cmd:off:len}"; return 0
  fi
  if [ "$raw_wbase" -lt 0 ] || [ "$off" -lt "$raw_wbase" ] \
    || [ $((off + len)) -gt $((raw_wbase + 2 * RAW_WIN)) ]; then
    raw_wbase="$off"
    raw_win="${cmd:off:$((2 * RAW_WIN))}"
  fi
  RAW="${raw_win:off-raw_wbase:len}"
}

# raw_word <k> — RAW = token k exactly as spelled in the command (quotes and
# all), up to where the next token starts, trailing blanks dropped.
raw_word() {
  local LC_ALL=C s e
  s="${all_starts[$1]:-}"
  [ -n "$s" ] || { RAW=""; return 1; }
  e="${all_starts[$1 + 1]:-$cmd_bytes}"
  raw_at "$s" $((e - s))
  while :; do
    case "$RAW" in
      *' '|*'	') RAW="${RAW%?}" ;;
      *) break ;;
    esac
  done
}

# Names the shell sets by itself (`_`, PWD after a cd, RANDOM, …) or will not let
# a command set (UID, zsh's status, …): an assignment to one of them says nothing
# about its value at the git word.
shell_managed_name() {
  case "$1" in
    _|PWD|OLDPWD|IFS|CDPATH|REPLY|OPTARG|OPTIND) return 0 ;;
    RANDOM|SRANDOM|SECONDS|LINENO|HISTCMD|PIPESTATUS|FUNCNAME|COLUMNS|LINES) return 0 ;;
    PPID|UID|EUID|GID|EGID|USERNAME|GROUPS|SHELLOPTS|BASH*|EPOCH*) return 0 ;;
    ZSH*|status|pipestatus|argv|ARGC|ERRNO|TTYIDLE|MATCH|MBEGIN|MEND|match|mbegin|mend|reply) return 0 ;;
  esac
  return 1
}

# The spellings a word may have when it carries anything the shell expands or
# parses. Each piece is one the hook's tokenizer and the shell end in the same
# place, and none can assign: plain characters, a '…' string, a "…" string, a
# $NAME / ${NAME} read, or a command substitution of plain words (a subshell).
re_s='[A-Za-z0-9 ._/+@,=:%-]'
re_sub='\$\('"$re_s"'*\)|`'"$re_s"'*`'
re_var='\$[A-Za-z_][A-Za-z0-9_]*|\$\{[A-Za-z_][A-Za-z0-9_]*\}'
re_dq='"([^"\\$`]|'"$re_var"'|'"$re_sub"')*"'
re_sq="'[^']*'"
re_word='^([A-Za-z0-9._/+@,=:%-]|'"$re_sq"'|'"$re_dq"'|'"$re_var"'|'"$re_sub"')+$'
# The heredoc commit message: "$(cat <<'EOF'<newline>…<newline>EOF<newline>)".
re_heredoc_head='^"\$\(cat <<'"'"'([A-Za-z_][A-Za-z0-9_]*)'"'"$'\n'
# A redirection of a plain target: 2>&1, >/dev/null, 2>>log, <in.
re_redirect='^[0-9]?(>|>>|<|>&|<&)[A-Za-z0-9._/+@,=:%-]*$'

# raw_shape_ok <raw> — is this spelling one of the shapes above?
raw_shape_ok() {
  local r="$1" d head rest body tail
  [[ "$r" =~ $re_word ]] && return 0
  [[ "$r" =~ $re_heredoc_head ]] || return 1
  d="${BASH_REMATCH[1]}"
  head="${BASH_REMATCH[0]}"
  rest="${r:${#head}}"
  tail="$d$NL)\""
  if [ "$rest" = "$tail" ]; then return 0; fi
  case "$rest" in
    *"$NL$tail") body="${rest%"$NL$tail"}" ;;
    *) return 1 ;;
  esac
  # The body ends at the FIRST line equal to the delimiter, and a backslash is
  # the one byte the tokenizer and a heredoc read differently.
  case "$NL$body$NL" in
    *"$NL$d$NL"*|*\\*) return 1 ;;
  esac
  return 0
}

# word_ok <k> — may word k stand in a segment the lookup is allowed to cross?
word_ok() {
  local w="${all[$1]}"
  case "$w" in
    *[\$\`\(\)\\\<\>]*|'#'*|*"$NL"*) ;;
    *) return 0 ;;   # nothing in it that the shell expands or parses
  esac
  raw_word "$1" || return 1
  if [[ "$w" =~ $re_redirect ]] && [ "$RAW" = "$w" ]; then return 0; fi
  raw_shape_ok "$RAW"
}

# is_use <k> <name> — is word k `$NAME` / `${NAME}`, bare or double-quoted?
is_use() {
  local name="$2"
  case "${all[$1]}" in
    "\$$name"|"\${$name}") ;;
    *) return 1 ;;
  esac
  raw_word "$1" || return 1
  case "$RAW" in
    "\$$name"|"\"\$$name\""|"\${$name}"|"\"\${$name}\"") return 0 ;;
  esac
  return 1
}

# is_plain_git <first> — is the segment's command word exactly `git`, spelled
# so, with nothing (assignment, wrapper, redirection) in front of it?
is_plain_git() {
  [ "${all[$1]:-}" = "git" ] || return 1
  raw_word "$1" || return 1
  [ "$RAW" = "git" ]
}

# resolve_use <k> — RES = the literal path the -C argument at word k names, when
# the line is in the allowlisted shape up to it; non-zero otherwise.
resolve_use() {
  local idx="$1" name="$cand_name" k
  [ "$res_frozen" -eq 0 ] && [ -n "$name" ] || return 1
  is_use "$idx" "$name" || return 1
  case "$op_before" in ';'|'&&') ;; *) return 1 ;; esac
  is_plain_git "$seg_base" || return 1
  for (( k = seg_base + 1; k < idx; k++ )); do
    if [ "${all[k - 1]}" = "-C" ] && is_use "$k" "$name"; then continue; fi
    word_ok "$k" || return 1
    case "${all[k]}" in *"$name"*) return 1 ;; esac
  done
  if [ -z "$cand_early" ]; then
    case "${seen:0:cand_seen}" in
      *"$name"*) cand_early=1 ;;
      *) cand_early=0 ;;
    esac
  fi
  [ "$cand_early" -eq 0 ] || return 1
  RES="$cand_value"
}

# note_segment <first> <count> <op-before> <op-after> — after a segment has been
# judged, fold it into the state a later -C looks up. Runs AFTER judge_command,
# so a segment never resolves against itself: in `WT=/x git -C "$WT" commit` the
# shell expands "$WT" before the prefix assignment exists.
note_segment() {
  local first="$1" count="$2" before="$3" after="$4"
  local k end w name value pure=1
  local re_name='^[A-Za-z_][A-Za-z0-9_]*='
  local re_path='^/[A-Za-z0-9._/+@,-]*$'
  [ "$res_frozen" -eq 0 ] || return 0
  end=$((first + count))

  for (( k = first; k < end; k++ )); do
    [[ "${all[k]}" =~ $re_name ]] || { pure=0; break; }
  done

  if [ "$pure" -eq 1 ]; then
    for (( k = first; k < end; k++ )); do
      w="${all[k]}"; name="${w%%=*}"
      # The name must be spelled unquoted, or it is a command named "W=…".
      raw_word "$k" || { res_frozen=1; return 0; }
      [ "${RAW:0:${#name}+1}" = "$name=" ] || { res_frozen=1; return 0; }
      [ "$name" != "IFS" ] || { res_frozen=1; return 0; }
      word_ok "$k" || { res_frozen=1; return 0; }
    done
    cand_name=""; cand_value=""
    if [ "$count" -eq 1 ]; then
      w="${all[first]}"; name="${w%%=*}"; value="${w#*=}"
      raw_word "$first"
      case "$before" in ''|';') ;; *) name="" ;; esac
      case "$after" in ''|';'|'&&') ;; *) name="" ;; esac
      if [ -n "$name" ] && ! shell_managed_name "$name" \
        && [[ "$value" =~ $re_path ]]; then
        case "$RAW" in
          "$name=$value"|"$name=\"$value\""|"$name='$value'")
            cand_name="$name"; cand_value="$value"
            cand_seen=${#seen}; cand_early="" ;;
        esac
      fi
    fi
    for (( k = first; k < end; k++ )); do
      seen="$seen ${all[k]#*=}"
    done
    return 0
  fi

  is_plain_git "$first" || { res_frozen=1; return 0; }
  for (( k = first + 1; k < end; k++ )); do
    word_ok "$k" || { res_frozen=1; return 0; }
  done
  if [ -n "$cand_name" ]; then
    case "$before" in ';'|'&&') ;; *) cand_name="" ;; esac
  fi
  if [ -n "$cand_name" ]; then
    for (( k = first + 1; k < end; k++ )); do
      if [ "${all[k - 1]}" = "-C" ] && is_use "$k" "$cand_name"; then continue; fi
      case "${all[k]}" in *"$cand_name"*) cand_name=""; break ;; esac
    done
  fi
  for (( k = first; k < end; k++ )); do
    seen="$seen ${all[k]}"
  done
  return 0
}

# is_real_op <k> — is operator token k a real operator, or a quoted/escaped
# look-alike (`";"`, `\;`) that the tokenizer emits as the same string? A real
# one starts at its own first byte (a newline for the `;` it stands for).
is_real_op() {
  raw_at "${all_starts[$1]}" 1
  [ "$RAW" = "${all[$1]:0:1}" ] || { [ "${all[$1]}" = ";" ] && [ "$RAW" = "$NL" ]; }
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
      # DEFERRED: AB#879 — env -C leader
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
      # DEFERRED: AB#880 — cd "$VAR" resolution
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
      -C)
        target="${words[j + 1]:-}"
        # Only on a tracked line with a live candidate and a `$…` word: the
        # common path pays a test, not a lookup (and never a subshell).
        if [ "$track_asg" -eq 1 ] && [ -n "$cand_name" ]; then
          case "$target" in
            '$'*) if resolve_use $((seg_base + j + 1)); then target="$RES"; fi ;;
          esac
        fi
        gitdir="$(resolve_dir "$gitdir" "$target")"; j=$((j + 2)); continue ;;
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
# A copy: a denial under CLAUDE_GATE_OVERRIDE logs and carries on, and the log
# writer re-runs hook_tokenize, overwriting HOOK_TOKEN_STARTS mid-loop.
all_starts=( ${HOOK_TOKEN_STARTS[@]+"${HOOK_TOKEN_STARTS[@]}"} )

# Only a line within the budget (RES_MAX_*) that hands `-C` a `$…` word needs
# the assignment bookkeeping (note_segment); every other line skips it. The
# budget is checked first and in O(1), so an oversized line never pays for it.
byte_len() { local LC_ALL=C; cmd_bytes=${#cmd}; }
byte_len
track_asg=0
if [ "$cmd_bytes" -le "$RES_MAX_BYTES" ] && [ "${#all[@]}" -le "$RES_MAX_TOKENS" ]; then
  for (( k = 0; k + 1 < ${#all[@]}; k++ )); do
    if [ "${all[k]}" = "-C" ]; then
      case "${all[k + 1]}" in '$'*) track_asg=1; break ;; esac
    fi
  done
fi

segment=()
seg_base=0
op_before=""
for (( k = 0; k < ${#all[@]}; k++ )); do
  case "${all[k]}" in
    '&&'|'||'|';'|'|'|'&')
      # A quoted or escaped `";"` arrives as the same token as a real `;`. On a
      # tracked line it is kept as the word it is (F8), so `-m ";"` neither
      # splits the command nor makes `echo ";" WT=/x` look like an assignment.
      if [ "$track_asg" -eq 1 ] && ! is_real_op "$k"; then
        segment+=("${all[k]}")
        continue
      fi
      if [ "${#segment[@]}" -gt 0 ]; then
        judge_command ${segment[@]+"${segment[@]}"}
        if [ "$track_asg" -eq 1 ]; then
          note_segment "$seg_base" "${#segment[@]}" "$op_before" "${all[k]}"
        fi
        # Only between two real commands: in `a &&<newline>WT=/x` the newline's
        # `;` must not hide that the assignment is conditional on `a`.
        op_before="${all[k]}"
      fi
      segment=()
      seg_base=$((k + 1))
      ;;
    *) segment+=("${all[k]}") ;;
  esac
done
if [ "${#segment[@]}" -gt 0 ]; then
  judge_command ${segment[@]+"${segment[@]}"}
fi

exit 0

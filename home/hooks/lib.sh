#!/usr/bin/env bash
# Shared helpers for the governance hooks in this directory.
#
# Sourced, not executed (running it is a harmless no-op, which keeps the
# "every hook is executable" invariant in scripts/validate-config.sh simple).
#
# PORTABILITY: these hooks run under whatever `bash` the session's PATH resolves
# first, which on macOS is /bin/bash 3.2 whenever Homebrew is not on PATH. A
# bash-4-only construct does not fail loudly there — `declare -A` aborts the
# hook, and with it the governance, silently allowing the tool call. So: no
# associative arrays, no mapfile/readarray, no ${var^^}, and every array
# expansion uses the ${arr[@]+"${arr[@]}"} form, because bash 3.2 treats
# "${empty[@]}" under `set -u` as an unbound variable. validate-config.sh greps
# for the forbidden constructs; this comment is why.
#
# Design rules every helper here obeys:
#   * Never abort the caller. A hook that crashes on its own helper is a hook
#     that wedges every session, so helpers return non-zero instead of exiting.
#   * Never let bookkeeping change a decision. hook_log_event always returns 0.

# --- jq availability --------------------------------------------------------
#
# Every hook parses its stdin with jq. Without jq the hooks cannot read the tool
# call at all, so they allow everything — and the evidence log, which is also
# built with jq, cannot even record that it happened. That is a silent, total
# loss of governance, so it gets a loud warning and a jq-free log line.

# hook_log_raw_fault <hook> — append a fault record WITHOUT jq. Only static
# strings and a timestamp are interpolated, so hand-escaping is trivially safe;
# nothing from the tool call reaches this line.
hook_log_raw_fault() {
  local hook="$1" log dir ts
  [ -n "${HOME:-}" ] || return 0
  ts="$(date -u +%Y-%m-%dT%H:%M:%SZ 2>/dev/null)" || ts="1970-01-01T00:00:00Z"
  log="$HOME/.claude/gate-log.jsonl"
  dir="${log%/*}"  # pure bash: the log helpers must not need coreutils on PATH
  # The umask has to cover the APPEND, not just the mkdir: this is usually the
  # call that creates the log, and a redirection outside the subshell would
  # create it 0644.
  {
    (
      umask 077
      mkdir -p "$dir" &&
        printf '{"ts":"%s","event":"fault","hook":"%s","reason":"jq is not on PATH — governance hooks are INERT"}\n' \
          "$ts" "$hook" >>"$log"
    )
  } 2>/dev/null || true
  return 0
}

# hook_require_jq <hook> — returns non-zero when jq is missing, after warning on
# stderr and recording the fault. Callers then exit 0 (fail open, but loudly).
hook_require_jq() {
  local hook="$1"
  command -v jq >/dev/null 2>&1 && return 0
  echo "WARNING: $hook cannot run: jq is not on PATH (PATH=${PATH:-unset})." >&2
  echo "         The tracked-edit gate and the default-branch guard are INERT for this" >&2
  echo "         session — protected paths and the default branch are NOT being enforced." >&2
  echo "         Install jq, or start the session from a shell whose PATH includes it." >&2
  hook_log_raw_fault "$hook"
  return 1
}

# Extract one field from a JSON document. Prints nothing (and still returns 0)
# when the document is unparseable or the field is absent, so callers can treat
# "missing" and "malformed" alike where that is the right behaviour.
hook_json_str() {
  printf '%s' "$1" | jq -r "$2 // empty" 2>/dev/null || true
}

# Fully resolve a path the way the kernel would, WITHOUT requiring it to exist —
# a Write hook fires before the file, or even its parent directories, exist.
#
# Resolution is per component, left to right: every existing component that is a
# symlink is followed (bounded, restart-based, so a link's target is itself
# resolved), and '.'/'..' are collapsed against the already-resolved prefix.
# Both halves are load-bearing:
#   * A symlink ALIAS of a protected file is the file. ~/.claude/CLAUDE.md is a
#     link to home/CLAUDE.md, and resolving only the ancestors let an edit of the
#     alias sail past the gate.
#   * '..' through a NON-EXISTENT directory is collapsed by the write itself
#     (Write creates missing parents, so <repo>/zz/../home/hooks/lib.sh lands in
#     home/hooks), so the gate has to collapse it too or the glob never matches.
# Returns 2 when resolution is genuinely ambiguous (symlink loop, unreadable
# link). Callers DENY on 2: that is attacker-shaped input, not a config typo.
hook_abs_path() {
  local p="$1" out seg target i n hops=0 restarted
  [ -n "$p" ] || return 1
  # A newline in the path would be eaten by the `read` below, which splits on
  # the first line only: the tail silently disappears and a protected path
  # reduces to an unprotected prefix. Nothing legitimate needs it, so it fails
  # closed rather than resolving a path the caller never asked for.
  case "$p" in
    *$'\n'*) return 2 ;;
  esac
  case "$p" in
    /*) ;;
    *) p="$PWD/$p" ;;
  esac

  while :; do
    local segs=()
    local oldifs="$IFS"
    IFS='/'
    read -r -a segs <<<"$p"
    IFS="$oldifs"

    out=""
    restarted=0
    for (( i = 0; i < ${#segs[@]}; i++ )); do
      seg="${segs[i]}"
      case "$seg" in
        ''|'.') continue ;;
        '..') out="${out%/*}"; continue ;;
      esac
      out="$out/$seg"
      if [ -L "$out" ]; then
        hops=$((hops + 1))
        [ "$hops" -le 32 ] || return 2
        target="$(readlink -- "$out" 2>/dev/null)" || return 2
        [ -n "$target" ] || return 2
        case "$target" in
          /*) p="$target" ;;
          *) p="${out%/*}/$target" ;;
        esac
        for (( n = i + 1; n < ${#segs[@]}; n++ )); do
          p="$p/${segs[n]}"
        done
        restarted=1
        break
      fi
    done
    [ "$restarted" -eq 1 ] || break
  done

  [ -n "$out" ] || out="/"
  printf '%s' "$out"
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

# --- runtime currency (AB#698 / REQ-710) -------------------------------------
#
# hook_runtime_currency <src> <int> — is the runtime projected from checkout
# <src> current against the default branch of repository <int>?
#
#   0  current         1  stale         2  could not be determined
#
# HOOK_CURRENCY_REASON says why (names <src> and what differs). The ONE
# implementation of the judgment: the merge-to-main gate
# (gate-runtime-currency.sh) calls it, and the drain's resume preflight
# (home/skills/drain/SKILL.md § 0) invokes it rather than restating it.
#
# Current means ALL of:
#   * for every path <src>'s own `scripts/install.sh --print-projection` lists,
#     the object id at <src>'s HEAD equals the one at <int>'s LOCAL
#     refs/remotes/origin/<default>. Object ids are content hashes, so they
#     compare across clones; a worktree shares its clone's refs. Nothing is
#     fetched — the judgment is offline and only as fresh as that local ref.
#   * <src> has no uncommitted (or untracked) change under those paths: the
#     links point at the working tree, not at HEAD.
#   * <src>'s own `scripts/install.sh --check` exits 0 (the links themselves).
#
# Every script run here is <src>'s, never <int>'s. <src> is where the RUNNING
# hooks live, so executing its install.sh adds no trust the hooks did not
# already have; <int> holds the change being judged, and nothing from it may
# decide the judgment. A failed git call, a missing ref or an unresolvable path
# is 2, never 0 — an undeterminable runtime is not assumed current.
HOOK_CURRENCY_REASON=""
# shellcheck disable=SC2034  # HOOK_CURRENCY_REASON is read by the callers
hook_runtime_currency() {
  local src="$1" int="$2"
  local proj branch base line p excl x a b chk dirty
  local differs="" problems=""
  local specs=() exs=()
  HOOK_CURRENCY_REASON=""

  if [ -z "$src" ] || [ ! -f "$src/scripts/install.sh" ]; then
    HOOK_CURRENCY_REASON="runtime currency could not be determined: projection source '${src:-<unresolved>}' has no scripts/install.sh"
    return 2
  fi
  if ! git -C "$src" rev-parse --verify --quiet 'HEAD^{commit}' >/dev/null 2>&1; then
    HOOK_CURRENCY_REASON="runtime currency could not be determined: projection source $src has no resolvable HEAD"
    return 2
  fi
  proj="$(bash "$src/scripts/install.sh" --print-projection </dev/null 2>/dev/null)" || proj=""
  if [ -z "$proj" ]; then
    HOOK_CURRENCY_REASON="runtime currency could not be determined: $src/scripts/install.sh --print-projection listed nothing"
    return 2
  fi
  branch="$(hook_default_branch "$int")" || branch=""
  [ -n "$branch" ] || branch=main
  base="refs/remotes/origin/$branch"
  if ! git -C "$int" rev-parse --verify --quiet "$base^{commit}" >/dev/null 2>&1; then
    HOOK_CURRENCY_REASON="runtime currency could not be determined: $int has no local origin/$branch to compare the projection source $src with"
    return 2
  fi

  while IFS= read -r line; do
    [ -n "$line" ] || continue
    p="${line%%|*}"
    excl=""
    case "$line" in *'|'*) excl="${line#*|}" ;; esac
    [ -n "$p" ] || continue
    if [ -z "$excl" ]; then
      a="$(git -C "$src" rev-parse --verify --quiet "HEAD:$p" 2>/dev/null)" || a=""
      b="$(git -C "$int" rev-parse --verify --quiet "$base:$p" 2>/dev/null)" || b=""
    else
      a="$(_hook_ls_tree_except "$src" "HEAD:$p" "$excl")" || a=""
      b="$(_hook_ls_tree_except "$int" "$base:$p" "$excl")" || b=""
    fi
    if [ -z "$a" ] || [ -z "$b" ]; then
      HOOK_CURRENCY_REASON="runtime currency could not be determined: '$p' does not resolve at both $src HEAD and $int origin/$branch"
      return 2
    fi
    [ "$a" = "$b" ] || differs="$differs${differs:+, }$p"
    specs+=("$p")
    read -r -a exs <<<"$excl"
    for x in ${exs[@]+"${exs[@]}"}; do
      specs+=(":(exclude)$p/$x")
    done
  done <<<"$proj"

  if ! dirty="$(git -C "$src" status --porcelain -- ${specs[@]+"${specs[@]}"} 2>/dev/null)"; then
    HOOK_CURRENCY_REASON="runtime currency could not be determined: git status failed in projection source $src"
    return 2
  fi

  [ -n "$differs" ] && problems="differs from origin/$branch in: $differs"
  if [ -n "$dirty" ]; then
    dirty="$(printf '%s\n' "$dirty" | head -n 3 | sed 's/^...//' | tr '\n' ' ')"
    problems="$problems${problems:+; }uncommitted changes to projected content: ${dirty% }"
  fi
  if ! chk="$(bash "$src/scripts/install.sh" --check </dev/null 2>&1)"; then
    chk="$(printf '%s\n' "$chk" | sed -n 's/^  - //p' | head -n 1)"
    problems="$problems${problems:+; }projection links out of sync (install.sh --check fails${chk:+: $chk})"
  fi

  if [ -n "$problems" ]; then
    HOOK_CURRENCY_REASON="the runtime projected from $src is STALE against origin/$branch of $int — $problems"
    return 1
  fi
  HOOK_CURRENCY_REASON="the runtime projected from $src is current against origin/$branch of $int"
  return 0
}

# _hook_ls_tree_except <repo> <tree-ish> <space-separated names> — the tree's
# listing (mode, type, object id, name) minus the named top-level entries.
# Content-addressed like a tree id, so it compares across clones; used for a
# directory projected all-but-some (scripts/forge minus queue.sh). Non-zero when
# the tree does not resolve or lists nothing.
_hook_ls_tree_except() {
  local repo="$1" tree="$2" excl=" $3 " out l name kept=""
  out="$(git -C "$repo" ls-tree "$tree" 2>/dev/null)" || return 1
  while IFS= read -r l; do
    [ -n "$l" ] || continue
    name="${l#*	}"
    case "$excl" in *" $name "*) continue ;; esac
    kept="$kept$l
"
  done <<<"$out"
  [ -n "$kept" ] || return 1
  printf '%s' "$kept"
}

# Longest field values written to the evidence log. A record has to be ONE
# write(2): concurrent hooks append to the same file, and an oversized line gets
# split by the kernel, interleaving with — and destroying — neighbouring
# records, including other sessions' denials.
#
# The numbers are measured, not guessed: a concurrency stress showed corruption
# above ~2 KB records and none at or below 1904 bytes. These caps keep a full
# record near 1.5 KB. Worst-case JSON escaping (a detail that is all quotes) can
# still expand the line, which is why the caps sit well under the observed
# threshold rather than at it.
HOOK_LOG_FIELD_MAX=300
HOOK_LOG_DETAIL_MAX=500

hook_truncate() {
  local s="$1" max="$2"
  if [ "${#s}" -gt "$max" ]; then
    printf '%s...[truncated]' "${s:0:$max}"
  else
    printf '%s' "$s"
  fi
}

# THE command-line scanner. Every hook that has to understand a shell command
# goes through this one function; there is deliberately no second implementation
# to drift out of sync with it.
#
# Four review rounds found the same defect class four times, each at a different
# token boundary, and each time the consequence was identical — the guard's
# leading token was not `git`, so the entire command was skipped and a commit or
# push to the default branch sailed through, unlogged:
#   FOO="a b" git commit          quoted whitespace in an env value
#   FOO=a\ b git commit           backslash-escaped whitespace
#   git -C "/path with space" …   quoted whitespace in a path argument
#   cd "/path with space" && …    the same, one command earlier
# Splitting on whitespace cannot be made safe by adding another special case to
# its callers, so the splitting itself is the thing that had to go.
#
# Scanning rules (POSIX word splitting, minus expansion):
#   * outside quotes      backslash consumes the next character; " and ' open a
#                         quoted run; unquoted whitespace ends a token
#   * inside " … "        backslash consumes the next character; " closes
#   * inside ' … '        everything is literal, including backslash; ' closes
#   The double-quote rule is a simplification (POSIX escapes only $ ` " \ and a
#   newline there). It can only make a token longer, never end one early, so it
#   cannot lose the command that follows — the failure direction that matters.
#   Inside single quotes the backslash is deliberately NOT special: treating it
#   as an escape would swallow the closing quote and run the token to end of
#   line, which is the same fail-open one step sideways.
#
# Tokens come back QUOTE-REMOVED, the way a shell hands argv to a program, so no
# caller needs to unquote anything afterwards. Unquoted `&&`, `||`, `;`, `|`,
# `&` and newlines are emitted as their own tokens: they are how a caller finds
# command boundaries, and finding them HERE is what keeps a `;` inside a quoted
# value from splitting a command in half. A `&` immediately after a redirection
# (`2>&1`) is not an operator and stays part of its token.
#
# Sets two parallel arrays (bash 3.2: no associative arrays, no mapfile):
#   HOOK_TOKENS       — the tokens, quote-removed
#   HOOK_TOKEN_STARTS — each token's offset in the input, so a caller can
#                       recover the ORIGINAL text (quotes and all) from a token
#                       index, which is what keeps the evidence log faithful.
HOOK_TOKENS=()
HOOK_TOKEN_STARTS=()
# How much of the remaining input each run-scan looks at. Big enough that
# ordinary commands finish in one or two windows, small enough that the pattern
# match inside one stays cheap.
HOOK_SCAN_CHUNK=512
hook_tokenize() {
  local s="$1" n i=0 ch nxt prev q="" cur="" started=0 start=0
  local rest run
  # Ordinary characters are consumed in RUNS, not one at a time. Appending per
  # character re-copies the accumulating token on every step, which is quadratic:
  # a 60 KB command (an ordinary heredoc write) took 32s, and past the hook
  # timeout a killed hook is a SILENT fail-open on exactly the largest commands.
  # Each run stops at every character that has its own case arm in the state it
  # is scanned in — no more, no less — so the runs change only the speed, never
  # a decision.
  #
  # The run is taken from a bounded WINDOW rather than the whole remainder.
  # ${rest%%[…]*} strips the longest matching suffix, which bash finds by trying
  # successively shorter suffixes — on a 100 KB token with no delimiter until the
  # end, that is quadratic all over again (measured: 1.70s at 100 KB with an
  # unbounded window, 0.11s with this one). A window merely splits a long run
  # into several appends; the stop positions, and therefore every token, are
  # identical.
  # The class is expanded QUOTED below — ["$UNQ_DELIMS"] — so every character in
  # it is literal and the backslash needs no doubling. Unquoted, a lone
  # backslash inside the class escapes the next character instead of joining it,
  # and a backslash then stops being a delimiter at all (verified).
  local UNQ_DELIMS DQ_DELIMS
  UNQ_DELIMS=$' \t\n'";&|\\\"'"
  DQ_DELIMS='\"'
  # Every read below is taken from a sliding WINDOW, never from the whole input.
  # ${s:i:N} costs O(i) in bash — it walks the string to reach the offset — so a
  # command with many tokens pays that walk once per token and goes quadratic on
  # token COUNT even when every token is short. A dense 60 KB heredoc (2300
  # lines, so 2300 boundaries) spent 12.3s that way. Re-anchoring the window
  # every HOOK_SCAN_CHUNK bytes makes each read O(chunk) and the re-anchoring
  # itself O(n/chunk) walks.
  local win wbase=0 j winsz=$(( HOOK_SCAN_CHUNK * 2 ))
  HOOK_TOKENS=()
  HOOK_TOKEN_STARTS=()
  n=${#s}
  win="${s:0:$winsz}"
  while [ "$i" -lt "$n" ]; do
    j=$((i - wbase))
    if [ "$j" -ge "$HOOK_SCAN_CHUNK" ]; then
      wbase=$i; win="${s:wbase:$winsz}"; j=0
    fi
    ch="${win:j:1}"

    if [ "$q" = "'" ]; then
      if [ "$ch" = "'" ]; then
        q=""; i=$((i + 1))
      else
        rest="${win:j:$HOOK_SCAN_CHUNK}"; run="${rest%%\'*}"
        [ -n "$run" ] || run="$ch"
        cur="$cur$run"; i=$((i + ${#run}))
      fi
      continue
    fi

    if [ -n "$q" ]; then           # inside double quotes
      case "$ch" in
        \\) i=$((i + 1)); cur="$cur${win:j+1:1}"; i=$((i + 1)); continue ;;
        '"') q=""; i=$((i + 1)); continue ;;
      esac
      rest="${win:j:$HOOK_SCAN_CHUNK}"; run="${rest%%["$DQ_DELIMS"]*}"
      [ -n "$run" ] || run="$ch"
      cur="$cur$run"; i=$((i + ${#run}))
      continue
    fi

    case "$ch" in
      \\)
        [ "$started" -eq 1 ] || { start=$i; started=1; }
        i=$((i + 1)); cur="$cur${win:j+1:1}"; i=$((i + 1))
        continue
        ;;
      '"'|"'")
        [ "$started" -eq 1 ] || { start=$i; started=1; }
        q="$ch"; i=$((i + 1))
        continue
        ;;
      ' '|'	')
        if [ "$started" -eq 1 ]; then
          HOOK_TOKENS+=("$cur"); HOOK_TOKEN_STARTS+=("$start"); cur=""; started=0
        fi
        i=$((i + 1))
        continue
        ;;
      ';'|'&'|'|'|'
')
        # `2>&1` and `1>&2`: the & belongs to the redirection, not to the shell.
        if [ "$ch" = '&' ] && [ "$i" -gt 0 ]; then
          if [ "$j" -gt 0 ]; then prev="${win:j-1:1}"; else prev="${s:i-1:1}"; fi
          case "$prev" in
            '>'|'<')
              [ "$started" -eq 1 ] || { start=$i; started=1; }
              cur="$cur$ch"; i=$((i + 1)); continue
              ;;
          esac
        fi
        if [ "$started" -eq 1 ]; then
          HOOK_TOKENS+=("$cur"); HOOK_TOKEN_STARTS+=("$start"); cur=""; started=0
        fi
        nxt="${win:j+1:1}"
        case "$ch$nxt" in
          '&&'|'||')
            HOOK_TOKENS+=("$ch$nxt"); HOOK_TOKEN_STARTS+=("$i"); i=$((i + 2)) ;;
          *)
            case "$ch" in
              '
') HOOK_TOKENS+=(";") ;;
              *) HOOK_TOKENS+=("$ch") ;;
            esac
            HOOK_TOKEN_STARTS+=("$i"); i=$((i + 1)) ;;
        esac
        continue
        ;;
      *)
        [ "$started" -eq 1 ] || { start=$i; started=1; }
        rest="${win:j:$HOOK_SCAN_CHUNK}"; run="${rest%%["$UNQ_DELIMS"]*}"
        [ -n "$run" ] || run="$ch"
        cur="$cur$run"; i=$((i + ${#run}))
        continue
        ;;
    esac
  done
  if [ "$started" -eq 1 ]; then
    HOOK_TOKENS+=("$cur"); HOOK_TOKEN_STARTS+=("$start")
  fi
  return 0
}

# Name the leading `NAME=VALUE` assignments of a command and return the rest of
# it. A thin reading of hook_tokenize — not a second scanner — so it inherits
# every quoting rule above for free.
#
# Sets:
#   HOOK_ENV_NAMES — the assignment names, space separated, in order
#   HOOK_ENV_REST  — the command with those assignments removed, sliced from the
#                    ORIGINAL string so the remainder keeps its own quoting
hook_scan_env_prefix() {
  local s="$1" names="" i count
  HOOK_ENV_NAMES=""
  HOOK_ENV_REST="$s"
  hook_tokenize "$s"
  count=${#HOOK_TOKENS[@]}
  [ "$count" -gt 0 ] || return 0
  i=0
  while [ "$i" -lt "$count" ]; do
    [[ "${HOOK_TOKENS[i]}" =~ ^[A-Za-z_][A-Za-z0-9_]*= ]] || break
    names="$names${HOOK_TOKENS[i]%%=*} "
    i=$((i + 1))
  done
  HOOK_ENV_NAMES="$names"
  if [ "$i" -ge "$count" ]; then
    HOOK_ENV_REST=""
  else
    HOOK_ENV_REST="${s:${HOOK_TOKEN_STARTS[i]}}"
  fi
  return 0
}

# Leading `NAME=VALUE ` prefixes are how a credential reaches a command
# (`GITHUB_TOKEN=ghp_… git push …`), and the log is a durable file. Keep the
# names — they are the interesting part for a retrospective — and drop the
# values, whether or not the value is quoted.
hook_redact_env() {
  local out="" n
  local names=()
  hook_scan_env_prefix "$1"
  read -r -a names <<<"$HOOK_ENV_NAMES"
  for n in ${names[@]+"${names[@]}"}; do
    out="$out$n=[redacted] "
  done
  printf '%s%s' "$out" "$HOOK_ENV_REST"
}

# Append one gate-evidence record. Denials, overrides, faults and work-item
# context writes only — routine allowances are deliberately NOT recorded, or the
# log's signal (where is the governed process fighting the work?) drowns in
# noise.
#
# hook_log_event <deny|override|fault|context> <hook> <project> <path> <reason> [detail]
#
# ALWAYS returns 0, and every failure mode is swallowed: the evidence log is
# bookkeeping, and bookkeeping must never be able to change a gate decision.
hook_log_event() {
  local event="$1" hook="$2" project="$3" path="$4" reason="$5" detail="${6:-}"
  local log dir line
  [ -n "${HOME:-}" ] || return 0
  log="$HOME/.claude/gate-log.jsonl"
  dir="${log%/*}"  # pure bash: the log helpers must not need coreutils on PATH

  # Truncate BEFORE redacting: redaction scans character by character, so
  # running it across a multi-megabyte command line first is quadratic for no
  # benefit. Cutting first is also safe — the credential prefix is at the FRONT,
  # so it is always inside the retained slice, and a value cut mid-token loses
  # its closing whitespace, which makes the scanner consume (and redact) the
  # remainder rather than less of it.
  project="$(hook_truncate "$project" "$HOOK_LOG_FIELD_MAX")"
  path="$(hook_truncate "$path" "$HOOK_LOG_FIELD_MAX")"
  reason="$(hook_truncate "$reason" "$HOOK_LOG_FIELD_MAX")"
  detail="$(hook_redact_env "$(hook_truncate "$detail" "$HOOK_LOG_DETAIL_MAX")")"
  # Redaction can lengthen the string (NAME=[redacted] is longer than NAME=v),
  # so clamp once more. This one is cheap: the input is already ≤ the cap.
  detail="$(hook_truncate "$detail" "$HOOK_LOG_DETAIL_MAX")"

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

  # The log records denials and overrides and can quote a command line, so it is
  # created private and kept private — a world-readable audit trail is its own
  # disclosure.
  {
    ( umask 077; mkdir -p "$dir" )
    if [ ! -e "$log" ]; then
      ( umask 077; : >>"$log" )
    fi
    printf '%s\n' "$line" >>"$log"
  } 2>/dev/null || true
  # '-rw-------' → type + owner triple (4 chars) then six dashes for group and
  # other. Anything wider (including a log that predates this check) is narrowed
  # once, here. The trailing * tolerates an ACL '+' suffix.
  if [ -f "$log" ]; then
    case "$(ls -l "$log" 2>/dev/null)" in
      ????------*) : ;;
      *) chmod 600 "$log" 2>/dev/null || true ;;
    esac
  fi
  return 0
}

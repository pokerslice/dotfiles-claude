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

# Strip every quote character from a shell token. Detection here is token-based,
# not a shell grammar, so `git push origin "main"` must reduce to the same thing
# as `git push origin main` or the guard is bypassed by adding quotes.
hook_unquote() {
  local s="$1"
  s="${s//\"/}"
  s="${s//\'/}"
  printf '%s' "$s"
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

# Scan the leading `NAME=VALUE` assignments off the front of a command string,
# QUOTE-AWARE: the value may contain whitespace as long as it is quoted, so
# `GIT_AUTHOR_NAME="Jane Doe" git commit` is one assignment followed by `git
# commit`, not three words of noise.
#
# Splitting that string on whitespace instead is the bug this function exists to
# kill. It broke two things at once: the default-branch guard skipped the whole
# segment (the word after `FOO="a` is not an assignment, so the scan stopped and
# the leader was never `git` — a verified, total bypass), and the evidence log
# redacted only the first half of the credential.
#
# Sets two globals rather than returning a tuple:
#   HOOK_ENV_NAMES — the assignment names, space separated, in order
#   HOOK_ENV_REST  — the command with those assignments removed
# Backslash escaping IS modelled. Not modelling it was the same total bypass one
# notch down: `FOO=a\ b git commit` ended the value at the ESCAPED space, so REST
# became `b git commit …`, the leader was never `git`, and the whole segment was
# skipped — verified exit 0 on the default branch, no log line. An earlier
# revision of this comment called that a deliberate "known limit"; it was a bug.
#
# Outside quotes and inside DOUBLE quotes, a backslash consumes the character
# after it. Inside SINGLE quotes it does not: POSIX makes a backslash literal
# there and only `'` closes the string, so consuming a pair would swallow the
# closing quote and run the value to end of line — the same fail-open again.
# (Inside double quotes POSIX escapes only $ ` " \; consuming any pair is a
# deliberate simplification. It can only make the value longer, never end it
# early, so it cannot lose the command that follows.)
hook_scan_env_prefix() {
  local s="$1" names="" name i q ch
  HOOK_ENV_NAMES=""
  HOOK_ENV_REST="$s"
  while :; do
    while [ "${s:0:1}" = " " ] || [ "${s:0:1}" = "	" ]; do s="${s:1}"; done
    [[ "$s" =~ ^([A-Za-z_][A-Za-z0-9_]*)= ]] || break
    name="${BASH_REMATCH[1]}"
    i=$(( ${#name} + 1 ))
    q=""
    while [ "$i" -lt "${#s}" ]; do
      ch="${s:i:1}"
      if [ "$q" = "'" ]; then
        [ "$ch" = "'" ] && q=""
      elif [ -n "$q" ]; then
        case "$ch" in
          \\) i=$((i + 2)); continue ;;
          '"') q="" ;;
        esac
      else
        case "$ch" in
          \\) i=$((i + 2)); continue ;;
          '"'|"'") q="$ch" ;;
          ' '|'	') break ;;
        esac
      fi
      i=$((i + 1))
    done
    names="$names$name "
    s="${s:i}"
    HOOK_ENV_NAMES="$names"
    HOOK_ENV_REST="$s"
  done
  while [ "${HOOK_ENV_REST:0:1}" = " " ] || [ "${HOOK_ENV_REST:0:1}" = "	" ]; do
    HOOK_ENV_REST="${HOOK_ENV_REST:1}"
  done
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

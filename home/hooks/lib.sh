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

# --- the neutral jq (AB#1054) -----------------------------------------------
#
# Every jq below, and in every hook and script that sources this file, is the
# function jq-neutral.sh defines: jq run with HOME=/dev/null, so a ~/.jq cannot
# redefine a builtin under a gate's verdict. Found beside this file by pure
# bash (no fork: the hooks run on every tool call). When the file is missing (a
# partial copy of this directory) the SAME one-line function is defined inline
# below, never the bare jq: the jq a gate runs is neutral either way, and a
# source of a missing file would abort a caller under bash 3.2 `set -e`.
# validate-config.sh holds the file present in the tree and this one line equal
# to the file's definition (an exact allowlist entry).
case "${BASH_SOURCE[0]}" in
  */*) _hook_lib_dir="${BASH_SOURCE[0]%/*}" ;;
  *) _hook_lib_dir=. ;;
esac
# shellcheck source=/dev/null
[ ! -f "$_hook_lib_dir/jq-neutral.sh" ] || . "$_hook_lib_dir/jq-neutral.sh"
[ -f "$_hook_lib_dir/jq-neutral.sh" ] || {
  jq() { HOME=/dev/null command jq "$@"; }
}
unset _hook_lib_dir

# --- jq availability --------------------------------------------------------
#
# Every hook parses its stdin with jq. Without jq the hooks cannot read the tool
# call properly, so most of them allow everything — and the evidence log, which
# is also built with jq, cannot even record that it happened. That is a silent,
# total loss of governance, so it gets a loud warning and a jq-free log line.
#
# The one exception is the tracked-edit gate in a GATED project (AB#986): there
# a missing jq denies, because a gate that a missing host tool switches off is a
# gate that can be switched off. It finds the edited path without jq
# (hook_nojq_tool_paths) and asks only whether its toplevel holds a
# .claude/gate.json other than the literal empty declaration {"protected":[]},
# which needs git and a file read, not a JSON parser.

# hook_log_raw_event <event> <hook> <reason> [<project> <path> [<tool>]] —
# append a record WITHOUT jq. <event>, <hook> and <reason> are STATIC strings.
# <project>, <path> and <tool> may come from the tool call (AB#986): given, the
# record carries them as project, path and detail, the keys hook_log_event
# writes, each cut to HOOK_LOG_FIELD_MAX bytes first. In every field any '"',
# '\' or control character is dropped, and in the three caller-supplied ones
# every non-ASCII byte becomes '?' (a cut can split a UTF-8 sequence, and a
# path need not be UTF-8 at all), so the hand-built JSON stays valid whatever
# is passed.
hook_log_raw_event() {
  local LC_ALL=C event hook reason log dir ts extra=""
  local drop=$'["\\\\\x01-\x1f\x7f]'
  [ -n "${HOME:-}" ] || return 0
  event="${1//$drop/}"
  hook="${2//$drop/}"
  reason="${3//$drop/}"
  if [ "$#" -ge 4 ]; then
    _hook_raw_field "${4:-}"
    extra=",\"project\":\"$HOOK_RAW_FIELD\""
    _hook_raw_field "${5:-}"
    extra+=",\"path\":\"$HOOK_RAW_FIELD\""
    _hook_raw_field "${6:-}"
    [ -z "$HOOK_RAW_FIELD" ] || extra+=",\"detail\":\"$HOOK_RAW_FIELD\""
  fi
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
        printf '{"ts":"%s","event":"%s","hook":"%s","reason":"%s"%s}\n' \
          "$ts" "$event" "$hook" "$reason" "$extra" >>"$log"
    )
  } 2>/dev/null || true
  return 0
}

# _hook_raw_field <value> — <value> made safe for hook_log_raw_event's
# hand-built JSON, into HOOK_RAW_FIELD (no subshell). Cut BEFORE the
# replacements, so their cost is bounded by the cap, not by the input.
HOOK_RAW_FIELD=""
_hook_raw_field() {
  local LC_ALL=C v="$1" cut=""
  local drop=$'["\\\\\x01-\x1f\x7f]' high=$'[\x80-\xff]'
  if [ "${#v}" -gt "$HOOK_LOG_FIELD_MAX" ]; then
    v="${v:0:$HOOK_LOG_FIELD_MAX}"
    cut="...[truncated]"
  fi
  v="${v//$drop/}"
  HOOK_RAW_FIELD="${v//$high/?}$cut"
}

# hook_log_raw_fault <hook> — the jq-is-missing fault record, without jq.
# DEFERRED: AB#1091 (R11) — fault-reason-names-path
hook_log_raw_fault() {
  hook_log_raw_event fault "$1" "jq is not on PATH — governance hooks are INERT"
}

# hook_jq_runs — a jq binary is on PATH AND the neutral jq (HOME=/dev/null)
# actually runs it. `type -P` alone is not enough: with the function defined,
# `command -v jq` finds the function when no binary exists, and a binary that is
# a version-manager shim (asdf, mise) finds the real jq through $HOME, so under
# HOME=/dev/null it is found by `type -P` and then fails every call — each gate
# that asks `jq` then reads a failure as "no match" and allows (AB#1054). Both
# must hold: a function-only jq is missing, and a shim that cannot run is missing.
hook_jq_runs() { type -P jq >/dev/null 2>&1 && jq -n true >/dev/null 2>&1; }

# hook_jq_cause — why hook_jq_runs failed, one line (call only after it did).
hook_jq_cause() {
  local b
  if b="$(type -P jq 2>/dev/null)" && [ -n "$b" ]; then
    printf 'the jq at %s does not run with HOME=/dev/null (a version-manager shim finds its jq through the HOME variable)' "$b"
  else
    printf 'jq is not on PATH (PATH=%s)' "${PATH:-unset}"
  fi
}

# hook_require_jq <hook> — returns non-zero when jq is missing, after warning on
# stderr and recording the fault. Callers then exit 0 (fail open, but loudly).
# hook_jq_runs, not `command -v`: the latter finds the neutral jq FUNCTION and so
# answers "present" when no jq binary is installed (AB#1054).
hook_require_jq() {
  local hook="$1"
  hook_jq_runs && return 0
  echo "WARNING: $hook cannot run: $(hook_jq_cause)." >&2
  echo "         The default-branch guard is INERT for this session, and so is the" >&2
  echo "         tracked-edit gate outside projects that declare protected paths in" >&2
  echo "         .claude/gate.json (inside one it refuses every edit) — the default branch is NOT being" >&2
  echo "         enforced. Install jq, or start the session from a shell whose PATH" >&2
  echo "         includes it." >&2
  hook_log_raw_fault "$hook"
  return 1
}

# hook_nojq_tool_paths <json> — every string member named file_path,
# notebook_path or path in a PreToolUse document, found WITHOUT jq and
# JSON-unescaped, into the array HOOK_NOJQ_PATHS (no subshell: a path may hold
# any byte but NUL). Returns 1 when some such member holds an escape other than
# \" \\ \/ (that member is left out): it cannot be decoded here, so the caller
# must not judge by it. A serializer emits such an escape only for a control
# character, which no legitimate path holds.
#
# Sound for the documents the harness writes: their KEYS are emitted plainly (a
# JSON serializer escapes only '"', '\' and control characters), and inside a
# JSON string every '"' is escaped, so text in a value such as Write's content
# can never read as one of these keys. Every member found is returned, not the
# first: the caller judges each, so an extra match can add a denial, never
# remove one.
#
# COST BOUND (AB#986 S1). A hook the harness kills on its timeout lets the edit
# through, so this must stay cheap on any document. The members are found from
# the END: a greedy '^(.*)' before the key makes the regex report the LAST
# member, and the text before it is BASH_REMATCH[1], so each step is one linear
# regex scan and one copy — never a pattern strip such as ${s#*match}, which
# bash runs in time quadratic in the stripped length. (Keys cannot overlap, so
# the members found are the same set either way; they are returned in document
# order.) Returns 2, with nothing judged, past the bound: a member longer than
# HOOK_PATH_MAX bytes (longer than any path a filesystem takes, and the
# per-character decode below must stay bounded), more than
# HOOK_NOJQ_MAX_MEMBERS members (a real call carries one), or members that
# together decode to more than HOOK_NOJQ_PATHS_MAX bytes (AB#986 S7). The caller
# resolves every member, at a cost that grows with its length, so the bound is
# on the TOTAL: all the members of one call cost no more to judge than the
# longest path the jq path resolves, plus a fixed cost per member.
HOOK_PATH_MAX=4096
HOOK_NOJQ_MAX_MEMBERS=4
HOOK_NOJQ_PATHS_MAX=$HOOK_PATH_MAX
HOOK_NOJQ_PATHS=()
hook_nojq_tool_paths() {
  local LC_ALL=C s="$1" v out i len ch rc=0 members=0 total=0
  local re='^(.*)"(file_path|notebook_path|path)"[[:space:]]*:[[:space:]]*"(([^"\\]|\\.)*)"'
  HOOK_NOJQ_PATHS=()
  while [[ "$s" =~ $re ]]; do
    v="${BASH_REMATCH[3]}"
    s="${BASH_REMATCH[1]}"
    members=$((members + 1))
    len=${#v}
    if [ "$members" -gt "$HOOK_NOJQ_MAX_MEMBERS" ] || [ "$len" -gt "$HOOK_PATH_MAX" ]; then
      HOOK_NOJQ_PATHS=()
      return 2
    fi
    case "$v" in
      *"\\"*)
        out=""
        for (( i = 0; i < len; i++ )); do
          ch="${v:i:1}"
          if [ "$ch" = "\\" ]; then
            i=$((i + 1))
            ch="${v:i:1}"
            case "$ch" in
              '"'|"\\"|'/') ;;
              *) rc=1; continue 2 ;;
            esac
          fi
          out+="$ch"
        done
        ;;
      *) out="$v" ;;
    esac
    total=$((total + ${#out}))
    if [ "$total" -gt "$HOOK_NOJQ_PATHS_MAX" ]; then
      HOOK_NOJQ_PATHS=()
      return 2
    fi
    HOOK_NOJQ_PATHS=("$out" ${HOOK_NOJQ_PATHS[@]+"${HOOK_NOJQ_PATHS[@]}"})
  done
  return "$rc"
}

# hook_path_too_long <path> — 0 when <path> is longer than HOOK_PATH_MAX BYTES:
# no filesystem takes such a path, and resolving it component by component
# costs more than a hook can spend (AB#986 S1).
hook_path_too_long() {
  local LC_ALL=C
  [ "${#1}" -gt "$HOOK_PATH_MAX" ]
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

# --- spellings a case-insensitive filesystem resolves to one file (AB#741) ----
#
# On APFS (the macOS default) Board.env and board.env are one file, and because
# APFS also folds Unicode case and normalization, so are gate.json and
# gate.j<U+017F>on (the long s). A gate that compares the CALLER's spelling with
# the stored one is bypassed by every such alias, so the edit gate judges a path
# by what the filesystem stores, and decides containment by inode, not by string.

# realpath(1) is looked up at FIXED absolute locations only — never on PATH, which
# is the caller's to plant.
HOOK_REALPATH_BINS=(/bin/realpath /usr/bin/realpath)

# _hook_same_file <candidate> <path> — <candidate> is an absolute, newline-free
# spelling of the same file as <path>.
_hook_same_file() {
  case "$1" in
    ''|*$'\n'*) return 1 ;;
    /*) [ "$1" -ef "$2" ] ;;
    *) return 1 ;;
  esac
}

# hook_canonical_path <path> — hook_abs_path, then the longest EXISTING prefix
# re-spelled the way the filesystem stores it. A component that does not exist
# yet is left as given: it has no stored spelling to recover.
#
#   0  resolved; the existing prefix is spelled as stored (or there is none)
#   3  resolved, but the existing prefix KEEPS (part of) the caller's spelling:
#      no usable realpath, so a directory is re-spelled with the external
#      /bin/pwd -P (bash's builtin `pwd -P` echoes the caller's spelling back)
#      and an existing leaf is not re-spelled at all. Callers must then treat
#      the whole path's spelling as unverified.
#   1, 2  as hook_abs_path (2 = could not be safely resolved: deny)
#
# A re-spelling is used only when it names the same file (-ef) as the prefix.
hook_canonical_path() {
  local abs rc pre tail="" canon="" leaf="" rp
  abs="$(hook_abs_path "$1")"
  rc=$?
  [ "$rc" -eq 0 ] || return "$rc"
  pre="$abs"
  while [ "$pre" != "/" ] && [ ! -e "$pre" ]; do
    tail="/${pre##*/}$tail"
    pre="${pre%/*}"
    [ -n "$pre" ] || pre="/"
  done
  if [ "$pre" = "/" ]; then
    printf '%s' "${tail:-/}"
    return 0
  fi
  for rp in ${HOOK_REALPATH_BINS[@]+"${HOOK_REALPATH_BINS[@]}"}; do
    [ -x "$rp" ] || continue
    canon="$("$rp" -- "$pre" 2>/dev/null)" || canon=""
    if _hook_same_file "$canon" "$pre"; then
      printf '%s' "$canon$tail"
      return 0
    fi
  done
  if [ ! -d "$pre" ]; then
    leaf="/${pre##*/}"
    pre="${pre%/*}"
    [ -n "$pre" ] || pre="/"
  fi
  canon=""
  if [ -x /bin/pwd ]; then
    canon="$(cd -P -- "$pre" 2>/dev/null && /bin/pwd -P 2>/dev/null)" || canon=""
  fi
  _hook_same_file "$canon" "$pre" || canon="$pre"
  printf '%s' "${canon%/}$leaf$tail"
  return 3
}

# hook_rel_under <path> <dir> — when <path> is <dir> or lies below it, BY INODE,
# print the part of <path> below it (empty for <dir> itself) and return 0;
# otherwise return 1. The walk starts at <path>'s deepest existing ancestor and
# compares each ancestor with <dir> using -ef, so two spellings of one directory —
# a letter case, a Unicode fold, a firmlink (/System/Volumes/Data/...) — are the
# same directory here even where no string prefix matches.
hook_rel_under() {
  local p="$1" dir="$2" below=""
  [ -d "$dir" ] || return 1
  # One walk: a component that does not exist is never -ef anything, so it is
  # simply carried into <below> on the way up.
  while :; do
    if [ "$p" -ef "$dir" ]; then
      printf '%s' "${below#/}"
      return 0
    fi
    [ "$p" != "/" ] || return 1
    below="/${p##*/}$below"
    p="${p%/*}"
    [ -n "$p" ] || p="/"
  done
}

# hook_missing_tail <path> — the components of <path> that do not exist yet (no
# leading '/'; empty when <path> exists). Builtins only.
hook_missing_tail() {
  local p="$1" tail=""
  while [ "$p" != "/" ] && [ -n "$p" ] && [ ! -e "$p" ]; do
    tail="/${p##*/}$tail"
    p="${p%/*}"
  done
  printf '%s' "${tail#/}"
}

# hook_lc <s> — ASCII-only lowercase, byte-wise and locale-independent. It leaves
# non-ASCII alone on purpose: emulating the filesystem's Unicode folding is not
# attempted — hook_has_non_ascii lets a caller refuse to judge such a name.
hook_lc() {
  printf '%s' "$1" | LC_ALL=C tr '[:upper:]' '[:lower:]'
}

# hook_has_non_ascii <s> — 0 when <s> holds any byte outside 7-bit ASCII. No
# fork: the byte range is matched under the C locale, scoped to this function.
hook_has_non_ascii() {
  local LC_ALL=C
  case "$1" in
    *[$'\x80'-$'\xff']*) return 0 ;;
  esac
  return 1
}

# hook_fold_match <pattern> <name> — could <name> be a spelling of a name that
# <pattern> (ONE path component, already ASCII-lowercased, like <name>) matches,
# on a filesystem that folds case and Unicode? A sound OVER-approximation:
# '*' and '?' are glob wildcards within the component, and every run of
# non-ASCII bytes in <pattern> may fold to any string without '/' (APFS folds
# e.g. ß to ss, <U+017F> to s). ASCII folds only by case, which the caller has
# already removed. Matched byte-wise, under the C locale.
hook_fold_match() {
  local LC_ALL=C p="$1" re="" i ch na=0
  for (( i = 0; i < ${#p}; i++ )); do
    ch="${p:i:1}"
    case "$ch" in
      '*') re+='[^/]*'; na=0 ;;
      '?') re+='[^/]'; na=0 ;;
      [$'\x80'-$'\xff']) [ "$na" -eq 1 ] || re+='[^/]*'; na=1 ;;
      '.'|'+'|'('|')'|'['|']'|'{'|'}'|'^'|'$'|'|'|\\) re+="\\$ch"; na=0 ;;
      *) re+="$ch"; na=0 ;;
    esac
  done
  re="^$re\$"
  [[ "$2" =~ $re ]]
}

# hook_maybe_same_name <x> <y> — could two names that do NOT exist yet (so have
# no stored spelling) be one name on a folding filesystem? ASCII case is
# compared exactly; a non-ASCII run in either is taken to fold to anything.
hook_maybe_same_name() {
  local x y
  x="$(hook_lc "$1")"
  y="$(hook_lc "$2")"
  [ "$x" = "$y" ] && return 0
  if hook_has_non_ascii "$x"; then
    hook_has_non_ascii "$y" && return 0
    hook_fold_match "$x" "$y"
    return
  fi
  hook_has_non_ascii "$y" && hook_fold_match "$y" "$x"
}

# hook_maybe_same_path <a> <b> — could two absolute, symlink-resolved paths name
# the same (possibly not-yet-existing) file? Their deepest existing ancestors
# must be the same directory BY INODE, and the not-yet-existing tails must pair
# up name by name under hook_maybe_same_name. (If a folded spelling of an
# existing name were among the tail, that name would exist, so a tail can only
# fold onto names that are missing too.)
hook_maybe_same_path() {
  local a="$1" b="$2" ta="" tb="" x y
  while [ "$a" != "/" ] && [ -n "$a" ] && [ ! -e "$a" ]; do
    ta="${a##*/}/$ta"
    a="${a%/*}"
  done
  [ -n "$a" ] || a="/"
  while [ "$b" != "/" ] && [ -n "$b" ] && [ ! -e "$b" ]; do
    tb="${b##*/}/$tb"
    b="${b%/*}"
  done
  [ -n "$b" ] || b="/"
  [ "$a" -ef "$b" ] || return 1
  while [ -n "$ta" ] || [ -n "$tb" ]; do
    { [ -n "$ta" ] && [ -n "$tb" ]; } || return 1
    x="${ta%%/*}"; ta="${ta#*/}"
    y="${tb%%/*}"; tb="${tb#*/}"
    hook_maybe_same_name "$x" "$y" || return 1
  done
  return 0
}

# hook_single_link <path> — <path> has exactly one hard link (it is not another
# name of some other file). find(1)'s -links is POSIX and the same on BSD and
# GNU, unlike stat's format flags.
hook_single_link() {
  [ -n "$(find "$1" -prune -links 1 -print 2>/dev/null)" ]
}

# The git toplevel that OWNS a path. In a linked worktree this is the worktree
# root, not the main checkout — which is the whole point: the work-item marker
# travels with the worktree, so inheriting someone else's worktree is a fresh
# checkpoint rather than an inherited permission.
hook_git_toplevel() {
  local p="$1" d
  [ -n "$p" ] || return 1
  # Builtins only (AB#986 S1): a dirname fork per missing component made a path
  # of thousands of them cost seconds, and dirname(1) REFUSES a path over
  # PATH_MAX (1024 bytes on macOS), printing nothing — the walk then asked git
  # about the cwd, found no project, and the edit was allowed ungated.
  case "$p" in
    */*) d="${p%/*}"; [ -n "$d" ] || d="/" ;;
    *) d="." ;;
  esac
  while [ ! -d "$d" ]; do
    case "$d" in
      /|.) break ;;
      */*) d="${d%/*}"; [ -n "$d" ] || d="/" ;;
      *) d="." ;;
    esac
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
# <src> into $HOME/.claude current against the default branch of repo <int>?
#
#   0  current         1  stale         2  could not be determined
#
# HOOK_CURRENCY_REASON says why (names <src> and what differs). This is the ONE
# implementation of the judgment: the merge-to-main gate
# (gate-runtime-currency.sh) calls it, and the drain's resume preflight
# (home/skills/drain/SKILL.md § 0) sources this file and calls it.
#
# NOTHING FROM EITHER REPOSITORY IS EXECUTED. The hook runs outside the
# sandbox, and in the same-clone topology the projection source is the very
# working tree a sandboxed agent writes, so any script, hook, filter or
# config-named command in it would be agent-controlled code running
# unsandboxed (AB#698 review B1). Hence:
#   * no install.sh: the projection set is DATA (home/hooks/projection.list,
#     byte-equal to `install.sh --print-projection`, test-enforced), read as a
#     git BLOB from <int>'s default branch — what the default branch projects;
#   * the runtime links are checked here with readlink-style resolution
#     (hook_abs_path), not by install.sh --check. The other --check invariants
#     (rendered settings.json drift, secrets.env mode, core.hooksPath, jq, repo
#     purity) are OUT of this judgment; the drain preflight still runs --check;
#   * no `git status`: it can run fsmonitor, clean/smudge filters and
#     attribute-driven drivers. Uncommitted content is found by listing the
#     working tree with find(1) and hashing it with `hash-object --no-filters`,
#     which also sees IGNORED files under projected paths (they are projected
#     too) — only .DS_Store is exempt, as in install.sh's purity check;
#   * every git call goes through _hook_git (below), which neutralises the
#     config knobs that name commands for the subcommands used here.
#
# Current means ALL of:
#   * for every projection.list entry, the object id at <src> HEAD equals the
#     one at <int>'s LOCAL refs/remotes/origin/<default> (content hashes, so
#     they compare across clones; a worktree shares its clone's refs);
#   * <src>'s working tree equals its HEAD on those paths (no modified, missing,
#     untracked or ignored file);
#   * every runtime link the list names resolves into <src>, and the forge
#     directory holds no stray adapter.
# Nothing is fetched: the judgment is offline and only as fresh as that local
# ref. It guards against ACCIDENTAL staleness, not an adversary — the local ref
# can be moved (update-ref, a local fetch into refs/remotes/origin/*,
# symbolic-ref, init.defaultBranch); queue.sh fetches before it lands, so the
# real merge target stays correct either way.
HOOK_CURRENCY_REASON=""
HOOK_DIRTY=""
# The projection data and the harness marker, relative to a harness checkout.
# The hook's own path is <checkout>/$HOOK_HARNESS_MARKER by construction.
HOOK_HARNESS_MARKER='home/hooks/gate-runtime-currency.sh'
HOOK_PROJECTION_REL='home/hooks/projection.list'
HOOK_PROJECTION_HOOKS_DIR='home/hooks'
# An emptied or truncated projection list must not read as "nothing differs".
HOOK_PROJECTION_MIN=5

# _hook_git — git with every command-naming knob the subcommands used by the
# judgment could consult switched off, and the repo-redirecting environment
# dropped. Used for EVERY git call on a repository the hook does not own.
# Inventory (AB#698 review M4) of what the judgment runs: rev-parse,
# symbolic-ref, config --get, check-ref-format, cat-file -e / blob (never
# --textconv / --filters), ls-tree, hash-object --no-filters. None of these
# refreshes the index or diffs, so diff.external / textconv / filter drivers /
# hooks are not reachable. fsmonitor and the untracked cache are disabled too,
# the pager is off and hooksPath points nowhere — but those flags do NOT make an
# index-touching command safe: clean/smudge FILTERS are named per attribute and
# cannot be switched off this way (measured: a `git status` through this wrapper
# still ran a planted filter.<x>.clean). Never add status/diff/add/checkout or
# any other index-refreshing call to the judgment; the test "nothing from the
# projection source is executed" goes red if one is.
_hook_git() {
  env -u GIT_DIR -u GIT_WORK_TREE -u GIT_INDEX_FILE -u GIT_COMMON_DIR \
    -u GIT_OBJECT_DIRECTORY -u GIT_ALTERNATE_OBJECT_DIRECTORIES \
    -u GIT_CONFIG_PARAMETERS -u GIT_CONFIG_COUNT -u GIT_EXTERNAL_DIFF \
    git --no-pager -c core.fsmonitor=false -c core.untrackedCache=false \
    -c core.hooksPath=/dev/null -c diff.external= -c core.pager=cat "$@"
}

# hook_currency_branch <repo> — the repo's default-branch NAME, validated before
# it is ever spliced into refs/remotes/origin/<name>: a name carrying ~ ^ : @{
# or failing check-ref-format would let the ref text steer the comparison.
hook_currency_branch() {
  local d="$1" b
  b="$(_hook_git -C "$d" symbolic-ref --quiet --short refs/remotes/origin/HEAD 2>/dev/null)" || b=""
  b="${b#origin/}"
  [ -n "$b" ] || b="$(_hook_git -C "$d" config --get init.defaultBranch 2>/dev/null)" || b=""
  [ -n "$b" ] || b=main
  case "$b" in
    *'~'*|*'^'*|*':'*|*'@{'*|*' '*|*\\*|-*|*..*) return 1 ;;
  esac
  _hook_git check-ref-format --branch "$b" >/dev/null 2>&1 || return 1
  printf '%s' "$b"
}

# hook_is_harness <repo> — is <repo> a harness checkout? Keyed on the harness
# MARKER (this gate's own file) on the DEFAULT BRANCH — never the working tree,
# which the change being judged controls. HEAD is consulted only to WIDEN scope:
# a harness clone whose default-branch ref is missing or unusable is still in
# scope (and then refused as undeterminable), never silently skipped.
hook_is_harness() {
  local d="$1" b
  if b="$(hook_currency_branch "$d")" &&
     _hook_git -C "$d" cat-file -e "refs/remotes/origin/$b:$HOOK_HARNESS_MARKER" 2>/dev/null; then
    return 0
  fi
  _hook_git -C "$d" cat-file -e "HEAD:$HOOK_HARNESS_MARKER" 2>/dev/null
}

# _hook_excluded <base> <path> <space-separated names> — is <path> one of the
# named top-level entries of <base> (or under one)?
_hook_excluded() {
  local base="$1" path="$2" x
  local xs=()
  read -r -a xs <<<"$3"
  for x in ${xs[@]+"${xs[@]}"}; do
    case "$path" in
      "$base/$x"|"$base/$x/"*) return 0 ;;
    esac
  done
  return 1
}

# _hook_ls_tree_except <repo> <tree-ish> <space-separated names> — the tree's
# listing minus the named top-level entries. Content-addressed like a tree id,
# so it compares across clones. Non-zero when the tree does not resolve or
# lists nothing.
_hook_ls_tree_except() {
  local repo="$1" tree="$2" excl=" $3 " out l name kept=""
  out="$(_hook_git -C "$repo" ls-tree "$tree" 2>/dev/null)" || return 1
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

# _hook_link_ok <link> <target> — <link> is a symlink that resolves to <target>.
_hook_link_ok() {
  local link="$1" want got
  [ -L "$link" ] || return 1
  got="$(hook_abs_path "$link")" || return 1
  want="$(hook_abs_path "$2")" || return 1
  [ -e "$got" ] && [ "$got" = "$want" ]
}

# _hook_src_dirty <src> <path|excl>... — does <src>'s working tree differ from
# its HEAD under these paths? 0 clean, 1 dirty (HOOK_DIRTY names up to three
# paths), 2 undeterminable. Executes nothing from <src>: find(1) lists the
# tree, `hash-object --no-filters` hashes it raw.
_hook_src_dirty() {
  local src="$1" spec p ex out line meta path mode oid f rel i got g
  local tracked="" wt="" dirty="" n=0
  local paths=() modes=() oids=() hp=() ho=()
  shift
  HOOK_DIRTY=""
  for spec in "$@"; do
    p="${spec%%|*}"; ex=""
    case "$spec" in *'|'*) ex="${spec#*|}" ;; esac
    out="$(_hook_git -C "$src" ls-tree -r HEAD -- "$p" 2>/dev/null)" || return 2
    while IFS= read -r line; do
      [ -n "$line" ] || continue
      meta="${line%%	*}"; path="${line#*	}"
      case "$path" in \"*) return 2 ;; esac   # a name git must quote: not judged
      _hook_excluded "$p" "$path" "$ex" && continue
      tracked="$tracked$path
"
      paths+=("$path"); modes+=("${meta%% *}"); oids+=("${meta##* }")
    done <<<"$out"
    while IFS= read -r -d '' f; do
      rel="${f#"$src"/}"
      case "$rel" in *'
'*) return 2 ;; esac
      case "${rel##*/}" in .DS_Store) continue ;; esac
      _hook_excluded "$p" "$rel" "$ex" && continue
      wt="$wt$rel
"
    done < <(find "$src/$p" \( -type f -o -type l \) -print0 2>/dev/null)
  done

  # Added (untracked OR ignored) and removed files.
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    dirty="$dirty${dirty:+ }$line"; n=$((n + 1))
  done < <(LC_ALL=C comm -3 <(printf '%s' "$tracked" | LC_ALL=C sort) \
                             <(printf '%s' "$wt" | LC_ALL=C sort) | tr -d '\t')

  # Changed content or mode, for files present on both sides.
  i=0
  while [ "$i" -lt "${#paths[@]}" ]; do
    f="$src/${paths[$i]}"; mode="${modes[$i]}"; oid="${oids[$i]}"
    if [ -e "$f" ] || [ -L "$f" ]; then
      case "$mode" in
        120000)
          got=""
          if [ -L "$f" ]; then
            got="$(printf '%s' "$(readlink "$f")" | _hook_git hash-object --no-filters --stdin 2>/dev/null)" || return 2
          fi
          [ "$got" = "$oid" ] || { dirty="$dirty${dirty:+ }${paths[$i]}"; n=$((n + 1)); }
          ;;
        100755|100644)
          if [ -L "$f" ] || [ ! -f "$f" ]; then
            dirty="$dirty${dirty:+ }${paths[$i]}"; n=$((n + 1))
          elif { [ "$mode" = 100755 ] && [ ! -x "$f" ]; } || { [ "$mode" = 100644 ] && [ -x "$f" ]; }; then
            dirty="$dirty${dirty:+ }${paths[$i]}"; n=$((n + 1))
          else
            hp+=("${paths[$i]}"); ho+=("$oid")
          fi
          ;;
        *) return 2 ;;   # a submodule or other entry this check cannot judge
      esac
    fi
    i=$((i + 1))
  done
  if [ "${#hp[@]}" -gt 0 ]; then
    out="$(printf '%s\n' "${hp[@]}" | _hook_git -C "$src" hash-object --no-filters --stdin-paths 2>/dev/null)" || return 2
    i=0
    while IFS= read -r g; do
      [ "$i" -lt "${#ho[@]}" ] || return 2
      [ "$g" = "${ho[$i]}" ] || { dirty="$dirty${dirty:+ }${hp[$i]}"; n=$((n + 1)); }
      i=$((i + 1))
    done <<<"$out"
    [ "$i" -eq "${#ho[@]}" ] || return 2
  fi

  [ "$n" -eq 0 ] && return 0
  HOOK_DIRTY="$(printf '%s' "$dirty" | cut -d' ' -f1-3)"
  [ "$n" -gt 3 ] && HOOK_DIRTY="$HOOK_DIRTY (+$((n - 3)) more)"
  return 1
}

# shellcheck disable=SC2034  # HOOK_CURRENCY_REASON is read by the callers
hook_runtime_currency() {
  local src="$1" int="$2"
  local claude top branch base list line kind p link glob excl a b want name
  local count=0 has_hooks=0 differs="" linkbad="" problems="" expected out drc
  local specs=()
  HOOK_CURRENCY_REASON=""
  local undet="runtime currency could not be determined:"

  if [ -z "$src" ] || [ -z "$int" ] || [ -z "${HOME:-}" ]; then
    HOOK_CURRENCY_REASON="$undet projection source, integrating repo or HOME is unset"
    return 2
  fi
  top="$(_hook_git -C "$src" rev-parse --show-toplevel 2>/dev/null)" || top=""
  if [ "$top" != "$src" ]; then
    HOOK_CURRENCY_REASON="$undet projection source $src is not the top of a git checkout"
    return 2
  fi
  if ! _hook_git -C "$src" rev-parse --verify --quiet 'HEAD^{commit}' >/dev/null 2>&1; then
    HOOK_CURRENCY_REASON="$undet projection source $src has no resolvable HEAD"
    return 2
  fi
  if ! branch="$(hook_currency_branch "$int")"; then
    HOOK_CURRENCY_REASON="$undet $int names no usable default branch (origin/HEAD / init.defaultBranch is not a valid branch name)"
    return 2
  fi
  base="refs/remotes/origin/$branch"
  if ! _hook_git -C "$int" rev-parse --verify --quiet "$base^{commit}" >/dev/null 2>&1; then
    HOOK_CURRENCY_REASON="$undet $int has no local origin/$branch to compare the projection source $src with"
    return 2
  fi
  if ! list="$(_hook_git -C "$int" cat-file blob "$base:$HOOK_PROJECTION_REL" 2>/dev/null)"; then
    HOOK_CURRENCY_REASON="$undet origin/$branch of $int carries no $HOOK_PROJECTION_REL"
    return 2
  fi

  claude="$HOME/.claude"
  [ -L "$claude" ] && linkbad="$claude is a symlink"

  while IFS= read -r line; do
    case "$line" in ''|'#'*) continue ;; esac
    IFS='|' read -r kind p link glob excl <<<"$line"
    case "$p" in
      ''|/*|..|../*|*/..|*/../*|*:*)
        HOOK_CURRENCY_REASON="$undet $HOOK_PROJECTION_REL names an unusable path '$p'"
        return 2 ;;
    esac
    case "$kind" in
      link|each|content) ;;
      *) HOOK_CURRENCY_REASON="$undet $HOOK_PROJECTION_REL has an unknown entry kind '$kind'"
         return 2 ;;
    esac
    count=$((count + 1))
    [ "$kind" = link ] && [ "$p" = "$HOOK_PROJECTION_HOOKS_DIR" ] && has_hooks=1

    # (1) content at the source's HEAD vs the default branch
    if [ -z "$excl" ]; then
      a="$(_hook_git -C "$src" rev-parse --verify --quiet "HEAD:$p" 2>/dev/null)" || a=""
      b="$(_hook_git -C "$int" rev-parse --verify --quiet "$base:$p" 2>/dev/null)" || b=""
    else
      a="$(_hook_ls_tree_except "$src" "HEAD:$p" "$excl")" || a=""
      b="$(_hook_ls_tree_except "$int" "$base:$p" "$excl")" || b=""
    fi
    if [ -z "$a" ] || [ -z "$b" ]; then
      HOOK_CURRENCY_REASON="$undet '$p' does not resolve at both $src HEAD and $int origin/$branch"
      return 2
    fi
    [ "$a" = "$b" ] || differs="$differs${differs:+, }$p"
    specs+=("$p|$excl")

    # (2) the runtime links
    case "$kind" in
      link)
        _hook_link_ok "$claude/$link" "$src/$p" || linkbad="$linkbad${linkbad:+, }$link"
        ;;
      each)
        out="$(_hook_git -C "$src" ls-tree "HEAD:$p" 2>/dev/null)" || {
          HOOK_CURRENCY_REASON="$undet '$p' is not a directory at $src HEAD"
          return 2
        }
        expected=" "
        while IFS= read -r a; do
          [ -n "$a" ] || continue
          name="${a#*	}"
          _hook_excluded "$p" "$p/$name" "$excl" && continue
          case "$a" in 120000\ *) continue ;; esac          # a symlink is never projected
          case "$glob" in
            */) case "$a" in *" tree "*) ;; *) continue ;; esac
                # shellcheck disable=SC2254  # the glob is the pattern, by design
                case "$name" in ${glob%/}) ;; *) continue ;; esac ;;
            *)  case "$a" in *" blob "*) ;; *) continue ;; esac
                # shellcheck disable=SC2254
                case "$name" in $glob) ;; *) continue ;; esac ;;
          esac
          expected="$expected$name "
          _hook_link_ok "$claude/$link/$name" "$src/$p/$name" || linkbad="$linkbad${linkbad:+, }$link/$name"
        done <<<"$out"
        # A file-glob projection must hold nothing else: a stray file there is
        # an adapter the forge dispatcher would source.
        case "$glob" in
          */) ;;
          *)
            while IFS= read -r -d '' a; do
              name="${a##*/}"
              case "$expected" in *" $name "*) continue ;; esac
              linkbad="$linkbad${linkbad:+, }$link/$name (stray)"
            done < <(find "$claude/$link" -maxdepth 1 -name "$glob" -print0 2>/dev/null)
            ;;
        esac
        ;;
    esac
  done <<<"$list"

  if [ "$count" -lt "$HOOK_PROJECTION_MIN" ] || [ "$has_hooks" -ne 1 ]; then
    HOOK_CURRENCY_REASON="$undet $HOOK_PROJECTION_REL on origin/$branch of $int lists $count entries (at least $HOOK_PROJECTION_MIN, including $HOOK_PROJECTION_HOOKS_DIR, are required)"
    return 2
  fi

  _hook_src_dirty "$src" "${specs[@]}"
  drc=$?
  if [ "$drc" -eq 2 ]; then
    HOOK_CURRENCY_REASON="$undet the working tree of $src could not be compared with its HEAD"
    return 2
  fi

  [ -n "$differs" ] && problems="differs from origin/$branch in: $differs"
  [ "$drc" -eq 1 ] && problems="$problems${problems:+; }uncommitted or untracked changes to projected content: $HOOK_DIRTY"
  [ -n "$linkbad" ] && problems="$problems${problems:+; }runtime links not projected from it: $linkbad"

  if [ -n "$problems" ]; then
    HOOK_CURRENCY_REASON="the runtime projected from $src is STALE against origin/$branch of $int — $problems"
    return 1
  fi
  HOOK_CURRENCY_REASON="the runtime projected from $src is current against origin/$branch of $int"
  return 0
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
  # BYTE semantics, and indexed (not +=) appends — both measured under macOS
  # /bin/bash 3.2, where a 64 KB command of short words (a measurement point,
  # not a limit; the runtime-currency hook caps queue-mentioning commands
  # separately) took 6.1s: in a UTF-8
  # locale every ${s:i:N} / ${win:j:1} walks characters, and `arr+=(x)` walks
  # the array from its head each time, so both grew super-linearly. Under C the
  # offsets are bytes (HOOK_TOKEN_STARTS are byte offsets; hook_scan_env_prefix
  # slices under C too), and a delimiter is ASCII, which no UTF-8 continuation
  # byte can equal, so the tokens are identical. Same input: 2.2s.
  local LC_ALL=C
  local s="$1" n i=0 ch nxt prev q="" cur="" started=0 start=0 nt=0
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
          HOOK_TOKENS[nt]="$cur"; HOOK_TOKEN_STARTS[nt]="$start"; nt=$((nt + 1)); cur=""; started=0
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
          HOOK_TOKENS[nt]="$cur"; HOOK_TOKEN_STARTS[nt]="$start"; nt=$((nt + 1)); cur=""; started=0
        fi
        nxt="${win:j+1:1}"
        case "$ch$nxt" in
          '&&'|'||')
            HOOK_TOKENS[nt]="$ch$nxt"; HOOK_TOKEN_STARTS[nt]="$i"; nt=$((nt + 1)); i=$((i + 2)) ;;
          *)
            case "$ch" in
              '
') HOOK_TOKENS[nt]=";" ;;
              *) HOOK_TOKENS[nt]="$ch" ;;
            esac
            HOOK_TOKEN_STARTS[nt]="$i"; nt=$((nt + 1)); i=$((i + 1)) ;;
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
    HOOK_TOKENS[nt]="$cur"; HOOK_TOKEN_STARTS[nt]="$start"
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
  # C locale: HOOK_TOKEN_STARTS are byte offsets (see hook_tokenize).
  local LC_ALL=C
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
# hook_log_event <event> <hook> <project> <path> <reason> [detail]
#   event: deny | override | override-unused | fault | context
#
# ALWAYS returns 0, and every failure mode is swallowed: the evidence log is
# bookkeeping, and bookkeeping must never be able to change a gate decision.
# That makes it BEST-EFFORT — fine for the record of a refusal (the refusal
# stands whether or not it was written), NOT fine for a record that licenses a
# bypass; that one goes through hook_log_event_checked.
hook_log_event() {
  _hook_log_line "$@" || return 0
  _hook_log_append || true
  return 0
}

# hook_log_event_checked — same arguments; returns 0 ONLY when the record is
# verifiably in the log afterwards (the exact line is found in the file), and
# non-zero otherwise. A caller that grants something on the strength of "this
# is recorded" must refuse when this fails (AB#698 / REQ-711).
hook_log_event_checked() {
  _hook_log_line "$@" || return 1
  [ -n "${HOME:-}" ] || return 1
  local log="$HOME/.claude/gate-log.jsonl"
  # A symlinked or non-regular log is not a log this hook can vouch for.
  if [ -L "$log" ] || { [ -e "$log" ] && [ ! -f "$log" ]; }; then
    return 1
  fi
  _hook_log_append || return 1
  grep -qxF -- "$HOOK_LOG_LINE" "$log" 2>/dev/null
}

HOOK_LOG_LINE=""
# _hook_log_line <event> <hook> <project> <path> <reason> [detail] — builds the
# record into HOOK_LOG_LINE; non-zero when it cannot (no HOME, jq failed).
_hook_log_line() {
  local event="$1" hook="$2" project="$3" path="$4" reason="$5" detail="${6:-}"
  HOOK_LOG_LINE=""
  [ -n "${HOME:-}" ] || return 1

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

  HOOK_LOG_LINE="$(jq -nc \
    --arg ts "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
    --arg event "$event" \
    --arg hook "$hook" \
    --arg project "$project" \
    --arg path "$path" \
    --arg reason "$reason" \
    --arg detail "$detail" \
    '{ts:$ts, event:$event, hook:$hook, project:$project, path:$path, reason:$reason, detail:$detail}
     | if .detail == "" then del(.detail) else . end' 2>/dev/null)" || return 1
  [ -n "$HOOK_LOG_LINE" ]
}

# _hook_log_append — append HOOK_LOG_LINE; returns the append's own status.
#
# The log records denials and overrides and can quote a command line, so it is
# created private and kept private — a world-readable audit trail is its own
# disclosure. The mode is repaired BEFORE the append, and to EXACTLY
# -rw-------: the old after-the-fact check matched '????------*', which a mode
# of 000 ('----------') matches too, so an unwritable log was never repaired
# and every later record vanished silently (AB#698 review M1).
_hook_log_append() {
  local log dir mode
  [ -n "${HOME:-}" ] && [ -n "$HOOK_LOG_LINE" ] || return 1
  log="$HOME/.claude/gate-log.jsonl"
  dir="${log%/*}"  # pure bash: the log helpers must not need coreutils on PATH
  {
    ( umask 077; mkdir -p "$dir" )
    if [ ! -e "$log" ]; then
      ( umask 077; : >>"$log" )
    fi
  } 2>/dev/null
  if [ -f "$log" ]; then
    mode="$(ls -ld "$log" 2>/dev/null)"
    mode="${mode%% *}"
    [ "${mode:0:10}" = "-rw-------" ] || chmod 600 "$log" 2>/dev/null
  fi
  { printf '%s\n' "$HOOK_LOG_LINE" >>"$log"; } 2>/dev/null
}

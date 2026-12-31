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
# Two gates do not. The merge gate refuses a call whose raw text may hold the
# merge onto the default branch (gate-runtime-currency.sh, AB#1041). The
# tracked-edit gate refuses an edit in a GATED project (AB#986): there a missing
# jq denies, because a gate that a missing host tool switches off is a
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
# stderr and recording the fault. Callers then exit 0 (fail open, but loudly);
# what a gate refuses without jq it refuses before it asks this.
# hook_jq_runs, not `command -v`: the latter finds the neutral jq FUNCTION and so
# answers "present" when no jq binary is installed (AB#1054).
hook_require_jq() {
  local hook="$1"
  hook_jq_runs && return 0
  echo "WARNING: $hook cannot run: $(hook_jq_cause)." >&2
  echo "         The default-branch guard is INERT for this session, and so is the" >&2
  echo "         tracked-edit gate outside projects that declare protected paths in" >&2
  echo "         .claude/gate.json (inside one it refuses every edit) — the default branch is NOT being" >&2
  echo "         enforced. The merge gate still refuses a command that may hold the governed" >&2
  echo "         merge. Install jq, or start the session from a shell whose PATH includes it." >&2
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

# --- the installed release (AB#1041 / REQ-1032) -------------------------------
#
# hook_runtime_currency <release dir> — does the runtime in $HOME/.claude match
# the release declared for the machine? <release dir> is the installed copy the
# caller belongs to, resolved: <store>/releases/<tag>.
#
#   0  matches         1  differs         2  could not be determined
#
# HOOK_CURRENCY_REASON says why and names what differs; HOOK_CURRENCY_KIND is
# matches, differs, undeclared (a 2: no release is declared) or undetermined.
# This is the ONE implementation of the judgment: the merge-to-main gate
# (gate-runtime-currency.sh) calls it, and the drain's resume preflight
# (home/skills/drain/SKILL.md § 0) sources this file and calls it. Its
# comparison of a release with its manifest (hook_release_copy_problem) is also
# the one scripts/install.sh verifies a release with, before it anchors the
# manifest to the commit it fetched from origin.
#
# It matches when ALL of this holds:
#   * the store's `current` names <release dir>, a release the store holds;
#   * that release is what its manifest records: every file's bytes and execute
#     bit, every link's target, nothing missing, nothing added, all of it sealed
#     read-only;
#   * every link home/hooks/projection.list of that release names stands in
#     ~/.claude, leads through the store's `current` and resolves into the
#     release, and the forge directory holds no stray adapter.
# Everything else, a comparison that cannot be completed included, is not a match.
#
# NOTHING IS EXECUTED FROM THE RELEASE OR FROM ANY REPOSITORY, nothing is fetched
# and nothing is written: the callers source this file from the installed copy,
# and what is judged is read as data by find, readlink, jq and the sha256 tool.
# No git runs in the comparison, so no git configuration is read. The functions
# below use no here-document and no here-string either: bash 3.2 writes one to a
# file in /tmp, and install.sh allows itself none (SR-43).
#
# What `install.sh --check` sees and this does not: whether origin publishes the
# release and still names the same commit (a manifest rewritten together with its
# files matches here), the rendered settings, the external-skills allowlist, who
# may write the store, and a switch that a killed run left half done.
HOOK_CURRENCY_REASON=""
HOOK_CURRENCY_KIND=""
HOOK_RELEASE=""
HOOK_RELEASE_STORE=""
HOOK_RELEASE_MANIFEST='.release.json'
HOOK_RELEASE_SCHEMA='harness-release/v1'
# The harness marker, relative to a harness checkout or a release: the gate's own
# path is <release>/$HOOK_HARNESS_MARKER by construction.
HOOK_HARNESS_MARKER='home/hooks/gate-runtime-currency.sh'
HOOK_PROJECTION_REL='home/hooks/projection.list'
HOOK_PROJECTION_HOOKS_DIR='home/hooks'
# An emptied or truncated projection list must not read as "nothing differs".
HOOK_PROJECTION_MIN=5

# hook_release_name_ok <name> — a release name: a tag that is also a plain
# directory name.
hook_release_name_ok() {
  case "$1" in
    ''|[!A-Za-z0-9]*|*[!A-Za-z0-9._+-]*|*.lock|*..*) return 1 ;;
  esac
  [ "${#1}" -le 128 ]
}

# hook_show_text <text> — a name this code did not write as it may stand in a
# message: one line of printable ASCII, as install.sh's show_text prints it.
hook_show_text() {
  local LC_ALL=C
  case "$1" in
    *[!\ -~]*) printf '%s' "$1" | LC_ALL=C tr '\n\t' '  ' | LC_ALL=C tr -c '[:print:]' '?' ;;
    *) printf '%s' "$1" ;;
  esac
}

# hook_release_manifest_problem <dir> <tag> — print why <dir> is not release
# <tag> by its manifest's shape, and return 1; nothing and 0 when the manifest
# describes it. Exactly one JSON document is taken: `jq -e` alone passes an empty
# file on jq 1.6. A file's "mode" (git's) is recorded for all files or for none.
hook_release_manifest_problem() {
  local m="$1/$HOOK_RELEASE_MANIFEST"
  if [ -L "$m" ] || [ ! -f "$m" ]; then
    echo "has no manifest ($HOOK_RELEASE_MANIFEST)"
    return 1
  fi
  if ! jq -en --arg tag "$2" --arg schema "$HOOK_RELEASE_SCHEMA" \
      '[inputs] | length == 1 and (.[0] |
       type == "object" and .schema == $schema and .tag == $tag and (.commit | type == "string")
       and (.tree | type == "string")
       and (.files | type == "array") and (.files | length > 0)
       and (.files | all(type == "object" and (.path | type == "string")
                         and (.sha256 | type == "string") and (.blob | type == "string")))
       and (.files | all(has("mode") | not) or all(.mode == "100644" or .mode == "100755"))
       and ((.links // []) | type == "array")
       and ((.links // []) | all(type == "object" and (.path | type == "string") and (.target | type == "string"))))' \
      "$m" >/dev/null 2>&1; then
    echo "has a manifest that does not describe release $2"
    return 1
  fi
  return 0
}

# hook_link_target_problem <link path in the release> <target> — why a symlink in
# a release could point outside it (SR-11), or nothing. Admitted: a relative
# target whose leading '..' components climb no higher than the release root,
# followed by no '..' at all. That shape stays inside the release however other
# links inside it resolve (each obeys the same rule), where a '..' after a
# component could climb out through a link to a shallower directory.
hook_link_target_problem() {
  local path="$1" target="$2" depth=0 c seen_name=0
  local -a parts=()
  case "$target" in
    '') echo "has an empty target"; return 1 ;;
    /*) echo "has an absolute target ($(hook_show_text "$target"))"; return 1 ;;
  esac
  IFS=/ read -r -a parts < <(printf '%s\n' "$path")
  for c in ${parts[@]+"${parts[@]}"}; do
    [ -z "$c" ] || depth=$((depth + 1))
  done
  depth=$((depth - 1))
  parts=()
  IFS=/ read -r -a parts < <(printf '%s\n' "$target")
  for c in ${parts[@]+"${parts[@]}"}; do
    case "$c" in
      ''|.) ;;
      ..)
        if [ "$seen_name" -eq 1 ]; then echo "has a '..' after a name in its target ($(hook_show_text "$target"))"; return 1; fi
        depth=$((depth - 1))
        if [ "$depth" -lt 0 ]; then echo "points above the release ($(hook_show_text "$target"))"; return 1; fi
        ;;
      *) seen_name=1 ;;
    esac
  done
  return 0
}

# hook_release_hasher — the sha256 tool, as an array in HOOK_RELEASE_HASHER
# (sha256sum, else shasum); 1 when there is neither.
HOOK_RELEASE_HASHER=()
hook_release_hasher() {
  [ "${#HOOK_RELEASE_HASHER[@]}" -eq 0 ] || return 0
  if command -v sha256sum >/dev/null 2>&1; then
    HOOK_RELEASE_HASHER=(sha256sum)
  elif command -v shasum >/dev/null 2>&1; then
    HOOK_RELEASE_HASHER=(shasum -a 256)
  else
    return 1
  fi
}

# _hook_link_text <link> — its target, whole, into HOOK_LINK_TEXT: a newline it
# ends in is part of it, and a command substitution alone would drop that. 1 when
# it could not be read.
HOOK_LINK_TEXT=""
_hook_link_text() {
  HOOK_LINK_TEXT="$(readlink -n "$1" 2>/dev/null && printf .)" || return 1
  HOOK_LINK_TEXT="${HOOK_LINK_TEXT%.}"
}

# _hook_lines <text> — its lines, and nothing at all for an empty text.
_hook_lines() { [ -z "$1" ] || printf '%s\n' "$1"; }

# _hook_release_find <dir> <find expression...> — what it finds below <dir>, one
# relative path per line, sorted. A newline in a name is printed as \001, so such
# a name is one line and never one a manifest lists. Non-zero when find could not
# look everywhere (the callers have pipefail on, and LC_ALL=C).
_hook_release_find() {
  local dir="$1"
  shift
  (cd "$dir" && find . -mindepth 1 "$@" -print0) 2>/dev/null \
    | tr '\n\0' '\001\n' | sed 's|^\./||' | sort
}

# hook_release_exec_problem <dir> <paths> — print the first file under <dir>
# whose execute bit is not what the release records, and return 1 (SR-32);
# nothing and 0 when none differs. <paths> are the executable files (git mode
# 100755), one per line. As install.sh exports them, an executable has all three
# execute bits (0555) and any other file, the manifest included, has none (0444):
# a hook without its bit exits 126, which Claude Code does not read as a refusal.
# Then the first entry with any other permission changed (AB#1039): a file that is
# not exactly 0444 or 0555, above all one you can write, or a directory not
# everyone can read and search. 2 when the modes could not be read.
# shellcheck disable=SC2030  # meant to stay in this subshell
hook_release_exec_problem() (
  export LC_ALL=C
  set +e
  set -o pipefail
  want="$(_hook_lines "$2" | sort)" || { printf 'its execute bits could not be read'; exit 2; }
  [ -n "$want" ] || [ -z "$2" ] || { printf 'its execute bits could not be read'; exit 2; }
  # shellcheck disable=SC2015  # either assignment failing is the same refusal
  all="$(_hook_release_find "$1" -type f -perm -111)" \
    && any="$(_hook_release_find "$1" -type f \( -perm -100 -o -perm -010 -o -perm -001 \))" \
    || { printf 'its execute bits could not be read'; exit 2; }
  p="$(comm -23 <(_hook_lines "$want") <(_hook_lines "$all"))"
  if [ -n "$p" ]; then
    printf '%s is not executable, but the release has it executable' "$(hook_show_text "${p%%$'\n'*}")"
    exit 1
  fi
  p="$(comm -13 <(_hook_lines "$want") <(_hook_lines "$any"))"
  if [ -n "$p" ]; then
    printf '%s is executable, but the release does not have it executable' "$(hook_show_text "${p%%$'\n'*}")"
    exit 1
  fi
  # Compared as text too: comm says nothing when it could not run.
  [ "$want" = "$all" ] && [ "$want" = "$any" ] || { printf 'its execute bits could not be read'; exit 2; }
  p="$(cd "$1" && find . \( -type f ! -perm 444 ! -perm 555 \) -o \( -type d ! -perm -555 \) | sort)" \
    || { printf 'its permissions could not be read'; exit 2; }
  if [ -n "$p" ]; then
    p="${p%%$'\n'*}" p="${p#./}"
    # stat -c before stat -f: GNU's -f means something else and prints on stdout.
    # %Mp holds the set-id and sticky bits, which %Lp leaves out.
    m="$(stat -c '%a' "$1/$p" 2>/dev/null || stat -f '%Mp%Lp' "$1/$p" 2>/dev/null)"
    [ -z "$m" ] || m="$(printf '%o' "$((8#$m))")"
    printf '%s has mode %s, not the one a release is sealed with' "$(hook_show_text "$p")" "${m:-unknown}"
    exit 1
  fi
  exit 0
)

# hook_release_copy_problem <dir> <tag> — is <dir> exactly what its manifest says
# release <tag> is (SR-5, R5)? Every file is re-hashed (sha256) and every link
# re-read; anything the manifest does not list — a file, a link, a directory, a
# fifo — is refused, as is a link target that could leave the release (SR-11),
# anything not owned by you or writable by group/others, and a directory you can
# write (a release is sealed read-only, SR-20). Offline, and it writes nothing.
# Prints the problem and returns 1 when the copy differs, 2 when that could not be
# told; nothing and 0 when it matches. Execute bits are the caller's to compare
# (hook_release_exec_problem): install.sh holds them against the commit's tree,
# hook_runtime_currency against the manifest.
# shellcheck disable=SC2030,SC2031  # meant to stay in this subshell
hook_release_copy_problem() (
  export LC_ALL=C
  set +e
  set -o pipefail
  dir="$1" tag="$2" m="$1/$HOOK_RELEASE_MANIFEST" part=0
  why="$(hook_release_manifest_problem "$dir" "$tag")" || { printf '%s\n' "$why"; exit 2; }
  hook_release_hasher || { echo "cannot be re-hashed: neither sha256sum nor shasum is on PATH"; exit 2; }
  uid="$(id -u)" && [ -n "$uid" ] || { echo "cannot be verified: your user id could not be read"; exit 2; }
  p="$(cd "$dir" && find . \( ! -user "$uid" -o \( \( -perm -020 -o -perm -002 \) ! -type l \) \) -print 2>/dev/null)" || part=1
  if [ -n "$p" ]; then
    p="${p%%$'\n'*}"
    echo "holds $(hook_show_text "${p#./}"), which is not yours, or which group or others can write"
    exit 1
  fi
  if ! files="$(jq -r '.files[] | [.path, .sha256] | @tsv' "$m" 2>/dev/null)" \
     || ! links="$(jq -r '(.links // [])[] | [.path, .target] | @tsv' "$m" 2>/dev/null)"; then
    echo "has a manifest that cannot be read"
    exit 2
  fi
  # shellcheck disable=SC2015  # any assignment failing is the same refusal
  fpaths="$(_hook_lines "$files" | cut -f1)" && lpaths="$(_hook_lines "$links" | cut -f1)" \
    && want_f="$({ printf '%s\n' "$fpaths"; printf '%s\n' "$HOOK_RELEASE_MANIFEST"; } | sort)" \
    && want_l="$(_hook_lines "$lpaths" | sort)" \
    && want_d="$({ printf '%s\n' "$fpaths"; _hook_lines "$lpaths"; } \
         | awk '{ while (match($0, /\/[^\/]*$/)) { $0 = substr($0, 1, RSTART - 1); print } }' | sort -u)" \
    || { echo "has a manifest that cannot be read"; exit 2; }
  # What is there, by type, against what the manifest lists.
  got_f="$(_hook_release_find "$dir" -type f)" || part=1
  got_l="$(_hook_release_find "$dir" -type l)" || part=1
  got_o="$(_hook_release_find "$dir" ! -type f ! -type l ! -type d)" || part=1
  # Neither is ever empty: the manifest is itself a file of the release.
  [ -n "$want_f" ] && [ -n "$got_f" ] || { echo "could not be read in full: its files could not be listed"; exit 2; }
  if [ "$want_f" != "$got_f" ] || [ "$want_l" != "$got_l" ] || [ -n "$got_o" ]; then
    # Where find could not look everywhere, what it did not find may well be there:
    # only what it found and the manifest does not list (after comm's tab) differs.
    seen='p'
    [ "$part" -eq 0 ] || seen=$'/^\t/p'
    # DEFERRED: AB#1134 (CR-16)
    p="$(comm -3 <(_hook_lines "$want_f") <(_hook_lines "$got_f") | sed -n "$seen")" p="${p%%$'\n'*}"
    [ -n "$p" ] || { p="$(comm -3 <(_hook_lines "$want_l") <(_hook_lines "$got_l") | sed -n "$seen")" p="${p%%$'\n'*}"; }
    [ -n "$p" ] || p="${got_o%%$'\n'*}"
    if [ -z "$p" ]; then
      p="$(comm -23 <(printf '%s\n' "$want_f" "$want_l" | sort) <(printf '%s\n' "$got_f" "$got_l" | sort))" p="${p#$'\n'}"
      echo "could not be read in full: not every directory could be searched, and $(hook_show_text "${p%%$'\n'*}") was not found"
      exit 2
    fi
    case "$p" in
      $'\t'*) echo "holds $(hook_show_text "${p#$'\t'}"), which its manifest does not list (or not as that type)" ;;
      *) echo "is missing $(hook_show_text "$p"), which its manifest lists (or holds it as another type)" ;;
    esac
    exit 1
  fi
  # Directories: only the parents of what the manifest lists.
  got_d="$(_hook_release_find "$dir" -type d)" || part=1
  if [ "$want_d" != "$got_d" ]; then
    p="$(comm -13 <(_hook_lines "$want_d") <(_hook_lines "$got_d"))"
    [ -n "$p" ] || { echo "could not be read in full: its directories could not be listed"; exit 2; }
    echo "holds the directory $(hook_show_text "${p%%$'\n'*}"), which its manifest does not account for"
    exit 1
  fi
  # Sealed: no directory of a release may be written, by you either (SR-20).
  p="$(cd "$dir" && find . -type d -perm -200 -print 2>/dev/null)" || part=1
  if [ -n "$p" ]; then
    p="${p%%$'\n'*}" p="${p#./}"
    echo "holds the directory $(hook_show_text "${p:-.}") writable — a release is sealed read-only once exported"
    exit 1
  fi
  # Content: the sha256 of every file.
  # DEFERRED: AB#1134 (R23)
  shas="$( (cd "$dir" && printf '%s\n' "$fpaths" | tr '\n' '\0' | xargs -0 "${HOOK_RELEASE_HASHER[@]}") 2>/dev/null \
    | cut -c1-64)" || {
      p="$(cd "$dir" && find . -type f ! -perm -400 -print 2>/dev/null)" p="${p%%$'\n'*}"
      echo "could not be re-hashed${p:+: you cannot read $(hook_show_text "${p#./}")}"
      exit 2
    }
  got="$(paste <(printf '%s\n' "$fpaths") <(printf '%s\n' "$shas"))"
  if [ "$got" != "$files" ]; then
    p="$(paste <(printf '%s\n' "$files") <(printf '%s\n' "$got") \
         | awk -F'\t' '($1 "\t" $2) != ($3 "\t" $4) && !n++ { print $1 }')"
    echo "has $(hook_show_text "${p:-a file}") whose content is not what its manifest records"
    exit 1
  fi
  # Links: the recorded target, of a shape that stays inside the release.
  while IFS=$'\t' read -r p want; do
    [ -n "$p" ] || continue
    _hook_link_text "$dir/$p" || { echo "has the link $(hook_show_text "$p"), which could not be read"; exit 2; }
    got="$HOOK_LINK_TEXT"
    if [ "$got" != "$want" ]; then
      echo "has the link $(hook_show_text "$p") pointing to $(hook_show_text "$got"), not to $(hook_show_text "$want") as its manifest records"
      exit 1
    fi
    if ! why="$(hook_link_target_problem "$p" "$got")"; then
      echo "has the link $(hook_show_text "$p"), which $why"
      exit 1
    fi
  done < <(_hook_lines "$links")
  [ "$part" -eq 0 ] || { echo "could not be read in full"; exit 2; }
  exit 0
)

# hook_declared_release <release dir> — which release does the store that
# <release dir> lies in declare? Sets HOOK_RELEASE and HOOK_RELEASE_STORE and
# returns 0; 1 when none is declared (the store's `current` is missing, or
# <release dir> is no release's: the runtime still leads into a clone), 2 when
# what it declares cannot be told or is not in the store. 1 and 2 set the reason
# and the kind.
hook_declared_release() {
  local rel="$1" store name t
  HOOK_RELEASE="" HOOK_RELEASE_STORE="" HOOK_CURRENCY_REASON=""
  HOOK_CURRENCY_KIND=undeclared
  store="${rel%/releases/*}" name="${rel##*/releases/}"
  case "$rel" in
    ?*/releases/*) ;;
    *) name="" ;;
  esac
  if ! hook_release_name_ok "$name" || { [ ! -e "$store/current" ] && [ ! -L "$store/current" ] && [ -e "$rel/.git" ]; }; then
    HOOK_CURRENCY_REASON="no release is declared for this machine: the runtime in effect is projected from $rel, which is no release in a release store"
    return 1
  fi
  HOOK_RELEASE_STORE="$store"
  if [ ! -e "$store/current" ] && [ ! -L "$store/current" ]; then
    HOOK_CURRENCY_REASON="no release is declared for this machine: the release store $store has no \`current\`"
    return 1
  fi
  HOOK_CURRENCY_KIND=undetermined
  t=""
  [ ! -L "$store/current" ] || ! _hook_link_text "$store/current" || t="$HOOK_LINK_TEXT"
  case "$t" in releases/*) name="${t#releases/}" ;; *) name="" ;; esac
  if ! hook_release_name_ok "$name"; then
    HOOK_CURRENCY_REASON="which release is declared could not be determined: \`current\` in the release store $store is not a link to a release in it"
    return 2
  fi
  if [ -L "$store/releases/$name" ] || [ ! -d "$store/releases/$name" ]; then
    HOOK_CURRENCY_REASON="whether the runtime matches could not be determined: the release store $store declares release $name, which it does not hold"
    return 2
  fi
  HOOK_RELEASE="$name"
}

# _hook_link_through <link> <target in the release> <store> <release dir> — is
# <link> the link install.sh makes: a symlink whose text is
# <the store, however it is spelled>/current/<target>, resolving into the release?
_hook_link_through() {
  local t
  [ -L "$1" ] || return 1
  _hook_link_text "$1" || return 1
  t="$HOOK_LINK_TEXT"
  case "$t" in /*"/current/$2") ;; *) return 1 ;; esac
  [ "${t%"/current/$2"}" -ef "$3" ] && [ "$1" -ef "$4/$2" ]
}

# _hook_links_problem <store> <release dir> — print the links in ~/.claude that
# the release's own projection list names and that do not lead into it, and return
# 1; nothing and 0 when all do; 2, with the reason printed, when the list cannot
# be used, or when none was found and a directory of theirs could not be listed.
_hook_links_problem() {
  local store="$1" rel="$2" claude="$HOME/.claude" list="$2/$HOOK_PROJECTION_REL"
  local kind p link glob excl f name expected bad="" n=0 count=0 has_hooks=0 how whole judged unlisted=""
  _hook_link_bad() {
    n=$((n + 1))
    [ "$n" -gt 5 ] || bad="$bad${bad:+, }$(hook_show_text "$1")"
  }
  _hook_link_judge() {  # <link under ~/.claude> <target>
    _hook_link_through "$claude/$1" "$2" "$store" "$rel" && return 0
    how=""
    [ -e "$claude/$1" ] || [ -L "$claude/$1" ] || how=" (missing)"
    _hook_link_bad "$1$how"
  }
  [ ! -L "$claude" ] || _hook_link_bad '~'"/.claude (a symlink itself)"
  [ -f "$list" ] && [ -r "$list" ] || { printf 'it holds no readable %s' "$HOOK_PROJECTION_REL"; return 2; }
  while IFS='|' read -r kind p link glob excl || [ -n "$kind" ]; do
    case "$kind" in ''|'#'*) continue ;; esac
    count=$((count + 1))
    [ "$kind" != content ] || continue     # not linked; the release as a whole is compared
    for f in "$p" "$link"; do
      case "/$f/" in
        //*|*/../*) printf '%s names an unusable path' "$HOOK_PROJECTION_REL"; return 2 ;;
      esac
    done
    case "$kind" in
      link)
        [ "$p" != "$HOOK_PROJECTION_HOOKS_DIR" ] || has_hooks=1
        _hook_link_judge "$link" "$p"
        ;;
      each)
        [ ! -L "$claude/$link" ] || _hook_link_bad "$link (a symlink itself)"
        expected=" " judged=0
        for f in "$rel/$p"/*; do
          [ ! -L "$f" ] || continue                          # a symlink is never projected
          name="${f##*/}"
          case " $excl " in *" $name "*) continue ;; esac
          case "$glob" in
            '*/') [ -d "$f" ] || continue ;;
            *)
              [ -f "$f" ] || continue
              # shellcheck disable=SC2254  # the glob is the pattern, by design
              case "$name" in $glob) ;; *) continue ;; esac
              ;;
          esac
          expected="$expected$name " judged=$((judged + 1))
          _hook_link_judge "$link/$name" "$p/$name"
        done
        # A file-glob projection must hold nothing else: a stray file there is
        # an adapter the forge dispatcher would source.
        [ "$glob" != '*/' ] || continue
        # The empty record at the end says that find looked everywhere. A listing
        # without the links judged just above is none either.
        whole=0
        while IFS= read -r -d '' f; do
          [ -n "$f" ] || { whole=1; continue; }
          name="${f##*/}"
          case "$expected" in *" $name "*) judged=$((judged - 1)); continue ;; esac
          _hook_link_bad "$link/$name (stray)"
        done < <(find "$claude/$link/" -maxdepth 1 -name "$glob" -print0 2>/dev/null && printf '\0')
        [ "$whole" -eq 1 ] && [ "$judged" -eq 0 ] || unlisted="$link"
        ;;
      *) printf '%s has an unknown entry kind' "$HOOK_PROJECTION_REL"; return 2 ;;
    esac
  done <"$list"
  if [ "$count" -lt "$HOOK_PROJECTION_MIN" ] || [ "$has_hooks" -ne 1 ]; then
    printf '%s lists %s entries (at least %s, including %s, are required)' \
      "$HOOK_PROJECTION_REL" "$count" "$HOOK_PROJECTION_MIN" "$HOOK_PROJECTION_HOOKS_DIR"
    return 2
  fi
  if [ "$n" -eq 0 ]; then
    [ -n "$unlisted" ] || return 0
    printf '%s/.claude/%s could not be listed' '~' "$unlisted"
    return 2
  fi
  [ "$n" -le 5 ] || bad="$bad (+$((n - 5)) more)"
  printf '%s' "$bad"
  return 1
}

# shellcheck disable=SC2034  # HOOK_CURRENCY_REASON and _KIND are read by the callers
hook_runtime_currency() {
  local rel="${1:-}" store tag why execs rc=0 lrc=0 links problem=""
  if [ -z "$rel" ] || [ -z "${HOME:-}" ]; then
    HOOK_CURRENCY_KIND=undetermined
    HOOK_CURRENCY_REASON="whether the runtime matches its declared release could not be determined: the installed release or HOME is unset"
    return 2
  fi
  hook_declared_release "$rel" || return 2
  store="$HOOK_RELEASE_STORE" tag="$HOOK_RELEASE"
  if [ "$rel" != "$store/releases/$tag" ]; then
    HOOK_CURRENCY_KIND=differs
    HOOK_CURRENCY_REASON="the runtime does not match its declared release $tag: what runs here belongs to release ${rel##*/}"
    return 1
  fi

  why="$(hook_release_copy_problem "$rel" "$tag")" || rc=$?
  if [ "$rc" -eq 0 ]; then
    # Its execute bits, as the manifest records them.
    if ! execs="$(jq -r 'if (.files | all(has("mode"))) then .files[] | select(.mode == "100755") | .path
                         else error("no modes") end' "$rel/$HOOK_RELEASE_MANIFEST" 2>/dev/null)"; then
      rc=2 why="has a manifest that records no file modes (an earlier installer wrote it; a repair records them)"
    else
      why="$(hook_release_exec_problem "$rel" "$execs")" || rc=$?
      [ "$rc" -eq 0 ] || why="does not have the file modes its manifest records: $why"
    fi
  fi
  links="$(_hook_links_problem "$store" "$rel")" || lrc=$?
  # A list that is not the release's own judges nothing; the copy's finding stands.
  if [ "$rc" -eq 0 ] && [ "$lrc" -ne 0 ] && [ "$lrc" -ne 1 ]; then
    rc=2 why="could not be compared with ~/.claude: $links"
  fi
  [ "$rc" -eq 0 ] || problem="the store's copy of $tag ${why:-could not be compared}"
  [ "$lrc" -ne 1 ] || problem="$problem${problem:+; }links in ~/.claude that do not lead into it: $links"

  # A rollout may have switched meanwhile: then this says nothing about either.
  if ! _hook_link_text "$store/current" || [ "$HOOK_LINK_TEXT" != "releases/$tag" ]; then
    rc=2 problem="the declared release changed while it was compared"
  fi
  case "$rc:$lrc" in
    0:0)
      HOOK_CURRENCY_KIND=matches
      HOOK_CURRENCY_REASON="the installed runtime matches its declared release $tag"
      return 0 ;;
    0:1|1:*)
      HOOK_CURRENCY_KIND=differs
      HOOK_CURRENCY_REASON="the installed runtime differs from its declared release $tag: $problem"
      return 1 ;;
  esac
  HOOK_CURRENCY_KIND=undetermined
  HOOK_CURRENCY_REASON="whether the installed runtime matches its declared release $tag could not be determined: $problem"
  return 2
}

# hook_newer_release <repo> <tag> — print the newest release tagged in <repo>,
# when it is newer than release <tag>; nothing when there is none, or when <tag>
# has no version to compare. Local tags only: nothing is fetched, so it says what
# this clone has heard of, not what origin publishes. A release tag is
# vX.Y.Z, plain numbers (scripts/next-version.sh makes no other); any other name
# is not printed, and versions are compared as numbers.
hook_newer_release() {
  _hook_git -C "$1" for-each-ref --format='%(refname)' 'refs/tags/v*' 2>/dev/null \
    | LC_ALL=C awk -v cur="$2" '
        function ver(s, a,  i) {
          if (s !~ /^v[0-9]+\.[0-9]+\.[0-9]+$/) return 0
          if (split(substr(s, 2), a, ".") != 3) return 0
          for (i = 1; i <= 3; i++) if (length(a[i]) > 9 || a[i] ~ /^0./) return 0
          return 1
        }
        function newer(a, b,  i) {
          for (i = 1; i <= 3; i++) if (a[i] + 0 != b[i] + 0) return a[i] + 0 > b[i] + 0
          return 0
        }
        BEGIN { known = ver(cur, best) }
        known { t = $0; sub(/^refs\/tags\//, "", t)
                if (ver(t, v) && newer(v, best)) { out = t; for (i = 1; i <= 3; i++) best[i] = v[i] } }
        END { if (out != "") print out }'
}

# --- the repository being merged ----------------------------------------------

# _hook_git — git with every command-naming knob the subcommands used by the
# merge gate could consult switched off, and the repo-redirecting environment
# dropped. Used for EVERY git call on a repository the hook does not own.
# Inventory (AB#698 review M4) of what the gate runs: rev-parse, symbolic-ref,
# config --get, check-ref-format, show-ref, for-each-ref, ls-tree, diff-tree (of
# two trees, names only: no file's content is read). None of these refreshes the
# index or reads a working file, and none shows a patch, so diff.external /
# textconv / filter drivers / hooks are not reachable.
# Any of them that needs an object a PARTIAL CLONE lacks would fetch it, and the
# repository's config names the command that does (remote.<name>.uploadpack,
# core.sshCommand, a remote helper; a credential helper after them). So nothing
# is fetched: GIT_NO_LAZY_FETCH stops it before a transport is chosen. A git that
# does not know that variable tries, and these three keep it from a command:
#   * GIT_ALLOW_PROTOCOL admits only the transport _HOOK_NO_TRANSPORT. A
#     repository can name that one too (remote.<name>.vcs), and git then looks for
#     the command remote-<it>: no alias, since a name with a newline is none, and no
#     program, since no file name is that long. (protocol.allow=never would not do:
#     a repository's protocol.<name>.allow overrides it);
#   * help.autocorrect is off, or git would run the alias spelled most like it;
#   * fetch.bundleURI is empty: what it names is downloaded before a transport is
#     chosen, whatever is admitted, and the repository's credential.helper run.
# The object is then missing, and the call fails. Tested with the installed git
# made to ignore the variable, not with an old one.
# fsmonitor and the untracked cache are disabled too,
# the pager is off and hooksPath points nowhere — but those flags do NOT make an
# index-touching command safe: clean/smudge FILTERS are named per attribute and
# cannot be switched off this way (measured: a `git status` through this wrapper
# still ran a planted filter.<x>.clean). Never add status/diff/add/checkout or
# any other index-refreshing call to the gate; the test "a hostile
# harness-looking cwd is judged without running any of its code" goes red if one
# is.
# Replace refs are ignored: under refs/replace/* git would answer about another
# object than the one a ref names, and a marked tree could read as an empty one.
printf -v _HOOK_NO_TRANSPORT '\n%0256d' 0
_hook_git() {
  env -u GIT_DIR -u GIT_WORK_TREE -u GIT_INDEX_FILE -u GIT_COMMON_DIR \
    -u GIT_OBJECT_DIRECTORY -u GIT_ALTERNATE_OBJECT_DIRECTORIES \
    -u GIT_CONFIG_PARAMETERS -u GIT_CONFIG_COUNT -u GIT_EXTERNAL_DIFF \
    GIT_NO_REPLACE_OBJECTS=1 GIT_NO_LAZY_FETCH=1 GIT_ALLOW_PROTOCOL="$_HOOK_NO_TRANSPORT" \
    git --no-pager -c help.autocorrect=0 -c fetch.bundleURI= \
    -c core.fsmonitor=false -c core.untrackedCache=false \
    -c core.hooksPath=/dev/null -c diff.external= -c core.pager=cat "$@"
}

# hook_currency_branch <repo> — the names under which the repo's default branch is
# looked for, one a line: the one origin/HEAD names (init.defaultBranch, else
# `main`, where it names none), then `main` whenever that one is spelled another
# way. origin/HEAD is not proof: git sets it when it clones, and a fetch may leave
# it naming a branch that origin has renamed or left behind. In other letters
# (MAIN) it does not find a `main` that is packed.
# The first name is validated before it is ever spliced into
# refs/remotes/origin/<name>: one carrying ~ ^ : @{ or failing check-ref-format
# would let the ref text steer the comparison. 1 when it is no such name, when
# origin/HEAD leads elsewhere, or when git could not tell (it says 1 for a ref or
# a key that is not set, anything else for a failure). The target is read in full:
# --short prints another name once a branch or tag called origin/<name> exists.
hook_currency_branch() {
  local d="$1" b rc=0
  b="$(_hook_git -C "$d" symbolic-ref --quiet refs/remotes/origin/HEAD 2>/dev/null)" || rc=$?
  [ "$rc" -le 1 ] || return 1
  case "$b" in
    refs/remotes/origin/*) b="${b#refs/remotes/origin/}" ;;
    ?*) return 1 ;;
    *)
      b="$(_hook_git -C "$d" config --get init.defaultBranch 2>/dev/null)" || rc=$?
      [ "$rc" -le 1 ] || return 1
      b="${b:-main}" ;;
  esac
  case "$b" in
    *'~'*|*'^'*|*':'*|*'@{'*|*' '*|*\\*|-*|*..*) return 1 ;;
  esac
  _hook_git check-ref-format --branch "$b" >/dev/null 2>&1 || return 1
  printf '%s' "$b"
  [ "$b" = main ] || printf '\nmain'
}

# _hook_marker_absent <repo> <full ref> — git says that <full ref>, or HEAD, holds
# no harness marker: its tree was read and has none (whether the file's own blob is
# there does not matter), or there is no such ref. The tree decides when it can be
# read: on a disk that ignores letter case, git reads a branch checked out as MAIN
# and lists none of that name. show-ref takes exactly this ref, and ls-tree its
# object: given the name, ls-tree would go on to a tag or branch that shadows it.
_hook_marker_absent() {
  local oid out said
  if oid="$(_hook_git -C "$1" show-ref --verify --hash "$2" 2>/dev/null)"; then
    out="$(_hook_git -C "$1" ls-tree --full-tree "$oid" -- "$HOOK_HARNESS_MARKER" 2>/dev/null)" && [ -z "$out" ]
    return
  fi
  # A broken ref git only warns about, by name; that is not absent. Nor is HEAD.
  [ "$2" != HEAD ] || return 1
  # What git says is read apart from what it lists, and searched as one text: it
  # holds names as they are, newlines and all, so its lines mean nothing.
  said="$(_hook_git -C "$1" for-each-ref --format='%(refname)' "$2" 2>&1 >/dev/null)" || return 1
  case "$said" in *"$2"*) return 1 ;; esac
  out="$(_hook_git -C "$1" for-each-ref --format='%(refname)' "$2" 2>/dev/null)" || return 1
  # The name itself only: a ref below it (main/x) says nothing of it.
  case $'\n'"$out"$'\n' in *$'\n'"$2"$'\n'*) return 1 ;; esac
  return 0
}

# _hook_origin_pairs <for-each-ref's list, its stdout alone> <what a symbolic
# origin/HEAD names, empty when it is no symbolic ref> — "<empty tree> <tree>" for
# each ref listed that names a commit, itself or through tags; a ref to a tree or
# a blob is passed over. A symbolic origin/HEAD is skipped, its target having a
# line of its own; a plain one is read like any other. 1 for a line that is none
# of these, for a tag git did not follow to its end, and for a list not read to
# the end. No listed name holds a blank or a newline, so none can pass for a
# line's end or for the list's.
# Each pair is printed as it is found: appending to a variable copies all of it
# every time, and with many thousand refs that outlasts the caller's deadline.
_hook_origin_pairs() {
  local line tree empty
  while IFS= read -r line; do
    case "$line" in
      .) return 0 ;;                                    # the end: every line was read
      *' refs/remotes/origin/HEAD '*) [ -z "$2" ] || continue ;;
    esac
    case "$line" in
      *' tag') return 1 ;;                              # a tag of a tag, not followed
      ''|' '*) continue ;;                              # no commit
      *' refs/remotes/origin/'*) tree="${line%% *}" ;;
      *) return 1 ;;
    esac
    case "$tree" in *[!0-9a-f]*) return 1 ;; esac      # not a tree
    case "${#tree}" in                                  # the empty tree, SHA-1 or SHA-256
      40) empty=4b825dc642cb6eb9a060e54bf8d69288fbee4904 ;;
      *)  empty=6ef19b41225c5369f1c104d45d8d85efa9b057b53b14b4b9b939dd74decc5321 ;;
    esac
    printf '%s %s\n' "$empty" "$tree"
  done < <(printf '%s\n.\n' "$1")
  return 1
}

# _hook_origin_unmarked <repo> — git says that no ref it lists under
# refs/remotes/origin that names a commit holds the harness marker. One diff-tree
# reads each such ref's tree against the empty one, since a git call for each
# would outlast the caller's deadline in a repository with many. It names each
# pair it was given and then what that tree has at the marker's path, so anything
# but the pairs themselves is the marker, or a tree git could not read: 1. Its
# status alone does not say (a missing root tree is exit 0). %(*tree) is the tree
# of the commit a tag leads to.
# The listing is run once for what git says and once for what it lists: what it
# says holds names as they are, newlines and all, which in one text with the list
# could pass for its lines or its end. Anything said is 1 (a ref git warns about,
# say), but for one exact text where origin/HEAD is symbolic: an older git's
# warning that it dangles. The C locale keeps that one untranslated.
_hook_origin_unmarked() {
  local said list head pairs out
  local format='%(tree)%(*tree) %(refname) %(*objecttype)'
  head="$(_hook_git -C "$1" symbolic-ref --quiet refs/remotes/origin/HEAD 2>/dev/null)" || head=''
  said="$(LC_ALL=C _hook_git -C "$1" for-each-ref --format="$format" refs/remotes/origin 2>&1 >/dev/null)" || return 1
  case "$said" in
    '') ;;
    'warning: ignoring broken ref refs/remotes/origin/HEAD') [ -n "$head" ] || return 1 ;;
    *) return 1 ;;
  esac
  list="$(_hook_git -C "$1" for-each-ref --format="$format" refs/remotes/origin 2>/dev/null)" || return 1
  pairs="$(_hook_origin_pairs "$list" "$head")" || return 1
  [ -n "$pairs" ] || return 0
  out="$(printf '%s\n' "$pairs" | _hook_git -C "$1" diff-tree --stdin -r -- "$HOOK_HARNESS_MARKER" 2>&1)" \
    && [ "$out" = "$pairs" ]
}

# hook_is_harness <repo> — is <repo> a harness checkout? Keyed on the harness
# MARKER (this gate's own file), never the working tree, which the change being
# judged controls. What is read:
#   * origin's branch under each name hook_currency_branch gives;
#   * where the first name has no branch (origin renamed its default branch and a
#     fetch pruned it, or the name was a wrong guess), the refs git lists under
#     refs/remotes/origin that name a commit, itself or through tags. Whatever a
#     refspec fetched there counts, whoever wrote it: the ref of a pull request
#     too. A plain (not symbolic) origin/HEAD is read only here;
#   * the commit checked out, only to WIDEN scope.
# Unenforced, so a harness checkout can be taken for none:
#   * the refs are the clone's own: whatever can write in its .git can change or
#     hide them, and git may list fewer than there are and say nothing (exit 0),
#     as for those in a directory below refs/remotes/origin that cannot be read;
#   * while the first name has a branch, a default branch under neither name is
#     not looked at. A push alone can bring that back: once a branch without the
#     marker is pushed under the stale name and fetched, the refs under neither
#     name are no longer read;
#   * a remote not called origin is not looked at.
# 1 only when git has said that nothing read holds the marker (a ref that does
# not exist holds none): where it reports that it cannot tell, the repository
# counts as a harness, so that its merge is judged.
# DEFERRED: AB#1171 — CR-3 default-branch-guard-stale-head, R-1
# unrelated-warning-judges-ordinary-repo, R-2 stale-gate-header, R-4
# doc-overstates-refusal, R-5 untested-announcement-in-stale-clone, R-7
# brittle-shape-test.
hook_is_harness() {
  # Bytes, whatever the caller's locale, for every read and match from here
  # down: a ref name need not be text in the caller's, and in a UTF-8 one bash
  # 5.2's read takes in the byte after half a character, a newline too.
  local LC_ALL=C
  local d="$1" names b first='' head
  names="$(hook_currency_branch "$d")" || return 0
  for b in $names; do          # no name git accepts holds a blank or a glob
    first="${first:-$b}"
    _hook_marker_absent "$d" "refs/remotes/origin/$b" || return 0
  done
  _hook_git -C "$d" show-ref --verify --quiet "refs/remotes/origin/$first" 2>/dev/null \
    || _hook_origin_unmarked "$d" || return 0
  # The branch HEAD is on may have no commit yet. Detached: HEAD itself.
  head="$(_hook_git -C "$d" symbolic-ref --quiet HEAD 2>/dev/null)" || head=HEAD
  _hook_marker_absent "$d" "${head:-HEAD}" || return 0
  return 1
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

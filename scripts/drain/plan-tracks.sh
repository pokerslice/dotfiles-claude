#!/usr/bin/env bash
#
# plan-tracks.sh — the drain's conflict map: which work items may be worked
# CONCURRENTLY, which must share a track, and the reason for every decision.
#
# This exists because "these two can run in parallel" was a judgement call, and
# a judgement call is not reviewable, not repeatable and not falsifiable. The
# input is the batch's DECLARED FILE SURFACES; the output is an assignment of
# items to tracks that any reader can recompute. Nothing here decides anything
# from an item's title, its agent, or how independent the work "feels".
#
# ---------------------------------------------------------------------------
# THE ONE INVARIANT
# ---------------------------------------------------------------------------
# An unknown surface costs PARALLELISM, never SAFETY. Every path where this
# script does not know the answer — an undeclared surface, a malformed glob, a
# batch it cannot parse, a matcher it cannot load — collapses items into ONE
# serial track and SAYS SO. There is no path where uncertainty buys a track.
#
# ---------------------------------------------------------------------------
# THE RELATION TABLE (REQ-550)
# ---------------------------------------------------------------------------
#   surfaces are ...                  | the two items are ...
#   ----------------------------------+--------------------------------------
#   disjoint                          | separate tracks
#   overlapping in at least one file  | the same track
#   identical                         | the same track
#   overlapping only in a shared tail | separate tracks, the tail flagged
#   undeclared for either             | the same track
#   derived rather than declared      | separate tracks ONLY with the
#                                     | operator's approval of the derivation
#
# "Identical" is judged before "shared tail": two items whose whole surface is
# the same tail file are the identical-surface row, and share a track.
#
# ---------------------------------------------------------------------------
# WHY GLOB-LEVEL, AND WHY CONSERVATIVE
# ---------------------------------------------------------------------------
# Two globs are treated as OVERLAPPING unless they can be PROVED disjoint. The
# proof is deliberately small and checkable:
#
#   - a plain path against a glob is decided exactly, by the gate's own matcher
#     (hook_path_matches — reusing it is what stops this file from drifting
#     from the mechanism that judges protected paths);
#   - two globs are disjoint when their LITERAL PREFIXES are incompatible
#     (no string starts with both) or their LITERAL SUFFIXES are incompatible
#     (no string ends with both). Both are sound for this glob language: every
#     path a glob matches begins with the glob's literal head and ends with its
#     literal tail — WITH ONE CAVEAT, `**/`, which compiles to an OPTIONAL
#     separator and is handled in _plan_literal_suffix. Getting that wrong
#     produced a real false "disjoint" (`data**/x.sh` vs `*ax.sh`, which both
#     match `datax.sh`), which is why the caveat is spelled out there rather
#     than trusted to be remembered here.
#
# Both comparisons are CASE-FOLDED, because the filesystem underneath is
# routinely case-insensitive and `Scripts/x` and `scripts/x` are then one file.
#
# Anything else is an overlap. `tests/**/*.bats` vs `tests/**/*.sh` would be
# disjoint under a full glob-intersection algorithm and is reported disjoint
# here too (suffix rule); `tests/harness/*` vs `tests/**` is reported
# overlapping, which it is. A refinement that got this WRONG in the permissive
# direction would hand two writers the same file, so the bias is fixed in the
# other direction and the cost is a track, not a corruption.
#
# ---------------------------------------------------------------------------
# I/O
# ---------------------------------------------------------------------------
# stdin (or --batch FILE): the batch, as JSON. Either an array of items or an
# object with `.items` (and optionally `.seams`):
#
#   { "items": [ { "id": "AB#529",
#                  "target_files": ["scripts/drain/*.sh"],
#                  "surface_origin": "declared" | "derived",
#                  "derivation_approved": true | false } ],
#     "seams": [ { "between": ["AB#529","AB#530"], "contract": "..." } ] }
#
# stdout: the conflict map, as JSON. stderr: the operator-facing summary.
#
# EVERY FIELD IS UNTRUSTED ITEM INPUT. Globs are validated as data and never
# expanded by the shell, never passed to a command, never used as a path.
#
# Exit codes:
#   0   a conflict map was computed
#   3   DEGRADED — the map could not be computed; every item is in one serial
#       track, the reason is on stderr and in `.degradation_reason`
#   64  usage error
#   65  prerequisite missing (fail closed)

if [ -z "${BASH_VERSION:-}" ]; then
  echo "plan-tracks.sh requires bash (run with bash or from a bash shell)" >&2
  exit 64  # EX_USAGE
fi

set -euo pipefail

_PLAN_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
_PLAN_REPO="$(cd "${_PLAN_DIR}/../.." && pwd)"
# Every jq here runs without the user's ~/.jq (AB#1054): see home/hooks/jq-neutral.sh.
# shellcheck source=/dev/null
[ ! -f "${_PLAN_REPO}/home/hooks/jq-neutral.sh" ] \
  || . "${_PLAN_REPO}/home/hooks/jq-neutral.sh"

# The shared tails: files so many items touch that treating them as ordinary
# overlaps would serialize every batch. They are DATA, not a judgement — and
# overridable, because the set is a property of the repository, not of this
# script. Override with --shared-tails FILE (one pattern per line, # comments)
# or DRAIN_SHARED_TAILS_FILE. An empty file disables the rule, which only ever
# costs parallelism.
#
# A tail BUYS PARALLELISM — it lets two items that both touch a file work
# concurrently — so the default list is deliberately tiny, and deliberately
# excludes every TRUST-BOUNDARY file. `.claude/gate.json`,
# `scripts/validate-config.sh` and `tests/gate-falsification.*` were on this
# list and are not any more: two items editing the gate's own configuration,
# or the gate list itself, is exactly the case where losing a track is the
# cheap outcome and a silent mid-air collision is the expensive one. A
# trust-boundary file costs a track, never safety.
#
# README.md stays, for a mechanical reason rather than a stylistic one: its
# component inventory is GENERATED (`validate-config.sh --fix`), so the
# post-rebase fix is "regenerate", not "reconstruct someone else's prose".
#
# What makes a tail safe at all is the layer below: two items that meet at a
# tail still land one at a time through the integration queue, which gates the
# PROSPECTIVE MERGED RESULT (change-flow.md § The integration queue). The tail
# flag says "expect a rebase here", not "these two cannot conflict".
_PLAN_DEFAULT_TAILS='README.md'

_plan_quiet=0

_plan_announce() {
  [ "$_plan_quiet" -eq 1 ] && return 0
  echo "  drain[plan]: $*" >&2
  return 0
}

_plan_usage() {
  echo "usage: plan-tracks.sh [--batch FILE] [--shared-tails FILE] [--quiet]" >&2
  echo "       the batch is read from stdin when --batch is not given" >&2
  exit 64
}

# --- the matcher -------------------------------------------------------------
#
# hook_path_matches is the gate's own glob code. A hand-rolled second matcher
# drifts from it, and the direction it drifts is "more parallelism" — i.e. two
# writers in one file. Load the INSTALLED copy first, because that is the one
# the gate actually runs; fall back to this repository's copy (CI has no
# installed one); fail closed if neither defines the function.
#
# DRAIN_HOOK_LIB IS A LOADED WEAPON, so it is bounded. This file SOURCES the
# candidate — whatever is in it runs with the caller's privileges, and a lib
# that merely defines `hook_path_matches() { return 0; }` turns the scope check
# into a rubber stamp and the conflict map into "nothing ever overlaps". So:
#
#   1. DRAIN_HOOK_LIB is honoured ONLY for THE one path it exists to name:
#      <this repository>/home/hooks/lib.sh, exactly. It exists so a test, or a
#      checkout being drained, can pin the matcher to its own copy — not so an
#      environment variable can choose what code gets sourced;
#   2. a REJECTED value is a refusal (return 2), never a silent fall-through to
#      the next candidate — an ignored override reads as success and is exactly
#      the bypass this bound exists to close;
#   3. the source is NOT silenced: a candidate that fails to load says so;
#   4. the path actually loaded is ANNOUNCED and reported in the output, so
#      "which matcher judged this" is answerable after the fact.
#
# WHY EXACT EQUALITY AND NOT "somewhere under the repo". The first version of
# this bound resolved the DIRECTORY with `pwd -P` and then re-appended the
# basename UNRESOLVED. A symlink at that final component — a file inside the
# repository pointing at an attacker's lib outside it — passed the bound and
# was sourced, and the `.matcher` field then attested the innocent in-repo
# path. Two lessons, both encoded below: resolve the WHOLE path, not the
# directory; and prefer an allowlist of one to a containment test, because a
# containment test is only ever as good as the resolution that feeds it.
# A symlinked final component is refused outright rather than followed: there
# is no legitimate reason for this specific file to be a link, and refusing is
# a rule that cannot be out-resolved.
#
# Returns: 0 loaded (path in $_PLAN_MATCHER) · 1 no candidate defines the
# function · 2 DRAIN_HOOK_LIB named anything other than this repository's own
# home/hooks/lib.sh.
_PLAN_MATCHER=""

_plan_load_matcher() {
  local candidate real repo dir
  repo="$(cd "$_PLAN_REPO" 2>/dev/null && pwd -P)" || repo="$_PLAN_REPO"

  if [ -n "${DRAIN_HOOK_LIB:-}" ]; then
    # A link at the final component is refused, not resolved.
    [ ! -L "$DRAIN_HOOK_LIB" ] || return 2
    dir="$(cd "$(dirname "$DRAIN_HOOK_LIB")" 2>/dev/null && pwd -P)" || return 2
    [ -n "$dir" ] || return 2
    real="${dir}/$(basename "$DRAIN_HOOK_LIB")"
    [ "$real" = "${repo}/home/hooks/lib.sh" ] || return 2
  fi

  for candidate in \
    "${DRAIN_HOOK_LIB:-}" \
    "${HOME:-}/.claude/hooks/lib.sh" \
    "${_PLAN_REPO}/home/hooks/lib.sh"
  do
    [ -n "$candidate" ] || continue
    [ -f "$candidate" ] || continue
    # shellcheck source=/dev/null
    . "$candidate" || true
    if declare -F hook_path_matches >/dev/null 2>&1; then
      _PLAN_MATCHER="$candidate"
      return 0
    fi
  done
  return 1
}

# --- glob primitives ---------------------------------------------------------

# Wildcards, as hook_glob_to_regex understands them: '*', '**' and '?'. '[' is
# LITERAL to that matcher (it escapes it), so it is literal here too.
_plan_has_wildcard() {
  case "$1" in
    *'*'*|*'?'*) return 0 ;;
    *) return 1 ;;
  esac
}

# The literal head of a glob: every path it matches starts with this.
_plan_literal_prefix() {
  local g="$1" out="" i ch
  for (( i = 0; i < ${#g}; i++ )); do
    ch="${g:i:1}"
    case "$ch" in '*'|'?') break ;; esac
    out="${out}${ch}"
  done
  printf '%s' "$out"
}

# The literal tail of a glob: every path it matches ends with this.
#
# The `**/` CAVEAT, found by reproducing a false "disjoint". hook_glob_to_regex
# compiles `**/` to the OPTIONAL group `(.*/)?` — the separator may be absent.
# So `data**/x.sh` becomes `^data(.*/)?x\.sh$`, which matches `datax.sh`, a
# path that does NOT end in `/x.sh`. A naive scan-back returns `/x.sh` and the
# suffix rule then "proves" `data**/x.sh` disjoint from `*ax.sh` — while
# `datax.sh` matches both. Dropping the leading separator when the glob
# contains `**/` restores the invariant "every match ends with this".
_plan_literal_suffix() {
  local g="$1" out="" i ch
  for (( i = ${#g} - 1; i >= 0; i-- )); do
    ch="${g:i:1}"
    case "$ch" in '*'|'?') break ;; esac
    out="${ch}${out}"
  done
  case "$g" in
    *'**/'*) out="${out#/}" ;;
  esac
  printf '%s' "$out"
}

# Literal comparisons are CASE-FOLDED. The drain runs on case-insensitive
# filesystems (macOS default, and Windows), where `Scripts/x.sh` and
# `scripts/x.sh` are ONE file — so a case-sensitive "these literals differ,
# therefore disjoint" would hand two tracks the same file. Folding can only
# ever report MORE overlap, which is the safe direction. LC_ALL=C keeps the
# fold byte-deterministic rather than locale-dependent.
_plan_lower() { printf '%s' "$1" | LC_ALL=C tr '[:upper:]' '[:lower:]'; }

_plan_is_prefix_of() {
  local a b
  a="$(_plan_lower "$1")"; b="$(_plan_lower "$2")"
  case "$b" in "$a"*) return 0 ;; *) return 1 ;; esac
}
_plan_is_suffix_of() {
  local a b
  a="$(_plan_lower "$1")"; b="$(_plan_lower "$2")"
  case "$b" in *"$a") return 0 ;; *) return 1 ;; esac
}

# _plan_globs_overlap <glob-a> <glob-b> — 0 when a path could match both.
_plan_globs_overlap() {
  local a="$1" b="$2" pa pb sa sb
  [ "$a" = "$b" ] && return 0
  [ "$(_plan_lower "$a")" = "$(_plan_lower "$b")" ] && return 0

  if ! _plan_has_wildcard "$a" && ! _plan_has_wildcard "$b"; then
    return 1                                   # two different literal paths
  fi
  # A plain path against a glob is decided exactly, by the gate's own matcher —
  # and then again with both sides folded, because that matcher is
  # case-sensitive while the filesystem underneath may not be.
  if ! _plan_has_wildcard "$a"; then
    hook_path_matches "$a" "$b" && return 0
    hook_path_matches "$(_plan_lower "$a")" "$(_plan_lower "$b")" && return 0
    return 1
  fi
  if ! _plan_has_wildcard "$b"; then
    hook_path_matches "$b" "$a" && return 0
    hook_path_matches "$(_plan_lower "$b")" "$(_plan_lower "$a")" && return 0
    return 1
  fi

  pa="$(_plan_literal_prefix "$a")"; pb="$(_plan_literal_prefix "$b")"
  if ! _plan_is_prefix_of "$pa" "$pb" && ! _plan_is_prefix_of "$pb" "$pa"; then
    return 1
  fi
  sa="$(_plan_literal_suffix "$a")"; sb="$(_plan_literal_suffix "$b")"
  if ! _plan_is_suffix_of "$sa" "$sb" && ! _plan_is_suffix_of "$sb" "$sa"; then
    return 1
  fi
  return 0                                     # not provably disjoint
}

# _plan_tail_pattern <glob> — prints the shared-tail pattern this glob is
# confined to, or nothing. A glob only counts as a tail when it IS a tail
# pattern or is a single path matched by one: `tests/**` is not a tail just
# because a tail lives under it.
#
# NO CASE FOLDING HERE, deliberately — the asymmetry is the point. Everywhere
# else folding NARROWS the answer (more pairs look overlapping, fewer tracks,
# safe). Here it would WIDEN a carve-out: folding would make `Readme.md` match
# the `README.md` tail and buy a separate track. The overlap test upstream has
# already folded and found the collision, so an unfolded miss here simply
# leaves the two items in one track — the conservative outcome.
_plan_tail_pattern() {
  local g="$1" t
  while IFS= read -r t; do
    [ -n "$t" ] || continue
    case "$t" in '#'*) continue ;; esac
    if [ "$g" = "$t" ]; then printf '%s' "$t"; return 0; fi
    if ! _plan_has_wildcard "$g" && hook_path_matches "$g" "$t"; then
      printf '%s' "$t"; return 0
    fi
  done <<<"$_PLAN_TAILS"
  return 1
}

# --- item-field validation ---------------------------------------------------

# A work-item id reaches JSON, stderr and a track name. Keep it to the shape
# real trackers use and refuse anything else rather than sanitizing it.
_plan_valid_id() {
  case "$1" in
    ''|*[!A-Za-z0-9#:._-]*) return 1 ;;
  esac
  [ "${#1}" -le 64 ]
}

# A declared glob is data. It is never expanded, never executed and never
# joined onto a path — but it IS printed and stored, so refuse control
# characters, whitespace, absolute paths, home-relative paths and traversal
# rather than reasoning about what they would mean.
_plan_valid_glob() {
  local g="$1"
  [ -n "$g" ] || return 1
  [ "${#g}" -le 200 ] || return 1
  case "$g" in
    /*|'~'*) return 1 ;;
    *'..'*) return 1 ;;
    *[[:space:][:cntrl:]]*) return 1 ;;
  esac
  return 0
}

# --- output ------------------------------------------------------------------

_plan_emit_degraded() {
  local reason="$1" i
  : >"$_PLAN_TMP/items.ndjson"
  for (( i = 0; i < ${#_PLAN_IDS[@]}; i++ )); do
    jq -nc --arg id "${_PLAN_IDS[$i]}" \
      '{id:$id, origin:"unknown", surface:[], track:"serial", track_index:1,
        conservative:"the conflict map could not be computed"}' \
      >>"$_PLAN_TMP/items.ndjson"
  done
  jq -n --arg reason "$reason" \
        --slurpfile items "$_PLAN_TMP/items.ndjson" \
        --arg matcher "${_PLAN_MATCHER:-}" \
        --arg tails_source "${_PLAN_TAILS_SOURCE:-default}" \
    '{version:1, degraded:true, degradation_reason:$reason, serial:true,
      parallelism:1, matcher:$matcher, shared_tails_source:$tails_source,
      tracks:[{track:"serial", items:[$items[] | .id] }],
      items:$items, pairs:[], shared_tails:[], seams:[],
      conservative:[$items[] | {item:.id, reason:"the conflict map could not be computed"}]}'
}

# _plan_degrade <reason> — the one exit every uncertainty leads to: ONE serial
# track, the degradation ANNOUNCED rather than left for a reader to infer.
_plan_degrade() {
  local reason="$1"
  _plan_announce "DEGRADED to a single serial track — ${reason}"
  _plan_announce "every item is worked in order; no track is dispatched concurrently"
  _plan_emit_degraded "$reason"
  exit 3
}

# =============================================================================
# main — executed only. When this file is SOURCED (check-scope.sh reuses the
# matcher loader, the glob primitives and the field validation above rather
# than growing a second copy of them that can drift), everything below is
# skipped: same reasoning as port.sh and queue.sh, where an executed file that
# silently sources-and-exits reads as an empty result rather than a wrong
# invocation.
# =============================================================================

if [ "${BASH_SOURCE[0]}" != "$0" ]; then
  return 0
fi

_plan_batch_file=""
_plan_tails_file="${DRAIN_SHARED_TAILS_FILE:-}"

while [ "$#" -gt 0 ]; do
  case "$1" in
    --batch) [ "$#" -ge 2 ] || _plan_usage; _plan_batch_file="$2"; shift 2 ;;
    --shared-tails) [ "$#" -ge 2 ] || _plan_usage; _plan_tails_file="$2"; shift 2 ;;
    --quiet) _plan_quiet=1; shift ;;
    -h|--help) _plan_usage ;;
    *) echo "plan-tracks.sh: unknown argument '$1'" >&2; _plan_usage ;;
  esac
done

{ type -P jq >/dev/null 2>&1 && jq -n true >/dev/null 2>&1; } || {
  echo "plan-tracks.sh: jq is required" >&2
  exit 65  # EX_CONFIG
}

# The tail list is the one input that WIDENS parallelism — every entry lets two
# items that both touch that file work concurrently. So a non-default list is
# announced AND recorded in the map (`shared_tails_source`): "why did these two
# not collide?" must be answerable from the artifact, not from whatever file
# happened to be in an environment variable at the time. Each pattern is
# validated like a declared surface; an unusable one is a configuration error
# and fails closed rather than being skipped into a wider list.
if [ -n "$_plan_tails_file" ]; then
  [ -f "$_plan_tails_file" ] || {
    echo "plan-tracks.sh: shared-tails file '$_plan_tails_file' not found" >&2
    exit 65
  }
  _PLAN_TAILS="$(cat "$_plan_tails_file")"
  _PLAN_TAILS_SOURCE="$_plan_tails_file"
  while IFS= read -r _t; do
    [ -n "$_t" ] || continue
    case "$_t" in '#'*) continue ;; esac
    _plan_valid_glob "$_t" || {
      echo "plan-tracks.sh: shared-tails file '$_plan_tails_file' contains an unusable pattern" >&2
      exit 65
    }
  done <<<"$_PLAN_TAILS"
else
  _PLAN_TAILS="$_PLAN_DEFAULT_TAILS"
  _PLAN_TAILS_SOURCE="default"
fi

_PLAN_TMP="$(mktemp -d "${TMPDIR:-/tmp}/plan-tracks.XXXXXX")"
trap 'rm -rf "$_PLAN_TMP"' EXIT

_PLAN_IDS=()
_PLAN_ORIGIN=()
_PLAN_APPROVED=()
_PLAN_GLOBS=()
_PLAN_CONS=()
_PLAN_PARENT=()

if [ -n "$_plan_batch_file" ]; then
  [ -f "$_plan_batch_file" ] || {
    echo "plan-tracks.sh: batch file '$_plan_batch_file' not found" >&2
    exit 64
  }
  _plan_input="$(cat "$_plan_batch_file")"
else
  _plan_input="$(cat)"
fi

# --- parse -------------------------------------------------------------------
#
# Anything the parse cannot establish is a degradation, not a guess: an id that
# is not an id, a duplicate id, an item that is not an object. Each of those
# means the batch this map would describe is not the batch that would be worked.

printf '%s' "$_plan_input" | jq -e . >/dev/null 2>&1 \
  || _plan_degrade "the batch is not valid JSON"

_plan_items_json="$(printf '%s' "$_plan_input" \
  | jq -c 'if type == "array" then {items: .} else . end | .items // []' 2>/dev/null)" \
  || _plan_degrade "the batch has no readable item list"

printf '%s' "$_plan_items_json" | jq -e 'type == "array" and (map(type == "object") | all)' \
  >/dev/null 2>&1 || _plan_degrade "the batch's items are not a list of objects"

_plan_n="$(printf '%s' "$_plan_items_json" | jq 'length')"
[ "$_plan_n" -gt 0 ] || _plan_degrade "the batch contains no items"

for (( _i = 0; _i < _plan_n; _i++ )); do
  _id="$(printf '%s' "$_plan_items_json" | jq -r --argjson i "$_i" '.[$i].id // empty')"
  _plan_valid_id "$_id" || _plan_degrade "item #$((_i + 1)) has no usable id"
  for _seen in ${_PLAN_IDS[@]+"${_PLAN_IDS[@]}"}; do
    if [ "$_seen" = "$_id" ]; then
      _plan_degrade "id '$_id' appears more than once in the batch"
    fi
  done

  _origin="$(printf '%s' "$_plan_items_json" \
    | jq -r --argjson i "$_i" '.[$i].surface_origin // "declared"')"
  _approved="$(printf '%s' "$_plan_items_json" \
    | jq -r --argjson i "$_i" 'if (.[$i].derivation_approved == true) then "1" else "0" end')"

  _globs=""
  _cons=""
  case "$_origin" in
    declared|derived) ;;
    *)
      _cons="surface_origin '${_origin}' is not 'declared' or 'derived'"
      _origin="undeclared"
      ;;
  esac

  # A surface that is not a list of strings is not a surface. Reading only the
  # string elements would SHRINK the declared surface — and a smaller surface
  # looks more disjoint, i.e. buys parallelism it never declared. Refuse the
  # whole thing instead.
  if [ "$_origin" != "undeclared" ]; then
    if ! printf '%s' "$_plan_items_json" | jq -e --argjson i "$_i" \
         '(.[$i].target_files // []) | (type == "array") and (map(type == "string") | all)' \
         >/dev/null 2>&1; then
      _cons="declared surface is not a list of strings"
      _origin="undeclared"
    fi
  fi

  if [ "$_origin" != "undeclared" ]; then
    while IFS= read -r _g; do
      [ -n "$_g" ] || continue
      if ! _plan_valid_glob "$_g"; then
        _cons="declared surface contains an unusable glob"
        _globs=""
        _origin="undeclared"
        break
      fi
      # Deduplicate. A surface listing the same glob twice is the same surface;
      # keeping the duplicate would make an otherwise IDENTICAL pair of
      # surfaces compare as merely overlapping, and would inflate the surface
      # reported back in the map.
      case $'\n'"${_globs}" in
        *$'\n'"${_g}"$'\n'*) continue ;;
      esac
      _globs="${_globs}${_g}"$'\n'
    done < <(printf '%s' "$_plan_items_json" \
             | jq -r --argjson i "$_i" '.[$i].target_files // [] | .[] | select(type == "string")')
  fi

  if [ "$_origin" != "undeclared" ] && [ -z "$_globs" ]; then
    _cons="no file surface is declared"
    _origin="undeclared"
  fi
  if [ "$_origin" = "undeclared" ] && [ -z "$_cons" ]; then
    _cons="no file surface is declared"
  fi

  _PLAN_IDS+=("$_id")
  _PLAN_ORIGIN+=("$_origin")
  _PLAN_APPROVED+=("$_approved")
  _PLAN_GLOBS+=("$_globs")
  _PLAN_CONS+=("$_cons")
  _PLAN_PARENT+=("$_i")
done

# Seams are part of what the operator approves, so a seam naming an item that
# is not in this batch makes the plan wrong — and a wrong plan is worked
# serially, not approximately.
#
# The CONTRACT is item-authored prose that this script PRINTS to the operator,
# one seam per line. A carriage return or newline in it forges a whole line of
# operator-facing output ("seam: …\r  drain[plan]: track-2: AB#1 AB#2") —
# reproduced in review. Control characters are refused outright and the length
# is capped, rather than the line being escaped at each of the places it is
# printed: one refusal at the boundary beats N escapes at the exits.
_plan_seams="$(printf '%s' "$_plan_input" | jq -c '.seams // []' 2>/dev/null)" \
  || _plan_degrade "the batch's seam list is unreadable"
printf '%s' "$_plan_seams" \
  | jq -e 'type == "array" and (map(type == "object"
             and (.between | type == "array") and (.between | length == 2)
             and (.between | map(type == "string") | all)
             and (.contract // "" | type == "string") and (.contract // "" | length > 0)) | all)' \
  >/dev/null 2>&1 || _plan_degrade "a declared seam is malformed (needs two item ids and a contract)"
#
# NUL-delimited, and the reason is the bug it fixes: reading `jq -r` output
# line by line hands the checks below a LINE FRAGMENT, not the value. A
# contract containing a newline was therefore never seen whole — each fragment
# passed the control-character test (the newline was the delimiter, not part of
# the fragment) and the 200-char cap (each fragment was short), so a single
# contract could forge as many operator-facing lines as it liked, at any
# length. `jq -j` + `read -d ''` delimits on a byte that cannot occur inside a
# JSON string, so what is validated is exactly what will be printed.
while IFS= read -r -d '' _contract; do
  [ -n "$_contract" ] || continue
  [ "${#_contract}" -le 200 ] \
    || _plan_degrade "a declared seam's contract is longer than 200 characters"
  case "$_contract" in
    *[[:cntrl:]]*) _plan_degrade "a declared seam's contract contains a control character" ;;
  esac
done < <(printf '%s' "$_plan_seams" | jq -j '.[].contract + "\u0000"')
while IFS= read -r _sid; do
  [ -n "$_sid" ] || continue
  # Validate the SHAPE before the message below prints it: an id is untrusted
  # item input, and "not in this batch" would otherwise print whatever it says.
  _plan_valid_id "$_sid" || _plan_degrade "a declared seam names an unusable work-item id"
  _known=0
  for _seen in ${_PLAN_IDS[@]+"${_PLAN_IDS[@]}"}; do
    if [ "$_seen" = "$_sid" ]; then _known=1; break; fi
  done
  [ "$_known" -eq 1 ] || _plan_degrade "a declared seam names '$_sid', which is not in this batch"
done < <(printf '%s' "$_plan_seams" | jq -r '.[].between[]')

# The matcher is loaded AFTER parsing so a degradation can still name the items
# it is serializing. A missing matcher is a map that cannot be computed — never
# a map in which everything looks disjoint. A REJECTED DRAIN_HOOK_LIB is a
# different answer from a missing one: it is a refusal (65), because carrying
# on would mean silently ignoring an override someone set.
_plan_matcher_rc=0
_plan_load_matcher || _plan_matcher_rc=$?
case "$_plan_matcher_rc" in
  0) _plan_announce "matcher: ${_PLAN_MATCHER}" ;;
  2)
    echo "plan-tracks.sh: DRAIN_HOOK_LIB ('${DRAIN_HOOK_LIB:-}') is not this repository's own matcher — refusing to source it" >&2
    echo "plan-tracks.sh: the only value accepted is ${_PLAN_REPO}/home/hooks/lib.sh (and it may not be a symlink)" >&2
    exit 65
    ;;
  *) _plan_degrade "hook_path_matches is unavailable — the gate's own glob matcher could not be loaded" ;;
esac

# --- pairwise relations ------------------------------------------------------

_plan_find() {
  local x="$1"
  while [ "${_PLAN_PARENT[$x]}" != "$x" ]; do
    x="${_PLAN_PARENT[$x]}"
  done
  printf '%s' "$x"
}

_plan_union() {
  local ra rb
  ra="$(_plan_find "$1")"; rb="$(_plan_find "$2")"
  [ "$ra" = "$rb" ] && return 0
  if [ "$ra" -lt "$rb" ]; then _PLAN_PARENT[rb]="$ra"; else _PLAN_PARENT[ra]="$rb"; fi
}

# _plan_sorted_surface <index> — the surface as a sorted, newline-joined string,
# so "identical" is a comparison of sets rather than of authoring order.
_plan_sorted_surface() {
  printf '%s' "${_PLAN_GLOBS[$1]}" | sed '/^$/d' | LC_ALL=C sort
}

: >"$_PLAN_TMP/pairs.ndjson"
: >"$_PLAN_TMP/tails.ndjson"

for (( _i = 0; _i < ${#_PLAN_IDS[@]}; _i++ )); do
  for (( _j = _i + 1; _j < ${#_PLAN_IDS[@]}; _j++ )); do
    _a="${_PLAN_IDS[$_i]}"; _b="${_PLAN_IDS[$_j]}"
    _relation=""; _reason=""; _tails_hit=""

    if [ "${_PLAN_ORIGIN[$_i]}" = "undeclared" ] || [ "${_PLAN_ORIGIN[$_j]}" = "undeclared" ]; then
      _relation="undeclared"
      if [ "${_PLAN_ORIGIN[$_i]}" = "undeclared" ] && [ "${_PLAN_ORIGIN[$_j]}" = "undeclared" ]; then
        _reason="neither ${_a} nor ${_b} declares a file surface"
      elif [ "${_PLAN_ORIGIN[$_i]}" = "undeclared" ]; then
        _reason="${_a} declares no file surface"
      else
        _reason="${_b} declares no file surface"
      fi
    elif [ "$(_plan_sorted_surface "$_i")" = "$(_plan_sorted_surface "$_j")" ]; then
      _relation="identical"
      _reason="${_a} and ${_b} declare the same file surface"
    else
      _hard=""
      while IFS= read -r _ga; do
        [ -n "$_ga" ] || continue
        while IFS= read -r _gb; do
          [ -n "$_gb" ] || continue
          _plan_globs_overlap "$_ga" "$_gb" || continue
          _ta="$(_plan_tail_pattern "$_ga" || true)"
          _tb="$(_plan_tail_pattern "$_gb" || true)"
          if [ -n "$_ta" ] && [ -n "$_tb" ]; then
            _tails_hit="${_tails_hit}${_ta}"$'\n'
          else
            _hard="${_ga} ~ ${_gb}"
            break 2
          fi
        done <<<"${_PLAN_GLOBS[$_j]}"
      done <<<"${_PLAN_GLOBS[$_i]}"

      if [ -n "$_hard" ]; then
        _relation="overlap"
        _reason="both surfaces can match the same path (${_hard})"
      elif [ -n "$_tails_hit" ]; then
        _relation="shared-tail"
        _reason="the surfaces meet only at a shared tail ($(printf '%s' "$_tails_hit" | sed '/^$/d' | LC_ALL=C sort -u | tr '\n' ' ' | sed 's/ $//')) — an expected rebase point, not a conflict"
      else
        _relation="disjoint"
        _reason="no path can match both surfaces"
      fi
    fi

    # The derived-surface row. It only ever REMOVES a track: a derivation
    # nobody approved cannot buy separation, however disjoint it looks.
    _derived=false
    if [ "${_PLAN_ORIGIN[$_i]}" = "derived" ] || [ "${_PLAN_ORIGIN[$_j]}" = "derived" ]; then
      _derived=true
    fi
    case "$_relation" in
      disjoint|shared-tail) _assignment="separate-tracks" ;;
      *) _assignment="same-track" ;;
    esac
    if [ "$_assignment" = "separate-tracks" ] && [ "$_derived" = true ]; then
      _unapproved=""
      if [ "${_PLAN_ORIGIN[$_i]}" = "derived" ] && [ "${_PLAN_APPROVED[$_i]}" != "1" ]; then
        _unapproved="$_a"
      fi
      if [ "${_PLAN_ORIGIN[$_j]}" = "derived" ] && [ "${_PLAN_APPROVED[$_j]}" != "1" ]; then
        _unapproved="${_unapproved:+${_unapproved} and }${_b}"
      fi
      if [ -n "$_unapproved" ]; then
        _relation="derived-unapproved"
        _assignment="same-track"
        _reason="${_unapproved}'s file surface is derived, not declared, and the operator has not approved the derivation"
        _tails_hit=""
      else
        # Deliberately not "the operator approved it": this script sees a FIELD
        # in the batch, not a human. Who is entitled to set that field, and
        # what setting it attests to, is parallel.md § Seams/derived surfaces.
        _reason="${_reason}; the derivation is marked approved in the batch"
      fi
    fi

    if [ "$_assignment" = "same-track" ]; then
      _plan_union "$_i" "$_j"
    elif [ "$_relation" = "shared-tail" ]; then
      while IFS= read -r _t; do
        [ -n "$_t" ] || continue
        jq -nc --arg path "$_t" --arg a "$_a" --arg b "$_b" \
          '{path:$path, items:[$a,$b]}' >>"$_PLAN_TMP/tails.ndjson"
      done < <(printf '%s' "$_tails_hit" | sed '/^$/d' | LC_ALL=C sort -u)
    fi

    jq -nc --arg a "$_a" --arg b "$_b" --arg rel "$_relation" \
           --arg asg "$_assignment" --arg reason "$_reason" \
           --argjson derived "$_derived" \
      '{a:$a, b:$b, relation:$rel, assignment:$asg, derived:$derived, reason:$reason}' \
      >>"$_PLAN_TMP/pairs.ndjson"
  done
done

# --- tracks ------------------------------------------------------------------

_plan_track_count=0
_PLAN_ROOTS=()
_PLAN_ROOT_TRACK=()
for (( _i = 0; _i < ${#_PLAN_IDS[@]}; _i++ )); do
  _r="$(_plan_find "$_i")"
  _found=""
  for (( _k = 0; _k < ${#_PLAN_ROOTS[@]}; _k++ )); do
    if [ "${_PLAN_ROOTS[$_k]}" = "$_r" ]; then _found="${_PLAN_ROOT_TRACK[$_k]}"; break; fi
  done
  if [ -z "$_found" ]; then
    _plan_track_count=$((_plan_track_count + 1))
    _PLAN_ROOTS+=("$_r")
    _PLAN_ROOT_TRACK+=("$_plan_track_count")
  fi
done

# One track is not "track-1", it is THE serial track. Naming it so keeps
# "this drain is serial" readable in one field instead of inferred from a count.
_plan_track_name() {
  if [ "$_plan_track_count" -eq 1 ]; then printf 'serial'; else printf 'track-%s' "$1"; fi
}

: >"$_PLAN_TMP/items.ndjson"
: >"$_PLAN_TMP/cons.ndjson"
for (( _i = 0; _i < ${#_PLAN_IDS[@]}; _i++ )); do
  _r="$(_plan_find "$_i")"
  _tidx=""
  for (( _k = 0; _k < ${#_PLAN_ROOTS[@]}; _k++ )); do
    if [ "${_PLAN_ROOTS[$_k]}" = "$_r" ]; then _tidx="${_PLAN_ROOT_TRACK[$_k]}"; break; fi
  done
  _surface_json="$(printf '%s' "${_PLAN_GLOBS[$_i]}" | sed '/^$/d' | jq -R . | jq -sc .)"
  jq -nc --arg id "${_PLAN_IDS[$_i]}" --arg origin "${_PLAN_ORIGIN[$_i]}" \
         --argjson surface "$_surface_json" --arg track "$(_plan_track_name "$_tidx")" \
         --argjson tidx "$_tidx" --arg cons "${_PLAN_CONS[$_i]}" \
         --argjson approved "$([ "${_PLAN_APPROVED[$_i]}" = 1 ] && echo true || echo false)" \
    '{id:$id, origin:$origin, derivation_approved:$approved, surface:$surface,
      track:$track, track_index:$tidx,
      conservative: (if $cons == "" then null else $cons end)}' \
    >>"$_PLAN_TMP/items.ndjson"
  if [ -n "${_PLAN_CONS[$_i]}" ]; then
    jq -nc --arg id "${_PLAN_IDS[$_i]}" --arg reason "${_PLAN_CONS[$_i]}" \
      '{item:$id, reason:$reason}' >>"$_PLAN_TMP/cons.ndjson"
  fi
done

jq -n --slurpfile items "$_PLAN_TMP/items.ndjson" \
      --slurpfile pairs "$_PLAN_TMP/pairs.ndjson" \
      --slurpfile tails "$_PLAN_TMP/tails.ndjson" \
      --slurpfile cons  "$_PLAN_TMP/cons.ndjson" \
      --argjson tracks_n "$_plan_track_count" \
      --argjson seams "$_plan_seams" \
      --arg matcher "$_PLAN_MATCHER" \
      --arg tails_source "$_PLAN_TAILS_SOURCE" \
  '{version:1, degraded:false, degradation_reason:null,
    serial: ($tracks_n == 1), parallelism: $tracks_n,
    matcher: $matcher, shared_tails_source: $tails_source,
    tracks: ($items | group_by(.track_index)
             | map({track: .[0].track, items: map(.id)})),
    items: $items,
    pairs: $pairs,
    shared_tails: ($tails | group_by(.path)
                   | map({path: .[0].path, items: (map(.items[]) | unique)})),
    seams: $seams,
    conservative: $cons}'

# --- the operator-facing summary --------------------------------------------
#
# The map is the record; this is what a human reads at the batch gate. Both say
# the same thing, and the map is what a test asserts on.
_plan_announce "${#_PLAN_IDS[@]} item(s) -> ${_plan_track_count} track(s); parallelism ${_plan_track_count}"
if [ "$_PLAN_TAILS_SOURCE" != "default" ]; then
  _plan_announce "NON-DEFAULT shared-tail list in effect: ${_PLAN_TAILS_SOURCE} — every pattern in it BUYS parallelism"
fi
for (( _k = 0; _k < ${#_PLAN_ROOTS[@]}; _k++ )); do
  _line=""
  for (( _i = 0; _i < ${#_PLAN_IDS[@]}; _i++ )); do
    [ "$(_plan_find "$_i")" = "${_PLAN_ROOTS[$_k]}" ] || continue
    _line="${_line:+${_line} }${_PLAN_IDS[$_i]}"
  done
  _plan_announce "$(_plan_track_name "${_PLAN_ROOT_TRACK[$_k]}"): ${_line}"
done
while IFS= read -r _t; do
  [ -n "$_t" ] || continue
  _plan_announce "shared tail '${_t}' — an EXPECTED REBASE point for: $(jq -r --arg p "$_t" 'select(.path == $p) | .items[]' "$_PLAN_TMP/tails.ndjson" | LC_ALL=C sort -u | tr '\n' ' ')"
done < <(jq -r '.path' "$_PLAN_TMP/tails.ndjson" 2>/dev/null | LC_ALL=C sort -u)
while IFS= read -r _c; do
  [ -n "$_c" ] || continue
  _plan_announce "CONSERVATIVE: $_c"
done < <(jq -r '"\(.item) — \(.reason)"' "$_PLAN_TMP/cons.ndjson" 2>/dev/null)
while IFS= read -r _s; do
  [ -n "$_s" ] || continue
  _plan_announce "seam: $_s"
done < <(printf '%s' "$_plan_seams" | jq -r '.[] | "\(.between[0]) ~ \(.between[1]): \(.contract)"')

exit 0

#!/usr/bin/env bash
#
# check-scope.sh — does this item's actual change stay inside the file surface
# it declared?
#
# The declared surface is what bought the item its track (plan-tracks.sh). A
# change that reaches outside it invalidates that arithmetic AFTER the fact:
# the item may now be writing a file another in-flight track is writing too.
# So the surface is not a plan the drain forgets once work starts — it is
# CHECKED before the change is proposed, and a change outside it stops the
# item, and stops any in-flight track the excess intersects.
#
# ---------------------------------------------------------------------------
# WHY THIS REUSES THE GATE'S MATCHER
# ---------------------------------------------------------------------------
# `hook_path_matches` (home/hooks/lib.sh) is the same glob code the
# protected-path gate runs. A second matcher here would drift from it, and the
# direction it drifts is "fewer files look in-scope" or "more files look
# in-scope" — both wrong, one silently. The globs are passed as a QUOTED ARRAY
# EXPANSION (`"${globs[@]}"`): an unquoted one is word-split AND pathname-
# expanded by the shell, and `home/**` is by construction a pattern the shell
# is willing to expand, so the matcher would never see the glob at all. That
# call-site bug is documented in change-flow.md § Protected-path trigger; it is
# not repeated here.
#
# ---------------------------------------------------------------------------
# EVERY FAILURE IS LOUD
# ---------------------------------------------------------------------------
# The natural result of every failure mode below — a base that does not
# resolve, a matcher that did not load, a surface nobody declared — is "no
# excess found", which is the one wrong answer that looks like a right one.
# Each of them exits 65 instead.
#
# ---------------------------------------------------------------------------
# I/O
# ---------------------------------------------------------------------------
#   check-scope.sh --worktree DIR --base REF
#                  [--glob G]... [--surface-file F]
#                  [--conflict-map M] [--item ID] [--quiet]
#
# The surface comes from the conflict map's entry for --item, OR from
# --glob/--surface-file — never both: the map is the record of what was
# approved, and a glob that could quietly replace it is a second, unrecorded
# plan. Passing the map additionally answers the second half of the question:
# WHICH other tracks an excess intersects.
#
# stdout: the finding, as JSON — including the `surface` judged against,
# its `surface_source` and the `matcher` that judged it, so the verdict stays
# checkable after the run. stderr: the operator-facing summary.
#
# Exit codes:
#   0   every changed file is inside the declared surface
#   3   EXCESS — files outside the declared surface, named on stderr and in
#       `.excess`; any track they intersect is named in `.intersects`
#   64  usage error
#   65  cannot compare (fail closed — never reported as "clean")

if [ -z "${BASH_VERSION:-}" ]; then
  echo "check-scope.sh requires bash (run with bash or from a bash shell)" >&2
  exit 64  # EX_USAGE
fi

set -euo pipefail

_SCOPE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# The matcher loader, the glob primitives and the untrusted-glob validation all
# live in plan-tracks.sh, which is sourceable: one copy, one behaviour.
# shellcheck source=/dev/null
. "${_SCOPE_DIR}/plan-tracks.sh"

_scope_quiet=0

_scope_announce() {
  [ "$_scope_quiet" -eq 1 ] && return 0
  echo "  drain[scope]: $*" >&2
  return 0
}

_scope_usage() {
  echo "usage: check-scope.sh --worktree DIR --base REF" >&2
  echo "       [--glob G]... [--surface-file F] [--conflict-map M] [--item ID] [--quiet]" >&2
  exit 64
}

_scope_stop() {
  echo "  drain[scope]: CANNOT COMPARE — $1" >&2
  echo "  drain[scope]: this is NOT 'no excess found' — the item stops here" >&2
  exit 65
}

# =============================================================================
# main
# =============================================================================

_scope_ws=""
_scope_base=""
_scope_map=""
_scope_item=""
_scope_surface_file=""
_scope_surface_source=""
_scope_origin=""
_scope_globs=()

while [ "$#" -gt 0 ]; do
  case "$1" in
    --worktree) [ "$#" -ge 2 ] || _scope_usage; _scope_ws="$2"; shift 2 ;;
    --base) [ "$#" -ge 2 ] || _scope_usage; _scope_base="$2"; shift 2 ;;
    --glob) [ "$#" -ge 2 ] || _scope_usage; _scope_globs+=("$2"); _scope_surface_source="--glob"; shift 2 ;;
    --surface-file) [ "$#" -ge 2 ] || _scope_usage; _scope_surface_file="$2"; shift 2 ;;
    --conflict-map) [ "$#" -ge 2 ] || _scope_usage; _scope_map="$2"; shift 2 ;;
    --item) [ "$#" -ge 2 ] || _scope_usage; _scope_item="$2"; shift 2 ;;
    --quiet) _scope_quiet=1; shift ;;
    -h|--help) _scope_usage ;;
    *) echo "check-scope.sh: unknown argument '$1'" >&2; _scope_usage ;;
  esac
done

[ -n "$_scope_ws" ] || _scope_usage
[ -n "$_scope_base" ] || _scope_usage

command -v jq >/dev/null 2>&1 || _scope_stop "jq is required"

# --- the worktree ------------------------------------------------------------
#
# The toplevel must BE the given directory: a path one level inside the main
# checkout resolves to a perfectly valid repository and would compare the wrong
# tree's diff against this item's surface.
_scope_top="$(git -C "$_scope_ws" rev-parse --show-toplevel 2>/dev/null)" \
  || _scope_stop "'$_scope_ws' is not a git worktree"
_scope_ws_abs="$(cd "$_scope_ws" 2>/dev/null && pwd -P)" \
  || _scope_stop "'$_scope_ws' cannot be resolved"
_scope_top_abs="$(cd "$_scope_top" 2>/dev/null && pwd -P)" \
  || _scope_stop "'$_scope_top' cannot be resolved"
[ "$_scope_ws_abs" = "$_scope_top_abs" ] \
  || _scope_stop "'$_scope_ws' is not the toplevel of its worktree (that is $_scope_top)"

# A base that names no commit makes `git diff <base>...HEAD` produce nothing,
# and an empty diff reads exactly like a clean one.
git -C "$_scope_ws" rev-parse --verify --quiet "${_scope_base}^{commit}" >/dev/null \
  || _scope_stop "base '${_scope_base}' does not resolve to a commit"

# --- the declared surface ----------------------------------------------------

if [ -n "$_scope_surface_file" ]; then
  [ -f "$_scope_surface_file" ] || _scope_stop "surface file '$_scope_surface_file' not found"
  _scope_surface_source="--surface-file"
  while IFS= read -r _g; do
    [ -n "$_g" ] || continue
    case "$_g" in '#'*) continue ;; esac
    _scope_globs+=("$_g")
  done <"$_scope_surface_file"
fi

if [ -n "$_scope_map" ]; then
  [ -f "$_scope_map" ] || _scope_stop "conflict map '$_scope_map' not found"
  jq -e . "$_scope_map" >/dev/null 2>&1 || _scope_stop "conflict map '$_scope_map' is not valid JSON"
  [ -n "$_scope_item" ] || _scope_stop "--conflict-map needs --item to know whose surface to use"

  # THE MAP IS THE RECORD. A --glob beside a --conflict-map used to win
  # silently, which means the surface that was approved at the batch gate could
  # be replaced, at the moment of checking, by a wider one nobody saw — and the
  # output named neither. Refuse the combination outright instead of choosing a
  # precedence: whoever needs a different surface is describing a different
  # plan, and that belongs in the map.
  [ "${#_scope_globs[@]}" -eq 0 ] \
    || _scope_stop "--glob/--surface-file cannot be combined with --conflict-map; the map is the record of the approved surface"
  [ -z "$_scope_surface_file" ] \
    || _scope_stop "--surface-file cannot be combined with --conflict-map; the map is the record of the approved surface"

  jq -e --arg id "$_scope_item" '[.items[]? | select(.id == $id)] | length == 1' "$_scope_map" \
    >/dev/null 2>&1 || _scope_stop "the conflict map has no entry for '$_scope_item'"

  # A surface the map recorded as undeclared, or as DERIVED WITHOUT APPROVAL,
  # never bought a track — and it cannot certify a diff either. Checking only
  # the first case (the original defect here) let a derivation nobody approved
  # act as the authority on what this item was allowed to touch.
  _scope_origin="$(jq -r --arg id "$_scope_item" \
    '.items[] | select(.id == $id) | .origin' "$_scope_map")"
  [ "$_scope_origin" != "undeclared" ] \
    || _scope_stop "'$_scope_item' has no declared file surface in the conflict map"
  if [ "$_scope_origin" = "derived" ]; then
    jq -e --arg id "$_scope_item" \
      '.items[] | select(.id == $id) | .derivation_approved == true' "$_scope_map" \
      >/dev/null 2>&1 \
      || _scope_stop "'$_scope_item' has a DERIVED file surface whose derivation is not marked approved — it cannot certify this change"
  fi

  _scope_surface_source="conflict-map"
  while IFS= read -r _g; do
    [ -n "$_g" ] || continue
    _scope_globs+=("$_g")
  done < <(jq -r --arg id "$_scope_item" \
            '.items[] | select(.id == $id) | .surface[]?' "$_scope_map")
fi

[ "${#_scope_globs[@]}" -gt 0 ] \
  || _scope_stop "no declared file surface was given — there is nothing to compare the diff against"

for _g in "${_scope_globs[@]}"; do
  _plan_valid_glob "$_g" || _scope_stop "declared surface contains an unusable glob"
done

# --- the matcher -------------------------------------------------------------
#
# DRAIN_HOOK_LIB is SOURCED by the loader, so a value pointing anywhere is code
# execution AND a complete bypass of this check: a lib defining
# `hook_path_matches() { return 0; }` makes every changed file "inside the
# surface". The loader refuses anything but this repository's own
# home/hooks/lib.sh, and refuses that path if it is a symlink (rc 2); that
# refusal is reported here rather than quietly falling back, and the matcher
# that DID load is announced and reported in the finding.
_scope_matcher_rc=0
_plan_load_matcher || _scope_matcher_rc=$?
case "$_scope_matcher_rc" in
  0) _scope_announce "matcher: ${_PLAN_MATCHER}" ;;
  2) _scope_stop "DRAIN_HOOK_LIB ('${DRAIN_HOOK_LIB:-}') is not this repository's own matcher (only <repo>/home/hooks/lib.sh, not a symlink) — refusing to source it" ;;
  *) _scope_stop "hook_path_matches is unavailable — the gate's own glob matcher could not be loaded" ;;
esac

# --- the diff ----------------------------------------------------------------
#
# --no-renames is load-bearing, and the direction it matters is the one that is
# easy to get backwards. `--name-only` with rename detection ON reports a moved
# file at its DESTINATION only — so a file moved INTO the declared surface is
# reported solely as the (in-surface) path it arrived at, and the DELETION it
# left behind outside the surface vanishes from the diff. Deleting a file
# nobody declared is exactly the out-of-scope change this check exists to
# catch, and rename detection is what would hide it. With --no-renames both
# halves are reported, and the excess is visible.
_scope_changed="$(git -C "$_scope_ws" diff --name-only --no-renames "${_scope_base}"...HEAD)" \
  || _scope_stop "the diff against '${_scope_base}' could not be computed"

# Uncommitted work is invisible to base...HEAD. Publishing already requires a
# clean tree, so this is a warning about the comparison's reach, not a verdict.
if [ -n "$(git -C "$_scope_ws" status --porcelain)" ]; then
  _scope_announce "WARNING: the worktree is dirty — uncommitted changes are NOT part of this comparison"
fi

_scope_tmp="$(mktemp -d "${TMPDIR:-/tmp}/check-scope.XXXXXX")"
trap 'rm -rf "$_scope_tmp"' EXIT
: >"$_scope_tmp/excess"

_scope_n=0
while IFS= read -r _f; do
  [ -n "$_f" ] || continue
  _scope_n=$((_scope_n + 1))
  if ! hook_path_matches "$_f" "${_scope_globs[@]}"; then
    printf '%s\n' "$_f" >>"$_scope_tmp/excess"
  fi
done <<<"$_scope_changed"

_scope_excess_json="$(jq -Rsc 'split("\n") | map(select(length > 0))' <"$_scope_tmp/excess")"
_scope_excess_n="$(printf '%s' "$_scope_excess_json" | jq 'length')"

# --- whose track does the excess reach into? ---------------------------------
#
# An excess file is this item's problem; an excess file that another in-flight
# item declared is THAT TRACK's problem too, and it has to stop as well — it
# may already be writing the same file.
: >"$_scope_tmp/intersects"
if [ -n "$_scope_map" ] && [ "$_scope_excess_n" -gt 0 ]; then
  while IFS= read -r _other; do
    [ -n "$_other" ] || continue
    [ "$_other" = "$_scope_item" ] && continue
    _other_globs=()
    while IFS= read -r _g; do
      [ -n "$_g" ] || continue
      _other_globs+=("$_g")
    done < <(jq -r --arg id "$_other" '.items[] | select(.id == $id) | .surface[]?' "$_scope_map")
    [ "${#_other_globs[@]}" -gt 0 ] || continue
    : >"$_scope_tmp/hit"
    while IFS= read -r _f; do
      [ -n "$_f" ] || continue
      if hook_path_matches "$_f" "${_other_globs[@]}"; then
        printf '%s\n' "$_f" >>"$_scope_tmp/hit"
      fi
    done <"$_scope_tmp/excess"
    [ -s "$_scope_tmp/hit" ] || continue
    _other_track="$(jq -r --arg id "$_other" '.items[] | select(.id == $id) | .track' "$_scope_map")"
    jq -Rsc --arg id "$_other" --arg track "$_other_track" \
      'split("\n") | map(select(length > 0)) | {item:$id, track:$track, paths:.}' \
      <"$_scope_tmp/hit" >>"$_scope_tmp/intersects"
  done < <(jq -r '.items[]?.id' "$_scope_map")
fi

# The finding names the SURFACE it judged against and where that surface came
# from. Without those two fields "within_surface: true" is unfalsifiable after
# the fact — it could have been judged against the approved map or against
# whatever glob the invocation happened to carry, and a reader cannot tell.
_scope_surface_json="$(printf '%s\n' "${_scope_globs[@]}" \
  | jq -Rsc 'split("\n") | map(select(length > 0))')"

jq -n --arg item "${_scope_item:-unnamed}" --arg base "$_scope_base" \
      --arg worktree "$_scope_ws_abs" \
      --arg matcher "${_PLAN_MATCHER:-}" \
      --arg surface_source "${_scope_surface_source:-unspecified}" \
      --arg origin "${_scope_origin:-declared}" \
      --argjson surface "$_scope_surface_json" \
      --argjson changed "$_scope_n" \
      --argjson excess "$_scope_excess_json" \
      --slurpfile intersects "$_scope_tmp/intersects" \
  '{item:$item, base:$base, worktree:$worktree, matcher:$matcher,
    surface:$surface, surface_source:$surface_source, origin:$origin,
    changed:$changed,
    within_surface: ($excess | length == 0),
    excess:$excess, intersects:$intersects}'

if [ "$_scope_excess_n" -eq 0 ]; then
  _scope_announce "${_scope_item:-the change}: ${_scope_n} changed file(s), all inside the declared surface"
  exit 0
fi

_scope_announce "OUT OF SCOPE: ${_scope_item:-the change} changed ${_scope_excess_n} file(s) outside its declared surface:"
while IFS= read -r _f; do
  [ -n "$_f" ] || continue
  _scope_announce "  - $_f"
done <"$_scope_tmp/excess"
_scope_announce "the item STOPS here — it is not proposed until the surface or the change is corrected"
while IFS= read -r _line; do
  [ -n "$_line" ] || continue
  _scope_announce "STOP THAT TRACK TOO: $_line"
done < <(jq -r '"\(.track) (\(.item)) — its surface covers \(.paths | join(", "))"' \
           "$_scope_tmp/intersects" 2>/dev/null)
exit 3

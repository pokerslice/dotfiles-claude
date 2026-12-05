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
# THE ONE ADMITTED EDIT OUTSIDE THE SURFACE (AB#985, REQ-636)
# ---------------------------------------------------------------------------
# A change that adds a requirement's first test MUST add that id to
# `.claude/requirements.json` in the same change, or the adoption check
# (scripts/verify-requirement-adoption.sh) refuses the repo for an undeclared
# requirement. A Story that forgot to declare the manifest therefore had two
# exits, both bad: stop on scope, or leave the manifest stale. Refinement is
# told to declare the manifest anyway (home/skills/refine/SKILL.md § 1); this is
# the backstop, and it is an ALLOWLIST of exactly one shape. The manifest, when
# outside the surface, is admitted only if:
#
#   * the change MODIFIES it as a regular file (not created, deleted, retyped
#     or turned into a symlink);
#   * base and head each parse as exactly one JSON object with no duplicate key
#     at any depth (jq keeps the LAST of two equal keys while a reviewer reads
#     the first, so a duplicate would let the text say one thing and the
#     comparison see another);
#   * the PARSED documents are equal apart from `.requirements`, and removing
#     the added entries from head's `.requirements` leaves base's array exactly,
#     in order — nothing removed, edited or reordered;
#   * every added entry is exactly `{"id": "REQ-N"}`, an id base does not
#     declare, added once; and at least one is added;
#   * every added id is NAMED BY THIS CHANGE: a test file inside the declared
#     surface carries an annotation for it at head that the same file did not
#     carry at base. An id that only a pre-existing test names is not "its own
#     new test", and stays excess.
#
# Everything else about the manifest stays excess (exit 3), with the rule that
# refused it in `.not_admitted`. The manifest and the test files are written by
# the change being judged, so they are read as DATA only: blobs by object id,
# parsed by jq or matched by grep, never evaluated, sourced or glob-expanded.
# A git step that fails here is "cannot compare" (exit 65), never "admitted".
#
# What counts as an annotation, and which files can carry one, is the adoption
# check's vocabulary, COPIED here (this script must stay self-contained beside
# plan-tracks.sh). A test asserts the copies are identical; see
# _SCOPE_ANNOTATION. The admission proves the id is NAMED by a new test, not
# that the test is honest or passes — that is the adoption check's and the
# verify run's question, not scope's.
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
# checkable after the run; `admitted` lists an out-of-surface manifest edit
# that was admitted and the ids it added, `not_admitted` the rule that refused
# one. stderr: the operator-facing summary.
#
# Exit codes:
#   0   every changed file is inside the declared surface, or is the one
#       admitted shape of requirements-manifest edit (see THE ONE ADMITTED
#       EDIT OUTSIDE THE SURFACE below), recorded in `.admitted`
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
# the requirements-manifest admission (AB#985) — see the header
# =============================================================================

_SCOPE_MANIFEST_REL='.claude/requirements.json'

# COPIED, byte for byte, from scripts/verify-requirement-adoption.sh
# (_ADOPT_ANNOTATION and _ADOPT_EXCLUDED_EXTS): what a test says to name the
# requirement it verifies, and the data/doc extensions that are never a test.
# tests/requirements/ab-985-requirements-manifest-scope.bats fails when either
# copy drifts from its source; change both in one commit.
_SCOPE_ANNOTATION='^[[:space:]]*(#+|/{2,}|/\*+|\*+|-{2,}|;+)[[:space:]]*@verifies[[:space:]]+REQ-[0-9]+|^[[:space:]]*@test[[:space:]]+["'"'"']REQ-[0-9]+:|^[[:space:]]*(it|test|describe|specify)[[:space:]]*\([[:space:]]*["'"'"']REQ-[0-9]+:'
_SCOPE_EXCLUDED_EXTS='json yaml yml md txt csv'

# Ids are shaped AND length-bounded, as in the adoption check. An id longer
# than the bound names nothing (it is not cut down to a prefix that might
# match a declared id).
_SCOPE_ID_RE='^REQ-[0-9]{1,18}$'
_SCOPE_ID_JQ='\AREQ-[0-9]{1,18}\z'
_SCOPE_OID_RE='^[0-9a-f]{40}([0-9a-f]{24})?$'

_scope_refusal_code=""
_scope_refusal_reason=""

_scope_refuse() {  # <code> <reason>
  _scope_refusal_code="$1"
  _scope_refusal_reason="$2"
  return 1
}

# _scope_is_test_file <path> — the adoption scan's test-file contract, applied
# to a path STRING: not under a `.git` or `.claude` directory, a basename the
# scan's `find -name` list accepts, and a final extension (case-insensitive)
# that is not a data/doc one. `case` matches the string; nothing here is
# expanded against the filesystem.
_scope_is_test_file() {
  local p="$1" base ext x
  case "/$p" in */.git/*|*/.claude/*) return 1 ;; esac
  base="${p##*/}"
  case "$base" in
    *.bats|*_test.*|*.test.*|test_*|*_spec.*|*.spec.*|*Test.*|*Tests.*|*Spec.*) ;;
    *) return 1 ;;
  esac
  ext=""
  case "$base" in *.*) ext="$(printf '%s' "${base##*.}" | tr '[:upper:]' '[:lower:]')" ;; esac
  for x in $_SCOPE_EXCLUDED_EXTS; do
    [ "$ext" != "$x" ] || return 1
  done
  return 0
}

# _scope_ids_in_blob <object-id> <out> — the ids the blob's annotations name,
# one per line, sorted and unique. The blob is read by object id, so no path
# from the change is ever interpreted. A binary blob names nothing (grep -I).
# Non-zero only when the blob could not be read or a grep failed outright
# (status >= 2); the caller turns that into "cannot compare".
_scope_ids_in_blob() {
  local rc=0
  git -C "$_scope_ws" cat-file blob "$1" >"$_scope_tmp/blob" 2>/dev/null || return 1
  grep -IoE -- "$_SCOPE_ANNOTATION" "$_scope_tmp/blob" >"$_scope_tmp/ann" 2>/dev/null || rc=$?
  [ "$rc" -le 1 ] || return 1
  rc=0
  grep -oE -- 'REQ-[0-9]+' "$_scope_tmp/ann" >"$_scope_tmp/ann.req" 2>/dev/null || rc=$?
  [ "$rc" -le 1 ] || return 1
  rc=0
  grep -E -- "$_SCOPE_ID_RE" "$_scope_tmp/ann.req" >"$_scope_tmp/ann.ids" 2>/dev/null || rc=$?
  [ "$rc" -le 1 ] || return 1
  LC_ALL=C sort -u "$_scope_tmp/ann.ids" >"$2" 2>/dev/null || return 1
}

# _scope_one_object <file> <side> — exactly one JSON value, an object, with no
# key repeated at ANY depth. Duplicates are found off jq's --stream events,
# which still carry both occurrences: each key occurrence yields exactly one
# event — its scalar leaf, or the close event of its container (whose path is
# the container's last child, so the key's path is that minus one step).
# Array indices never repeat, so only a repeated object key is reported.
_scope_one_object() {
  local f="$1" side="$2" n dups
  n="$(jq -s 'length' "$f" 2>/dev/null)" \
    || { _scope_refuse not-one-object "its ${side} content is not valid JSON"; return 1; }
  [ "$n" = "1" ] \
    || { _scope_refuse not-one-object "its ${side} content holds ${n} JSON values, not one"; return 1; }
  jq -e 'type == "object"' "$f" >/dev/null 2>&1 \
    || { _scope_refuse not-one-object "its ${side} content is not a JSON object"; return 1; }
  dups="$(jq -rn --stream '
            inputs
            | if length == 2 then .[0]
              elif (.[0] | length) >= 2 then .[0][:-1]
              else empty end
            | tojson' "$f" 2>/dev/null | LC_ALL=C sort | uniq -d)" \
    || { _scope_refuse not-one-object "its ${side} content could not be scanned for duplicate keys"; return 1; }
  [ -z "$dups" ] \
    || { _scope_refuse duplicate-key "its ${side} content repeats a key, and only the last occurrence is read"; return 1; }
  return 0
}

# _scope_raw_fields <meta> — split one `git diff --raw` record header
# (`:<srcmode> <dstmode> <srcoid> <dstoid> <status>`) into _sr_*; non-zero when
# it is not that shape.
_scope_raw_fields() {
  local rest
  case "$1" in :*) ;; *) return 1 ;; esac
  rest="${1#:}"
  IFS=' ' read -r _sr_sm _sr_dm _sr_so _sr_do _sr_st _sr_extra <<<"$rest" || return 1
  [ -n "$_sr_st" ] && [ -z "$_sr_extra" ] || return 1
  [[ "$_sr_so" =~ $_SCOPE_OID_RE ]] && [[ "$_sr_do" =~ $_SCOPE_OID_RE ]] || return 1
  return 0
}

# _scope_admit_manifest — 0 when the out-of-surface manifest edit is the one
# admitted shape, its added ids written to $_scope_tmp/added; 1 with
# _scope_refusal_code/_reason set otherwise. A git step that fails stops the
# whole check (65); it never turns into either answer.
_scope_admit_manifest() {
  local meta path found="" m_so m_do code

  # 1. The manifest's own record: modified in place, as a regular file.
  while IFS= read -r -d '' meta && IFS= read -r -d '' path; do
    [ "$path" = "$_SCOPE_MANIFEST_REL" ] || continue
    _scope_raw_fields "$meta" || _scope_stop "the diff record for ${_SCOPE_MANIFEST_REL} is not in the expected form"
    found=1
    break
  done <"$_scope_tmp/raw"
  [ -n "$found" ] || _scope_stop "${_SCOPE_MANIFEST_REL} is in the changed-file list but not in the diff records"
  if [ "$_sr_st" != "M" ] || [ "$_sr_sm" != "$_sr_dm" ]; then
    _scope_refuse not-modified "the change creates, deletes or retypes it rather than editing it in place"
    return 1
  fi
  case "$_sr_sm" in
    100644|100755) ;;
    *) _scope_refuse not-modified "it is not a regular file (mode ${_sr_sm})"; return 1 ;;
  esac
  m_so="$_sr_so"
  m_do="$_sr_do"

  # 2. Both sides, as data.
  git -C "$_scope_ws" cat-file blob "$m_so" >"$_scope_tmp/manifest.base" 2>/dev/null \
    || _scope_stop "the base content of ${_SCOPE_MANIFEST_REL} could not be read"
  git -C "$_scope_ws" cat-file blob "$m_do" >"$_scope_tmp/manifest.head" 2>/dev/null \
    || _scope_stop "the changed content of ${_SCOPE_MANIFEST_REL} could not be read"
  _scope_one_object "$_scope_tmp/manifest.base" base || return 1
  _scope_one_object "$_scope_tmp/manifest.head" changed || return 1

  # 3. The parsed comparison. Head's array, with the added entries taken out,
  #    must BE base's array: walking head, an element equal to base's next one
  #    is kept; anything else must be a well-formed new entry. An added entry's
  #    id is never one base declares, so an added entry never equals a base
  #    entry and the walk has exactly one reading.
  jq -n --slurpfile b "$_scope_tmp/manifest.base" --slurpfile h "$_scope_tmp/manifest.head" \
        --arg re "$_SCOPE_ID_JQ" '
    $b[0] as $B | $h[0] as $H
    | if ($B.requirements | type) != "array" or ($H.requirements | type) != "array" then
        {code: "no-requirements-array"}
      elif ($B | del(.requirements)) != ($H | del(.requirements)) then
        {code: "other-field-changed"}
      else
        $B.requirements as $BR
        | ($BR | map(select(type == "object" and (.id | type) == "string") | {key: .id, value: true})
               | from_entries) as $declared
        | reduce $H.requirements[] as $e ({i: 0, added: [], seen: {}, code: null};
            if .code != null then .
            elif .i < ($BR | length) and $e == $BR[.i] then .i += 1
            elif ($e | type) != "object" or ($e | keys) != ["id"] or ($e.id | type) != "string"
                 or ($e.id | test($re) | not) then .code = "entry-shape"
            elif $declared[$e.id] == true then .code = "existing-entries-changed"
            elif .seen[$e.id] == true then .code = "duplicate-id"
            else .added += [$e.id] | .seen[$e.id] = true
            end)
        | if .code != null then {code: .code}
          elif .i != ($BR | length) then {code: "existing-entries-changed"}
          elif (.added | length) == 0 then {code: "adds-nothing"}
          else {code: null, added: .added}
          end
      end' >"$_scope_tmp/compare" 2>/dev/null \
    || _scope_stop "the base and changed ${_SCOPE_MANIFEST_REL} could not be compared"

  code="$(jq -r '.code // empty' "$_scope_tmp/compare")" \
    || _scope_stop "the manifest comparison could not be read back"
  case "$code" in
    "") ;;
    no-requirements-array)
      _scope_refuse "$code" "base or changed content has no 'requirements' array"; return 1 ;;
    other-field-changed)
      _scope_refuse "$code" "a field other than 'requirements' changed"; return 1 ;;
    existing-entries-changed)
      _scope_refuse "$code" "an existing entry was removed, edited or moved"; return 1 ;;
    entry-shape)
      _scope_refuse "$code" "an added entry is not exactly {\"id\": \"REQ-N\"}"; return 1 ;;
    duplicate-id)
      _scope_refuse "$code" "an id is added more than once"; return 1 ;;
    adds-nothing)
      _scope_refuse "$code" "it adds no requirement id"; return 1 ;;
    *) _scope_stop "the manifest comparison returned an unknown result" ;;
  esac
  jq -r '.added[]' "$_scope_tmp/compare" >"$_scope_tmp/added" \
    || _scope_stop "the added ids could not be read back"

  # 4. Every added id is named by this change: an annotation at head, in a
  #    test file inside the declared surface, that the same path did not
  #    carry at base.
  : >"$_scope_tmp/named"
  while IFS= read -r -d '' meta && IFS= read -r -d '' path; do
    [ "$path" != "$_SCOPE_MANIFEST_REL" ] || continue
    _scope_raw_fields "$meta" || _scope_stop "a diff record is not in the expected form"
    case "$_sr_dm" in 100644|100755) ;; *) continue ;; esac
    _scope_is_test_file "$path" || continue
    hook_path_matches "$path" "${_scope_globs[@]}" || continue
    _scope_ids_in_blob "$_sr_do" "$_scope_tmp/ids.head" \
      || _scope_stop "a changed test file could not be read for the ids it names"
    : >"$_scope_tmp/ids.base"
    case "$_sr_sm" in
      100644|100755)
        _scope_ids_in_blob "$_sr_so" "$_scope_tmp/ids.base" \
          || _scope_stop "a changed test file's base content could not be read for the ids it names" ;;
    esac
    LC_ALL=C comm -23 "$_scope_tmp/ids.head" "$_scope_tmp/ids.base" >>"$_scope_tmp/named" \
      || _scope_stop "the ids a changed test file adds could not be computed"
  done <"$_scope_tmp/raw"

  jq -n --rawfile added "$_scope_tmp/added" --rawfile named "$_scope_tmp/named" '
      ($named | split("\n") | map(select(length > 0) | {key: ., value: true}) | from_entries) as $n
      | $added | split("\n") | map(select(length > 0 and ($n[.] != true)))' \
    >"$_scope_tmp/unnamed" 2>/dev/null \
    || _scope_stop "the added ids could not be compared with the ids the change's tests name"
  if [ "$(jq 'length' "$_scope_tmp/unnamed")" != "0" ]; then
    _scope_refuse unnamed-id "no test added by this change names $(jq -r '(.[:10] | join(", ")) + (if length > 10 then " (and \(length - 10) more)" else "" end)' "$_scope_tmp/unnamed")"
    return 1
  fi
  return 0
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

# --- the one admitted edit outside the surface -------------------------------
#
# Only ever REMOVES the manifest from the excess, and only when every rule in
# the header holds; it adds nothing to the surface and judges no other file.
: >"$_scope_tmp/admitted"
: >"$_scope_tmp/not_admitted"
if grep -qxF -- "$_SCOPE_MANIFEST_REL" "$_scope_tmp/excess"; then
  git -C "$_scope_ws" diff --raw -z --no-abbrev --no-renames "${_scope_base}"...HEAD >"$_scope_tmp/raw" \
    || _scope_stop "the diff records against '${_scope_base}' could not be computed"
  if _scope_admit_manifest; then
    _scope_rc=0
    grep -vxF -- "$_SCOPE_MANIFEST_REL" "$_scope_tmp/excess" >"$_scope_tmp/excess.kept" || _scope_rc=$?
    [ "$_scope_rc" -le 1 ] || _scope_stop "the admitted manifest could not be taken out of the excess"
    mv "$_scope_tmp/excess.kept" "$_scope_tmp/excess" \
      || _scope_stop "the admitted manifest could not be taken out of the excess"
    jq -Rsc --arg path "$_SCOPE_MANIFEST_REL" \
      '{path:$path, rule:"adds-ids-its-own-new-tests-name", added_ids:(split("\n") | map(select(length > 0)))}' \
      <"$_scope_tmp/added" >"$_scope_tmp/admitted" \
      || _scope_stop "the admission could not be recorded"
    _scope_announce "admitted outside the surface: ${_SCOPE_MANIFEST_REL} only adds $(tr '\n' ' ' <"$_scope_tmp/added")— each named by a test this change adds"
  else
    jq -nc --arg path "$_SCOPE_MANIFEST_REL" --arg code "$_scope_refusal_code" \
          --arg reason "$_scope_refusal_reason" '{path:$path, code:$code, reason:$reason}' \
      >"$_scope_tmp/not_admitted" \
      || _scope_stop "the refused admission could not be recorded"
    _scope_announce "${_SCOPE_MANIFEST_REL} is not admitted outside the surface (${_scope_refusal_code}): ${_scope_refusal_reason}"
  fi
fi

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
      --slurpfile admitted "$_scope_tmp/admitted" \
      --slurpfile not_admitted "$_scope_tmp/not_admitted" \
  '{item:$item, base:$base, worktree:$worktree, matcher:$matcher,
    surface:$surface, surface_source:$surface_source, origin:$origin,
    changed:$changed,
    within_surface: ($excess | length == 0),
    excess:$excess, intersects:$intersects,
    admitted:$admitted, not_admitted:$not_admitted}'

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

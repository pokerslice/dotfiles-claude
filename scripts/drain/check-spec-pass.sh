#!/usr/bin/env bash
#
# check-spec-pass.sh — is this item's history the spec-pass shape, and nothing
# else?
#
# For an item that delivers requirement behaviour (REQ-995), the test-writer
# records failing expectations from the Requirement BEFORE the implementer is
# dispatched (home/skills/drain/SKILL.md § 2c). "Before" is a claim about git
# history, so it is checked against git history: the drain runs this after the
# spec pass, before the implementer is dispatched, and again in § 2f before the
# push. Any non-zero exit is a STOP for the item.
#
# ---------------------------------------------------------------------------
# THE ONE ACCEPTED SHAPE (allowlist polarity)
# ---------------------------------------------------------------------------
# Accepted only when ALL of these hold; anything else is a violation (exit 3):
#
#   linear       base..head holds no merge commit, and base is an ancestor of
#                head. A merge makes "the first commit after the base"
#                ambiguous (which parent line is first?), so non-linear history
#                is REFUSED rather than guessed at.
#   spec-first   the spec commit's one and only parent is the base: it is the
#                first commit after the base.
#   descends     the spec commit is head or an ancestor of it, and every other
#                commit in base..head descends from it — no implementation
#                commit predates the expectations.
#   test-only    the spec commit changes at least one path, and every path it
#                changes is an ADDED or MODIFIED regular file (mode 100644 or
#                100755) under a test root. A deletion, a symlink, a submodule
#                or a path outside every test root is a violation: writing
#                expectations adds or extends tests, it never removes them.
#
# head == spec is the accepted shape before the implementer is dispatched.
#
# What counts as a TEST PATH: a path under one of the test roots, read from the
# requirements manifest (`.claude/requirements.json`, its `test_roots`) AS IT IS
# AT THE BASE — never at the spec commit or head, so an item cannot widen its
# own allowlist. A base with no manifest, or a manifest without `test_roots`,
# uses the adoption checker's defaults: `tests`, `test`, `spec`
# (scripts/verify-requirement-adoption.sh). In this repo that is `tests/**`.
# A root must be a relative path of [A-Za-z0-9._-] segments, none starting with
# `.` (so no `.`, `..` or hidden directory) and no trailing `/`; a malformed
# root, or more than 32, is exit 65 — refused, never guessed at.
#
# Uncommitted work is not history and is not judged here.
#
# ---------------------------------------------------------------------------
# I/O
# ---------------------------------------------------------------------------
#   check-spec-pass.sh --base SHA --spec SHA --head SHA [--worktree DIR] [--quiet]
#
#   --base / --spec / --head  each a FULL object name (40 or 64 lowercase hex)
#                             naming a commit in the repository. Abbreviations
#                             and ref names are refused: a ref moves, and the
#                             check must judge exactly the commits recorded.
#   --worktree DIR            the item's worktree (default: the current
#                             directory). Every git command runs `git -C DIR`.
#
# stdout: the finding, as JSON (`accepted`, `violations[]` with `rule` and
# `detail`, `spec_paths`, `test_roots` and their `test_roots_source`).
# stderr: the operator-facing summary.
#
# Exit codes:
#   0   the history is the spec-pass shape
#   3   VIOLATION — the history is not that shape; every violated rule is
#       named on stderr and in `.violations`
#   64  usage error: a missing, repeated-to-empty, unknown or malformed argument
#       (not a full lowercase-hex object name), or not bash
#   65  cannot determine (fail closed — never reported as "accepted"): jq or
#       git missing, not a git repository, a well-formed name that is not a
#       commit here, the base's manifest unreadable or its test_roots malformed,
#       or a git query that failed

if [ -z "${BASH_VERSION:-}" ]; then
  echo "check-spec-pass.sh requires bash (run with bash or from a bash shell)" >&2
  exit 64  # EX_USAGE
fi

set -euo pipefail

_sp_quiet=0
_sp_announce() {
  [ "$_sp_quiet" -eq 1 ] && return 0
  echo "  drain[spec-pass]: $*" >&2
  return 0
}
_sp_usage() {
  echo "usage: check-spec-pass.sh --base SHA --spec SHA --head SHA [--worktree DIR] [--quiet]" >&2
  exit 64
}
_sp_stop() {
  echo "  drain[spec-pass]: CANNOT DETERMINE — $1" >&2
  echo "  drain[spec-pass]: this is NOT 'the spec pass is in order' — the item stops here" >&2
  exit 65
}
# A path is printed to stderr without its control characters; the JSON on
# stdout carries it exactly (jq --arg escapes it).
_sp_san() { printf '%s' "$1" | LC_ALL=C tr -d '\000-\037\177'; }

_sp_base=""
_sp_spec=""
_sp_head=""
_sp_ws="."

while [ "$#" -gt 0 ]; do
  case "$1" in
    --base) [ "$#" -ge 2 ] || _sp_usage; _sp_base="$2"; shift 2 ;;
    --spec) [ "$#" -ge 2 ] || _sp_usage; _sp_spec="$2"; shift 2 ;;
    --head) [ "$#" -ge 2 ] || _sp_usage; _sp_head="$2"; shift 2 ;;
    --worktree) [ "$#" -ge 2 ] || _sp_usage; _sp_ws="$2"; shift 2 ;;
    --quiet) _sp_quiet=1; shift ;;
    -h|--help) _sp_usage ;;
    *) echo "check-spec-pass.sh: unknown argument '$(_sp_san "$1")'" >&2; _sp_usage ;;
  esac
done

_sp_full_sha() {
  [[ $1 =~ ^[0-9a-f]{40}$ || $1 =~ ^[0-9a-f]{64}$ ]]
}
for _sp_pair in "base:$_sp_base" "spec:$_sp_spec" "head:$_sp_head"; do
  _sp_name="${_sp_pair%%:*}"
  _sp_val="${_sp_pair#*:}"
  [ -n "$_sp_val" ] || { echo "check-spec-pass.sh: --$_sp_name is required" >&2; _sp_usage; }
  _sp_full_sha "$_sp_val" \
    || { echo "check-spec-pass.sh: --$_sp_name is not a full lowercase-hex object name" >&2; _sp_usage; }
done
[ -n "$_sp_ws" ] || _sp_usage

command -v jq >/dev/null 2>&1 || _sp_stop "jq is required"
command -v git >/dev/null 2>&1 || _sp_stop "git is required"
[ -d "$_sp_ws" ] || _sp_stop "'$(_sp_san "$_sp_ws")' is not a directory"
git -C "$_sp_ws" rev-parse --git-dir >/dev/null 2>&1 \
  || _sp_stop "'$(_sp_san "$_sp_ws")' is not a git repository"

g() { git -C "$_sp_ws" "$@"; }

# Each name must be a commit that peels to ITSELF: a tag or tree object name
# that happens to peel to a commit is not the commit the record names.
for _sp_pair in "base:$_sp_base" "spec:$_sp_spec" "head:$_sp_head"; do
  _sp_name="${_sp_pair%%:*}"
  _sp_val="${_sp_pair#*:}"
  _sp_got="$(g rev-parse --verify --quiet --end-of-options "${_sp_val}^{commit}" 2>/dev/null)" || _sp_got=""
  [ "$_sp_got" = "$_sp_val" ] || _sp_stop "--$_sp_name $_sp_val is not a commit in this repository"
done

_sp_tmp="$(mktemp -d "${TMPDIR:-/tmp}/check-spec-pass.XXXXXX")" || _sp_stop "no temporary directory"
trap 'rm -rf -- "$_sp_tmp"' EXIT
: >"$_sp_tmp/violations"

_sp_violate() {
  jq -nc --arg rule "$1" --arg detail "$2" '{rule:$rule, detail:$detail}' >>"$_sp_tmp/violations" \
    || _sp_stop "a violation could not be recorded"
}

# --- the test roots, as the BASE declares them ---------------------------------
_sp_manifest_rel=".claude/requirements.json"
_sp_roots_source="default"
printf 'tests\ntest\nspec\n' >"$_sp_tmp/roots"
_sp_mtype="$(g cat-file -t --end-of-options "${_sp_base}:${_sp_manifest_rel}" 2>/dev/null)" || _sp_mtype=""
case "$_sp_mtype" in
  '') ;;   # no manifest at the base: the defaults stand
  blob)
    g cat-file blob --end-of-options "${_sp_base}:${_sp_manifest_rel}" >"$_sp_tmp/manifest" 2>/dev/null \
      || _sp_stop "the base's $_sp_manifest_rel could not be read"
    jq -e 'type == "object"' "$_sp_tmp/manifest" >/dev/null 2>&1 \
      || _sp_stop "the base's $_sp_manifest_rel is not one JSON object"
    if jq -e 'has("test_roots")' "$_sp_tmp/manifest" >/dev/null 2>&1; then
      jq -e '.test_roots | type == "array" and length >= 1 and length <= 32 and (map(type == "string") | all)' \
        "$_sp_tmp/manifest" >/dev/null 2>&1 \
        || _sp_stop "the base's $_sp_manifest_rel test_roots is not an array of 1 to 32 strings"
      jq -r '.test_roots[]' "$_sp_tmp/manifest" >"$_sp_tmp/roots" \
        || _sp_stop "the base's $_sp_manifest_rel test_roots could not be read"
      while IFS= read -r _sp_root; do
        [[ $_sp_root =~ ^[A-Za-z0-9_-][A-Za-z0-9._-]*(/[A-Za-z0-9_-][A-Za-z0-9._-]*)*$ ]] \
          || _sp_stop "the base's $_sp_manifest_rel declares a test root that is not a plain relative path: '$(_sp_san "$_sp_root")'"
      done <"$_sp_tmp/roots"
      _sp_roots_source="base:$_sp_manifest_rel"
    fi
    ;;
  *) _sp_stop "the base's $_sp_manifest_rel is not a file" ;;
esac

_sp_under_root() {
  local p="$1" r
  while IFS= read -r r; do
    [ -n "$r" ] || continue
    case "$p" in "$r"/*) return 0 ;; esac
  done <"$_sp_tmp/roots"
  return 1
}

# --- linear --------------------------------------------------------------------
_sp_rc=0
g merge-base --is-ancestor "$_sp_base" "$_sp_head" || _sp_rc=$?
case $_sp_rc in
  0) ;;
  1) _sp_violate linear "the base is not an ancestor of head" ;;
  *) _sp_stop "git merge-base --is-ancestor base head failed (exit $_sp_rc)" ;;
esac
_sp_merges="$(g rev-list --merges --count --end-of-options "${_sp_base}..${_sp_head}")" \
  || _sp_stop "the merges in base..head could not be counted"
[[ $_sp_merges =~ ^[0-9]+$ ]] || _sp_stop "the merge count is not a number"
[ "$_sp_merges" -eq 0 ] \
  || _sp_violate linear "base..head holds $_sp_merges merge commit(s) — non-linear history is refused, not guessed at"

# --- spec-first ------------------------------------------------------------------
_sp_parents="$(g rev-list --parents -n 1 --end-of-options "$_sp_spec")" \
  || _sp_stop "the spec commit's parents could not be read"
_sp_parents="${_sp_parents#"$_sp_spec"}"
_sp_parents="${_sp_parents# }"
if [ "$_sp_parents" != "$_sp_base" ]; then
  if [ -z "$_sp_parents" ]; then
    _sp_violate spec-first "the spec commit has no parent"
  else
    _sp_violate spec-first "the spec commit's parent(s) are $_sp_parents, not exactly the base"
  fi
fi

# --- descends ---------------------------------------------------------------------
_sp_rc=0
g merge-base --is-ancestor "$_sp_spec" "$_sp_head" || _sp_rc=$?
case $_sp_rc in
  0) ;;
  1) _sp_violate descends "the spec commit is not head or an ancestor of head" ;;
  *) _sp_stop "git merge-base --is-ancestor spec head failed (exit $_sp_rc)" ;;
esac
# Every commit in base..head other than spec must be on the ancestry path
# spec..head (a descendant of spec that head reaches).
g rev-list --end-of-options "${_sp_base}..${_sp_head}" >"$_sp_tmp/all.raw" \
  || _sp_stop "base..head could not be listed"
g rev-list --ancestry-path --end-of-options "${_sp_spec}..${_sp_head}" >"$_sp_tmp/after.raw" \
  || _sp_stop "the ancestry path spec..head could not be listed"
printf '%s\n' "$_sp_spec" >>"$_sp_tmp/after.raw"
LC_ALL=C sort -u "$_sp_tmp/all.raw" >"$_sp_tmp/all" || _sp_stop "sort failed"
LC_ALL=C sort -u "$_sp_tmp/after.raw" >"$_sp_tmp/after" || _sp_stop "sort failed"
LC_ALL=C comm -23 "$_sp_tmp/all" "$_sp_tmp/after" >"$_sp_tmp/stray" || _sp_stop "comm failed"
while IFS= read -r _sp_c; do
  [ -n "$_sp_c" ] || continue
  _sp_violate descends "commit $_sp_c in base..head does not descend from the spec commit"
done <"$_sp_tmp/stray"
_sp_commits="$(wc -l <"$_sp_tmp/all" | tr -d '[:space:]')"

# --- test-only --------------------------------------------------------------------
# --raw -z: one `:oldmode newmode oldsha newsha STATUS` record, then the path,
# NUL-terminated, so no path is quoted or split. --no-renames: a move reads as
# its delete and its add, so a test "moved" out of a non-test path still shows
# the non-test half. base vs spec is the spec commit's own change whenever
# spec-first holds; when it does not, the item is already refused.
g diff-tree -r -z --raw --no-renames --no-ext-diff --end-of-options "$_sp_base" "$_sp_spec" \
  >"$_sp_tmp/diff" 2>/dev/null || _sp_stop "the spec commit's change could not be listed"
: >"$_sp_tmp/paths"
_sp_n=0
_sp_meta=""
while IFS= read -r -d '' _sp_rec; do
  if [ -z "$_sp_meta" ]; then
    case "$_sp_rec" in
      :*) _sp_meta="$_sp_rec"; continue ;;
      *) _sp_stop "the spec commit's change did not parse" ;;
    esac
  fi
  _sp_path="$_sp_rec"
  # shellcheck disable=SC2086  # the meta record is five space-separated fields
  set -- $_sp_meta
  _sp_newmode="$2"
  _sp_status="$5"
  _sp_meta=""
  _sp_n=$((_sp_n + 1))
  jq -nc --arg p "$_sp_path" '$p' >>"$_sp_tmp/paths" || _sp_stop "a spec path could not be recorded"
  case "$_sp_status" in
    A|M) ;;
    *) _sp_violate test-only "'$_sp_path' is status $_sp_status in the spec commit — only an added or modified test file is accepted"; continue ;;
  esac
  case "$_sp_newmode" in
    100644|100755) ;;
    *) _sp_violate test-only "'$_sp_path' is mode $_sp_newmode in the spec commit — only a regular file is accepted"; continue ;;
  esac
  _sp_under_root "$_sp_path" \
    || _sp_violate test-only "'$_sp_path' is not under a test root"
done <"$_sp_tmp/diff"
[ -z "$_sp_meta" ] || _sp_stop "the spec commit's change ended mid-record"
[ "$_sp_n" -gt 0 ] || _sp_violate test-only "the spec commit changes no path — it records no expectation"

# --- the finding --------------------------------------------------------------------
_sp_viol_json="$(jq -sc '.' "$_sp_tmp/violations")" || _sp_stop "the violations could not be rendered"
_sp_paths_json="$(jq -sc '.' "$_sp_tmp/paths")" \
  || _sp_stop "the spec paths could not be rendered"
_sp_roots_json="$(jq -Rsc 'split("\n") | map(select(length > 0))' "$_sp_tmp/roots")" \
  || _sp_stop "the test roots could not be rendered"
_sp_viol_n="$(printf '%s' "$_sp_viol_json" | jq 'length')" || _sp_stop "the violations could not be counted"

jq -n --arg base "$_sp_base" --arg spec "$_sp_spec" --arg head "$_sp_head" \
      --argjson commits "${_sp_commits:-0}" \
      --argjson spec_paths "$_sp_paths_json" \
      --argjson test_roots "$_sp_roots_json" \
      --arg test_roots_source "$_sp_roots_source" \
      --argjson violations "$_sp_viol_json" \
  '{base:$base, spec:$spec, head:$head, commits:$commits,
    test_roots:$test_roots, test_roots_source:$test_roots_source,
    spec_paths:$spec_paths,
    accepted: ($violations | length == 0), violations:$violations}' \
  || _sp_stop "the finding could not be rendered"

if [ "$_sp_viol_n" -eq 0 ]; then
  _sp_announce "spec commit ${_sp_spec:0:12} is first after the base, changes only test paths ($_sp_n), and all $_sp_commits commit(s) descend from it"
  exit 0
fi

_sp_announce "NOT THE SPEC-PASS SHAPE: $_sp_viol_n violation(s):"
while IFS= read -r _sp_line; do
  [ -n "$_sp_line" ] || continue
  _sp_announce "  - $(_sp_san "$_sp_line")"
done < <(printf '%s' "$_sp_viol_json" | jq -r '.[] | "\(.rule): \(.detail)"')
_sp_announce "the item STOPS here (SKILL.md § 2c / § 2f)"
exit 3

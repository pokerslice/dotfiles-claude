#!/usr/bin/env bash
#
# falsify.sh — prove a test FAILS on the base, without hand-mutating source.
#
# The falsification-as-evidence rule (REQ-543; the drain handoff
# home/skills/drain/references/handoff.md § the completion-report block) says a
# test or gate is not evidence
# until it has been shown to FAIL. The fragile way to produce that evidence was
# to sed/perl-mutate the implementation so the test "breaks" — and a wrong regex
# mangles the file into a DIFFERENT failure (a syntax error, a mangled string),
# which reads as a green falsification while proving nothing about the test's
# dependence on the behaviour under change. That happened repeatedly in the
# AB#592–598 drain.
#
# This is the mechanism that replaces the ad-hoc mutation: it swaps the named
# IMPLEMENTATION file(s) back to their BASE content (git show base:path), leaves
# the TEST at its branch version, runs the exact test command, and asserts it
# exits NON-ZERO. The working tree is restored byte-for-byte afterwards, on every
# exit path, from a snapshot taken before the swap — so a crashed run never leaves
# a half-reverted tree. Nothing is regex-edited; the "mutation" is exactly
# "pretend the implementation was never written", which is what "the test depends
# on this change" actually means.
#
# ---------------------------------------------------------------------------
# I/O
# ---------------------------------------------------------------------------
#   falsify.sh --worktree DIR --base REF --impl PATH [--impl PATH]...
#              --test 'COMMAND' [--quiet]
#
#   --impl PATH   repo-relative path (from the worktree root) of an
#                 implementation file to revert to base. Repeatable. The test
#                 file(s) are deliberately NOT reverted.
#   --test CMD    the exact test command, run with the working directory set to
#                 the worktree (the item's validated verify_command, or a scoped
#                 subset of it).
#
# stdout: the finding, as JSON. stderr: the operator-facing summary.
#
# Exit codes:
#   0   the test FAILED on base — falsification succeeded, the evidence exists
#   3   the test PASSED on base — NOT falsified: the test does not actually
#       depend on the reverted implementation, so its green run is not evidence
#   64  usage error
#   65  cannot run (fail closed): not a worktree, base does not resolve, an
#       --impl path is absent on the branch, the snapshot/restore failed, or the
#       test command could not execute cleanly (exit >= 126 — 126/127 runner not on
#       PATH, or 128+N killed by a signal), which is a missing tool or a crash, not
#       evidence the test failed (AB#621, AB#627); or an --impl is falsify.sh itself

if [ -z "${BASH_VERSION:-}" ]; then
  echo "falsify.sh requires bash (run with bash or from a bash shell)" >&2
  exit 64  # EX_USAGE
fi

set -euo pipefail
# Every jq here runs without the user's ~/.jq (AB#1054): see home/hooks/jq-neutral.sh.
# shellcheck source=/dev/null
[ ! -f "$(dirname -- "${BASH_SOURCE[0]}")/../../home/hooks/jq-neutral.sh" ] \
  || . "$(dirname -- "${BASH_SOURCE[0]}")/../../home/hooks/jq-neutral.sh"

_fal_quiet=0
_fal_announce() {
  [ "$_fal_quiet" -eq 1 ] && return 0
  echo "  drain[falsify]: $*" >&2
  return 0
}
_fal_usage() {
  echo "usage: falsify.sh --worktree DIR --base REF --impl PATH [--impl PATH]... --test 'COMMAND' [--quiet]" >&2
  exit 64
}
_fal_stop() {
  echo "  drain[falsify]: CANNOT FALSIFY — $1" >&2
  echo "  drain[falsify]: this is NOT 'the test failed on base' — no evidence was produced" >&2
  exit 65
}

_fal_ws=""
_fal_base=""
_fal_test=""
_fal_impls=()

while [ "$#" -gt 0 ]; do
  case "$1" in
    --worktree) [ "$#" -ge 2 ] || _fal_usage; _fal_ws="$2"; shift 2 ;;
    --base) [ "$#" -ge 2 ] || _fal_usage; _fal_base="$2"; shift 2 ;;
    --impl) [ "$#" -ge 2 ] || _fal_usage; _fal_impls+=("$2"); shift 2 ;;
    --test) [ "$#" -ge 2 ] || _fal_usage; _fal_test="$2"; shift 2 ;;
    --quiet) _fal_quiet=1; shift ;;
    -h|--help) _fal_usage ;;
    *) echo "falsify.sh: unknown argument '$1'" >&2; _fal_usage ;;
  esac
done

[ -n "$_fal_ws" ] || _fal_usage
[ -n "$_fal_base" ] || _fal_usage
[ -n "$_fal_test" ] || _fal_usage
[ "${#_fal_impls[@]}" -gt 0 ] || { echo "falsify.sh: at least one --impl is required" >&2; _fal_usage; }

{ type -P jq >/dev/null 2>&1 && jq -n true >/dev/null 2>&1; } || _fal_stop "jq is required"

# The worktree toplevel must BE the given directory: a path one level inside the
# main checkout is a valid repository and would revert the wrong tree's files.
_fal_top="$(git -C "$_fal_ws" rev-parse --show-toplevel 2>/dev/null)" \
  || _fal_stop "'$_fal_ws' is not a git worktree"
_fal_ws_abs="$(cd "$_fal_ws" 2>/dev/null && pwd -P)" || _fal_stop "'$_fal_ws' cannot be resolved"
_fal_top_abs="$(cd "$_fal_top" 2>/dev/null && pwd -P)" || _fal_stop "'$_fal_top' cannot be resolved"
[ "$_fal_ws_abs" = "$_fal_top_abs" ] \
  || _fal_stop "'$_fal_ws' is not the toplevel of its worktree (that is $_fal_top)"

git -C "$_fal_ws" rev-parse --verify --quiet "${_fal_base}^{commit}" >/dev/null \
  || _fal_stop "base '${_fal_base}' does not resolve to a commit"

# Reject traversal / absolute impl paths outright rather than reasoning about
# where they would land; each must name a file that exists in the worktree now
# (it is the implementation being tested). A string check is NOT enough: this
# script WRITES to the impl path (revert) and deletes it (new-file case), so a
# symlink — final component OR any intermediate directory — could make it write
# through to / delete a file OUTSIDE the worktree. Board/branch content is
# untrusted, so resolve the physical path and require containment, and refuse a
# symlinked final component outright.
_fal_ws_real="$(cd "$_fal_ws" && pwd -P)" || _fal_stop "cannot resolve the worktree root"

# falsify.sh must never revert its OWN running file: bash reads this script from disk
# as it executes, so overwriting it mid-run corrupts the interpreter (a stray
# "command not found" from a half-read line), proving nothing about the test. Resolve
# our own physical path once so the loop can refuse an --impl that points back at it
# (AB#627). To falsify falsify.sh itself, run against a copy.
_fal_self_real=""
# Unlike the fail-closed guards above, this one degrades OPEN when BASH_SOURCE[0]
# cannot be resolved (an unusual invocation, e.g. process substitution): the
# self-check simply skips. That is acceptable because the containment guard above
# still bounds any revert strictly inside the worktree and the EXIT trap restores
# it — the worst case is a contained, self-inflicted, restored revert (AB#627 review).
if [ -n "${BASH_SOURCE[0]:-}" ]; then
  _fal_self_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" 2>/dev/null && pwd -P)" || _fal_self_dir=""
  [ -n "$_fal_self_dir" ] && _fal_self_real="$_fal_self_dir/$(basename "${BASH_SOURCE[0]}")"
fi

for _rel in "${_fal_impls[@]}"; do
  case "$_rel" in
    /*) _fal_stop "--impl '$_rel' is absolute; give a path relative to the worktree root" ;;
    *..*) _fal_stop "--impl '$_rel' contains '..'" ;;
  esac
  [ -f "$_fal_ws/$_rel" ] || _fal_stop "--impl '$_rel' does not exist in the worktree"
  [ ! -L "$_fal_ws/$_rel" ] || _fal_stop "--impl '$_rel' is a symlink; refusing to write through it"
  _fal_pdir="$(cd "$_fal_ws/$(dirname "$_rel")" 2>/dev/null && pwd -P)" \
    || _fal_stop "--impl '$_rel' cannot be resolved inside the worktree"
  case "$_fal_pdir/" in
    "$_fal_ws_real"/*|"$_fal_ws_real"/) ;;
    *) _fal_stop "--impl '$_rel' resolves outside the worktree (symlinked directory?)" ;;
  esac
  if [ -n "$_fal_self_real" ] && [ "$_fal_pdir/$(basename "$_rel")" = "$_fal_self_real" ]; then
    _fal_stop "--impl '$_rel' is falsify.sh's own running file — reverting it mid-run corrupts this script; falsify falsify.sh against a copy instead"
  fi
done

_fal_snap="$(mktemp -d "${TMPDIR:-/tmp}/falsify-snap.XXXXXX")" || _fal_stop "could not create a snapshot directory"

# Restore runs on EVERY exit: the tree must come back exactly as it was, whether
# the test failed, passed, or the script itself died between swap and restore.
# shellcheck disable=SC2317,SC2329  # invoked indirectly by the EXIT trap below
# (SC2317 on older shellcheck, SC2329 on newer — both flag the trap-only body)
_fal_restore() {
  local i rel
  i=0
  for rel in "${_fal_impls[@]}"; do
    if [ -f "$_fal_snap/orig.$i" ]; then
      # -p preserves mode/times: the new-file case rm's then re-creates the
      # file, so a plain cp would restore it subject to umask (mode drift). A
      # restore FAILURE must be loud — a silently mutated tree is the worst
      # outcome this script can produce.
      cp -p "$_fal_snap/orig.$i" "$_fal_ws/$rel" 2>/dev/null \
        || echo "  drain[falsify]: WARNING: could not restore '$rel' — the worktree may be left MUTATED; restore it by hand from git" >&2
    fi
    i=$((i + 1))
  done
  rm -rf "$_fal_snap"
}
trap '_fal_restore' EXIT

# Snapshot the current bytes, then swap each impl to its base content — or delete
# it when it did not exist at base (a NEW file's falsification is its absence).
_fal_i=0
for _rel in "${_fal_impls[@]}"; do
  cp -p "$_fal_ws/$_rel" "$_fal_snap/orig.$_fal_i" \
    || _fal_stop "could not snapshot '$_rel' before reverting it"
  if git -C "$_fal_ws" cat-file -e "${_fal_base}:${_rel}" 2>/dev/null; then
    git -C "$_fal_ws" show "${_fal_base}:${_rel}" >"$_fal_ws/$_rel" \
      || _fal_stop "could not read '$_rel' at base '${_fal_base}'"
    _fal_announce "reverted '$_rel' to its content at ${_fal_base}"
  else
    rm -f "$_fal_ws/$_rel"
    _fal_announce "'$_rel' did not exist at ${_fal_base} — removed it for the falsification"
  fi
  _fal_i=$((_fal_i + 1))
done

# Run the test with cwd = worktree. It is the drain's own (validated)
# verify_command, so it is executed as given. `set +e` around it: a non-zero
# exit is the SUCCESS case here, not a script error.
_fal_announce "running the test against the reverted tree: $_fal_test"
set +e
( cd "$_fal_ws" && bash -c "$_fal_test" ) >"$_fal_snap/test.out" 2>&1
_fal_rc=$?
set -e

_fal_out_tail="$(tail -n 20 "$_fal_snap/test.out" 2>/dev/null || true)"

# A test command that could not EXECUTE CLEANLY produced no evidence. 127 (command
# not found) and 126 (found, not executable) are what a clean clone reports when the
# runner — bats, jq — is not on PATH (AB#621); 128+N means the test was KILLED by a
# signal (137 SIGKILL/OOM, 139 SIGSEGV, 143 SIGTERM) — a crash, not a clean failure
# (AB#627). Test frameworks report real failures as 1; any exit >= 126 is shell or
# signal territory, so treat it as "cannot run" (exit 65), never "falsified" —
# refusing to call an ambiguous exit evidence is the safe direction.
if [ "$_fal_rc" -ge 126 ]; then
  _fal_announce "last lines of its output on base:"
  while IFS= read -r _l; do [ -n "$_l" ] && _fal_announce "  | $_l"; done <<<"$_fal_out_tail"
  if [ "$_fal_rc" -ge 129 ]; then
    _fal_stop "the test was killed by a signal (exit ${_fal_rc} = 128 + $(( _fal_rc - 128 ))) — a crash is not evidence the test failed on base"
  elif [ "$_fal_rc" -eq 128 ]; then
    _fal_stop "the test exited 128 (invalid exit status / fatal) — not a clean test failure, so not evidence"
  else
    _fal_stop "the test command exited ${_fal_rc} (command not found / not executable) — its runner is missing, so its non-zero exit is not evidence the test failed"
  fi
fi

_fal_impls_json="$(printf '%s\n' "${_fal_impls[@]}" | jq -Rsc 'split("\n") | map(select(length > 0))')"

if [ "$_fal_rc" -ne 0 ]; then
  jq -n --arg base "$_fal_base" --arg test "$_fal_test" \
        --argjson impls "$_fal_impls_json" --argjson rc "$_fal_rc" \
    '{falsified:true, base:$base, test:$test, reverted:$impls, exit_on_base:$rc}'
  _fal_announce "FALSIFIED: the test exits ${_fal_rc} on base — the green run is now evidence"
  exit 0
fi

jq -n --arg base "$_fal_base" --arg test "$_fal_test" \
      --argjson impls "$_fal_impls_json" \
  '{falsified:false, base:$base, test:$test, reverted:$impls, exit_on_base:0}'
_fal_announce "NOT FALSIFIED: the test PASSES on base — it does not depend on the reverted implementation"
_fal_announce "last lines of its output on base:"
while IFS= read -r _l; do [ -n "$_l" ] && _fal_announce "  | $_l"; done <<<"$_fal_out_tail"
exit 3

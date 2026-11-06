#!/usr/bin/env bash
# record-verification.sh — harvest @verifies annotations from test results and
# update each requirement's delivery record through the configured board platform.
#
# Platform-neutral core. Board platform logic lives in scripts/boards/*.sh adapters.
# Usage: ./record-verification.sh [options]
#   --version <version>       Release version (e.g., v1.2.3)
#   --test-results <file>     TAP file with test results (default: run bats tests/requirements/)
#   --platform <name>         Board platform adapter (default: $BOARD_PLATFORM or azuredevops)
#   --method <method>         Verification method (default: "Automated Test")
#   --pipeline-url <url>      Pipeline URL for evidence
#   --pipeline-id <id>        Pipeline build/run ID for evidence
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_ROOT" || exit 1

# Load per-project board configuration (fail closed if missing). Every load
# failure — missing file, missing variable, or a board.env refused as invalid
# data — exits 65 (EX_DATAERR), the same as scripts/boards/port.sh.
# shellcheck source=/dev/null
if ! source "${REPO_ROOT}/scripts/boards/load-config.sh"; then
  # load-config.sh already printed the reason
  exit 65
fi

# Load process profile (WIT types, fields, states)
# shellcheck source=/dev/null
if ! source "${REPO_ROOT}/scripts/boards/load-process.sh"; then
  echo "ERROR: Failed to load board process profile" >&2
  exit 1
fi

# Defaults
VERSION="${VERIFICATION_VERSION:-}"
TEST_RESULTS="${TEST_RESULTS_FILE:-}"
BOARD_PLATFORM="${BOARD_PLATFORM:-azuredevops}"
VERIFICATION_METHOD="${VERIFICATION_METHOD:-Automated Test}"
PIPELINE_URL="${PIPELINE_URL:-}"
PIPELINE_ID="${PIPELINE_ID:-}"

# Parse arguments
while [ $# -gt 0 ]; do
  case "$1" in
    --version)
      VERSION="$2"
      shift 2
      ;;
    --test-results)
      TEST_RESULTS="$2"
      shift 2
      ;;
    --platform)
      BOARD_PLATFORM="$2"
      shift 2
      ;;
    --method)
      VERIFICATION_METHOD="$2"
      shift 2
      ;;
    --pipeline-url)
      PIPELINE_URL="$2"
      shift 2
      ;;
    --pipeline-id)
      PIPELINE_ID="$2"
      shift 2
      ;;
    *)
      echo "Unknown option: $1" >&2
      exit 1
      ;;
  esac
done

# _rv_adapters — the shipped board adapters: regular files (not symlinks)
# directly in scripts/boards/ whose `# @port-adapter: <name>` marker names the
# file. Mirrors _board_port_adapters in scripts/boards/port.sh.
_rv_adapters() {
  local f n
  for f in scripts/boards/*.sh; do
    [ -f "$f" ] && [ ! -L "$f" ] || continue
    n="$(basename "$f" .sh)"
    case "$n" in
      [!abcdefghijklmnopqrstuvwxyz0123456789]*|*[!abcdefghijklmnopqrstuvwxyz0123456789_-]*) continue ;;
    esac
    if grep -qE "^# @port-adapter:[[:space:]]*${n}[[:space:]]*$" "$f"; then
      printf '%s ' "$n"
    fi
  done
  return 0
}

# _rv_check_platform — BOARD_PLATFORM (from board.env, the environment or
# --platform) is interpolated into a path that is SOURCED, so it must be a
# platform name AND one of the shipped adapters. Checked as soon as the value
# is final, and again at the sink. Exit 65 on either failure.
_rv_check_platform() {
  local p known=0
  case "$BOARD_PLATFORM" in
    [!abcdefghijklmnopqrstuvwxyz0123456789]*|*[!abcdefghijklmnopqrstuvwxyz0123456789_-]*)
      echo "ERROR: BOARD_PLATFORM is not a valid platform name" >&2
      printf "       received: %q\n" "$BOARD_PLATFORM" >&2
      echo "Available platforms: $(_rv_adapters)" >&2
      exit 65 ;;
  esac
  for p in $(_rv_adapters); do
    if [ "$p" = "$BOARD_PLATFORM" ]; then known=1; fi
  done
  if [ "$known" -ne 1 ]; then
    echo "Error: Board platform adapter not found: scripts/boards/${BOARD_PLATFORM}.sh" >&2
    echo "Available platforms: $(_rv_adapters)" >&2
    exit 65
  fi
  return 0
}
BOARD_PLATFORM="${BOARD_PLATFORM:-azuredevops}"
_rv_check_platform

# Verify required parameters
if [ -z "$VERSION" ]; then
  echo "Error: --version is required (or set VERIFICATION_VERSION)" >&2
  exit 1
fi

# Harvest @verifies annotations and build requirement→result map
# Use temp files instead of associative arrays (Bash 3.2 compatible).
# They all live in ONE private work directory: mktemp -d creates it 0700 and
# exclusively, so the fixed names inside it (including the rewrite file
# req_results_file.tmp below) cannot be pre-created or symlinked by anyone
# else, even when TMPDIR is unset and the directory sits in shared /tmp.
rv_work_dir="$(mktemp -d "${TMPDIR:-/tmp}/record-verification.XXXXXX")"
trap 'rm -rf "$rv_work_dir"' EXIT
req_results_file="$rv_work_dir/req-results"
skipped_reqs_file="$rv_work_dir/skipped-reqs"
skipped_lines_file="$rv_work_dir/skipped-lines"
result_numbers_file="$rv_work_dir/result-numbers"
result_lines_file="$rv_work_dir/result-lines"
: >"$req_results_file"; : >"$skipped_reqs_file"; : >"$skipped_lines_file"
: >"$result_numbers_file"; : >"$result_lines_file"

# If test results file is provided, parse it; otherwise run the tests
if [ -n "$TEST_RESULTS" ] && [ -f "$TEST_RESULTS" ]; then
  tap_output="$(cat "$TEST_RESULTS")"
else
  # Run bats and capture TAP output
  if ! command -v bats >/dev/null 2>&1; then
    echo "Error: bats not found. Install bats-core or provide --test-results" >&2
    exit 1
  fi
  tap_output="$(bats tests/requirements/ 2>&1)" || true  # capture even on failure
fi

# --- AB#538: TAP plan integrity (evidence-forgery guard) --------------------
#
# Everything below only ever looked at lines that happened to match
# "ok/not ok N REQ-NNN: ..." -- it never checked those lines against the TAP
# plan ("1..N") bats declares at the top of the stream. bats itself notices
# a mismatch (the "executed N tests, expected M" warning) but nothing
# downstream ever read it, so a committed test could mint an extra, unearned
# "ok 42 REQ-994: forged" line and this script would happily record
# Released/Pass for a requirement with no real test behind it -- the plan
# was right there in the stream, it just was never enforced.
#
# This block makes the plan authoritative, BEFORE any harvesting or board
# writes happen: every "ok"/"not ok N ..." result line in the stream -- not
# just REQ-tagged ones, since a forged line need not carry a REQ- prefix to
# inflate the count -- is checked against the declared "1..N", and the
# harvest is refused outright if:
#   - no plan line is found at all (nothing to check the count against, so
#     an unplanned stream can't be trusted to be complete -- fail closed)
#   - the number of result lines != N
#   - any test number repeats (a legitimate TAP run never reissues one)
#   - any test number falls outside 1..N
#
# Result lines are captured as number/line pairs so a duplicate or
# out-of-range failure can name the offending line, not just its number.
# Control characters -- CR included, since a terminal treats a bare CR as
# "return to column 0" and a crafted description can abuse that to visually
# overwrite/hide real output -- are stripped before anything is echoed.
plan_n=""
while IFS= read -r line; do
  clean_line="$(printf '%s' "$line" | tr -d '\000-\010\013-\037')"
  if [ -z "$plan_n" ] && [[ "$clean_line" =~ ^1\.\.([0-9]+)[[:space:]]*(#.*)?$ ]]; then
    plan_n="${BASH_REMATCH[1]}"
    continue
  fi
  if [[ "$clean_line" =~ ^(ok|not\ ok)\ ([0-9]+)([[:space:]]|$) ]]; then
    num="${BASH_REMATCH[2]}"
    echo "$num" >>"$result_numbers_file"
    printf '%s\t%s\n' "$num" "$clean_line" >>"$result_lines_file"
  fi
done <<<"$tap_output"

if [ -z "$plan_n" ]; then
  echo "Error: TAP output has no test plan ('1..N'); refusing to harvest results that can't be checked for completeness (evidence-forgery guard, AB#538)" >&2
  exit 1
fi

result_count="$(wc -l <"$result_numbers_file" | tr -d '[:space:]')"
if [ "$result_count" -ne "$plan_n" ]; then
  echo "Error: TAP plan declared 1..${plan_n} but ${result_count} result line(s) were found in the stream -- refusing to harvest a run whose executed count doesn't match its declared plan (evidence-forgery guard, AB#538)" >&2
  exit 1
fi

dup_numbers="$(sort -n "$result_numbers_file" | uniq -d)"
if [ -n "$dup_numbers" ]; then
  echo "Error: TAP output repeats test number(s), which a legitimate TAP run never does (evidence-forgery guard, AB#538):" >&2
  while IFS= read -r dup; do
    [ -n "$dup" ] || continue
    awk -F'\t' -v n="$dup" '$1 == n {print "  #" $1 ": " $2}' "$result_lines_file" >&2
  done <<<"$dup_numbers"
  exit 1
fi

if awk -F'\t' -v n="$plan_n" '$1 < 1 || $1 > n {found=1} END {exit !found}' "$result_lines_file"; then
  echo "Error: TAP output has test number(s) outside the declared plan 1..${plan_n} (evidence-forgery guard, AB#538):" >&2
  awk -F'\t' -v n="$plan_n" '$1 < 1 || $1 > n {print "  #" $1 ": " $2}' "$result_lines_file" >&2
  exit 1
fi

# Parse TAP output to map test results
# TAP format: "ok 1 REQ-XXX: ..." or "not ok 1 REQ-XXX: ..." with an optional
# trailing TAP directive "# skip <reason>" (or "# SKIP:", "# skipped",
# "# skip_ci", etc). Per the TAP spec, a *genuine* skip is ALWAYS emitted on
# an "ok" line -- bats never emits "not ok ... # skip". A "not ok" line that
# happens to carry a skip-shaped comment is therefore not a real skip: it is
# either a forged directive or a test description that merely mentions the
# word, and in both cases the actual result -- a reported failure -- is the
# only safe reading. The directive is honored ONLY on "ok" lines; on "not ok"
# it is ignored and the line is scored as an ordinary failure below.
#
# TAP's other "not real evidence" directive is "# TODO ..." (an ok-line that
# is expected-to-fail-but-didn't, or a not-yet-implemented case some
# producers mark this way instead of skip). Explicit decision: TODO is
# treated exactly like SKIP here, on "ok" lines only. It has the identical
# evidence-laundering shape -- an "ok" line that isn't actually confirming
# the requirement -- so giving it different (i.e. Pass) treatment would just
# reopen the same hole this fix closes under a different directive name.
#
# A skip/TODO is NOT verification evidence: it means the test never ran the
# checks it names, so it must never roll a requirement to Pass. Per
# requirement:
#   - a skip/TODO line alone contributes neither Pass nor Fail
#   - if every line seen for a requirement is a skip/TODO (or the requirement
#     is absent entirely), it defaults to Fail (see the skipped-fallback below)
#   - if a requirement also has a real "ok" line, that Pass stands, but the
#     skip/TODO is still surfaced (see the WARNING block after the loop) so a
#     waived/skipped test can never launder into a silent, unqualified Pass
# Extract all REQ-NNN identifiers from test names and their pass/fail status
while IFS= read -r line; do
  if [[ "$line" =~ ^(ok|not\ ok)\ [0-9]+\ (REQ-[0-9]+):(.*)$ ]]; then
    result="${BASH_REMATCH[1]}"
    req_id="${BASH_REMATCH[2]}"
    rest="${BASH_REMATCH[3]}"

    if [ "$result" = "ok" ] && [[ "$rest" =~ \#[[:space:]]*([Ss][Kk][Ii][Pp]|[Tt][Oo][Dd][Oo])[^[:space:]]*([[:space:]]|$) ]]; then
      # SKIP or TODO directive on an "ok" line: record for visibility, but do
      # not touch Pass/Fail here. (A "not ok ... # skip"/"# TODO" falls
      # through to the ordinary failure branch below -- see the comment
      # block above.)
      clean_line="$(printf '%s' "$line" | tr -d '\000-\010\013-\037')"
      echo "$req_id" >>"$skipped_reqs_file"
      echo "${req_id}: ${clean_line}" >>"$skipped_lines_file"
      continue
    fi

    # Track per-requirement: if any test fails, the requirement fails
    if [ "$result" = "ok" ]; then
      # Mark as Pass only if not already marked as Fail
      if ! grep -q "^${req_id}:Fail$" "$req_results_file" 2>/dev/null; then
        # Remove any existing Pass entry and add new one
        grep -v "^${req_id}:" "$req_results_file" >"${req_results_file}.tmp" 2>/dev/null || true
        mv "${req_results_file}.tmp" "$req_results_file"
        echo "${req_id}:Pass" >>"$req_results_file"
      fi
    else
      # Any failure marks the requirement as Fail
      grep -v "^${req_id}:" "$req_results_file" >"${req_results_file}.tmp" 2>/dev/null || true
      mv "${req_results_file}.tmp" "$req_results_file"
      echo "${req_id}:Fail" >>"$req_results_file"
    fi
  fi
done <<<"$tap_output"

# A requirement whose only TAP lines were skips/TODOs has no verification
# evidence at all -- default it to Fail here, the same way an entirely-absent
# requirement defaults to Fail below. (This runs before the @verifies
# fallback below, but the ordering isn't load-bearing: both loops only ever
# insert a Fail entry when the requirement is still absent, so running them
# in either order reaches the same result.)
if [ -s "$skipped_reqs_file" ]; then
  while IFS= read -r req_id; do
    [ -n "$req_id" ] || continue
    if ! grep -q "^${req_id}:" "$req_results_file" 2>/dev/null; then
      echo "${req_id}:Fail" >>"$req_results_file"
    fi
  done < <(sort -u "$skipped_reqs_file")
fi

# Surface every skip/TODO -- even ones alongside a real Pass -- so a waived
# test can't disappear into a clean-looking release. Never silent.
skipped_count=0
if [ -s "$skipped_lines_file" ]; then
  skipped_count="$(sort -u "$skipped_lines_file" | wc -l | tr -d '[:space:]')"
  {
    echo ""
    echo "WARNING: ${skipped_count} skipped/TODO test(s) found in TAP output. A TAP SKIP or TODO directive is not verification evidence and never counts toward a Pass:"
    while IFS= read -r skipped_line; do
      echo "  ${skipped_line}"
    done < <(sort -u "$skipped_lines_file")
    echo ""
  } >&2
fi

# AB#538: turn the warning above into a real control instead of log noise a
# caller can throw away. It was stderr-only and nothing downstream ever
# gated on it, so a CI step that discards/collapses stderr (or a human
# skimming stdout) never saw it -- the exact "only protest...discarded"
# gap this fix closes. A GitHub-Actions-style `::warning::` workflow
# command is recognized by the runner and rendered in the job's
# Annotations panel regardless of how the rest of the log is handled, so it
# survives being thrown away the way plain text didn't. It is emitted on
# stdout (the channel workflow-command scanning documents) and names the
# affected requirement(s), not just a bare count, so it can't be waved off.
# (Threading the count into the board's RD evidence fields was considered
# too: rejected here because it would mean changing record_verification()'s
# signature in every board adapter -- out of scope for this file-scoped fix.)
if [ "$skipped_count" -gt 0 ]; then
  skipped_req_list="$(sort -u "$skipped_reqs_file" | tr '\n' ',' | sed 's/,$//')"
  echo "::warning::record-verification.sh: ${skipped_count} skipped/TODO test(s) in TAP output are not verification evidence (requirement(s): ${skipped_req_list})"
fi

# Also harvest @verifies annotations directly from test files to catch requirements
# that have tests defined but weren't in the TAP output (e.g., skipped tests)
while IFS= read -r test_file; do
  if grep -qE '^# @verifies REQ-[0-9]+' "$test_file" 2>/dev/null; then
    req_id="$(grep -oE 'REQ-[0-9]+' "$test_file" | head -n1)"
    # Only add if not already in results (don't override actual test results)
    if ! grep -q "^${req_id}:" "$req_results_file" 2>/dev/null; then
      # No test result found, mark as Fail (test exists but didn't run/pass)
      echo "${req_id}:Fail" >>"$req_results_file"
    fi
  fi
done < <(find tests/requirements -name '*.bats' 2>/dev/null || true)

if [ ! -s "$req_results_file" ]; then
  echo "No requirements found with @verifies annotations or test results" >&2
  exit 0
fi

# Load the board platform adapter (re-checked at the sink)
_rv_check_platform
adapter_path="scripts/boards/${BOARD_PLATFORM}.sh"

# shellcheck source=/dev/null
source "$adapter_path"

# Verify the adapter provides the required function
if ! declare -F record_verification >/dev/null; then
  echo "Error: Adapter $adapter_path does not provide record_verification function" >&2
  exit 1
fi

# Record verification for each requirement
verification_date="$(date -u +%Y-%m-%d)"
req_count=0
while IFS=: read -r req_id result; do
  echo "Recording $req_id: $result (version: $VERSION)"

  # Call the adapter's record_verification function
  record_verification \
    "$req_id" \
    "$result" \
    "$VERSION" \
    "$VERIFICATION_METHOD" \
    "$verification_date" \
    "$PIPELINE_URL" \
    "$PIPELINE_ID"

  req_count=$((req_count + 1))
done <"$req_results_file"

if [ "$skipped_count" -gt 0 ]; then
  echo "Verification recording complete: ${req_count} requirement(s) processed (${skipped_count} skipped/TODO test(s) ignored as evidence -- see WARNING above)"
else
  echo "Verification recording complete: ${req_count} requirement(s) processed"
fi

# Check if adapter provides get_exit_status (for resilience reporting)
if declare -F get_exit_status >/dev/null; then
  get_exit_status
fi

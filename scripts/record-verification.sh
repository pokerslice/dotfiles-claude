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

# Load per-project board configuration (fail closed if missing)
# shellcheck source=/dev/null
if ! source "${REPO_ROOT}/scripts/boards/load-config.sh"; then
  # load-config.sh already printed error, just propagate failure
  exit 1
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

# Verify required parameters
if [ -z "$VERSION" ]; then
  echo "Error: --version is required (or set VERIFICATION_VERSION)" >&2
  exit 1
fi

# Harvest @verifies annotations and build requirement→result map
# Use temp files instead of associative arrays (Bash 3.2 compatible)
req_ids_file="$(mktemp)"
req_results_file="$(mktemp)"
skipped_reqs_file="$(mktemp)"
skipped_lines_file="$(mktemp)"
trap 'rm -f "$req_ids_file" "$req_results_file" "$skipped_reqs_file" "$skipped_lines_file"' EXIT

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

# Parse TAP output to map test results
# TAP format: "ok 1 REQ-XXX: ..." or "not ok 1 REQ-XXX: ..." with an optional
# trailing TAP directive "# skip <reason>" (bats emits this for `skip` calls,
# always on an "ok" line, but the directive is honored regardless of ok/not-ok
# per the TAP spec).
#
# A skip is NOT verification evidence: it means the test never ran the checks
# it names, so it must never roll a requirement to Pass. Per requirement:
#   - a skip line alone contributes neither Pass nor Fail
#   - if every line seen for a requirement is a skip (or the requirement is
#     absent entirely), it defaults to Fail (see the skipped-fallback below)
#   - if a requirement also has a real "ok" line, that Pass stands, but the
#     skip is still surfaced (see the WARNING block after the loop) so a
#     waived/skipped test can never launder into a silent, unqualified Pass
# Extract all REQ-NNN identifiers from test names and their pass/fail status
while IFS= read -r line; do
  if [[ "$line" =~ ^(ok|not\ ok)\ [0-9]+\ (REQ-[0-9]+):(.*)$ ]]; then
    result="${BASH_REMATCH[1]}"
    req_id="${BASH_REMATCH[2]}"
    rest="${BASH_REMATCH[3]}"

    if [[ "$rest" =~ \#[[:space:]]*[Ss][Kk][Ii][Pp]([[:space:]]|$) ]]; then
      # Skip directive: record for visibility, but do not touch Pass/Fail here.
      echo "$req_id" >>"$skipped_reqs_file"
      echo "${req_id}: ${line}" >>"$skipped_lines_file"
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

# A requirement whose only TAP lines were skips has no verification evidence
# at all -- default it to Fail here, the same way an entirely-absent
# requirement defaults to Fail below. This must run before the @verifies
# fallback so a skip-only requirement can't be mistaken for "never ran".
if [ -s "$skipped_reqs_file" ]; then
  while IFS= read -r req_id; do
    [ -n "$req_id" ] || continue
    if ! grep -q "^${req_id}:" "$req_results_file" 2>/dev/null; then
      echo "${req_id}:Fail" >>"$req_results_file"
    fi
  done < <(sort -u "$skipped_reqs_file")
fi

# Surface every skip -- even ones alongside a real Pass -- so a waived test
# can't disappear into a clean-looking release. Never silent.
skipped_count=0
if [ -s "$skipped_lines_file" ]; then
  skipped_count="$(sort -u "$skipped_lines_file" | wc -l | tr -d '[:space:]')"
  {
    echo ""
    echo "WARNING: ${skipped_count} skipped test(s) found in TAP output. A TAP skip is not verification evidence and never counts toward a Pass:"
    while IFS= read -r skipped_line; do
      echo "  ${skipped_line}"
    done < <(sort -u "$skipped_lines_file")
    echo ""
  } >&2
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

# Load the board platform adapter
adapter_path="scripts/boards/${BOARD_PLATFORM}.sh"
if [ ! -f "$adapter_path" ]; then
  echo "Error: Board platform adapter not found: $adapter_path" >&2
  echo "Available platforms: $(find scripts/boards -name '*.sh' -print0 2>/dev/null | xargs -0 -n1 basename | sed 's/\.sh$//' | tr '\n' ' ')" >&2
  exit 1
fi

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
  echo "Verification recording complete: ${req_count} requirement(s) processed (${skipped_count} skipped test(s) ignored as evidence -- see WARNING above)"
else
  echo "Verification recording complete: ${req_count} requirement(s) processed"
fi

# Check if adapter provides get_exit_status (for resilience reporting)
if declare -F get_exit_status >/dev/null; then
  get_exit_status
fi

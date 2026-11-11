#!/usr/bin/env bats
# @verifies REQ-377
# REQ-377 — "Short-lived AAD tokens with PAT fallback and per-session runner identity"
REPO_ROOT="${BATS_TEST_DIRNAME}/../.."

setup() {
  # Set up minimal config for the adapter (from repo's board.env)
  export AZDO_ORG=kjell0687
  export AZDO_PROJECT=KjellDev
  export AZDO_COMPONENT=dotfiles-claude
  export AZDO_COMPONENT_ID=252
  export BOARD_PLATFORM=azuredevops

  # Hermetic: unset ambient credentials
  unset AZURE_DEVOPS_EXT_PAT
  unset RUNNER_ID
  unset CLAUDE_SESSION_ID

  # Hermetic: point CLAUDE_CONFIG_DIR at a fresh, empty per-test directory so
  # resolve-runner-id.sh's tier-3 (${CLAUDE_CONFIG_DIR:-$HOME/.claude}/runner-id)
  # is provably absent. Without this, an operator's real opt-in runner-id file
  # (AB#595) leaks into the test and the tier-4 hostname-$$ default test below
  # observes the wrong value. Created BEFORE the adapter is sourced.
  export CLAUDE_CONFIG_DIR="${BATS_TEST_TMPDIR}/claude-config"
  mkdir -p "$CLAUDE_CONFIG_DIR"

  # Prevent live AAD token acquisition in tests that don't explicitly stub az
  # (Individual tests that need to test AAD will override this)
  export AZDO_DISABLE_AAD=1

  # Source the adapter to test its functions
  # shellcheck source=/dev/null
  source "${REPO_ROOT}/scripts/boards/azuredevops.sh"
}

# -----------------------------------------------------------------------------
# Story 401 — AAD token with PAT fallback
# -----------------------------------------------------------------------------

@test "REQ-377: AAD token is preferred when az returns a token" {
  cd "$REPO_ROOT" || exit 1

  local stubdir
  stubdir="$(mktemp -d "${TMPDIR:-/tmp}/req-377-stubdir.XXXXXX")"

  # Stub az to return a fake AAD token
  cat >"$stubdir/az" <<'SH'
#!/bin/bash
# Simulate az account get-access-token
if [[ "$*" == *"get-access-token"* ]] && [[ "$*" == *"499b84ac-1321-427f-aa17-267ca6975798"* ]]; then
  echo "fake-aad-bearer-token"
  exit 0
fi
exit 1
SH
  chmod +x "$stubdir/az"

  # Stub curl to verify Bearer auth is used
  cat >"$stubdir/curl" <<'SH'
#!/bin/bash
# Check if Authorization: Bearer is present in args
for arg in "$@"; do
  if [[ "$arg" == "Authorization: Bearer fake-aad-bearer-token" ]]; then
    echo "BEARER_FOUND" >&2
  fi
done
out=""; prev=""
for a in "$@"; do [ "$prev" = "-o" ] && out="$a"; prev="$a"; done
[ -n "$out" ] && echo '{"id": 123}' > "$out"
printf '%s' "200"
SH
  chmod +x "$stubdir/curl"

  # Run with stubbed az + curl, PAT set (should prefer AAD)
  # Unset AZDO_DISABLE_AAD to allow AAD path
  unset AZDO_DISABLE_AAD
  PATH="$stubdir:$PATH" AZURE_DEVOPS_EXT_PAT=dummy run _adapter_get_item 123

  [ "$status" -eq 0 ]
  # Verify bearer token was used
  grep -qE 'BEARER_FOUND' <<<"$output"

  # Cleanup
  rm -rf "$stubdir"
}

@test "REQ-377: PAT fallback when AAD is disabled via AZDO_DISABLE_AAD=1" {
  cd "$REPO_ROOT" || exit 1

  local stubdir
  stubdir="$(mktemp -d "${TMPDIR:-/tmp}/req-377-stubdir.XXXXXX")"

  # Stub az to return a token (but it should be ignored)
  cat >"$stubdir/az" <<'SH'
#!/bin/bash
if [[ "$*" == *"get-access-token"* ]]; then
  echo "should-not-be-used"
  exit 0
fi
exit 1
SH
  chmod +x "$stubdir/az"

  # Stub curl to verify the PAT authenticates via -K - (config on stdin,
  # AB#542) and never appears in argv.
  cat >"$stubdir/curl" <<'SH'
#!/bin/bash
# The PAT must never appear in argv (AB#542) — it is world-readable via
# /proc/<pid>/cmdline on Linux for the life of the process.
for arg in "$@"; do
  if [[ "$arg" == *"dummy"* ]]; then
    echo "PAT_LEAKED_IN_ARGV" >&2
  fi
done
has_k=false; prev=""
for arg in "$@"; do
  [ "$prev" = "-K" ] && [ "$arg" = "-" ] && has_k=true
  prev="$arg"
done
if [ "$has_k" = true ]; then
  cfg="$(cat)"
  [[ "$cfg" == *'user = ":dummy"'* ]] && echo "PAT_FOUND" >&2
fi
out=""; prev=""
for a in "$@"; do [ "$prev" = "-o" ] && out="$a"; prev="$a"; done
[ -n "$out" ] && echo '{"id": 456}' > "$out"
printf '%s' "200"
SH
  chmod +x "$stubdir/curl"

  # Run with AAD disabled
  PATH="$stubdir:$PATH" AZDO_DISABLE_AAD=1 AZURE_DEVOPS_EXT_PAT=dummy \
    run _adapter_get_item 456

  [ "$status" -eq 0 ]
  # Verify PAT was used (via stdin config, not argv)
  grep -qE 'PAT_FOUND' <<<"$output"
  ! grep -qE 'PAT_LEAKED_IN_ARGV' <<<"$output"

  # Cleanup
  rm -rf "$stubdir"
}

@test "REQ-377: PAT fallback when az is unavailable" {
  cd "$REPO_ROOT" || exit 1

  local stubdir
  stubdir="$(mktemp -d "${TMPDIR:-/tmp}/req-377-stubdir.XXXXXX")"

  # No az stub (command not found)

  # Stub curl to verify the PAT authenticates via -K - (config on stdin,
  # AB#542) and never appears in argv.
  cat >"$stubdir/curl" <<'SH'
#!/bin/bash
for arg in "$@"; do
  if [[ "$arg" == *"test-pat"* ]]; then
    echo "PAT_LEAKED_IN_ARGV" >&2
  fi
done
has_k=false; prev=""
for arg in "$@"; do
  [ "$prev" = "-K" ] && [ "$arg" = "-" ] && has_k=true
  prev="$arg"
done
if [ "$has_k" = true ]; then
  cfg="$(cat)"
  [[ "$cfg" == *'user = ":test-pat"'* ]] && echo "PAT_AUTH_USED" >&2
fi
out=""; prev=""
for a in "$@"; do [ "$prev" = "-o" ] && out="$a"; prev="$a"; done
[ -n "$out" ] && echo '{"id": 789}' > "$out"
printf '%s' "200"
SH
  chmod +x "$stubdir/curl"

  # Run with stubbed curl, no az on PATH (but keep system PATH for rm, etc.)
  PATH="$stubdir:/usr/bin:/bin" AZURE_DEVOPS_EXT_PAT=test-pat \
    run _adapter_get_item 789

  [ "$status" -eq 0 ]
  grep -qE 'PAT_AUTH_USED' <<<"$output"
  ! grep -qE 'PAT_LEAKED_IN_ARGV' <<<"$output"

  # Cleanup
  rm -rf "$stubdir"
}

@test "REQ-377: PAT fallback when az returns empty token" {
  cd "$REPO_ROOT" || exit 1

  local stubdir
  stubdir="$(mktemp -d "${TMPDIR:-/tmp}/req-377-stubdir.XXXXXX")"

  # Stub az to exit successfully but return empty output
  cat >"$stubdir/az" <<'SH'
#!/bin/bash
if [[ "$*" == *"get-access-token"* ]]; then
  echo ""
  exit 0
fi
exit 1
SH
  chmod +x "$stubdir/az"

  # Stub curl to verify the PAT authenticates via -K - (config on stdin,
  # AB#542) and never appears in argv.
  cat >"$stubdir/curl" <<'SH'
#!/bin/bash
for arg in "$@"; do
  if [[ "$arg" == *"fallback-pat"* ]]; then
    echo "PAT_LEAKED_IN_ARGV" >&2
  fi
done
has_k=false; prev=""
for arg in "$@"; do
  [ "$prev" = "-K" ] && [ "$arg" = "-" ] && has_k=true
  prev="$arg"
done
if [ "$has_k" = true ]; then
  cfg="$(cat)"
  [[ "$cfg" == *'user = ":fallback-pat"'* ]] && echo "PAT_FALLBACK" >&2
fi
out=""; prev=""
for a in "$@"; do [ "$prev" = "-o" ] && out="$a"; prev="$a"; done
[ -n "$out" ] && echo '{}' > "$out"
printf '%s' "200"
SH
  chmod +x "$stubdir/curl"

  PATH="$stubdir:$PATH" AZURE_DEVOPS_EXT_PAT=fallback-pat \
    run _adapter_get_item 111

  [ "$status" -eq 0 ]
  grep -qE 'PAT_FALLBACK' <<<"$output"
  ! grep -qE 'PAT_LEAKED_IN_ARGV' <<<"$output"

  # Cleanup
  rm -rf "$stubdir"
}

@test "REQ-377: DRY-RUN when no PAT and no AAD token" {
  cd "$REPO_ROOT" || exit 1

  local stubdir
  stubdir="$(mktemp -d "${TMPDIR:-/tmp}/req-377-stubdir.XXXXXX")"

  # Stub az to fail
  cat >"$stubdir/az" <<'SH'
#!/bin/bash
exit 1
SH
  chmod +x "$stubdir/az"

  # curl must NOT be called: a recording stub, so a regression is caught rather than
  # reaching a real board. Pointed at a dummy org/project so even a credential-isolation
  # regression can never PATCH a real work item (the vehicle below is a WRITE).
  cat >"$stubdir/curl" <<SH
#!/bin/bash
echo "LIVE_CALL_DETECTED \$*" >>"$stubdir/curl.log"
exit 1
SH
  chmod +x "$stubdir/curl"
  export AZDO_ORG=dummy-org AZDO_PROJECT=DummyProject

  # Run with no PAT and failed az. The vehicle is a WRITE op: no-credentials DRY-RUN
  # is a no-write mode that gates writes only. A read (get_item) no longer enters it —
  # with no credentials a read is an honest error, never a stub (AB#643).
  # `export PATH` (a plain assignment) so the stubs are really active: a
  # `PATH=... unset X` prefix on a special builtin does not persist.
  unset AZURE_DEVOPS_EXT_PAT
  export PATH="$stubdir:$PATH"
  # The stubs are first on PATH (otherwise this test would not be hermetic).
  [ "$(command -v curl)" = "$stubdir/curl" ]
  [ "$(command -v az)" = "$stubdir/az" ]
  run _adapter_update_item 999 --state Done

  [ "$status" -eq 0 ]
  grep -qE 'DRY-RUN' <<<"$output"
  # Enforced under errexit: the recording stub saw no call at all.
  [ ! -e "$stubdir/curl.log" ]

  # Cleanup
  rm -rf "$stubdir"
}

@test "REQ-377: STORY 401 FIX — AAD token alone (no PAT) goes LIVE, not DRY-RUN" {
  cd "$REPO_ROOT" || exit 1

  local stubdir
  stubdir="$(mktemp -d "${TMPDIR:-/tmp}/req-377-stubdir.XXXXXX")"

  # Stub az to return a fake AAD token
  cat >"$stubdir/az" <<'SH'
#!/bin/bash
if [[ "$*" == *"get-access-token"* ]] && [[ "$*" == *"499b84ac-1321-427f-aa17-267ca6975798"* ]]; then
  echo "live-aad-token-no-pat"
  exit 0
fi
exit 1
SH
  chmod +x "$stubdir/az"

  # Stub curl to verify Bearer auth is used (proving LIVE path)
  cat >"$stubdir/curl" <<'SH'
#!/bin/bash
# Check if Authorization: Bearer is present in args
for arg in "$@"; do
  if [[ "$arg" == "Authorization: Bearer live-aad-token-no-pat" ]]; then
    echo "LIVE_BEARER_AUTH" >&2
  fi
done
out=""; prev=""
for a in "$@"; do [ "$prev" = "-o" ] && out="$a"; prev="$a"; done
[ -n "$out" ] && echo '{"id": 456}' > "$out"
printf '%s' "200"
SH
  chmod +x "$stubdir/curl"

  # Run with NO PAT, AAD enabled (unset AZDO_DISABLE_AAD to allow test to enable AAD)
  unset AZURE_DEVOPS_EXT_PAT AZDO_DISABLE_AAD
  PATH="$stubdir:$PATH" run _adapter_get_item 456

  # Should succeed (LIVE, not DRY-RUN)
  [ "$status" -eq 0 ]
  # Should use Bearer token (proving LIVE network call)
  grep -qE 'LIVE_BEARER_AUTH' <<<"$output"
  # Should NOT print DRY-RUN message
  ! grep -qE 'DRY-RUN' <<<"$output"

  # Cleanup
  rm -rf "$stubdir"
}

@test "REQ-377: claim_item uses AAD token when available" {
  cd "$REPO_ROOT" || exit 1

  local stubdir
  stubdir="$(mktemp -d "${TMPDIR:-/tmp}/req-377-stubdir.XXXXXX")"

  # Stub az to return AAD token
  cat >"$stubdir/az" <<'SH'
#!/bin/bash
if [[ "$*" == *"get-access-token"* ]]; then
  echo "claim-aad-token"
  exit 0
fi
exit 1
SH
  chmod +x "$stubdir/az"

  # Stub curl to return successful claim
  cat >"$stubdir/curl" <<'SH'
#!/bin/bash
# Check for Bearer auth
for arg in "$@"; do
  if [[ "$arg" == "Authorization: Bearer claim-aad-token" ]]; then
    echo "AAD_CLAIM" >&2
  fi
done
out=""; prev=""
for a in "$@"; do [ "$prev" = "-o" ] && out="$a"; prev="$a"; done

# Determine if this is a PATCH
is_patch=false
for a in "$@"; do
  if [ "$a" = "PATCH" ] || [[ "$a" == *"PATCH"* ]]; then
    is_patch=true
  fi
done

if [ -n "$out" ]; then
  if [ "$is_patch" = true ]; then
    echo '{"id": 555, "rev": 2}' > "$out"
    printf '%s' "200"
  else
    echo '{"id": 555, "rev": 1, "fields": {"System.State": "New"}}' > "$out"
    printf '%s' "200"
  fi
fi
SH
  chmod +x "$stubdir/curl"

  # Unset AZDO_DISABLE_AAD to allow AAD path
  unset AZDO_DISABLE_AAD
  PATH="$stubdir:$PATH" AZURE_DEVOPS_EXT_PAT=dummy run _adapter_claim_item 555 "test-runner"

  [ "$status" -eq 0 ]
  grep -qE 'AAD_CLAIM' <<<"$output"
  grep -qE 'claimed' <<<"$output"

  # Cleanup
  rm -rf "$stubdir"
}

# -----------------------------------------------------------------------------
# Story 402 — RUNNER_ID and System.History attribution
# -----------------------------------------------------------------------------

@test "REQ-377: RUNNER_ID defaults to hostname-PID when unset" {
  cd "$REPO_ROOT" || exit 1

  unset RUNNER_ID
  unset CLAUDE_SESSION_ID

  # Source adapter fresh to get default RUNNER_ID
  source "${REPO_ROOT}/scripts/boards/azuredevops.sh"

  # Should match hostname-$$
  expected="$(hostname)-$$"
  [ "$RUNNER_ID" = "$expected" ]
}

@test "REQ-377: RUNNER_ID honors explicit export" {
  cd "$REPO_ROOT" || exit 1

  export RUNNER_ID=alice-laptop
  source "${REPO_ROOT}/scripts/boards/azuredevops.sh"

  [ "$RUNNER_ID" = "alice-laptop" ]
}

@test "REQ-377: RUNNER_ID uses CLAUDE_SESSION_ID when RUNNER_ID unset" {
  cd "$REPO_ROOT" || exit 1

  unset RUNNER_ID
  export CLAUDE_SESSION_ID=claude-session-abc123

  source "${REPO_ROOT}/scripts/boards/azuredevops.sh"

  [ "$RUNNER_ID" = "claude-session-abc123" ]
}

@test "REQ-377: claim_item defaults owner to RUNNER_ID when not passed" {
  cd "$REPO_ROOT" || exit 1

  export RUNNER_ID=bob-ci-runner
  unset AZURE_DEVOPS_EXT_PAT

  run _adapter_claim_item 777

  [ "$status" -eq 0 ]
  grep -qE 'bob-ci-runner' <<<"$output"
}

@test "REQ-377: claim_item includes System.History attribution in PATCH" {
  cd "$REPO_ROOT" || exit 1

  local stubdir
  stubdir="$(mktemp -d "${TMPDIR:-/tmp}/req-377-stubdir.XXXXXX")"

  export RUNNER_ID=history-runner

  # Stub curl to capture PATCH body
  cat >"$stubdir/curl" <<'SH'
#!/bin/bash
# Capture -d argument
prev=""
for arg in "$@"; do
  if [ "$prev" = "-d" ]; then
    # Check if System.History is in the patch
    if [[ "$arg" == *"System.History"* ]] && [[ "$arg" == *"history-runner"* ]]; then
      echo "HISTORY_FOUND" >&2
    fi
  fi
  prev="$arg"
done

out=""; prev=""
for a in "$@"; do [ "$prev" = "-o" ] && out="$a"; prev="$a"; done

is_patch=false
for a in "$@"; do
  if [ "$a" = "PATCH" ] || [[ "$a" == *"PATCH"* ]]; then
    is_patch=true
  fi
done

if [ -n "$out" ]; then
  if [ "$is_patch" = true ]; then
    echo '{"id": 888, "rev": 2}' > "$out"
    printf '%s' "200"
  else
    echo '{"id": 888, "rev": 1, "fields": {"System.State": "New"}}' > "$out"
    printf '%s' "200"
  fi
fi
SH
  chmod +x "$stubdir/curl"

  # Stub az to fail (use PAT path for simplicity)
  cat >"$stubdir/az" <<'SH'
#!/bin/bash
exit 1
SH
  chmod +x "$stubdir/az"

  PATH="$stubdir:$PATH" AZDO_DISABLE_AAD=1 AZURE_DEVOPS_EXT_PAT=dummy \
    run _adapter_claim_item 888

  [ "$status" -eq 0 ]
  grep -qE 'HISTORY_FOUND' <<<"$output"

  # Cleanup
  rm -rf "$stubdir"
}

@test "REQ-377: create_item includes System.History attribution" {
  cd "$REPO_ROOT" || exit 1

  local stubdir
  stubdir="$(mktemp -d "${TMPDIR:-/tmp}/req-377-stubdir.XXXXXX")"

  export RUNNER_ID=create-runner

  # Stub curl to capture POST body
  cat >"$stubdir/curl" <<'SH'
#!/bin/bash
prev=""
for arg in "$@"; do
  if [ "$prev" = "-d" ]; then
    if [[ "$arg" == *"System.History"* ]] && [[ "$arg" == *"create-runner"* ]]; then
      echo "CREATE_HISTORY" >&2
    fi
  fi
  prev="$arg"
done

out=""; prev=""
for a in "$@"; do [ "$prev" = "-o" ] && out="$a"; prev="$a"; done
[ -n "$out" ] && echo '{"id": 111}' > "$out"
printf '%s' "201"
SH
  chmod +x "$stubdir/curl"

  cat >"$stubdir/az" <<'SH'
#!/bin/bash
exit 1
SH
  chmod +x "$stubdir/az"

  PATH="$stubdir:$PATH" AZDO_DISABLE_AAD=1 AZURE_DEVOPS_EXT_PAT=dummy \
    run _adapter_create_item "Story" "Test Story"

  [ "$status" -eq 0 ]
  grep -qE 'CREATE_HISTORY' <<<"$output"

  # Cleanup
  rm -rf "$stubdir"
}

@test "REQ-377: update_item includes System.History attribution" {
  cd "$REPO_ROOT" || exit 1

  local stubdir
  stubdir="$(mktemp -d "${TMPDIR:-/tmp}/req-377-stubdir.XXXXXX")"

  export RUNNER_ID=update-runner

  # Stub curl to capture PATCH body
  cat >"$stubdir/curl" <<'SH'
#!/bin/bash
prev=""
for arg in "$@"; do
  if [ "$prev" = "-d" ]; then
    if [[ "$arg" == *"System.History"* ]] && [[ "$arg" == *"update-runner"* ]]; then
      echo "UPDATE_HISTORY" >&2
    fi
  fi
  prev="$arg"
done

out=""; prev=""
for a in "$@"; do [ "$prev" = "-o" ] && out="$a"; prev="$a"; done
[ -n "$out" ] && echo '{}' > "$out"
printf '%s' "200"
SH
  chmod +x "$stubdir/curl"

  cat >"$stubdir/az" <<'SH'
#!/bin/bash
exit 1
SH
  chmod +x "$stubdir/az"

  PATH="$stubdir:$PATH" AZDO_DISABLE_AAD=1 AZURE_DEVOPS_EXT_PAT=dummy \
    run _adapter_update_item 222 --state Active

  [ "$status" -eq 0 ]
  grep -qE 'UPDATE_HISTORY' <<<"$output"

  # Cleanup
  rm -rf "$stubdir"
}

# -----------------------------------------------------------------------------
# Hazard neutralization — hermetic tests must not make live calls
# -----------------------------------------------------------------------------

@test "REQ-377: HAZARD — test env does not acquire real AAD token when dev az is logged in" {
  cd "$REPO_ROOT" || exit 1

  # This test ensures that even if the dev's az is logged in, hermetic tests
  # are deterministic and do not make live network calls

  local stubdir
  stubdir="$(mktemp -d "${TMPDIR:-/tmp}/req-377-stubdir.XXXXXX")"

  # Stub az to exit non-zero (simulates unavailable/not-logged-in); it records any
  # call, because with AZDO_DISABLE_AAD=1 (setup) az must not even be consulted.
  cat >"$stubdir/az" <<SH
#!/bin/bash
echo "AZ_CALLED \$*" >>"$stubdir/az.log"
exit 1
SH
  chmod +x "$stubdir/az"

  # Stub curl (should not be called in DRY-RUN); records any call.
  cat >"$stubdir/curl" <<SH
#!/bin/bash
echo "LIVE_CALL_DETECTED \$*" >>"$stubdir/curl.log"
echo "LIVE_CALL_DETECTED" >&2
exit 1
SH
  chmod +x "$stubdir/curl"

  # The vehicle below is a WRITE, so point at a dummy org/project: even a
  # credential-isolation regression must never be able to reach the real board.
  export AZDO_ORG=dummy-org AZDO_PROJECT=DummyProject

  # Run with stubbed az failing and no PAT (DRY-RUN)
  # (a WRITE op is the vehicle — reads no longer enter DRY-RUN, AB#643).
  # `export PATH` (a plain assignment) so the stubs are really active: a
  # `PATH=... unset X` prefix on a special builtin does not persist.
  unset AZURE_DEVOPS_EXT_PAT
  export PATH="$stubdir:$PATH"
  [ "$(command -v curl)" = "$stubdir/curl" ]
  [ "$(command -v az)" = "$stubdir/az" ]
  run _adapter_update_item 999 --state Done

  [ "$status" -eq 0 ]
  grep -qE 'DRY-RUN' <<<"$output"
  # Enforced under errexit (a bare `! grep` mid-test is not): no live call, no az probe.
  run grep -qE 'LIVE_CALL_DETECTED' <<<"$output"
  [ "$status" -ne 0 ]
  [ ! -e "$stubdir/curl.log" ]
  [ ! -e "$stubdir/az.log" ]

  # Cleanup
  rm -rf "$stubdir"
}

@test "REQ-377: HAZARD — AZDO_DISABLE_AAD=1 forces PAT path in tests" {
  cd "$REPO_ROOT" || exit 1

  local stubdir
  stubdir="$(mktemp -d "${TMPDIR:-/tmp}/req-377-stubdir.XXXXXX")"

  # Even if az is stubbed to return a token, it should be ignored
  cat >"$stubdir/az" <<'SH'
#!/bin/bash
if [[ "$*" == *"get-access-token"* ]]; then
  echo "should-not-use-this-token"
  exit 0
fi
exit 1
SH
  chmod +x "$stubdir/az"

  cat >"$stubdir/curl" <<'SH'
#!/bin/bash
# Verify PAT auth is used (via -K - stdin config, AB#542) not Bearer, and
# that the PAT never appears in argv.
for arg in "$@"; do
  if [[ "$arg" == "Authorization:"* ]]; then
    echo "BEARER_USED" >&2
    exit 1
  fi
done
# The PAT is "test" here, too short/common a substring to grep for safely
# in argv (it would match unrelated things like "-K"'s tmp paths); instead
# assert precisely that no `-u` option (the pre-AB#542 leak vector) is
# present at all, since the fix removes `-u` from the PAT branch entirely.
prev=""
for arg in "$@"; do
  if [ "$prev" = "-u" ]; then
    echo "PAT_LEAKED_IN_ARGV" >&2
  fi
  prev="$arg"
done
has_k=false; prev=""
for arg in "$@"; do
  [ "$prev" = "-K" ] && [ "$arg" = "-" ] && has_k=true
  prev="$arg"
done
if [ "$has_k" = true ]; then
  cfg="$(cat)"
  [[ "$cfg" == *'user = ":test"'* ]] && echo "PAT_VERIFIED" >&2
fi
out=""; prev=""
for a in "$@"; do [ "$prev" = "-o" ] && out="$a"; prev="$a"; done
[ -n "$out" ] && echo '{}' > "$out"
printf '%s' "200"
SH
  chmod +x "$stubdir/curl"

  PATH="$stubdir:$PATH" AZDO_DISABLE_AAD=1 AZURE_DEVOPS_EXT_PAT=test \
    run _adapter_get_item 333

  [ "$status" -eq 0 ]
  grep -qE 'PAT_VERIFIED' <<<"$output"
  ! grep -qE 'BEARER_USED' <<<"$output"
  ! grep -qE 'PAT_LEAKED_IN_ARGV' <<<"$output"

  # Cleanup
  rm -rf "$stubdir"
}

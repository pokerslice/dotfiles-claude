#!/usr/bin/env bats
# @verifies REQ-511
# @verifies REQ-524
# @verifies REQ-488
#
# Forge-adapter conformance suite — ONE suite, parameterized by adapter:
#
#   FORGE_CONFORMANCE_ADAPTER=mock bats tests/harness/forge-conformance.bats
#
# The `mock` run is offline, needs no credentials, and is the default — so it
# runs under CI's existing `bats tests/harness/` invocation and gates every pull
# request. Live adapters (github, azuredevops) write to a real code host, so
# they are an integration lane: set FORGE_INTEGRATION_LANE=1 to run them.
#
# Operations and capability keys are enumerated FROM docs/forge-port.md, not
# from a list kept in here. An operation added to the contract that an adapter
# does not answer fails immediately, and the failure names the operation. A
# hardcoded list would pass forever and prove nothing.

setup() {
  REPO="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
  DOC="${REPO}/docs/forge-port.md"
  PORT="${REPO}/scripts/forge/port.sh"
  ADAPTER="${FORGE_CONFORMANCE_ADAPTER:-mock}"
  TMP="$(mktemp -d)"

  # A leaked knob from the invoking shell would turn assertions vacuous.
  unset FORGE_DRY_RUN FORGE_MOCK_NO_IDENTITY FORGE_MOCK_AUTH_CAPABILITY
  export FORGE_PLATFORM="$ADAPTER"

  if [ "$ADAPTER" = "mock" ]; then
    printf 'FORGE_PLATFORM=mock\n' >"$TMP/forge.env"
    export FORGE_CONFIG="$TMP/forge.env"
    export FORGE_MOCK_STATE="$TMP/state.json"
  else
    if [ "${FORGE_INTEGRATION_LANE:-}" != "1" ]; then
      skip "adapter '$ADAPTER' writes to a live code host — set FORGE_INTEGRATION_LANE=1 to run it"
    fi
  fi
}

teardown() {
  [ -n "${TMP:-}" ] && rm -rf "$TMP"
  true
}

# --- contract enumeration ----------------------------------------------------

# Operations are the ### headings between the operations markers in the contract.
contract_operations() {
  awk '/^<!-- operations:begin -->$/   {f=1; next}
       /^<!-- operations:end -->$/     {f=0}
       f && /^### /                    {print $2}' "$DOC"
}

# Capability keys are the backticked first column of the capability table.
contract_capability_keys() {
  awk '/^<!-- capabilities:begin -->$/ {f=1; next}
       /^<!-- capabilities:end -->$/   {f=0}
       f && /^\| `/                    {split($0, a, "`"); print a[2]}' "$DOC"
}

# --- mock fixtures -----------------------------------------------------------

mock_only() {
  [ "$ADAPTER" = "mock" ] || skip "$1"
}

# Force the simulated platform to materialise its state file, then clear the
# call log so a test's assertions see only its own calls.
mock_seed() {
  bash "$PORT" get_capability strategy_squash >/dev/null 2>&1 || true
  mock_reset_attempts
}

mock_reset_attempts() {
  jq '.attempts = []' "$FORGE_MOCK_STATE" >"$TMP/reset.json"
  mv "$TMP/reset.json" "$FORGE_MOCK_STATE"
}

mock_patch() {
  jq "$1" "$FORGE_MOCK_STATE" >"$TMP/patch.json"
  mv "$TMP/patch.json" "$FORGE_MOCK_STATE"
}

mock_attempt_ops() {
  jq -r '[.attempts[].op] | join(",")' "$FORGE_MOCK_STATE"
}

# bats merges stderr into $output, and the port announces capability
# substitutions there. Strip the announcements so the operation's
# machine-readable stdout can be parsed — and so an announcement can never be
# mistaken for part of the payload.
payload() {
  echo "$output" | grep -v '^  forge\[' | grep -v '^  mock-platform:'
}

# `timeout` is GNU; on a BSD userland it is gtimeout, and CI runs on neither
# assumption. Fall through to running the command directly (stdin is closed by
# the caller, so a prompt cannot block) rather than skipping the assertion.
with_timeout() {
  local secs="$1"; shift
  if command -v timeout >/dev/null 2>&1; then
    timeout "$secs" "$@"
  elif command -v gtimeout >/dev/null 2>&1; then
    gtimeout "$secs" "$@"
  else
    "$@"
  fi
}

# ---------------------------------------------------------------------------
# The enumeration itself
# ---------------------------------------------------------------------------

# Guard on the parser, not on the adapter: a parser that silently returns
# nothing would make every enumerated test below pass without asserting
# anything. This is the one place the delivery surface is named literally, and
# it exists precisely so the enumerated tests cannot go vacuous unnoticed.
@test "REQ-511: the contract document enumerates the whole delivery surface" {
  run contract_operations
  [ "$status" -eq 0 ]
  [ -n "$output" ]
  for expected in create_branch propose_change get_proposal get_checks get_reviews land_proposal; do
    echo "$output" | grep -qx "$expected" || {
      echo "docs/forge-port.md does not declare operation '$expected'"
      echo "declared: $output"
      return 1
    }
  done
  run contract_capability_keys
  [ "$status" -eq 0 ]
  [ "$(echo "$output" | grep -c .)" -ge 6 ]
}

@test "REQ-511: the dispatcher implements the contract version the document declares" {
  doc_version="$(grep -m1 '^Contract-Version:' "$DOC" | awk '{print $2}')"
  [ -n "$doc_version" ]
  port_version="$(grep -m1 '^FORGE_CONTRACT_VERSION=' "$PORT" | cut -d'"' -f2)"
  [ "$doc_version" = "$port_version" ]
}

@test "REQ-511: every operation the contract declares is dispatchable through the port" {
  run bash "$PORT"
  [ "$status" -eq 64 ]
  missing=""
  while IFS= read -r op; do
    [ -n "$op" ] || continue
    echo "$output" | grep -q "$op" || missing="$missing $op"
  done < <(contract_operations)
  [ -z "$missing" ] || {
    echo "port.sh dispatches no command for contract operation(s):$missing"
    return 1
  }
}

@test "REQ-511: every operation the contract declares is answered by the adapter" {
  unanswered=""
  while IFS= read -r op; do
    [ -n "$op" ] || continue
    # Answered = the adapter implements it, or the port reports the reserved
    # "not supported on this platform" outcome (exit 2). Silence is neither.
    run bash -c "source '$PORT' >/dev/null 2>&1; declare -F _adapter_${op} >/dev/null"
    if [ "$status" -ne 0 ]; then
      run bash "$PORT" "$op"
      [ "$status" -eq 2 ] || unanswered="$unanswered $op"
    fi
  done < <(contract_operations)
  [ -z "$unanswered" ] || {
    echo "adapter '$ADAPTER' neither implements nor declines contract operation(s):$unanswered"
    return 1
  }
}

# ---------------------------------------------------------------------------
# Capability declaration
# ---------------------------------------------------------------------------

@test "REQ-511: the adapter answers every capability key the contract declares" {
  run bash "$PORT" get_capability --all
  [ "$status" -eq 0 ]
  declared="$output"
  run jq -e 'type == "object"' <<<"$declared"
  [ "$status" -eq 0 ]
  while IFS= read -r key; do
    [ -n "$key" ] || continue
    value="$(jq -r --arg k "$key" '.[$k] // "ABSENT"' <<<"$declared")"
    [ "$value" = "true" ] || [ "$value" = "false" ] || {
      echo "adapter '$ADAPTER' answered '$value' for capability '$key' (expected true/false)"
      return 1
    }
  done < <(contract_capability_keys)
  # And nothing beyond the contract: an undeclared key is drift too.
  doc_keys="$(contract_capability_keys | LC_ALL=C sort | tr '\n' ' ')"
  answered_keys="$(jq -r 'keys[]' <<<"$declared" | LC_ALL=C sort | tr '\n' ' ')"
  [ "$doc_keys" = "$answered_keys" ]
}

# The trap this test exists to avoid: asserting that "a capability list exists"
# proves nothing. Two configurations that differ in NOTHING BUT the subscription
# tier must produce different capability SETS — otherwise the answer is coming
# from a vendor table, which is exactly what the contract forbids.
@test "REQ-511: a capability available under one subscription is unavailable under another" {
  mock_only "licence-dependent capability needs two controlled platform configurations"
  mock_seed

  cp "$FORGE_MOCK_STATE" "$TMP/paid.json"
  jq '.account.plan = "free"' "$TMP/paid.json" >"$TMP/free.json"

  # Prove the two inputs differ ONLY in the subscription tier.
  run diff <(jq -S 'del(.attempts)' "$TMP/paid.json") <(jq -S 'del(.attempts)' "$TMP/free.json")
  [ "$status" -ne 0 ]
  [ "$(echo "$output" | grep -c '^[<>]')" -eq 2 ]
  echo "$output" | grep -q '"plan"'

  paid="$(FORGE_MOCK_STATE="$TMP/paid.json" bash "$PORT" get_capability --all)"
  free="$(FORGE_MOCK_STATE="$TMP/free.json" bash "$PORT" get_capability --all)"

  [ "$paid" != "$free" ]
  [ "$(jq -r '.native_merge_queue' <<<"$paid")" = "true" ]
  [ "$(jq -r '.native_merge_queue' <<<"$free")" = "false" ]
  [ "$(jq -r '.required_checks_enforcement' <<<"$paid")" = "true" ]
  [ "$(jq -r '.required_checks_enforcement' <<<"$free")" = "false" ]
  # A capability the tier does not gate must NOT move, or the test is only
  # detecting that something changed rather than that the right thing did.
  [ "$(jq -r '.strategy_squash' <<<"$paid")" = "$(jq -r '.strategy_squash' <<<"$free")" ]
}

@test "REQ-511: a capability available on a public repository is unavailable on a private one" {
  mock_only "visibility-dependent capability needs two controlled platform configurations"
  mock_seed

  jq '.account.plan = "free" | .account.visibility = "private"' "$FORGE_MOCK_STATE" >"$TMP/private.json"
  jq '.account.visibility = "public"' "$TMP/private.json" >"$TMP/public.json"

  run diff <(jq -S 'del(.attempts)' "$TMP/private.json") <(jq -S 'del(.attempts)' "$TMP/public.json")
  [ "$status" -ne 0 ]
  [ "$(echo "$output" | grep -c '^[<>]')" -eq 2 ]
  echo "$output" | grep -q '"visibility"'

  private="$(FORGE_MOCK_STATE="$TMP/private.json" bash "$PORT" get_capability --all)"
  public="$(FORGE_MOCK_STATE="$TMP/public.json" bash "$PORT" get_capability --all)"

  [ "$private" != "$public" ]
  [ "$(jq -r '.native_merge_queue' <<<"$private")" = "false" ]
  [ "$(jq -r '.native_merge_queue' <<<"$public")" = "true" ]
}

# ---------------------------------------------------------------------------
# An undeclared capability is never attempted (proved negatively)
# ---------------------------------------------------------------------------

@test "REQ-511: an undeclared merge queue is never attempted, and a declared alternative is used" {
  mock_only "proving a call was NOT made needs the simulated platform's call log"
  mock_seed
  # A tier with no merge queue, but with both merge strategies permitted.
  mock_patch '.account.plan = "free" | .branches = ["main", "feat/x"]'
  printf 'body\n' >"$TMP/body.md"
  run bash "$PORT" propose_change feat/x --base main --title "T" --body-file "$TMP/body.md"
  [ "$status" -eq 0 ]
  id="$output"
  [ "$(bash "$PORT" get_capability native_merge_queue)" = "false" ]
  mock_reset_attempts

  run bash "$PORT" land_proposal "$id" --strategy squash --enqueue
  [ "$status" -eq 0 ]
  [ "$(jq -r '.outcome' <<<"$(payload)")" = "landed" ]
  [ "$(jq -r '.requested' <<<"$(payload)")" = "enqueue" ]
  [ "$(jq -r '.substituted' <<<"$(payload)")" = "true" ]

  # The evidence: the simulated platform logs every call it receives, and no
  # enqueue call is in the log.
  ops="$(mock_attempt_ops)"
  echo "calls reaching the platform: $ops"
  [[ "$ops" != *"enqueue"* ]]
  [[ "$ops" == *"land"* ]]
}

@test "REQ-511: with no declared merge strategy the caller reports it cannot proceed and attempts nothing" {
  mock_only "proving a call was NOT made needs the simulated platform's call log"
  mock_seed
  mock_patch '.branches = ["main", "feat/y"]
              | .settings.allow_squash_merge = false
              | .settings.allow_rebase_merge = false'
  printf 'body\n' >"$TMP/body.md"
  run bash "$PORT" propose_change feat/y --base main --title "T" --body-file "$TMP/body.md"
  [ "$status" -eq 0 ]
  id="$output"
  mock_reset_attempts

  run bash "$PORT" land_proposal "$id" --strategy squash
  # 2 is the reserved "not supported on this platform" outcome: it cannot
  # proceed, and says so, rather than trying and failing.
  [ "$status" -eq 2 ]
  echo "$output" | grep -qi "cannot proceed"

  ops="$(mock_attempt_ops)"
  echo "calls reaching the platform: $ops"
  [[ "$ops" != *"land"* ]]
  [[ "$ops" != *"enqueue"* ]]
  # The proposal is untouched — nothing was half-performed.
  [ "$(jq -r --arg id "$id" '.proposals[$id].state' "$FORGE_MOCK_STATE")" = "open" ]
}

# ---------------------------------------------------------------------------
# The delivery cycle
# ---------------------------------------------------------------------------

@test "REQ-511: a complete propose, checks, review and land cycle runs with no network and no credentials" {
  mock_only "the live adapters would write to a real code host"

  run bash "$PORT" create_branch feat/cycle
  [ "$status" -eq 0 ]
  [ "$output" = "feat/cycle" ]

  printf 'The change.\n' >"$TMP/body.md"
  run bash "$PORT" propose_change feat/cycle --base main --title "A change" --body-file "$TMP/body.md"
  [ "$status" -eq 0 ]
  id="$output"

  run bash "$PORT" get_proposal "$id"
  [ "$status" -eq 0 ]
  [ "$(jq -r '.state' <<<"$(payload)")" = "open" ]
  [ "$(jq -r '.source_branch' <<<"$(payload)")" = "feat/cycle" ]
  [ "$(jq -r '.target_branch' <<<"$(payload)")" = "main" ]

  run bash "$PORT" get_checks "$id"
  [ "$status" -eq 0 ]
  [ "$(jq -r '.verdict' <<<"$(payload)")" = "passing" ]

  run bash "$PORT" get_reviews "$id"
  [ "$status" -eq 0 ]
  [ "$(jq -r '.verdict' <<<"$(payload)")" = "approved" ]

  run bash "$PORT" land_proposal "$id" --strategy squash
  [ "$status" -eq 0 ]
  [ "$(jq -r '.outcome' <<<"$(payload)")" = "landed" ]

  run bash "$PORT" get_proposal "$id"
  [ "$status" -eq 0 ]
  [ "$(jq -r '.state' <<<"$(payload)")" = "merged" ]
}

@test "REQ-511: a failing check is read as a failing verdict, not as a failed read" {
  mock_only "needs a controlled check result"
  mock_seed
  mock_patch '.seed_checks = [{"name":"ci","verdict":"failing"},{"name":"lint","verdict":"passing"}]
              | .branches = ["main","feat/red"]'
  printf 'b\n' >"$TMP/body.md"
  id="$(bash "$PORT" propose_change feat/red --base main --title "T" --body-file "$TMP/body.md")"

  run bash "$PORT" get_checks "$id"
  [ "$status" -eq 0 ]
  [ "$(jq -r '.verdict' <<<"$(payload)")" = "failing" ]
  [ "$(jq -r '.checks | length' <<<"$(payload)")" -eq 2 ]
}

@test "REQ-511: landing never reports success without performing the operation" {
  mock_only "needs the simulated platform's stored state"
  mock_seed

  run bash "$PORT" land_proposal 9999 --strategy squash
  [ "$status" -ne 0 ]
  [ "$status" -ne 2 ]
  [ "$(jq -r '.proposals | length' "$FORGE_MOCK_STATE")" -eq 0 ]
}

@test "REQ-511: selecting a code host with no adapter fails closed and names the available platforms" {
  printf 'FORGE_PLATFORM=gitlab\n' >"$TMP/gitlab.env"
  run env FORGE_CONFIG="$TMP/gitlab.env" FORGE_PLATFORM=gitlab bash "$PORT" get_proposal 1
  [ "$status" -eq 65 ]
  echo "$output" | grep -qi "no forge adapter"
  echo "$output" | grep -q "Available platforms:"
  echo "$output" | grep -q "mock"
  echo "$output" | grep -q "github"
}

# ---------------------------------------------------------------------------
# REQ-488: state the target branch before proposing
# ---------------------------------------------------------------------------

@test "REQ-488: proposing a change without an explicit target branch is a usage error" {
  printf 'b\n' >"$TMP/body.md"
  run bash "$PORT" propose_change feat/x --title "T" --body-file "$TMP/body.md"
  [ "$status" -eq 64 ]
  echo "$output" | grep -qi "requires an explicit --base"
}

@test "REQ-488: an omitted target branch never reaches the platform" {
  mock_only "proving a call was NOT made needs the simulated platform's call log"
  mock_seed
  printf 'b\n' >"$TMP/body.md"
  run bash "$PORT" propose_change feat/x --title "T" --body-file "$TMP/body.md"
  [ "$status" -eq 64 ]
  ops="$(mock_attempt_ops)"
  [[ "$ops" != *"propose_change"* ]]
}

# ---------------------------------------------------------------------------
# REQ-524: authority is ambient, declared, and least
# ---------------------------------------------------------------------------

@test "REQ-524: the adapter declares exactly one auth capability from the permitted set" {
  run bash "$PORT" get_auth_capability
  [ "$status" -eq 0 ]
  [ "$(echo "$output" | grep -c .)" -eq 1 ]
  case "$output" in
    federated|user-session|token-fallback) ;;
    *) echo "adapter '$ADAPTER' declared auth capability '$output'"; return 1 ;;
  esac
}

@test "REQ-524: a token-fallback declaration reports the credential-rotation obligation" {
  mock_only "the auth class of a live adapter is whatever identity is in force"
  run env FORGE_MOCK_AUTH_CAPABILITY=token-fallback bash "$PORT" get_auth_capability
  [ "$status" -eq 0 ]
  echo "$output" | grep -q "token-fallback"
  echo "$output" | grep -qi "rotation obligation"

  # And the obligation is reported when, and ONLY when, the class is fallback.
  run env FORGE_MOCK_AUTH_CAPABILITY=user-session bash "$PORT" get_auth_capability
  [ "$status" -eq 0 ]
  run bash -c "env FORGE_MOCK_AUTH_CAPABILITY=user-session bash '$PORT' get_auth_capability 2>&1 | grep -ci 'rotation obligation' || true"
  [ "$output" = "0" ]
}

@test "REQ-524: an adapter declaring no auth capability is rejected" {
  mock_only "needs a controlled adapter answer"
  run env FORGE_MOCK_AUTH_CAPABILITY=whatever-i-like bash "$PORT" get_auth_capability
  [ "$status" -ne 0 ]
  echo "$output" | grep -qi "not one of federated"
}

@test "REQ-524: the adapter states the least authority its operations require" {
  run bash "$PORT" get_required_authority
  [ "$status" -eq 0 ]
  [ -n "$output" ]
  [ "$(echo "$output" | grep -c .)" -ge 1 ]
}

@test "REQ-524: forge configuration that carries a credential is refused" {
  printf 'FORGE_PLATFORM=mock\nGH_TOKEN=not-a-real-token-placeholder\n' >"$TMP/creds.env"
  run env FORGE_CONFIG="$TMP/creds.env" bash "$PORT" get_auth_capability
  [ "$status" -eq 65 ]
  echo "$output" | grep -qi "must never carry a credential"
}

@test "REQ-524: with no identity the run writes nothing, says so, and refuses to invent a read" {
  mock_only "absence of identity is simulated offline"
  mock_seed
  mock_patch '.branches = ["main","feat/nw"]'
  printf 'b\n' >"$TMP/body.md"
  id="$(bash "$PORT" propose_change feat/nw --base main --title "T" --body-file "$TMP/body.md")"
  mock_reset_attempts

  # A write is reported as an intention and performed nowhere.
  run env FORGE_MOCK_NO_IDENTITY=1 bash "$PORT" create_branch feat/never
  [ "$status" -eq 0 ]
  echo "$output" | grep -q "DRYRUN-"
  echo "$output" | grep -qi "no-write"
  echo "$output" | grep -qi "no platform identity"
  [ "$(jq -r '[.branches[] | select(. == "feat/never")] | length' "$FORGE_MOCK_STATE")" -eq 0 ]

  # A read FAILS rather than being invented.
  run env FORGE_MOCK_NO_IDENTITY=1 bash "$PORT" get_checks "$id"
  [ "$status" -ne 0 ]
  echo "$output" | grep -qi "no-write mode"
  # And emphatically not a fabricated verdict.
  ! echo "$output" | grep -qi 'verdict'

  # Capabilities fail closed, so nothing reaches for an unestablished feature.
  run env FORGE_MOCK_NO_IDENTITY=1 bash "$PORT" get_capability --all
  [ "$status" -eq 0 ]
  [ "$(jq -r '[.[] | select(. == true)] | length' <<<"$(echo "$output" | tail -1)")" -eq 0 ]

  # Nothing reached the platform at all.
  ops="$(mock_attempt_ops)"
  [[ "$ops" != *"create_branch"* ]]
}

@test "REQ-524: a non-interactive run never prompts and never blocks on input" {
  mock_only "needs a controlled absence of identity"
  mock_seed
  run with_timeout 20 env FORGE_MOCK_NO_IDENTITY=1 bash "$PORT" create_branch feat/no-prompt </dev/null
  # 124 is timeout's "it blocked" — the failure this test exists to catch.
  [ "$status" -eq 0 ]
  ! echo "$output" | grep -qiE "password|passphrase|enter your|\[y/n\]"
}

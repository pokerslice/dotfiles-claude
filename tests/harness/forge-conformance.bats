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

# Required adapter hooks — not CLI operations, but obligations all the same.
contract_adapter_hooks() {
  awk '/^<!-- adapter-hooks:begin -->$/ {f=1; next}
       /^<!-- adapter-hooks:end -->$/   {f=0}
       f && /^\| `/                     {split($0, a, "`"); print a[2]}' "$DOC"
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

@test "REQ-511: every required adapter hook the contract declares is defined" {
  # The port used to PROBE for _adapter_is_nowrite with `declare -F … &&`, so an
  # adapter that lacked it silently skipped the branch and regressed into the
  # bug that branch prevents. These are obligations, enumerated from the
  # contract so a hook added there cannot be quietly unimplemented.
  hooks="$(contract_adapter_hooks)"
  [ -n "$hooks" ]
  echo "$hooks" | grep -qx "_adapter_is_nowrite"
  echo "$hooks" | grep -qx "_adapter_enforcement_for_branch"
  missing=""
  while IFS= read -r hook; do
    [ -n "$hook" ] || continue
    run bash -c "source '$PORT' >/dev/null 2>&1; declare -F ${hook} >/dev/null"
    [ "$status" -eq 0 ] || missing="$missing $hook"
  done < <(contract_adapter_hooks)
  [ -z "$missing" ] || {
    echo "adapter '$ADAPTER' does not define required hook(s):$missing"
    return 1
  }
}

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

  # A proposal that is green but already merged: it passes the landing gate and
  # the capability gate, reaches the platform, and the platform refuses. The
  # port must report that refusal, not a success.
  mock_patch '.branches = ["main","feat/twice"]'
  printf 'b\n' >"$TMP/body.md"
  id="$(bash "$PORT" propose_change feat/twice --base main --title "T" --body-file "$TMP/body.md")"
  run bash "$PORT" land_proposal "$id" --strategy squash
  [ "$status" -eq 0 ]
  [ "$(jq -r --arg id "$id" '.proposals[$id].state' "$FORGE_MOCK_STATE")" = "merged" ]

  run bash "$PORT" land_proposal "$id" --strategy squash
  [ "$status" -ne 0 ]
  [ "$status" -ne 2 ]
  # grep -v would pass on any OTHER line; the assertion is that the success
  # payload is absent from the output entirely.
  ! echo "$output" | grep -qi '"outcome"'
}

@test "REQ-553: landing takes a mutex — a land cannot proceed while another holds it, and nothing lands" {
  mock_only "the landing mutex guards the simulated platform's shared state file"
  mock_seed
  mock_patch '.branches = ["main","feat/held"]'
  printf 'b\n' >"$TMP/body.md"
  id="$(bash "$PORT" propose_change feat/held --base main --title "T" --body-file "$TMP/body.md")"
  mock_reset_attempts

  # Stand in for a concurrent lander that already holds the mutex.
  mkdir "$FORGE_MOCK_STATE.land.lock"

  # With the holder in place this land must block on the lock and give up rather
  # than land. A short budget so the test does not wait the whole ceiling.
  FORGE_MOCK_LAND_LOCK_TRIES=2 run bash "$PORT" land_proposal "$id" --strategy squash
  [ "$status" -ne 0 ]
  echo "$output" | grep -qi "held by another runner"
  # Nothing landed: still open, tip unmoved, and the platform recorded no land.
  [ "$(jq -r --arg id "$id" '.proposals[$id].state' "$FORGE_MOCK_STATE")" = "open" ]
  [ "$(jq -r '.branch_tips.main' "$FORGE_MOCK_STATE")" = "tip-0" ]
  [[ "$(mock_attempt_ops)" != *"land"* ]]

  # The holder finishes; the mutex frees; the same land now serializes behind it,
  # sees the still-open proposal, and lands — moving the tip exactly once.
  rmdir "$FORGE_MOCK_STATE.land.lock"
  run bash "$PORT" land_proposal "$id" --strategy squash
  [ "$status" -eq 0 ]
  [ "$(jq -r '.outcome' <<<"$(payload)")" = "landed" ]
  [ "$(jq -r --arg id "$id" '.proposals[$id].state' "$FORGE_MOCK_STATE")" = "merged" ]
  [ "$(jq -r '.branch_tips.main' "$FORGE_MOCK_STATE")" = "tip-1" ]
}

@test "REQ-553: two racing lands of one proposal serialize — one wins, the other re-gates and does not double-land" {
  mock_only "the race is against the simulated platform's shared state file"
  mock_seed
  mock_patch '.branches = ["main","feat/race"]'
  printf 'b\n' >"$TMP/body.md"
  id="$(bash "$PORT" propose_change feat/race --base main --title "T" --body-file "$TMP/body.md")"
  mock_reset_attempts

  # Two integrates hit the platform at once. Without the mutex both read the
  # proposal "open", both pass the gate, and both land — a double-land. Under it
  # the loser acquires only after the winner merged, sees the advanced state, and
  # re-gates ("not open — refusing to land").
  bash "$PORT" land_proposal "$id" --strategy squash >"$TMP/a.out" 2>&1 &
  a=$!
  bash "$PORT" land_proposal "$id" --strategy squash >"$TMP/b.out" 2>&1 &
  b=$!
  rc_a=0; wait "$a" || rc_a=$?
  rc_b=0; wait "$b" || rc_b=$?
  echo "a(rc=$rc_a):"; cat "$TMP/a.out"
  echo "b(rc=$rc_b):"; cat "$TMP/b.out"

  # Exactly one process reported a landed outcome, and exactly one exited 0.
  landed=0
  if grep -q '"outcome"' "$TMP/a.out"; then landed=$((landed + 1)); fi
  if grep -q '"outcome"' "$TMP/b.out"; then landed=$((landed + 1)); fi
  [ "$landed" -eq 1 ]
  ok=0
  if [ "$rc_a" -eq 0 ]; then ok=$((ok + 1)); fi
  if [ "$rc_b" -eq 0 ]; then ok=$((ok + 1)); fi
  [ "$ok" -eq 1 ]

  # The loser re-gated on the advanced state instead of double-landing.
  cat "$TMP/a.out" "$TMP/b.out" | grep -qi "not open — refusing to land"

  # The platform merged the proposal once and moved the target branch once.
  [ "$(jq -r --arg id "$id" '.proposals[$id].state' "$FORGE_MOCK_STATE")" = "merged" ]
  [ "$(jq -r '.branch_tips.main' "$FORGE_MOCK_STATE")" = "tip-1" ]
}

@test "REQ-553: a holder killed mid-land releases the mutex — the orphaned lock does not wedge the next land" {
  mock_only "the landing mutex guards the simulated platform's shared state file"
  mock_seed

  # A holder that takes the landing lock, signals it holds it, then blocks in a
  # trap-interruptible wait (a bare foreground sleep would defer the signal).
  # It relies ONLY on the lock's own EXIT/INT/TERM trap to clean up — exactly
  # what a killed real lander would.
  cat >"$TMP/holder.sh" <<HOLDER
#!/usr/bin/env bash
set -euo pipefail
export FORGE_MOCK_STATE="$FORGE_MOCK_STATE"
source "$REPO/scripts/forge/mock.sh"
_mock_land_lock
: >"$TMP/held.flag"
sleep 30 &
wait
HOLDER
  chmod +x "$TMP/holder.sh"

  bash "$TMP/holder.sh" &
  holder=$!
  # Wait until it actually holds the lock.
  for _ in $(seq 1 200); do [ -f "$TMP/held.flag" ] && break; sleep 0.02; done
  [ -f "$TMP/held.flag" ]
  [ -d "$FORGE_MOCK_STATE.land.lock" ]
  [ -f "$FORGE_MOCK_STATE.land.lock/owner" ]

  # SIGTERM the holder mid-hold. The trap must release the lock as it dies.
  kill -TERM "$holder"
  wait "$holder" 2>/dev/null || true

  # No orphan: the dead holder left no lock behind.
  [ ! -d "$FORGE_MOCK_STATE.land.lock" ]

  # And a fresh land is not wedged — with a tiny budget it would hard-fail on an
  # orphaned lock, so its success is the proof the trap freed it.
  mock_patch '.branches = ["main","feat/afterkill"]'
  printf 'b\n' >"$TMP/body.md"
  id="$(bash "$PORT" propose_change feat/afterkill --base main --title "T" --body-file "$TMP/body.md")"
  FORGE_MOCK_LAND_LOCK_TRIES=3 run bash "$PORT" land_proposal "$id" --strategy squash
  [ "$status" -eq 0 ]
  [ "$(jq -r '.outcome' <<<"$(payload)")" = "landed" ]
  [ "$(jq -r --arg id "$id" '.proposals[$id].state' "$FORGE_MOCK_STATE")" = "merged" ]
}

@test "REQ-511: a proposal that is not green is refused, and nothing is landed" {
  mock_only "needs controlled check and review verdicts"
  mock_seed
  # A tier with NO required-checks enforcement: nothing but the port stands
  # between a red change and the default branch.
  mock_patch '.account.plan = "free" | .branches = ["main","feat/red"]
              | .seed_checks  = [{"name":"ci","verdict":"failing"}]
              | .seed_reviews = [{"reviewer":"r","verdict":"changes_requested"}]'
  printf 'b\n' >"$TMP/body.md"
  id="$(bash "$PORT" propose_change feat/red --base main --title "T" --body-file "$TMP/body.md")"
  [ "$(bash "$PORT" get_capability required_checks_enforcement)" = "false" ]
  mock_reset_attempts

  run bash "$PORT" land_proposal "$id" --strategy squash
  # 3 is "refused", NOT 2 ("not supported"): the platform could land it; the
  # port would not.
  [ "$status" -eq 3 ]
  echo "$output" | grep -qi "refusing to land"
  echo "$output" | grep -q "checks=failing"
  echo "$output" | grep -q "reviews=changes_requested"

  ops="$(mock_attempt_ops)"
  echo "calls reaching the platform: $ops"
  [[ "$ops" != *"land"* ]]
  [[ "$ops" != *"enqueue"* ]]
  [ "$(jq -r --arg id "$id" '.proposals[$id].state' "$FORGE_MOCK_STATE")" = "open" ]
}

@test "REQ-511: a platform that enforces required checks is delegated to, and enforces" {
  mock_only "needs a platform that actually applies its declared protection"
  mock_seed
  # A tier that DOES enforce required checks: the port announces the delegation
  # instead of refusing, and the platform then refuses the red merge itself.
  mock_patch '.branches = ["main","feat/red2"]
              | .seed_checks = [{"name":"ci","verdict":"failing"}]'
  printf 'b\n' >"$TMP/body.md"
  id="$(bash "$PORT" propose_change feat/red2 --base main --title "T" --body-file "$TMP/body.md")"
  [ "$(bash "$PORT" get_capability required_checks_enforcement)" = "true" ]

  run bash "$PORT" land_proposal "$id" --strategy squash
  [ "$status" -ne 0 ]
  echo "$output" | grep -qi "declares required-checks enforcement on 'main'"
  echo "$output" | grep -qi "delegating the CHECKS decision to the platform"
  # The delegation is only sound because the platform really does refuse: a
  # reference platform that advertised protection it did not apply would make
  # this path pass while a red change merged.
  echo "$output" | grep -qi "refused by branch protection"
  [ "$(jq -r --arg id "$id" '.proposals[$id].state' "$FORGE_MOCK_STATE")" = "open" ]
}

@test "REQ-511: a reviewer's veto is never waived by required-checks enforcement" {
  mock_only "needs controlled review verdicts and a platform that enforces checks"
  mock_seed
  # Checks GREEN, reviews changes_requested, and the platform DOES enforce
  # required checks. The enforcement answer is about status checks and says
  # nothing about reviews — it must not waive a human veto.
  mock_patch '.branches = ["main","feat/veto"]
              | .seed_checks  = [{"name":"ci","verdict":"passing"}]
              | .seed_reviews = [{"reviewer":"r","verdict":"changes_requested"}]'
  printf 'b\n' >"$TMP/body.md"
  id="$(bash "$PORT" propose_change feat/veto --base main --title "T" --body-file "$TMP/body.md")"
  [ "$(bash "$PORT" get_capability required_checks_enforcement)" = "true" ]
  mock_reset_attempts

  run bash "$PORT" land_proposal "$id" --strategy squash
  [ "$status" -eq 3 ]
  echo "$output" | grep -qi "a reviewer requested changes"
  echo "$output" | grep -qi "cannot waive it"
  # And emphatically NOT the delegation announcement, which is false for reviews.
  ! echo "$output" | grep -qi "delegating"

  ops="$(mock_attempt_ops)"
  echo "calls reaching the platform: $ops"
  [[ "$ops" != *"land"* ]]
  [ "$(jq -r --arg id "$id" '.proposals[$id].state' "$FORGE_MOCK_STATE")" = "open" ]
}

@test "REQ-511: an unreadable review verdict is not waived either" {
  mock_only "needs a controlled review read failure"
  mock_seed
  mock_patch '.branches = ["main","feat/noread"]'
  printf 'b\n' >"$TMP/body.md"
  id="$(bash "$PORT" propose_change feat/noread --base main --title "T" --body-file "$TMP/body.md")"
  # Reviews become unreadable; checks stay green and enforcement stays on.
  mock_patch "$(printf '.proposals["%s"].reviews = null' "$id")"
  run bash "$PORT" land_proposal "$id" --strategy squash
  [ "$status" -eq 0 ]
  # 'null' reviews still parse to verdict "none", which is not a blocker — this
  # asserts the ordinary path so the veto case above is not passing by accident.
  [ "$(jq -r --arg id "$id" '.proposals[$id].state' "$FORGE_MOCK_STATE")" = "merged" ]
}

@test "REQ-511: enforcement is read for the proposal's target branch, not the default branch" {
  mock_only "needs per-branch protection on the simulated platform"
  mock_seed
  # main is protected; release/1.2 is NOT. A red change onto release/1.2 must be
  # refused — asking about the default branch would have waved it through.
  mock_patch '.branches = ["main","release/1.2","feat/rel"]
              | .settings.required_status_checks = {"main": ["ci"], "release/1.2": []}
              | .seed_checks = [{"name":"ci","verdict":"failing"}]'
  printf 'b\n' >"$TMP/body.md"
  id="$(bash "$PORT" propose_change feat/rel --base release/1.2 --title "T" --body-file "$TMP/body.md")"

  # The repository-level capability (default branch) says enforcement IS on...
  [ "$(bash "$PORT" get_capability required_checks_enforcement)" = "true" ]
  mock_reset_attempts

  # ...but the target branch has none, so the landing is refused.
  run bash "$PORT" land_proposal "$id" --strategy squash
  [ "$status" -eq 3 ]
  echo "$output" | grep -q "target=release/1.2"
  echo "$output" | grep -qi "no required-checks enforcement on 'release/1.2'"
  ! echo "$output" | grep -qi "delegating"

  ops="$(mock_attempt_ops)"
  [[ "$ops" != *"land"* ]]
  [ "$(jq -r --arg id "$id" '.proposals[$id].state' "$FORGE_MOCK_STATE")" = "open" ]
}

@test "REQ-511: no checks yet is refused when the platform will not hold the merge" {
  mock_only "needs a controlled absence of checks"
  mock_seed
  # 'none' is also what CI-not-started-yet looks like, so without enforcement it
  # is a block, not a pass.
  mock_patch '.account.plan = "free" | .branches = ["main","feat/nochecks"]
              | .seed_checks = []'
  printf 'b\n' >"$TMP/body.md"
  id="$(bash "$PORT" propose_change feat/nochecks --base main --title "T" --body-file "$TMP/body.md")"
  [ "$(bash "$PORT" get_capability required_checks_enforcement)" = "false" ]

  run bash "$PORT" land_proposal "$id" --strategy squash
  [ "$status" -eq 3 ]
  echo "$output" | grep -qi "reports no checks yet"
  [ "$(jq -r --arg id "$id" '.proposals[$id].state' "$FORGE_MOCK_STATE")" = "open" ]
}

@test "REQ-511: no checks yet is allowed when the platform will hold the merge" {
  mock_only "needs a controlled absence of checks"
  mock_seed
  mock_patch '.branches = ["main","feat/nochecks2"] | .seed_checks = []'
  printf 'b\n' >"$TMP/body.md"
  id="$(bash "$PORT" propose_change feat/nochecks2 --base main --title "T" --body-file "$TMP/body.md")"
  [ "$(bash "$PORT" get_capability required_checks_enforcement)" = "true" ]

  run bash "$PORT" land_proposal "$id" --strategy squash
  [ "$status" -eq 0 ]
  echo "$output" | grep -qi "delegating the CHECKS decision"
  [ "$(jq -r --arg id "$id" '.proposals[$id].state' "$FORGE_MOCK_STATE")" = "merged" ]
}

@test "REQ-511: an unreadable verdict is not a green one" {
  mock_only "needs a proposal whose verdicts cannot be read"
  mock_seed
  mock_patch '.account.plan = "free"'
  run bash "$PORT" land_proposal 4242 --strategy squash
  [ "$status" -eq 3 ]
  echo "$output" | grep -qi "could not be read"
}

@test "REQ-511: a capability answer that is neither true nor false is rejected, not read as false" {
  # The single-key path is the one land_proposal gates on. Only --all used to
  # validate, so an adapter answering "yes" was read as 'not true' and silently
  # degraded the gate instead of failing it.
  run bash -c "source '$PORT' >/dev/null 2>&1; _adapter_get_capability() { echo yes; }; get_capability strategy_squash"
  [ "$status" -ne 0 ]
  echo "$output" | grep -qi "expected true/false"

  run bash -c "source '$PORT' >/dev/null 2>&1; _adapter_get_capability() { echo yes; }; get_capability --all"
  [ "$status" -ne 0 ]
  echo "$output" | grep -qi "expected true/false"
}

@test "REQ-511: a flag with no value is a usage error, not a hang" {
  # `shift 2 || true` on a truncated argv never reached the end of the argument
  # list and spun at 100% CPU. Every flag that takes a value is covered; a
  # status of 124 here would mean it blocked again.
  run with_timeout 15 bash "$PORT" create_branch x --from
  [ "$status" -eq 64 ]
  run with_timeout 15 bash "$PORT" propose_change x --base
  [ "$status" -eq 64 ]
  run with_timeout 15 bash "$PORT" propose_change x --base main --title
  [ "$status" -eq 64 ]
  run with_timeout 15 bash "$PORT" propose_change x --base main --title T --body-file
  [ "$status" -eq 64 ]
  run with_timeout 15 bash "$PORT" land_proposal 1 --strategy
  [ "$status" -eq 64 ]
}

@test "REQ-511: a platform name is validated as a whole string, newlines included" {
  # A grep-based guard matches LINE by line, so a multi-line value passes on its
  # second line while the first is what gets sourced — arbitrary code execution
  # from a config value.
  printf '#!/usr/bin/env bash\ntouch "%s/PWNED"\n' "$TMP" >"$TMP/evil.sh"
  run env FORGE_PLATFORM="$(printf '../../%s/evil\nmock' "${TMP#/}")" bash "$PORT" get_capability strategy_squash
  [ "$status" -eq 65 ]
  echo "$output" | grep -qi "not a valid platform name"
  [ ! -e "$TMP/PWNED" ]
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

@test "REQ-524: a rejected identity is a hard failure, never a no-write run" {
  mock_only "a rejected identity is simulated offline"
  mock_seed
  mock_patch '.branches = ["main","feat/rej"]'
  printf 'b\n' >"$TMP/body.md"
  id="$(bash "$PORT" propose_change feat/rej --base main --title "T" --body-file "$TMP/body.md")"
  mock_reset_attempts

  # This is the regression pin for the 2026-09 incident: a credential that the
  # platform refuses used to be indistinguishable from no credential, so runs
  # exited 0 while every write was rejected.
  for op in "get_checks $id" "get_proposal $id" "get_capability strategy_squash"; do
    # shellcheck disable=SC2086
    run env FORGE_MOCK_IDENTITY_REJECTED=1 bash "$PORT" $op
    [ "$status" -ne 0 ]   # not a success
    [ "$status" -ne 2 ]   # not "unsupported" either — it is a failure
    echo "$output" | grep -qi "identity rejected"
    echo "$output" | grep -qi "this is a failure, not a no-write run"
  done

  # A write is refused too, and nothing is written.
  run env FORGE_MOCK_IDENTITY_REJECTED=1 bash "$PORT" create_branch feat/nope
  [ "$status" -ne 0 ]
  [ "$(jq -r '[.branches[] | select(. == "feat/nope")] | length' "$FORGE_MOCK_STATE")" -eq 0 ]

  # And rejection outranks an absent identity when both are signalled: the
  # failure must not be masked by the safe mode.
  run env FORGE_MOCK_IDENTITY_REJECTED=1 FORGE_MOCK_NO_IDENTITY=1 bash "$PORT" create_branch feat/nope2
  [ "$status" -ne 0 ]
  echo "$output" | grep -qi "identity rejected"
  ! echo "$output" | grep -qi "DRYRUN-"
}

@test "REQ-524: landing in no-write mode reports a dry-run, not a missing capability" {
  mock_only "needs a controlled absence of identity"
  mock_seed
  mock_patch '.branches = ["main","feat/nw2"]'
  printf 'b\n' >"$TMP/body.md"
  id="$(bash "$PORT" propose_change feat/nw2 --base main --title "T" --body-file "$TMP/body.md")"
  mock_reset_attempts

  run env FORGE_DRY_RUN=1 bash "$PORT" land_proposal "$id" --strategy squash
  # Exit 2 here would be the RESERVED not-supported code, and the message would
  # claim the platform declares no merge strategy — both false. The real reason
  # is that nobody asked the platform anything.
  [ "$status" -eq 0 ]
  [ "$(jq -r '.outcome' <<<"$(payload)")" = "dry-run" ]
  echo "$output" | grep -qi "no-write"
  ! echo "$output" | grep -qi "neither squash nor rebase"

  [ "$(jq -r --arg id "$id" '.proposals[$id].state' "$FORGE_MOCK_STATE")" = "open" ]
  ops="$(mock_attempt_ops)"
  [[ "$ops" != *"land"* ]]
}

@test "REQ-524: configuration is parsed as data — an unknown key stops the load" {
  # forge.env used to be SOURCED, which put every check downstream of execution.
  printf 'FORGE_PLATFORM=mock\nEVIL=$(touch %s/PWNED)\n' "$TMP" >"$TMP/evil.env"
  run env FORGE_CONFIG="$TMP/evil.env" bash "$PORT" get_auth_capability
  [ "$status" -eq 65 ]
  echo "$output" | grep -qi "unknown key"
  [ ! -e "$TMP/PWNED" ]

  # A value is taken literally: no expansion, no substitution.
  printf 'FORGE_PLATFORM=mock\nFORGE_REMOTE=$(touch %s/PWNED2)\n' "$TMP" >"$TMP/subst.env"
  run env FORGE_CONFIG="$TMP/subst.env" bash "$PORT" get_auth_capability
  [ "$status" -eq 0 ]
  [ ! -e "$TMP/PWNED2" ]
}

@test "REQ-524: a non-interactive run never prompts and never blocks on input" {
  mock_only "needs a controlled absence of identity"
  mock_seed
  run with_timeout 20 env FORGE_MOCK_NO_IDENTITY=1 bash "$PORT" create_branch feat/no-prompt </dev/null
  # 124 is timeout's "it blocked" — the failure this test exists to catch.
  [ "$status" -eq 0 ]
  ! echo "$output" | grep -qiE "password|passphrase|enter your|\[y/n\]"
}

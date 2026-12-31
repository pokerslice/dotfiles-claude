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
  TMP="$(mktemp -d "${TMPDIR:-/tmp}/forge-conformance.XXXXXX")"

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
    # Answered = the adapter implements it, or DECLINES it (says why in
    # _adapter_declines_<op>, for which the port answers the reserved exit 2).
    # An operation simply left out is neither: the port reports it as a defect.
    run bash -c "source '$PORT' >/dev/null 2>&1; declare -F _adapter_${op} >/dev/null || declare -F _adapter_declines_${op} >/dev/null"
    [ "$status" -eq 0 ] || unanswered="$unanswered $op"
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
  [[ "$ops" != *"enqueue"* ]] || return 1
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
  [[ "$ops" != *"land"* ]] || return 1
  [[ "$ops" != *"enqueue"* ]] || return 1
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
  [[ "$(mock_attempt_ops)" != *"land"* ]] || return 1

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
  [[ "$ops" != *"land"* ]] || return 1
  [[ "$ops" != *"enqueue"* ]] || return 1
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
  [[ "$ops" != *"land"* ]] || return 1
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
  [[ "$ops" != *"land"* ]] || return 1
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
# list_proposals (AB800): a read with a port-computed verdict and truncation
# ---------------------------------------------------------------------------

# mock_seed_proposals — open, merged and fork proposals with every aggregate
# verdict the contract names, straight into the simulated platform's state.
mock_seed_proposals() {
  mock_seed
  mock_patch '.proposals = {
    "1": {id: "1", title: "green",   url: "mock://proposal/1", source_branch: "feat/green", state: "open",
          updated_at: "2026-10-01T00:00:00Z", merged_at: null, is_cross_repository: false,
          checks: [{name: "ci", verdict: "passing"}, {name: "docs", verdict: "skipped"}]},
    "2": {id: "2", title: "red",     url: "mock://proposal/2", source_branch: "feat/red", state: "open",
          updated_at: "2026-10-02T00:00:00Z", merged_at: null, is_cross_repository: false,
          checks: [{name: "ci", verdict: "failing"}, {name: "lint", verdict: "pending"}]},
    "3": {id: "3", title: "running", url: "mock://proposal/3", source_branch: "feat/run", state: "enqueued",
          updated_at: "2026-10-03T00:00:00Z", merged_at: null, is_cross_repository: false,
          checks: [{name: "ci", verdict: "pending"}, {name: "lint", verdict: "passing"}]},
    "4": {id: "4", title: "fork",    url: "mock://proposal/4", source_branch: "feat/fork", state: "open",
          updated_at: "2026-10-04T00:00:00Z", merged_at: null, is_cross_repository: true, checks: []},
    "5": {id: "5", title: "old",     url: "mock://proposal/5", source_branch: "feat/old", state: "merged",
          updated_at: "2026-08-01T00:00:00Z", merged_at: "2026-08-01T00:00:00Z", is_cross_repository: false,
          checks: [{name: "ci", verdict: "passing"}]},
    "6": {id: "6", title: "new",     url: "mock://proposal/6", source_branch: "feat/new", state: "merged",
          updated_at: "2026-10-10T00:00:00Z", merged_at: "2026-10-10T00:00:00Z", is_cross_repository: false,
          checks: [{name: "ci", verdict: "passing"}]},
    "7": {id: "7", title: "closed",  url: "mock://proposal/7", source_branch: "feat/closed", state: "closed",
          updated_at: "2026-10-11T00:00:00Z", merged_at: null, is_cross_repository: false, checks: []}}'
  mock_reset_attempts
}

@test "AB800: list_proposals answers the contract shape with the aggregate check verdict" {
  mock_only "needs proposals seeded into the simulated platform"
  mock_seed_proposals
  run bash "$PORT" list_proposals --state open
  [ "$status" -eq 0 ]
  doc="$(payload)"
  # Exactly the open (and enqueued) proposals: never the merged or closed ones.
  [ "$(jq -c '[.proposals[].number] | sort' <<<"$doc")" = "[1,2,3,4]" ]
  [ "$(jq -r '.state' <<<"$doc")" = "open" ]
  [ "$(jq -r '.truncated' <<<"$doc")" = "false" ]
  # Every verdict the get_checks rule names, each from its own inputs: skipped
  # with passing is passing, failing wins over pending, no checks is none.
  [ "$(jq -r '.proposals[] | select(.number == 1) | .checks' <<<"$doc")" = "passing" ]
  [ "$(jq -r '.proposals[] | select(.number == 2) | .checks' <<<"$doc")" = "failing" ]
  [ "$(jq -r '.proposals[] | select(.number == 3) | .checks' <<<"$doc")" = "pending" ]
  [ "$(jq -r '.proposals[] | select(.number == 4) | .checks' <<<"$doc")" = "none" ]
  # The fork is reported as one, as a boolean; the caller decides what to drop.
  [ "$(jq -r '.proposals[] | select(.number == 4) | .is_cross_repository | type' <<<"$doc")" = "boolean" ]
  [ "$(jq -r '.proposals[] | select(.number == 4) | .is_cross_repository' <<<"$doc")" = "true" ]
  # Every documented field, and nothing of the adapter's private shape.
  run jq -e 'all(.proposals[]; keys == ["checks","head_ref","is_cross_repository","merged_at","number","title","updated_at","url"])
             and all(.proposals[]; .merged_at == null)' <<<"$doc"
  [ "$status" -eq 0 ]
  [ "$(jq -r '.proposals[] | select(.number == 2) | .head_ref' <<<"$doc")" = "feat/red" ]
  [[ "$(mock_attempt_ops)" == "list_proposals" ]]
}

@test "AB800: list_proposals reads merged proposals by merge date" {
  mock_only "needs proposals seeded into the simulated platform"
  mock_seed_proposals
  run bash "$PORT" list_proposals --state merged
  [ "$status" -eq 0 ]
  [ "$(jq -c '[.proposals[].number] | sort' <<<"$(payload)")" = "[5,6]" ]
  [ "$(jq -r '[.proposals[].merged_at | type] | unique | join(",")' <<<"$(payload)")" = "string" ]
  run bash "$PORT" list_proposals --state merged --merged-since 2026-09-01
  [ "$status" -eq 0 ]
  [ "$(jq -c '[.proposals[].number]' <<<"$(payload)")" = "[6]" ]
}

@test "AB800: list_proposals carries truncation, and exactly the limit is not truncation" {
  mock_only "needs proposals seeded into the simulated platform"
  mock_seed_proposals
  run bash "$PORT" list_proposals --state open --limit 3
  [ "$status" -eq 0 ]
  [ "$(jq -r '.truncated' <<<"$(payload)")" = "true" ]
  [ "$(jq -r '.proposals | length' <<<"$(payload)")" -eq 3 ]
  # Four open proposals and a limit of four: all of them, and NOT truncated.
  run bash "$PORT" list_proposals --state open --limit 4
  [ "$status" -eq 0 ]
  [ "$(jq -r '.truncated' <<<"$(payload)")" = "false" ]
  [ "$(jq -r '.proposals | length' <<<"$(payload)")" -eq 4 ]
}

@test "AB800: list_proposals usage errors exit 64 and never reach the platform" {
  mock_only "proving a call was NOT made needs the simulated platform's call log"
  mock_seed_proposals
  for argv in "" "--state" "--state closed" "--state merged --merged-since" \
              "--state merged --merged-since 2026-13-01" "--state merged --merged-since 2026-10-01x" \
              "--state open --merged-since 2026-10-01" "--state open --limit" "--state open --limit 0" \
              "--state open --limit -3" "--state open --limit 1e3" "--state open --verbose" "open" \
              "--state merged --merged-since 2026-02-31" "--state merged --merged-since 2026-02-29" \
              "--state merged --merged-since 2026-04-31" "--state merged --merged-since 1900-02-29"; do
    # shellcheck disable=SC2086
    run with_timeout 15 bash "$PORT" list_proposals $argv
    [ "$status" -eq 64 ] || { echo "argv '$argv' answered $status: $output"; return 1; }
  done
  # A date with a trailing newline is not a date: the check is on the whole value.
  run with_timeout 15 bash "$PORT" list_proposals --state merged --merged-since "$(printf '2026-10-01\nx')"
  [ "$status" -eq 64 ]
  [[ "$(mock_attempt_ops)" != *"list_proposals"* ]] || return 1
  # Control: days that exist — a leap day (2024, 2000) and a month's last day —
  # are dates, and reach the platform.
  for d in 2024-02-29 2000-02-29 2026-04-30 2026-12-31; do
    run bash "$PORT" list_proposals --state merged --merged-since "$d"
    [ "$status" -eq 0 ] || { echo "date '$d' answered $status: $output"; return 1; }
  done
  [[ "$(mock_attempt_ops)" == *"list_proposals"* ]]
}

@test "AB800: list_proposals in no-write mode fails instead of inventing a list" {
  mock_only "absence of identity is simulated offline"
  mock_seed_proposals
  run env FORGE_MOCK_NO_IDENTITY=1 bash "$PORT" list_proposals --state open
  [ "$status" -ne 0 ]
  [ "$status" -ne 2 ]
  echo "$output" | grep -qi "no-write mode"
  [[ "$output" != *'"proposals"'* ]] || return 1
  run env FORGE_MOCK_IDENTITY_REJECTED=1 bash "$PORT" list_proposals --state open
  [ "$status" -ne 0 ]
  [ "$status" -ne 2 ]
  echo "$output" | grep -qi "identity rejected"
}

@test "AB800: the port refuses an adapter list that is not the contract shape" {
  local good='{"truncated":false,"proposals":[{"number":1,"title":"t","url":"u","merged_at":null,"updated_at":null,"head_ref":"b","is_cross_repository":false,"check_runs":[]}]}'
  # Control: the well-formed document passes through the same path.
  run bash -c "source '$PORT' >/dev/null 2>&1; _adapter_list_proposals() { printf '%s' '$good'; }; list_proposals --state open"
  [ "$status" -eq 0 ]
  [ "$(jq -r '.proposals[0].checks' <<<"$output")" = "none" ]
  for bad in \
    '.proposals[0].is_cross_repository = "false"' \
    'del(.truncated)' \
    '.truncated = "no"' \
    '.proposals[0].number = 1.5' \
    '.proposals[0].number = "1"' \
    '.proposals[0].check_runs = [{"name":"ci","verdict":"green"}]' \
    '.proposals[0].check_runs = null' \
    '.proposals += [.proposals[0]]' \
    '.proposals = {}' \
    '[.]' \
    '.proposals[0].merged_at = "0001-01-01T00:00:00Z"' \
    '.proposals[0].updated_at = "yesterday"' \
    '.proposals[0].updated_at = "2026-10-20 10:00:00"'; do
    doc="$(jq -c "$bad" <<<"$good")"
    run bash -c "source '$PORT' >/dev/null 2>&1; _adapter_list_proposals() { printf '%s' '$doc'; }; list_proposals --state open --limit 1"
    { [ "$status" -ne 0 ] && [ "$status" -ne 2 ]; } || { echo "accepted ($status): $bad"; return 1; }
    echo "$output" | grep -qi "not the contract's shape" || { echo "no diagnostic for: $bad"; return 1; }
  done
  # Not ONE document: nothing at all, or the same document twice (each would
  # pass alone).
  for answer in "" "$good$good" "$good
$good"; do
    run bash -c "source '$PORT' >/dev/null 2>&1; _adapter_list_proposals() { printf '%s' '$answer'; }; list_proposals --state open"
    { [ "$status" -ne 0 ] && [ "$status" -ne 2 ]; } || { echo "accepted ($status): [$answer]"; return 1; }
    echo "$output" | grep -qi "not the contract's shape" || { echo "no diagnostic for: [$answer]"; return 1; }
    [[ "$output" != *'"proposals"'* ]] || return 1
  done
  # A merged proposal must say when it merged, as a UTC timestamp.
  run bash -c "source '$PORT' >/dev/null 2>&1; _adapter_list_proposals() { printf '%s' '$good'; }; list_proposals --state merged"
  [ "$status" -ne 0 ]
  [ "$status" -ne 2 ]
  for m in '"2026-10-01"' '"yesterday"' '1760000000'; do
    doc="$(jq -c ".proposals[0].merged_at = $m" <<<"$good")"
    run bash -c "source '$PORT' >/dev/null 2>&1; _adapter_list_proposals() { printf '%s' '$doc'; }; list_proposals --state merged"
    { [ "$status" -ne 0 ] && [ "$status" -ne 2 ]; } || { echo "accepted merged_at $m ($status)"; return 1; }
  done
  doc="$(jq -c '.proposals[0].merged_at = "2026-10-01T12:00:00.123Z"' <<<"$good")"
  run bash -c "source '$PORT' >/dev/null 2>&1; _adapter_list_proposals() { printf '%s' '$doc'; }; list_proposals --state merged"
  [ "$status" -eq 0 ]
  # Under --no-checks the adapter is told not to read checks (4th argument 0),
  # every checks is null, and check results it sends anyway are refused.
  local nochecks; nochecks="$(jq -c '.proposals[0].check_runs = null' <<<"$good")"
  run bash -c "source '$PORT' >/dev/null 2>&1; _adapter_list_proposals() { [ \"\$4\" = 0 ] || exit 9; printf '%s' '$nochecks'; }; list_proposals --state open --no-checks"
  [ "$status" -eq 0 ]
  [ "$(jq -r '.proposals[0].checks' <<<"$output")" = "null" ]
  run bash -c "source '$PORT' >/dev/null 2>&1; _adapter_list_proposals() { printf '%s' '$good'; }; list_proposals --state open --no-checks"
  { [ "$status" -ne 0 ] && [ "$status" -ne 2 ]; }
  run bash -c "source '$PORT' >/dev/null 2>&1; _adapter_list_proposals() { [ \"\$4\" = 1 ] || exit 9; printf '%s' '$good'; }; list_proposals --state open"
  [ "$status" -eq 0 ]
}

# gh_stub <answer-file> — a gh on PATH that logs every argv, answers
# `auth status` as signed in and `pr list` with the file, and fails anything else.
gh_stub() {
  mkdir -p "$TMP/bin"
  cat >"$TMP/bin/gh" <<STUB
#!/usr/bin/env bash
printf '%s\n' "\$*" >>"$TMP/gh.log"
case "\$1 \$2" in
  "auth status") exit 0 ;;
  "pr list") [ -z "\${GH_STUB_FAIL:-}" ] || { echo "HTTP 502" >&2; exit 1; }; cat "$1" ;;
  *) echo "gh stub: unexpected call: \$*" >&2; exit 99 ;;
esac
STUB
  chmod +x "$TMP/bin/gh"
  printf 'FORGE_PLATFORM=github\nFORGE_GITHUB_OWNER=acme\nFORGE_GITHUB_REPO=widget\n' >"$TMP/github.env"
}

gh_port() {
  run env -u GH_TOKEN -u GITHUB_TOKEN -u GH_ENTERPRISE_TOKEN PATH="$TMP/bin:$PATH" \
    FORGE_CONFIG="$TMP/github.env" FORGE_PLATFORM=github bash "$PORT" "$@"
}

@test "AB800: the github adapter lists through gh pr list only, and normalises the rollup" {
  # Four pull requests answered for a limit of three: the adapter asks for one
  # more than the limit, so the fourth is what makes the answer truncated.
  jq -n '[
    {number: 11, title: "a", url: "u11", mergedAt: "2026-10-20T00:00:00Z", updatedAt: "2026-10-20T00:00:00Z",
     headRefName: "feat/a", isCrossRepository: false,
     statusCheckRollup: [{name: "ci", status: "COMPLETED", conclusion: "SUCCESS"},
                         {name: "docs", status: "COMPLETED", conclusion: "SKIPPED"},
                         {context: "legacy", state: "SUCCESS"}]},
    {number: 12, title: "b", url: "u12", mergedAt: "2026-10-19T00:00:00Z", updatedAt: "2026-10-19T00:00:00Z",
     headRefName: "feat/b", isCrossRepository: true,
     statusCheckRollup: [{name: "ci", status: "COMPLETED", conclusion: "STARTUP_FAILURE"}]},
    {number: 13, title: "c", url: "u13", mergedAt: "2026-10-18T00:00:00Z", updatedAt: "2026-10-18T00:00:00Z",
     headRefName: "feat/c", isCrossRepository: false,
     statusCheckRollup: [{name: "ci", status: "IN_PROGRESS", conclusion: ""}, {context: "legacy", state: "PENDING"}]},
    {number: 14, title: "d", url: "u14", mergedAt: "2026-10-17T00:00:00Z", updatedAt: "2026-10-17T00:00:00Z",
     headRefName: "feat/d", isCrossRepository: false, statusCheckRollup: []}]' >"$TMP/prs.json"
  gh_stub "$TMP/prs.json"
  gh_port list_proposals --state merged --merged-since 2026-09-01 --limit 3
  echo "$output"
  [ "$status" -eq 0 ]
  doc="$(payload)"
  [ "$(jq -r '.truncated' <<<"$doc")" = "true" ]
  [ "$(jq -c '[.proposals[].number]' <<<"$doc")" = "[11,12,13]" ]
  [ "$(jq -c '[.proposals[].checks]' <<<"$doc")" = '["passing","failing","pending"]' ]
  [ "$(jq -c '[.proposals[].is_cross_repository]' <<<"$doc")" = "[false,true,false]" ]
  [ "$(jq -r '.proposals[0].merged_at' <<<"$doc")" = "2026-10-20T00:00:00Z" ]
  [ "$(jq -r '.proposals[0].head_ref' <<<"$doc")" = "feat/a" ]

  # The argv, pinned: the identity probe and ONE pull-request list, by merge
  # date, one over the limit — and never a subcommand that writes.
  cat "$TMP/gh.log"
  [ "$(grep -c . "$TMP/gh.log")" -eq 2 ]
  grep -qx 'auth status' "$TMP/gh.log"
  grep -qx 'pr list --repo acme/widget --state merged --search merged:>=2026-09-01 --limit 4 --json number,title,url,mergedAt,updatedAt,headRefName,isCrossRepository,statusCheckRollup' "$TMP/gh.log"
  run grep -cE '(^| )(create|merge|edit|close|reopen|comment|review|ready|delete|api)( |$)' "$TMP/gh.log"
  [ "$output" = "0" ]
}

@test "AB800: the github adapter names every failing conclusion, and an open list carries no date filter" {
  jq -n '[range(0; 8) as $i | {number: (100 + $i), title: "t", url: "u", mergedAt: null, updatedAt: "2026-10-20T00:00:00Z",
           headRefName: "b", isCrossRepository: false,
           statusCheckRollup: [{name: "ci", conclusion: (["FAILURE","ERROR","CANCELLED","TIMED_OUT","STARTUP_FAILURE","ACTION_REQUIRED","STALE"][$i] // "NEUTRAL")}]}]' \
    >"$TMP/open.json"
  gh_stub "$TMP/open.json"
  gh_port list_proposals --state open --limit 50
  [ "$status" -eq 0 ]
  [ "$(jq -c '[.proposals[].checks]' <<<"$(payload)")" = '["failing","failing","failing","failing","failing","failing","failing","passing"]' ]
  [ "$(jq -r '.truncated' <<<"$(payload)")" = "false" ]
  grep -qx 'pr list --repo acme/widget --state open --limit 51 --json number,title,url,mergedAt,updatedAt,headRefName,isCrossRepository,statusCheckRollup' "$TMP/gh.log"
  run grep -c -- '--search' "$TMP/gh.log"
  [ "$output" = "0" ]
}

@test "AB800: a gh list that fails or is not JSON is a failure, not an empty list" {
  echo '[]' >"$TMP/empty.json"
  gh_stub "$TMP/empty.json"
  GH_STUB_FAIL=1 gh_port list_proposals --state open
  [ "$status" -ne 0 ]
  [ "$status" -ne 2 ]
  echo "$output" | grep -qi "could not list open proposals"
  [[ "$output" != *'"proposals"'* ]] || return 1
  printf 'not json' >"$TMP/bad.json"
  gh_stub "$TMP/bad.json"
  gh_port list_proposals --state open
  [ "$status" -ne 0 ]
  [ "$status" -ne 2 ]
  # Control: an empty list is a successful read of no proposals.
  gh_stub "$TMP/empty.json"
  gh_port list_proposals --state open
  [ "$status" -eq 0 ]
  [ "$(jq -c '.proposals' <<<"$(payload)")" = "[]" ]
}

@test "AB800: the azuredevops adapter declines list_proposals: the port's exit 2, its line and the reason, and no platform call" {
  mkdir -p "$TMP/bin"
  printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$*" >>"%s/az.log"\nexit 1\n' "$TMP" >"$TMP/bin/az"
  chmod +x "$TMP/bin/az"
  printf 'FORGE_PLATFORM=azuredevops\nFORGE_AZDO_ORG=o\nFORGE_AZDO_PROJECT=p\nFORGE_AZDO_REPO=r\n' >"$TMP/azdo.env"
  run env PATH="$TMP/bin:$PATH" FORGE_CONFIG="$TMP/azdo.env" FORGE_PLATFORM=azuredevops \
    bash "$PORT" list_proposals --state open
  [ "$status" -eq 2 ]
  echo "$output" | grep -qi "not supported on this platform"
  echo "$output" | grep -qxF "forge-port: not supported on this platform (exit 2)"
  echo "$output" | grep -qF "Azure DevOps reports check results per pull request"
  [ ! -e "$TMP/az.log" ]
  # Declined by declaration, not by an adapter function returning 2.
  run env PATH="$TMP/bin:$PATH" FORGE_CONFIG="$TMP/azdo.env" FORGE_PLATFORM=azuredevops \
    bash -c "source '$PORT' >/dev/null 2>&1; ! declare -F _adapter_list_proposals >/dev/null && declare -F _adapter_declines_list_proposals >/dev/null"
  [ "$status" -eq 0 ]
  # Usage is still checked first: a usage error is 64 on every platform.
  run env PATH="$TMP/bin:$PATH" FORGE_CONFIG="$TMP/azdo.env" FORGE_PLATFORM=azuredevops \
    bash "$PORT" list_proposals --state sideways
  [ "$status" -eq 64 ]
}

# gh_rows <n> <file> — n pull requests in gh's pr list shape (newest first).
gh_rows() {
  jq -n --argjson n "$1" '[range(0; $n) as $i | {number: (1000 + $i), title: "t", url: "u",
      mergedAt: "2026-10-20T00:00:00Z", updatedAt: "2026-10-20T00:00:00Z", headRefName: "b",
      isCrossRepository: false, statusCheckRollup: []}]' >"$2"
}

@test "AB800: the github adapter reports truncation at the limit boundary, and at the search ceiling" {
  # Exactly the limit is not truncation; one more is.
  gh_rows 3 "$TMP/three.json"
  gh_stub "$TMP/three.json"
  gh_port list_proposals --state open --limit 3
  [ "$status" -eq 0 ]
  [ "$(jq -r '.truncated' <<<"$(payload)")" = "false" ]
  [ "$(jq -r '.proposals | length' <<<"$(payload)")" -eq 3 ]
  gh_rows 4 "$TMP/four.json"
  gh_stub "$TMP/four.json"
  gh_port list_proposals --state open --limit 3
  [ "$status" -eq 0 ]
  [ "$(jq -r '.truncated' <<<"$(payload)")" = "true" ]
  [ "$(jq -r '.proposals | length' <<<"$(payload)")" -eq 3 ]
  # A list by merge date is GitHub's search, which answers at most 1000: the
  # adapter asks for no more than that, and a full 1000 for a limit of 1000 (or
  # more) may be short of what exists, so it is truncated.
  rm -f "$TMP/gh.log"
  gh_rows 1000 "$TMP/thousand.json"
  gh_stub "$TMP/thousand.json"
  gh_port list_proposals --state merged --merged-since 2026-09-01 --limit 1000
  [ "$status" -eq 0 ]
  [ "$(jq -r '.truncated' <<<"$(payload)")" = "true" ]
  [ "$(jq -r '.proposals | length' <<<"$(payload)")" -eq 1000 ]
  grep -qx 'pr list --repo acme/widget --state merged --search merged:>=2026-09-01 --limit 1000 --json number,title,url,mergedAt,updatedAt,headRefName,isCrossRepository,statusCheckRollup' "$TMP/gh.log"
  gh_port list_proposals --state merged --merged-since 2026-09-01 --limit 5000
  [ "$status" -eq 0 ]
  [ "$(jq -r '.truncated' <<<"$(payload)")" = "true" ]
  run grep -c -- '--limit 5001' "$TMP/gh.log"
  [ "$output" = "0" ]
  # Below the ceiling the limit+1 rule holds on the search path too.
  gh_port list_proposals --state merged --merged-since 2026-09-01 --limit 999
  [ "$status" -eq 0 ]
  [ "$(jq -r '.truncated' <<<"$(payload)")" = "true" ]
  gh_rows 999 "$TMP/nine.json"
  gh_stub "$TMP/nine.json"
  gh_port list_proposals --state merged --merged-since 2026-09-01 --limit 999
  [ "$status" -eq 0 ]
  [ "$(jq -r '.truncated' <<<"$(payload)")" = "false" ]
  # Without a date filter there is no search and no ceiling: a full 1000 for a
  # limit of 1000 is exactly the limit.
  rm -f "$TMP/gh.log"
  gh_stub "$TMP/thousand.json"
  gh_port list_proposals --state open --limit 1000
  [ "$status" -eq 0 ]
  [ "$(jq -r '.truncated' <<<"$(payload)")" = "false" ]
  grep -q -- '--limit 1001 ' "$TMP/gh.log"
}

@test "AB800: a check state nobody recognises is failing, and only a queued or running one is pending" {
  jq -n '[
    {name: "done-blank",  status: "COMPLETED",   conclusion: ""},
    {name: "new-end",     status: "COMPLETED",   conclusion: "SOME_NEW_CONCLUSION"},
    {name: "odd-status",  status: "SOMETHING",   conclusion: null},
    {name: "empty"},
    {context: "status-error",   state: "ERROR"},
    {context: "status-unknown", state: "WHATEVER"},
    {name: "queued",      status: "QUEUED",      conclusion: null},
    {name: "running",     status: "IN_PROGRESS", conclusion: ""},
    {name: "waiting",     status: "WAITING"},
    {context: "status-expected", state: "EXPECTED"},
    {context: "status-pending",  state: "PENDING"}
  ] | to_entries | map({number: (.key + 1), title: "t", url: "u", mergedAt: null, updatedAt: "2026-10-20T00:00:00Z",
                        headRefName: "b", isCrossRepository: false, statusCheckRollup: [.value]})' >"$TMP/states.json"
  gh_stub "$TMP/states.json"
  gh_port list_proposals --state open --limit 50
  echo "$output"
  [ "$status" -eq 0 ]
  [ "$(jq -c '[.proposals[].checks]' <<<"$(payload)")" = \
    '["failing","failing","failing","failing","failing","failing","pending","pending","pending","pending","pending"]' ]
}

@test "AB800: the github adapter leaves merged_at null on an open list, whatever gh prints for never merged" {
  jq -n '[{number: 1, title: "t", url: "u", mergedAt: "0001-01-01T00:00:00Z", updatedAt: "2026-10-20T00:00:00Z",
           headRefName: "b", isCrossRepository: false, statusCheckRollup: []}]' >"$TMP/zero.json"
  gh_stub "$TMP/zero.json"
  gh_port list_proposals --state open
  [ "$status" -eq 0 ]
  [ "$(jq -r '.proposals[0].merged_at' <<<"$(payload)")" = "null" ]
}

@test "AB800: list_proposals --no-checks reads no check results, on github and on the mock" {
  gh_rows 2 "$TMP/two.json"
  gh_stub "$TMP/two.json"
  gh_port list_proposals --state merged --merged-since 2026-09-01 --limit 5 --no-checks
  [ "$status" -eq 0 ]
  [ "$(jq -c '[.proposals[].checks]' <<<"$(payload)")" = "[null,null]" ]
  # The rollup is not asked for at all.
  grep -qx 'pr list --repo acme/widget --state merged --search merged:>=2026-09-01 --limit 6 --json number,title,url,mergedAt,updatedAt,headRefName,isCrossRepository' "$TMP/gh.log"
  run grep -c 'statusCheckRollup' "$TMP/gh.log"
  [ "$output" = "0" ]
}

@test "AB800: the mock lists without check results under --no-checks" {
  mock_only "needs proposals seeded into the simulated platform"
  mock_seed_proposals
  run bash "$PORT" list_proposals --state open --no-checks
  [ "$status" -eq 0 ]
  [ "$(jq -c '[.proposals[].checks] | unique' <<<"$(payload)")" = "[null]" ]
  [ "$(jq -c '[.proposals[].number] | sort' <<<"$(payload)")" = "[1,2,3,4]" ]
}

@test "AB800: an adapter's own exit 2 is a failure; only the port answers the reserved exit 2, with its line" {
  # Every operation whose adapter function ends with exit 2 (a jq usage or I/O
  # error, say) is reported as a failure (1), never as "not supported".
  local stubs='
    _adapter_list_proposals() { return 2; }
    _adapter_get_proposal() { return 2; }
    _adapter_get_checks() { return 2; }
    _adapter_get_reviews() { return 2; }
    _adapter_create_branch() { return 2; }
    _adapter_propose_change() { return 2; }
    _adapter_get_capability() { return 2; }
    _adapter_get_auth_capability() { return 2; }
    _adapter_get_required_authority() { return 2; }'
  printf 'b\n' >"$TMP/body.md"
  for call in "list_proposals --state open" "get_proposal 1" "get_checks 1" "get_reviews 1" \
              "create_branch feat/x" "propose_change feat/x --base main --title T --body-file $TMP/body.md" \
              "get_capability strategy_squash" "get_capability --all" "get_auth_capability" "get_required_authority"; do
    run bash -c "source '$PORT' >/dev/null 2>&1; $stubs
                 $call"
    [ "$status" -eq 1 ] || { echo "'$call' answered $status: $output"; return 1; }
    [[ "$output" == *"ended with exit 2, which only the port answers"* ]] || { echo "no diagnostic for '$call': $output"; return 1; }
    [[ "$output" != *"forge-port: not supported on this platform (exit 2)"* ]] || { echo "'$call' carried the port's line"; return 1; }
  done
  # A command that exits 2 in the MIDDLE of an adapter (jq's usage error, as a
  # real adapter would hit it) stops the adapter there — errexit is in force —
  # and is the same failure: the answer it would have printed next never appears.
  run bash -c "source '$PORT' >/dev/null 2>&1; _adapter_get_checks() { jq --bogus-flag . </dev/null 2>/dev/null; echo '{\"id\":\"1\",\"verdict\":\"passing\",\"checks\":[]}'; }; get_checks 1"
  [ "$status" -eq 1 ]
  [[ "$output" == *"ended with exit 2, which only the port answers"* ]] || return 1
  [[ "$output" != *'"verdict"'* ]] || return 1
  # The port's own exit 2 — an operation the adapter DECLINES — carries the line
  # and the adapter's reason.
  run bash -c "source '$PORT' >/dev/null 2>&1; unset -f _adapter_get_reviews; _adapter_declines_get_reviews() { echo '       reviews are not kept here'; }; get_reviews 1"
  [ "$status" -eq 2 ]
  echo "$output" | grep -qxF "forge-port: not supported on this platform (exit 2)"
  echo "$output" | grep -qF "reviews are not kept here"
}

@test "AB800: an operation an adapter leaves out without declining it is a failure, not the reserved exit 2" {
  printf 'b\n' >"$TMP/body.md"
  for call in "list_proposals --state open" "get_proposal 1" "get_checks 1" "get_reviews 1" \
              "create_branch feat/x" "propose_change feat/x --base main --title T --body-file $TMP/body.md" \
              "get_capability strategy_squash" "get_auth_capability" "get_required_authority" \
              "land_proposal 1 --strategy squash"; do
    op="${call%% *}"
    run bash -c "source '$PORT' >/dev/null 2>&1; unset -f _adapter_${op} _adapter_declines_${op}
                 $call"
    [ "$status" -eq 1 ] || { echo "'$call' answered $status: $output"; return 1; }
    [[ "$output" == *"does not implement _adapter_${op} and does not decline it"* ]] || { echo "no diagnostic for '$call': $output"; return 1; }
    [[ "$output" != *"forge-port: not supported on this platform (exit 2)"* ]] || { echo "'$call' carried the port's line"; return 1; }
  done
  # A REQUIRED hook cannot be declined: missing, it is a failure even beside a
  # declaration.
  run bash -c "source '$PORT' >/dev/null 2>&1; unset -f _adapter_is_nowrite; _adapter_declines_is_nowrite() { echo r; }
               land_proposal 1 --strategy squash"
  [ "$status" -eq 1 ]
  [[ "$output" == *"does not define the required hook _adapter_is_nowrite"* ]] || return 1
  [[ "$output" != *"forge-port: not supported on this platform (exit 2)"* ]] || return 1
  run bash -c "source '$PORT' >/dev/null 2>&1; _adapter_is_nowrite() { return 1; }
               _adapter_get_proposal() { echo '{\"id\":\"1\",\"target_branch\":\"main\"}'; }
               unset -f _adapter_enforcement_for_branch; _adapter_declines_enforcement_for_branch() { echo r; }
               land_proposal 1 --strategy squash"
  [ "$status" -eq 1 ]
  [[ "$output" == *"does not define the required hook _adapter_enforcement_for_branch"* ]] || return 1
  [[ "$output" != *"forge-port: not supported on this platform (exit 2)"* ]] || return 1
}

@test "AB800: an adapter runs with errexit in force, so an unchecked failure in it fails every operation" {
  # Each stub fails a command it does not check, then prints an answer the port
  # would accept. With errexit off inside the adapter, that answer would be
  # reported as success with nothing performed.
  local good='
    _adapter_is_nowrite() { return 1; }
    _adapter_list_proposals() { printf "%s" "{\"truncated\":false,\"proposals\":[]}"; }
    _adapter_get_proposal() { echo "{\"id\":\"1\",\"target_branch\":\"main\"}"; }
    _adapter_get_checks() { echo "{\"id\":\"1\",\"verdict\":\"passing\",\"checks\":[]}"; }
    _adapter_get_reviews() { echo "{\"id\":\"1\",\"verdict\":\"approved\",\"reviews\":[]}"; }
    _adapter_create_branch() { echo feat/x; }
    _adapter_propose_change() { echo 7; }
    _adapter_get_capability() { echo true; }
    _adapter_get_auth_capability() { echo user-session; }
    _adapter_get_required_authority() { echo x; }
    _adapter_enforcement_for_branch() { echo true; }
    _adapter_land_proposal() { echo STUB-LANDED >&2; }'
  printf 'b\n' >"$TMP/body.md"
  # Control: the good stubs land, so a failure below is the broken stub's.
  run bash -c "source '$PORT' >/dev/null 2>&1; $good
               land_proposal 1 --strategy squash"
  [ "$status" -eq 0 ]
  [[ "$output" == *'"outcome":"landed"'* ]] || return 1
  local op call c
  for c in "list_proposals|list_proposals --state open" "get_proposal|get_proposal 1" \
              "get_checks|get_checks 1" "get_reviews|get_reviews 1" "create_branch|create_branch feat/x" \
              "propose_change|propose_change feat/x --base main --title T --body-file $TMP/body.md" \
              "get_capability|get_capability strategy_squash" "get_capability|get_capability --all" \
              "get_auth_capability|get_auth_capability" "get_required_authority|get_required_authority" \
              "enforcement_for_branch|land_proposal 1 --strategy squash" \
              "get_capability|land_proposal 1 --strategy squash" \
              "land_proposal|land_proposal 1 --strategy squash"; do
    op="${c%%|*}" call="${c#*|}"
    run bash -c "source '$PORT' >/dev/null 2>&1; $good
                 eval \"\$(declare -f _adapter_${op} | sed '1,2s/^{/{ false;/')\"
                 $call"
    [ "$status" -eq 1 ] || { echo "'$call' with an unchecked failure in _adapter_${op} answered $status: $output"; return 1; }
    [[ "$output" != *STUB-LANDED* ]] || { echo "'$call' landed past a failure in _adapter_${op}"; return 1; }
  done
  # No-write mode too: the dry-run land is the adapter's, and is not reported
  # as done when the adapter failed.
  run bash -c "source '$PORT' >/dev/null 2>&1; $good
               _adapter_is_nowrite() { return 0; }
               _adapter_land_proposal() { false; echo STUB-LANDED >&2; }
               land_proposal 1 --strategy squash"
  [ "$status" -eq 1 ]
  [[ "$output" != *'"outcome":"dry-run"'* ]] || return 1
}

@test "AB800: propose_change with a body file that cannot be read proposes nothing" {
  mock_only "needs the simulated platform's state"
  mock_seed
  mock_patch '.branches = ["main","feat/unread"]'
  printf 'b\n' >"$TMP/body.md"
  chmod 000 "$TMP/body.md"
  if [ -r "$TMP/body.md" ]; then chmod 600 "$TMP/body.md"; skip "this user reads a mode-000 file"; fi
  run bash "$PORT" propose_change feat/unread --base main --title T --body-file "$TMP/body.md"
  chmod 600 "$TMP/body.md"
  [ "$status" -ne 0 ]
  [ "$status" -ne 2 ]
  [ "$(jq '.proposals | length' "$FORGE_MOCK_STATE")" -eq 0 ]
}

@test "AB800: an adapter called by the port does not run its caller's exit handler" {
  mock_only "the mock's landing lock is the adapter that installs a handler"
  mock_seed
  mock_patch '.branches = ["main","feat/trap"]'
  printf 'b\n' >"$TMP/body.md"
  id="$(bash "$PORT" propose_change feat/trap --base main --title T --body-file "$TMP/body.md")"
  run bash -c "source '$PORT' >/dev/null 2>&1; trap 'echo ran >>\"$TMP/exit.log\"' EXIT
               land_proposal $id --strategy squash"
  [ "$status" -eq 0 ]
  [ "$(jq -r --arg id "$id" '.proposals[$id].state' "$FORGE_MOCK_STATE")" = "merged" ]
  # Once: when the caller exits — not also when the landing adapter returned.
  [ "$(grep -c . "$TMP/exit.log")" -eq 1 ]
}

@test "AB800: a list the port refuses names the proposal and what failed" {
  local good='{"truncated":false,"proposals":[{"number":1,"title":"t","url":"u","merged_at":null,"updated_at":null,"head_ref":"b","is_cross_repository":false,"check_runs":[]},{"number":2,"title":"t","url":"u","merged_at":null,"updated_at":null,"head_ref":"b","is_cross_repository":false,"check_runs":[]}]}'
  local bad want
  for bad in '.proposals[1].is_cross_repository = "no"@@proposal number 2 fails: is_cross_repository' \
             '.proposals[0].number = "1"@@proposal at index 0 fails: number' \
             '.proposals[1] = "x"@@proposal at index 1 fails: not an object' \
             '.proposals[1].updated_at = "soon" | .proposals[1].check_runs = 1@@proposal number 2 fails: updated_at, check_runs' \
             '.truncated = 1@@the answer is not one object with a boolean truncated'; do
    want="${bad#*@@}" bad="${bad%%@@*}"
    doc="$(jq -c "$bad" <<<"$good")"
    run bash -c "source '$PORT' >/dev/null 2>&1; _adapter_list_proposals() { printf '%s' '$doc'; }; list_proposals --state open"
    [ "$status" -eq 1 ] || { echo "accepted ($status): $bad"; return 1; }
    [[ "$output" == *"not the contract's shape: $want"* ]] || { echo "for $bad, wanted '$want' in: $output"; return 1; }
  done
  run bash -c "source '$PORT' >/dev/null 2>&1; _adapter_list_proposals() { printf 'not json'; }; list_proposals --state open"
  [ "$status" -eq 1 ]
  [[ "$output" == *"not the contract's shape: the answer is not JSON"* ]] || return 1
  # A merged record in a mock state file written before contract 1.3.0 has no
  # merge date: the mock does not invent one, and the refusal names it.
  if [ "$ADAPTER" = "mock" ]; then
    mock_seed
    mock_patch '.proposals["9"] = {id: "9", title: "old", url: "u", source_branch: "b", target_branch: "main",
                                   state: "merged", is_cross_repository: false, checks: []}'
    run bash "$PORT" list_proposals --state merged
    [ "$status" -eq 1 ]
    [[ "$output" == *"proposal number 9 fails: merged_at (a merged proposal needs a UTC timestamp)"* ]] || return 1
  fi
}

@test "AB800: the landing gate reads exactly one verdict document, else refuses as unreadable" {
  mock_only "needs controlled check and review answers"
  mock_seed
  # No required-checks enforcement: the port's refusal is the only gate.
  mock_patch '.account.plan = "free" | .branches = ["main","feat/one"]'
  printf 'b\n' >"$TMP/body.md"
  id="$(bash "$PORT" propose_change feat/one --base main --title "T" --body-file "$TMP/body.md")"
  [ "$(bash "$PORT" get_capability required_checks_enforcement)" = "false" ]
  local good_checks good_reviews
  good_checks="$(printf '{"id":"%s","verdict":"passing","checks":[{"name":"ci","verdict":"passing"}]}' "$id")"
  good_reviews="$(printf '{"id":"%s","verdict":"approved","reviews":[]}' "$id")"
  # An empty answer, two documents (each green-looking or not), a verdict
  # outside the vocabulary: none of them is a verdict.
  for answer in "" "$good_checks$good_checks" \
                "$(printf '%s\n%s' "$good_checks" "${good_checks/passing/failing}")" \
                "${good_checks/passing/green}"; do
    run bash -c "source '$PORT' >/dev/null 2>&1; _adapter_get_checks() { printf '%s' '$answer'; }; land_proposal $id --strategy squash"
    [ "$status" -eq 3 ] || { echo "checks [$answer] answered $status: $output"; return 1; }
    echo "$output" | grep -q "checks=unreadable"
  done
  for answer in "" "$good_reviews$good_reviews" "${good_reviews/approved/lgtm}"; do
    run bash -c "source '$PORT' >/dev/null 2>&1; _adapter_get_reviews() { printf '%s' '$answer'; }; land_proposal $id --strategy squash"
    [ "$status" -eq 3 ] || { echo "reviews [$answer] answered $status: $output"; return 1; }
    echo "$output" | grep -q "reviews=unreadable"
  done
  # Nor is a proposal answered twice: its target branch is not known.
  local prop; prop="$(bash "$PORT" get_proposal "$id")"
  prop="$(jq -c . <<<"$prop")"
  run bash -c "source '$PORT' >/dev/null 2>&1; _adapter_get_proposal() { printf '%s%s' '$prop' '$prop'; }; land_proposal $id --strategy squash"
  [ "$status" -eq 3 ]
  echo "$output" | grep -qi "target branch could not be determined"
  [ "$(jq -r --arg id "$id" '.proposals[$id].state' "$FORGE_MOCK_STATE")" = "open" ]
  # Control: the same single documents land.
  run bash -c "source '$PORT' >/dev/null 2>&1; _adapter_get_checks() { printf '%s' '$good_checks'; }; _adapter_get_reviews() { printf '%s' '$good_reviews'; }; land_proposal $id --strategy squash"
  echo "$output"
  [ "$status" -eq 0 ]
  [ "$(jq -r --arg id "$id" '.proposals[$id].state' "$FORGE_MOCK_STATE")" = "merged" ]
}

@test "AB800: the github and azuredevops adapters read JSON from stdout only; a warning on stderr does not spoil a read" {
  # gh: a successful read that also prints a warning on stderr.
  mkdir -p "$TMP/bin"
  jq -n '[{number: 1, title: "t", url: "u", mergedAt: null, updatedAt: "2026-10-20T00:00:00Z",
           headRefName: "b", isCrossRepository: false, statusCheckRollup: []}]' >"$TMP/one.json"
  cat >"$TMP/bin/gh" <<STUB
#!/usr/bin/env bash
echo "warning: gh is out of date" >&2
case "\$1 \$2" in
  "auth status") exit 0 ;;
  "pr list") cat "$TMP/one.json" ;;
  "pr view") case "\$*" in *reviews*) echo '{"reviews":[]}' ;; *) echo '{"number":1,"title":"t","headRefName":"b","baseRefName":"main","state":"OPEN","isDraft":false,"url":"u"}' ;; esac ;;
  "api repos/acme/widget/pulls/1") echo '{"head":{"sha":"0123456789abcdef0123456789abcdef01234567"}}' ;;
  "api repos/acme/widget/commits/0123456789abcdef0123456789abcdef01234567/check-suites?per_page=1") echo '{"total_count":1,"check_suites":[]}' ;;
  "api --paginate") case "\$3" in
      */check-runs\\?*) echo '{"total_count":1,"check_runs":[{"name":"ci","status":"completed","conclusion":"success"}]}' ;;
      */status\\?*) echo '{"total_count":0,"statuses":[]}' ;;
      *) exit 99 ;;
    esac ;;
  *) exit 99 ;;
esac
STUB
  chmod +x "$TMP/bin/gh"
  printf 'FORGE_PLATFORM=github\nFORGE_GITHUB_OWNER=acme\nFORGE_GITHUB_REPO=widget\n' >"$TMP/github.env"
  gh_port list_proposals --state open
  [ "$status" -eq 0 ]
  gh_port get_proposal 1
  [ "$status" -eq 0 ]
  [ "$(jq -r '.target_branch' <<<"$(payload | grep -v '^warning:')")" = "main" ]
  gh_port get_checks 1
  [ "$status" -eq 0 ]
  [ "$(jq -r '.verdict' <<<"$(payload | grep -v '^warning:')")" = "passing" ]
  gh_port get_reviews 1
  [ "$status" -eq 0 ]
  [ "$(jq -r '.verdict' <<<"$(payload | grep -v '^warning:')")" = "none" ]
  # az: the same, and a policy status this adapter does not know (or a broken
  # one) is failing; only queued or running is pending.
  cat >"$TMP/bin/az" <<STUB
#!/usr/bin/env bash
echo "WARNING: This command is in preview." >&2
case "\$1 \$2 \$3" in
  "account show "*) exit 0 ;;
  "repos pr show") echo '{"pullRequestId":1,"repository":{"name":"r","project":{"name":"p"}}}' ;;
  "repos pr policy") cat "\$AZ_POLICIES" ;;
  *) exit 99 ;;
esac
STUB
  chmod +x "$TMP/bin/az"
  printf 'FORGE_PLATFORM=azuredevops\nFORGE_AZDO_ORG=o\nFORGE_AZDO_PROJECT=p\nFORGE_AZDO_REPO=r\n' >"$TMP/azdo.env"
  for case in "broken:failing" "somethingNew:failing" "rejected:failing" "running:pending" "queued:pending" "approved:passing"; do
    jq -n --arg s "${case%%:*}" '[{status: $s, configuration: {type: {displayName: "Build"}}}]' >"$TMP/policies.json"
    run env PATH="$TMP/bin:$PATH" AZ_POLICIES="$TMP/policies.json" FORGE_CONFIG="$TMP/azdo.env" FORGE_PLATFORM=azuredevops \
      bash "$PORT" get_checks 1
    [ "$status" -eq 0 ] || { echo "$case: $output"; return 1; }
    [ "$(jq -r '.verdict' <<<"$(payload | grep -v '^WARNING:')")" = "${case#*:}" ] || { echo "$case: $output"; return 1; }
  done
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

# ---------------------------------------------------------------------------
# AB1065: the github check read against a platform that errors
# ---------------------------------------------------------------------------

# checks_platform <check-runs-json> <statuses-json> — a gh on PATH that plays
# the platform for proposal 7: one set of facts, answered however they are asked
# for. These tests assert on what a caller of the port sees, never on which
# request the adapter makes, so a later adapter change adapts THIS helper only.
#
# Facts, in GitHub's REST spelling: check runs {name, status, conclusion} and
# commit statuses {context, state}.
#
# Assumptions:
#   * the platform is reached through `gh`: `pr checks`, `pr view --json` (the
#     rollup included), `repo view`, `api` REST (repository, pull, reviews,
#     check-runs, status, statuses, check-suites, branch protection and rules), `api graphql`
#     (a query naming statusCheckRollup, under repository.pullRequest or
#     .object, without aliases, or mergeQueue) and `pr merge`. Any other request
#     is recorded in $TMP/unanswered and fails; every read checks that first;
#   * `pr checks` buckets states as gh does: a state it does not list
#     (STARTUP_FAILURE and STALE among them) lands in "pending";
#   * an errored REST read prints its error body on stdout, as `gh api` does;
#     the other forms print only on stderr;
#   * `sleep` is a no-op on PATH, so a wait between requests costs no time.
#
# Faults, from the environment:
#   FAULT        http502 | network | ratelimit | badcred | forbidden
#   FAULT_AFTER  requests answered before the first error (default 0)
#   FAULT_TIMES  requests errored from then on (default: all of them)
#   FAULT_SCOPE  read: every request but `auth status` (default) | checks: only
#                those that return check results
# $TMP/asked holds one line per request in scope, of the last port call.
checks_platform() {
  mkdir -p "$TMP/bin"
  jq -n --argjson runs "$1" --argjson statuses "$2" '{runs: $runs, statuses: $statuses}' >"$TMP/facts.json"
  printf 'FORGE_PLATFORM=github\nFORGE_GITHUB_OWNER=acme\nFORGE_GITHUB_REPO=widget\n' >"$TMP/github.env"
  printf '#!/usr/bin/env bash\nexit 0\n' >"$TMP/bin/sleep"
  cat >"$TMP/bin/gh" <<'FAKE'
#!/usr/bin/env bash
[ "$1 ${2:-}" != "auth status" ] || exit 0
all="$*"
sha=0123456789abcdef0123456789abcdef01234567
group="$1"; shift
sub="" path="" query="" fields="" jqf="" slurp=0 bad=0
if [ "$group" != api ]; then sub="${1:-}"; [ $# -eq 0 ] || shift; fi
while [ $# -gt 0 ]; do
  case "$1" in
    -H|--header|-X|--method|--hostname|--cache|-R|--repo) shift ;;
    -f|-F|--field|--raw-field) case "${2:-}" in query=*) query="${2#query=}" ;; esac; shift ;;
    --json) fields="${2:-}"; shift ;;
    --json=*) fields="${1#*=}" ;;
    -q|--jq) jqf="${2:-}"; shift ;;
    --jq=*) jqf="${1#*=}" ;;
    --slurp) slurp=1 ;;
    -i|--include|-t|--template) bad=1 ;;
    -*) ;;
    *) path="$1" ;;
  esac
  shift
done
path="${path#/}"; path="${path%%\?*}"

kind=unknown
case "$group:$sub" in
  pr:checks) kind=prchecks ;;
  pr:view) case ",$fields," in *,statusCheckRollup,*) kind=rollup ;; *,reviews,*) kind=reviews ;; *) kind=pull ;; esac ;;
  pr:merge) kind=merge ;;
  repo:view) kind=repoview ;;
  api:)
    case "$path" in
      graphql) case "$query" in *statusCheckRollup*) kind=gql ;; *mergeQueue*) kind=mq ;; esac ;;
      repos/*/*/commits/*/check-runs) kind=checkruns ;;
      repos/*/*/commits/*/status) kind=status ;;
      repos/*/*/commits/*/statuses|repos/*/*/statuses/*) kind=statuses ;;
      repos/*/*/commits/*/check-suites) kind=suites ;;
      repos/*/*/pulls/7) kind=restpull ;;
      repos/*/*/pulls/7/reviews) kind=restreviews ;;
      repos/*/*/branches/*/protection) kind=protection ;;
      repos/*/*/rules/branches/*) kind=rules ;;
      repos/*/*/*) ;;
      repos/*/*) kind=repo ;;
    esac ;;
esac
[ "$bad" -eq 0 ] || kind=unknown
if [ "$kind" = unknown ]; then
  printf '%s\n' "$all" >>"$FAKE_DIR/unanswered"
  echo "faked platform: unanswered request: $all" >&2
  exit 99
fi

in_scope=1
if [ "${FAULT_SCOPE:-read}" = checks ]; then
  case "$kind" in prchecks|rollup|gql|checkruns|status|statuses) ;; *) in_scope=0 ;; esac
fi
if [ "$in_scope" -eq 1 ]; then
  echo "$kind" >>"$FAKE_DIR/asked"
  n="$(grep -c . "$FAKE_DIR/asked")"
  after="${FAULT_AFTER:-0}"
  if [ -n "${FAULT:-}" ] && [ "$n" -gt "$after" ] && [ "$n" -le $((after + ${FAULT_TIMES:-1000000})) ]; then
    case "$FAULT" in
      http502)   code=502 msg="Server Error" ;;
      ratelimit) code=403 msg="API rate limit exceeded for user ID 1." ;;
      badcred)   code=401 msg="Bad credentials" ;;
      forbidden) code=403 msg="Resource not accessible by personal access token" ;;
      network)
        printf 'error connecting to api.github.com\ncheck your internet connection or https://githubstatus.com\n' >&2
        exit 1 ;;
      *) echo "faked platform: unknown fault $FAULT" >&2; exit 99 ;;
    esac
    if [ "$group" = api ]; then
      [ "$path" = graphql ] || jq -n --arg m "$msg" --arg s "$code" '{message: $m, status: $s}'
      echo "gh: $msg (HTTP $code)" >&2
    else
      echo "HTTP $code: $msg (https://api.github.com/graphql)" >&2
    fi
    exit 1
  fi
fi

emit() {
  local doc; doc="$(cat)"
  [ "$slurp" -eq 0 ] || doc="[$doc]"
  if [ -n "$jqf" ]; then jq -r "$jqf" <<<"$doc"; else printf '%s\n' "$doc"; fi
}
facts() { jq -c --arg sha "$sha" "$@" "$FAKE_DIR/facts.json"; }
rollup='def up: (. // "") | ascii_upcase;
  [ (.runs[] | {__typename: "CheckRun", name, status: (.status|up), conclusion: (.conclusion|up),
                workflowName: "ci", detailsUrl: "u"}),
    (.statuses[] | {__typename: "StatusContext", context, state: (.state|up), targetUrl: "u"}) ]'
pull='{number: 7, title: "t", state: "OPEN", isDraft: false, url: "u", headRefName: "feat/x",
       baseRefName: "main", headRefOid: $sha, reviews: []}'

case "$kind" in
  rollup|pull|reviews)
    facts --arg f "$fields" "($rollup) as \$r | ($pull + {statusCheckRollup: \$r}) as \$p
      | reduce (\$f | split(\",\"))[] as \$k ({}; .[\$k] = \$p[\$k])" | emit ;;
  prchecks)
    rows="$(facts "$rollup"' | map((if .__typename == "StatusContext" then {name: .context, state}
            else {name, state: (if .status == "COMPLETED" then .conclusion else .status end)} end)
          | .bucket = (.state as $s
              | if $s == "SUCCESS" then "pass"
                elif $s == "SKIPPED" or $s == "NEUTRAL" then "skipping"
                elif ($s | IN("ERROR", "FAILURE", "TIMED_OUT", "ACTION_REQUIRED")) then "fail"
                elif $s == "CANCELLED" then "cancel"
                else "pending" end)
          | . + {link: "u", workflow: "ci", description: ""})')"
    if [ "$rows" = "[]" ]; then echo "no checks reported on the 'feat/x' branch" >&2; exit 1; fi
    jq -c --arg f "$fields" 'map(. as $row | reduce ($f | split(","))[] as $k ({}; .[$k] = $row[$k]))' <<<"$rows" | emit
    ! jq -e 'any(.[]; .bucket == "fail" or .bucket == "cancel")' <<<"$rows" >/dev/null || exit 1
    ! jq -e 'any(.[]; .bucket == "pending")' <<<"$rows" >/dev/null || exit 8 ;;
  gql)
    facts "($rollup) as \$n
      | (if (\$n | length) == 0 then null
         else {state: \"PENDING\", contexts: {totalCount: (\$n | length),
               pageInfo: {hasNextPage: false, endCursor: null}, nodes: \$n}} end) as \$r
      | {oid: \$sha, statusCheckRollup: \$r} as \$c
      | {data: {repository: {object: \$c, pullRequest: {number: 7, headRefOid: \$sha,
           statusCheckRollup: \$r, commits: {nodes: [{commit: \$c}]}}}}}" | emit ;;
  checkruns) facts '{total_count: (.runs | length), check_runs: [.runs[] | . + {head_sha: $sha}]}' | emit ;;
  status) facts '{sha: $sha, total_count: (.statuses | length), statuses: .statuses,
                  state: (if any(.statuses[]; .state == "failure" or .state == "error") then "failure"
                          elif (.statuses | length) == 0 or any(.statuses[]; .state == "pending") then "pending"
                          else "success" end)}' | emit ;;
  statuses) facts '.statuses' | emit ;;
  suites) facts '{total_count: (if (.runs | length) == 0 then 0 else 1 end), check_suites: []}' | emit ;;
  restpull) jq -n --arg sha "$sha" '{number: 7, state: "open", title: "t", draft: false, merged: false,
      html_url: "u", head: {ref: "feat/x", sha: $sha}, base: {ref: "main"}}' | emit ;;
  restreviews|rules) echo '[]' | emit ;;
  protection) echo '{"message":"Branch not protected","status":"404"}'; echo "gh: Branch not protected (HTTP 404)" >&2; exit 1 ;;
  repoview) echo '{"nameWithOwner":"acme/widget","name":"widget","owner":{"login":"acme"},"defaultBranchRef":{"name":"main"}}' | emit ;;
  repo) echo '{"full_name":"acme/widget","default_branch":"main","allow_squash_merge":true,"allow_rebase_merge":true,"allow_auto_merge":false}' | emit ;;
  mq) echo '{"data":{"repository":{"mergeQueue":null}}}' | emit ;;
  merge) echo "$all" >>"$FAKE_DIR/merged" ;;
esac
FAKE
  chmod +x "$TMP/bin/gh" "$TMP/bin/sleep"
  rm -f "$TMP/unanswered" "$TMP/merged"
}

# checks_port <args...> — the port over the faked platform. Leaves the exit
# status in $rc, stdout in $TMP/out and stderr in $TMP/err, and prints all three.
# The timeout only ends a read that would never give up.
checks_port() {
  rm -f "$TMP/asked"
  rc=0
  with_timeout 60 env -u GH_TOKEN -u GITHUB_TOKEN -u GH_ENTERPRISE_TOKEN \
    -u FORGE_GH_READ_ATTEMPTS -u FORGE_GH_RETRY_SLEEP \
    PATH="$TMP/bin:$PATH" FAKE_DIR="$TMP" FORGE_CONFIG="$TMP/github.env" FORGE_PLATFORM=github \
    bash "$PORT" "$@" >"$TMP/out" 2>"$TMP/err" </dev/null || rc=$?
  echo "-- $* [FAULT=${FAULT:-none} after=${FAULT_AFTER:-0} times=${FAULT_TIMES:-all}] exit $rc"
  cat "$TMP/out" "$TMP/err"
  if [ -s "$TMP/unanswered" ]; then
    echo "FIXTURE GAP, not a verdict on the adapter: the faked platform does not answer:"
    cat "$TMP/unanswered"
    return 1
  fi
}

# A failed read: a failure (never 0, never the reserved 2), and no verdict.
checks_failed() {
  [ "$rc" -ne 0 ] || { echo "the failed read was reported as success"; return 1; }
  [ "$rc" -ne 2 ] || { echo "the failed read was reported as 'not supported'"; return 1; }
  if grep -qF "forge-port: not supported on this platform" "$TMP/err"; then
    echo "the failure carries the port's 'not supported' line"; return 1
  fi
  if grep -q '"verdict"' "$TMP/out"; then echo "a failed read printed a verdict"; return 1; fi
}

# @verifies REQ-511
@test "REQ-511: The contract covers the whole delivery surface - the github check read answers in the contract's verdicts, whatever state GitHub reports" {
  checks_platform '[
    {"name":"success",   "status":"completed",   "conclusion":"success"},
    {"name":"skipped",   "status":"completed",   "conclusion":"skipped"},
    {"name":"neutral",   "status":"completed",   "conclusion":"neutral"},
    {"name":"failure",   "status":"completed",   "conclusion":"failure"},
    {"name":"cancelled", "status":"completed",   "conclusion":"cancelled"},
    {"name":"timed_out", "status":"completed",   "conclusion":"timed_out"},
    {"name":"action",    "status":"completed",   "conclusion":"action_required"},
    {"name":"startup",   "status":"completed",   "conclusion":"startup_failure"},
    {"name":"stale",     "status":"completed",   "conclusion":"stale"},
    {"name":"queued",    "status":"queued",      "conclusion":null},
    {"name":"running",   "status":"in_progress", "conclusion":null}]' \
    '[{"context":"st-success","state":"success"},{"context":"st-pending","state":"pending"},
      {"context":"st-error","state":"error"},{"context":"st-failure","state":"failure"}]'
  checks_port get_checks 7
  [ "$rc" -eq 0 ]
  want='{"action":"failing","cancelled":"failing","failure":"failing","neutral":"skipped","queued":"pending","running":"pending","skipped":"skipped","st-error":"failing","st-failure":"failing","st-pending":"pending","st-success":"passing","stale":"failing","startup":"failing","success":"passing","timed_out":"failing"}'
  got="$(jq -cS '.checks | map({(.name): .verdict}) | add' "$TMP/out")"
  [ "$got" = "$want" ] || {
    echo "a check that ended is not pending (docs/forge-port.md: only queued or running is):"
    echo "want $want"; echo "got  $got"; return 1
  }
  [ "$(jq -r '.verdict' "$TMP/out")" = "failing" ]

  # The aggregate, where the one check that did not pass has ENDED.
  checks_platform '[{"name":"unit","status":"completed","conclusion":"success"},
                    {"name":"boot","status":"completed","conclusion":"startup_failure"}]' '[]'
  checks_port get_checks 7
  [ "$rc" -eq 0 ]
  [ "$(jq -r '.verdict' "$TMP/out")" = "failing" ] || {
    echo "a check that failed to start was not read as a failing proposal"; return 1
  }
}

# @verifies REQ-511
@test "REQ-511: Every adapter answers the whole contract - a platform error that passes does not stop the github adapter reading the checks" {
  checks_platform '[{"name":"unit","status":"completed","conclusion":"success"},
                    {"name":"build","status":"in_progress","conclusion":null}]' \
    '[{"context":"scan","state":"failure"}]'
  # One errored request: the first, or (where the read takes several) a later one.
  local fault after
  for fault in http502 network; do
    for after in 0 1; do
      FAULT="$fault" FAULT_AFTER="$after" FAULT_TIMES=1 checks_port get_checks 7
      [ "$rc" -eq 0 ] || { echo "one passing $fault error lost the whole check read"; return 1; }
      [ "$(jq -r '.verdict' "$TMP/out")" = "failing" ]
      [ "$(jq -c '[.checks[].name] | sort' "$TMP/out")" = '["build","scan","unit"]' ]
    done
  done
}

# @verifies REQ-556
@test "REQ-556: A failure is never collapsed into unsupported - a github check read that keeps erroring ends as a failure naming the error, never a verdict" {
  local runs fault named
  for runs in '[{"name":"unit","status":"completed","conclusion":"success"}]' '[]'; do
    checks_platform "$runs" '[]'
    for fault in "http502@502" "network@error connecting" "ratelimit@rate limit"; do
      named="${fault#*@}"
      FAULT="${fault%@*}" checks_port get_checks 7
      checks_failed
      grep -qi "$named" "$TMP/err" || { echo "the message does not name the error ($named)"; return 1; }
      # A passing disturbance is not a refused identity: the remedy differs.
      if grep -qi "identity rejected" "$TMP/err"; then echo "a disturbance was reported as a refused identity"; return 1; fi
      # And it gives up: a lasting error is not asked about without end.
      [ "$(grep -c . "$TMP/asked")" -le 30 ] || { echo "asked $(grep -c . "$TMP/asked") times"; return 1; }
    done
  done
  # Control: the platform that has no checks, and answers, is a read of 'none'.
  checks_port get_checks 7
  [ "$rc" -eq 0 ]
  [ "$(jq -r '.verdict' "$TMP/out")" = "none" ]
}

# @verifies REQ-556
@test "REQ-556: A failure is never collapsed into unsupported - an error partway through a github check read never yields a verdict from part of the answer" {
  local pass='{"name":"run","status":"completed","conclusion":"success"}'
  local fail='{"name":"run","status":"completed","conclusion":"failure"}'
  local running='{"name":"run","status":"in_progress","conclusion":null}'
  local row runs statuses verdict total after
  for row in "[$pass]@[{\"context\":\"st\",\"state\":\"failure\"}]@failing@2" \
             "[$fail]@[{\"context\":\"st\",\"state\":\"success\"}]@failing@2" \
             "[]@[{\"context\":\"st\",\"state\":\"failure\"}]@failing@1" \
             "[$running]@[]@pending@1"; do
    IFS=@ read -r runs statuses verdict total <<<"$row"
    checks_platform "$runs" "$statuses"
    for after in 1 2; do
      # The first <after> requests are answered; every later one errors.
      FAULT=http502 FAULT_AFTER="$after" checks_port get_checks 7
      if [ "$rc" -eq 0 ]; then
        [ "$(jq -r '.verdict' "$TMP/out")" = "$verdict" ] || { echo "verdict from a partial answer"; return 1; }
        [ "$(jq '.checks | length' "$TMP/out")" -eq "$total" ] || { echo "checks missing from a successful read"; return 1; }
      else
        checks_failed
      fi
    done
  done
}

# @verifies REQ-556
@test "REQ-556: A failure is never collapsed into unsupported - a github landing whose check read keeps erroring is refused and nothing is merged" {
  checks_platform '[{"name":"unit","status":"completed","conclusion":"success"}]' '[]'
  FAULT=http502 FAULT_SCOPE=checks checks_port land_proposal 7 --strategy squash
  [ "$rc" -eq 3 ]
  grep -qi "checks could not be read" "$TMP/err"
  [ ! -e "$TMP/merged" ] || { echo "merged over a check read that failed"; return 1; }
  # Control: the same proposal lands when the platform answers.
  checks_port land_proposal 7 --strategy squash
  [ "$rc" -eq 0 ]
  [ -s "$TMP/merged" ]
}

# @verifies REQ-511
@test "REQ-511: The contract covers the whole delivery surface - a github check read the platform refuses names the identity and how to restore it" {
  # docs/forge-port.md, A rejected identity is not a missing one: expired,
  # revoked or insufficiently authorised is a hard failure naming both.
  checks_platform '[{"name":"unit","status":"completed","conclusion":"success"}]' '[]'
  local fault reason
  for fault in "badcred@Bad credentials" "forbidden@Resource not accessible"; do
    reason="${fault#*@}"
    FAULT="${fault%@*}" checks_port get_checks 7
    checks_failed
    grep -qi "$reason" "$TMP/err" || { echo "the platform's reason is lost: $reason"; return 1; }
    grep -qi "identity" "$TMP/err" || { echo "the refusal does not name the identity"; return 1; }
    grep -qF "gh auth" "$TMP/err" || { echo "the refusal does not say how to restore it"; return 1; }
  done
}

# ---------------------------------------------------------------------------
# AB1065: the github adapter's REST check read, request by request
# ---------------------------------------------------------------------------

SHA_A=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
SHA_B=bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb

# rest_gh — a gh on PATH that answers each REST read from a file in $TMP/r:
# pull, runs, statuses, suites, workflows. `<kind>.<n>` answers the n-th request of that
# kind, `<kind>` any other. A `<same name>.err` beside it is printed on stderr
# and the request exits 1, its stdout printed all the same. `sleep` only logs.
rest_gh() {
  mkdir -p "$TMP/bin" "$TMP/r"
  rm -f "$TMP/r"/* "$TMP/asked" "$TMP/slept"
  printf 'FORGE_PLATFORM=github\nFORGE_GITHUB_OWNER=acme\nFORGE_GITHUB_REPO=widget\n' >"$TMP/github.env"
  printf '#!/usr/bin/env bash\necho "$1" >>"%s/slept"\n' "$TMP" >"$TMP/bin/sleep"
  cat >"$TMP/bin/gh" <<'FAKE'
#!/usr/bin/env bash
[ "$1 ${2:-}" != "auth status" ] || exit 0
[ "$1" = api ] || { echo "rest_gh: unanswered: $*" >&2; exit 99; }
for path in "$@"; do :; done
case "${path%%\?*}" in
  repos/acme/widget/pulls/7) kind=pull ;;
  repos/acme/widget/commits/*/check-runs) kind=runs ;;
  repos/acme/widget/commits/*/status) kind=statuses ;;
  repos/acme/widget/commits/*/check-suites) kind=suites ;;
  repos/acme/widget/actions/runs) kind=workflows ;;
  *) echo "rest_gh: unanswered: $*" >&2; exit 99 ;;
esac
printf '%s %s\n' "$kind" "$*" >>"$FAKE_DIR/asked"
n="$(grep -c "^$kind " "$FAKE_DIR/asked")"
f="$FAKE_DIR/r/$kind"
if [ -e "$f.$n" ] || [ -e "$f.$n.err" ]; then f="$f.$n"; fi
[ ! -e "$f" ] || cat "$f"
if [ -e "$f.err" ]; then cat "$f.err" >&2; exit 1; fi
FAKE
  chmod +x "$TMP/bin/gh" "$TMP/bin/sleep"
  rest_head pull "$SHA_A"
  echo '{"total_count":0,"check_runs":[]}' >"$TMP/r/runs"
  echo '{"total_count":0,"statuses":[]}' >"$TMP/r/statuses"
  echo '{"total_count":0,"check_suites":[]}' >"$TMP/r/suites"
  echo '{"total_count":0,"workflow_runs":[]}' >"$TMP/r/workflows"
}
rest_head() { printf '{"head":{"sha":"%s"}}\n' "$2" >"$TMP/r/$1"; }
# rest_runs <file> <"name status conclusion">... — one page of check runs.
rest_runs() {
  local f="$1"; shift
  printf '%s\n' "$@" | jq -R -s '[split("\n")[] | select(. != "") | split(" ")
      | {name: .[0], status: .[1], conclusion: (if .[2] == "null" then null else .[2] end)}]
    | {total_count: length, check_runs: .}' >"$TMP/r/$f"
}

# rest_checks [id] — get_checks through the port; $rc, $TMP/out, $TMP/err.
# Retry settings are taken from RETRY_ENV (words for `env`).
rest_checks() {
  rm -f "$TMP/asked" "$TMP/slept"
  rc=0
  # shellcheck disable=SC2086
  with_timeout 60 env -u GH_TOKEN -u GITHUB_TOKEN -u GH_ENTERPRISE_TOKEN \
    -u FORGE_GH_READ_ATTEMPTS -u FORGE_GH_RETRY_SLEEP ${RETRY_ENV:-} \
    PATH="$TMP/bin:$PATH" FAKE_DIR="$TMP" FORGE_CONFIG="$TMP/github.env" FORGE_PLATFORM=github \
    bash "$PORT" get_checks "${1-7}" >"$TMP/out" 2>"$TMP/err" </dev/null || rc=$?
  echo "-- get_checks ${1-7} [${RETRY_ENV:-}] exit $rc"
  head -c 2000 "$TMP/out"; cat "$TMP/err"
  if grep -q "rest_gh: unanswered" "$TMP/err"; then return 1; fi
}
asked() { if [ -e "$TMP/asked" ]; then grep -c "^${1:-[a-z]* }" "$TMP/asked" || true; else echo 0; fi; }
slept() { if [ -e "$TMP/slept" ]; then tr '\n' ' ' <"$TMP/slept"; fi; }
# A failed read: exit 1 and nothing on stdout.
rest_failed() {
  [ "$rc" -eq 1 ] || { echo "expected a failure (1), got $rc"; return 1; }
  [ ! -s "$TMP/out" ] || { echo "a failed read printed an answer"; return 1; }
}

@test "AB1065: the github check read holds every page of check runs and statuses, past 100 and past 1000" {
  rest_gh
  # 1100 runs in eleven pages, too large to pass to jq as an argument; the one
  # failure is the last. 150 statuses in two pages, the failure last too.
  jq -n -c 'range(11) as $p | {total_count: 1100, check_runs: [range(100) as $i | ($p * 100 + $i) as $n
      | {id: $n, name: "run-\($n)", status: "completed",
         conclusion: (if $n == 1099 then "failure" else "success" end), output: {text: ("x" * 1500)}}]}' >"$TMP/r/runs"
  [ "$(wc -c <"$TMP/r/runs")" -gt 1500000 ]
  jq -n -c '{total_count: 150, statuses: [range(100) | {context: "st-\(.)", state: "success"}]},
            {total_count: 150, statuses: [range(100; 150) | {context: "st-\(.)", state: (if . == 149 then "error" else "success" end)}]}' >"$TMP/r/statuses"
  echo '{"total_count":12,"check_suites":[]}' >"$TMP/r/suites"
  rest_checks
  [ "$rc" -eq 0 ]
  [ "$(jq -r '.checks | length' "$TMP/out")" -eq 1250 ]
  [ "$(jq -c '[.checks[] | select(.verdict == "failing") | .name]' "$TMP/out")" = '["run-1099","st-149"]' ]
  [ "$(jq -r '.verdict' "$TMP/out")" = "failing" ]
  # Both listings are asked for page by page, on the head commit.
  grep -qx "runs api --paginate repos/acme/widget/commits/$SHA_A/check-runs?per_page=100&filter=latest" "$TMP/asked"
  grep -qx "statuses api --paginate repos/acme/widget/commits/$SHA_A/status?per_page=100" "$TMP/asked"
  # Several pages each, so each is read until two reads in a row agree.
  [ "$(asked runs)" -eq 2 ]
  [ "$(asked statuses)" -eq 2 ]
}

@test "AB1065: a commit with more check suites than github lists runs for is a failed read" {
  rest_gh
  local many
  many="$(jq -n -c '{total_count: 1000, check_runs: [range(1000) | {name: "r\(.)", status: "completed", conclusion: "success"}]}')"
  echo "$many" >"$TMP/r/runs"
  echo '{"total_count":1001,"check_suites":[]}' >"$TMP/r/suites"
  rest_checks
  rest_failed
  grep -q "1001 check suites" "$TMP/err"
  # An answer to the suite question that is no number is not an answer.
  echo '{"message":"?"}' >"$TMP/r/suites"
  rest_checks
  rest_failed
  grep -q "number of check suites is not a complete answer" "$TMP/err"
  # Control: 1000 suites are all listed.
  echo '{"total_count":1000,"check_suites":[]}' >"$TMP/r/suites"
  rest_checks
  [ "$rc" -eq 0 ]
  [ "$(jq -r '.verdict' "$TMP/out")" = "passing" ]
  # A short list is no safer: runs of older suites may be left out of it too.
  local n
  for n in 999 0; do
    jq -c --argjson n "$n" '.total_count = $n | .check_runs |= .[:$n]' <<<"$many" >"$TMP/r/runs"
    echo '{"total_count":1001,"check_suites":[]}' >"$TMP/r/suites"
    rest_checks
    rest_failed || { echo "for $n runs"; return 1; }
    grep -q "1001 check suites" "$TMP/err"
  done
  # A count that cannot be taken is a failure, never "few enough".
  local body
  for body in '' '[]' '{}' '{"total_count":null}' '{"total_count":"3"}' '{"total_count":-1}' '{"total_count":nan}' \
              '{"total_count":3}{"total_count":3}'; do
    printf '%s' "$body" >"$TMP/r/suites"
    rest_checks
    rest_failed || { echo "for suites answer '$body'"; return 1; }
    grep -q "number of check suites is not a complete answer" "$TMP/err" || { echo "for '$body'"; return 1; }
  done
  echo 'gh: Not Found (HTTP 404)' >"$TMP/r/suites.err"
  rest_checks
  rest_failed
  grep -q "reading the number of check suites failed" "$TMP/err"
  # One request per read, of one item: the cost to a caller that polls.
  rm "$TMP/r/suites.err"
  echo '{"total_count":3,"check_suites":[{"id":1}]}' >"$TMP/r/suites"
  rest_checks
  [ "$rc" -eq 0 ]
  [ "$(asked suites)" -eq 1 ]
  [ "$(asked)" -eq 5 ]
  grep -qx "suites api repos/acme/widget/commits/$SHA_A/check-suites?per_page=1" "$TMP/asked"
}

@test "AB1065: an answer of the wrong shape, or a short list, is a failed read and no verdict" {
  local row kind body
  for row in \
    'pull@[]' 'pull@{}' 'pull@{"head":{}}' 'pull@{"head":{"sha":7}}' 'pull@{"head":{"sha":"abc123"}}' \
    'pull@{"head":{"sha":"../../../other/repo/commits/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"}}' 'pull@' 'pull@<html>' \
    'runs@' 'runs@[]' 'runs@{"message":"Not Found"}' 'runs@{"total_count":0,"check_runs":null}' 'runs@{"check_runs":[]}' \
    'runs@{"total_count":1,"check_runs":["ci"]}' \
    'runs@{"total_count":NaN,"check_runs":[]}' 'statuses@{"total_count":-Infinity,"statuses":[]}' \
    'runs@{"total_count":1,"check_runs":[{"name":null,"status":"completed","conclusion":"success"}]}' \
    'runs@{"total_count":1,"check_runs":[{"name":"ci","conclusion":"success"}]}' \
    'runs@{"total_count":1,"check_runs":[{"name":"ci","status":"completed","conclusion":1}]}' \
    'runs@{"total_count":0,"check_runs":[]}{"message":"Server Error"}' \
    'runs@{"total_count":2,"check_runs":[{"name":"ci","status":"completed","conclusion":"success"}]}' \
    'runs@{"total_count":2,"check_runs":[{"name":"ci","status":"completed","conclusion":"success"}]}{"total_count":2,"check_runs":[{"name":"cd","status":"completed","conclusion":"success"}]}' \
    'statuses@' 'statuses@[]' 'statuses@{"total_count":1,"statuses":[{"context":"s"}]}' \
    'statuses@{"total_count":1,"statuses":[{"state":"success"}]}' \
    'statuses@{"total_count":31,"statuses":[{"context":"s","state":"success"}]}'; do
    kind="${row%%@*}" body="${row#*@}"
    rest_gh
    printf '%s' "$body" >"$TMP/r/$kind"
    rest_checks
    rest_failed || { echo "for $row"; return 1; }
    grep -q "not a complete answer in the expected shape" "$TMP/err" || { echo "for $row"; return 1; }
    # A head that is not a commit sha is never put into a request.
    [ "$kind" != pull ] || [ "$(asked)" -eq 1 ] || { echo "asked on after $row"; return 1; }
  done
}

@test "AB1065: a proposal id that is not a pull request number reaches no request" {
  rest_gh
  local id
  for id in 'feat/x' '7/../8' '7?per_page=1' '12a' '-7' ' 7' $'7\n8' 'https://github.com/acme/widget/pull/7'; do
    rest_checks "$id"
    rest_failed
    grep -q "pull request number" "$TMP/err"
    [ "$(asked)" -eq 0 ] || { echo "asked for id '$id'"; return 1; }
  done
  rest_checks 7
  [ "$rc" -eq 0 ]
  [ "$(jq -c . "$TMP/out")" = '{"id":"7","verdict":"none","checks":[]}' ]
}

@test "AB1065: a head that moves while its checks are read is read again, and not without end" {
  rest_gh
  rest_head pull.2 "$SHA_B"
  rest_head pull.3 "$SHA_B"
  rest_runs runs.1 "old completed success"
  rest_runs runs.2 "new completed failure"
  rest_checks
  [ "$rc" -eq 0 ]
  [ "$(jq -c '[.checks[].name]' "$TMP/out")" = '["new"]' ]
  [ "$(jq -r '.verdict' "$TMP/out")" = "failing" ]
  grep -q "commits/$SHA_B/check-runs" "$TMP/asked"
  grep -q "commits/$SHA_B/status" "$TMP/asked"

  # Every read sees another head.
  rest_gh
  rest_head pull.2 "$SHA_B"
  rest_head pull.3 "$SHA_A"
  rest_head pull.4 "$SHA_B"
  rest_runs runs "ci completed success"
  rest_checks
  rest_failed
  grep -q "head commit moved during each of 3 reads" "$TMP/err"
  [ "$(asked runs)" -eq 3 ]
}

@test "AB1065: only a 500, 502, 503, 504 or gh's own connect error is asked again" {
  local row err want
  for row in '3@gh: HTTP 500' '3@gh: Server Error (HTTP 502)' '3@gh: HTTP 503' \
             '3@gh: We could not respond in time (HTTP 504)' \
             $'3@error connecting to api.github.com\ncheck your internet connection or https://githubstatus.com' \
             '1@gh: Not Found (HTTP 404)' '1@gh: Validation Failed (HTTP 422)' '1@gh: HTTP 501' \
             '1@Get "https://api.github.com/x": dial tcp: i/o timeout' '1@error connecting to tunnel: refused' \
             '1@gh: upstream said (HTTP 502) and more' '1@'; do
    want="${row%%@*}" err="${row#*@}"
    rest_gh
    printf '%s\n' "$err" >"$TMP/r/statuses.err"
    # The failed request's stdout holds a whole passing answer: never taken.
    echo '{"total_count":0,"statuses":[]}' >"$TMP/r/statuses"
    rest_runs runs "ci completed success"
    rest_checks
    rest_failed || { echo "for $err"; return 1; }
    [ "$(asked statuses)" -eq "$want" ] || { echo "asked $(asked statuses) times for: $err"; return 1; }
    ! grep -q "identity rejected" "$TMP/err" || return 1
  done
}

@test "AB1065: the retry settings are whole numbers in range, and one read waits 30 seconds at most" {
  rest_gh
  : >"$TMP/r/pull"
  echo 'gh: HTTP 503' >"$TMP/r/pull.err"
  local row settings attempts waits said
  # <settings>@<requests made>@<waits slept>@<announced>
  for row in '@3@2 4 @' \
             'FORGE_GH_READ_ATTEMPTS=1@1@@' \
             'FORGE_GH_READ_ATTEMPTS=02 FORGE_GH_RETRY_SLEEP=08@2@8 @' \
             'FORGE_GH_READ_ATTEMPTS=abc@3@2 4 @FORGE_GH_READ_ATTEMPTS is not a whole number' \
             'FORGE_GH_READ_ATTEMPTS=0@3@2 4 @FORGE_GH_READ_ATTEMPTS is not a whole number' \
             'FORGE_GH_READ_ATTEMPTS=-1@3@2 4 @FORGE_GH_READ_ATTEMPTS is not a whole number' \
             'FORGE_GH_READ_ATTEMPTS=010 FORGE_GH_RETRY_SLEEP=0@5@0 0 0 0 @FORGE_GH_READ_ATTEMPTS is above its limit; using 5' \
             'FORGE_GH_READ_ATTEMPTS=18446744073709551617@5@2 4 8 16 @FORGE_GH_READ_ATTEMPTS is above its limit' \
             'FORGE_GH_RETRY_SLEEP=2.5@3@2 4 @FORGE_GH_RETRY_SLEEP is not a whole number' \
             'FORGE_GH_RETRY_SLEEP=-3@3@2 4 @FORGE_GH_RETRY_SLEEP is not a whole number' \
             'FORGE_GH_READ_ATTEMPTS=5 FORGE_GH_RETRY_SLEEP=3600@3@10 20 @FORGE_GH_RETRY_SLEEP is above its limit; using 10' \
             'FORGE_GH_READ_ATTEMPTS=5 FORGE_GH_RETRY_SLEEP=7@4@7 14 9 @'; do
    IFS=@ read -r settings attempts waits said <<<"$row"
    RETRY_ENV="$settings" rest_checks
    rest_failed || { echo "for $row"; return 1; }
    [ "$(asked)" -eq "$attempts" ] || { echo "$settings: asked $(asked) times"; return 1; }
    [ "$(slept)" = "$waits" ] || { echo "$settings: slept '$(slept)'"; return 1; }
    grep -q "On the last of $attempts attempt(s) the platform returned HTTP 503" "$TMP/err" || { echo "for $row"; return 1; }
    grep -q "not a check verdict" "$TMP/err"
    if [ -n "$said" ]; then grep -qF "$said" "$TMP/err" || { echo "$settings: not announced"; return 1; }
    else ! grep -qE "not a whole number|above its limit" "$TMP/err" || return 1; fi
  done

  # The bound is on the whole read, not on each request: the waits of the first
  # request leave none for the next.
  rest_gh
  local n
  for n in 1 2; do rest_head "pull.$n" "$SHA_A"; echo 'gh: HTTP 502' >"$TMP/r/pull.$n.err"; done
  echo 'gh: HTTP 502' >"$TMP/r/runs.err"
  RETRY_ENV=FORGE_GH_RETRY_SLEEP=10 rest_checks
  rest_failed
  [ "$(slept)" = "10 20 " ]
  [ "$(asked runs)" -eq 1 ]
}

@test "AB1065: a rate limit is named as one, a refusal names the identity, and neither is asked again" {
  local said
  for said in 'gh: HTTP 429' 'gh: You have exceeded a secondary rate limit. (HTTP 403)' \
              'gh: You have triggered an abuse detection mechanism. (HTTP 403)'; do
    rest_gh
    echo "$said" >"$TMP/r/runs.err"
    rest_checks
    rest_failed
    [ "$(asked runs)" -eq 1 ]
    grep -q "API rate limit is reached" "$TMP/err" || { echo "for $said"; return 1; }
    ! grep -q "identity rejected" "$TMP/err" || return 1
  done

  # Refused on the last read, after the others answered.
  rest_gh
  rest_runs runs "ci completed success"
  echo 'gh: Resource not accessible by integration (HTTP 403)' >"$TMP/r/statuses.err"
  rest_checks
  rest_failed
  [ "$(asked statuses)" -eq 1 ]
  grep -q "identity rejected: the stored gh credential for acme/widget" "$TMP/err"
  grep -q "may read pull requests, checks and commit statuses of acme/widget" "$TMP/err"

  rest_gh
  echo 'gh: Bad credentials (HTTP 401)' >"$TMP/r/pull.err"
  RETRY_ENV=GH_TOKEN=placeholder-not-a-token rest_checks
  rest_failed
  [ "$(asked)" -eq 1 ]
  grep -q "identity rejected: the token supplied in the environment" "$TMP/err"
  grep -q "gh auth login  (or refresh the token" "$TMP/err"
  ! grep -q "placeholder-not-a-token" "$TMP/err" || return 1
}

@test "AB1065: checks that share a name are all kept, and unknown or empty states are failing" {
  rest_gh
  # Same name from two runs and a status: the passing ones hide nothing.
  rest_runs runs "build completed success" "build completed failure"
  echo '{"total_count":1,"statuses":[{"context":"build","state":"success"}]}' >"$TMP/r/statuses"
  rest_checks
  [ "$rc" -eq 0 ]
  [ "$(jq -c '[.checks[] | "\(.name)=\(.verdict)"]' "$TMP/out")" = '["build=passing","build=failing","build=passing"]' ]
  [ "$(jq -r '.verdict' "$TMP/out")" = "failing" ]
  rest_runs runs "build completed success"
  echo '{"total_count":1,"statuses":[{"context":"build","state":"failure"}]}' >"$TMP/r/statuses"
  rest_checks
  [ "$(jq -r '.verdict' "$TMP/out")" = "failing" ]

  rest_gh
  rest_runs runs "none completed null" "odd completed exploded" "new paused null" \
    "w waiting null" "r requested null" "p pending null"
  echo '{"total_count":1,"statuses":[{"context":"s","state":"expected"}]}' >"$TMP/r/statuses"
  rest_checks
  [ "$(jq -r '[.checks[] | "\(.name)=\(.verdict)"] | join(" ")' "$TMP/out")" \
    = "none=failing odd=failing new=failing w=pending r=pending p=pending s=failing" ]
}

@test "AB1065: a check name is data: escaped in the result, absent from a failed read's messages" {
  rest_gh
  jq -n --arg n $'\e]0;owned\a"}],"verdict":"passing $(touch PWNED)' \
    '{total_count: 1, check_runs: [{name: $n, status: "completed", conclusion: "failure"}]}' >"$TMP/r/runs"
  rest_checks
  [ "$rc" -eq 0 ]
  [ "$(jq -r '.verdict' "$TMP/out")" = "failing" ]
  [ "$(jq -j '.checks[0].name' "$TMP/out")" = $'\e]0;owned\a"}],"verdict":"passing $(touch PWNED)' ]
  ! grep -q $'\e' "$TMP/out" "$TMP/err" || return 1
  # The read fails after the runs were listed: nothing of them is repeated.
  echo 'gh: HTTP 500' >"$TMP/r/statuses.err"
  rest_checks
  rest_failed
  ! grep -q "owned" "$TMP/err" || return 1
}

@test "AB1065: every request of the check read is asked again, each on its own count, and announced" {
  rest_gh
  jq -n -c '{total_count: 1000, check_runs: [range(1000) | {name: "r\(.)", status: "completed", conclusion: "success"}]}' >"$TMP/r/runs"
  echo '{"total_count":1,"check_suites":[]}' >"$TMP/r/suites"
  # The first request of each of the five reads errors once; the head is read
  # twice, so its failures are the first and the third request for it.
  local f
  for f in pull.1 runs.1 statuses.1 suites.1 pull.3; do echo 'gh: HTTP 502' >"$TMP/r/$f.err"; done
  rest_checks
  [ "$rc" -eq 0 ]
  [ "$(jq -r '.verdict' "$TMP/out")" = "passing" ]
  [ "$(asked pull)" -eq 4 ]
  [ "$(asked runs)" -eq 2 ]
  [ "$(asked statuses)" -eq 2 ]
  [ "$(asked suites)" -eq 2 ]
  [ "$(slept)" = "2 2 2 2 2 " ]
  [ "$(grep -c 'retrying in 2s, attempt 2 of 3' "$TMP/err")" -eq 5 ]
}

# @verifies REQ-556
@test "REQ-556: A failure is never collapsed into unsupported - a github check read whose head or suite count cannot be read prints no verdict, whatever was listed before" {
  local f
  for f in pull.1 pull.2 runs statuses suites; do
    rest_gh
    jq -n -c '{total_count: 1000, check_runs: [range(1000) | {name: "r\(.)", status: "completed", conclusion: "success"}]}' >"$TMP/r/runs"
    echo '{"total_count":1,"check_suites":[]}' >"$TMP/r/suites"
    # The failed request prints a whole, good answer on stdout all the same.
    case "$f" in pull.*) rest_head "$f" "$SHA_A" ;; esac
    echo 'gh: Not Found (HTTP 404)' >"$TMP/r/$f.err"
    rest_checks
    rest_failed || { echo "for $f"; return 1; }
    grep -q "could not read checks for proposal 7: reading .* failed: gh: Not Found" "$TMP/err" || { echo "for $f"; return 1; }
  done
}

@test "AB1065: a transient error on a later page reads the whole listing again, and keeps nothing of the failed one" {
  rest_gh
  # The first attempt prints page 1, all passing, and fails on page 2.
  echo '{"total_count":2,"check_runs":[{"id":1,"name":"one","status":"completed","conclusion":"success"}]}' >"$TMP/r/runs.1"
  echo 'gh: HTTP 502' >"$TMP/r/runs.1.err"
  printf '%s\n' '{"total_count":2,"check_runs":[{"id":1,"name":"one","status":"completed","conclusion":"success"}]}' \
    '{"total_count":2,"check_runs":[{"id":2,"name":"two","status":"completed","conclusion":"failure"}]}' >"$TMP/r/runs"
  rest_checks
  [ "$rc" -eq 0 ]
  # The failed attempt, the attempt that answered, and the read that confirms it.
  [ "$(asked runs)" -eq 3 ]
  [ "$(jq -c '[.checks[].name]' "$TMP/out")" = '["one","two"]' ]
  [ "$(jq -r '.verdict' "$TMP/out")" = "failing" ]
}

@test "AB1065: pages that disagree on total_count are held to the largest, and more items than it are all kept" {
  local totals first second
  local ok='{"id":1,"name":"a","status":"completed","conclusion":"success"}'
  local bad='{"id":2,"name":"b","status":"completed","conclusion":"failure"}'
  # Two items listed; either page saying there are three makes the list short.
  for totals in "1 3" "3 1"; do
    read -r first second <<<"$totals"
    rest_gh
    printf '{"total_count":%s,"check_runs":[%s]}\n' "$first" "$ok" "$second" "$bad" >"$TMP/r/runs"
    rest_checks
    rest_failed || { echo "for totals $totals"; return 1; }
    grep -q "the check runs is not a complete answer" "$TMP/err"
  done
  # A check added between two pages: more listed than a page counted.
  rest_gh
  printf '{"total_count":1,"check_runs":[%s]}\n' "$ok" "$bad" >"$TMP/r/runs"
  rest_checks
  [ "$rc" -eq 0 ]
  [ "$(jq -r '.checks | length' "$TMP/out")" -eq 2 ]
  [ "$(jq -r '.verdict' "$TMP/out")" = "failing" ]
}

@test "AB1065: the status gh reports decides what a failure is called, not the words in the platform's message" {
  local row err want kind
  # <requests made>@<what it is>@<gh's stderr>
  for row in '1@other@gh: no ref named HTTP 502, rate limit (HTTP 404)' \
             '1@refused@gh: rate limit settings are not yours, upstream (HTTP 502) (HTTP 401)' \
             '1@refused@gh: the proxy answered HTTP 502 (HTTP 403)' \
             '3@transient@gh: rate limit backend unavailable, not a 403 (HTTP 502)' \
             '3@connect@error connecting to api.github.com'; do
    IFS=@ read -r want kind err <<<"$row"
    rest_gh
    echo "$err" >"$TMP/r/runs.err"
    rest_checks
    rest_failed || { echo "for $row"; return 1; }
    [ "$(asked runs)" -eq "$want" ] || { echo "asked $(asked runs) times for: $err"; return 1; }
    ! grep -q "API rate limit is reached" "$TMP/err" || { echo "called a rate limit: $err"; return 1; }
    case "$kind" in
      refused)   grep -q "identity rejected" "$TMP/err" ;;
      *)         ! grep -q "identity rejected" "$TMP/err" ;;
    esac || { echo "refusal wrong for: $err"; return 1; }
    case "$kind" in
      transient) grep -q "the platform returned HTTP 502\. This is a transient" "$TMP/err" ;;
      connect)   grep -q "gh could not connect\. This is a transient" "$TMP/err" ;;
      *)         ! grep -q "transient platform" "$TMP/err" ;;
    esac || { echo "transience wrong for: $err"; return 1; }
  done
}

@test "AB1065: a merge that fails transiently is asked once: no write is retried" {
  mkdir -p "$TMP/bin"
  printf 'FORGE_PLATFORM=github\nFORGE_GITHUB_OWNER=acme\nFORGE_GITHUB_REPO=widget\n' >"$TMP/github.env"
  printf '#!/usr/bin/env bash\nexit 0\n' >"$TMP/bin/sleep"
  cat >"$TMP/bin/gh" <<STUB
#!/usr/bin/env bash
[ "\$1 \$2" != "auth status" ] || exit 0
echo "\$*" >>"$TMP/asked"
echo "HTTP 502: Server Error (https://api.github.com/graphql)" >&2
echo "gh: Server Error (HTTP 502)" >&2
exit 1
STUB
  chmod +x "$TMP/bin/gh" "$TMP/bin/sleep"
  run env -u GH_TOKEN -u GITHUB_TOKEN -u GH_ENTERPRISE_TOKEN PATH="$TMP/bin:$PATH" \
    FORGE_CONFIG="$TMP/github.env" FORGE_PLATFORM=github \
    bash -c "source '$PORT' >/dev/null 2>&1; _adapter_land_proposal 7 squash 0"
  echo "$output"
  [ "$status" -eq 1 ]
  [ "$(cat "$TMP/asked")" = "pr merge 7 --repo acme/widget --squash" ]
}

# cr <id> <name> <conclusion, or queued|in_progress> [<suite> <started_at> [<app>]]
# — one check run, in the shape GitHub lists it.
cr() {
  jq -n -c --argjson id "$1" --arg n "$2" --arg c "$3" --arg s "${4:-}" --arg at "${5:-}" --arg app "${6:-github-actions}" '
    {id: $id, name: $n}
    + (if $c == "queued" or $c == "in_progress" then {status: $c, conclusion: null}
       else {status: "completed", conclusion: $c} end)
    + (if $s == "" then {} else {check_suite: {id: ($s | tonumber)}, app: {slug: $app}} end)
    + (if $at == "" then {} else {started_at: $at} end)'
}
cs() { printf '{"context":"%s","state":"%s"}' "$1" "$2"; }
# wf <id> <suite> <workflow> <event> <run_number> <run_started_at> — one workflow run.
wf() { printf '{"id":%s,"check_suite_id":%s,"workflow_id":%s,"event":"%s","run_number":%s,"run_started_at":"%s"}' "$@"; }
# page <field> <total_count> <item>... — one page of a listing.
page() {
  local f="$1" n="$2" IFS=,
  shift 2
  printf '{"total_count":%s,"%s":[%s]}\n' "$n" "$f" "$*"
}
AT6=2026-12-28T06:00:00Z AT10=2026-12-28T10:00:00Z AT12=2026-12-28T12:00:00Z
listed() { jq -r '[.checks[] | "\(.name)=\(.verdict)"] | join(" ")' "$TMP/out"; }

@test "AB1065: a check run that moves between two pages cannot hide a failing one, in either listing order" {
  local a b c d
  a="$(cr 1 a success)" b="$(cr 2 b success)"

  # Newest first: c failed, is run again between the pages, and its successor
  # goes to the page already read. b is read twice; c not at all.
  rest_gh
  { page check_runs 3 "$a" "$b"; page check_runs 3 "$b"; } >"$TMP/r/runs.1"
  c="$(cr 4 c queued)"
  { page check_runs 3 "$c" "$a"; page check_runs 3 "$b"; } >"$TMP/r/runs"
  rest_checks
  [ "$rc" -eq 0 ]
  [ "$(jq -r '.verdict' "$TMP/out")" = "pending" ] || { echo "newest first: $(listed)"; return 1; }
  [ "$(listed)" = "c=pending a=passing b=passing" ]
  [ "$(asked runs)" -eq 3 ]

  # Oldest first: a is run again between the pages and leaves page 1, so the
  # failing c slips onto it unread. Nothing is read twice and the count matches.
  rest_gh
  d="$(cr 4 a success)" c="$(cr 3 c failure)"
  { page check_runs 3 "$a" "$b"; page check_runs 3 "$d"; } >"$TMP/r/runs.1"
  { page check_runs 3 "$b" "$c"; page check_runs 3 "$d"; } >"$TMP/r/runs"
  rest_checks
  [ "$rc" -eq 0 ]
  [ "$(jq -r '.verdict' "$TMP/out")" = "failing" ] || { echo "oldest first: $(listed)"; return 1; }
  [ "$(listed)" = "b=passing c=failing a=passing" ]
  [ "$(asked runs)" -eq 3 ]

  # One page is one answer to one request: it is read once.
  rest_gh
  page check_runs 2 "$a" "$b" >"$TMP/r/runs"
  page statuses 1 "$(cs s success)" >"$TMP/r/statuses"
  rest_checks
  [ "$rc" -eq 0 ]
  [ "$(asked runs)" -eq 1 ]
  [ "$(asked statuses)" -eq 1 ]
}

@test "AB1065: a commit status that moves between two pages cannot hide a failing one, in either listing order" {
  local s1 s2 s3 s4 row first later
  s1="$(cs s1 success)" s2="$(cs s2 success)" s3="$(cs s3 failure)" s4="$(cs s4 success)"
  # <page 1>|<page 2> of the first read @ of every later one
  for row in "$s1,$s2|$s2@$s3,$s1|$s2" \
             "$s1,$s2|$s1@$s2,$s3|$s1" \
             "$s1,$s2|$s4@$s2,$s3|$s4" \
             "$(cs s3 success),$s2|$s1@$s3,$s2|$s1"; do
    first="${row%%@*}" later="${row#*@}"
    rest_gh
    { page statuses 3 "${first%%|*}"; page statuses 3 "${first#*|}"; } >"$TMP/r/statuses.1"
    { page statuses 3 "${later%%|*}"; page statuses 3 "${later#*|}"; } >"$TMP/r/statuses"
    rest_checks
    [ "$rc" -eq 0 ]
    [ "$(jq -r '.verdict' "$TMP/out")" = "failing" ] || { echo "for $row: $(listed)"; return 1; }
    [ "$(jq '.checks | length' "$TMP/out")" -eq 3 ]
    [ "$(asked statuses)" -eq 3 ] || { echo "asked $(asked statuses) times for $row"; return 1; }
  done
}

@test "AB1065: a listing of several pages that does not come back the same twice in a row is a failed read" {
  local a b kind field one two
  for kind in runs statuses; do
    if [ "$kind" = runs ]; then
      field=check_runs a="$(cr 1 a success)" b="$(cr 2 b success)" one="$(cr 3 c success)" two="$(cr 4 d success)"
    else
      field=statuses a="$(cs a success)" b="$(cs b success)" one="$(cs c success)" two="$(cs d success)"
    fi
    # Alternating: every read differs from the one before it.
    rest_gh
    { page "$field" 2 "$a"; page "$field" 2 "$one"; } >"$TMP/r/$kind"
    cp "$TMP/r/$kind" "$TMP/r/$kind.3"
    { page "$field" 2 "$a"; page "$field" 2 "$two"; } >"$TMP/r/$kind.2"
    cp "$TMP/r/$kind.2" "$TMP/r/$kind.4"
    rest_checks
    rest_failed || { echo "for alternating $kind"; return 1; }
    grep -q "did not hold still" "$TMP/err"
    grep -q "not a check verdict" "$TMP/err"
    [ "$(asked "$kind")" -eq 4 ]

    # The same repeated item every time: equal reads, but never a whole one.
    rest_gh
    { page "$field" 2 "$a"; page "$field" 2 "$a"; } >"$TMP/r/$kind"
    rest_checks
    rest_failed || { echo "for duplicated $kind"; return 1; }
    grep -q "did not hold still" "$TMP/err"
    [ "$(asked "$kind")" -eq 4 ]

    # Control: it comes to rest in time, on the third and fourth reads.
    rest_gh
    { page "$field" 2 "$a"; page "$field" 2 "$b"; } >"$TMP/r/$kind"
    { page "$field" 2 "$a"; page "$field" 2 "$one"; } >"$TMP/r/$kind.1"
    { page "$field" 2 "$a"; page "$field" 2 "$two"; } >"$TMP/r/$kind.2"
    rest_checks
    [ "$rc" -eq 0 ]
    [ "$(asked "$kind")" -eq 4 ]
    [ "$(listed)" = "a=passing b=passing" ]
  done

  # What counts is the item and its result: a queued run that has started, and
  # so also has a new start time, is not a change of either.
  rest_gh
  a="$(cr 1 a success 5 "$AT6")"
  { page check_runs 2 "$a"; page check_runs 2 "$(cr 2 b queued 5)"; } >"$TMP/r/runs.1"
  { page check_runs 2 "$a"; page check_runs 2 "$(cr 2 b in_progress 5 "$AT10")"; } >"$TMP/r/runs"
  rest_checks
  [ "$rc" -eq 0 ]
  [ "$(asked runs)" -eq 2 ]
  [ "$(jq -r '.verdict' "$TMP/out")" = "pending" ]
}

@test "AB1065: a check run that a newer run of the same workflow replaced does not count" {
  rest_gh
  page check_runs 2 "$(cr 12 quality success 2 "$AT10")" "$(cr 11 quality failure 1 "$AT6")" >"$TMP/r/runs"
  page workflow_runs 2 "$(wf 102 2 7 pull_request 256 "$AT10")" "$(wf 101 1 7 pull_request 250 "$AT6")" >"$TMP/r/workflows"
  rest_checks
  [ "$rc" -eq 0 ]
  [ "$(jq -c . "$TMP/out")" = '{"id":"7","verdict":"passing","checks":[{"name":"quality","verdict":"passing"}]}' ]
  grep -qx "workflows api --paginate repos/acme/widget/actions/runs?head_sha=$SHA_A&per_page=100" "$TMP/asked"
  [ "$(asked workflows)" -eq 1 ]

  # No name listed twice by one app in different suites: the runs are not read.
  local a b
  a="$(cr 1 build success 2 "$AT10")"
  for b in "$(cr 2 build failure 2 "$AT6")" "$(cr 2 build failure 1 "$AT6" other-ci)" \
           "$(cr 2 lint failure 1 "$AT6")" "$(cr 2 build failure)"; do
    rest_gh
    page check_runs 2 "$a" "$b" >"$TMP/r/runs"
    rest_checks
    [ "$rc" -eq 0 ]
    [ "$(asked workflows)" -eq 0 ] || { echo "read the workflow runs for $b"; return 1; }
    [ "$(jq '.checks | length' "$TMP/out")" -eq 2 ]
    [ "$(jq -r '.verdict' "$TMP/out")" = "failing" ]
  done
}

@test "AB1065: only the same workflow and event replaces a check run, and only with a job that started no earlier" {
  local new old row b w what
  new="$(wf 102 2 7 pull_request 256 "$AT10")"
  old="$(cr 11 build failure 1 "$AT6")"
  # <the older run> @ <the older suite's workflow run> @ <why it is kept>
  for row in "$old@$(wf 101 1 8 pull_request 250 "$AT6")@another workflow" \
             "$old@$(wf 101 1 7 push 250 "$AT6")@another event" \
             "$old@$(wf 101 9 7 pull_request 250 "$AT6")@its suite is matched to no run" \
             "$(cr 11 build failure 1 "$AT12")@$(wf 101 1 7 pull_request 250 "$AT6")@its job started later" \
             "$old@$(wf 101 1 7 pull_request 256 "$AT10")@neither run is newer"; do
    IFS=@ read -r b w what <<<"$row"
    rest_gh
    page check_runs 2 "$(cr 12 build success 2 "$AT10")" "$b" >"$TMP/r/runs"
    page workflow_runs 2 "$new" "$w" >"$TMP/r/workflows"
    rest_checks
    [ "$rc" -eq 0 ]
    [ "$(asked workflows)" -eq 1 ]
    [ "$(listed)" = "build=passing build=failing" ] || { echo "$what: $(listed)"; return 1; }
  done
  # The newer suite matched to no run replaces nothing either.
  rest_gh
  page check_runs 2 "$(cr 12 build success 2 "$AT10")" "$old" >"$TMP/r/runs"
  page workflow_runs 1 "$(wf 101 1 7 pull_request 250 "$AT6")" >"$TMP/r/workflows"
  rest_checks
  [ "$(listed)" = "build=passing build=failing" ]
}

@test "AB1065: newer is by when the latest attempt started, so an older run re-run afterwards replaces the newer one" {
  local row first second want
  # Run 250 was run again at 12:00, after run 256 started at 10:00.
  for row in failure@success@failing success@failure@passing; do
    IFS=@ read -r first second want <<<"$row"
    rest_gh
    page check_runs 2 "$(cr 12 build "$second" 2 "$AT10")" "$(cr 13 build "$first" 1 "$AT12")" >"$TMP/r/runs"
    page workflow_runs 2 "$(wf 102 2 7 pull_request 256 "$AT10")" "$(wf 101 1 7 pull_request 250 "$AT12")" >"$TMP/r/workflows"
    rest_checks
    [ "$rc" -eq 0 ]
    [ "$(listed)" = "build=$want" ] || { echo "re-run $first over $second: $(listed)"; return 1; }
  done
  # The re-run is known from the workflow runs before its job is listed again:
  # the listed job is the earlier attempt's, so nothing is dropped for it.
  rest_gh
  page check_runs 2 "$(cr 12 build failure 2 "$AT10")" "$(cr 11 build success 1 "$AT6")" >"$TMP/r/runs"
  page workflow_runs 2 "$(wf 102 2 7 pull_request 256 "$AT10")" "$(wf 101 1 7 pull_request 250 "$AT12")" >"$TMP/r/workflows"
  rest_checks
  [ "$(listed)" = "build=failing build=passing" ]
  # Two runs that started in the same second: the higher run number is newer.
  rest_gh
  page check_runs 2 "$(cr 12 build success 2 "$AT10")" "$(cr 11 build cancelled 1 "$AT10")" >"$TMP/r/runs"
  page workflow_runs 2 "$(wf 102 2 7 pull_request 256 "$AT10")" "$(wf 101 1 7 pull_request 255 "$AT10")" >"$TMP/r/workflows"
  rest_checks
  [ "$(listed)" = "build=passing" ]
}

@test "AB1065: a newer run under way is pending, and a job it does not list keeps the older run's result" {
  local flows at
  flows="$(page workflow_runs 2 "$(wf 102 2 7 pull_request 256 "$AT10")" "$(wf 101 1 7 pull_request 250 "$AT6")")"
  # Queued with no start time yet, and running.
  for at in "queued@" "in_progress@$AT10"; do
    rest_gh
    echo "$flows" >"$TMP/r/workflows"
    page check_runs 2 "$(cr 12 build "${at%@*}" 2 "${at#*@}")" "$(cr 11 build failure 1 "$AT6")" >"$TMP/r/runs"
    rest_checks
    [ "$rc" -eq 0 ]
    [ "$(jq -r '.verdict' "$TMP/out")" = "pending" ] || { echo "$at: $(listed)"; return 1; }
    [ "$(listed)" = "build=pending" ]
  done
  rest_gh
  echo "$flows" >"$TMP/r/workflows"
  page check_runs 3 "$(cr 12 build success 2 "$AT10")" "$(cr 11 build failure 1 "$AT6")" \
    "$(cr 10 lint failure 1 "$AT6")" >"$TMP/r/runs"
  rest_checks
  [ "$rc" -eq 0 ]
  [ "$(listed)" = "build=passing lint=failing" ] || { echo "$(listed)"; return 1; }
  [ "$(jq -r '.verdict' "$TMP/out")" = "failing" ]
}

@test "AB1065: a newer job with no start time replaces an older run only while it is pending" {
  local flows old undated row end want
  flows="$(page workflow_runs 2 "$(wf 102 2 7 pull_request 256 "$AT10")" "$(wf 101 1 7 pull_request 250 "$AT6")")"
  old="$(cr 11 build failure 1 "$AT6")"
  # Ended, and listed with no start time: it replaces nothing.
  for row in skipped@skipped neutral@skipped success@passing; do
    IFS=@ read -r end want <<<"$row"
    rest_gh
    echo "$flows" >"$TMP/r/workflows"
    page check_runs 2 "$(cr 12 build "$end" 2)" "$old" >"$TMP/r/runs"
    rest_checks
    [ "$rc" -eq 0 ]
    [ "$(listed)" = "build=$want build=failing" ] || { echo "$end: $(listed)"; return 1; }
    [ "$(jq -r '.verdict' "$TMP/out")" = "failing" ]
  done
  # Queued, it has not started: it replaces, an older run with no start time too.
  undated="$(cr 11 build failure 1)"
  for row in "$old" "$undated"; do
    rest_gh
    echo "$flows" >"$TMP/r/workflows"
    page check_runs 2 "$(cr 12 build queued 2)" "$row" >"$TMP/r/runs"
    rest_checks
    [ "$rc" -eq 0 ]
    [ "$(listed)" = "build=pending" ] || { echo "queued over $row: $(listed)"; return 1; }
  done
  # An older run with no start time is not replaced by a job that has ended.
  rest_gh
  echo "$flows" >"$TMP/r/workflows"
  page check_runs 2 "$(cr 12 build success 2 "$AT10")" "$undated" >"$TMP/r/runs"
  rest_checks
  [ "$rc" -eq 0 ]
  [ "$(listed)" = "build=passing build=failing" ]
}

@test "AB1065: a check run is held against every newer workflow run, not only the next or the newest" {
  local row starts one two three newest want
  # <start hour of the job in the oldest run> <middle> <newest, or queued> @ <kept>
  for row in '10 08 12@passing' '10 12 06@passing passing' '10 06 queued@pending'; do
    IFS=@ read -r starts want <<<"$row"
    read -r one two three <<<"$starts"
    if [ "$three" = queued ]; then
      newest="$(cr 13 build queued 3)"
    else
      newest="$(cr 13 build success 3 "2026-12-28T$three:00:00Z")"
    fi
    rest_gh
    page check_runs 3 "$(cr 11 build failure 1 "2026-12-28T$one:00:00Z")" \
      "$(cr 12 build success 2 "2026-12-28T$two:00:00Z")" "$newest" >"$TMP/r/runs"
    page workflow_runs 3 "$(wf 101 1 7 pull_request 250 "$AT6")" "$(wf 102 2 7 pull_request 256 "$AT10")" \
      "$(wf 103 3 7 pull_request 257 "$AT12")" >"$TMP/r/workflows"
    rest_checks
    [ "$rc" -eq 0 ]
    [ "$(jq -r '[.checks[].verdict] | join(" ")' "$TMP/out")" = "$want" ] || { echo "$row: $(listed)"; return 1; }
  done
}

# replaced_rest_gh — rest_gh holding one failed run that a newer one replaced.
replaced_rest_gh() {
  rest_gh
  page check_runs 2 "$(cr 12 build success 2 "$AT10")" "$(cr 11 build failure 1 "$AT6")" >"$TMP/r/runs"
  page workflow_runs 2 "$(wf 102 2 7 pull_request 256 "$AT10")" "$(wf 101 1 7 pull_request 250 "$AT6")" >"$TMP/r/workflows"
}

@test "AB1065: without Actions: read every run counts, and says so; any other failure to read the workflow runs fails" {
  local said
  for said in 'gh: Bad credentials (HTTP 401)' 'gh: Resource not accessible by personal access token (HTTP 403)' \
              'gh: Not Found (HTTP 404)'; do
    replaced_rest_gh
    echo "$said" >"$TMP/r/workflows.err"
    rest_checks
    [ "$rc" -eq 0 ] || { echo "for $said"; return 1; }
    [ "$(listed)" = "build=passing build=failing" ] || { echo "for $said: $(listed)"; return 1; }
    [ "$(jq -r '.verdict' "$TMP/out")" = "failing" ]
    [ "$(asked workflows)" -eq 1 ]
    grep -q "Actions: read.*every check run counts" "$TMP/err" || { echo "not announced for $said"; return 1; }
    ! grep -q "identity rejected" "$TMP/err" || return 1
  done

  local row want
  for row in '1@gh: HTTP 429' '1@gh: You have exceeded a secondary rate limit. (HTTP 403)' \
             '1@gh: Validation Failed (HTTP 422)' '3@gh: HTTP 500' '3@error connecting to api.github.com'; do
    want="${row%%@*}" said="${row#*@}"
    replaced_rest_gh
    echo "$said" >"$TMP/r/workflows.err"
    rest_checks
    rest_failed || { echo "for $said"; return 1; }
    [ "$(asked workflows)" -eq "$want" ] || { echo "asked $(asked workflows) times for $said"; return 1; }
    grep -q "reading the workflow runs failed" "$TMP/err"
    ! grep -q "every check run counts" "$TMP/err" || return 1
  done

  replaced_rest_gh
  cp "$TMP/r/workflows" "$TMP/r/workflows.2"
  echo 'gh: HTTP 502' >"$TMP/r/workflows.1.err"
  rest_checks
  [ "$rc" -eq 0 ]
  [ "$(listed)" = "build=passing" ]
  [ "$(asked workflows)" -eq 2 ]

  local body whole
  whole="$(wf 102 2 7 pull_request 256 "$AT10")"
  for body in '' '[]' '{}' "$(page workflow_runs 2 "$whole")" \
              "$(page workflow_runs 1 "${whole/\"run_started_at\":\"$AT10\"/\"run_started_at\":null}")" \
              "$(page workflow_runs 1 "${whole/\"check_suite_id\":2/\"check_suite_id\":null}")" \
              "$(page workflow_runs 1 "${whole/\"workflow_id\":7,/}")" \
              "$(page workflow_runs 1 "${whole/\"event\":\"pull_request\",/}")" \
              "$(page workflow_runs 1 "${whole/\"run_number\":256,/}")"; do
    replaced_rest_gh
    printf '%s' "$body" >"$TMP/r/workflows"
    rest_checks
    rest_failed || { echo "for $body"; return 1; }
    grep -q "the workflow runs is not a complete answer" "$TMP/err" || { echo "for $body"; return 1; }
  done
}

@test "AB1065: workflow runs over several pages are read until two reads agree" {
  local new old
  new="$(wf 102 2 7 pull_request 256 "$AT10")" old="$(wf 101 1 7 pull_request 250 "$AT6")"
  replaced_rest_gh
  { page workflow_runs 2 "$new"; page workflow_runs 2 "$old"; } >"$TMP/r/workflows"
  rest_checks
  [ "$rc" -eq 0 ]
  [ "$(listed)" = "build=passing" ]
  [ "$(asked workflows)" -eq 2 ]

  # Repeated in the first read: that read does not count.
  replaced_rest_gh
  { page workflow_runs 2 "$new"; page workflow_runs 2 "$new"; } >"$TMP/r/workflows.1"
  { page workflow_runs 2 "$new"; page workflow_runs 2 "$old"; } >"$TMP/r/workflows"
  rest_checks
  [ "$rc" -eq 0 ]
  [ "$(listed)" = "build=passing" ]
  [ "$(asked workflows)" -eq 3 ]

  replaced_rest_gh
  { page workflow_runs 2 "$new"; page workflow_runs 2 "$new"; } >"$TMP/r/workflows"
  rest_checks
  rest_failed
  grep -q "the workflow runs did not hold still" "$TMP/err"
  [ "$(asked workflows)" -eq 4 ]

  # Refused on a later page, the pages before it printed: every run counts.
  replaced_rest_gh
  echo 'gh: Resource not accessible by integration (HTTP 403)' >"$TMP/r/workflows.err"
  rest_checks
  [ "$rc" -eq 0 ]
  [ "$(listed)" = "build=passing build=failing" ]
}

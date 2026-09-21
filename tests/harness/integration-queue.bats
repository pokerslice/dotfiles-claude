#!/usr/bin/env bats
# @verifies REQ-512
#
# The integration queue (scripts/forge/queue.sh) — REQ-512 / AB#516.
#
# Everything here runs against the reference forge adapter (scripts/forge/mock.sh):
# offline, no credentials, no live code host. Mode selection is exercised over
# CAPABILITY FIXTURES on that simulated platform, never by asking a real vendor
# what it supports.
#
# ---------------------------------------------------------------------------
# WHY THE ARITHMETIC IS THE EVIDENCE
# ---------------------------------------------------------------------------
# "Batching saves gate runs" and "serialized is merely more expensive" are
# claims about a COUNT, so they are asserted as a count. The stub gate appends
# one line per execution to a log the queue never reads, so the assertion is
# independent of the queue's own bookkeeping: a queue that batched in its
# reports but serialized underneath would still write N lines, and these tests
# would still fail. That is exactly the deliberately-broken implementation the
# falsifying run in this story's report was made against.
#
# The stub gate also records the base tip it was handed. That is what makes
# "the gates ran against what will actually merge" checkable rather than
# assertable-by-assertion: the reference platform moves a branch's tip when
# something merges into it, so in serialized mode the tips the gate sees must
# ADVANCE, and a queue that re-used one stale result would show a repeat.

setup() {
  REPO="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
  PORT="${REPO}/scripts/forge/port.sh"
  QUEUE="${REPO}/scripts/forge/queue.sh"
  TMP="$(mktemp -d)"

  # A knob leaked in from the invoking shell turns these assertions vacuous.
  unset FORGE_DRY_RUN FORGE_MOCK_NO_IDENTITY FORGE_MOCK_IDENTITY_REJECTED
  unset FORGE_MOCK_AUTH_CAPABILITY FORGE_QUEUE_BATCHING FORGE_QUEUE_MAX_BATCH
  unset FORGE_QUEUE_STRATEGY FORGE_QUEUE_MAX_ROUNDS

  printf 'FORGE_PLATFORM=mock\n' >"$TMP/forge.env"
  export FORGE_CONFIG="$TMP/forge.env"
  export FORGE_PLATFORM=mock
  export FORGE_MOCK_STATE="$TMP/state.json"
  export FORGE_QUEUE_STATE="$TMP/queue.json"

  GATE_LOG="$TMP/gate.log"; export GATE_LOG
  STATUS_LOG="$TMP/status.log"; export STATUS_LOG
  : >"$GATE_LOG"
  : >"$STATUS_LOG"

  write_stubs
  export FORGE_QUEUE_BASE_TIP="$TMP/tip.sh"
  export FORGE_QUEUE_MERGE_BUILDER="$TMP/build.sh"
  export FORGE_QUEUE_GATE="$TMP/gate.sh"
}

teardown() {
  [ -n "${TMP:-}" ] && rm -rf "$TMP"
  true
}

# --- stubs -------------------------------------------------------------------
#
# Three seams, each replacing something the queue delegates rather than owns:
#
#   tip.sh    — "what does the base point at now": the simulated platform's
#               branch tip, which its land operation advances.
#   build.sh  — "materialise the prospective merged result": the reference
#               platform has no object store, so the tree is a marker
#               directory. The REAL git builder is exercised separately, at the
#               bottom of this file, against a real repository.
#   gate.sh   — the COUNTING STUB GATE. One line per execution, plus the unit
#               and base tip it saw. POISON names ids it must fail for;
#               POISON_INTERACTION makes it fail for any unit larger than one,
#               which is a failure with no single offender.

write_stubs() {
  cat >"$TMP/tip.sh" <<'EOF'
#!/usr/bin/env bash
jq -r --arg b "$1" '.branch_tips[$b] // "none"' "$FORGE_MOCK_STATE"
EOF

  cat >"$TMP/build.sh" <<'EOF'
#!/usr/bin/env bash
work="$1"; shift
base="$1"; shift
mkdir -p "$work/tree"
printf '%s\n' "$base $*" >"$work/tree/UNIT"
printf '%s\n' "$work/tree"
EOF

  cat >"$TMP/gate.sh" <<'EOF'
#!/usr/bin/env bash
printf '%s|%s|%s\n' "$FORGE_QUEUE_UNIT" "$FORGE_QUEUE_BASE" "$FORGE_QUEUE_GATED_TIP" >>"$GATE_LOG"
if [ -n "${STATUS_PROBE:-}" ]; then
  bash "$STATUS_PROBE" status >>"$STATUS_LOG" 2>/dev/null || true
fi
if [ -n "${ADVANCE_ONCE:-}" ] && [ ! -f "$ADVANCE_ONCE" ]; then
  : >"$ADVANCE_ONCE"
  tmp="$(mktemp)"
  jq --arg b "$FORGE_QUEUE_BASE" \
     '.branch_tips[$b] = "tip-hijacked"' "$FORGE_MOCK_STATE" >"$tmp" && mv "$tmp" "$FORGE_MOCK_STATE"
fi
count=0
for _ in $FORGE_QUEUE_UNIT; do count=$((count + 1)); done
if [ -n "${POISON_INTERACTION:-}" ] && [ "$count" -gt 1 ]; then exit 1; fi
for bad in ${POISON:-}; do
  for id in $FORGE_QUEUE_UNIT; do
    [ "$id" = "$bad" ] && exit 1
  done
done
exit 0
EOF

  cat >"$TMP/failing-gate.sh" <<'EOF'
#!/usr/bin/env bash
printf '%s|%s|%s\n' "$FORGE_QUEUE_UNIT" "$FORGE_QUEUE_BASE" "$FORGE_QUEUE_GATED_TIP" >>"$GATE_LOG"
exit 1
EOF

  chmod +x "$TMP/tip.sh" "$TMP/build.sh" "$TMP/gate.sh" "$TMP/failing-gate.sh"
}

# --- fixtures ----------------------------------------------------------------

mock_patch() {
  jq "$1" "$FORGE_MOCK_STATE" >"$TMP/patch.json"
  mv "$TMP/patch.json" "$FORGE_MOCK_STATE"
}

mock_seed() {
  bash "$PORT" get_capability strategy_squash >/dev/null 2>&1 || true
}

mock_attempt_ops() {
  jq -r '[.attempts[].op] | join(",")' "$FORGE_MOCK_STATE"
}

# propose N changes onto main and echo their ids, space separated
propose_changes() {
  local n="$1" i ids=""
  echo body >"$TMP/body.md"
  i=1
  while [ "$i" -le "$n" ]; do
    bash "$PORT" create_branch "feat/c${i}" --from main >/dev/null
    ids="${ids}$(bash "$PORT" propose_change "feat/c${i}" --base main \
      --title "change ${i}" --body-file "$TMP/body.md") "
    i=$((i + 1))
  done
  # shellcheck disable=SC2086
  echo $ids
}

enqueue_all() {
  local id n=1
  for id in "$@"; do
    bash "$QUEUE" enqueue "$id" --work-item "AB#90${n}" >/dev/null
    n=$((n + 1))
  done
}

gate_executions() {
  grep -c . "$GATE_LOG" 2>/dev/null || echo 0
}

queue_json() {
  bash "$QUEUE" status 2>/dev/null
}

outcome_for() {
  bash "$QUEUE" outcomes 2>/dev/null | jq -r --arg id "$1" \
    '[.[] | select(.id == $id) | .outcome] | join(",")'
}

# Fixtures for the capability table. Each changes ONE thing the simulated
# platform answers, never the queue's own logic.
fixture_native_batching()     { mock_patch '.settings.merge_queue_configured = true  | .settings.max_entries_to_merge = 5'; }
fixture_native_no_batching()  { mock_patch '.settings.merge_queue_configured = true  | .settings.max_entries_to_merge = 1'; }
fixture_no_native_queue()     { mock_patch '.account.plan = "free" | .account.visibility = "private"'; }

# ---------------------------------------------------------------------------
# Mode negotiation
# ---------------------------------------------------------------------------

@test "REQ-512: the queue mode follows the declared capabilities, and is reported" {
  mock_seed

  # | capabilities                                    | mode            |
  fixture_native_batching
  run bash "$QUEUE" mode
  [ "$status" -eq 0 ]
  grep -qx 'native-batched' <<<"$output"
  grep -q 'mode in effect: native-batched' <<<"$output"

  fixture_native_no_batching
  run bash "$QUEUE" mode
  [ "$status" -eq 0 ]
  grep -qx 'harness-batched' <<<"$output"
  grep -q 'mode in effect: harness-batched' <<<"$output"

  fixture_no_native_queue
  run bash "$QUEUE" mode
  [ "$status" -eq 0 ]
  grep -qx 'harness-batched' <<<"$output"
  grep -q 'declares no native merge queue' <<<"$output"

  FORGE_QUEUE_BATCHING=off run bash "$QUEUE" mode
  [ "$status" -eq 0 ]
  grep -qx 'serialized' <<<"$output"
  grep -q 'mode in effect: serialized' <<<"$output"
}

@test "REQ-512: an undeclared native queue is never attempted" {
  mock_seed
  fixture_no_native_queue
  ids="$(propose_changes 2)"
  enqueue_all $ids
  mock_patch '.attempts = []'

  run bash "$QUEUE" integrate
  [ "$status" -eq 0 ]
  grep -q 'harness-batched' <<<"$output"

  # The evidence is the simulated platform's call log: no enqueue reached it.
  ops="$(mock_attempt_ops)"
  echo "calls reaching the platform: $ops"
  ! grep -q 'enqueue' <<<"$ops"
  grep -q 'land' <<<"$ops"
}

# ---------------------------------------------------------------------------
# The arithmetic: one gate execution per merged unit
# ---------------------------------------------------------------------------

@test "REQ-512: batching costs one gate execution per merged unit, not one per change" {
  mock_seed
  fixture_native_batching
  ids="$(propose_changes 4)"
  enqueue_all $ids

  run bash "$QUEUE" integrate
  [ "$status" -eq 0 ]

  echo "gate log:"; cat "$GATE_LOG"
  [ "$(gate_executions)" -eq 1 ]
  # …and all four were integrated by that one execution.
  [ "$(bash "$QUEUE" outcomes | jq 'length')" -eq 4 ]
  [ "$(queue_json | jq -r '.depth')" -eq 0 ]
}

@test "REQ-512: serialized mode is correct, merely more expensive" {
  mock_seed
  fixture_native_batching          # capability unchanged; only the policy differs
  ids="$(propose_changes 4)"
  enqueue_all $ids

  FORGE_QUEUE_BATCHING=off run bash "$QUEUE" integrate
  [ "$status" -eq 0 ]
  grep -q "mode in effect: serialized" <<<"$output"

  echo "gate log:"; cat "$GATE_LOG"
  [ "$(gate_executions)" -eq 4 ]
  [ "$(bash "$QUEUE" outcomes | jq '[.[] | select(.outcome == "merged")] | length')" -eq 4 ]

  # Each unit was a single change, and the guarantee is unchanged: every one
  # was gated against the prospective merged result on the base AS IT THEN WAS.
  [ "$(cut -d'|' -f1 "$GATE_LOG" | grep -c ' ')" -eq 0 ]
}

# ---------------------------------------------------------------------------
# Gates run against what will actually merge
# ---------------------------------------------------------------------------

@test "REQ-512: gates run against the prospective merged result, not the proposal head" {
  mock_seed
  fixture_native_batching
  ids="$(propose_changes 3)"
  enqueue_all $ids

  run bash "$QUEUE" integrate
  [ "$status" -eq 0 ]

  # The one execution was handed the WHOLE unit and the base's live tip — not
  # any single proposal's own head.
  unit="$(cut -d'|' -f1 "$GATE_LOG" | head -1)"
  echo "unit the gate saw: $unit"
  for id in $ids; do
    grep -qw "$id" <<<"$unit"
  done
  [ "$(cut -d'|' -f3 "$GATE_LOG" | head -1)" = "tip-0" ]
}

@test "REQ-512: in serialized mode each change is gated against the base the previous merge left" {
  mock_seed
  ids="$(propose_changes 3)"
  enqueue_all $ids

  FORGE_QUEUE_BATCHING=off run bash "$QUEUE" integrate
  [ "$status" -eq 0 ]

  echo "gate log:"; cat "$GATE_LOG"
  tips="$(cut -d'|' -f3 "$GATE_LOG")"
  # Three executions, three DISTINCT tips: merging moved the branch each time,
  # so no execution was against a base a previous merge had already left.
  [ "$(grep -c . <<<"$tips")" -eq 3 ]
  [ "$(sort -u <<<"$tips" | grep -c .)" -eq 3 ]
}

@test "REQ-512: a pass against a stale base is not sufficient to merge" {
  mock_seed
  fixture_native_batching
  ids="$(propose_changes 2)"
  enqueue_all $ids

  # The base moves WHILE the unit is gating — exactly once, so the re-gate can
  # succeed rather than spin.
  ADVANCE_ONCE="$TMP/advanced" run bash "$QUEUE" integrate
  [ "$status" -eq 0 ]

  grep -q "advanced from" <<<"$output"
  grep -q "stale base and is NOT sufficient to merge" <<<"$output"

  echo "gate log:"; cat "$GATE_LOG"
  # One merged unit, TWO executions: the first result was discarded, not reused.
  [ "$(gate_executions)" -eq 2 ]
  [ "$(cut -d'|' -f3 "$GATE_LOG" | head -1)" = "tip-0" ]
  [ "$(cut -d'|' -f3 "$GATE_LOG" | tail -1)" = "tip-hijacked" ]
}

# ---------------------------------------------------------------------------
# Eligibility — the queue is not a way around a gate
# ---------------------------------------------------------------------------

@test "REQ-512: a change that has not satisfied its mandatory review is refused, with the reason" {
  mock_seed
  mock_patch '.seed_reviews = []'
  ids="$(propose_changes 1)"

  run bash "$QUEUE" enqueue $ids --work-item "AB#901"
  [ "$status" -eq 3 ]
  grep -q "refusing to queue proposal" <<<"$output"
  grep -q "mandatory review is not satisfied" <<<"$output"
  grep -q "not a way around a gate" <<<"$output"

  [ "$(queue_json | jq -r '.depth')" -eq 0 ]
}

@test "REQ-512: a change whose reviewer requested changes is refused by name" {
  mock_seed
  mock_patch '.seed_reviews = [{"reviewer":"r","verdict":"changes_requested"}]'
  ids="$(propose_changes 1)"

  run bash "$QUEUE" enqueue $ids
  [ "$status" -eq 3 ]
  grep -q "a reviewer requested changes" <<<"$output"
  [ "$(queue_json | jq -r '.depth')" -eq 0 ]
}

@test "REQ-512: the queue fails closed when no mandatory gate is declared" {
  mock_seed
  ids="$(propose_changes 1)"
  enqueue_all $ids
  mock_patch '.attempts = []'

  FORGE_QUEUE_GATE="" run bash "$QUEUE" integrate
  [ "$status" -eq 65 ]
  grep -q "no mandatory gate is declared" <<<"$output"
  grep -q "merge bypass" <<<"$output"

  ops="$(mock_attempt_ops)"
  echo "calls reaching the platform: $ops"
  ! grep -q 'land' <<<"$ops"
  [ "$(queue_json | jq -r '.depth')" -eq 1 ]
}

@test "REQ-512: a no-write run is recorded as announced-only, never as merged" {
  mock_seed
  ids="$(propose_changes 1)"
  enqueue_all $ids
  mock_patch '.attempts = []'

  # Identity disappears between enqueue and integrate — the forge contract's
  # no-write mode. The gates still run; nothing lands; and the ledger must not
  # claim otherwise.
  FORGE_MOCK_NO_IDENTITY=1 run bash "$QUEUE" integrate
  echo "$output"
  [ "$status" -eq 0 ]
  grep -q "no-write mode" <<<"$output"

  [ "$(gate_executions)" -eq 1 ]
  [ "$(outcome_for $ids)" = "dry-run" ]
  [ "$(bash "$QUEUE" outcomes | jq '[.[] | select(.outcome == "merged")] | length')" -eq 0 ]
  [ "$(jq -r --arg id "$ids" '.proposals[$id].state' "$FORGE_MOCK_STATE")" = "open" ]
}

# ---------------------------------------------------------------------------
# Ejection and attribution
# ---------------------------------------------------------------------------

@test "REQ-512: a failing batch ejects the offender, not the innocent" {
  mock_seed
  fixture_native_batching
  ids="$(propose_changes 4)"
  enqueue_all $ids
  # shellcheck disable=SC2086
  set -- $ids
  offender="$3"

  POISON="$offender" run bash "$QUEUE" integrate
  echo "$output"
  [ "$status" -eq 4 ]
  grep -q "narrowing to attribute it" <<<"$output"
  grep -q "EJECTED ${offender}" <<<"$output"

  # The offender left the queue as rejected…
  [ "$(outcome_for "$offender")" = "rejected" ]
  # …and NONE of the innocents was discarded: each reached an integration
  # outcome of its own.
  for id in $ids; do
    [ "$id" = "$offender" ] && continue
    out="$(outcome_for "$id")"
    echo "innocent $id -> $out"
    [ "$out" = "merged" ] || [ "$out" = "enqueued" ]
  done
  [ "$(queue_json | jq -r '.depth')" -eq 0 ]
}

@test "REQ-512: while the queue recovers from an ejection the innocents are still in it" {
  mock_seed
  fixture_native_batching
  ids="$(propose_changes 4)"
  enqueue_all $ids
  # shellcheck disable=SC2086
  set -- $ids
  offender="$2"

  # The gate probes the queue on every execution, so the run AFTER the
  # ejection is a snapshot of the queue at that moment.
  STATUS_PROBE="$QUEUE" POISON="$offender" run bash "$QUEUE" integrate
  [ "$status" -eq 4 ]

  echo "status probes:"; cat "$STATUS_LOG"
  last="$(jq -s '.[-1]' "$STATUS_LOG")"
  echo "final probe: $last"
  # The offender is gone from the queue…
  [ "$(jq -r --arg id "$offender" '[.entries[] | select(.id == $id)] | length' <<<"$last")" -eq 0 ]
  # …and the three innocents are still in it, in order, waiting to integrate.
  [ "$(jq -r '.entries | length' <<<"$last")" -eq 3 ]
  for id in $ids; do
    [ "$id" = "$offender" ] && continue
    [ "$(jq -r --arg id "$id" '[.entries[] | select(.id == $id)] | length' <<<"$last")" -eq 1 ]
  done
}

@test "REQ-512: attribution that cannot be determined degrades explicitly" {
  mock_seed
  fixture_native_batching
  ids="$(propose_changes 3)"
  enqueue_all $ids

  # Fails for any unit larger than one: a real interaction, with no single
  # change to blame.
  POISON_INTERACTION=1 run bash "$QUEUE" integrate
  echo "$output"
  [ "$status" -eq 0 ]

  grep -q "DEGRADED to serialized" <<<"$output"
  grep -q "could not be attributed to one change" <<<"$output"
  grep -q "reported, not inferred" <<<"$output"

  # The degradation is written down, not left for a reader to infer from
  # behaviour…
  [ "$(jq -r '.batching' "$FORGE_QUEUE_STATE")" = "unsafe" ]
  [ "$(jq -r '.mode' "$FORGE_QUEUE_STATE")" = "serialized" ]
  # …and nothing was discarded: serializing localized the interaction, so all
  # three still integrated.
  [ "$(bash "$QUEUE" outcomes | jq '[.[] | select(.outcome == "merged")] | length')" -eq 3 ]
}

@test "REQ-512: an ejected change is recorded as rejected against its work item, never as delivered" {
  mock_seed
  fixture_native_batching
  ids="$(propose_changes 2)"
  enqueue_all $ids
  # shellcheck disable=SC2086
  set -- $ids
  offender="$1"

  POISON="$offender" run bash "$QUEUE" integrate
  [ "$status" -eq 4 ]
  grep -q "is NOT delivered: integration rejected it" <<<"$output"

  record="$(bash "$QUEUE" outcomes | jq -r --arg id "$offender" '.[] | select(.id == $id)')"
  echo "record: $record"
  [ "$(jq -r '.outcome' <<<"$record")" = "rejected" ]
  [ "$(jq -r '.work_item' <<<"$record")" = "AB#901" ]
  [ -n "$(jq -r '.reason' <<<"$record")" ]
  # Not delivered, by any spelling.
  [ "$(bash "$QUEUE" outcomes | jq --arg id "$offender" \
        '[.[] | select(.id == $id and (.outcome == "merged" or .outcome == "enqueued"))] | length')" -eq 0 ]
  # The proposal is still open on the platform — nothing was landed.
  [ "$(jq -r --arg id "$offender" '.proposals[$id].state' "$FORGE_MOCK_STATE")" = "open" ]
}

# ---------------------------------------------------------------------------
# Observability
# ---------------------------------------------------------------------------

@test "REQ-512: queued changes, their order and the mode are observable while integration runs" {
  mock_seed
  fixture_native_batching
  ids="$(propose_changes 3)"
  enqueue_all $ids

  # Probed from INSIDE the gate — i.e. mid-integration, while the queue holds
  # its writer lock. A reader that had to take that lock would deadlock here.
  STATUS_PROBE="$QUEUE" FORGE_QUEUE_BATCHING=off run bash "$QUEUE" integrate
  [ "$status" -eq 0 ]

  echo "status probes:"; cat "$STATUS_LOG"
  [ "$(jq -s 'length' "$STATUS_LOG")" -eq 3 ]

  first="$(jq -s '.[0]' "$STATUS_LOG")"
  [ "$(jq -r '.mode' <<<"$first")" = "serialized" ]
  [ -n "$(jq -r '.mode_reason' <<<"$first")" ]
  [ "$(jq -r '.entries | length' <<<"$first")" -eq 3 ]
  [ "$(jq -r '.entries[0].position' <<<"$first")" -eq 1 ]
  [ "$(jq -r '.entries[2].position' <<<"$first")" -eq 3 ]
  # Order is queue order, and the change being worked says so.
  # shellcheck disable=SC2086
  set -- $ids
  [ "$(jq -r '.entries[0].id' <<<"$first")" = "$1" ]
  [ "$(jq -r '.entries[0].state' <<<"$first")" = "integrating" ]
  [ "$(jq -r '.entries[1].state' <<<"$first")" = "queued" ]
}

# ---------------------------------------------------------------------------
# The queue is not a way to skip a gate — asserted for EVERY mode
# ---------------------------------------------------------------------------

@test "REQ-512: no queue mode permits merging without the mandatory gates" {
  for mode in native-batched harness-batched serialized; do
    rm -rf "$TMP/state.json" "$TMP/queue.json"
    : >"$GATE_LOG"
    mock_seed
    unset FORGE_QUEUE_BATCHING
    case "$mode" in
      native-batched)  fixture_native_batching ;;
      harness-batched) fixture_no_native_queue ;;
      serialized)      fixture_native_batching; export FORGE_QUEUE_BATCHING=off ;;
    esac

    ids="$(propose_changes 2)"
    enqueue_all $ids
    mock_patch '.attempts = []'

    run env FORGE_QUEUE_GATE="$TMP/failing-gate.sh" bash "$QUEUE" integrate
    echo "mode=$mode status=$status"
    echo "$output"
    [ "$status" -eq 4 ]
    grep -q "mode in effect: ${mode}" <<<"$output"

    # The gate really did run in this mode (a mode that skipped it would leave
    # an empty log and otherwise look identical to one that passed it)…
    [ "$(gate_executions)" -gt 0 ]
    # …and nothing reached the default branch.
    ops="$(mock_attempt_ops)"
    echo "calls reaching the platform in $mode: $ops"
    ! grep -q 'land' <<<"$ops"
    ! grep -q 'enqueue' <<<"$ops"
    for id in $ids; do
      [ "$(jq -r --arg id "$id" '.proposals[$id].state' "$FORGE_MOCK_STATE")" = "open" ]
    done
  done
  unset FORGE_QUEUE_BATCHING
}

# ---------------------------------------------------------------------------
# The DEFAULT prospective-merge builder, against a real repository
# ---------------------------------------------------------------------------
#
# Everything above replaces the builder with a stub, because the reference
# platform has no object store. That would leave the shipped builder — the one
# that runs in production — entirely unexercised, which is the "stub proves
# nothing" shape this suite is supposed to avoid. These two tests run it for
# real, on a throwaway repository, with no mock in sight.

git_fixture() {
  GITREPO="$TMP/gitrepo"
  mkdir -p "$GITREPO"
  git -C "$GITREPO" init -q -b main
  git -C "$GITREPO" config user.email queue@example.invalid
  git -C "$GITREPO" config user.name queue
  echo base >"$GITREPO/base.txt"
  git -C "$GITREPO" add -A
  git -C "$GITREPO" commit -qm base
}

git_branch_with() {
  local branch="$1" file="$2" content="$3"
  git -C "$GITREPO" checkout -q -b "$branch" main
  printf '%s\n' "$content" >"$GITREPO/$file"
  git -C "$GITREPO" add -A
  git -C "$GITREPO" commit -qm "$branch"
  git -C "$GITREPO" checkout -q main
}

@test "REQ-512: the default builder really produces base plus every change in the unit" {
  git_fixture
  git_branch_with feat/one one.txt hello
  git_branch_with feat/two two.txt world

  run bash -c "cd '$GITREPO' && source '$QUEUE' >/dev/null 2>&1; _queue_git_build '$TMP/w' main feat/one feat/two"
  echo "$output"
  [ "$status" -eq 0 ]
  tree="$(tail -1 <<<"$output")"

  # The base is there, and so is EVERY change — which is the whole claim the
  # word "prospective merged result" is making.
  [ -f "$tree/base.txt" ]
  [ "$(cat "$tree/one.txt")" = "hello" ]
  [ "$(cat "$tree/two.txt")" = "world" ]
}

@test "REQ-512: a unit that does not combine is reported as unmergeable, not merged" {
  git_fixture
  git_branch_with feat/one shared.txt mine
  git_branch_with feat/two shared.txt yours

  run bash -c "cd '$GITREPO' && source '$QUEUE' >/dev/null 2>&1; _queue_git_build '$TMP/w' main feat/one feat/two"
  echo "$output"
  # 3 is the queue's "this set does not combine" code — distinct from a gate
  # failure, because the remedy is a rebase, not a fix.
  [ "$status" -eq 3 ]
}

# ---------------------------------------------------------------------------
# The static backstop: nothing lands outside the queue
# ---------------------------------------------------------------------------

REPO_ROOT="${BATS_TEST_DIRNAME}/../.."
load '../lib/fixture-repo'

# Every path the sandboxed validate-config.sh run judges that this change is
# still editing must be overlaid from the WORKING TREE, not taken from the
# clone's HEAD — otherwise the gate below would fire on the call sites this
# change is in the middle of removing, and pass for entirely the wrong reason.
setup_file() {
  fixture_repo_build_template "${BATS_TEST_DIRNAME}/../.." "${BATS_FILE_TMPDIR}/template" \
    "scripts/validate-config.sh" "scripts/forge/queue.sh" \
    "home/settings.base.json" "settings.json" \
    "home/skills/drain/SKILL.md" "home/skills/drain/references/change-flow.md" \
    "tests/gate-falsification.manifest" "tests/gate-falsification.baseline" \
    "tests/harness/integration-queue.bats"
}

# @falsifies section:Integration queue: nothing lands outside it
@test "REQ-512: validate-config.sh fails when a change is landed outside the queue" {
  local parent sandbox
  parent="$(mktemp -d)"
  sandbox="$parent/repo"
  fixture_repo_copy "${BATS_FILE_TMPDIR}/template" "$sandbox"

  # A landing call site planted where the drain's publishing step used to have
  # one. The gate is real only if THIS makes it red.
  printf '\n```sh\nbash "$FORGE" land_proposal "$proposal_id" --strategy squash\n```\n' \
    >>"$sandbox/home/skills/drain/references/change-flow.md"

  run bash "$sandbox/scripts/validate-config.sh"
  rm -rf "$parent"

  [ "$status" -ne 0 ]
  grep -qF "lands a change outside the integration queue" <<<"$output"
  grep -qF "change-flow.md" <<<"$output"
}

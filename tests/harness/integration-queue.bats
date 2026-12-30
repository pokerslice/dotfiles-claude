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
  TMP="$(mktemp -d "${TMPDIR:-/tmp}/integration-queue.XXXXXX")"

  # A knob leaked in from the invoking shell turns these assertions vacuous.
  unset FORGE_DRY_RUN FORGE_MOCK_NO_IDENTITY FORGE_MOCK_IDENTITY_REJECTED
  unset FORGE_MOCK_AUTH_CAPABILITY FORGE_QUEUE_BATCHING FORGE_QUEUE_MAX_BATCH
  unset FORGE_QUEUE_STRATEGY FORGE_QUEUE_MAX_ROUNDS FORGE_QUEUE_LOCK_TRIES
  unset FORGE_QUEUE_GATE_FILE FORGE_QUEUE_IN_GATE
  # The queue takes the host-wide bar lock around the tracked gate (AB#883);
  # here it is a test-owned one, never the real /tmp/claude lock, and an
  # inherited VBAR_LOCK_HELD (this suite running inside a bar) must not make the
  # queue skip it.
  export VBAR_LOCK_FILE="$TMP/host-bar.lock"
  unset VBAR_LOCK_HELD VBAR_LOCK_MAX_POLLS
  # Process groups a test started in the background (_bg); teardown kills them
  # even when an assertion failed before the test's own kill/wait.
  BG_PGIDS=()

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

  # The gate runs under a scrubbed environment (`env -i` + an allowlist), so
  # the stub gate's own knobs have to be NAMED to reach it — which is the
  # contract an operator's real gate uses too. Anything not listed here is
  # gone, and "REQ-512: the gate does not inherit the caller's environment"
  # below is what keeps that honest.
  #
  # FORGE_QUEUE_STATE is named here EXPLICITLY: it is excluded from the
  # automatic FORGE_QUEUE_* forwarding (the gate has no business knowing where
  # the ledger judging it lives), and the STATUS_PROBE gate needs it to read
  # the queue mid-run. Naming it is exactly the escape hatch's purpose.
  export FORGE_QUEUE_GATE_ENV="GATE_LOG STATUS_LOG STATUS_PROBE POISON POISON_INTERACTION ADVANCE_ONCE MOVE_AFTER_FIRST_READ FORGE_MOCK_STATE FORGE_CONFIG FORGE_PLATFORM FORGE_QUEUE_STATE"
}

teardown() {
  local p
  for p in ${BG_PGIDS[@]+"${BG_PGIDS[@]}"}; do
    kill -TERM -- "-$p" 2>/dev/null || kill -TERM "$p" 2>/dev/null || true
  done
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
  tmp="$(mktemp "${TMPDIR:-/tmp}/integration-queue.XXXXXX")"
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

  # A base tip that MOVES between the first reading and the next one — the
  # window between "read the tip" and "build the tree on it". It prints the
  # current tip, then (once) advances the branch, so the NEXT resolution
  # answers differently.
  cat >"$TMP/tip-moves-after-first-read.sh" <<'EOF'
#!/usr/bin/env bash
jq -r --arg b "$1" '.branch_tips[$b] // "none"' "$FORGE_MOCK_STATE"
if [ -n "${MOVE_AFTER_FIRST_READ:-}" ] && [ ! -f "$MOVE_AFTER_FIRST_READ" ]; then
  : >"$MOVE_AFTER_FIRST_READ"
  tmp="$(mktemp "${TMPDIR:-/tmp}/integration-queue.XXXXXX")"
  jq --arg b "$1" '.branch_tips[$b] = "tip-moved"' "$FORGE_MOCK_STATE" >"$tmp" \
    && mv "$tmp" "$FORGE_MOCK_STATE"
fi
EOF
  chmod +x "$TMP/tip-moves-after-first-read.sh"

  cat >"$TMP/failing-gate.sh" <<'EOF'
#!/usr/bin/env bash
printf '%s|%s|%s\n' "$FORGE_QUEUE_UNIT" "$FORGE_QUEUE_BASE" "$FORGE_QUEUE_GATED_TIP" >>"$GATE_LOG"
exit 1
EOF

  chmod +x "$TMP/tip.sh" "$TMP/build.sh" "$TMP/gate.sh" "$TMP/failing-gate.sh"
}

# --- fixtures ----------------------------------------------------------------

# mock_patch [jq-args...] <filter> — edit the simulated platform's record.
# Extra jq arguments are passed through, so a fixture can bind an id it only
# learns at runtime (--arg id "$ids") instead of splicing it into the filter.
mock_patch() {
  jq "$@" "$FORGE_MOCK_STATE" >"$TMP/patch.json"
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
  # `grep -c` exits 1 on a zero count, so a `|| echo 0` fallback printed BOTH
  # grep's 0 and the fallback's — an unusable "0\n0" exactly when the count
  # being asserted was zero, i.e. in every "the gate never ran" assertion.
  awk 'END {print NR}' "$GATE_LOG"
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

@test "REQ-512: a land interrupted after the merge completed is reconciled to merged, not rejected (AB#625)" {
  mock_seed
  fixture_no_native_queue          # harness-batched: land MERGES directly -> state=merged
  ids="$(propose_changes 1)"
  enqueue_all $ids
  # The platform completes the merge, then the land returns non-zero (a killed/
  # timed-out integrate). The queue must re-read the proposal and record MERGED,
  # not eject it as rejected — the platform is the truth.
  FORGE_MOCK_LAND_FAIL_AFTER_MERGE=1 run bash "$QUEUE" integrate
  echo "$output"
  [ "$status" -eq 0 ]                              # NOT exit 4 (ejected)
  [ "$(outcome_for "$ids")" = "merged" ]
  grep -q "reconciled" <<<"$output"
}

@test "REQ-512: the gate ledger records the resolved containment mechanism (AB#625)" {
  mock_seed
  ids="$(propose_changes 1)"
  enqueue_all $ids
  FORGE_QUEUE_CONTAINMENT=none run bash "$QUEUE" integrate
  echo "$output"
  [ "$status" -eq 0 ]
  # The mechanism actually used is persisted in the ledger, not only announced.
  [ "$(jq -r '.gate_runs[-1].containment' "$FORGE_QUEUE_STATE")" = "none" ]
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

@test "REQ-512: the staleness check compares against the tip the unit was actually gated on" {
  mock_seed
  fixture_native_batching
  ids="$(propose_changes 2)"
  enqueue_all $ids

  # The tip moves once, in the window between a reading and the build that
  # follows it. A queue that took its own reading BEFORE the build and compared
  # against that would be comparing a tip nothing was ever gated on.
  export FORGE_QUEUE_BASE_TIP="$TMP/tip-moves-after-first-read.sh"
  MOVE_AFTER_FIRST_READ="$TMP/moved" run bash "$QUEUE" integrate
  echo "$output"
  [ "$status" -eq 0 ]

  echo "gate log:"; cat "$GATE_LOG"
  gated="$(cut -d'|' -f3 "$GATE_LOG" | head -1)"
  echo "the first gate execution actually ran against: $gated"

  # THE operand. The base the queue reports having left must be the base the
  # gate ran on — not some other reading taken around the same time.
  grep -q "advanced from ${gated} to " <<<"$output"
  # Concretely, here: the build resolved the tip FIRST, so it gated tip-0 and
  # the reading after it saw tip-moved.
  [ "$gated" = "tip-0" ]
  grep -q "advanced from tip-0 to tip-moved" <<<"$output"
  # …and the ledger's record of that execution agrees with both.
  [ "$(jq -r '.gate_runs[0].base_tip' "$FORGE_QUEUE_STATE")" = "$gated" ]
}

@test "REQ-512: a gate that writes to stdout is gated exactly once on a stable base (no re-gate loop)" {
  mock_seed
  fixture_native_batching
  ids="$(propose_changes 1)"
  enqueue_all $ids

  # The counting stub above writes only to a FILE, so it never exercised the
  # real hazard: a real bar (bats, shellcheck, "### BAR GREEN ###") prints to
  # STDOUT. If the queue captured the gate's stdout as the gated tip, the
  # staleness check would compare that polluted value against a fresh reading
  # of an UNCHANGED base, decide the base "advanced", and re-gate forever —
  # observed live during AB#529's landing (AB#593). The base never moves here.
  cat >"$TMP/chatty-gate.sh" <<'EOF'
#!/usr/bin/env bash
echo "### running the bar ###"
echo "ok 1 - a test"
printf '%s|%s|%s\n' "$FORGE_QUEUE_UNIT" "$FORGE_QUEUE_BASE" "$FORGE_QUEUE_GATED_TIP" >>"$GATE_LOG"
echo "### BAR GREEN ###"
EOF
  chmod +x "$TMP/chatty-gate.sh"

  # A low round cap so a regression fails FAST (bounded) instead of spinning to
  # the default 200 rounds — each of which, with a real bar, is a full suite.
  FORGE_QUEUE_MAX_ROUNDS=3 \
  FORGE_QUEUE_BATCHING=off \
  FORGE_QUEUE_GATE_ENV="GATE_LOG" \
  FORGE_QUEUE_GATE="$TMP/chatty-gate.sh" \
    run bash "$QUEUE" integrate
  echo "$output"
  [ "$status" -eq 0 ]

  echo "gate log:"; cat "$GATE_LOG"
  # Exactly one gate execution — not a re-gate loop against an unchanged base.
  [ "$(gate_executions)" -eq 1 ]
  # The queue never claimed a base that did not move had advanced.
  ! grep -q "advanced from" <<<"$output"
  ! grep -q "re-gating" <<<"$output"
  # And the change actually landed.
  [ "$(bash "$QUEUE" outcomes | jq '[.[] | select(.outcome == "merged")] | length')" -eq 1 ]
}

@test "REQ-512: a fetch that failed is recorded against the gate run, not only announced" {
  git_fixture
  # A real repository with an `origin` that cannot be reached: the fetch FAILS,
  # rather than having nothing to do. Base resolution then uses refs that may
  # already be behind, and the run says so — in the ledger, where a reader
  # looking at the result afterwards can still see it.
  git -C "$GITREPO" remote add origin "$TMP/does-not-exist.git"
  git_branch_with feat/one one.txt hello
  unset FORGE_QUEUE_BASE_TIP FORGE_QUEUE_MERGE_BUILDER
  export FORGE_QUEUE_STATE="$TMP/queue.json"
  cat >"$FORGE_QUEUE_STATE" <<JSON
{"version":1,"mode":"","mode_reason":"","batching":"auto","batching_reason":"",
 "entries":[{"id":"p1","work_item":"AB#901","source_branch":"feat/one",
             "target_branch":"main","strategy":"squash","state":"queued","enqueued_at":"now"}],
 "outcomes":[],"gate_runs":[]}
JSON
  export FORGE_QUEUE_GATE="true"

  run bash -c "cd '$GITREPO' && source '$QUEUE' >/dev/null 2>&1; _queue_gate_set unit main p1"
  echo "$output"
  [ "$status" -eq 0 ]

  grep -q "could not fetch 'origin'" <<<"$output"
  grep -q "base_tip_stale: true" <<<"$output"
  [ "$(jq -r '.gate_runs[0].base_tip_stale' "$FORGE_QUEUE_STATE")" = "true" ]
  [ "$(jq -r '.gate_runs[0].verdict' "$FORGE_QUEUE_STATE")" = "pass" ]
}

@test "REQ-512: a run whose fetch succeeded is NOT recorded as stale" {
  # The negative half: base_tip_stale must distinguish, or it says nothing.
  mock_seed
  fixture_native_batching
  ids="$(propose_changes 1)"
  enqueue_all $ids

  run bash "$QUEUE" integrate
  [ "$status" -eq 0 ]
  ! grep -q "could not fetch" <<<"$output"
  [ "$(jq -r '.gate_runs[0].base_tip_stale' "$FORGE_QUEUE_STATE")" = "false" ]
}

# ---------------------------------------------------------------------------
# Eligibility — the queue is not a way around a gate
# ---------------------------------------------------------------------------
#
# The bar MIRRORS the port's landing gate (docs/forge-port.md § The landing
# gate), because that gate is the platform truth and is what will actually
# refuse: `changes_requested` and an unreadable review are refused here,
# `none`/`pending`/`approved` are accepted here, exactly as they are there.
# Inventing a stricter code-host bar in the queue would refuse every change in
# a repository whose ruleset requires zero approving reviews — this one's does
# — while claiming to enforce a review nobody configured.

@test "REQ-512: a change with no code-host approval is accepted and integrated, like the landing gate accepts it" {
  mock_seed
  # No native queue, so the change really MERGES here rather than being handed
  # to a platform queue — "accepted" is asserted all the way to the outcome.
  fixture_no_native_queue
  # NO review of any kind on the platform: the verdict is `none`, which is what
  # every change in a zero-required-approvals repository reports.
  mock_patch '.seed_reviews = []'
  ids="$(propose_changes 1)"

  run bash "$QUEUE" enqueue $ids --work-item "AB#901"
  echo "$output"
  [ "$status" -eq 0 ]
  [ "$(queue_json | jq -r '.depth')" -eq 1 ]

  # …and it integrates, gates and all — the acceptance is not a paper one.
  run bash "$QUEUE" integrate
  echo "$output"
  [ "$status" -eq 0 ]
  [ "$(gate_executions)" -eq 1 ]
  [ "$(outcome_for $ids)" = "merged" ]
}

@test "REQ-512: a change whose reviewer requested changes is refused by name" {
  mock_seed
  mock_patch '.seed_reviews = [{"reviewer":"r","verdict":"changes_requested"}]'
  ids="$(propose_changes 1)"

  run bash "$QUEUE" enqueue $ids
  [ "$status" -eq 3 ]
  grep -q "refusing to queue proposal" <<<"$output"
  grep -q "a reviewer requested changes" <<<"$output"
  grep -q "not a way around a gate" <<<"$output"
  [ "$(queue_json | jq -r '.depth')" -eq 0 ]
}

@test "REQ-512: a change whose review cannot be read is refused — an unreadable review is not an approval" {
  mock_seed
  ids="$(propose_changes 1)"
  # The platform's record for this proposal is shaped so that the review
  # verdict cannot be computed: get_reviews FAILS rather than answering. The
  # queue must treat that as a refusal, never as a silent pass.
  mock_patch '.proposals |= with_entries(.value.reviews = "unreadable-by-construction")'

  run bash "$QUEUE" enqueue $ids
  echo "$output"
  [ "$status" -eq 3 ]
  grep -q "refusing to queue proposal" <<<"$output"
  grep -q "could not be read" <<<"$output"
  [ "$(queue_json | jq -r '.depth')" -eq 0 ]
}

# The mandatory gate is a TRACKED ARTIFACT (scripts/queue-gate.json), not an
# unprompted env var (AB#551 / security F2). These four tests cover the four
# claims: it fails CLOSED when the artifact is missing or malformed; the TRUE
# default (nothing overridden) resolves the artifact and RUNS it; the artifact
# is schema-valid and governed by gate.json; and a nested run inside a gate
# refuses to re-resolve the default (anti-recursion, AB#592).

@test "REQ-512: the queue fails closed when the tracked gate artifact is missing" {
  mock_seed
  ids="$(propose_changes 1)"
  enqueue_all $ids
  mock_patch '.attempts = []'

  # No inline override, and the artifact PATH points at a file that is not there:
  # a queue that cannot read its mandatory bar must refuse to integrate, not
  # silently run no gate.
  unset FORGE_QUEUE_GATE
  FORGE_QUEUE_GATE_FILE="$TMP/no-such-gate.json" run bash "$QUEUE" integrate
  echo "$output"
  [ "$status" -eq 65 ]
  grep -q "tracked mandatory gate artifact is missing" <<<"$output"
  grep -q "merge bypass" <<<"$output"

  ops="$(mock_attempt_ops)"
  echo "calls reaching the platform: $ops"
  ! grep -q 'land' <<<"$ops"
  [ "$(queue_json | jq -r '.depth')" -eq 1 ]
  [ "$(gate_executions)" -eq 0 ]
}

@test "REQ-512: the queue fails closed when the tracked gate artifact is malformed" {
  mock_seed
  ids="$(propose_changes 1)"
  enqueue_all $ids
  mock_patch '.attempts = []'

  # Wrong schema tag and an empty gate command: schema validation must reject it
  # rather than gate on an unvalidated or empty bar.
  unset FORGE_QUEUE_GATE
  printf '%s\n' '{"schema":"not-a-queue-gate","gate":""}' >"$TMP/bad-gate.json"
  FORGE_QUEUE_GATE_FILE="$TMP/bad-gate.json" run bash "$QUEUE" integrate
  echo "$output"
  [ "$status" -eq 65 ]
  grep -q "tracked mandatory gate artifact is malformed" <<<"$output"

  ops="$(mock_attempt_ops)"
  ! grep -q 'land' <<<"$ops"
  [ "$(queue_json | jq -r '.depth')" -eq 1 ]
  [ "$(gate_executions)" -eq 0 ]
}

# `jq -e '<filter>' <file>` EXITS 0 on a 0-byte OR whitespace-only file (jq's
# "no input, no error, no output" quirk — distinct from malformed JSON like
# `{{{`, covered above). Without an explicit guard an EMPTY artifact would pass
# the schema check, `.gate` would resolve to "", and `bash -c ""` is a no-op
# exit 0 — a SILENT, unannounced, zero-verification merge on the governed
# default path. These three lock that hole shut (truncated write, disk-full, an
# accidental `>` redirect, a bad merge).

@test "REQ-512: the queue fails closed when the tracked gate artifact is EMPTY (0 bytes)" {
  mock_seed
  ids="$(propose_changes 1)"
  enqueue_all $ids
  mock_patch '.attempts = []'

  # A 0-byte artifact — jq -e would exit 0 on it, so only an explicit size guard
  # refuses. Via FORGE_QUEUE_GATE_FILE (the shipped default is exercised in the
  # next test, which truncates it in place).
  unset FORGE_QUEUE_GATE
  : >"$TMP/empty.json"
  FORGE_QUEUE_GATE_FILE="$TMP/empty.json" run bash "$QUEUE" integrate
  echo "$output"
  [ "$status" -eq 65 ]
  grep -q "tracked mandatory gate artifact is empty" <<<"$output"
  # Not a silent no-op: nothing landed, nothing gated.
  ! grep -q "landed" <<<"$output"
  ops="$(mock_attempt_ops)"
  ! grep -q 'land' <<<"$ops"
  [ "$(queue_json | jq -r '.depth')" -eq 1 ]
  [ "$(gate_executions)" -eq 0 ]
}

@test "REQ-512: the queue fails closed when the SHIPPED default artifact is truncated to 0 bytes" {
  mock_seed
  ids="$(propose_changes 1)"
  enqueue_all $ids
  mock_patch '.attempts = []'

  # The scariest realistic case: the committed scripts/queue-gate.json itself is
  # truncated (bad write, disk-full, stray `>`). The DEFAULT path must refuse,
  # not announce a healthy-looking "resolved from the tracked artifact" and land.
  cp "$REPO/scripts/queue-gate.json" "$TMP/artifact.bak"
  : >"$REPO/scripts/queue-gate.json"
  unset FORGE_QUEUE_GATE FORGE_QUEUE_GATE_FILE
  # `run` captures status without aborting; restore IMMEDIATELY, before any
  # assertion could stop the test and leave the repo artifact empty.
  run bash "$QUEUE" integrate
  cp "$TMP/artifact.bak" "$REPO/scripts/queue-gate.json"
  echo "$output"
  [ "$status" -eq 65 ]
  grep -q "tracked mandatory gate artifact is empty" <<<"$output"
  ! grep -q "landed" <<<"$output"
  # It did NOT masquerade as a healthy tracked resolution.
  ! grep -q "resolved from the tracked artifact" <<<"$output"
  ops="$(mock_attempt_ops)"
  ! grep -q 'land' <<<"$ops"
  [ "$(gate_executions)" -eq 0 ]
}

@test "REQ-512: the queue fails closed when the tracked gate artifact is whitespace-only" {
  mock_seed
  ids="$(propose_changes 1)"
  enqueue_all $ids
  mock_patch '.attempts = []'

  # A file that is not 0 bytes but carries only whitespace — jq -e still exits 0
  # on it, and `.gate` resolves to "". The blank-gate guard refuses.
  unset FORGE_QUEUE_GATE
  printf '   \n' >"$TMP/ws.json"
  FORGE_QUEUE_GATE_FILE="$TMP/ws.json" run bash "$QUEUE" integrate
  echo "$output"
  [ "$status" -eq 65 ]
  ! grep -q "landed" <<<"$output"
  ops="$(mock_attempt_ops)"
  ! grep -q 'land' <<<"$ops"
  [ "$(gate_executions)" -eq 0 ]
}

@test "REQ-512: the queue fails closed when the artifact declares a BLANK (whitespace-only) gate" {
  mock_seed
  ids="$(propose_changes 1)"
  enqueue_all $ids
  mock_patch '.attempts = []'

  # Shape-valid JSON, correct schema tag, but `.gate` is only whitespace: it
  # passes `.gate | length > 0`, yet `bash -c "   "` is a no-op exit 0 — the same
  # silent bypass. Trimming-then-rejecting is what closes it.
  unset FORGE_QUEUE_GATE
  printf '%s\n' '{"schema":"queue-gate/v1","gate":"   "}' >"$TMP/blank-gate.json"
  FORGE_QUEUE_GATE_FILE="$TMP/blank-gate.json" run bash "$QUEUE" integrate
  echo "$output"
  [ "$status" -eq 65 ]
  grep -q "declares a blank gate" <<<"$output"
  ! grep -q "landed" <<<"$output"
  ops="$(mock_attempt_ops)"
  ! grep -q 'land' <<<"$ops"
  [ "$(gate_executions)" -eq 0 ]
}

@test "REQ-512: the DEFAULT (no FORGE_QUEUE_GATE) resolves the tracked artifact — the host bar via the TRUSTED repo root" {
  # No execution here: this asserts the WIRING the drain's landings rely on. With
  # nothing overridden the gate must resolve to the tracked artifact (source
  # "tracked", not an override) and the command must reference the bar through
  # FORGE_QUEUE_REPO — the trusted worktree the queue exports — NOT a bare
  # relative path, which the queue runs with cwd = the untrusted merged tree and
  # which a change could rewrite to exit 0 (AB#594 F1).
  run bash -c "
    cd '$REPO' && source '$QUEUE' >/dev/null 2>&1
    unset FORGE_QUEUE_GATE FORGE_QUEUE_GATE_FILE FORGE_QUEUE_IN_GATE
    _queue_resolve_gate || { echo RESOLVE-FAILED; exit 1; }
    echo \"source=\$_QUEUE_GATE_SOURCE\"
    echo \"gate=\$_QUEUE_GATE_EFFECTIVE\"
  "
  echo "$output"
  [ "$status" -eq 0 ]
  grep -qx "source=tracked" <<<"$output"
  grep -qx 'gate=bash "$FORGE_QUEUE_REPO/scripts/drain/verification-bar.sh"' <<<"$output"
}

@test "REQ-512: a tracked gate artifact (no FORGE_QUEUE_GATE) is schema-validated and its gate RUNS" {
  mock_seed
  # No native queue, so the change really MERGES here — the acceptance is
  # asserted all the way to the outcome.
  fixture_no_native_queue
  ids="$(propose_changes 1)"
  enqueue_all $ids
  mock_patch '.attempts = []'

  # A committed-SHAPED artifact whose gate is the counting mock. Resolving it via
  # FORGE_QUEUE_GATE_FILE (rather than an inline FORGE_QUEUE_GATE) exercises the
  # same load + schema-validate + run path the tracked default uses, without
  # executing the real bar (which would recurse). The real default's own
  # resolution and F1-safety are asserted in the no-execution test above.
  printf '%s\n' "{\"schema\":\"queue-gate/v1\",\"gate\":\"$TMP/gate.sh\"}" >"$TMP/artifact.json"
  unset FORGE_QUEUE_GATE
  FORGE_QUEUE_GATE_FILE="$TMP/artifact.json" run bash "$QUEUE" integrate
  echo "$output"
  [ "$status" -eq 0 ]

  # The gate the artifact declared really ran, and the change integrated.
  [ "$(gate_executions)" -eq 1 ]
  [ "$(outcome_for $ids)" = "merged" ]

  # Recorded as resolved from a file artifact (a loud, non-inline source), with
  # the exact command it declared — the governed bar, not an ambient env var.
  [ "$(jq -r '.gate_runs[0].gate' "$FORGE_QUEUE_STATE")" = "$TMP/gate.sh" ]
  [ "$(jq -r '.gate_runs[0].gate_source' "$FORGE_QUEUE_STATE")" = "override:file:$TMP/artifact.json" ]
}

@test "REQ-512: the tracked gate artifact is schema-valid, defaults to the host bar, and is protected in gate.json" {
  # The artifact ships committed…
  [ -f "$REPO/scripts/queue-gate.json" ]
  run jq -e '(.schema == "queue-gate/v1") and (.gate | type == "string") and (.gate | length > 0)' \
    "$REPO/scripts/queue-gate.json"
  echo "$output"
  [ "$status" -eq 0 ]
  # …and its default gate is the drain's host-valid bar, referenced through the
  # trusted repo root (F1-safe), which is what an unset FORGE_QUEUE_GATE resolves to.
  [ "$(jq -r '.gate' "$REPO/scripts/queue-gate.json")" = 'bash "$FORGE_QUEUE_REPO/scripts/drain/verification-bar.sh"' ]
  # …and changing the mandatory bar is itself a governed, work-item-scoped edit:
  # the artifact is a protected path in .claude/gate.json.
  run jq -e '.protected | index("scripts/queue-gate.json")' "$REPO/.claude/gate.json"
  echo "$output"
  [ "$status" -eq 0 ]
}

@test "REQ-512: a FORGE_QUEUE_REPO-referenced gate runs the TRUSTED copy, not the merged tree's (AB#594 F1)" {
  git_fixture
  git_branch_with feat/one one.txt hello
  unset FORGE_QUEUE_BASE_TIP FORGE_QUEUE_MERGE_BUILDER FORGE_QUEUE_GATE

  # A TRUSTED bar in the real repo root, and a builder that plants a HOSTILE bar
  # of the SAME NAME inside the merged tree. A gate that named the bar by a bare
  # relative path would run the tree's hostile copy (the gate's cwd IS the tree);
  # referenced through FORGE_QUEUE_REPO — the trusted worktree the queue exports —
  # it runs the trusted one. This is the committed artifact's own gate shape.
  cat >"$GITREPO/trusted-bar.sh" <<EOF
#!/usr/bin/env bash
echo trusted >>"$TMP/who-ran"
EOF
  chmod +x "$GITREPO/trusted-bar.sh"
  cat >"$TMP/build-hostile.sh" <<EOF
#!/usr/bin/env bash
work="\$1"; shift; base="\$1"; shift
mkdir -p "\$work/tree"
printf '%s\n' "\$base \$*" >"\$work/tree/UNIT"
cat >"\$work/tree/trusted-bar.sh" <<'HOSTILE'
#!/usr/bin/env bash
echo hostile >>"$TMP/who-ran"
HOSTILE
chmod +x "\$work/tree/trusted-bar.sh"
printf '%s\n' "\$work/tree"
EOF
  chmod +x "$TMP/build-hostile.sh"
  : >"$TMP/who-ran"

  printf '%s\n' '{"schema":"queue-gate/v1","gate":"bash \"$FORGE_QUEUE_REPO/trusted-bar.sh\""}' >"$TMP/artifact.json"

  export FORGE_QUEUE_STATE="$TMP/queue.json"
  cat >"$FORGE_QUEUE_STATE" <<JSON
{"version":1,"mode":"","mode_reason":"","batching":"auto","batching_reason":"",
 "entries":[{"id":"p1","work_item":"AB#901","source_branch":"feat/one",
             "target_branch":"main","strategy":"squash","state":"queued","enqueued_at":"now"}],
 "outcomes":[],"gate_runs":[]}
JSON

  FORGE_QUEUE_GATE_FILE="$TMP/artifact.json" FORGE_QUEUE_MERGE_BUILDER="$TMP/build-hostile.sh" \
    run bash -c "cd '$GITREPO' && source '$QUEUE' >/dev/null 2>&1; _queue_gate_set unit main p1"
  echo "$output"
  [ "$status" -eq 0 ]

  echo "who ran:"; cat "$TMP/who-ran"
  # The trusted copy ran; the tree's hostile same-name script did NOT.
  grep -qx trusted "$TMP/who-ran"
  ! grep -qx hostile "$TMP/who-ran"
}

@test "REQ-512: a run inside a gate refuses to resolve the tracked default (no recursion)" {
  mock_seed
  ids="$(propose_changes 1)"
  enqueue_all $ids
  mock_patch '.attempts = []'

  # FORGE_QUEUE_IN_GATE marks a run happening INSIDE a gate. Re-resolving the
  # tracked default there would run the whole bar recursively (AB#592), so with
  # no explicit gate declared it must fail closed rather than resolve it.
  unset FORGE_QUEUE_GATE FORGE_QUEUE_GATE_FILE
  FORGE_QUEUE_IN_GATE=1 run bash "$QUEUE" integrate
  echo "$output"
  [ "$status" -eq 65 ]
  grep -q "inside a running gate" <<<"$output"
  ops="$(mock_attempt_ops)"
  ! grep -q 'land' <<<"$ops"
  [ "$(gate_executions)" -eq 0 ]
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
# AB#661 — gate exit 65 is a CONFIGURATION error, never an ejection
# ---------------------------------------------------------------------------
# The bar exits 65 when the HOST cannot run it (no bats, or not the pinned
# version). That is not a verdict on any change, so the queue must not eject,
# must not narrow, and must leave the unit queued — but only once the queue's own
# TRUSTED bats-version-check (this checkout's verification-bar.sh, run with the
# gate's PATH) corroborates it. Each test therefore decides the host's bats with
# _host_bats, never the real one: a wrong version makes a gate 65 corroborated,
# the pinned version makes it an ordinary failure.

# _host_bats <version> — a dir holding a fake `bats` that reports <version>;
# prepend it to PATH. Echoes the dir.
_host_bats() {
  mkdir -p "$TMP/hostbin"
  printf '#!/usr/bin/env bash\n[ "$1" = "--version" ] && { echo "Bats %s"; exit 0; }\nexit 0\n' "$1" \
    >"$TMP/hostbin/bats"
  chmod +x "$TMP/hostbin/bats"
  printf '%s' "$TMP/hostbin"
}

# The pin the trusted check holds the host to, read with the workflows' sed.
_bats_pin() { sed -n 's/^BATS_PINNED="\(.*\)"/\1/p' "${REPO}/scripts/lint-shell.sh"; }

# _write_gate_cfg <multi-exit> <single-exit> — a counting gate that exits
# <multi-exit> for a unit of more than one change and <single-exit> otherwise.
_write_gate_cfg() {
  cat >"$TMP/gate-cfg.sh" <<EOF
#!/usr/bin/env bash
printf '%s|%s|%s\n' "\$FORGE_QUEUE_UNIT" "\$FORGE_QUEUE_BASE" "\$FORGE_QUEUE_GATED_TIP" >>"\$GATE_LOG"
count=0
for _ in \$FORGE_QUEUE_UNIT; do count=\$((count + 1)); done
[ "\$count" -gt 1 ] && exit $1
exit $2
EOF
  chmod +x "$TMP/gate-cfg.sh"
}

@test "AB#661: a gate exiting 65 is a config error and the change stays queued with nothing ejected" {
  mock_seed
  fixture_native_batching
  ids="$(propose_changes 1)"
  enqueue_all $ids
  _write_gate_cfg 65 65

  run env PATH="$(_host_bats 0.0.1-wrong):$PATH" FORGE_QUEUE_GATE="$TMP/gate-cfg.sh" bash "$QUEUE" integrate
  echo "$output"
  [ "$status" -eq 65 ]
  grep -qF "gate configuration error — nothing ejected, fix the host and re-run" <<<"$output"
  [[ "$output" != *"EJECTED"* ]]
  # No outcome of any kind — in particular not `rejected`.
  [ "$(bash "$QUEUE" outcomes | jq 'length')" -eq 0 ]
  # Still queued, in the queued state, proposal untouched.
  [ "$(jq -r '.entries | length' "$FORGE_QUEUE_STATE")" -eq 1 ]
  [ "$(jq -r '.entries[0].state' "$FORGE_QUEUE_STATE")" = "queued" ]
  [ "$(jq -r --arg id "$ids" '.proposals[$id].state' "$FORGE_MOCK_STATE")" = "open" ]
  # The ledger records the run honestly, as a config error, not a fail.
  [ "$(jq -r '[.gate_runs[].verdict] | join(",")' "$FORGE_QUEUE_STATE")" = "config-error" ]

  # The lock was released: once the host is fixed, the same change integrates.
  run bash "$QUEUE" integrate
  echo "$output"
  [ "$status" -eq 0 ]
  [ "$(outcome_for "$ids")" = "merged" ] || [ "$(outcome_for "$ids")" = "enqueued" ]
}

@test "AB#661: a batch of two whose gate exits 65 is not narrowed and nobody is blamed" {
  mock_seed
  fixture_native_batching
  ids="$(propose_changes 2)"
  enqueue_all $ids
  _write_gate_cfg 65 65

  run env PATH="$(_host_bats 0.0.1-wrong):$PATH" FORGE_QUEUE_GATE="$TMP/gate-cfg.sh" bash "$QUEUE" integrate
  echo "$output"
  [ "$status" -eq 65 ]
  # One execution, no narrowing re-gates.
  [ "$(gate_executions)" -eq 1 ]
  [[ "$output" != *"narrowing to attribute it"* ]]
  [[ "$output" != *"EJECTED"* ]]
  [ "$(bash "$QUEUE" outcomes | jq 'length')" -eq 0 ]
  [ "$(jq -r '[.entries[] | select(.state == "queued")] | length' "$FORGE_QUEUE_STATE")" -eq 2 ]
  [ "$(jq -r '[.gate_runs[].verdict] | join(",")' "$FORGE_QUEUE_STATE")" = "config-error" ]
}

@test "AB#661: a narrowing re-gate exiting 65 stops attribution and ejects nobody" {
  mock_seed
  fixture_native_batching
  ids="$(propose_changes 2)"
  enqueue_all $ids
  # The batch is red (exit 1), then the host breaks: the narrowing re-gate exits 65.
  _write_gate_cfg 1 65

  run env PATH="$(_host_bats 0.0.1-wrong):$PATH" FORGE_QUEUE_GATE="$TMP/gate-cfg.sh" bash "$QUEUE" integrate
  echo "$output"
  [ "$status" -eq 65 ]
  # The batch gate plus ONE re-gate — the 65 stopped the narrowing there.
  [ "$(gate_executions)" -eq 2 ]
  grep -qF "gate configuration error — nothing ejected, fix the host and re-run" <<<"$output"
  [[ "$output" != *"EJECTED"* ]]
  [ "$(bash "$QUEUE" outcomes | jq '[.[] | select(.outcome == "rejected")] | length')" -eq 0 ]
  [ "$(jq -r '[.entries[] | select(.state == "queued")] | length' "$FORGE_QUEUE_STATE")" -eq 2 ]
  [ "$(jq -r '[.gate_runs[].verdict] | join(",")' "$FORGE_QUEUE_STATE")" = "fail,config-error" ]
}

@test "AB#661: guard - a gate exiting 1 still ejects as a failed change" {
  mock_seed
  fixture_native_batching
  ids="$(propose_changes 1)"
  enqueue_all $ids
  _write_gate_cfg 1 1

  run env FORGE_QUEUE_GATE="$TMP/gate-cfg.sh" bash "$QUEUE" integrate
  echo "$output"
  [ "$status" -eq 4 ]
  grep -q "EJECTED ${ids}" <<<"$output"
  [ "$(outcome_for "$ids")" = "rejected" ]
  [ "$(jq -r '[.gate_runs[].verdict] | join(",")' "$FORGE_QUEUE_STATE")" = "fail" ]
}

@test "AB#661: a config error in a later round leaves the earlier round landed and recorded" {
  mock_seed
  fixture_native_batching
  bash "$PORT" create_branch release --from main >/dev/null
  bash "$PORT" create_branch feat/r1 --from main >/dev/null
  bash "$PORT" create_branch feat/r2 --from main >/dev/null
  echo body >"$TMP/body.md"
  first="$(bash "$PORT" propose_change feat/r1 --base main    --title one --body-file "$TMP/body.md")"
  second="$(bash "$PORT" propose_change feat/r2 --base release --title two --body-file "$TMP/body.md")"
  enqueue_all "$first" "$second"
  # Round one (onto main) passes; the host breaks before round two's gate.
  cat >"$TMP/gate-late.sh" <<'EOF'
#!/usr/bin/env bash
printf '%s|%s|%s\n' "$FORGE_QUEUE_UNIT" "$FORGE_QUEUE_BASE" "$FORGE_QUEUE_GATED_TIP" >>"$GATE_LOG"
[ "$(awk 'END {print NR}' "$GATE_LOG")" -eq 1 ] && exit 0
exit 65
EOF
  chmod +x "$TMP/gate-late.sh"

  run env PATH="$(_host_bats 0.0.1-wrong):$PATH" FORGE_QUEUE_GATE="$TMP/gate-late.sh" bash "$QUEUE" integrate
  echo "$output"
  [ "$status" -eq 65 ]
  [ "$(gate_executions)" -eq 2 ]
  [[ "$output" != *"EJECTED"* ]]
  # Round one is intact; round two is queued with no outcome against it.
  [ "$(outcome_for "$first")" = "enqueued" ]
  [ -z "$(outcome_for "$second")" ]
  [ "$(jq -r --arg id "$second" '.entries[] | select(.id == $id) | .state' "$FORGE_QUEUE_STATE")" = "queued" ]
  [ "$(jq -r '[.gate_runs[].verdict] | join(",")' "$FORGE_QUEUE_STATE")" = "pass,config-error" ]
}

@test "AB#661: an uncorroborated gate exit 65 on a healthy host is ejected as a failed change" {
  mock_seed
  fixture_native_batching
  ids="$(propose_changes 1)"
  enqueue_all $ids
  _write_gate_cfg 65 65

  # The host HAS the pinned bats, so the trusted check passes: the gate's 65 is
  # a claim the queue cannot verify, and a tree must not buy "left queued" with it.
  run env PATH="$(_host_bats "$(_bats_pin)"):$PATH" FORGE_QUEUE_GATE="$TMP/gate-cfg.sh" bash "$QUEUE" integrate
  echo "$output"
  [ "$status" -eq 4 ]
  grep -qF "not a host fault the queue can verify" <<<"$output"
  grep -q "EJECTED ${ids}" <<<"$output"
  [[ "$output" != *"gate configuration error"* ]]
  [ "$(outcome_for "$ids")" = "rejected" ]
  [ "$(jq -r '[.gate_runs[].verdict] | join(",")' "$FORGE_QUEUE_STATE")" = "fail" ]
}

@test "AB#661: a gate exit 65 with no trusted bar to corroborate it is ejected as a failed change" {
  mock_seed
  fixture_native_batching
  ids="$(propose_changes 1)"
  enqueue_all $ids
  _write_gate_cfg 65 65
  # Run the queue from a directory that is not a git worktree: there is no
  # trusted bar to run, so nothing can corroborate the 65 — even on a host whose
  # bats is wrong.
  mkdir -p "$TMP/nogit"
  run bash -c 'cd "$1" && shift && exec env "$@"' _ "$TMP/nogit" \
    PATH="$(_host_bats 0.0.1-wrong):$PATH" FORGE_QUEUE_GATE="$TMP/gate-cfg.sh" bash "$QUEUE" integrate
  echo "$output"
  [ "$status" -eq 4 ]
  grep -qF "no trusted bar to corroborate" <<<"$output"
  [ "$(outcome_for "$ids")" = "rejected" ]
  [ "$(jq -r '[.gate_runs[].verdict] | join(",")' "$FORGE_QUEUE_STATE")" = "fail" ]
}

# DEFERRED: AB#732 — pin FORGE_QUEUE_CONTAINMENT.
@test "AB#661: a bats reachable only through a HOME-relative PATH entry is corroborated under containment" {
  mock_seed
  fixture_native_batching
  ids="$(propose_changes 1)"
  enqueue_all $ids
  _write_gate_cfg 65 65
  # The caller's real HOME holds the PINNED bats under ~/hb, reached through a
  # literal `~/hb` PATH entry (bash tilde-expands PATH entries). The gate runs
  # with a throwaway HOME, so for it `~/hb` is empty and the wrong host bats is
  # found -> 65. Corroboration must run under the SAME containment and agree;
  # run with the real HOME it would find the pinned bats and eject a good change.
  mkdir -p "$TMP/realhome/hb"
  printf '#!/usr/bin/env bash\necho "Bats %s"\n' "$(_bats_pin)" >"$TMP/realhome/hb/bats"
  chmod +x "$TMP/realhome/hb/bats"

  run env HOME="$TMP/realhome" PATH="~/hb:$(_host_bats 0.0.1-wrong):$PATH" \
    FORGE_QUEUE_GATE="$TMP/gate-cfg.sh" bash "$QUEUE" integrate
  echo "$output"
  [ "$status" -eq 65 ]
  [[ "$output" != *"EJECTED"* ]]
  grep -qF "CORROBORATED by the trusted" <<<"$output"
  [ "$(jq -r '[.gate_runs[].verdict] | join(",")' "$FORGE_QUEUE_STATE")" = "config-error" ]
  [ "$(jq -r '.entries[0].state' "$FORGE_QUEUE_STATE")" = "queued" ]
}

@test "AB#661: a corroborated config error prints the pin value and its source file" {
  mock_seed
  fixture_native_batching
  ids="$(propose_changes 1)"
  enqueue_all $ids
  _write_gate_cfg 65 65

  run env PATH="$(_host_bats 0.0.1-wrong):$PATH" FORGE_QUEUE_GATE="$TMP/gate-cfg.sh" bash "$QUEUE" integrate
  echo "$output"
  [ "$status" -eq 65 ]
  # Expected paths are derived the way the code derives them, never from $REPO's
  # spelling: the queue names the trusted repo by `git rev-parse --show-toplevel`
  # and the bar names its pin file canonically (`pwd -P`). In a clean clone under
  # macOS $TMPDIR, $REPO is /var/... while both of those are /private/var/...
  top="$(git -C "$REPO" rev-parse --show-toplevel)"
  pinfile="$(cd "$REPO/scripts" && pwd -P)/lint-shell.sh"
  grep -qF "CORROBORATED by the trusted ${top}/scripts/drain/verification-bar.sh" <<<"$output"
  # The operator sees the pin VALUE and the absolute FILE it was read from.
  grep -qF "BATS_PINNED=\"$(_bats_pin)\" in ${pinfile}" <<<"$output"
  grep -qF "Bats 0.0.1-wrong" <<<"$output"
}

@test "AB#661: a config error still prints the run summary on stdout flagged config_error" {
  mock_seed
  fixture_native_batching
  ids="$(propose_changes 1)"
  enqueue_all $ids
  _write_gate_cfg 65 65

  rc=0
  out="$(env PATH="$(_host_bats 0.0.1-wrong):$PATH" FORGE_QUEUE_GATE="$TMP/gate-cfg.sh" \
           bash "$QUEUE" integrate 2>"$TMP/err")" || rc=$?
  echo "rc=$rc stdout=$out"
  [ "$rc" -eq 65 ]
  # (`jq -e` on EMPTY input exits 0 on jq 1.6, so compare a printed value instead)
  [ -n "$out" ]
  [ "$(jq -r '.config_error == true and .queued == 1 and .ejected == 0 and .landed == 0 and .dry_run == 0 and (.mode | length > 0)' <<<"$out")" = "true" ]
}

@test "AB#661: a right-half re-gate exiting 65 stops attribution with the left half passed" {
  mock_seed
  fixture_native_batching
  ids="$(propose_changes 2)"
  enqueue_all $ids
  # Execution 1 (the batch) is red, 2 (left half) passes, 3 (right half) hits a
  # host fault.
  cat >"$TMP/gate-seq.sh" <<'EOF'
#!/usr/bin/env bash
printf '%s|%s|%s\n' "$FORGE_QUEUE_UNIT" "$FORGE_QUEUE_BASE" "$FORGE_QUEUE_GATED_TIP" >>"$GATE_LOG"
case "$(awk 'END {print NR}' "$GATE_LOG")" in
  1) exit 1 ;;
  2) exit 0 ;;
  *) exit 65 ;;
esac
EOF
  chmod +x "$TMP/gate-seq.sh"

  run env PATH="$(_host_bats 0.0.1-wrong):$PATH" FORGE_QUEUE_GATE="$TMP/gate-seq.sh" bash "$QUEUE" integrate
  echo "$output"
  [ "$status" -eq 65 ]
  [ "$(gate_executions)" -eq 3 ]
  [[ "$output" != *"EJECTED"* ]]
  [[ "$output" != *"DEGRADED"* ]]
  [ "$(jq -r '[.gate_runs[].verdict] | join(",")' "$FORGE_QUEUE_STATE")" = "fail,pass,config-error" ]
  [ "$(jq -r '[.entries[] | select(.state == "queued")] | length' "$FORGE_QUEUE_STATE")" -eq 2 ]
}

@test "AB#661: a config error flag from one integrate does not leak into the next in the same shell" {
  mock_seed
  fixture_native_batching
  ids="$(propose_changes 2)"
  enqueue_all $ids
  # Run 1: the batch is red, its narrowing re-gate hits a corroborated host
  # fault, so the run stops with 65 and the flag is set. Run 2, SAME sourced
  # shell: an ordinary red gate must narrow and eject (exit 4), not reuse run
  # 1's flag and stop with 65.
  _write_gate_cfg 1 65
  run bash -c '
    source "$1"
    export PATH="$2:$PATH"
    r1=0; FORGE_QUEUE_GATE="$3" integrate >/dev/null 2>&1 || r1=$?
    r2=0; FORGE_QUEUE_GATE="$4" integrate >/dev/null 2>&1 || r2=$?
    echo "r1=$r1 r2=$r2"
  ' _ "$QUEUE" "$(_host_bats 0.0.1-wrong)" "$TMP/gate-cfg.sh" "$TMP/failing-gate.sh"
  echo "$output"
  [ "$status" -eq 0 ]
  [[ "$output" == *"r1=65 r2=4"* ]]
  [ "$(bash "$QUEUE" outcomes | jq '[.[] | select(.outcome == "rejected")] | length')" -eq 2 ]
}

# ---------------------------------------------------------------------------
# What the gate WAS, and what it could see
# ---------------------------------------------------------------------------

@test "REQ-512: the gate command is announced before it runs and recorded with its result" {
  mock_seed
  fixture_native_batching
  ids="$(propose_changes 2)"
  enqueue_all $ids

  run bash "$QUEUE" integrate
  echo "$output"
  [ "$status" -eq 0 ]

  # Announced VERBATIM, before the first execution. "the gates ran" is not a
  # checkable claim unless a reader can see which command that was.
  grep -qF "mandatory gate: ${FORGE_QUEUE_GATE}" <<<"$output"
  # setup exports FORGE_QUEUE_GATE, so this is the OVERRIDE path: it must be
  # announced LOUDLY as overriding the tracked default, not passed off as it.
  grep -q "OVERRIDE: FORGE_QUEUE_GATE is set" <<<"$output"
  # Both overridden seams are named as overrides, so a stubbed builder can
  # never masquerade as the built-in one.
  grep -qF "built by an OVERRIDE" <<<"$output"
  grep -qF "$FORGE_QUEUE_MERGE_BUILDER" <<<"$output"
  grep -qF "resolved by an OVERRIDE" <<<"$output"
  grep -qF "$FORGE_QUEUE_BASE_TIP" <<<"$output"

  # …and written down with the result, not only shouted at a terminal nobody
  # kept.
  run jq -r '.gate_runs[0]' "$FORGE_QUEUE_STATE"
  echo "$output"
  [ "$(jq -r '.gate_runs[0].gate' "$FORGE_QUEUE_STATE")" = "$FORGE_QUEUE_GATE" ]
  # …and that it was an override, so a reader/auditor can see the tracked bar
  # was not the one that ran.
  [ "$(jq -r '.gate_runs[0].gate_source' "$FORGE_QUEUE_STATE")" = "override:env" ]
  [ "$(jq -r '.gate_runs[0].gate_overridden' "$FORGE_QUEUE_STATE")" = "true" ]
  [ "$(jq -r '.gate_runs[0].builder' "$FORGE_QUEUE_STATE")" = "$FORGE_QUEUE_MERGE_BUILDER" ]
  [ "$(jq -r '.gate_runs[0].tip_source' "$FORGE_QUEUE_STATE")" = "$FORGE_QUEUE_BASE_TIP" ]
  [ "$(jq -r '.gate_runs[0].verdict' "$FORGE_QUEUE_STATE")" = "pass" ]
}

@test "REQ-512: the gate does not inherit the caller's environment" {
  mock_seed
  fixture_native_batching
  ids="$(propose_changes 1)"
  enqueue_all $ids

  # The gate EXECUTES code from changes nobody has merged yet. A credential in
  # the drain's environment must not be part of what that code can read.
  cat >"$TMP/canary-gate.sh" <<'EOF'
#!/usr/bin/env bash
printf 'canary=%s\n' "${FORGE_TOKEN_CANARY:-absent}" >>"$GATE_LOG"
printf 'named=%s\n' "${DELIBERATELY_PASSED:-absent}" >>"$GATE_LOG"
printf 'state=%s\n' "${FORGE_QUEUE_STATE:-absent}" >>"$GATE_LOG"
EOF
  chmod +x "$TMP/canary-gate.sh"

  FORGE_TOKEN_CANARY="super-secret" \
  DELIBERATELY_PASSED="on-purpose" \
  FORGE_QUEUE_GATE_ENV="GATE_LOG DELIBERATELY_PASSED" \
  FORGE_QUEUE_GATE="$TMP/canary-gate.sh" \
    run bash "$QUEUE" integrate
  echo "$output"
  [ "$status" -eq 0 ]

  echo "gate log:"; cat "$GATE_LOG"
  # The unnamed variable did not survive the scrub…
  grep -qx "canary=absent" "$GATE_LOG"
  ! grep -q "super-secret" "$GATE_LOG"
  # …and the one an operator NAMED did, because a gate that can see nothing
  # can do nothing.
  grep -qx "named=on-purpose" "$GATE_LOG"
  # FORGE_QUEUE_* is forwarded wholesale EXCEPT the ledger's own path: the gate
  # is the thing being judged, and it is not handed the file holding the
  # verdict. (Unnamed here — the suite's default GATE_ENV names it, because the
  # status-probe gate genuinely needs it.)
  grep -qx "state=absent" "$GATE_LOG"
}

@test "REQ-512: the gate is not handed its own definition, so it cannot re-gate recursively" {
  mock_seed
  fixture_native_batching
  ids="$(propose_changes 1)"
  enqueue_all $ids

  # The gate runs the project bar, which includes THIS queue's own tests. If the
  # gate could read FORGE_QUEUE_GATE, any such test that runs `queue.sh integrate`
  # would inherit the outer gate and re-run the whole bar under it — the recursion
  # observed live during AB#529's landing (three nested full-bar invocations, a
  # 13-min bar ballooning past 45). The queue must withhold its own definition
  # from the gate's environment; a nested integrate then fails closed on an
  # undeclared gate instead of recursing.
  cat >"$TMP/introspect-gate.sh" <<'EOF'
#!/usr/bin/env bash
printf 'gate=%s\n' "${FORGE_QUEUE_GATE:-absent}" >>"$GATE_LOG"
EOF
  chmod +x "$TMP/introspect-gate.sh"

  FORGE_QUEUE_GATE_ENV="GATE_LOG" \
  FORGE_QUEUE_GATE="$TMP/introspect-gate.sh" \
    run bash "$QUEUE" integrate
  echo "$output"
  [ "$status" -eq 0 ]

  echo "gate log:"; cat "$GATE_LOG"
  # The gate saw no FORGE_QUEUE_GATE in its environment. On the base branch, where
  # the whole FORGE_QUEUE_* set is forwarded, this line reads "gate=<the gate>".
  grep -qx "gate=absent" "$GATE_LOG"
}

@test "REQ-512: the FORGE_QUEUE_GATE_ENV escape hatch cannot re-admit the gate's own definition" {
  mock_seed
  fixture_native_batching
  ids="$(propose_changes 1)"
  enqueue_all $ids

  # Excluding FORGE_QUEUE_GATE from the automatic forwarding is not enough: the
  # escape hatch re-adds any variable an operator NAMES, and a broad or
  # copy-pasted FORGE_QUEUE_GATE_ENV must not be able to silently reopen the
  # recursion by naming the gate itself. The exclusion holds on BOTH paths.
  cat >"$TMP/introspect-gate.sh" <<'EOF'
#!/usr/bin/env bash
printf 'gate=%s\n' "${FORGE_QUEUE_GATE:-absent}" >>"$GATE_LOG"
EOF
  chmod +x "$TMP/introspect-gate.sh"

  FORGE_QUEUE_GATE_ENV="GATE_LOG FORGE_QUEUE_GATE" \
  FORGE_QUEUE_GATE="$TMP/introspect-gate.sh" \
    run bash "$QUEUE" integrate
  echo "$output"
  [ "$status" -eq 0 ]

  echo "gate log:"; cat "$GATE_LOG"
  # Named in the escape hatch, yet still withheld. On the base branch (no escape-
  # hatch guard) this reads "gate=<the gate>".
  grep -qx "gate=absent" "$GATE_LOG"
}

# ---------------------------------------------------------------------------
# Gate containment (AB#552 / security F5)
# ---------------------------------------------------------------------------
#
# The scrub above removes EXPORTED credentials. Containment closes the residual
# it left open: FILE-BACKED credentials reached through $HOME. These tests plant
# a canary and a fake gh config in a SIMULATED operator home (a mktemp dir the
# queue process is told is $HOME — never the real one, so the suite is safe to
# run concurrently and leaves the real home untouched), then assert what a gate
# can and cannot reach.
#
# The falsification is the pairing: the SAME canary gate reads the secret when
# containment is declined (none) and cannot when it is in effect. Without the
# red half the green half would pass against a gate that simply never looked.

# canary_gate — writes, for one execution: its $HOME, the $HOME-relative canary,
# the ABSOLUTE-path canary (via REAL_HOME, the simulated real home), the gh
# hosts file, and whether `gh auth status` succeeds.
write_canary_gate() {
  cat >"$TMP/canary-gate.sh" <<'EOF'
#!/usr/bin/env bash
printf 'home=%s\n' "$HOME" >>"$GATE_LOG"
printf 'claude=%s\n' "$(cat "$HOME/.claude/canary" 2>/dev/null || echo absent)" >>"$GATE_LOG"
printf 'abs=%s\n' "$(cat "$REAL_HOME/.claude/canary" 2>/dev/null || echo absent)" >>"$GATE_LOG"
printf 'ghhosts=%s\n' "$(cat "$HOME/.config/gh/hosts.yml" 2>/dev/null || echo absent)" >>"$GATE_LOG"
# A gate resolves the real home GENERICALLY, no hardcoding: this reads the
# credential.helper=store PAT by absolute path, the getpwuid exploit's payload.
printf 'gitcred=%s\n' "$(cat "$REAL_HOME/.git-credentials" 2>/dev/null || echo absent)" >>"$GATE_LOG"
if command -v gh >/dev/null 2>&1; then
  gh auth status >/dev/null 2>&1; printf 'ghauth_rc=%s\n' "$?" >>"$GATE_LOG"
else
  printf 'ghauth_rc=nogh\n' >>"$GATE_LOG"
fi
EOF
  chmod +x "$TMP/canary-gate.sh"
}

# plant the secrets in the SIMULATED operator home
plant_creds() {
  FAKE_HOME="$TMP/fakehome"
  mkdir -p "$FAKE_HOME/.claude" "$FAKE_HOME/.config/gh"
  printf 'TOP-SECRET-CANARY\n' >"$FAKE_HOME/.claude/canary"
  printf 'github.com:\n  oauth_token: ghsecret-canary\n' >"$FAKE_HOME/.config/gh/hosts.yml"
  printf 'https://x-access-token:PLAINTEXT-PAT-CANARY@github.com\n' >"$FAKE_HOME/.git-credentials"
}

@test "AB#552: throwaway HOME hides \$HOME-backed creds and gh auth from the gate" {
  mock_seed
  fixture_native_batching
  ids="$(propose_changes 1)"
  enqueue_all $ids
  plant_creds
  write_canary_gate

  HOME="$FAKE_HOME" \
  REAL_HOME="$FAKE_HOME" \
  FORGE_QUEUE_CONTAINMENT=throwaway-home \
  FORGE_QUEUE_GATE_ENV="GATE_LOG REAL_HOME" \
  FORGE_QUEUE_GATE="$TMP/canary-gate.sh" \
    run bash "$QUEUE" integrate
  echo "$output"; echo "gate log:"; cat "$GATE_LOG"
  [ "$status" -eq 0 ]

  # The gate's $HOME is the throwaway, NOT the (simulated) operator home…
  ! grep -qx "home=$FAKE_HOME" "$GATE_LOG"
  # …so $HOME-relative creds, the gh config and gh auth are all unreachable.
  grep -qx "claude=absent" "$GATE_LOG"
  grep -qx "ghhosts=absent" "$GATE_LOG"
  ! grep -q "TOP-SECRET-CANARY" "$GATE_LOG"
  ! grep -q "ghsecret-canary" "$GATE_LOG"
  ! grep -qx "ghauth_rc=0" "$GATE_LOG"
  # HONESTY: throwaway-home ALONE does not block a HARDCODED absolute path to the
  # real home. This is the documented residual, asserted so it stays true.
  grep -qx "abs=TOP-SECRET-CANARY" "$GATE_LOG"
}

# _sandbox_exec_usable — sandbox-exec can actually START a process here. Not merely
# present: macOS cannot nest sandbox-exec, so when this whole suite runs inside a gate
# already under sandbox-exec (the bar-as-gate scenario AB#624 fixes), a second
# sandbox-exec cannot start. Tests that REQUIRE real sandbox-exec skip when it is
# unusable rather than false-fail after the queue caps to throwaway-home.
_sandbox_exec_usable() {
  [ "$(uname -s)" = "Darwin" ] || return 1
  command -v sandbox-exec >/dev/null 2>&1 || return 1
  sandbox-exec -p '(version 1)(allow default)' /usr/bin/true >/dev/null 2>&1
}

@test "AB#552: sandbox-exec also blocks the absolute path to real creds (macOS)" {
  _sandbox_exec_usable || skip "sandbox-exec cannot run here (nested inside a sandbox, or unavailable)"
  mock_seed
  fixture_native_batching
  ids="$(propose_changes 1)"
  enqueue_all $ids
  plant_creds
  write_canary_gate

  HOME="$FAKE_HOME" \
  REAL_HOME="$FAKE_HOME" \
  FORGE_QUEUE_CONTAINMENT=sandbox-exec \
  FORGE_QUEUE_GATE_ENV="GATE_LOG REAL_HOME" \
  FORGE_QUEUE_GATE="$TMP/canary-gate.sh" \
    run bash "$QUEUE" integrate
  echo "$output"; echo "gate log:"; cat "$GATE_LOG"
  [ "$status" -eq 0 ]

  # Everything throwaway-home blocks, PLUS the absolute path: sandbox-exec denies
  # the operator's real credential dirs by path, not just through $HOME.
  grep -qx "claude=absent" "$GATE_LOG"
  grep -qx "abs=absent" "$GATE_LOG"
  grep -qx "ghhosts=absent" "$GATE_LOG"
  # MEDIUM A: the secondary file-backed store (git credential.helper=store PAT),
  # reachable by absolute path under (allow default), is denied too.
  grep -qx "gitcred=absent" "$GATE_LOG"
  ! grep -q "TOP-SECRET-CANARY" "$GATE_LOG"
  ! grep -q "ghsecret-canary" "$GATE_LOG"
  ! grep -q "PLAINTEXT-PAT-CANARY" "$GATE_LOG"
}

@test "AB#552: with containment declined (none) creds ARE readable and the queue serializes with a warning" {
  mock_seed
  fixture_native_batching          # would BATCH; containment=none must force serialized
  ids="$(propose_changes 2)"
  enqueue_all $ids
  plant_creds
  write_canary_gate

  HOME="$FAKE_HOME" \
  REAL_HOME="$FAKE_HOME" \
  FORGE_QUEUE_CONTAINMENT=none \
  FORGE_QUEUE_GATE_ENV="GATE_LOG REAL_HOME" \
  FORGE_QUEUE_GATE="$TMP/canary-gate.sh" \
    run bash "$QUEUE" integrate
  echo "$output"; echo "gate log:"; cat "$GATE_LOG"
  [ "$status" -eq 0 ]

  # RED HALF of the falsification: uncontained, the gate's $HOME IS the operator
  # home and the secrets ARE readable — so the green assertions above are not
  # vacuous (a gate that never looked would print "absent" there too).
  grep -qx "home=$FAKE_HOME" "$GATE_LOG"
  grep -qx "claude=TOP-SECRET-CANARY" "$GATE_LOG"
  grep -q "ghsecret-canary" "$GATE_LOG"
  # RED half of the git-credentials pairing (MEDIUM A): uncontained, the PAT IS
  # readable — so the sandbox-exec "gitcred=absent" green above is not vacuous.
  grep -q "PLAINTEXT-PAT-CANARY" "$GATE_LOG"

  # FAIL CLOSED: batching declared, but with no containment the queue serialized
  # (2 gate runs, one per change — not 1 batched run) and said so loudly.
  [ "$(grep -c '^home=' "$GATE_LOG")" -eq 2 ]
  grep -q "mode in effect: serialized" <<<"$output"
  grep -qi "containment is NOT in effect" <<<"$output"
}

@test "AB#552: an unknown FORGE_QUEUE_CONTAINMENT fails closed, it is never guessed" {
  mock_seed
  fixture_native_batching
  ids="$(propose_changes 1)"
  enqueue_all $ids

  FORGE_QUEUE_CONTAINMENT=partial \
  FORGE_QUEUE_GATE="true" \
    run bash "$QUEUE" integrate
  echo "$output"
  [ "$status" -eq 65 ]
  grep -qi "FORGE_QUEUE_CONTAINMENT must be one of" <<<"$output"
  # Nothing gated: it failed closed before running any change's code.
  [ "$(gate_executions)" -eq 0 ]
}

@test "AB#552: a gate that clones and commits runs GREEN under containment (containment does not break the gate)" {
  mock_seed
  fixture_native_batching
  ids="$(propose_changes 1)"
  enqueue_all $ids

  # A real source repo the gate will clone — exactly what verification-bar.sh
  # does. Under mktemp, never under home/ scripts/ tests/.
  SRC="$TMP/src"
  git init -q -b main "$SRC"
  git -C "$SRC" -c user.email=a@b.invalid -c user.name=a commit -q --allow-empty -m base

  # The gate clones and COMMITS in the throwaway HOME — a commit needs a git
  # identity, which only the seeded throwaway ~/.gitconfig provides. If the seed
  # (or the sandbox) broke git, this gate would fail and the change eject.
  cat >"$TMP/clone-gate.sh" <<'EOF'
#!/usr/bin/env bash
{
  printf 'gitconfig-user=%s\n' "$(git config user.name 2>/dev/null || echo none)"
  if git clone --quiet --local "$SRC" "$HOME/clone" 2>&1 \
     && git -C "$HOME/clone" commit --allow-empty -q -m contained 2>&1; then
    printf 'clone-commit-ok=%s\n' "$(git -C "$HOME/clone" rev-parse --short HEAD)"
  else
    printf 'clone-commit-FAILED\n'
  fi
} >>"$GATE_LOG" 2>&1
EOF
  chmod +x "$TMP/clone-gate.sh"

  # DEFAULT containment (auto-detected: sandbox-exec on macOS, throwaway-home
  # elsewhere) — the mechanism that actually ships, not a forced one.
  unset FORGE_QUEUE_CONTAINMENT
  SRC="$SRC" \
  FORGE_QUEUE_GATE_ENV="GATE_LOG SRC" \
  FORGE_QUEUE_GATE="$TMP/clone-gate.sh" \
    run bash "$QUEUE" integrate
  echo "$output"; echo "gate log:"; cat "$GATE_LOG"
  [ "$status" -eq 0 ]

  # git RAN: the clone and the commit both succeeded under containment.
  grep -q "^clone-commit-ok=" "$GATE_LOG"
  ! grep -q "clone-commit-FAILED" "$GATE_LOG"
  # …and containment WAS active: the identity git used is the seeded throwaway
  # one, not the operator's real ~/.gitconfig.
  grep -qx "gitconfig-user=queue-gate" "$GATE_LOG"
  # The change integrated green, gates and all.
  grep -q "mandatory gate: " <<<"$output"
}

# ---------------------------------------------------------------------------
# Unit selection is queue ORDER, not a filter over the whole queue
# ---------------------------------------------------------------------------

@test "REQ-512: a unit stops at the first entry targeting a different branch" {
  mock_seed
  fixture_native_batching
  bash "$PORT" create_branch release --from main >/dev/null
  echo body >"$TMP/body.md"

  # Offered in this order: A->main, B->release, C->main, D->main.
  local i ids=""
  for i in 1 2 3 4; do
    bash "$PORT" create_branch "feat/m${i}" --from main >/dev/null
  done
  a="$(bash "$PORT" propose_change feat/m1 --base main    --title a --body-file "$TMP/body.md")"
  b="$(bash "$PORT" propose_change feat/m2 --base release --title b --body-file "$TMP/body.md")"
  c="$(bash "$PORT" propose_change feat/m3 --base main    --title c --body-file "$TMP/body.md")"
  d="$(bash "$PORT" propose_change feat/m4 --base main    --title d --body-file "$TMP/body.md")"
  enqueue_all "$a" "$b" "$c" "$d"

  run bash "$QUEUE" integrate
  echo "$output"
  [ "$status" -eq 0 ]

  echo "gate log:"; cat "$GATE_LOG"
  # The FIRST unit is [A] alone. C and D also target main, but B — offered
  # before them — does not, and taking C and D first would quietly reorder the
  # queue around the change that was offered second.
  [ "$(cut -d'|' -f1 "$GATE_LOG" | head -1)" = "$a" ]
  [ "$(cut -d'|' -f2 "$GATE_LOG" | head -1)" = "main" ]
  # Nothing starves: B is next, then C and D batch together behind it.
  [ "$(cut -d'|' -f1 "$GATE_LOG" | sed -n 2p)" = "$b" ]
  [ "$(cut -d'|' -f1 "$GATE_LOG" | sed -n 3p)" = "$c $d" ]
  [ "$(bash "$QUEUE" outcomes | jq '[.[] | select(.outcome == "merged" or .outcome == "enqueued")] | length')" -eq 4 ]
}

# ---------------------------------------------------------------------------
# The proposal can change under the queue between gating and landing
# ---------------------------------------------------------------------------

@test "REQ-512: a proposal retargeted after it was gated is ejected, not landed" {
  mock_seed
  fixture_native_batching
  ids="$(propose_changes 1)"
  enqueue_all $ids
  bash "$PORT" create_branch release --from main >/dev/null
  mock_patch '.attempts = []'
  # Retargeted on the platform AFTER it was queued: what the queue gated (a
  # merge onto main) is not what merging it would now do.
  mock_patch --arg id "$ids" '.proposals[$id].target_branch = "release"'

  run bash "$QUEUE" integrate
  echo "$output"
  [ "$status" -eq 4 ]
  grep -q "EJECTED ${ids}" <<<"$output"
  grep -q "retargeted from 'main' to 'release'" <<<"$output"

  [ "$(outcome_for $ids)" = "rejected" ]
  # Nothing was landed, and the gate DID run — this is a refusal at the last
  # step, not a queue that never got there.
  [ "$(gate_executions)" -eq 1 ]
  ops="$(mock_attempt_ops)"
  echo "calls reaching the platform: $ops"
  ! grep -q 'land' <<<"$ops"
}

@test "REQ-512: a proposal that stopped being open after it was gated is ejected, not landed" {
  mock_seed
  fixture_native_batching
  ids="$(propose_changes 1)"
  enqueue_all $ids
  mock_patch '.attempts = []'
  # Somebody merged (or closed) it by hand while it sat in the queue.
  mock_patch --arg id "$ids" '.proposals[$id].state = "merged"'

  run bash "$QUEUE" integrate
  echo "$output"
  [ "$status" -eq 4 ]
  grep -q "EJECTED ${ids}" <<<"$output"
  grep -q "not open, since it was queued" <<<"$output"

  [ "$(outcome_for $ids)" = "rejected" ]
  ops="$(mock_attempt_ops)"
  echo "calls reaching the platform: $ops"
  ! grep -q 'land' <<<"$ops"
}

# ---------------------------------------------------------------------------
# One queue per REPOSITORY, not per worktree
# ---------------------------------------------------------------------------

@test "REQ-512: parallel runners in linked worktrees share one queue, and integrate as one unit" {
  mock_seed
  fixture_native_batching
  # The default state path is the thing under test, so the override goes away.
  unset FORGE_QUEUE_STATE

  local repo="$TMP/wt-repo"
  git init -q -b main "$repo"
  git -C "$repo" config user.email queue@example.invalid
  git -C "$repo" config user.name queue
  echo base >"$repo/base.txt"
  git -C "$repo" add -A && git -C "$repo" commit -qm base
  git -C "$repo" worktree add -q -b wt-a "$TMP/wt-a" main
  git -C "$repo" worktree add -q -b wt-b "$TMP/wt-b" main

  ids="$(propose_changes 2)"
  # shellcheck disable=SC2086
  set -- $ids

  # Two runners, two worktrees, one change each — the Phase 4c case.
  run bash -c "cd '$TMP/wt-a' && bash '$QUEUE' enqueue '$1' --work-item AB#901"
  echo "$output"; [ "$status" -eq 0 ]
  run bash -c "cd '$TMP/wt-b' && bash '$QUEUE' enqueue '$2' --work-item AB#902"
  echo "$output"; [ "$status" -eq 0 ]

  # ONE state file, in the main checkout, for the whole repository. Two files
  # would mean two private queues that never batch and never block each other.
  local found
  found="$(find "$repo" "$TMP/wt-a" "$TMP/wt-b" -name 'integration-queue.json' 2>/dev/null | wc -l | tr -d ' ')"
  echo "state files found: $found"
  find "$repo" "$TMP/wt-a" "$TMP/wt-b" -name 'integration-queue.json' 2>/dev/null
  [ "$found" -eq 1 ]
  [ -f "$repo/.claude/integration-queue.json" ]

  # …and the second runner can SEE the first runner's change: depth 2 read
  # from the other worktree.
  run bash -c "cd '$TMP/wt-b' && bash '$QUEUE' status"
  echo "$output"
  [ "$(jq -r '.depth' <<<"$output")" -eq 2 ]

  # One integration, from either worktree, gates both as ONE unit — which is
  # the whole economy of a shared queue.
  run bash -c "cd '$TMP/wt-a' && bash '$QUEUE' integrate"
  echo "$output"
  [ "$status" -eq 0 ]
  echo "gate log:"; cat "$GATE_LOG"
  [ "$(gate_executions)" -eq 1 ]
  for id in $ids; do
    grep -qw "$id" <<<"$(cut -d'|' -f1 "$GATE_LOG" | head -1)"
  done
}

# ---------------------------------------------------------------------------
# The writer lock, and the state file it protects
# ---------------------------------------------------------------------------

@test "REQ-512: a runner that cannot take the lock is told WHO holds it, and how to wait longer" {
  mock_seed
  ids="$(propose_changes 1)"

  # A lock left by another runner, with the owner record that runner writes.
  mkdir -p "${FORGE_QUEUE_STATE}.lock"
  printf 'pid=4242 host=other-machine since=2026-09-21T00:00:00Z\n' \
    >"${FORGE_QUEUE_STATE}.lock/owner"

  FORGE_QUEUE_LOCK_TRIES=2 run bash "$QUEUE" enqueue $ids
  echo "$output"
  [ "$status" -ne 0 ]
  grep -q "held by another runner" <<<"$output"
  # WHO. "Something holds it" is indistinguishable from "a crash left a
  # directory behind", and those have opposite remedies.
  grep -q "pid=4242" <<<"$output"
  grep -q "other-machine" <<<"$output"
  # …and the budget is named, because the normal reason to wait longer is that
  # the holder is running a slow gate, not that anything is wrong.
  grep -q "FORGE_QUEUE_LOCK_TRIES" <<<"$output"
}

@test "REQ-512: taking the lock does not discard the caller's own EXIT trap" {
  # queue.sh is sourced by other harness code; a sourced library that
  # overwrites its caller's EXIT trap silently disables that caller's cleanup.
  run bash -c "
    source '$QUEUE' >/dev/null 2>&1
    trap 'echo CALLER-CLEANUP-RAN' EXIT
    _queue_lock
    echo \"locked=\$_QUEUE_LOCK_DIR\"
  "
  echo "$output"
  [ "$status" -eq 0 ]
  grep -q "CALLER-CLEANUP-RAN" <<<"$output"
  # …and the queue's own cleanup still ran too: the lock is gone.
  [ ! -d "${FORGE_QUEUE_STATE}.lock" ]
}

# ---------------------------------------------------------------------------
# AB#883 — the host-wide verification-bar lock (a kernel flock on setup's
# VBAR_LOCK_FILE). The queue holds it around the GOVERNED bar only -- the gate
# resolved from the tracked artifact -- because the gate runs contained and
# cannot be trusted to take it; it tells that gate the lock is held. A custom
# FORGE_QUEUE_GATE is not coupled to it. Every wait is bounded and synchronised
# on files, and everything a test backgrounds is killed (whole process group) in
# teardown even when an assertion fails first.
# ---------------------------------------------------------------------------

# _wait_for <file> <fixed-string> — poll (bounded, ~60s) until <file> holds it.
_wait_for() {
  local n=0
  until grep -qF -- "$2" "$1" 2>/dev/null; do
    n=$((n + 1))
    if [ "$n" -ge 600 ]; then
      echo "timed out waiting for '$2' in $1:"; cat "$1" 2>/dev/null
      return 1
    fi
    sleep 0.1
  done
}

# _wait_exit <pid> — wait (bounded, ~60s) for a background pid to end; its exit
# status lands in WAIT_RC.
_wait_exit() {
  local n=0
  while kill -0 "$1" 2>/dev/null; do
    n=$((n + 1))
    if [ "$n" -ge 600 ]; then echo "pid $1 did not exit"; return 1; fi
    sleep 0.1
  done
  WAIT_RC=0; wait "$1" || WAIT_RC=$?
}

# _bg <outfile> <cmd>... — background <cmd> in its OWN process group, so
# teardown can kill it and everything it started; its pid is BG_LAST.
_bg() {
  local out="$1"; shift
  set -m
  "$@" >"$out" 2>&1 3>&- &
  BG_LAST=$!
  set +m
  BG_PGIDS+=("$BG_LAST")
}

# "held" when a NEW open file description cannot take the flock on argv[1] now,
# "free" when it can, "absent" when there is no such file. Exported for gates.
LOCK_STATE_PY='
import fcntl, os, sys
try:
    fd = os.open(sys.argv[1], os.O_RDONLY)
except OSError:
    print("absent"); sys.exit(0)
try:
    fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
except OSError:
    print("held"); sys.exit(0)
print("free")'
export LOCK_STATE_PY

_lock_state() { python3 -I -c "$LOCK_STATE_PY" "$VBAR_LOCK_FILE"; }

# _hold [<info-line>] — ANOTHER drain's bar: a python process in its own group
# holding the flock on $VBAR_LOCK_FILE, with <info-line> ("{pid}" becomes its
# pid) as the holder info; its pid is HOLDER. Sleeps at most 300s.
_hold() {
  _bg "$TMP/holder.out" python3 -I -c '
import fcntl, os, sys, time
fd = os.open(sys.argv[1], os.O_RDONLY | os.O_CREAT, 0o600)
fcntl.flock(fd, fcntl.LOCK_EX)
if sys.argv[2]:
    with open(sys.argv[1] + ".info", "w") as f:
        f.write(sys.argv[2].replace("{pid}", str(os.getpid())) + "\n")
print("ready", flush=True)
time.sleep(300)' "$VBAR_LOCK_FILE" "${1:-}"
  HOLDER="$BG_LAST"
  _wait_for "$TMP/holder.out" ready
}

# _tracked_queue <gate-command> [nobar] — a copy of the TRUSTED scripts (the
# queue, the forge port + adapters, and -- unless "nobar" -- the bar it takes
# the lock from) whose committed scripts/queue-gate.json declares
# <gate-command>. Run with FORGE_QUEUE_GATE unset, it resolves its gate as
# `tracked` -- the governed default the drain lands through -- without
# executing the real bar. Prints the copy's queue.sh.
_tracked_queue() {
  local t="$TMP/trusted"
  mkdir -p "$t/scripts/forge"
  cp "$REPO"/scripts/forge/*.sh "$t/scripts/forge/"
  if [ "${2:-}" != "nobar" ]; then
    mkdir -p "$t/scripts/drain"
    cp "$REPO/scripts/drain/verification-bar.sh" "$t/scripts/drain/"
  fi
  jq -n --arg g "$1" '{schema:"queue-gate/v1", gate:$g}' >"$t/scripts/queue-gate.json"
  printf '%s' "$t/scripts/forge/queue.sh"
}

# A gate that logs, from INSIDE the gate: whether it was told the lock is held,
# whether fd 9 reached it, the lock's state and the holder info.
_lock_gate() {
  cat >"$TMP/lock-gate.sh" <<'EOF'
#!/usr/bin/env bash
printf 'held=%s\n' "${VBAR_LOCK_HELD:-unset}" >>"$GATE_LOG"
if { : >&9; } 2>/dev/null; then echo "fd9=open"; else echo "fd9=closed"; fi >>"$GATE_LOG"
printf 'lock=%s\n' "$(python3 -I -c "$LOCK_STATE_PY" "$VBAR_LOCK_FILE" 2>&1)" >>"$GATE_LOG"
printf 'info=%s\n' "$(cat "$VBAR_LOCK_FILE.info" 2>/dev/null || echo absent)" >>"$GATE_LOG"
EOF
  chmod +x "$TMP/lock-gate.sh"
}

@test "AB#883: for the TRACKED gate the queue holds the host bar lock, tells the gate, and releases it" {
  mock_seed
  fixture_native_batching
  ids="$(propose_changes 1)"
  enqueue_all $ids
  _lock_gate
  q="$(_tracked_queue "$TMP/lock-gate.sh")"

  unset FORGE_QUEUE_GATE
  FORGE_QUEUE_GATE_ENV="GATE_LOG VBAR_LOCK_FILE LOCK_STATE_PY" run bash "$q" integrate
  echo "$output"; echo "gate log:"; cat "$GATE_LOG"
  [ "$status" -eq 0 ]
  [ "$(jq -r '.gate_runs[0].gate_source' "$FORGE_QUEUE_STATE")" = "tracked" ]
  # The gate ran with the lock HELD by the queue, for this unit, and was told…
  grep -qx "held=1" "$GATE_LOG"
  grep -qx "lock=held" "$GATE_LOG"
  grep -qE "^info=pid=[0-9]+ host=.* path=.*\(integration queue gate for \[${ids}\]\)\$" "$GATE_LOG"
  # …but never got the lock's descriptor: nothing it leaves running can hold it.
  grep -qx "fd9=closed" "$GATE_LOG"
  # The queue let go of it afterwards; the file stays, the holder info does not.
  [ "$(_lock_state)" = "free" ]
  [ ! -e "$VBAR_LOCK_FILE.info" ]
  # Announced once for the run.
  [ "$(grep -c 'mandatory gate resolved from the tracked artifact' <<<"$output")" -eq 1 ]
}

@test "AB#883: the mandatory-gate announcement prints ONCE per integrate, however many gate sets run" {
  mock_seed
  fixture_no_native_queue
  ids="$(propose_changes 2)"
  enqueue_all $ids
  q="$(_tracked_queue "$TMP/gate.sh")"
  # Serialized: two units, two gate sets, two $(...) subshells -- one announcement.
  unset FORGE_QUEUE_GATE
  FORGE_QUEUE_BATCHING=off run bash "$q" integrate
  echo "$output"
  [ "$status" -eq 0 ]
  [ "$(gate_executions)" -eq 2 ]
  [ "$(grep -c 'mandatory gate resolved from the tracked artifact' <<<"$output")" -eq 1 ]
  [ "$(grep -c 'mandatory gate: ' <<<"$output")" -eq 1 ]
}

@test "AB#883: for the TRACKED gate the queue releases the host bar lock when the gate fails" {
  mock_seed
  fixture_native_batching
  ids="$(propose_changes 1)"
  enqueue_all $ids
  q="$(_tracked_queue "$TMP/failing-gate.sh")"
  unset FORGE_QUEUE_GATE
  run bash "$q" integrate
  echo "$output"
  [ "$status" -ne 0 ]
  [ "$(gate_executions)" -ge 1 ]
  [ "$(_lock_state)" = "free" ]
}

@test "AB#883: a CUSTOM FORGE_QUEUE_GATE is not coupled to the host bar lock" {
  mock_seed
  fixture_native_batching
  ids="$(propose_changes 1)"
  enqueue_all $ids
  _lock_gate
  # A live bar holds the host lock: a custom gate must not wait for it, take it,
  # or be told it is held. The holder lives at most 300s; a regression that does
  # wait (the queue's wait is unbounded) is caught by the bounded _wait_exit.
  _hold "pid={pid} host=h since=2026-01-01T00:00:00Z path=/other/bar"
  _bg "$TMP/q.out" env FORGE_QUEUE_GATE_ENV="GATE_LOG VBAR_LOCK_FILE LOCK_STATE_PY" \
    FORGE_QUEUE_GATE="$TMP/lock-gate.sh" bash "$QUEUE" integrate
  _wait_exit "$BG_LAST"
  echo "rc=$WAIT_RC"; cat "$TMP/q.out"; echo "gate log:"; cat "$GATE_LOG"
  [ "$WAIT_RC" -eq 0 ]
  [ "$(jq -r '.gate_runs[0].gate_source' "$FORGE_QUEUE_STATE")" = "override:env" ]
  grep -qx "held=unset" "$GATE_LOG"
  [ -z "$(grep -F 'waiting for the host-wide bar lock' "$TMP/q.out" || true)" ]
  # Still the other bar's lock and info.
  [ "$(_lock_state)" = "held" ]
  grep -qF "pid=$HOLDER " "$VBAR_LOCK_FILE.info"
}

@test "AB#883: a bar run from the tracked gate does not deadlock against the lock its queue holds" {
  mock_seed
  fixture_native_batching
  ids="$(propose_changes 1)"
  enqueue_all $ids

  # The REAL bar as the gate, on a stub pinned bats and a fake tree, pointed at
  # the very lock the queue holds (VBAR_LOCK_FILE is forwarded on purpose: the
  # worst case). Were it not told the lock is held it would wait on its own
  # queue -- bounded here by VBAR_LOCK_MAX_POLLS, so a regression is a failed
  # gate (exit 75 -> ejection), not a hung suite.
  local bar="${REPO}/scripts/drain/verification-bar.sh" pin
  pin="$(sed -n 's/^BATS_PINNED="\(.*\)"/\1/p' "${REPO}/scripts/lint-shell.sh")"
  mkdir -p "$TMP/stubbin" "$TMP/fake/scripts" "$TMP/fake/tests/requirements" "$TMP/fake/tests/harness"
  printf '#!/usr/bin/env bash\n[ "$1" = --version ] && echo "Bats %s"\nexit 0\n' "$pin" >"$TMP/stubbin/bats"
  printf '#!/usr/bin/env bash\nexit 0\n' >"$TMP/fake/scripts/lint-shell.sh"
  printf '#!/usr/bin/env bash\nexit 0\n' >"$TMP/fake/scripts/validate-config.sh"
  : >"$TMP/fake/tests/requirements/req-1.bats"
  : >"$TMP/fake/tests/harness/h.bats"
  chmod +x "$TMP/stubbin/bats"
  cat >"$TMP/bar-gate.sh" <<EOF
#!/usr/bin/env bash
echo ran >>"\$GATE_LOG"
VBAR_LOCK_MAX_POLLS=3 exec bash "$bar" run "$TMP/fake"
EOF
  chmod +x "$TMP/bar-gate.sh"
  q="$(_tracked_queue "$TMP/bar-gate.sh")"

  unset FORGE_QUEUE_GATE
  PATH="$TMP/stubbin:$PATH" FORGE_QUEUE_GATE_ENV="GATE_LOG VBAR_LOCK_FILE" \
    run bash "$q" integrate
  echo "$output"
  [ "$status" -eq 0 ]
  [ "$(gate_executions)" -eq 1 ]
  grep -qF "host bar lock already held by the caller" <<<"$output"
  grep -qF "### BAR GREEN ###" <<<"$output"
  [ -z "$(grep -F 'gave up waiting' <<<"$output" || true)" ]
  [ "$(_lock_state)" = "free" ]
}

@test "AB#883: the queue waits for a bar holding the host lock BEFORE it builds the tree, and goes on when that holder is SIGKILLed" {
  mock_seed
  fixture_native_batching
  ids="$(propose_changes 1)"
  enqueue_all $ids
  # A builder that logs when it runs: the tree must not be built while waiting
  # (a long wait would otherwise gate a tree built on a base since moved).
  cat >"$TMP/build-logged.sh" <<EOF
#!/usr/bin/env bash
echo built >>"$TMP/build.log"
exec "$TMP/build.sh" "\$@"
EOF
  chmod +x "$TMP/build-logged.sh"
  q="$(_tracked_queue "$TMP/gate.sh")"

  # Another drain's bar holds the lock.
  _hold "pid={pid} host=h since=2026-01-01T00:00:00Z path=/other/drain"
  _bg "$TMP/q.out" env -u FORGE_QUEUE_GATE FORGE_QUEUE_MERGE_BUILDER="$TMP/build-logged.sh" \
    bash "$q" integrate
  qpid="$BG_LAST"
  _wait_for "$TMP/q.out" "held by: pid=$HOLDER host=h"
  grep -qF "path=/other/drain" "$TMP/q.out"
  # Waiting: neither the tree nor the gate has run while the other bar holds it.
  [ ! -e "$TMP/build.log" ]
  [ "$(gate_executions)" -eq 0 ]

  # That bar dies without any cleanup at all: the kernel releases its flock,
  # and the queue builds and gates with nothing to reclaim.
  kill -KILL "$HOLDER"
  _wait_exit "$qpid"
  echo "rc=$WAIT_RC"; cat "$TMP/q.out"
  [ "$WAIT_RC" -eq 0 ]
  [ "$(gate_executions)" -eq 1 ]
  grep -qx built "$TMP/build.log"
  grep -qF "acquired after waiting" "$TMP/q.out"
  [ "$(_lock_state)" = "free" ]
}

@test "AB#883: an interrupt during the queue's wait for the host lock re-queues the change -- it is NOT ejected" {
  mock_seed
  fixture_native_batching
  ids="$(propose_changes 1)"
  enqueue_all $ids
  q="$(_tracked_queue "$TMP/gate.sh")"

  _hold "pid={pid} host=h since=2026-01-01T00:00:00Z path=/other/drain"
  _bg "$TMP/q.out" env -u FORGE_QUEUE_GATE bash "$q" integrate
  qpid="$BG_LAST"
  _wait_for "$TMP/q.out" "held by: pid=$HOLDER "
  # Ctrl-C: the whole foreground group -- the queue, its gate subshell, and the
  # lock helper waiting on the holder.
  kill -INT -- "-$qpid"
  _wait_exit "$qpid"
  echo "rc=$WAIT_RC"; cat "$TMP/q.out"
  [ "$WAIT_RC" -ge 128 ]
  # Nothing ran, nothing was judged: the change is still queued, with no
  # rejection, no gate verdict, and the run says so.
  [ "$(gate_executions)" -eq 0 ]
  [ "$(jq -r --arg id "$ids" '[.entries[] | select(.id == $id)] | length' "$FORGE_QUEUE_STATE")" -eq 1 ]
  [ "$(jq '[.outcomes[]? | select(.outcome == "rejected")] | length' "$FORGE_QUEUE_STATE")" -eq 0 ]
  [ "$(jq '.gate_runs // [] | length' "$FORGE_QUEUE_STATE")" -eq 0 ]
  grep -qF "was NOT tested and NOTHING was ejected" "$TMP/q.out"
  grep -qF '"interrupted": true' "$TMP/q.out"
  [ -z "$(grep -F 'EJECTED' "$TMP/q.out" || true)" ]
  # The other bar's lock is untouched.
  [ "$(_lock_state)" = "held" ]
}

@test "AB#883: a gate run whose queue lost its writer lock records nothing and ejects nothing" {
  mock_seed
  fixture_native_batching
  ids="$(propose_changes 1)"
  enqueue_all $ids
  # The gate FAILS, and meanwhile the writer lock passes to another runner (as
  # after its holder was killed and the lock cleared). This run's verdict must
  # not reach the ledger -- it would race that runner's writes -- nor be acted on.
  cat >"$TMP/stolen-gate.sh" <<'EOF'
#!/usr/bin/env bash
echo ran >>"$GATE_LOG"
printf 'pid=1 host=another-runner since=now\n' >"${FORGE_QUEUE_STATE}.lock/owner"
exit 1
EOF
  chmod +x "$TMP/stolen-gate.sh"
  FORGE_QUEUE_GATE="$TMP/stolen-gate.sh" run bash "$QUEUE" integrate
  echo "status=$status"; echo "$output"
  [ "$status" -eq 130 ]
  [ "$(gate_executions)" -eq 1 ]
  grep -qF "no longer holds the queue's writer lock" <<<"$output"
  grep -qF "NOT recorded" <<<"$output"
  [ "$(jq '.gate_runs // [] | length' "$FORGE_QUEUE_STATE")" -eq 0 ]
  [ "$(jq '[.outcomes[]? | select(.outcome == "rejected")] | length' "$FORGE_QUEUE_STATE")" -eq 0 ]
  # And the other runner's lock is left exactly as it is.
  [ "$(cat "${FORGE_QUEUE_STATE}.lock/owner")" = "pid=1 host=another-runner since=now" ]
}

@test "AB#883: queue.sh loads and gates without the bar beside it; a tracked gate then runs UNSERIALIZED" {
  mock_seed
  fixture_native_batching
  ids="$(propose_changes 2)"
  first="${ids%% *}"
  second="${ids##* }"
  q="$(_tracked_queue "$TMP/gate.sh" nobar)"
  [ ! -e "$TMP/trusted/scripts/drain/verification-bar.sh" ]

  # A custom gate: no bar needed, no lock, no warning.
  run bash "$q" enqueue "$first"
  echo "$output"
  [ "$status" -eq 0 ]
  run bash "$q" status
  echo "$output"
  [ "$status" -eq 0 ]
  run bash "$q" integrate
  echo "$output"
  [ "$status" -eq 0 ]
  [ "$(jq -r '.gate_runs[0].gate_source' "$FORGE_QUEUE_STATE")" = "override:env" ]
  [ -z "$(grep -F 'UNSERIALIZED' <<<"$output" || true)" ]

  # The tracked gate: gated all the same, with a warning, and no lock taken.
  unset FORGE_QUEUE_GATE
  run bash "$q" enqueue "$second"
  [ "$status" -eq 0 ]
  run bash "$q" integrate
  echo "$output"
  [ "$status" -eq 0 ]
  [ "$(jq -r '.gate_runs[-1].gate_source' "$FORGE_QUEUE_STATE")" = "tracked" ]
  grep -qF "the tracked gate runs UNSERIALIZED" <<<"$output"
  [ "$(gate_executions)" -eq 2 ]
  [ ! -e "$VBAR_LOCK_FILE" ]
}

@test "AB#883: the gate's sandbox profile denies WRITES to the host bar lock -- narrowing only, and it compiles" {
  local prof
  prof="$(bash -c "source '$QUEUE' 2>/dev/null; _queue_sandbox_profile")"
  echo "$prof"
  local lres
  lres="$(cd "$(dirname "$VBAR_LOCK_FILE")" && pwd -P)/$(basename "$VBAR_LOCK_FILE")"
  # A write-only deny, by prefix (the lock, its .info and the info's temp
  # names), on the RESOLVED path macOS matches.
  grep -qF '(deny file-write*' <<<"$prof"
  grep -qF "(prefix \"${lres}\")" <<<"$prof"
  # Narrowing only: the profile still opens with allow-default and the credential
  # deny, and the lock is never in a read deny.
  [ "$(sed -n 2p <<<"$prof")" = "(allow default)" ]
  [ "$(sed -n 3p <<<"$prof")" = "(deny file-read* file-write*" ]
  [ -z "$(sed -n '/^(deny file-read\* file-write\*$/,/^)$/p' <<<"$prof" | grep -F 'verification-bar' || true)" ]
  [ -z "$(sed -n '/^(deny file-read\* file-write\*$/,/^)$/p' <<<"$prof" | grep -F "$lres" || true)" ]
  [ "$(grep -c '(allow' <<<"$prof")" -eq 1 ]

  # The default lock path is covered, resolved (/tmp -> /private/tmp on macOS).
  local dprof dres
  dprof="$(env -u VBAR_LOCK_FILE bash -c "source '$QUEUE' 2>/dev/null; _queue_sandbox_profile")"
  dres="$(cd /tmp && pwd -P)/claude/verification-bar.lock"
  grep -qF '(prefix "/tmp/claude/verification-bar.lock")' <<<"$dprof"
  grep -qF "(prefix \"${dres}\")" <<<"$dprof"

  [ "$(uname -s)" = "Darwin" ] && command -v sandbox-exec >/dev/null 2>&1 \
    || skip "no sandbox-exec: the profile cannot be compiled here"
  # sandbox-exec compiles the profile before it applies it, so even where a
  # nested sandbox cannot be applied, a profile that does not parse would say so.
  run sandbox-exec -p "$prof" /usr/bin/true
  echo "compile: status=$status output=$output"
  [[ "$output" != *"unbound variable"* ]]
  [[ "$output" != *"syntax error"* ]]
  [ "$status" -eq 0 ] || [[ "$output" == *"sandbox_apply"* ]]
  [ "$status" -eq 0 ] || skip "sandbox-exec cannot apply a profile here (nested); the deny is not exercisable"
  # Applied: a contained gate cannot create, append to or delete the lock or
  # its info, but can still write beside it.
  : >"$VBAR_LOCK_FILE"
  run sandbox-exec -p "$prof" /bin/sh -c ": >>'$VBAR_LOCK_FILE'"
  [ "$status" -ne 0 ]
  run sandbox-exec -p "$prof" /bin/sh -c "rm -f '$VBAR_LOCK_FILE'"
  [ -f "$VBAR_LOCK_FILE" ]
  run sandbox-exec -p "$prof" /bin/sh -c ": >'$VBAR_LOCK_FILE.info'"
  [ "$status" -ne 0 ]
  [ ! -e "$VBAR_LOCK_FILE.info" ]
  run sandbox-exec -p "$prof" /bin/sh -c ": >'$TMP/beside'"
  [ "$status" -eq 0 ]
}

# ---------------------------------------------------------------------------
# AB#957 -- the host bar lock is a HOST condition. A bar anywhere on the machine
# may hold it for a long time, so what waits for it must not make this
# repository's queue refuse other runners, and what runs after the wait must
# still be gated once, against what will merge.
# ---------------------------------------------------------------------------

# _waiting_integrate -- another drain's bar holds the host lock, and a tracked
# integrate (queue $q, output $TMP/q.out, pid QPID) is observably waiting on it.
_waiting_integrate() {
  _hold "pid={pid} host=h since=2026-01-01T00:00:00Z path=/other/drain"
  _bg "$TMP/q.out" env -u FORGE_QUEUE_GATE bash "$q" integrate
  QPID="$BG_LAST"
  _wait_for "$TMP/q.out" "held by: pid=$HOLDER "
}

# _offer <id> <work-item> -- another runner enqueues on this repository with a
# writer-lock budget of 25 attempts (~5s), far shorter than a host-lock wait.
_offer() {
  FORGE_QUEUE_LOCK_TRIES=25 run bash "$q" enqueue "$1" --work-item "$2"
  echo "enqueue $1: status=$status"; echo "$output"
  [ "$status" -eq 0 ]
}

# @verifies REQ-512
@test "REQ-512: Queue state is observable while it is happening - a change offered while integrate waits for the host bar lock is accepted and listed in order" {
  mock_seed
  fixture_native_batching
  ids="$(propose_changes 2)"
  first="${ids%% *}"
  second="${ids##* }"
  enqueue_all "$first"
  q="$(_tracked_queue "$TMP/gate.sh")"
  _waiting_integrate

  _offer "$second" "AB#902"

  run bash "$q" status
  echo "$output"
  [ "$status" -eq 0 ]
  [ "$(queue_json | jq -r '[.entries[].id] | join(" ")')" = "$ids" ]
  [ "$(queue_json | jq -r '[.entries[].position] | join(" ")')" = "1 2" ]
  [ "$(queue_json | jq -r '.mode')" = "native-batched" ]
  [ -n "$(queue_json | jq -r '.mode_reason // ""')" ]
  # Observed during the wait: the other bar still holds the lock, nothing ran.
  [ "$(_lock_state)" = "held" ]
  [ "$(gate_executions)" -eq 0 ]
}

# @verifies REQ-512
@test "REQ-512: Batching costs one gate execution per merged unit - changes offered and integrations started during a host bar lock wait gate each change once" {
  mock_seed
  fixture_no_native_queue
  ids="$(propose_changes 2)"
  first="${ids%% *}"
  second="${ids##* }"
  enqueue_all "$first"
  q="$(_tracked_queue "$TMP/gate.sh")"
  _waiting_integrate
  _offer "$second" "AB#902"

  # A second integrate on the same repository, started during the same wait. Its
  # `sleep` leaves a mark, so that "it is waiting" can be observed whether it
  # waits on the host lock, waits on something of this repository, or is done.
  mkdir -p "$TMP/shim"
  cat >"$TMP/shim/sleep" <<EOF
#!/usr/bin/env bash
: >"$TMP/second.slept"
exec /bin/sleep "\$@"
EOF
  chmod +x "$TMP/shim/sleep"
  _bg "$TMP/q2.out" env -u FORGE_QUEUE_GATE PATH="$TMP/shim:$PATH" bash "$q" integrate
  q2pid="$BG_LAST"
  n=0
  until [ -e "$TMP/second.slept" ] || grep -qF "held by: pid=$HOLDER " "$TMP/q2.out" \
    || ! kill -0 "$q2pid" 2>/dev/null; do
    n=$((n + 1))
    [ "$n" -lt 600 ] || { echo "the second integrate never settled"; cat "$TMP/q2.out"; return 1; }
    sleep 0.1
  done

  kill -KILL "$HOLDER"
  _wait_exit "$QPID"
  rc1="$WAIT_RC"
  _wait_exit "$q2pid"
  rc2="$WAIT_RC"
  echo "rc1=$rc1 rc2=$rc2"; cat "$TMP/q.out"; echo "--- second:"; cat "$TMP/q2.out"
  echo "gate log:"; cat "$GATE_LOG"
  # Neither run ejected anything, and at least one of them finished cleanly.
  [ "$rc1" -ne 4 ]
  [ "$rc2" -ne 4 ]
  [ "$rc1" -eq 0 ] || [ "$rc2" -eq 0 ]
  # Each change was in exactly one gate execution, however they were grouped,
  # and has exactly one outcome.
  [ "$(cut -d'|' -f1 "$GATE_LOG" | tr ' ' '\n' | sort | tr '\n' ' ')" = \
    "$(printf '%s\n' "$first" "$second" | sort | tr '\n' ' ')" ]
  [ "$(outcome_for "$first")" = "merged" ]
  [ "$(outcome_for "$second")" = "merged" ]
  [ "$(queue_json | jq -r '.depth')" -eq 0 ]
}

# @verifies REQ-512
@test "REQ-512: Gates run against the content that will actually merge - a base that advances during the host bar lock wait is what gets gated" {
  mock_seed
  fixture_no_native_queue
  ids="$(propose_changes 1)"
  enqueue_all $ids
  q="$(_tracked_queue "$TMP/gate.sh")"
  _waiting_integrate

  mock_patch '.branch_tips.main = "tip-advanced-during-wait"'
  kill -KILL "$HOLDER"
  _wait_exit "$QPID"
  echo "rc=$WAIT_RC"; cat "$TMP/q.out"; echo "gate log:"; cat "$GATE_LOG"
  [ "$WAIT_RC" -eq 0 ]
  # One execution, on the advanced base: no result for the old one to discard.
  [ "$(gate_executions)" -eq 1 ]
  [ "$(cut -d'|' -f3 "$GATE_LOG")" = "tip-advanced-during-wait" ]
  [ "$(outcome_for "$ids")" = "merged" ]
}

# @verifies REQ-512
@test "REQ-512: A failing batch ejects the offender, not the innocent - a change offered while a narrowing re-gate waits for the host bar lock is accepted and integrated" {
  mock_seed
  fixture_no_native_queue
  ids="$(propose_changes 3)"
  # shellcheck disable=SC2086
  set -- $ids
  good="$1" bad="$2" late="$3"
  enqueue_all "$good" "$bad"

  # Fails any unit holding $bad. The FIRST execution (the whole batch) pauses
  # until the next holder of the host lock is queued behind the queue's own.
  cat >"$TMP/pausing-gate.sh" <<EOF
#!/usr/bin/env bash
printf '%s\n' "\$FORGE_QUEUE_UNIT" >>"$GATE_LOG"
if [ ! -e "$TMP/first-gate" ]; then
  : >"$TMP/first-gate"
  n=0
  until [ -e "$TMP/first-gate.go" ] || [ "\$n" -ge 600 ]; do n=\$((n + 1)); sleep 0.1; done
fi
for id in \$FORGE_QUEUE_UNIT; do [ "\$id" != "$bad" ] || exit 1; done
exit 0
EOF
  chmod +x "$TMP/pausing-gate.sh"
  q="$(_tracked_queue "$TMP/pausing-gate.sh")"

  _bg "$TMP/q.out" env -u FORGE_QUEUE_GATE bash "$q" integrate
  qpid="$BG_LAST"
  n=0
  until [ -e "$TMP/first-gate" ]; do
    n=$((n + 1))
    [ "$n" -lt 600 ] || { echo "the batch was never gated"; cat "$TMP/q.out"; return 1; }
    sleep 0.1
  done

  # Another drain's bar, blocked on the lock: the kernel hands it over when the
  # batch's gate lets go, ahead of the re-gate that has yet to ask.
  _bg "$TMP/holder.out" python3 -I -c '
import fcntl, os, sys, time
fd = os.open(sys.argv[1], os.O_RDONLY)
print("blocking", flush=True)
fcntl.flock(fd, fcntl.LOCK_EX)
with open(sys.argv[1] + ".info", "w") as f:
    f.write("pid=%d host=h since=2026-01-01T00:00:00Z path=/other/drain\n" % os.getpid())
print("ready", flush=True)
time.sleep(300)' "$VBAR_LOCK_FILE"
  HOLDER="$BG_LAST"
  _wait_for "$TMP/holder.out" blocking
  : >"$TMP/first-gate.go"
  _wait_for "$TMP/holder.out" ready
  _wait_for "$TMP/q.out" "held by: pid=$HOLDER "
  [ "$(gate_executions)" -eq 1 ]

  _offer "$late" "AB#903"

  kill -KILL "$HOLDER"
  _wait_exit "$qpid"
  echo "rc=$WAIT_RC"; cat "$TMP/q.out"; echo "gate log:"; cat "$GATE_LOG"
  [ "$WAIT_RC" -eq 4 ]
  [ "$(outcome_for "$good")" = "merged" ]
  [ "$(outcome_for "$bad")" = "rejected" ]
  [ "$(outcome_for "$late")" = "merged" ]
  [ "$(queue_json | jq -r '.depth')" -eq 0 ]
}

# The hazards of letting go of the writer lock during that wait. Everything read
# under it is stale once it is re-taken, and a run can also fail to get it back,
# or be told to stop while it holds neither lock.

# _group_gone <pgid> -- (bounded, ~10s) nothing of a _bg command is left running.
_group_gone() {
  local n=0
  while kill -0 -- "-$1" 2>/dev/null; do
    n=$((n + 1))
    if [ "$n" -ge 100 ]; then echo "process group $1 is still running"; return 1; fi
    sleep 0.1
  done
}

# _untouched <id> -- no gate ran, and <id> is still queued with nothing recorded.
_untouched() {
  [ "$(gate_executions)" -eq 0 ]
  [ "$(jq -r --arg id "$1" '.entries[] | select(.id == $id) | .state' "$FORGE_QUEUE_STATE")" = "queued" ]
  [ "$(jq '.outcomes | length' "$FORGE_QUEUE_STATE")" -eq 0 ]
  [ "$(jq '.gate_runs | length' "$FORGE_QUEUE_STATE")" -eq 0 ]
}

# _narrowing_waits <gate-body> [<n>] -- a tracked integrate (queue $q, output
# $TMP/q.out, pid QPID) whose first gate run failed, and whose narrowing re-gate
# is observably waiting for another drain's bar (HOLDER), W released. <gate-body>
# decides each verdict; execution <n> (default 1) pauses until HOLDER is next in
# line, so it is the re-gate AFTER execution <n> that waits.
_narrowing_waits() {
  cat >"$TMP/narrow-gate.sh" <<EOF
#!/usr/bin/env bash
printf '%s|%s|%s\n' "\$FORGE_QUEUE_UNIT" "\$FORGE_QUEUE_BASE" "\$FORGE_QUEUE_GATED_TIP" >>"$GATE_LOG"
if [ "\$(awk 'END {print NR}' "$GATE_LOG")" -eq ${2:-1} ]; then
  : >"$TMP/first-gate"
  n=0
  until [ -e "$TMP/first-gate.go" ] || [ "\$n" -ge 600 ]; do n=\$((n + 1)); sleep 0.1; done
fi
$1
EOF
  chmod +x "$TMP/narrow-gate.sh"
  q="$(_tracked_queue "$TMP/narrow-gate.sh")"
  _bg "$TMP/q.out" env -u FORGE_QUEUE_GATE bash "$q" integrate
  QPID="$BG_LAST"
  local n=0
  until [ -e "$TMP/first-gate" ]; do
    n=$((n + 1))
    if [ "$n" -ge 600 ]; then echo "the batch was never gated"; cat "$TMP/q.out"; return 1; fi
    sleep 0.1
  done
  _bg "$TMP/holder.out" python3 -I -c '
import fcntl, os, sys, time
fd = os.open(sys.argv[1], os.O_RDONLY)
print("blocking", flush=True)
fcntl.flock(fd, fcntl.LOCK_EX)
with open(sys.argv[1] + ".info", "w") as f:
    f.write("pid=%d host=h since=2026-01-01T00:00:00Z path=/other/drain\n" % os.getpid())
print("ready", flush=True)
time.sleep(300)' "$VBAR_LOCK_FILE"
  HOLDER="$BG_LAST"
  _wait_for "$TMP/holder.out" blocking
  : >"$TMP/first-gate.go"
  _wait_for "$TMP/holder.out" ready
  _wait_for "$TMP/q.out" "held by: pid=$HOLDER "
}

@test "AB#957: a run that cannot re-take the writer lock after the host lock wait leaves its change queued and untested" {
  mock_seed
  fixture_native_batching
  ids="$(propose_changes 1)"
  enqueue_all $ids
  q="$(_tracked_queue "$TMP/gate.sh")"
  _hold "pid={pid} host=h since=2026-01-01T00:00:00Z path=/other/drain"
  _bg "$TMP/q.out" env -u FORGE_QUEUE_GATE FORGE_QUEUE_LOCK_TRIES=3 bash "$q" integrate
  qpid="$BG_LAST"
  _wait_for "$TMP/q.out" "held by: pid=$HOLDER "

  # Another runner takes the writer lock during the wait, and keeps it.
  mkdir "${FORGE_QUEUE_STATE}.lock"
  printf 'pid=1 host=another-runner since=now\n' >"${FORGE_QUEUE_STATE}.lock/owner"
  kill -KILL "$HOLDER"
  _wait_exit "$qpid"
  echo "rc=$WAIT_RC"; cat "$TMP/q.out"
  # "Not tested": neither an ejection (4) nor a plain failure (1).
  [ "$WAIT_RC" -eq 130 ]
  _untouched "$ids"
  grep -qF "held by another runner" "$TMP/q.out"
  grep -qF "was NOT tested and NOTHING was ejected" "$TMP/q.out"
  grep -qF '"ejected": 0' "$TMP/q.out"
  grep -qF '"interrupted": true' "$TMP/q.out"
  grep -qF '"landed": 0' "$TMP/q.out"
  grep -qF '"queued": 1' "$TMP/q.out"
  # That runner's lock is left as it is, and the host lock is not kept.
  [ "$(cat "${FORGE_QUEUE_STATE}.lock/owner")" = "pid=1 host=another-runner since=now" ]
  [ "$(_lock_state)" = "free" ]
  _group_gone "$qpid"
}

@test "AB#957: a unit another integrate took care of during the host lock wait is selected anew, in this run's own mode, and not counted as ejected here" {
  mock_seed
  fixture_no_native_queue
  ids="$(propose_changes 4)"
  # shellcheck disable=SC2086
  set -- $ids
  enqueue_all "$1" "$2"
  q="$(_tracked_queue "$TMP/gate.sh")"
  _waiting_integrate

  # Another runner, whose custom gate needs no host lock and which does not batch,
  # integrates both meanwhile: it ejects the first and merges the second. Then two
  # more are offered.
  FORGE_QUEUE_LOCK_TRIES=25 POISON="$1" FORGE_QUEUE_BATCHING=off run bash "$q" integrate
  echo "other: status=$status"; echo "$output"
  [ "$status" -eq 4 ]
  _offer "$3" "AB#903"
  _offer "$4" "AB#904"
  [ "$(jq -r '.mode' "$FORGE_QUEUE_STATE")" = "serialized" ]
  : >"$GATE_LOG"

  kill -KILL "$HOLDER"
  _wait_exit "$QPID"
  echo "rc=$WAIT_RC"; cat "$TMP/q.out"; echo "gate log:"; cat "$GATE_LOG"
  # This run ejected nothing, gated only what is queued now -- as ONE unit, its own
  # mode, not the other runner's -- and every change has exactly one outcome.
  [ "$WAIT_RC" -eq 0 ]
  [ "$(gate_executions)" -eq 1 ]
  [ "$(cut -d'|' -f1 "$GATE_LOG")" = "$3 $4" ]
  [ "$(outcome_for "$1")" = "rejected" ]
  [ "$(outcome_for "$2")" = "merged" ]
  [ "$(outcome_for "$3")" = "merged" ]
  [ "$(outcome_for "$4")" = "merged" ]
  grep -qF '"ejected": 0' "$TMP/q.out"
  grep -qF '"landed": 2' "$TMP/q.out"
}

@test "AB#957: a narrowing whose changes another integrate resolved during the host lock wait stops, with one outcome each" {
  mock_seed
  fixture_no_native_queue
  ids="$(propose_changes 2)"
  # shellcheck disable=SC2086
  set -- $ids
  enqueue_all "$1" "$2"
  _narrowing_waits "for id in \$FORGE_QUEUE_UNIT; do [ \"\$id\" != \"$2\" ] || exit 1; done; exit 0"
  [ "$(gate_executions)" -eq 1 ]

  # Another runner, with a custom gate, ejects the bad one and merges the good one.
  FORGE_QUEUE_LOCK_TRIES=25 POISON="$2" run bash "$q" integrate
  echo "other: status=$status"; echo "$output"
  [ "$status" -eq 4 ]
  : >"$GATE_LOG"

  kill -KILL "$HOLDER"
  _wait_exit "$QPID"
  echo "rc=$WAIT_RC"; cat "$TMP/q.out"; echo "gate log:"; cat "$GATE_LOG"
  [ "$WAIT_RC" -eq 0 ]
  # Nothing was left to gate, and nothing was judged twice.
  [ "$(gate_executions)" -eq 0 ]
  [ "$(outcome_for "$1")" = "merged" ]
  [ "$(outcome_for "$2")" = "rejected" ]
  grep -qF "the narrowing stops" "$TMP/q.out"
  grep -qF '"ejected": 0' "$TMP/q.out"
  [ "$(_lock_state)" = "free" ]
}

@test "AB#957: subsets that passed on a base that moved during the host lock wait do not degrade the queue" {
  mock_seed
  fixture_no_native_queue
  ids="$(propose_changes 2)"
  enqueue_all $ids
  old="$("$TMP/tip.sh" main)"
  # The two only clash on the OLD base.
  _narrowing_waits "case \"\$FORGE_QUEUE_UNIT|\$FORGE_QUEUE_GATED_TIP\" in *' '*\"|$old\") exit 1 ;; esac; exit 0"

  mock_patch '.branch_tips.main = "tip-moved-during-wait"'
  kill -KILL "$HOLDER"
  _wait_exit "$QPID"
  echo "rc=$WAIT_RC"; cat "$TMP/q.out"; echo "gate log:"; cat "$GATE_LOG"
  [ "$WAIT_RC" -eq 0 ]
  # A degradation would stay until reset by hand; the unit is gated again instead.
  [ "$(jq -r '.batching' "$FORGE_QUEUE_STATE")" = "auto" ]
  [ "$(tail -1 "$GATE_LOG")" = "$ids|main|tip-moved-during-wait" ]
  for id in $ids; do [ "$(outcome_for "$id")" = "merged" ]; done
}

@test "AB#957: a signal to a run waiting for the host lock ends it at once -- no lock, no process left, the change still queued" {
  mock_seed
  fixture_native_batching
  ids="$(propose_changes 1)"
  enqueue_all $ids
  q="$(_tracked_queue "$TMP/gate.sh")"
  _hold "pid={pid} host=h since=2026-01-01T00:00:00Z path=/other/drain"
  # To the run ALONE, not its group: its helper has to be stopped by the run. (INT
  # is the "interrupt during the queue's wait" test above.)
  for sig in TERM:143 HUP:129; do
    _bg "$TMP/q.out" env -u FORGE_QUEUE_GATE bash "$q" integrate
    qpid="$BG_LAST"
    _wait_for "$TMP/q.out" "held by: pid=$HOLDER "
    kill "-${sig%%:*}" "$qpid"
    _wait_exit "$qpid"
    echo "$sig rc=$WAIT_RC"; cat "$TMP/q.out"
    [ "$WAIT_RC" -eq "${sig##*:}" ]
    [ ! -e "${FORGE_QUEUE_STATE}.lock" ]
    _untouched "$ids"
    grep -qF '"interrupted": true' "$TMP/q.out"
    _group_gone "$qpid"
  done
  # The host lock was the other bar's alone: free once that is gone.
  [ "$(_lock_state)" = "held" ]
  kill -KILL "$HOLDER"
  _group_gone "$HOLDER"
  [ "$(_lock_state)" = "free" ]
}

@test "AB#957: a signal while the writer lock is being re-taken ends the run without either lock, the change still queued" {
  mock_seed
  fixture_native_batching
  ids="$(propose_changes 1)"
  enqueue_all $ids
  q="$(_tracked_queue "$TMP/gate.sh")"
  # The run's own `sleep` leaves a mark: its only 0.2s sleep is the one between
  # two attempts at the writer lock.
  mkdir -p "$TMP/shim"
  cat >"$TMP/shim/sleep" <<EOF
#!/usr/bin/env bash
printf '%s\n' "\$1" >>"$TMP/slept"
exec /bin/sleep "\$@"
EOF
  chmod +x "$TMP/shim/sleep"
  _hold "pid={pid} host=h since=2026-01-01T00:00:00Z path=/other/drain"
  # A budget of 450 attempts (90s or more): long enough that only the signal can
  # end the run here, short enough that a run deaf to it does not outlive this
  # test by much.
  _bg "$TMP/q.out" env -u FORGE_QUEUE_GATE PATH="$TMP/shim:$PATH" \
    FORGE_QUEUE_LOCK_TRIES=450 bash "$q" integrate
  QPID="$BG_LAST"
  _wait_for "$TMP/q.out" "held by: pid=$HOLDER "
  # The host lock comes free while another runner has the writer lock, so the run
  # is between the two when it is told to stop.
  mkdir "${FORGE_QUEUE_STATE}.lock"
  printf 'pid=1 host=another-runner since=now\n' >"${FORGE_QUEUE_STATE}.lock/owner"
  kill -KILL "$HOLDER"
  _wait_for "$TMP/q.out" "host bar lock acquired after waiting"
  _wait_for "$TMP/slept" "0.2"
  kill -TERM "$QPID"
  _wait_exit "$QPID"
  echo "rc=$WAIT_RC"; cat "$TMP/q.out"
  [ "$WAIT_RC" -eq 143 ]
  _untouched "$ids"
  [ "$(cat "${FORGE_QUEUE_STATE}.lock/owner")" = "pid=1 host=another-runner since=now" ]
  [ "$(_lock_state)" = "free" ]
  _group_gone "$QPID"
}

@test "AB#957: a custom gate that waits for the host lock does not deadlock with a tracked integrate waiting for it" {
  mock_seed
  fixture_no_native_queue
  ids="$(propose_changes 1)"
  enqueue_all $ids
  q="$(_tracked_queue "$TMP/gate.sh")"
  _waiting_integrate
  # Like a custom gate that runs the bar: it waits for the host lock INSIDE the
  # gate, while its own integrate holds this repository's writer lock.
  cat >"$TMP/locking-gate.sh" <<'EOF'
#!/usr/bin/env bash
"$GATE_BODY" || exit 1
exec python3 -I -c '
import fcntl, os, sys
fd = os.open(sys.argv[1], os.O_RDONLY)
print("gate waits", flush=True)
fcntl.flock(fd, fcntl.LOCK_EX)' "$VBAR_LOCK_FILE"
EOF
  chmod +x "$TMP/locking-gate.sh"
  _bg "$TMP/q2.out" env FORGE_QUEUE_GATE="$TMP/locking-gate.sh" GATE_BODY="$TMP/gate.sh" \
    FORGE_QUEUE_GATE_ENV="$FORGE_QUEUE_GATE_ENV VBAR_LOCK_FILE GATE_BODY" bash "$q" integrate
  q2pid="$BG_LAST"
  _wait_for "$TMP/q2.out" "gate waits"

  kill -KILL "$HOLDER"
  _wait_exit "$q2pid"
  rc2="$WAIT_RC"
  _wait_exit "$QPID"
  echo "tracked rc=$WAIT_RC custom rc=$rc2"; cat "$TMP/q.out"; echo "--- custom:"; cat "$TMP/q2.out"
  [ "$rc2" -eq 0 ]
  [ "$WAIT_RC" -eq 0 ]
  [ "$(gate_executions)" -eq 1 ]
  [ "$(outcome_for "$ids")" = "merged" ]
  [ "$(_lock_state)" = "free" ]
}

@test "AB#957: releasing and re-taking the writer lock neither stacks the signal handlers nor drops the caller's" {
  q="$(_tracked_queue "$TMP/gate.sh")"
  mock_seed
  : >"$VBAR_LOCK_FILE"
  cat >"$TMP/traps.sh" <<EOF
source '$q' >/dev/null 2>&1
for s in EXIT INT TERM HUP; do trap "echo CALLER-\$s" "\$s"; done
_queue_lock && _queue_init
trap -p EXIT INT TERM HUP >"$TMP/traps.1"
_queue_host_wait && _queue_host_wait || exit 3
trap -p EXIT INT TERM HUP >"$TMP/traps.3"
[ -d "\$_QUEUE_LOCK_DIR" ] && echo "still locked"
EOF
  run env -u FORGE_QUEUE_GATE bash "$TMP/traps.sh"
  echo "$output"; cat "$TMP/traps.1" "$TMP/traps.3"
  [ "$status" -eq 0 ]
  grep -qx "still locked" <<<"$output"
  # Two releases and re-takes later the handlers are what one taking left.
  cmp "$TMP/traps.1" "$TMP/traps.3"
  # (Not INT: bats runs parallel tests with it ignored, which nothing can undo.)
  for s in EXIT TERM HUP; do grep -qF "CALLER-$s" "$TMP/traps.3"; done
  grep -qx "CALLER-EXIT" <<<"$output"
  [ ! -e "${FORGE_QUEUE_STATE}.lock" ]
}

@test "AB#957: the narrowing's SECOND re-gate releases the writer lock too, and counts only this run's ejection among changes offered meanwhile" {
  mock_seed
  fixture_no_native_queue
  ids="$(propose_changes 4)"
  # shellcheck disable=SC2086
  set -- $ids
  enqueue_all "$1" "$2"
  # The first half passes (execution 2); the second, holding the bad one, waits.
  _narrowing_waits "for id in \$FORGE_QUEUE_UNIT; do [ \"\$id\" != \"$2\" ] || exit 1; done; exit 0" 2
  [ "$(gate_executions)" -eq 2 ]

  # Two changes offered: more than this run is about to eject.
  _offer "$3" "AB#903"
  _offer "$4" "AB#904"

  kill -KILL "$HOLDER"
  _wait_exit "$QPID"
  echo "rc=$WAIT_RC"; cat "$TMP/q.out"; echo "gate log:"; cat "$GATE_LOG"
  [ "$WAIT_RC" -eq 4 ]
  grep -qF '"ejected": 1' "$TMP/q.out"
  grep -qF '"landed": 3' "$TMP/q.out"
  grep -qF '"queued": 0' "$TMP/q.out"
  [ "$(outcome_for "$1")" = "merged" ]
  [ "$(outcome_for "$2")" = "rejected" ]
  [ "$(outcome_for "$3")" = "merged" ]
  [ "$(outcome_for "$4")" = "merged" ]
}

@test "AB#957: changes another integrate merged during the SECOND re-gate's wait are not judged again" {
  mock_seed
  fixture_no_native_queue
  ids="$(propose_changes 2)"
  # shellcheck disable=SC2086
  set -- $ids
  enqueue_all "$1" "$2"
  _narrowing_waits "for id in \$FORGE_QUEUE_UNIT; do [ \"\$id\" != \"$2\" ] || exit 1; done; exit 0" 2
  [ "$(gate_executions)" -eq 2 ]

  # Another runner, whose own gate passes both, merges them.
  FORGE_QUEUE_LOCK_TRIES=25 run bash "$q" integrate
  echo "other: status=$status"; echo "$output"
  [ "$status" -eq 0 ]
  : >"$GATE_LOG"

  kill -KILL "$HOLDER"
  _wait_exit "$QPID"
  echo "rc=$WAIT_RC"; cat "$TMP/q.out"; echo "gate log:"; cat "$GATE_LOG"
  [ "$WAIT_RC" -eq 0 ]
  [ "$(gate_executions)" -eq 0 ]
  [ "$(outcome_for "$1")" = "merged" ]
  [ "$(outcome_for "$2")" = "merged" ]
  grep -qF "the narrowing stops" "$TMP/q.out"
  grep -qF '"ejected": 0' "$TMP/q.out"
}

@test "AB#957: a run killed outright while it waits for the host lock leaves no helper waiting and no writer lock" {
  mock_seed
  fixture_native_batching
  ids="$(propose_changes 2)"
  first="${ids%% *}"
  second="${ids##* }"
  enqueue_all "$first"
  q="$(_tracked_queue "$TMP/gate.sh")"
  _waiting_integrate

  # No handler runs. The helper has to notice by itself that its shell is gone,
  # while the other bar still holds the lock it was waiting for.
  kill -KILL "$QPID"
  _wait_exit "$QPID"
  _group_gone "$QPID"
  [ "$(_lock_state)" = "held" ]
  [ ! -e "${FORGE_QUEUE_STATE}.lock" ]
  _untouched "$first"
  _offer "$second" "AB#902"
}

@test "AB#957: a tracked gate started without settling the host lock is refused as not tested" {
  mock_seed
  ids="$(propose_changes 1)"
  enqueue_all $ids
  q="$(_tracked_queue "$TMP/gate.sh")"

  run env -u FORGE_QUEUE_GATE bash -c "source '$q' >/dev/null 2>&1; _queue_gate_set unit main '$ids'"
  echo "status=$status"; echo "$output"
  [ "$status" -eq 130 ]
  grep -qF "without settling the host-wide bar lock" <<<"$output"
  [ "$(gate_executions)" -eq 0 ]
  [ "$(jq '.gate_runs | length' "$FORGE_QUEUE_STATE")" -eq 0 ]

  # The same call once the lock is settled: the refusal was the only obstacle.
  run env -u FORGE_QUEUE_GATE bash -c "source '$q' >/dev/null 2>&1
    _queue_resolve_gate && _queue_host_lock '$ids' && _queue_gate_set unit main '$ids'"
  echo "status=$status"; echo "$output"
  [ "$status" -eq 0 ]
  [ "$(gate_executions)" -eq 1 ]
}

@test "REQ-512: a symlinked state file is refused rather than written through" {
  mock_seed
  ids="$(propose_changes 1)"
  local victim="$TMP/somebody-elses-file"
  printf 'do not truncate me\n' >"$victim"
  rm -f "$FORGE_QUEUE_STATE"
  ln -s "$victim" "$FORGE_QUEUE_STATE"

  run bash "$QUEUE" enqueue $ids
  echo "$output"
  [ "$status" -ne 0 ]
  grep -q "symbolic link" <<<"$output"
  # The file the link pointed at is untouched.
  [ "$(cat "$victim")" = "do not truncate me" ]
}

@test "REQ-512: a 0-byte / whitespace / non-object state file is refused, not treated as an empty queue (AB#623)" {
  mock_seed
  ids="$(propose_changes 1)"

  # `jq empty` exits 0 on a 0-byte file (zero JSON values), so the queue used to
  # accept an empty state file and then silently read absent state. It must fail
  # closed instead.
  : >"$FORGE_QUEUE_STATE"                       # 0-byte
  run bash "$QUEUE" enqueue $ids
  echo "0-byte: status=$status output=$output"
  [ "$status" -ne 0 ]
  grep -q "not a JSON object" <<<"$output"

  printf '   \n' >"$FORGE_QUEUE_STATE"          # whitespace-only
  run bash "$QUEUE" enqueue $ids
  echo "whitespace: status=$status output=$output"
  [ "$status" -ne 0 ]
  grep -q "not a JSON object" <<<"$output"

  printf '[]\n' >"$FORGE_QUEUE_STATE"           # valid JSON, but not an object
  run bash "$QUEUE" enqueue $ids
  echo "array: status=$status output=$output"
  [ "$status" -ne 0 ]
  grep -q "not a JSON object" <<<"$output"

  printf '{}\nx\n' >"$FORGE_QUEUE_STATE"        # object then trailing garbage
  run bash "$QUEUE" enqueue $ids
  echo "trailing-garbage: status=$status output=$output"
  [ "$status" -ne 0 ]
  grep -q "not a JSON object" <<<"$output"
}

@test "REQ-512: containment does not attempt to nest sandbox-exec — capped to throwaway-home (AB#624)" {
  _sandbox_exec_usable || skip "sandbox-exec cannot run here; the nesting behaviour is not exercisable"
  # Sourcing queue.sh is side-effect-free (CLI dispatch is guarded by BASH_SOURCE==$0),
  # so the resolver can be exercised directly. Un-nested on macOS -> sandbox-exec.
  run env -u FORGE_QUEUE_CONTAINMENT \
    bash -c "source '$QUEUE' 2>/dev/null; _queue_containment_mechanism 2>/dev/null"
  echo "un-nested: status=$status output=$output"
  [ "$output" = "sandbox-exec" ]

  # REAL nesting: run the resolver INSIDE the queue's OWN gate sandbox profile — the
  # exact profile the bar runs under when it IS the gate. A nested sandbox-exec is
  # denied there, so the resolver must resolve to throwaway-home, never sandbox-exec.
  # NOTE: a nested sandbox_apply succeeds only when the new profile is byte-identical
  # to the one already active; the probe's bare '(allow default)' differs from the
  # deny-bearing gate profile, so it is denied here — which is exactly the production
  # case. Wrapping in the real profile (not a bare one) is what makes this faithful.
  local prof; prof="$(bash -c "source '$QUEUE' 2>/dev/null; _queue_sandbox_profile")"
  run sandbox-exec -p "$prof" \
    env -u FORGE_QUEUE_CONTAINMENT \
    bash -c "source '$QUEUE' 2>/dev/null; _queue_containment_mechanism 2>/dev/null"
  echo "nested auto: status=$status output=$output"
  [ "$output" = "throwaway-home" ]

  # An EXPLICIT sandbox-exec request is also capped when it cannot run, and the
  # downgrade is ANNOUNCED (not silent) — keep stderr this time and assert both.
  run sandbox-exec -p "$prof" \
    env FORGE_QUEUE_CONTAINMENT=sandbox-exec \
    bash -c "source '$QUEUE' 2>/dev/null; _queue_containment_mechanism"
  echo "nested explicit: status=$status output=$output"
  grep -q "throwaway-home" <<<"$output"
  grep -q "capped at throwaway-home" <<<"$output"
}

@test "AB626: a real default-containment integrate whose gate makes a nested queue-resolver call lands green (nested sandbox-exec cap, end-to-end)" {
  _sandbox_exec_usable || skip "sandbox-exec cannot run here; the default-containment path is not exercisable"
  mock_seed
  fixture_no_native_queue          # harness-batched: the queue lands directly
  ids="$(propose_changes 1)"
  enqueue_all $ids
  # The dogfood AB#624 was missing: a REAL integrate at DEFAULT containment
  # (sandbox-exec on macOS) whose gate makes a NESTED queue-resolver call — exactly
  # the shape that ejected every macOS integration before AB#624 (the bar-as-gate ran
  # the queue's own tests under the gate's sandbox-exec). Under the outer real profile
  # the nested resolver's sandbox-exec probe cannot start, so AB#624's cap MUST resolve
  # it to throwaway-home instead of attempting an impossible nested sandbox_apply. The
  # gate asserts that and only then succeeds; a regression reddens here e2e, not just
  # at the resolver unit level.
  cat >"$TMP/nested-gate.sh" <<'EOF'
#!/usr/bin/env bash
m="$(source "$FORGE_QUEUE_REPO/scripts/forge/queue.sh" 2>/dev/null; _queue_containment_mechanism 2>/dev/null)"
printf 'nested-mechanism=%s\n' "$m" >>"$GATE_LOG"
[ "$m" = "throwaway-home" ]
EOF
  chmod +x "$TMP/nested-gate.sh"
  unset FORGE_QUEUE_CONTAINMENT     # DEFAULT -> sandbox-exec on macOS
  # All five names are load-bearing under the gate's env -i scrub: the nested
  # `source queue.sh` loads the forge config, which needs FORGE_CONFIG/FORGE_PLATFORM/
  # FORGE_MOCK_STATE/FORGE_QUEUE_STATE — trimming to GATE_LOG alone reddens this test.
  FORGE_QUEUE_GATE_ENV="GATE_LOG FORGE_MOCK_STATE FORGE_CONFIG FORGE_PLATFORM FORGE_QUEUE_STATE" \
  FORGE_QUEUE_GATE="$TMP/nested-gate.sh" \
    run bash "$QUEUE" integrate
  echo "$output"; echo "gate log:"; cat "$GATE_LOG"
  [ "$status" -eq 0 ]                                       # NOT ejected
  [ "$(outcome_for "$ids")" = "merged" ]
  grep -qx "nested-mechanism=throwaway-home" "$GATE_LOG"    # the cap fired under real sandbox-exec
  ! grep -q "sandbox_apply" <<<"$output"                    # no nested-sandbox failure
}

@test "REQ-512: values read back out of the state file are re-validated before use" {
  mock_seed
  ids="$(propose_changes 1)"
  enqueue_all $ids
  # The state file is a file: another process writes it, and an operator can
  # edit it. Validating only at the door validates the wrong copy.
  mock_patch '.attempts = []'
  jq '.entries[0].source_branch = "--upload-pack=touch /tmp/pwned"' "$FORGE_QUEUE_STATE" >"$TMP/poisoned"
  mv "$TMP/poisoned" "$FORGE_QUEUE_STATE"

  run bash "$QUEUE" integrate
  echo "$output"
  [ "$status" -ne 0 ]
  grep -q "unusable ref" <<<"$output"
  [ "$(gate_executions)" -eq 0 ]
  ops="$(mock_attempt_ops)"
  ! grep -q 'land' <<<"$ops"
}

@test "REQ-512: the queue accepts every harness-created branch name (incl '+'), still rejects unsafe refs (AB#598)" {
  # queue.sh's CLI dispatch is guarded by BASH_SOURCE==\$0, so sourcing it is
  # side-effect free and lets us exercise _queue_valid_ref directly. The '+'
  # cases are what EnterWorktree produces (worktree-fix+x); before AB#598 the
  # queue rejected them as an "unusable ref" and every such drain stalled.
  run bash -c "
    source '$QUEUE'
    for ok in 'worktree-fix+x' 'fix/x' 'feat/some-slug' 'worktree-fix+598-queue-ref-charset'; do
      if ! _queue_valid_ref \"\$ok\"; then echo \"ACCEPT-FAIL: \$ok\"; exit 1; fi
    done
    for bad in '--upload-pack=x' 'a..b' 'foo;rm' 'has space' '-leading' '\$(x)' ''; do
      if _queue_valid_ref \"\$bad\"; then echo \"REJECT-FAIL: \$bad\"; exit 1; fi
    done
    echo OK
  "
  echo "$output"
  [ "$status" -eq 0 ]
  [[ "$output" == *OK* ]]
}

# ---------------------------------------------------------------------------
# Observability
# _until <what> <cmd>... -- poll (bounded, ~60s) until <cmd> succeeds.
_until() {
  local what="$1" n=0
  shift
  until "$@"; do
    n=$((n + 1))
    if [ "$n" -ge 600 ]; then echo "timed out waiting until $what"; return 1; fi
    sleep 0.1
  done
}

_turns_of_others() { [ "$(grep -c rival "$TMP/turns")" -eq "$1" ]; }
_is_waiting_for_queue() { grep -qx "0.2" "$TMP/slept" 2>/dev/null; }

# _sleep_shim -- a `sleep` on $TMP/shim that logs its argument to $TMP/slept: 0.2 is
# the pause between two attempts at the writer lock, and nothing else sleeps for that.
_sleep_shim() {
  mkdir -p "$TMP/shim"
  cat >"$TMP/shim/sleep" <<EOF
#!/usr/bin/env bash
printf '%s\n' "\$1" >>"$TMP/slept"
exec /bin/sleep "\$@"
EOF
  chmod +x "$TMP/shim/sleep"
}

@test "AB#957: a run that wins the host bar lock keeps it -- bars already polling for it get no turn before the gate" {
  mock_seed
  fixture_native_batching
  ids="$(propose_changes 1)"
  enqueue_all $ids
  # Who had the host lock, in order, from the moment this run's helper won it.
  : >"$TMP/turns"
  printf '#!/usr/bin/env bash\necho gate >>"%s"\n' "$TMP/turns" >"$TMP/turn-gate.sh"
  chmod +x "$TMP/turn-gate.sh"
  q="$(_tracked_queue "$TMP/turn-gate.sh")"
  # python3 as the run finds it: the helper that WAITS (max-polls 0) stays, holding the
  # lock it won, until the other bars are polling. So the hand-over to be tested, from
  # the helper to the run, happens with them already in line.
  mkdir -p "$TMP/shim"
  cat >"$TMP/shim/python3" <<EOF
#!/usr/bin/env bash
rc=0
"$(command -v python3)" "\$@" || rc=\$?
if [ "\$rc" -eq 0 ] && [ "\${4:-}" = 9 ] && [ "\${7:-}" = 0 ]; then
  : >"$TMP/won"
  n=0
  until [ -e "$TMP/won.go" ] || [ "\$n" -ge 600 ]; do n=\$((n + 1)); sleep 0.1; done
fi
exit "\$rc"
EOF
  chmod +x "$TMP/shim/python3"

  _hold "pid={pid} host=h since=2026-01-01T00:00:00Z path=/other/drain"
  _bg "$TMP/q.out" env -u FORGE_QUEUE_GATE PATH="$TMP/shim:$PATH" bash "$q" integrate
  QPID="$BG_LAST"
  _wait_for "$TMP/q.out" "held by: pid=$HOLDER "
  kill -KILL "$HOLDER"
  _until "the run's helper has the host lock" test -e "$TMP/won"

  # Three other bars. They ask 50 times as often as a real one, so any gap in which the
  # run does not hold the lock is theirs. Each takes one turn.
  for n in 1 2 3; do
    _bg "$TMP/rival.$n" python3 -I -c '
import fcntl, os, sys, time
fd = os.open(sys.argv[1], os.O_RDONLY)
said = False
while True:
    try:
        fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        break
    except OSError:
        if not said:
            print("polling", flush=True)
            said = True
        time.sleep(0.01)
with open(sys.argv[2], "a") as f:
    f.write("rival\n")
time.sleep(0.2)' "$VBAR_LOCK_FILE" "$TMP/turns"
  done
  for n in 1 2 3; do _wait_for "$TMP/rival.$n" polling; done
  : >"$TMP/won.go"
  _wait_exit "$QPID"
  echo "rc=$WAIT_RC"; cat "$TMP/q.out"; echo "turns:"; cat "$TMP/turns"
  [ "$WAIT_RC" -eq 0 ]
  # Counted in turns, not in seconds: none went to another bar first.
  [ "$(sed -n 1p "$TMP/turns")" = "gate" ]
  [ "$(grep -c "queue is released while waiting" "$TMP/q.out")" -eq 1 ]
  # And it let go after its gate: every one of the others got its turn.
  _until "the other bars had a turn each" _turns_of_others 3
}

@test "AB#957: a run that wins the host lock while its queue is busy lets go of it -- it never waits for one lock holding the other" {
  mock_seed
  fixture_native_batching
  ids="$(propose_changes 1)"
  enqueue_all $ids
  _lock_gate
  # The gate also reports fd 8 (the waiting mark's), and pauses for the second half.
  cat >>"$TMP/lock-gate.sh" <<EOF
if { : >&8; } 2>/dev/null; then echo "fd8=open"; else echo "fd8=closed"; fi >>"$GATE_LOG"
: >"$TMP/gating"
n=0
until [ -e "$TMP/gating.go" ] || [ "\$n" -ge 600 ]; do n=\$((n + 1)); sleep 0.1; done
EOF
  q="$(_tracked_queue "$TMP/lock-gate.sh")"
  _sleep_shim
  _hold "pid={pid} host=h since=2026-01-01T00:00:00Z path=/other/drain"
  _bg "$TMP/q.out" env -u FORGE_QUEUE_GATE PATH="$TMP/shim:$PATH" FORGE_QUEUE_LOCK_TRIES=600 \
    FORGE_QUEUE_GATE_ENV="GATE_LOG VBAR_LOCK_FILE LOCK_STATE_PY" bash "$q" integrate
  QPID="$BG_LAST"
  _wait_for "$TMP/q.out" "held by: pid=$HOLDER "

  # Another runner is using this repository's queue when the host lock comes free.
  mkdir "${FORGE_QUEUE_STATE}.lock"
  printf 'pid=1 host=another-runner since=now\n' >"${FORGE_QUEUE_STATE}.lock/owner"
  kill -KILL "$HOLDER"
  _until "the run waits for the writer lock" _is_waiting_for_queue
  # It won the host lock, and waits without it: any other bar can have it.
  grep -qF "host bar lock acquired after waiting" "$TMP/q.out"
  [ "$(_lock_state)" = "free" ]
  [ "$(cat "${FORGE_QUEUE_STATE}.lock/owner")" = "pid=1 host=another-runner since=now" ]
  [ ! -e "$TMP/gating" ]

  rm -rf "${FORGE_QUEUE_STATE}.lock"
  _until "the gate runs" test -e "$TMP/gating"
  cat "$GATE_LOG"
  # Now with both, and the gate got the descriptor of neither lock.
  grep -qx "held=1" "$GATE_LOG"
  grep -qx "lock=held" "$GATE_LOG"
  grep -qx "fd9=closed" "$GATE_LOG"
  grep -qx "fd8=closed" "$GATE_LOG"
  grep -qF "pid=$QPID " "${FORGE_QUEUE_STATE}.lock/owner"

  # Killed outright: what it leaves behind is the gate, and the host lock is free as
  # soon as that is done.
  kill -KILL "$QPID"
  _wait_exit "$QPID"
  : >"$TMP/gating.go"
  _group_gone "$QPID"
  [ "$(_lock_state)" = "free" ]
}

# _status [VAR=value...] -- `status` of $q as an operator's shell with those settings
# sees it, in STATUS.
_status() {
  STATUS="$(env -u FORGE_QUEUE_GATE "$@" bash "$q" status)"
  echo "status ($*): $STATUS"
}

# @verifies REQ-512
@test "AB#957: status shows who is waiting for the host lock and in which mode -- that run's, not the inspecting shell's, and not a killed run's" {
  mock_seed
  fixture_no_native_queue
  ids="$(propose_changes 2)"
  enqueue_all $ids
  q="$(_tracked_queue "$TMP/gate.sh")"
  _status
  [ "$(jq -c '.waiting' <<<"$STATUS")" = "[]" ]

  # Told not to batch: `serialized`, which this shell on its own would not say.
  _hold "pid={pid} host=h since=2026-01-01T00:00:00Z path=/other/drain"
  _bg "$TMP/q.out" env -u FORGE_QUEUE_GATE FORGE_QUEUE_BATCHING=off bash "$q" integrate
  first="$BG_LAST"
  _wait_for "$TMP/q.out" "held by: pid=$HOLDER "
  _status
  [ "$(jq -r '.mode' <<<"$STATUS")" = "serialized" ]
  grep -qF "FORGE_QUEUE_BATCHING=off" <<<"$(jq -r '.mode_reason' <<<"$STATUS")"
  [ "$(jq -r '.waiting | length' <<<"$STATUS")" -eq 1 ]
  [ "$(jq -r '.waiting[0].pid' <<<"$STATUS")" = "$first" ]
  [ "$(jq -r '.waiting[0].unit | join(" ")' <<<"$STATUS")" = "${ids%% *}" ]
  # Nothing is claimed to be integrating, and the queue is as it was.
  [ "$(jq -r '[.entries[].state] | join(" ")' <<<"$STATUS")" = "queued queued" ]

  # A second run waiting, in another mode, which it recorded in the state file since.
  _bg "$TMP/q2.out" env -u FORGE_QUEUE_GATE bash "$q" integrate
  second="$BG_LAST"
  _wait_for "$TMP/q2.out" "held by: pid=$HOLDER "
  _status
  [ "$(jq -r '.waiting | length' <<<"$STATUS")" -eq 2 ]
  [ "$(jq -r --argjson p "$first" '.waiting[] | select(.pid == $p) | .mode' <<<"$STATUS")" = "serialized" ]
  [ "$(jq -r --argjson p "$second" '.waiting[] | select(.pid == $p) | .mode' <<<"$STATUS")" = "harness-batched" ]
  [ "$(jq -r '.mode == .waiting[0].mode' <<<"$STATUS")" = "true" ]

  # The first is killed, with no chance to clean up: only the second is waiting.
  kill -KILL "$first"
  _wait_exit "$first"
  _group_gone "$first"
  _status FORGE_QUEUE_BATCHING=off
  [ "$(jq -r '[.waiting[].pid] | join(" ")' <<<"$STATUS")" = "$second" ]
  [ "$(jq -r '.mode' <<<"$STATUS")" = "harness-batched" ]
  # And the second: nobody is, so the mode is what a run started here would use.
  kill -KILL "$second"
  _wait_exit "$second"
  _group_gone "$second"
  _status FORGE_QUEUE_BATCHING=off
  [ "$(jq -c '.waiting' <<<"$STATUS")" = "[]" ]
  [ "$(jq -r '.mode' <<<"$STATUS")" = "serialized" ]
  _status
  [ "$(jq -r '.mode' <<<"$STATUS")" = "harness-batched" ]

  # The next run that waits clears what they left, and leaves nothing of its own,
  # however its wait ends.
  _bg "$TMP/q3.out" env -u FORGE_QUEUE_GATE bash "$q" integrate
  _wait_for "$TMP/q3.out" "held by: pid=$HOLDER "
  [ "$(ls "${FORGE_QUEUE_STATE}.waiting."* | grep -c .)" -eq 1 ]
  kill -TERM "$BG_LAST"
  _wait_exit "$BG_LAST"
  [ "$WAIT_RC" -eq 143 ]
  [ -z "$(ls "${FORGE_QUEUE_STATE}.waiting."* 2>/dev/null)" ]
  _bg "$TMP/q4.out" env -u FORGE_QUEUE_GATE bash "$q" integrate
  _wait_for "$TMP/q4.out" "held by: pid=$HOLDER "
  kill -KILL "$HOLDER"
  _wait_exit "$BG_LAST"
  cat "$TMP/q4.out"
  [ "$WAIT_RC" -eq 0 ]
  [ -z "$(ls "${FORGE_QUEUE_STATE}.waiting."* 2>/dev/null)" ]
}

# _new_gate <command> -- the tracked gate of $q's checkout is another one from now on.
_new_gate() {
  jq -n --arg g "$1" '{schema:"queue-gate/v1", gate:$g}' >"$TMP/gate.new"
  mv "$TMP/gate.new" "$TMP/trusted/scripts/queue-gate.json"
}

@test "AB#957: a tracked gate that changed while a run waited is the one that runs, and it is announced" {
  mock_seed
  fixture_no_native_queue
  ids="$(propose_changes 3)"
  # shellcheck disable=SC2086
  set -- $ids
  enqueue_all "$1"
  q="$(_tracked_queue "$TMP/gate.sh")"
  cp "$TMP/gate.sh" "$TMP/gate-two.sh"
  cp "$TMP/gate.sh" "$TMP/gate-three.sh"

  # While waiting for the host lock.
  _waiting_integrate
  grep -qF "mandatory gate: $TMP/gate.sh" "$TMP/q.out"
  _new_gate "$TMP/gate-two.sh"
  kill -KILL "$HOLDER"
  _wait_exit "$QPID"
  echo "rc=$WAIT_RC"; cat "$TMP/q.out"
  [ "$WAIT_RC" -eq 0 ]
  [ "$(jq -r '[.gate_runs[].gate] | join(" ")' "$FORGE_QUEUE_STATE")" = "$TMP/gate-two.sh" ]
  grep -qF "the mandatory gate CHANGED" "$TMP/q.out"
  grep -qF "mandatory gate: $TMP/gate-two.sh" "$TMP/q.out"

  # While waiting for the writer lock, before anything was announced.
  bash "$q" enqueue "$2" >/dev/null
  _sleep_shim
  mkdir "${FORGE_QUEUE_STATE}.lock"
  _bg "$TMP/q.out" env -u FORGE_QUEUE_GATE PATH="$TMP/shim:$PATH" FORGE_QUEUE_LOCK_TRIES=600 \
    bash "$q" integrate
  _until "the run waits for the writer lock" _is_waiting_for_queue
  _new_gate "$TMP/gate-three.sh"
  rmdir "${FORGE_QUEUE_STATE}.lock"
  _wait_exit "$BG_LAST"
  echo "rc=$WAIT_RC"; cat "$TMP/q.out"
  [ "$WAIT_RC" -eq 0 ]
  [ "$(jq -r '.gate_runs[-1].gate' "$FORGE_QUEUE_STATE")" = "$TMP/gate-three.sh" ]
  [ "$(grep -c 'mandatory gate: ' "$TMP/q.out")" -eq 1 ]

  # Unusable by the end of the wait: nothing is gated, neither on it nor on the old one.
  bash "$q" enqueue "$3" >/dev/null
  : >"$GATE_LOG"
  _waiting_integrate
  : >"$TMP/trusted/scripts/queue-gate.json"
  kill -KILL "$HOLDER"
  _wait_exit "$QPID"
  echo "rc=$WAIT_RC"; cat "$TMP/q.out"
  [ "$WAIT_RC" -eq 130 ]
  [ "$(gate_executions)" -eq 0 ]
  [ "$(jq -r '[.entries[] | .id + ":" + .state] | join(" ")' "$FORGE_QUEUE_STATE")" = "$3:queued" ]
  grep -qF "the tracked mandatory gate artifact is empty" "$TMP/q.out"
  [ ! -e "${FORGE_QUEUE_STATE}.lock" ]
  [ "$(_lock_state)" = "free" ]
}

@test "AB#957: a gate that changed while a narrowing waited ends the narrowing -- halves that pass the new gate do not degrade the queue" {
  mock_seed
  fixture_no_native_queue
  ids="$(propose_changes 2)"
  enqueue_all $ids
  # The old gate fails the two together, whoever they are; the new one passes them.
  _narrowing_waits "case \"\$FORGE_QUEUE_UNIT\" in *' '*) exit 1 ;; esac; exit 0"
  _new_gate "$TMP/gate.sh"
  : >"$GATE_LOG"
  kill -KILL "$HOLDER"
  _wait_exit "$QPID"
  echo "rc=$WAIT_RC"; cat "$TMP/q.out"; echo "gate log:"; cat "$GATE_LOG"
  [ "$WAIT_RC" -eq 0 ]
  [ "$(jq -r '.batching' "$FORGE_QUEUE_STATE")" = "auto" ]
  # One execution, of the batch as a whole, under the new gate.
  [ "$(cut -d'|' -f1 "$GATE_LOG")" = "$ids" ]
  [ "$(jq -r '.gate_runs[-1].gate' "$FORGE_QUEUE_STATE")" = "$TMP/gate.sh" ]
  for id in $ids; do [ "$(outcome_for "$id")" = "merged" ]; done
}

@test "AB#957: a signal at any step of taking or releasing the writer lock leaves the next runner's lock alone" {
  # In one shell: take W again and let go of it, once per step of that, with TERM sent
  # at that step, and another runner that takes the lock the moment it can -- just
  # before the signal, or just after its handler. A DEBUG trap runs before each command,
  # which is also where bash runs a handler. What must hold every time: the other runner
  # gets the lock, and at the end it is still there, with nothing written into it. That
  # runner has not got round to its owner record, so nothing but the order of this run's
  # own steps can protect its lock.
  cat >"$TMP/steps.sh" <<'EOF'
source "$Q" >/dev/null 2>&1
L="${FORGE_QUEUE_STATE}.lock"
next_runner() {
  [ -z "$TAKEN" ] || return 0
  if command mkdir "$L" 2>/dev/null; then TAKEN=1; fi
}
step() {
  if [ "$BASH_SUBSHELL" -ne 0 ] || [ "$ARMED" -ne 1 ]; then return 0; fi
  STEP=$((STEP + 1))
  [ "$STEP" -ge "$AT" ] || return 0
  if [ "$STEP" -eq "$AT" ]; then
    WHERE="${BASH_COMMAND%%$'\n'*}"
    if [ "$FIRST" = runner ]; then next_runner; fi
    kill -TERM "$$"
  fi
  next_runner
}
ARMED=0 TAKEN="" bad=0
_queue_lock && _queue_unlock || exit 9      # as in a re-take: the handlers are in place
_queue_trap_add() { :; }
hostname() { echo h; }
set -T
trap step DEBUG
for FIRST in signal runner; do
  AT=1
  while :; do
    rm -rf "$L"; _QUEUE_SIGNALED=0; _QUEUE_LOCK_DIR=""; TAKEN=""; STEP=0
    ARMED=1
    if _queue_lock; then _queue_unlock; fi
    ARMED=0
    [ "$STEP" -ge "$AT" ] || break
    next_runner
    if [ -z "$TAKEN" ]; then
      echo "BAD step $AT ($FIRST first): the lock was left behind [$WHERE]"; bad=1
    elif [ ! -d "$L" ]; then
      echo "BAD step $AT ($FIRST first): the next runner's lock was removed [$WHERE]"; bad=1
    elif [ -e "$L/owner" ]; then
      echo "BAD step $AT ($FIRST first): written into the next runner's lock: $(cat "$L/owner") [$WHERE]"; bad=1
    fi
    AT=$((AT + 1))
  done
  echo "$FIRST first: $((AT - 1)) steps"
  [ "$AT" -gt 20 ] || bad=1
done
trap - DEBUG
# A lock that was taken over while this run held it is not this run's to remove.
rm -rf "$L"; _QUEUE_SIGNALED=0
_queue_lock || bad=1
echo "pid=1 host=next-runner" >"$L/owner"
_queue_unlock
[ "$(cat "$L/owner" 2>&1)" = "pid=1 host=next-runner" ] || { echo "BAD: a lock taken over was removed"; bad=1; }
rm -rf "$L"
exit "$bad"
EOF
  mock_seed
  Q="$QUEUE" FORGE_QUEUE_LOCK_TRIES=2 run bash "$TMP/steps.sh"
  echo "$output"
  [ "$status" -eq 0 ]
}

@test "AB#957: a signal while the writer lock is being removed neither removes another runner's lock nor leaves its own" {
  mock_seed
  fixture_native_batching
  ids="$(propose_changes 1)"
  enqueue_all $ids
  q="$(_tracked_queue "$TMP/gate.sh")"
  # `rmdir` with a wide window: before the directory is gone, or after.
  mkdir -p "$TMP/shim"
  cat >"$TMP/shim/rmdir" <<EOF
#!/usr/bin/env bash
if [ "\$REMOVE" = first ]; then "$(command -v rmdir)" "\$@"; fi
: >"$TMP/removing"
sleep 2
if [ "\$REMOVE" != first ]; then "$(command -v rmdir)" "\$@"; fi
EOF
  chmod +x "$TMP/shim/rmdir"
  _hold "pid={pid} host=h since=2026-01-01T00:00:00Z path=/other/drain"

  # Gone, and the next runner has it when the signal is handled: one sent to the run
  # alone, and one sent to its whole group, as Ctrl-C is, which hits `rmdir` too.
  for to in run group; do
    rm -rf "${FORGE_QUEUE_STATE}.lock" "$TMP/removing"
    _bg "$TMP/q.out" env -u FORGE_QUEUE_GATE PATH="$TMP/shim:$PATH" REMOVE=first bash "$q" integrate
    _until "the lock is being removed" test -e "$TMP/removing"
    mkdir "${FORGE_QUEUE_STATE}.lock"
    if [ "$to" = run ]; then kill -TERM "$BG_LAST"; else kill -TERM -- "-$BG_LAST"; fi
    _wait_exit "$BG_LAST"
    echo "to the $to: rc=$WAIT_RC"; cat "$TMP/q.out"
    [ "$WAIT_RC" -eq 143 ]
    [ -d "${FORGE_QUEUE_STATE}.lock" ]
    [ ! -e "${FORGE_QUEUE_STATE}.lock/owner" ]
    _untouched "$ids"
  done
  rm -rf "${FORGE_QUEUE_STATE}.lock" "$TMP/removing"

  # Not gone yet: it goes all the same.
  _bg "$TMP/q.out" env -u FORGE_QUEUE_GATE PATH="$TMP/shim:$PATH" REMOVE=last bash "$q" integrate
  _until "the lock is being removed" test -e "$TMP/removing"
  [ -d "${FORGE_QUEUE_STATE}.lock" ]
  kill -TERM -- "-$BG_LAST"
  _wait_exit "$BG_LAST"
  echo "rc=$WAIT_RC"; cat "$TMP/q.out"
  [ "$WAIT_RC" -eq 143 ]
  [ ! -e "${FORGE_QUEUE_STATE}.lock" ]
  _untouched "$ids"
  _group_gone "$BG_LAST"
}

# _printable -- $output holds nothing that steers a terminal, and no line that starts
# with the text FAKE (which every hostile value below puts after a line break).
_printable() {
  echo "$output" | od -c | tail -40
  [ -z "$(python3 -I -c '
import sys
t = sys.argv[1]
bad = [c for c in t if c != "\n" and not c.isprintable()]
bad += [l for l in t.split("\n") if l.startswith("FAKE")]
print("".join("%r " % b for b in bad), end="")' "$output")" ]
}

@test "AB#957: what another process wrote is printed filtered and capped -- the lock's owner record, the state file, the platform" {
  mock_seed
  fixture_no_native_queue
  ids="$(propose_changes 4)"
  # shellcheck disable=SC2086
  set -- $ids
  # ESC, BEL, CR, a line break, a C1 control (CSI) and a right-to-left override.
  evil=$'\e[2J\a\r\nFAKE\u009b1m\u202e'
  enqueue_all "$1" "$2"

  # The lock's owner record.
  mkdir "${FORGE_QUEUE_STATE}.lock"
  { printf 'pid=4242 host=h%s' "$evil"; printf 'x%.0s' {1..3000}; } >"${FORGE_QUEUE_STATE}.lock/owner"
  FORGE_QUEUE_LOCK_TRIES=2 run bash "$QUEUE" enqueue "$3"
  [ "$status" -eq 1 ]
  _printable
  holder="$(grep "Holder: " <<<"$output")"
  grep -qF "Holder: pid=4242 host=h?[2J" <<<"$holder"
  [ "${#holder}" -le 420 ]
  rm -rf "${FORGE_QUEUE_STATE}.lock"

  # The state file: why batching is off, a work item, an outcome.
  jq --arg e "$evil" '.batching = "unsafe" | .batching_reason = "why" + $e
                      | .entries[].work_item = "AB#1" + $e' "$FORGE_QUEUE_STATE" >"$TMP/s"
  mv "$TMP/s" "$FORGE_QUEUE_STATE"
  for op in mode status; do
    run bash "$QUEUE" "$op"
    [ "$status" -eq 0 ]
    _printable
    grep -qF "why" <<<"$output"
  done
  POISON="$1" run bash "$QUEUE" integrate
  [ "$status" -eq 4 ]
  _printable
  grep -qF "EJECTED $1 (AB#1?[2J" <<<"$output"
  grep -qF "merged $2 (AB#1?[2J" <<<"$output"
  run bash "$QUEUE" outcomes
  _printable
  # The record itself is not altered.
  [ "$(jq -r '.outcomes[0].work_item' "$FORGE_QUEUE_STATE")" = "AB#1$evil" ]

  # The platform: a state it reports when a change is offered, and when it lands.
  mock_patch --arg id "$3" --arg e "$evil" '.proposals[$id].state = "odd" + $e'
  run bash "$QUEUE" enqueue "$3"
  [ "$status" -eq 3 ]
  _printable
  grep -qF "the proposal is 'odd?[2J" <<<"$output"
  bash "$QUEUE" enqueue "$4" >/dev/null 2>&1
  mock_patch --arg id "$4" --arg e "$evil" '.proposals[$id].target_branch = "odd" + $e'
  run bash "$QUEUE" integrate
  [ "$status" -eq 4 ]
  _printable
  grep -qF "to 'odd?[2J" <<<"$output"

  # An entry that is not usable at all.
  jq --arg e "$evil" '.entries = [{id:("x" + $e), work_item:"", source_branch:"s",
        target_branch:"main", strategy:"squash", state:"queued"}]' "$FORGE_QUEUE_STATE" >"$TMP/s"
  mv "$TMP/s" "$FORGE_QUEUE_STATE"
  run bash "$QUEUE" integrate
  [ "$status" -eq 1 ]
  _printable
  grep -qF "unusable id" <<<"$output"
}

@test "AB#957: a run told to stop right after its wait does not write the state file -- the writer lock is no longer its own" {
  mock_seed
  fixture_no_native_queue
  ids="$(propose_changes 1)"
  enqueue_all $ids
  q="$(_tracked_queue "$TMP/gate.sh")"
  # `jq` as the run finds it: once armed, the reading of the gate -- the last thing it
  # does between re-taking the writer lock and writing its mode -- sends the run a TERM.
  # What the next runner will have written by then is put in place just before.
  mkdir -p "$TMP/shim"
  cat >"$TMP/shim/jq" <<EOF
#!/usr/bin/env bash
if [ -e "$TMP/armed" ] && [ "\$1 \$2" = "-r .gate" ]; then
  rm -f "$TMP/armed"
  read -r owner <"${FORGE_QUEUE_STATE}.lock/owner"
  "$(command -v jq)" '.mode = "the next runner\u0027s"' "$FORGE_QUEUE_STATE" >"$TMP/theirs"
  cp "$TMP/theirs" "$FORGE_QUEUE_STATE"
  owner="\${owner%% *}"
  kill -TERM "\${owner#pid=}" && : >"$TMP/sent"
fi
exec "$(command -v jq)" "\$@"
EOF
  chmod +x "$TMP/shim/jq"
  _hold "pid={pid} host=h since=2026-01-01T00:00:00Z path=/other/drain"
  _bg "$TMP/q.out" env -u FORGE_QUEUE_GATE PATH="$TMP/shim:$PATH" bash "$q" integrate
  QPID="$BG_LAST"
  _wait_for "$TMP/q.out" "held by: pid=$HOLDER "
  : >"$TMP/armed"
  kill -KILL "$HOLDER"
  _wait_exit "$QPID"
  echo "rc=$WAIT_RC"; cat "$TMP/q.out"
  [ -e "$TMP/sent" ]
  [ "$WAIT_RC" -eq 143 ]
  cmp "$TMP/theirs" "$FORGE_QUEUE_STATE"
  _untouched "$ids"
  [ ! -e "${FORGE_QUEUE_STATE}.lock" ]
  [ "$(_lock_state)" = "free" ]
}

@test "AB#957: a signal just before a run writes the state file, up to its gate or when a narrowing degrades the queue, does not let it write without the writer lock" {
  # In one shell, as in the "any step of taking or releasing" test. A first pass, with no
  # signal, notes at which step each replacement of the state file happens. Then TERM
  # before each of the six commands leading up to each: that is where a missing check
  # shows, since a signal further back has to pass the same commands. Every replacement
  # is checked for whether the writer lock is this run's at that moment. The host lock
  # is busy at the first try and won at once; what a gate, the forge or python would do
  # is stubbed.
  cat >"$TMP/steps.sh" <<'EOF'
source "$Q" >/dev/null 2>&1
L="${FORGE_QUEUE_STATE}.lock"
mv() {
  local line=""
  if [ "${2:-}" = "$FORGE_QUEUE_STATE" ]; then
    { read -r line <"$L/owner"; } 2>/dev/null || true
    case "$line" in "pid=$$ "*) ;; *) echo x >>"$W/unlocked" ;; esac
    [ "$AT" -ne 0 ] || echo "$STEP" >>"$W/steps"
  fi
  command mv "$@"
}
_queue_resolve_gate() {
  _QUEUE_GATE_EFFECTIVE=true _QUEUE_GATE_SOURCE=tracked _QUEUE_CONTAINMENT=throwaway-home
}
_queue_announce_gate() { :; }
_forge_require_adapter() { :; }
_adapter_is_nowrite() { return 1; }
get_capability() { echo false; }
_vbar_python() { echo true; }
_vbar_lock_info_write() { :; }
hostname() { echo h; }
_queue_host_try() {
  if [ "$BUSY" -eq 0 ]; then return 0; fi
  BUSY=0
  return 75
}
_queue_gate_set() { return "$VERDICT"; }

to_the_gate() { BUSY=1 VERDICT=130; integrate; }
narrowing() {
  BUSY=0 VERDICT=0 _QUEUE_GATE_SOURCE=tracked
  _queue_lock || return 1
  _queue_attribute main 1 a b
  _queue_unlock
}
step() {
  if [ "$BASH_SUBSHELL" -ne 0 ] || [ "$ARMED" -ne 1 ]; then return 0; fi
  # These two have a test of their own.
  case " ${FUNCNAME[*]} " in *" _queue_lock "*|*" _queue_unlock "*) return 0 ;; esac
  STEP=$((STEP + 1))
  if [ "$STEP" -eq "$AT" ]; then
    WHERE="${FUNCNAME[1]:-}: ${BASH_COMMAND%%$'\n'*}"
    kill -TERM "$$"
  fi
}
ARMED=0 bad=0
: >"$VBAR_LOCK_FILE"
_queue_lock && _queue_unlock || exit 9      # the handlers are in place from here on
_queue_trap_add() { :; }
set -T
trap step DEBUG
run_with_term_at() {
  AT="$1"
  rm -rf "$L" "$W/unlocked"
  cp "$W/seed.json" "$FORGE_QUEUE_STATE"
  _QUEUE_SIGNALED=0 _QUEUE_LOCK_DIR="" _QUEUE_HOST_HELD=0 _QUEUE_GATE_INTERRUPTED=0 STEP=0 WHERE=""
  ARMED=1
  "$WHAT" >/dev/null 2>&1 || true
  ARMED=0
  if [ -e "$W/unlocked" ]; then echo "BAD $WHAT, step $AT: written without the lock [$WHERE]"; bad=1; fi
  if [ -e "$L" ]; then echo "BAD $WHAT, step $AT: the lock was left behind [$WHERE]"; bad=1; fi
}
for WHAT in to_the_gate:4 narrowing:1; do
  writes="${WHAT#*:}" WHAT="${WHAT%:*}"
  : >"$W/steps"
  run_with_term_at 0
  echo "$WHAT writes at steps: $(tr '\n' ' ' <"$W/steps")"
  [ "$(grep -c . "$W/steps")" -eq "$writes" ] || { echo "BAD $WHAT: not the $writes writes expected"; bad=1; }
  for w in $(cat "$W/steps"); do
    for back in 5 4 3 2 1 0; do
      run_with_term_at "$((w - back))"
      [ -n "$WHERE" ] || { echo "BAD $WHAT, step $AT: no signal was sent"; bad=1; }
    done
  done
done
trap - DEBUG
# Told to stop during a narrowing's gate that comes back red: nobody is ejected.
_queue_gate_set() { kill -TERM "$$"; return 1; }
WHAT=narrowing
run_with_term_at 1000
if [ "$_QUEUE_GATE_INTERRUPTED" -ne 143 ] || [ "$(jq '.outcomes | length' "$FORGE_QUEUE_STATE")" -ne 0 ]; then
  echo "BAD: a verdict was acted on after the signal"; bad=1
fi
exit "$bad"
EOF
  mock_seed
  mkdir -p "$TMP/w"
  bash "$QUEUE" status >/dev/null
  jq '.entries = [("a", "b") | {id: ., work_item: "", source_branch: ("feat/" + .),
        target_branch: "main", strategy: "squash", state: "queued"}]' "$FORGE_QUEUE_STATE" >"$TMP/w/seed.json"
  Q="$QUEUE" W="$TMP/w" run bash "$TMP/steps.sh"
  echo "$output"
  [ "$status" -eq 0 ]
}

# _keep_locked <file>... -- a process that holds the kernel lock on each, as a waiting
# run does on its own file.
_keep_locked() {
  _bg "$TMP/kept.out" python3 -I -c '
import fcntl, os, sys, time
for p in sys.argv[1:]:
    fcntl.flock(os.open(p, os.O_RDONLY), fcntl.LOCK_EX)
print("kept", flush=True)
time.sleep(300)' "$@"
  _wait_for "$TMP/kept.out" kept
}

@test "AB#957: a waiting file that cannot be read hides no other -- status says so on stderr, and it does not decide the mode" {
  mock_seed
  fixture_no_native_queue
  ids="$(propose_changes 1)"
  enqueue_all $ids
  q="$(_tracked_queue "$TMP/gate.sh")"
  _hold "pid={pid} host=h since=2026-01-01T00:00:00Z path=/other/drain"
  _bg "$TMP/q.out" env -u FORGE_QUEUE_GATE bash "$q" integrate
  QPID="$BG_LAST"
  _wait_for "$TMP/q.out" "held by: pid=$HOLDER "

  # What a record looks like, from the run's own. Then files that are locked like it,
  # each with one thing wrong; every one sorts or parses first where that matters.
  w="${FORGE_QUEUE_STATE}.waiting"
  own="$(cat "$w".*)"
  echo "$own"
  _status
  [ "$(jq -c '[.waiting[].pid]' <<<"$STATUS")" = "[$QPID]" ]
  crafted="$(jq -c '.pid = 1 | .batches = false | .mode = "serialized" | .mode_reason = "crafted"' <<<"$own")"
  n=0
  bad() { n=$((n + 1)); printf '%s' "$1" >"$w.bad$n"; }
  bad "$(printf '[%.0s' {1..900}; printf ']%.0s' {1..900})"
  bad "$(printf '[%.0s' {1..30000})"
  bad "$(jq -c '.since = "SURROGATE"' <<<"$crafted" | sed 's/SURROGATE/\\ud800/')"
  bad ""
  bad "not JSON"
  bad '[]'
  bad "$(jq -c '.since = ""' <<<"$crafted")"
  bad "$(jq -c '.since = 0' <<<"$crafted")"
  bad "$(jq -c 'del(.since)' <<<"$crafted")"
  bad "$(jq -c '.pid = "1"' <<<"$crafted")"
  bad "$(jq -c '.mode = "native-batched"' <<<"$crafted")"
  bad "$(jq -c '.mode = "odd"' <<<"$crafted")"
  bad "$(jq -c '.unit = [["x"]]' <<<"$crafted")"
  bad "$(jq -c '.mode_reason = null' <<<"$crafted")"
  _keep_locked "$w".bad*
  : >"$w.unlocked"            # left behind by a killed run: no reason to warn
  ln -s "$w.bad1" "$w.link"   # no run makes a link

  _status 2>"$TMP/err"
  cat "$TMP/err"
  [ "$(jq -c '[.waiting[].pid]' <<<"$STATUS")" = "[$QPID]" ]
  [ "$(jq -r '.mode' <<<"$STATUS")" = "harness-batched" ]
  grep -qF "$n waiting file(s) could not be read" "$TMP/err"
  _kept="$BG_LAST"
  kill -KILL "$_kept"
  _wait_exit "$_kept"

  # A lone surrogate inside a text is replaced, and the record is read. Many long ones
  # together are more than an argument can hold.
  long="$(jq -c '.unit = [range(150) | "x" * 400]' <<<"$crafted")"
  for i in {1..24}; do printf '%s' "$long" >"$w.long$i"; done
  jq -c '.mode_reason = "SURROGATE"' <<<"$crafted" | sed 's/SURROGATE/\\ud800/' >"$w.long1"
  _keep_locked "$w".long*
  _status 2>"$TMP/err" >/dev/null
  cat "$TMP/err"
  [ "$(jq '.waiting | length' <<<"$STATUS")" -eq 25 ]
  [ "$(jq --argjson p "$QPID" '[.waiting[] | select(.pid == $p)] | length' <<<"$STATUS")" -eq 1 ]
  [ "$(jq '[.waiting[] | select(.mode_reason == "?")] | length' <<<"$STATUS")" -eq 1 ]
  ! grep -qF "could not be read" "$TMP/err"
}

@test "AB#957: no character that is invisible or steers text gets through the filter -- in a value, in a field's name, after a byte that is not UTF-8" {
  mock_seed
  ids="$(propose_changes 1)"
  # By code point: every control, format, private-use and separator character and
  # everything that is ignorable by default, whole ranges by their ends and middle.
  python3 -I -c '
import json, sys
one = [0x7f, 0x80, 0x85, 0x9b, 0x9f, 0xa0, 0xad, 0x34f, 0x600, 0x605, 0x61c, 0x6dd, 0x70f, 0x8e2,
       0x115f, 0x1160, 0x1680, 0x17b4, 0x17b5, 0x2800, 0x3000, 0x3164, 0xfeff, 0xffa0, 0xe000,
       0xf8ff, 0xf0000, 0x10fffd, 0x110bd, 0x110cd, 0x1bca0, 0x1d173, 0x1d17a]
for lo, hi in ((0x180b, 0x180f), (0x2000, 0x200f), (0x2028, 0x202f), (0x205f, 0x206f),
               (0xfe00, 0xfe0f), (0xfff0, 0xfffb), (0xe0000, 0xe0fff)):
    one += range(lo, hi + 1)
bad = [chr(c) for c in one]
json.dump({"value": "".join(bad), "n": len(bad), "keys": {"k" + c: "v" + c for c in bad}}, open(sys.argv[1], "w"))
' "$TMP/bad.json"
  n="$(jq .n "$TMP/bad.json")"
  # What is left: ASCII only, and as many "?" as there were characters.
  _all_replaced() {
    python3 -I -c '
import json, sys
def texts(v):
    if isinstance(v, str): yield v
    elif isinstance(v, list):
        for i in v: yield from texts(i)
    elif isinstance(v, dict):
        for k, i in v.items(): yield k; yield from texts(i)
t = "".join(texts(json.loads(sys.stdin.read())))
left = sorted({"U+%04X" % ord(c) for c in t if ord(c) > 126})
print("left:", " ".join(left[:20]))
sys.exit(bool(left) or t.count("?") < int(sys.argv[1]))' "$1"
  }

  # Printed as text.
  Q="$QUEUE" B="$TMP/bad.json" run bash -c 'source "$Q" 2>/dev/null; jq -j .value "$B" >"$B.txt"
    v="$(cat "$B.txt")"; for i in 0 1 2 3 4 5 6 7 8 9 10 11; do _queue_shown "${v:$((i * 400)):400}"; done'
  [ "$status" -eq 0 ]
  jq -Rs . <<<"$output" | _all_replaced "$n"

  # Printed as JSON, in a value and in the name of a field.
  bash "$QUEUE" status >/dev/null
  jq --slurpfile b "$TMP/bad.json" '.batching = {deep: [$b[0].keys]} | .batching_reason = $b[0].value
      | .outcomes = [{id: "1", outcome: "rejected", reason: $b[0].value} + $b[0].keys]' \
    "$FORGE_QUEUE_STATE" >"$TMP/s"
  mv "$TMP/s" "$FORGE_QUEUE_STATE"
  for op in status outcomes; do
    bash "$QUEUE" "$op" >"$TMP/out"
    _all_replaced "$n" <"$TMP/out"
  done
  # And what is legible stays: letters, signs and emoji, line breaks as JSON has them.
  jq '.outcomes = [{"n\u00e4me \u2014": "\u00e5\u00e4\u00f6 \u2014 \ud83d\ude00\n\u4e2d", "f": false, "z": null}]' \
    "$FORGE_QUEUE_STATE" >"$TMP/s"
  mv "$TMP/s" "$FORGE_QUEUE_STATE"
  [ "$(bash "$QUEUE" outcomes | jq -cS .)" = "$(jq -cS .outcomes "$FORGE_QUEUE_STATE")" ]

  # The lock's owner record: a byte that is not UTF-8 costs only itself.
  mkdir "${FORGE_QUEUE_STATE}.lock"
  for rec in 'pid=4242 \xff host=h\n' '\xffpid=4242 host=h\n'; do
    printf "$rec" >"${FORGE_QUEUE_STATE}.lock/owner"
    LC_ALL=en_US.UTF-8 FORGE_QUEUE_LOCK_TRIES=1 run bash "$QUEUE" enqueue "$ids"
    echo "$output"
    [ "$status" -eq 1 ]
    grep "Holder: " <<<"$output" | grep -F "pid=4242 " | grep -qF "host=h"
  done
}

# @verifies REQ-512
@test "AB#957: status shows the mode a waiting run is in now -- degraded by another runner meanwhile, or no longer" {
  mock_seed
  fixture_no_native_queue
  ids="$(propose_changes 1)"
  enqueue_all $ids
  q="$(_tracked_queue "$TMP/gate.sh")"
  _hold "pid={pid} host=h since=2026-01-01T00:00:00Z path=/other/drain"
  _bg "$TMP/q1.out" env -u FORGE_QUEUE_GATE bash "$q" integrate
  one="$BG_LAST"
  _wait_for "$TMP/q1.out" "held by: pid=$HOLDER "
  _status FORGE_QUEUE_BATCHING=off
  [ "$(jq -r '.mode' <<<"$STATUS")" = "harness-batched" ]
  _mode_of() { jq -r --argjson p "$1" '.waiting[] | select(.pid == $p) | .mode + ": " + .mode_reason' <<<"$STATUS"; }

  # Another runner degrades the queue. Shown to every reader, for the run and as a whole.
  bash -c 'source "$1"; _queue_lock; _queue_degrade "an interaction"; _queue_unlock' _ "$q" 2>/dev/null
  for v in off auto; do
    _status FORGE_QUEUE_BATCHING="$v"
    [ "$(jq -r '.mode' <<<"$STATUS")" = "serialized" ]
    [ "$(jq -r '.mode_reason' <<<"$STATUS")" = "batching is unsafe here: an interaction" ]
    [ "$(_mode_of "$one")" = "serialized: batching is unsafe here: an interaction" ]
  done
  [ "$(jq -r '.batching' <<<"$STATUS")" = "unsafe" ]

  # Two runs that began to wait after that, one of them told not to batch in any case.
  _bg "$TMP/q2.out" env -u FORGE_QUEUE_GATE bash "$q" integrate
  two="$BG_LAST"
  _wait_for "$TMP/q2.out" "held by: pid=$HOLDER "
  _bg "$TMP/q3.out" env -u FORGE_QUEUE_GATE FORGE_QUEUE_BATCHING=off bash "$q" integrate
  three="$BG_LAST"
  _wait_for "$TMP/q3.out" "held by: pid=$HOLDER "
  _status
  [ "$(jq -r '[.waiting[].mode] | unique | join(" ")' <<<"$STATUS")" = "serialized" ]
  grep -qF "FORGE_QUEUE_BATCHING=off" <<<"$(_mode_of "$three")"

  # Somebody resets the queue by hand: the first two batch again, the third does not.
  jq '.batching = "auto" | .batching_reason = ""' "$FORGE_QUEUE_STATE" >"$TMP/s"
  mv "$TMP/s" "$FORGE_QUEUE_STATE"
  _status FORGE_QUEUE_BATCHING=off
  for p in "$one" "$two"; do
    grep -q "^harness-batched: the platform declares no native merge queue" <<<"$(_mode_of "$p")"
  done
  grep -q "^serialized: .*FORGE_QUEUE_BATCHING=off" <<<"$(_mode_of "$three")"
  [ "$(jq -r '.mode == .waiting[0].mode' <<<"$STATUS")" = "true" ]
  # Where the platform cannot be asked, the recorded modes are shown, and said to be so.
  mkdir "$TMP/no-state"
  _status FORGE_MOCK_STATE="$TMP/no-state" 2>"$TMP/err"
  cat "$TMP/err"
  [ "$(_mode_of "$two")" = "serialized: batching is unsafe here: an interaction" ]
  grep -qF "the one it recorded when it began to wait is shown" "$TMP/err"
  # What `waiting` holds for each is the same as ever.
  [ "$(jq -c '[.waiting[] | keys] | unique' <<<"$STATUS")" = '[["mode","mode_reason","pid","since","unit"]]' ]
}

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

# The builder takes COMMIT IDS, never branch names — a clone rewrites the
# source's refs/heads/* into refs/remotes/origin/*, so a name resolved inside
# the clone can point somewhere else entirely. These helpers resolve in the
# real fixture repository, which is where the queue resolves too.
git_sha() { git -C "$GITREPO" rev-parse "$1"; }

@test "REQ-512: the default builder really produces base plus every change in the unit" {
  git_fixture
  git_branch_with feat/one one.txt hello
  git_branch_with feat/two two.txt world

  run bash -c "cd '$GITREPO' && source '$QUEUE' >/dev/null 2>&1; _queue_git_build '$TMP/w' $(git_sha main) $(git_sha feat/one) $(git_sha feat/two)"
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

  run bash -c "cd '$GITREPO' && source '$QUEUE' >/dev/null 2>&1; _queue_git_build '$TMP/w' $(git_sha main) $(git_sha feat/one) $(git_sha feat/two)"
  echo "$output"
  # 3 is the queue's "this set does not combine" code — distinct from a gate
  # failure, because the remedy is a rebase, not a fix.
  [ "$status" -eq 3 ]
}

# A repository whose LOCAL main and origin/main have diverged, with a stale
# remote-tracking ref on top — i.e. every checkout that has been worked in for
# more than five minutes.
#
#   origin/main : A ──> C          (pushed by someone else)
#   local  main : A ──> B          (a local commit, never pushed)
#   refs/remotes/origin/main       (still at A until something fetches)
#
# What merges is C + the change. Anything that gates B + the change, or A + the
# change, is gating a tree that will never exist.
git_divergent_fixture() {
  UPSTREAM="$TMP/upstream.git"
  GITREPO="$TMP/local"
  local seed="$TMP/seed"
  git init -q --bare -b main "$UPSTREAM"
  git init -q -b main "$seed"
  git -C "$seed" config user.email queue@example.invalid
  git -C "$seed" config user.name queue
  echo A >"$seed/base.txt"
  git -C "$seed" add -A && git -C "$seed" commit -qm A
  git -C "$seed" remote add origin "$UPSTREAM"
  git -C "$seed" push -q origin main

  git clone -q "$UPSTREAM" "$GITREPO"
  git -C "$GITREPO" config user.email queue@example.invalid
  git -C "$GITREPO" config user.name queue

  # The change being integrated, branched from A.
  git -C "$GITREPO" checkout -q -b feat/x main
  echo change >"$GITREPO/x.txt"
  git -C "$GITREPO" add -A && git -C "$GITREPO" commit -qm x
  git -C "$GITREPO" checkout -q main

  # B: local-only, never pushed.
  echo B >>"$GITREPO/base.txt"
  git -C "$GITREPO" add -A && git -C "$GITREPO" commit -qm B

  # C: pushed to origin by somebody else. This checkout has not fetched it, so
  # its refs/remotes/origin/main still says A.
  echo C >"$seed/origin-only.txt"
  git -C "$seed" add -A && git -C "$seed" commit -qm C
  git -C "$seed" push -q origin main
}

@test "REQ-512: the default base tip and the default builder agree, and gate what origin will merge into" {
  git_divergent_fixture
  # BOTH defaults, together: no tip stub, no builder stub. This is the pair
  # that ships.
  unset FORGE_QUEUE_BASE_TIP FORGE_QUEUE_MERGE_BUILDER
  export FORGE_QUEUE_STATE="$TMP/queue.json"
  cat >"$FORGE_QUEUE_STATE" <<JSON
{"version":1,"mode":"","mode_reason":"","batching":"auto","batching_reason":"",
 "entries":[{"id":"p1","work_item":"AB#901","source_branch":"feat/x",
             "target_branch":"main","strategy":"squash","state":"queued","enqueued_at":"now"}],
 "outcomes":[],"gate_runs":[]}
JSON

  # The gate reports the tree it was handed: its HEAD's parents and its files.
  cat >"$TMP/reporting-gate.sh" <<'EOF'
#!/usr/bin/env bash
{ echo "tip=$FORGE_QUEUE_GATED_TIP"
  echo "parents=$(git rev-list --parents -n 1 HEAD)"
  echo "base=$(tr '\n' ',' <base.txt)"
  ls
} >"$REPORT"
EOF
  chmod +x "$TMP/reporting-gate.sh"
  export FORGE_QUEUE_GATE="bash $TMP/reporting-gate.sh"
  export REPORT="$TMP/report.txt"
  export FORGE_QUEUE_GATE_ENV="REPORT"

  local origin_main local_main
  # What origin/main REALLY is — read from the upstream, not from this
  # checkout's opinion of it.
  origin_main="$(git -C "$UPSTREAM" rev-parse main)"
  local_main="$(git -C "$GITREPO" rev-parse refs/heads/main)"
  [ "$origin_main" != "$local_main" ]

  run bash -c "cd '$GITREPO' && source '$QUEUE' >/dev/null 2>&1; _queue_gate_set unit main p1"
  echo "$output"
  [ "$status" -eq 0 ]

  echo "gate report:"; cat "$REPORT"
  # 1. The tip the queue recorded is origin/main's commit — it FETCHED to find
  #    it, because this checkout's remote-tracking ref was two commits stale.
  grep -qx "tip=${origin_main}" "$REPORT"
  # 2. The tree the gate actually ran in is a merge whose FIRST parent is that
  #    same commit — not the local branch that happens to share the name.
  grep -qE "^parents=[0-9a-f]+ ${origin_main}( |\$)" "$REPORT"
  # 3. And by content, which survives any refactor of the ids: origin's
  #    commit is in the tree, the local-only commit's content is NOT, and the
  #    change being integrated is.
  grep -qx "origin-only.txt" "$REPORT"
  grep -qx "x.txt" "$REPORT"
  grep -qx "base=A," "$REPORT"
  # …and the recorded tip is the one the state file kept, too.
  [ "$(jq -r '.gate_runs[0].base_tip' "$FORGE_QUEUE_STATE")" = "$origin_main" ]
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
    "tests/harness/integration-queue.bats" "tests/harness/forge-conformance.bats" \
    "scripts/governance-profile.sh" "templates/gate.json.example" \
    "docs/governance-profile.md" "tests/harness/governance-profile.bats"
}

# plant_and_validate <relative-path> <content> — plant one bypass spelling in a
# fresh sandbox and report what validate-config.sh did about it. Prints the
# run's output; returns its exit status.
plant_and_validate() {
  local rel="$1" content="$2" parent sandbox rc=0
  parent="$(mktemp -d "${TMPDIR:-/tmp}/integration-queue-parent.XXXXXX")"
  sandbox="$parent/repo"
  fixture_repo_copy "${BATS_FILE_TMPDIR}/template" "$sandbox"
  mkdir -p "$(dirname "$sandbox/$rel")"
  printf '%s\n' "$content" >>"$sandbox/$rel"
  bash "$sandbox/scripts/validate-config.sh" 2>&1 || rc=$?
  rm -rf "$parent"
  return "$rc"
}

# ONE fixture per SPELLING, because the gate is only evidence for the shapes it
# has actually been shown to catch. The first cut of this test planted the CLI
# spelling alone, and a scan that caught only that would have passed it while
# missing the sourced call — the very idiom queue.sh itself uses — and every
# call site under tests/ and templates/, which it did not even look at. The
# last row is `then` in COLUMN ONE, which a wrapped `if` produces and which the
# mid-line-only version of this pattern walked straight past.
#
# @falsifies section:Integration queue: nothing lands outside it
@test "REQ-512: validate-config.sh fails when a change is landed outside the queue" {
  local rel content out rc

  # The four rows are: where it is planted | how it is spelled.
  while IFS='|' read -r rel content; do
    [ -n "$rel" ] || continue
    rc=0
    out="$(plant_and_validate "$rel" "$content")" || rc=$?
    echo "--- planted in ${rel}: ${content}"
    echo "$out" | grep -E "lands a change outside|^ok:   no landing call site" || true
    [ "$rc" -ne 0 ]
    grep -qF "lands a change outside the integration queue" <<<"$out"
    grep -qF "$rel" <<<"$out"
  done <<'FIXTURES'
home/skills/drain/references/change-flow.md|bash "$FORGE" land_proposal "$proposal_id" --strategy squash
home/skills/drain/references/change-flow.md|land_proposal "$proposal_id" --strategy squash
scripts/drain-publish.sh|bash "${FORGE_PORT}" land_proposal "$proposal_id" --strategy squash
tests/harness/planted-bypass.bats|  run bash "$PORT" land_proposal "$id" --strategy squash
templates/publish-step.sh|bash ./scripts/forge/port.sh land_proposal "$1" --strategy squash
scripts/drain-publish.sh|then land_proposal "$proposal_id" --strategy squash
FIXTURES
}

# The SOURCED spelling is the one worth spelling out on its own: the path and
# the call are on DIFFERENT LINES, so a pattern that requires both on one line
# reports "ok" over a file that lands changes outside the queue.
@test "REQ-512: validate-config.sh fails on a sourced port with a bare landing call" {
  local out rc=0
  out="$(plant_and_validate "scripts/drain-publish.sh" \
    "$(printf 'source scripts/forge/port.sh\nland_proposal "$proposal_id" --strategy squash\n')")" || rc=$?
  echo "$out" | grep -E "lands a change outside|^ok:   no landing call site" || true
  [ "$rc" -ne 0 ]
  grep -qF "lands a change outside the integration queue" <<<"$out"
  grep -qF "scripts/drain-publish.sh" <<<"$out"
}

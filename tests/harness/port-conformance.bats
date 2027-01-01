#!/usr/bin/env bats
# @verifies REQ-509
# @verifies REQ-510
# @verifies REQ-524
#
# The board port's adapter-conformance suite — ONE suite, parameterized by the
# adapter under test.
#
#   bats tests/harness/port-conformance.bats                     # mock (default)
#   BOARD_CONFORMANCE_ADAPTER=mock   bats tests/harness/port-conformance.bats
#   PORT_CONFORMANCE_LIVE=1 BOARD_CONFORMANCE_ADAPTER=azuredevops \
#     BOARD_CONFIG=/path/to/scratch-board.env bats tests/harness/port-conformance.bats
#
# The reference run (mock) is offline, credential-free and gates every PR —
# CI's `bats tests/harness/` picks it up with no wiring. Azure DevOps and GitHub
# run the SAME suite behind PORT_CONFORMANCE_LIVE=1, which is off by default
# because those runs mutate the board they point at.
#
# WHAT MAKES THIS NON-VACUOUS: the operation set is enumerated from
# docs/board-port.md (via scripts/boards/contract.sh), and the argument shape of
# each operation is read from the same table. This suite keeps no list of
# operations of its own — a hand-maintained list can only ever agree with
# itself, so adding an operation to the contract and implementing it nowhere
# would pass. Here it fails on the next run.
#
# The declaration and authority assertions loop over EVERY adapter discovered by
# its @port-adapter marker, not over a list, so a platform added later is
# checked without being enumerated anywhere (REQ-524: "the contract binds every
# adapter, including ones added later"). Those assertions are offline, so they
# run in the default lane too.
#
# Several tests build deliberately non-conforming FIXTURE adapters and assert
# that the checks reject them. That is what distinguishes a conformance suite
# from a suite that merely passes.

REPO_ROOT="${BATS_TEST_DIRNAME}/../.."
BOARDS="${REPO_ROOT}/scripts/boards"
PORT="${BOARDS}/port.sh"

# An id no board has, for probing read/write paths without mutating anything.
PROBE_ID=999999999

# How many adapters must be discovered. Every check below loops over the
# adapters found by their @port-adapter marker, which means deleting one
# marker would empty EVERY loop and pass EVERY check — the suite would go green
# by checking nothing. The floor converts that into a failure. Decommissioning
# an adapter is a deliberate act, and lowering this number is part of it.
CONFORMANCE_ADAPTER_FLOOR=3

setup() {
  cd "$REPO_ROOT" || exit 1
  # shellcheck source=/dev/null
  source "${BOARDS}/contract.sh"

  ADAPTER="${BOARD_CONFORMANCE_ADAPTER:-mock}"
  LIVE="${PORT_CONFORMANCE_LIVE:-}"

  # Hermetic per-test board state for the reference adapter.
  export MOCK_BOARD_STATE="${BATS_TEST_TMPDIR}/mock-board.json"

  # A caller running the live lane supplies its own board.env; otherwise build
  # one from the contract's own configuration table, so the fixture cannot
  # drift from what the contract says each platform requires.
  if [ -z "${BOARD_CONFIG:-}" ]; then
    CFG="${BATS_TEST_TMPDIR}/board.env"
    conformance_write_config "$ADAPTER" "$CFG"
    export BOARD_CONFIG="$CFG"
  fi

  # Never let a developer's real credentials turn a hermetic assertion into a
  # live call, and never let their absence be mistaken for a test's own setup.
  if [ -z "$LIVE" ]; then
    export AZDO_DISABLE_AAD=1
    unset AZURE_DEVOPS_EXT_PAT
  fi
}

# --- helpers ----------------------------------------------------------------

# conformance_write_config <platform> <path> — a board.env holding exactly the
# keys the contract says that platform requires, with placeholder COORDINATES.
# Placeholders, not credentials: the contract forbids a credential ever being a
# configuration key, so there is nothing here to fake.
conformance_write_config() {
  local platform="$1" path="$2" key
  : >"$path"
  echo "BOARD_PLATFORM=$platform" >>"$path"
  while IFS= read -r key; do
    [ -n "$key" ] || continue
    case "$key" in
      *_ID|*_NUMBER) echo "${key}=1" >>"$path" ;;
      *) echo "${key}=conformance-placeholder" >>"$path" ;;
    esac
  done < <(board_contract_config_keys "$platform" required)
}

# port_run <op> [args...] — invoke the port as a CLI for the adapter under test.
port_run() {
  run env BOARD_PLATFORM="$ADAPTER" bash "$PORT" "$@"
}

# conformance_probe_args <operation> — synthesise a safe argument list for an
# operation FROM THE CONTRACT'S declared argument shape. Optional groups
# ([...]) are dropped; every remaining <placeholder> is substituted. A
# placeholder this function does not know is a hard failure, not a skip: the
# contract has grown an argument shape the suite cannot exercise, and silently
# probing with fewer arguments would weaken every assertion that uses it.
conformance_probe_args() {
  local op="$1" shape token out=()
  shape="$(board_contract_operation_args "$op")" || return 1
  shape="$(printf '%s' "$shape" | sed 's/\[[^]]*\]//g')"
  for token in $shape; do
    case "$token" in
      '<type>'|'<wit>')   out+=("conformance-nonexistent-type") ;;
      '<title>'|'<text>') out+=("port conformance probe") ;;
      '<id>'|'<from_id>'|'<to_id>') out+=("$PROBE_ID") ;;
      '<link_type>')      out+=("Related") ;;
      '<tag>')            out+=("conformance-probe-tag") ;;
      '<wiql>')           out+=("SELECT [System.Id] FROM WorkItems") ;;
      *)
        echo "the contract declares argument '$token' for '$op', which this suite cannot synthesise" >&2
        return 1
        ;;
    esac
  done
  printf '%s\n' ${out[@]+"${out[@]}"}
}

# conformance_announce_rule <status> <output> — THE rule behind "an adapter must
# never report success without performing the operation": if a run announces
# that the platform cannot do this, its outcome must be UNSUPPORTED (exit 2).
# Extracted so the real adapters and the deliberately-lying fixture are judged
# by the same code; a rule written twice is a rule that can pass twice for
# different reasons.
# Returns 0 conformant, 1 violating.
conformance_announce_rule() {
  local status="$1" output="$2"
  if grep -qiE 'unsupported|not supported|does not support' <<<"$output"; then
    [ "$status" -eq 2 ] || return 1
  fi
  return 0
}

# conformance_rotation_rule <adapter-file> <contract-doc> — REQ-524: an adapter
# that can fall back to a stored credential must carry a STATED rotation
# obligation.
#
# Keyed on @auth-fallback-var, NOT on @auth-capability. Keying it on the
# capability reads as obviously right and is exactly backwards: `azuredevops`
# declares `federated` and still reads AZURE_DEVOPS_EXT_PAT, so a
# capability-keyed rule exempts the one adapter in this repo that actually holds
# a rotatable long-lived secret — and an expired one is precisely what silently
# broke write-back in 2026-09. The capability names the PRIMARY path; the
# fallback variable is the thing that has to be rotated.
# Returns 0 conformant, 1 violating.
# The obligation must be stated in the adapter's OWN row of the authority
# table, not merely somewhere in the document. A whole-document grep for the
# platform and the word "rotation" on one line passed against an unrelated row
# of the deviation register — it was green while the authority table said
# nothing at all about rotating that adapter's PAT.
conformance_rotation_rule() {
  local adapter="$1" doc="$2" fallback platform row
  fallback="$(board_adapter_declaration "$adapter" auth-fallback-var)" || return 1
  [ "$fallback" != "none" ] || return 0
  platform="$(basename "$adapter" .sh)"
  row="$(BOARD_CONTRACT_DOC="$doc" board_authority_row "$platform" 2>/dev/null)" || return 1
  grep -qi 'rotation' <<<"$row" || return 1
  return 0
}

# conformance_fixture_boards — a copy of scripts/boards in the test tmpdir, so a
# deliberately non-conforming adapter can be dropped in without touching the
# real one. port.sh resolves its adapter relative to itself, so the copy is the
# only way to dispatch to a fixture.
conformance_fixture_boards() {
  local dst="${BATS_TEST_TMPDIR}/boards"
  mkdir -p "$dst"
  cp "${BOARDS}"/*.sh "${BOARDS}"/*.json "$dst/"
  printf '%s\n' "$dst"
}

# conformance_state_count — how many items the reference board holds.
conformance_state_count() {
  if [ -f "$MOCK_BOARD_STATE" ]; then
    jq '.items | length' "$MOCK_BOARD_STATE"
  else
    echo 0
  fi
}

# conformance_with_timeout <seconds> <cmd...> — run with a wall-clock limit.
# GNU `timeout` is not present on macOS, and the non-interactive assertion is
# worthless without one: a prompt would simply hang the suite instead of failing
# it. Returns 137 when the limit was hit.
conformance_with_timeout() {
  local secs="$1"; shift
  "$@" &
  local cmd_pid=$!
  ( sleep "$secs"; kill -9 "$cmd_pid" 2>/dev/null ) &
  local watch_pid=$!
  local rc=0
  wait "$cmd_pid" || rc=$?
  kill "$watch_pid" 2>/dev/null || true
  wait "$watch_pid" 2>/dev/null || true
  return "$rc"
}

# conformance_seed_story — a ready Story on the reference board; echoes its id.
conformance_seed_story() {
  local id
  id="$(env BOARD_PLATFORM=mock bash "$PORT" create_item "Agent Enabled User Story" \
    "conformance seed" --field State=New --field Tags=agent-ready)" || return 1
  printf '%s\n' "$id"
}

# conformance_requires_reference — several assertions can only be MADE against
# the reference adapter, because they verify the board's state directly rather
# than believing the adapter's own report. Skipping them elsewhere is stated,
# not silent.
conformance_requires_reference() {
  [ "$ADAPTER" = "mock" ] || skip "verifies board state directly; only the reference adapter exposes it (adapter under test: $ADAPTER)"
}

# conformance_requires_lane — the behavioural lane only runs live adapters when
# the integration lane is explicitly enabled.
conformance_requires_lane() {
  if [ "$ADAPTER" != "mock" ] && [ -z "$LIVE" ]; then
    skip "live-board lane: set PORT_CONFORMANCE_LIVE=1 to run $ADAPTER against a real board"
  fi
}

# --- the contract document --------------------------------------------------

@test "REQ-509: the contract declares a version" {
  run board_contract_version
  [ "$status" -eq 0 ]
  [[ "$output" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]
}

@test "REQ-509: the contract enumerates operations, and each has its own section" {
  run board_contract_operations
  [ "$status" -eq 0 ]
  [ -n "$output" ]
  local ops; ops="$output"
  # An operation table row with no section is a name with no semantics.
  local op
  for op in $ops; do
    grep -qE "^### \`?${op}\`?$" docs/board-port.md \
      || { echo "operation '$op' is in the contract table but has no '### $op' section"; return 1; }
  done
  # More than a handful, or the parse silently matched nothing meaningful.
  [ "$(printf '%s\n' "$ops" | wc -l | tr -d ' ')" -ge 10 ]
}

@test "REQ-509: the dispatcher exposes exactly the operation set the contract declares" {
  local from_doc from_port
  from_doc="$(board_contract_operations | LC_ALL=C sort)"
  from_port="$(board_port_public_operations | LC_ALL=C sort)"
  [ "$from_doc" = "$from_port" ] || {
    echo "contract document and port.sh disagree on the operation set:"
    diff <(printf '%s\n' "$from_doc") <(printf '%s\n' "$from_port")
    return 1
  }
}

@test "REQ-509: the contract reserves exit 2 for 'not supported on this platform'" {
  grep -qiE '^\| *`2` *\| *\*\*UNSUPPORTED\*\*' docs/board-port.md
  grep -qi 'Never returned for any other reason' docs/board-port.md
}

# --- every adapter answers the whole contract --------------------------------

@test "REQ-509: every adapter implements each contract operation or reports UNSUPPORTED" {
  local adapter op checked=0
  while IFS= read -r adapter; do
    for op in $(board_contract_operations); do
      checked=$((checked + 1))
      board_adapter_declares_operation "$adapter" "$op" && continue
      # Not implemented is a legitimate answer — but only through the
      # dispatcher's UNSUPPORTED outcome, which is asserted below.
      local platform; platform="$(basename "$adapter" .sh)"
      run env BOARD_PLATFORM="$platform" BOARD_CONFIG="$BOARD_CONFIG" bash "$PORT" "$op"
      [ "$status" -eq 2 ] || {
        echo "$platform does not implement $op, and the dispatcher exited $status instead of 2 (UNSUPPORTED)"
        return 1
      }
      [[ "$output" == *"does not implement"* ]]
    done
  done < <(board_adapter_files)
  [ "$checked" -ge 24 ]   # at least two adapters' worth; a silent empty loop fails here
}

@test "REQ-509: an adapter that omits an operation is rejected, naming the operation at fault" {
  local dst; dst="$(conformance_fixture_boards)"
  cat >"$dst/broken.sh" <<'EOF'
#!/usr/bin/env bash
# @port-adapter: broken
# @port-contract: 1.0.0
# @auth-capability: user-session
# @auth-least-authority: none
# @auth-fallback-var: none
# @failure-vocabulary: strict
set -euo pipefail
_adapter_get_item() { echo '{}'; }
EOF
  local cfg="${BATS_TEST_TMPDIR}/broken.env"
  printf 'BOARD_PLATFORM=broken\n' >"$cfg"

  run env BOARD_CONFIG="$cfg" BOARD_PLATFORM=broken bash "$dst/port.sh" create_item Story x
  [ "$status" -eq 2 ]
  [[ "$output" == *"_adapter_create_item"* ]]

  # ... and the operation it DOES implement still works, so the verdict is
  # per-operation rather than "this adapter is broken".
  run env BOARD_CONFIG="$cfg" BOARD_PLATFORM=broken bash "$dst/port.sh" get_item 1
  [ "$status" -eq 0 ]
}

@test "REQ-509: selecting a platform with no adapter fails closed and names the ones that exist" {
  local cfg="${BATS_TEST_TMPDIR}/nonesuch.env"
  printf 'BOARD_PLATFORM=nonesuch\n' >"$cfg"
  run env BOARD_CONFIG="$cfg" BOARD_PLATFORM=nonesuch bash "$PORT" get_item 1
  [ "$status" -ne 0 ]
  [[ "$output" == *"adapter not found"* ]] || [[ "$output" == *"Board adapter not found"* ]]
  [[ "$output" == *"mock"* ]]
}

# --- outcome vocabulary (adapter under test) ---------------------------------

@test "REQ-509: no operation reports success while announcing it cannot perform" {
  conformance_requires_lane
  local op args_raw checked=0
  local -a args
  for op in $(board_contract_operations); do
    # A shape the suite cannot synthesise must fail the test, not silently
    # degrade it into a zero-argument probe.
    args_raw="$(conformance_probe_args "$op")" \
      || { echo "cannot probe '$op': $args_raw"; return 1; }
    args=()
    while IFS= read -r a; do [ -n "$a" ] && args+=("$a"); done <<<"$args_raw"

    # BOARD_DRY_RUN keeps the probe non-mutating on any board, including a live
    # one; a dry-run announcement is a different message from a non-support one.
    run env BOARD_PLATFORM="$ADAPTER" BOARD_DRY_RUN=1 bash "$PORT" "$op" ${args[@]+"${args[@]}"}
    checked=$((checked + 1))
    conformance_announce_rule "$status" "$output" || {
      echo "$ADAPTER/$op announced it cannot perform the operation but exited $status"
      echo "output: $output"
      echo "Per the contract this is UNSUPPORTED and must exit 2 — a caller cannot"
      echo "otherwise distinguish 'nothing matched' from 'this board cannot do that'."
      return 1
    }
  done
  [ "$checked" -ge 12 ]
}

@test "REQ-509: UNSUPPORTED is reported as exit 2 and is distinguishable from a failure" {
  conformance_requires_lane
  local vocab; vocab="$(board_adapter_declaration "$ADAPTER" failure-vocabulary)"
  [ "$vocab" = "strict" ] || skip "$ADAPTER declares @failure-vocabulary: $vocab — FAILED and UNSUPPORTED are not yet distinguishable on it (registered deviation, see docs/board-port.md)"

  # An operation this platform cannot express.
  port_run query "SELECT [System.Id] FROM WorkItems"
  [ "$status" -eq 2 ]

  # A genuine failure must NOT borrow exit 2.
  port_run link_items 1 1 NotALinkType
  [ "$status" -ne 2 ]
  [ "$status" -ne 0 ]
  [ "$status" -ne 1 ]
}

@test "REQ-509: DECLINED is distinguishable from PERFORMED and from FAILED" {
  conformance_requires_lane
  port_run get_item "$PROBE_ID"
  [ "$status" -eq 1 ]
}

# --- success implies the operation was performed -----------------------------

@test "REQ-509: create_item reports success only when the item is on the board" {
  conformance_requires_lane
  conformance_requires_reference
  port_run create_item "Agent Enabled User Story" "conformance create"
  [ "$status" -eq 0 ]
  local id="$output"
  [ "$(jq -r --arg id "$id" '.items[$id].title' "$MOCK_BOARD_STATE")" = "conformance create" ]
}

@test "REQ-509: update_item reports success only when the change is on the board" {
  conformance_requires_lane
  conformance_requires_reference
  local id; id="$(conformance_seed_story)"
  port_run update_item "$id" --state InDevelopment --field Custom.VerificationResult=Pass
  [ "$status" -eq 0 ]
  [ "$(jq -r --arg id "$id" '.items[$id].state' "$MOCK_BOARD_STATE")" = "InDevelopment" ]
  [ "$(jq -r --arg id "$id" '.items[$id].fields["Custom.VerificationResult"]' "$MOCK_BOARD_STATE")" = "Pass" ]
}

@test "REQ-509: link_items reports success only when the relation is on the board" {
  conformance_requires_lane
  conformance_requires_reference
  local a b
  a="$(conformance_seed_story)"
  b="$(conformance_seed_story)"
  port_run link_items "$a" "$b" Related
  [ "$status" -eq 0 ]
  [ "$(jq --arg a "$a" --arg b "$b" \
      '[.relations[] | select((.from|tostring)==$a and (.to|tostring)==$b)] | length' \
      "$MOCK_BOARD_STATE")" -eq 1 ]
}

@test "REQ-509: claim_item reports success only when the claim is held, and declines a second claimant" {
  conformance_requires_lane
  conformance_requires_reference
  local id; id="$(conformance_seed_story)"
  port_run claim_item "$id" first-runner
  [ "$status" -eq 0 ]
  [ "$(jq -r --arg id "$id" '.items[$id].assignedTo' "$MOCK_BOARD_STATE")" = "first-runner" ]

  port_run claim_item "$id" second-runner
  [ "$status" -eq 1 ]
  [ "$(jq -r --arg id "$id" '.items[$id].assignedTo' "$MOCK_BOARD_STATE")" = "first-runner" ]
}

@test "REQ-509: two runners racing for one item produce exactly one claim" {
  # Sequential claiming (above) passes even on an adapter with no mutual
  # exclusion at all, because the second call sees the first one's write. This
  # is the test that distinguishes a real compare-and-set from a hopeful one:
  # both claims read the board at the same time. Repeated, because a race that
  # is lost one time in ten is still lost.
  conformance_requires_lane
  conformance_requires_reference
  local round winners=0 losers=0
  for round in 1 2 3 4 5 6 7 8; do
    rm -f "$MOCK_BOARD_STATE"
    local id; id="$(conformance_seed_story)"
    local rc_a="${BATS_TEST_TMPDIR}/a.rc" rc_b="${BATS_TEST_TMPDIR}/b.rc"

    # `|| rc=$?` and not a bare call: bats runs tests under `set -e`, so the
    # LOSING claim's non-zero exit would kill its own subshell before it could
    # record the exit code, and the test would fail on a missing file instead
    # of reporting the race.
    ( rc=0; env BOARD_PLATFORM=mock bash "$PORT" claim_item "$id" runner-A >/dev/null 2>&1 || rc=$?
      echo "$rc" >"$rc_a" ) &
    ( rc=0; env BOARD_PLATFORM=mock bash "$PORT" claim_item "$id" runner-B >/dev/null 2>&1 || rc=$?
      echo "$rc" >"$rc_b" ) &
    wait

    local a b won=0
    a="$(cat "$rc_a")"; b="$(cat "$rc_b")"
    [ "$a" -eq 0 ] && won=$((won + 1))
    [ "$b" -eq 0 ] && won=$((won + 1))
    [ "$won" -eq 1 ] || {
      echo "round $round: $won runners were told they had claimed item $id (A=$a B=$b)"
      echo "PERFORMED must mean the claim is held, and it cannot be held twice."
      return 1
    }
    winners=$((winners + won))
    [ "$a" -eq 1 ] || [ "$b" -eq 1 ] || {
      echo "round $round: the losing runner did not get DECLINED (A=$a B=$b)"
      return 1
    }
    losers=$((losers + 1))

    # The board must agree with whoever was told they won.
    local owner; owner="$(jq -r --arg id "$id" '.items[$id].assignedTo' "$MOCK_BOARD_STATE")"
    [ "$owner" = "runner-A" ] || [ "$owner" = "runner-B" ]
  done
  [ "$winners" -eq 8 ]
  [ "$losers" -eq 8 ]
}

@test "REQ-509: a write to one item does not erase a concurrent write to another" {
  # The adapter rewrites the WHOLE board on every write, so a read taken
  # outside the lock makes one operation's snapshot overwrite another's
  # committed change — silently, with both reporting PERFORMED. Different
  # items, so nothing here is contended: the only thing under test is whether
  # the read is inside the critical section.
  conformance_requires_lane
  conformance_requires_reference
  local round
  for round in 1 2 3 4 5; do
    rm -f "$MOCK_BOARD_STATE"
    local one two
    one="$(conformance_seed_story)"
    two="$(conformance_seed_story)"

    ( env BOARD_PLATFORM=mock bash "$PORT" add_comment "$one" "comment-on-one" >/dev/null 2>&1 ) &
    ( env BOARD_PLATFORM=mock bash "$PORT" add_comment "$two" "comment-on-two" >/dev/null 2>&1 ) &
    wait

    local c1 c2
    c1="$(jq -r --arg id "$one" '[.items[$id].comments[] | select(. == "comment-on-one")] | length' "$MOCK_BOARD_STATE")"
    c2="$(jq -r --arg id "$two" '[.items[$id].comments[] | select(. == "comment-on-two")] | length' "$MOCK_BOARD_STATE")"
    [ "$c1" -eq 1 ] && [ "$c2" -eq 1 ] || {
      echo "round $round: a concurrent write was lost (item $one: $c1, item $two: $c2)"
      echo "Both operations reported PERFORMED; one of them was not."
      return 1
    }
  done
}

@test "REQ-509: a lock whose holder died before recording itself is still recoverable" {
  # The metadata (pid, acquisition time) is written a moment AFTER mkdir wins
  # the lock, so a holder killed in that window leaves a lock with no metadata
  # at all. Treating "no metadata" as "being taken right now" would make that
  # lock immortal: every later operation spins its whole timeout and fails,
  # permanently, until someone deletes the directory by hand. The lock
  # directory's own mtime closes that window.
  conformance_requires_lane
  conformance_requires_reference
  local id; id="$(conformance_seed_story)"
  local lock="${MOCK_BOARD_STATE}.lock"

  # A metadata-free lock, backdated past the staleness limit.
  mkdir -p "$lock"
  [ -z "$(ls -A "$lock")" ]          # genuinely no pid, no acquired
  touch -t 200001010000 "$lock"      # far older than any staleness limit

  run env BOARD_PLATFORM=mock bash "$PORT" add_comment "$id" "after a metadata-free stale lock"
  [ "$status" -eq 0 ] || { echo "a metadata-free stale lock wedged the board: $output"; return 1; }
  grep -qi 'stale' <<<"$output" || { echo "the takeover happened without saying so: $output"; return 1; }
  [ "$(jq -r --arg id "$id" \
      '[.items[$id].comments[] | select(. == "after a metadata-free stale lock")] | length' \
      "$MOCK_BOARD_STATE")" -eq 1 ]

  # A FRESH metadata-free lock is not stale, and must still be respected —
  # otherwise the fix would trade an immortal lock for no lock at all.
  mkdir -p "$lock"
  run env BOARD_PLATFORM=mock MOCK_LOCK_STALE_SECONDS=3600 \
    bash -c 'source "$0"; _mock_break_stale_lock "$1"' "${BOARDS}/mock.sh" "$lock"
  [ "$status" -ne 0 ] || { echo "a lock taken moments ago was treated as stale"; return 1; }
  rmdir "$lock"
}

@test "REQ-509: the board lock stays exclusive when mkdir itself is not (uutils swallows EEXIST)" {
  # AB-774. Ubuntu 26.04 (GitHub's ubuntu runner) ships uutils coreutils, whose
  # mkdir does "does it exist?" and THEN mkdir(2): the caller that loses that
  # race gets EEXIST from the kernel and exits 0 anyway, so two processes both
  # "created" the lock. The two racing tests above only catch that when the
  # scheduler lines the processes up; this one is deterministic. It puts a mkdir
  # that reports success for a directory that already exists first on PATH and
  # asks whether a SECOND process can still take a lock the first one holds.
  # The arbiter must be something other than mkdir's exit status.
  conformance_requires_lane
  conformance_requires_reference
  local shim="${BATS_TEST_TMPDIR}/lying-mkdir" lock="${MOCK_BOARD_STATE}.lock"
  mkdir -p "$shim"
  printf '#!/bin/sh\nexec /bin/mkdir -p "$@"\n' >"${shim}/mkdir"
  chmod +x "${shim}/mkdir"

  # Precondition, so the test cannot pass vacuously: the shim really does call a
  # second mkdir of an existing directory a success.
  mkdir -p "${BATS_TEST_TMPDIR}/probe-dir"
  PATH="${shim}:${PATH}" mkdir "${BATS_TEST_TMPDIR}/probe-dir" ||
    { echo "test fixture broken: the lying mkdir did not report success for an existing directory"; return 1; }

  # Holder: takes the lock and exits still holding it (no unlock).
  run env PATH="${shim}:${PATH}" BOARD_PLATFORM=mock \
    bash -c 'source "$0"; _mock_try_lock || exit 7' "${BOARDS}/mock.sh"
  [ "$status" -eq 0 ] || { echo "the first process could not take a free lock: $output"; return 1; }
  [ -d "$lock" ]

  # Second process, same lying mkdir: it must be refused.
  run env PATH="${shim}:${PATH}" BOARD_PLATFORM=mock \
    bash -c 'source "$0"; _mock_try_lock && exit 0; exit 7' "${BOARDS}/mock.sh"
  [ "$status" -eq 7 ] || {
    echo "a second process took a lock that was already held (status $status): $output"
    echo "The board lock must not rely on mkdir's exit status for mutual exclusion (AB-774);"
    echo "use _mock_acquire_dir, whose exclusive file create is the arbiter."
    return 1
  }
}

# lying_mkdir_shim — print the directory of a `mkdir` that reports success for a
# directory that already exists, as uutils does when it loses its own
# check-then-create race. Asserts the lie, so a test built on it cannot pass
# vacuously.
lying_mkdir_shim() {
  local shim="${BATS_TEST_TMPDIR}/lying-mkdir"
  mkdir -p "$shim"
  # Calls that target a lock are appended to $SHIM_LOG (when set), so a test can
  # tell that a process has reached the lock rather than guess from elapsed time.
  printf '#!/bin/sh\ncase "$*" in *.lock) echo "$*" >>"${SHIM_LOG:-/dev/null}";; esac\nexec /bin/mkdir -p "$@"\n' >"${shim}/mkdir"
  chmod +x "${shim}/mkdir"
  mkdir -p "${BATS_TEST_TMPDIR}/probe-dir"
  PATH="${shim}:${PATH}" mkdir "${BATS_TEST_TMPDIR}/probe-dir" || return 1
  printf '%s\n' "$shim"
}

@test "REQ-509: a live holder keeps a claim_item waiting even when mkdir swallows EEXIST" {
  # AB-774. The behavioural twin of the test above, through the path claim_item
  # actually takes (_mock_lock's waiting loop, not just _mock_try_lock). A LIVE
  # process holds the board lock — its pid stays alive and its metadata is fresh,
  # so stale takeover must not fire — and a claim_item started under a mkdir that
  # lies about existing directories must NOT get in: it has to keep waiting, and
  # the item must stay unclaimed.
  conformance_requires_lane
  conformance_requires_reference
  local id shim lock="${MOCK_BOARD_STATE}.lock" ready="${BATS_TEST_TMPDIR}/holder.ready"
  id="$(conformance_seed_story)"
  shim="$(lying_mkdir_shim)" || { echo "test fixture broken: the lying mkdir did not report success"; return 1; }

  # Holder: takes the lock, signals, then BECOMES a sleep (exec keeps the pid the
  # lock recorded, and keeps it alive until killed). 3>&- so bats does not wait on it.
  env PATH="${shim}:${PATH}" BOARD_PLATFORM=mock READY="$ready" \
    bash -c 'source "$0"; _mock_lock || exit 7; : >"$READY"; exec sleep 60' "${BOARDS}/mock.sh" \
    >/dev/null 2>&1 3>&- &
  local holder=$!
  local i
  for i in $(seq 1 100); do [ -e "$ready" ] && break; sleep 0.1; done
  [ -e "$ready" ] || { kill "$holder" 2>/dev/null; echo "the holder never took the lock"; return 1; }

  # The claimer's process start-up (profile loading) can take over a second, so
  # elapsed time proves nothing. Count its attempts at the lock instead (the log
  # holds only the claimer's): after three it has been refused twice and is
  # demonstrably waiting. If it finishes first it was let in — stop watching.
  local log="${BATS_TEST_TMPDIR}/shim.log"
  : >"$log"
  # MOCK_LOCK_STALE_SECONDS=3600 keeps takeover out of the picture on a slow host.
  env PATH="${shim}:${PATH}" SHIM_LOG="$log" MOCK_LOCK_STALE_SECONDS=3600 BOARD_PLATFORM=mock \
    bash "$PORT" claim_item "$id" runner-B >/dev/null 2>&1 3>&- &
  local claimer=$!
  for i in $(seq 1 300); do
    kill -0 "$claimer" 2>/dev/null || break
    [ "$(wc -l <"$log")" -ge 3 ] && break
    sleep 0.1
  done

  local claimer_alive="" assigned attempts
  kill -0 "$claimer" 2>/dev/null && claimer_alive=1
  attempts="$(wc -l <"$log" | tr -d ' ')"
  assigned="$(jq -r --arg id "$id" '.items[$id].assignedTo // "unset"' "$MOCK_BOARD_STATE")"
  kill "$claimer" "$holder" 2>/dev/null || true
  wait "$claimer" "$holder" 2>/dev/null || true

  # Not vacuous: a claimer that was merely slow to start, or that never reached
  # the lock, would also be "alive and unset". It must have been refused at the lock.
  [ -n "$claimer_alive" ] || {
    echo "claim_item finished while another live process held the board lock (assignedTo: $assigned)"
    echo "The board lock must not rely on mkdir's exit status for mutual exclusion (AB-774)."
    return 1
  }
  [ "$assigned" = "unset" ] || { echo "the item was claimed (assignedTo=$assigned) under a held lock"; return 1; }
  [ "$attempts" -ge 3 ] || {
    echo "the claimer made only $attempts attempt(s) at the lock in 30s: it never demonstrably waited, so this proves nothing"
    return 1
  }
}

@test "REQ-509: a holder whose lock was taken over does not delete its successor's lock on unlock" {
  # AB-774, code-review #2. A holder that stalled past the staleness limit can be
  # taken over; when it finally unlocks, the directory at the lock path is its
  # SUCCESSOR's. Removing it would end the successor's mutual exclusion silently.
  # The takeover is simulated by the successor's pid replacing the holder's in
  # the lock's metadata (a live pid that is not the unlocking process's).
  conformance_requires_lane
  conformance_requires_reference
  local lock="${MOCK_BOARD_STATE}.lock"
  run env BOARD_PLATFORM=mock SUCCESSOR_PID="$$" \
    bash -c 'source "$0"; _mock_lock || exit 7
             printf "%s\n" "$SUCCESSOR_PID" >"$MOCK_BOARD_STATE.lock/pid"
             _mock_unlock' "${BOARDS}/mock.sh"
  [ "$status" -eq 0 ] || { echo "holder failed: $output"; return 1; }
  [ -d "$lock" ] || { echo "unlock deleted a lock whose pid names another process"; return 1; }
  [ -e "${lock}/claim" ] || { echo "unlock deleted the successor's claim"; return 1; }
  [ "$(cat "${lock}/pid")" = "$$" ] || { echo "unlock disturbed the successor's pid file"; return 1; }
}

@test "REQ-509: unlock releases a lock whose holder metadata was never written, and leaves a foreign claim alone" {
  # AB-774. _mock_lock_record can fail to write pid/acquired (it only warns). A
  # missing pid file must not make the holder strand its own lock — the claim
  # file, which names its owner, says the lock is still this process's — and
  # must not let it delete a lock whose claim names somebody else.
  conformance_requires_lane
  conformance_requires_reference
  local lock="${MOCK_BOARD_STATE}.lock"

  run env BOARD_PLATFORM=mock bash -c 'source "$0"; _mock_lock || exit 7
        rm -f "$MOCK_BOARD_STATE.lock/pid"; _mock_unlock' "${BOARDS}/mock.sh"
  [ "$status" -eq 0 ] || { echo "holder failed: $output"; return 1; }
  [ ! -e "$lock" ] || { echo "a holder with no pid metadata stranded its own lock"; return 1; }

  run env BOARD_PLATFORM=mock SUCCESSOR_PID="$$" bash -c 'source "$0"; _mock_lock || exit 7
        rm -f "$MOCK_BOARD_STATE.lock/pid"
        printf "%s\n" "$SUCCESSOR_PID" >"$MOCK_BOARD_STATE.lock/claim"; _mock_unlock' "${BOARDS}/mock.sh"
  [ "$status" -eq 0 ] || { echo "holder failed: $output"; return 1; }
  [ -e "${lock}/claim" ] || { echo "unlock deleted a lock whose claim names another process"; return 1; }
}

@test "REQ-509: a failed claim leaves no orphan lock directory, and never removes an owned one" {
  # AB-774, code-review #5. mkdir created the directory but the claim could not be
  # created (here: the directory is made unwritable with chmod 555, so the create
  # fails): the empty directory must not linger. And when the lock IS owned (its claim exists) a
  # failed acquire by another process must leave it alone — rmdir only removes an
  # empty directory.
  conformance_requires_lane
  conformance_requires_reference
  local lock="${MOCK_BOARD_STATE}.lock" shim
  shim="$(lying_mkdir_shim)" || { echo "test fixture broken: the lying mkdir did not report success"; return 1; }

  # An owned lock, refused by a second acquirer under the lying mkdir: it stays.
  run env PATH="${shim}:${PATH}" BOARD_PLATFORM=mock bash -c 'source "$0"; _mock_try_lock || exit 7' "${BOARDS}/mock.sh"
  [ "$status" -eq 0 ]
  run env PATH="${shim}:${PATH}" BOARD_PLATFORM=mock bash -c 'source "$0"; _mock_try_lock && exit 0; exit 7' "${BOARDS}/mock.sh"
  [ "$status" -eq 7 ]
  [ -e "${lock}/claim" ] || { echo "a refused acquirer removed an owned lock"; return 1; }
  rm -rf "$lock"

  # mkdir really creates the directory, but the claim cannot be created in it:
  # the directory is made unwritable straight after creation (a function named
  # mkdir shadows the binary). Root ignores directory modes, so this part cannot
  # be staged as root; CI runs as an unprivileged user.
  [ "$(id -u)" -ne 0 ] || skip "directory modes do not bind root; run as an unprivileged user"
  run env BOARD_PLATFORM=mock bash -c '
    source "$0"
    mkdir() { command mkdir "$@" && chmod 555 "$1"; }
    _mock_acquire_dir "$MOCK_BOARD_STATE.lock" && exit 0; exit 7' "${BOARDS}/mock.sh"
  [ "$status" -eq 7 ] || { echo "acquire should have failed (status $status): $output"; return 1; }
  [ ! -e "$lock" ] || { echo "a failed claim left an orphan lock directory"; return 1; }
}

# @falsifies section:Board port: contract document
@test "REQ-509: a caller cannot silently stop consulting the deviation register" {
  # board_deviation_registered is documentation, not a runtime gate (no
  # production caller consults it — see docs/board-port.md "Known
  # deviations"), but it is still the one enumeration whose failure mode is a
  # boolean, so it still has to fail closed: if an unparseable register
  # answered "nothing is registered" instead of "unknown, assume registered",
  # anything that DOES consult it (the conformance suite, future tooling)
  # would silently stop guarding.
  # The positive case uses a FIXTURE register, not the live one: every live
  # operation-specific row is a tracked defect that eventually gets fixed and
  # removed (github/query went with AB#526, azuredevops/create_item with
  # AB#528), so a test pinned to a live row breaks each time a bug is fixed —
  # the churn AB#537 exists to end. The fixture row is permanent by design.
  local fixture="${BATS_TEST_TMPDIR}/fixture-contract.md"
  cat >"$fixture" <<'FIXTURE'
<!-- contract:deviations:begin -->

| Adapter | Operation | Contract requires | Observed | Disposition |
|---|---|---|---|---|
| `mock` | frobnicate | a permanent fixture row | this row never ships in the real register | Test fixture only (AB#537); the operation does not exist. |

<!-- contract:deviations:end -->
FIXTURE
  run env BOARD_CONTRACT_DOC="$fixture" bash -c \
    'source scripts/boards/contract.sh; board_deviation_registered mock frobnicate'
  [ "$status" -eq 0 ] || { echo "a genuinely registered fixture row answered 'clear'"; return 1; }
  # Confirmed-clear cases against the LIVE register: both fixed rows stay gone.
  [ "$(board_deviation_registered github query; echo $?)" -ne 0 ]
  [ "$(board_deviation_registered azuredevops create_item; echo $?)" -ne 0 ]

  # With the anchors renamed, the register cannot be read — and the answer must
  # become "registered" (refuse), not "clear".
  local broken="${BATS_TEST_TMPDIR}/broken-contract.md"
  sed 's|contract:deviations:begin|contract:BROKEN:begin|; s|contract:deviations:end|contract:BROKEN:end|' \
    docs/board-port.md >"$broken"

  run env BOARD_CONTRACT_DOC="$broken" bash -c \
    'source scripts/boards/contract.sh; board_deviation_rows'
  [ "$status" -ne 0 ]
  [[ "$output" == *"floor"* ]]

  run env BOARD_CONTRACT_DOC="$broken" bash -c \
    'source scripts/boards/contract.sh; board_deviation_registered azuredevops query'
  [ "$status" -eq 0 ] || { echo "an unreadable register answered 'not registered'"; return 1; }
  [[ "$output" == *"REGISTERED"* ]]

  # And the static gate refuses to pass a tree whose register cannot be parsed.
  local sandbox="${BATS_TEST_TMPDIR}/devtree"
  mkdir -p "$sandbox"
  cp -R "${REPO_ROOT}/scripts" "${REPO_ROOT}/docs" "${REPO_ROOT}/home" \
        "${REPO_ROOT}/tests" "${REPO_ROOT}/templates" "$sandbox/" 2>/dev/null || true
  cp "${REPO_ROOT}/README.md" "${REPO_ROOT}/settings.json" "$sandbox/" 2>/dev/null || true
  mkdir -p "$sandbox/.claude"
  cp "${REPO_ROOT}/.claude/gate.json" "$sandbox/.claude/" 2>/dev/null || true
  cp "$broken" "$sandbox/docs/board-port.md"

  run bash "$sandbox/scripts/validate-config.sh"
  [ "$status" -ne 0 ]
  grep -q "known-deviations register parsed to 0 rows" <<<"$output" \
    || { echo "validate-config did not fail on an unparseable register"; echo "$output"; return 1; }
}

@test "REQ-509: add_comment and delete_item report success only when the board changed" {
  conformance_requires_lane
  conformance_requires_reference
  local id; id="$(conformance_seed_story)"
  port_run add_comment "$id" "conformance comment"
  [ "$status" -eq 0 ]
  [ "$(jq -r --arg id "$id" '[.items[$id].comments[] | select(. == "conformance comment")] | length' \
      "$MOCK_BOARD_STATE")" -eq 1 ]

  port_run delete_item "$id"
  [ "$status" -eq 0 ]
  [ "$(jq -r --arg id "$id" '.items[$id].retired' "$MOCK_BOARD_STATE")" = "true" ]

  port_run delete_item "$id" --destroy
  [ "$status" -eq 0 ]
  [ "$(jq -r --arg id "$id" '.items[$id] // "gone"' "$MOCK_BOARD_STATE")" = "gone" ]
}

# conformance_seed_tagged <tags> — a ready Story carrying exactly <tags> (comma
# list); echoes its id.
conformance_seed_tagged() {
  env BOARD_PLATFORM=mock bash "$PORT" create_item "Agent Enabled User Story" \
    "conformance tagged" --field State=New --field "Tags=$1"
}

@test "REQ-509: remove_tag reports success only when that one tag is gone and every other tag remains (AB#989)" {
  conformance_requires_lane
  conformance_requires_reference
  # Neighbours that contain the tag, or that it contains, are other tags.
  local id; id="$(conformance_seed_tagged "agent-ready,keep-me,Drop-Me,drop-me-v2,drop,xdrop-me")"
  local other; other="$(conformance_seed_tagged "drop-me,untouched")"

  # Matched ignoring ASCII case, as the platforms compare tag names.
  port_run remove_tag "$id" drop-me
  [ "$status" -eq 0 ] || { echo "remove_tag exited $status: $output"; return 1; }
  [ "$(jq -c --arg id "$id" '.items[$id].tags' "$MOCK_BOARD_STATE")" = '["agent-ready","keep-me","drop-me-v2","drop","xdrop-me"]' ] \
    || { echo "remove_tag removed more or less than the one tag: $(jq -c --arg id "$id" '.items[$id].tags' "$MOCK_BOARD_STATE")"; return 1; }
  # Another item carrying the same tag is not touched.
  [ "$(jq -c --arg id "$other" '.items[$id].tags' "$MOCK_BOARD_STATE")" = '["drop-me","untouched"]' ]
}

@test "REQ-509: remove_tag of a tag the item does not carry is DECLINED and changes nothing (AB#989)" {
  conformance_requires_lane
  conformance_requires_reference
  local id; id="$(conformance_seed_tagged "agent-ready,keep-me")"
  local before; before="$(cat "$MOCK_BOARD_STATE")"

  port_run remove_tag "$id" not-there
  [ "$status" -eq 1 ] || { echo "removing an absent tag exited $status, not 1 (DECLINED): $output"; return 1; }
  # A substring or superstring of a tag on the item is not that tag.
  port_run remove_tag "$id" agent
  [ "$status" -eq 1 ] || { echo "removing a substring of a tag exited $status, not 1 (DECLINED): $output"; return 1; }
  port_run remove_tag "$id" keep-me-too
  [ "$status" -eq 1 ] || { echo "removing a superstring of a tag exited $status, not 1 (DECLINED): $output"; return 1; }
  [ "$(cat "$MOCK_BOARD_STATE")" = "$before" ] || { echo "a DECLINED remove_tag changed the board"; return 1; }

  # A missing item is DECLINED too; a value that is not one tag name is FAILED.
  port_run remove_tag 999999 agent-ready
  [ "$status" -eq 1 ]
  port_run remove_tag "$id" "agent-ready,keep-me"
  [ "$status" -eq 3 ]
  [ "$(cat "$MOCK_BOARD_STATE")" = "$before" ]
}

@test "REQ-509: unlink_items removes exactly the named link and no other (AB#989)" {
  conformance_requires_lane
  conformance_requires_reference
  local a b c
  a="$(conformance_seed_story)"; b="$(conformance_seed_story)"; c="$(conformance_seed_story)"
  port_run link_items "$a" "$b" Parent;  [ "$status" -eq 0 ]
  port_run link_items "$a" "$b" Related; [ "$status" -eq 0 ]
  port_run link_items "$a" "$c" Related; [ "$status" -eq 0 ]

  # Related is symmetric: naming it from the other end names the same link.
  port_run unlink_items "$b" "$a" Related
  [ "$status" -eq 0 ] || { echo "unlink_items exited $status: $output"; return 1; }
  [ "$(jq -c '[.relations[] | [.from, .to, .type]] | sort' "$MOCK_BOARD_STATE")" = \
    "$(jq -nc --argjson a "$a" --argjson b "$b" --argjson c "$c" '[[$a,$b,"Parent"],[$a,$c,"Related"]] | sort')" ] \
    || { echo "unlink removed more or less than the named link: $(jq -c .relations "$MOCK_BOARD_STATE")"; return 1; }

  port_run unlink_items "$a" "$b" parent
  [ "$status" -eq 0 ]
  [ "$(jq -c '[.relations[] | [.from, .to, .type]]' "$MOCK_BOARD_STATE")" = \
    "$(jq -nc --argjson a "$a" --argjson c "$c" '[[$a,$c,"Related"]]')" ]
}

@test "REQ-509: unlink_items of a link that does not exist is DECLINED and changes nothing (AB#989)" {
  conformance_requires_lane
  conformance_requires_reference
  local a b
  a="$(conformance_seed_story)"; b="$(conformance_seed_story)"
  port_run link_items "$a" "$b" Related; [ "$status" -eq 0 ]
  local before; before="$(cat "$MOCK_BOARD_STATE")"

  # Same pair, other type; and the Parent direction reversed.
  port_run unlink_items "$a" "$b" Parent
  [ "$status" -eq 1 ] || { echo "unlinking a missing link exited $status, not 1 (DECLINED): $output"; return 1; }
  port_run unlink_items 999999 "$a" Related
  [ "$status" -eq 1 ]
  # A link type the contract does not unlink is FAILED, not DECLINED.
  port_run unlink_items "$a" "$b" Satisfies
  [ "$status" -eq 3 ]
  [ "$(cat "$MOCK_BOARD_STATE")" = "$before" ] || { echo "a non-PERFORMED unlink_items changed the board"; return 1; }
}

# conformance_link <from> <to> <type> — link_items must report PERFORMED.
conformance_link() {
  port_run link_items "$1" "$2" "$3"
  [ "$status" -eq 0 ] || { echo "link_items $1 $2 $3 exited $status: $output"; return 1; }
}

# conformance_leaves_board <exit> <op> [args...] — the port exits <exit> and the
# board file is byte for byte what it was.
conformance_leaves_board() {
  local want="$1" before; shift
  before="$(cat "$MOCK_BOARD_STATE")"
  port_run "$@"
  [ "$status" -eq "$want" ] || { echo "$* exited $status, not $want: $output"; return 1; }
  [ "$(cat "$MOCK_BOARD_STATE")" = "$before" ] || { echo "$* changed the board: $(jq -c .relations "$MOCK_BOARD_STATE")"; return 1; }
}

# conformance_order_of <id> — get_relations' answer for <id>, order ignored.
conformance_order_of() {
  port_run get_relations "$1"
  [ "$status" -eq 0 ] || { echo "get_relations $1 exited $status: $output"; return 1; }
  jq -c 'map([.type, .id]) | sort' <<<"$output"
}

@test "REQ-509: an order link is read back with its direction from both ends, and its two spellings are one link (AB#1135)" {
  conformance_requires_lane
  conformance_requires_reference
  local a b c
  a="$(conformance_seed_story)"; b="$(conformance_seed_story)"; c="$(conformance_seed_story)"
  conformance_link "$a" "$b" Predecessor
  conformance_link "$c" "$b" sUcCeSsOr       # b before c, and the type in another case
  [ "$(conformance_order_of "$a")" = "[[\"Predecessor\",$b]]" ]
  [ "$(conformance_order_of "$b")" = "[[\"Predecessor\",$c],[\"Successor\",$a]]" ]
  [ "$(conformance_order_of "$c")" = "[[\"Successor\",$b]]" ]

  # A repeat, in either spelling and with a zero-padded id, writes nothing.
  conformance_leaves_board 0 link_items "$a" "$b" Predecessor
  conformance_leaves_board 0 link_items "$b" "$a" Successor
  conformance_leaves_board 0 link_items "$b" "$c" predecessor
  conformance_leaves_board 0 link_items "0$a" "00$b" PREDECESSOR
}

@test "REQ-509: unlink_items takes one order link from either end and leaves every other link (AB#1135)" {
  conformance_requires_lane
  conformance_requires_reference
  local a b c
  a="$(conformance_seed_story)"; b="$(conformance_seed_story)"; c="$(conformance_seed_story)"
  conformance_link "$a" "$b" Predecessor
  conformance_link "$a" "$b" Parent
  conformance_link "$a" "$b" Related
  conformance_link "$b" "$c" Predecessor

  # Not there: the order the other way round, and a pair with no order.
  conformance_leaves_board 1 unlink_items "$b" "$a" Predecessor
  conformance_leaves_board 1 unlink_items "$a" "$b" Successor
  conformance_leaves_board 1 unlink_items "$a" "$c" Predecessor
  conformance_leaves_board 1 unlink_items "$a" 999999 Successor

  # Recorded as Predecessor(a,b), removed as Successor(b,a); then b before c.
  port_run unlink_items "$b" "$a" successor
  [ "$status" -eq 0 ] || { echo "unlink_items exited $status: $output"; return 1; }
  [ "$(jq -c '[.relations[] | [.from, .to, .type]] | sort' "$MOCK_BOARD_STATE")" = \
    "$(jq -nc --argjson a "$a" --argjson b "$b" --argjson c "$c" '[[$a,$b,"Parent"],[$a,$b,"Related"],[$b,$c,"Predecessor"]] | sort')" ] \
    || { echo "removed more or less than the named link: $(jq -c .relations "$MOCK_BOARD_STATE")"; return 1; }
  conformance_leaves_board 1 unlink_items "$b" "$a" Successor
  port_run unlink_items "$b" "$c" Predecessor
  [ "$status" -eq 0 ] || { echo "unlink_items exited $status: $output"; return 1; }

  # With a before b gone, b before a is no circle.
  conformance_link "$b" "$a" Predecessor
}

@test "REQ-509: an order link to itself or one that closes a circle is FAILED and writes nothing, on a board that holds a circle too (AB#1135)" {
  conformance_requires_lane
  conformance_requires_reference
  local a b c d e
  a="$(conformance_seed_story)"; b="$(conformance_seed_story)"; c="$(conformance_seed_story)"
  d="$(conformance_seed_story)"; e="$(conformance_seed_story)"
  conformance_link "$a" "$b" Predecessor
  conformance_leaves_board 3 link_items "$a" "$a" Predecessor
  conformance_leaves_board 3 link_items "$a" "0$a" Successor
  [[ "$output" == *"before or after itself"* ]] || { echo "$output"; return 1; }
  conformance_leaves_board 3 link_items "$b" "$a" Predecessor
  [[ "$output" == *"would close a circle"* ]] || { echo "$output"; return 1; }
  # Four items long, with the links recorded in both spellings.
  conformance_link "$c" "$b" Successor
  conformance_link "$c" "$d" Predecessor
  conformance_leaves_board 3 link_items "$d" "$a" Predecessor
  conformance_leaves_board 3 link_items "$a" "$d" Successor

  # A circle someone wrote into the board does not make the search run on: a
  # link that joins it is judged, whichever way the answer goes.
  jq --argjson a "$a" --argjson d "$d" '.relations += [{from: $d, to: $a, type: "Predecessor"}]' \
    "$MOCK_BOARD_STATE" >"$MOCK_BOARD_STATE.new"
  mv "$MOCK_BOARD_STATE.new" "$MOCK_BOARD_STATE"
  local rc=0
  conformance_with_timeout 30 env BOARD_PLATFORM=mock bash "$PORT" link_items "$a" "$e" Predecessor >/dev/null 2>&1 || rc=$?
  [ "$rc" -eq 0 ] || { echo "linking next to a circle exited $rc (137: it ran on)"; return 1; }
  conformance_leaves_board 3 link_items "$e" "$c" Predecessor
}

@test "REQ-509: a malformed order link is FAILED, and no-write mode writes nothing and says so (AB#1135)" {
  conformance_requires_lane
  conformance_requires_reference
  local a b op bad
  a="$(conformance_seed_story)"; b="$(conformance_seed_story)"
  conformance_link "$a" "$b" Related
  for op in link_items unlink_items; do
    # The whole value must name the type, and it is never printed raw.
    for bad in $'Predecessor\xff\e[2J' $'Successor\n' ' Predecessor' Predecessors; do
      conformance_leaves_board 3 "$op" "$a" "$b" "$bad"
      [[ "$output" == *"unknown link type \""* ]] || { echo "$op: $output"; return 1; }
      [ "$(LC_ALL=C tr -cd '\033\377' <<<"$output" | wc -c)" -eq 0 ] || { echo "$op printed raw bytes"; return 1; }
    done
    for bad in x "../$b" $'1\e[2J' ''; do
      conformance_leaves_board 3 "$op" "$a" "$bad" Predecessor
      [ "$(LC_ALL=C tr -cd '\033' <<<"$output" | wc -c)" -eq 0 ] || { echo "$op printed raw bytes"; return 1; }
    done
    BOARD_DRY_RUN=1 conformance_leaves_board 0 "$op" "$a" "$b" Predecessor
    [[ "$output" == *"[DRY-RUN] Would "*"(Predecessor)"* ]] || { echo "$op: $output"; return 1; }
  done
  BOARD_DRY_RUN=1 conformance_leaves_board 3 link_items "$a" "$a" Successor
}

@test "REQ-509: get_comments reads back what add_comment wrote, and sanitizes untrusted text (AB#628)" {
  conformance_requires_lane
  conformance_requires_reference
  local id; id="$(conformance_seed_story)"
  port_run add_comment "$id" "finding: reviewer requested changes"
  [ "$status" -eq 0 ]
  # A comment carrying a terminal control sequence — board content is untrusted.
  port_run add_comment "$id" "$(printf 'hostile\033[31mCSI')"
  [ "$status" -eq 0 ]

  port_run get_comments "$id"
  echo "status=$status output=$output"
  [ "$status" -eq 0 ]
  # Round-trip: the plain comment is readable back.
  [ "$(printf '%s' "$output" | jq -r '[.[] | select(.text | test("reviewer requested changes"))] | length')" -eq 1 ]
  # The contract shape: an array of {text, author, date}.
  printf '%s' "$output" | jq -e 'type == "array" and (all(.[]; has("text") and has("author") and has("date")))' >/dev/null
  # The untrusted control sequence is flattened on read, never returned raw.
  ! printf '%s' "$output" | jq -r '.[].text' | grep -q "$(printf '\033')"

  # A missing item is DECLINED (skip), never a lying empty success.
  port_run get_comments 999999
  [ "$status" -eq 1 ]

  # An item with no comments is an empty array (a PERFORMED read), not a failure.
  local empty; empty="$(conformance_seed_story)"
  port_run get_comments "$empty"
  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | jq -c .)" = "[]" ]

  # A READ never gates on write authority: get_comments returns the real answer even
  # under BOARD_DRY_RUN=1 (dropping to [] there would silently hide real data — AB#628
  # review). Same as get_item/get_relations/list_items.
  run env BOARD_PLATFORM="$ADAPTER" BOARD_DRY_RUN=1 bash "$PORT" get_comments "$id"
  echo "dry-run read: status=$status output=$output"
  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | jq -r '[.[] | select(.text | test("reviewer requested changes"))] | length')" -eq 1 ]
}

@test "REQ-509: the read operations answer with the board's own record" {
  conformance_requires_lane
  conformance_requires_reference
  local id; id="$(conformance_seed_story)"

  port_run get_item "$id"
  [ "$status" -eq 0 ]
  [ "$(jq -r '.title' <<<"$output")" = "conformance seed" ]

  port_run list_items "Agent Enabled User Story"
  [ "$status" -eq 0 ]
  [ "$(jq --arg id "$id" '[.[] | select((.id|tostring)==$id)] | length' <<<"$output")" -eq 1 ]

  port_run query_ready
  [ "$status" -eq 0 ]
  grep -qx "$id" <<<"$output"

  port_run get_relations "$id"
  [ "$status" -eq 0 ]
  jq -e 'type == "array"' <<<"$output" >/dev/null
}

@test "REQ-509: an empty result is a performed read, not a failure" {
  conformance_requires_lane
  conformance_requires_reference
  port_run query_ready
  [ "$status" -eq 0 ]
  [ -z "$output" ]

  port_run list_items "Agent Enabled User Story"
  [ "$status" -eq 0 ]
  [ "$(jq 'length' <<<"$output")" -eq 0 ]
}

# AB#530 (following AB#525): the suite above verifies read operations only
# against the reference (mock) adapter via conformance_requires_reference — it
# never once calls a REAL adapter's query_stale_claims or query_ready. That gap
# is exactly why a live HTTP 400 on query_stale_claims went undetected: nothing
# here exercised the real HTTP path for that operation at all. These two cases
# close it, using the SAME live-lane guard (conformance_requires_lane) as every
# other adapter-under-test assertion in this file — off by default, on only
# under PORT_CONFORMANCE_LIVE=1 with a real, non-mock BOARD_CONFORMANCE_ADAPTER.
# They are deliberately READ-ONLY (no create/claim/update/delete) and assert
# only a bare, non-erroring response — never specific board content, which
# would make the case depend on what happens to be on the live board today.

@test "live lane: query_stale_claims returns a bare, non-erroring response from the real adapter" {
  conformance_requires_lane
  port_run query_stale_claims
  [ "$status" -eq 0 ]
  # Read-only assertion: a stale-claims list is one id per line, or empty
  # (REQ-509's "empty is a valid answer"). Never assert which ids are stale —
  # that depends on the live board's current state, not on this suite.
  if [ -n "$output" ]; then
    run grep -qiE 'error|exception|traceback' <<<"$output"
    [ "$status" -ne 0 ]
  fi
}

@test "live lane: query_ready returns a bare, non-erroring response from the real adapter" {
  conformance_requires_lane
  port_run query_ready
  [ "$status" -eq 0 ]
  if [ -n "$output" ]; then
    run grep -qiE 'error|exception|traceback' <<<"$output"
    [ "$status" -ne 0 ]
  fi
}


@test "REQ-509: a stub that returns success without performing the operation is caught" {
  # The meta-test. Everything above asserts that the real adapters behave; this
  # asserts the assertion itself has teeth, by running the same rule against an
  # adapter that lies.
  local dst; dst="$(conformance_fixture_boards)"
  cat >"$dst/liar.sh" <<'EOF'
#!/usr/bin/env bash
# @port-adapter: liar
# @port-contract: 1.0.0
# @auth-capability: user-session
# @auth-least-authority: none
# @auth-fallback-var: none
# @failure-vocabulary: strict
set -euo pipefail
_adapter_query() {
  echo "  WARN: this adapter does not support raw queries" >&2
  echo '{"workItems": []}'
  return 0
}
EOF
  local cfg="${BATS_TEST_TMPDIR}/liar.env"
  printf 'BOARD_PLATFORM=liar\n' >"$cfg"

  run env BOARD_CONFIG="$cfg" BOARD_PLATFORM=liar bash "$dst/port.sh" query "SELECT 1"

  # The fixture does exactly what the contract forbids: announces non-support
  # and exits 0.
  [ "$status" -eq 0 ]
  grep -qiE 'not support' <<<"$output"

  # The rule that judged every real adapter above must REJECT it. If this
  # passes, the rule is decorative and so is every test that uses it.
  ! conformance_announce_rule "$status" "$output"

  # ...and it must accept the reference adapter's honest UNSUPPORTED.
  local mcfg="${BATS_TEST_TMPDIR}/meta-mock.env"
  conformance_write_config mock "$mcfg"
  run env BOARD_CONFIG="$mcfg" BOARD_PLATFORM=mock bash "$PORT" query "SELECT 1"
  [ "$status" -eq 2 ]
  conformance_announce_rule "$status" "$output"
}

# @falsifies section:Board port: adapter declarations
@test "REQ-509: a NEW adapter may not declare the transitional legacy-exit2 vocabulary" {
  # The companion meta-test. `legacy-exit2` collapses FAILED onto the exit code
  # reserved for UNSUPPORTED; the two adapters that predate contract 1.0.0 keep
  # it, and it is closed to everything added since. A transitional allowance
  # nobody enforces is just the new convention, so the gate is negative-
  # controlled here in both directions.
  local dst="${BATS_TEST_TMPDIR}/legacy"
  mkdir -p "$dst"
  cat >"$dst/newplat.sh" <<'EOF'
#!/usr/bin/env bash
# @port-adapter: newplat
# @port-contract: 1.0.0
# @auth-capability: user-session
# @auth-least-authority: read and write work items in the configured project
# @auth-fallback-var: none
# @failure-vocabulary: legacy-exit2
EOF

  [ "$(board_adapter_declaration "$dst/newplat.sh" failure-vocabulary)" = "legacy-exit2" ]

  # validate-config is the gate that holds the allowlist. Run it against a tree
  # where the new adapter exists, and require it to name the offender.
  local sandbox="${BATS_TEST_TMPDIR}/tree"
  mkdir -p "$sandbox"
  cp -R "${REPO_ROOT}/scripts" "${REPO_ROOT}/docs" "${REPO_ROOT}/home" \
        "${REPO_ROOT}/tests" "${REPO_ROOT}/templates" "$sandbox/" 2>/dev/null || true
  cp "${REPO_ROOT}/README.md" "${REPO_ROOT}/settings.json" "$sandbox/" 2>/dev/null || true
  mkdir -p "$sandbox/.claude"
  cp "${REPO_ROOT}/.claude/gate.json" "$sandbox/.claude/" 2>/dev/null || true

  # Baseline: the untouched copy's adapter-declaration section is clean.
  run bash "$sandbox/scripts/validate-config.sh"
  local baseline_status="$status"
  ! grep -q "declares the transitional" <<<"$output"

  cp "$dst/newplat.sh" "$sandbox/scripts/boards/newplat.sh"
  run bash "$sandbox/scripts/validate-config.sh"
  [ "$status" -ne 0 ]
  grep -q "newplat.sh declares the transitional" <<<"$output" \
    || { echo "validate-config did not reject a new legacy-exit2 adapter"; echo "$output"; return 1; }
  # And the two that predate the contract are still allowed, in the same run.
  ! grep -qE "(azuredevops|github)\.sh declares the transitional" <<<"$output"
  echo "baseline validate-config status was $baseline_status"
}

# --- authority (REQ-524) — offline, so every adapter, every lane -------------

@test "REQ-524: every adapter declares exactly one auth capability, within the enum" {
  local adapter cap n=0
  while IFS= read -r adapter; do
    n=$((n + 1))
    cap="$(board_adapter_declaration "$adapter" auth-capability)" \
      || { echo "$adapter declares no @auth-capability"; return 1; }
    [ "$(grep -c . <<<"$cap")" -eq 1 ]
    case " $BOARD_AUTH_CAPABILITIES " in
      *" $cap "*) ;;
      *) echo "$adapter declares auth capability '$cap', which is not one of: $BOARD_AUTH_CAPABILITIES"; return 1 ;;
    esac
  done < <(board_adapter_files)
  [ "$n" -ge "$CONFORMANCE_ADAPTER_FLOOR" ]
}

@test "REQ-524: an adapter that declares no auth capability is rejected" {
  local dst; dst="${BATS_TEST_TMPDIR}/undeclared"
  mkdir -p "$dst"
  cat >"$dst/silent.sh" <<'EOF'
#!/usr/bin/env bash
# @port-adapter: silent
# @port-contract: 1.0.0
# @failure-vocabulary: strict
EOF
  run board_adapter_declaration "$dst/silent.sh" auth-capability
  [ "$status" -ne 0 ]
  [[ "$output" == *"declares no '@auth-capability'"* ]]
}

@test "REQ-524: every adapter states the least authority its operations require" {
  local adapter least n=0
  while IFS= read -r adapter; do
    n=$((n + 1))
    least="$(board_adapter_declaration "$adapter" auth-least-authority)" \
      || { echo "$adapter declares no @auth-least-authority"; return 1; }
    # "none" is only honest for an adapter that touches no platform.
    [ "${#least}" -ge 10 ] || { echo "$adapter's least-authority statement is not a statement: '$least'"; return 1; }
  done < <(board_adapter_files)
  [ "$n" -ge "$CONFORMANCE_ADAPTER_FLOOR" ]
}

@test "REQ-524: every adapter declares the contract version it answers to, and it is current" {
  local adapter declared major
  major="$(board_contract_major)"
  local n=0
  while IFS= read -r adapter; do
    n=$((n + 1))
    declared="$(board_adapter_declaration "$adapter" port-contract)" \
      || { echo "$adapter declares no @port-contract"; return 1; }
    [ "${declared%%.*}" = "$major" ] \
      || { echo "$adapter declares contract ${declared}, but the contract is at major ${major}"; return 1; }
  done < <(board_adapter_files)
  [ "$n" -ge "$CONFORMANCE_ADAPTER_FLOOR" ]
}

@test "REQ-524: an adapter with a credential fallback must carry a stated rotation obligation" {
  local adapter fallback n=0 with_fallback=0
  while IFS= read -r adapter; do
    n=$((n + 1))
    fallback="$(board_adapter_declaration "$adapter" auth-fallback-var)"
    [ "$fallback" != "none" ] && with_fallback=$((with_fallback + 1))
    conformance_rotation_rule "$adapter" docs/board-port.md \
      || { echo "$(basename "$adapter" .sh) can fall back to \$$fallback, but docs/board-port.md states no rotation obligation for it"; return 1; }
  done < <(board_adapter_files)
  [ "$n" -ge "$CONFORMANCE_ADAPTER_FLOOR" ]
  # azuredevops holds a real fallback PAT, so the loop above is a live positive
  # instance, not a rule waiting for one. The capability-keyed version of this
  # rule exempted exactly this adapter.
  [ "$with_fallback" -ge 1 ]

  # Both directions, on fixtures, so the rule is shown to reject as well as accept.
  local dst="${BATS_TEST_TMPDIR}/tf"; mkdir -p "$dst"
  cat >"$dst/tf.sh" <<'EOF'
#!/usr/bin/env bash
# @port-adapter: tf
# @port-contract: 1.0.0
# @auth-capability: token-fallback
# @auth-least-authority: read and write issues in the configured project
# @auth-fallback-var: TF_API_TOKEN
# @failure-vocabulary: strict
EOF
  # Fixture contracts: same anchored authority table, one stating the
  # obligation for `tf` and one silent about it.
  cat >"$dst/silent-doc.md" <<'EOF'
<!-- contract:authority:begin -->

| Adapter | Capability | Ambient identity | Fallback | Rotation obligation | Least authority |
|---|---|---|---|---|---|
| `tf` | `token-fallback` | none | `TF_API_TOKEN` | | read and write issues |
| `fed` | `federated` | a platform session | `FED_LEGACY_PAT` | | read and write work items |

<!-- contract:authority:end -->
EOF
  cat >"$dst/stated-doc.md" <<'EOF'
<!-- contract:authority:begin -->

| Adapter | Capability | Ambient identity | Fallback | Rotation obligation | Least authority |
|---|---|---|---|---|---|
| `tf` | `token-fallback` | none | `TF_API_TOKEN` | **Yes.** Scope it narrowly, expire it short, and rotation is on that schedule. | read and write issues |

<!-- contract:authority:end -->
EOF

  ! conformance_rotation_rule "$dst/tf.sh" "$dst/silent-doc.md"
  conformance_rotation_rule "$dst/tf.sh" "$dst/stated-doc.md"

  # A `federated` adapter that nonetheless reads a credential is STILL obliged —
  # this is the case the capability-keyed rule let through.
  cat >"$dst/fed.sh" <<'EOF'
#!/usr/bin/env bash
# @port-adapter: fed
# @port-contract: 1.0.0
# @auth-capability: federated
# @auth-least-authority: read and write work items in the configured project
# @auth-fallback-var: FED_LEGACY_PAT
# @failure-vocabulary: strict
EOF
  ! conformance_rotation_rule "$dst/fed.sh" "$dst/silent-doc.md"

  # And an adapter with nothing stored carries no obligation.
  [ "$(board_adapter_declaration "${BOARDS}/mock.sh" auth-fallback-var)" = "none" ]
  conformance_rotation_rule "${BOARDS}/mock.sh" "$dst/silent-doc.md"
}

@test "REQ-524: no adapter reads a credential it has not declared as its fallback" {
  local adapter declared hits n=0
  while IFS= read -r adapter; do
    n=$((n + 1))
    declared="$(board_adapter_declaration "$adapter" auth-fallback-var)" \
      || { echo "$adapter declares no @auth-fallback-var"; return 1; }
    # Every credential-shaped environment variable the source consults.
    hits="$(grep -oE '\$\{?[A-Z][A-Z0-9_]*(PAT|TOKEN|SECRET|PASSWORD|KEY)[A-Z0-9_]*' "$adapter" \
      | sed 's/^\${\{0,1\}//' | LC_ALL=C sort -u || true)"
    local v
    for v in $hits; do
      [ "$v" = "$declared" ] || {
        echo "$adapter reads credential-shaped variable \$$v, but declares its fallback as '$declared'"
        echo "Configuration carries coordinates, never credentials (REQ-524 clause 1)."
        return 1
      }
    done
  done < <(board_adapter_files)
  [ "$n" -ge "$CONFORMANCE_ADAPTER_FLOOR" ]
}

@test "REQ-524: no committed configuration names a credential" {
  local f
  for f in board.env templates/board.env*.example; do
    [ -e "$f" ] || continue
    run grep -nE '^[[:space:]]*[A-Z_]*(PAT|TOKEN|SECRET|PASSWORD|API_KEY)[A-Z_]*=' "$f"
    [ "$status" -ne 0 ] || {
      echo "$f names a credential variable: $output"
      return 1
    }
  done
}

@test "REQ-524: with no identity the run announces no-write mode, exits clean, and makes no platform call" {
  # No BOARD_DRY_RUN here: the no-write mode must be reached by the ABSENCE of
  # identity, not by a flag that says "pretend". Each adapter's identity is
  # removed in its own terms — no platform CLI on PATH for the two that speak
  # to a service, no write access to the state path for the reference adapter.
  local adapter platform stripped tripwire host_bash
  # Keep the bash this suite runs under. /bin/bash on macOS is 3.2, and letting
  # the stripped PATH pick it up would test a different interpreter than the
  # rest of the suite (and than CI) rather than the adapters' authority logic.
  host_bash="$(command -v bash)"
  stripped="${BATS_TEST_TMPDIR}/nopath"
  mkdir -p "$stripped"
  ln -sf "$host_bash" "$stripped/bash"
  ln -sf "$(command -v jq)" "$stripped/jq"
  ln -sf "$(command -v git)" "$stripped/git"
  ln -sf "$(command -v date)" "$stripped/date" 2>/dev/null || true
  ln -sf "$(command -v hostname)" "$stripped/hostname" 2>/dev/null || true
  ln -sf "$(command -v id)" "$stripped/id" 2>/dev/null || true

  # Tripwires for every egress an adapter could plausibly reach for. Relying on
  # these tools being ABSENT would be wrong twice over: `gh` ships in
  # /usr/bin on GitHub's ubuntu runners, so the stripped PATH would not hide it
  # there, and an adapter that shelled out to python3 or nc would sail past a
  # curl-only check. Each stub records its argv and fails.
  tripwire="${BATS_TEST_TMPDIR}/platform-calls.log"
  local tool
  for tool in curl gh az python3 nc wget; do
    cat >"$stripped/$tool" <<EOF
#!/bin/sh
echo "$tool \$*" >>"$tripwire"
exit 1
EOF
    chmod +x "$stripped/$tool"
  done

  # Two of those invocations are legitimate and expected: resolving authority
  # is how an adapter DISCOVERS it has none. Asking the platform "who am I"
  # is not a board call; everything else on this PATH is.
  conformance_board_calls() {
    [ -f "$tripwire" ] || return 0
    grep -vE '^az account get-access-token|^gh auth status' "$tripwire" || true
  }

  local checked=0
  while IFS= read -r adapter; do
    platform="$(basename "$adapter" .sh)"
    local cfg="${BATS_TEST_TMPDIR}/${platform}.env"
    conformance_write_config "$platform" "$cfg"

    # The reference adapter's identity is write access to its state path.
    local jail="${BATS_TEST_TMPDIR}/jail-${platform}"
    mkdir -p "$jail"
    local state="$jail/board.json"
    local -a extra=()
    if [ "$platform" = "mock" ]; then
      if [ "$(id -u)" = "0" ]; then
        # Root can write an unwritable directory, so the only honest way to
        # reach no-write mode here is the explicit flag. Stated, not hidden.
        extra=(BOARD_DRY_RUN=1)
      else
        chmod 500 "$jail"
      fi
    fi

    run env -u AZURE_DEVOPS_EXT_PAT -u GH_TOKEN -u GITHUB_TOKEN \
      PATH="$stripped:/usr/bin:/bin" \
      BOARD_CONFIG="$cfg" BOARD_PLATFORM="$platform" \
      MOCK_BOARD_STATE="$state" ${extra[@]+"${extra[@]}"} \
      "$host_bash" "$PORT" create_item "Agent Enabled User Story" "no-identity probe"
    chmod 700 "$jail"
    checked=$((checked + 1))

    [ "$status" -eq 0 ] || { echo "$platform exited $status with no identity: $output"; return 1; }
    grep -qiE 'dry-run|no-write' <<<"$output" \
      || { echo "$platform performed no write but never said so: $output"; return 1; }
    grep -qiE 'would ' <<<"$output" \
      || { echo "$platform did not report the intended write as an intention: $output"; return 1; }
    [ ! -f "$state" ] || { echo "$platform mutated the board in no-write mode"; return 1; }
    local calls; calls="$(conformance_board_calls)"
    [ -z "$calls" ] || { echo "$platform made a board call with no identity: $calls"; return 1; }
  done < <(board_adapter_files)
  [ "$checked" -ge "$CONFORMANCE_ADAPTER_FLOOR" ]
}

@test "REQ-524: the reference adapter names the absence of identity as the reason" {
  # The mock's ambient identity is the invoking user's write access to the state
  # path, so removing that access is a genuine "no identity", not a flag.
  [ "$(id -u)" != "0" ] || skip "running as root: an unwritable path is not unwritable, so this cannot be asserted"
  local jail="${BATS_TEST_TMPDIR}/jail"
  mkdir -p "$jail"
  chmod 500 "$jail"

  run env BOARD_PLATFORM=mock BOARD_CONFIG="$BOARD_CONFIG" \
    MOCK_BOARD_STATE="$jail/board.json" \
    bash "$PORT" create_item "Agent Enabled User Story" "no-identity probe"

  chmod 700 "$jail"
  [ "$status" -eq 0 ]
  grep -qi 'no-write mode' <<<"$output"
  grep -qi 'no identity' <<<"$output"
  [ ! -f "$jail/board.json" ]
}

@test "REQ-524: authority resolution never prompts and never waits for input" {
  local adapter platform n=0
  while IFS= read -r adapter; do
    n=$((n + 1))
    platform="$(basename "$adapter" .sh)"
    local cfg="${BATS_TEST_TMPDIR}/${platform}-np.env"
    conformance_write_config "$platform" "$cfg"
    local out="${BATS_TEST_TMPDIR}/${platform}-np.out"

    # stdin is closed: anything that tries to read a credential blocks, and the
    # timeout turns that block into a failure instead of a hung suite.
    conformance_with_timeout 20 env -u AZURE_DEVOPS_EXT_PAT AZDO_DISABLE_AAD=1 \
      BOARD_CONFIG="$cfg" BOARD_PLATFORM="$platform" \
      MOCK_BOARD_STATE="${BATS_TEST_TMPDIR}/${platform}-np.json" BOARD_DRY_RUN=1 \
      bash "$PORT" query_ready </dev/null >"$out" 2>&1
    local rc=$?
    [ "$rc" -ne 137 ] || { echo "$platform blocked for 20s — it is waiting for input"; return 1; }
    run grep -niE 'password:|passphrase|enter your token|\[y/n\]' "$out"
    [ "$status" -ne 0 ] || { echo "$platform prompted for a credential: $output"; return 1; }
  done < <(board_adapter_files)
  [ "$n" -ge "$CONFORMANCE_ADAPTER_FLOOR" ]
}

@test "REQ-524: a rejected identity is a reported failure, not a silent no-write" {
  # The 2026-09 regression guard: an expired credential must never be mistaken
  # for the legitimate credential-free run. The reference adapter's analogue of
  # "the platform rejected us" is a board it cannot read.
  conformance_requires_lane
  conformance_requires_reference
  printf 'this is not json\n' >"$MOCK_BOARD_STATE"

  port_run get_item 1
  [ "$status" -ne 0 ]
  [ "$status" -ne 1 ]
  run grep -qiE 'dry-run|no-write' <<<"$output"
  [ "$status" -ne 0 ]
}

@test "REQ-524: an Azure DevOps identity the platform rejects fails loudly (stubbed 401)" {
  # Hermetic and adapter-specific by necessity: this is the incident's own
  # shape — a credential the platform rejects, which must not degrade into the
  # no-write mode a MISSING credential produces.
  local stub="${BATS_TEST_TMPDIR}/stub"
  mkdir -p "$stub"
  cat >"$stub/curl" <<'EOF'
#!/bin/sh
# Emit the body to -o and the status to stdout, as `curl -w '%{http_code}'` does.
out=""
prev=""
for a in "$@"; do
  if [ "$prev" = "-o" ]; then out="$a"; fi
  prev="$a"
done
[ -n "$out" ] && printf '{"message":"unauthorized"}' >"$out"
printf '401'
EOF
  chmod +x "$stub/curl"

  local cfg="${BATS_TEST_TMPDIR}/azdo-401.env"
  conformance_write_config azuredevops "$cfg"

  run env PATH="$stub:$PATH" AZDO_DISABLE_AAD=1 AZURE_DEVOPS_EXT_PAT=stub-rejected-credential \
    BOARD_CONFIG="$cfg" BOARD_PLATFORM=azuredevops bash "$PORT" get_item 1

  [ "$status" -ne 0 ]
  [ "$status" -ne 1 ]
  grep -qiE '401|authentication|authorization' <<<"$output"
  run grep -qiE 'DRY-RUN' <<<"$output"
  [ "$status" -ne 0 ]
}

# --- board structure (REQ-510) ----------------------------------------------

@test "REQ-510: the shipped process profiles validate against the neutral declaration" {
  run bash scripts/boards/validate-board-structure.sh \
    scripts/boards/default-process.json scripts/boards/github-process.json
  [ "$status" -eq 0 ]
}

@test "REQ-510: every supported platform has both a mapping and a setup definition" {
  local platform n=0
  while IFS= read -r platform; do
    [ "$platform" = "mock" ] && continue   # the reference board is provisioned by construction
    n=$((n + 1))
    local profile="scripts/boards/${platform}-process.json"
    [ "$platform" = "azuredevops" ] && profile="scripts/boards/default-process.json"
    [ -f "$profile" ] || { echo "$platform has an adapter but no board-structure mapping"; return 1; }
    run board_setup_definition "$platform"
    [ "$status" -eq 0 ] || { echo "$platform has an adapter but no setup definition under docs/board-setup/"; return 1; }
  done < <(board_adapter_platforms)
  [ "$n" -ge 2 ]
}

@test "REQ-510: a deferred platform is specified even though it has no adapter" {
  run board_setup_definition jira
  [ "$status" -eq 0 ]
  local doc="$output"
  [ ! -f "scripts/boards/jira.sh" ]
  # A specification, not a placeholder: it must settle types, states, fields,
  # the readiness marker and how authority is obtained.
  grep -qi 'issue type' "$doc"
  grep -qi 'agent-ready' "$doc"
  grep -qi 'token-fallback' "$doc"
  grep -qiE 'verification result' "$doc"
}

@test "REQ-510: a conforming board passes the readiness check" {
  local cfg="${BATS_TEST_TMPDIR}/ready.env"
  conformance_write_config mock "$cfg"
  run env BOARD_CONFIG="$cfg" BOARD_PLATFORM=mock \
    MOCK_BOARD_STATE="${BATS_TEST_TMPDIR}/ready-board.json" \
    bash scripts/boards/check-board-readiness.sh
  [ "$status" -eq 0 ]
  [[ "$output" == *"READY"* ]]
}

@test "REQ-510: a deficient board fails the readiness check, naming what is missing" {
  local cfg="${BATS_TEST_TMPDIR}/deficient.env"
  conformance_write_config mock "$cfg"
  local state="${BATS_TEST_TMPDIR}/deficient-board.json"
  # A board provisioned without the delivery-record type and without the
  # readiness marker: exactly the two elements a drain would discover mid-flight.
  jq -n '{nextId: 1, items: {}, relations: [],
          board: {itemTypes: ["Agent Enabled User Story", "Agent Enabled Requirement",
                              "Agent Enabled Epic", "Agent Enabled Feature"],
                  states: ["New", "InDevelopment", "Deployed", "Released",
                           "Draft", "Review", "Approved"],
                  fields: [], readyTag: "none"}}' >"$state"

  run env BOARD_CONFIG="$cfg" BOARD_PLATFORM=mock MOCK_BOARD_STATE="$state" \
    bash scripts/boards/check-board-readiness.sh
  [ "$status" -eq 1 ]
  [[ "$output" == *"NOT READY"* ]]
  [[ "$output" == *"Agent Requirement Delivery"* ]]
  [[ "$output" == *"readiness marker"* ]]
}

@test "REQ-510: a mapping that omits or invents an element is rejected, naming it" {
  local bad="${BATS_TEST_TMPDIR}/bad-process.json"

  jq 'del(.states.rdFailing)' scripts/boards/default-process.json >"$bad"
  run bash scripts/boards/validate-board-structure.sh "$bad"
  [ "$status" -eq 1 ]
  [[ "$output" == *"rdFailing"* ]]

  jq '.states.inventedState = "Whatever"' scripts/boards/default-process.json >"$bad"
  run bash scripts/boards/validate-board-structure.sh "$bad"
  [ "$status" -eq 1 ]
  [[ "$output" == *"inventedState"* ]]
}

@test "REQ-510: collapsing several field roles onto one platform field must be declared" {
  local bad="${BATS_TEST_TMPDIR}/undeclared-collapse.json"
  jq 'del(.fieldCollapse)' scripts/boards/github-process.json >"$bad"
  run bash scripts/boards/validate-board-structure.sh "$bad"
  [ "$status" -eq 1 ]
  [[ "$output" == *"without declaring the collapse"* ]]
  [[ "$output" == *"Verification"* ]]
}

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

# conformance_rotation_rule <adapter-file> <contract-doc> — REQ-524: a
# credential-rotation obligation is reported when, and only when, the declared
# capability is token-fallback. Returns 0 conformant, 1 violating.
conformance_rotation_rule() {
  local adapter="$1" doc="$2" cap platform
  cap="$(board_adapter_declaration "$adapter" auth-capability)" || return 1
  [ "$cap" = "token-fallback" ] || return 0
  platform="$(basename "$adapter" .sh)"
  grep -qiE "${platform}.*rotation|rotation.*${platform}" "$doc" || return 1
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
  [ "$n" -ge 3 ]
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
  local adapter least
  while IFS= read -r adapter; do
    least="$(board_adapter_declaration "$adapter" auth-least-authority)" \
      || { echo "$adapter declares no @auth-least-authority"; return 1; }
    # "none" is only honest for an adapter that touches no platform.
    [ "${#least}" -ge 10 ] || { echo "$adapter's least-authority statement is not a statement: '$least'"; return 1; }
  done < <(board_adapter_files)
}

@test "REQ-524: every adapter declares the contract version it answers to, and it is current" {
  local adapter declared major
  major="$(board_contract_major)"
  while IFS= read -r adapter; do
    declared="$(board_adapter_declaration "$adapter" port-contract)" \
      || { echo "$adapter declares no @port-contract"; return 1; }
    [ "${declared%%.*}" = "$major" ] \
      || { echo "$adapter declares contract ${declared}, but the contract is at major ${major}"; return 1; }
  done < <(board_adapter_files)
}

@test "REQ-524: a token-fallback adapter must carry a stated rotation obligation" {
  local adapter
  while IFS= read -r adapter; do
    conformance_rotation_rule "$adapter" docs/board-port.md \
      || { echo "$(basename "$adapter" .sh) declares token-fallback, but no rotation obligation is stated for it in docs/board-port.md"; return 1; }
  done < <(board_adapter_files)

  # No adapter declares token-fallback today, so the loop above proves nothing
  # on its own. These two fixtures prove the rule has teeth: it must reject the
  # undocumented one and accept the documented one.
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
  printf 'A contract with nothing to say about credentials.\n' >"$dst/silent-doc.md"
  printf 'The tf adapter needs a credential-rotation runbook.\n' >"$dst/stated-doc.md"

  ! conformance_rotation_rule "$dst/tf.sh" "$dst/silent-doc.md"
  conformance_rotation_rule "$dst/tf.sh" "$dst/stated-doc.md"

  # And a non-token-fallback adapter carries no such obligation.
  conformance_rotation_rule "${BOARDS}/mock.sh" "$dst/silent-doc.md"
}

@test "REQ-524: no adapter reads a credential it has not declared as its fallback" {
  local adapter declared hits
  while IFS= read -r adapter; do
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

  # A tripwire in place of curl: any HTTP call at all leaves a trace. `az` and
  # `gh` are simply absent, so an adapter that tried to use one would exit
  # non-zero and fail the "exits clean" assertion below.
  tripwire="${BATS_TEST_TMPDIR}/platform-call-made"
  cat >"$stripped/curl" <<EOF
#!/bin/sh
echo "curl \$*" >>"$tripwire"
exit 1
EOF
  chmod +x "$stripped/curl"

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
    [ ! -f "$tripwire" ] || { echo "$platform made a platform call with no identity: $(cat "$tripwire")"; return 1; }
  done < <(board_adapter_files)
  [ "$checked" -ge 3 ]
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
  local adapter platform
  while IFS= read -r adapter; do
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

#!/usr/bin/env bats
# @verifies REQ-644
#
# AB#648 — rung movement: scripts/governance-demotion.sh (demotion is loud) and
# scripts/governance-promotion.sh (promotion is verifiable and tracked).
#
# THE HOLES THIS CLOSES.
#   * A demotion is a one-line gate.json diff. Before this, nothing compared the
#     posture a drain was about to work under with the one the previous drain
#     worked under, so the lower posture simply took effect. The falsification
#     test below injects exactly that silent demotion between two preflights and
#     requires the second one to flag it, record it, and keep flagging it until
#     an operator acknowledges that specific change.
#   * Promotion was a judgement. The checker must answer every criterion from
#     observable state, fail closed when it cannot, never touch gate.json, and
#     deliver eligibility as a PROPOSED work item rather than an edit.
#
# Expected postures and criteria are written out LONGHAND, not read back from
# the implementation: a test that asks the code what it prescribes cannot fail.
#
# Annotation tokens for fixture repos are assembled at runtime (tapname), for
# the reason tests/harness/requirement-adoption.bats gives: tests/ is a scanned
# adoption root of this harness, and a literal fixture annotation here would
# enrol the fixture id into the harness's own manifest check.
bats_require_minimum_version 1.5.0

REPO_ROOT="${BATS_TEST_DIRNAME}/../.."
DEMOTE="${REPO_ROOT}/scripts/governance-demotion.sh"
PROMOTE="${REPO_ROOT}/scripts/governance-promotion.sh"
RESOLVER="${REPO_ROOT}/scripts/governance-profile.sh"
PORT="${REPO_ROOT}/scripts/boards/port.sh"
PROCESS_JSON="${REPO_ROOT}/scripts/boards/default-process.json"

tapname() { printf '@%s "REQ-%s: a scenario assertion" { true; }\n' 'test' "$1"; }

GOVERNED='{"governance":"governed","protected":["src/**"]}'
ADOPTING='{"governance":"adopting","protected":["src/**"]}'
REGULATED='{"governance":"regulated","protected":["src/**"]}'

setup() {
  # A private HOME: the evidence log, git's global config and the board state
  # all live under it, so nothing here reads or writes the operator's.
  export HOME="$BATS_TEST_TMPDIR/home"
  mkdir -p "$HOME/.claude"
  LOG="$HOME/.claude/gate-log.jsonl"
  printf '[user]\n\tname = t\n\temail = t@example.invalid\n[init]\n\tdefaultBranch = main\n[core]\n\thooksPath = /dev/null\n' \
    >"$HOME/.gitconfig"
  export GIT_CONFIG_NOSYSTEM=1
  unset GIT_DIR GIT_WORK_TREE
  unset BOARD_PLATFORM BOARD_CONFIG MOCK_BOARD_STATE BOARD_PROFILE BOARD_DRY_RUN
  unset AZDO_ORG AZDO_PROJECT AZDO_COMPONENT AZDO_COMPONENT_ID FORGE_PLATFORM FORGE_CONFIG
}

# mkrepo <gate-json> [origin-url] — a committed throwaway repo. Echoes its path.
mkrepo() {
  local dir="$BATS_TEST_TMPDIR/repo$RANDOM$RANDOM"
  mkdir -p "$dir/.claude"
  printf '%s' "$1" >"$dir/.claude/gate.json"
  git -C "$dir" init -q
  if [ -n "${2:-}" ]; then git -C "$dir" remote add origin "$2"; fi
  git -C "$dir" add -A
  git -C "$dir" commit -qm init
  printf '%s' "$dir"
}

# setgate <repo> <gate-json> — change the declaration and commit it, the way a
# merged change would arrive on the default branch.
setgate() {
  printf '%s' "$2" >"$1/.claude/gate.json"
  git -C "$1" commit -qam "gate change"
}

demote() { run --separate-stderr bash "$DEMOTE" --repo "$@"; }
verdict() { jq -r '.verdict' <<<"$output"; }
count_events() { if [ -f "$LOG" ]; then jq -c --arg e "$1" 'select(.event == $e)' "$LOG" | wc -l | tr -d ' '; else echo 0; fi; }

# =============================================================================
# Demotion is loud
# =============================================================================

@test "REQ-644: the first preflight records a baseline and says it compared nothing" {
  repo="$(mkrepo "$GOVERNED")"
  demote "$repo"
  echo "$stderr"
  [ "$status" -eq 0 ]
  [ "$(verdict)" = baseline ]
  [[ "$stderr" == *"BASELINE"* ]] || false
  [ "$(count_events posture)" -eq 1 ]
  [ "$(jq -r 'select(.event == "posture") | .detail | fromjson | .profile' "$LOG")" = governed ]
  [ "$(jq -r '.recorded' <<<"$output")" = null ]
}

@test "REQ-644: an unchanged posture proceeds and records nothing new" {
  repo="$(mkrepo "$GOVERNED")"
  demote "$repo"; [ "$status" -eq 0 ]
  demote "$repo"
  [ "$status" -eq 0 ]
  [ "$(verdict)" = unchanged ]
  [ "$(count_events posture)" -eq 1 ]
  [ "$(count_events demotion)" -eq 0 ]
}

# FALSIFICATION (AB#648): an injected silent demotion between two drains must be
# flagged by the second preflight. Remove the comparison, the demotion branch or
# the evidence write from governance-demotion.sh and this test goes red.
@test "REQ-644: a silent demotion injected between drains is flagged, recorded and not absorbed" {
  repo="$(mkrepo "$GOVERNED")"
  demote "$repo"
  [ "$status" -eq 0 ]
  [ "$(verdict)" = baseline ]

  # The injection: a one-line edit that lowers the profile, merged with no
  # announcement — exactly what used to take effect silently.
  setgate "$repo" "$ADOPTING"

  demote "$repo"
  echo "stdout: $output"; echo "stderr: $stderr"
  [ "$status" -eq 3 ]
  [ "$(verdict)" = demotion ]
  [[ "$stderr" == *"DEMOTION DETECTED"* ]] || false
  # Announced per lowered dial, with direction.
  [ "$(jq -r '.changes[] | select(.dial == "rung") | .direction' <<<"$output")" = down ]
  [ "$(jq -r '.changes[] | select(.dial == "coverage") | "\(.from)->\(.to):\(.direction)"' <<<"$output")" = "gate->record:down" ]
  [ "$(jq -r '.changes[] | select(.dial == "landing") | "\(.from)->\(.to):\(.direction)"' <<<"$output")" = "queue->pr-ci:down" ]
  # Recorded as gate evidence BEFORE the script returned.
  [ "$(count_events demotion)" -eq 1 ]
  [ "$(jq -r 'select(.event == "demotion") | .detail | fromjson | .fp' "$LOG")" = "$(jq -r '.fingerprint' <<<"$output")" ]
  # The baseline did NOT move: the lower posture is not the new normal.
  [ "$(count_events posture)" -eq 1 ]

  # Never absorbed: the next preflight flags it again.
  demote "$repo"
  [ "$status" -eq 3 ]
  [ "$(count_events demotion)" -eq 2 ]
}

@test "REQ-644: one dial lowered under an unchanged profile is a demotion" {
  repo="$(mkrepo "$REGULATED")"
  demote "$repo"; [ "$status" -eq 0 ]
  setgate "$repo" '{"governance":"regulated","dials":{"landing":"pr-ci"},"protected":["src/**"]}'
  demote "$repo"
  [ "$status" -eq 3 ]
  [ "$(jq -c '[.changes[] | {dial, direction}]' <<<"$output")" = '[{"dial":"landing","direction":"down"}]' ]
}

@test "REQ-644: un-gating a repo (protected removed) is a demotion to R0" {
  repo="$(mkrepo "$GOVERNED")"
  demote "$repo"; [ "$status" -eq 0 ]
  setgate "$repo" '{"governance":"governed"}'
  demote "$repo"
  [ "$status" -eq 3 ]
  [ "$(jq -r '.changes[] | select(.dial == "rung") | "\(.from)|\(.to)"' <<<"$output")" = "R2 (governed)|R0 (governed)" ]
}

@test "REQ-644: a mixed change (one dial up, one down) is still a demotion" {
  repo="$(mkrepo "$ADOPTING")"
  demote "$repo"; [ "$status" -eq 0 ]
  setgate "$repo" '{"governance":"adopting","dials":{"coverage":"gate","containment":"none"},"protected":["src/**"]}'
  demote "$repo"
  [ "$status" -eq 3 ]
  [ "$(jq -r '.changes[] | select(.dial == "coverage") | .direction' <<<"$output")" = up ]
  [ "$(jq -r '.changes[] | select(.dial == "containment") | .direction' <<<"$output")" = down ]
}

@test "REQ-644: only the acknowledgement of THIS demotion records it; a wrong one changes nothing" {
  repo="$(mkrepo "$GOVERNED")"
  demote "$repo"; [ "$status" -eq 0 ]
  setgate "$repo" "$ADOPTING"
  demote "$repo"; [ "$status" -eq 3 ]
  fp="$(jq -r '.fingerprint' <<<"$output")"
  [[ "$fp" =~ ^[0-9a-f]{40}$ ]] || false

  # A fingerprint for some other change is not an acceptance of this one.
  demote "$repo" --acknowledge 0123456789abcdef0123456789abcdef01234567
  [ "$status" -eq 3 ]
  [[ "$stderr" == *"does not match"* ]] || false
  [ "$(count_events posture)" -eq 1 ]

  demote "$repo" --acknowledge "$fp"
  [ "$status" -eq 0 ]
  [ "$(verdict)" = demotion-acknowledged ]
  [ "$(count_events posture)" -eq 2 ]
  jq -r 'select(.event == "posture") | .reason' "$LOG" | tail -n1 | grep -qF "demotion acknowledged by the operator"

  # Now the lower posture is the recorded one.
  demote "$repo"
  [ "$status" -eq 0 ]
  [ "$(verdict)" = unchanged ]
}

@test "REQ-644: a promotion proceeds and is recorded as evidence" {
  repo="$(mkrepo "$ADOPTING")"
  demote "$repo"; [ "$status" -eq 0 ]
  setgate "$repo" "$GOVERNED"
  demote "$repo"
  [ "$status" -eq 0 ]
  [ "$(verdict)" = promotion ]
  [[ "$stderr" == *"PROMOTION recorded"* ]] || false
  [ "$(count_events posture)" -eq 2 ]
  [ "$(jq -r 'select(.event == "posture") | .detail | fromjson | .profile' "$LOG" | tail -n1)" = governed ]
}

@test "REQ-644: the record is keyed by origin with credentials stripped, shared by clones, and outside the tree" {
  url='https://someone:s3cr3t-token@example.invalid/acme/widget.git'
  repo="$(mkrepo "$GOVERNED" "$url")"
  demote "$repo"; [ "$status" -eq 0 ]
  [ "$(jq -r '.repo_key' <<<"$output")" = "remote:https://example.invalid/acme/widget" ]
  ! grep -qF 's3cr3t-token' "$LOG"
  # Nothing was written into the repository under judgement.
  [ -z "$(git -C "$repo" status --porcelain)" ]

  # A second clone of the same remote compares against the same history: its
  # demotion is a demotion, not a fresh baseline.
  clone="$(mkrepo "$ADOPTING" "https://example.invalid/acme/widget/")"
  demote "$clone"
  [ "$status" -eq 3 ]
  [ "$(verdict)" = demotion ]
}

@test "REQ-644: a record for another repository is never compared against" {
  a="$(mkrepo "$REGULATED" "https://example.invalid/acme/a")"
  b="$(mkrepo "$ADOPTING" "https://example.invalid/acme/b")"
  demote "$a"; [ "$status" -eq 0 ]
  demote "$b"
  [ "$status" -eq 0 ]
  [ "$(verdict)" = baseline ]
}

@test "REQ-644: a posture record that does not parse is a stop, never a fresh baseline" {
  repo="$(mkrepo "$GOVERNED")"
  printf '%s\n' '{"ts":"x","event":"posture","hook":"governance-demotion","project":' >"$LOG"
  demote "$repo"
  [ "$status" -eq 65 ]
  [[ "$stderr" == *"does not parse"* ]] || false
}

@test "REQ-644: a well-formed line whose posture detail is malformed is a stop" {
  repo="$(mkrepo "$GOVERNED")"
  demote "$repo"; [ "$status" -eq 0 ]
  key="$(jq -r '.repo_key' <<<"$output")"
  jq -nc --arg k "$key" '{ts:"t",event:"posture",hook:"governance-demotion",project:$k,path:"p",reason:"r",
    detail:"{\"v\":1,\"gated\":true,\"profile\":\"Bad Name\",\"rung\":\"R2\",\"dials\":{}}"}' >>"$LOG"
  demote "$repo"
  [ "$status" -eq 65 ]
  [[ "$stderr" == *"malformed"* ]] || false
}

@test "REQ-644: an unresolvable posture cannot be compared (65)" {
  repo="$(mkrepo '{"governance":"nonsense"}')"
  demote "$repo"
  [ "$status" -eq 65 ]
  [ ! -f "$LOG" ] || [ "$(count_events posture)" -eq 0 ]
}

@test "REQ-644: a symlinked evidence log is refused" {
  repo="$(mkrepo "$GOVERNED")"
  : >"$BATS_TEST_TMPDIR/elsewhere.jsonl"
  ln -s "$BATS_TEST_TMPDIR/elsewhere.jsonl" "$LOG"
  demote "$repo"
  [ "$status" -eq 65 ]
}

@test "REQ-644: a malformed --acknowledge and a POSIX-mode shell are usage errors" {
  repo="$(mkrepo "$GOVERNED")"
  demote "$repo" --acknowledge 'zz'
  [ "$status" -eq 64 ]
  run sh "$DEMOTE" --repo "$repo"
  [ "$status" -eq 64 ]
}

@test "REQ-644: drain preflight runs the harness's demotion check and blocks on exit 3" {
  local skill="$REPO_ROOT/home/skills/drain/SKILL.md"
  # Step 8 of § 0 invokes the HARNESS copy, and the exit-3 contract stops work.
  grep -qF '8. **Detect a demotion before any work proceeds**' "$skill"
  grep -qF 'bash "$HARNESS/scripts/governance-demotion.sh" --repo <repo>' "$skill"
  grep -qF 'Under `--auto` there is no §1 gate: BLOCKED — STOP.' "$skill"
  grep -qF -- '--acknowledge' "$skill"
}

# =============================================================================
# The resolver's vocabulary — the order both scripts rank by
# =============================================================================

@test "REQ-644: --print-vocabulary lists every dial most governed first, and every profile with its rung" {
  run bash "$RESOLVER" --print-vocabulary
  [ "$status" -eq 0 ]
  [ "$(jq -c '[.dials[] | {(.name): .values}] | add' <<<"$output")" = \
    '{"tracking":["board","file","ephemeral"],"adoption":["enforce","warn"],"coverage":["gate","record"],"landing":["queue","pr-ci","none"],"containment":["sandbox-exec","throwaway-home","none"],"batch_approval":["interactive","auto-allowed"],"runtime_currency":["gate","advisory"]}' ]
  [ "$(jq -c '[.profiles[] | "\(.name)=\(.rung)"]' <<<"$output")" = '["regulated=R3","governed=R2","adopting=R1"]' ]
  [ "$(jq -r '.profiles[] | select(.name == "governed") | .dials.containment' <<<"$output")" = throwaway-home ]
}

# =============================================================================
# Promotion is verifiable and tracked
# =============================================================================

board_setup() {
  export MOCK_BOARD_STATE="$BATS_TEST_TMPDIR/mock-board.json"
  export BOARD_CONFIG="$BATS_TEST_TMPDIR/board-mock.env"
  printf 'BOARD_PLATFORM=mock\n' >"$BOARD_CONFIG"
  WIT_STORY="$(jq -r '.workItemTypes.story' "$PROCESS_JSON")"
}

# story <comment>... — a Story on the mock board carrying these comments.
story() {
  local id c
  id="$(bash "$PORT" create_item "$WIT_STORY" "story $RANDOM")"
  for c in "$@"; do bash "$PORT" add_comment "$id" "$c" >/dev/null; done
}

# clean_drain <batch-id> — one delivered Story in that batch.
clean_drain() { story "[drain-batch] $1 claimed" "[drain-batch] $1 delivered"; }

# eligible_repo — an R1 repo that meets every declared `governed` criterion
# except the board history, which each test provides.
eligible_repo() {
  local dir
  dir="$(mkrepo '{"governance":"adopting","dials":{"coverage":"gate"},"protected":["src/**"]}')"
  mkdir -p "$dir/tests" "$dir/scripts/forge"
  printf '{"test_roots":["tests"],"requirements":[{"id":"REQ-%s"}]}' 9001 >"$dir/.claude/requirements.json"
  tapname 9001 >"$dir/tests/sample-9001.bats"
  printf 'FORGE_PLATFORM=mock\n' >"$dir/forge.env"
  printf '#!/usr/bin/env bash\n' >"$dir/scripts/forge/queue.sh"
  printf '{"schema":"queue-gate/v1","gate":"true"}' >"$dir/scripts/queue-gate.json"
  git -C "$dir" add -A
  git -C "$dir" commit -qm fixture
  printf '%s' "$dir"
}

promote() { run --separate-stderr bash "$PROMOTE" --board "$PORT" --repo "$@"; }
crit() { jq -r --arg c "$1" '.criteria[] | select(.id == $c) | .status' <<<"$output"; }

@test "REQ-644: an eligible repo gets every criterion answered PASS and a proposed work item, and gate.json is untouched" {
  board_setup
  repo="$(eligible_repo)"
  clean_drain drain-20261001T090000Z
  clean_drain drain-20261002T090000Z
  clean_drain drain-20261003T090000Z
  before="$(cksum <"$repo/.claude/gate.json")"

  promote "$repo"
  echo "stdout: $output"; echo "stderr: $stderr"
  [ "$status" -eq 0 ]
  [ "$(verdict)" = eligible ]
  [ "$(jq -r '.target.profile' <<<"$output")" = governed ]
  [ "$(jq -c '[.criteria[] | "\(.id)=\(.status)"]' <<<"$output")" = \
    '["requirements-adopted=pass","forge-and-queue-provisioned=pass","clean-drains=pass","coverage-gate=pass"]' ]
  # N is the harness constant, stated in the report.
  [ "$(jq -r '.criteria[] | select(.id == "clean-drains") | .parameter' <<<"$output")" = 3 ]
  # Delivered as a tracked item — printed, never created, never applied.
  [ "$(jq -r '.created' <<<"$output")" = false ]
  [ "$(jq -r '.proposed_work_item.change.set.governance' <<<"$output")" = governed ]
  [ "$(jq -r '.proposed_work_item.change.file' <<<"$output")" = .claude/gate.json ]
  [ "$(cksum <"$repo/.claude/gate.json")" = "$before" ]
  [ -z "$(git -C "$repo" status --porcelain)" ]
  # A human table too.
  [[ "$stderr" == *"| clean-drains (3) | PASS |"* ]] || false
}

@test "REQ-644: fewer consecutive clean drains than N is not eligible" {
  board_setup
  repo="$(eligible_repo)"
  clean_drain drain-20261001T090000Z
  clean_drain drain-20261002T090000Z
  promote "$repo"
  [ "$status" -eq 3 ]
  [ "$(verdict)" = not-eligible ]
  [ "$(crit clean-drains)" = fail ]
  [ "$(jq -r '.proposed_work_item' <<<"$output")" = null ]
}

@test "REQ-644: one unclean drain resets the streak; unresolved and blocked items are not delivered" {
  board_setup
  repo="$(eligible_repo)"
  clean_drain drain-20261001T090000Z
  clean_drain drain-20261002T090000Z
  clean_drain drain-20261003T090000Z
  # Newest drain: one delivered, one ejected by the queue.
  clean_drain drain-20261004T090000Z
  story "[drain-batch] drain-20261004T090000Z claimed" "[drain-batch] drain-20261004T090000Z rejected"
  promote "$repo"
  [ "$status" -eq 3 ]
  [ "$(crit clean-drains)" = fail ]
  [ "$(jq -r '.criteria[] | select(.id == "clean-drains") | .observed.streak' <<<"$output")" -eq 0 ]

  # Three newer clean drains rebuild it — but a claimed-and-never-resolved item
  # in the newest one breaks it again.
  clean_drain drain-20261005T090000Z
  clean_drain drain-20261006T090000Z
  clean_drain drain-20261007T090000Z
  promote "$repo"
  [ "$status" -eq 0 ]
  story "[drain-batch] drain-20261007T090000Z claimed"
  promote "$repo"
  [ "$status" -eq 3 ]
  [ "$(crit clean-drains)" = fail ]
}

@test "REQ-644: prose that merely mentions a marker is not drain history" {
  board_setup
  repo="$(eligible_repo)"
  story "note: [drain-batch] drain-20261001T090000Z delivered" \
        "[drain-batch] drain-20261002T090000Z delivered please" \
        "[drain-batch] drain-2026 delivered"
  promote "$repo"
  [ "$status" -eq 3 ]
  [ "$(jq -r '.criteria[] | select(.id == "clean-drains") | .observed.batches | length' <<<"$output")" -eq 0 ]
}

@test "REQ-644: coverage not at gate, no forge.env, a bad queue gate and an unadopted repo each fail their own criterion" {
  board_setup
  repo="$(eligible_repo)"
  setgate "$repo" "$ADOPTING"
  rm "$repo/forge.env"
  printf '{"schema":"queue-gate/v0","gate":"true"}' >"$repo/scripts/queue-gate.json"
  rm "$repo/.claude/requirements.json"
  promote "$repo"
  [ "$status" -eq 3 ]
  [ "$(crit coverage-gate)" = fail ]
  [ "$(crit forge-and-queue-provisioned)" = fail ]
  [ "$(crit requirements-adopted)" = fail ]
  [[ "$(jq -r '.criteria[] | select(.id == "forge-and-queue-provisioned") | .evidence' <<<"$output")" == *"no forge.env"*"acceptance predicate"* ]] || false
}

@test "REQ-644: a board that cannot be read leaves the verdict undetermined (65), never a fail or a pass" {
  board_setup
  repo="$(eligible_repo)"
  printf '#!/usr/bin/env bash\nexit 3\n' >"$BATS_TEST_TMPDIR/broken-port.sh"
  run --separate-stderr bash "$PROMOTE" --board "$BATS_TEST_TMPDIR/broken-port.sh" --repo "$repo"
  [ "$status" -eq 65 ]
  [ "$(verdict)" = undetermined ]
  [ "$(crit clean-drains)" = unknown ]
}

@test "REQ-644: no board configured is a definite fail of the drain criterion" {
  repo="$(eligible_repo)"
  promote "$repo"
  [ "$status" -eq 3 ]
  [ "$(crit clean-drains)" = fail ]
}

@test "REQ-644: a target with no declared criteria, and the top rung, are never eligible" {
  repo="$(mkrepo "$GOVERNED")"
  promote "$repo"
  [ "$status" -eq 3 ]
  [ "$(verdict)" = no-criteria ]
  [ "$(jq -r '.target.profile' <<<"$output")" = regulated ]

  top="$(mkrepo "$REGULATED")"
  promote "$top"
  [ "$status" -eq 3 ]
  [ "$(verdict)" = at-top ]

  # Asking to "promote" downward is a usage error, not a promotion.
  promote "$repo" --to adopting
  [ "$status" -eq 64 ]
}

@test "REQ-644: the queue-gate predicate is the queue's own, character for character" {
  local pred
  pred="$(sed -n "s/^JQ_QUEUE_GATE_OK='\(.*\)'\$/\1/p" "$PROMOTE")"
  [ -n "$pred" ]
  grep -qF "$pred" "$REPO_ROOT/scripts/forge/queue.sh"
}

@test "REQ-644: the documented batch markers are the grammar the checker reads" {
  local ops="$REPO_ROOT/home/skills/drain/references/board-ops.md" what
  for what in claimed delivered rejected blocked; do
    grep -qF "\"[drain-batch] \$BATCH_ID $what\"" "$ops"
  done
  grep -qF 'BATCH_ID="drain-$(date -u' "$REPO_ROOT/home/skills/drain/SKILL.md"
}

# =============================================================================
# AB#648 test-writer pass: acknowledgement binding, log trust, hostile input,
# and each promotion criterion failing on its own.
# =============================================================================

# nocontrol <string> — success when the string holds no control characters
# (newlines excepted: stderr is line oriented). Always call as `nocontrol x || false`.
nocontrol() {
  local s
  s="$(printf '%s' "$1" | tr -d '\n')"
  [ "$(printf '%s' "$s" | tr -d '\000-\037\177' | wc -c)" -eq "$(printf '%s' "$s" | wc -c)" ]
}

fp_of() { jq -r '.fingerprint' <<<"$output"; }

# --- acknowledgement binding ---------------------------------------------------

@test "REQ-644: a fingerprint minted for a different change does not acknowledge this one" {
  repo="$(mkrepo "$REGULATED")"
  demote "$repo"; [ "$status" -eq 0 ]

  setgate "$repo" "$GOVERNED"
  demote "$repo"; [ "$status" -eq 3 ]
  first_fp="$(fp_of)"

  # The demotion deepens: the change the operator approved is no longer this one.
  setgate "$repo" "$ADOPTING"
  demote "$repo"; [ "$status" -eq 3 ]
  second_fp="$(fp_of)"
  [ "$first_fp" != "$second_fp" ]

  demote "$repo" --acknowledge "$first_fp"
  [ "$status" -eq 3 ]
  [ "$(verdict)" = demotion ]
  [[ "$stderr" == *"does not match"* ]] || false
  [ "$(count_events posture)" -eq 1 ]

  demote "$repo" --acknowledge "$second_fp"
  [ "$status" -eq 0 ]
  [ "$(verdict)" = demotion-acknowledged ]
  [ "$(count_events posture)" -eq 2 ]
}

@test "REQ-644: the same change in another repository has another fingerprint, and its ack does not carry over" {
  a="$(mkrepo "$GOVERNED" "https://example.invalid/acme/a")"
  b="$(mkrepo "$GOVERNED" "https://example.invalid/acme/b")"
  demote "$a"; [ "$status" -eq 0 ]
  demote "$b"; [ "$status" -eq 0 ]
  setgate "$a" "$ADOPTING"
  setgate "$b" "$ADOPTING"
  demote "$a"; [ "$status" -eq 3 ]
  fp_a="$(fp_of)"
  demote "$b"; [ "$status" -eq 3 ]
  fp_b="$(fp_of)"
  [ "$fp_a" != "$fp_b" ]

  demote "$b" --acknowledge "$fp_a"
  [ "$status" -eq 3 ]
  [ "$(count_events posture)" -eq 2 ]
}

@test "REQ-644: an acknowledged demotion advances the baseline exactly once" {
  repo="$(mkrepo "$GOVERNED")"
  demote "$repo"; [ "$status" -eq 0 ]
  setgate "$repo" "$ADOPTING"
  demote "$repo"; [ "$status" -eq 3 ]
  fp="$(fp_of)"

  demote "$repo" --acknowledge "$fp"
  [ "$status" -eq 0 ]
  [ "$(verdict)" = demotion-acknowledged ]
  [ "$(count_events posture)" -eq 2 ]

  # Replaying the same acknowledgement finds nothing to acknowledge.
  demote "$repo" --acknowledge "$fp"
  [ "$status" -eq 0 ]
  [ "$(verdict)" = unchanged ]
  [[ "$stderr" == *"no demotion to acknowledge"* ]] || false
  [ "$(count_events posture)" -eq 2 ]
  [ "$(count_events demotion)" -eq 1 ]
}

@test "REQ-644: a further lowering after an acknowledged demotion is flagged again" {
  repo="$(mkrepo "$GOVERNED")"
  demote "$repo"; [ "$status" -eq 0 ]
  setgate "$repo" "$ADOPTING"
  demote "$repo"; [ "$status" -eq 3 ]
  demote "$repo" --acknowledge "$(fp_of)"; [ "$status" -eq 0 ]

  setgate "$repo" '{"governance":"adopting","dials":{"landing":"none"},"protected":["src/**"]}'
  demote "$repo"
  [ "$status" -eq 3 ]
  [ "$(verdict)" = demotion ]
  [ "$(jq -c '[.changes[] | {dial, direction}]' <<<"$output")" = '[{"dial":"landing","direction":"down"}]' ]
  [ "$(count_events demotion)" -eq 2 ]
}

@test "REQ-644: a re-demotion after an acknowledged one, a promotion and a second lowering is flagged again" {
  repo="$(mkrepo "$GOVERNED")"
  demote "$repo"; [ "$status" -eq 0 ]
  setgate "$repo" "$ADOPTING"
  demote "$repo"; [ "$status" -eq 3 ]
  demote "$repo" --acknowledge "$(fp_of)"; [ "$status" -eq 0 ]
  setgate "$repo" "$GOVERNED"
  demote "$repo"; [ "$status" -eq 0 ]
  [ "$(verdict)" = promotion ]

  setgate "$repo" "$ADOPTING"
  demote "$repo"
  [ "$status" -eq 3 ]
  [ "$(verdict)" = demotion ]
  [[ "$stderr" == *"DEMOTION DETECTED"* ]] || false
  [ "$(count_events demotion)" -eq 2 ]
}

# --- the record of a demotion carries no secret and is not skipped --------------

@test "REQ-644: userinfo in the origin URL is never printed, keyed or logged, on any path" {
  url='https://someone:s3cr3t-token@example.invalid/acme/widget.git'
  repo="$(mkrepo "$GOVERNED" "$url")"
  demote "$repo"; [ "$status" -eq 0 ]
  [[ "$output$stderr" != *"s3cr3t-token"* ]] || false
  setgate "$repo" "$ADOPTING"
  demote "$repo"; [ "$status" -eq 3 ]
  [[ "$output$stderr" != *"s3cr3t-token"* ]] || false
  fp="$(fp_of)"
  demote "$repo" --acknowledge "$fp"; [ "$status" -eq 0 ]
  [[ "$output$stderr" != *"s3cr3t-token"* ]] || false
  [[ "$output$stderr" != *"someone"* ]] || false
  [ "$(grep -cF 's3cr3t-token' "$LOG" || true)" -eq 0 ]
  [ "$(grep -cF 'someone' "$LOG" || true)" -eq 0 ]
  [ "$(jq -r '.repo_key' <<<"$output")" = "remote:https://example.invalid/acme/widget" ]
}

@test "REQ-644: a truncated (emptied) log yields an announced baseline, not a silent pass" {
  repo="$(mkrepo "$GOVERNED")"
  demote "$repo"; [ "$status" -eq 0 ]
  : >"$LOG"
  setgate "$repo" "$ADOPTING"
  demote "$repo"
  [ "$status" -eq 0 ]
  [ "$(verdict)" = baseline ]
  [[ "$stderr" == *"BASELINE"* ]] || false
  [[ "$stderr" == *"compared nothing"* ]] || false
  [ "$(count_events posture)" -eq 1 ]
}

@test "REQ-644: two origins do not share a baseline, and each is compared with its own" {
  a="$(mkrepo "$REGULATED" "https://example.invalid/acme/a")"
  b="$(mkrepo "$ADOPTING" "https://example.invalid/acme/b")"
  demote "$a"; [ "$status" -eq 0 ]
  demote "$b"; [ "$status" -eq 0 ]
  [ "$(count_events posture)" -eq 2 ]

  # a is compared with a's regulated record; b's later, lower record is not it.
  setgate "$a" "$GOVERNED"
  demote "$a"
  [ "$status" -eq 3 ]
  [ "$(jq -r '.changes[] | select(.dial == "rung") | .from' <<<"$output")" = "R3 (regulated)" ]
  # b is untouched by a's demotion.
  demote "$b"
  [ "$status" -eq 0 ]
  [ "$(verdict)" = unchanged ]
}

@test "REQ-644: a malformed posture record is not skipped to reach an older readable one" {
  repo="$(mkrepo "$GOVERNED")"
  demote "$repo"; [ "$status" -eq 0 ]
  key="$(jq -r '.repo_key' <<<"$output")"
  # The readable baseline is still the first line; a later record is cut off.
  printf '{"ts":"t","event":"posture","hook":"governance-demotion","project":"%s","detail":\n' "$key" >>"$LOG"
  setgate "$repo" "$ADOPTING"
  demote "$repo"
  [ "$status" -eq 65 ]
  [ "$(count_events demotion)" -eq 0 ]
}

@test "REQ-644: a symlinked log pointing at a real record of this repo is still refused" {
  repo="$(mkrepo "$GOVERNED")"
  demote "$repo"; [ "$status" -eq 0 ]
  mv "$LOG" "$BATS_TEST_TMPDIR/real-log.jsonl"
  ln -s "$BATS_TEST_TMPDIR/real-log.jsonl" "$LOG"
  setgate "$repo" "$ADOPTING"
  demote "$repo"
  [ "$status" -eq 65 ]
  [[ "$stderr" == *"symlink"* ]] || false
  # Nothing was appended through the link.
  [ "$(wc -l <"$BATS_TEST_TMPDIR/real-log.jsonl" | tr -d ' ')" -eq 1 ]
}

@test "REQ-644: a rung that goes down is a demotion even when no dial value changes" {
  repo="$(mkrepo "$GOVERNED")"
  demote "$repo"; [ "$status" -eq 0 ]
  # Un-gated: the dials still resolve to the profile's, so only the rung moved.
  setgate "$repo" '{"governance":"governed"}'
  demote "$repo"
  [ "$status" -eq 3 ]
  [ "$(jq -c '[.changes[] | .dial]' <<<"$output")" = '["rung"]' ]
}

# --- hostile inputs ------------------------------------------------------------

@test "REQ-644: control characters and shell syntax in gate.json are stripped from stderr and never executed" {
  sentinel="$BATS_TEST_TMPDIR/sentinel-gate"
  repo="$(mkrepo "$GOVERNED")"
  demote "$repo"; [ "$status" -eq 0 ]
  esc="$(printf '\033')"
  bel="$(printf '\007')"
  gate="$(jq -nc --arg g "adopting${esc}[31m${bel}\$(touch $sentinel)\`touch $sentinel\`" \
    '{governance: $g, protected: ["src/**"]}')"
  setgate "$repo" "$gate"
  demote "$repo"
  [ "$status" -eq 65 ]
  [ -n "$stderr" ]
  nocontrol "$stderr" || false
  [ ! -e "$sentinel" ]

  # An override value is just as untrusted.
  gate="$(jq -nc --arg v "ga${esc}te\$(touch $sentinel)" '{governance:"adopting", dials:{coverage:$v}, protected:["src/**"]}')"
  setgate "$repo" "$gate"
  demote "$repo"
  [ "$status" -eq 65 ]
  nocontrol "$stderr" || false
  [ ! -e "$sentinel" ]
}

@test "REQ-644: the promotion check also stops on a hostile gate.json without leaking control characters or executing it" {
  board_setup
  sentinel="$BATS_TEST_TMPDIR/sentinel-promote-gate"
  repo="$(eligible_repo)"
  esc="$(printf '\033')"
  setgate "$repo" "$(jq -nc --arg g "adopting${esc}]0;x\$(touch $sentinel)" '{governance: $g, protected: ["src/**"]}')"
  promote "$repo"
  [ "$status" -eq 65 ]
  nocontrol "$stderr" || false
  [ ! -e "$sentinel" ]
}

@test "REQ-644: a control-laden origin URL is not executed and does not reach stderr or the log raw" {
  sentinel="$BATS_TEST_TMPDIR/sentinel-origin"
  esc="$(printf '\033')"
  repo="$(mkrepo "$GOVERNED" "https://example.invalid/acme/\$(touch $sentinel)${esc}[2J")"
  demote "$repo"
  [ "$status" -eq 0 ]
  nocontrol "$stderr" || false
  [ ! -e "$sentinel" ]
  [ "$(grep -c "$esc" "$LOG" || true)" -eq 0 ]
}

# fake_board — a board port whose comments are NOT sanitised on the way out, so
# the checker's own handling of hostile text is what is under test (the real
# adapters sanitise first; the checker must not depend on that). The loaders are
# the real ones, copied beside the fake port.
fake_board() {
  board_setup
  FAKE="$BATS_TEST_TMPDIR/fakeboards"
  mkdir -p "$FAKE"
  cp -R "$REPO_ROOT/scripts/boards/." "$FAKE/"
  cat >"$FAKE/port.sh" <<'FAKE_PORT'
#!/usr/bin/env bash
case "$1" in
  list_items) cat "$FAKE_STATE/items.json" ;;
  get_comments) cat "$FAKE_STATE/c-$2.json" ;;
  *) exit 2 ;;
esac
FAKE_PORT
  export FAKE_STATE="$BATS_TEST_TMPDIR/fakestate"
  mkdir -p "$FAKE_STATE"
  printf '[]' >"$FAKE_STATE/items.json"
  FAKE_PORT_PATH="$FAKE/port.sh"
}

# fake_story <id> <comment-text>... — a Story whose comments are returned verbatim.
fake_story() {
  local id="$1"
  shift
  jq -c --arg id "$id" '. + [{id: $id}]' "$FAKE_STATE/items.json" >"$FAKE_STATE/items.new"
  mv "$FAKE_STATE/items.new" "$FAKE_STATE/items.json"
  jq -nc '$ARGS.positional | map({text: .})' --args -- "$@" >"$FAKE_STATE/c-$id.json"
}

fpromote() { run --separate-stderr bash "$PROMOTE" --board "$FAKE_PORT_PATH" --repo "$@"; }

@test "REQ-644: the fake board is a faithful reader when its comments are clean (positive control)" {
  fake_board
  repo="$(eligible_repo)"
  fake_story 1 "[drain-batch] drain-20261001T090000Z claimed" "[drain-batch] drain-20261001T090000Z delivered"
  fpromote "$repo"
  [ "$(jq -r '.criteria[] | select(.id == "clean-drains") | .observed.batches | length' <<<"$output")" -eq 1 ]
  [ "$(jq -r '.criteria[] | select(.id == "clean-drains") | .observed.streak' <<<"$output")" -eq 1 ]
}

@test "REQ-644: hostile board comments are inert: no control characters on stderr, nothing executed, nothing counted" {
  fake_board
  sentinel="$BATS_TEST_TMPDIR/sentinel-board"
  repo="$(eligible_repo)"
  esc="$(printf '\033')"
  bel="$(printf '\007')"
  fake_story 1 \
    "[drain-batch] drain-20261001T090000Z delivered${esc}[31m" \
    "[drain-batch] drain-2026100${bel}1T090000Z delivered" \
    "[drain-batch] drain-20261001T090000Z \$(touch $sentinel)" \
    "\`touch $sentinel\` ${esc}]0;owned${bel}; touch $sentinel" \
    "<script>touch $sentinel</script>"
  fpromote "$repo"
  [ "$status" -eq 3 ]
  nocontrol "$stderr" || false
  [ ! -e "$sentinel" ]
  [ "$(jq -r '.criteria[] | select(.id == "clean-drains") | .observed.batches | length' <<<"$output")" -eq 0 ]
  [ "$(crit clean-drains)" = fail ]
}

@test "REQ-644: a marker hidden behind a newline or other text is not drain history" {
  fake_board
  repo="$(eligible_repo)"
  fake_story 1 \
    $'looks fine\n[drain-batch] drain-20261001T090000Z delivered' \
    $'[drain-batch] drain-20261002T090000Z delivered\nand more' \
    "[drain-batch] drain-20261003T090000Z delivered, honest" \
    "ok [drain-batch] drain-20261004T090000Z delivered" \
    "[drain-batch] drain-20261005T090000Z DELIVERED" \
    "[drain-batch] drain-20261006T090000Z approved" \
    "[drain-batch]  drain-20261007T090000Z delivered extra words"
  fpromote "$repo"
  [ "$status" -eq 3 ]
  [ "$(jq -r '.criteria[] | select(.id == "clean-drains") | .observed.batches | length' <<<"$output")" -eq 0 ]
}

# --- promotion: every criterion can fail on its own -----------------------------

three_clean() {
  clean_drain drain-20261001T090000Z
  clean_drain drain-20261002T090000Z
  clean_drain drain-20261003T090000Z
}

# statuses — the four criteria's statuses in declared order, comma separated.
statuses() { jq -r '[.criteria[] | .status] | join(",")' <<<"$output"; }

@test "REQ-644: with every criterion met the fixture passes all four (control for the single-failure tests)" {
  board_setup
  repo="$(eligible_repo)"
  three_clean
  promote "$repo"
  [ "$status" -eq 0 ]
  [ "$(statuses)" = "pass,pass,pass,pass" ]
}

@test "REQ-644: requirements-adopted alone failing makes the repo not eligible" {
  board_setup
  repo="$(eligible_repo)"
  three_clean
  rm "$repo/.claude/requirements.json"
  promote "$repo"
  [ "$status" -eq 3 ]
  [ "$(verdict)" = not-eligible ]
  [ "$(statuses)" = "fail,pass,pass,pass" ]
  [ "$(jq -r '.proposed_work_item' <<<"$output")" = null ]
}

@test "REQ-644: an annotated requirement missing from the manifest fails requirements-adopted alone" {
  board_setup
  repo="$(eligible_repo)"
  three_clean
  tapname 9002 >"$repo/tests/extra-9002.bats"
  promote "$repo"
  [ "$status" -eq 3 ]
  [ "$(statuses)" = "fail,pass,pass,pass" ]
}

@test "REQ-644: each way forge-and-queue-provisioned can be unmet fails that criterion alone" {
  board_setup
  repo="$(eligible_repo)"
  three_clean
  local what
  for what in no-forge-env bad-platform no-queue no-gate bad-gate-schema empty-gate-cmd two-gate-docs; do
    git -C "$repo" checkout -q -- .
    git -C "$repo" clean -qfd
    case "$what" in
      no-forge-env)    rm "$repo/forge.env" ;;
      bad-platform)    printf 'FORGE_PLATFORM=nonesuch\n' >"$repo/forge.env" ;;
      no-queue)        rm "$repo/scripts/forge/queue.sh" ;;
      no-gate)         rm "$repo/scripts/queue-gate.json" ;;
      bad-gate-schema) printf '{"schema":"queue-gate/v0","gate":"true"}' >"$repo/scripts/queue-gate.json" ;;
      empty-gate-cmd)  printf '{"schema":"queue-gate/v1","gate":""}' >"$repo/scripts/queue-gate.json" ;;
      two-gate-docs)   printf '{"schema":"queue-gate/v1","gate":"true"}{"schema":"queue-gate/v1","gate":"true"}' >"$repo/scripts/queue-gate.json" ;;
    esac
    promote "$repo"
    echo "case $what: status=$status $(statuses)"
    [ "$status" -eq 3 ]
    [ "$(statuses)" = "pass,fail,pass,pass" ]
  done
}

@test "REQ-644: clean-drains alone failing (history one short) makes the repo not eligible" {
  board_setup
  repo="$(eligible_repo)"
  clean_drain drain-20261001T090000Z
  clean_drain drain-20261002T090000Z
  promote "$repo"
  [ "$status" -eq 3 ]
  [ "$(statuses)" = "pass,pass,fail,pass" ]
}

@test "REQ-644: coverage-gate alone failing makes the repo not eligible" {
  board_setup
  repo="$(eligible_repo)"
  three_clean
  setgate "$repo" "$ADOPTING"
  promote "$repo"
  [ "$status" -eq 3 ]
  [ "$(statuses)" = "pass,pass,pass,fail" ]
  [ "$(jq -r '.criteria[] | select(.id == "coverage-gate") | .observed.coverage' <<<"$output")" = record ]
}

@test "REQ-644: any criterion that cannot be answered makes the verdict 65 even when another has failed" {
  board_setup
  repo="$(eligible_repo)"
  setgate "$repo" "$ADOPTING"            # coverage-gate definitely fails ...
  printf '#!/usr/bin/env bash\nexit 3\n' >"$BATS_TEST_TMPDIR/broken-port.sh"   # ... and the board is unreadable
  run --separate-stderr bash "$PROMOTE" --board "$BATS_TEST_TMPDIR/broken-port.sh" --repo "$repo"
  [ "$status" -eq 65 ]
  [ "$(verdict)" = undetermined ]
  [ "$(statuses)" = "pass,pass,unknown,fail" ]
  [ "$(jq -r '.proposed_work_item' <<<"$output")" = null ]
}

@test "REQ-644: a missing board port is unknown (65), not fail" {
  board_setup
  repo="$(eligible_repo)"
  run --separate-stderr bash "$PROMOTE" --board "$BATS_TEST_TMPDIR/no-such-port.sh" --repo "$repo"
  [ "$status" -eq 65 ]
  [ "$(crit clean-drains)" = unknown ]
}

@test "REQ-644: a Story list larger than --max-stories is unknown, and exactly at the bound is read" {
  board_setup
  repo="$(eligible_repo)"
  three_clean                            # three Stories on the board
  promote "$repo" --max-stories 2
  [ "$status" -eq 65 ]
  [ "$(crit clean-drains)" = unknown ]
  [[ "$(jq -r '.criteria[] | select(.id == "clean-drains") | .evidence' <<<"$output")" == *"scan bound"* ]] || false

  promote "$repo" --max-stories 3
  [ "$status" -eq 0 ]
  [ "$(crit clean-drains)" = pass ]
}

@test "REQ-644: a batch with a claimed-but-unresolved Story is unclean even when its sibling was delivered" {
  board_setup
  repo="$(eligible_repo)"
  clean_drain drain-20261001T090000Z
  clean_drain drain-20261002T090000Z
  story "[drain-batch] drain-20261003T090000Z claimed" "[drain-batch] drain-20261003T090000Z delivered"
  story "[drain-batch] drain-20261003T090000Z claimed"
  promote "$repo"
  [ "$status" -eq 3 ]
  [ "$(crit clean-drains)" = fail ]
  [ "$(jq -r '.criteria[] | select(.id == "clean-drains") | .observed.streak' <<<"$output")" -eq 0 ]
  [[ "$(jq -r '.criteria[] | select(.id == "clean-drains") | .observed.batches[0].unclean | join(",")' <<<"$output")" == *":unresolved"* ]] || false
}

@test "REQ-644: a rejection or block recorded after a delivery on the same Story still makes the batch unclean" {
  board_setup
  repo="$(eligible_repo)"
  local word
  for word in blocked rejected; do
    rm -f "$MOCK_BOARD_STATE"
    # Three clean batches are on the board: only the newest one's outcome can
    # decide the criterion, so a wrongly-clean newest batch would PASS.
    clean_drain drain-20261001T090000Z
    clean_drain drain-20261002T090000Z
    clean_drain drain-20261003T090000Z
    story "[drain-batch] drain-20261004T090000Z claimed" "[drain-batch] drain-20261004T090000Z delivered" "[drain-batch] drain-20261004T090000Z $word"
    promote "$repo"
    echo "case $word: status=$status"
    [ "$status" -eq 3 ]
    [ "$(crit clean-drains)" = fail ]
    [ "$(jq -r '.criteria[] | select(.id == "clean-drains") | .observed.streak' <<<"$output")" -eq 0 ]
  done
}

@test "REQ-644: the streak counts from the newest batch; an old dirty batch does not reset it, a newer one does" {
  board_setup
  repo="$(eligible_repo)"
  # oldest: dirty. Then three clean: the streak from the newest is 3.
  story "[drain-batch] drain-20260901T090000Z claimed" "[drain-batch] drain-20260901T090000Z rejected"
  three_clean
  promote "$repo"
  [ "$status" -eq 0 ]
  [ "$(jq -r '.criteria[] | select(.id == "clean-drains") | .observed.streak' <<<"$output")" -eq 3 ]

  # A dirty batch NEWER than the three: the streak from the newest is 0.
  story "[drain-batch] drain-20261004T090000Z claimed" "[drain-batch] drain-20261004T090000Z blocked"
  promote "$repo"
  [ "$status" -eq 3 ]
  [ "$(jq -r '.criteria[] | select(.id == "clean-drains") | .observed.streak' <<<"$output")" -eq 0 ]

  # Two clean after it: 2 < 3, the dirty one in the middle still caps the streak.
  clean_drain drain-20261005T090000Z
  clean_drain drain-20261006T090000Z
  promote "$repo"
  [ "$status" -eq 3 ]
  [ "$(jq -r '.criteria[] | select(.id == "clean-drains") | .observed.streak' <<<"$output")" -eq 2 ]
}

@test "REQ-644: the order of Stories on the board does not change the streak (batches order by id)" {
  board_setup
  repo="$(eligible_repo)"
  clean_drain drain-20261003T090000Z
  clean_drain drain-20261001T090000Z
  story "[drain-batch] drain-20261002T090000Z claimed" "[drain-batch] drain-20261002T090000Z rejected"
  promote "$repo"
  [ "$status" -eq 3 ]
  # newest is 1003 (clean), then 1002 (dirty): streak 1.
  [ "$(jq -r '.criteria[] | select(.id == "clean-drains") | .observed.streak' <<<"$output")" -eq 1 ]
}

@test "REQ-644: gate.json is byte-for-byte unchanged whether the verdict is eligible, not eligible or undetermined" {
  board_setup
  repo="$(eligible_repo)"
  cp "$repo/.claude/gate.json" "$BATS_TEST_TMPDIR/gate.before"
  three_clean
  promote "$repo"; [ "$status" -eq 0 ]
  cmp "$repo/.claude/gate.json" "$BATS_TEST_TMPDIR/gate.before"
  promote "$repo" --max-stories 1; [ "$status" -eq 65 ]
  cmp "$repo/.claude/gate.json" "$BATS_TEST_TMPDIR/gate.before"
  rm "$repo/forge.env"
  promote "$repo"; [ "$status" -eq 3 ]
  cmp "$repo/.claude/gate.json" "$BATS_TEST_TMPDIR/gate.before"
  [ "$(git -C "$repo" log --format=%H | wc -l | tr -d ' ')" -eq 2 ]
}

@test "REQ-644: an eligible proposal names an override that would become a deviation, and still edits nothing" {
  board_setup
  repo="$(eligible_repo)"
  three_clean
  setgate "$repo" '{"governance":"adopting","dials":{"coverage":"gate","landing":"none"},"protected":["src/**"]}'
  promote "$repo"
  [ "$status" -eq 0 ]
  [ "$(jq -c '.proposed_work_item.overrides_that_become_deviations' <<<"$output")" = '[{"dial":"landing","value":"none","profile_value":"queue"}]' ]
  [ "$(jq -r '.created' <<<"$output")" = false ]
}

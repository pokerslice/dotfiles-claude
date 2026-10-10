#!/usr/bin/env bats
# @verifies REQ-644
#
# AB#648 — scripts/governance-promotion.sh: "Promotion is verifiable and
# tracked". The checker must answer every criterion from observable state,
# fail closed when it cannot, never touch gate.json, and deliver eligibility as
# a PROPOSED work item rather than an edit.
#
# One check run per case, against the fake board (governance-promotion.bash);
# ONE end-to-end test keeps the real mock board port and the real loaders in
# the loop. The drain-history rules themselves are exercised, cheaply, in
# governance-drain-history.bats.
#
# Expected postures and criteria are written out LONGHAND, not read back from
# the implementation: a test that asks the code what it prescribes cannot fail.
bats_require_minimum_version 1.5.0

load governance-promotion

setup_file() { promotion_setup_file; }
setup() { promotion_setup; }

# gate_unchanged — gate.json byte-for-byte as committed, and nothing written.
gate_unchanged() {
  cmp "$REPO/.claude/gate.json" "$BATS_FILE_TMPDIR/template/.claude/gate.json"
  [ -z "$(_git -C "$REPO" status --porcelain)" ]
}

# =============================================================================
# End to end, through the real mock board port
# =============================================================================

@test "REQ-644: end to end through the real mock port: every criterion PASS, a proposed work item, gate.json untouched" {
  # The mock board's state in ONE jq write: three Stories, one clean batch each.
  local wit
  wit="$(jq -r '.workItemTypes.story' "$PROCESS_JSON")"
  export MOCK_BOARD_STATE="$BATS_TEST_TMPDIR/mock-board.json"
  jq -n --slurpfile p "$PROCESS_JSON" --arg wit "$wit" --arg slug "$SLUG" '
    $p[0] as $p
    | { nextId: 4, relations: [],
        board: { itemTypes: ([$p.workItemTypes[]] | unique), states: ([$p.states[]] | unique),
                 fields: [], readyTag: "" },
        items: ( [1, 2, 3] | map({ key: tostring,
                   value: { id: ., type: $wit, title: "story \(.)", state: "Deployed", tags: [],
                            assignedTo: null, fields: {}, retired: false, changed: "2026-10-01T00:00:00Z",
                            comments: ["[drain-batch] drain-2026100\(.)T090000Z-\($slug) claimed",
                                       "[drain-batch] drain-2026100\(.)T090000Z-\($slug) delivered"] } })
                 | from_entries ) }' >"$MOCK_BOARD_STATE"
  board_env mock "$COMPONENT"
  export GOVERNANCE_PROMOTION_TEST_ONLY_ALLOW_MOCK=1

  run --separate-stderr bash "$PROMOTE" --board "$PORT" --repo "$REPO"
  echo "stdout: $output"; echo "stderr: $stderr"
  [ "$status" -eq 0 ]
  [ "$(verdict)" = eligible ]
  [ "$(field .target.profile)" = governed ]
  [ "$(field '[.criteria[] | "\(.id)=\(.status)"] | join(" ")')" = \
    "requirements-adopted=pass forge-and-queue-provisioned=pass clean-drains=pass coverage-gate=pass" ]
  # N is the harness constant, stated in the report.
  [ "$(field '.criteria[] | select(.id == "clean-drains") | .parameter')" = 3 ]
  [ "$(field '.criteria[] | select(.id == "clean-drains") | .observed.streak')" -eq 3 ]
  # Delivered as a tracked item — printed, never created, never applied.
  [ "$(field .created)" = false ]
  [ "$(field .proposed_work_item.change.set.governance)" = governed ]
  [ "$(field .proposed_work_item.change.file)" = .claude/gate.json ]
  [ "$(field '.proposed_work_item.acceptance | length')" -eq 3 ]
  gate_unchanged
  # The mock board counted only under the named test-only override.
  [ "$(field .test_only_mock_override)" = true ]
  doc_has <(printf '%s' "$(field '.criteria[] | select(.id == "clean-drains") | .evidence')") "test-only override" || false
  # A human table too.
  doc_has <(printf '%s' "$stderr") "| clean-drains (3) | PASS |" || false
  doc_has <(printf '%s' "$stderr") "verdict: ELIGIBLE" || false
}

# =============================================================================
# Each criterion, and each way it can fail on its own
# =============================================================================

@test "REQ-644: a really-provisioned fixture passes all four with no override in play (control for the single-failure tests)" {
  three_clean
  promote
  echo "$output"
  [ "$status" -eq 0 ]
  [ "$(statuses)" = "pass,pass,pass,pass" ]
  [ "$(field .test_only_mock_override)" = false ]
  [ "$(field '[.criteria[].evidence] | join(" ")' | grep -c 'mock' || true)" -eq 0 ]
  gate_unchanged
}

@test "REQ-644: requirements-adopted alone failing — no manifest — makes the repo not eligible" {
  three_clean
  rm "$REPO/.claude/requirements.json"
  promote
  [ "$status" -eq 3 ]
  [ "$(verdict)" = not-eligible ]
  [ "$(statuses)" = "fail,pass,pass,pass" ]
  [ "$(field .proposed_work_item)" = null ]
}

@test "REQ-644: an annotated requirement missing from the manifest fails requirements-adopted alone" {
  three_clean
  tapname 9002 >"$REPO/tests/extra-9002.bats"
  promote
  [ "$status" -eq 3 ]
  [ "$(statuses)" = "fail,pass,pass,pass" ]
}

# One case per test (not a loop), so a failure names its case and each costs
# one check run.
forge_case() {
  three_clean
  case "$1" in
    no-forge-env)    rm "$REPO/forge.env" ;;
    bad-platform)    printf 'FORGE_PLATFORM=nonesuch\n' >"$REPO/forge.env" ;;
    mock-forge)      printf 'FORGE_PLATFORM=mock\n' >"$REPO/forge.env" ;;
    no-queue)        rm "$REPO/scripts/forge/queue.sh" ;;
    no-gate)         rm "$REPO/scripts/queue-gate.json" ;;
    bad-gate-schema) printf '{"schema":"queue-gate/v0","gate":"true"}' >"$REPO/scripts/queue-gate.json" ;;
    empty-gate-cmd)  printf '{"schema":"queue-gate/v1","gate":""}' >"$REPO/scripts/queue-gate.json" ;;
    two-gate-docs)   printf '{"schema":"queue-gate/v1","gate":"true"}{"schema":"queue-gate/v1","gate":"true"}' >"$REPO/scripts/queue-gate.json" ;;
  esac
  promote
  echo "case $1: status=$status $(statuses) :: $(field '.criteria[1].evidence')"
  [ "$status" -eq 3 ]
  [ "$(statuses)" = "pass,fail,pass,pass" ]
}

@test "REQ-644: forge-and-queue-provisioned alone failing: no forge.env" { forge_case no-forge-env; }
@test "REQ-644: forge-and-queue-provisioned alone failing: a platform with no adapter" { forge_case bad-platform; }
@test "REQ-644: forge-and-queue-provisioned alone failing: no integration queue" { forge_case no-queue; }
@test "REQ-644: forge-and-queue-provisioned alone failing: no queue gate artifact" { forge_case no-gate; }
@test "REQ-644: forge-and-queue-provisioned alone failing: a gate artifact of the wrong schema" { forge_case bad-gate-schema; }
@test "REQ-644: forge-and-queue-provisioned alone failing: an empty gate command" { forge_case empty-gate-cmd; }
@test "REQ-644: forge-and-queue-provisioned alone failing: two gate documents in one file" { forge_case two-gate-docs; }

@test "REQ-644: the mock forge is a test double, not a provisioned forge, unless the test-only override is named (N6)" {
  forge_case mock-forge
  doc_has <(printf '%s' "$(field '.criteria[1].evidence')") "FORGE_PLATFORM=mock" || false

  export GOVERNANCE_PROMOTION_TEST_ONLY_ALLOW_MOCK=1
  promote
  [ "$status" -eq 0 ]
  [ "$(statuses)" = "pass,pass,pass,pass" ]
  [ "$(field .test_only_mock_override)" = true ]
  doc_has <(printf '%s' "$(field '.criteria[1].evidence')") "GOVERNANCE_PROMOTION_TEST_ONLY_ALLOW_MOCK=1" || false
}

@test "REQ-644: clean-drains alone failing (history one short) makes the repo not eligible" {
  { clean 1 "$(bid 20261001T090000Z)"; clean 2 "$(bid 20261002T090000Z)"; } | board
  promote
  [ "$status" -eq 3 ]
  [ "$(statuses)" = "pass,pass,fail,pass" ]
  [ "$(field '.criteria[2].observed.streak')" -eq 2 ]
}

@test "REQ-644: clean-drains in the full check is the per-component answer: another component's drains do not qualify" {
  { clean 1 "$(bid 20261001T090000Z other-app)"; clean 2 "$(bid 20261002T090000Z other-app)"; clean 3 "$(bid 20261003T090000Z other-app)"; } | board
  promote
  [ "$status" -eq 3 ]
  [ "$(statuses)" = "pass,pass,fail,pass" ]
  [ "$(field '.criteria[2].observed.ignored.other_component_batches')" -eq 3 ]
}

@test "REQ-644: coverage-gate alone failing makes the repo not eligible" {
  three_clean
  setgate "$REPO" "$ADOPTING"
  promote
  [ "$status" -eq 3 ]
  [ "$(statuses)" = "pass,pass,pass,fail" ]
  [ "$(field '.criteria[3].observed.coverage')" = record ]
}

# =============================================================================
# Verdict precedence (N10): a definite failure decides; unknown alone is 65
# =============================================================================

@test "REQ-644: a failed criterion makes the verdict NOT ELIGIBLE (3) even when another cannot be answered" {
  three_clean
  : >"$FAKE_STATE/list-fails"            # the board is unreadable ...
  setgate "$REPO" "$ADOPTING"            # ... and coverage-gate definitely fails
  promote
  echo "$output"; echo "$stderr"
  [ "$status" -eq 3 ]
  [ "$(verdict)" = not-eligible ]
  [ "$(statuses)" = "pass,pass,unknown,fail" ]
  [ "$(field .proposed_work_item)" = null ]
}

@test "REQ-644: with nothing failed and one criterion unanswerable the verdict is UNDETERMINED (65), never a pass" {
  three_clean
  : >"$FAKE_STATE/list-fails"
  promote
  [ "$status" -eq 65 ]
  [ "$(verdict)" = undetermined ]
  [ "$(statuses)" = "pass,pass,unknown,pass" ]
  [ "$(field .proposed_work_item)" = null ]
  gate_unchanged
}

# =============================================================================
# Targets, proposals, hostile input
# =============================================================================

@test "REQ-644: a target with no declared criteria, and the top rung, are never eligible; downward or unknown --to is usage" {
  setgate "$REPO" "$GOVERNED"
  promote
  [ "$status" -eq 3 ]
  [ "$(verdict)" = no-criteria ]
  [ "$(field .target.profile)" = regulated ]
  [ "$(field '.criteria | length')" -eq 0 ]

  promote --to adopting
  [ "$status" -eq 64 ]
  promote --to nonesuch
  [ "$status" -eq 64 ]

  setgate "$REPO" "$REGULATED"
  promote
  [ "$status" -eq 3 ]
  [ "$(verdict)" = at-top ]
}

@test "REQ-644: an eligible proposal names an override that would become a deviation, and still edits nothing" {
  three_clean
  setgate "$REPO" '{"governance":"adopting","dials":{"coverage":"gate","landing":"none"},"protected":["src/**"]}'
  cp "$REPO/.claude/gate.json" "$BATS_TEST_TMPDIR/gate.before"
  promote
  [ "$status" -eq 0 ]
  [ "$(jq -c '.proposed_work_item.overrides_that_become_deviations' <<<"$output")" = '[{"dial":"landing","value":"none","profile_value":"queue"}]' ]
  [ "$(field .created)" = false ]
  cmp "$REPO/.claude/gate.json" "$BATS_TEST_TMPDIR/gate.before"
}

@test "REQ-644: a hostile gate.json stops the check without leaking control characters or executing it" {
  local sentinel="$BATS_TEST_TMPDIR/sentinel-promote-gate" esc
  esc="$(printf '\033')"
  setgate "$REPO" "$(jq -nc --arg g "adopting${esc}]0;x\$(touch $sentinel)" '{governance: $g, protected: ["src/**"]}')"
  promote
  [ "$status" -eq 65 ]
  nocontrol "$stderr" || false
  [ ! -e "$sentinel" ]
}

@test "REQ-644: the queue-gate predicate is the queue's own, character for character" {
  local pred
  pred="$(sed -n "s/^JQ_QUEUE_GATE_OK='\(.*\)'\$/\1/p" "$PROMOTE")"
  [ -n "$pred" ]
  grep -qF "$pred" "$REPO_ROOT/scripts/forge/queue.sh"
}

# =============================================================================
# The resolver's vocabulary — ONE resolver run per check
# =============================================================================

@test "REQ-644: --with-vocabulary adds every dial most governed first and every profile with its rung to one resolution" {
  run --separate-stderr bash "$RESOLVER" --repo "$REPO" --with-vocabulary
  [ "$status" -eq 0 ]
  [ "$(field .profile)" = adopting ]
  [ "$(jq -c '[.vocabulary.dials[] | {(.name): .values}] | add' <<<"$output")" = \
    '{"tracking":["board","file","ephemeral"],"adoption":["enforce","warn"],"coverage":["gate","record"],"landing":["queue","pr-ci","none"],"containment":["sandbox-exec","throwaway-home","none"],"batch_approval":["interactive","auto-allowed"],"runtime_currency":["gate","advisory"]}' ]
  [ "$(jq -c '[.vocabulary.profiles[] | "\(.name)=\(.rung)"]' <<<"$output")" = '["regulated=R3","governed=R2","adopting=R1"]' ]
  [ "$(field '.vocabulary.profiles[] | select(.name == "governed") | .dials.containment')" = throwaway-home ]

  # Without the flag the posture's shape is unchanged; with --validate it is usage.
  run --separate-stderr bash "$RESOLVER" --repo "$REPO"
  [ "$(field 'has("vocabulary")')" = false ]
  run --separate-stderr bash "$RESOLVER" --repo "$REPO" --validate --with-vocabulary
  [ "$status" -eq 2 ]
}

@test "REQ-644: the check spends exactly one resolver run, and the wrong shell is a usage error" {
  # A resolver spy beside a copy of the checker: the copy resolves its harness
  # root from its own location, so the spy is what it runs.
  local h="$BATS_TEST_TMPDIR/harness"
  mkdir -p "$h/scripts/forge"
  cp "$PROMOTE" "$h/scripts/governance-promotion.sh"
  cp "$REPO_ROOT/scripts/verify-requirement-adoption.sh" "$h/scripts/"
  cp "$REPO_ROOT/scripts/forge/load-config.sh" "$REPO_ROOT/scripts/forge/github.sh" "$h/scripts/forge/"
  printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$*" >>"%s"\nexec bash "%s" "$@"\n' "$BATS_TEST_TMPDIR/resolver-calls" "$RESOLVER" \
    >"$h/scripts/governance-profile.sh"
  three_clean
  run --separate-stderr bash "$h/scripts/governance-promotion.sh" --board "$FAKE_PORT_PATH" --repo "$REPO"
  echo "$stderr"; cat "$BATS_TEST_TMPDIR/resolver-calls"
  [ "$status" -eq 0 ]
  # The checker's own run carries the vocabulary; the only other run is the
  # adoption checker resolving its severity, which is that script's business.
  [ "$(grep -c -- '--with-vocabulary' "$BATS_TEST_TMPDIR/resolver-calls")" -eq 1 ]
  [ "$(wc -l <"$BATS_TEST_TMPDIR/resolver-calls" | tr -d ' ')" -eq 2 ]

  run sh "$PROMOTE" --repo "$REPO"
  [ "$status" -eq 64 ]
}

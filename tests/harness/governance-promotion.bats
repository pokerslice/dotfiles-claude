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

@test "REQ-644: end to end through the real mock port: every criterion PASS, a proposed work item, gate.json and the board untouched" {
  # The mock board's state in ONE jq write: three Stories, one clean batch each.
  # It is provisioned with only the OLDER (pre-AB#738) vocabulary, which the mock
  # adapter upgrades on read — in place, unless the reader is in no-write mode.
  # The check must leave the board file byte-for-byte as it found it.
  local wit
  wit="$(jq -r '.workItemTypes.story' "$PROCESS_JSON")"
  export MOCK_BOARD_STATE="$BATS_TEST_TMPDIR/mock-board.json"
  jq -n --slurpfile p "$PROCESS_JSON" --arg wit "$wit" --arg slug "$MOCK_SLUG" '
    $p[0] as $p
    | { nextId: 4, relations: [],
        board: { itemTypes: [$p.workItemTypes | .story, .requirement, .requirementDelivery, .epic, .feature],
                 states: [$p.states | .storyReady, .storyInProgress, .storyDeployed, .storyReleased,
                                     .requirementDraft, .requirementReview, .requirementApproved],
                 fields: [], readyTag: "" },
        items: ( [1, 2, 3] | map({ key: tostring,
                   value: { id: ., type: $wit, title: "story \(.)", state: "Deployed", tags: [],
                            assignedTo: null, fields: {}, retired: false, changed: "2026-10-01T00:00:00Z",
                            comments: ["[drain-batch] drain-2026100\(.)T090000Z-\($slug) claimed",
                                       "[drain-batch] drain-2026100\(.)T090000Z-\($slug) delivered"] } })
                 | from_entries ) }' >"$MOCK_BOARD_STATE"
  cp "$MOCK_BOARD_STATE" "$BATS_TEST_TMPDIR/mock-board.before"
  board_env mock
  export GOVERNANCE_PROMOTION_TEST_ONLY_ALLOW_MOCK=1

  run --separate-stderr bash "$PROMOTE" --board "$PORT" --repo "$REPO"
  echo "stdout: $output"; echo "stderr: $stderr"
  [ "$status" -eq 0 ]
  # Read-only: the mock's vocabulary upgrade happened in memory, not in the file.
  cmp "$MOCK_BOARD_STATE" "$BATS_TEST_TMPDIR/mock-board.before"
  [ "$(field '.criteria[] | select(.id == "clean-drains") | .observed.component')" = "$MOCK_SLUG" ]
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
    empty-queue)     : >"$REPO/scripts/forge/queue.sh" ;;
    broken-queue)    printf '#!/usr/bin/env bash\nif then fi (\n' >"$REPO/scripts/forge/queue.sh" ;;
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
@test "REQ-644: forge-and-queue-provisioned alone failing: an empty integration queue (reviewer F6)" {
  forge_case empty-queue
  doc_has <(printf '%s' "$(field '.criteria[1].evidence')") "scripts/forge/queue.sh) is empty" || false
}
@test "REQ-644: forge-and-queue-provisioned alone failing: an integration queue that does not parse (reviewer F6)" {
  forge_case broken-queue
  doc_has <(printf '%s' "$(field '.criteria[1].evidence')") "does not parse (bash -n)" || false
}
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

# harness_copy <dir> — a copy of the checker with the components it runs; it
# resolves its harness root from its own location, so <dir> is that root.
harness_copy() {
  mkdir -p "$1/scripts/forge"
  cp "$PROMOTE" "$RESOLVER" "$REPO_ROOT/scripts/verify-requirement-adoption.sh" "$1/scripts/"
  cp "$REPO_ROOT/scripts/forge/load-config.sh" "$REPO_ROOT/scripts/forge/github.sh" "$REPO_ROOT/scripts/forge/mock.sh" "$1/scripts/forge/"
}

@test "REQ-644: a forge adapter that is mock.sh under another name is the mock forge (security N2, sibling)" {
  local h="$BATS_TEST_TMPDIR/harness"
  harness_copy "$h"
  ln -s mock.sh "$h/scripts/forge/alias.sh"
  three_clean
  printf 'FORGE_PLATFORM=alias\n' >"$REPO/forge.env"
  run --separate-stderr bash "$h/scripts/governance-promotion.sh" --board "$FAKE_PORT_PATH" --repo "$REPO"
  echo "$output"
  [ "$status" -eq 3 ]
  [ "$(statuses)" = "pass,fail,pass,pass" ]
  [ "$(field .test_only_mock_override)" = false ]
  doc_has <(printf '%s' "$(field '.criteria[1].evidence')") "names the mock forge, a test double - not a provisioned forge (FORGE_PLATFORM=alias)" || false
}

@test "REQ-644: a board adapter that is mock.sh under another name never makes the repo eligible without the override (security N2)" {
  local fb="$BATS_TEST_TMPDIR/fakeboard"
  cp -R "$(dirname "$FAKE_PORT_PATH")" "$fb"
  printf '#!/usr/bin/env bash\nexit 3\n' >"$fb/mock.sh"
  ln -s mock.sh "$fb/alias.sh"
  FAKE_PORT_PATH="$fb/port.sh"
  # Three clean drains under the slug this board would have (its repository's
  # name: `alias` is neither azuredevops nor github), so only the mock rule
  # stands between this history and an eligible verdict.
  { clean 1 "$(bid 20261001T090000Z "$MOCK_SLUG")"; clean 2 "$(bid 20261002T090000Z "$MOCK_SLUG")"
    clean 3 "$(bid 20261003T090000Z "$MOCK_SLUG")"; } | board
  board_env alias
  promote
  echo "$output"
  [ "$status" -eq 3 ]
  [ "$(verdict)" = not-eligible ]
  [ "$(statuses)" = "pass,pass,fail,pass" ]
  [ "$(field .test_only_mock_override)" = false ]
  [ "$(field .proposed_work_item)" = null ]
}

# hostile_repo_case <parent> — the fixture repo copied under <parent> into a
# directory whose name holds RLO (U+202E), the one-character CSI (U+009B) and
# ESC, with a forge.env key built from the same bytes. Built from escapes. The
# check's forge evidence is kept in HOSTILE_EVIDENCE (the usage-error run at the
# end replaces $output).
hostile_repo_case() {
  local rlo c1 esc weird r
  rlo="$(printf '\342\200\256')"; c1="$(printf '\302\233')"; esc="$(printf '\033')"
  weird="r${rlo}x${c1}31m${esc}[2Ky"
  r="$1/$weird"
  mkdir -p "$1"
  cp -R "$REPO" "$r"
  printf 'FORGE_PLATFORM=github\nFORGE_K%sEY%s2J%s]0;owned=1\n' "$rlo" "$c1" "$esc" >"$r/forge.env"
  three_clean
  run --separate-stderr bash "$PROMOTE" --board "$FAKE_PORT_PATH" --repo "$r"
  echo "status=$status evidence=$(field '.criteria[1].evidence')"; printf '%s\n' "$stderr" | od -c | head -20
  [ "$status" -eq 3 ]
  [ "$(statuses)" = "pass,fail,pass,pass" ]
  # The evidence still names the problem; only the bytes were made inert.
  doc_has <(printf '%s' "$(field '.criteria[1].evidence')") "sets unknown key" || false
  ascii_inert "$output" || false
  ascii_inert "$stderr" || false
  nocontrol "$stderr" || false
  HOSTILE_EVIDENCE="$(field '.criteria[1].evidence')"
  # The human table on stderr reads as written: the heading and the evidence
  # words intact (reviewer follow-up: flat() once blanked them), and the ESC in
  # the repo path replaced by a SPACE - flat()'s doing, since say() alone would
  # delete it - while each byte of RLO and CSI is a '?'.
  doc_has <(printf '%s' "$stderr") \
    "governance-promotion: $(cd -P "$1" && pwd -P)/r???x??31m [2Ky: R1 (adopting) -> R2 (governed)" || false
  doc_has <(printf '%s' "$stderr") \
    "| forge-and-queue-provisioned | FAIL | forge.env does not load: line 2 sets unknown key 'FORGE_K???EY??2J]0;owned'. (in /" || false
  doc_has <(printf '%s' "$stderr") \
    "| clean-drains (3) | PASS | 3 consecutive clean drain(s) of component \"widget-service-42\", 3 required" || false

  # The usage-error path prints a caller-supplied path, too.
  run --separate-stderr bash "$PROMOTE" --board "$FAKE_PORT_PATH" --repo "$r/missing${rlo}${c1}${esc}"
  [ "$status" -eq 65 ]
  doc_has <(printf '%s' "$stderr") "--repo is not a directory:" || false
  ascii_inert "$output" || false
  ascii_inert "$stderr" || false
}

@test "REQ-644: a hostile repo path and forge.env key reach neither stdout nor stderr as C1, bidi or escape bytes (security N5)" {
  hostile_repo_case "$BATS_TEST_TMPDIR"
}

@test "REQ-644: under a long path prefix the forge evidence still leads with its reason; only the path is cut" {
  # San() bounds each value at 120 characters. A repo path that came BEFORE the
  # reason pushed "sets unknown key" past the cut, so the outcome depended on
  # how long TMPDIR was. The prefix here is long whatever TMPDIR is.
  local p
  p="$(long_prefix "$BATS_TEST_TMPDIR")"
  [ "${#p}" -ge $((${#BATS_TEST_TMPDIR} + 200)) ]
  hostile_repo_case "$p"
  doc_has <(printf '%s' "$HOSTILE_EVIDENCE") "forge.env does not load: line 2 sets unknown key 'FORGE_K" || false
  doc_has <(printf '%s' "$HOSTILE_EVIDENCE") "(in /" || false

  # The same with a plain key: the key survives whole, the path is what is cut.
  cp -R "$REPO" "$p/plain"
  printf 'FORGE_PLATFORM=github\nFORGE_NOPE=1\n' >"$p/plain/forge.env"
  run --separate-stderr bash "$PROMOTE" --board "$FAKE_PORT_PATH" --repo "$p/plain"
  echo "evidence=$(field '.criteria[1].evidence')"
  [ "$status" -eq 3 ]
  doc_has <(printf '%s' "$(field '.criteria[1].evidence')") "forge.env does not load: line 2 sets unknown key 'FORGE_NOPE'. (in /" || false
  doc_has <(printf '%s' "$(field '.criteria[1].evidence')") "...)" || false
}

# Nested inputs, as printf escapes: removing one inner sequence must not leave
# a new one behind — C1 CSI (\302\233), RLO (\342\200\256), BOM (\357\273\277)
# wrapped around each other, and a 3-deep CSI (reviewer B2, security NEW-2).
NESTED_ESC='\302\302\233\233 \342\200\342\200\256\256 \302\342\200\256\233 \302\357\273\277\233 \302\302\302\233\233\233'

@test "REQ-644: nested C1/bidi/BOM bytes in --repo cannot reassemble on stderr, under LC_ALL=C or UTF-8 (reviewer B2)" {
  local loc e x
  for loc in C en_US.UTF-8; do
    for e in $NESTED_ESC; do
      # shellcheck disable=SC2059  # the escapes ARE the format
      x="$(printf "$e")"
      run --separate-stderr env LC_ALL="$loc" bash "$PROMOTE" --board "$FAKE_PORT_PATH" --repo "nx-$x-end"
      echo "LC_ALL=$loc input=$e status=$status"; printf '%s\n' "$stderr" | od -c | head -5
      [ "$status" -eq 65 ]
      # Positive control: the argument IS printed, its bytes made inert.
      doc_has <(printf '%s' "$stderr") "'nx-" || false
      ascii_inert "$output" || false
      ascii_inert "$stderr" || false
    done
  done
}

@test "REQ-644: nested C1/bidi/BOM bytes in the resolver's stderr cannot reassemble when relayed, under LC_ALL=C or UTF-8 (security NEW-2)" {
  # A resolver beside a copy of the checker that writes every nested input to
  # stderr, one line each, and fails: the relay runs before the exit is read.
  local h="$BATS_TEST_TMPDIR/harness" loc e
  harness_copy "$h"
  { printf '#!/usr/bin/env bash\n'
    for e in $NESTED_ESC; do printf "printf 'relay-%s-end\\\\n' >&2\n" "$e"; done
    printf 'exit 2\n'; } >"$h/scripts/governance-profile.sh"
  for loc in C en_US.UTF-8; do
    run --separate-stderr env LC_ALL="$loc" bash "$h/scripts/governance-promotion.sh" --board "$FAKE_PORT_PATH" --repo "$REPO"
    echo "LC_ALL=$loc status=$status"; printf '%s\n' "$stderr" | od -c | head -12
    [ "$status" -eq 65 ]
    # Positive control: all five lines were relayed (byte-wise, so a line
    # still holding invalid UTF-8 is counted too).
    [ "$(printf '%s\n' "$stderr" | LC_ALL=C grep -c 'relay-.*-end')" -eq 5 ]
    ascii_inert "$output" || false
    ascii_inert "$stderr" || false
  done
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
  harness_copy "$h"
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

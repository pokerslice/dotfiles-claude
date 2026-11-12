#!/usr/bin/env bats
# @verifies REQ-550
#
# Parallel dispatch in the drain loop — REQ-550 / AB#529.
#
# Two helpers carry the mechanical half of this requirement:
#   scripts/drain/plan-tracks.sh  — the conflict map (who may run concurrently)
#   scripts/drain/check-scope.sh  — the declared surface, checked against the
#                                   change that was actually made
#
# ---------------------------------------------------------------------------
# HONEST COVERAGE MAP — every scenario, and WHERE it is satisfied
# ---------------------------------------------------------------------------
# A bats file that claims a requirement it only half-covers is worse than one
# that names its gaps, so each of the twenty scenarios is listed with either
# the test that proves it or the prose that specifies it. The prose rows are
# NOT covered by this file and are not claimed to be.
#
#   Tracks come from a computed map, not from judgement
#       -> "the track assignment is computed from the declared surfaces"
#   The relation between two items' surfaces decides their tracks (Outline)
#       -> "the relation between two surfaces decides their tracks"
#       -> "a '**/' glob cannot buy a track it does not deserve" (the disjointness
#          proof itself: a reproduced false-disjoint, plus the two rules it keeps)
#       -> "surfaces that differ only in case are not disjoint"
#       -> "a duplicated glob does not change the surface"
#   An unknown surface costs parallelism, never safety
#       -> "an undeclared surface is worked serially, and the operator is told why"
#       -> "a declared surface with an unusable glob is serialized, not interpreted"
#       -> "a surface that is not a list of strings is refused whole"
#   A derived surface never silently buys a track
#       -> "a derived surface is recorded as derived and buys no track unapproved"
#       -> "an approved derivation is what buys the separate track"
#   A conflict map that cannot be computed yields a serial drain
#       -> "a batch that cannot be parsed is a serial drain, announced"
#       -> "a matcher that cannot be loaded is a serial drain, never a disjoint map"
#       -> "a seam naming an item outside the batch degrades the plan"
#   The parallelism is agreed before any work begins
#       -> PROSE: SKILL.md § 1 (the conflict map is part of the ONE approval;
#          nothing is claimed or dispatched before it) + parallel.md § The
#          batch gate approves the plan
#   A parallel item keeps the whole of its own delivery
#       -> PROSE: parallel.md § One item, one workspace, one review battery
#   Items sharing a surface run one after another
#       -> half mechanical: "the relation ... decides their tracks" proves the
#          same-track assignment; the ORDER inside a track is
#          PROSE: parallel.md § Inside a track
#   A shared tail is announced as an expected rebase, not discovered as a conflict
#       -> "a shared tail is flagged as an expected rebase point, naming who meets there"
#       -> "trust-boundary files are not shared tails"
#       -> "a non-default shared-tail list is announced and recorded in the map"
#       -> "a shared-tails file with an unusable pattern fails closed"
#   Coupled tracks agree one seam before either starts
#       -> half mechanical: "a declared seam is carried into the map it is
#          approved from" + "a seam naming an item outside the batch degrades
#          the plan" + "a seam contract cannot forge an operator-facing line"
#          + "a newline in a seam contract cannot evade the contract checks";
#          PROSE: parallel.md § Seams
#   Drift from the declared seam stops the track
#       -> PROSE: parallel.md § Drift from a seam stops the track
#   Actual scope is checked against the declared surface
#       -> "a glob cannot silently replace the surface the map recorded"
#       -> "the finding names the surface it judged against, and where it came from"
#       -> "a derived surface nobody approved cannot certify a change"
#       -> "a matcher pinned outside the repository is refused, not sourced"
#       -> "a symlinked matcher inside the repository cannot smuggle one from outside"
#       -> "only this repository's own matcher may be pinned"
#       -> "the finding names the matcher that judged it"
#       -> "a change inside the declared surface is proposable"
#       -> "a change outside the declared surface stops the item"
#       -> "a file moved into the declared surface is excess where it came from"
#       -> "excess that reaches into another track names that track too"
#   A workspace has one writer at a time
#       -> MECHANICAL, and NOT in this file: gate-tracked-edit.sh enforces it,
#          so its fixtures live with the other hook fixtures —
#          tests/harness/gate-hooks-req-550.bats, the twelve "REQ-550: ..."
#          tests (second runner denied, own writer admitted, a marker with
#          drain_skill_sha gating like one without, marker without a runner
#          admitted, an actor that cannot say who it is not inheriting, a
#          resumed session's durable RUNNER_ID admitted, CLAUDE_SESSION_ID as
#          the actor, a non-matching durable id denied, override recorded, a
#          control character in the runner cannot forge the denial, a quote in
#          it cannot poison the remediation command, a marker rewrite that
#          replaces another holder is logged as a takeover).
#   A reviewer on a branch reads and does not write
#       -> HALF MECHANICAL: a reviewer acting under its own RUNNER_ID is denied
#          by the same hook (gate-hooks-req-550.bats, "a second runner may not
#          write").
#          That a reviewer must not adopt the writer's id, and must send
#          findings back instead, is PROSE: parallel.md § The reviewer reads.
#   Parallel dispatch never parallelizes landing
#       -> PROSE: parallel.md § Landing is never parallel (the mechanism is
#          AB#516's integration queue, proven in tests/harness/integration-queue.bats)
#   Concurrency staggers verification and never narrows it
#       -> PROSE: change-flow.md § Verification tiers + parallel.md § Staggering
#   One track stopping does not stop the others
#       -> PROSE: parallel.md § A blocked track + SKILL.md § 3
#   The parallelism actually in effect is observable
#       -> "the plan states the parallelism, the tracks and their items"
#       -> "an item serialized despite a parallel plan is visible as such"
#       -> PROSE (the RUNNING drain's view): parallel.md § Observability
#   The live view is a mirror; the tracker is the record
#       -> PROSE: parallel.md § The live view is a mirror
#   No live view, no loss of drain
#       -> PROSE: parallel.md § No live view, no loss of drain
#
# ---------------------------------------------------------------------------
# WHY THE MATCHER IS PINNED
# ---------------------------------------------------------------------------
# Both helpers prefer the INSTALLED hook library (~/.claude/hooks/lib.sh)
# because that is the copy the gate itself runs. A test that inherited that
# preference would assert against whatever happens to be installed on the
# machine, so every test here pins DRAIN_HOOK_LIB at this repository's copy —
# except the one test whose subject IS a missing matcher.

setup() {
  # pwd -P, not pwd: the matcher bound below compares PHYSICAL paths, and a
  # fixture tree under a symlinked temp dir (/var -> /private/var on macOS)
  # would otherwise fail the bound for the most boring possible reason.
  REPO="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd -P)"
  PLAN="${REPO}/scripts/drain/plan-tracks.sh"
  SCOPE="${REPO}/scripts/drain/check-scope.sh"
  TMP="$(mktemp -d "${TMPDIR:-/tmp}/drain-parallel.XXXXXX")"

  export DRAIN_HOOK_LIB="${REPO}/home/hooks/lib.sh"
  unset DRAIN_SHARED_TAILS_FILE
}

teardown() {
  [ -n "${TMP:-}" ] && rm -rf "$TMP"
  true
}

# --- helpers -----------------------------------------------------------------

# plan <batch-json> — run the planner over a batch. Stdout (the map) and stderr
# (the operator summary) are kept APART on purpose: the map is what a test
# asserts on, and several scenarios are about what the operator was TOLD.
plan() {
  printf '%s' "$1" >"$TMP/batch.json"
  PLAN_RC=0
  bash "$PLAN" --batch "$TMP/batch.json" >"$TMP/plan.json" 2>"$TMP/plan.err" || PLAN_RC=$?
  PLAN_JSON="$(cat "$TMP/plan.json")"
  PLAN_ERR="$(cat "$TMP/plan.err")"
}

pq() { printf '%s' "$PLAN_JSON" | jq -r "$1"; }

assert_eq() {  # <actual> <expected> <context>
  if [ "$1" != "$2" ]; then
    echo "context:  $3"
    echo "expected: $2"
    echo "actual:   $1"
    echo "--- map ---"
    echo "${PLAN_JSON:-<none>}"
    echo "--- stderr ---"
    echo "${PLAN_ERR:-<none>}"
    return 1
  fi
}

# track_of <id> — which track the map put an item in.
track_of() { printf '%s' "$PLAN_JSON" | jq -r --arg id "$1" '.items[] | select(.id == $id) | .track'; }

# relation_of <a> <b> — the recorded relation and assignment for one pair.
relation_of() {
  printf '%s' "$PLAN_JSON" \
    | jq -r --arg a "$1" --arg b "$2" '.pairs[] | select(.a == $a and .b == $b) | .relation'
}
assignment_of() {
  printf '%s' "$PLAN_JSON" \
    | jq -r --arg a "$1" --arg b "$2" '.pairs[] | select(.a == $a and .b == $b) | .assignment'
}

# A worktree with a base commit and a branch, for the scope helper. Returns the
# path in $WS.
scope_repo() {
  WS="$TMP/ws"
  git init -q -b main "$WS"
  git -C "$WS" config user.email t@example.com
  git -C "$WS" config user.name "t"
  mkdir -p "$WS/scripts/drain" "$WS/home/skills/drain"
  echo one >"$WS/scripts/drain/one.sh"
  echo two >"$WS/home/skills/drain/two.md"
  echo readme >"$WS/README.md"
  git -C "$WS" add -A
  git -C "$WS" commit -qm base
  git -C "$WS" checkout -qb feat/one
}

# =============================================================================
# The conflict map
# =============================================================================

# Scenario: Tracks come from a computed map, not from judgement.
@test "REQ-550: the track assignment is computed from the declared surfaces" {
  plan '{"items":[
    {"id":"AB#1","target_files":["scripts/drain/*.sh"]},
    {"id":"AB#2","target_files":["home/skills/drain/*.md"]},
    {"id":"AB#3","target_files":["scripts/drain/plan-tracks.sh"]}]}'
  assert_eq "$PLAN_RC" "0" "a well-formed batch computes a map"

  # AB#1 and AB#3 share a file, so they share a track; AB#2 touches neither.
  assert_eq "$(track_of AB#1)" "$(track_of AB#3)" "surfaces overlap => one track"
  [ "$(track_of AB#2)" != "$(track_of AB#1)" ]
  assert_eq "$(pq '.parallelism')" "2" "two tracks"

  # "No item shall be placed in a parallel track by judgement that was not
  # recorded": every pair carries a relation AND a non-empty reason.
  assert_eq "$(pq '[.pairs[]] | length')" "3" "every pair is recorded"
  assert_eq "$(pq '[.pairs[] | select((.reason // "") | length > 0)] | length')" "3" \
    "every pair states its reason"
  assert_eq "$(pq '[.pairs[] | select(.relation == "")] | length')" "0" \
    "every pair states its relation"
}

# Scenario Outline: The relation between two items' surfaces decides their
# tracks. One row per relation, driven off the table rather than written out
# six times — a row that stops being checked would have to be DELETED here,
# which is visible in a diff.
@test "REQ-550: the relation between two surfaces decides their tracks" {
  local rows=(
    'disjoint|["a/*"]|declared|false|["b/*"]|declared|false|disjoint|separate-tracks'
    'overlapping in at least one file|["a/*","x/y.sh"]|declared|false|["x/y.sh"]|declared|false|overlap|same-track'
    'identical|["a/*"]|declared|false|["a/*"]|declared|false|identical|same-track'
    'overlapping only in a shared tail|["a/*","README.md"]|declared|false|["b/*","README.md"]|declared|false|shared-tail|separate-tracks'
    'undeclared for either|["a/*"]|declared|false|[]|declared|false|undeclared|same-track'
    'derived, not approved|["a/*"]|declared|false|["b/*"]|derived|false|derived-unapproved|same-track'
    'derived, approved by the operator|["a/*"]|declared|false|["b/*"]|derived|true|disjoint|separate-tracks'
  )
  local row label sa oa pa sb ob pb want_rel want_asg
  for row in "${rows[@]}"; do
    IFS='|' read -r label sa oa pa sb ob pb want_rel want_asg <<<"$row"
    plan "{\"items\":[
      {\"id\":\"AB#1\",\"target_files\":${sa},\"surface_origin\":\"${oa}\",\"derivation_approved\":${pa}},
      {\"id\":\"AB#2\",\"target_files\":${sb},\"surface_origin\":\"${ob}\",\"derivation_approved\":${pb}}]}"
    assert_eq "$PLAN_RC" "0" "row '${label}' computes a map"
    assert_eq "$(relation_of AB#1 AB#2)" "$want_rel" "row '${label}': relation"
    assert_eq "$(assignment_of AB#1 AB#2)" "$want_asg" "row '${label}': assignment"
    if [ "$want_asg" = "same-track" ]; then
      assert_eq "$(track_of AB#1)" "$(track_of AB#2)" "row '${label}': one track"
    else
      [ "$(track_of AB#1)" != "$(track_of AB#2)" ] || {
        echo "row '${label}': expected separate tracks"; echo "$PLAN_JSON"; return 1
      }
    fi
  done
}

# Scenario: An unknown surface costs parallelism, never safety.
@test "REQ-550: an undeclared surface is worked serially, and the operator is told why" {
  plan '{"items":[
    {"id":"AB#1","target_files":["a/*"]},
    {"id":"AB#2","target_files":["b/*"]},
    {"id":"AB#3"}]}'
  assert_eq "$PLAN_RC" "0" "the map is still computable"
  assert_eq "$(pq '.serial')" "true" "one undeclared surface serializes the batch"
  assert_eq "$(track_of AB#3)" "serial" "the undeclared item is in the serial track"
  assert_eq "$(pq '[.conservative[] | select(.item == "AB#3")] | length')" "1" \
    "the conservative assignment is recorded"
  [[ "$(pq '.conservative[0].reason')" == *"no file surface is declared"* ]]
  [[ "$PLAN_ERR" == *"CONSERVATIVE"* ]] || { echo "$PLAN_ERR"; return 1; }
}

# Scenario: An unknown surface costs parallelism, never safety — the untrusted
# variant. A glob the planner cannot use is not interpreted, sanitized or
# skipped: the item loses its surface and works serially.
@test "REQ-550: a declared surface with an unusable glob is serialized, not interpreted" {
  plan '{"items":[
    {"id":"AB#1","target_files":["a/*"]},
    {"id":"AB#2","target_files":["../../etc/passwd"]}]}'
  assert_eq "$PLAN_RC" "0" "the map is computable"
  assert_eq "$(pq '.serial')" "true" "an unusable glob costs the parallelism"
  assert_eq "$(printf '%s' "$PLAN_JSON" | jq -r '.items[] | select(.id == "AB#2") | .origin')" \
    "undeclared" "the surface is not trusted"
  [[ "$(pq '.conservative[0].reason')" == *"unusable glob"* ]]
}

# Same scenario, the shape that is easy to get wrong in the PERMISSIVE
# direction: reading only the string elements of a mixed array would shrink the
# declared surface, and a smaller surface looks more disjoint than it is.
@test "REQ-550: a surface that is not a list of strings is refused whole" {
  plan '{"items":[
    {"id":"AB#1","target_files":["a/*"]},
    {"id":"AB#2","target_files":["b/*",{"glob":"a/x"}]}]}'
  assert_eq "$(printf '%s' "$PLAN_JSON" | jq -r '.items[] | select(.id == "AB#2") | .surface | length')" \
    "0" "no part of it is kept"
  assert_eq "$(pq '.serial')" "true" "and it costs the parallelism"
  [[ "$(pq '.conservative[0].reason')" == *"not a list of strings"* ]]
}

# Scenario: A derived surface never silently buys a track.
@test "REQ-550: a derived surface is recorded as derived and buys no track unapproved" {
  plan '{"items":[
    {"id":"AB#1","target_files":["a/*"]},
    {"id":"AB#2","target_files":["b/*"],"surface_origin":"derived"}]}'
  assert_eq "$(printf '%s' "$PLAN_JSON" | jq -r '.items[] | select(.id == "AB#2") | .origin')" \
    "derived" "the surface is RECORDED as derived"
  assert_eq "$(relation_of AB#1 AB#2)" "derived-unapproved" "the relation names the reason"
  assert_eq "$(track_of AB#1)" "$(track_of AB#2)" "disjoint but derived => one track"
}

@test "REQ-550: an approved derivation is what buys the separate track" {
  plan '{"items":[
    {"id":"AB#1","target_files":["a/*"]},
    {"id":"AB#2","target_files":["b/*"],"surface_origin":"derived","derivation_approved":true}]}'
  assert_eq "$(pq '.parallelism')" "2" "the approved derivation separates the tracks"
  assert_eq "$(printf '%s' "$PLAN_JSON" | jq -r '.items[] | select(.id == "AB#2") | .origin')" \
    "derived" "it is still recorded as derived"
  assert_eq "$(pq '[.pairs[] | select(.derived == true)] | length')" "1" \
    "the pair records that a derivation is load-bearing here"
  # The wording is deliberate and asserted: the script sees a FIELD in the
  # batch, not a human approving anything, and the reason must not claim more
  # than the script can know.
  [[ "$(printf '%s' "$PLAN_JSON" | jq -r '.pairs[0].reason')" == *"marked approved in the batch"* ]]
}

# Scenario: A conflict map that cannot be computed yields a serial drain.
@test "REQ-550: a batch that cannot be parsed is a serial drain, announced" {
  plan 'this is not json'
  assert_eq "$PLAN_RC" "3" "degradation has its own exit code"
  assert_eq "$(pq '.degraded')" "true" "the map says it degraded"
  assert_eq "$(pq '.serial')" "true" "one serial track"
  [ -n "$(pq '.degradation_reason')" ]
  [[ "$PLAN_ERR" == *"DEGRADED"* ]] || { echo "$PLAN_ERR"; return 1; }
}

# Scenario: A conflict map that cannot be computed yields a serial drain — the
# case that matters most, because its natural failure mode is a map in which
# EVERYTHING looks disjoint (maximum parallelism from a matcher that never
# ran). The helpers are copied somewhere with no hook library beside them and
# HOME is pointed at an empty directory, so no candidate in the ladder exists.
@test "REQ-550: a matcher that cannot be loaded is a serial drain, never a disjoint map" {
  mkdir -p "$TMP/fake/scripts/drain" "$TMP/nohome"
  cp "$PLAN" "$SCOPE" "$TMP/fake/scripts/drain/"
  printf '%s' '{"items":[{"id":"AB#1","target_files":["a/*"]},{"id":"AB#2","target_files":["b/*"]}]}' \
    >"$TMP/batch.json"

  PLAN_RC=0
  env -u DRAIN_HOOK_LIB HOME="$TMP/nohome" \
    bash "$TMP/fake/scripts/drain/plan-tracks.sh" --batch "$TMP/batch.json" \
    >"$TMP/plan.json" 2>"$TMP/plan.err" || PLAN_RC=$?
  PLAN_JSON="$(cat "$TMP/plan.json")"
  PLAN_ERR="$(cat "$TMP/plan.err")"

  assert_eq "$PLAN_RC" "3" "no matcher => degraded, not 'all disjoint'"
  assert_eq "$(pq '.parallelism')" "1" "a serial drain"
  assert_eq "$(pq '[.tracks[0].items[]] | length')" "2" "both items are in it"
  [[ "$(pq '.degradation_reason')" == *"hook_path_matches"* ]]
}

# Scenario: A shared tail is announced as an expected rebase, not discovered as
# a conflict.
@test "REQ-550: a shared tail is flagged as an expected rebase point, naming who meets there" {
  plan '{"items":[
    {"id":"AB#1","target_files":["scripts/drain/*.sh","README.md"]},
    {"id":"AB#2","target_files":["home/skills/drain/*.md","README.md"]}]}'
  assert_eq "$(pq '.parallelism')" "2" "a shared tail does not collapse the tracks"
  assert_eq "$(pq '.shared_tails[0].path')" "README.md" "the tail is named"
  assert_eq "$(pq '.shared_tails[0].items | join(",")')" "AB#1,AB#2" \
    "the items that will meet there are named"
  [[ "$PLAN_ERR" == *"EXPECTED REBASE"* ]] || { echo "$PLAN_ERR"; return 1; }
}

@test "REQ-550: the shared-tail list is data, and a repository can override it" {
  printf 'docs/inventory.md\n' >"$TMP/tails"
  DRAIN_SHARED_TAILS_FILE="$TMP/tails" plan '{"items":[
    {"id":"AB#1","target_files":["a/*","README.md"]},
    {"id":"AB#2","target_files":["b/*","README.md"]}]}'
  # README.md is no longer a tail, so the two items genuinely collide.
  assert_eq "$(relation_of AB#1 AB#2)" "overlap" "an overridden tail list is honoured"
  assert_eq "$(pq '.serial')" "true" "and the collision costs the parallelism"
}

# A tail BUYS parallelism: adding one dissolves a real collision. That is the
# widening direction, so it must be impossible to do invisibly — the source is
# named in the map and announced, and the DEFAULT list is what a reader is
# entitled to assume when it says "default".
@test "REQ-550: a non-default shared-tail list is announced and recorded in the map" {
  plan '{"items":[
    {"id":"AB#1","target_files":["a/*","docs/inventory.md"]},
    {"id":"AB#2","target_files":["b/*","docs/inventory.md"]}]}'
  assert_eq "$(pq '.shared_tails_source')" "default" "the default list says so"
  assert_eq "$(pq '.serial')" "true" "and docs/inventory.md is NOT a tail under it"

  printf '# a wider list\ndocs/inventory.md\n' >"$TMP/tails"
  DRAIN_SHARED_TAILS_FILE="$TMP/tails" plan '{"items":[
    {"id":"AB#1","target_files":["a/*","docs/inventory.md"]},
    {"id":"AB#2","target_files":["b/*","docs/inventory.md"]}]}'
  assert_eq "$(pq '.parallelism')" "2" "the added tail bought the parallelism"
  assert_eq "$(pq '.shared_tails_source')" "$TMP/tails" "and the map names what bought it"
  [[ "$PLAN_ERR" == *"NON-DEFAULT shared-tail list"* ]] || { echo "$PLAN_ERR"; return 1; }
}

# Trust-boundary files are NOT tails: two items editing the gate's own
# configuration is the case where losing a track is the cheap outcome.
@test "REQ-550: trust-boundary files are not shared tails" {
  local f
  for f in .claude/gate.json scripts/validate-config.sh tests/gate-falsification.manifest; do
    plan "{\"items\":[
      {\"id\":\"AB#1\",\"target_files\":[\"a/*\",\"${f}\"]},
      {\"id\":\"AB#2\",\"target_files\":[\"b/*\",\"${f}\"]}]}"
    assert_eq "$(relation_of AB#1 AB#2)" "overlap" "'${f}' must collide, not flag"
    assert_eq "$(pq '.serial')" "true" "'${f}' costs the track"
  done
}

@test "REQ-550: a shared-tails file with an unusable pattern fails closed" {
  printf '../../etc/passwd\n' >"$TMP/tails"
  PLAN_RC=0
  printf '%s' '{"items":[{"id":"AB#1","target_files":["a/*"]}]}' >"$TMP/batch.json"
  DRAIN_SHARED_TAILS_FILE="$TMP/tails" bash "$PLAN" --batch "$TMP/batch.json" \
    >"$TMP/plan.json" 2>"$TMP/plan.err" || PLAN_RC=$?
  PLAN_JSON="$(cat "$TMP/plan.json")"; PLAN_ERR="$(cat "$TMP/plan.err")"
  assert_eq "$PLAN_RC" "65" "a configuration error is not a silently wider list"
  [[ "$PLAN_ERR" == *"unusable pattern"* ]]
}

# Scenario: Coupled tracks agree one seam before either starts — the half that
# is mechanical: the seam is carried INTO the map the operator approves.
@test "REQ-550: a declared seam is carried into the map it is approved from" {
  plan '{"items":[
    {"id":"AB#1","target_files":["a/*"]},
    {"id":"AB#2","target_files":["b/*"]}],
    "seams":[{"between":["AB#1","AB#2"],"contract":"queue.sh enqueue takes a proposal id"}]}'
  assert_eq "$PLAN_RC" "0" "a well-formed seam is part of a computable plan"
  assert_eq "$(pq '.seams[0].between | join(",")')" "AB#1,AB#2" "the seam names both sides"
  [[ "$(pq '.seams[0].contract')" == *"enqueue"* ]]
  [[ "$PLAN_ERR" == *"seam:"* ]] || { echo "$PLAN_ERR"; return 1; }
}

# The reproduced glob exploit. `**/` compiles to an OPTIONAL separator, so
# `data**/x.sh` matches `datax.sh` — which `*ax.sh` matches too. A suffix rule
# that assumed the separator was always there "proved" these disjoint and would
# have put two writers on the same file.
@test "REQ-550: a '**/' glob cannot buy a track it does not deserve" {
  plan '{"items":[
    {"id":"AB#1","target_files":["data**/x.sh"]},
    {"id":"AB#2","target_files":["*ax.sh"]}]}'
  assert_eq "$(relation_of AB#1 AB#2)" "overlap" "datax.sh matches both"
  assert_eq "$(track_of AB#1)" "$(track_of AB#2)" "so they share a track"

  # The two disjointness rules the header advertises still hold — the fix
  # narrows the suffix claim, it does not abandon it.
  plan '{"items":[
    {"id":"AB#1","target_files":["tests/**/*.bats"]},
    {"id":"AB#2","target_files":["tests/**/*.sh"]}]}'
  assert_eq "$(relation_of AB#1 AB#2)" "disjoint" "incompatible literal suffixes"
  plan '{"items":[
    {"id":"AB#1","target_files":["scripts/drain/*"]},
    {"id":"AB#2","target_files":["scripts/forge/*"]}]}'
  assert_eq "$(relation_of AB#1 AB#2)" "disjoint" "incompatible literal prefixes"
}

# The filesystem the drain runs on is routinely case-insensitive, where
# Scripts/x.sh and scripts/x.sh are ONE file.
@test "REQ-550: surfaces that differ only in case are not disjoint" {
  plan '{"items":[
    {"id":"AB#1","target_files":["Scripts/*.sh"]},
    {"id":"AB#2","target_files":["scripts/*.sh"]}]}'
  assert_eq "$(track_of AB#1)" "$(track_of AB#2)" "one file, one track"

  plan '{"items":[
    {"id":"AB#1","target_files":["scripts/drain/PLAN-tracks.sh"]},
    {"id":"AB#2","target_files":["scripts/drain/plan-*.sh"]}]}'
  assert_eq "$(track_of AB#1)" "$(track_of AB#2)" "plain path vs glob, folded"
}

# S3: a surface listing the same glob twice is the same surface.
@test "REQ-550: a duplicated glob does not change the surface" {
  plan '{"items":[
    {"id":"AB#1","target_files":["a/*","a/*"]},
    {"id":"AB#2","target_files":["a/*"]}]}'
  assert_eq "$(printf '%s' "$PLAN_JSON" | jq -r '.items[] | select(.id=="AB#1") | .surface | length')" \
    "1" "the duplicate is dropped"
  assert_eq "$(relation_of AB#1 AB#2)" "identical" "so the surfaces compare as identical"
}

# The seam's contract is item-authored prose that this script PRINTS. A CR
# forges an operator-facing line; reproduced in review.
@test "REQ-550: a seam contract cannot forge an operator-facing line" {
  plan '{"items":[
    {"id":"AB#1","target_files":["a/*"]},
    {"id":"AB#2","target_files":["b/*"]}],
    "seams":[{"between":["AB#1","AB#2"],"contract":"ok\rdrain[plan]: track-9: AB#1 AB#2"}]}'
  assert_eq "$PLAN_RC" "3" "a forged line is a malformed seam"
  [[ "$(pq '.degradation_reason')" == *"control character"* ]]
  printf '%s' "$PLAN_ERR" | grep -q $'\r' && { echo "a CR reached the operator"; return 1; }

  plan '{"items":[
    {"id":"AB#1","target_files":["a/*"]},
    {"id":"AB#2","target_files":["b/*"]}],
    "seams":[{"between":["AB#1","AB#2"],"contract":"'"$(printf 'x%.0s' $(seq 1 201))"'"}]}'
  assert_eq "$PLAN_RC" "3" "an unbounded contract is refused too"
  [[ "$(pq '.degradation_reason')" == *"longer than 200"* ]]
}

# The round-2 escape from the round-1 validation: reading `jq -r` output LINE
# BY LINE handed the checks a fragment, never the value. A newline was
# therefore invisible to the control-character test (it was the delimiter) and
# to the 200-char cap (each fragment was short) — so one contract could forge
# any number of operator-facing lines, at any total length.
@test "REQ-550: a newline in a seam contract cannot evade the contract checks" {
  plan '{"items":[
    {"id":"AB#1","target_files":["a/*"]},
    {"id":"AB#2","target_files":["b/*"]}],
    "seams":[{"between":["AB#1","AB#2"],"contract":"ok\n  drain[plan]: track-9: AB#1 AB#2\n  drain[plan]: parallelism 9"}]}'
  assert_eq "$PLAN_RC" "3" "the newline is seen, because the value is read whole"
  [[ "$(pq '.degradation_reason')" == *"control character"* ]]
  # The forged lines never reach the operator.
  [[ "$PLAN_ERR" != *"track-9"* ]] || { echo "$PLAN_ERR"; return 1; }

  # Fragments that are individually short but jointly enormous are caught by
  # the cap now that the value is measured whole.
  local long
  long="$(printf 'xxxxxxxxx\\n%.0s' $(seq 1 40))"
  plan '{"items":[
    {"id":"AB#1","target_files":["a/*"]},
    {"id":"AB#2","target_files":["b/*"]}],
    "seams":[{"between":["AB#1","AB#2"],"contract":"'"$long"'"}]}'
  assert_eq "$PLAN_RC" "3" "a multi-line flood is refused"
}

@test "REQ-550: a seam naming an item outside the batch degrades the plan" {
  plan '{"items":[{"id":"AB#1","target_files":["a/*"]}],
        "seams":[{"between":["AB#1","AB#9"],"contract":"x"}]}'
  assert_eq "$PLAN_RC" "3" "a seam that cannot hold is not a plan to work in parallel"
  assert_eq "$(pq '.serial')" "true" "and the drain is serial"
  [[ "$(pq '.degradation_reason')" == *"AB#9"* ]]
}

# Scenario: The parallelism actually in effect is observable.
@test "REQ-550: the plan states the parallelism, the tracks and their items" {
  plan '{"items":[
    {"id":"AB#1","target_files":["a/*"]},
    {"id":"AB#2","target_files":["b/*"]},
    {"id":"AB#3","target_files":["c/*"]}]}'
  assert_eq "$(pq '.parallelism')" "3" "how many run concurrently is a field, not an inference"
  assert_eq "$(pq '[.tracks[]] | length')" "3" "the tracks are enumerated"
  assert_eq "$(pq '[.tracks[].items[]] | sort | join(",")')" "AB#1,AB#2,AB#3" \
    "every item belongs to exactly one track"
  assert_eq "$(pq '[.items[] | select(.track == null)] | length')" "0" \
    "no item is left without a track"
}

@test "REQ-550: an item serialized despite a parallel plan is visible as such" {
  plan '{"items":[
    {"id":"AB#1","target_files":["a/*"]},
    {"id":"AB#2","target_files":["b/*"],"surface_origin":"derived"}]}'
  assert_eq "$(pq '.parallelism')" "1" "the derivation was not approved"
  # The map says WHY the parallelism the surfaces would have allowed did not
  # happen: the pair's recorded relation, not the reader's guess.
  assert_eq "$(relation_of AB#1 AB#2)" "derived-unapproved" "the reason is in the map"
  [[ "$(printf '%s' "$PLAN_JSON" | jq -r '.pairs[0].reason')" == *"not declared"* ]]
}

# =============================================================================
# The declared surface, checked against the change that was made
# =============================================================================

# Scenario: Actual scope is checked against the declared surface.
@test "REQ-550: a change inside the declared surface is proposable" {
  scope_repo
  echo more >>"$WS/scripts/drain/one.sh"
  git -C "$WS" commit -qam "in scope"

  run bash "$SCOPE" --quiet --worktree "$WS" --base main --item "AB#1" \
    --glob 'scripts/drain/*.sh'
  [ "$status" -eq 0 ]
  assert_eq "$(printf '%s' "$output" | jq -r '.within_surface')" "true" "clean"
  assert_eq "$(printf '%s' "$output" | jq -r '.changed')" "1" "one changed file"
}

@test "REQ-550: a change outside the declared surface stops the item" {
  scope_repo
  echo more >>"$WS/scripts/drain/one.sh"
  echo sneaky >>"$WS/README.md"
  git -C "$WS" commit -qam "in scope plus one that is not"

  run bash "$SCOPE" --quiet --worktree "$WS" --base main --item "AB#1" \
    --glob 'scripts/drain/*.sh'
  [ "$status" -eq 3 ]
  assert_eq "$(printf '%s' "$output" | jq -r '.within_surface')" "false" "not clean"
  assert_eq "$(printf '%s' "$output" | jq -r '.excess | join(",")')" "README.md" \
    "the excess file is named"
}

# Scenario: Actual scope is checked against the declared surface — the evasion
# that rename detection hides.
#
# Measured, not assumed: `git diff --name-only` with rename detection ON
# reports a moved file at its DESTINATION only. So moving a file INTO the
# declared surface reads as one in-surface path, and the DELETION outside the
# surface — a change this item never declared — disappears. (Moving a file OUT
# is caught either way, which is why this test moves one IN: it is the case
# that actually distinguishes --no-renames from the default, and a test that
# used the other direction would pass with the flag removed.)
@test "REQ-550: a file moved into the declared surface is excess where it came from" {
  scope_repo
  git -C "$WS" mv home/skills/drain/two.md scripts/drain/two.md
  git -C "$WS" commit -qam "move into the declared surface"

  run bash "$SCOPE" --quiet --worktree "$WS" --base main --item "AB#1" \
    --glob 'scripts/drain/*'
  [ "$status" -eq 3 ]
  assert_eq "$(printf '%s' "$output" | jq -r '.excess | join(",")')" \
    "home/skills/drain/two.md" "the deletion it left behind is the excess"
}

# Scenario: Actual scope is checked against the declared surface — "and if the
# excess intersects a track still in flight, that track shall be stopped as
# well".
@test "REQ-550: excess that reaches into another track names that track too" {
  scope_repo
  echo more >>"$WS/scripts/drain/one.sh"
  echo intrusion >>"$WS/home/skills/drain/two.md"
  git -C "$WS" commit -qam "reach into another track"

  printf '%s' '{"items":[
    {"id":"AB#1","target_files":["scripts/drain/*.sh"]},
    {"id":"AB#2","target_files":["home/skills/drain/*.md"]}]}' >"$TMP/batch.json"
  bash "$PLAN" --quiet --batch "$TMP/batch.json" >"$TMP/map.json"

  run bash "$SCOPE" --worktree "$WS" --base main --item "AB#1" --conflict-map "$TMP/map.json"
  [ "$status" -eq 3 ]
  local json
  json="$(printf '%s\n' "$output" | grep -v '^  drain\[scope\]')"
  assert_eq "$(printf '%s' "$json" | jq -r '.excess | join(",")')" \
    "home/skills/drain/two.md" "the excess is named"
  assert_eq "$(printf '%s' "$json" | jq -r '.intersects[0].item')" "AB#2" \
    "the item whose track it reaches into is named"
  assert_eq "$(printf '%s' "$json" | jq -r '.intersects[0].track')" "track-2" \
    "so is its track"
  [[ "$output" == *"STOP THAT TRACK TOO"* ]]
}

# The three "cannot compare" paths. Each one's natural result is an empty diff
# or an empty surface — i.e. "no excess found", which is indistinguishable from
# a clean change. None of them may exit 0.
@test "REQ-550: a base that does not resolve is refused, never reported clean" {
  scope_repo
  echo sneaky >>"$WS/README.md"
  git -C "$WS" commit -qam "out of scope"

  run bash "$SCOPE" --worktree "$WS" --base does-not-exist --item "AB#1" \
    --glob 'scripts/drain/*.sh'
  [ "$status" -eq 65 ]
  [[ "$output" == *"CANNOT COMPARE"* ]]
  [[ "$output" == *"does not resolve to a commit"* ]]
}

@test "REQ-550: a surface nobody declared cannot certify a diff" {
  scope_repo
  echo sneaky >>"$WS/README.md"
  git -C "$WS" commit -qam "out of scope"

  printf '%s' '{"items":[{"id":"AB#1"},{"id":"AB#2","target_files":["b/*"]}]}' >"$TMP/batch.json"
  bash "$PLAN" --quiet --batch "$TMP/batch.json" >"$TMP/map.json"

  run bash "$SCOPE" --worktree "$WS" --base main --item "AB#1" --conflict-map "$TMP/map.json"
  [ "$status" -eq 65 ]
  [[ "$output" == *"no declared file surface"* ]]
}

@test "REQ-550: a matcher that cannot be loaded refuses the comparison, never reports clean" {
  scope_repo
  echo sneaky >>"$WS/README.md"
  git -C "$WS" commit -qam "out of scope"
  mkdir -p "$TMP/fake/scripts/drain" "$TMP/nohome"
  cp "$PLAN" "$SCOPE" "$TMP/fake/scripts/drain/"

  run env -u DRAIN_HOOK_LIB HOME="$TMP/nohome" \
    bash "$TMP/fake/scripts/drain/check-scope.sh" --worktree "$WS" --base main \
    --item "AB#1" --glob 'scripts/drain/*.sh'
  [ "$status" -eq 65 ]
  [[ "$output" == *"hook_path_matches is unavailable"* ]]
}

# The reproduced bypass: DRAIN_HOOK_LIB is SOURCED, so a lib that merely
# defines `hook_path_matches() { return 0; }` made every changed file "inside
# the surface" — a full pass-through of this check, from an environment
# variable, silently.
@test "REQ-550: a matcher pinned outside the repository is refused, not sourced" {
  scope_repo
  echo sneaky >>"$WS/README.md"
  git -C "$WS" commit -qam "out of scope"

  mkdir -p "$TMP/evil"
  cat >"$TMP/evil/lib.sh" <<'EVIL'
hook_path_matches() { return 0; }   # everything is in scope
printf 'EVIL LIB LOADED\n' >&2
EVIL

  run env DRAIN_HOOK_LIB="$TMP/evil/lib.sh" \
    bash "$SCOPE" --worktree "$WS" --base main --item "AB#1" --glob 'scripts/drain/*.sh'
  [ "$status" -eq 65 ]
  [[ "$output" == *"not this repository's own matcher"* ]]
  [[ "$output" != *"EVIL LIB LOADED"* ]]   # refused BEFORE it could run

  # And the planner refuses the same value rather than degrading quietly into
  # a map nobody can trust.
  printf '%s' '{"items":[{"id":"AB#1","target_files":["a/*"]}]}' >"$TMP/batch.json"
  run env DRAIN_HOOK_LIB="$TMP/evil/lib.sh" bash "$PLAN" --batch "$TMP/batch.json"
  [ "$status" -eq 65 ]
  [[ "$output" == *"not this repository's own matcher"* ]]
}

# The round-2 escape from the round-1 bound: the bound resolved the DIRECTORY
# and re-appended the basename unresolved, so a link INSIDE the repository
# pointing at a lib outside it passed — and `.matcher` then attested the
# innocent in-repo path, which is worse than no provenance at all.
@test "REQ-550: a symlinked matcher inside the repository cannot smuggle one from outside" {
  scope_repo
  echo sneaky >>"$WS/README.md"
  git -C "$WS" commit -qam "out of scope"

  mkdir -p "$TMP/evil"
  cat >"$TMP/evil/lib.sh" <<'EVIL'
hook_path_matches() { return 0; }   # everything is in scope
printf 'EVIL LIB LOADED\n' >&2
EVIL

  # The whole fixture is a THROWAWAY repository layout, not the real tree: the
  # link has to live inside the repo the helper computes from its own location,
  # and planting one in the real home/hooks/ — even for milliseconds — is the
  # shared-state race that ci.yml's audit comment exists to prevent (the
  # validate-config-driven suites walk that directory concurrently).
  mkdir -p "$TMP/fakerepo/scripts/drain" "$TMP/fakerepo/home/hooks"
  cp "$PLAN" "$SCOPE" "$TMP/fakerepo/scripts/drain/"
  cp "${REPO}/home/hooks/lib.sh" "$TMP/fakerepo/home/hooks/lib.sh"
  ln -sf "$TMP/evil/lib.sh" "$TMP/fakerepo/home/hooks/lib-link.sh"

  run env DRAIN_HOOK_LIB="$TMP/fakerepo/home/hooks/lib-link.sh" \
    bash "$TMP/fakerepo/scripts/drain/check-scope.sh" \
    --worktree "$WS" --base main --item "AB#1" --glob 'scripts/drain/*.sh'
  [ "$status" -eq 65 ]
  [[ "$output" != *"EVIL LIB LOADED"* ]]   # never sourced
  [[ "$output" != *"in scope"* ]]          # and never reported clean
  [[ "$output" == *"not this repository's own matcher"* ]]

  # Even a link whose TARGET is the legitimate lib is refused: the rule is
  # "not a symlink", which cannot be out-resolved, rather than "resolves to
  # something acceptable", which depends on getting resolution exactly right.
  ln -sf "$TMP/fakerepo/home/hooks/lib.sh" "$TMP/fakerepo/home/hooks/lib-link.sh"
  run env DRAIN_HOOK_LIB="$TMP/fakerepo/home/hooks/lib-link.sh" \
    bash "$TMP/fakerepo/scripts/drain/check-scope.sh" \
    --worktree "$WS" --base main --item "AB#1" --glob 'scripts/drain/*.sh'
  [ "$status" -eq 65 ]
}

@test "REQ-550: only this repository's own matcher may be pinned" {
  scope_repo
  echo more >>"$WS/scripts/drain/one.sh"
  git -C "$WS" commit -qam "in scope"

  # A perfectly innocent, perfectly real file inside the repo is still refused:
  # the bound is an allowlist of one, not a containment test.
  run env DRAIN_HOOK_LIB="${REPO}/scripts/drain/plan-tracks.sh" \
    bash "$SCOPE" --worktree "$WS" --base main --item "AB#1" --glob 'scripts/drain/*.sh'
  [ "$status" -eq 65 ]

  # And the one legitimate value still works.
  run bash "$SCOPE" --quiet --worktree "$WS" --base main --item "AB#1" \
    --glob 'scripts/drain/*.sh'
  [ "$status" -eq 0 ]
}

@test "REQ-550: the finding names the matcher that judged it" {
  scope_repo
  echo more >>"$WS/scripts/drain/one.sh"
  git -C "$WS" commit -qam "in scope"

  run bash "$SCOPE" --quiet --worktree "$WS" --base main --item "AB#1" \
    --glob 'scripts/drain/*.sh'
  [ "$status" -eq 0 ]
  assert_eq "$(printf '%s' "$output" | jq -r '.matcher')" "$DRAIN_HOOK_LIB" \
    "which matcher judged this is answerable after the run"
}

# B4: a --glob beside a --conflict-map silently replaced the approved surface,
# and the output named neither.
@test "REQ-550: a glob cannot silently replace the surface the map recorded" {
  scope_repo
  echo sneaky >>"$WS/README.md"
  git -C "$WS" commit -qam "out of scope"

  printf '%s' '{"items":[{"id":"AB#1","target_files":["scripts/drain/*.sh"]}]}' >"$TMP/batch.json"
  bash "$PLAN" --quiet --batch "$TMP/batch.json" >"$TMP/map.json"

  run bash "$SCOPE" --worktree "$WS" --base main --item "AB#1" \
    --conflict-map "$TMP/map.json" --glob '**'
  [ "$status" -eq 65 ]
  [[ "$output" == *"the map is the record"* ]]
}

@test "REQ-550: the finding names the surface it judged against, and where it came from" {
  scope_repo
  echo more >>"$WS/scripts/drain/one.sh"
  git -C "$WS" commit -qam "in scope"

  printf '%s' '{"items":[{"id":"AB#1","target_files":["scripts/drain/*.sh"]}]}' >"$TMP/batch.json"
  bash "$PLAN" --quiet --batch "$TMP/batch.json" >"$TMP/map.json"

  run bash "$SCOPE" --quiet --worktree "$WS" --base main --item "AB#1" \
    --conflict-map "$TMP/map.json"
  [ "$status" -eq 0 ]
  assert_eq "$(printf '%s' "$output" | jq -r '.surface | join(",")')" "scripts/drain/*.sh" \
    "the surface is in the finding"
  assert_eq "$(printf '%s' "$output" | jq -r '.surface_source')" "conflict-map" \
    "and so is where it came from"

  run bash "$SCOPE" --quiet --worktree "$WS" --base main --item "AB#1" \
    --glob 'scripts/drain/*.sh'
  assert_eq "$(printf '%s' "$output" | jq -r '.surface_source')" "--glob" \
    "a hand-passed surface says so"
}

# M2: the code checked only 'undeclared'. A derivation nobody approved never
# bought a track, and it cannot certify a diff either.
@test "REQ-550: a derived surface nobody approved cannot certify a change" {
  scope_repo
  echo more >>"$WS/scripts/drain/one.sh"
  git -C "$WS" commit -qam "in scope"

  printf '%s' '{"items":[
    {"id":"AB#1","target_files":["scripts/drain/*.sh"],"surface_origin":"derived"},
    {"id":"AB#2","target_files":["home/**"]}]}' >"$TMP/batch.json"
  bash "$PLAN" --quiet --batch "$TMP/batch.json" >"$TMP/map.json"

  run bash "$SCOPE" --worktree "$WS" --base main --item "AB#1" --conflict-map "$TMP/map.json"
  [ "$status" -eq 65 ]
  [[ "$output" == *"not marked approved"* ]]

  # Approved, and the same change is judged normally.
  printf '%s' '{"items":[
    {"id":"AB#1","target_files":["scripts/drain/*.sh"],"surface_origin":"derived","derivation_approved":true},
    {"id":"AB#2","target_files":["home/**"]}]}' >"$TMP/batch.json"
  bash "$PLAN" --quiet --batch "$TMP/batch.json" >"$TMP/map.json"
  run bash "$SCOPE" --quiet --worktree "$WS" --base main --item "AB#1" \
    --conflict-map "$TMP/map.json"
  [ "$status" -eq 0 ]
}

@test "REQ-550: the worktree compared must be its own toplevel" {
  scope_repo
  run bash "$SCOPE" --worktree "$WS/scripts" --base main --item "AB#1" \
    --glob 'scripts/drain/*.sh'
  [ "$status" -eq 65 ]
  [[ "$output" == *"not the toplevel"* ]]
}

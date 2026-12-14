#!/usr/bin/env bats
#
# @verifies REQ-1034
# REQ-1034 — onboarding makes the Operator CHOOSE the governance rung: every rung
#   is offered with its consequences, the fresh-onboarding rung is the proposal,
#   the choice is declared and recorded (rung, who, when), no choice declares
#   nothing, re-onboarding never changes the rung silently, and a lower rung is
#   not reached through onboarding.
# Under test: home/skills/onboard-project/SKILL.md — the Operator-facing procedure
#   the onboarding agent follows. The governance-posture section is everything
#   from "The governance profile" up to the next "## " step heading.
# Actor: the Operator; task: Onboard the project; questions: the rungs offered,
#   the declared posture, the recorded choice.
#
# The REQ-1034 scenarios end to end: the skill's prose, then record.sh's
# check, set-rung and show against a throwaway target repository.
#
# One of the tests/requirements/req-1034-*.bats files (AB#1099 split the one
# req-1034.bats by area so the bar's --jobs pool runs them in parallel). The
# setup, the target-repository helpers and every helper more than one file uses
# are in tests/lib/req-1034.bash.

load '../lib/req-1034'

# @verifies REQ-1034
@test "REQ-1034: The rungs are offered with their consequences - every rung is offered to the Operator" {
  [ -f "$SKILL" ]
  has 'offer'
  has 'ungated'
  has 'adopting'
  has 'governed'
  has 'regulated'
  sentence 'Offer every rung, ungated included, with what the project signs up for on each'
}

# @verifies REQ-1034
@test "REQ-1034: The rungs are offered with their consequences - each states what the project signs up for, ungated included" {
  # The table covers R1-R3; the ungated rung must be offered in the same breath,
  # not only explained away as "not a profile you write".
  has 'offer[^.]*(ungated|R0)|(ungated|R0)[^.]*offer'
  has 'signing up for|signs up for'
  run has 'R0 is not a profile you write'
  [ "$status" -ne 0 ]
  # Each rung's own row states its consequence — the header alone is not that.
  row R0 ungated
  row R1 adopting
  row R2 governed
  row R3 regulated
}

# @verifies REQ-1034
@test "REQ-1034: The rungs are offered with their consequences - the fresh-onboarding rung is the one proposed" {
  has 'propos'
  has 'adopting[^.]*(propos|default)|(propos|default)[^.]*adopting'
  has 'propos[^.]*(fresh|default)|fresh[^.]*propos'
  sentence 'Propose `adopting`, the fresh-onboarding default, and STOP for the Operator.s answer'
}

# @verifies REQ-1034
@test "REQ-1034: The Operator's choice becomes the declared rung and is recorded - ungated" {
  has 'ungated[^.]*(no .?governance|declare|record)'
  has 'chose|chosen|choice'
  has 'who[^.]*when|when[^.]*who|chosen by'
  # Anchored to the declare step's own sentence for ungated, and the record step.
  sentence 'Declare the chosen rung\.\*\* For `ungated`, write no `gate\.json`, so no protected path and no governance key — the record alone says the Operator chose it'
  sentence 'Record it, as part of the same edit\.\*\* The record names the rung, who chose it and when'
}

# @verifies REQ-1034
@test "REQ-1034: The Operator's choice becomes the declared rung and is recorded - the fresh-onboarding rung" {
  has 'governance.{0,12}adopting'
  has 'record[^.]*(rung|choice)|(rung|choice)[^.]*record'
  has 'who[^.]*when|when[^.]*who|chosen by'
  sentence 'For `adopting`, write `"governance": "adopting"` as `templates/gate\.json\.example` ships it'
}

# @verifies REQ-1034
@test "REQ-1034: The Operator's choice becomes the declared rung and is recorded - a higher rung" {
  has 'governed|regulated'
  has 'record[^.]*(rung|choice)|(rung|choice)[^.]*record'
  has 'name[sd]? the rung'
  has 'who[^.]*when|when[^.]*who|chosen by'
  sentence 'For `governed` or `regulated`, write that profile together with the `landing` override below'
  sentence '\{ "governance": "governed", "dials": \{ "landing": "pr-ci" \} \}'
}

# @verifies REQ-1034
@test "REQ-1034: Nothing is declared without a choice - no posture is written and onboarding reports it undecided" {
  has 'no choice|not chosen|without a choice|declin'
  has 'undecided'
  has 'not write|never write|no .?governance'
  # Both Thens in the no-choice step's own sentence, and the answer rule.
  sentence 'If the Operator makes no choice — declines, defers, or answers with something that is not a rung — write no `governance` key and run no record script, and report the governance posture as \*\*undecided\*\* in the onboarding summary'
  sentence 'A non-interactive run \(headless, `--auto`, scheduled\) cannot get an answer, so it chooses nothing and reports the posture as \*\*undecided\*\*'
}

# @verifies REQ-1034
@test "REQ-1034: Onboarding again does not change the rung silently - the recorded rung is shown and kept" {
  has 're-?onboard|onboard(ing|s)? (the project )?again|already (has a )?recorded'
  has 'show[^.]*recorded|recorded[^.]*shown'
  has 'unchanged'
  sentence 'When onboarding a project again, show the recorded rung, who chose it and when, and the declared posture'
  sentence 'The rung stays unchanged unless the Operator chooses another; choosing the recorded one again rewrites nothing'
}

# @verifies REQ-1034
@test "REQ-1034: A lower rung is not reached through onboarding - the lowering rule governs and the declaration stays" {
  has 'lower(ing)? (a|the)? ?rung|demot'
  has 'unchanged until|stays? (as|at)|remains'
  has 'not (applied|written|reached)|never[^.]*lower'
  sentence 'The floor is the higher of the recorded rung and what the declaration already holds'
  sentence 'refuse a rung below it \(exit 3\) before anything else, even when that rung is the one recorded'
  sentence 'The declared posture and the record stay unchanged until the rule for lowering a rung is met'
}

# @verifies REQ-1034
@test "REQ-1034: The rungs are offered with their consequences - the script's vocabulary is every rung, ungated lowest" {
  rec rungs
  [ "$status" -eq 0 ]
  [ "$(cut -f1 <<<"$output" | tr '\n' ' ')" = "ungated adopting governed regulated " ]
  [ "$(grep -c . <<<"$output")" -eq 4 ]
  [ "$(sed -n 1p <<<"$output")" = "$(printf 'ungated\tR0')" ]
  [ "$(sed -n 2p <<<"$output")" = "$(printf 'adopting\tR1')" ]
}

# @verifies REQ-1034
@test "REQ-1034: The Operator's choice becomes the declared rung and is recorded - ungated: no gate.json, the resolver reports it ungated, and the record names rung, who and when" {
  mk_target
  onboard ungated
  [ "$status" -eq 0 ]
  [ ! -e "$TARGET/.claude/gate.json" ]
  [ "$(posture_of '.gated')" = "false" ]
  rung_is ungated
  rec show --repo "$TARGET"
  [ "$(jq -r '.status' <<<"$output")" = "recorded" ]
  [ "$(jq -r '.rung' <<<"$output")" = "ungated" ]
  [ "$(jq -r '.chosen_by' <<<"$output")" = "Ola Operator" ]
  [ "$(jq -r '.posture.declared_rung' <<<"$output")" = "ungated" ]
  [ "$(jq -r '.consistent' <<<"$output")" = "true" ]
}

# @verifies REQ-1034
@test "REQ-1034: The Operator's choice becomes the declared rung and is recorded - the fresh-onboarding rung: the resolver reports adopting as declared, and the record names rung, who and when" {
  mk_target
  onboard adopting
  [ "$status" -eq 0 ]
  [ "$(posture_of '[.gated, .profile, .profile_source]')" = '[true,"adopting","declared"]' ]
  rung_is adopting
  rec show --repo "$TARGET"
  [ "$(jq -r '.rung' <<<"$output")" = "adopting" ]
  [ "$(jq -r '.chosen_at' <<<"$output")" = "$(jq -r '.governance.chosen_at' "$(rec_file)")" ]
  [ "$(jq -r '.consistent' <<<"$output")" = "true" ]
}

# @verifies REQ-1034
@test "REQ-1034: The Operator's choice becomes the declared rung and is recorded - a higher rung: the resolver reports it as declared, with landing at pr-ci, and the record names rung, who and when" {
  local r
  for r in governed regulated; do
    TARGET="${BATS_TEST_TMPDIR}/target-$r"
    mk_target
    onboard "$r"
    [ "$status" -eq 0 ]
    [ "$(posture_of '[.gated, .profile, .profile_source, .dials.landing.value]')" = "[true,\"$r\",\"declared\",\"pr-ci\"]" ]
    rung_is "$r"
    rec validate --repo "$TARGET"
    [ "$status" -eq 0 ]
    [ -z "$output" ]
  done
}

# @verifies REQ-1034
@test "REQ-1034: Nothing is declared without a choice - show reports undecided and nothing is written" {
  mk_target
  rec show --repo "$TARGET"
  [ "$status" -eq 0 ]
  [ "$(jq -r '.status' <<<"$output")" = "undecided" ]
  [ "$(jq -r '.present' <<<"$output")" = "false" ]
  [ "$(jq 'has("rung")' <<<"$output")" = "false" ]
  [ "$(jq -r '.consistent' <<<"$output")" = "null" ]
  [ ! -e "$TARGET/.claude/onboarding.json" ]
  [ ! -e "$TARGET/.claude/gate.json" ]
  [ ! -d "$TARGET/.claude" ]
}

# @verifies REQ-1034
@test "REQ-1034: Nothing is declared without a choice - a set-rung with no rung is a usage error and writes nothing" {
  mk_target
  rec set-rung --repo "$TARGET"
  [ "$status" -eq 2 ]
  rec check --repo "$TARGET"
  [ "$status" -eq 2 ]
  [ ! -e "$TARGET/.claude/onboarding.json" ]
  [ ! -d "$TARGET/.claude" ]
  rec show --repo "$TARGET"
  [ "$(jq -r '.status' <<<"$output")" = "undecided" ]
}

# @verifies REQ-1034
@test "REQ-1034: Onboarding again does not change the rung silently - choosing the recorded rung rewrites nothing" {
  mk_target
  onboard adopting
  [ "$status" -eq 0 ]
  local before bytes ino; before="$(snapshot)"
  bytes="$(cat "$(rec_file)")"
  ino="$(inode "$(rec_file)")"
  rec check --repo "$TARGET" --rung adopting
  [ "$status" -eq 0 ]
  grep -q 'nothing to declare or record' <<<"$output"
  rec set-rung --repo "$TARGET" --rung adopting
  [ "$status" -eq 0 ]
  grep -q 'already recorded' <<<"$output"
  # A rewrite renames a new file over the record, so it would change the inode
  # even within the same second as the first write.
  [ "$(inode "$(rec_file)")" = "$ino" ]
  [ "$(snapshot)" = "$before" ]
  [ "$(cat "$(rec_file)")" = "$bytes" ]
}

# @verifies REQ-1034
@test "REQ-1034: Onboarding again does not change the rung silently - the recorded rung is shown with the declared posture, unchanged by showing" {
  mk_target
  onboard governed
  [ "$status" -eq 0 ]
  local before; before="$(snapshot)"
  rec show --repo "$TARGET"
  [ "$status" -eq 0 ]
  [ "$(jq -r '.status' <<<"$output")" = "recorded" ]
  [ "$(jq -r '.rung' <<<"$output")" = "governed" ]
  [ "$(jq -r '.chosen_by' <<<"$output")" = "Ola Operator" ]
  [ "$(jq -c '.posture | [.declared_rung, .effective_rung, .effective_level, .source]' <<<"$output")" = '["governed","governed","R2","declared"]' ]
  [ "$(jq -r '.consistent' <<<"$output")" = "true" ]
  [ "$(snapshot)" = "$before" ]
}

# @verifies REQ-1034
@test "REQ-1034: Onboarding again does not change the rung silently - another, higher rung is accepted and the record says so" {
  mk_target
  onboard adopting
  [ "$status" -eq 0 ]
  mark
  onboard regulated
  [ "$status" -eq 0 ]
  grep -q "was 'adopting'" <<<"$output"
  rung_is regulated
  [ "$(posture_of '[.profile, .profile_source]')" = '["regulated","declared"]' ]
}

# @verifies REQ-1034
@test "REQ-1034: A lower rung is not reached through onboarding - below the recorded rung, with no gate.json, check and set-rung exit 3 and record and declaration are byte for byte unchanged" {
  mk_target
  put_record governed
  local before posture lower; before="$(snapshot)"
  posture="$(bash "$RESOLVER_SH" --repo "$TARGET" | jq -S -c 'del(.gate_file)')"
  [ -n "$posture" ]
  for lower in adopting ungated; do
    rec check --repo "$TARGET" --rung "$lower"
    [ "$status" -eq 3 ]
    grep -q "the recorded rung 'governed'" <<<"$output"
    grep -q 'Demotion and promotion' <<<"$output"
    rec set-rung --repo "$TARGET" --rung "$lower"
    [ "$status" -eq 3 ]
    grep -q 'Demotion and promotion' <<<"$output"
    [ "$(snapshot)" = "$before" ]
    [ "$(bash "$RESOLVER_SH" --repo "$TARGET" | jq -S -c 'del(.gate_file)')" = "$posture" ]
  done
  [ "$(jq -r '.governance.rung' "$(rec_file)")" = "governed" ]
}

# @verifies REQ-1034
@test "REQ-1034: A lower rung is not reached through onboarding - a record that fell behind a promoted gate.json cannot re-declare its lower rung (exit 3, stale)" {
  mk_target
  put_gate '{"governance":"adopting","protected":["src/**"]}'
  choose adopting
  [ "$status" -eq 0 ]
  # A later tracked promotion edits gate.json and leaves the record behind.
  put_gate '{"governance":"regulated","protected":["src/**"]}'
  local before; before="$(snapshot)"
  rec set-rung --repo "$TARGET" --rung adopting
  [ "$status" -eq 3 ]
  grep -q "the rung 'regulated' that .claude/gate.json declares" <<<"$output"
  grep -q 'The record is stale' <<<"$output"
  [ "$(snapshot)" = "$before" ]
  rec check --repo "$TARGET" --rung adopting
  [ "$status" -eq 3 ]
  rec show --repo "$TARGET"
  [ "$(jq -r '.rung' <<<"$output")" = "adopting" ]
  [ "$(jq -r '.posture.declared_rung' <<<"$output")" = "regulated" ]
  [ "$(jq -r '.consistent' <<<"$output")" = "false" ]
}

# @verifies REQ-1034
@test "REQ-1034: A lower rung is not reached through onboarding - an ungated record does not let ungated be chosen again over a governed gate.json (exit 3)" {
  mk_target
  choose ungated
  [ "$status" -eq 0 ]
  put_gate '{"governance":"governed","protected":["src/**"]}'
  local before; before="$(snapshot)"
  rec set-rung --repo "$TARGET" --rung ungated
  [ "$status" -eq 3 ]
  grep -q 'The record is stale' <<<"$output"
  [ "$(snapshot)" = "$before" ]
  rec check --repo "$TARGET" --rung ungated
  [ "$status" -eq 3 ]
}

# @verifies REQ-1034
@test "REQ-1034: A lower rung is not reached through onboarding - once the lowering is a reviewed commit that removes the record, onboarding records the lower rung and the declared posture follows" {
  mk_target
  onboard governed
  [ "$status" -eq 0 ]
  commit_all
  # Refused while the rule is unmet.
  rec check --repo "$TARGET" --rung adopting
  [ "$status" -eq 3 ]
  # The rule met: a committed change edits the declaration and removes the record.
  git -C "$TARGET" rm -q -f .claude/onboarding.json
  declare_posture adopting
  commit_all
  [ "$(posture_of '[.gated, .profile, .profile_source]')" = '[true,"adopting","declared"]' ]
  rec show --repo "$TARGET"
  [ "$(jq -r '.status' <<<"$output")" = "undecided" ]
  # The next interactive onboarding records the lower rung like any other.
  onboard adopting
  [ "$status" -eq 0 ]
  rung_is adopting
  rec show --repo "$TARGET"
  [ "$(jq -r '.consistent' <<<"$output")" = "true" ]
  [ "$(jq -r '.posture.declared_rung' <<<"$output")" = "adopting" ]
}

# @verifies REQ-1034
@test "REQ-1034: Nothing is declared without a choice - a gated gate.json with no governance key and no record is reported undecided, and showing writes nothing" {
  mk_target
  put_gate '{"protected":["src/**"]}'
  local before; before="$(snapshot)"
  rec show --repo "$TARGET"
  [ "$status" -eq 0 ]
  [ "$(jq -r '.status' <<<"$output")" = "undecided" ]
  [ "$(jq -r '.present' <<<"$output")" = "false" ]
  [ "$(jq -r '.posture.source' <<<"$output")" = "default-most-governed" ]
  [ "$(snapshot)" = "$before" ]
  [ ! -e "$TARGET/.claude/onboarding.json" ]
  ! jq -e 'has("governance")' "$TARGET/.claude/gate.json" >/dev/null
}

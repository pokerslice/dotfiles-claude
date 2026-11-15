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

REPO_ROOT="${BATS_TEST_DIRNAME}/../.."
SKILL="${REPO_ROOT}/home/skills/onboard-project/SKILL.md"

# The posture section, flattened to one line so phrases may wrap across lines.
posture() {
  awk '/^###? .*[Gg]overnance profile/{f=1;next} f&&/^## /{exit} f' "$SKILL" | tr '\n' ' '
}

# PATTERN must appear in the posture section.
has() { posture | grep -qiE "$1"; }

# @verifies REQ-1034
@test "REQ-1034: The rungs are offered with their consequences - every rung is offered to the Operator" {
  [ -f "$SKILL" ]
  has 'offer'
  has 'ungated'
  has 'adopting'
  has 'governed'
  has 'regulated'
}

# @verifies REQ-1034
@test "REQ-1034: The rungs are offered with their consequences - each states what the project signs up for, ungated included" {
  # The table covers R1-R3; the ungated rung must be offered in the same breath,
  # not only explained away as "not a profile you write".
  has 'offer[^.]*(ungated|R0)|(ungated|R0)[^.]*offer'
  has 'signing up for|signs up for'
  run has 'R0 is not a profile you write'
  [ "$status" -ne 0 ]
}

# @verifies REQ-1034
@test "REQ-1034: The rungs are offered with their consequences - the fresh-onboarding rung is the one proposed" {
  has 'propos'
  has 'adopting[^.]*(propos|default)|(propos|default)[^.]*adopting'
  has 'propos[^.]*(fresh|default)|fresh[^.]*propos'
}

# @verifies REQ-1034
@test "REQ-1034: The Operator's choice becomes the declared rung and is recorded - ungated" {
  has 'ungated[^.]*(no .?governance|declare|record)'
  has 'chose|chosen|choice'
  has 'who[^.]*when|when[^.]*who|chosen by|chose[^.]*(at|on)'
}

# @verifies REQ-1034
@test "REQ-1034: The Operator's choice becomes the declared rung and is recorded - the fresh-onboarding rung" {
  has 'governance.{0,12}adopting'
  has 'record[^.]*(rung|choice)|(rung|choice)[^.]*record'
  has 'who[^.]*when|when[^.]*who|chosen by'
}

# @verifies REQ-1034
@test "REQ-1034: The Operator's choice becomes the declared rung and is recorded - a higher rung" {
  has 'governed|regulated'
  has 'record[^.]*(rung|choice)|(rung|choice)[^.]*record'
  has 'name[sd]? the rung'
  has 'who[^.]*when|when[^.]*who|chosen by'
}

# @verifies REQ-1034
@test "REQ-1034: Nothing is declared without a choice - no posture is written and onboarding reports it undecided" {
  has 'no choice|not chosen|without a choice|declin'
  has 'undecided'
  has 'not write|never write|no .?governance'
}

# @verifies REQ-1034
@test "REQ-1034: Onboarding again does not change the rung silently - the recorded rung is shown and kept" {
  has 're-?onboard|onboard(ing|s)? (the project )?again|already (has a )?recorded'
  has 'show[^.]*recorded|recorded[^.]*shown'
  has 'unchanged'
}

# @verifies REQ-1034
@test "REQ-1034: A lower rung is not reached through onboarding - the lowering rule governs and the declaration stays" {
  has 'lower(ing)? (a|the)? ?rung|demot'
  has 'unchanged until|stays? (as|at)|remains'
  has 'not (applied|written|reached)|never[^.]*lower'
}

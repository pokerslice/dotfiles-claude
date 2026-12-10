#!/usr/bin/env bats
# @verifies REQ-543
# AB#984 spec pass - REQ-543 "an enforcement gate carries a falsifier, and
# live-fire outranks fixture-pass". One test per scenario THIS item delivers.
#
# Delivered here: "live-fire outranks fixture-pass for enforcement claims" -
# the completion standard a specialist holds itself to (the implementer's
# agent file and the handoff contract's completion report) must require a
# live-fire denial (a real session and a real gate-log entry) before an
# enforcement claim is called complete, and say a fixture pass alone is not it.
#
# NOT delivered here: "an enforcement gate ships without a falsifier" - the
# validate-config "Falsification manifest is current" gate and
# tests/gate-falsification.manifest already make a gate with no discoverable
# falsifier fail the linter (REQ-543 tests in tests/harness and ab-662).

bats_require_minimum_version 1.5.0

REPO="${BATS_TEST_DIRNAME}/../.."
IMPL="${REPO}/home/agents/implementer.md"
HANDOFF="${REPO}/home/skills/drain/references/handoff.md"

# A document states the live-fire rule when one passage names live-fire, the
# real gate-log entry, and that a fixture pass alone does not suffice.
states_live_fire_rule() {
  local f=$1
  grep -qiE 'live[- ]fire' "$f" || return 1
  tr '\n' ' ' <"$f" | tr -s ' ' | grep -qiE 'live[- ]fire[^.]{0,400}gate-log|gate-log[^.]{0,400}live[- ]fire' || return 2
  tr '\n' ' ' <"$f" | tr -s ' ' | grep -qiE 'fixture[- ]pass|fixture (run )?alone|fixture pass alone|fixtures? alone' || return 3
}

@test "REQ-543: live-fire outranks fixture-pass for enforcement claims - the implementer may not call an enforcement claim complete on a fixture pass alone" {
  run states_live_fire_rule "$IMPL"
  [ "$status" -eq 0 ]
}

@test "REQ-543: live-fire outranks fixture-pass for enforcement claims - the completion report requires a real-session gate-log denial for a hook" {
  run states_live_fire_rule "$HANDOFF"
  [ "$status" -eq 0 ]
}

#!/usr/bin/env bats
# @verifies REQ-276
# REQ-276 — "Retrospective identifies repetitions and avoidable errors from evidence."
REPO_ROOT="${BATS_TEST_DIRNAME}/../.."
RETRO="${REPO_ROOT}/home/skills/retro/SKILL.md"

@test "REQ-276: /retro skill (SKILL.md) exists" {
  [ -f "${RETRO}" ]
}

@test "REQ-276: /retro skill references session transcript as evidence source" {
  grep -qi "session transcript" "${RETRO}"
}

@test "REQ-276: /retro skill references git/PR diff as evidence source" {
  grep -qi "git.*diff\|PR.*diff\|commits.*pull requests" "${RETRO}"
}

@test "REQ-276: /retro skill references work items and plan/memory hand-off state as evidence source" {
  grep -qiE "work.items.*(plan|memory|hand-off)" "${RETRO}"
}

@test "REQ-276: /retro skill documents detecting repetitions" {
  grep -qi "repetition" "${RETRO}"
}

@test "REQ-276: /retro skill documents detecting avoidable errors" {
  grep -qi "avoidable.error" "${RETRO}"
}

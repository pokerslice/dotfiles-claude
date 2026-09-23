#!/usr/bin/env bats
# @verifies REQ-277
# REQ-277 — "Retrospective delivers improvements as a reviewable pull request."
REPO_ROOT="${BATS_TEST_DIRNAME}/../.."

@test "REQ-277: /retro skill documents opening PR for attributable findings" {
  grep -qi "open.*PR\|gh pr create" "${REPO_ROOT}/home/skills/retro/SKILL.md"
}

@test "REQ-277: /retro skill documents attributing findings to agent/skill files" {
  grep -qi "attributable.*to.*agent\|attributable.*to.*skill\|attributable_to" "${REPO_ROOT}/home/skills/retro/SKILL.md"
}

@test "REQ-277: /retro skill documents no-PR outcome when nothing attributable" {
  grep -qi "no.*PR\|open.*no.*pull request\|actionable.*0" "${REPO_ROOT}/home/skills/retro/SKILL.md"
}

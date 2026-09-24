#!/usr/bin/env bats
# @verifies REQ-305
# REQ-305 — "Each specialist agent SHALL have a defined consumption contract."
REPO_ROOT="${BATS_TEST_DIRNAME}/../.."

@test "REQ-305: the shared consumption contract (handoff.md) exists" {
  [ -f "${REPO_ROOT}/home/skills/drain/references/handoff.md" ]
}

@test "REQ-305: every agent file links the shared consumption contract (handoff.md)" {
  local missing=0
  while IFS= read -r f; do
    grep -qF "handoff.md" "$f" || { echo "no consumption-contract link: $f"; missing=1; }
  done < <(find "${REPO_ROOT}/home/agents" -name '*.md')
  [ "$missing" -eq 0 ]
}

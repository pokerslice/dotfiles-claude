#!/usr/bin/env bats
# @verifies REQ-305
# REQ-305 — "Each specialist agent SHALL have a defined consumption contract."
REPO_ROOT="${BATS_TEST_DIRNAME}/../.."

@test "REQ-305: docs/agent-conventions.md exists" {
  [ -f "${REPO_ROOT}/docs/agent-conventions.md" ]
}

@test "REQ-305: every agent file links docs/agent-conventions.md" {
  local missing=0
  while IFS= read -r f; do
    grep -qF "agent-conventions.md" "$f" || { echo "no conventions link: $f"; missing=1; }
  done < <(find "${REPO_ROOT}/home/agents" -name '*.md')
  [ "$missing" -eq 0 ]
}

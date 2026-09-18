#!/usr/bin/env bats
# @verifies REQ-307
# REQ-307 — "The orchestrator SHALL route only to agents that exist."
REPO_ROOT="${BATS_TEST_DIRNAME}/../.."
ORCH="${REPO_ROOT}/home/agents/orchestration/orchestrator.md"

@test "REQ-307: a Dispatch Table section exists" {
  grep -qE '^## Dispatch Table' "$ORCH"
}

@test "REQ-307: every agent routed in the dispatch table has a file" {
  # Extract the Dispatch Table section, take the Agent(s) column, split on commas.
  local table agents found
  table="$(awk '/^## Dispatch Table/{f=1;next} /^## /{f=0} f' "$ORCH")"
  agents="$(printf '%s\n' "$table" \
    | grep '^|' \
    | sed -E 's/^\|[^|]*\|//; s/\|.*$//' \
    | tr ',' '\n' \
    | sed 's/[[:space:]]//g' \
    | grep -vE '^(Agent\(s\)|-+)?$')"
  [ -n "$agents" ]
  while IFS= read -r a; do
    [ -z "$a" ] && continue
    found="$(find "${REPO_ROOT}/home/agents" -name "${a}.md")"
    [ -n "$found" ] || { echo "routed agent has no file: ${a}"; return 1; }
  done <<< "$agents"
}

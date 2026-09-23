#!/usr/bin/env bats
#
# @verifies REQ-615
# REQ-615 — "Epic completion is a verifiable terminal-state certification: given an
#   Epic, walk its subtree and refuse to certify while any descendant is
#   non-terminal, any linked Requirement is unapproved, any in-scope item is
#   orphaned, or any container's state has not rolled up — reporting exactly what
#   blocks; certify (exit 0) only when the whole subtree is terminal."
# Component: dotfiles-claude | Verification: Automated Test (BATS/TAP)
# Under test: scripts/board_audit_report.py (EPIC_COMPLETE_ID mode), scripts/board-audit.sh,
#   home/skills/audit-board/SKILL.md.

REPO_ROOT="${BATS_TEST_DIRNAME}/../.."
REPORT="${REPO_ROOT}/scripts/board_audit_report.py"
AUDIT="${REPO_ROOT}/scripts/board-audit.sh"
SKILL="${REPO_ROOT}/home/skills/audit-board/SKILL.md"

# Run the completion certification over a fixture graph on stdin.
certify() {
  command -v python3 >/dev/null || skip "python3 not available"
  local fixture="$1" epic="$2"
  EPIC_COMPLETE_ID="$epic" AZDO_ORG=org AZDO_PROJECT=proj python3 "$REPORT" <<<"$fixture"
}

CERTIFIED='[
 {"id":100,"type":"Agent Enabled Epic","state":"Active","title":"Epic","children":[200],"related":[]},
 {"id":200,"type":"Agent Enabled Feature","state":"Resolved","title":"F","parent":100,"children":[300],"related":[]},
 {"id":300,"type":"Agent Enabled User Story","state":"Deployed","title":"done","parent":200,"children":[],"related":[400]},
 {"id":400,"type":"Agent Enabled Requirement","state":"Approved","title":"req","children":[],"related":[]}
]'

@test "REQ-615: the /audit-board skill exists with name + description" {
  [ -f "$SKILL" ]
  grep -qE '^name:[[:space:]]*audit-board' "$SKILL"
  grep -qE '^description:' "$SKILL"
}

@test "REQ-615: board-audit.sh exposes an epic-complete mode passing EPIC_COMPLETE_ID" {
  grep -qE 'epic-complete\|--epic' "$AUDIT"
  grep -qE 'EPIC_COMPLETE_ID=' "$AUDIT"
}

@test "REQ-615: the audit WIQL includes Agent-Enabled Epic and Requirement" {
  grep -qE "'Agent Enabled Epic'" "$AUDIT"
  grep -qE "'Agent Enabled Requirement'" "$AUDIT"
}

@test "REQ-615: a fully terminal subtree is CERTIFIED (exit 0)" {
  run certify "$CERTIFIED" 100
  [ "$status" -eq 0 ]
  echo "$output" | grep -q 'CERTIFIED'
}

@test "REQ-615: a non-terminal descendant blocks certification (exit non-zero)" {
  local fx='[
   {"id":100,"type":"Agent Enabled Epic","state":"Active","title":"E","children":[200],"related":[]},
   {"id":200,"type":"Agent Enabled Feature","state":"Active","title":"F","parent":100,"children":[301],"related":[]},
   {"id":301,"type":"Agent Enabled User Story","state":"New","title":"undone","parent":200,"children":[],"related":[]}
  ]'
  run certify "$fx" 100
  [ "$status" -ne 0 ]
  echo "$output" | grep -q 'NOT CERTIFIED'
  echo "$output" | grep -Eq '#301'
}

@test "REQ-615: a container whose children are all terminal but state lags is roll-up-pending" {
  local fx='[
   {"id":100,"type":"Agent Enabled Epic","state":"Active","title":"E","children":[201],"related":[]},
   {"id":201,"type":"Agent Enabled Feature","state":"New","title":"lag","parent":100,"children":[302],"related":[]},
   {"id":302,"type":"Agent Enabled User Story","state":"Deployed","title":"done","parent":201,"children":[],"related":[]}
  ]'
  run certify "$fx" 100
  [ "$status" -ne 0 ]
  echo "$output" | grep -qiE 'ROLL-UP-PENDING'
  echo "$output" | grep -Eq '#201'
}

@test "REQ-615: a descendant linking an unapproved Requirement blocks certification" {
  local fx='[
   {"id":100,"type":"Agent Enabled Epic","state":"Active","title":"E","children":[200],"related":[]},
   {"id":200,"type":"Agent Enabled Feature","state":"Resolved","title":"F","parent":100,"children":[300],"related":[]},
   {"id":300,"type":"Agent Enabled User Story","state":"Deployed","title":"done","parent":200,"children":[],"related":[400]},
   {"id":400,"type":"Agent Enabled Requirement","state":"Draft","title":"unapproved","children":[],"related":[]}
  ]'
  run certify "$fx" 100
  [ "$status" -ne 0 ]
  echo "$output" | grep -Eq 'Requirement #400'
}

@test "REQ-615: an orphan Related to the epic scope blocks certification" {
  local fx='[
   {"id":100,"type":"Agent Enabled Epic","state":"Active","title":"E","children":[200],"related":[]},
   {"id":200,"type":"Agent Enabled Feature","state":"Resolved","title":"F","parent":100,"children":[300],"related":[]},
   {"id":300,"type":"Agent Enabled User Story","state":"Deployed","title":"done","parent":200,"children":[],"related":[]},
   {"id":500,"type":"Agent Enabled User Story","state":"New","title":"orphan","children":[],"related":[200]}
  ]'
  run certify "$fx" 100
  [ "$status" -ne 0 ]
  echo "$output" | grep -Eq '#500'
  echo "$output" | grep -qiE 'orphan'
}

@test "REQ-615: the epic's OWN non-terminal state does not itself block certification" {
  # CERTIFIED fixture's epic is Active; certification still succeeds (its state is
  # what the roll-up resolves, so it is never a blocker).
  run certify "$CERTIFIED" 100
  [ "$status" -eq 0 ]
}

@test "REQ-615: a childless Epic (empty subtree) is NOT certified" {
  local fx='[{"id":100,"type":"Agent Enabled Epic","state":"New","title":"empty","children":[],"related":[]}]'
  run certify "$fx" 100
  [ "$status" -ne 0 ]
  echo "$output" | grep -qiE 'no descendants|empty subtree'
}

@test "REQ-615: an unapproved Requirement linked directly to the Epic blocks certification" {
  local fx='[
   {"id":100,"type":"Agent Enabled Epic","state":"Active","title":"E","children":[200],"related":[400]},
   {"id":200,"type":"Agent Enabled Feature","state":"Resolved","title":"F","parent":100,"children":[300],"related":[]},
   {"id":300,"type":"Agent Enabled User Story","state":"Deployed","title":"done","parent":200,"children":[],"related":[]},
   {"id":400,"type":"Agent Enabled Requirement","state":"Review","title":"epic-own-unapproved","children":[],"related":[]}
  ]'
  run certify "$fx" 100
  [ "$status" -ne 0 ]
  echo "$output" | grep -Eq 'Requirement #400'
}

@test "REQ-615: the board-auditor agent, cron, and launchd plist are retired" {
  [ ! -e "${REPO_ROOT}/docs/phase6-pending-agents/board-auditor.md" ]
  [ ! -e "${REPO_ROOT}/home/agents/quality/board-auditor.md" ]
  [ ! -e "${REPO_ROOT}/scripts/board-audit-cron.sh" ]
  [ ! -e "${REPO_ROOT}/templates/com.kjelldev.board-audit.plist" ]
}

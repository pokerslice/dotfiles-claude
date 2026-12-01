#!/usr/bin/env bats
# @verifies REQ-478
# AB#986 spec pass — REQ-478 "Edits to protected paths require an active
# work-item context". One test per Requirement scenario, named
# `REQ-478: <scenario>`. Actor: the Agent Session; task: Attempt to modify a
# path; question: the gate decision (exit 0 = allowance, exit 2 = denial with
# the reason on stderr). Driven exactly as Claude Code drives the hook: one
# PreToolUse JSON document on stdin.
REPO_ROOT="${BATS_TEST_DIRNAME}/../.."
HOOKS="${REPO_ROOT}/home/hooks"

setup() {
  FAKE_HOME="$(mktemp -d "${TMPDIR:-/tmp}/ab986-home.XXXXXX")"; FAKE_HOME="$(cd -P "$FAKE_HOME" && pwd)"
  export HOME="$FAKE_HOME"
  WORK="$(mktemp -d "${TMPDIR:-/tmp}/ab986-work.XXXXXX")"; WORK="$(cd -P "$WORK" && pwd)"
  LOG="$HOME/.claude/gate-log.jsonl"
  unset CLAUDE_GATE_OVERRIDE
}

teardown() {
  [ -n "${FAKE_HOME:-}" ] && rm -rf "$FAKE_HOME"
  [ -n "${WORK:-}" ] && rm -rf "$WORK"
  true
}

# --- Givens -----------------------------------------------------------------

a_project_that_declares_protected_paths() {  # <root>
  local r="$1"
  mkdir -p "$r/.claude" "$r/home/hooks" "$r/docs"
  git init -q "$r"
  git -C "$r" config user.email tester@example.com
  git -C "$r" config user.name Tester
  git -C "$r" config commit.gpgsign false
  printf '{"protected":["home/**","scripts/**",".github/**"]}\n' >"$r/.claude/gate.json"
  printf 'x\n' >"$r/docs/readme.md"
  git -C "$r" add -f .claude/gate.json docs/readme.md
  git -C "$r" commit -q -m "fixture"
}

an_active_work_item_context_for() {  # <root>
  printf '{"id":"AB#500"}\n' >"$1/.claude/wi-context.json"
}

# --- Task: the Agent Session attempts to modify a path ----------------------

agent_session_attempts_to_modify() {  # <path> [tool]
  printf '{"tool_name":"%s","tool_input":{"file_path":"%s"}}' "${2:-Edit}" "$1" \
    | "$HOOKS/gate-tracked-edit.sh"
}

# --- Scenarios --------------------------------------------------------------

@test "REQ-478: A protected edit without work-item context is denied" {
  R="$WORK/proj"; a_project_that_declares_protected_paths "$R"

  run agent_session_attempts_to_modify "$R/home/hooks/x.sh"

  [ "$status" -eq 2 ]                                  # denial
  grep -qF "BLOCKED" <<<"$output"
  grep -qF ".claude/wi-context.json" <<<"$output"      # states how to obtain a context
}

@test "REQ-478: A protected edit with work-item context is allowed" {
  R="$WORK/proj"; a_project_that_declares_protected_paths "$R"
  an_active_work_item_context_for "$R"

  run agent_session_attempts_to_modify "$R/home/hooks/x.sh"

  [ "$status" -eq 0 ]
}

@test "REQ-478: Unprotected paths are never gated" {
  R="$WORK/proj"; a_project_that_declares_protected_paths "$R"

  run agent_session_attempts_to_modify "$R/docs/readme.md"

  [ "$status" -eq 0 ]
}

@test "REQ-478: A project that declares nothing is not gated" {
  R="$WORK/proj"; a_project_that_declares_protected_paths "$R"
  rm "$R/.claude/gate.json"

  run agent_session_attempts_to_modify "$R/home/hooks/anything.sh"
  [ "$status" -eq 0 ]

  printf '{"protected":[]}\n' >"$R/.claude/gate.json"
  run agent_session_attempts_to_modify "$R/home/hooks/anything.sh"
  [ "$status" -eq 0 ]
}

@test "REQ-478: An inherited workspace is a fresh checkpoint" {
  R="$WORK/main-tree"; a_project_that_declares_protected_paths "$R"
  an_active_work_item_context_for "$R"      # the earlier session's context
  WT="$WORK/inherited"
  git -C "$R" worktree add -q -b feat/inherited "$WT"
  [ ! -f "$WT/.claude/wi-context.json" ]

  run agent_session_attempts_to_modify "$WT/home/hooks/x.sh"

  [ "$status" -eq 2 ]
}

@test "REQ-478: Context does not leak between projects" {
  A="$WORK/project-a"; B="$WORK/project-b"
  a_project_that_declares_protected_paths "$A"
  a_project_that_declares_protected_paths "$B"
  an_active_work_item_context_for "$A"

  run agent_session_attempts_to_modify "$B/home/hooks/x.sh"

  [ "$status" -eq 2 ]
}

@test "REQ-478: The gate degrades open, never closed, on its own faults" {
  R="$WORK/proj"; a_project_that_declares_protected_paths "$R"
  printf '{"protected": [ , ]\n' >"$R/.claude/gate.json"   # cannot be understood

  run agent_session_attempts_to_modify "$R/home/hooks/x.sh"

  [ "$status" -eq 0 ]                                      # allowance
  [ -f "$LOG" ]
  grep -q '"event":"fault"' "$LOG"                         # the fault is recorded
}

@test "REQ-478: An explicit override is possible" {
  R="$WORK/proj"; a_project_that_declares_protected_paths "$R"

  run env CLAUDE_GATE_OVERRIDE=1 bash -c \
    "printf '{\"tool_name\":\"Edit\",\"tool_input\":{\"file_path\":\"$R/home/hooks/x.sh\"}}' | '$HOOKS/gate-tracked-edit.sh'"

  [ "$status" -eq 0 ]
}

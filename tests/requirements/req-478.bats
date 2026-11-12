#!/usr/bin/env bats
# @verifies REQ-478
# REQ-478 — "Edits to protected paths require an active work-item context"
#
# Board acceptance (Screenplay-Gherkin, REQ-478): the Agent Session Attempts
# to edit a protected path; the Question asked is the gate decision. An
# active work-item context for that project makes it an allowance; its
# absence makes it a denial that states how to obtain one. The Operator can
# force an allowance with an explicit, recorded override. The gate degrades
# open, never closed, on its own faults.
#
# home/hooks/gate-tracked-edit.sh is the mechanism under test; this suite
# drives it exactly as Claude Code does — one PreToolUse JSON document on
# stdin, an exit code and (on denial) a reason on stderr — and asserts only
# on that observable contract, never on the hook's internals.
REPO_ROOT="${BATS_TEST_DIRNAME}/../.."
HOOKS="${REPO_ROOT}/home/hooks"

setup() {
  FAKE_HOME="$(mktemp -d "${TMPDIR:-/tmp}/req-478-fake-home.XXXXXX")"; FAKE_HOME="$(cd -P "$FAKE_HOME" && pwd)"
  export HOME="$FAKE_HOME"
  WORK="$(mktemp -d "${TMPDIR:-/tmp}/req-478-work.XXXXXX")"; WORK="$(cd -P "$WORK" && pwd)"
  unset CLAUDE_GATE_OVERRIDE
}

teardown() {
  [ -n "${FAKE_HOME:-}" ] && rm -rf "$FAKE_HOME"
  [ -n "${WORK:-}" ] && rm -rf "$WORK"
  true
}

# --- fixture: a project that declares protected paths -----------------------

mkproject() {
  local r="$1"
  mkdir -p "$r/.claude" "$r/home/hooks" "$r/scripts" "$r/docs"
  git init -q "$r"
  git -C "$r" config user.email tester@example.com
  git -C "$r" config user.name Tester
  git -C "$r" config commit.gpgsign false
  printf '{"protected":["home/**","scripts/**",".github/**"]}\n' >"$r/.claude/gate.json"
  printf 'x\n' >"$r/docs/readme.md"
  git -C "$r" add -f .claude/gate.json docs/readme.md
  git -C "$r" commit -q -m "fixture"
}

mkmarker() {  # mkmarker <toplevel> [id]
  printf '{"id":"%s"}\n' "${2:-AB#500}" >"$1/.claude/wi-context.json"
}

# --- actor: the Agent Session, Attempting to edit a path via the ability ---
# the gate-tracked-edit.sh hook exposes over stdin/exit-code -----------------

agent_session_attempts_to_edit() {  # <tool> <file-path>
  printf '{"tool_name":"%s","tool_input":{"file_path":"%s"}}' "$1" "$2" \
    | "$HOOKS/gate-tracked-edit.sh"
}

# --- REQ-478 scenarios --------------------------------------------------

@test "REQ-478: a protected edit without work-item context is denied and states how to obtain one" {
  R="$WORK/gated"
  mkproject "$R"

  run agent_session_attempts_to_edit Edit "$R/home/hooks/x.sh"

  [ "$status" -eq 2 ]
  grep -qF "BLOCKED" <<<"$output"
  grep -qF ".claude/wi-context.json" <<<"$output"
}

@test "REQ-478: a protected edit with an active work-item context is allowed" {
  R="$WORK/gated"
  mkproject "$R"
  mkmarker "$R"

  run agent_session_attempts_to_edit Edit "$R/home/hooks/x.sh"

  [ "$status" -eq 0 ]
}

@test "REQ-478: a project that declares no protected paths is not gated" {
  R="$WORK/ungated"
  mkproject "$R"
  rm "$R/.claude/gate.json"

  run agent_session_attempts_to_edit Edit "$R/home/hooks/anything.sh"

  [ "$status" -eq 0 ]
}

@test "REQ-478: unprotected paths are never gated even without a work-item context" {
  R="$WORK/gated"
  mkproject "$R"

  run agent_session_attempts_to_edit Edit "$R/docs/readme.md"

  [ "$status" -eq 0 ]
}

@test "REQ-478: a work-item context marker resolves from the EDITED FILE's git toplevel, so an inherited worktree without its own marker is a fresh checkpoint" {
  R="$WORK/main-tree"
  mkproject "$R"
  mkmarker "$R"   # context belongs to the original checkout, not the worktree

  WT="$WORK/inherited"
  git -C "$R" worktree add -q -b feat/inherited "$WT"
  [ ! -f "$WT/.claude/wi-context.json" ]

  run agent_session_attempts_to_edit Edit "$WT/home/hooks/x.sh"

  [ "$status" -eq 2 ]
}

@test "REQ-478: a work-item context marker in a DIFFERENT project's toplevel does not satisfy the gate" {
  A="$WORK/project-a"
  B="$WORK/project-b"
  mkproject "$A"
  mkproject "$B"
  mkmarker "$A"

  run agent_session_attempts_to_edit Edit "$A/home/hooks/x.sh"
  [ "$status" -eq 0 ]

  run agent_session_attempts_to_edit Edit "$B/home/hooks/x.sh"
  [ "$status" -eq 2 ]
}

@test "REQ-478: a gate.json that cannot be parsed fails OPEN (the gate degrades open, never closed, on its own faults)" {
  R="$WORK/broken"
  mkproject "$R"
  printf '{"protected": [ , ]\n' >"$R/.claude/gate.json"

  run agent_session_attempts_to_edit Edit "$R/home/hooks/x.sh"

  [ "$status" -eq 0 ]
}

@test "REQ-478: an Operator's explicit override allows the edit" {
  R="$WORK/gated"
  mkproject "$R"

  run env CLAUDE_GATE_OVERRIDE=1 bash -c \
    "printf '{\"tool_name\":\"Edit\",\"tool_input\":{\"file_path\":\"$R/home/hooks/x.sh\"}}' | '$HOOKS/gate-tracked-edit.sh'"

  [ "$status" -eq 0 ]
}

# The Requirement asks whether a PROTECTED PATH is being modified — not whether
# the string the tool was handed happens to look protected. A path that reaches
# a protected file by a different spelling is the same attempt, and answering
# "allowance" to it is a wrong answer to the Requirement's question, not a
# missing feature. Both spellings below were verified to sail through an
# earlier revision of the mechanism.

@test "REQ-478: an edit that reaches a protected path through a symlink is denied" {
  R="$WORK/gated"
  mkproject "$R"
  printf 'x\n' >"$R/home/hooks/real.sh"
  ln -s "$R/home/hooks/real.sh" "$R/docs/innocent.md"

  run agent_session_attempts_to_edit Edit "$R/docs/innocent.md"

  [ "$status" -eq 2 ]
  grep -qF "home/hooks/real.sh" <<<"$output"
}

@test "REQ-478: an edit that reaches a protected path through '..' is denied" {
  # The edit tools create missing parents, so <project>/zz/../home/hooks/x.sh
  # is written to home/hooks/x.sh even though 'zz' never existed.
  R="$WORK/gated"
  mkproject "$R"

  run agent_session_attempts_to_edit Write "$R/zz/../home/hooks/x.sh"
  [ "$status" -eq 2 ]

  # …and the same spelling aimed at an unprotected path is still an allowance
  run agent_session_attempts_to_edit Write "$R/zz/../docs/notes.md"
  [ "$status" -eq 0 ]
}

@test "REQ-478: a NotebookEdit of a protected path is denied like any other edit" {
  R="$WORK/gated"
  mkproject "$R"

  run bash -c "printf '{\"tool_name\":\"NotebookEdit\",\"tool_input\":{\"notebook_path\":\"$R/home/analysis.ipynb\"}}' | '$HOOKS/gate-tracked-edit.sh'"

  [ "$status" -eq 2 ]
}

# AB#507: /onboard-project is what turns the gate ON for a target repo — it authors
# a self-protecting .claude/gate.json and makes the ungated trade-off explicit.
ONBOARD="${REPO_ROOT}/home/skills/onboard-project/SKILL.md"
GATE_EXAMPLE="${REPO_ROOT}/templates/gate.json.example"

@test "REQ-478: /onboard-project authors a self-protecting gate.json, ungated trade-off explicit" {
  [ -f "$ONBOARD" ]
  grep -qE '^name:[[:space:]]*onboard-project' "$ONBOARD"
  content=$(cat "$ONBOARD" | tr '\n' ' ')
  grep -qF '.claude/gate.json' <<<"$content"
  grep -qiE 'protect itself|self-protect' <<<"$content"
  grep -qiE 'ungated by design' <<<"$content"
}

@test "REQ-478: templates/gate.json.example is valid JSON, self-protecting, non-empty protected" {
  command -v jq >/dev/null || skip "jq not available"
  [ -f "$GATE_EXAMPLE" ]
  jq -e '.protected | length > 0' "$GATE_EXAMPLE"
  jq -e '.protected | index(".claude/gate.json")' "$GATE_EXAMPLE"
}

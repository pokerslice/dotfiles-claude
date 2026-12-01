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

# --- AB#986: the Story's own behaviours -------------------------------------
# Not REQ-478 scenarios: the two closings of the gate's quietest bypasses. The
# edit tools never write the work-item marker (it is the grant the gate reads),
# and a missing jq denies in a gated project instead of switching the gate off.

a_project_that_declares_nothing() {  # <root>
  local r="$1"
  mkdir -p "$r/.claude" "$r/home/hooks" "$r/docs"
  git init -q "$r"
}

# agent_session_runs_tool <tool> <path> [key] — the PreToolUse document as the
# harness sends it; NotebookEdit carries notebook_path instead of file_path.
agent_session_runs_tool() {
  printf '{"tool_name":"%s","tool_input":{"%s":"%s"}}' "$1" "${3:-file_path}" "$2" \
    | "$HOOKS/gate-tracked-edit.sh"
}

# every edit tool, by the spelling given, run from <cwd>: prints "<tool> <rc>"
# per tool and fails unless every one is <want>.
every_edit_tool_on() {  # <cwd> <path> <want>
  local t key rc bad=0
  for t in Write Edit MultiEdit NotebookEdit; do
    key=file_path; [ "$t" = NotebookEdit ] && key=notebook_path
    rc=0
    ( cd "$1" && agent_session_runs_tool "$t" "$2" "$key" ) >/dev/null 2>&1 || rc=$?
    echo "$t $2 (cwd $1) -> $rc"
    [ "$rc" -eq "$3" ] || bad=1
  done
  return "$bad"
}

# a PATH holding the tools the hooks use, and no jq.
a_path_without_jq() {
  local t p
  NOJQ_BIN="$WORK/nojq-bin"
  mkdir -p "$NOJQ_BIN"
  for t in bash date mkdir git cat readlink dirname basename ls chmod grep sed wc tr head env; do
    p="$(command -v "$t" 2>/dev/null)" && ln -sf "$p" "$NOJQ_BIN/$t"
  done
  [ ! -e "$NOJQ_BIN/jq" ]
}

agent_session_without_jq_modifies() {  # <path>
  printf '{"tool_name":"Edit","tool_input":{"file_path":"%s"}}' "$1" \
    | env -i HOME="$HOME" PATH="$NOJQ_BIN" "$HOOKS/gate-tracked-edit.sh"
}

# @falsifies hook:gate-tracked-edit
@test "AB986: no edit tool writes the work-item marker, by any spelling, gated or not" {
  G="$WORK/gated"; U="$WORK/ungated"
  a_project_that_declares_protected_paths "$G"
  a_project_that_declares_nothing "$U"
  local r
  for r in "$G" "$U"; do
    ln -s "$r/.claude/wi-context.json" "$r/docs/link-to-marker.json"
    every_edit_tool_on "$WORK" "$r/.claude/wi-context.json" 2        # absolute
    every_edit_tool_on "$r" ".claude/wi-context.json" 2              # relative
    every_edit_tool_on "$r/docs" "../.claude/wi-context.json" 2      # through '..'
    every_edit_tool_on "$WORK" "$r/docs/link-to-marker.json" 2       # a symlink to it
    every_edit_tool_on "$WORK" "$r/.claude/WI-CONTEXT.JSON" 2        # upper-case alias
    every_edit_tool_on "$WORK" "$r/.claude/.wi-context.Ab12Cd" 2     # the drain's temp file
    every_edit_tool_on "$WORK" "$r/.claude/other.json" 0             # a sibling is unaffected
    [ ! -e "$r/.claude/wi-context.json" ]
  done

  # Refused even with a context already active, and the override does not apply.
  an_active_work_item_context_for "$G"
  every_edit_tool_on "$WORK" "$G/.claude/wi-context.json" 2
  run env CLAUDE_GATE_OVERRIDE=1 bash -c \
    "printf '{\"tool_name\":\"Write\",\"tool_input\":{\"file_path\":\"$G/.claude/wi-context.json\"}}' | '$HOOKS/gate-tracked-edit.sh'"
  [ "$status" -eq 2 ]
  grep -qF "BLOCKED" <<<"$output"
  grep -qF "never write" <<<"$output"

  # The refusal is evidence, and no record claims a marker was written.
  run jq -se 'any(.[]; .event == "deny" and (.reason | test("work-item context marker")))' "$LOG"
  [ "$status" -eq 0 ]
  run jq -se 'any(.[]; .event == "context")' "$LOG"
  [ "$status" -eq 1 ]
}

# @falsifies hook:gate-tracked-edit
@test "AB986: a marker that is a link makes the file it names unwritable by the edit tools" {
  U="$WORK/ungated"; a_project_that_declares_nothing "$U"
  printf '{"id":"AB#1"}\n' >"$U/docs/ctx.json"
  ln -s ../docs/ctx.json "$U/.claude/wi-context.json"
  every_edit_tool_on "$WORK" "$U/docs/ctx.json" 2
  every_edit_tool_on "$WORK" "$U/docs/other.md" 0

  # dangling: the edit would CREATE the marker's target
  rm "$U/.claude/wi-context.json" "$U/docs/ctx.json"
  ln -s ../docs/new-ctx.json "$U/.claude/wi-context.json"
  every_edit_tool_on "$WORK" "$U/docs/new-ctx.json" 2

  # a hard link of the marker under another name
  rm "$U/.claude/wi-context.json"
  printf '{"id":"AB#1"}\n' >"$U/.claude/wi-context.json"
  ln "$U/.claude/wi-context.json" "$U/docs/hard.json"
  every_edit_tool_on "$WORK" "$U/docs/hard.json" 2
}

# @falsifies hook:gate-tracked-edit
@test "AB986: without jq an edit in a gated project is denied and an edit in an ungated project is allowed" {
  a_path_without_jq
  G="$WORK/gated"; U="$WORK/ungated"
  a_project_that_declares_protected_paths "$G"
  a_project_that_declares_nothing "$U"
  an_active_work_item_context_for "$G"    # a context it cannot read does not help

  # gated: denied, protected or not, saying why
  run agent_session_without_jq_modifies "$G/home/hooks/x.sh"
  [ "$status" -eq 2 ]
  grep -qF "BLOCKED" <<<"$output"
  grep -qF "jq is not on PATH" <<<"$output"
  run agent_session_without_jq_modifies "$G/docs/readme.md"
  [ "$status" -eq 2 ]
  # ... and recorded, still valid JSONL, without jq
  run jq -se 'length == 2 and all(.[]; .event == "deny" and (.reason | test("jq is not on PATH")))' "$LOG"
  [ "$status" -eq 0 ]

  # ungated: allowed, loudly
  run agent_session_without_jq_modifies "$U/docs/readme.md"
  [ "$status" -eq 0 ]
  grep -qF "jq is not on PATH" <<<"$output"

  # the marker stays refused without jq, even where nothing is gated
  run agent_session_without_jq_modifies "$U/.claude/wi-context.json"
  [ "$status" -eq 2 ]

  # the explicit override still applies in a gated project, and is recorded
  run bash -c "printf '{\"tool_name\":\"Edit\",\"tool_input\":{\"file_path\":\"$G/home/hooks/x.sh\"}}' | env -i HOME='$HOME' PATH='$NOJQ_BIN' CLAUDE_GATE_OVERRIDE=1 '$HOOKS/gate-tracked-edit.sh'"
  [ "$status" -eq 0 ]
  run jq -se 'any(.[]; .event == "override")' "$LOG"
  [ "$status" -eq 0 ]
}

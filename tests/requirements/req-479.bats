#!/usr/bin/env bats
# @verifies REQ-479
# REQ-479 — "Every gate decision that bypasses or blocks work leaves evidence"
#
# Board acceptance (Screenplay-Gherkin, REQ-479): the Question asked is the
# gate evidence log. A denial, an override, or a fault each gain an entry
# naming when it happened, the project, the path, and the reason; a routine
# allowance gains none. Entries survive the session that produced them, keep
# their order, and are machine-readable (an override is distinguishable from
# a denial — that is what the Retrospective Analyst reads). Recording never
# blocks work: a log that cannot be written must never change the decision.
#
# hook_log_event (home/hooks/lib.sh) is the mechanism; this suite drives it
# only indirectly, through the two hooks that call it, and asserts on the
# resulting $HOME/.claude/gate-log.jsonl — the log's own observable contract.
REPO_ROOT="${BATS_TEST_DIRNAME}/../.."
HOOKS="${REPO_ROOT}/home/hooks"

setup() {
  FAKE_HOME="$(mktemp -d "${TMPDIR:-/tmp}/req-479-fake-home.XXXXXX")"; FAKE_HOME="$(cd -P "$FAKE_HOME" && pwd)"
  export HOME="$FAKE_HOME"
  WORK="$(mktemp -d "${TMPDIR:-/tmp}/req-479-work.XXXXXX")"; WORK="$(cd -P "$WORK" && pwd)"
  unset CLAUDE_GATE_OVERRIDE
  export GIT_CONFIG_GLOBAL="$FAKE_HOME/absent.gitconfig"
  export GIT_CONFIG_NOSYSTEM=1
  LOG="$FAKE_HOME/.claude/gate-log.jsonl"
}

teardown() {
  [ -n "${FAKE_HOME:-}" ] && rm -rf "$FAKE_HOME"
  [ -n "${WORK:-}" ] && rm -rf "$WORK"
  true
}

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

mkmarker() {
  printf '{"id":"AB#500"}\n' >"$1/.claude/wi-context.json"
}

# --- actor: the Agent Session, Attempting an edit ---------------------------

agent_session_attempts_to_edit() {  # <tool> <file-path>
  printf '{"tool_name":"%s","tool_input":{"file_path":"%s"}}' "$1" "$2" \
    | "$HOOKS/gate-tracked-edit.sh"
}

log_lines() {
  [ -f "$LOG" ] || { echo 0; return; }
  wc -l <"$LOG" | tr -d ' '
}

# --- REQ-479 scenarios -------------------------------------------------

@test "REQ-479: a denial appends exactly one JSONL object naming when, which hook, which project, which path and why" {
  R="$WORK/gated"
  mkproject "$R"

  agent_session_attempts_to_edit Edit "$R/home/hooks/x.sh" || true

  [ "$(log_lines)" -eq 1 ]
  run jq -e --arg p "$R" '
    (.ts | test("^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$"))
    and (.event == "deny")
    and (.hook == "gate-tracked-edit")
    and (.project == $p)
    and (.path == "home/hooks/x.sh")
    and (.reason | length > 0)' "$LOG"
  [ "$status" -eq 0 ]
}

@test "REQ-479: an Operator override is allowed AND is itself recorded, as event=override, distinguishable from a denial" {
  R="$WORK/gated"
  mkproject "$R"

  run env CLAUDE_GATE_OVERRIDE=1 bash -c \
    "printf '{\"tool_name\":\"Edit\",\"tool_input\":{\"file_path\":\"$R/home/hooks/x.sh\"}}' | '$HOOKS/gate-tracked-edit.sh'"
  [ "$status" -eq 0 ]

  [ "$(log_lines)" -eq 1 ]
  run jq -e '.event == "override"' "$LOG"
  [ "$status" -eq 0 ]
  run jq -e '.event == "deny"' "$LOG"
  [ "$status" -ne 0 ]
}

@test "REQ-479: a fault in the gate's own inputs is recorded as event=fault" {
  R="$WORK/broken"
  mkproject "$R"
  printf 'not json\n' >"$R/.claude/gate.json"

  run agent_session_attempts_to_edit Edit "$R/home/hooks/x.sh"
  [ "$status" -eq 0 ]

  [ "$(log_lines)" -eq 1 ]
  run jq -e '.event == "fault"' "$LOG"
  [ "$status" -eq 0 ]
}

@test "REQ-479: a routine allowance writes nothing to the gate evidence log" {
  R="$WORK/gated"
  mkproject "$R"
  mkmarker "$R"

  agent_session_attempts_to_edit Edit "$R/home/hooks/x.sh" || true    # allowed: context present
  agent_session_attempts_to_edit Edit "$R/docs/readme.md" || true     # allowed: unprotected path

  [ "$(log_lines)" -eq 0 ]
}

@test "REQ-479: entries survive the session that produced them and keep their order" {
  R="$WORK/gated"
  mkproject "$R"

  agent_session_attempts_to_edit Edit "$R/home/hooks/first.sh" || true
  agent_session_attempts_to_edit Edit "$R/scripts/second.sh" || true
  agent_session_attempts_to_edit Edit "$R/home/hooks/third.sh" || true

  # a later "session" is just a fresh read of the same durable file
  run jq -rs '[.[].path] | join(",")' "$LOG"
  [ "$output" = "home/hooks/first.sh,scripts/second.sh,home/hooks/third.sh" ]
}

@test "REQ-479: a gate-log write failure never changes the gate decision" {
  R="$WORK/gated"
  mkproject "$R"
  # An unwritable log, in the most total way available: the path is a
  # directory, so no append can ever succeed regardless of privileges.
  mkdir -p "$LOG"

  run agent_session_attempts_to_edit Edit "$R/home/hooks/x.sh"
  [ "$status" -eq 2 ]   # still denied — recording failed silently, decision didn't

  run agent_session_attempts_to_edit Edit "$R/docs/readme.md"
  [ "$status" -eq 0 ]   # still allowed

  run env CLAUDE_GATE_OVERRIDE=1 bash -c \
    "printf '{\"tool_name\":\"Edit\",\"tool_input\":{\"file_path\":\"$R/home/hooks/x.sh\"}}' | '$HOOKS/gate-tracked-edit.sh'"
  [ "$status" -eq 0 ]   # override still honored
}

@test "REQ-479: guard-default-branch denials are recorded in the same evidence log, with the same shape" {
  R="$WORK/trunkrepo"
  git init -q --bare -b trunk "$R.origin.git"
  git init -q -b trunk "$R"
  git -C "$R" config user.email tester@example.com
  git -C "$R" config user.name Tester
  git -C "$R" config commit.gpgsign false
  git -C "$R" commit -q --allow-empty -m init
  git -C "$R" remote add origin "$R.origin.git"
  git -C "$R" push -q origin trunk
  git -C "$R" remote set-head origin -a >/dev/null

  run bash -c "printf '{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"git commit -m wip\"}}' | (cd '$R' && '$HOOKS/guard-default-branch.sh')"
  [ "$status" -eq 2 ]

  [ "$(log_lines)" -eq 1 ]
  run jq -e '
    (.event == "deny")
    and (.hook == "guard-default-branch")
    and (.reason | length > 0)' "$LOG"
  [ "$status" -eq 0 ]
}

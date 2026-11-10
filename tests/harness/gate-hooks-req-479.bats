#!/usr/bin/env bats
# @verifies REQ-479
#
# REQ-479 — every gate decision that blocks or bypasses work leaves evidence
#
# Fixture-level coverage of the Phase 3 governance hooks. Each case is a piece
# of hook-contract JSON on stdin and an exit code out: 0 allows the tool call,
# 2 denies it with the reason on stderr.
#
# One of the files tests/harness/gate-hooks.bats was split into by requirement
# (AB#793), so the bar's --jobs pool can run them in parallel. The shared
# setup/teardown, fixtures and hook drivers live in gate-hooks-helpers.bash.
#
# The requirement-tagged suites under tests/requirements/ are authored
# separately; these are the mechanism's own fixtures.

load gate-hooks-helpers

# --- REQ-479: the gate evidence log -----------------------------------------

@test "REQ-479: denials, overrides and faults are recorded; routine allowances are not" {
  R="$WORK/gated"
  mkproject "$R"

  gate Edit "$R/docs/readme.md" || true          # allowance: unprotected path
  [ "$(log_lines)" -eq 0 ]

  mkmarker "$R"
  gate Edit "$R/home/hooks/x.sh" || true         # allowance: context present
  [ "$(log_lines)" -eq 0 ]

  rm "$R/.claude/wi-context.json"
  gate Edit "$R/home/hooks/x.sh" || true         # denial
  CLAUDE_GATE_OVERRIDE=1 gate Edit "$R/home/hooks/x.sh" || true  # override
  printf 'not json\n' >"$R/.claude/gate.json"
  gate Edit "$R/home/hooks/x.sh" || true         # fault

  [ "$(log_lines)" -eq 3 ]
  run grep -c '"event":"deny"' "$LOG";     [ "$output" = "1" ]
  run grep -c '"event":"override"' "$LOG"; [ "$output" = "1" ]
  run grep -c '"event":"fault"' "$LOG";    [ "$output" = "1" ]
}

@test "REQ-479: every entry is one parseable JSON object naming when, which project, which path and why" {
  R="$WORK/gated"
  mkproject "$R"
  gate Edit "$R/home/hooks/x.sh" || true

  run jq -e --arg p "$R" '
    (.ts | test("^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$"))
    and (.project == $p)
    and (.path == "home/hooks/x.sh")
    and (.reason | length > 0)
    and (.event == "deny")' "$LOG"
  [ "$status" -eq 0 ]

  # one object per line, so the log is append-only and streamable
  [ "$(wc -l <"$LOG" | tr -d ' ')" -eq 1 ]
}

@test "REQ-479: entries survive the session that produced them and keep their order" {
  R="$WORK/gated"
  mkproject "$R"

  gate Edit "$R/home/hooks/first.sh" || true
  gate Edit "$R/scripts/second.sh" || true
  gate Edit "$R/home/hooks/third.sh" || true

  run jq -rs '[.[].path] | join(",")' "$LOG"
  [ "$output" = "home/hooks/first.sh,scripts/second.sh,home/hooks/third.sh" ]
}

@test "REQ-479: a gate-log that cannot be written never changes the decision" {
  R="$WORK/gated"
  mkproject "$R"
  # An unwritable log, in the most total way available: the path is a directory,
  # so no append can ever succeed regardless of the user's privileges.
  mkdir -p "$LOG"

  run gate Edit "$R/home/hooks/x.sh"
  [ "$status" -eq 2 ]

  run gate Edit "$R/docs/readme.md"
  [ "$status" -eq 0 ]

  run env CLAUDE_GATE_OVERRIDE=1 bash -c \
    "printf '{\"tool_name\":\"Edit\",\"tool_input\":{\"file_path\":\"$R/home/hooks/x.sh\"}}' | '$HOOKS/gate-tracked-edit.sh'"
  [ "$status" -eq 0 ]
}

@test "REQ-479: branch-guard denials are recorded in the same evidence log" {
  R="$WORK/trunkrepo"
  mkrepo_default "$R" trunk

  run guard "$R" 'git commit -m "wip"'
  [ "$status" -eq 2 ]

  run jq -e 'select(.hook == "guard-default-branch") | (.event == "deny") and (.detail | length > 0)' "$LOG"
  [ "$status" -eq 0 ]
}

# @falsifies hook:gate-tracked-edit
@test "REQ-479: only the marker file itself, under a spelling that resolves to it, is a marker write, and only that is recorded (AB#741)" {
  R="$WORK/allprotected"
  mkproject "$R"
  printf '{"protected":["**"]}\n' >"$R/.claude/gate.json"

  run gate_json Write "$R/.claude/WI-CONTEXT.json"
  if fs_case_insensitive; then
    # that write CREATES the marker: it is the never-gated marker write
    [ "$status" -eq 0 ]
    run jq -se 'any(.[]; .event == "context" and .path == ".claude/wi-context.json")' "$LOG"
    [ "$status" -eq 0 ]
  else
    # an unrelated file: judged as an edit, and no false "marker written" record
    [ "$status" -eq 2 ]
    run jq -se 'any(.[]; .event == "context")' "$LOG"
    [ "$status" -eq 1 ]
  fi

  # A marker first created under another spelling is repaired through the
  # canonical name: matched by inode, not string, so it is still a marker write.
  printf '{"note":"broken"}\n' >"$R/.claude/WI-CONTEXT.JSON"
  : >"$LOG"
  run gate_json Write "$R/.claude/wi-context.json"
  [ "$status" -eq 0 ]
  run jq -se 'any(.[]; .event == "context")' "$LOG"
  [ "$status" -eq 0 ]
}

@test "REQ-479: a QUOTED credential value is redacted whole" {
  # The old regex stopped the value at the first whitespace, so
  # GIT_TOKEN="a b" logged `GIT_TOKEN=[redacted] b"` — half the secret, kept.
  R="$WORK/trunkrepo"
  mkrepo_default "$R" trunk

  run guard "$R" 'GIT_TOKEN="sec ret" AWS_KEY='"'"'x y z'"'"' git push origin trunk'
  [ "$status" -eq 2 ]

  run grep -cE "sec ret|x y z" "$LOG"
  [ "$status" -ne 0 ]
  run jq -r '.detail' "$LOG"
  grep -qF "GIT_TOKEN=[redacted] AWS_KEY=[redacted] git push origin trunk" <<<"$output"
}

@test "REQ-479: without jq the hooks allow, say so loudly, and still record the fault" {
  # Verified failure: with jq off PATH every hook exited 0 with no stderr and no
  # log line — governance silently absent. The fallback record is built without
  # jq, from static strings only.
  BIN="$WORK/bin"
  mkdir -p "$BIN"
  for t in bash date mkdir git cat readlink dirname basename ls chmod grep sed wc tr head env; do
    p="$(command -v "$t" 2>/dev/null)" && ln -sf "$p" "$BIN/$t"
  done
  [ ! -e "$BIN/jq" ]
  R="$WORK/gated"
  mkproject "$R"

  run bash -c "printf '{\"tool_name\":\"Edit\",\"tool_input\":{\"file_path\":\"$R/home/hooks/x.sh\"}}' | env -i HOME='$FAKE_HOME' PATH='$BIN' '$HOOKS/gate-tracked-edit.sh'"
  [ "$status" -eq 0 ]
  grep -qF "jq is not on PATH" <<<"$output"
  grep -qF "INERT" <<<"$output"

  run bash -c "printf '{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"git commit -m x\"}}' | ( cd '$R' && env -i HOME='$FAKE_HOME' PATH='$BIN' '$HOOKS/guard-default-branch.sh' )"
  [ "$status" -eq 0 ]
  grep -qF "INERT" <<<"$output"

  run bash -c "printf '{}' | ( cd '$R' && env -i HOME='$FAKE_HOME' PATH='$BIN' '$HOOKS/session-context.sh' )"
  [ "$status" -eq 0 ]
  grep -qF "INERT" <<<"$output"

  # two fault records (the SessionStart advisory only warns), still valid JSONL
  [ "$(log_lines)" -eq 2 ]
  run jq -e -s 'length == 2 and all(.[]; .event == "fault" and (.reason | test("jq")))' "$LOG"
  [ "$status" -eq 0 ]
  run bash -c "ls -l '$LOG' | cut -c1-10"
  [ "$output" = "-rw-------" ]
}

@test "REQ-479: the evidence log is created private (0600)" {
  R="$WORK/gated"
  mkproject "$R"
  gate Edit "$R/home/hooks/x.sh" || true

  run bash -c "ls -l '$LOG' | cut -c1-10"
  [ "$output" = "-rw-------" ]
}

@test "REQ-479: a leading credential env-assignment is redacted from the recorded command" {
  R="$WORK/trunkrepo"
  mkrepo_default "$R" trunk

  run guard "$R" 'GITHUB_TOKEN=ghp_SUPERSECRETVALUE git push origin trunk'
  [ "$status" -eq 2 ]

  run grep -c "ghp_SUPERSECRETVALUE" "$LOG"
  [ "$status" -ne 0 ]
  run jq -r '.detail' "$LOG"
  grep -qF "GITHUB_TOKEN=[redacted]" <<<"$output"
  grep -qF "git push origin trunk" <<<"$output"
}

@test "REQ-479: an oversized command is truncated so every record stays one atomic write" {
  # 1904 bytes is the measured ceiling: a concurrency stress showed zero
  # corruption at or below it and splicing above ~2 KB. The caps are set so even
  # a worst-case record — one whose every character has to be JSON-escaped —
  # stays under it.
  R="$WORK/trunkrepo"
  mkrepo_default "$R" trunk
  big="$(head -c 9000 /dev/zero | tr '\0' 'A')"
  quotes="$(head -c 9000 /dev/zero | tr '\0' '"')"

  run guard "$R" "git push origin trunk # $big"
  [ "$status" -eq 2 ]
  run guard "$R" "git push origin trunk $quotes"
  [ "$status" -eq 2 ]

  [ "$(log_lines)" -eq 2 ]
  run bash -c "awk '{ if (length(\$0) > m) m = length(\$0) } END { print m }' '$LOG'"
  [ "$output" -lt 1904 ]
  run jq -r '.detail' "$LOG"
  grep -qF "...[truncated]" <<<"$output"
}

@test "REQ-479: 50 concurrent hooks each leave exactly one intact record" {
  R="$WORK/gated"
  mkproject "$R"
  pad="$(head -c 4000 /dev/zero | tr '\0' 'Z')"

  for n in $(seq 1 50); do
    ( gate Edit "$R/home/f$(printf '%03d' "$n")-$pad.sh" >/dev/null 2>&1 || true ) &
  done
  wait

  [ "$(log_lines)" -eq 50 ]
  run jq -e -s 'length == 50 and all(.[]; .event == "deny" and .hook == "gate-tracked-edit")' "$LOG"
  [ "$status" -eq 0 ]
  [ "$(jq -r '.path' "$LOG" | sort -u | wc -l | tr -d ' ')" -eq 50 ]
}

@test "REQ-479: writing the work-item marker is itself recorded" {
  # The marker is the one file the gate never blocks — writing one is how a
  # session grants itself protected-path access. Leaving that the quietest path
  # in the system would make forging a marker cheaper than the logged override.
  R="$WORK/gated"
  mkproject "$R"

  run gate Write "$R/.claude/wi-context.json"
  [ "$status" -eq 0 ]

  run jq -e 'select(.path == ".claude/wi-context.json") | .event == "context"' "$LOG"
  [ "$status" -eq 0 ]
}

@test "REQ-479: a backslash-escaped credential value is redacted whole" {
  R="$WORK/trunkrepo"
  mkrepo_default "$R" trunk

  run guard "$R" 'TOKEN=se\ cret git push origin trunk'
  [ "$status" -eq 2 ]

  run grep -c "cret" "$LOG"
  [ "$status" -ne 0 ]
  run jq -r '.detail' "$LOG"
  [ "$output" = "TOKEN=[redacted] git push origin trunk" ]
}

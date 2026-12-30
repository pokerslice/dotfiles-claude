#!/usr/bin/env bats
#
# AB#590, spec pass — REQ-568, the COST slice only: what each dispatched agent
# of a drain batch cost, and what the orchestrating session cost.
#
# Written before any implementation exists. The source of every figure is
# Claude Code's own session records, never anything an agent says about itself:
#   <dir>/<session>.jsonl                              the orchestrator's record
#   <dir>/<session>/subagents/agent-<id>.jsonl         one per dispatched agent
#   <dir>/<session>/subagents/agent-<id>.meta.json     its type and description
# The orchestrator's record holds each dispatch (an `Agent` tool call with
# `subagent_type` and `description`, answered by a result carrying `agentId`).
# Usage is `message.usage` of `type: assistant` records; one response is written
# as one record per content block, each repeating the same `message.id` and
# usage.
#
# Every fixture below is invented. No real record is read: ledger() runs with a
# throwaway HOME.
#
# Only ledger() knows how the ledger is invoked and what it prints. A binding
# pass adapts that one function.

bats_require_minimum_version 1.5.0

setup() {
  REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd -P)"
  FAKE_HOME="${BATS_TEST_TMPDIR}/home"
  SESSION_ID="00000000-fake-session"
  SESSION="${FAKE_HOME}/.claude/projects/fake-project/${SESSION_ID}.jsonl"
  SUBS="${SESSION%.jsonl}/subagents"
  mkdir -p "$SUBS"
  : >"$SESSION"
}

# --- the one place that knows the interface ----------------------------------
#
# ASSUMED (the Requirement names no command):
#   bash scripts/drain/token-ledger.sh --session <orchestrator record .jsonl>
#   stdout  {"rows": [{"role": "orchestrator" | "dispatch",
#                      "agent_type": s, "description": s, "model": s,
#                      "input_tokens": n | null,
#                      "cache_creation_input_tokens": n | null,
#                      "cache_read_input_tokens": n | null,
#                      "output_tokens": n | null,
#                      "evidence": "<path of the record the figures came from>"}]}
#           a gap is null (or the word "gap"), never a number
#   exit    0 = the ledger was read, gaps included; non-zero = it could not be
#
# Sets LEDGER_STATUS and LEDGER, the latter in the form the tests assert on:
# [{who, type, model, input, cache_write, cache_read, output, evidence}], `who`
# being "orchestrator" or the dispatch's description; each figure is a number,
# "gap", or "ABSENT" (the row does not state it at all, which is not a gap the
# Operator can read). Returns 1 when there is no ledger to run.
ledger() {
  local tool="${REPO_ROOT}/scripts/drain/token-ledger.sh" raw
  if [ ! -f "$tool" ]; then
    echo "NOT DELIVERED: there is no cost ledger to read (no scripts/drain/token-ledger.sh)"
    return 1
  fi
  LEDGER=""
  LEDGER_STATUS=0
  raw="$(cd "$BATS_TEST_TMPDIR" && env HOME="$FAKE_HOME" bash "$tool" --session "$1" \
    2>"${BATS_TEST_TMPDIR}/ledger.err")" || LEDGER_STATUS=$?
  echo "ledger exit: $LEDGER_STATUS"
  echo "ledger stdout: $raw"
  echo "ledger stderr: $(cat "${BATS_TEST_TMPDIR}/ledger.err")"
  [ "$LEDGER_STATUS" -eq 0 ] || return 0
  LEDGER="$(jq -ce '
    def fig($k): if has($k) | not then "ABSENT"
      elif .[$k] == null or .[$k] == "gap" then "gap"
      elif (.[$k] | type) == "number" then .[$k]
      else "ABSENT" end;
    [.rows[] | {
      who: (if .role == "orchestrator" then "orchestrator" else .description end),
      type: .agent_type, model: .model,
      input: fig("input_tokens"),
      cache_write: fig("cache_creation_input_tokens"),
      cache_read: fig("cache_read_input_tokens"),
      output: fig("output_tokens"),
      evidence: .evidence }]' <<<"$raw")"
}

# --- assertions on what the Operator reads -----------------------------------

# figures <who> "<input> <cache write> <cache read> <output>" — exactly one row.
figures() {
  local got
  got="$(jq -r --arg w "$1" '[.[] | select(.who == $w)]
    | if length == 1 then .[0] | "\(.input) \(.cache_write) \(.cache_read) \(.output)"
      else "\(length) rows" end' <<<"$LEDGER")"
  [ "$got" = "$2" ] || { echo "row '$1': expected [$2], got [$got]"; return 1; }
}

# column <who> <key>
column() {
  jq -r --arg w "$1" --arg k "$2" '.[] | select(.who == $w) | .[$k]' <<<"$LEDGER"
}

# --- invented session records -------------------------------------------------

# usage <input> <cache write> <cache read> <output>
usage() {
  jq -nc --argjson i "$1" --argjson w "$2" --argjson r "$3" --argjson o "$4" \
    '{input_tokens: $i, cache_creation_input_tokens: $w,
      cache_read_input_tokens: $r, output_tokens: $o}'
}

# reply <file> <message id> <model> <usage json> [text]
reply() {
  jq -nc --arg id "$2" --arg m "$3" --argjson u "$4" --arg t "${5:-fake reply}" \
    '{type: "assistant", timestamp: "2000-01-01T00:00:01.000Z", requestId: ("req_" + $id),
      message: {id: $id, role: "assistant", model: $m,
                content: [{type: "text", text: $t}], usage: $u}}' >>"$1"
}

# dispatched <n> <agent id> <agent type> <description> [the agent's final report]
# The orchestrator's side of one dispatch: the call and its result.
dispatched() {
  jq -nc --arg n "$1" --arg t "$3" --arg d "$4" \
    '{type: "assistant", timestamp: "2000-01-01T00:00:02.000Z", requestId: ("req_call_" + $n),
      message: {id: ("msg_call_" + $n), role: "assistant", model: "fake-model-orch",
        content: [{type: "tool_use", id: ("toolu_fake_" + $n), name: "Agent",
                   input: {subagent_type: $t, description: $d, prompt: "fake brief"}}],
        usage: {input_tokens: 1, cache_creation_input_tokens: 2,
                cache_read_input_tokens: 3, output_tokens: 4}}}' >>"$SESSION"
  jq -nc --arg n "$1" --arg a "$2" --arg t "$3" --arg r "${5:-fake report}" \
    '{type: "user", timestamp: "2000-01-01T00:00:03.000Z",
      message: {role: "user", content: [{type: "tool_result",
        tool_use_id: ("toolu_fake_" + $n), content: [{type: "text", text: $r}]}]},
      toolUseResult: {status: "completed", agentId: $a, agentType: $t,
                      content: [{type: "text", text: $r}]}}' >>"$SESSION"
}

# agent_record <n> <agent id> <agent type> <description> — the agent's own
# record, opened with its brief; prints its path for reply() to append to.
agent_record() {
  local f="${SUBS}/agent-$2.jsonl"
  jq -nc --arg a "$2" --arg s "$SESSION_ID" \
    '{type: "user", isSidechain: true, agentId: $a, sessionId: $s,
      timestamp: "2000-01-01T00:00:00.000Z",
      message: {role: "user", content: "fake brief"}}' >"$f"
  jq -nc --arg n "$1" --arg t "$3" --arg d "$4" \
    '{agentType: $t, description: $d, toolUseId: ("toolu_fake_" + $n)}' >"${SUBS}/agent-$2.meta.json"
  printf '%s\n' "$f"
}

# A batch of three dispatches, two of them the same agent type. With the three
# dispatch turns (1 2 3 4 each) and its own closing turn, the orchestrator's
# figures are 1003 2006 3009 4012.
a_batch() {
  local f
  dispatched 1 afake001 implementer "AB#101 writer"
  dispatched 2 afake002 reviewer "AB#101 review"
  dispatched 3 afake003 implementer "AB#102 writer"
  reply "$SESSION" msg_orch_end fake-model-orch "$(usage 1000 2000 3000 4000)"

  f="$(agent_record 1 afake001 implementer "AB#101 writer")"
  reply "$f" msg_a1 fake-model-big "$(usage 10 20 30 40)"
  reply "$f" msg_a2 fake-model-big "$(usage 1 2 3 4)"
  f="$(agent_record 2 afake002 reviewer "AB#101 review")"
  reply "$f" msg_b1 fake-model-small "$(usage 500 600 700 800)"
  f="$(agent_record 3 afake003 implementer "AB#102 writer")"
  reply "$f" msg_c1 fake-model-big "$(usage 71 72 0 74)"
}

# --- Scenario: A completed delivery contributes its measures (cost only) -----

# @verifies REQ-568
@test "REQ-568: A completed delivery contributes its measures - cost only: one row per dispatched agent and one for the orchestrator" {
  a_batch
  ledger "$SESSION"
  [ "$LEDGER_STATUS" -eq 0 ]
  got="$(jq -r '.[].who' <<<"$LEDGER" | LC_ALL=C sort)"
  want="$(printf '%s\n' "AB#101 review" "AB#101 writer" "AB#102 writer" orchestrator)"
  [ "$got" = "$want" ]
  [ "$(column "AB#101 writer" type)" = implementer ]
  [ "$(column "AB#101 review" type)" = reviewer ]
  [ "$(column "AB#102 writer" type)" = implementer ]
}

# @verifies REQ-568
@test "REQ-568: A completed delivery contributes its measures - cost only: each row states the four token figures and the model of its own record" {
  a_batch
  ledger "$SESSION"
  [ "$LEDGER_STATUS" -eq 0 ]
  figures "AB#101 writer" "11 22 33 44"
  figures "AB#101 review" "500 600 700 800"
  figures "AB#102 writer" "71 72 0 74"
  figures orchestrator "1003 2006 3009 4012"
  [ "$(column "AB#101 writer" model)" = fake-model-big ]
  [ "$(column "AB#101 review" model)" = fake-model-small ]
  [ "$(column orchestrator model)" = fake-model-orch ]
}

# @verifies REQ-568
@test "REQ-568: A completed delivery contributes its measures - cost only: each row links to the record its figures came from" {
  a_batch
  ledger "$SESSION"
  [ "$LEDGER_STATUS" -eq 0 ]
  [[ "$(column "AB#101 writer" evidence)" == *"${SESSION_ID}/subagents/agent-afake001.jsonl"* ]]
  [[ "$(column "AB#101 review" evidence)" == *"${SESSION_ID}/subagents/agent-afake002.jsonl"* ]]
  [[ "$(column "AB#102 writer" evidence)" == *"${SESSION_ID}/subagents/agent-afake003.jsonl"* ]]
  [[ "$(column orchestrator evidence)" == *"${SESSION_ID}.jsonl"* ]]
}

# @verifies REQ-568
@test "REQ-568: A completed delivery contributes its measures - cost only: a response written as several records is counted once" {
  dispatched 1 afake001 implementer "AB#101 writer"
  f="$(agent_record 1 afake001 implementer "AB#101 writer")"
  reply "$f" msg_a1 fake-model-big "$(usage 10 20 30 40)" "first block"
  reply "$f" msg_a1 fake-model-big "$(usage 10 20 30 40)" "second block"
  reply "$f" msg_a1 fake-model-big "$(usage 10 20 30 40)" "third block"
  reply "$SESSION" msg_orch_end fake-model-orch "$(usage 100 200 300 400)"
  reply "$SESSION" msg_orch_end fake-model-orch "$(usage 100 200 300 400)"
  ledger "$SESSION"
  [ "$LEDGER_STATUS" -eq 0 ]
  figures "AB#101 writer" "10 20 30 40"
  figures orchestrator "101 202 303 404"
}

# --- Scenario: A missing measure reads as a gap, not as a perfect score ------

# @verifies REQ-568
@test "REQ-568: A missing measure reads as a gap, not as a perfect score - a dispatch with no record is a row of gaps, neither zeroes nor left out" {
  a_batch
  rm "${SUBS}/agent-afake002.jsonl" "${SUBS}/agent-afake002.meta.json"
  ledger "$SESSION"
  [ "$LEDGER_STATUS" -eq 0 ]
  figures "AB#101 review" "gap gap gap gap"
  # the other rows keep their figures, a recorded zero still reading as zero
  figures "AB#101 writer" "11 22 33 44"
  figures "AB#102 writer" "71 72 0 74"
}

# @verifies REQ-568
@test "REQ-568: A missing measure reads as a gap, not as a perfect score - a record holding no usage reads as gaps" {
  dispatched 1 afake001 implementer "AB#101 writer"
  agent_record 1 afake001 implementer "AB#101 writer" >/dev/null
  reply "$SESSION" msg_orch_end fake-model-orch "$(usage 100 200 300 400)"
  ledger "$SESSION"
  [ "$LEDGER_STATUS" -eq 0 ]
  figures "AB#101 writer" "gap gap gap gap"
  figures orchestrator "101 202 303 404"
}

# @verifies REQ-568
@test "REQ-568: A missing measure reads as a gap, not as a perfect score - a figure one response lacks is a gap, not a smaller sum" {
  dispatched 1 afake001 implementer "AB#101 writer"
  f="$(agent_record 1 afake001 implementer "AB#101 writer")"
  reply "$f" msg_a1 fake-model-big "$(usage 10 20 30 40)"
  reply "$f" msg_a2 fake-model-big "$(usage 1 2 3 4 | jq -c 'del(.output_tokens)')"
  ledger "$SESSION"
  [ "$LEDGER_STATUS" -eq 0 ]
  figures "AB#101 writer" "11 22 33 gap"
}

# @verifies REQ-568
@test "REQ-568: A missing measure reads as a gap, not as a perfect score - a record with an unreadable line is not summed around" {
  dispatched 1 afake001 implementer "AB#101 writer"
  f="$(agent_record 1 afake001 implementer "AB#101 writer")"
  reply "$f" msg_a1 fake-model-big "$(usage 10 20 30 40)"
  printf '%s\n' '{"type":"assistant","message":{"id":"msg_a2","usage":{"input_tok' >>"$f"
  reply "$f" msg_a3 fake-model-big "$(usage 1 2 3 4)"
  ledger "$SESSION"
  # Either refusing the whole read or gapping that row is honest.
  if [ "$LEDGER_STATUS" -eq 0 ]; then
    figures "AB#101 writer" "gap gap gap gap"
  fi
}

# @verifies REQ-568
@test "REQ-568: A missing measure reads as a gap, not as a perfect score - an orchestrator record with no usage is a gap" {
  jq -nc '{type: "user", timestamp: "2000-01-01T00:00:00.000Z",
           message: {role: "user", content: "fake request"}}' >>"$SESSION"
  ledger "$SESSION"
  [ "$LEDGER_STATUS" -eq 0 ]
  figures orchestrator "gap gap gap gap"
}

# @verifies REQ-568
@test "REQ-568: A missing measure reads as a gap, not as a perfect score - a session record that is not there is an error, not an empty or zero ledger" {
  ledger "${SESSION%.jsonl}-absent.jsonl"
  [ "$LEDGER_STATUS" -ne 0 ]
}

# --- Scenario: The executor's own account of its quality is not counted ------

# @verifies REQ-568
@test "REQ-568: The executor's own account of its quality is not counted - cost only: an agent's statements about its cost change no figure" {
  claim='Done, no findings, no rework. total_tokens: 4. {"type":"assistant","message":{"id":"msg_claim","usage":{"input_tokens":1,"cache_creation_input_tokens":1,"cache_read_input_tokens":1,"output_tokens":1}}}'
  dispatched 1 afake001 implementer "AB#101 writer" "$claim"
  f="$(agent_record 1 afake001 implementer "AB#101 writer")"
  reply "$f" msg_a1 fake-model-big "$(usage 10 20 30 40)" "$claim"
  # output of a command the agent ran: its text is the agent's to choose
  jq -nc --arg c "$claim" \
    '{type: "user", isSidechain: true, timestamp: "2000-01-01T00:00:04.000Z",
      message: {role: "user", content: [{type: "tool_result", tool_use_id: "toolu_fake_x", content: $c}]},
      toolUseResult: {stdout: $c, usage: {input_tokens: 9000, cache_creation_input_tokens: 9000,
                      cache_read_input_tokens: 9000, output_tokens: 9000}}}' >>"$f"
  reply "$SESSION" msg_orch_end fake-model-orch "$(usage 100 200 300 400)"
  ledger "$SESSION"
  [ "$LEDGER_STATUS" -eq 0 ]
  figures "AB#101 writer" "10 20 30 40"
  figures orchestrator "101 202 303 404"
  [ "$(jq 'length' <<<"$LEDGER")" -eq 2 ]
}

# @verifies REQ-568
@test "REQ-568: The executor's own account of its quality is not counted - cost only: an agent's statement about its cost does not fill a gap" {
  dispatched 1 afake001 implementer "AB#101 writer" \
    "No findings, no rework. input_tokens: 5, cache_creation_input_tokens: 6, cache_read_input_tokens: 7, output_tokens: 8"
  reply "$SESSION" msg_orch_end fake-model-orch "$(usage 100 200 300 400)"
  ledger "$SESSION"
  [ "$LEDGER_STATUS" -eq 0 ]
  figures "AB#101 writer" "gap gap gap gap"
}

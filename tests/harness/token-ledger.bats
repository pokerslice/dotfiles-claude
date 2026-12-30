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

# =============================================================================
# Unit tests of scripts/drain/token-ledger.sh (AB#590). They read its own
# output, not the adapted form above. All records are invented.
# =============================================================================

# raw_ledger <argument>... — sets RAW_STATUS, RAW (stdout) and RAW_ERR.
raw_ledger() {
  RAW_STATUS=0
  RAW="$(cd "$BATS_TEST_TMPDIR" && env HOME="$FAKE_HOME" \
    bash "${REPO_ROOT}/scripts/drain/token-ledger.sh" "$@" 2>"${BATS_TEST_TMPDIR}/raw.err")" || RAW_STATUS=$?
  RAW_ERR="$(cat "${BATS_TEST_TMPDIR}/raw.err")"
  echo "exit $RAW_STATUS; stdout: $RAW; stderr: $RAW_ERR"
}

# says <jq filter> <expected, compact JSON>
says() {
  local got
  got="$(jq -c "$1" <<<"$RAW")"
  [ "$got" = "$2" ] || { echo "$1: expected [$2], got [$got]"; return 1; }
}

# reply_at <file> <message id> <time | null> <usage json> [model]
reply_at() {
  jq -nc --arg id "$2" --arg t "$3" --argjson u "$4" --arg m "${5:-fake-model}" \
    '{type: "assistant", timestamp: (if $t == "null" then null else $t end),
      message: {id: $id, role: "assistant", model: $m, content: [], usage: $u}}' >>"$1"
}

# call_at <time | null> <n> <agent id | ""> <description> [tool]
# A call that costs the orchestrator nothing here, and its result.
call_at() {
  jq -nc --arg t "$1" --arg n "$2" --arg d "$4" --arg tool "${5:-Agent}" \
    '{type: "assistant", timestamp: (if $t == "null" then null else $t end),
      message: {id: ("msg_call_" + $n), role: "assistant", model: "fake-model",
        content: [{type: "tool_use", id: ("toolu_fake_" + $n), name: $tool,
                   input: {subagent_type: "implementer", description: $d}}],
        usage: {input_tokens: 0, cache_creation_input_tokens: 0,
                cache_read_input_tokens: 0, output_tokens: 0}}}' >>"$SESSION"
  jq -nc --arg n "$2" --arg a "$3" \
    '{type: "user", timestamp: "2000-01-01T00:00:03.000Z",
      message: {role: "user", content: [{type: "tool_result", tool_use_id: ("toolu_fake_" + $n),
                                         is_error: ($a == ""), content: "fake"}]},
      toolUseResult: (if $a == "" then "fake refusal" else {status: "async_launched", agentId: $a} end)}' >>"$SESSION"
}

@test "token-ledger: turns, peak context, compactions, models and times of a row" {
  reply_at "$SESSION" msg_1 2000-01-01T00:00:10.000Z "$(usage 1 100 5 1)" fake-model-b
  reply_at "$SESSION" msg_1 2000-01-01T00:00:11.000Z "$(usage 1 100 5 1)" fake-model-b
  jq -nc '{type: "system", subtype: "compact_boundary", timestamp: "2000-01-01T00:00:12.000Z"}' >>"$SESSION"
  reply_at "$SESSION" msg_2 2000-01-01T00:00:20.000Z "$(usage 900 40 50 1)" fake-model-a
  reply_at "$SESSION" msg_2 2000-01-01T00:00:25.500Z "$(usage 900 40 50 1)" fake-model-a
  raw_ledger --session "$SESSION"
  [ "$RAW_STATUS" -eq 0 ]
  says '.rows[0] | [.turns, .peak_context, .compactions, .model]' '[2,105,1,"fake-model-a, fake-model-b"]'
  says '.rows[0] | [.first, .last]' '["2000-01-01T00:00:10.000Z","2000-01-01T00:00:25.500Z"]'
}

@test "token-ledger: a row that cannot know its figures has null turns, peak, model and times too, with the reason" {
  call_at 2000-01-01T00:00:02.000Z 1 afake001 "AB#101 round-1 implementer"
  raw_ledger --session "$SESSION"
  [ "$RAW_STATUS" -eq 0 ]
  says '.rows[1] | [.turns, .peak_context, .compactions, .model, .first, .last, .evidence]' '[null,null,null,null,null,null,null]'
  says '.rows[1].gaps | length' 1
}

@test "token-ledger: a response whose lines disagree on a figure leaves that figure a gap" {
  reply_at "$SESSION" msg_1 2000-01-01T00:00:10.000Z "$(usage 1 2 3 4)"
  reply_at "$SESSION" msg_1 2000-01-01T00:00:10.000Z "$(usage 1 2 3 5)"
  raw_ledger --session "$SESSION"
  says '.rows[0] | [.turns, .input_tokens, .output_tokens]' '[1,1,null]'
  says '.rows[0].gaps | length' 1
}

@test "token-ledger: a line the client wrote itself is no turn and no model, unless it states a cost" {
  reply_at "$SESSION" msg_1 2000-01-01T00:00:10.000Z "$(usage 1 2 3 4)"
  reply_at "$SESSION" fake-uuid 2000-01-01T00:00:11.000Z "$(usage 0 0 0 0)" "<synthetic>"
  raw_ledger --session "$SESSION"
  says '.rows[0] | [.turns, .model, .last]' '[1,"fake-model","2000-01-01T00:00:10.000Z"]'
  reply_at "$SESSION" fake-uuid-2 2000-01-01T00:00:12.000Z "$(usage 0 0 0 7)" "<synthetic>"
  raw_ledger --session "$SESSION"
  says '.rows[0] | [.turns, .output_tokens]' '[2,11]'
}

@test "token-ledger: the window includes both edges, and an agent launched in it with its whole record" {
  reply_at "$SESSION" msg_before 2000-01-01T00:59:59.999Z "$(usage 1 0 0 0)"
  reply_at "$SESSION" msg_from 2000-01-01T01:00:00.000Z "$(usage 10 0 0 0)"
  reply_at "$SESSION" msg_to 2000-01-01T02:00:00.999Z "$(usage 100 0 0 0)"
  reply_at "$SESSION" msg_after 2000-01-01T02:00:01.000Z "$(usage 1000 0 0 0)"
  call_at 2000-01-01T00:30:00.000Z 1 afake001 "AB#101 round-1 implementer"
  call_at 2000-01-01T01:30:00.000Z 2 afake002 "AB#102 round-1 implementer"
  call_at 2000-01-01T03:00:00.000Z 3 afake003 "AB#103 round-1 implementer"
  reply_at "${SUBS}/agent-afake001.jsonl" msg_a 2000-01-01T01:30:00.000Z "$(usage 5 0 0 0)"
  reply_at "${SUBS}/agent-afake002.jsonl" msg_b 2000-01-01T01:31:00.000Z "$(usage 6 0 0 0)"
  reply_at "${SUBS}/agent-afake002.jsonl" msg_c 2000-01-01T09:00:00.000Z "$(usage 60 0 0 0)"

  raw_ledger --session "$SESSION" --from 2000-01-01T01:00:00Z --to 2000-01-01T02:00:00Z
  [ "$RAW_STATUS" -eq 0 ]
  says '.rows[0].input_tokens' 110
  says '[.rows[1:][] | [.item, .input_tokens]]' '[["AB#102",66]]'
  says '.outside_window' 2
  says '.window' '{"from":"2000-01-01T01:00:00.000Z","to":"2000-01-01T02:00:00.999Z"}'

  # one end open
  raw_ledger --session "$SESSION" --from 2000-01-01T01:00:00Z
  says '.rows[0].input_tokens' 1110
  says '[.rows[1:][].item]' '["AB#102","AB#103"]'

  # no window: the whole session, and the ledger says so
  raw_ledger --session "$SESSION"
  says '.rows[0].input_tokens' 1111
  says '[(.rows | length), .outside_window, .window.from, .window.to]' '[4,0,null,null]'

  # nothing in the window is a gap, not a zero
  raw_ledger --session "$SESSION" --from 2001-01-01T00:00:00Z
  says '[.rows[] | [.role, .turns, .input_tokens]]' '[["orchestrator",null,null]]'
}

@test "token-ledger: what has no readable time is not left out of a window silently" {
  reply_at "$SESSION" msg_1 2000-01-01T01:00:00.000Z "$(usage 10 0 0 0)"
  reply_at "$SESSION" msg_2 null "$(usage 100 0 0 0)"
  call_at null 1 afake001 "AB#101 round-1 implementer"
  reply_at "${SUBS}/agent-afake001.jsonl" msg_a null "$(usage 5 0 0 0)"
  raw_ledger --session "$SESSION" --from 2000-01-01T00:00:00Z --to 2000-01-01T02:00:00Z
  [ "$RAW_STATUS" -eq 0 ]
  says '.rows[0] | [.input_tokens, (.gaps | length)]' '[null,1]'
  says '.rows[1] | [.item, .input_tokens, .first, (.gaps | length)]' '["AB#101",5,null,2]'
}

@test "token-ledger: an item is read from the one description shape, and any other is listed as unattributed" {
  local n=0 d
  while IFS= read -r d; do
    n=$((n + 1))
    call_at 2000-01-01T00:00:02.000Z "$n" "afake00$n" "$d"
  done <<'DESCRIPTIONS'
AB#101 round-1 implementer
AB#102 round-0 test-writer (spec pass)
AB#103 round-12 security-reviewer
AB#104 review
AB#105 round-x reviewer
see AB#106 round-1 reviewer
AB#107 round-1
DESCRIPTIONS
  call_at 2000-01-01T00:00:02.000Z 8 afake008 $'fake\nAB#108 round-1 reviewer'
  raw_ledger --session "$SESSION"
  says '[.rows[1:][] | [.item, .round]]' '[["AB#101",1],["AB#102",0],["AB#103",12],["unattributed",null],["unattributed",null],["unattributed",null],["unattributed",null],["unattributed",null]]'
  [[ "$RAW_ERR" == *"8 agent(s), 5 unattributed"* ]]
}

@test "token-ledger: agents started by an agent or a skill are listed once each, with who started them" {
  call_at 2000-01-01T00:00:02.000Z 1 afake001 "AB#101 round-1 implementer"
  call_at 2000-01-01T01:00:00.000Z 2 afake002 "fake skill" Skill
  # a skill that ran in the conversation itself started no agent
  call_at 2000-01-01T01:00:00.000Z 3 "" "fake inline skill" Skill
  reply_at "${SUBS}/agent-afake001.jsonl" msg_a 2000-01-01T00:00:03.000Z "$(usage 1 0 0 0)"
  reply_at "${SUBS}/agent-afake002.jsonl" msg_b 2000-01-01T01:00:01.000Z "$(usage 10 0 0 0)"
  # started late by the first agent; its meta.json names the parent, no call does
  reply_at "${SUBS}/agent-afake003.jsonl" msg_c 2000-01-01T05:00:00.000Z "$(usage 100 0 0 0)"
  jq -nc '{agentType: "fake-type", description: "fake nested", name: "fake", parentAgentId: "afake001",
           spawnDepth: 2, finished: true}' >"${SUBS}/agent-afake003.meta.json"
  # neighbours that are not agents
  mkdir "${SUBS}/model-calls"
  jq -nc '{}' | tee "${SUBS}/agent-afake002.forked-skill.json" "${SUBS}/agent-afake002.forked-skill.marker.json" \
    "${SUBS}/model-calls/calls.jsonl.record" >/dev/null

  raw_ledger --session "$SESSION"
  says '[.rows[1:][] | [.agent_id, .started_by, .spawn_depth, .finished, .input_tokens]]' \
    '[["afake001","orchestrator",null,null,1],["afake003","afake001",2,true,100],["afake002","skill",null,null,10]]'
  says '.skipped_files' 0

  # the nested agent goes with the one the session launched
  raw_ledger --session "$SESSION" --to 2000-01-01T00:30:00Z
  says '[.rows[1:][].agent_id]' '["afake001","afake003"]'
}

@test "token-ledger: a response copied into a forked agent's record is counted once, with the orchestrator" {
  reply_at "$SESSION" msg_shared 2000-01-01T00:00:01.000Z "$(usage 1000 0 0 0)"
  call_at 2000-01-01T00:00:02.000Z 1 afake001 "AB#101 round-1 implementer"
  reply_at "${SUBS}/agent-afake001.jsonl" msg_shared 2000-01-01T00:00:01.000Z "$(usage 1000 0 0 0)"
  reply_at "${SUBS}/agent-afake001.jsonl" msg_own 2000-01-01T00:00:03.000Z "$(usage 7 0 0 0)"
  raw_ledger --session "$SESSION"
  says '[.rows[].input_tokens]' '[1000,7]'
}

@test "token-ledger: a call that started no agent is a row of gaps" {
  call_at 2000-01-01T00:00:02.000Z 1 "" "AB#101 round-1 implementer"
  raw_ledger --session "$SESSION"
  says '.rows[1] | [.item, .agent_id, .turns, (.gaps | length)]' '["AB#101",null,null,1]'
}

@test "token-ledger: an unreadable meta.json leaves the row and its figures, and is named" {
  reply_at "${SUBS}/agent-afake001.jsonl" msg_a 2000-01-01T00:00:03.000Z "$(usage 7 0 0 0)"
  printf '{"agentType": ' >"${SUBS}/agent-afake001.meta.json"
  raw_ledger --session "$SESSION"
  [ "$RAW_STATUS" -eq 0 ]
  says '.rows[1] | [.item, .agent_type, .input_tokens, .gaps]' \
    '["unattributed",null,7,["the agent meta.json cannot be read"]]'
}

@test "token-ledger: a batch over two sessions has an orchestrator row for each, a missing record as a gap" {
  local second="${SESSION%/*}/11111111-fake-session.jsonl"
  reply_at "$SESSION" msg_1 2000-01-01T00:00:01.000Z "$(usage 1 0 0 0)"
  reply_at "$second" msg_2 2000-01-02T00:00:01.000Z "$(usage 20 0 0 0)"
  raw_ledger --session "$SESSION" --session "$second"
  says '[.rows[] | [.role, .session, .input_tokens]]' \
    '[["orchestrator","00000000-fake-session",1],["orchestrator","11111111-fake-session",20]]'
  rm "$second"
  raw_ledger --session "$SESSION" --session "$second"
  [ "$RAW_STATUS" -eq 0 ]
  says '[.rows[] | [.input_tokens, .evidence == null]]' '[[1,false],[null,true]]'
}

@test "token-ledger: no id and no symlink in the records makes it read a file outside the session's folder" {
  local outside="${FAKE_HOME}/outside.jsonl"
  reply_at "$outside" msg_out 2000-01-01T00:00:03.000Z "$(usage 4242 0 0 0)"
  call_at 2000-01-01T00:00:02.000Z 1 "x/../../../../../../outside" "AB#101 round-1 implementer"
  call_at 2000-01-01T00:00:03.000Z 2 afake002 "AB#102 round-1 implementer"
  # the folder the crafted id would climb out of
  mkdir "${SUBS}/agent-x"
  ln -s "$outside" "${SUBS}/agent-afake002.jsonl"
  raw_ledger --session "$SESSION"
  [ "$RAW_STATUS" -eq 0 ]
  [[ "$RAW" != *4242* ]]
  says '[.rows[1:][] | [.item, .input_tokens, .evidence]]' '[["AB#101",null,null],["AB#102",null,null]]'

  # nor is a linked agents' folder followed
  mv "$SUBS" "${FAKE_HOME}/elsewhere"
  rm "${FAKE_HOME}/elsewhere/agent-afake002.jsonl"
  mv "$outside" "${FAKE_HOME}/elsewhere/agent-afake002.jsonl"
  ln -s "${FAKE_HOME}/elsewhere" "$SUBS"
  raw_ledger --session "$SESSION"
  [[ "$RAW" != *4242* ]]
  says '.skipped_files' 1
}

@test "token-ledger: text from a record is printed escaped, and is never run" {
  local d
  d="$(printf 'fake \033]0;x\007 \302\233 \342\200\256 $(touch pwned) `touch pwned` %%s\177')"
  call_at 2000-01-01T00:00:02.000Z 1 afake001 "$d"
  raw_ledger --session "$SESSION"
  [ "$RAW_STATUS" -eq 0 ]
  # nothing but newlines and printable ASCII, on either stream
  [ -z "$(printf '%s%s' "$RAW" "$RAW_ERR" | LC_ALL=C tr -d '\n -~')" ]
  # and no text is lost
  [ "$(jq -r '.rows[1].description' <<<"$RAW")" = "$d" ]
  [ -z "$(find "$BATS_TEST_TMPDIR" -name pwned)" ]
}

@test "token-ledger: a run leaves no file behind and changes none" {
  a_batch
  mkdir "${BATS_TEST_TMPDIR}/tmp"
  before="$(cd "$FAKE_HOME" && find . -type f -exec cksum {} + | LC_ALL=C sort)"
  TMPDIR="${BATS_TEST_TMPDIR}/tmp" raw_ledger --session "$SESSION"
  [ "$RAW_STATUS" -eq 0 ]
  [ "$(cd "$FAKE_HOME" && find . -type f -exec cksum {} + | LC_ALL=C sort)" = "$before" ]
  [ -z "$(ls -A "${BATS_TEST_TMPDIR}/tmp")" ]
}

@test "token-ledger: a wrong call is a usage error with nothing on stdout" {
  local args
  : >"${BATS_TEST_TMPDIR}/plain.txt"
  for args in "" "--session" "--session ${BATS_TEST_TMPDIR}/plain.txt" "--session $SESSION --session $SESSION" \
    "--session $SESSION --from yesterday" "--session $SESSION --to 2000-13-01T00:00:00Z" \
    "--session $SESSION --from 2000-01-01T00:00:00+01:00" \
    "--session $SESSION --from 2000-01-02T00:00:00Z --to 2000-01-01T00:00:00Z" "--session $SESSION --fake"; do
    # shellcheck disable=SC2086 # split on purpose: the paths hold no space
    raw_ledger $args
    [ "$RAW_STATUS" -eq 64 ] || { echo "not a usage error: [$args]"; return 1; }
    [ -z "$RAW" ]
  done
}

# --- added by the binding pass ----------------------------------------------

# @verifies REQ-568
@test "REQ-568: A missing measure reads as a gap, not as a perfect score - a figure that is no token count is a gap, not part of a sum" {
  local bad
  for bad in '"5"' -5 1.5 9007199254740993; do
    : >"$SESSION"
    reply_at "$SESSION" msg_1 2000-01-01T00:00:01.000Z "$(usage 10 20 30 40)"
    # written as text: jq would round the number before the ledger saw it
    printf '{"type":"assistant","message":{"id":"msg_2","model":"fake-model","usage":{"input_tokens":%s,"cache_creation_input_tokens":2,"cache_read_input_tokens":3,"output_tokens":0}}}\n' \
      "$bad" >>"$SESSION"
    raw_ledger --session "$SESSION"
    says '.rows[0] | [.input_tokens, .cache_creation_input_tokens, .cache_read_input_tokens, .output_tokens]' \
      '[null,22,33,40]'
    says '.rows[0].gaps | map(select(test("input_tokens$"))) | length' 1
  done
}

@test "token-ledger: a lacking cache figure, model or time also leaves what is derived from it a gap" {
  reply_at "$SESSION" msg_1 2000-01-01T00:00:10.000Z "$(usage 1 100 5 1)"
  reply_at "$SESSION" msg_2 2000-01-01T00:00:20.000Z "$(usage 1 2 3 1 | jq -c 'del(.cache_read_input_tokens)')"
  raw_ledger --session "$SESSION"
  says '.rows[0] | [.peak_context, .cache_creation_input_tokens]' '[null,102]'

  : >"$SESSION"
  reply_at "$SESSION" msg_1 2000-01-01T00:00:10.000Z "$(usage 1 2 3 4)"
  jq -nc --argjson u "$(usage 1 2 3 4)" '{type: "assistant", message: {id: "msg_2", usage: $u}}' >>"$SESSION"
  raw_ledger --session "$SESSION"
  says '.rows[0] | [.model, .first, .last, .input_tokens]' '[null,null,null,2]'
  says '.rows[0].gaps | length' 2

  # one line of a response states a time, another none
  : >"$SESSION"
  reply_at "$SESSION" msg_1 2000-01-01T00:00:10.000Z "$(usage 1 2 3 4)"
  reply_at "$SESSION" msg_1 null "$(usage 1 2 3 4)"
  raw_ledger --session "$SESSION"
  says '.rows[0] | [.turns, .first]' '[1,null]'
}

@test "token-ledger: blank lines and CRLF endings cost no figure, a last line cut short costs all, an empty record states none" {
  local whole
  reply_at "$SESSION" msg_1 2000-01-01T00:00:10.000Z "$(usage 1 2 3 4)"
  whole="$(cat "$SESSION")"
  printf '\r\n%s\r\n   \n\n' "$whole" >"$SESSION"
  raw_ledger --session "$SESSION"
  says '.rows[0] | [.turns, .input_tokens, .gaps]' '[1,1,[]]'

  # as a record still being written ends: no newline
  printf '%s' '{"type":"assistant","message":{"id":"msg_2"' >>"$SESSION"
  raw_ledger --session "$SESSION"
  says '.rows[0] | [.turns, .input_tokens, .output_tokens]' '[null,null,null]'
  says '.rows[0].gaps' '["1 line(s) of the record cannot be read"]'

  : >"$SESSION"
  raw_ledger --session "$SESSION"
  [ "$RAW_STATUS" -eq 0 ]
  says '.rows[0] | [.input_tokens, .gaps]' '[null,["the record holds no response"]]'
}

@test "token-ledger: the reason for a gap names a missing session record and an agent record that is no regular file" {
  reply_at "$SESSION" msg_1 2000-01-01T00:00:10.000Z "$(usage 1 2 3 4)"
  mkdir "${SUBS}/agent-afake001.jsonl"
  raw_ledger --session "$SESSION" --session "${SESSION%/*}/absent.jsonl"
  [ "$RAW_STATUS" -eq 0 ]
  says '[.rows[] | select(.input_tokens == null) | .gaps]' \
    '[["the session record is missing or cannot be read"],["the agent record is not a readable regular file"]]'
}

@test "token-ledger: an agents' folder that cannot be listed is no ledger, not a ledger without agents" {
  [ "$(id -u)" -ne 0 ] || skip "root lists any folder"
  reply_at "$SESSION" msg_1 2000-01-01T00:00:10.000Z "$(usage 1 2 3 4)"
  chmod 000 "$SUBS"
  raw_ledger --session "$SESSION"
  chmod 700 "$SUBS"
  [ "$RAW_STATUS" -eq 65 ]
  [ -z "$RAW" ]
}

@test "token-ledger: an agent goes with its launcher also when that is outside the window, and a broken chain ends" {
  call_at 2000-01-01T00:30:00.000Z 1 afake001 "AB#101 round-1 implementer"
  # afake002 was started by afake001 and worked inside the window
  reply_at "${SUBS}/agent-afake002.jsonl" msg_b 2000-01-01T01:30:00.000Z "$(usage 5 0 0 0)"
  jq -nc '{parentAgentId: "afake001", spawnDepth: 2}' >"${SUBS}/agent-afake002.meta.json"
  # two that name each other, and one whose parent is not there
  local a
  for a in "afake003 afake004" "afake004 afake003" "afake005 afake999"; do
    reply_at "${SUBS}/agent-${a% *}.jsonl" "msg_${a% *}" 2000-01-01T01:30:00.000Z "$(usage 7 0 0 0)"
    jq -nc --arg p "${a#* }" '{parentAgentId: $p, spawnDepth: 2}' >"${SUBS}/agent-${a% *}.meta.json"
  done
  # compacted once outside the window and once inside
  for a in 00:10:00 01:10:00; do
    jq -nc --arg t "2000-01-01T${a}.000Z" '{type: "system", subtype: "compact_boundary", timestamp: $t}' >>"$SESSION"
  done
  reply_at "$SESSION" msg_1 2000-01-01T01:00:00.000Z "$(usage 1 0 0 0)"

  raw_ledger --session "$SESSION" --from 2000-01-01T01:00:00Z
  [ "$RAW_STATUS" -eq 0 ]
  says '[.rows[1:][] | [.agent_id, .started_by]]' \
    '[["afake003","afake004"],["afake004","afake003"],["afake005","afake999"]]'
  says '.outside_window' 2
  says '.rows[0].compactions' 1
}

@test "token-ledger: a description that only resembles the shape is unattributed" {
  local n=0 d
  while IFS= read -r d; do
    n=$((n + 1))
    call_at 2000-01-01T00:00:02.000Z "$n" "afake00$n" "$d"
  done <<'DESCRIPTIONS'
ab#101 round-1 implementer
AB#0101 round-1 implementer
AB#101 round-01 implementer
AB#101  round-1 implementer
AB#101 Round-1 implementer
 AB#101 round-1 implementer
DESCRIPTIONS
  raw_ledger --session "$SESSION"
  says '[.rows[1:][] | .item] | [length, unique]' '[6,["unattributed"]]'
}

@test "token-ledger: the examples of dispatch.md section 4 are attributed as that section says" {
  local n=0 d doc="${REPO_ROOT}/home/skills/drain/references/dispatch.md"
  while IFS= read -r d; do
    n=$((n + 1))
    call_at 2000-01-01T00:00:02.000Z "$n" "afake00$n" "$d"
  # shellcheck disable=SC2016 # backticks are the text searched for
  done < <(sed -n '/^## 4\. /,$p' "$doc" | grep -o '`AB#[0-9][^`]*`' | tr -d '`')
  raw_ledger --session "$SESSION"
  says '[.rows[1:][] | [.item, .round]]' '[["AB#590",1],["AB#590",0]]'
}

@test "token-ledger: a relative --session, in a folder with a space and a leading dash, gives absolute evidence" {
  local dir="${BATS_TEST_TMPDIR}/-fake dir" first
  mkdir -p "$dir/-s/subagents"
  dir="$(cd -- "$dir" && pwd -P)"
  reply_at "$dir/-s.jsonl" msg_1 2000-01-01T00:00:10.000Z "$(usage 1 2 3 4)"
  reply_at "$dir/-s/subagents/agent-afake001.jsonl" msg_a 2000-01-01T00:00:11.000Z "$(usage 5 0 0 0)"
  raw_ledger --session "-fake dir/-s.jsonl"
  [ "$RAW_STATUS" -eq 0 ]
  says '[.rows[].evidence]' "$(jq -nc --arg d "$dir" '[$d + "/-s.jsonl", $d + "/-s/subagents/agent-afake001.jsonl"]')"

  # the same input gives the same ledger, byte for byte
  first="$RAW"
  raw_ledger --session "-fake dir/-s.jsonl"
  [ "$RAW" = "$first" ]

  # one record spelled two ways is still one record
  raw_ledger --session "-fake dir/-s.jsonl" --session "$dir/-s.jsonl"
  [ "$RAW_STATUS" -eq 64 ]
}

# --- fix round 2: each fails on 2a3a895 for the reason its name gives ---------

# compacted <file> <time>
compacted() {
  jq -nc --arg t "$2" '{type: "system", subtype: "compact_boundary", timestamp: $t}' >>"$1"
}

# meta <agent id> <json> — the agent's meta.json
meta() { jq -c . <<<"$2" >"${SUBS}/agent-$1.meta.json"; }

# launch <file> <time> <n> <agent id | ""> <description> — call_at, in any record
launch() { SESSION="$1" call_at "$2" "$3" "$4" "$5"; }

T0=2000-01-01T00

@test "token-ledger: a compacted row keeps its figures and says in gaps that they are lower bounds" {
  reply_at "$SESSION" msg_1 "$T0:00:01.000Z" "$(usage 10 0 0 1)"
  compacted "$SESSION" "$T0:00:02.000Z"
  call_at "$T0:00:03.000Z" 1 afake001 "AB#101 round-1 implementer"
  reply_at "${SUBS}/agent-afake001.jsonl" msg_a "$T0:00:04.000Z" "$(usage 5 0 0 1)"
  compacted "${SUBS}/agent-afake001.jsonl" "$T0:00:05.000Z"
  compacted "${SUBS}/agent-afake001.jsonl" "$T0:00:06.000Z"
  raw_ledger --session "$SESSION"
  says '[.rows[] | [.input_tokens, .compactions, (.gaps | length)]]' '[[10,1,1],[5,2,1]]' || return 1
  says '[.rows[].gaps[0] | test("compacted [12] time.*summary call.*lower bounds")]' '[true,true]' || return 1
  # and under a window only a compaction inside it counts against the orchestrator
  raw_ledger --session "$SESSION" --to "$T0:00:01Z"
  says '.rows[0] | [.compactions, .gaps]' '[0,[]]' || return 1
}

@test "token-ledger: the JSON itself says whether it is complete" {
  reply_at "$SESSION" msg_1 "$T0:00:01.000Z" "$(usage 10 0 0 1)"
  raw_ledger --quiet --session "$SESSION"
  says '.complete' true || return 1
  cp "$SESSION" "${BATS_TEST_TMPDIR}/whole"

  # a compacted row, a row of gaps, one figure lacking, and a file not read
  compacted "$SESSION" "$T0:00:02.000Z"
  raw_ledger --quiet --session "$SESSION"
  says '.complete' false || return 1
  cp "${BATS_TEST_TMPDIR}/whole" "$SESSION"
  call_at "$T0:00:03.000Z" 1 afake001 "AB#101 round-1 implementer"
  raw_ledger --quiet --session "$SESSION"
  says '.complete' false || return 1
  cp "${BATS_TEST_TMPDIR}/whole" "$SESSION"
  reply_at "$SESSION" msg_2 "$T0:00:04.000Z" '{"input_tokens":1}'
  raw_ledger --quiet --session "$SESSION"
  says '.complete' false || return 1
  cp "${BATS_TEST_TMPDIR}/whole" "$SESSION"
  : >"${SUBS}/agent-not an id.jsonl"
  raw_ledger --quiet --session "$SESSION"
  says '[.complete, .skipped_files]' '[false,1]' || return 1
}

# with_jq_shim <body> <argument>... — raw_ledger with a jq in front of the real
# one: <body> runs first, with the script's jq arguments in "$@"
with_jq_shim() {
  local real
  real="$(type -P jq)"
  mkdir -p "${BATS_TEST_TMPDIR}/bin"
  printf '#!/bin/bash\n%s\nexec "%s" "$@"\n' "$1" "$real" >"${BATS_TEST_TMPDIR}/bin/jq"
  chmod +x "${BATS_TEST_TMPDIR}/bin/jq"
  shift
  PATH="${BATS_TEST_TMPDIR}/bin:$PATH" raw_ledger "$@" >/dev/null
  echo "exit $RAW_STATUS; $(wc -c <<<"$RAW") bytes; stderr: $RAW_ERR"
}

@test "token-ledger: no jq reads a temporary file, also not for a large ledger" {
  # larger than a pipe holds: a here-string this long is a file in every bash
  jq -nc '{type: "assistant", timestamp: "2000-01-01T00:00:01.000Z",
    message: {id: "msg_1", model: "fake-model", usage: {}, content: [range(4) as $i
      | {type: "tool_use", id: "toolu_\($i)", name: "Agent", input: {description: ("x" * 60000)}}]}}' >>"$SESSION"
  # a temporary file that is already unlinked is a regular file with no link left
  # shellcheck disable=SC2016 # the shim expands it
  with_jq_shim 'perl -e "@s = stat(STDIN); exit !(-f _ && \$s[3] == 0)" && echo unlinked >>"'"${BATS_TEST_TMPDIR}"'/seen"
echo run >>"'"${BATS_TEST_TMPDIR}"'/runs"' --session "$SESSION"
  [ "$RAW_STATUS" -eq 0 ] || return 1
  [ "${#RAW}" -gt 200000 ] || return 1
  [ -s "${BATS_TEST_TMPDIR}/runs" ] || return 1
  [ ! -e "${BATS_TEST_TMPDIR}/seen" ] || { echo "a jq read an unlinked file"; return 1; }
}

@test "token-ledger: a summary that fails leaves the ledger and exit 0" {
  reply_at "$SESSION" msg_1 "$T0:00:01.000Z" "$(usage 10 0 0 1)"
  # the summary is the one jq that prints raw text
  # shellcheck disable=SC2016 # the shim expands it
  with_jq_shim '[ "$1" != -r ] || { echo "fake failure" >&2; exit 5; }' --session "$SESSION"
  [[ "$RAW_ERR" == *"fake failure"* ]] || return 1
  [ "$RAW_STATUS" -eq 0 ] || return 1
  says '.rows[0].input_tokens' 10 || return 1
}

@test "token-ledger: a session folder that cannot be read or searched is no ledger" {
  [ "$(id -u)" -ne 0 ] || skip "root enters any folder"
  local mode
  reply_at "$SESSION" msg_1 "$T0:00:01.000Z" "$(usage 1 2 3 4)"
  reply_at "${SUBS}/agent-afake001.jsonl" msg_a "$T0:00:02.000Z" "$(usage 5 0 0 0)"
  for mode in 000 400 100; do
    chmod "$mode" "${SESSION%.jsonl}"
    raw_ledger --session "$SESSION"
    chmod 700 "${SESSION%.jsonl}"
    [ "$RAW_STATUS" -eq 65 ] || { echo "mode $mode"; return 1; }
    [ -z "$RAW" ] || return 1
  done
}

@test "token-ledger: of two calls that name one agent, the earliest is its launch" {
  # the later call comes first in the record and has the id that sorts first
  call_at "$T0:50:00.000Z" 1 afake001 "AB#102 round-2 implementer"
  call_at "$T0:10:00.000Z" 2 afake001 "AB#101 round-1 implementer"
  reply_at "${SUBS}/agent-afake001.jsonl" msg_a "$T0:10:01.000Z" "$(usage 5 0 0 0)"
  raw_ledger --session "$SESSION" --to "$T0:30:00Z"
  says '[.rows[1:][] | [.item, .round, .input_tokens]]' '[["AB#101",1,5]]' || return 1
  # a call without a time does not go before one that has it
  call_at null 0 afake001 "AB#103 round-3 implementer"
  raw_ledger --session "$SESSION"
  says '[.rows[1:][].item]' '["AB#101"]' || return 1
}

@test "token-ledger: an agent named by the session and by another agent belongs to the session's call" {
  # the other agent's call is the earlier one
  call_at "$T0:10:00.000Z" 1 afake001 "AB#101 round-1 implementer"
  launch "${SUBS}/agent-afake001.jsonl" "$T0:11:00.000Z" 2 afake002 "AB#109 round-9 implementer"
  call_at "$T0:20:00.000Z" 3 afake002 "AB#102 round-1 implementer"
  reply_at "${SUBS}/agent-afake002.jsonl" msg_b "$T0:20:01.000Z" "$(usage 5 0 0 0)"
  raw_ledger --session "$SESSION"
  says '[.rows[1:][] | [.agent_id, .item, .started_by]]' \
    '[["afake001","AB#101","orchestrator"],["afake002","AB#102","orchestrator"]]' || return 1
}

@test "token-ledger: a fork's copy of the call that started it is not its launch" {
  # zfake forks afake, whose name sorts first and whose record opens with a copy
  call_at "$T0:10:00.000Z" 1 zfake "AB#101 round-1 implementer"
  launch "${SUBS}/agent-zfake.jsonl" "$T0:50:00.000Z" 2 afake "fake fork"
  cp "${SUBS}/agent-zfake.jsonl" "${SUBS}/agent-afake.jsonl"
  reply_at "${SUBS}/agent-afake.jsonl" msg_a "$T0:50:01.000Z" "$(usage 70 0 0 0)"
  meta zfake '{"spawnDepth":1}'
  meta afake '{"parentAgentId":"zfake","spawnDepth":2,"toolUseId":"toolu_fake_2"}'
  raw_ledger --session "$SESSION" --to "$T0:30:00Z"
  says '[.rows[1:][] | [.agent_id, .started_by, .input_tokens]]' \
    '[["zfake","orchestrator",0],["afake","zfake",70]]' || return 1
  says .outside_window 0 || return 1

  # nor when the copy is the only call left: its meta.json says who started it
  rm "${SUBS}/agent-zfake.jsonl"
  raw_ledger --session "$SESSION"
  says '[.rows[1:][] | [.agent_id, .started_by]]' '[["zfake","orchestrator"],["afake","zfake"]]' || return 1
}

@test "token-ledger: an agent started by a dispatched agent is booked on that agent's item, whatever it is called" {
  call_at "$T0:10:00.000Z" 1 afake001 "AB#101 round-2 implementer"
  launch "${SUBS}/agent-afake001.jsonl" "$T0:11:00.000Z" 2 afake002 "AB#999 round-1 implementer"
  launch "${SUBS}/agent-afake002.jsonl" "$T0:12:00.000Z" 3 afake003 "fake helper"
  # one that started no agent
  launch "${SUBS}/agent-afake002.jsonl" "$T0:13:00.000Z" 4 "" "AB#998 round-1 implementer"
  # under a launcher that names no item, and under one that is not known
  call_at "$T0:20:00.000Z" 5 afake005 "fake task"
  launch "${SUBS}/agent-afake005.jsonl" "$T0:21:00.000Z" 6 afake006 "AB#997 round-1 implementer"
  reply_at "${SUBS}/agent-afake007.jsonl" msg_7 "$T0:30:00.000Z" "$(usage 7 0 0 0)"
  meta afake007 '{"description":"AB#996 round-1 implementer","parentAgentId":"afake099","spawnDepth":2}'
  raw_ledger --session "$SESSION"
  says '[.rows[1:][] | [.agent_id, .item, .round]]' \
    '[["afake001","AB#101",2],["afake002","AB#101",2],["afake003","AB#101",2],[null,"AB#101",2],["afake005","unattributed",null],["afake006","unattributed",null],["afake007","unattributed",null]]' || return 1
  # what it was called is still there to read
  says '.rows[2].description' '"AB#999 round-1 implementer"' || return 1
}

@test "token-ledger: a result whose agent id is no agent id names no agent" {
  local id
  for id in '""' '"a b"' '"a/b"' '"afake\n"' "\"$(printf 'a%.0s' {1..129})\"" 7; do
    : >"$SESSION"
    reply_at "$SESSION" msg_1 "$T0:00:01.000Z" "$(usage 1000 0 0 0)"
    call_at "$T0:00:02.000Z" 1 PLACE "AB#101 round-1 implementer"
    jq -c --argjson id "$id" 'if .toolUseResult then .toolUseResult.agentId = $id else . end' "$SESSION" >"${SESSION}.new"
    mv "${SESSION}.new" "$SESSION"
    raw_ledger --session "$SESSION"
    says '[.rows[] | [.role, .agent_id, .input_tokens, .evidence == null]]' \
      '[["orchestrator",null,1000,false],["dispatch",null,null,true]]' || { echo "id $id"; return 1; }
    says '.rows[1].gaps[0] | test("names no agent")' true || return 1
  done
  # nor does a meta.json name a parent by it
  reply_at "${SUBS}/agent-afake002.jsonl" msg_b "$T0:00:03.000Z" "$(usage 5 0 0 0)"
  meta afake002 '{"parentAgentId":"","spawnDepth":2}'
  raw_ledger --session "$SESSION"
  says '[.rows[] | select(.agent_id == "afake002") | .started_by]' '[null]' || return 1
}

@test "token-ledger: unreadable lines make one fact per record, not one per line" {
  jq -nr 'range(3000) | "junk"' >"$SESSION"
  # the jq that joins the facts is the one called with -na: keep what it reads
  # shellcheck disable=SC2016 # the shim expands it
  with_jq_shim '[ "$1" != -na ] || { exec 3<&0; tee "'"${BATS_TEST_TMPDIR}"'/facts" <&3 | "'"$(type -P jq)"'" "$@"; exit; }' \
    --session "$SESSION"
  says '.rows[0] | [.input_tokens, .gaps]' '[null,["3000 line(s) of the record cannot be read"]]' || return 1
  [ "$(wc -l <"${BATS_TEST_TMPDIR}/facts")" -eq 2 ] || return 1
}

@test "token-ledger: time grows with the number of responses, not with its square" {
  local n small large
  # processor time, so that a busy machine does not decide: five times the
  # responses took 13 times as long when it was quadratic, now about five
  for n in 8000 40000; do
    jq -nc --argjson n "$n" '($n | range(.)) | {type: "assistant", timestamp: "2000-01-01T00:00:01.000Z",
      message: {id: "msg_\(.)", model: "fake-model", content: [], usage: {input_tokens: 1,
        cache_creation_input_tokens: 0, cache_read_input_tokens: 0, output_tokens: 0}}}' >"$SESSION"
    TIMEFORMAT=%U
    { time raw_ledger --session "$SESSION" >/dev/null 2>&1; } 2>"${BATS_TEST_TMPDIR}/time.$n"
    says '.rows[0].input_tokens' "$n" || return 1
  done
  small="$(tr -d '.,\n' <"${BATS_TEST_TMPDIR}/time.8000")"
  large="$(tr -d '.,\n' <"${BATS_TEST_TMPDIR}/time.40000")"
  echo "user time: $small ms for 8000 responses, $large ms for 40000"
  [ "$((10#$large))" -lt "$((10#$small * 9))" ] || return 1
}

@test "token-ledger: a dispatch copied into the record of a second session is listed once, where the agent's record is" {
  local second="${SESSION%/*}/11111111-fake-session.jsonl" order
  reply_at "$SESSION" msg_1 "$T0:00:01.000Z" "$(usage 1 0 0 0)"
  compacted "$SESSION" "$T0:00:02.000Z"
  call_at "$T0:00:03.000Z" 1 afake001 "AB#101 round-1 implementer"
  call_at "$T0:00:04.000Z" 2 afake002 "AB#102 round-1 implementer"
  call_at "$T0:00:05.000Z" 3 "" "AB#103 round-1 implementer"
  reply_at "${SUBS}/agent-afake001.jsonl" msg_a "$T0:00:06.000Z" "$(usage 5 0 0 0)"
  launch "${SUBS}/agent-afake001.jsonl" "$T0:00:07.000Z" 4 afake004 "fake nested"
  reply_at "${SUBS}/agent-afake004.jsonl" msg_d "$T0:00:08.000Z" "$(usage 6 0 0 0)"
  cp "$SESSION" "$second"
  reply_at "$second" msg_2 "$T0:10:00.000Z" "$(usage 20 0 0 0)"
  # afake002 has no record in either session: one row of gaps
  for order in "$SESSION $second" "$second $SESSION"; do
    raw_ledger --session "${order% *}" --session "${order#* }"
    says '[.rows[2:][] | [.agent_id, .item, .input_tokens]]' \
      '[["afake001","AB#101",5],["afake004","AB#101",6],["afake002","AB#102",null],[null,"AB#103",null]]' || return 1
    says '[.rows[2, 3].session] | unique' '["00000000-fake-session"]' || return 1
    # the copied compaction is not a second one
    says '[.rows[:2][].compactions] | add' 1 || return 1
  done

  # copied with its records: once, with the first session
  cp -R "${SESSION%.jsonl}" "${second%.jsonl}"
  raw_ledger --session "$SESSION" --session "$second"
  says '[.rows[2:][] | [.agent_id, .input_tokens]]' '[["afake001",5],["afake004",6],["afake002",null],[null,null]]' || return 1
  # continued there: what each record alone holds is in a row of its own
  reply_at "${second%.jsonl}/subagents/agent-afake001.jsonl" msg_e "$T0:20:00.000Z" "$(usage 50 0 0 0)"
  raw_ledger --session "$SESSION" --session "$second"
  says '[.rows[] | select(.agent_id == "afake001") | [.item, .input_tokens]]' '[["AB#101",5],["AB#101",50]]' || return 1
}

@test "token-ledger: a nested call that names no agent is in the window when its launcher is" {
  call_at "$T0:10:00.000Z" 1 afake001 "AB#101 round-1 implementer"
  call_at "$T0:40:00.000Z" 2 afake002 "AB#102 round-1 implementer"
  # refused after --to and after the launch of the other agent
  launch "${SUBS}/agent-afake001.jsonl" "$T0:50:00.000Z" 3 "" "fake refused"
  reply_at "${SUBS}/agent-afake002.jsonl" msg_b "$T0:41:00.000Z" "$(usage 5 0 0 0)"
  raw_ledger --session "$SESSION" --to "$T0:30:00Z"
  says '[.rows[1:][] | [.agent_id, .description, .started_by]]' \
    '[["afake001","AB#101 round-1 implementer","orchestrator"],[null,"fake refused","afake001"]]' || return 1
  says .outside_window 1 || return 1
  # and out of it when its launcher is out
  raw_ledger --session "$SESSION" --from "$T0:30:00Z"
  says '[.rows[1:][].agent_id]' '["afake002"]' || return 1
  says .outside_window 2 || return 1
}

@test "token-ledger: half an emoji costs no line, and an escaped backslash or a whole emoji stays as it is" {
  local d want
  # as text, for jq itself writes no half: high alone, before a letter, before a
  # second high, at the end; an escaped backslash; a whole emoji; one after a
  # backslash; a low alone
  d='a\ud83d b\uD83Dc \ud83d\ud83d\ude00 \\ud83d \ud83d\ude00 \\\ud83d\ude00 \\\ud83d \ude00 \\\\ud83d \ud83d'
  want='a\ufffd b\ufffdc \ufffd\ud83d\ude00 \\ud83d \ud83d\ude00 \\\ud83d\ude00 \\\ufffd \ufffd \\\\ud83d \ufffd'
  reply_at "$SESSION" msg_1 "$T0:00:01.000Z" "$(usage 10 0 0 0)"
  printf '{"type":"user","message":{"role":"user","content":"%s"}}\n' "$d" >>"$SESSION"
  call_at "$T0:00:02.000Z" 1 afake001 PLACE
  sed "s/PLACE/$(sed 's/\\/\\\\/g' <<<"$d")/" "$SESSION" >"${SESSION}.new"
  mv "${SESSION}.new" "$SESSION"
  grep -qF "\"description\":\"$d\"" "$SESSION" || return 1
  raw_ledger --session "$SESSION"
  says '.rows[0] | [.input_tokens, .gaps]' '[10,[]]' || return 1
  [ "$(jq -c '.rows[1].description' <<<"$RAW")" = "$(jq -c . <<<"\"$want\"")" ] || return 1

  # so too in the meta.json of an agent no call names
  printf '{"agentType":"fake-type","description":"AB#102 round-1 implementer \\ud83d","spawnDepth":1}' \
    >"${SUBS}/agent-afake002.meta.json"
  reply_at "${SUBS}/agent-afake002.jsonl" msg_b "$T0:00:03.000Z" "$(usage 5 0 0 0)"
  raw_ledger --session "$SESSION"
  says '[.rows[] | select(.agent_id == "afake002") | [.item, .agent_type, .gaps]]' '[["AB#102","fake-type",[]]]' || return 1

  # a line that is broken in another way stays unreadable
  printf '%s\n' '{"type":"user","message":{"content":"a\ud83d' '{"type":"user","message":{"content":"a\ud8zz"}}' >>"$SESSION"
  raw_ledger --session "$SESSION"
  says '.rows[0].gaps' '["2 line(s) of the record cannot be read"]' || return 1
}

@test "token-ledger: a missing session given by a relative path with a leading dash is a row of gaps" {
  local dir="${BATS_TEST_TMPDIR}/-fake"
  mkdir "$dir"
  reply_at "$dir/1.jsonl" msg_1 "$T0:00:01.000Z" "$(usage 10 0 0 0)"
  raw_ledger --session "-fake/1.jsonl" --session "-gone/2.jsonl"
  [ "$RAW_STATUS" -eq 0 ] || return 1
  says '[.rows[] | [.session, .input_tokens, .evidence == null]]' '[["1",10,false],["2",null,true]]' || return 1
}

@test "dispatch.md names every drain script it runs through the harness checkout" {
  local doc="${REPO_ROOT}/home/skills/drain/references/dispatch.md"
  # shellcheck disable=SC2016 # the text searched for
  [ "$(grep -c '"$HARNESS/scripts/drain/token-ledger.sh"' "$doc")" -eq 1 ] || return 1
  # shellcheck disable=SC2016
  [ -z "$(sed 's|"$HARNESS/scripts/drain/[a-z-]*\.sh"||g' "$doc" | grep 'scripts/drain/[a-z-]*\.sh')" ] || return 1
}

# --- fix round 3: each fails on 702f6f3 for the reason its name gives ---------

# two_sessions — a second session beside $SESSION: sets SECOND and SUBS2
two_sessions() {
  SECOND="${SESSION%/*}/11111111-fake-session.jsonl"
  SUBS2="${SECOND%.jsonl}/subagents"
  mkdir -p "$SUBS2"
  reply_at "$SESSION" msg_s1 "$T0:00:01.000Z" "$(usage 1 0 0 0)"
  reply_at "$SECOND" msg_s2 "$T0:00:01.000Z" "$(usage 1 0 0 0)"
}

# either_order <jq filter> <expected> — on both sessions, whichever is given first
either_order() {
  raw_ledger --session "$SESSION" --session "$SECOND"
  says "$1" "$2" || return 1
  raw_ledger --session "$SECOND" --session "$SESSION"
  says "$1" "$2" || { echo "(the second session given first)"; return 1; }
}

@test "token-ledger: a call that an agent's meta.json contradicts does not decide its launcher, item or window" {
  # the session launched both, its own lines for that are lost, and the second
  # agent is a fork: its record opens with a copy of both calls
  reply_at "$SESSION" msg_1 "$T0:00:01.000Z" "$(usage 1 0 0 0)"
  printf 'junk\n' >>"$SESSION"
  launch "${SUBS}/agent-afake002.jsonl" "$T0:10:00.000Z" 1 afake001 "AB#101 round-1 implementer"
  launch "${SUBS}/agent-afake002.jsonl" "$T0:10:00.000Z" 2 afake002 "AB#102 round-1 implementer"
  reply_at "${SUBS}/agent-afake001.jsonl" msg_a "$T0:10:01.000Z" "$(usage 5 0 0 0)"
  reply_at "${SUBS}/agent-afake002.jsonl" msg_b "$T0:50:00.000Z" "$(usage 6 0 0 0)"
  meta afake001 '{"description":"AB#101 round-1 implementer","spawnDepth":1,"toolUseId":"toolu_fake_1"}'
  meta afake002 '{"description":"AB#102 round-1 implementer","spawnDepth":1,"toolUseId":"toolu_fake_2"}'
  raw_ledger --session "$SESSION"
  says '[.rows[1:][] | [.agent_id, .item, .started_by, .input_tokens]] | sort' \
    '[["afake001","AB#101","orchestrator",5],["afake002","AB#102","orchestrator",6]]' || return 1

  # a dispatched agent whose call names an agent the client itself launched, late
  : >"$SESSION"
  rm "${SUBS}"/*
  call_at "$T0:10:00.000Z" 1 afake001 "AB#101 round-1 implementer"
  launch "${SUBS}/agent-afake001.jsonl" "$T0:11:00.000Z" 3 afake003 "AB#101 round-1 implementer"
  reply_at "${SUBS}/agent-afake003.jsonl" msg_c "$T0:50:00.000Z" "$(usage 7 0 0 0)"
  meta afake001 '{"spawnDepth":1}'
  meta afake003 '{"description":"AB#103 round-1 implementer","spawnDepth":1}'
  raw_ledger --session "$SESSION"
  says '.rows[2] | [.agent_id, .item, .started_by]' '["afake003","AB#103","skill"]' || return 1
  raw_ledger --session "$SESSION" --to "$T0:30:00Z"
  says '[[.rows[1:][].agent_id], .outside_window]' '[["afake001"],1]' || return 1

  # another parent than the one stated, then only a depth that no call fits
  call_at "$T0:20:00.000Z" 4 afake004 "AB#104 round-1 implementer"
  meta afake004 '{"spawnDepth":1}'
  meta afake003 '{"description":"fake nested","spawnDepth":2,"parentAgentId":"afake004"}'
  raw_ledger --session "$SESSION"
  says '.rows[] | select(.agent_id == "afake003") | [.item, .started_by]' '["AB#104","afake004"]' || return 1
  meta afake003 '{"description":"AB#103 round-1 implementer","spawnDepth":3}'
  raw_ledger --session "$SESSION"
  says '.rows[] | select(.agent_id == "afake003") | [.item, .started_by]' '["unattributed",null]' || return 1

  # nor in a second session that holds the agent's record without its meta.json
  meta afake003 '{"description":"AB#103 round-1 implementer","spawnDepth":1}'
  two_sessions
  reply_at "${SUBS2}/agent-afake003.jsonl" msg_d "$T0:55:00.000Z" "$(usage 8 0 0 0)"
  either_order '[.rows[] | select(.agent_id == "afake003") | [.item, .input_tokens]] | sort' \
    '[["AB#103",7],["unattributed",8]]' || return 1
  rm "${SUBS2}/agent-afake003.jsonl"
  # nor does the call of another session that launched an agent of that id
  launch "$SECOND" "$T0:30:00.000Z" 5 afake003 "AB#105 round-1 implementer"
  either_order '[.rows[] | select(.agent_id == "afake003") | [.item, .input_tokens]] | sort' \
    '[["AB#103",7],["AB#105",null]]' || return 1
}

@test "token-ledger: one agent id launched by different calls in two sessions is two dispatches, a copy is one" {
  two_sessions
  call_at "$T0:10:00.000Z" 1 afake001 "AB#101 round-1 implementer"
  launch "$SECOND" "$T0:20:00.000Z" 2 afake001 "AB#102 round-1 implementer"
  local rows='[.rows[2:][] | [.agent_id, .item, .input_tokens]]'
  # a record in neither, in the second, in both, in the first
  either_order "$rows" '[["afake001","AB#101",null],["afake001","AB#102",null]]' || return 1
  reply_at "${SUBS2}/agent-afake001.jsonl" msg_b "$T0:20:01.000Z" "$(usage 6 0 0 0)"
  either_order "$rows" '[["afake001","AB#101",null],["afake001","AB#102",6]]' || return 1
  says .complete false || return 1
  # an agent the second one started goes with it, not with its namesake
  launch "${SUBS2}/agent-afake001.jsonl" "$T0:21:00.000Z" 3 afake003 "fake nested"
  either_order "$rows" '[["afake001","AB#101",null],["afake001","AB#102",6],["afake003","AB#102",null]]' || return 1
  reply_at "${SUBS}/agent-afake001.jsonl" msg_a "$T0:10:01.000Z" "$(usage 5 0 0 0)"
  either_order "$rows" '[["afake001","AB#101",5],["afake001","AB#102",6],["afake003","AB#102",null]]' || return 1
  rm "${SUBS2}/agent-afake001.jsonl"
  either_order "$rows" '[["afake001","AB#101",5],["afake001","AB#102",null]]' || return 1

  # the second session opens with a copy of the first one's call: one dispatch,
  # that a later call named again
  cp "$SECOND" "${SECOND}.own"
  cat "$SESSION" "${SECOND}.own" >"$SECOND"
  either_order "$rows" '[["afake001","AB#101",5]]' || return 1

  # and a call only the meta.json still states is a dispatch as well
  mv "${SECOND}.own" "$SECOND"
  : >"$SESSION"
  rm "${SUBS}/agent-afake001.jsonl"
  meta afake001 '{"description":"AB#101 round-1 implementer","spawnDepth":1,"toolUseId":"toolu_fake_1"}'
  reply_at "${SUBS2}/agent-afake001.jsonl" msg_b "$T0:20:01.000Z" "$(usage 6 0 0 0)"
  either_order "$rows | sort" '[["afake001","AB#101",null],["afake001","AB#102",6]]' || return 1
}

@test "token-ledger: an agents' or session folder that is a dangling link or no folder is a skipped file" {
  local dir="${SESSION%.jsonl}" gone="${BATS_TEST_TMPDIR}/gone"
  reply_at "$SESSION" msg_1 "$T0:00:01.000Z" "$(usage 1 0 0 0)"
  local state='[.complete, .skipped_files]'
  # none at all, and a session folder without an agents' folder: nothing is missing
  rmdir "$SUBS"
  raw_ledger --session "$SESSION"
  says "$state" '[true,0]' || return 1
  rmdir "$dir"
  raw_ledger --session "$SESSION"
  says "$state" '[true,0]' || return 1

  ln -s "$gone" "$dir"
  raw_ledger --session "$SESSION"
  says "$state" '[false,1]' || { echo "session folder, dangling"; return 1; }
  rm "$dir"
  : >"$dir"
  raw_ledger --session "$SESSION"
  says "$state" '[false,1]' || { echo "session folder, a file"; return 1; }
  rm "$dir"
  mkdir "$dir"
  ln -s "$gone" "$SUBS"
  raw_ledger --session "$SESSION"
  says "$state" '[false,1]' || { echo "agents' folder, dangling"; return 1; }
  rm "$SUBS"
  : >"$SUBS"
  raw_ledger --session "$SESSION"
  says "$state" '[false,1]' || { echo "agents' folder, a file"; return 1; }
}

@test "token-ledger: a compaction that only a merged copy records is in the row that is kept" {
  two_sessions
  local rows='[.rows[2:][] | [.input_tokens, .compactions, (.gaps | length)]]'
  call_at "$T0:10:00.000Z" 1 afake001 "AB#101 round-1 implementer"
  tail -n 2 "$SESSION" >>"$SECOND"
  reply_at "${SUBS}/agent-afake001.jsonl" msg_a "$T0:10:01.000Z" "$(usage 5 0 0 0)"
  cp "${SUBS}/agent-afake001.jsonl" "${SUBS2}/"
  either_order "$rows" '[[5,0,0]]' || return 1
  # the copy went on, and all it added is a compaction
  compacted "${SUBS2}/agent-afake001.jsonl" "$T0:30:00.000Z"
  either_order "$rows" '[[5,1,1]]' || return 1
  says .complete false || return 1
  # both record it, and only one has the meta.json that makes it the nearer copy
  cp "${SUBS2}/agent-afake001.jsonl" "${SUBS}/"
  SUBS="$SUBS2" meta afake001 '{"spawnDepth":1,"toolUseId":"toolu_fake_1"}'
  either_order "$rows" '[[5,1,1]]' || return 1
  # one without a time, too
  compacted "${SUBS}/agent-afake001.jsonl" "no time"
  either_order "$rows" '[[5,2,1]]' || return 1
}

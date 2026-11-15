#!/usr/bin/env bats
# REQ-979 -- only blocking findings earn a fix round.
#
# Spec pass: written before the implementation. The entry points are two jq
# filters over an item's review-round records (the shape review-comment.jq
# renders; board-ops.md § Review-round record), run as
#   jq -n -f review-triage.jq <round.json>...   # stdout: the triage, JSON
#   jq -n --arg mode brief -f review-triage.jq <round.json>...   # the re-review brief, JSON
# A finding carries `blocking: true` when its Reviewer marks it blocking; an
# orchestrator-judged defect carries `judged_by: "orchestrator"` and `violates`
# (the acceptance scenario it breaks). The triage prints
#   {"fix_round": [<finding ids>], "follow_up": "AB#N"|null, "deferred": [<ids>]}
# and exits non-zero (refusing the record) on an unnamed-scenario judgement.

REPO_ROOT="${BATS_TEST_DIRNAME}/../.."
REFS="${REPO_ROOT}/home/skills/drain/references"
TRIAGE="${REFS}/review-triage.jq"
COMMENT="${REFS}/review-comment.jq"
H3=fedcba9876543210fedcba9876543210fedcba98
H1=0123456789abcdef0123456789abcdef01234567
H2=89abcdef0123456789abcdef0123456789abcdef

# round <n> <head> <reviewer> <findings-json> [extra-json] -> prints the record's file path
# extra-json is merged over the record (e.g. a confirm round's fields).
round() {
  local f="$BATS_TEST_TMPDIR/r$1.json"
  jq -n --argjson n "$1" --arg h "$2" --arg v "$3" --argjson f "$4" --argjson x "${5:-{\}}" \
    '{round:$n, head:$h, code_review:"no findings", reviewer:$v,
      security_reviewer:"not triggered", findings:$f} + $x' >"$f"
  echo "$f"
}

# refused <message-fragment> -- the last `run` exited non-zero with that message
refused() {
  [ "$status" -ne 0 ]
  [[ "$output" == *"$1"* ]] || { echo "expected: $1"; echo "got: $output"; return 1; }
}

BLOCK_M1='{"id":"M1","source":"reviewer","severity":"MEDIUM","class":"fail-open-check","summary":"x","blocking":true,"disposition":"fix-next-round"}'


# @verifies REQ-979
@test "REQ-979: Non-blocking findings do not earn a fix round" {
  r="$(round 1 $H1 APPROVE '[
    {"id":"M1","source":"reviewer","severity":"MEDIUM","class":"stale-wording","summary":"x","disposition":"deferred","follow_up":"AB#900"},
    {"id":"L2","source":"code-review","severity":"LOW","class":"naming-nit","summary":"y","disposition":"deferred","follow_up":"AB#900"}]')"
  run jq -c -n -f "$TRIAGE" "$r"
  [ "$status" -eq 0 ]
  [ "$(jq -c '.fix_round' <<<"$output")" = "[]" ]
  [ "$(jq -r '.follow_up' <<<"$output")" = "AB#900" ]
  [ "$(jq -c '.deferred | sort' <<<"$output")" = '["L2","M1"]' ]
}

# @verifies REQ-979
@test "REQ-979: A blocking finding earns a fix round" {
  r="$(round 1 $H1 "REQUEST CHANGES" '[
    {"id":"M1","source":"reviewer","severity":"MEDIUM","class":"fail-open-check","summary":"x","blocking":true,"disposition":"fix-next-round"},
    {"id":"L2","source":"code-review","severity":"LOW","class":"naming-nit","summary":"y","disposition":"deferred","follow_up":"AB#900"}]')"
  run jq -c -n -f "$TRIAGE" "$r"
  [ "$status" -eq 0 ]
  [ "$(jq -c '.fix_round' <<<"$output")" = '["M1"]' ]
}

# @verifies REQ-979
@test "REQ-979: A security finding keeps its sign-off" {
  # MEDIUM security finding, deferred without a sign-off: still earns a fix round.
  r="$(round 1 $H1 APPROVE '[
    {"id":"SR-1","source":"security-reviewer","severity":"MEDIUM","class":"forgeable-comment-source","summary":"x","disposition":"deferred","follow_up":"AB#900"}]')"
  run jq -c -n -f "$TRIAGE" "$r"
  [ "$status" -eq 0 ]
  [ "$(jq -c '.fix_round' <<<"$output")" = '["SR-1"]' ]
  # With the operator's sign-off, the deferral stands.
  r="$(round 1 $H1 APPROVE '[
    {"id":"SR-1","source":"security-reviewer","severity":"MEDIUM","class":"forgeable-comment-source","summary":"x","disposition":"deferred","follow_up":"AB#900","signoff":"kjell 2026-11-15"}]')"
  run jq -c -n -f "$TRIAGE" "$r"
  [ "$status" -eq 0 ]
  [ "$(jq -c '.fix_round' <<<"$output")" = "[]" ]
}

# @verifies REQ-979
@test "REQ-979: An orchestrator-judged defect names the behavior it breaks" {
  r="$(round 1 $H1 APPROVE '[
    {"id":"M1","source":"reviewer","severity":"MEDIUM","class":"wrong-default","summary":"x","judged_by":"orchestrator","disposition":"fix-next-round"}]')"
  run jq -c -n -f "$TRIAGE" "$r"
  refused "an orchestrator-judged defect must name the scenario it violates"
  # Naming the violated scenario makes the same judgement acceptable.
  r="$(round 1 $H1 APPROVE '[
    {"id":"M1","source":"reviewer","severity":"MEDIUM","class":"wrong-default","summary":"x","judged_by":"orchestrator","violates":"A blocking finding earns a fix round","disposition":"fix-next-round"}]')"
  run jq -c -n -f "$TRIAGE" "$r"
  [ "$status" -eq 0 ]
  [ "$(jq -c '.fix_round' <<<"$output")" = '["M1"]' ]
}

# @verifies REQ-979
@test "REQ-979: Findings beyond the first round share one follow-up" {
  r1="$(round 1 $H1 "REQUEST CHANGES" '[
    {"id":"M1","source":"reviewer","severity":"MEDIUM","class":"fail-open-check","summary":"x","blocking":true,"disposition":"fix-next-round"},
    {"id":"L1","source":"code-review","severity":"LOW","class":"naming-nit","summary":"y","disposition":"deferred","follow_up":"AB#900"}]')"
  r2="$(round 2 $H2 APPROVE '[
    {"id":"L3","source":"reviewer","severity":"LOW","class":"stale-wording","summary":"z","disposition":"deferred","follow_up":"AB#900"}]')"
  run jq -c -n -f "$TRIAGE" "$r1" "$r2"
  [ "$status" -eq 0 ]
  [ "$(jq -r '.follow_up' <<<"$output")" = "AB#900" ]
  [ "$(jq -c '.deferred | sort' <<<"$output")" = '["L1","L3"]' ]
  # Two different follow-ups across rounds are refused.
  r2="$(round 2 $H2 APPROVE '[
    {"id":"L3","source":"reviewer","severity":"LOW","class":"stale-wording","summary":"z","disposition":"deferred","follow_up":"AB#901"}]')"
  run jq -c -n -f "$TRIAGE" "$r1" "$r2"
  refused "every deferred finding of an item names one"
}

# @verifies REQ-979
@test "REQ-979: A fix round is re-reviewed on its own changes" {
  r1="$(round 1 $H1 "REQUEST CHANGES" '[
    {"id":"M1","source":"reviewer","severity":"MEDIUM","class":"fail-open-check","summary":"x","blocking":true,"disposition":"fix-next-round"},
    {"id":"L1","source":"code-review","severity":"LOW","class":"naming-nit","summary":"y","disposition":"deferred","follow_up":"AB#900"}]')"
  run jq -c -n --arg mode brief -f "$TRIAGE" "$r1"
  [ "$status" -eq 0 ]
  # The changes since the last reviewed revision, and the findings still open.
  [ "$(jq -r '.since' <<<"$output")" = "$H1" ]
  [ "$(jq -c '.open' <<<"$output")" = '["M1"]' ]
  # The reviewer is asked to report each open finding as closed or still open.
  [ "$(jq -c '.report_each_as' <<<"$output")" = '["closed","still open"]' ]
  [ "$(jq -r '.round_kind' <<<"$output")" = "confirm" ]
}

# ---- rules beyond the scenarios: unit and edge cases ------------------------

# (a) a REQUEST CHANGES round records at least one reviewer-blocking finding
@test "triage: REQUEST CHANGES with a blocking finding is accepted" {
  r="$(round 1 $H1 "REQUEST CHANGES" "[$BLOCK_M1]")"
  run jq -c -n -f "$TRIAGE" "$r"
  [ "$status" -eq 0 ]
}

@test "triage: REQUEST CHANGES with no blocking finding is refused" {
  r="$(round 1 $H1 "REQUEST CHANGES" '[
    {"id":"L1","source":"reviewer","severity":"LOW","class":"naming-nit","summary":"y","disposition":"deferred","follow_up":"AB#900"}]')"
  run jq -c -n -f "$TRIAGE" "$r"
  refused "the reviewer requests changes but no finding of it is recorded blocking"
}

# (b) from round 3, an earning finding in an already-seen class is refused
@test "triage: round 3 earning a finding in a new class is accepted" {
  r1="$(round 1 $H1 "REQUEST CHANGES" "[$BLOCK_M1]")"
  r2="$(round 2 $H2 "REQUEST CHANGES" '[{"id":"M2","source":"reviewer","severity":"MEDIUM","class":"wrong-default","summary":"x","blocking":true,"disposition":"fix-next-round"}]')"
  r3="$(round 3 $H3 "REQUEST CHANGES" '[{"id":"M3","source":"reviewer","severity":"MEDIUM","class":"stale-wording","summary":"x","blocking":true,"disposition":"fix-next-round"}]')"
  run jq -c -n -f "$TRIAGE" "$r1" "$r2" "$r3"
  [ "$status" -eq 0 ]
  [ "$(jq -c '.fix_round' <<<"$output")" = '["M3"]' ]
}

@test "triage: round 3 earning a finding in an already-seen class is refused" {
  r1="$(round 1 $H1 "REQUEST CHANGES" "[$BLOCK_M1]")"
  r2="$(round 2 $H2 "REQUEST CHANGES" '[{"id":"M2","source":"reviewer","severity":"MEDIUM","class":"wrong-default","summary":"x","blocking":true,"disposition":"fix-next-round"}]')"
  r3="$(round 3 $H3 "REQUEST CHANGES" '[{"id":"M3","source":"reviewer","severity":"MEDIUM","class":"fail-open-check","summary":"x","blocking":true,"disposition":"fix-next-round"}]')"
  run jq -c -n -f "$TRIAGE" "$r1" "$r2" "$r3"
  refused "is in a class already seen on this item"
}

@test "triage: round 2 may repeat a class (the limit starts at round 3)" {
  r1="$(round 1 $H1 "REQUEST CHANGES" "[$BLOCK_M1]")"
  r2="$(round 2 $H2 "REQUEST CHANGES" '[{"id":"M2","source":"reviewer","severity":"MEDIUM","class":"fail-open-check","summary":"x","blocking":true,"disposition":"fix-next-round"}]')"
  run jq -c -n -f "$TRIAGE" "$r1" "$r2"
  [ "$status" -eq 0 ]
}

# (c) confirm rounds
confirm_fixture() { # <confirms-json> <findings-json> [extra-json]
  r1="$(round 1 $H1 "REQUEST CHANGES" "[$BLOCK_M1]")"
  r2="$(round 2 $H2 APPROVE "$2" "$(jq -c -n --argjson c "$1" --argjson x "${3:-{\}}" \
    '{round_kind:"confirm", since:"'$H1'", code_review:"not run", confirms:$c} + $x')")"
}

@test "triage: a well-formed confirm round is accepted" {
  confirm_fixture '{"M1":"closed"}' '[]'
  run jq -c -n -f "$TRIAGE" "$r1" "$r2"
  [ "$status" -eq 0 ]
  [ "$(jq -c '.fix_round' <<<"$output")" = "[]" ]
}

@test "triage: a confirm round that re-ran /code-review is refused" {
  confirm_fixture '{"M1":"closed"}' '[]' '{"code_review":"no findings"}'
  run jq -c -n -f "$TRIAGE" "$r1" "$r2"
  refused "a confirm round does not re-run /code-review"
}

@test "triage: a confirm round whose since is not the previous head is refused" {
  confirm_fixture '{"M1":"closed"}' '[]' "{\"since\":\"$H3\"}"
  run jq -c -n -f "$TRIAGE" "$r1" "$r2"
  refused "since must be round 1's head"
}

@test "triage: a confirm round confirming a different set is refused" {
  confirm_fixture '{"M2":"closed"}' '[]'
  run jq -c -n -f "$TRIAGE" "$r1" "$r2"
  refused "confirms must classify exactly the findings round 1 sent to the fix round"
}

@test "triage: a confirm round with an extra confirmed id is refused" {
  confirm_fixture '{"M1":"closed","M2":"closed"}' '[]'
  run jq -c -n -f "$TRIAGE" "$r1" "$r2"
  refused "confirms must classify exactly"
}

@test "triage: a still-open finding not re-recorded is refused" {
  confirm_fixture '{"M1":"still open"}' '[]'
  run jq -c -n -f "$TRIAGE" "$r1" "$r2"
  refused "a still-open finding is recorded again"
}

@test "triage: a still-open finding re-recorded under its id is accepted and re-earns" {
  confirm_fixture '{"M1":"still open"}' "[$BLOCK_M1]"
  run jq -c -n -f "$TRIAGE" "$r1" "$r2"
  [ "$status" -eq 0 ]
  [ "$(jq -c '.fix_round' <<<"$output")" = '["M1"]' ]
}

@test "triage: a confirm state other than closed or still open is refused" {
  confirm_fixture '{"M1":"maybe"}' '[]'
  run jq -c -n -f "$TRIAGE" "$r1" "$r2"
  refused "each confirmed finding is closed or still open"
}

@test "triage: round 1 as a confirm round is refused" {
  r="$(round 1 $H1 APPROVE '[]' '{"round_kind":"confirm","code_review":"not run"}')"
  run jq -c -n -f "$TRIAGE" "$r"
  refused "round 1 is a full review, never a confirm round"
}

# (d) deferring a verdict needs the operator's sign-off
@test "triage: a deferred reviewer-blocking finding still earns the round without sign-off" {
  r="$(round 1 $H1 "REQUEST CHANGES" '[
    {"id":"M1","source":"reviewer","severity":"MEDIUM","class":"fail-open-check","summary":"x","blocking":true,"disposition":"deferred","follow_up":"AB#900"}]')"
  run jq -c -n -f "$TRIAGE" "$r"
  [ "$status" -eq 0 ]
  [ "$(jq -c '.fix_round' <<<"$output")" = '["M1"]' ]
  [ "$(jq -c '.deferred' <<<"$output")" = "[]" ]
}

@test "triage: a deferred reviewer-blocking finding with sign-off stands" {
  r="$(round 1 $H1 "REQUEST CHANGES" '[
    {"id":"M1","source":"reviewer","severity":"MEDIUM","class":"fail-open-check","summary":"x","blocking":true,"disposition":"deferred","follow_up":"AB#900","signoff":"kjell 2026-11-15"}]')"
  run jq -c -n -f "$TRIAGE" "$r"
  [ "$status" -eq 0 ]
  [ "$(jq -c '.fix_round' <<<"$output")" = "[]" ]
  [ "$(jq -c '.deferred' <<<"$output")" = '["M1"]' ]
}

@test "triage: a deferred FORGED trace earns the round without sign-off, stands with it" {
  f='{"id":"L1","source":"code-review","severity":"LOW","class":"forged-trace","summary":"x","audit":"FORGED","disposition":"deferred","follow_up":"AB#900"}'
  r="$(round 1 $H1 APPROVE "[$f]")"
  run jq -c -n -f "$TRIAGE" "$r"
  [ "$(jq -c '.fix_round' <<<"$output")" = '["L1"]' ]
  r="$(round 1 $H1 APPROVE "[$(jq -c '. + {signoff:"kjell 2026-11-15"}' <<<"$f")]")"
  run jq -c -n -f "$TRIAGE" "$r"
  [ "$(jq -c '.fix_round' <<<"$output")" = "[]" ]
}

@test "triage: a blocking mark on a non-reviewer finding is refused" {
  r="$(round 1 $H1 APPROVE '[
    {"id":"S1","source":"security-reviewer","severity":"MEDIUM","class":"x-y","summary":"x","blocking":true,"disposition":"fix-next-round"}]')"
  run jq -c -n -f "$TRIAGE" "$r"
  refused "only a reviewer finding is marked blocking"
}

# WEAK trace, round membership, record set
@test "triage: a WEAK trace alone does not earn a round" {
  r="$(round 1 $H1 APPROVE '[
    {"id":"L1","source":"code-review","severity":"LOW","class":"weak-trace","summary":"x","audit":"WEAK","disposition":"fix-next-round"}]')"
  run jq -c -n -f "$TRIAGE" "$r"
  refused "a WEAK trace is fixed only in a round another finding earns"
}

@test "triage: a WEAK trace rides along in a round another finding earns" {
  r="$(round 1 $H1 "REQUEST CHANGES" "[$BLOCK_M1,"'
    {"id":"L1","source":"code-review","severity":"LOW","class":"weak-trace","summary":"x","audit":"WEAK","disposition":"fix-next-round"}]')"
  run jq -c -n -f "$TRIAGE" "$r"
  [ "$status" -eq 0 ]
  [ "$(jq -c '.fix_round | sort' <<<"$output")" = '["L1","M1"]' ]
}

@test "triage: a fix-next-round finding of no kind is refused" {
  r="$(round 1 $H1 APPROVE '[
    {"id":"M1","source":"reviewer","severity":"MEDIUM","class":"stale-wording","summary":"x","disposition":"fix-next-round"}]')"
  run jq -c -n -f "$TRIAGE" "$r"
  refused "fix-next-round is not earned"
}

@test "triage: records that are not exactly rounds 1..N are refused" {
  r1="$(round 1 $H1 "REQUEST CHANGES" "[$BLOCK_M1]")"
  r3="$(round 3 $H3 APPROVE '[]')"
  run jq -c -n -f "$TRIAGE" "$r1" "$r3"
  refused "the records are not exactly rounds 1..N"
}

@test "triage: records are read in any order" {
  r1="$(round 1 $H1 "REQUEST CHANGES" "[$BLOCK_M1]")"
  r2="$(round 2 $H2 APPROVE '[]' "{\"round_kind\":\"confirm\",\"since\":\"$H1\",\"code_review\":\"not run\",\"confirms\":{\"M1\":\"closed\"}}")"
  run jq -c -n -f "$TRIAGE" "$r2" "$r1"
  [ "$status" -eq 0 ]
  [ "$(jq -r '.round' <<<"$output")" = "2" ]
}

# ---- review-comment.jq ------------------------------------------------------

@test "comment: new fields render only as fixed enum text, never the violates text" {
  r="$(round 1 $H1 "REQUEST CHANGES" '[
    {"id":"M1","source":"reviewer","severity":"MEDIUM","class":"fail-open-check","summary":"SUMMARYTEXT","blocking":true,"disposition":"fix-next-round"},
    {"id":"M2","source":"reviewer","severity":"MEDIUM","class":"wrong-default","summary":"x","judged_by":"orchestrator","violates":"SECRETSCENARIO name","disposition":"fix-next-round"},
    {"id":"L1","source":"code-review","severity":"LOW","class":"forged-trace","summary":"x","audit":"FORGED","disposition":"fix-next-round"},
    {"id":"L2","source":"code-review","severity":"LOW","class":"weak-trace","summary":"x","audit":"WEAK","disposition":"fix-next-round"}]')"
  run jq -r -f "$COMMENT" "$r"
  [ "$status" -eq 0 ]
  [[ "$output" == *"M1 MEDIUM fail-open-check [blocking] → fix in round 2"* ]]
  [[ "$output" == *"M2 MEDIUM wrong-default [orchestrator-judged defect: scenario in the local record] → fix in round 2"* ]]
  [[ "$output" == *"L1 LOW forged-trace [audit FORGED] → fix in round 2"* ]]
  [[ "$output" == *"L2 LOW weak-trace [audit WEAK] → fix in round 2"* ]]
  [[ "$output" != *SECRETSCENARIO* ]]
  [[ "$output" != *SUMMARYTEXT* ]]
}

@test "comment: an unknown audit value is refused" {
  r="$(round 1 $H1 APPROVE '[
    {"id":"L1","source":"code-review","severity":"LOW","class":"weak-trace","summary":"x","audit":"MAYBE","disposition":"deferred","follow_up":"AB#900"}]')"
  run jq -r -f "$COMMENT" "$r"
  [ "$status" -ne 0 ]
}

@test "comment: an orchestrator-judged defect with a blank violates is refused" {
  r="$(round 1 $H1 APPROVE '[
    {"id":"M1","source":"reviewer","severity":"MEDIUM","class":"wrong-default","summary":"x","judged_by":"orchestrator","violates":"  ","disposition":"fix-next-round"}]')"
  run jq -r -f "$COMMENT" "$r"
  [ "$status" -ne 0 ]
  [[ "$output" == *"violates is blank"* ]]
}

@test "comment: a blocking deferral without sign-off is refused" {
  r="$(round 1 $H1 "REQUEST CHANGES" '[
    {"id":"M1","source":"reviewer","severity":"MEDIUM","class":"fail-open-check","summary":"x","blocking":true,"disposition":"deferred","follow_up":"AB#900"}]')"
  run jq -r -f "$COMMENT" "$r"
  [ "$status" -ne 0 ]
  [[ "$output" == *"signoff is missing or does not match"* ]]
}

@test "comment: a blocking deferral with sign-off renders the sign-off" {
  r="$(round 1 $H1 "REQUEST CHANGES" '[
    {"id":"M1","source":"reviewer","severity":"MEDIUM","class":"fail-open-check","summary":"x","blocking":true,"disposition":"deferred","follow_up":"AB#900","signoff":"kjell 2026-11-15"}]')"
  run jq -r -f "$COMMENT" "$r"
  [ "$status" -eq 0 ]
  [[ "$output" == *"deferred to AB#900 (blocking finding: operator sign-off kjell 2026-11-15)"* ]]
}

@test "comment: a confirm round emits the confirmed line and leaves lines 1-2 unchanged" {
  r="$(round 2 $H2 APPROVE '[]' "{\"round_kind\":\"confirm\",\"since\":\"$H1\",\"code_review\":\"not run\",\"confirms\":{\"M1\":\"closed\",\"M2\":\"still open\"}}")"
  run jq -r -f "$COMMENT" "$r"
  [ "$status" -eq 0 ]
  [ "$(sed -n 1p <<<"$output")" = "Independent review (round 2)" ]
  [ "$(sed -n 2p <<<"$output")" = "code-review: not run · reviewer: APPROVE · security-reviewer: not triggered" ]
  [ "$(tail -n 1 <<<"$output")" = "confirmed: M1 closed · M2 still open" ]
}

@test "comment: a full round has no confirmed line" {
  r="$(round 1 $H1 APPROVE '[]')"
  run jq -r -f "$COMMENT" "$r"
  [ "$status" -eq 0 ]
  [[ "$output" != *confirmed:* ]]
}

@test "comment: a confirm round with an invalid confirm state is refused" {
  r="$(round 2 $H2 APPROVE '[]' "{\"round_kind\":\"confirm\",\"since\":\"$H1\",\"code_review\":\"not run\",\"confirms\":{\"M1\":\"maybe\"}}")"
  run jq -r -f "$COMMENT" "$r"
  [ "$status" -ne 0 ]
}

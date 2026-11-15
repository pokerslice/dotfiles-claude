#!/usr/bin/env bats
# REQ-979 -- only blocking findings earn a fix round.
#
# Spec pass: written before the implementation. The entry points are two jq
# filters over an item's review-round records (the shape review-comment.jq
# renders; board-ops.md § Review-round record), run as
#   jq -n -f review-triage.jq <round.json>...   # stdout: the triage, JSON
#   jq -n -f review-brief.jq  <round.json>...   # stdout: the re-review brief, JSON
# A finding carries `blocking: true` when its Reviewer marks it blocking; an
# orchestrator-judged defect carries `judged_by: "orchestrator"` and `violates`
# (the acceptance scenario it breaks). The triage prints
#   {"fix_round": [<finding ids>], "follow_up": "AB#N"|null, "deferred": [<ids>]}
# and exits non-zero (refusing the record) on an unnamed-scenario judgement.

REPO_ROOT="${BATS_TEST_DIRNAME}/../.."
REFS="${REPO_ROOT}/home/skills/drain/references"
TRIAGE="${REFS}/review-triage.jq"
BRIEF="${REFS}/review-brief.jq"
H1=0123456789abcdef0123456789abcdef01234567
H2=89abcdef0123456789abcdef0123456789abcdef

# round <n> <head> <reviewer> <findings-json> -> prints the record's file path
round() {
  local f="$BATS_TEST_TMPDIR/r$1.json"
  jq -n --argjson n "$1" --arg h "$2" --arg v "$3" --argjson f "$4" \
    '{round:$n, head:$h, code_review:"no findings", reviewer:$v,
      security_reviewer:"not triggered", findings:$f}' >"$f"
  echo "$f"
}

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
  [ "$status" -ne 0 ]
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
  [ "$status" -ne 0 ]
}

# @verifies REQ-979
@test "REQ-979: A fix round is re-reviewed on its own changes" {
  r1="$(round 1 $H1 "REQUEST CHANGES" '[
    {"id":"M1","source":"reviewer","severity":"MEDIUM","class":"fail-open-check","summary":"x","blocking":true,"disposition":"fix-next-round"},
    {"id":"L1","source":"code-review","severity":"LOW","class":"naming-nit","summary":"y","disposition":"deferred","follow_up":"AB#900"}]')"
  run jq -c -n -f "$BRIEF" "$r1"
  [ "$status" -eq 0 ]
  # The changes since the last reviewed revision, and the findings still open.
  [ "$(jq -r '.since' <<<"$output")" = "$H1" ]
  [ "$(jq -c '.open' <<<"$output")" = '["M1"]' ]
  # The reviewer is asked to report each open finding as closed or still open.
  [ "$(jq -c '.report_each_as' <<<"$output")" = '["closed","still open"]' ]
}

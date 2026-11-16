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
  # Beside a blocker the round fixes: a REQUEST CHANGES round is answered by a fix round.
  r="$(round 1 $H1 "REQUEST CHANGES" '[
    {"id":"M1","source":"reviewer","severity":"MEDIUM","class":"fail-open-check","summary":"x","blocking":true,"disposition":"deferred","follow_up":"AB#900","signoff":"kjell 2026-11-15"},
    {"id":"M2","source":"reviewer","severity":"MEDIUM","class":"wrong-default","summary":"x","blocking":true,"disposition":"fix-next-round"}]')"
  run jq -c -n -f "$TRIAGE" "$r"
  [ "$status" -eq 0 ]
  [ "$(jq -c '.fix_round' <<<"$output")" = '["M2"]' ]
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
  [[ "$output" == *"violates is missing or does not match"* ]]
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

# ---- AB#983 round 2: one test per fixed finding class -----------------------

# doc_block <file> <heading-regex> [n] -- the n-th ```sh block (default 1) after
# the first line matching <heading-regex>; an indented block is de-indented.
doc_block() {
  awk -v want="${3:-1}" -v h="$2" '
    !f && $0 ~ h { f = 1; next }
    f && !c && /^ *```sh$/ { n++; if (n == want) { c = 1; ind = index($0, "`") - 1 }; next }
    c && /^ *```$/ { exit }
    c { print substr($0, ind + 1) }' "$1"
}
DRAIN="${REPO_ROOT}/home/skills/drain/SKILL.md"
OPS="${REFS}/board-ops.md"
SEC_FAIL='{"id":"SR-1","source":"security-reviewer","severity":"HIGH","class":"path-traversal","summary":"x","disposition":"fix-next-round"}'

# kinds: a reviewer finding of severity BLOCKING (no blocking mark)
@test "triage: a reviewer finding of severity BLOCKING is reviewer-blocking" {
  b='{"id":"B1","source":"reviewer","severity":"BLOCKING","class":"fail-open-check","summary":"x","disposition":"fix-next-round"}'
  r="$(round 1 $H1 "REQUEST CHANGES" "[$b]")"
  run jq -c -n -f "$TRIAGE" "$r"
  [ "$status" -eq 0 ]
  [ "$(jq -c '.fix_round' <<<"$output")" = '["B1"]' ]
  # Deferred without the operator's sign-off it still earns the round, as unsigned.
  r="$(round 1 $H1 "REQUEST CHANGES" "[$(jq -c '.disposition = "deferred" | .follow_up = "AB#900"' <<<"$b")]")"
  run jq -c -n -f "$TRIAGE" "$r"
  [ "$status" -eq 0 ]
  [ "$(jq -c '[.fix_round, .unsigned]' <<<"$output")" = '[["B1"],["B1"]]' ]
}

# kinds: a LOW security-reviewer finding (operator decision, 2026-11-16)
@test "triage: a LOW security finding may be fixed in-round; deferring it needs the sign-off" {
  s='{"id":"SR-1","source":"security-reviewer","severity":"LOW","class":"log-noise","summary":"x","disposition":"fix-next-round"}'
  r="$(round 1 $H1 APPROVE "[$s]" '{"security_reviewer":"PASS"}')"
  run jq -c -n -f "$TRIAGE" "$r"
  [ "$status" -eq 0 ]
  [ "$(jq -c '.fix_round' <<<"$output")" = '["SR-1"]' ]
  run jq -r -f "$COMMENT" "$r"
  [ "$status" -eq 0 ]
  r="$(round 1 $H1 APPROVE "[$(jq -c '.disposition = "deferred" | .follow_up = "AB#900"' <<<"$s")]" '{"security_reviewer":"PASS"}')"
  run jq -c -n -f "$TRIAGE" "$r"
  [ "$status" -eq 0 ]
  [ "$(jq -c '[.fix_round, .unsigned, .deferred]' <<<"$output")" = '[["SR-1"],["SR-1"],[]]' ]
  run jq -r -f "$COMMENT" "$r"
  [ "$status" -ne 0 ]
  r="$(round 1 $H1 APPROVE "[$(jq -c '.disposition = "deferred" | .follow_up = "AB#900" | .signoff = "kjell 2026-11-16"' <<<"$s")]" '{"security_reviewer":"PASS"}')"
  run jq -c -n -f "$TRIAGE" "$r"
  [ "$(jq -c '[.fix_round, .unsigned, .deferred]' <<<"$output")" = '[[],[],["SR-1"]]' ]
}

# kinds: CRITICAL or HIGH from any source (operator decision, 2026-11-16)
@test "triage: a CRITICAL or HIGH finding from any source earns the round; deferring it needs the sign-off" {
  c='{"id":"C1","source":"code-review","severity":"CRITICAL","class":"command-injection","summary":"x","disposition":"fix-next-round"}'
  r="$(round 1 $H1 APPROVE "[$c]")"
  run jq -c -n -f "$TRIAGE" "$r"
  [ "$status" -eq 0 ]
  [ "$(jq -c '.fix_round' <<<"$output")" = '["C1"]' ]
  h='{"id":"H2","source":"reviewer","severity":"HIGH","class":"auth-bypass","summary":"x","disposition":"deferred","follow_up":"AB#900"}'
  r="$(round 1 $H1 APPROVE "[$h]")"
  run jq -c -n -f "$TRIAGE" "$r"
  [ "$status" -eq 0 ]
  [ "$(jq -c '[.fix_round, .unsigned]' <<<"$output")" = '[["H2"],["H2"]]' ]
  run jq -r -f "$COMMENT" "$r"
  [ "$status" -ne 0 ]
  [[ "$output" == *"signoff is missing or does not match"* ]]
  r="$(round 1 $H1 APPROVE "[$(jq -c '.signoff = "kjell 2026-11-16"' <<<"$h")]")"
  run jq -c -n -f "$TRIAGE" "$r"
  [ "$(jq -c '.fix_round' <<<"$output")" = '[]' ]
  run jq -r -f "$COMMENT" "$r"
  [ "$status" -eq 0 ]
  [[ "$output" == *"H2 HIGH auth-bypass → deferred to AB#900 (blocking finding: operator sign-off kjell 2026-11-16)"* ]]
}

# signed-off-blocker-deadlock: a REQUEST CHANGES round is answered by a fix round
@test "triage: a REQUEST CHANGES round whose every blocker is signed off is refused" {
  r="$(round 1 $H1 "REQUEST CHANGES" '[
    {"id":"M1","source":"reviewer","severity":"MEDIUM","class":"fail-open-check","summary":"x","blocking":true,"disposition":"deferred","follow_up":"AB#900","signoff":"kjell 2026-11-15"}]')"
  run jq -c -n -f "$TRIAGE" "$r"
  refused "no finding earns a fix round — a sign-off defers a blocker, never the verdict"
}

# still-open-relabel: a still-open finding keeps what it was raised with
@test "triage: a still-open finding re-recorded with a different source, severity or class is refused" {
  r1="$(round 1 $H1 APPROVE "[$SEC_FAIL]" '{"security_reviewer":"FAIL"}')"
  for change in '.source = "reviewer"' '.severity = "LOW"' '.class = "other-class"' '.blocking = true | .source = "reviewer"'; do
    again="$(jq -c "$change"' | .disposition = "deferred" | .follow_up = "AB#900" | .signoff = "kjell 2026-11-16"' <<<"$SEC_FAIL")"
    r2="$(round 2 $H2 APPROVE "[$again]" "{\"round_kind\":\"confirm\",\"since\":\"$H1\",\"code_review\":\"not run\",\"security_reviewer\":\"PASS\",\"confirms\":{\"SR-1\":\"still open\"}}")"
    run jq -c -n -f "$TRIAGE" "$r1" "$r2"
    refused "finding SR-1 is still open, so it keeps the source, severity, class"
  done
  # The same finding, kept as raised and deferred with the operator's sign-off, stands.
  again="$(jq -c '.disposition = "deferred" | .follow_up = "AB#900" | .signoff = "kjell 2026-11-16"' <<<"$SEC_FAIL")"
  r2="$(round 2 $H2 APPROVE "[$again]" "{\"round_kind\":\"confirm\",\"since\":\"$H1\",\"code_review\":\"not run\",\"security_reviewer\":\"PASS\",\"confirms\":{\"SR-1\":\"still open\"}}")"
  run jq -c -n -f "$TRIAGE" "$r1" "$r2"
  [ "$status" -eq 0 ]
  [ "$(jq -c '.fix_round' <<<"$output")" = '[]' ]
}

@test "triage: a finding confirmed closed and recorded again is refused" {
  confirm_fixture '{"M1":"closed"}' "[$BLOCK_M1]"
  run jq -c -n -f "$TRIAGE" "$r1" "$r2"
  refused "finding M1 is confirmed closed, so it is not recorded again"
}

# confirm-skips-security-reviewer: once triggered, the security-reviewer runs every round
@test "triage: a round that drops the security-reviewer after it ran is refused" {
  r1="$(round 1 $H1 APPROVE "[$SEC_FAIL]" '{"security_reviewer":"FAIL"}')"
  r2="$(round 2 $H2 APPROVE '[]' "{\"round_kind\":\"confirm\",\"since\":\"$H1\",\"code_review\":\"not run\",\"confirms\":{\"SR-1\":\"closed\"}}")"
  run jq -c -n -f "$TRIAGE" "$r1" "$r2"
  refused "the security-reviewer ran on an earlier round, so it runs on this one"
  r2="$(round 2 $H2 APPROVE '[]' "{\"round_kind\":\"confirm\",\"since\":\"$H1\",\"code_review\":\"not run\",\"security_reviewer\":\"PASS\",\"confirms\":{\"SR-1\":\"closed\"}}")"
  run jq -c -n -f "$TRIAGE" "$r1" "$r2"
  [ "$status" -eq 0 ]
}

# confirm-round-not-required / post-waiver-round-undefined: which round may follow which
@test "triage: after a fix round, a round that skipped /code-review and is not a confirm round is refused" {
  r1="$(round 1 $H1 "REQUEST CHANGES" "[$BLOCK_M1]")"
  r2="$(round 2 $H2 APPROVE '[]' '{"code_review":"not run"}')"
  run jq -c -n -f "$TRIAGE" "$r1" "$r2"
  refused "the round after a fix round is a confirm round — or a full re-review, which re-runs /code-review"
}

@test "triage: a confirm round after a waiver, or after a round with nothing to fix, is refused" {
  w="$BATS_TEST_TMPDIR/w1.json"
  printf '%s\n' '{"round":1,"waiver":{"by":"kjell","when":"2026-11-16","reason":"r"}}' >"$w"
  r2="$(round 2 $H2 APPROVE '[]' "{\"round_kind\":\"confirm\",\"since\":\"$H1\",\"code_review\":\"not run\",\"confirms\":{\"M1\":\"closed\"}}")"
  run jq -c -n -f "$TRIAGE" "$w" "$r2"
  refused "the round after a waiver is a full review, never a confirm round"
  # The round after a waiver is a full review: accepted.
  r2="$(round 2 $H2 APPROVE '[]')"
  run jq -c -n -f "$TRIAGE" "$w" "$r2"
  [ "$status" -eq 0 ]
  r1="$(round 1 $H1 APPROVE '[]')"
  r2="$(round 2 $H2 APPROVE '[]' "{\"round_kind\":\"confirm\",\"since\":\"$H1\",\"code_review\":\"not run\",\"confirms\":{\"M1\":\"closed\"}}")"
  run jq -c -n -f "$TRIAGE" "$r1" "$r2"
  refused "sent nothing to a fix round, so there is nothing to confirm"
}

# brief-omits-classes + surviving mutation (multi-round brief)
@test "triage: a two-round brief takes since from the last round and open from its fix set, with classes" {
  confirm_fixture '{"M1":"closed"}' '[
    {"id":"M2","source":"reviewer","severity":"MEDIUM","class":"wrong-default","summary":"x","blocking":true,"disposition":"fix-next-round"}]' \
    '{"reviewer":"REQUEST CHANGES"}'
  run jq -c -n --arg mode brief -f "$TRIAGE" "$r1" "$r2"
  [ "$status" -eq 0 ]
  [ "$(jq -r '.since' <<<"$output")" = "$H2" ]
  [ "$(jq -c '.open' <<<"$output")" = '["M2"]' ]
  [ "$(jq -c '.carry' <<<"$output")" = '[{"id":"M2","source":"reviewer","severity":"MEDIUM","class":"wrong-default","blocking":true}]' ]
}

@test "triage: the brief never prints a violated scenario's name" {
  r="$(round 1 $H1 APPROVE '[
    {"id":"M1","source":"reviewer","severity":"MEDIUM","class":"wrong-default","summary":"x","judged_by":"orchestrator","violates":"SECRET scenario","disposition":"fix-next-round"}]')"
  run jq -c -n --arg mode brief -f "$TRIAGE" "$r"
  [ "$status" -eq 0 ]
  [[ "$output" != *SECRET* ]]
}

# class-not-validated
@test "triage: a finding with no class, a malformed class or an over-long class is refused" {
  for c in 'del(.class)' '.class = null' '.class = "Fail Open"' '.class = "a-b-c-d-e-f"' \
           '.class = "abcdefghijklmnopqrstuvwxyz-abcdefghijklmnopqrstuvwxyz"'; do
    r="$(round 1 $H1 "REQUEST CHANGES" "[$(jq -c "$c" <<<"$BLOCK_M1")]")"
    run jq -c -n -f "$TRIAGE" "$r"
    refused "finding M1: class is missing or does not match"
  done
}

# duplicate-finding-ids
@test "triage: two findings of one round with the same id are refused" {
  r="$(round 1 $H1 "REQUEST CHANGES" "[$BLOCK_M1,"'
    {"id":"M1","source":"code-review","severity":"LOW","class":"naming-nit","summary":"y","disposition":"deferred","follow_up":"AB#900"}]')"
  run jq -c -n -f "$TRIAGE" "$r"
  refused "two findings share an id"
}

# seen-class-overcounts: only classes earlier rounds sent to a fix round count
@test "triage: round 3 may fix a class earlier rounds only deferred" {
  r1="$(round 1 $H1 "REQUEST CHANGES" "[$BLOCK_M1,"'
    {"id":"L1","source":"code-review","severity":"LOW","class":"naming-nit","summary":"y","disposition":"deferred","follow_up":"AB#900"}]')"
  r2="$(round 2 $H2 "REQUEST CHANGES" '[{"id":"M2","source":"reviewer","severity":"MEDIUM","class":"wrong-default","summary":"x","blocking":true,"disposition":"fix-next-round"}]')"
  r3="$(round 3 $H3 "REQUEST CHANGES" '[{"id":"M3","source":"reviewer","severity":"MEDIUM","class":"naming-nit","summary":"x","blocking":true,"disposition":"fix-next-round"}]')"
  run jq -c -n -f "$TRIAGE" "$r1" "$r2" "$r3"
  [ "$status" -eq 0 ]
  [ "$(jq -c '.fix_round' <<<"$output")" = '["M3"]' ]
}

# verdict-values-unvalidated
@test "triage: a verdict or code_review value outside its enum is refused" {
  r="$(round 1 $H1 "REQUEST_CHANGES" '[]')"
  run jq -c -n -f "$TRIAGE" "$r"
  refused "reviewer must be APPROVE or REQUEST CHANGES"
  r="$(round 1 $H1 APPROVE '[]' '{"security_reviewer":"pass"}')"
  run jq -c -n -f "$TRIAGE" "$r"
  refused "security_reviewer must be PASS, FAIL or not triggered"
  r="$(round 1 $H1 APPROVE '[]' '{"code_review":"3 findings: x"}')"
  run jq -c -n -f "$TRIAGE" "$r"
  refused "code_review is missing or does not match"
}

# waiver-skips-validation
@test "triage: a waiver record holding anything beyond the operator's attestation is refused" {
  w="$BATS_TEST_TMPDIR/w2.json"
  r1="$(round 1 $H1 APPROVE '[]')"
  for rec in '{"round":2,"waiver":{"by":"kjell","when":"2026-11-16","reason":"r"},"findings":[{"id":"x\n[a](b)","disposition":"deferred","follow_up":"AB#1\n<s>"}]}' \
             '{"round":2,"waiver":{"by":"kjell\n<b>","when":"2026-11-16","reason":"r"}}' \
             '{"round":2,"waiver":{"by":"kjell","when":"16 Nov","reason":"r"}}' \
             '{"round":2,"waiver":{"by":"kjell","when":"2026-11-16"}}' \
             '{"round":2,"waiver":"kjell 2026-11-16"}'; do
    printf '%s\n' "$rec" >"$w"
    run jq -c -n -f "$TRIAGE" "$r1" "$w"
    refused "a waiver record is exactly"
    [[ "$output" != *"<s>"* && "$output" != *"<b>"* && "$output" != *"[a](b)"* ]]
  done
}

# violates-pattern-loose / violates-orchestrator-trusted
@test "triage and comment: a violated scenario name outside plain ASCII text is refused" {
  for v in $'A scenario‮' $'A scenario x' $'A scenario\u0085' 'A <b>scenario</b>' 'A [link](x)' ' leading space'; do
    f="$(jq -c --arg v "$v" '{id:"M1",source:"reviewer",severity:"MEDIUM",class:"wrong-default",summary:"x",
         judged_by:"orchestrator",violates:$v,disposition:"fix-next-round"}' <<<'null')"
    r="$(round 1 $H1 APPROVE "[$f]")"
    run jq -c -n -f "$TRIAGE" "$r"
    refused "an orchestrator-judged defect must name the scenario it violates"
    run jq -r -f "$COMMENT" "$r"
    [ "$status" -ne 0 ]
  done
}

# triage-render-disagree + duplicated-jq-rules: one rule set, provably shared
@test "triage and comment: the shared rule block is byte-identical in both programs" {
  shared() { awk '/^# ---- shared rules:/ { f = 1 } f { print } /^# ---- end shared rules ----$/ { exit }' "$1"; }
  [ -n "$(shared "$TRIAGE")" ]
  [ "$(shared "$TRIAGE" | tail -1)" = '# ---- end shared rules ----' ]
  [ "$(shared "$TRIAGE")" = "$(shared "$COMMENT")" ]
  # Neither program defines a rule of the block a second time outside it.
  for d in $(shared "$TRIAGE" | sed -n 's/^def \([A-Za-z_]*\).*/\1/p'); do
    [ "$(grep -c "^def $d[:(]" "$TRIAGE")" -eq 1 ] || { echo "redefined in triage: $d"; return 1; }
    [ "$(grep -c "^def $d[:(]" "$COMMENT")" -eq 1 ] || { echo "redefined in comment: $d"; return 1; }
  done
}

@test "triage and comment: a single finding the triage accepts with nothing unsigned always renders" {
  local r t n=0
  # Every source x severity x disposition x triage field, as one round-1 record
  # each, with security_reviewer derived as board-ops.md defines it.
  jq -c -n --arg h "$H1" '
    [ "reviewer", "security-reviewer", "code-review" ][] as $s
    | [ "CRITICAL", "HIGH", "MEDIUM", "LOW", "BLOCKING", "INFO" ][] as $v
    | [ "fix-next-round", "deferred", "accepted-risk" ][] as $d
    | [ {}, {signoff: "kjell 2026-11-16"}, {blocking: true}, {audit: "FORGED"}, {audit: "WEAK"},
        {judged_by: "orchestrator", violates: "A blocking finding earns a fix round"},
        {reason: "r", signoff: "kjell 2026-11-16"} ][] as $x
    | ({id: "F1", source: $s, severity: $v, class: "some-class", summary: "x", disposition: $d}
       + (if $d == "deferred" then {follow_up: "AB#900"} else {} end) + $x) as $f
    | {round: 1, head: $h, code_review: "no findings", reviewer: "APPROVE",
       security_reviewer: (if $s != "security-reviewer" then "not triggered"
         elif ($v | IN("CRITICAL", "HIGH", "MEDIUM", "BLOCKING")) and $d == "fix-next-round" then "FAIL"
         else "PASS" end),
       findings: [$f]}' >"$BATS_TEST_TMPDIR/corpus.jsonl"
  r="$BATS_TEST_TMPDIR/one.json"
  while IFS= read -r line; do
    printf '%s\n' "$line" >"$r"
    t="$(jq -c -n -f "$TRIAGE" "$r" 2>/dev/null)" || continue
    [[ $t == *'"unsigned":[]'* ]] || continue
    n=$((n + 1))
    jq -r -f "$COMMENT" "$r" >/dev/null 2>&1 || { echo "triage accepts, renderer refuses: $line"; return 1; }
  done <"$BATS_TEST_TMPDIR/corpus.jsonl"
  [ "$n" -gt 50 ]   # the corpus exercised the implication, not an empty set
}

# breadcrumb-commit-unchecked: the comment-only DEFERRED commit is checked by a block
@test "board-ops: the breadcrumb check passes a DEFERRED comment and refuses anything else" {
  local ws block base
  block="$(doc_block "$OPS" '^[*][*]The breadcrumb commit[*][*]' 1)"
  [ -n "$block" ]
  ws="$BATS_TEST_TMPDIR/ws"
  git init -q "$ws"
  printf '#!/bin/bash\necho "$1"\n' >"$ws/s.sh"
  printf '# T\n' >"$ws/d.md"
  git -C "$ws" add -A
  gc() { git -C "$ws" -c user.email=t@example.com -c user.name=T -c commit.gpgsign=false -c core.hooksPath=/dev/null commit -q "$@"; }
  gc -m base
  base="$(git -C "$ws" rev-parse HEAD)"
  REVIEW_DIR="$BATS_TEST_TMPDIR/rd"; mkdir -p "$REVIEW_DIR"
  jq -n --arg h "$base" '{round:1, head:$h, code_review:"no findings", reviewer:"APPROVE", security_reviewer:"not triggered",
    findings:[{id:"L1",source:"code-review",severity:"LOW",class:"naming-nit",summary:"y",disposition:"deferred",follow_up:"AB#900"}]}' \
    >"$REVIEW_DIR/7-round-1.json"
  bc() { env WS="$ws" HARNESS="$REPO_ROOT" REVIEW_DIR="$REVIEW_DIR" id=7 bash -c "$block"; }
  try() { # <file> <line> -- append one line on top of the approved head, commit, run the check
    git -C "$ws" reset -q --hard "$base"
    printf '%s\n' "$2" >>"$ws/$1"
    gc -am crumb
    run bc
  }
  try s.sh '# DEFERRED: AB#900';               [ "$status" -eq 0 ]
  try s.sh '  # DEFERRED: AB#900 (L1)';        [ "$status" -eq 0 ]
  try d.md '<!-- DEFERRED: AB#900 (L1, SR-2) -->'; [ "$status" -eq 0 ]
  try s.sh '# DEFERRED: AB#901';               [ "$status" -ne 0 ]   # not the item's follow-up
  try s.sh '# DEFERRED: AB#900 because x';     [ "$status" -ne 0 ]   # free text
  try s.sh "# @$(echo verifies) REQ-979";      [ "$status" -ne 0 ]   # spelled apart: not a trace
  try s.sh '# shellcheck disable=SC2086';      [ "$status" -ne 0 ]
  try s.sh '# DEFERRED: AB#900 # noqa';        [ "$status" -ne 0 ]
  try s.sh 'rm -rf /tmp/x # DEFERRED: AB#900'; [ "$status" -ne 0 ]
  # A deleted line, or a new file, is not a breadcrumb.
  git -C "$ws" reset -q --hard "$base"; printf '#!/bin/bash\n' >"$ws/s.sh"; gc -am crumb
  run bc; [ "$status" -ne 0 ]
  git -C "$ws" reset -q --hard "$base"; printf '# DEFERRED: AB#900\n' >"$ws/n.sh"; git -C "$ws" add n.sh; gc -m crumb
  run bc; [ "$status" -ne 0 ]
}

# reviewed-head-ignores-triage: before 2f the triage must send nothing to a fix round
@test "SKILL: before 2f, a record whose triage still sends a finding to a fix round STOPs" {
  local block
  block="$(doc_block "$DRAIN" '^[*][*]Before 2f[*][*]' 1)"
  [ -n "$block" ]
  REVIEW_DIR="$BATS_TEST_TMPDIR/rd"; mkdir -p "$REVIEW_DIR"
  b2f() { env HARNESS="$REPO_ROOT" REVIEW_DIR="$REVIEW_DIR" id=7 bash -c "$block"; }
  jq -n --arg h "$H1" '{round:1, head:$h, code_review:"no findings", reviewer:"APPROVE", security_reviewer:"not triggered",
    findings:[{id:"B1",source:"reviewer",severity:"BLOCKING",class:"fail-open-check",summary:"y",disposition:"deferred",follow_up:"AB#900"}]}' \
    >"$REVIEW_DIR/7-round-1.json"
  run b2f; [ "$status" -ne 0 ]
  jq '.findings[0].signoff = "kjell 2026-11-16"' "$REVIEW_DIR/7-round-1.json" >"$BATS_TEST_TMPDIR/x" && mv "$BATS_TEST_TMPDIR/x" "$REVIEW_DIR/7-round-1.json"
  run b2f; [ "$status" -eq 0 ]
}

# triage-render-disagree: the triage block STOPs on an unsigned deferral
@test "SKILL: the triage block STOPs while a finding is deferred without the operator's sign-off" {
  local block
  block="$(doc_block "$DRAIN" '^[*][*]The triage[*][*] runs' 1)"
  [ -n "$block" ]
  REVIEW_DIR="$BATS_TEST_TMPDIR/rd"; mkdir -p "$REVIEW_DIR"
  tb() { env HARNESS="$REPO_ROOT" REVIEW_DIR="$REVIEW_DIR" id=7 N=1 bash -c "$block"; }
  jq -n --arg h "$H1" '{round:1, head:$h, code_review:"no findings", reviewer:"APPROVE", security_reviewer:"PASS",
    findings:[{id:"SR-1",source:"security-reviewer",severity:"LOW",class:"log-noise",summary:"y",disposition:"deferred",follow_up:"AB#900"}]}' \
    >"$REVIEW_DIR/7-round-1.json"
  run tb
  [ "$status" -ne 0 ]
  [[ "$output" == *"deferred without the operator's sign-off"* ]]
  jq '.findings[0] |= (.disposition = "fix-next-round" | del(.follow_up))' "$REVIEW_DIR/7-round-1.json" >"$BATS_TEST_TMPDIR/x" && mv "$BATS_TEST_TMPDIR/x" "$REVIEW_DIR/7-round-1.json"
  run tb
  [ "$status" -eq 0 ]
  [[ "$output" == *"fix_round: SR-1"* ]]
}

# confirmed-line-in-findings: the trusted $findings carry finding lines only
@test "SKILL: the fix-round block's trusted findings hold no confirmed: line" {
  local block ws base
  block="$(doc_block "$DRAIN" '^\*\*Every fix round dispatches a FRESH writer' 1)"
  ws="$BATS_TEST_TMPDIR/ws"; git init -q "$ws"; printf 'x\n' >"$ws/f"; git -C "$ws" add f
  git -C "$ws" -c user.email=t@example.com -c user.name=T -c commit.gpgsign=false -c core.hooksPath=/dev/null commit -qm base
  base="$(git -C "$ws" rev-parse HEAD)"
  REVIEW_DIR="$BATS_TEST_TMPDIR/rd"; mkdir -p "$REVIEW_DIR"
  jq -n --arg h "$H2" --arg s "$H1" '{round:2, head:$h, code_review:"not run", reviewer:"REQUEST CHANGES", security_reviewer:"not triggered",
    round_kind:"confirm", since:$s, confirms:{"M1":"still open"},
    findings:[{id:"M1",source:"reviewer",severity:"MEDIUM",class:"fail-open-check",summary:"y",blocking:true,disposition:"fix-next-round"}]}' \
    >"$REVIEW_DIR/7-round-2.json"
  printf '### Verdict: REQUEST CHANGES\n' >"$REVIEW_DIR/7-round-2.reviewer.txt"
  run env WS="$ws" HARNESS="$REPO_ROOT" REVIEW_DIR="$REVIEW_DIR" id=7 N=2 base="$base" \
    bash -c "$block"$'\n''printf "%s\n" "$findings"'
  [ "$status" -eq 0 ]
  [ "$output" = 'M1 MEDIUM fail-open-check [blocking] → fix in round 3' ]
}

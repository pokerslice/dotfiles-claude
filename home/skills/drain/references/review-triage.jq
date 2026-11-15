# review-triage.jq — decide, from ONE item's review-round records, which findings
# earn a fix round (drain SKILL.md § 2e "Fix rounds answer blocking findings";
# board-ops.md § Review-round record documents the record and the fields read here).
#
#   jq -c -n -f review-triage.jq "$REVIEW_DIR/$id"-round-*.json
#     stdout: {"round": N, "fix_round": [ids], "follow_up": "AB#N" | null, "deferred": [ids]}
#   jq -c -n --arg mode brief -f review-triage.jq "$REVIEW_DIR/$id"-round-*.json
#     stdout: {"round_kind": "confirm", "since": <sha>, "open": [ids],
#              "report_each_as": ["closed", "still open"]}   — the confirm-round brief
#
# Every record of the item is read, in any order (a glob sorts round-10 before
# round-2); the rounds must be exactly 1..N. A record that breaks a rule below is
# REFUSED: jq exits non-zero, prints nothing on stdout, and the drain STOPs before
# any fix dispatch. An error names the key, the finding id and the rule, never a
# value of free text (ids are checked against their pattern before one is named).
#
# A finding EARNS a fix round only as one of four closed kinds (allowlist polarity):
#   1. reviewer-blocking  — source `reviewer`, marked blocking by its Reviewer
#                           (`blocking: true`, or severity `BLOCKING`);
#   2. security           — source `security-reviewer`, severity MEDIUM or higher;
#   3. forged trace       — `audit: "FORGED"`, a `@verifies` tag the annotation
#                           audit found does not demonstrate its Requirement;
#   4. judged defect      — `judged_by: "orchestrator"` with `violates`, the name of
#                           the linked Requirement's Behavior scenario it breaks.
# Kinds 1-3 are the reviewers' verdicts, never the orchestrator's relabelling: one
# that is not `fix-next-round` must be an accepted risk or a deferral carrying the
# operator's `signoff`; without it, it earns the round anyway (`fix_round` lists it).
# Kind 4 earns a round only when the orchestrator records it `fix-next-round`.
# A `fix-next-round` finding of no kind is refused — with one exception: a WEAK
# trace (`audit: "WEAK"`) rides along in a round some other finding earns.
# Everything else is `deferred`, and every deferred finding of the item, across
# all its rounds, names the SAME `follow_up` (one follow-up Story per item).
#
# A confirm round (`round_kind: "confirm"`, rounds 2+) must also: not have re-run
# `/code-review` (`code_review: "not run"`); carry `since`, the previous round's
# `head`; and carry `confirms`, the reviewer's `closed` / `still open` for EXACTLY
# the findings the previous round sent to the fix round — a different set is a
# re-dispatch, never accepted. A `still open` finding is recorded again in the
# round's `findings` under the same id, where it is triaged like any other.
#
# Every reviewed round, too: a `REQUEST CHANGES` verdict carries at least one
# reviewer-blocking finding (its blockers are recorded as blocking); and from
# round 3 on, a finding that earns a round in a class already seen on the item is
# refused — the operator's STOP, never round four.

def bad($m): error("review triage: " + $m);
def ID:        "\\A[A-Z]{1,4}-?[0-9]{1,3}\\z";
def SHA:       "\\A[0-9a-f]{40}([0-9a-f]{24})?\\z";
def FOLLOW_UP: "\\AAB#[0-9]{1,7}\\z";
def SIGNOFF:   "\\A[A-Za-z][A-Za-z0-9_-]{0,31} [0-9]{4}-[0-9]{2}-[0-9]{2}\\z";
# The violated scenario's name: one line, no control character, 1-200 characters.
# It stays in the local record; review-comment.jq renders only fixed text for it.
def SCENARIO:  "\\A[^\\x00-\\x1f\\x7f]{1,200}\\z";
def SEVERITIES: ["CRITICAL", "HIGH", "MEDIUM", "LOW", "BLOCKING", "MINOR", "NIT", "INFO"];
def BLOCKING_SECURITY: ["CRITICAL", "HIGH", "MEDIUM", "BLOCKING"];
def CONFIRM_STATES: ["closed", "still open"];

# in_set($set) — is `.` one of $set (exact, by JSON equality)?
def in_set($set): . as $v | any($set[]; . == $v);
def str($k; $re): (.[$k] | type) == "string" and (.[$k] | test($re));

# check — validate one finding's shape; `.` is the finding, returned unchanged.
def check:
  if type != "object" then bad("a finding is not an object") else . end
  | if str("id"; ID) then . else bad("a finding's id is missing or does not match \(ID)") end
  | .id as $id
  | if (.source | in_set(["security-reviewer", "reviewer", "code-review"]) | not)
    then bad("finding \($id): source is missing or unknown") else . end
  | if (.severity | in_set(SEVERITIES) | not)
    then bad("finding \($id): severity is missing or unknown") else . end
  | if (.disposition | in_set(["fix-next-round", "deferred", "accepted-risk"]) | not)
    then bad("finding \($id): disposition is missing or unknown") else . end
  | if has("blocking") and (.blocking | type) != "boolean"
    then bad("finding \($id): blocking must be true or false") else . end
  | if .blocking == true and .source != "reviewer"
    then bad("finding \($id): only a reviewer finding is marked blocking") else . end
  | if has("audit") and (.audit | in_set(["FORGED", "WEAK"]) | not)
    then bad("finding \($id): audit must be FORGED or WEAK") else . end
  | if has("judged_by") and .judged_by != "orchestrator"
    then bad("finding \($id): judged_by must be orchestrator") else . end
  | if .judged_by == "orchestrator" and (str("violates"; SCENARIO) and (.violates | test("\\S")) | not)
    then bad("finding \($id): an orchestrator-judged defect must name the scenario it violates (violates)")
    else . end
  | if has("violates") and .judged_by != "orchestrator"
    then bad("finding \($id): violates is recorded only for an orchestrator-judged defect") else . end
  | if .disposition == "deferred" and (str("follow_up"; FOLLOW_UP) | not)
    then bad("finding \($id): a deferred finding needs follow_up matching \(FOLLOW_UP)") else . end
  | if has("signoff") and (str("signoff"; SIGNOFF) | not)
    then bad("finding \($id): signoff must be <handle> <YYYY-MM-DD>") else . end;

def reviewer_blocking: .source == "reviewer" and (.blocking == true or .severity == "BLOCKING");
def security_blocking: .source == "security-reviewer" and (.severity | in_set(BLOCKING_SECURITY));
def forged:            .audit == "FORGED";
def judged:            .judged_by == "orchestrator";
# Kinds 1-3 hold whatever the disposition; one not fixed needs the operator.
def verdict_kind:      reviewer_blocking or security_blocking or forged;
def signed_off:        .disposition != "fix-next-round" and has("signoff");
def forced:            verdict_kind and (signed_off | not);
def earns:             forced or (.disposition == "fix-next-round" and (verdict_kind or judged));

# fix_round — the ids a round sends to the next fix round; `.` is a record.
# Refuses a `fix-next-round` finding of no kind (a WEAK trace rides along only
# when another finding earns the round).
def fix_round:
  (.findings // []) as $f
  | ([ $f[] | select(earns) ] | length > 0) as $any
  | [ $f[]
      | if earns then .id
        elif .disposition == "fix-next-round" then
          if .audit == "WEAK" and $any then .id
          elif .audit == "WEAK" then bad("finding \(.id): a WEAK trace is fixed only in a round another finding earns; justify it in the proposal body or defer it")
          else bad("finding \(.id): fix-next-round is not earned (not reviewer-blocking, not a MEDIUM+ security finding, not a FORGED trace, not an orchestrator-judged defect naming the scenario it violates)") end
        else empty end ];

def record:
  if type != "object" then bad("a record is not an object") else . end
  | if (.round | type) != "number" or .round < 1 or .round != (.round | floor) or .round > 9999
    then bad("round must be a positive integer") else . end
  | .round as $n
  | if has("waiver") then .
    else
      if str("head"; SHA) then . else bad("round \($n): head is missing or is not a full sha") end
      | if (.findings | type) != "array" then bad("round \($n): findings must be an array") else . end
      | .findings |= map(check)
      | if has("round_kind") and (.round_kind | in_set(["full", "confirm"]) | not)
        then bad("round \($n): round_kind must be full or confirm") else . end
    end;

($ARGS.named.mode // "triage") as $mode
| if ($mode | in_set(["triage", "brief"]) | not) then bad("mode must be triage or brief") else . end
| [ inputs | record ] | sort_by(.round) as $rs
| if ($rs | length) == 0 then bad("no round record") else . end
| if ([ $rs[].round ] != [ range(1; ($rs | length) + 1) ])
  then bad("the records are not exactly rounds 1..N") else . end
# Each round's fix set, computed once (refuses an unearned fix-next-round).
| [ $rs[] | if has("waiver") then [] else fix_round end ] as $fx
# Every reviewed round: a REQUEST CHANGES verdict records its blockers as
# blocking; from round 3 on, a finding that earns a round in a class already seen
# on the item is the operator's STOP — never round four.
| ( range(0; $rs | length) as $i
    | $rs[$i] | select(has("waiver") | not)
    | .round as $n
    | if .reviewer == "REQUEST CHANGES" and (any(.findings[]; reviewer_blocking) | not)
      then bad("round \($n): the reviewer requests changes but no finding of it is recorded blocking — record its blockers, or re-dispatch an inconsistent report")
      else . end
    | [ $rs[:$i][] | .findings[]? | .class ] as $seen
    | if $n >= 3 and any(.findings[]; (.id | in_set($fx[$i])) and (.class | in_set($seen)))
      then bad("round \($n): a finding that earns a round is in a class already seen on this item — STOP for the operator, never round four")
      else . end
    | empty )
# Confirm rounds: checked against the round before.
, ( range(0; $rs | length) as $i
    | $rs[$i] | select(.round_kind == "confirm")
    | .round as $n
    | if $i == 0 then bad("round 1 is a full review, never a confirm round") else . end
    | if .code_review != "not run" then bad("round \($n): a confirm round does not re-run /code-review (code_review must be \"not run\")") else . end
    | if ($rs[$i - 1] | has("waiver")) or .since != $rs[$i - 1].head
      then bad("round \($n): since must be round \($n - 1)'s head") else . end
    | if (.confirms | type) != "object" then bad("round \($n): confirms must be an object") else . end
    | if (.confirms | keys) != ($fx[$i - 1] | unique)
      then bad("round \($n): confirms must classify exactly the findings round \($n - 1) sent to the fix round — re-dispatch the reviewer") else . end
    | if any(.confirms[]; (in_set(CONFIRM_STATES) | not))
      then bad("round \($n): each confirmed finding is closed or still open") else . end
    | [ .findings[].id ] as $ids
    | if any(.confirms | to_entries[]; .value == "still open" and (.key | in_set($ids) | not))
      then bad("round \($n): a still-open finding is recorded again in the round's findings under its id") else . end
    | empty )
, ( [ $rs[] | .findings[]? ] as $all
    | [ $all[] | select(.disposition == "deferred") | .follow_up ] | unique as $fu
    | if ($fu | length) > 1
      then bad("the deferred findings name \($fu | length) follow-ups; every deferred finding of an item names one (AB#<item> review residuals)")
      else . end
    | $rs[-1] as $last
    | if $mode == "triage" then
        { round: $last.round,
          fix_round: $fx[-1],
          follow_up: ($fu[0] // null),
          deferred: [ $all[] | select(.disposition == "deferred" and (forced | not)) | .id ] }
      else
        if ($last | has("waiver")) then bad("the last round is a waiver: nothing to confirm")
        elif ($fx[-1] | length) == 0 then bad("no finding of the last round earns a fix round: nothing to confirm")
        else { round_kind: "confirm", since: $last.head, open: $fx[-1],
               report_each_as: CONFIRM_STATES } end
      end )

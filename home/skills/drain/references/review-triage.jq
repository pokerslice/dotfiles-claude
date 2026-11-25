# review-triage.jq — decide, from ONE item's review-round records, which findings
# earn a fix round (drain SKILL.md § 2e "Only a blocking finding earns a fix round";
# board-ops.md § Review-round record documents the record and the fields read here).
#
#   jq -c -n -f review-triage.jq "$REVIEW_DIR/$id"-round-*.json
#     stdout: {"round": N, "fix_round": [ids], "follow_up": "AB#N" | null,
#              "deferred": [ids], "unsigned": [ids]}
#   jq -c -n --arg mode brief -f review-triage.jq "$REVIEW_DIR/$id"-round-*.json
#     stdout: {"round_kind": "confirm", "since": <sha>, "open": [ids],
#              "report_each_as": ["closed", "still open"],
#              "carry": [{id, source, severity, class, blocking?, audit?, judged_by?}]}
#     — the confirm-round brief; `carry` is what each open finding keeps when a
#     confirm round re-records it `still open` (its `violates`, free text, is
#     copied from the previous round's record, never printed).
#
# Every record of the item is read, in any order (a glob sorts round-10 before
# round-2); the rounds must be exactly 1..N. A record that breaks a rule below is
# REFUSED: jq exits non-zero, prints nothing on stdout, and the drain STOPs before
# any fix dispatch. An error names the key, the finding id and the rule, never a
# value of free text (ids are checked against their pattern before one is named).
# A finding's shape, and which finding needs the operator, are checked by the
# same rules review-comment.jq renders with (the shared block below): a finding
# the triage accepts, with `unsigned` empty, is one the renderer renders. The
# verdict line's derivation (`security_reviewer` from the findings) is the
# renderer's alone; the triage reads a round as having run the security-reviewer
# when it says so or holds a security-reviewer finding.
# DEFERRED: AB#1053 (C16)
# The triage does reconcile `code_review` with the record in the direction that
# loses a finding: a round counting more /code-review findings than it records
# (a still-open one re-recorded on a confirm round aside) is refused.
#
# A finding EARNS a fix round only as one of five closed kinds (allowlist polarity):
#   1. reviewer-blocking  — source `reviewer`, marked blocking by its Reviewer
#                           (`blocking: true`, or severity `BLOCKING`);
#   2. security           — source `security-reviewer`, any severity;
#   3. forged trace       — `audit: "FORGED"`, a `@verifies` tag the annotation
#                           audit found does not demonstrate its Requirement;
#   4. high severity      — severity `CRITICAL`, `HIGH` or `BLOCKING`, from any
#                           source (a `BLOCKING` that is not the reviewer's is
#                           still a must-fix);
#   5. judged defect      — `judged_by: "orchestrator"` with `violates`, the name of
#                           the linked Requirement's Behavior scenario it breaks.
# Kinds 1-4 are the reviewers' verdicts, never the orchestrator's relabelling
# (`needs_signoff`): one may be `fix-next-round`, an accepted risk, or a deferral
# carrying the operator's `signoff`. Deferred without it, it earns the round anyway:
# `fix_round` and `unsigned` list it, and the drain corrects the record (the
# finding becomes `fix-next-round`, or the operator's sign-off is recorded) before
# posting — the renderer refuses an unsigned deferral. A round before the last
# that still holds one is refused ("correct round k's record"), so neither a later
# full round nor a waiver drops it unsigned. Kind 5 earns a round only
# when the orchestrator records it `fix-next-round`. A `fix-next-round` finding of
# no kind is refused — with one exception: a WEAK trace (`audit: "WEAK"`) rides
# along in a round some other finding earns. Everything else is `deferred`, and
# every deferred finding of the item, across all its rounds, names the SAME
# `follow_up` (one follow-up Story per item).
#
# DEFERRED: AB#1053 (C12)
# Which round may follow which: round 1 and the round after a waiver are full
# reviews; the round after one whose fix set is empty is a full review; the round
# after a fix round is a confirm round (`round_kind: "confirm"`) — or a full
# re-review that re-runs /code-review (`code_review` not "not run"). A confirm
# round must: not re-run /code-review (`code_review: "not run"`); carry `since`,
# the previous round's `head`, and review a later one (`head` is not `since`);
# and carry `confirms`, the reviewer's `closed` /
# `still open` for EXACTLY the findings the previous round sent to the fix round —
# a different set is a re-dispatch, never accepted. A `still open` finding is
# recorded again in the round's `findings` under the same id, keeping the source,
# severity, class, blocking, audit, judged_by and violates it was raised with,
# and is triaged like any other; a `closed` one is not recorded again.
#
# Every reviewed round, too: a `REQUEST CHANGES` verdict carries at least one
# reviewer-blocking finding — on a confirm round that records no new reviewer
# finding, a `still open` finding that earns the round, of any source, stands for
# it; one that records a new reviewer finding needs a new reviewer finding that is
# recorded blocking or earns the round — and some finding of it earns a
# fix round (a sign-off defers a blocker, never the verdict); once the
# security-reviewer ran on an item, it runs on every later round; and from round
# 3 on, a finding that earns a round in a class an earlier round sent to a fix
# round is refused — the operator's STOP, never round four.

def bad($m): error("review triage: " + $m);
# ---- shared rules: byte-identical in review-triage.jq and review-comment.jq ----
# One rule set, two programs: tests/requirements/req-979-review-triage.bats
# compares this block across both files, so the triage and the renderer cannot
# drift on what a record may hold or on which finding needs the operator.
# DEFERRED: AB#1053 (C19, RN-6)
def ID:         "\\A[A-Z]{1,4}-?[0-9]{1,3}\\z";
def SHA:        "\\A[0-9a-f]{40}([0-9a-f]{24})?\\z";
def FOLLOW_UP:  "\\AAB#[0-9]{1,7}\\z";
def HANDLE:     "[A-Za-z][A-Za-z0-9_-]{0,31}";
def DATE:       "[0-9]{4}-[0-9]{2}-[0-9]{2}";
def SIGNOFF:    "\\A\(HANDLE) \(DATE)\\z";
# A class is a short kebab label of lower-case words, at most 48 characters: no
# digits, dots, slashes, colons or spaces, so no file:line, path or sentence fits.
def CLASS:      "\\A[a-z]+(-[a-z]+){0,4}\\z";
def CLASS_MAX:  48;
def CODE_REVIEW: "\\A(not run|no findings|[1-9][0-9]{0,2} findings?)\\z";
# The violated scenario's name (`violates`): ASCII letters, digits, spaces and
# , . ; : ' ( ) / _ - only, starting with a letter or digit, 1-200 characters.
# It is orchestrator-trusted — the form is checked, not that the Requirement has
# such a scenario — kept in the local record and never rendered or printed.
def SCENARIO:   "\\A[A-Za-z0-9][A-Za-z0-9 ,.;:'()/_-]{0,199}\\z";
def SOURCES:    ["security-reviewer", "reviewer", "code-review"];
def SEVERITIES: ["CRITICAL", "HIGH", "MEDIUM", "LOW", "BLOCKING", "MINOR", "NIT", "INFO"];
def DISPOSITIONS: ["fix-next-round", "deferred", "accepted-risk"];
def VERDICTS:   ["APPROVE", "REQUEST CHANGES"];
def SECURITY_VERDICTS: ["PASS", "FAIL", "not triggered"];
def ROUND_KINDS: ["full", "confirm"];
def CONFIRM_STATES: ["closed", "still open"];
def AUDITS:     ["FORGED", "WEAK"];
# A security-reviewer finding of one of these, still to fix, makes the round FAIL.
def BLOCKING_SECURITY: ["CRITICAL", "HIGH", "MEDIUM", "BLOCKING"];
# Severities whose deferral needs the operator, from ANY source: a `BLOCKING`
# from /code-review or the security-reviewer is as much a must-fix as one from
# the reviewer, so it is fixed or signed off, never deferred by the orchestrator.
def HIGH_SEVERITY: ["CRITICAL", "HIGH", "BLOCKING"];
# in_set($set) — is `.` one of $set (exact, by JSON equality)?
def in_set($set): . as $v | any($set[]; . == $v);
def reviewer_blocking: .source == "reviewer" and (.blocking == true or .severity == "BLOCKING");
# needs_signoff — a finding that is a reviewer's verdict, never the orchestrator's
# to waive: deferring it needs the operator's sign-off. Each may also be
# `fix-next-round`, and earns the round when it is (SKILL.md § 2e).
def needs_signoff:
  reviewer_blocking
  or .source == "security-reviewer"
  or .audit == "FORGED"
  or (.severity | in_set(HIGH_SEVERITY));
# ---- end shared rules ----

def str($k; $re): (.[$k] | type) == "string" and (.[$k] | test($re));

# check — validate one finding's shape; `.` is the finding, returned unchanged.
def check:
  if type != "object" then bad("a finding is not an object") else . end
  | if str("id"; ID) then . else bad("a finding's id is missing or does not match \(ID)") end
  | .id as $id
  | if (.source | in_set(SOURCES) | not)
    then bad("finding \($id): source is missing or unknown") else . end
  | if (.severity | in_set(SEVERITIES) | not)
    then bad("finding \($id): severity is missing or unknown") else . end
  | if (str("class"; CLASS) and (.class | length) <= CLASS_MAX) | not
    then bad("finding \($id): class is missing or does not match \(CLASS) (at most \(CLASS_MAX) characters)") else . end
  | if (.disposition | in_set(DISPOSITIONS) | not)
    then bad("finding \($id): disposition is missing or unknown") else . end
  | if has("blocking") and (.blocking | type) != "boolean"
    then bad("finding \($id): blocking must be true or false") else . end
  | if .blocking == true and .source != "reviewer"
    then bad("finding \($id): only a reviewer finding is marked blocking") else . end
  | if has("audit") and (.audit | in_set(AUDITS) | not)
    then bad("finding \($id): audit must be FORGED or WEAK") else . end
  | if has("judged_by") and .judged_by != "orchestrator"
    then bad("finding \($id): judged_by must be orchestrator") else . end
  | if .judged_by == "orchestrator" and (str("violates"; SCENARIO) | not)
    then bad("finding \($id): an orchestrator-judged defect must name the scenario it violates (violates, matching \(SCENARIO))")
    else . end
  | if has("violates") and .judged_by != "orchestrator"
    then bad("finding \($id): violates is recorded only for an orchestrator-judged defect") else . end
  | if .disposition == "deferred" and (str("follow_up"; FOLLOW_UP) | not)
    then bad("finding \($id): a deferred finding needs follow_up matching \(FOLLOW_UP)") else . end
  | if has("signoff") and (str("signoff"; SIGNOFF) | not)
    then bad("finding \($id): signoff must be <handle> <YYYY-MM-DD>") else . end
  # An accepted risk is the operator's, always: a reason (kept local) and a sign-off.
  | if .disposition == "accepted-risk" and ((str("reason"; "\\S") and has("signoff")) | not)
    then bad("finding \($id): an accepted risk needs a reason and the operator's signoff") else . end;

def judged: .judged_by == "orchestrator";
# unsigned — a finding that needs the operator, deferred without the sign-off:
# it goes to the fix round, and the record is corrected before it is posted.
def unsigned: needs_signoff and .disposition == "deferred" and (has("signoff") | not);
def earns:    unsigned or (.disposition == "fix-next-round" and (needs_signoff or judged));
# identity — what a `still open` finding keeps from the round that raised it.
def identity: { source, severity, class, blocking: (.blocking // false), audit, judged_by, violates };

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
          else bad("finding \(.id): fix-next-round is not earned (not reviewer-blocking, not a security-reviewer finding, not a FORGED trace, not CRITICAL, HIGH or BLOCKING, not an orchestrator-judged defect naming the scenario it violates)") end
        else empty end ];

def record:
  if type != "object" then bad("a record is not an object") else . end
  | if (.round | type) != "number" or .round < 1 or .round != (.round | floor) or .round > 9999
    then bad("round must be a positive integer") else . end
  | .round as $n
  | if has("waiver") then
      # A waiver holds the operator's attestation and nothing else.
      if (keys != ["round", "waiver"]) or (.waiver | type) != "object"
         or ((.waiver | keys) != ["by", "reason", "when"])
         or (.waiver | (str("by"; "\\A\(HANDLE)\\z") and str("when"; "\\A\(DATE)\\z") and str("reason"; "\\S")) | not)
      then bad("round \($n): a waiver record is exactly {round, waiver: {by: <handle>, when: <YYYY-MM-DD>, reason}}")
      else . end
    else
      if str("head"; SHA) then . else bad("round \($n): head is missing or is not a full sha") end
      | if str("code_review"; CODE_REVIEW) then . else bad("round \($n): code_review is missing or does not match \(CODE_REVIEW)") end
      | if (.reviewer | in_set(VERDICTS) | not) then bad("round \($n): reviewer must be APPROVE or REQUEST CHANGES") else . end
      | if (.security_reviewer | in_set(SECURITY_VERDICTS) | not)
        then bad("round \($n): security_reviewer must be PASS, FAIL or not triggered") else . end
      | if (.findings | type) != "array" then bad("round \($n): findings must be an array") else . end
      | .findings |= map(check)
      | if ([ .findings[].id ] | length) != ([ .findings[].id ] | unique | length)
        then bad("round \($n): two findings share an id — every finding of a round has its own") else . end
      | if has("round_kind") and (.round_kind | in_set(ROUND_KINDS) | not)
        then bad("round \($n): round_kind must be full or confirm") else . end
      | if .round_kind != "confirm" and (has("since") or has("confirms"))
        then bad("round \($n): since and confirms are recorded only on a confirm round") else . end
      # A /code-review finding left out of the record would be dropped with no
      # sign-off: the count recorded is at most the code-review findings recorded
      # (a still-open one re-recorded on a confirm round is not a new one).
      | (if (.confirms | type) == "object" then [ .confirms | to_entries[] | select(.value == "still open") | .key ] else [] end) as $again
      | (.code_review | capture("\\A(?<n>[0-9]+) ").n // "0" | tonumber) as $counted
      | if $counted > ([ .findings[] | select(.source == "code-review" and (.id | in_set($again) | not)) ] | length)
        then bad("round \($n): code_review counts more findings than the round records from /code-review — record every one")
        else . end
    end;

($ARGS.named.mode // "triage") as $mode
| if ($mode | in_set(["triage", "brief"]) | not) then bad("mode must be triage or brief") else . end
| [ inputs | record ] | sort_by(.round) as $rs
| if ($rs | length) == 0 then bad("no round record") else . end
| if ([ $rs[].round ] != [ range(1; ($rs | length) + 1) ])
  then bad("the records are not exactly rounds 1..N") else . end
# Each round's fix set, computed once (refuses an unearned fix-next-round).
| [ $rs[] | if has("waiver") then [] else fix_round end ] as $fx
# Every reviewed round, checked against the rounds before it.
| ( range(0; $rs | length) as $i
    | $rs[$i] | select(has("waiver") | not)
    | .round as $n
    | (if $i == 0 then null else $rs[$i - 1] end) as $prev
    # A REQUEST CHANGES verdict records its blockers, and is answered by a fix
    # round: a sign-off defers a blocker, never the reviewer's verdict.
    # On a confirm round the reviewer's blocker may be a finding still open from
    # the round before, of any source: re-recorded as raised, it cannot be marked
    # blocking, and it earns the round as what it is. It stands for the verdict
    # only when the round records no NEW reviewer finding: a new one may be the
    # blocker the verdict names, so a new reviewer finding must then be recorded
    # blocking, or earn the round otherwise.
    | (if .round_kind == "confirm" and (.confirms | type) == "object"
       then [ .confirms | to_entries[] | select(.value == "still open") | .key ] else [] end) as $still
    | [ .findings[] | select(.source == "reviewer" and (.id | in_set($still) | not)) ] as $new
    | if .reviewer == "REQUEST CHANGES"
         and (if .round_kind == "confirm" and ($new | length) > 0
              then any($new[]; reviewer_blocking or earns)
              else any(.findings[]; reviewer_blocking or ((.id | in_set($still)) and earns)) end | not)
      then bad("round \($n): the reviewer requests changes but no finding of it is recorded blocking — record its blockers, or re-dispatch an inconsistent report")
      else . end
    # A deferral that needs the operator is corrected in its own round's record
    # before the next round is recorded, so no later round drops it unsigned.
    | (if $i < ($rs | length) - 1 then [ .findings[] | select(unsigned) | .id ] else [] end) as $u
    | if ($u | length) > 0
      then bad("round \($n): finding \($u[0]) is deferred without the operator's sign-off and a later round is recorded — correct round \($n)'s record (fix-next-round, or the sign-off)")
      else . end
    | if .reviewer == "REQUEST CHANGES" and ($fx[$i] | length) == 0
      then bad("round \($n): the reviewer requests changes but no finding earns a fix round — a sign-off defers a blocker, never the verdict: STOP for the operator")
      else . end
    # Which kind of round may follow which.
    | if .round_kind == "confirm" then
        if $prev == null then bad("round 1 is a full review, never a confirm round")
        elif ($prev | has("waiver")) then bad("round \($n): the round after a waiver is a full review, never a confirm round")
        elif ($fx[$i - 1] | length) == 0 then bad("round \($n): round \($n - 1) sent nothing to a fix round, so there is nothing to confirm — a full review")
        else . end
      elif $prev != null and ($prev | has("waiver") | not) and ($fx[$i - 1] | length) > 0
           and .code_review == "not run"
      then bad("round \($n): the round after a fix round is a confirm round — or a full re-review, which re-runs /code-review")
      else . end
    # The security-reviewer's trigger is the base diff: once it ran, it runs on
    # every later round, so no round closes its findings without it.
    | if .security_reviewer == "not triggered"
         and any($rs[:$i][]; (has("waiver") | not)
                 and (.security_reviewer != "not triggered" or any(.findings[]; .source == "security-reviewer")))
      then bad("round \($n): the security-reviewer ran on an earlier round, so it runs on this one")
      else . end
    # From round 3 on, a finding that earns a round in a class an earlier round
    # already sent to a fix round is the operator's STOP — never round four.
    | [ range(0; $i) as $j | $rs[$j] | .findings[]? | select(.id | in_set($fx[$j])) | .class ] as $seen
    | if $n >= 3 and any(.findings[]; (.id | in_set($fx[$i])) and (.class | in_set($seen)))
      then bad("round \($n): a finding that earns a round is in a class already seen on this item — STOP for the operator, never round four")
      else . end
    | empty )
# Confirm rounds: checked against the round before.
, ( range(0; $rs | length) as $i
    | $rs[$i] | select(.round_kind == "confirm")
    | .round as $n
    | if .code_review != "not run" then bad("round \($n): a confirm round does not re-run /code-review (code_review must be \"not run\")") else . end
    | if .since != $rs[$i - 1].head
      then bad("round \($n): since must be round \($n - 1)'s head") else . end
    | if .head == .since
      then bad("round \($n): a confirm round reviews the commits after since — its head cannot be since itself") else . end
    | if (.confirms | type) != "object" then bad("round \($n): confirms must be an object") else . end
    | if (.confirms | keys) != ($fx[$i - 1] | unique)
      then bad("round \($n): confirms must classify exactly the findings round \($n - 1) sent to the fix round — re-dispatch the reviewer") else . end
    | if any(.confirms[]; (in_set(CONFIRM_STATES) | not))
      then bad("round \($n): each confirmed finding is closed or still open") else . end
    | ([ $rs[$i - 1].findings[] | { key: .id, value: identity } ] | from_entries) as $was
    | .findings as $now
    | .confirms | to_entries[]
    | .key as $k
    | [ $now[] | select(.id == $k) ] as $again
    | if .value == "still open" and ($again | length) == 0
      then bad("round \($n): a still-open finding is recorded again in the round's findings under its id (finding \($k))")
      elif .value == "still open" and ($again[0] | identity) != $was[$k]
      then bad("round \($n): finding \($k) is still open, so it keeps the source, severity, class, blocking, audit, judged_by and violates round \($n - 1) recorded")
      elif .value == "closed" and ($again | length) > 0
      then bad("round \($n): finding \($k) is confirmed closed, so it is not recorded again")
      else empty end )
, ( [ $rs[] | .findings[]? ] as $all
    | [ $all[] | select(.disposition == "deferred") | .follow_up ] | unique as $fu
    | if ($fu | length) > 1
      then bad("the deferred findings name \($fu | length) follow-ups; every deferred finding of an item names one (AB#<item> review residuals)")
      else . end
    | $rs[-1] as $last
    # Scoped like fix_round, to the last round: an earlier round still holding
    # an unsigned deferral is refused above ("correct round k's record").
    | [ $last.findings[]? | select(unsigned) | .id ] | unique as $unsigned
    | if $mode == "triage" then
        { round: $last.round,
          fix_round: $fx[-1],
          follow_up: ($fu[0] // null),
          deferred: [ $all[] | select(.disposition == "deferred" and (unsigned | not)) | .id ],
          unsigned: $unsigned }
      else
        if ($last | has("waiver")) then bad("the last round is a waiver: nothing to confirm")
        elif ($fx[-1] | length) == 0 then bad("no finding of the last round earns a fix round: nothing to confirm")
        elif ($unsigned | length) > 0 then bad("a finding is deferred without the operator's sign-off: correct the record first")
        else { round_kind: "confirm", since: $last.head, open: $fx[-1],
               report_each_as: CONFIRM_STATES,
               carry: [ $last.findings[] | select(.id | in_set($fx[-1]))
                        | { id, source, severity, class }
                          + (if has("blocking") then { blocking } else {} end)
                          + (if has("audit") then { audit } else {} end)
                          + (if has("judged_by") then { judged_by } else {} end) ] } end
      end )

# review-comment.jq — render ONE review-round record (drain SKILL.md § 2e) as the
# board copy of that round. board-ops.md § Review-round record documents the
# record and the commands that use this program.
#
#   jq -r -f review-comment.jq "$REVIEW_DIR/<id>-round-<N>.json"   # stdout: the comment body
#
# The record is the source; this output is a COPY. It is rendered here, by jq,
# so no reviewer prose is ever placed inside a shell string (a double-quoted
# body with a finding that quotes `$(…)` executes it in the orchestrator's shell).
# A malformed record is an error (jq exit 5), never a best-effort comment.
#
# What reaches the board, by construction: fixed text, plus values that are each
# an enum or matched WHOLE (\A…\z — jq's `$` also matches before a trailing
# newline) against a strict pattern. A value that is anything else fails the
# render. No field of the record is ever rendered as free text — whatever it
# holds, and whichever agent raised the finding:
#   line 1  `Independent review (round N)` — or `… — waiver` for an operator waiver;
#   line 2  the verdicts, each an enum (§ 4 compares this line) — or the waiver line;
#   then    one line per finding, `<id> <severity> <class> → <disposition>`, or
#           `no findings` — with fixed `[…]` markers between class and arrow for
#           the fields review-triage.jq reads: `[blocking]`, `[audit FORGED]`,
#           `[audit WEAK]`, and `[orchestrator-judged defect: scenario in the local
#           record]` (the `violates` scenario name itself is never rendered);
#   last    on a confirm round, `confirmed: <id> closed|still open · …` — ids by
#           pattern, states by enum.
# A finding's `summary`, an accepted risk's `reason`, a waiver's `reason` and every
# agent's report stay in the local record (board-ops.md § Write-back, redaction),
# for EVERY source: a reviewer quoting a file:line or a payload publishes it as
# surely as a security-reviewer would. A disposition that needs the operator's
# sign-off — deferring a finding `needs_signoff` names (shared with
# review-triage.jq), or accepting any risk — does not render until the record
# carries one, and a sign-off renders only as `<handle> <YYYY-MM-DD>`, after a
# fixed label naming why it was needed: `security finding`, `blocking finding`
# (a reviewer's blocker), `forged trace` or `high-severity finding`.

def bad($m): error("review record: " + $m);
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

# field($k; $re) — .[$k], a string matching $re as a whole, else an error. The
# value is tested raw: nothing is normalized first, so a newline, a control byte
# or any character outside the pattern fails rather than being folded into it.
# An error names the key and the rule, never the value: a STOP message can be
# quoted onward (a blocked-item note), and the value is what must not travel.
def field($k; $re):
  .[$k] as $v
  | if ($v | type) == "string" and ($v | test($re)) then $v
    else bad("\($k) is missing or does not match \($re)") end;
def oneof($k; $set):
  .[$k] as $v
  | if ($v | in_set($set)) then $v
    else bad("\($k) is missing or is not one of \($set | join(", "))") end;

def signoff: field("signoff"; SIGNOFF);

def disposition($n):
  oneof("disposition"; DISPOSITIONS) as $d
  | if $d == "fix-next-round" then "fix in round \($n + 1)"
    elif $d == "deferred" then
      field("follow_up"; FOLLOW_UP) as $f
      # The fixed label names the kind that needs the operator, first match.
      | (if .source == "security-reviewer" then "security finding"
         elif reviewer_blocking then "blocking finding"
         elif .audit == "FORGED" then "forged trace"
         elif needs_signoff then "high-severity finding"
         else null end) as $kind
      | if $kind == null then "deferred to \($f)"
        else "deferred to \($f) (\($kind): operator sign-off \(signoff))" end
    else
      # The reason is required, and stays local.
      field("reason"; "\\S") as $kept_local
      | "accepted risk (operator): reason in the local record; sign-off \(signoff)"
    end;

def finding($n):
  if type != "object" then bad("a finding is not an object") else . end
  | field("id"; ID) as $id
  | oneof("source"; SOURCES) as $src
  | oneof("severity"; SEVERITIES) as $sev
  | field("class"; CLASS) as $c
  | if ($c | length) > CLASS_MAX then bad("finding \($id): class is longer than \(CLASS_MAX)") else . end
  # Triage fields (review-triage.jq): each an enum, rendered only as fixed text.
  | (if has("blocking") and (.blocking | type) != "boolean"
     then bad("finding \($id): blocking must be true or false")
     elif .blocking == true then " [blocking]" else "" end) as $b
  | (if has("audit") then " [audit \(oneof("audit"; AUDITS))]" else "" end) as $a
  | (if has("judged_by") or has("violates") then
       oneof("judged_by"; ["orchestrator"]) as $by
       | field("violates"; SCENARIO) as $kept_local
       | " [orchestrator-judged defect: scenario in the local record]"
     else "" end) as $j
  | "\($id) \($sev) \($c)\($b)\($a)\($j) → \(disposition($n))";

# confirmed — a confirm round's line: the reviewer's state for each finding the
# previous round sent to the fix round (review-triage.jq checks the set).
def confirmed:
  if .round_kind != "confirm" then empty
  else
    field("since"; SHA) as $validated_not_rendered
    | if (.confirms | type) != "object" or (.confirms | length) == 0
      then bad("confirms must be a non-empty object on a confirm round") else . end
    | "confirmed: " + ([ .confirms | to_entries[]
        | if (.key | test(ID)) | not then bad("a confirms key does not match \(ID)") else . end
        | if (.value | in_set(CONFIRM_STATES)) | not
          then bad("confirms \(.key) is not closed or still open") else . end
        | "\(.key) \(.value)" ] | join(" · "))
  end;

# DEFERRED: AB#1053 (C11)
# security_reviewer is DERIVED, not copied (board-ops.md § Review-round record):
# FAIL while any security-reviewer finding of MEDIUM or higher is still
# `fix-next-round`, PASS otherwise; `not triggered` carries no security finding.
def security_verdict:
  [ .findings[] | objects | select(.source == "security-reviewer") ] as $s
  | oneof("security_reviewer"; SECURITY_VERDICTS) as $v
  | if $v == "not triggered" then
      if ($s | length) == 0 then $v
      else bad("security_reviewer is \"not triggered\" but the round has security findings") end
    else
      (if any($s[]; (.severity | in_set(BLOCKING_SECURITY)) and .disposition == "fix-next-round")
       then "FAIL" else "PASS" end) as $want
      | if $v == $want then $v
        else bad("security_reviewer is \($v) but its findings make it \($want)") end
    end;

if type != "object" then bad("not an object")
elif (.round | type) != "number" or .round < 1 or .round != (.round | floor) then
  bad("round must be a positive integer")
else . end
| .round as $n
# One string, built whole: a record that fails part-way prints nothing at all.
| [ if has("waiver") then
      "Independent review (round \($n)) — waiver",
      "waiver: operator-attested in the drain's local record",
      (.waiver
       | if type != "object" then bad("waiver must be an object") else . end
       | field("reason"; "\\S") as $kept_local
       | "by \(field("by"; "\\A\(HANDLE)\\z")) on \(field("when"; "\\A\(DATE)\\z")); reason in the local record")
    else
      field("head"; SHA) as $validated_not_rendered
      | if (.findings | type) != "array" then bad("findings must be an array") else . end
      | "Independent review (round \($n))",
        ("code-review: \(field("code_review"; CODE_REVIEW))"
         + " · reviewer: \(oneof("reviewer"; VERDICTS))"
         + " · security-reviewer: \(security_verdict)"),
        (if (.findings | length) == 0 then "no findings"
         else .findings[] | finding($n) end),
        (if has("round_kind") then oneof("round_kind"; ROUND_KINDS) as $k | confirmed
         else empty end)
    end ]
| join("\n")

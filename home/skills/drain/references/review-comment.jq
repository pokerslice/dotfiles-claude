# review-comment.jq — render ONE review-round record (drain SKILL.md § 2e) as the
# board copy of that round. board-ops.md § Review-round record documents the
# record and the two commands that use this program.
#
#   jq -r -f review-comment.jq "$REVIEW_DIR/<id>-round-<N>.json"   # stdout: the comment body
#
# The record is the source; this output is a COPY. It is rendered here, by jq,
# so no reviewer prose is ever placed inside a shell string (a double-quoted
# body with a finding that quotes `$(…)` executes it in the orchestrator's shell).
# A malformed record is an error (jq exit 5), never a best-effort comment.
#
# What reaches the board, by construction:
#   line 1  `Independent review (round N)` — or `… — waiver` for an operator waiver;
#   line 2  the verdicts, each from a fixed vocabulary (§ 4 compares this line);
#   then    one line per finding with its disposition, or `no findings`.
# A `security-reviewer` finding is rendered as `<id> <severity> <class> → <disposition>`
# only: no file:line, exploit, payload or description reaches the board, whatever
# the record holds (board-ops.md § Write-back, redaction). A disposition that
# needs the operator's sign-off does not render until the record carries one.

def one: tostring
  | gsub("[\\s\\x{00}-\\x{1f}\\x{7f}-\\x{9f}\\x{2028}\\x{2029}]+"; " ")
  | sub("^ "; "") | sub(" $"; "");
def bad($m): error("review record: " + $m);
def str($k):
  if (.[$k] | type) == "string" and (.[$k] | one | length) > 0 then .[$k] | one
  else bad("\(.id // "the round") needs a non-empty \($k)") end;
def matching($k; $re):
  str($k) as $v
  | if ($v | test($re)) then $v else bad("\($k) \($v | tojson) does not match \($re)") end;

def disposition($n):
  if .disposition == "fix-next-round" then "fix in round \($n + 1)"
  elif .disposition == "deferred" then
    matching("follow_up"; "^AB#[0-9]+$") as $f
    | if .source == "security-reviewer"
      then "deferred to \($f) (security finding: operator sign-off \(str("signoff")))"
      else "deferred to \($f)" end
  elif .disposition == "accepted-risk" then
    if .source == "security-reviewer"
    then "accepted risk (operator): reason in the local record; sign-off \(str("signoff"))"
    else "accepted risk (operator): \(str("reason")); sign-off \(str("signoff"))" end
  else bad("finding \(.id // "?") has unknown disposition \(.disposition | tojson)") end;

def finding($n):
  matching("id"; "^[A-Za-z0-9][A-Za-z0-9_.-]{0,15}$") as $id
  | matching("severity"; "^[A-Za-z]{1,12}$") as $sev
  | if .source == "security-reviewer" then
      matching("class"; "^[a-z0-9][a-z0-9-]{0,59}$") as $c
      | "\($id) \($sev) \($c) → \(disposition($n))"
    elif .source == "reviewer" or .source == "code-review" then
      (str("summary") | .[0:200]) as $s
      | "\($id) \($sev) \($s) → \(disposition($n))"
    else bad("finding \($id) has unknown source \(.source | tojson)") end;

if type != "object" then bad("not an object")
elif (.round | type) != "number" or .round < 1 or .round != (.round | floor) then
  bad("round must be a positive integer")
else . end
| .round as $n
# One string, built whole: a record that fails part-way prints nothing at all.
| [ if has("waiver") then
      "Independent review (round \($n)) — waiver",
      "waiver: operator-attested in the drain's local record",
      (.waiver | str("reason") as $kept_local
       | "by \(str("by")) at \(str("when")); reason in the local record")
    else
      "Independent review (round \($n))",
      ("code-review: \(matching("code_review"; "^(not run|no findings|[0-9]+ findings?)$"))"
       + " · reviewer: \(matching("reviewer"; "^(APPROVE|REQUEST CHANGES)$"))"
       + " · security-reviewer: \(matching("security_reviewer"; "^(PASS|FAIL|not triggered)$"))"),
      (if (.findings | type) != "array" then bad("findings must be an array")
       elif (.findings | length) == 0 then "no findings"
       else .findings[] | finding($n) end)
    end ]
| join("\n")

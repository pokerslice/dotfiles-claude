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
#           `no findings`.
# A finding's `summary`, an accepted risk's `reason`, a waiver's `reason` and every
# agent's report stay in the local record (board-ops.md § Write-back, redaction),
# for EVERY source: a reviewer quoting a file:line or a payload publishes it as
# surely as a security-reviewer would. A disposition that needs the operator's
# sign-off does not render until the record carries one, and a sign-off renders
# only as `<handle> <YYYY-MM-DD>`.

def bad($m): error("review record: " + $m);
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
  | if ($set | index([$v])) != null then $v
    else bad("\($k) is missing or is not one of \($set | join(", "))") end;

def HANDLE: "[A-Za-z][A-Za-z0-9_-]{0,31}";
def DATE:   "[0-9]{4}-[0-9]{2}-[0-9]{2}";
def SHA:    "\\A[0-9a-f]{40}([0-9a-f]{24})?\\z";
def SEVERITIES: ["CRITICAL", "HIGH", "MEDIUM", "LOW", "BLOCKING", "MINOR", "NIT", "INFO"];
def BLOCKING_SECURITY: ["CRITICAL", "HIGH", "MEDIUM", "BLOCKING"];
def signoff: field("signoff"; "\\A\(HANDLE) \(DATE)\\z");

def disposition($n):
  oneof("disposition"; ["fix-next-round", "deferred", "accepted-risk"]) as $d
  | if $d == "fix-next-round" then "fix in round \($n + 1)"
    elif $d == "deferred" then
      field("follow_up"; "\\AAB#[0-9]{1,7}\\z") as $f
      | if .source == "security-reviewer"
        then "deferred to \($f) (security finding: operator sign-off \(signoff))"
        else "deferred to \($f)" end
    else
      # The reason is required, and stays local.
      field("reason"; "\\S") as $kept_local
      | "accepted risk (operator): reason in the local record; sign-off \(signoff)"
    end;

def finding($n):
  if type != "object" then bad("a finding is not an object") else . end
  | field("id"; "\\A[A-Z]{1,4}-?[0-9]{1,3}\\z") as $id
  | oneof("source"; ["security-reviewer", "reviewer", "code-review"]) as $src
  | oneof("severity"; SEVERITIES) as $sev
  # A class is a short kebab label of lower-case words: no digits, dots,
  # slashes, colons or spaces, so no file:line, path or sentence fits in it.
  | field("class"; "\\A[a-z]+(-[a-z]+){0,4}\\z") as $c
  | if ($c | length) > 48 then bad("finding \($id): class is longer than 48") else . end
  | "\($id) \($sev) \($c) → \(disposition($n))";

# security_reviewer is DERIVED, not copied (board-ops.md § Review-round record):
# FAIL while any security-reviewer finding of MEDIUM or higher is still
# `fix-next-round`, PASS otherwise; `not triggered` carries no security finding.
def security_verdict:
  [ .findings[] | objects | select(.source == "security-reviewer") ] as $s
  | oneof("security_reviewer"; ["PASS", "FAIL", "not triggered"]) as $v
  | if $v == "not triggered" then
      if ($s | length) == 0 then $v
      else bad("security_reviewer is \"not triggered\" but the round has security findings") end
    else
      (if any($s[]; (.severity as $x | BLOCKING_SECURITY | index([$x])) != null
                    and .disposition == "fix-next-round")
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
        ("code-review: \(field("code_review"; "\\A(not run|no findings|[1-9][0-9]{0,2} findings?)\\z"))"
         + " · reviewer: \(oneof("reviewer"; ["APPROVE", "REQUEST CHANGES"]))"
         + " · security-reviewer: \(security_verdict)"),
        (if (.findings | length) == 0 then "no findings"
         else .findings[] | finding($n) end)
    end ]
| join("\n")

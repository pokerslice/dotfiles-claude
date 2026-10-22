# review-evidence.jq — check a work item's board comments against the drain's
# LOCAL review record (drain SKILL.md § 2e, § 4; board-ops.md § Review-round record).
#
#   jq -en --argjson want "$want" --argjson open <n> --argjson final <true|false> \
#     -f review-evidence.jq <<<"$comments"
#
# stdin   get_comments output (a JSON array of {text, author, date}, text sanitized).
#         Read with `-n` + `input`, so EMPTY stdin is an error (exit 5), never a pass:
#         plain `jq -e` over an empty here-string exits 0 on jq 1.6.
# $want   the local record's verdict lines, index k-1 = round k (line 2 of
#         review-comment.jq's output, `waiver: …` for a waived round).
# $open   the number of `fix-next-round` findings in the record's LAST round.
# $final  true at the batch close (§ 4): the last round must approve.
#
# The local record is the source; a comment is a copy that anyone who can comment
# can forge, edit or delete. So this decides nothing on the board's word alone — it
# fails (exit 1) when the copies and the record disagree:
#   - the board's round headings are not exactly rounds 1..N of the record
#     (a missing round, or one the record never had);
#   - a round-k comment does not carry the record's round-k verdict line
#     (for a waived round: no `— waiver` comment for it);
#   - at the close, the record's last round is neither approving (reviewer
#     APPROVE, security-reviewer PASS or not triggered, and no finding left
#     `fix-next-round`: $open is 0) nor a waiver.

def heading: "^Independent review \\(round (?<r>[0-9]+)\\)";
def rnum: capture(heading).r | tonumber;
def approving:
  test("\\Acode-review: [^·\\n]+ · reviewer: APPROVE · security-reviewer: (PASS|not triggered)\\z");

if ($open | type) != "number" then error("$open must be a number") else . end
| input
| if type != "array" then error("get_comments did not return an array") else . end
| [ .[] | objects | .text | strings | select(test(heading)) ] as $t
| ($want | length) as $n
| $n >= 1
  and ([ $t[] | rnum ] | unique) == [ range(1; $n + 1) ]
  and all(range(1; $n + 1); . as $k
        | [ $t[] | select(rnum == $k) ] as $c
        | if ($want[$k - 1] | startswith("waiver:"))
          then any($c[]; startswith("Independent review (round \($k)) — waiver"))
          else all($c[]; contains($want[$k - 1])) end)
  and (($final | not)
       or ($want[$n - 1] | startswith("waiver:"))
       or (($want[$n - 1] | approving) and $open == 0))

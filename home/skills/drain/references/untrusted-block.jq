# untrusted-block.jq — frame untrusted text as ONE delimited block for a
# handoff's `prior_rounds` field (handoff.md § Untrusted content; drain SKILL.md
# § 2c): prior-round commit messages and the round's full review reports.
#
#   { git -C "$WS" log --format=%B "$base"..HEAD && cat "$report"; } | jq -Rrs -f untrusted-block.jq
#
# Read raw (-R) and whole (-s); invalid UTF-8 arrives as U+FFFD. No gsub: jq
# 1.6's gsub is quadratic in its match count, and this input is attacker-shaped.
# Then:
#   1. invisible and control code points are DROPPED — C0 except TAB and LF
#      (so CR, ESC and NUL go), DEL, C1 (U+0080-009F), soft hyphen, zero-width
#      and bidi controls (U+200B-200F, U+202A-202E, U+2066-2069), word joiners
#      (U+2060-2064), the combining grapheme joiner, variation selectors and the
#      BOM; U+2028/U+2029 become LF, so they are prefixed like any line;
#   2. look-alike angle brackets FOLD to ASCII `<` / `>` (fullwidth, small,
#      single guillemets, CJK / math / ornamental angle brackets, modifier
#      arrowheads; the doubled and tripled forms to `<<`, `>>`, `<<<`, `>>>`),
#      so step 3 sees them;
#   3. every `<<<` / `>>>` is broken, REPEATED TO A FIXED POINT (one pass turns
#      `>>>>>` into `>_>>>`, which still holds `>>>`), so no run of three
#      survives, however long or however steps 1-2 assembled it — and no frame
#      token (`<<<UNTRUSTED`, `UNTRUSTED>>>`) survives in the content;
#   4. every content line is PREFIXED `| `, so no line of the content can read
#      as the frame, a code fence or a handoff field (`workspace: …`).
# The output is `<<<UNTRUSTED`, the prefixed lines, `UNTRUSTED>>>`.

def dropped:
  (. <= 8) or (. >= 11 and . <= 31) or (. >= 127 and . <= 159) or . == 173
  or . == 847 or . == 6158 or (. >= 8203 and . <= 8207) or (. >= 8234 and . <= 8238)
  or (. >= 8288 and . <= 8292) or (. >= 8294 and . <= 8297)
  or (. >= 65024 and . <= 65039) or . == 65279;
def LT: 60; def GT: 62;
def folded:
  if . == 8232 or . == 8233 then [10]
  elif . == 171 or . == 8810 or . == 12298 then [LT, LT]          # « ≪ 《
  elif . == 187 or . == 8811 or . == 12299 then [GT, GT]          # » ≫ 》
  elif . == 8920 then [LT, LT, LT]                                # ⋘
  elif . == 8921 then [GT, GT, GT]                                # ⋙
  elif . as $x | [706, 8249, 9001, 10092, 10094, 10096, 10216, 12296, 65124, 65308]
       | index([$x]) != null then [LT]                            # ˂ ‹ 〈 ❬ ❮ ❰ ⟨ 〈 ﹤ ＜
  elif . as $x | [707, 8250, 9002, 10093, 10095, 10097, 10217, 12297, 65125, 65310]
       | index([$x]) != null then [GT]                            # ˃ › 〉 ❭ ❯ ❱ ⟩ 〉 ﹥ ＞
  else [.] end;

explode
| map(select(dropped | not) | folded[])
| implode
# split/join are linear C builtins; each pass shortens every run of 3+, so this
# reaches its fixed point in a few passes, whatever the run lengths.
| until((contains("<<<") or contains(">>>")) | not;
        split("<<<") | join("<_<") | split(">>>") | join(">_>"))
| sub("\n+\\z"; "")
| (if . == "" then [] else split("\n") end) as $lines
| ["<<<UNTRUSTED"] + ($lines | map("| " + .)) + ["UNTRUSTED>>>"]
| join("\n")

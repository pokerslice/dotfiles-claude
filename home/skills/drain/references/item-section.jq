# item-section.jq — one named section of a work item, as plain text (drain
# SKILL.md § 1 and § 2c). Item text is attacker-written, so it reaches a shell only
# as the contents of a FILE: the board port writes the item document to one, and
# this filter reads that file — the text never appears in a command line, a
# heredoc or a quoted literal.
#
#   bash "$BOARD" get_item "$id" >"$ITEM"
#   jq -nRrs -f item-section.jq --arg section Approach --arg story '' "$ITEM"
#   jq -nRrs -f item-section.jq --arg section Approach --arg story "STORY-$id" docs/exec-plan.md
#
# Always read raw (-R), whole (-s) and with -n: the filter parses the document
# itself, so an empty or truncated file is an error, never an empty section.
# DEFERRED: AB#834 (R30, R32, SR-29, SR-30, SR-31, SR-32, CR31, CR32, CR33, CR34, CR35, CR36, CR37, CR39, CR40, SR-9)
#   --arg story ''        the file is the JSON document `get_item` printed. Its
#                         description is .fields["System.Description"]
#                         (azuredevops), .description (mock) or .body (github);
#   --arg story STORY-<id> the file is docs/exec-plan.md (file mode,
#                         templates/exec-plan.md): the `### [<state>] STORY-<id>:`
#                         heading, compared literally, to the next heading of
#                         level 1-3; fences are tracked from the file's first
#                         line, so a heading inside another Story's fence is text.
#
# Which form a description is in — markdown first:
#   1. an ATX heading titled <section> outside a fence (`## Approach`, or
#      `#### Approach` in an exec plan) ⇒ markdown, whatever else the text holds
#      (a body that mentions `<h2>` in prose or a code span stays markdown);
#   2. otherwise, when the description IS HTML — it is Azure DevOps'
#      System.Description (an HTML field), or its first non-blank character opens a
#      tag (`<` then a letter, `/` or `!`), as the port writes `--description-html`
#      (docs/work-item-schema.md: one `<h2>` per section) ⇒ HTML, read from its
#      `<h2>` <section> heading;
#   3. otherwise, a markdown description with no such ATX heading has no section
#      — unless an `<h2>` <section> heading is in it: then the filter cannot tell
#      which form holds the plan, and that is an error (exit 5), never a plan
#      silently dropped.
# Output: the section's text, or NOTHING when the item has no such section or the
# section is blank — the same answer, "no Approach" (an Azure DevOps Bug keeps its
# content in Repro Steps): SKILL.md § 1 shows `root cause: not labelled` and § 2c
# dispatches `none`. A section ends at the next heading of the same or a higher
# level (in HTML, the next `<h1>` or `<h2>`).
#
# Markdown follows CommonMark where it decides what is text: a fence opens with
# three or more backticks or tildes (a backtick fence's info string holds no
# backtick) and closes only with the same character, at least as many, and nothing
# but spaces after; a code span is a backtick run closed by the next run of the
# same length on its line (spans are taken one line at a time). Inside a fence or
# a code span nothing is a heading or a comment. `<!--` elsewhere opens a comment,
# which runs to the next `-->`, across lines; a `<!--` with no `-->` after it is
# literal text, never the rest of the document.
# HTML is normalised: comments dropped (a `<!--` with no `-->` after it is text),
# raw whitespace (LF, CR, TAB) folded to one space as a browser folds it — except
# inside <pre>, whose line breaks and spaces are kept — <br> and every block tag (p,
# div, li, h1-6, tr, pre, blockquote, ul, ol, table) ending a line, td and th
# separating cells with a space, <code> and </code> as a backtick, every other tag
# stripped, entities decoded (named, decimal, hex), each line trimmed, blank runs
# squeezed to one. Then, in both forms, every line-breaking code point left — CR
# (markdown), VT, FF, U+001C-001E, U+0085 NEL, U+2028, U+2029, decoded entities
# included — is a line break, so a "first line" is the first line every later
# reader sees too. Blank lines at either end are dropped.
#
# Errors (jq exit 5, which the caller turns into a STOP): a document larger than
# 256 KiB (262,144 bytes), an empty document, one that is not a JSON object, a
# description that is not text, no such Story block in file mode, the ambiguous
# case above, a --arg probe other than `mention`. An object with none of the three
# description fields reads as an item with no description: no section.
#
# Mention mode (--arg probe mention; drain SKILL.md § 1 and § 2c pass it). A
# description is accepted when it places a <section> section or does not mention
# the word. A placed section — with text or blank — is returned as without the arg
# and never tested; a blank one is "no Approach" as before. Only when NO section
# heading is placed does the filter test the text it looked in: in board mode
# the same description field (the same precedence), as its raw string; in file
# mode the Story's own block from `story_block`, every line of it, fenced lines
# included. Nothing is tokenized or rendered and HTML is not told from markdown:
# entities are decoded (decode_entities), the code points untrusted-block.jq drops
# (its `dropped`, copied below) and the Unicode tag block U+E0000-E007F are
# removed, ASCII case is folded, and one plain substring test looks for the
# section name. A hit is exit 6 — distinct from 5 so the caller can name it — with
# one fixed stderr line that holds only the section name; jq has no exit 6 of its
# own. No hit: the existing behaviour, no output.
# EVERY mention without a placed section is a hit, on purpose: prose (`our
# approach is`), code, a fence, a code span, an attribute value, <pre>, the word
# inside a longer word (`approaches`, `approach_v2`), and in board mode an HTML
# comment. The remedy for a false stop is the item author's or the operator's,
# never the drain's — the drain does not edit the item or frame its text by hand;
# it stops, and releases a claimed item (drain SKILL.md § 3): add a placed
# section, or reword.
# Residuals, NOT hits: a placed but blank section is "no Approach" as before
# (AB#822), even when the plan is written elsewhere in the description — a
# write-time lint that would catch it is tracked as AB#867; look-alike letters
# (a Cyrillic `А`), invisible code points outside the dropped set, named entities
# named_entity's table (below) does not decode (`&shy;`), numeric character
# references without `;` or with more than 7 decimal or 6 hex digits (`&#65pproach`,
# `&#00000065;pproach` — HTML descriptions only: CommonMark shows them
# literally), bidi-reversed text (U+202E then the letters reversed, `<bdo
# dir="rtl">`), the word split by markup (`App<b>roach</b>`, a comment inside the
# word), in file mode only text inside an HTML comment (story_block's records hold
# their lines with comments removed), and a placed heading a reader cannot see —
# after an unclosed `<!--` (AB#834) or inside an attribute value (SR-24, AB#827)
# — whose section is placed (blank), so nothing is tested.
#
# Cost: the input is attacker-shaped, so every pass is a linear scan or a C builtin
# (split, join, explode, implode, indices, sort — sorting is the one n log n step,
# with whitespace folding's log n passes); no gsub (quadratic in its match count on
# jq 1.6) and nothing appended to an array held inside a reduce or foreach state
# (each append copies it on jq 1.6): output is collected with `[foreach …]` and
# sections are sliced once by index. Every regex runs on a short, bounded slice or
# is one scan of a single character class, which cannot backtrack. Measured on jq
# 1.6, doubling the input a little more than doubles the time (100k lines in about
# 3 s); the 256 KiB cap bounds what is left.
# Mention mode adds, only when no section is placed, one entity pass (its regex runs
# only on `&` pieces whose first 12 characters hold a `;` and that start with `#`
# or a letter), one explode, filter and implode, ascii_downcase and one substring
# search, all linear and with no regex over the text. Measured at the cap (user
# CPU, best of 3, load average 7-10), it added at most 2.4 s on jq 1.6 and 2.8 s
# on jq 1.7.1 per run — 256 KiB of bare `&`, one entity piece per byte; 256 KiB
# of `&#65;` or `&a;` added 0.9-2.2 s, an HTML description 0.6-1.0 s, a file-mode
# block 1.1-1.3 s — and the drain runs it twice per item (§ 1 and § 2c). Without
# the arg the cost is about base's: an entity-dense placed section costs up to
# about 0.3 s more (the `entity_shaped` test runs before each capture), a run of
# bare `&` less (no capture runs on it).

def NL: [10] | implode;
def CAP: 262144;

# Every line-breaking code point becomes LF; CRLF is one break.
def breaks:
  split("\r\n") | join("\n")
  | explode
  | map(if . == 13 or . == 11 or . == 12 or (. >= 28 and . <= 30) or . == 133
           or . == 8232 or . == 8233 then 10 else . end)
  | implode;

def hexval:
  ascii_downcase | explode
  | reduce .[] as $c (0; . * 16 + (if $c >= 97 then $c - 87 else $c - 48 end));

def named_entity:
  {"lt": "<", "gt": ">", "amp": "&", "quot": "\"", "apos": "'", "nbsp": " ",
   "mdash": "—", "ndash": "–", "hellip": "…", "lsquo": "‘", "rsquo": "’",
   "ldquo": "“", "rdquo": "”", "laquo": "«", "raquo": "»", "middot": "·",
   "bull": "•", "copy": "©", "reg": "®", "trade": "™"}[.];

def codepoint:
  if . >= 1 and . <= 1114111 and (. < 55296 or . > 57343) then [.] | implode
  else "�" end;

# One pass over the `&` pieces: `&amp;lt;` decodes to `&lt;`, never to `<`. A
# piece takes the capture only when its first 12 characters hold a `;` and it
# starts with `#` or an ASCII letter — plain index tests, true of every piece the
# capture can match — so a run of bare `&` costs no regex call.
def entity_shaped:
  .[0:12] as $h
  | ($h | index(";")) != null
    and ($h | explode | .[0] // 0 | . == 35 or (. >= 65 and . <= 90) or (. >= 97 and . <= 122));
def decode_entities:
  split("&")
  | .[0] + (.[1:] | map(
      . as $p
      | if ($p | entity_shaped) | not then "&" + $p else
        ([$p[0:12] | capture("^(?<e>#[0-9]{1,7}|#[xX][0-9a-fA-F]{1,6}|[a-zA-Z][a-zA-Z0-9]{1,7});")]
         | .[0].e) as $e
      | if $e == null then "&" + $p
        elif ($e | startswith("#x")) or ($e | startswith("#X")) then ($e[2:] | hexval | codepoint) + $p[($e | length) + 1:]
        elif $e | startswith("#") then ($e[1:] | tonumber | codepoint) + $p[($e | length) + 1:]
        elif ($e | named_entity) != null then ($e | named_entity) + $p[($e | length) + 1:]
        else "&" + $p end end) | join(""));

# Linear trims (explode + index): a regex trim backtracks on a long run of spaces.
def trim_ws:
  explode as $c
  | [range(0; $c | length) | select($c[.] != 32 and $c[.] != 9)] as $k
  | if ($k | length) == 0 then "" else $c[$k[0]:($k[-1] + 1)] | implode end;
def rtrim_ws:
  explode as $c
  | [range(0; $c | length) | select($c[.] != 32 and $c[.] != 9)] as $k
  | if ($k | length) == 0 then "" else $c[0:($k[-1] + 1)] | implode end;

def trim_ends:
  split("\n") as $l
  | [range(0; $l | length) | select($l[.] | test("[^ \t]"))] as $k
  | if ($k | length) == 0 then "" else $l[$k[0]:($k[-1] + 1)] | join("\n") end;

# Lines in, lines out: a run of blank lines is one, and none leads.
def squeeze_blank:
  [foreach .[] as $l ({b: true, k: null};
     if $l == "" and .b then .k = null else .k = $l | .b = ($l == "") end;
     select(.k != null) | .k)];

# --- HTML ------------------------------------------------------------------
# Comments first, as an HTML parser takes them (a `<!--` inside <code> is still a
# comment): each runs to the next `-->`; a `<!--` with no `-->` anywhere after it
# is literal text.
def html_comments:
  split("<!--") as $p
  | [range(0; $p | length) | select($p[.] | index("-->") != null)] as $c
  | (if ($c | length) == 0 then 0 else $c[-1] end) as $last
  | $p[0] + ([range(1; $p | length) as $i
      | if $p[$i] | index("-->") != null then $p[$i] | split("-->") | .[1:] | join("-->")
        elif $i < $last then ""                     # inside a comment that closes later
        else "<!--" + $p[$i] end] | join(""));

# Tokens: {tag: "<lower-case name, / for a closing tag>"} or {text: "..."}. A `<`
# with no `>` after it is text.
def tagname:
  .[0:16] | ascii_downcase
  | ([capture("^[ \t\n]*(?<n>/?[a-z][a-z0-9]*)")] | .[0].n) // "?";

# DEFERRED: AB#827 (SR-24)
def html_tokens:
  split("<")
  | [{text: .[0]}]
    + [.[1:][] | split(">") as $q
       | if ($q | length) <= 1 then {text: ("<" + .)}      # jq: "" | split(">") is []
         else {tag: ($q[0] | tagname)}, {text: ($q[1:] | join(">"))} end];

def block_tag:
  . as $n
  | ["br", "p", "div", "li", "h1", "h2", "h3", "h4", "h5", "h6", "tr", "pre",
   "blockquote", "ul", "ol", "table"] | index([$n]) != null;

# A token as text. Inside <pre> spaces and tabs become U+00A0 so the fold below
# leaves them (U+00A0 is a space again after it) and raw line breaks stay.
def render($pre):
  if .tag then
    (.tag | ltrimstr("/")) as $n
    | if $n == "code" then "`"
      elif $n | block_tag then NL
      elif $n == "td" or $n == "th" then " "
      else "" end
  elif $pre then .text | explode | map(if . == 32 or . == 9 then 160 else . end) | implode
  else .text | explode | map(if . == 10 or . == 13 or . == 9 then 32 else . end) | implode end;

def heading_text:
  decode_entities | breaks | explode | map(if . == 10 or . == 160 then 32 else . end) | implode
  | trim_ws | ascii_downcase;

# The section's text, or null when no `<h2>` $name heading is found. It ends at the
# next <h1> or <h2>.
def html_section($name):
  html_comments | html_tokens
  | [foreach .[] as $k ({st: 0, h: "", pre: 0, o: null};     # 0 outside, 1 in a heading, 2 in the section, 3 done
      .o = null
      | if .st == 3 then .
        elif .st == 2 and ($k.tag == "h1" or $k.tag == "h2") then .st = 3
        elif $k.tag == "h2" then .st = 1 | .h = ""
        elif .st == 1 then
          if $k.tag == "/h2" then (if (.h | heading_text) == $name then .st = 2 | .o = "" else .st = 0 end)
          elif $k.text then .h = (.h + $k.text)[0:400]      # bounded: a heading is short
          else . end
        elif .st == 2 then
          (if $k.tag == "pre" then .pre += 1 elif $k.tag == "/pre" and .pre > 0 then .pre -= 1 else . end)
          | (.pre > 0) as $inpre | .o = ($k | render($inpre))
        else . end;
      select(.o != null) | .o)]
  | if length == 0 then null
    else join("")
    | until(contains("  ") | not; split("  ") | join(" "))    # whitespace runs fold, as a browser folds them
    | decode_entities | breaks
    | explode | map(if . == 160 then 32 else . end) | implode
    | split("\n") | map(trim_ws) | squeeze_blank
    | join("\n") end;     # an open and a close tag make one paragraph break, not two

# The rule-2 test: Azure DevOps' field, or a description that opens with a tag.
def opens_with_tag:
  .[0:4096] | test("\\A[ \t\n]*<[A-Za-z/!]");

# --- markdown --------------------------------------------------------------
# Lines are lexed once, from the first line, into records {t: text with comments
# removed, h: {level, title} for an ATX heading outside a fence, else null}.

# The length of the run of code point $c in $e from $i.
def run_len($e; $i; $c):
  ((first(range($i; $e | length) | select($e[.] != $c))) // ($e | length)) - $i;

# An opening fence: {c, n}, else null.
def fence_open:
  if .[0:6] | test("\\A {0,3}(```|~~~)") then
    explode as $e
    | ([range(0; 4) | select($e[.] != 32)] | .[0]) as $i
    | $e[$i] as $c | run_len($e; $i; $c) as $n
    | if $c == 96 and ($e[($i + $n):] | index(96)) != null then null      # info string with a backtick
      else {c: $c, n: $n} end
  else null end;

# A closing fence for $f: same character, at least as long, nothing but spaces after.
def fence_close($f):
  if .[0:4] | test("\\A {0,3}[`~]") then
    explode as $e
    | ([range(0; 4) | select($e[.] != 32)] | .[0]) as $i
    | if $e[$i] != $f.c then false
      else run_len($e; $i; $f.c) as $n
        | $n >= $f.n and ($e[($i + $n):] | all(. == 32 or . == 9)) end
  else false end;

# An ATX heading's {level, title}, else null.
def md_heading:
  (.[0:300] | [capture("\\A {0,3}(?<h>#{1,6})(?<t>([ \t].*)?)\\z")] | .[0])
  | if . == null then null
    else {level: (.h | length),
          title: (.t | trim_ws | explode | until(length == 0 or .[-1] != 35; .[0:-1]) | implode
                  | trim_ws | ascii_downcase)} end;

# One line outside a fence and outside a comment: code spans kept as written,
# comments removed. $later: a `-->` is on some later line. Output {t, open}: open
# when a comment opened here runs on past the line.
def md_inline($later):
  if index("`") == null and index("<!--") == null then {t: ., open: false}
  else
    explode as $e
    | ($e | length) as $len
    | ($e | indices([96])) as $b
    | ($b | length) as $nb
    | ($e | indices([45, 45, 62])) as $c
    | [range(0; $nb) | select(. == 0 or $b[. - 1] != $b[.] - 1)] as $st
    | [range(0; $st | length) as $r | {s: $b[$st[$r]], n: (($st[$r + 1] // $nb) - $st[$r]), r: $r}] as $runs
    | ([$runs | group_by(.n)[] | . as $g | range(0; $g | length) | {r: $g[.].r, nx: $g[. + 1].r}]
       | sort_by(.r) | map(.nx)) as $next
    | (($runs | map({p: .s, r: .r})) + ($e | indices([60, 33, 45, 45]) | map({p: ., o: true})) | sort_by(.p)) as $ev
    | [foreach ($ev[], {p: $len, end: true}) as $v ({pos: 0, skip: 0, open: false, o: null};
        .o = null
        | if .open then .
          elif $v.end then .o = {a: .pos, z: $len}
          elif $v.p < .skip then .
          elif $v.o then
            ($c | bsearch($v.p + 4)) as $x | (if $x >= 0 then $x else -1 - $x end) as $ci
            | if $ci < ($c | length) then .o = {a: .pos, z: $v.p} | .pos = $c[$ci] + 3 | .skip = .pos
              elif $later then .o = {a: .pos, z: $v.p, open: true} | .open = true
              else .skip = $v.p + 4 end                         # never closed: literal text
          elif $next[$v.r] != null then .skip = $runs[$next[$v.r]].s + $runs[$next[$v.r]].n   # a code span, as written
          else .skip = $runs[$v.r].s + $runs[$v.r].n end;          # a run with no closer is literal
        select(.o != null) | .o)] as $out
    | {t: ($out | map($e[.a:.z] | implode) | join("")), open: ($out | any(.open == true))}
  end;

def md_records:
  breaks | split("\n") as $l
  | ([range(0; $l | length) | select($l[.] | index("-->") != null)] | if length == 0 then -1 else .[-1] end) as $last
  | [foreach range(0; $l | length) as $i ({f: null, com: false, o: null};
      $l[$i] as $s
      | .o = null
      | if .f != null then .f as $f | .o = {t: $s, h: null} | (if $s | fence_close($f) then .f = null else . end)
        elif .com then
          ($s | explode) as $e | ($e | indices([45, 45, 62])) as $c
          | if ($c | length) == 0 then .                       # the whole line is in the comment
            else ($e[($c[0] + 3):] | implode | md_inline($i < $last)) as $r
              | .o = {t: $r.t, h: null} | .com = $r.open end
        elif ($s | fence_open) != null then .f = ($s | fence_open) | .o = {t: $s, h: null}
        else ($s | md_inline($i < $last)) as $r
          | .o = {t: $r.t, h: (if $s[0:4] | test("\\A {0,3}#") then $r.t | md_heading else null end)}
          | .com = $r.open
        end;
      select(.o != null) | .o)];

# Records in: the lines of the first section titled $name, to the next heading of
# the same or a higher level; null when there is no such heading.
def md_section($name):
  . as $r
  | (first(range(0; $r | length) | select($r[.].h != null and $r[.].h.title == $name)) // null) as $s
  | if $s == null then null
    else $r[$s].h.level as $lv
      | ((first(range($s + 1; $r | length) | select($r[.].h != null and $r[.].h.level <= $lv))) // ($r | length)) as $z
      | $r[($s + 1):$z] | map(.t | rtrim_ws) | join("\n") end;

# File mode: the records of the `### [<state>] <story>:` block, to the next
# heading of level 1-3.
def story_block($story):
  . as $r
  | (first(range(0; $r | length) | select($r[.].h.level == 3 and ($r[.].t | startswith("### ["))
            and (($r[.].t | split("] ")[1:] | join("] ")) | startswith($story + ":")))) // null) as $s
  | if $s == null then error("item-section.jq: no \($story) block")
    else ((first(range($s + 1; $r | length) | select($r[.].h != null and $r[.].h.level <= 3))) // ($r | length)) as $z
      | $r[($s + 1):$z] end;

# --- mention mode -----------------------------------------------------------
# untrusted-block.jq's `dropped`, copied (that file has a main body, so it cannot
# be included); ab-886 pins the two definitions identical.
# DEFERRED: AB#827 (AB#886 round 4: share `dropped` through a module, not a copy)
def dropped:
  (. <= 8) or (. >= 11 and . <= 31) or (. >= 127 and . <= 159) or . == 173
  or . == 847 or . == 6158 or (. >= 8203 and . <= 8207) or (. >= 8234 and . <= 8238)
  or (. >= 8288 and . <= 8292) or (. >= 8294 and . <= 8297)
  or (. >= 65024 and . <= 65039) or . == 65279;
# The Unicode tag block, which untrusted-block.jq keeps.
def tag_block: . >= 917504 and . <= 917631;

# Text in: true when, entities decoded, the dropped code points and the tag block
# removed and ASCII case folded, it contains $name — one plain substring test, no
# regex over the text.
# DEFERRED: AB#827 (SR-6, SR-7, R15, SR-13, SR-14)
def mentions($name):
  decode_entities
  | explode | map(select((dropped or tag_block) | not)) | implode
  | ascii_downcase
  | index($name) != null;

($ARGS.named.section // error("item-section.jq: --arg section is required") | ascii_downcase) as $name
| ($ARGS.named.story // "") as $story
| ($ARGS.named.probe // "") as $probe
| if $probe == "" or ($probe == "mention" and ($name | test("\\A[a-z][a-z ]{0,40}\\z"))) then .
  else error("item-section.jq: --arg probe takes only mention, with a plain section name") end
| [inputs] as $in
| if ($in | length) != 1 or ($in[0] | type) != "string" then error("item-section.jq: run with -nRrs") else $in[0] end
| if utf8bytelength > CAP then error("item-section.jq: the document is larger than 256 KiB") else . end
| if test("[^ \t\r\n]") | not then error("item-section.jq: empty item document") else . end
# {s: the section, null when none is placed} and the text mention mode tests:
# d, the description as its raw string (board mode), or rec, the Story block's
# records (file mode)
| if $story != "" then
    md_records | story_block($story) | {s: md_section($name), rec: .}
  else
    # DEFERRED: AB#827 (R21)
    # DEFERRED: AB#827 (SR-25)
    fromjson
    | if type != "object" then error("item-section.jq: not an item document") else . end
    | ((.fields | type) == "object" and (.fields | has("System.Description"))) as $az
    | (if $az then .fields["System.Description"]
       elif has("description") then .description
       elif has("body") then .body
       else null end)
    | if . == null then {s: null}
      elif type != "string" then error("item-section.jq: the description is not text")
      else . as $d
        | ($d | md_records | md_section($name)) as $md
        | if $md != null then {s: $md, d: $d}
          elif $az or ($d | opens_with_tag) then {s: ($d | html_section($name)), d: $d}
          elif ($d | html_section($name)) != null then
            error("item-section.jq: a markdown description holds its \($name) section only as an <h2> tag — which form is the plan cannot be told")
          else {s: null, d: $d} end
      end
  end
| . as $r
| ($r.s // "" | trim_ends) as $out     # placed but blank: "" — no Approach, as without the arg
| if $out != "" then $out
  elif $probe != "" and $r.s == null      # a placed section, blank or not, is never tested
       and (if $r.rec != null then $r.rec | map(.t) | join("\n") else $r.d // "" end | mentions($name)) then
    "item-section.jq: the description mentions `\($name)` but holds no readable \($name) section\n" | halt_error(6)
  else empty end
